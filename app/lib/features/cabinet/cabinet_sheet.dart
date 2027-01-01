import 'package:material_ui/material_ui.dart';

import '../../data/cabinet.dart';
import '../../data/db.dart';
import '../../src/rust/api/cabinet.dart' show cabinetWord;
import '../../theme.dart';
import '../account/secure.dart';
import '../car/job_sheet.dart' show MonthChips;
import '../health/fields.dart' show HealthField;
import '../history/form_sheet.dart';
import '../meds/med_list.dart';
import '../money/money.dart' show Done;
import '../money/sheets.dart' show Saving, SheetFoot;
import '../shell/suggestions.dart';
import 'cabinet.dart';

const _hits = 5;

// own sind die laufenden Medikamente, sie stehen vorn unter den Vorschlägen
typedef CabinetChoice = ({String day, List<String> own, List<KnownMed> known});

Future<Done?> showCabinetSheet(
  BuildContext context,
  AppDb db, {
  required CabinetChoice choice,
  required CabinetEntry start,
  CabinetRow? before,
}) => showModalBottomSheet<Done>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => CabinetSheet(db: db, choice: choice, start: start, before: before),
);

class CabinetSheet extends StatefulWidget {
  const CabinetSheet({super.key, required this.db, required this.choice, required this.start, this.before});

  final AppDb db;
  final CabinetChoice choice;
  final CabinetEntry start;
  final CabinetRow? before;

  @override
  State<CabinetSheet> createState() => _CabinetSheetState();
}

class _CabinetSheetState extends State<CabinetSheet> with Secure, Saving {
  late var _before = widget.before;
  late var _start = widget.start;
  late var _kind = _start.kind;
  late var _place = _start.place;
  late final _name = TextEditingController(text: _start.name);
  late final _placeName = TextEditingController(text: _start.placeName);
  int? _month;
  int? _year;
  var _found = <String>[];
  var _tried = false;

  @override
  void initState() {
    super.initState();
    if (_start.expires case final month?) {
      _year = int.parse(month.substring(0, 4));
      _month = int.parse(month.substring(5));
    }
    _name.addListener(_search);
    _placeName.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _placeName.dispose();
    super.dispose();
  }

  List<String> get _ideas => _kind == CabinetKind.supply
      ? [for (final b in CabinetBasic.values) cabinetWord(basic: b)]
      : [
          ...widget.choice.own,
          for (final n in remedyIdeas)
            if (!widget.choice.own.any((o) => sameWord(o, n))) n,
        ];

  void _search() => setState(() {
    final typed = _name.text.trim();
    // ein angetippter Treffer bleibt neben den anderen stehen
    if (_found.any((n) => sameWord(n, typed))) return;
    if (_kind == CabinetKind.supply || typed.length < 2 || _ideas.any((n) => sameWord(n, typed))) {
      _found = const [];
      return;
    }
    bool begins(String name) => name.toLowerCase().startsWith(typed.toLowerCase());
    _found = [
      for (final m in searchMeds(widget.choice.known, typed).take(_hits))
        [m.name, ...m.brands].firstWhere(begins, orElse: () => m.name),
    ];
  });

  CabinetEntry get _entry {
    final own = _place == CabinetPlace.other ? _placeName.text.trim() : '';
    return (
      kind: _kind,
      name: _name.text.trim(),
      place: _place == CabinetPlace.other && own.isEmpty ? null : _place,
      placeName: own,
      expires: _month == null || _year == null ? null : '$_year-${'$_month'.padLeft(2, '0')}',
    );
  }

  bool get _changed => _entry != _start || (_month == null) != (_year == null);

  String? get _missing => _name.text.trim().isEmpty
      ? 'Tipp etwas an oder schreib einen Namen.'
      : switch ((_month, _year)) {
          (_?, null) => 'Es fehlt noch das Jahr.',
          (null, _?) => 'Es fehlt noch der Monat.',
          _ => null,
        };

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final entry = _entry;
    final word = switch (_before) {
      null => 'Eingetragen',
      CabinetRow(missing: true) => 'Wieder da',
      _ => 'Geändert',
    };
    save(
      cabinetHeading,
      () async => (text: '$word: ${entry.name}', undo: await widget.db.saveCabinet(entry, before: _before)),
    );
  }

  void _drop(CabinetRow row) =>
      save(cabinetHeading, () async => (text: 'Weg: ${row.name}', undo: await widget.db.dropCabinet([row])));

  void _miss(CabinetRow row) =>
      save(cabinetHeading, () async => (text: 'Fehlt: ${row.name}', undo: await widget.db.missCabinet(row)));

  // bis „Speichern“ steht davon nichts in der Datenbank
  Future<void> _another(CabinetRow row) async {
    if (_changed && !await askDiscard(context)) return;
    if (!mounted) return;
    setState(() {
      _before = null;
      _start = (kind: row.kind, name: row.name, place: row.place, placeName: row.placeName, expires: null);
      _kind = row.kind;
      _place = row.place;
      _month = _year = null;
      _tried = false;
    });
    _name.text = row.name;
    _placeName.text = row.placeName;
  }

  Widget _pills(CabinetRow row) {
    Widget pill(IconData icon, String word, VoidCallback onPressed) => OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          pill(Icons.check_rounded, 'Ist weg', () => _drop(row)),
          if (!row.missing) pill(Icons.add_rounded, 'Noch eine Packung', () => _another(row)),
          if (row.kind == CabinetKind.supply && !row.missing)
            pill(Icons.remove_circle_outline_rounded, 'Fehlt', () => _miss(row)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final year = int.parse(widget.choice.day.substring(0, 4));
    return FormSheet(
      changed: _changed,
      busy: busy,
      failed: failed,
      foot: SheetFoot(word: 'Speichern', missing: _tried ? _missing : null, onPressed: _save),
      children: [
        Semantics(header: true, child: Text(_before?.name ?? 'Eintragen', style: type.headlineSmall)),
        if (_before case final row?) _pills(row),
        const Heading('Was ist es?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (kind, word) in const [
              (CabinetKind.remedy, 'Mittel'),
              (CabinetKind.supply, 'Verband oder Gerät'),
            ])
              PickChip(
                word,
                selected: _kind == kind,
                onSelected: (_) {
                  _kind = kind;
                  _found = const [];
                  _search();
                },
              ),
          ],
        ),
        const Heading('Wie heißt es?'),
        FillChips(names: _ideas, text: _name),
        HealthField(label: 'Name', text: _name, captioned: false, hint: 'Etwas anderes'),
        if (_found.isNotEmpty) ...[const SizedBox(height: 12), FillChips(names: _found, text: _name)],
        const Heading('Haltbar bis'),
        Align(
          alignment: Alignment.centerLeft,
          child: PickChip(
            'Weiß ich nicht',
            selected: _month == null && _year == null,
            onSelected: (_) => setState(() => _month = _year = null),
          ),
        ),
        const SizedBox(height: 12),
        MonthChips(
          month: _month,
          year: _year,
          from: year - 1,
          to: year + 5,
          onMonth: (month) => setState(() => _month = month),
          onYear: (y) => setState(() => _year = y),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            'Der Monat auf der Packung. Nach dem Öffnen gilt manches kürzer, das steht dann auf der Packung.',
            style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
          ),
        ),
        const Heading('Wo liegt es?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: place, value: word) in {...cabinetPlaces, CabinetPlace.other: 'Woanders'}.entries)
              PickChip(word, selected: _place == place, onSelected: (on) => setState(() => _place = on ? place : null)),
          ],
        ),
        if (_place == CabinetPlace.other) ...[
          const SizedBox(height: 12),
          HealthField(label: 'Anderer Ort', text: _placeName, captioned: false, hint: 'Zum Beispiel im Rucksack'),
        ],
      ],
    );
  }
}
