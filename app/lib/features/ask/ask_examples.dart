import 'dart:math' as math;

import '../../data/db.dart';
import '../../data/journeys.dart';
import '../../data/medical_words.dart';
import '../../data/money.dart';
import '../../data/plants.dart';
import '../../data/stash.dart';
import '../../src/rust/api/ask.dart' show AskName, AskRead, AskTopic;
import '../../data/ask.dart';
import '../../src/rust/api/plants.dart' show PlantAct;
import '../shell/suggestions.dart' show journeyPlaces;
import '../today/today.dart' show daysBefore, monthNames;

const examplesShown = 6;

// nur Fragen mit einer Antwort; die ersten sechs kommen aus sechs Bereichen
Future<List<String>> askExamples(AppDb db, DateTime now, List<AskName> names) async => [
  for (final question in await _questions(db, now))
    // ein Titel wie „Am Montag Tonne raus“ kippt die ganze Frage
    if ((await db.readQuestion(question, now, names: names)).read == AskRead.sure) question,
];

Future<List<String>> _questions(AppDb db, DateTime now) => db.transaction(() async {
  final touchy = await db.medicalWords();
  final on = {...await db.askTopics()};
  final today = await db.today();
  final month = DateTime(now.year, now.month);
  final before = DateTime(now.year, now.month - 1);

  Iterable<String> names(Iterable<String> all) =>
      {for (final n in all) n.trim()}.where((n) => n.isNotEmpty && n.length <= 24 && !touchy(n)).take(4);

  final meals = on.contains(AskTopic.meals) ? await db.liveMeals() : const <Meal>[];
  final spent = on.contains(AskTopic.money) ? await db.spentFrom(calendarDay(before)) : const <Spent>[];
  final journeys = on.contains(AskTopic.journeys) && (await db.prefs()).journeyOn
      ? await db.liveJourneys()
      : const <Journey>[];
  final tasks = {
    for (final t in await db.liveTasks())
      if (!delicateTask(t, touchy)) t.id: t.title,
  };
  final done = [
    for (final c in await db.liveCompletions())
      if (tasks.containsKey(c.taskId)) c,
  ]..sort((a, b) => b.localDay.compareTo(a.localDay));
  final monday = daysBefore(today, DateTime.parse(today).weekday - 1);
  final kinds = [
    [for (final n in names(meals.reversed.map((m) => m.name))) 'Wann gab es zuletzt $n?'],
    [
      if (spent.any((s) => s.day.compareTo(calendarDay(month)) < 0))
        'Was habe ich im ${monthNames[before.month - 1]} für Essen ausgegeben?',
      if (spent.any((s) => s.day.compareTo(calendarDay(month)) >= 0)) 'Was habe ich diesen Monat ausgegeben?',
    ],
    [if (on.contains(AskTopic.stash) && (await db.stashed()).isNotEmpty) 'Was ist noch im Vorrat?'],
    [
      for (final n in names([
        for (final j in journeys.reversed)
          if (j.startDay.compareTo(today) <= 0 && !journeyPlaces.contains(j.place)) j.place,
      ]))
        'Wann war ich zuletzt in $n?',
    ],
    [
      if (done.any((c) => c.localDay.compareTo(monday) < 0 && c.localDay.compareTo(daysBefore(monday, 7)) >= 0))
        'Was habe ich letzte Woche geschafft?',
      for (final n in names(done.map((c) => tasks[c.taskId]!))) 'Wann habe ich zuletzt $n gemacht?',
    ],
    [
      if (on.contains(AskTopic.shopping) && (await db.shoppingList()).any((row) => row.$1.doneAt == null))
        'Was steht auf der Einkaufsliste?',
    ],
    [
      if (on.contains(AskTopic.plants))
        if ({
              for (final e in await db.plantEvents())
                if (e.what == PlantAct.watered) e.plantId,
            }
            case final watered)
          for (final n in names([
            for (final p in await db.livePlants())
              if (watered.contains(p.id)) p.name,
          ]))
            'Wann habe ich zuletzt $n gegossen?',
    ],
    [
      if (on.contains(AskTopic.sleep) && (await db.sleepBetween(today, today)).isNotEmpty)
        'Wie lange habe ich letzte Nacht geschlafen?',
    ],
    [
      if (on.contains(AskTopic.appointments) && (await db.liveAppointments()).any((a) => a.at.isAfter(now)))
        'Wann ist mein nächster Termin?',
    ],
  ];
  final longest = kinds.fold(0, (most, k) => math.max(most, k.length));
  return [
    for (var i = 0; i < longest; i++)
      for (final k in kinds) ?k.elementAtOrNull(i),
  ];
});
