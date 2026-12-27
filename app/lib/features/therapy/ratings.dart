import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/stats.dart' show RatingFact, Subject;
import '../../src/rust/api/therapy.dart';
import '../../theme.dart';
import '../history/check_fields.dart' show FoldRow, nothingYet;
import '../history/labels.dart';
import '../history/scale_part.dart';

// eine Erledigung oder ein Aktivitäts-Eintrag des Tags
typedef RatedEntry = ({Rated of, String name, Rating rating});

// aus task_ratings und activity_log; ob die Erledigung noch lebt, prüft hier niemand
Future<List<RatingFact>> ratingFacts(AppDb db, String from, String to) async => [
  for (final r in await db.taskRatingsBetween(from, to))
    RatingFact(
      day: r.day,
      subject: Subject(taskId: r.taskId),
      mastery: r.mastery,
      pleasure: r.pleasure,
    ),
  for (final a in await db.activityLogBetween(from, to))
    if (a.mastery != null || a.pleasure != null)
      RatingFact(
        day: a.day,
        subject: Subject(activityId: a.activityId),
        mastery: a.mastery,
        pleasure: a.pleasure,
      ),
];

Future<({List<RatedEntry> entries, Rated? pick})> loadRatedEntries(AppDb db, String day) => db.transaction(() async {
  final done = await db.liveCompletions();
  // andere Aufgaben wertet Rust nicht aus
  final homework = {
    for (final t in await db.allTasks())
      if (t.homework) t.id: t.title,
  };
  final names = await db.activityNames();
  final entries = <RatedEntry>[];
  final open = <RatingCandidate>[];

  Future<void> add(Rated of, Subject subject, String name, DateTime at) async {
    final rating = await db.rating(of);
    entries.add((of: of, name: name, rating: rating));
    if (rating == noRating) open.add(RatingCandidate(subject: subject, rated: of, atMs: at.millisecondsSinceEpoch));
  }

  for (final c in done.where((c) => c.localDay == day && homework.containsKey(c.taskId))) {
    await add(Rated(taskId: c.taskId, day: day), Subject(taskId: c.taskId), homework[c.taskId]!, c.doneAt);
  }
  for (final a in await db.activityLogBetween(day, day)) {
    await add(Rated(logId: a.id), Subject(activityId: a.activityId), names[a.activityId]!, a.startedAt);
  }

  final alive = {for (final c in done) (c.taskId, c.localDay)};
  final facts = [
    for (final r in await ratingFacts(db, await db.firstDay() ?? day, day))
      if (r.subject.taskId == null || alive.contains((r.subject.taskId, r.day))) r,
  ];
  return (entries: entries, pick: ratingPick(ratings: facts, candidates: open)?.rated);
});

class RatingChips extends StatelessWidget {
  const RatingChips({super.key, required this.name, required this.rating, required this.onChanged});

  final String name;
  final Rating rating;
  final ValueChanged<Rating> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Heading(masteryName),
        ScaleChips(
          about: '$name, $masteryName',
          picked: rating.mastery,
          onPick: (n) => onChanged((mastery: n, pleasure: rating.pleasure)),
        ),
        const Heading(pleasureName),
        ScaleChips(
          about: '$name, $pleasureName',
          picked: rating.pleasure,
          onPick: (n) => onChanged((mastery: rating.mastery, pleasure: n)),
        ),
      ],
    );
  }
}

String _brief(Rating rating) => rating == noRating ? nothingYet : ratingText(rating.mastery, rating.pleasure);

// unter der Nachher-Frage auf der Seite „Aktivitäten“
class RatingFold extends StatelessWidget {
  const RatingFold({super.key, required this.name, required this.rating, required this.onChanged});

  final String name;
  final Rating rating;
  final ValueChanged<Rating> onChanged;

  @override
  Widget build(BuildContext context) => FoldRow(
    about: name,
    title: ratingsHeading,
    brief: _brief(rating),
    children: [RatingChips(name: name, rating: rating, onChanged: onChanged)],
  );
}

// im Abend-Check: ein Eintrag, die anderen erst auf Tipp
class DayRatings extends StatefulWidget {
  const DayRatings({super.key, required this.entries, required this.pick, required this.onChanged});

  // mit dem Stand aus dem Entwurf
  final List<RatedEntry> entries;
  final Rated? pick;
  final void Function(Rated of, Rating rating) onChanged;

  @override
  State<DayRatings> createState() => _DayRatingsState();
}

class _DayRatingsState extends State<DayRatings> {
  late Rated? _of = widget.pick;
  var _listed = false;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final shown = widget.entries.where((e) => e.of == _of).firstOrNull;
    final others = widget.entries.length > (shown == null ? 0 : 1);
    return FoldRow(
      title: ratingsHeading,
      brief: shown == null ? 'alles bewertet' : '${shown.name}: ${_brief(shown.rating)}',
      children: [
        if (shown != null) ...[
          Semantics(header: true, child: Text(shown.name, style: type.bodyLarge)),
          RatingChips(name: shown.name, rating: shown.rating, onChanged: (r) => widget.onChanged(shown.of, r)),
        ],
        if (others && !_listed) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _listed = true),
              style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
              icon: Icon(Icons.list_rounded, size: iconSize(context)),
              label: const Text('Anderen bewerten'),
            ),
          ),
        ],
        if (_listed) ...[
          const Heading('Anderen bewerten'),
          for (final e in widget.entries)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(e.name),
              subtitle: Text(_brief(e.rating)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => setState(() {
                _of = e.of;
                _listed = false;
              }),
            ),
        ],
      ],
    );
  }
}
