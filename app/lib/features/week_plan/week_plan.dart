import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/db.dart';
import '../../data/week_plan.dart';
import '../history/day_grid.dart' show mondayOf;
import '../today/today.dart';
import 'week_plan_screen.dart';

const weekPlanHeading = 'Woche planen';
const weekPlanOff = 'Aus heißt: kein Vorschlag für die Woche. Was schon geplant ist, bleibt gespeichert.';
const weekPlanNote = 'Haushalt und Essen, verteilt nach Kraft und Terminen';
const planNextWeek = 'Nächste Woche planen';
const smallNote = 'In der kleineren Ansicht schlage ich nichts vor.';
const planTurned = 'Ein neuer Tag hat angefangen. Es wurde nichts geändert.';
const planGone = 'Der Vorschlag ist inzwischen ein anderer. Es wurde nichts geändert.';
// steht statt „Deine Woche ist rum.“ auf „Heute“, wenn der Rückblick aus ist
const weekAskText = 'Soll ich dir die Woche vorschlagen?';

const loadNames = {Load.little: 'Wenig', Load.some: 'Etwas', Load.much: 'Mehr'};

// der Sonntag, bis zu dem gerade geplant wird; sonntags schon der nächste
String weekEnd(String today) =>
    daysBefore(mondayOf(DateTime.parse(today).weekday == DateTime.sunday ? nextDay(today) : today), -6);

Future<String> weekStatus(AppDb db) async {
  if (!(await db.prefs()).weekPlanOn) return 'Aus';
  return await db.weekAccepted(weekEnd(await db.today())) ? 'Bis Sonntag geplant' : 'Noch kein Plan';
}

// sundayEvening kommt aus der Brücke, dismissed sind die Merker von heute
Future<bool> weekAskDue(
  AppDb db,
  Setting prefs,
  String day, {
  required bool sunday,
  required Set<String> dismissed,
}) async =>
    sunday &&
    prefs.weekPlanOn &&
    !prefs.weekReviewOn &&
    (prefs.householdOn || prefs.foodOn) &&
    !dismissed.contains('week-row') &&
    !await db.weekAccepted(weekEnd(day));

Future<void> openWeekPlan(
  BuildContext context,
  AppDb db,
  ValueListenable<Today?> live,
  Calendars calendars, {
  required VoidCallback onAreas,
}) => Navigator.push(
  context,
  MaterialPageRoute<void>(
    builder: (_) => WeekPlanScreen(db: db, live: live, calendars: calendars, onAreas: onAreas),
  ),
);
