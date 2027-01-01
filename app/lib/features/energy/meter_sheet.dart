import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/energy.dart';
import '../../src/rust/api/energy.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/sheets.dart';
import '../shell/suggestions.dart';
import 'energy.dart';
import 'form_parts.dart';

// ein neuer Zähler oder Name und Art eines vorhandenen
class MeterSheet extends StatefulWidget {
  const MeterSheet({super.key, required this.db, required this.page, this.before});

  final AppDb db;
  final EnergyPage page;
  final MeterRow? before;

  @override
  State<MeterSheet> createState() => _MeterSheetState();
}

class _MeterSheetState extends State<MeterSheet> with Saving {
  late final _before = widget.before;
  late var _kind = _before?.kind;
  late var _purpose = _before?.purpose;
  late var _two = _before?.two ?? false;
  late final _name = TextEditingController(text: _before?.title ?? '');
  late final _stand = StandInput(unit: _before?.unit);
  late var _day = widget.page.day;
  // null ist ein eigener
  late var _deal = _shared ? _before!.dealId : null;
  var _tried = false;
  late final String _start = _shape();

  MeterUnit? get _unit => _stand.unit;
  set _unit(MeterUnit? unit) => _stand.unit = unit;

  // mit wem er sich einen Abschlag teilen kann
  late final _others = [
    for (final d in widget.page.deals)
      if ([
            for (final v in d.meters)
              if (v.meter.id != _before?.id) v,
          ]
          case final rest when rest.isNotEmpty)
        (sheetNames(rest), d.deal.id),
  ];

  bool get _shared => _others.any((other) => other.$2 == _before?.dealId);

  @override
  void initState() {
    super.initState();
    _start;
    _name.addListener(() => setState(() {}));
    _stand.listen(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _stand.dispose();
    super.dispose();
  }

  String _shape() => [_kind, _purpose, _unit, _two, _name.text.trim(), _stand.shape(two: _two), _day, _deal].join('\n');

  void _pickKind(MeterKind kind) => setState(() {
    final name = _name.text.trim();
    if (name.isEmpty || kindNames.containsValue(name)) _name.text = kindNames[kind]!;
    _kind = kind;
    _two = _two && kind == MeterKind.power;
    _purpose = switch (kind) {
      MeterKind.power || MeterKind.water => MeterPurpose.daily,
      _ => null,
    };
    _unit = switch (kind) {
      MeterKind.power => MeterUnit.kwh,
      MeterKind.gas || MeterKind.water => MeterUnit.m3,
      MeterKind.heat => null,
    };
  });

  String? get _missing => switch (_kind) {
    null => 'Tipp noch an, was er misst.',
    _ when _name.text.trim().isEmpty => 'Gib dem Zähler noch einen Namen.',
    _ when _purpose == null => 'Tipp noch an, wofür er ist.',
    _ when _unit == null => 'Tipp noch an, was hinter der Zahl steht.',
    _ when _before == null && !_stand.empty(two: _two) => _stand.missing(two: _two),
    _ => null,
  };

  void _save() {
    if (_missing != null) {
      leaveField(_missing);
      return setState(() => _tried = true);
    }
    final title = _name.text.trim();
    final row = MetersCompanion(
      title: Value(title),
      kind: Value(_kind!),
      purpose: Value(_purpose!),
      unit: Value(_unit!),
      two: Value(_two),
    );
    save('Zähler', () async {
      if (_before case final before?) {
        final moved = _deal != (_shared ? before.dealId : null);
        final change = moved ? row.copyWith(dealId: Value(_deal)) : row;
        return (text: 'Geändert: $title', undo: await widget.db.changeMeter(before, change));
      }
      final typed = _stand.read(two: _two);
      final undo = await widget.db.addMeter(
        _deal == null ? row : row.copyWith(dealId: Value(_deal)),
        stand: typed == null ? null : (day: _day, high: typed.high, low: typed.low),
      );
      return (text: 'Zähler angelegt: $title', undo: undo);
    });
  }

  Widget _chips<T>(Iterable<(String, T)> choices, T picked, ValueChanged<T> onPicked) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final (word, choice) in choices)
        PickChip(word, selected: picked == choice, onSelected: (_) => setState(() => onPicked(choice))),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final kind = _kind;
    return FormSheet(
      changed: _shape() != _start,
      busy: busy,
      failed: failed,
      foot: SheetFoot(
        missing: _tried ? _missing : null,
        word: _before == null ? 'Anlegen' : 'Speichern',
        onPressed: busy ? null : _save,
      ),
      children: [
        SheetTitle(_before == null ? 'Neuer Zähler' : 'Name und Art'),
        const Heading('Was misst er?', padding: EdgeInsets.only(bottom: 8)),
        _chips([for (final MapEntry(:key, :value) in kindNames.entries) (value, key)], kind, (k) => _pickKind(k!)),
        const Heading('Wie heißt er?'),
        FillChips(names: meterNames, text: _name),
        Semantics(
          label: 'Name',
          child: TextField(
            controller: _name,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
          ),
        ),
        if (kind != null && kind != MeterKind.water) ...[
          const Heading('Wofür?'),
          _chips(
            [for (final purpose in MeterPurpose.values) (purposeName(purpose, kind), purpose)],
            _purpose,
            (purpose) => _purpose = purpose,
          ),
        ],
        if (kind == MeterKind.heat) ...[
          const Heading('Was steht hinter der Zahl?'),
          _chips(
            [
              for (final unit in const [MeterUnit.kwh, MeterUnit.mwh]) (unitNames[unit]!, unit),
            ],
            _unit,
            (unit) => _unit = unit,
          ),
        ],
        if (_before == null && _unit != null) ...[
          const Heading('Aktueller Stand'),
          StandFields(about: 'Aktueller Stand', input: _stand, two: _two, big: true),
          const SizedBox(height: 8),
          Text(
            'Geht auch später.',
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
          ),
        ],
        if (kind == MeterKind.power) TwoSwitch(two: _two, onChanged: (two) => setState(() => _two = two)),
        if (_before == null && !_stand.empty(two: _two)) ...[
          const Heading('Wann hast du abgelesen?'),
          DayChips(
            day: _day,
            today: widget.page.day,
            help: 'Wann hast du abgelesen?',
            onChanged: (day) => setState(() => _day = day),
          ),
        ],
        if (_before?.goneDay == null && _others.isNotEmpty) ...[
          const Heading('Welcher Abschlag?'),
          _chips(
            [('Ein eigener', null), for (final (names, id) in _others) ('Zusammen mit $names', id)],
            _deal,
            (deal) => _deal = deal,
          ),
        ],
      ],
    );
  }
}
