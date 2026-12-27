import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart' show appDayOf;
import '../../data/db.dart';
import '../../src/rust/api/motivation.dart' show stock;
import '../../src/rust/api/stats.dart';
import '../../src/rust/api/therapy.dart';
import '../../theme.dart';
import '../shell/suggestions.dart';
import '../today/track.dart' show CheckRing;
import '../today/today.dart' show dayAndMonth, daysBefore;
import 'appointments_screen.dart';
import 'history.dart' show statsInput;
import 'labels.dart';
import 'pdf_export.dart';
import 'pdf_parts.dart' show PdfTemplate;

Future<void> openPrep(BuildContext context, AppDb db, String id) => Navigator.push(
  context,
  MaterialPageRoute<void>(
    builder: (_) => PrepScreen(db: db, id: id),
  ),
);

class _Prep {
  _Prep({
    required this.appt,
    required this.notes,
    required this.since,
    required this.from,
    required this.today,
    required this.effects,
    required this.adherence,
    required this.asNeeded,
    required this.pauses,
    required this.meds,
    required this.doses,
    required this.medsOn,
    required this.low,
    required this.homework,
    required this.earlier,
  });

  final Appointment appt;
  final List<AppointmentNote> notes;
  // App-Tag des letzten Termins; null heißt „Letzter Monat“
  final String? since;
  final String from;
  final String today;
  final List<SideEffect> effects;
  final List<Adherence> adherence;
  final List<AsNeededUse> asNeeded;
  final List<MedPause> pauses;
  final Map<String, Med> meds;
  final List<ChainDose> doses;
  final bool medsOn;
  // Namen der Medikamente, deren Bestand knapp ist
  final Set<String> low;
  // seit der vorigen Stunde erledigt; lastDay ist gesetzt
  final List<HomeworkCount> homework;
  // je Aufgabe die Notizen vor der letzten Erledigung, neueste zuerst
  final Map<String, List<(String, String)>> earlier;
}

class PrepScreen extends StatefulWidget {
  const PrepScreen({super.key, required this.db, required this.id});

  final AppDb db;
  final String id;

  @override
  State<PrepScreen> createState() => _PrepScreenState();
}

class _PrepScreenState extends State<PrepScreen> {
  final _note = TextEditingController();
  final _noteFocus = FocusNode();
  // je Erledigung, beim Neuladen bleibt der Text stehen
  final _homework = <(String, String), TextEditingController>{};
  Map<String, String> _titles = const {};
  _Prep? _prep;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    // Zurück ohne „Notieren“ soll den Text nicht still verwerfen
    final body = _note.text.trim();
    if (body.isNotEmpty) db.addNote(body);
    _note.dispose();
    _noteFocus.dispose();
    for (final c in _homework.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = await db.transaction(() async {
      final appt = await db.appointment(widget.id);
      final prefs = await db.prefs();
      final today = await db.today();
      final since = await lastApptDay(db, before: widget.id, kind: appt.kind, until: DateTime.now());
      final from = since ?? daysBefore(today, 30);
      final medsOn = await db.medsOn(today);
      return (
        appt,
        await db.prepNotes(today, prefs.dayStartMin),
        since,
        from,
        medsOn ? await db.sideEffectsBetween(from, today) : const <SideEffect>[],
        medsOn ? await statsInput(db, today, from) : null,
        {for (final m in await db.select(db.meds).get()) m.id: m},
        medsOn,
        today,
        await _homeworkInput(appt, prefs, today),
        {for (final t in await db.allTasks()) t.id: t.title},
        medsOn ? (await db.liveMeds(), await db.medFacts()) : null,
      );
    });
    final (appt, notes, since, from, effects, input, meds, medsOn, today, tasks, titles, stocks) = loaded;
    final numbers = input == null ? null : await (stats(input: input), therapy(input: input, to: today)).wait;
    final low = <String>{};
    if (stocks case (final live, final facts)) {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final m in live) {
        final left = await stock(med: facts.firstWhere((f) => f.id == m.id), nowMs: now, day: today);
        if (left?.low ?? false) low.add(m.name);
      }
    }
    final homework = [
      if (tasks != null)
        for (final h in (await therapy(input: tasks.$1, to: tasks.$2)).homework)
          if (h.done > 0) h,
    ];
    final written = {
      if (tasks != null)
        for (final n in await db.taskNotesBetween(tasks.$1.from, tasks.$2)) (n.taskId, n.day): n.note,
    };
    if (!mounted) return;
    for (final h in homework) {
      final last = (h.taskId, h.lastDay!);
      _homework[last] ??= TextEditingController(text: written[last]);
    }
    _titles = titles;
    setState(
      () => _prep = _Prep(
        appt: appt,
        notes: notes,
        since: since,
        from: from,
        today: today,
        effects: effects,
        adherence: [
          for (final a in numbers?.$1.adherence ?? const <Adherence>[])
            if (a.due > 0) a,
        ],
        asNeeded: numbers?.$1.asNeeded ?? const [],
        pauses: numbers?.$2.pauses ?? const [],
        meds: meds,
        doses: numbers?.$2.chainDoses ?? const [],
        medsOn: medsOn,
        low: low,
        homework: homework,
        earlier: {
          for (final h in homework)
            h.taskId: [
              for (final day in h.noteDays.reversed)
                if (day != h.lastDay) (day, written[(h.taskId, day)]!),
            ],
        },
      ),
    );
  }

  // Fakten und Ende des Zeitraums seit der vorigen Stunde
  Future<(StatsInput, String)?> _homeworkInput(Appointment appt, Setting prefs, String today) async {
    if (appt.kind != ApptKind.therapy || !prefs.homeworkOn) return null;
    final prev = await db.previousAppointment(appt.id, kind: ApptKind.therapy, until: DateTime.now());
    final (from, to) = homeworkSpan(
      prevSession: prev == null ? null : appDayOf(prev.at, prefs.dayStartMin),
      session: appDayOf(appt.at, prefs.dayStartMin),
      today: today,
    );
    final input = await statsInput(db, today, from);
    return input == null ? null : (input, to);
  }

  Future<void> _add() async {
    final body = _note.text.trim();
    if (body.isEmpty) return;
    _note.clear();
    await db.addNote(body);
    await _load();
    if (mounted) _noteFocus.requestFocus();
  }

  Future<void> _addIdea(String body) async {
    await db.addNote(body);
    await _load();
  }

  Future<void> _check(AppointmentNote n) async {
    await db.setNoteDone(n.id, n.doneAt == null);
    await _load();
  }

  Future<void> _delete(AppointmentNote n) async {
    await db.deleteNote(n.id);
    await _load();
    if (mounted) {
      snack(context, 'Gelöscht: ${n.body}', undo: () => db.deleteNote(n.id, deleted: false).then((_) => _load()));
    }
  }

  Future<void> _edit() async {
    final edited = await showAppointmentSheet(context, db, appt: _prep!.appt);
    if (edited == null || !mounted) return;
    if (!edited.deleted) return _load();
    final title = _prep!.appt.title;
    Navigator.pop(context);
    snack(context, 'Gelöscht: $title', undo: () => db.deleteAppointment(edited.id, deleted: false));
  }

  @override
  Widget build(BuildContext context) {
    final prep = _prep;
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);

    return Scaffold(
      appBar: AppBar(
        actions: [
          if (prep != null)
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.34,
              child: Builder(
                builder: (context) => TextButton.icon(
                  onPressed: _edit,
                  icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                  label: const Text('Bearbeiten', semanticsLabel: 'Termin bearbeiten'),
                ),
              ),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: prep == null
          ? null
          : ListView(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
              children: [
                Semantics(header: true, child: Text(prep.appt.title, style: type.headlineSmall)),
                const SizedBox(height: 4),
                Text(apptWhen(prep.appt.at), style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                const Heading(notesHeading, padding: EdgeInsets.only(top: 28, bottom: 4)),
                for (final n in prep.notes)
                  NoteRow(key: ValueKey(n.id), note: n, onCheck: () => _check(n), onDelete: () => _delete(n)),
                const SizedBox(height: 8),
                Semantics(
                  label: 'Notiz',
                  child: TextField(
                    controller: _note,
                    focusNode: _noteFocus,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(hintText: 'Notieren …'),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: ListenableBuilder(
                    listenable: _note,
                    builder: (context, _) => OutlinedButton.icon(
                      onPressed: _note.text.trim().isEmpty ? null : _add,
                      icon: Icon(Icons.edit_note_rounded, size: iconSize(context)),
                      label: const Text('Notieren'),
                    ),
                  ),
                ),
                AddChips(
                  key: ValueKey(prep.appt.kind),
                  heading: const Heading('Oft gefragt', padding: EdgeInsets.only(top: 20, bottom: 8)),
                  names: [
                    // nur wo es auch Rezepte gibt
                    if (noteIdeas[prep.appt.kind]!.contains('Neues Rezept'))
                      for (final name in prep.low) 'Neues Rezept: $name',
                    ...noteIdeas[prep.appt.kind]!,
                  ],
                  have: [for (final n in prep.notes) n.body],
                  onAdd: _addIdea,
                ),
                if (prep.homework.isNotEmpty) ...[
                  const Heading(homeworkHeading, padding: EdgeInsets.only(top: 28, bottom: 4)),
                  for (final h in prep.homework) ...[
                    const SizedBox(height: 8),
                    Text('${homeworkText(_titles[h.taskId]!, h.done)} $homeworkQuestion', style: type.bodyLarge),
                    const SizedBox(height: 8),
                    Semantics(
                      label: '${_titles[h.taskId]}: $homeworkQuestion',
                      child: TextField(
                        key: ValueKey((h.taskId, h.lastDay)),
                        controller: _homework[(h.taskId, h.lastDay!)],
                        maxLines: null,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(hintText: 'Ein Satz reicht'),
                        // sofort, sonst fehlte der Text im PDF von diesem Bildschirm
                        onChanged: (note) => db.saveTaskNote(h.taskId, h.lastDay!, note),
                      ),
                    ),
                    for (final (day, note) in prep.earlier[h.taskId]!)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text('${dayAndMonth(day)}: $note', style: type.bodyMedium!.copyWith(color: p.inkSoft)),
                      ),
                  ],
                ],
                if (prep.medsOn &&
                    (prep.effects.isNotEmpty || prep.adherence.isNotEmpty || prep.asNeeded.isNotEmpty)) ...[
                  Heading(
                    prep.since == null ? monthHeading : sinceHeading,
                    padding: const EdgeInsets.only(top: 28, bottom: 8),
                  ),
                  for (final a in prep.adherence)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        adherenceText(
                          chainText(
                            a.medId,
                            prep.meds,
                            prep.doses,
                            prep.pauses,
                            from: prep.from,
                            to: prep.today,
                            everyChange: true,
                          ),
                          a.taken,
                          a.due,
                        ),
                        style: type.bodyLarge,
                      ),
                    ),
                  for (final u in prep.asNeeded)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        neededText(
                          chainText(
                            u.medId,
                            prep.meds,
                            prep.doses,
                            prep.pauses,
                            from: prep.from,
                            to: prep.today,
                            everyChange: true,
                          ),
                          u.count,
                        ),
                        style: type.bodyLarge,
                      ),
                    ),
                  if ((prep.adherence.isNotEmpty || prep.asNeeded.isNotEmpty) && prep.effects.isNotEmpty)
                    const SizedBox(height: 8),
                  for (final e in prep.effects)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        effectLine(e.day, prep.meds[e.medId]?.name ?? '', e.what, e.strength),
                        style: type.bodyLarge,
                      ),
                    ),
                ],
                const SizedBox(height: 28),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => showPdfSheet(
                      context,
                      db,
                      template: switch (prep.appt.kind) {
                        ApptKind.psychiatry => PdfTemplate.psychiatry,
                        ApptKind.therapy => PdfTemplate.therapy,
                        ApptKind.other => PdfTemplate.history,
                      },
                      appt: prep.appt,
                    ),
                    icon: Icon(Icons.share_rounded, size: iconSize(context)),
                    label: const Text('PDF teilen'),
                  ),
                ),
              ],
            ),
    );
  }
}

class NoteRow extends StatelessWidget {
  const NoteRow({super.key, required this.note, required this.onCheck, required this.onDelete});

  final AppointmentNote note;
  final VoidCallback onCheck;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final done = note.doneAt != null;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Padding(
        // bei großer Schrift brechen Notizen um und dürfen nicht aneinanderstoßen
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            CheckRing(
              done: done,
              label: done ? '${note.body}, besprochen. Zurücknehmen' : '${note.body} als besprochen abhaken',
              onTap: onCheck,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                note.body,
                style: type.bodyLarge!.copyWith(
                  color: done ? p.inkSoft : null,
                  decoration: done ? TextDecoration.lineThrough : null,
                  decorationColor: p.inkSoft,
                ),
              ),
            ),
            IconButton(
              onPressed: onDelete,
              tooltip: '${note.body} löschen',
              icon: Icon(Icons.close_rounded, color: p.inkSoft, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}
