import 'package:material_ui/material_ui.dart';

import '../../data/car.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../notify/notifier.dart' show Notice, firstId;
import '../../src/rust/api/car.dart';
import '../money/deadline.dart';
import '../tasks/labels.dart' show daysFrom;
import 'car.dart';

String carText(CarAsk ask, DateTime now) {
  final month = monthOf(ask.day, calendarDay(now));
  return ask.over ? 'Die Plakette galt bis $month. Ein Termin geht jederzeit.' : 'Der TÜV gilt bis Ende $month.';
}

// null nach dem Ablauf, dann eilt nichts mehr
int? plaqueLeft(CarAsk ask, DateTime now) => ask.over ? null : daysFrom(calendarDay(now), ask.day);

Future<void> planCar(BuildContext context, AppDb db, CarAsk ask) =>
    answerRow(context, 'Angelegt: $inspectionTask', () => db.planInspection(ask));

Future<void> quietCarRow(BuildContext context, AppDb db, CarAsk ask, DateTime now) =>
    answerRow(context, 'Eine Woche Ruhe damit.', () => db.quietCar(ask, now));

const carPayload = 'car';
// gleich nach den Fristen, beide können am selben Tag kommen
const _plaque = 891;

List<DateTime> carTimes(
  ({String last, String quiet}) plaque, {
  required Setting prefs,
  required Map<String, DateTime?> silent,
  required DateTime now,
}) => [
  for (final at in noonPings(
    (silent) => carPingDays(lastDays: [plaque.last], silent: silent),
    prefs: prefs,
    silent: silent,
    now: now,
  ))
    if (calendarDay(at).compareTo(plaque.quiet) >= 0) at,
];

// weder Auto noch TÜV, die Leiste lesen auch andere
List<Notice> carNotices(List<DateTime> times) => [
  for (final at in times)
    (
      id: firstId(calendarDay(at)) + _plaque,
      at: at,
      title: deadlineNotice.title,
      body: deadlineNotice.body,
      channel: deadlineChannel,
      payload: carPayload,
    ),
];
