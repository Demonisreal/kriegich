import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart';
import '../../src/rust/api/food.dart' show nameKey;
import '../../src/rust/api/health.dart';
import '../../theme.dart';
import '../shell/editor_page.dart' show Change;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import 'fields.dart';
import 'health.dart';
import 'lab_editor.dart';
import 'practice_screen.dart';

// ein Wert über alle Befunde
class LabScreen extends StatefulWidget {
  const LabScreen({super.key, required this.db, required this.name});

  final AppDb db;
  final String name;

  @override
  State<LabScreen> createState() => _LabScreenState();
}

class _LabScreenState extends State<LabScreen> {
  ({List<LabRow> all, List<LabRow> mine, List<MedMark> meds})? _stand;
  bool _failed = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;

  @override
  void initState() {
    super.initState();
    _changes = widget.db.healthChanges.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final (all, meds) = await widget.db.transaction(
        () async => (await widget.db.labRows(), await widget.db.medMarks()),
      );
      if (!mounted || mine != _loads) return;
      final key = nameKey(name: widget.name);
      setState(() {
        _stand = (all: all, mine: [...all.where((r) => nameKey(name: r.value.name) == key)], meds: meds);
        _failed = false;
      });
    } catch (e) {
      logCause('Blutwerte nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _edit(LabReport report) => tellChange(
    context,
    () => Navigator.push<Change>(
      context,
      MaterialPageRoute(
        builder: (_) => LabEditor(db: widget.db, of: [...?_stand?.all.where((r) => r.report.id == report.id)]),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return Scaffold(
      appBar: AppBar(title: Text(stand?.mine.firstOrNull?.value.name ?? widget.name)),
      body: ListView(
        padding:
            const EdgeInsets.fromLTRB(16, 4, 16, 24) +
            sideInset(context) +
            EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        children: [
          if (_failed) LoadFailed(onRetry: _load),
          if (stand != null && stand.mine.isEmpty) const SoftNote('Zu diesem Wert steht nichts mehr da.'),
          if (stand != null && stand.mine.isNotEmpty) ..._content(stand.mine, stand.meds),
        ],
      ),
    );
  }

  List<Widget> _content(List<LabRow> mine, List<MedMark> meds) {
    final rows = {for (final r in mine) r.value.id: r};
    final shown = <(String, String)>{};
    final lists = [
      for (final same in byUnit(mine))
        [
          for (final m in timeline(
            values: [for (final r in same) DatedText(day: r.report.day, text: r.value.id)],
            changes: [for (final m in meds) DatedText(day: m.day, text: medMarkText(m))],
          ))
            // dieselbe Änderung steht nur in der ersten Liste, in die sie fällt
            if (!m.medChange || shown.add((m.day, m.text))) m,
        ],
    ];
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: () => showPractice(context, widget.db, labs: mine),
          icon: Icon(Icons.visibility_rounded, size: iconSize(context)),
          label: const Text('In der Praxis zeigen'),
        ),
      ),
      const SizedBox(height: 14),
      if (lists.any((marks) => marks.any((m) => m.medChange))) const SoftNote(medsBeside),
      for (final (i, marks) in lists.indexed) ...[
        if (i > 0)
          Heading(
            rows[marks.firstWhere((m) => !m.medChange).text]!.value.unit.isEmpty
                ? 'Ohne Einheit eingetragen'
                : 'Mit anderer Einheit eingetragen',
            padding: groupHeading,
          ),
        for (final m in marks)
          m.medChange ? _MedLine(m) : _ValueCard(row: rows[m.text]!, onEdit: () => _edit(rows[m.text]!.report)),
      ],
      const SizedBox(height: 4),
      const SoftNote(labFoot),
    ];
  }
}

class _MedLine extends StatelessWidget {
  const _MedLine(this.mark);

  final LabMark mark;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
    child: Text(
      '${fullDate(mark.day)}: ${mark.text}',
      style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
    ),
  );
}

class _ValueCard extends StatelessWidget {
  const _ValueCard({required this.row, required this.onEdit});

  final LabRow row;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final (:report, :value) = row;
    final day = fullDate(report.day);
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$day: ${amountText(value)}', style: cardTitle(context)),
          const SizedBox(height: 2),
          for (final line in [rangeText(value) ?? '', report.lab, report.note])
            if (line.isNotEmpty) Text(line, style: soft),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: TextButton.icon(
              onPressed: onEdit,
              icon: Icon(Icons.edit_rounded, size: iconSize(context)),
              label: Text('Ändern', semanticsLabel: 'Blutwerte vom $day ändern'),
            ),
          ),
        ],
      ),
    );
  }
}
