import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/health.dart';
import '../../src/rust/api/health.dart';
import '../../theme.dart';
import '../shell/editor_page.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import 'fields.dart';
import 'health.dart';

class LabEditor extends StatefulWidget {
  const LabEditor({super.key, required this.db, this.of = const []});

  final AppDb db;
  // alle Werte eines Befunds, leer heißt neu
  final List<LabRow> of;

  @override
  State<LabEditor> createState() => _LabEditorState();
}

class _Line {
  _Line([LabValue? v]) {
    for (final (field, start) in [
      (name, v?.name),
      (raw, v?.raw),
      (unit, v?.unit),
      (low, v?.refLow),
      (high, v?.refHigh),
    ]) {
      field.text = start ?? '';
    }
  }

  final name = TextEditingController();
  final raw = TextEditingController();
  final unit = TextEditingController();
  final low = TextEditingController();
  final high = TextEditingController();
  final nameFocus = FocusNode();
  final rawFocus = FocusNode();

  List<TextEditingController> get _fields => [name, raw, unit, low, high];

  bool get blank => _fields.every((f) => f.text.trim().isEmpty);

  // beide Lesarten von „1.200“, sonst leer
  List<double> get either => reading(raw: raw.text).either;

  LabLine get line => (
    name: name.text.trim(),
    raw: raw.text.trim(),
    unit: unit.text.trim(),
    refLow: low.text.trim(),
    refHigh: high.text.trim(),
  );

  void listen(VoidCallback heard) {
    for (final f in _fields) {
      f.addListener(heard);
    }
  }

  void dispose() {
    for (final f in _fields) {
      f.dispose();
    }
    nameFocus.dispose();
    rawFocus.dispose();
  }
}

class _LabEditorState extends State<LabEditor> with HealthSaving {
  final _lab = TextEditingController();
  final _note = TextEditingController();
  final _lines = <_Line>[];
  // erst nach dem nächsten Bild weg, bis dahin hängt ihr Feld noch daran
  final _gone = <_Line>[];
  String? _day;
  bool _tried = false;
  late final String _start;

  LabReport? get _report => widget.of.firstOrNull?.report;

  @override
  void initState() {
    super.initState();
    _day = _report?.day;
    _lab.text = _report?.lab ?? '';
    _note.text = _report?.note ?? '';
    for (final (value: v, report: _) in widget.of) {
      _add(v);
    }
    if (_lines.isEmpty) _add();
    _start = _shape();
    for (final f in [_lab, _note]) {
      f.addListener(_heard);
    }
  }

  @override
  void dispose() {
    _lab.dispose();
    _note.dispose();
    for (final l in [..._lines, ..._gone]) {
      l.dispose();
    }
    super.dispose();
  }

  void _heard() => setState(() {});

  void _add([LabValue? v]) => _lines.add(_Line(v)..listen(_heard));

  String _shape() => [
    _day,
    _lab.text.trim(),
    _note.text.trim(),
    for (final l in _lines)
      if (!l.blank) l.line,
  ].join('\u0000');

  // was noch fehlt und wo
  ({String text, FocusNode? at})? _gap() {
    if (_day == null) return (text: 'Wähl noch den Tag.', at: null);
    final filled = _lines.where((l) => !l.blank);
    if (filled.isEmpty) return (text: 'Trag noch einen Wert ein.', at: _lines.first.nameFocus);
    for (final l in filled) {
      final name = l.line.name;
      if (name.isEmpty) return (text: 'Schreib noch dazu, welcher Wert es ist.', at: l.nameFocus);
      if (l.line.raw.isEmpty) return (text: 'Bei „$name“ fehlt noch der Wert.', at: l.rawFocus);
      if (l.either.isNotEmpty) return (text: 'Bei „$name“ ist noch offen, welche Zahl gemeint ist.', at: null);
    }
    return null;
  }

  Future<void> _save() async {
    if (_gap() case final gap?) {
      setState(() => _tried = true);
      return gap.at?.requestFocus();
    }
    await finish(() async {
      final undo = await widget.db.saveLab(
        id: _report?.id,
        day: _day!,
        lab: _lab.text.trim(),
        note: _note.text.trim(),
        lines: [
          for (final l in _lines)
            if (!l.blank) l.line,
        ],
      );
      return (text: '${_report == null ? 'Eingetragen' : 'Geändert'}: Blutwerte', undo: undo);
    });
  }

  Future<void> _remove() =>
      finish(() async => (text: 'Gelöscht: Blutwerte', undo: await widget.db.dropLab(_report!.id)));

  void _dropLine(_Line l) => setState(() {
    _lines.remove(l);
    _gone.add(l);
  });

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    return EditorPage(
      title: _report == null ? 'Neue Blutwerte' : 'Blutwerte ändern',
      changed: _shape() != _start,
      missing: _tried ? _gap()?.text : null,
      onSave: busy ? null : _save,
      children: [
        SectionCard(
          heading: 'Wann war das?',
          children: [
            DayChoice(
              db: widget.db,
              day: _day,
              help: 'Tag der Blutabnahme',
              onDay: (day) => setState(() => _day = day),
            ),
            HealthField(label: 'Labor oder Praxis', text: _lab, hint: 'Freiwillig'),
          ],
        ),
        for (final (i, l) in _lines.indexed)
          _LineCard(
            key: ObjectKey(l),
            heading: _lines.length == 1 ? 'Wert' : 'Wert ${i + 1}',
            line: l,
            taken: [
              for (final other in _lines)
                if (other != l) other.name.text,
            ],
            onDrop: _lines.length == 1 ? null : () => _dropLine(l),
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => setState(_add),
              icon: Icon(Icons.add_rounded, size: icon),
              label: const Text('Noch ein Wert'),
            ),
          ),
        ),
        SectionCard(
          heading: 'Notiz',
          children: [
            HealthField(label: 'Notiz', captioned: false, text: _note, hint: 'Freiwillig', maxLength: 500, lines: 4),
          ],
        ),
        if (_report != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : _remove,
              icon: Icon(Icons.delete_outline_rounded, size: icon),
              label: const Text('Blutwerte löschen'),
            ),
          ),
      ],
    );
  }
}

class _LineCard extends StatelessWidget {
  const _LineCard({super.key, required this.heading, required this.line, required this.taken, required this.onDrop});

  final String heading;
  final _Line line;
  final List<String> taken;
  final VoidCallback? onDrop;

  // das Zeichen davor bleibt: aus „<1.200“ wird „<1200“
  void _mean(double n) {
    final sign = RegExp('^[<>]').stringMatch(line.raw.text.trim()) ?? '';
    line.raw.text = '$sign${numberText(n)}';
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final either = line.either;
    final low = HealthField(label: 'Von', text: line.low, hint: 'Freiwillig', maxLength: 20, capital: false);
    final high = HealthField(label: 'Bis', text: line.high, hint: 'Freiwillig', maxLength: 20, capital: false);
    return SectionCard(
      heading: heading,
      children: [
        HealthField(label: 'Name', text: line.name, focus: line.nameFocus, hint: 'Zum Beispiel Vitamin D'),
        _Ideas(
          names: [
            for (final n in labNames)
              if (!taken.any((t) => sameWord(t, n))) n,
          ],
          text: line.name,
        ),
        HealthField(
          label: 'Wert',
          text: line.raw,
          focus: line.rawFocus,
          hint: 'So wie auf dem Befund',
          maxLength: 30,
          capital: false,
        ),
        if (either case [final joined, final parted]) ...[
          Semantics(
            container: true,
            liveRegion: true,
            child: Text('Meinst du ${numberText(joined)} oder ${numberText(parted)}?', style: type.bodyLarge),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final n in either) PickChip(numberText(n), selected: false, onSelected: (_) => _mean(n))],
          ),
        ],
        HealthField(label: 'Einheit', text: line.unit, maxLength: 20, capital: false),
        _Ideas(names: labUnits, text: line.unit),
        const SizedBox(height: 4),
        Semantics(container: true, child: Text('Bereich auf dem Befund', style: type.titleMedium)),
        // bei großer Schrift untereinander, sonst passt keine Zahl ins Feld
        if (roomForSymbol(context))
          Row(
            children: [
              Expanded(child: low),
              const SizedBox(width: 8),
              Expanded(child: high),
            ],
          )
        else ...[
          low,
          high,
        ],
        if (onDrop case final drop?)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: drop,
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: Text('Wert entfernen', semanticsLabel: '$heading entfernen'),
            ),
          ),
      ],
    );
  }
}

// steht unter dem Feld und wird beim Tippen kürzer, sonst wären es je Wert 36 Chips
class _Ideas extends StatelessWidget {
  const _Ideas({required this.names, required this.text});

  final List<String> names;
  final TextEditingController text;

  @override
  Widget build(BuildContext context) {
    final typed = text.text.trim().toLowerCase();
    final left = names.any((n) => sameWord(n, typed))
        ? const <String>[]
        : [
            for (final n in names)
              if (n.toLowerCase().contains(typed)) n,
          ];
    if (left.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final n in left)
          PickChip(
            n,
            selected: false,
            onSelected: (_) {
              text.text = n;
              FocusScope.of(context).unfocus();
            },
          ),
      ],
    );
  }
}
