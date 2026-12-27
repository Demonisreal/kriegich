import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/sleep_plan.dart';
import '../../src/rust/api/sleep_plan.dart';
import '../../theme.dart';
import '../history/labels.dart' show weekSpan;
import '../shell/section_card.dart';
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart' show daysBefore;
import 'labels.dart';

typedef PastWeek = ({String start, PlanWeek week});

// abgeschlossene Wochen ab dem Start, die neueste zuerst
List<PastWeek> pastWeeks(SleepProgram p, List<SleepRow> nights, String day, String timeZone) => [
  for (var back = daysFrom(p.startDay, day) ~/ 7 - 1; back >= 0; back--)
    if (daysBefore(p.startDay, -7 * back) case final start) (start: start, week: _week(p, nights, start, timeZone)),
];

PlanWeek _week(SleepProgram p, List<SleepRow> nights, String start, String timeZone) => sleepWeek(
  up: p.upMin,
  floor: p.floorMin,
  nights: [
    for (final n in nights)
      // die Nacht zum Starttag lag noch vor dem Programm
      if (n.day.compareTo(p.startDay) > 0) planNight(n),
  ],
  start: start,
  timeZone: timeZone,
);

class WeekLines extends StatelessWidget {
  const WeekLines(this.week, {super.key, required this.floor});

  final PlanWeek week;
  // Untergrenze des Programms in Minuten
  final int floor;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in weekLines(week))
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(line, style: type.bodyLarge),
          ),
        if (weekNote(week.note, floor) case final note?)
          Text(note, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
      ],
    );
  }
}

class EarlierWeeksScreen extends StatelessWidget {
  const EarlierWeeksScreen(this.weeks, {super.key, required this.floor});

  final List<PastWeek> weeks;
  final int floor;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text(earlierWeeks)),
    body: ListView(
      padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
      children: [
        for (final w in weeks)
          SectionCard(
            heading: weekSpan(w.start),
            children: [WeekLines(w.week, floor: floor)],
          ),
      ],
    ),
  );
}

// Satz für den Wochenrückblick; null, wenn kein Programm lief oder nichts eingetragen ist
Future<String?> reviewSleep(AppDb db, String monday) async {
  final prefs = await db.prefs();
  if (!prefs.sleepPlanOn || !prefs.sleepOn) return null;
  final sunday = daysBefore(monday, -6);
  final p = await db.programIn(monday, sunday);
  if (p == null) return null;
  // vor dem Start und nach dem Ende galt keine Aufstehzeit
  final from = p.startDay.compareTo(monday) > 0 ? p.startDay : monday;
  final to = p.endedDay == null || p.endedDay!.compareTo(sunday) > 0 ? sunday : p.endedDay!;
  return reviewSleepText(_week(p, await db.sleepBetween(from, to), monday, prefs.timeZone));
}
