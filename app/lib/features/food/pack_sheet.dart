import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show Uint8List;
import 'package:material_ui/material_ui.dart';

import '../../data/ai_told.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../food/open_food.dart';
import '../../src/rust/api/food.dart';
import '../../sync/api.dart' show ImageReq, PackResp;
import '../../theme.dart';
import '../account/server_screen.dart';
import '../history/form_sheet.dart' hide AskLine;
import '../shell/ai_notice.dart';
import '../shell/ask_line.dart';
import '../shell/suggestions.dart';
import 'food.dart';
import 'kcal.dart';
import 'macros.dart';
import 'piece.dart';
import 'scan_kit.dart';
import 'worth_sheet.dart';

({String? ean, bool store}) checkCode(String digits) {
  final read = ean(digits: digits);
  return (ean: read.code, store: read.store);
}

const _hitches = {
  OffHitch.offline: 'Gerade kein Netz. Von Hand geht es trotzdem.',
  OffHitch.busy: 'Die Suche im Netz klappt gerade nicht. Von Hand geht es trotzdem.',
  OffHitch.garbled: 'Die Suche im Netz klappt gerade nicht. Von Hand geht es trotzdem.',
};

const _sent = [
  'Das Foto geht verkleinert und ohne Ort und Zeit an deinen Server. Der fragt damit Claude, eine KI der Firma '
      'Anthropic. Sonst geht nichts mit.',
  'Kriegich und dein Server heben das Foto nicht auf. Anthropic löscht es nach eigenen Angaben nach spätestens '
      '30 Tagen, in Ausnahmen später.',
  'Am besten ist die Tabelle mit den Nährwerten groß und scharf im Bild.',
];

// filled fehlt, wenn schon alles stimmte; der Rest hat in der Datenbank keinen Platz
typedef Checked = ({Filled? filled, FoodUnit? per, String? word, double? portion});

// ohne spot und part geht es nur um die Packung, nicht um eine Zutat
Future<Checked?> showPackSheet(
  BuildContext context,
  AppDb db,
  ScanKit kit, {
  required String code,
  FoodSpot? spot,
  PotItem? part,
  bool counting = true,
}) => showModalBottomSheet<Checked>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => PackSheet(db: db, kit: kit, code: code, spot: spot, part: part, counting: counting),
);

class PackSheet extends StatefulWidget {
  const PackSheet({
    super.key,
    required this.db,
    required this.kit,
    required this.code,
    this.spot,
    this.part,
    this.counting = true,
  });

  final AppDb db;
  final ScanKit kit;
  final String code;
  final FoodSpot? spot;
  final PotItem? part;
  // Kalorien aus: Nährwerte stehen nirgends
  final bool counting;

  @override
  State<PackSheet> createState() => _PackSheetState();
}

class _PackSheetState extends State<PackSheet> {
  final _name = TextEditingController();
  final _kcal = TextEditingController();
  final _grams = [for (var i = 0; i < 3; i++) TextEditingController()];
  final _amount = TextEditingController();
  // Einheit der Packungsgröße, null heißt noch unbekannt und zählt als g
  FoodUnit? _unit;
  // Einheit der Nährwerte, null nur, solange keine dastehen
  FoodUnit? _per;
  // die Einheit kam mit den Nährwerten, sie ist nicht bloß angenommen
  bool _perKnown = false;
  List<Grocery> _foods = const [];
  Map<String, FoodUnit> _worthUnits = const {};
  Set<String> _shared = const {};
  // was unter der Nummer schon gespeichert ist, dafür braucht es kein Netz
  (Barcode, Grocery)? _saved;
  Packed? _found;
  // warum das Nachsehen nicht ging
  String? _hitch;
  // so standen die Felder da, bevor jemand etwas geändert hat
  String _givenName = '';
  String _givenKcal = '';
  String _givenGrams = _noGrams;
  (String, FoodUnit) _givenSize = ('', FoodUnit.g);
  Macros _had = const Macros();
  bool _looking = true;
  // die gespeicherte Nummer soll zu einem anderen Lebensmittel
  bool _moving = false;
  bool _busy = false;
  bool _failed = false;
  bool _signedIn = false;
  // es fehlt etwas; danach bleibt der Knopf, sonst spränge das Blatt beim Tippen
  bool _photoHelps = false;
  // noch nicht angekommen, geht beim nächsten Tipp noch einmal hinaus
  Uint8List? _photo;
  bool _read = false;
  // was ohne Tabelle geschätzt ist, bis Mika es ändert
  final _guessed = <TextEditingController>{};
  double? _pieceG;
  // zu welchen Nährwerten das Gewicht vom Foto gehört
  FoodUnit? _pieceUnit;
  String? _word;

  static const _noGrams = '\n\n';

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void dispose() {
    for (final field in [_name, _kcal, ..._grams, _amount]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _look() async {
    setState(() {
      _looking = true;
      _hitch = null;
    });
    String? hitch;
    try {
      _foods = await db.liveGroceries();
      _worthUnits = await db.worthUnits(except: widget.code);
      _shared = await db.foodsPacked(except: widget.code);
      _saved = await db.packOf(widget.code);
      _signedIn = await widget.kit.plates?.account.signedIn() ?? false;
      if (_saved == null) _found = await widget.kit.web.look(widget.code);
    } on OffError catch (e) {
      hitch = _hitches[e.hitch];
    } catch (e) {
      logCause('Nummer nicht nachgesehen', e);
      hitch = 'Nachsehen klappt gerade nicht. Von Hand geht es trotzdem.';
    }
    if (!mounted) return;
    if (_name.text.isEmpty) _name.text = _givenName = _saved?.$2.name ?? _found?.name ?? '';
    final (amount, unit) = switch (_saved) {
      (final pack, _) => (pack.packAmount, pack.packUnit),
      null => (_found?.amount, _found?.unit),
    };
    // ohne Angabe gilt je 100 g; beim zweiten Nachsehen kann schon ein Foto in ml dastehen
    final per = _saved == null ? unit ?? FoodUnit.g : _savedPer;
    if ((_per ?? per) == per) {
      final before = (_kcal.text, _typedGrams);
      if (_kcalFound case final kcal100? when _kcal.text.isEmpty) _kcal.text = _givenKcal = plainNumber(kcal100);
      _fillGrams(_gramsFound);
      if (before != (_kcal.text, _typedGrams)) {
        _per = per;
        _perKnown = switch (_saved) {
          null => unit != null,
          (_, final food) => unit == null && _worthUnits[food.id] != null,
        };
      }
      if (_amount.text.isEmpty && amount != null) {
        _givenSize = (_amount.text = plainNumber(amount), _unit = per);
      }
      _settle();
    }
    setState(() {
      _photoHelps |=
          _name.text.trim().isEmpty ||
          (widget.counting && [_kcal, ..._grams].any((field) => field.text.trim().isEmpty));
      _looking = false;
      _hitch = hitch;
    });
    if (_saved case (_, final food) when food.source == KcalSource.off && macrosOf(food) == const Macros()) {
      await _lookMore(food);
    }
  }

  // vor Fassung 13 gescannt; ohne Netz bleibt es bei dem, was da ist
  Future<void> _lookMore(Grocery food) async {
    try {
      final found = await widget.kit.web.look(widget.code);
      if (mounted && found != null && found.kcal100 == food.kcal100) {
        setState(() {
          _fillGrams(found.macros100);
          _settle();
        });
      }
    } on OffError catch (_) {
      return;
    }
  }

  void _fillGrams(Macros found) {
    if (_typedGrams != _noGrams) return;
    for (final (i, grams) in gramsOf(found).indexed) {
      _grams[i].text = shownGrams(grams);
    }
    _givenGrams = _typedGrams;
    _had = found;
  }

  String get _typedGrams => [for (final field in _grams) field.text].join('\n');

  Macros get _gramsFound => switch (_saved) {
    (_, final food) => macrosOf(food),
    null => _found?.macros100 ?? const Macros(),
  };

  bool get _standing => [_kcal, ..._grams].any((field) => field.text.trim().isNotEmpty);

  void _settle() {
    _per = _standing ? _per ?? _unit ?? FoodUnit.g : null;
    _perKnown &= _standing;
    if (_per != null && _per != _pieceUnit) _pieceG = null;
  }

  Widget _turnPer(FoodUnit unit) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: () => setState(() {
        _per = unit;
        if (_amount.text.trim().isEmpty) _unit = unit;
        _settle();
      }),
      style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
      icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
      label: Text('Nährwerte gelten je ${amountText(100, unit)}'),
    ),
  );

  // ohne eigene Größe verrät eine andere Packung desselben Lebensmittels die Einheit
  FoodUnit get _savedPer => _saved!.$1.packUnit ?? _worthUnits[_saved!.$2.id] ?? FoodUnit.g;

  // das gespeicherte Gewicht gehört zur anderen Einheit
  bool get _pieceOff => _saved != null && _per != null && _per != _savedPer;

  FoodUnit get _worthUnit => _per ?? _unit ?? FoodUnit.g;

  // 900 ml und Werte je 100 g ergäben zusammen eine falsche Zahl
  bool get _mixed => _amount.text.trim().isNotEmpty && _worthUnit != (_unit ?? FoodUnit.g);

  (double?, FoodUnit?) get _size => switch (numberIn(_amount.text)) {
    final amount? when amount > 0 && !_mixed => (amount, _unit ?? FoodUnit.g),
    _ => (null, null),
  };

  bool get _sameSize => _amount.text == _givenSize.$1 && (_amount.text.isEmpty || _unit == _givenSize.$2);

  double? get _kcalFound => _saved?.$2.kcal100 ?? _found?.kcal100;

  // die Gramm, die schon dastehen, etwa abgetropft
  bool _keepGrams = false;

  // „1 Packung“ hat sonst keine Gramm; null, wenn schon dasselbe dasteht
  double? get _packGrams {
    final (amount, unit) = _size;
    final part = widget.part;
    final packs = part?.amount;
    if (part?.unit != FoodUnit.pack || packs == null || amount == null || _clash != null) return null;
    final one = grams(amount: amount, unit: unit);
    if (one == null) return null;
    final was = part!.grams;
    return was != null && plainNumber(was) == plainNumber(one * packs) ? null : one * packs;
  }

  // nichts geändert, die Packung stimmt so, wie sie ist
  bool get _asFound =>
      (_saved != null || (_found?.name.isNotEmpty ?? false)) &&
      !_moving &&
      _pieceG == null &&
      _sameSize &&
      _name.text.trim() == (_saved?.$2.name ?? _found!.name) &&
      _kcal.text == (_kcalFound == null ? '' : plainNumber(_kcalFound!)) &&
      _typedGrams == gramsOf(_gramsFound).map(shownGrams).join('\n');

  // so wählt auch savePack
  Grocery? get _same => switch (_saved) {
    (_, final food) when sameFood(food.name, _name.text) => food,
    _ => _foods.where((g) => sameFood(g.name, _name.text)).lastOrNull,
  };

  // unter dem Namen gibt es schon Nährwerte in der anderen Einheit, savePack und movePack lassen die Größe dann weg
  FoodUnit? get _clash {
    final there = _worthUnits[_same?.id];
    final here = _moving ? _saved!.$1.packUnit : _size.$2;
    final keeps = _moving || !widget.counting || _kcal.text.trim().isEmpty && _givenKcal.isEmpty;
    return _same?.kcal100 != null && keeps && here != null && there != here ? there : null;
  }

  // die Nährwerte gehören dem Lebensmittel, seine anderen Packungen rechneten danach falsch
  FoodUnit? get _strange {
    final there = _worthUnits[_same?.id];
    // „Stimmt“ bei einer gespeicherten Packung schreibt keine Nährwerte
    final writes = widget.counting && !_moving && _standing && !(_saved != null && _asFound);
    return writes && there != null && there != _worthUnit ? there : null;
  }

  // was gespeichert war, hat Mika geleert
  bool get _emptied =>
      widget.counting &&
      !_moving &&
      _givenKcal.isNotEmpty &&
      _kcal.text.trim().isEmpty &&
      _saved != null &&
      _same?.id == _saved!.$2.id;

  bool get _robs => _emptied && _shared.contains(_same?.id);

  // das Gewicht vom Foto, wenn es beim Speichern mitgeht
  double? get _newPiece {
    final there = _worthUnits[_same?.id] ?? _worthUnit;
    if (_moving || there != (_pieceUnit ?? there)) return null;
    return _same?.pieceG == null || _outdated ? _pieceG : null;
  }

  bool get _outdated => _pieceOff && _same?.id == _saved!.$2.id;

  bool get _tooMuch => (numberIn(_kcal.text) ?? 0) > maxKcal100;

  bool get _fits =>
      _name.text.trim().isNotEmpty &&
      !_tooMuch &&
      _strange == null &&
      !_robs &&
      (_amount.text.trim().isEmpty ||
          switch (numberIn(_amount.text)) {
            final amount? => amount > 0 && amount <= maxGrams,
            null => false,
          }) &&
      (_kcal.text.trim().isEmpty || numberIn(_kcal.text) != null) &&
      readable(_grams, most: maxMacro100) &&
      !tooManyIn(_grams);

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    final name = _name.text.trim();
    try {
      final undo = await _write(name);
      if (!mounted) return;
      closeRoute<Checked>(context, (
        filled: undo == null ? null : (text: 'Gespeichert: $name', undo: undo),
        per: _moving ? null : _per,
        word: _word,
        portion: _found?.portion,
      ));
    } catch (e) {
      logCause('Packung nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  // null heißt, es gab nichts zu speichern
  Future<Future<void> Function()?> _write(String name) async {
    final weight = _packGrams == null || _keepGrams ? const Value<double?>.absent() : Value(_packGrams);
    if (_moving) return db.movePack(widget.code, name, spot: widget.spot, grams: weight);
    if (_saved case (_, final food) when _asFound) {
      final spot = widget.spot;
      return spot == null ? null : db.fillSpot(spot, groceryId: food.id, grams: weight);
    }
    // Kalorien aus: niemand hat die Nährwerte gesehen, was schon bekannt ist, bleibt
    final there = _worthUnits[_same?.id] ?? _worthUnit;
    final blind = !widget.counting && (_same?.kcal100 != null || there != _worthUnit);
    final kcal100 = blind ? null : numberIn(_kcal.text);
    final (amount, unit) = _size;
    return db.savePack(
      widget.code,
      name: name,
      groceryId: _same?.id,
      kcal100: kcal100,
      hadKcal: !blind && _emptied,
      macros: blind ? const Macros() : gramsFrom(_grams),
      had: blind ? const Macros() : _had,
      source: kcal100 == _kcalFound && _typedGrams == _givenGrams
          ? _saved?.$2.source ?? KcalSource.off
          : KcalSource.own,
      amount: amount,
      unit: unit,
      // nur die Einheit vertippt: die gespeicherte Größe bleibt
      hadAmount: _givenSize.$1.isNotEmpty && !(_mixed && _givenSize == (_amount.text, _per)),
      pieceG: _outdated || _newPiece != null ? Value(_newPiece) : const Value.absent(),
      spot: widget.spot,
      grams: weight,
    );
  }

  void _typedInto(TextEditingController field) => setState(() {
    _guessed.remove(field);
    _settle();
  });

  Future<bool> _agreed(BuildContext context) async {
    if (await db.told(AiTold.pack)) return context.mounted;
    if (!context.mounted || await showSent(context, _sent) == null) return false;
    await db.noteTold(AiTold.pack);
    return context.mounted;
  }

  Future<bool> _shoot() async {
    // kleine Schrift in der Tabelle, 1024 reicht dafür nicht immer
    _photo ??= await widget.kit.plates!.photos.shoot(context, title: 'Packung fotografieren', side: 1568);
    return _photo != null;
  }

  Future<PackResp> _ask(Future<void> stop) async {
    var stopped = false;
    unawaited(stop.then((_) => stopped = true));
    try {
      final seen = await widget.kit.plates!.account.pack(ImageReq(image: base64Encode(_photo!)), stop: stop);
      _photo = null;
      return seen;
    } catch (e) {
      if (stopped || photoSpent(e)) _photo = null;
      if (mounted) setState(() {});
      rethrow;
    }
  }

  // füllt nur, was leer ist; Geschätztes weicht der Tabelle, und g und ml mischen sich nie
  String _fill(PackResp seen) {
    final told = <String>[];
    bool put(TextEditingController field, String text, String what) {
      if (text.isEmpty || field.text.trim().isNotEmpty) return false;
      field.text = text;
      told.add(what);
      return true;
    }

    final worths = [seen.kcal100, seen.protein100, seen.fat100, seen.carbs100];
    final unit = switch (seen.packUnit) {
      'g' => FoodUnit.g,
      'ml' => FoodUnit.ml,
      _ => null,
    };
    // Größe geleert oder nicht genommen, weil sie nicht zu den Nährwerten passt
    var sizeOff = false;
    // Nährwerte nicht genommen, weil hier welche in der anderen Einheit stehen
    var worthOff = false;

    setState(() {
      _read = true;
      if (seen.table) {
        for (final field in _guessed) {
          field.clear();
        }
        _guessed.clear();
        _settle();
      }
      final name = (seen.name ?? '').trim().characters.take(80).toString();
      put(_name, name, name);
      bool fits(FoodUnit? there) => unit == null || there == null || unit == there;
      var took = false;
      if (widget.counting) {
        for (final (i, worth) in worths.indexed) {
          final field = i == 0 ? _kcal : _grams[i - 1];
          if (worth == null || field.text.trim().isNotEmpty) continue;
          if (!took && !fits(_per)) {
            worthOff = seen.table;
            break;
          }
          put(field, plainNumber(worth), i == 0 ? per100(worth, unit ?? _worthUnit) : macroNames[i - 1]);
          took = true;
          if (!seen.table) _guessed.add(field);
        }
      }
      if (took) {
        if (!fits(_unit)) {
          sizeOff = _amount.text.trim().isNotEmpty;
          _amount.clear();
          _pieceG = null;
        }
        _unit = unit ?? _unit;
        _settle();
        _perKnown |= seen.table && unit != null;
      }
      if (seen.packAmount case final amount? when _amount.text.trim().isEmpty) {
        sizeOff = !fits(_per);
        if (!sizeOff) {
          _unit = unit ?? _worthUnit;
          put(_amount, plainNumber(amount), 'Packung ${amountText(amount, _unit)}');
        }
      }
      if (seen.pieceWord case final word? when severalOf(word) != null) _word ??= word;
      if (seen.pieceG case final grams?
          when fits(_per) && fits(_unit) && _pieceG == null && (_pieceOff || _saved?.$2.pieceG == null)) {
        _unit ??= unit;
        _pieceG = grams;
        _pieceUnit = unit ?? _worthUnit;
        if (_newPiece != null) told.add('Gewicht je Stück');
      }
    });
    final open = widget.counting && _kcal.text.trim().isEmpty;
    // nur Werte für das zubereitete Essen, oder je Portion ohne Gewicht
    final bare = open && seen.table && worths.nonNulls.isEmpty;
    return [
      if (told.isNotEmpty)
        'Vom Foto: ${told.join(', ')}.'
      else if (!bare && !sizeOff && !worthOff)
        'Auf dem Foto stand nichts, was noch fehlt.',
      if (_name.text.trim().isEmpty) 'Der Name fehlt noch, er steht meist vorn.',
      if (bare)
        'Nährwerte für das Produkt selbst stehen nicht drauf. Du kannst sie selbst eintragen.'
      else if (open && !worthOff)
        'Die Kalorien fehlen noch, sie stehen meist hinten.',
      if (worthOff)
        'Das Foto nennt die Nährwerte je ${amountText(100, unit)}, hier stehen sie je ${amountText(100, _per)}. '
            'Übernommen ist davon nichts. Soll das Foto gelten, leer die Nährwerte hier und mach noch ein Foto.'
      else if (sizeOff)
        _resize,
    ].join(' ');
  }

  String get _resize {
    final word = _worthUnit == FoodUnit.ml ? 'Milliliter' : 'Gramm';
    return widget.counting
        ? 'Die Nährwerte gelten je ${amountText(100, _worthUnit)}. Trag die Packungsgröße deshalb in $word ein.'
        : 'Diese Packung zählt in $word. Trag die Größe deshalb auch in $word ein.';
  }

  Future<void> _signIn() async {
    final account = widget.kit.plates!.account;
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ServerScreen(account, foodOn: true)));
    final signedIn = await account.signedIn();
    if (mounted) setState(() => _signedIn = signedIn);
  }

  List<Widget> _fromPhoto() {
    if (!_photoHelps || _moving) return const [];
    final label = widget.counting ? 'Nährwerte fotografieren' : 'Packung fotografieren';
    if (widget.kit.plates == null) {
      return const [FieldNote('Vom Foto lesen geht nur mit deinem eigenen Server.')];
    }
    if (!_signedIn) {
      return [
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _busy ? null : _signIn,
            icon: Icon(Icons.photo_camera_rounded, size: iconSize(context)),
            label: Text(label),
          ),
        ),
        const FieldNote('Dafür musst du dich an deinem Server anmelden.'),
      ];
    }
    return [
      const SizedBox(height: 12),
      AskLine<PackResp>(
        key: const ValueKey('packungsfoto'),
        agreed: _agreed,
        first: _shoot,
        label: _photo != null
            ? 'Foto noch mal schicken'
            : _read
            ? 'Noch ein Foto'
            : label,
        icon: Icons.photo_camera_rounded,
        waiting: 'Kriegich liest die Packung …',
        unreadable: 'Auf dem Foto war keine Packung zu erkennen. Versuch es mit einem anderen.',
        ask: _ask,
        onFound: _fill,
      ),
    ];
  }

  String get _says {
    if (_looking) return 'Schaut die Nummer nach …';
    if (_read) return 'Vergleich es kurz mit der Packung.';
    if (_hitch case final hitch?) return hitch;
    if (_moving) return 'Wozu gehört diese Packung?';
    final name = _saved?.$2.name ?? _found?.name ?? '';
    if (name.isEmpty) return 'Den kenne ich nicht. Wie heißt es?';
    final (amount, unit) = switch (_saved) {
      (final pack, _) => (pack.packAmount, pack.packUnit),
      null => (_found?.amount, _found?.unit),
    };
    final kcal100 = widget.counting ? _kcalFound : null;
    final facts = [
      name,
      if (amount != null) amountText(amount, unit),
      if (kcal100 != null) per100(kcal100, unit ?? FoodUnit.g),
    ].join(', ');
    return kcal100 == null && widget.counting
        ? '$facts. Kalorien stehen dort keine. Stimmt das?'
        : '$facts. Stimmt das?';
  }

  List<String> get _names {
    final names = <String>[];
    void offer(String name) {
      if (name.isNotEmpty && !names.any((n) => sameFood(n, name))) names.add(name);
    }

    final part = widget.part?.name ?? '';
    if (_moving) {
      offer(part);
      for (final g in _foods.reversed) {
        if (g.kind == GroceryKind.food && g.id != _saved!.$2.id && names.length < 8) offer(g.name);
      }
    } else {
      if (_found case final found? when found.name.isNotEmpty) {
        offer(found.name);
        // Sorten einer Sache brauchen eigene Namen, die Marke unterscheidet sie
        offer('${found.name} ${found.brand}'.trim());
      }
      if (_saved case (_, final food)) offer(food.name);
      offer(part);
    }
    return names;
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final was = _same?.kcal100;
    final typed = numberIn(_kcal.text);
    // beim bekannten Lebensmittel derselben Nummer ist eine neue Zahl gewollt
    final other =
        widget.counting &&
        !_moving &&
        _strange == null &&
        was != null &&
        typed != null &&
        was != typed &&
        _same?.id != _saved?.$2.id;
    final of = _worthUnit == FoodUnit.ml ? 'je 100 Milliliter' : 'je 100 Gramm';
    return FormSheet(
      changed:
          _name.text.trim() != _givenName ||
          _kcal.text != _givenKcal ||
          _typedGrams != _givenGrams ||
          !_sameSize ||
          _pieceG != null,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _looking || _busy || !_fits ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: Text(_asFound && !other ? 'Stimmt' : 'Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text('Packung', style: type.headlineSmall)),
        const SizedBox(height: 8),
        Semantics(container: true, liveRegion: true, child: Text(_says, style: _looking ? soft : type.bodyLarge)),
        if (_packGrams case final weight? when !_looking) ..._weighed(weight, widget.part!, soft),
        if (_hitch != null) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _looking ? null : _look,
              icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
              label: const Text('Noch mal versuchen'),
            ),
          ),
        ],
        ..._fromPhoto(),
        if (_newPiece case final grams?)
          FieldNote('${pieces(1, _word ?? plainPiece)} wiegt ${amountText(grams, FoodUnit.g)}.'),
        if (!_looking) ...[
          const Heading('Name'),
          FillChips(names: _names, text: _name, onPicked: () => setState(() {})),
          Semantics(
            label: 'Name des Lebensmittels',
            child: TextField(
              controller: _name,
              maxLength: 80,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(hintText: 'z. B. Hackfleisch gemischt', counterText: ''),
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (other)
            FieldNote(
              '„${_name.text.trim()}“ hat bisher ${per100(was, _worthUnits[_same!.id] ?? FoodUnit.g)}. '
              'Für eine andere Sorte nimm einen anderen Namen.',
            ),
          if (_strange case final there?) ...[
            FieldNote(
              '„${_name.text.trim()}“ zählt je ${amountText(100, there)}, hier stehen Werte je '
              '${amountText(100, _worthUnit)}. Nimm für diese Packung einen anderen Namen.',
            ),
            if (!_perKnown) _turnPer(there),
          ],
          if (_robs)
            FieldNote(
              '„${_name.text.trim()}“ hat noch andere Packungen, ohne Kalorien wären sie auch dort weg. '
              'Nimm für diese Packung einen anderen Namen.',
            ),
          if (_clash case final there?)
            FieldNote(
              '„${_name.text.trim()}“ zählt je ${amountText(100, there)}, diese Packung in '
              '${there == FoodUnit.ml ? 'Gramm' : 'Milliliter'}. Ihre Größe wird deshalb nicht gespeichert. '
              'Für eine andere Sorte nimm einen anderen Namen.',
            ),
          if (_saved != null && !_moving)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() {
                  _moving = true;
                  _givenName = '';
                  _name.clear();
                }),
                style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
                label: const Text('Gehört zu etwas anderem'),
              ),
            ),
          if (!_moving && widget.counting) ...[
            Heading('kcal je ${amountText(100, _worthUnit)}'),
            KcalField(controller: _kcal, of: of, onChanged: () => _typedInto(_kcal)),
            if (_tooMuch) FieldNote(tooMuch(_worthUnit)),
            if (_guessed.isNotEmpty) const FieldNote('Geschätzt, eine Tabelle war nicht zu sehen.'),
            Heading(macrosHeading(_worthUnit)),
            MacroFields(fields: _grams, of: of, onChanged: (i) => _typedInto(_grams[i])),
            if (tooManyIn(_grams)) const FieldNote(tooManyGrams),
          ],
          if (!_moving) ...[
            const Heading('Ganze Packung, freiwillig'),
            Semantics(
              label: 'Menge in der ganzen Packung',
              child: TextField(
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(hintText: 'z. B. 150'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (unit, word) in const [(FoodUnit.g, 'Gramm'), (FoodUnit.ml, 'Milliliter')])
                  PickChip(
                    word,
                    selected: (_unit ?? FoodUnit.g) == unit,
                    onSelected: (_) => setState(() => _unit = unit),
                  ),
              ],
            ),
            if (_mixed) ...[
              FieldNote(_resize),
              if (widget.counting && _worthUnits[_same?.id] == _worthUnit)
                const FieldNote('Ist es eine andere Sorte, nimm einen anderen Namen.')
              else if (widget.counting && _perKnown)
                const FieldNote('Stimmt das nicht, leer die Nährwerte und trag sie neu ein.')
              else if (widget.counting && _strange == null)
                _turnPer(_unit ?? FoodUnit.g),
            ],
          ],
        ],
      ],
    );
  }

  List<Widget> _weighed(double weight, PotItem part, TextStyle soft) {
    final was = part.grams;
    final pack = amountText(part.amount, part.unit);
    final (fresh, old) = (amountText(weight, FoodUnit.g), amountText(was, FoodUnit.g));
    return [
      const SizedBox(height: 4),
      Semantics(
        liveRegion: true,
        child: Text(
          was == null
              ? '$pack zählt dann als $fresh.'
              : _keepGrams
              ? '$pack zählt weiter als $old.'
              : '$pack zählt dann als $fresh statt $old.',
          style: soft,
        ),
      ),
      if (was != null) ...[
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _busy ? null : () => setState(() => _keepGrams = !_keepGrams),
            icon: Icon(Icons.scale_rounded, size: iconSize(context)),
            label: Text(_keepGrams ? '$fresh nehmen' : '$old behalten'),
          ),
        ),
      ],
    ];
  }
}
