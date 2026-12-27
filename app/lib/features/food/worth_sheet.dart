import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart' show SilentHint;
import 'food.dart';
import 'kcal.dart';
import 'macros.dart';
import 'pack_sheet.dart';
import 'scan_kit.dart';
import 'scan_screen.dart';

typedef Filled = ({String text, Future<void> Function() undo});

String tooMuch(FoodUnit unit) =>
    'Mehr als 900 kcal je ${amountText(100, unit)} hat kein Essen. Steht auf der Packung vielleicht kJ?';

// was einer Zutat zu ihren Kalorien fehlt; label ist die Zeile, wie sie im Rezept oder Topf steht
Future<void> fillWorth(
  BuildContext context,
  AppDb db, {
  required FoodSpot spot,
  required PotItem part,
  required String label,
  ScanKit? scan,
}) async {
  final Grocery? food;
  final FoodUnit unit;
  try {
    food = (await db.liveGroceries()).where((g) => g.id == part.groceryId).firstOrNull;
    unit = food == null ? FoodUnit.g : (await db.worthUnits())[food.id] ?? FoodUnit.g;
  } catch (e) {
    logCause('Lebensmittel nicht geladen', e);
    if (context.mounted) snack(context, notSaved);
    return;
  }
  if (!context.mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
  final filled = await showModalBottomSheet<Filled>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => WorthSheet(db: db, spot: spot, part: part, label: label, food: food, unit: unit, scan: scan),
  );
  if (filled != null && context.mounted) snack(context, filled.text, undo: filled.undo);
}

class WorthSheet extends StatefulWidget {
  const WorthSheet({
    super.key,
    required this.db,
    required this.spot,
    required this.part,
    required this.label,
    this.food,
    this.unit = FoodUnit.g,
    this.scan,
  });

  final AppDb db;
  final FoodSpot spot;
  final PotItem part;
  final String label;
  // null, solange es zu der Zutat noch keins gibt
  final Grocery? food;
  // für seine Nährwerte, sie gelten je 100 g oder je 100 ml
  final FoodUnit unit;
  final ScanKit? scan;

  @override
  State<WorthSheet> createState() => _WorthSheetState();
}

class _WorthSheetState extends State<WorthSheet> {
  late final _search = TextEditingController(text: widget.part.name);
  late final _kcal = TextEditingController(text: _shown(widget.part.kcal100));
  // bei „3 Eier“ das Gewicht von einem, sonst das der ganzen Zutat
  late final _weight = TextEditingController(text: _shown(_piece ? widget.food?.pieceG : widget.part.grams));
  late final _grams = [
    for (final grams in gramsOf(widget.part.macros100)) TextEditingController(text: shownGrams(grams)),
  ];
  late final (String, String) _start;
  late final String _startGrams;
  FoodHit? _hit;
  bool _own = false;
  bool _busy = false;
  bool _failed = false;

  bool get _piece => widget.part.unit == FoodUnit.piece;

  @override
  void initState() {
    super.initState();
    _start = (_kcal.text, _weight.text);
    _startGrams = _typedGrams;
  }

  static String _shown(double? n) => n == null || n == 0 ? '' : plainNumber(n);

  @override
  void dispose() {
    for (final field in [_search, _kcal, _weight, ..._grams]) {
      field.dispose();
    }
    super.dispose();
  }

  // null heißt: hier wurde nichts Neues gewählt
  double? get _worth => _hit?.kcal100 ?? (_own && _kcal.text != _start.$1 ? numberIn(_kcal.text) : null);

  String get _typedGrams => [for (final field in _grams) field.text].join('\n');

  bool get _gramsChanged => _own && _typedGrams != _startGrams;

  // im Topf ist eine Sorte mit anderen Kalorien, als das Lebensmittel jetzt hat
  String? get _onlyPot {
    final food = widget.food;
    if (food == null || widget.spot is! PotSpot || !_gramsChanged || _worth != null) return null;
    if (food.kcal100 == widget.part.kcal100) return null;
    return [
      'Gilt nur für diesen Topf.',
      if (food.kcal100 case final kcal100?) 'Das Lebensmittel hat inzwischen ${per100(kcal100, widget.unit)}.',
    ].join(' ');
  }

  bool get _tooMuch => _own && (numberIn(_kcal.text) ?? 0) > maxKcal100;

  bool get _weightChanged => _weight.text != _start.$2;

  bool get _fits {
    if (_own && (!readable(_grams, most: maxMacro100) || tooManyIn(_grams))) return false;
    if (_tooMuch || (_own && _kcal.text.trim().isNotEmpty && numberIn(_kcal.text) == null)) return false;
    if (_weight.text.trim().isEmpty) return true;
    final weight = numberIn(_weight.text);
    return weight != null && weight >= .1 && weight <= maxGrams;
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    final (worth, weight) = (_worth, numberIn(_weight.text));
    // ohne Kalorien ist die Menge egal, etwa bei Salz
    final none = worth == 0 && widget.part.grams == null && weight == null;
    final grams = none
        ? const Value<double?>(0)
        : _weightChanged
        ? Value(_piece ? null : weight)
        : const Value<double?>.absent();
    final piece = _piece && _weightChanged ? Value(weight) : const Value<double?>.absent();
    try {
      final rated = worth != null || _gramsChanged;
      final undo = !rated && !piece.present
          ? await widget.db.fillSpot(widget.spot, grams: grams)
          : await widget.db.pickKcal(
              widget.spot,
              kcal100: Value.absentIfNull(worth),
              macros: rated ? _hit?.macros100 ?? gramsFrom(_grams) : null,
              source: rated ? Value(_hit == null ? KcalSource.own : KcalSource.bls) : const Value.absent(),
              sourceKey: rated ? Value(_hit?.key) : const Value.absent(),
              pieceG: piece,
              grams: grams,
            );
      _close((text: 'Gespeichert: ${widget.part.name}', undo: undo));
    } catch (e) {
      logCause('Nährwert nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  void _close(Filled filled) {
    if (mounted) closeRoute(context, filled);
  }

  Future<void> _scan(ScanKit kit) async {
    if (_busy) return;
    setState(() => _busy = true);
    final code = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => ScanScreen(check: checkCode, waker: kit.waker, scanner: kit.scanner),
      ),
    );
    if (!mounted) return;
    final checked = code == null
        ? null
        : await showPackSheet(context, widget.db, kit, code: code, spot: widget.spot, part: widget.part);
    if (!mounted) return;
    setState(() => _busy = false);
    if (checked?.filled case final filled?) _close(filled);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: p.inkSoft);
    final part = widget.part;
    final of = widget.unit == FoodUnit.ml ? 'je 100 Milliliter' : 'je 100 Gramm';
    final hits = _search.text.trim().isEmpty ? const <FoodHit>[] : foodSearch(text: _search.text);
    return FormSheet(
      changed: _hit != null || _weightChanged || _gramsChanged || (_own && _kcal.text != _start.$1),
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _busy || !_fits || (_worth == null && !_weightChanged && !_gramsChanged) ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text(widget.label, style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(switch (part.kcal100) {
          null => 'Was davon passt am besten? Gilt danach in jedem Gericht.',
          final kcal100 => 'Bisher ${per100(kcal100, widget.unit)}. Eine neue Wahl gilt in jedem Gericht.',
        }, style: soft),
        const SizedBox(height: 16),
        Semantics(
          label: 'Lebensmittel suchen',
          child: TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(hint: SilentHint('Lebensmittel suchen')),
            onChanged: (_) => setState(() => _hit = null),
          ),
        ),
        const SizedBox(height: 8),
        if (hits.isEmpty)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('Dazu finde ich nichts.', style: type.bodyLarge),
            ),
          ),
        for (final hit in hits)
          _HitRow(
            key: ValueKey('treffer-${hit.key}'),
            hit: hit,
            on: _hit?.key == hit.key,
            onTap: () {
              FocusScope.of(context).unfocus();
              setState(() {
                _hit = _hit?.key == hit.key ? null : hit;
                _own = false;
              });
            },
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (widget.scan case final kit?)
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _scan(kit),
                icon: Icon(Icons.qr_code_scanner_rounded, size: iconSize(context)),
                label: const Text('Scannen'),
              ),
            if (!_own)
              OutlinedButton.icon(
                onPressed: () => setState(() {
                  _own = true;
                  _hit = null;
                }),
                icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                label: const Text('Selbst eintragen'),
              ),
          ],
        ),
        if (_own) ...[
          Heading('kcal je ${amountText(100, widget.unit)}'),
          // mit dem Zeiger darin rollt es ins Bild, bei großer Schrift läge es sonst unter dem Rand
          KcalField(controller: _kcal, of: of, autofocus: true, onChanged: () => setState(() {})),
          if (_tooMuch) FieldNote(tooMuch(widget.unit)),
          Heading(macrosHeading(widget.unit)),
          MacroFields(fields: _grams, of: of, onChanged: (_) => setState(() {})),
          if (tooManyIn(_grams)) const FieldNote(tooManyGrams),
          if (_onlyPot case final why?) FieldNote(why),
        ],
        Heading(_piece ? 'Gramm je Stück' : 'Gramm insgesamt'),
        Semantics(
          label: _piece ? 'Gramm je Stück' : 'Gramm insgesamt',
          child: TextField(
            controller: _weight,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(hintText: _piece ? 'z. B. 60' : 'z. B. 250'),
            onChanged: (_) => setState(() {}),
          ),
        ),
      ],
    );
  }
}

class KcalField extends StatelessWidget {
  const KcalField({
    super.key,
    required this.controller,
    this.of = 'je 100 Gramm',
    this.autofocus = false,
    required this.onChanged,
  });

  final TextEditingController controller;
  // für TalkBack
  final String of;
  final bool autofocus;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Kilokalorien $of',
    child: TextField(
      controller: controller,
      autofocus: autofocus,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.done,
      decoration: const InputDecoration(hintText: 'z. B. 230'),
      onChanged: (_) => onChanged(),
    ),
  );
}

class FieldNote extends StatelessWidget {
  const FieldNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    // ohne eigenen Knoten landet der Satz im Textfeld daneben
    child: Semantics(
      container: true,
      liveRegion: true,
      child: Text(text, style: Theme.of(context).textTheme.bodyLarge),
    ),
  );
}

class _HitRow extends StatelessWidget {
  const _HitRow({super.key, required this.hit, required this.on, required this.onTap});

  final FoodHit hit;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: on,
        child: InkWell(
          onTap: onTap,
          borderRadius: cardRadius,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Icon(
                    on ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                    size: iconSize(context, 24),
                    color: on ? p.ink : p.ring,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(hit.name, style: type.bodyLarge),
                        Text(per100(hit.kcal100), style: type.bodySmall!.copyWith(color: p.inkSoft)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// eine Zutat mit dem, was sie ergibt
class PartRow extends StatelessWidget {
  const PartRow({super.key, required this.label, required this.part, required this.onTap});

  final String label;
  final PotItem part;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final missing = part.kcal100 == null || part.grams == null;
    return MergeSemantics(
      child: Semantics(
        button: true,
        onTapHint: part.kcal100 == null ? 'Nährwert eintragen' : null,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: type.bodyLarge),
                      if (partText(part) case final line?)
                        Text(line, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                    ],
                  ),
                ),
                Icon(missing ? Icons.add_rounded : Icons.chevron_right_rounded, color: p.inkSoft),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
