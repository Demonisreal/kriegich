import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/therapy.dart';
import '../../theme.dart';
import '../meds/dose_sheet.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../tasks/editor_screen.dart';
import '../today/today.dart';
import 'appointments_screen.dart';
import 'activities_screen.dart';
import 'anxiety_sheet.dart';
import 'charts.dart';
import 'day.dart';
import 'day_fields.dart';
import 'day_grid.dart';
import 'day_screen.dart';
import 'evening_check.dart';
import 'history.dart';
import 'labels.dart';
import 'pdf_export.dart';
import 'pdf_parts.dart' show PdfTemplate;
import 'prep_screen.dart';
import 'review_screen.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, required this.db, this.onPlan});

  final AppDb db;
  // null, wenn „Woche planen“ aus ist
  final VoidCallback? onPlan;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  String? _day;
  bool _asks = false;
  bool _todayDone = false;
  // es gibt etwas, das sich für gestern noch eintragen lässt
  bool _late = false;
  bool _apptsOn = false;
  Appointment? _appt;
  int _open = 0;
  var _checking = false;
  var _opening = false;
  // ein schneller Wechsel des Zeitraums darf keine alten Zahlen unter den neuen Chip legen
  var _loads = 0;
  var _failed = false;
  var _range = HistoryRange.month;
  History? _history;
  // bis Rust gerechnet hat, steht weder Abschnitt noch leerer Zustand da
  var _counted = false;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // moods und sleep stehen nicht in db.changes, darum nach jedem Eintrag selbst neu laden
  Future<void> _load() async {
    final mine = ++_loads;
    final prefs = await db.prefs();
    final day = await db.today();
    final todayDone = await db.dayEntered(day);
    final appt = prefs.apptsOn ? await db.currentAppointment(day, prefs.dayStartMin) : null;
    final open = prefs.apptsOn ? (await db.openNotes()).length : 0;
    if (!mounted || mine != _loads) return;
    setState(() {
      _day = day;
      _asks = eveningOn(prefs);
      _todayDone = todayDone;
      _apptsOn = prefs.apptsOn;
      _appt = appt;
      _open = open;
    });
    History? history;
    var failed = false;
    var late = false;
    try {
      final (yesterday, found) = await (loadDay(db, daysBefore(day, 1)), loadHistory(db, day, _range)).wait;
      late = yesterday != null && (yesterday.hasOpen || yesterday.checkOpen);
      history = found;
    } catch (_) {
      failed = true;
    }
    if (!mounted || mine != _loads) return;
    setState(() {
      _late = late;
      _history = history;
      _failed = failed;
      _counted = true;
    });
  }

  Future<void> _check(String day) async {
    if (_checking) return;
    _checking = true;
    await showEveningCheck(context, db, day, onUndo: _load);
    _checking = false;
    await _load();
  }

  Future<void> _anxiety() async {
    if (await showAnxietySheet(context, db) == null) return;
    await _load();
    if (mounted) snack(context, 'Eingetragen.');
  }

  Future<void> _changeAnxiety(AnxietyRow row) async {
    if (await showAnxietySheet(context, db, row: row) == null) return;
    await _load();
    if (!mounted) return;
    snack(
      context,
      'Geändert.',
      undo: () => db
          .changeAnxiety(
            row.id,
            strength: row.strength,
            minutes: row.minutes,
            trigger: row.trigger,
            helped: row.helped,
            after: row.after,
          )
          .then((_) => _load()),
    );
  }

  // ohne row für heute
  Future<void> _weigh([Weight? row]) async {
    final weighed = await askWeight(context, row);
    if (weighed == null) return;
    final day = row?.day ?? await db.today();
    final before = await db.saveWeight(day, weighed.grams);
    await _load();
    if (!mounted) return;
    snack(
      context,
      weighed.grams == null ? 'Gelöscht.' : 'Eingetragen.',
      undo: () => db.saveWeight(day, before).then((_) => _load()),
    );
  }

  Future<void> _dropAnxiety(AnxietyRow row) async {
    // weggewischt muss die Zeile sofort aus dem Baum, nicht erst nach dem Neuladen
    setState(() => _history?.anxiety.remove(row));
    await db.deleteAnxiety(row.id);
    await _load();
    if (mounted) snack(context, 'Gelöscht.', undo: () => db.deleteAnxiety(row.id, deleted: false).then((_) => _load()));
  }

  Future<void> _openDose(DoseChange c) async {
    final med = _history!.meds[c.medId]!;
    final act = await showDoseSheet(context, doseChangeText(med.name, c));
    if (act == null) return;
    // die Zeile kann noch vom Stand vor dem Neuladen sein
    final changes = await db.doseChangesOf(c.medId);
    final i = changes.indexWhere((o) => o.id == c.id);
    if (i < 0) return;
    if (act == DoseAct.delete) {
      await db.deleteDoseChange(c.id);
      await _load();
      if (mounted) {
        snack(
          context,
          'Gelöscht: ${doseChangeText(med.name, c)}',
          undo: () => db.deleteDoseChange(c.id, deleted: false).then((_) => _load()),
        );
      }
      return;
    }

    final today = await db.today();
    final stopped = med.deletedDay;
    final (first, last) = doseDays(
      start: med.startDay,
      today: stopped != null && stopped.compareTo(today) < 0 ? stopped : today,
      prev: i > 0 ? changes[i - 1].day : null,
      next: i + 1 < changes.length ? changes[i + 1].day : null,
      moving: true,
    );
    if (!mounted) return;
    final day = await pickDoseDay(context, day: c.day, first: first, last: last);
    if (day == null || day == c.day) return;
    await db.moveDoseChange(c.id, day);
    await _load();
    if (mounted) snack(context, 'Neue Dosis ab ${dayAndMonth(day)}.');
  }

  Future<void> _openTask(String id) async {
    if (_opening) return;
    _opening = true;
    final (task, steps, prefs) = await db.transaction(
      () async => (await db.task(id), await db.steps(taskId: id), await db.prefs()),
    );
    Edited? edited;
    // der Verlauf kann älter sein als die Aufgabe
    if (task.deletedAt == null && mounted) {
      edited = await Navigator.push<Edited>(
        context,
        MaterialPageRoute(
          builder: (_) => EditorScreen(db: db, prefs: prefs, task: task, steps: steps),
        ),
      );
    }
    _opening = false;
    await _load();
    if (edited == null || !edited.deleted || !mounted) return;
    snack(context, 'Gelöscht: ${task.title}', undo: () => db.restoreTask(id).then((_) => _load()));
  }

  Future<void> _go(Widget Function(BuildContext) screen) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: screen));
    await _load();
  }

  Future<void> _openDay(String day) => _go((_) => DayScreen(db: db, day: day, onUndo: _reload));

  void _reload() {
    if (mounted) _load();
  }

  Future<void> _pdf() => showPdfSheet(context, db, template: PdfTemplate.history);

  void _pick(HistoryRange range) {
    setState(() => _range = range);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final day = _day;
    final history = _history;
    final sections = history == null
        ? const <Widget>[]
        : _sections(
            context,
            history,
            onWeek: (monday) =>
                _go((_) => ReviewScreen(db: db, monday: monday, onPlan: widget.onPlan, onUndo: _reload)),
            onGrid: () =>
                _go((_) => GridScreen(db: db, statuses: history.stats.statuses, today: history.today, onUndo: _reload)),
            onDay: _openDay,
            onAnxiety: _anxiety,
            onChangeAnxiety: _changeAnxiety,
            onDropAnxiety: _dropAnxiety,
            onActivities: () => _go((_) => ActivitiesScreen(db: db)),
            onTask: _openTask,
            onDose: _openDose,
            onWeight: _weigh,
          );
    return SectionPage(
      title: 'Verlauf',
      photo: 'verlauf',
      line: day == null
          ? null
          : 'Abend-Check: ${!_asks
                ? 'aus'
                : _todayDone
                ? 'heute eingetragen'
                : 'heute noch offen'}',
      children: [
        if (day != null) ...[
          if (!_asks) const SoftNote(checkOff),
          if (_asks || _late)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (_asks)
                    FilledButton.icon(
                      onPressed: () => _check(day),
                      icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                      label: Text(_todayDone ? 'Heute ändern' : 'Heute eintragen'),
                    ),
                  if (_late)
                    OutlinedButton.icon(
                      onPressed: () => _openDay(daysBefore(day, 1)),
                      icon: Icon(Icons.history_rounded, size: iconSize(context)),
                      label: const Text(yesterdayLate),
                    ),
                ],
              ),
            ),
          if (_apptsOn)
            _Appts(
              appt: _appt,
              open: _open,
              onPrep: (id) => _go((_) => PrepScreen(db: db, id: id)),
              onPdf: _pdf,
              onAll: () => _go((_) => AppointmentsScreen(db: db)),
            ),
          if (history != null)
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in HistoryRange.values)
                    ChoiceChip(label: Text(rangeNames[r]!), selected: r == _range, onSelected: (_) => _pick(r)),
                ],
              ),
            ),
          if (_counted && sections.isEmpty) SoftNote(_failed ? historyFailed : emptyHistory) else ...sections,
          // mit Terminen steht das PDF oben bei den Terminen
          if (_counted && !_apptsOn)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _pdf,
                icon: Icon(Icons.share_rounded, size: iconSize(context)),
                label: const Text('PDF teilen'),
              ),
            ),
        ],
      ],
    );
  }
}

// jeder Abschnitt fehlt, wenn sein Bereich aus ist oder es nichts zu zeigen gibt
List<Widget> _sections(
  BuildContext context,
  History h, {
  required ValueChanged<String> onWeek,
  required VoidCallback onGrid,
  required ValueChanged<String> onDay,
  required VoidCallback onAnxiety,
  required ValueChanged<AnxietyRow> onChangeAnxiety,
  required ValueChanged<AnxietyRow> onDropAnxiety,
  required VoidCallback onActivities,
  required ValueChanged<String> onTask,
  required ValueChanged<DoseChange> onDose,
  required void Function([Weight?]) onWeight,
}) {
  final s = h.stats;
  final first = daysBefore(h.today, s.statuses.length - 1);
  // erst ab dem zweiten Tag gibt es einen abgeschlossenen Tag zu zeigen
  final closed = s.statuses.length > 1;
  final yesterday = daysBefore(h.today, 1);
  final days = [for (var d = h.from; d.compareTo(h.today) <= 0; d = nextDay(d)) d];
  final moods = {for (final m in h.moods) m.day: m};
  final done = s.doneDays.fold(0, (a, b) => a + b.done);
  final links = h.prefs.moodOn
      ? [
          for (final l in s.links)
            if (h.titles[l.taskId] != null) l,
        ]
      : const [];
  final hints = [
    for (final l in links) linkText(h.titles[l.taskId]!, l.diff),
    if (s.timeOfDay != null) timeOfDayText(s.timeOfDay!),
  ];
  final monday = mondayOf(h.today);
  final lastMonday = daysBefore(monday, 7);
  // Satz nur zur laufenden oder vorigen Woche; ältere Wochen stehen nur im Diagramm
  bool? thisWeek(String start) => start == monday
      ? true
      : start == daysBefore(monday, 7)
      ? false
      : null;
  final felt = s.moodWeeks.where((w) => w.mood != null).lastOrNull;
  final feltThis = felt == null ? null : thisWeek(felt.start);
  final moodLast = s.moodWeeks.where((w) => w.mood != null || w.drive != null).lastOrNull;
  // Schlaf rechnet Rust nur bis gestern, montags ist die letzte Woche also die vergangene
  final slept = s.sleepWeeks.where((w) => w.minutes != null).lastOrNull;
  final sleptThis = slept == null ? null : thisWeek(slept.start);
  final watched = h.sleep.where(
    (n) =>
        n.source == SleepSource.watch &&
        n.day.compareTo(slept?.start ?? h.today) >= 0 &&
        n.day.compareTo(sleptThis == true ? h.today : monday) < 0,
  );
  final napped = h.napped.any(
    (d) => d.compareTo(slept?.start ?? h.today) >= 0 && d.compareTo(sleptThis == true ? h.today : monday) < 0,
  );
  // ab 31 Tagen wäre die Tageskurve ein Sägezahn, dann die Wochenmittel
  final weekly = days.length > 31;
  final doses = h.medsOn ? h.therapy.dose : const <DoseWindow>[];
  final better = [
    for (final e in s.activities)
      if ((e.diff, h.activityNames[e.activityId]) case (final diff?, final name?)) betterAfter(name, diff),
  ];

  return [
    if (closed && h.prefs.weekReviewOn)
      SectionCard(
        heading: weekHeading,
        children: [
          const Weekdays(),
          WeekCells(
            monday: monday,
            days: weekOf(s.statuses, first, monday),
            today: todayIn(monday, h.today),
            onDay: onDay,
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => onWeek(monday),
                icon: Icon(Icons.visibility_rounded, size: iconSize(context)),
                label: const Text('Ansehen'),
              ),
              if (daysBefore(lastMonday, -6).compareTo(first) >= 0)
                TextButton.icon(
                  onPressed: () => onWeek(lastMonday),
                  icon: Icon(Icons.arrow_back_rounded, size: iconSize(context)),
                  label: const Text(lastWeekName),
                ),
            ],
          ),
        ],
      ),
    if (h.prefs.moodOn && h.moods.any((m) => m.mood != null || m.drive != null))
      _MoodSection(
        first: h.from,
        last: h.today,
        mood: weekly ? [for (final w in s.moodWeeks) w.mood] : [for (final d in days) moods[d]?.mood?.toDouble()],
        drive: weekly ? [for (final w in s.moodWeeks) w.drive] : [for (final d in days) moods[d]?.drive?.toDouble()],
        week: feltThis == null ? null : moodWeekText(felt!.mood!, thisWeek: feltThis),
        label: moodLast == null ? null : lastEntryLabel(moodLast.start),
        marks: [
          for (final w in doses)
            weekly ? s.moodWeeks.indexWhere((m) => m.start == mondayOf(w.day)) : days.indexOf(w.day),
        ],
      ),
    if (done > 0)
      SectionCard(
        heading: doneHeading,
        children: [
          Bars(
            first: h.from,
            last: yesterday,
            values: [for (final b in s.doneDays.length > 31 ? s.doneWeeks : s.doneDays) b.done],
          ),
          _Line(doneText(s.doneDays.length, done)),
        ],
      ),
    if (hints.isNotEmpty) SectionCard(heading: hintsHeading, children: [for (final t in hints) _Line(t)]),
    if (s.waits.isNotEmpty)
      // wie bei den Medikamenten, sonst wird eine einzelne Zeile mit dem Abschnitt zu einem Knopf
      Semantics(
        explicitChildNodes: true,
        child: SectionCard(
          heading: waitsHeading,
          children: [
            Column(
              children: [
                for (final w in s.waits)
                  _WaitRow(
                    key: ValueKey(w.taskId),
                    line: waitLine(h.titles[w.taskId] ?? '', w.left, w.due),
                    onTap: () => onTask(w.taskId),
                  ),
              ],
            ),
            const _Line(waitsHint, soft: true),
          ],
        ),
      ),
    if (h.medsOn && (s.adherence.isNotEmpty || s.asNeeded.isNotEmpty || doses.isNotEmpty))
      // sonst verschmilzt TalkBack den Abschnitt mit einer einzelnen Dosis-Änderung zu einem Knopf
      Semantics(
        explicitChildNodes: true,
        child: SectionCard(
          heading: medsHeading,
          children: [
            for (final a in s.adherence)
              _Line(
                adherenceText(
                  chainText(
                    a.medId,
                    h.meds,
                    h.therapy.chainDoses,
                    h.therapy.pauses,
                    from: h.from,
                    to: h.today,
                    everyChange: false,
                  ),
                  a.taken,
                  a.due,
                ),
              ),
            for (final u in s.asNeeded)
              _Line(
                neededText(
                  chainText(
                    u.medId,
                    h.meds,
                    h.therapy.chainDoses,
                    h.therapy.pauses,
                    from: h.from,
                    to: h.today,
                    everyChange: false,
                  ),
                  u.count,
                ),
              ),
            for (final w in doses) _DoseRow(key: ValueKey(w.changeId), window: w, history: h, onTap: onDose),
          ],
        ),
      ),
    if (h.prefs.sleepOn && slept != null)
      SectionCard(
        heading: sleepHeading,
        children: [
          Semantics(
            container: true,
            label: sleptThis == null ? lastEntryLabel(slept.start) : null,
            child: Bars(first: h.from, last: yesterday, values: [for (final w in s.sleepWeeks) w.minutes], height: 64),
          ),
          if (sleptThis != null) ...[
            _Line(sleepWeekText(slept.minutes!, thisWeek: sleptThis, napped: napped)),
            if (watched.isNotEmpty) _Line(watchNightsText(watched.length)),
          ],
          ...diaryWeeks(h),
        ],
      ),
    for (final f in dayFieldSections(context, h, onWeight: onWeight))
      SectionCard(heading: f.heading, children: f.children),
    if (closed)
      SectionCard(
        heading: lookBackHeading,
        children: [
          for (final m in s.milestones) _Line(milestoneLine(m.total, m.day)),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: onGrid,
              icon: Icon(Icons.calendar_view_month_rounded, size: iconSize(context)),
              label: const Text('Alle Tage'),
            ),
          ),
        ],
      ),
    if (h.prefs.anxietyOn)
      SectionCard(
        heading: anxietyHeading,
        children: [
          if (s.anxiety case final a?) ...[
            _Line(anxietyCount(a.count, a.meanStrength)),
            for (final t in a.triggers) _Line(triggerText(t)),
            for (final h in a.helped) _Line(helpText(h)),
          ],
          // ohne die Lücken des Abschnitts, sonst wirken einzeilige Einträge luftiger als zweizeilige
          if (h.anxiety.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _Line(addToEntry, soft: true),
                for (final row in h.anxiety)
                  _AnxietyRow(
                    key: ValueKey(row.id),
                    row: row,
                    onTap: () => onChangeAnxiety(row),
                    onDelete: () => onDropAnxiety(row),
                  ),
              ],
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: onAnxiety,
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Eintrag'),
            ),
          ),
        ],
      ),
    if (h.prefs.activitiesOn)
      SectionCard(
        heading: activitiesHeading,
        children: [
          if (better.isNotEmpty) ...[const _Line(betterAfterLead), for (final t in better) _Line(t)],
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: onActivities,
              icon: Icon(Icons.list_rounded, size: iconSize(context)),
              label: const Text('Alle Aktivitäten'),
            ),
          ),
        ],
      ),
  ];
}

class _WaitRow extends StatelessWidget {
  const _WaitRow({super.key, required this.line, required this.onTap});

  final String line;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    minTileHeight: 48,
    title: Text(line, style: Theme.of(context).textTheme.bodyLarge, semanticsLabel: '$line, Aufgabe öffnen'),
    trailing: Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft),
    onTap: onTap,
  );
}

// so weit schaut Rust vor und nach einer neuen Dosis
const _doseDays = 14;

class _DoseRow extends StatelessWidget {
  const _DoseRow({super.key, required this.window, required this.history, required this.onTap});

  final DoseWindow window;
  final History history;
  final ValueChanged<DoseChange> onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final change = history.doses[window.changeId]!;
    String name(DoseChange c) => history.meds[c.medId]!.name;
    final others = [for (final id in window.overlaps) history.doses[id]!];
    final day = window.day;
    // until zählt nicht mit, heute auch nicht
    bool napped(String from, String until) =>
        history.napped.any((d) => d.compareTo(from) >= 0 && d.compareTo(until) < 0 && d.compareTo(history.today) < 0);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(doseChangeText(name(change), change), style: type.bodyLarge),
      subtitle: Text(
        [
          doseWindowText(
            window,
            today: history.today,
            mood: history.prefs.moodOn,
            sleep: history.prefs.sleepOn,
            nappedBefore: napped(daysBefore(day, _doseDays), day),
            nappedAfter: napped(day, daysBefore(day, -_doseDays)),
          ),
          if (others.isNotEmpty) overlapText([for (final o in others) (name(o), o)]),
        ].join('\n'),
        style: type.bodyMedium!.copyWith(color: p.inkSoft),
      ),
      trailing: Icon(Icons.chevron_right_rounded, color: p.inkSoft),
      onTap: () => onTap(change),
    );
  }
}

// Wischen oder das Kreuz löschen, die Snackbar holt den Eintrag zurück
class _AnxietyRow extends StatelessWidget {
  const _AnxietyRow({super.key, required this.row, required this.onTap, required this.onDelete});

  final AnxietyRow row;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final line = anxietyLine(row.at, row.strength, row.minutes, row.trigger, after: row.after, helped: row.helped);
    return Dismissible(
      key: ValueKey('swipe-${row.id}'),
      onDismissed: (_) => onDelete(),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              container: true,
              button: true,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Text(
                    line,
                    style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft),
                    semanticsLabel: '$line, ergänzen',
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            onPressed: onDelete,
            tooltip: '$line löschen',
            icon: Icon(Icons.close_rounded, color: p.inkSoft, size: 20),
          ),
        ],
      ),
    );
  }
}

// der nächste Termin ab heute; ohne ihn nur der Weg zur Liste und zum PDF
class _Appts extends StatelessWidget {
  const _Appts({
    required this.appt,
    required this.open,
    required this.onPrep,
    required this.onPdf,
    required this.onAll,
  });

  final Appointment? appt;
  final int open;
  final ValueChanged<String> onPrep;
  final VoidCallback onPdf;
  final VoidCallback onAll;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final appt = this.appt;
    final soft = type.bodyMedium!.copyWith(color: p.inkSoft);
    return SectionCard(
      heading: apptsHeading,
      children: [
        if (appt != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(appt.title, style: type.titleMedium),
              const SizedBox(height: 2),
              Text(apptWhen(appt.at), style: soft),
              const SizedBox(height: 4),
              Text(openNotesText(open), style: soft),
            ],
          )
        else
          const _Line(noAppt, soft: true),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (appt != null)
              OutlinedButton.icon(
                onPressed: () => onPrep(appt.id),
                icon: Icon(Icons.checklist_rounded, size: iconSize(context)),
                label: const Text('Vorbereiten'),
              ),
            OutlinedButton.icon(
              onPressed: onPdf,
              icon: Icon(Icons.share_rounded, size: iconSize(context)),
              label: const Text('PDF teilen'),
            ),
            TextButton.icon(
              onPressed: onAll,
              icon: Icon(Icons.list_rounded, size: iconSize(context)),
              label: const Text('Alle Termine'),
            ),
          ],
        ),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.text, {this.soft = false});

  final String text;
  final bool soft;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyLarge!;
    return Text(text, style: soft ? style.copyWith(color: Palette.of(context).inkSoft) : style);
  }
}

class _MoodSection extends StatelessWidget {
  const _MoodSection({
    required this.first,
    required this.last,
    required this.mood,
    required this.drive,
    required this.week,
    required this.label,
    required this.marks,
  });

  final String first;
  final String last;
  final List<double?> mood;
  final List<double?> drive;
  final String? week;
  final String? label;
  final List<int> marks;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final withDrive = drive.any((d) => d != null);
    return SectionCard(
      heading: moodHeading,
      children: [
        if (withDrive || marks.isNotEmpty)
          ExcludeSemantics(
            child: Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                _Key(moodHeading, color: p.ink, size: const Size(16, 2.5)),
                if (withDrive) _Key(driveName, color: p.inkSoft, size: const Size(16, 1.5)),
                if (marks.isNotEmpty) _Key(doseMarkName, color: p.inkSoft, size: const Size(1, 14)),
              ],
            ),
          ),
        Semantics(
          container: true,
          label: week == null ? label : null,
          child: MoodChart(first: first, last: last, mood: mood, drive: drive, marks: marks),
        ),
        if (week != null) _Line(week!),
      ],
    );
  }
}

class _Key extends StatelessWidget {
  const _Key(this.text, {required this.color, required this.size});

  final String text;
  final Color color;
  final Size size;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: size.width,
          height: size.height,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(size.shortestSide)),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(text, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
        ),
      ],
    );
  }
}
