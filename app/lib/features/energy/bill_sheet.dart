import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/energy.dart';
import '../../data/money.dart';
import '../../src/rust/api/energy.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../money/sheets.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show daysBefore;
import 'energy.dart';
import 'form_parts.dart';

const _gross = 'Nimm die Preise mit Steuer, also brutto.';

// was auf der Rechnung unter „Preise“ steht
class RateInput {
  RateInput(this.kind, [MeterRate? was])
    : high = TextEditingController(text: was == null ? '' : _price(kind, was.high)),
      low = TextEditingController(text: was?.low == null ? '' : _price(kind, was!.low!)),
      base = TextEditingController(text: was == null || was.base == 0 ? '' : amountOf(was.base)),
      heat = TextEditingController(text: was?.heatValue == null ? '' : partText(was!.heatValue!, 3)),
      state = TextEditingController(text: was?.state == null ? '' : partText(was!.state!, 4)) {
    _sure.addAll([high.text, low.text]);
  }

  final MeterKind kind;
  final TextEditingController high;
  final TextEditingController low;
  final TextEditingController base;
  final TextEditingController heat;
  final TextEditingController state;
  final highFocus = FocusNode();
  final lowFocus = FocusNode();
  final heatFocus = FocusNode();
  final stateFocus = FocusNode();
  var monthly = false;
  // Preise unter einem Cent, die wirklich so gemeint sind
  final _sure = <String>{};

  // Wasser steht in Euro auf der Rechnung, alles andere in Cent
  static int _places(MeterKind kind) => kind == MeterKind.water ? 5 : 3;

  static String _price(MeterKind kind, int n) => partText(n, _places(kind), least: 2);

  List<TextEditingController> get _all => [high, low, base, heat, state];

  bool get empty => _all.every((text) => text.text.trim().isEmpty);

  String get shape => [for (final text in _all) text.text.trim(), monthly].join('|');

  bool get unlikely {
    final perCubic = parsePart(heat.text, 3);
    if (kind != MeterKind.gas || perCubic == null || heatFocus.hasFocus || stateFocus.hasFocus) return false;
    return unlikelyGas(heatValue: perCubic, state: parsePart(state.text, 4));
  }

  // manche Rechnung nennt 0,345 €, das Feld will 34,5 Cent
  bool inEuros(TextEditingController text) {
    final price = parsePart(text.text, 3) ?? 0;
    return kind != MeterKind.water && price > 0 && price < 1000 && !_sure.contains(text.text.trim());
  }

  void keep(TextEditingController text) => _sure.add(text.text.trim());

  String? missing({required bool two}) {
    bool odd(TextEditingController text, Object? read) => text.text.trim().isNotEmpty && read == null;
    if (high.text.trim().isEmpty) return 'Der Arbeitspreis fehlt noch.';
    if (odd(high, parsePart(high.text, 3)) || two && odd(low, parsePart(low.text, 3))) return priceUnclear;
    if (inEuros(high) || two && inEuros(low)) return meantMissing;
    if (odd(base, parseCents(base.text))) return amountUnclear;
    if (odd(heat, parsePart(heat.text, 3))) return 'Den Brennwert verstehe ich nicht ganz. Tipp ihn so: 11,2.';
    if (odd(state, parsePart(state.text, 4))) return 'Die Zustandszahl verstehe ich nicht ganz. Tipp sie so: 0,95.';
    return null;
  }

  MeterRatesCompanion read({required bool two}) => MeterRatesCompanion(
    high: Value(parsePart(high.text, _places(kind))!),
    low: Value(two ? parsePart(low.text, _places(kind)) : null),
    base: Value((parseCents(base.text) ?? 0) * (monthly ? 12 : 1)),
    heatValue: Value(parsePart(heat.text, 3)),
    state: Value(parsePart(state.text, 4)),
  );

  void listen(VoidCallback changed) {
    for (final notes in [..._all, highFocus, lowFocus, heatFocus, stateFocus]) {
      notes.addListener(changed);
    }
  }

  void dispose() {
    for (final notes in [..._all, highFocus, lowFocus, heatFocus, stateFocus]) {
      notes.dispose();
    }
  }
}

class RateFields extends StatelessWidget {
  const RateFields({super.key, required this.input, required this.two, required this.onChanged});

  final RateInput input;
  final bool two;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final water = input.kind == MeterKind.water;
    Widget price(String? label, TextEditingController text, FocusNode focus) {
      final typed = NumberField(
        label: label,
        spoken: '${['Arbeitspreis', ?label].join(', ')} in ${water ? 'Euro je Kubikmeter' : 'Cent je Kilowattstunde'}',
        unit: water ? '€ je m³' : 'ct je kWh',
        text: text,
        focus: focus,
      );
      if (focus.hasFocus || !input.inEuros(text)) return typed;
      final (read, cents) = (text.text.trim().replaceAll('.', ','), partText(parsePart(text.text, 5)!, 3));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          typed,
          Meant(
            'Das lese ich als $read\u00a0ct je\u00a0kWh. Oder meinst du $cents\u00a0ct?',
            choices: [
              ('$cents\u00a0ct', () => text.text = cents),
              (
                '$read\u00a0ct',
                () {
                  input.keep(text);
                  onChanged();
                },
              ),
            ],
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Heading('Arbeitspreis'),
        if (two) ...[
          price('HT', input.high, input.highFocus),
          const SizedBox(height: 12),
          price('NT', input.low, input.lowFocus),
          const SizedBox(height: 6),
          Text('Gibt es nur einen Preis, bleibt NT leer.', style: soft),
        ] else
          price(null, input.high, input.highFocus),
        if (water) ...[const SizedBox(height: 6), Text('Wasser und Abwasser zusammen.', style: soft)],
        const Heading('Grundpreis'),
        AmountField(label: 'Grundpreis', text: input.base),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (word, monthly) in const [('Im Jahr', false), ('Im Monat', true)])
              PickChip(
                word,
                selected: input.monthly == monthly,
                onSelected: (_) {
                  input.monthly = monthly;
                  onChanged();
                },
              ),
          ],
        ),
        if (input.kind == MeterKind.gas) ...[
          const Heading('Umrechnung in kWh'),
          NumberField(
            label: 'Brennwert',
            spoken: 'Brennwert',
            unit: 'kWh je m³',
            text: input.heat,
            focus: input.heatFocus,
          ),
          const SizedBox(height: 12),
          NumberField(
            label: 'Zustandszahl',
            spoken: 'Zustandszahl',
            unit: '',
            text: input.state,
            focus: input.stateFocus,
          ),
          if (input.unlikely)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Semantics(
                liveRegion: true,
                child: Text('Stimmt das so? Meist liegt der Wert um 10.', style: type.bodyLarge),
              ),
            ),
          const SizedBox(height: 8),
          Text(
            'Beides steht auf der Rechnung bei der Umrechnung in kWh. Steht dort nur ein Umrechnungsfaktor, '
            'trag ihn beim Brennwert ein und lass die Zustandszahl leer.',
            style: soft,
          ),
        ],
      ],
    );
  }
}

class BillSheet extends StatefulWidget {
  const BillSheet({super.key, required this.db, required this.view, required this.now});

  final AppDb db;
  final MeterView view;
  final DateTime now;

  @override
  State<BillSheet> createState() => _BillSheetState();
}

class _BillSheetState extends State<BillSheet> with Saving {
  late final _today = calendarDay(widget.now);
  late final _rate = RateInput(widget.view.meter.kind);
  late var _two = widget.view.meter.two;
  late final _end = StandInput(unit: _meter.unit);
  late final _first = StandInput(unit: _meter.unit);
  // erster und letzter Tag, wie sie auf der Rechnung stehen
  String? _from;
  String? _until;
  var _guessed = false;
  var _tried = false;
  late final String _start = _shape();

  MeterRow get _meter => widget.view.meter;

  @override
  void initState() {
    super.initState();
    _start;
    void changed() => setState(() {});
    _end.listen(changed);
    _first.listen(changed);
    _rate.listen(changed);
  }

  @override
  void dispose() {
    _end.dispose();
    _first.dispose();
    _rate.dispose();
    super.dispose();
  }

  String _shape() => [_end.shape(two: _two), _first.shape(two: _two), _rate.shape, _from, _until, _guessed].join('\n');

  // ein Jahr zurück vom Tag nach dem letzten
  String? get _yearAgo => _until == null ? null : yearBefore(daysBefore(_until!, -1));

  String? get _missing {
    if (_until == null) return 'Such noch aus, bis wann abgerechnet wurde.';
    if (_end.missing(two: _two) case final missing?) return missing;
    if (_from != null && _from!.compareTo(_until!) >= 0) return 'Der erste Tag muss vor dem letzten liegen.';
    if (!_first.empty(two: _two)) {
      final first = _first.read(two: _two);
      if (first == null) return _first.unclear(two: _two);
      if (_from == null) return 'Such noch aus, ab wann abgerechnet wurde.';
      final end = _end.read(two: _two)!;
      if (first.high > end.high || (first.low ?? 0) > (end.low ?? 0)) {
        return 'Der Stand am Anfang ist höher als der am Ende.';
      }
    }
    return _rate.empty ? null : _rate.missing(two: _two);
  }

  void _save() {
    if (_missing != null) {
      leaveField(_missing);
      return setState(() => _tried = true);
    }
    final end = _end.read(two: _two)!;
    save('Rechnung', () async {
      final undo = await widget.db.putBill(_meter, (
        day: daysBefore(_until!, -1),
        high: end.high,
        low: end.low,
        guessed: _guessed,
        from: _from,
        start: _first.read(two: _two),
        rate: _rate.empty ? null : _rate.read(two: _two),
      ));
      return (text: 'Rechnung eingetragen: ${_meter.title}', undo: undo);
    });
  }

  Future<void> _pick(String? day, String help, ValueChanged<String> onPicked) async {
    final picked = await pickPast(context, day, _today, help);
    if (picked != null && mounted) setState(() => onPicked(picked));
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _shape() != _start,
    busy: busy,
    failed: failed,
    foot: SheetFoot(missing: _tried ? _missing : null, word: 'Speichern', onPressed: busy ? null : _save),
    children: [
      const SheetTitle('Von der Rechnung', under: 'Nur Tag und Stand am Ende müssen sein.'),
      const Heading('Abgerechnet bis', padding: EdgeInsets.only(bottom: 8)),
      DayField(
        label: 'Abgerechnet bis',
        day: _until,
        onTap: () => _pick(_until, 'Abgerechnet bis', (day) => _until = day),
      ),
      const Heading('Stand am Ende'),
      StandFields(about: 'Stand am Ende', input: _end, two: _two),
      if (_meter.kind == MeterKind.power) TwoSwitch(two: _two, onChanged: (two) => setState(() => _two = two)),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: _guessed,
        onChanged: (on) => setState(() => _guessed = on),
        title: Text('War geschätzt', style: Theme.of(context).textTheme.titleMedium),
      ),
      const Heading('Abgerechnet ab', padding: EdgeInsets.only(top: 12, bottom: 8)),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (_yearAgo case final day?)
            PickChip(
              'Genau ein Jahr',
              selected: _from == day,
              onSelected: (on) => setState(() => _from = on ? day : null),
            ),
          PickChip(
            _from == null || _from == _yearAgo ? 'Tag auswählen' : fullDay(_from!),
            mark: Icons.event_rounded,
            selected: _from != null && _from != _yearAgo,
            onSelected: (_) => _pick(_from, 'Abgerechnet ab', (day) => _from = day),
          ),
        ],
      ),
      const Heading('Stand am Anfang'),
      StandFields(about: 'Stand am Anfang', input: _first, two: _two),
      const SizedBox(height: 28),
      Text(_gross, style: Theme.of(context).textTheme.bodyLarge),
      RateFields(input: _rate, two: _two, onChanged: () => setState(() {})),
    ],
  );
}

class RateSheet extends StatefulWidget {
  const RateSheet({super.key, required this.db, required this.view, required this.now, this.before});

  final AppDb db;
  final MeterView view;
  final DateTime now;
  final MeterRate? before;

  @override
  State<RateSheet> createState() => _RateSheetState();
}

class _RateSheetState extends State<RateSheet> with Saving {
  late final _today = calendarDay(widget.now);
  late final _rate = RateInput(widget.view.meter.kind, widget.before);
  late var _from = widget.before?.fromDay ?? _today;
  var _tried = false;
  late final String _start = _shape();

  MeterRow get _meter => widget.view.meter;

  bool get _two => _meter.two || widget.before?.low != null;

  @override
  void initState() {
    super.initState();
    _start;
    _rate.listen(() => setState(() {}));
  }

  @override
  void dispose() {
    _rate.dispose();
    super.dispose();
  }

  String _shape() => '$_from\n${_rate.shape}';

  // eine Erhöhung, die erst kommt; Wasser und Wärme haben dieses Recht nicht
  bool get _dearer {
    if (widget.before != null || _from.compareTo(_today) <= 0) return false;
    if (_meter.kind != MeterKind.power && _meter.kind != MeterKind.gas) return false;
    final last = widget.view.rates.where((r) => r.fromDay.compareTo(_from) < 0).firstOrNull;
    return last != null && (parsePart(_rate.high.text, 3) ?? 0) > last.high;
  }

  void _save() {
    if (_rate.missing(two: _two) case final missing?) {
      leaveField(missing);
      return setState(() => _tried = true);
    }
    save('Preis', () async {
      final undo = await widget.db.putRate(
        _meter,
        _rate.read(two: _two).copyWith(fromDay: Value(_from)),
        before: widget.before,
      );
      return (text: 'Preis gespeichert: ${_meter.title}', undo: undo);
    });
  }

  void _delete() => save('Preis', () async {
    final undo = await widget.db.deleteRate(widget.before!);
    return (text: 'Preis ab ${nearDay(widget.before!.fromDay, _today)} gelöscht.', undo: undo);
  });

  Future<void> _pickFrom() async {
    final picked = await pickMoneyDay(context, _from, 'Gilt ab');
    if (picked != null && mounted) setState(() => _from = picked);
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _shape() != _start,
    busy: busy,
    failed: failed,
    foot: SheetFoot(
      missing: _tried ? _rate.missing(two: _two) : null,
      word: 'Speichern',
      onPressed: busy ? null : _save,
    ),
    children: [
      SheetTitle(widget.before == null ? 'Neuer Preis' : 'Preis ändern', under: _gross),
      const Heading('Gilt ab', padding: EdgeInsets.only(bottom: 8)),
      DayField(label: 'Gilt ab', day: _from, onTap: _pickFrom),
      RateFields(input: _rate, two: _two, onChanged: () => setState(() {})),
      if (_dearer) ...[
        const SizedBox(height: 16),
        Text('Schau ins Schreiben, ob du deswegen kündigen kannst.', style: Theme.of(context).textTheme.bodyLarge),
      ],
      if (widget.before != null) ...[
        const SizedBox(height: 12),
        QuietButton('Preis löschen', Icons.delete_outline_rounded, onPressed: busy ? null : _delete),
      ],
    ],
  );
}
