import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/stats.dart';
import '../../theme.dart';
import '../sleep/week_part.dart' show reviewSleep;
import '../today/today.dart';
import '../week_plan/week_plan.dart' show planNextWeek;
import 'charts.dart';
import 'day_grid.dart';
import 'day_screen.dart';
import 'history.dart' show statsInput;
import 'labels.dart';

// Wochenrückblick, ohne Vergleich mit anderen Wochen
class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key, required this.db, required this.monday, this.onPlan, this.onUndo});

  final AppDb db;
  final String monday;
  // null, wenn „Woche planen“ aus ist
  final VoidCallback? onPlan;
  // nachgetragen und zurückgenommen, als diese Seite schon zu war
  final VoidCallback? onUndo;

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  String? _today;
  WeekReview? _review;
  bool _moodOn = false;
  bool _activitiesOn = false;
  Map<String, String> _names = const {};
  String? _slept;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = widget.db;
    final (today, input, prefs, names, slept) = await db.transaction(() async {
      final today = await db.today();
      return (
        today,
        await statsInput(db, today, widget.monday),
        await db.prefs(),
        await db.activityNames(),
        await reviewSleep(db, widget.monday),
      );
    });
    WeekReview? review;
    var failed = false;
    try {
      review = input == null ? null : await weekReview(input: input, monday: widget.monday);
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _today = today;
      _review = review;
      _moodOn = prefs.moodOn;
      _activitiesOn = prefs.activitiesOn;
      _names = names;
      _slept = slept;
      _failed = failed;
    });
  }

  Future<void> _open(String day) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => DayScreen(
          db: widget.db,
          day: day,
          onUndo: () {
            if (mounted) _load();
            widget.onUndo?.call();
          },
        ),
      ),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final today = _today;
    final review = _review;
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final now = today == null ? null : mondayOf(today);
    final title = widget.monday == now
        ? weekHeading
        : now != null && widget.monday == daysBefore(now, 7)
        ? lastWeekName
        : 'Woche ab ${dayAndMonth(widget.monday)}';
    final moods = [for (final m in review?.moods ?? const <int?>[]) m?.toDouble()];
    final word = _moodOn ? review?.good?.word : null;
    final act = _activitiesOn ? review?.good?.activity : null;
    final actName = act == null ? null : _names[act.activityId];

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: today == null
          ? null
          : ListView(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
              children: [
                Text(weekSpan(widget.monday), style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                if (_failed) ...[
                  const SizedBox(height: 20),
                  Text(historyFailed, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                ],
                if (review != null) ...[
                  const SizedBox(height: 20),
                  const Weekdays(),
                  const SizedBox(height: 6),
                  WeekCells(
                    monday: widget.monday,
                    days: review.statuses,
                    today: todayIn(widget.monday, today),
                    onDay: _open,
                  ),
                  if (review.done > 0) ...[
                    const SizedBox(height: 20),
                    Text(weekDoneText(review.done), style: type.bodyLarge),
                  ],
                  if (_moodOn && moods.any((m) => m != null)) ...[
                    const Heading(moodHeading),
                    Semantics(
                      container: true,
                      label: weekMoodText(widget.monday, review.moods),
                      child: MoodChart(
                        first: widget.monday,
                        last: daysBefore(widget.monday, -6),
                        mood: moods,
                        drive: List.filled(7, null),
                      ),
                    ),
                  ],
                  if (word != null) ...[
                    const SizedBox(height: 20),
                    Text(goodMomentText(word.day, word.word), style: type.bodyLarge),
                  ] else if (act != null && actName != null) ...[
                    const SizedBox(height: 20),
                    Text(goodActivityText(act.day, actName, act.before, act.after), style: type.bodyLarge),
                  ],
                ],
                if (_slept case final slept?) ...[const SizedBox(height: 20), Text(slept, style: type.bodyLarge)],
                if (widget.onPlan case final plan?) ...[
                  const SizedBox(height: 28),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: plan,
                      icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
                      label: const Text(planNextWeek),
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}
