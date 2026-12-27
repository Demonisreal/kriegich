import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart' show appDayOf;
import '../../data/db.dart';
import '../../src/rust/api/therapy.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../history/appointments_screen.dart' show apptWhen;
import '../history/check_fields.dart' show FoldRow;
import '../history/form_sheet.dart';
import '../history/history.dart' show HistoryRange, fromFor, statsInput;
import '../history/labels.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show dateLabel;

// days neueste zuerst
typedef HomeworkLog = ({Task task, HomeworkCount count, List<String> days, Map<String, String> notes});

// neueste zuerst und aus den letzten 30 Tagen, bis auf older und notes
class TherapyMonth {
  const TherapyMonth({
    required this.prefs,
    required this.sessions,
    required this.homework,
    required this.situations,
    required this.older,
    required this.ratings,
    this.notes = const [],
    this.tension = const [],
    this.tensionToday = const [],
    this.diary = const [],
    this.fields = const [],
    this.skills = const [],
  });

  final Setting prefs;
  final List<(Appointment, SessionReview?)> sessions;
  final List<HomeworkLog> homework;
  final List<Situation> situations;
  final List<Situation> older;
  final List<(String, RatingSummary)> ratings;
  // offene Notizen für die nächste Stunde, älteste zuerst
  final List<AppointmentNote> notes;
  // DBT-Werkzeuge, Tage und Wochen aufsteigend; fields mit den entfernten
  final List<TensionDay> tension;
  final List<TensionRow> tensionToday;
  final List<DiaryFieldWeek> diary;
  final List<DiaryField> fields;
  final List<Skill> skills;

  bool get sessionOn => prefs.apptsOn && prefs.sessionOn;
}

// ob „Mehr“ die Kachel „Therapie“ zeigt
bool therapyOn(Setting p) => p.apptsOn && p.sessionOn || p.homeworkOn || p.situationsOn || p.ratingsOn || p.dbtOn;

Future<TherapyMonth> loadTherapyMonth(AppDb db) async {
  final (prefs, input, from, today, sessions, situations, tasks, names, done, notes, open, dbt) = await db.transaction(
    () async {
      final prefs = await db.prefs();
      final today = await db.today();
      final from = fromFor(HistoryRange.month, today, today);
      return (
        prefs,
        prefs.homeworkOn || prefs.ratingsOn || prefs.dbtOn ? await statsInput(db, today, from) : null,
        from,
        today,
        await db.pastSessions(DateTime.now()),
        await db.situationsBetween('', today),
        {for (final t in await db.allTasks()) t.id: t},
        await db.activityNames(),
        await db.liveCompletions(),
        await db.taskNotesBetween(from, today),
        prefs.apptsOn ? await db.openNotes() : const <AppointmentNote>[],
        prefs.dbtOn
            ? (
                today: await db.tensionBetween(today, today),
                fields: await db.allDiaryFields(),
                skills: await db.liveSkills(),
              )
            : null,
      );
    },
  );
  final counted = input == null ? null : await therapy(input: input, to: today);

  HomeworkLog log(Task task, HomeworkCount count) => (
    task: task,
    count: count,
    days: [
      for (final c in done)
        if (c.taskId == task.id && c.localDay.compareTo(from) >= 0) c.localDay,
    ]..sort((a, b) => b.compareTo(a)),
    notes: {
      for (final n in notes)
        if (n.taskId == task.id) n.day: n.note,
    },
  );

  return TherapyMonth(
    prefs: prefs,
    sessions: [
      for (final (appt, review) in sessions)
        if (appDayOf(appt.at, prefs.dayStartMin).compareTo(from) >= 0) (appt, review),
    ],
    homework: [
      for (final h in counted?.homework ?? const <HomeworkCount>[])
        if (tasks[h.taskId] case final task? when h.done > 0 || task.deletedAt == null) log(task, h),
    ],
    situations: [
      for (final s in situations.reversed)
        if (s.day.compareTo(from) >= 0) s,
    ],
    older: [
      for (final s in situations.reversed)
        if (s.day.compareTo(from) < 0) s,
    ],
    ratings: [
      for (final r in counted?.ratings ?? const <RatingSummary>[])
        if (r.mastery != null || r.pleasure != null)
          (r.subject.taskId == null ? names[r.subject.activityId]! : tasks[r.subject.taskId]!.title, r),
    ],
    notes: open,
    tension: counted?.tension ?? const [],
    tensionToday: dbt?.today ?? const [],
    diary: counted?.diary ?? const [],
    fields: dbt?.fields ?? const [],
    skills: dbt?.skills ?? const [],
  );
}

class SessionTile extends StatelessWidget {
  const SessionTile({super.key, required this.appt, required this.review, required this.due, required this.onTap});

  final Appointment appt;
  final SessionReview? review;
  final bool due;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final soft = due ? p.playerSoft : p.inkSoft;
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Panel(
          due: due,
          onTap: onTap,
          child: Row(
            children: [
              if (roomForSymbol(context)) ...[
                Symbol(Sym.therapy, size: 34, ink: p.ink, spark: apricot),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(apptWhen(appt.at), style: cardTitle(context)),
                    const SizedBox(height: 2),
                    Text(switch (review?.takeaway) {
                      null => 'Rückblick eintragen',
                      '' => 'Rückblick eingetragen',
                      final kept => kept,
                    }, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: soft)),
                  ],
                ),
              ),
              Icon(review == null ? Icons.edit_rounded : Icons.chevron_right_rounded, color: soft),
            ],
          ),
        ),
      ),
    );
  }
}

class HomeworkFold extends StatelessWidget {
  const HomeworkFold({super.key, required this.log, required this.onNote});

  final HomeworkLog log;
  final ValueChanged<String> onNote;

  @override
  Widget build(BuildContext context) {
    final bare = log.days.where((day) => !log.notes.containsKey(day)).toList();
    Widget row(String day) => ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(dateLabel(day)),
      subtitle: Text(log.notes[day] ?? homeworkQuestion),
      trailing: Icon(Icons.edit_rounded, size: iconSize(context)),
      onTap: () => onNote(day),
    );
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 2, 12, 2),
      child: FoldRow(
        title: log.task.title,
        brief: homeworkBrief(log.count.done, log.count.noteDays.length),
        children: [
          for (final day in log.days)
            if (log.notes.containsKey(day)) row(day),
          // täglich wären das bis zu 31 Zeilen
          if (bare.isNotEmpty)
            FoldRow(
              title: withoutNote(bare.length),
              brief: 'Notiz nachtragen',
              children: [for (final day in bare) row(day)],
            ),
        ],
      ),
    );
  }
}

class SituationRow extends StatelessWidget {
  const SituationRow({super.key, required this.row, required this.onTap, required this.onDelete});

  final Situation row;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: p.inkSoft);
    final feeling = feelingText(row.feeling, row.strength);
    return Dismissible(
      key: ValueKey('swipe-${row.id}'),
      onDismissed: (_) => onDelete(),
      child: Panel(
        padding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(row.situation, style: cardTitle(context)),
                    Text(momentText(row.at), style: soft),
                    if (feeling.isNotEmpty) Text('Gefühl: $feeling', style: soft),
                    if (row.thought case final thought?) Text('Gedanke: $thought', style: soft),
                    if (row.behavior case final behavior?) Text('Verhalten: $behavior', style: soft),
                  ],
                ),
              ),
            ),
            IconButton(
              onPressed: onDelete,
              tooltip: '${row.situation} löschen',
              icon: Icon(Icons.close_rounded, color: p.inkSoft, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

// null, wenn nichts gespeichert wurde; leer löscht die Notiz
Future<String?> askHomeworkNote(BuildContext context, {required String title, required String day, String? note}) =>
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _NoteSheet(title: title, day: day, note: note),
    );

class _NoteSheet extends StatefulWidget {
  const _NoteSheet({required this.title, required this.day, required this.note});

  final String title;
  final String day;
  final String? note;

  @override
  State<_NoteSheet> createState() => _NoteSheetState();
}

class _NoteSheetState extends State<_NoteSheet> {
  late final _note = TextEditingController(text: widget.note);

  @override
  void initState() {
    super.initState();
    _note.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return FormSheet(
      changed: _note.text != (widget.note ?? ''),
      foot: FilledButton.icon(
        onPressed: () => Navigator.pop(context, _note.text.trim()),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text(homeworkQuestion, style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(
          '${widget.title}\n${dateLabel(widget.day)}',
          style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
        ),
        const SizedBox(height: 16),
        Semantics(
          label: homeworkQuestion,
          child: TextField(
            controller: _note,
            autofocus: true,
            minLines: 2,
            maxLines: null,
            textCapitalization: TextCapitalization.sentences,
          ),
        ),
      ],
    );
  }
}
