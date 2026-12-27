import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../history/labels.dart';
import '../history/pdf_export.dart';
import '../history/pdf_parts.dart' show PdfTemplate;
import '../history/prep_screen.dart' show NoteRow;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/track.dart' show TapPause;
import 'dbt_section.dart';
import 'note_sheet.dart';
import 'session_sheet.dart';
import 'situation_sheet.dart';
import 'tension_sheet.dart';
import 'therapy_parts.dart';

class TherapyScreen extends StatefulWidget {
  const TherapyScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<TherapyScreen> createState() => _TherapyScreenState();
}

class _TherapyScreenState extends State<TherapyScreen> {
  TherapyMonth? _month;
  var _failed = false;
  var _olderOpen = false;
  // bis das Sheet offen ist, käme ein zweiter Tipp durch
  var _opening = false;
  final _taps = TapPause(across: const Duration(milliseconds: 350));

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    TherapyMonth? month;
    try {
      month = await loadTherapyMonth(widget.db);
    } catch (e) {
      logCause('Therapie nicht geladen', e);
    }
    if (!mounted) return;
    setState(() {
      _month = month ?? _month;
      _failed = month == null;
    });
  }

  Future<void> _review(Appointment appt) async {
    if (_opening) return;
    _opening = true;
    try {
      await showSessionSheet(context, widget.db, appt, onUndo: _load);
    } finally {
      _opening = false;
    }
    await _load();
  }

  Future<void> _noteDown() async {
    if (_opening) return;
    _opening = true;
    final ids = await showNoteSheet(context, widget.db, _month!.notes);
    _opening = false;
    if (ids.isEmpty) return;
    await _load();
    if (!mounted) return;
    snack(context, 'Notiert.', undo: () => Future.wait(ids.map(widget.db.deleteNote)).then((_) => _load()));
  }

  Future<void> _discussed(AppointmentNote n) async {
    if (_taps.blocks(n.id)) return;
    await widget.db.setNoteDone(n.id, true);
    await _load();
    if (mounted) snack(context, 'Besprochen.', undo: () => widget.db.setNoteDone(n.id, false).then((_) => _load()));
  }

  Future<void> _dropNote(AppointmentNote n) async {
    if (_taps.blocks(n.id)) return;
    await widget.db.deleteNote(n.id);
    await _load();
    if (!mounted) return;
    snack(context, 'Gelöscht: ${n.body}', undo: () => widget.db.deleteNote(n.id, deleted: false).then((_) => _load()));
  }

  Future<void> _note(HomeworkLog log, String day) async {
    final before = log.notes[day];
    final note = await askHomeworkNote(context, title: log.task.title, day: day, note: before);
    if (note == null || note == (before ?? '')) return;
    await widget.db.saveTaskNote(log.task.id, day, note);
    await _load();
    if (!mounted) return;
    snack(
      context,
      note.isEmpty ? 'Gelöscht.' : 'Eingetragen.',
      undo: () => widget.db.saveTaskNote(log.task.id, day, before ?? '').then((_) => _load()),
    );
  }

  Future<void> _situation() async {
    final id = await showSituationSheet(context, widget.db);
    if (id == null) return;
    await _load();
    if (mounted) snack(context, 'Eingetragen.', undo: () => widget.db.deleteSituation(id).then((_) => _load()));
  }

  Future<void> _changeSituation(Situation row) async {
    if (await showSituationSheet(context, widget.db, row: row) == null) return;
    await _load();
    if (!mounted) return;
    snack(
      context,
      'Geändert.',
      undo: () => widget.db
          .changeSituation(
            row.id,
            situation: row.situation,
            feeling: row.feeling,
            strength: row.strength,
            thought: row.thought,
            behavior: row.behavior,
          )
          .then((_) => _load()),
    );
  }

  Future<void> _tension() async {
    await showTensionSheet(context, widget.db);
    await _load();
  }

  Future<void> _dropSituation(Situation row) async {
    // weggewischt muss die Zeile sofort aus dem Baum, nicht erst nach dem Neuladen
    setState(() {
      _month?.situations.remove(row);
      _month?.older.remove(row);
    });
    await widget.db.deleteSituation(row.id);
    await _load();
    if (!mounted) return;
    snack(
      context,
      'Gelöscht: ${row.situation}',
      undo: () => widget.db.deleteSituation(row.id, deleted: false).then((_) => _load()),
    );
  }

  Widget _add(TherapyMonth m) {
    final plus = Icon(Icons.add_rounded, size: iconSize(context));
    const tension = Text(tensionHeading, semanticsLabel: addTensionText);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (m.prefs.situationsOn)
            FilledButton.icon(onPressed: _situation, icon: plus, label: const Text('Situation')),
          if (m.prefs.dbtOn)
            m.prefs.situationsOn
                ? OutlinedButton.icon(onPressed: _tension, icon: plus, label: tension)
                : FilledButton.icon(onPressed: _tension, icon: plus, label: tension),
        ],
      ),
    );
  }

  List<Widget> _sections(TherapyMonth m) => [
    if (m.prefs.apptsOn)
      // sonst liest TalkBack alle Notizen in einem Stück vor der Überschrift
      Semantics(
        explicitChildNodes: true,
        child: SectionCard(
          heading: nextSessionHeading,
          children: [
            if (m.notes.isEmpty)
              Text(
                'Noch nichts notiert.',
                style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
              )
            else
              Column(
                children: [
                  for (final n in m.notes)
                    NoteRow(key: ValueKey(n.id), note: n, onCheck: () => _discussed(n), onDelete: () => _dropNote(n)),
                ],
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _noteDown,
                icon: Icon(Icons.edit_note_rounded, size: iconSize(context)),
                label: const Text('Notiz'),
              ),
            ),
          ],
        ),
      ),
    if (m.sessionOn) ...[
      const Heading(sessionsHeading, padding: groupHeading),
      if (m.sessions.isEmpty) const SoftNote('Keine Stunde in den letzten 30 Tagen.'),
      for (final (i, (appt, review)) in m.sessions.indexed)
        SessionTile(
          key: ValueKey(appt.id),
          appt: appt,
          review: review,
          // nur die letzte Stunde, ältere Lücken sollen nicht mahnen
          due: i == 0 && review == null,
          onTap: () => _review(appt),
        ),
    ],
    if (m.prefs.homeworkOn) ...[
      const Heading(homeworkHeading, padding: groupHeading),
      if (m.homework.isEmpty) const SoftNote('Noch keine. Den Schalter dafür gibt es beim Anlegen einer Aufgabe.'),
      for (final h in m.homework) HomeworkFold(key: ValueKey(h.task.id), log: h, onNote: (day) => _note(h, day)),
    ],
    if (m.prefs.situationsOn) ...[
      const Heading(situationsHeading, padding: groupHeading),
      if (m.situations.isEmpty)
        const SoftNote('Keine Situation in den letzten 30 Tagen.')
      else
        const SoftNote(addToEntry),
      for (final row in [...m.situations, if (_olderOpen) ...m.older])
        SituationRow(
          key: ValueKey(row.id),
          row: row,
          onTap: () => _changeSituation(row),
          onDelete: () => _dropSituation(row),
        ),
      if (m.older.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => _olderOpen = !_olderOpen),
            icon: Icon(_olderOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: iconSize(context)),
            label: Text(
              _olderOpen ? 'Ältere ausblenden' : 'Ältere zeigen',
              semanticsLabel: 'Ältere Situationen ${_olderOpen ? 'ausblenden' : 'zeigen'}',
            ),
          ),
        ),
    ],
    if (m.prefs.ratingsOn)
      if (m.ratings.isEmpty) ...[
        const Heading(ratingsHeading, padding: groupHeading),
        const SoftNote('Ab drei Bewertungen derselben Aktivität oder Hausaufgabe steht hier der Schnitt.'),
      ] else
        SectionCard(
          heading: ratingsHeading,
          children: [
            for (final (name, r) in m.ratings)
              ListTile(
                contentPadding: EdgeInsets.zero,
                minVerticalPadding: 2,
                minTileHeight: 0,
                title: Text(name, style: Theme.of(context).textTheme.titleMedium),
                subtitle: Text(ratingMeanText(r)),
              ),
          ],
        ),
    if (m.prefs.dbtOn) DbtSection(db: widget.db, month: m, onReload: _load),
  ];

  @override
  Widget build(BuildContext context) {
    final month = _month;
    return SectionPage(
      title: 'Therapie',
      photo: 'therapie',
      line: switch (month) {
        null => null,
        _ when month.prefs.apptsOn => 'Aus den letzten 30 Tagen, Notizen bis zum Abhaken.',
        _ => 'Aus den letzten 30 Tagen.',
      },
      children: [
        if (month == null) ...[
          if (_failed) const SoftNote(historyFailed),
        ] else ...[
          if (month.prefs.situationsOn || month.prefs.dbtOn) _add(month),
          ..._sections(month),
          const SizedBox(height: 14),
          Panel(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Ältere Einträge stehen im PDF, wenn du dort den Zeitraum passend wählst.',
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => showPdfSheet(context, widget.db, template: PdfTemplate.therapy),
                  icon: Icon(Icons.share_rounded, size: iconSize(context)),
                  label: const Text('PDF teilen'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
