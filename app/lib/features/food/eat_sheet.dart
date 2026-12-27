import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';
import '../today/today.dart';
import 'food.dart';
import 'kcal.dart';
import 'macros.dart';
import 'pack_sheet.dart';
import 'piece.dart';
import 'scan_kit.dart';
import 'scan_screen.dart';
import 'worth_sheet.dart' show FieldNote, Filled;

// was nur beim ersten Mal bekannt ist, dafür hat die Datenbank keinen Platz
typedef Scanned = ({Barcode pack, Grocery food, FoodUnit? per, String? word, double? portion});

// „Packung scannen“ auf einer Seite; ein zweiter Tipp träfe noch den Knopf unter dem Scanner
Future<void> scanMeal(BuildContext context, AppDb db, ScanKit kit) async {
  if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
  final filled = await eatPack(context, db, kit);
  if (filled != null && context.mounted) snack(context, filled.text, undo: filled.undo);
}

// scannen, bei Bedarf prüfen, dann die Menge; null heißt, es hat sich nichts geändert
Future<Filled?> eatPack(BuildContext context, AppDb db, ScanKit kit, {String? day, int? liked}) async {
  final code = await Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (_) => ScanScreen(check: checkCode, waker: kit.waker, scanner: kit.scanner),
    ),
  );
  if (code == null || !context.mounted) return null;
  Filled? saved;
  Future<bool> check({required bool counting, required void Function(Checked) then}) async {
    final checked = await showPackSheet(context, db, kit, code: code, counting: counting);
    if (checked == null) return false;
    if (checked.filled case final filled?) {
      final before = saved;
      saved = (
        text: filled.text,
        undo: () async {
          await filled.undo();
          await before?.undo();
        },
      );
    }
    then(checked);
    return true;
  }

  try {
    String? word;
    double? portion;
    FoodUnit? per;
    Future<Scanned?> read() async => switch (await db.packOf(code)) {
      null => null,
      (final pack, final food) => (
        pack: pack,
        food: food,
        per: pack.packUnit ?? (await db.worthUnits(except: pack.ean))[food.id] ?? per,
        word: word ?? lastPiece(await db.liveMeals(), food.name),
        portion: portion,
      ),
    };
    void keep(Checked checked) {
      word = checked.word ?? word;
      portion = checked.portion ?? portion;
      if (checked.filled != null) per = checked.per;
    }

    var counting = true;
    Scanned? known;
    try {
      counting = kcalShown(await db.prefs());
      known = await read();
    } catch (e) {
      // das Blatt „Packung“ sieht selbst noch einmal nach und sagt, wenn es nicht geht
      logCause('Packung nicht nachgesehen', e);
    }
    if (known == null || (counting && known.food.kcal100 == null)) {
      if (!context.mounted || !await check(counting: counting, then: keep)) return null;
      known = await read();
    }
    final today = await db.today();
    if (known == null || !context.mounted) return saved;
    final eaten = await showModalBottomSheet<Filled>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => EatSheet(
        db: db,
        first: known!,
        counting: counting,
        day: day,
        when: day == null || day == today
            ? null
            : day == daysBefore(today, 1)
            ? 'Gestern'
            : dateLabel(day),
        liked: liked,
        change: () async => await check(counting: counting, then: keep) ? read() : null,
      ),
    );
    return eaten ?? saved;
  } catch (e) {
    logCause('Packung nicht geladen', e);
    return saved;
  }
}

class EatSheet extends StatefulWidget {
  const EatSheet({
    super.key,
    required this.db,
    required this.first,
    required this.counting,
    this.day,
    this.when,
    this.liked,
    required this.change,
  });

  final AppDb db;
  final Scanned first;
  final bool counting;
  // null heißt heute und wird erst beim Speichern zum Tag
  final String? day;
  final String? when;
  final int? liked;
  // öffnet die Packung zum Ändern, null heißt, sie blieb, wie sie war
  final Future<Scanned?> Function() change;

  @override
  State<EatSheet> createState() => _EatSheetState();
}

class _EatSheetState extends State<EatSheet> {
  final _count = TextEditingController();
  final _weight = TextEditingController();
  final _many = TextEditingController();
  late var _on = widget.first;
  late var _word = widget.first.word ?? plainPiece;
  FoodUnit? _unit;
  // selbst getippt, dann bleibt die Zahl beim Umschalten
  bool _typed = false;
  late bool _weighing = widget.first.food.pieceG == null;
  bool _busy = false;
  bool _failed = false;
  // der zweite Tipp auf „Stimmt“ träfe sonst „Eintragen“
  bool _settling = true;
  late final Timer _settled;

  Grocery get _food => _on.food;

  FoodUnit get _measure => _on.per == FoodUnit.ml ? FoodUnit.ml : FoodUnit.g;

  double? get _packG => grams(amount: _on.pack.packAmount, unit: _on.pack.packUnit);

  @override
  void initState() {
    super.initState();
    if (!_weighing) _pick('1', FoodUnit.piece);
    _settled = Timer(const Duration(milliseconds: 400), () => _settling = false);
  }

  @override
  void dispose() {
    _settled.cancel();
    for (final field in [_count, _weight, _many]) {
      field.dispose();
    }
    super.dispose();
  }

  void _pick(String count, FoodUnit unit) {
    _count.text = count;
    _unit = unit;
    _typed = false;
  }

  double? get _eaten => switch (numberIn(_count.text)) {
    final n? when n > 0 => n,
    _ => null,
  };

  // auf Zehntel, genauer wiegt keiner
  double? get _pieceG {
    if (!_weighing) return _food.pieceG;
    if (numberIn(_weight.text) case final typed?) return typed;
    final (pack, many) = (_packG, numberIn(_many.text));
    return pack == null || many == null || many == 0 ? null : tenth(pack / many);
  }

  double? get _eatenG {
    final eaten = _eaten;
    if (eaten == null) return null;
    return switch (_unit) {
      null => null,
      FoodUnit.pack => _packG == null ? null : _packG! * eaten,
      final unit => grams(amount: eaten, unit: unit, pieceG: _pieceG),
    };
  }

  PotFact? get _fact => !widget.counting
      ? null
      : PotFact(
          parts: [PotPart(grams: _eatenG, kcal100: _food.kcal100, macros100: macrosOf(_food))],
          servings: 1,
        );

  KcalRange? get _kcal => estimate(_fact, 1, ShareKind.portion);

  bool get _asksWeight => widget.counting && _unit == FoodUnit.piece && _weighing;

  bool get _fits {
    if (_unit == null || (_eaten ?? maxGrams + 1) > maxGrams) return false;
    if ((_eatenG ?? 0) > maxGrams || (_kcal?.max ?? 0) > maxKcal) return false;
    if (!_asksWeight) return true;
    if ([_weight, _many].any((f) => f.text.trim().isNotEmpty && numberIn(f.text) == null)) return false;
    final piece = _pieceG;
    return piece == null ? _weight.text.isEmpty && _many.text.isEmpty : piece >= .1 && piece <= maxGrams;
  }

  String get _amount => switch (_unit!) {
    FoodUnit.piece => pieces(_eaten!, _word),
    final unit => amountText(_eaten, unit).replaceAll('\u00a0', ' '),
  };

  Future<void> _save() async {
    if (_busy || _settling) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    final db = widget.db;
    final name = packMeal(_food.name, _amount);
    final (kcal, piece) = (_kcal?.min.round(), _asksWeight ? _pieceG : null);
    final macros = estimateMacros(_fact, 1, ShareKind.portion);
    try {
      final undo = await db.transaction(() async {
        final unweigh = piece == null ? null : await db.setPieceG(_food.id, piece);
        final id = await db.saveMeal(
          withMacros(
            MealsCompanion(
              day: Value(widget.day ?? await db.today()),
              at: Value(widget.day == null ? DateTime.now() : null),
              name: Value(name),
              liked: Value(widget.liked),
              kcalMin: Value(kcal),
              kcalMax: Value(kcal),
            ),
            macros,
          ),
        );
        return () => db.transaction(() async {
          await db.deleteMeal(id);
          await unweigh?.call();
        });
      });
      if (mounted) closeRoute<Filled>(context, (text: 'Eingetragen: $name', undo: undo));
    } catch (e) {
      logCause('Packung nicht eingetragen', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  Future<void> _change() async {
    final now = await widget.change();
    if (now == null || !mounted) return;
    setState(() {
      if (now.food.id != _on.food.id || now.word != _on.word) _word = now.word ?? plainPiece;
      if (now.food.id != _on.food.id) {
        _weight.clear();
        _many.clear();
      }
      _on = now;
      _weighing = now.food.pieceG == null;
      if (_unit == FoodUnit.pack && _packG == null) _pick('', _measure);
      if (_unit == FoodUnit.g || _unit == FoodUnit.ml) _unit = _measure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final size = amountText(_on.pack.packAmount, _on.pack.packUnit);
    return FormSheet(
      changed: _typed || (_asksWeight && (_weight.text.isNotEmpty || _many.text.isNotEmpty)),
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _busy || !_fits ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Eintragen'),
      ),
      children: [
        Semantics(header: true, child: Text('Wie viel hast du gegessen?', style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(
          [
            [_food.name, if (size.isNotEmpty) size].join(', '),
            ?widget.when,
          ].join(' · '),
          style: soft,
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (count, unit, label) in _quick)
              PickChip(
                label,
                selected: _unit == unit && _count.text == count,
                onSelected: (_) {
                  FocusScope.of(context).unfocus();
                  setState(() => _pick(count, unit));
                },
              ),
          ],
        ),
        const Heading('Oder genau'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (unit, label) in [
              (FoodUnit.piece, _word),
              (_measure, _measure == FoodUnit.ml ? 'Milliliter' : 'Gramm'),
              if (_packG != null) (FoodUnit.pack, 'Packung'),
            ])
              PickChip(
                label,
                selected: _unit == unit,
                onSelected: (_) => setState(() {
                  if (!_typed && _unit != unit) _count.clear();
                  _unit = unit;
                }),
              ),
          ],
        ),
        const SizedBox(height: 12),
        _number(
          switch (_unit) {
            FoodUnit.piece => 'Anzahl Stück',
            FoodUnit.pack => 'Anzahl Packungen',
            FoodUnit.ml => 'Menge in Milliliter',
            _ => 'Menge in Gramm',
          },
          _count,
          _unit == FoodUnit.piece || _unit == FoodUnit.pack ? 'z. B. 1,5' : 'z. B. 250',
          (text) {
            _typed = text.isNotEmpty;
            _unit ??= _measure;
          },
        ),
        if (widget.counting) ...[if (_unit == FoodUnit.piece) ..._piece(soft), ..._worth(type, soft)],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : _change,
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.edit_rounded, size: iconSize(context)),
            label: const Text('Packung ändern'),
          ),
        ),
      ],
    );
  }

  List<(String, FoodUnit, String)> get _quick {
    final pack = _packG;
    return [
      ('1', FoodUnit.piece, pieces(1, _word)),
      ('2', FoodUnit.piece, pieces(2, _word)),
      if (pack != null) ('1', FoodUnit.pack, 'Ganze Packung'),
      for (final n in const [100, 500])
        if (pack == null || n < pack) ('$n', _measure, amountText(n.toDouble(), _measure)),
    ];
  }

  List<Widget> _piece(TextStyle soft) {
    if (!_weighing) {
      return [
        const SizedBox(height: 12),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              container: true,
              child: Text('${pieces(1, _word)} wiegt ${amountText(_food.pieceG, FoodUnit.g)}.', style: soft),
            ),
            TextButton.icon(
              onPressed: () => setState(() {
                _weight.text = plainNumber(_food.pieceG!);
                _weighing = true;
              }),
              icon: Icon(Icons.scale_rounded, size: iconSize(context)),
              label: const Text('Ändern', semanticsLabel: 'Gewicht je Stück ändern'),
            ),
          ],
        ),
      ];
    }
    final portion = _on.portion;
    return [
      const Heading('Was wiegt ein Stück?'),
      if (portion != null) ...[
        PickChip(
          '${amountText(portion, FoodUnit.g)}, laut Packung eine Portion',
          selected: _weight.text == plainNumber(portion),
          onSelected: (on) => setState(() {
            _weight.text = on ? plainNumber(portion) : '';
            _many.clear();
          }),
        ),
        const SizedBox(height: 12),
      ],
      _number('Gramm je Stück', _weight, 'In Gramm, z. B. 25', (_) => _many.clear()),
      if (_packG != null) ...[
        const Heading('Oder: Wie viele sind in der Packung?'),
        _number('Wie viele sind in der Packung?', _many, 'z. B. 6', (_) => _weight.clear()),
        if (_many.text.isNotEmpty)
          if (_pieceG case final piece?) FieldNote('Ein Stück wiegt dann ${amountText(piece, FoodUnit.g)}.'),
      ],
      const Heading('Wie heißt ein Stück?'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final word in {...pieceWords, ?_on.word})
            PickChip(word, selected: _word == word, onSelected: (_) => setState(() => _word = word)),
        ],
      ),
    ];
  }

  List<Widget> _worth(TextTheme type, TextStyle soft) {
    if (_eaten == null || _unit == null) return const [];
    if (_food.kcal100 == null) return const [FieldNote('Die Kalorien sind noch unbekannt.')];
    if (_eatenG == null) return const [FieldNote('Ohne das Gewicht bleiben die Kalorien unbekannt.')];
    final macros = rangeLine(estimateMacros(_fact, 1, ShareKind.portion));
    return [
      const SizedBox(height: 16),
      if (kcalText(_kcal) case final kcal?)
        Semantics(container: true, liveRegion: true, child: Text(kcal, style: type.headlineSmall)),
      if (macros != null)
        Semantics(
          container: true,
          child: Text(macros, style: type.bodySmall!.copyWith(color: soft.color)),
        ),
    ];
  }

  Widget _number(String label, TextEditingController field, String hint, ValueChanged<String> typed) => Semantics(
    label: label,
    child: TextField(
      controller: field,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(hintText: hint),
      onChanged: (text) => setState(() => typed(text)),
    ),
  );
}
