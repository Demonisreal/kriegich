import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';

import '../../data/db.dart';
import '../../src/rust/api/tasks.dart';

const householdHeading = 'Haushalt';
const householdOff =
    'Aus heißt: keine Haushaltssache in Heute, kein Haushalt unter Aufgaben. Deine Räume bleiben gespeichert.';
// die 10 steht in Rust als SHORT_MIN
const shortOnly =
    'Bei wenig Antrieb schlägt Kriegich nur Sachen bis 10\u00a0min vor. Sachen ohne Dauer sind dann nicht dabei.';

typedef ChoreIdea = ({String title, int every, int? minutes});
// chores entstehen mit dem Raum, ideas stehen erst unter „+ Sache“
typedef RoomIdea = ({String name, List<ChoreIdea> chores, List<ChoreIdea> ideas});

class RoomIdeas {
  RoomIdeas(this.rooms, this.other);

  final List<RoomIdea> rooms;
  // für Räume mit eigenem Namen
  final List<ChoreIdea> other;

  RoomIdea? named(String name) => rooms.where((r) => sameName(r.name, name)).firstOrNull;

  List<ChoreIdea> choresFor(String room) => switch (named(room)) {
    final r? => [...r.chores, ...r.ideas],
    null => other,
  };
}

bool sameName(String a, String b) => a.trim().toLowerCase() == b.trim().toLowerCase();

Future<RoomIdeas> loadRoomIdeas() async {
  final json = jsonDecode(await rootBundle.loadString('assets/household/de.json')) as Map<String, dynamic>;
  List<ChoreIdea> chores(Object? list) => [
    for (final c in (list as List).cast<Map<String, dynamic>>())
      (title: c['title'] as String, every: c['every'] as int, minutes: c['minutes'] as int?),
  ];
  return RoomIdeas([
    for (final r in (json['rooms'] as List).cast<Map<String, dynamic>>())
      (name: r['name'] as String, chores: chores(r['chores']), ideas: chores(r['ideas'])),
  ], chores(json['other']));
}

// Haushaltssachen sind nie fällig, erinnern nie, fragen nie nach einem Nachweis und stehen nie im Kalender
TasksCompanion inRoom(TasksCompanion task, String room, {required int every, required int? minutes}) => task.copyWith(
  area: const Value(Area.haushalt),
  roomId: Value(room),
  minutes: Value(minutes),
  repeatKind: const Value(RepeatKind.loose),
  weekdays: const Value(0),
  perWeek: const Value(0),
  everyN: Value(every),
  timeMin: const Value(null),
  calendarSync: const Value(false),
  reminderLevel: const Value(Reminder.off),
  proofMode: const Value(Proof.none),
  cue: const Value(''),
);

Future<String> addChore(AppDb db, String room, ChoreIdea chore) async => db.saveTask(
  inRoom(
    TasksCompanion(title: Value(chore.title), startDay: Value(await db.today())),
    room,
    every: chore.every,
    minutes: chore.minutes,
  ),
  const [],
);

// mit dem Rhythmus, den die Aufgabe schon hatte; saveTask löscht Teilschritte, die nicht mitkommen
Future<void> moveInto(AppDb db, Task task, String room) async => db.saveTask(
  inRoom(
    TasksCompanion(id: Value(task.id)),
    room,
    every: task.everyN,
    minutes: task.minutes,
  ),
  [for (final s in await db.steps(taskId: task.id)) StepDraft(s.title, id: s.id)],
);

Future<String> addRoom(AppDb db, String name, List<ChoreIdea> chores) => db.transaction(() async {
  final id = await db.addRoom(name);
  for (final c in chores) {
    await addChore(db, id, c);
  }
  return id;
});
