import 'dart:convert';

import 'package:drift/drift.dart';

import '../src/rust/api/tasks.dart' show RepeatKind;
import 'db.dart';
import 'makeover_tables.dart';

// eine mitgelieferte Idee aus assets/makeover/de.json, die Titel gibt es dort nur einmal
class RoomSketch {
  RoomSketch.read(Map<String, dynamic> j)
    : title = j['title'] as String,
      effect = j['effect'] as String,
      steps = [for (final s in j['steps'] as List) (text: s['text'] as String, minutes: s['minutes'] as int)],
      buys = [for (final b in j['buys'] as List? ?? const []) (name: b['name'] as String, euros: b['euros'] as int)],
      buyAfter = j['buyAfter'] as int? ?? 0,
      drill = j['drill'] == true,
      paint = j['paint'] == true;

  final String title;
  final String effect;
  final List<({String text, int minutes})> steps;
  final List<({String name, int euros})> buys;
  // so viele Schritte kommen vor dem Einkauf, etwa das Messen
  final int buyAfter;
  final bool drill;
  final bool paint;

  List<SketchStep> get plan => [
    for (final s in steps.take(buyAfter)) (text: s.text, minutes: s.minutes, euros: null),
    for (final b in buys) (text: '${b.name} besorgen', minutes: null, euros: b.euros),
    for (final s in steps.skip(buyAfter)) (text: s.text, minutes: s.minutes, euros: null),
  ];
}

// Minuten oder, beim Einkauf, der Preis
typedef SketchStep = ({String text, int? minutes, int? euros});

typedef Started = ({String title, bool running});

extension MakeoverRows on AppDb {
  Stream<void> get makeoverChanges =>
      tableUpdates(TableUpdateQuery.onAllTables([makeoverIdeas, tasks, taskAways, completions, moods, settings]));

  // Ideen ohne Foto, deren Aufgabe es noch gibt
  Future<List<Started>> startedSketches() async {
    final rows =
        await (select(makeoverIdeas).join([innerJoin(tasks, tasks.id.equalsExp(makeoverIdeas.taskId))])
              ..where(
                makeoverIdeas.makeoverId.isNull() &
                    makeoverIdeas.state.equalsValue(MakeoverState.picked) &
                    makeoverIdeas.deletedAt.isNull() &
                    tasks.deletedAt.isNull(),
              )
              ..orderBy([OrderingTerm.asc(makeoverIdeas.id)]))
            .get();
    final ids = [for (final r in rows) r.readTable(tasks).id];
    final done = {
      for (final c in await (select(completions)..where((c) => c.taskId.isIn(ids) & c.deletedAt.isNull())).get())
        c.taskId,
    };
    final putAway = {
      for (final MapEntry(:key, :value) in (await aways()).entries)
        if (value.any((a) => a.toDay == null)) key,
    };
    return [
      for (final (i, r) in rows.indexed)
        (title: r.readTable(makeoverIdeas).title, running: !done.contains(ids[i]) && !putAway.contains(ids[i])),
    ];
  }

  Future<Future<void> Function()> startSketch(RoomSketch sketch, {required String day, required int minutes}) =>
      transaction(() async {
        final task = await saveTask(
          TasksCompanion(
            title: Value(sketch.title),
            area: const Value(Area.haushalt),
            repeatKind: const Value(RepeatKind.once),
            startDay: Value(day),
            minutes: Value(minutes),
          ),
          [for (final s in sketch.plan) StepDraft(s.text)],
        );
        final id = newId();
        await into(makeoverIdeas).insert(
          MakeoverIdeasCompanion.insert(
            id: id,
            position: 0,
            title: sketch.title,
            effect: sketch.effect,
            steps: jsonEncode([
              for (final s in sketch.steps) {'text': s.text, 'minutes': s.minutes},
            ]),
            buys: Value(
              jsonEncode([
                for (final b in sketch.buys) {'name': b.name, 'euros': b.euros},
              ]),
            ),
            drill: Value(sketch.drill),
            paint: Value(sketch.paint),
            state: const Value(MakeoverState.picked),
            taskId: Value(task),
            updatedAt: DateTime.now(),
          ),
        );
        return () => transaction(() async {
          final now = DateTime.now();
          await deleteTask(task);
          await (update(
            makeoverIdeas,
          )..where((i) => i.id.equals(id))).write(MakeoverIdeasCompanion(deletedAt: Value(now), updatedAt: Value(now)));
        });
      });
}
