import 'dart:math' as math;

import '../../data/cause.dart';
import '../../data/cook.dart';
import '../../data/db.dart';
import '../../data/focus.dart';
import '../../data/late.dart' show doneByMs;
import '../../data/med_plan.dart';
import '../../data/never.dart';
import '../../data/stash.dart';
import '../../data/signs.dart';
import '../../data/week_plan.dart';
import '../../src/rust/api/comeback.dart';
import '../../src/rust/api/day.dart';
import '../../src/rust/api/food.dart' show DishDay, FoodRowInput, ReadyDish, foodRow;
import '../../src/rust/api/household.dart';
import '../../src/rust/api/motivation.dart';
import '../../src/rust/api/questionnaire.dart';
import '../../src/rust/api/stash.dart' show StashReady;
import '../../src/rust/api/tag.dart';
import '../../src/rust/api/tasks.dart';
import '../../src/rust/api/therapy.dart' show ApptKind;
import '../../src/rust/api/week.dart' show choreToday;
import '../food/food.dart' show dishFact, mealFact;
import '../history/history.dart';
import '../shell/suggestions.dart' show activityIdeas;
import '../stash/stash.dart' show shelfOf;
import '../tasks/labels.dart' show wakeSlot;
import '../therapy/questionnaires.dart';
import '../week_plan/week_plan.dart' show weekAskDue;

class TodayTask {
  TodayTask(this.task, this.steps, this.day, this.due, List<String> done, {this.proofToday = Proof.none, this.focus})
    : period = stepPeriod(rule: ruleOf(task), day: day, done: done);

  final Task task;
  final List<Subtask> steps;
  final String day;
  final DueInfo due;
  final String period;
  // womit sie heute abgehakt ist
  final Proof proofToday;
  // läuft gerade ein Timer dafür
  final FocusRun? focus;

  bool stepDone(Subtask s) => s.donePeriod == period;

  bool get lastStepLeft => steps.where((s) => !stepDone(s)).length == 1;

  Subtask? get current => steps.where((s) => !stepDone(s)).firstOrNull;
}

class TodayMed {
  TodayMed(this.med, this.plan, this.open, this.lastTaken, this.stock, {required this.canOrder});

  final Med med;
  final MedPlan plan;
  // aus Rust, deckt auch heute verschobene Einnahmezeiten ab
  final List<int> open;
  // die zuletzt genommene Einnahme von heute, die der volle Haken zurücknimmt
  final int? lastTaken;
  // null, solange nichts gezählt ist
  final Stock? stock;
  // knapp, und seit der letzten Zählung gab es keine Aufgabe dafür
  final bool canOrder;

  int? get nextSlot => open.firstOrNull;

  bool get done => open.isEmpty;

  List<int> get slots => [for (final (s, _) in plan) s];

  double piecesAt(int slot) => plan.firstWhere((e) => e.$1 == slot).$2;

  MedPlan get openPlan => [for (final s in open) (s, piecesAt(s))];
}

// die eine Haushaltssache für heute; more heißt, „Andere Sache“ findet noch eine
typedef TodayChore = ({TodayTask entry, bool more});

// planned: steht heute im Plan, sonst ein Vorschlag, den es zuletzt am lastDay gab
// ready liegt im Vorrat und kommt statt eines Gerichts
typedef TodayFood = ({Dish? dish, StashItem? ready, bool planned, bool warm, String? lastDay});

typedef _Kitchen = ({
  List<Dish> dishes,
  List<Meal> meals,
  List<(PlanDay, Dish)> plan,
  List<Pot> pots,
  StashItem? ready,
  List<ReadyDish> cooked,
});

class Today {
  Today({
    required this.day,
    required this.prefs,
    required this.goal,
    required this.open,
    required this.done,
    required this.meds,
    required this.hasTasks,
    required this.standing,
    required this.tomorrowOff,
    required this.autoOn,
    required this.withReminder,
    required this.titles,
    required this.dismissed,
    required this.checkDue,
    required this.checkDone,
    required this.nightDue,
    this.watched,
    required this.appointmentTitles,
    required this.seenMilestones,
    required this.weekRowDue,
    required this.questionnairePicks,
    required this.sessionsDue,
    required this.chore,
    required this.roomNames,
    this.food,
    this.idea,
    this.comebackDue = false,
    this.weekAsk = false,
    this.small,
    this.orders = const {},
    this.focus,
  });

  final String day;
  final Setting prefs;
  final int goal;
  final List<TodayTask> open;
  final List<TodayTask> done;
  // nur die heute fälligen, offene zuerst nach der nächsten Einnahmezeit
  final List<TodayMed> meds;
  final bool hasTasks;
  // null, solange es noch kein Ziel gibt (vor dem Onboarding)
  final Standing? standing;
  final bool tomorrowOff;
  final bool autoOn;
  // irgendeine Aufgabe mit Erinnerungsstufe, dann fragt die Heute-Ansicht einmal nach der Erlaubnis
  final bool withReminder;
  // für den Stichwort-Vorschlag, der verschwindet, sobald es die Aufgabe gibt
  final Set<String> titles;
  // „Nein danke“ zu Vorschlägen an diesem Tag
  final Set<String> dismissed;
  // ab 18:00 bis zur Tagesgrenze, sagt Rust
  final bool checkDue;
  // heute steht schon Stimmung oder Schlaf drin
  final bool checkDone;
  // Schlaftagebuch an, noch ohne Eintrag und laut Rust noch Morgen
  final bool nightDue;
  // Schlaf der letzten Nacht in Minuten, solange er nur von der Uhr stammt
  final int? watched;
  // Termine des App-Tags, damit „Vorbereiten“ nach dem Anlegen verschwindet
  final Set<String> appointmentTitles;
  final Set<int> seenMilestones;
  // Sonntag ab 18:00 bis zur Tagesgrenze, sagt Rust
  final bool weekRowDue;
  // die gewählten Bögen; ob einer dran ist, sagt Rust im build, wenn die anderen Zeilen feststehen
  final List<DuePick> questionnairePicks;
  // Stunden von heute ohne Rückblick, frühestens eine Stunde nach Beginn, sagt Rust
  final List<Appointment> sessionsDue;
  final TodayChore? chore;
  final Map<String, String> roomNames;
  final TodayFood? food;
  // Name einer Aktivität, nur ohne Aufgaben für heute
  final String? idea;
  // nach einer Pause, bis Mika antwortet
  final bool comebackDue;
  // fragt sonntagabends nach dem Wochenplan, wenn der Rückblick aus ist
  final bool weekAsk;
  // die laufende kleinere Ansicht
  final SmallView? small;
  // offene Aufgaben „Rezept holen“
  final Set<String> orders;
  // auch zu einer Aufgabe, die heute gar nicht mehr ansteht
  final FocusRun? focus;

  // „Heute geht nichts“ endet mit dem Ziel, eine Tablette allein reicht nicht; die kleinere Ansicht bleibt
  bool get _resting =>
      (standing?.quietToday ?? false) && (small != null || standing!.today != DayStatus.reached || done.isEmpty);

  bool get _unfolded => dismissed.contains(calmOpenKey);

  // die Aufgabenliste ist weggeräumt
  bool get calmView => _resting && open.isNotEmpty && !_unfolded;

  bool get canFold => _resting && open.isNotEmpty && _unfolded;

  bool get ordersOn => !_resting || _unfolded || small != null;

  List<String> get openIds => [for (final t in open) t.task.id];

  List<String> get skipped => [
    for (final what in dismissed)
      if (what.startsWith(skipPrefix)) what.substring(skipPrefix.length),
  ];

  // nur mit „Nur eine Sache“ und solange dahinter noch etwas wartet
  late final OneThing? one = calmView || !dismissed.contains(oneThingKey) || (open.length < 2 && chore == null)
      ? null
      : oneThing(open: openIds, skipped: skipped);

  // die offenen Aufgaben, die dastehen
  late final List<TodayTask> shown = calmView
      ? [
          for (final t in open)
            if (small != null && orders.contains(t.task.id)) t,
        ]
      : one == null
      ? open
      : [open.firstWhere((t) => t.task.id == one!.id)];

  // an schweren Tagen soll Abhaken ein Tipp bleiben
  bool asksProof(TodayTask t) =>
      askedProof(t.task) != Proof.none && t.task.roomId == null && small == null && !(standing?.quietToday ?? false);

  TodayTask? get next => calmView ? null : shown.firstOrNull;

  // vor dem Einrichten
  bool get fresh => !prefs.onboarded && !hasTasks;

  bool get apptsOn => prefs.apptsOn;

  bool get weekReviewOn => prefs.weekReviewOn;

  bool get questionnairesOn => prefs.questionnairesOn;

  int? get milestone => standing?.milestone;

  bool get milestoneSeen => milestone == null || seenMilestones.contains(milestone);

  // neben „geschafft“ oder „nichts fällig“ passt „Heute reicht eine Sache.“ nicht
  bool get welcome => comebackDue && standing?.today == DayStatus.open;

  // der Wiedereinstieg ist heute beantwortet, danach fragt „Heute“ fast nichts mehr
  bool get backToday => prefs.backDay == day;

  bool get moodOn => prefs.moodOn;

  bool get sleepOn => prefs.sleepOn;
}

const _weekdays = ['Montag', 'Dienstag', 'Mittwoch', 'Donnerstag', 'Freitag', 'Samstag', 'Sonntag'];
const _months = ['Jan.', 'Feb.', 'März', 'Apr.', 'Mai', 'Juni', 'Juli', 'Aug.', 'Sept.', 'Okt.', 'Nov.', 'Dez.'];
const monthNames = [
  'Januar',
  'Februar',
  'März',
  'April',
  'Mai',
  'Juni',
  'Juli',
  'August',
  'September',
  'Oktober',
  'November',
  'Dezember',
];

String dateLabel(String day) {
  final d = DateTime.parse(day);
  return '${_weekdays[d.weekday - 1]}, ${d.day}. ${_months[d.month - 1]}';
}

String weekdayOf(String day) => _weekdays[DateTime.parse(day).weekday - 1];

String dayAndMonth(String day) {
  final d = DateTime.parse(day);
  // geschützt, sonst steht bei großer Schrift „10.“ allein am Zeilenende
  return '${d.day}.\u00a0${monthNames[d.month - 1]}';
}

String nextDay(String day) =>
    DateTime.parse('${day}T00:00:00Z').add(const Duration(days: 1)).toIso8601String().substring(0, 10);

String daysBefore(String day, int n) =>
    DateTime.parse('${day}T00:00:00Z').subtract(Duration(days: n)).toIso8601String().substring(0, 10);

// 00:30 gehört bei Tagesgrenze 04:00 ans Ende des Tages
int sinceDayStart(int min, int dayStart) => (min - dayStart) % (24 * 60);

// timerMin schreibt nur der Editor, dort steht die Auswahl; ohne ihn kommt die Art aus einer Vorlage und fragt nicht
Proof askedProof(Task t) => t.timerMin == null ? Proof.none : t.proofMode;

RepeatRule ruleOf(Task t) => RepeatRule(kind: t.repeatKind, weekdays: t.weekdays, perWeek: t.perWeek, everyN: t.everyN);

// loadToday reicht seine Erledigungen durch, die Tabelle wächst mit jedem Tag
Future<MotivationInput?> motivationInput(
  AppDb db,
  String day, {
  List<Completion>? completions,
  Map<String, List<Away>>? aways,
  List<Task>? tasks,
  List<MedFacts>? meds,
}) async {
  final first = await db.firstDay();
  if (first == null) return null;

  final doneDays = <String, List<DoneDay>>{};
  for (final c in completions ?? await db.liveCompletions()) {
    doneDays.putIfAbsent(c.taskId, () => []).add(DoneDay(day: c.localDay, withProof: c.proofType != Proof.none));
  }
  final shifted = aways ?? await db.aways();
  final events = await db.liveTokenEvents();
  final rules = <String, List<RuleFrom>>{};
  for (final r in await db.ruleRows()) {
    rules
        .putIfAbsent(r.taskId, () => [])
        .add(
          RuleFrom(
            fromDay: r.fromDay,
            rule: RepeatRule(kind: r.repeatKind, weekdays: r.weekdays, perWeek: r.perWeek, everyN: r.everyN),
          ),
        );
  }

  return MotivationInput(
    firstDay: first,
    today: day,
    tasks: [
      for (final t in tasks ?? await db.allTasks())
        TaskFacts(
          rules: rules[t.id] ?? const [],
          startDay: t.startDay,
          deletedDay: t.deletedDay,
          done: doneDays[t.id] ?? const [],
          aways: shifted[t.id] ?? const [],
        ),
    ],
    goals: [for (final g in await db.goalRows()) GoalFrom(fromDay: g.fromDay, goal: g.goal)],
    goalDays: await db.goalDayRows(),
    auto: [for (final a in await db.autoRows()) AutoFrom(fromDay: a.fromDay, enabled: a.on)],
    events: [
      for (final (seq, e) in events.indexed)
        MotivationEvent(kind: EventKind.values.byName(e.kind.name), forDay: e.forDay, onDay: e.onDay, seq: seq),
    ],
    meds: meds ?? await db.medFacts(),
    medsOn: [for (final a in await db.medsOnRows()) OnFrom(fromDay: a.fromDay, enabled: a.on)],
    small: await db.smallDays(),
  );
}

Future<List<DuePick>> duePicks(AppDb db, Setting prefs, LoadBoegen boegen) async {
  if (!prefs.questionnairesOn) return const [];
  final picked = pickedBoegen(prefs);
  final last = await db.lastFills();
  return [
    for (final b in await boegen())
      if (picked.contains(b.id)) DuePick(id: b.id, rhythmDays: b.rhythmDays, last: last[b.id]),
  ];
}

Future<Today> loadToday(
  AppDb db,
  String day, {
  DateTime Function() now = DateTime.now,
  LoadBoegen boegen = loadQuestionnaires,
}) async {
  final at = now();
  final (input, facts, slots, prefs, ordered, withStanding) = await db.transaction(() async {
    final prefs = await db.prefs();
    final tasks = await db.liveTasks();
    final steps = await db.steps();
    final completions = await db.liveCompletions();
    final aways = await db.aways();
    final focus = await db.focusRun();
    final doneDays = <String, List<String>>{};
    final proofs = <String, Proof>{};
    for (final c in completions) {
      doneDays.putIfAbsent(c.taskId, () => []).add(c.localDay);
      if (c.localDay == day) proofs[c.taskId] = c.proofType;
    }

    final open = <TodayTask>[];
    final done = <TodayTask>[];
    for (final t in tasks) {
      final days = doneDays[t.id] ?? const <String>[];
      final due = dueInfo(rule: ruleOf(t), start: t.startDay, day: day, done: days, aways: aways[t.id] ?? const []);
      if (due.due == DueState.notToday) continue;
      final entry = TodayTask(
        t,
        [
          for (final s in steps)
            if (s.taskId == t.id) s,
        ],
        day,
        due,
        days,
        proofToday: proofs[t.id] ?? Proof.none,
        focus: due.due != DueState.done && focus?.taskId == t.id ? focus : null,
      );
      (due.due == DueState.done ? done : open).add(entry);
    }

    final facts = await db.medFacts();
    // Einnahmezeiten gibt es erst ab dem Starttag, ohne sie ist das Medikament heute nicht dran
    final slots = await db.medsOn(day) ? await db.medSlotsOn(day) : const <String, List<int>>{};
    final all = await db.liveMeds();
    final small = await db.smallView(day);
    final meds = [
      for (final m in all)
        if (slots[m.id]?.isNotEmpty ?? false) m,
    ];

    final input = await motivationInput(db, day, completions: completions, aways: aways, meds: facts);
    final goal = await db.goalOn(day);
    final tomorrowOff = await db.restPlanned(nextDay(day));
    final autoOn = await db.autoOn(day);
    final dismissed = await db.dismissedHints(day);
    final checkDone = await db.checkDone(day);
    final (_, slept) = await db.dayLog(day);
    final diary = prefs.sleepOn && prefs.sleepDiaryOn && slept?.source != SleepSource.diary;
    final rooms = await db.liveRooms();
    final moods = await db.moodsBetween(daysBefore(day, 1), day);
    // heute, sonst gestern
    final drive = moods.reversed.map((m) => m.drive).nonNulls.firstOrNull;
    final kitchen = prefs.foodOn && !dismissed.containsAll(const ['food-row', 'food-row-quiet'])
        ? await _loadKitchen(db, day)
        : null;
    final activities = prefs.activitiesOn && tasks.isNotEmpty && open.isEmpty && done.isEmpty
        ? await db.liveActivities()
        : null;
    final back = await _comebackDue(db, day, prefs, completions);
    final appts = await db.appointmentsOn(day, prefs.dayStartMin);
    final sessions = [
      if (prefs.apptsOn && prefs.sessionOn)
        for (final a in appts)
          if (a.kind == ApptKind.therapy &&
              sessionRowDue(
                nowMs: at.millisecondsSinceEpoch,
                atMs: a.at.millisecondsSinceEpoch,
                timeZone: prefs.timeZone,
                dayStartMin: prefs.dayStartMin,
              ) &&
              await db.sessionReview(a.id) == null)
            a,
    ];
    final seen = {
      for (final m in (await db.milestoneRows()).values)
        if (m.seenAt != null) m.total,
    };
    final checkDue = eveningCheckDue(
      nowMs: at.millisecondsSinceEpoch,
      timeZone: prefs.timeZone,
      dayStartMin: prefs.dayStartMin,
    );
    // nur sonntags ab 18:00, sonst lädt jeder Aufruf alle Einträge; ob die Zeile kommt, entscheidet Rust
    final sunday = sundayEvening(
      nowMs: at.millisecondsSinceEpoch,
      timeZone: prefs.timeZone,
      dayStartMin: prefs.dayStartMin,
    );
    final weekInput = prefs.weekReviewOn && sunday ? await statsInput(db, day, day) : null;
    final weekAsk = await weekAskDue(db, prefs, day, sunday: sunday, dismissed: dismissed);
    final planned = prefs.weekPlanOn ? await db.weekChores(day) : const <String>[];
    return (
      input,
      {for (final f in facts) f.id: f},
      {for (final m in meds) m: slots[m.id]!},
      prefs,
      (String title, DateTime counted) => _ordered(title, counted, day, prefs.dayStartMin, tasks, completions),
      (Standing? standing, List<TodayMed> todayMeds, List<DuePick> picks) => Today(
        day: day,
        prefs: prefs,
        goal: goal,
        open: open,
        done: done,
        meds: todayMeds,
        hasTasks: tasks.isNotEmpty,
        standing: standing,
        tomorrowOff: tomorrowOff,
        autoOn: autoOn,
        withReminder: tasks.any((t) => t.reminderLevel != Reminder.off),
        titles: {for (final t in tasks) t.title},
        dismissed: dismissed,
        checkDue: checkDue,
        checkDone: checkDone,
        nightDue:
            diary &&
            nightRowDue(nowMs: at.millisecondsSinceEpoch, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin),
        watched: slept?.source == SleepSource.watch ? slept!.minutes : null,
        appointmentTitles: {for (final a in appts) a.title},
        seenMilestones: seen,
        weekRowDue:
            weekInput != null &&
            weekRowDue(
              nowMs: at.millisecondsSinceEpoch,
              timeZone: prefs.timeZone,
              dayStartMin: prefs.dayStartMin,
              input: weekInput,
            ),
        questionnairePicks: picks,
        sessionsDue: sessions,
        chore: prefs.householdOn && !dismissed.contains('chore-row')
            ? _chore(
                [
                  for (final t in tasks)
                    if (t.roomId != null) t,
                ],
                steps,
                doneDays,
                aways,
                day,
                drive: drive,
                planned: planned,
                off: standing?.quietToday ?? false,
                dismissed: dismissed,
              )
            : null,
        roomNames: {for (final r in rooms) r.id: r.name},
        food: kitchen == null
            ? null
            : _food(kitchen, at, prefs, drive: drive, quiet: standing?.quietToday ?? false, dismissed: dismissed),
        idea: activities == null
            ? null
            : idea(
                own: [for (final a in activities) OwnActivity(id: a.id, name: a.name)],
                ideas: activityIdeas,
                day: day,
              ),
        comebackDue: back,
        weekAsk: weekAsk && !(standing?.quietToday ?? false),
        small: small,
        focus: focus,
        orders: {
          for (final t in open)
            if (isOrder(t.task.title, all)) t.task.id,
        },
      ),
    );
  });
  final start = prefs.dayStartMin;
  // Rust rechnet nach der Transaktion, sonst wartet jeder Schreibzugriff darauf
  final meds = <TodayMed>[];
  for (final MapEntry(key: med, value: times) in slots.entries) {
    final f = facts[med.id]!;
    final taken = f.intakes.where((t) => t.day == day).toList()..sort((a, b) => a.takenAtMs.compareTo(b.takenAtMs));
    final left = await stock(med: f, nowMs: at.millisecondsSinceEpoch, day: day);
    meds.add(
      TodayMed(
        med,
        planOn(f, day, times),
        openSlots(med: f, day: day, dayStartMin: start),
        taken.lastOrNull?.slotMin,
        left,
        canOrder:
            (left?.low ?? false) &&
            !ordered(
              orderTitle(med),
              DateTime.fromMillisecondsSinceEpoch(f.counts.map((c) => c.countedAtMs).reduce(math.max)),
            ),
      ),
    );
  }
  // genommene ganz ans Ende
  int order(TodayMed m) => switch (m.nextSlot) {
    null => 48 * 60,
    wakeSlot => -1,
    final s => sinceDayStart(s, start),
  };
  meds.sort((a, b) {
    final by = order(a).compareTo(order(b));
    return by != 0 ? by : a.med.id.compareTo(b.med.id);
  });
  return withStanding(input == null ? null : await standing(input: input), meds, await duePicks(db, prefs, boegen));
}

String medWithDose(Med med) => '${med.name} ${med.dose}'.trim();

// mit Stärke, wenn zwei Mittel gleich heißen
String orderTitle(Med med, {bool dose = false}) => 'Rezept holen: ${dose ? medWithDose(med) : med.name}';

// noch offen, auch erst für morgen, oder seit der letzten Zählung und in den letzten 14 Tagen abgehakt
bool _ordered(String title, DateTime counted, String day, int start, List<Task> tasks, List<Completion> completions) {
  final since = daysBefore(day, 14);
  return tasks
      .where((t) => t.title == title)
      .map((t) => completions.where((c) => c.taskId == t.id))
      .any(
        (done) =>
            done.isEmpty ||
            done.any((c) => doneByMs(c, start) > counted.millisecondsSinceEpoch && c.localDay.compareTo(since) >= 0),
      );
}

Future<bool> _comebackDue(AppDb db, String day, Setting prefs, List<Completion> completions) async {
  if (prefs.backDay == day) return false;
  bool due(List<String> days) => comeback(today: day, traces: days, answered: prefs.backDay);
  try {
    final done = completions.map((c) => c.localDay).where((d) => d.compareTo(day) < 0);
    // reicht schon die jüngste Erledigung für ein Nein, ändern die anderen Tabellen daran nichts
    if (done.isNotEmpty && !due([done.reduce((a, b) => a.compareTo(b) > 0 ? a : b)])) return false;
    return due(await db.traces(''));
  } catch (e) {
    logCause('Wiedereinstieg nicht geprüft', e);
    return false;
  }
}

// ohne die Zeile lädt „Heute“ trotzdem
TodayChore? _chore(
  List<Task> chores,
  List<Subtask> steps,
  Map<String, List<String>> doneDays,
  Map<String, List<Away>> aways,
  String day, {
  required int? drive,
  required List<String> planned,
  required bool off,
  required Set<String> dismissed,
}) {
  try {
    final facts = [
      for (final t in chores)
        Chore(id: t.id, every: t.everyN, minutes: t.minutes, start: t.startDay, done: doneDays[t.id] ?? const []),
    ];
    final skipped = [
      for (final what in dismissed)
        if (what.startsWith(chorePrefix)) what.substring(chorePrefix.length),
    ];
    String? ofPlan(List<String> skipped) =>
        choreToday(chores: facts, planned: planned, today: day, drive: drive, off: off, skipped: skipped);
    final own = ofPlan(skipped);
    // was für heute geplant ist, geht vor; die nächste Sache sucht dann „Andere Sache“
    final rest = [...skipped, ?own];
    final pick = chorePick(chores: facts, today: day, drive: drive, off: off, skipped: rest);
    final id = own ?? pick?.id;
    if (id == null) return null;
    final t = chores.firstWhere((t) => t.id == id);
    final done = doneDays[t.id] ?? const <String>[];
    final due = dueInfo(rule: ruleOf(t), start: t.startDay, day: day, done: done, aways: aways[t.id] ?? const []);
    // aus einer umgezogenen Aufgabe, der Editor löscht beim Speichern sonst ihre Teilschritte
    final parts = steps.where((s) => s.taskId == t.id).toList();
    final more = own == null ? pick!.more : pick != null || ofPlan(rest) != null;
    return (entry: TodayTask(t, parts, day, due, done), more: more);
  } catch (e) {
    logCause('Haushaltssache nicht ausgesucht', e);
    return null;
  }
}

Future<StashItem?> _loadReady(AppDb db) async {
  try {
    return (await db.readyStash())?.item;
  } catch (e) {
    logCause('Vorrat für heute nicht geladen', e);
    return null;
  }
}

Future<_Kitchen?> _loadKitchen(AppDb db, String day) async {
  final ready = await _loadReady(db);
  // was diese Woche noch kommt, wird nicht vorgeschlagen
  final plan = await db.planBetween(day, daysBefore(day, -7));
  final today = {
    for (final (row, _) in plan)
      if (row.day == day) row.dishId,
  };
  final fits = await db.dishesToSuggest();
  // was Mika selbst für heute geplant hat, bleibt stehen
  final dishes = {
    for (final dish in fits) dish.id: dish,
    for (final (row, dish) in plan)
      if (row.day == day) dish.id: dish,
  };
  if (dishes.isEmpty && ready == null) return null;
  return (
    dishes: [...dishes.values],
    meals: await db.liveMeals(),
    plan: plan,
    pots: await db.potsBetween(day, day),
    ready: ready,
    cooked: today.isEmpty ? const <ReadyDish>[] : await db.readyDishes(today, day),
  );
}

// eigener Merker für ruhige Tage: wer morgens abgelehnt hat, bekommt danach trotzdem etwas ohne Kochen
String foodRowKey({required bool quiet}) => quiet ? 'food-row-quiet' : 'food-row';

TodayFood? _food(
  _Kitchen kitchen,
  DateTime at,
  Setting prefs, {
  required int? drive,
  required bool quiet,
  required Set<String> dismissed,
}) {
  final ready = kitchen.ready;
  try {
    final row = foodRow(
      input: FoodRowInput(
        nowMs: at.millisecondsSinceEpoch,
        timeZone: prefs.timeZone,
        dayStartMin: prefs.dayStartMin,
        drive: drive,
        quiet: quiet,
        dishes: [for (final d in kitchen.dishes) dishFact(d)],
        meals: [for (final m in kitchen.meals) mealFact(m)],
        plan: [for (final (row, _) in kitchen.plan) DishDay(day: row.day, dishId: row.dishId)],
        pots: [
          for (final pot in kitchen.pots)
            if (pot.dishId case final id?) DishDay(day: pot.day, dishId: id),
        ],
        dismissed: dismissed.contains(foodRowKey(quiet: quiet)),
        // was sonst noch fragt, steht erst im build fest
        othersVisible: false,
        stash: ready == null ? null : StashReady(id: ready.id, shelf: shelfOf(ready.place)),
        ready: kitchen.cooked,
      ),
    );
    if (row == null) return null;
    if (row.stashId != null) return (dish: null, ready: ready, planned: false, warm: false, lastDay: null);
    final dish = kitchen.dishes.firstWhere((d) => d.id == row.dishId);
    return (dish: dish, ready: null, planned: row.planned, warm: row.warm, lastDay: row.lastDay);
  } catch (e) {
    logCause('Essen für heute nicht ausgesucht', e);
    return null;
  }
}

// in HintsDismissed, dahinter die ID der übersprungenen Sache
const chorePrefix = 'chore:';
const skipPrefix = 'skip:';
const oneThingKey = 'one-thing';
// nach „Heute geht nichts“ die Liste trotzdem zeigen
const calmOpenKey = 'calm-open';

// was die Oberfläche auslösen kann; ob ein Ereignis gilt, entscheidet erst standing()
class TokenActions {
  const TokenActions({
    required this.rescue,
    required this.restToday,
    required this.pauseToday,
    required this.restTomorrow,
    required this.cancelTomorrow,
    required this.setAuto,
    required this.quietToday,
  });

  final Future<void> Function(String missed) rescue;
  final Future<void> Function() restToday;
  final Future<void> Function() pauseToday;
  final Future<void> Function() restTomorrow;
  final Future<void> Function() cancelTomorrow;
  final Future<void> Function(bool on) setAuto;
  final Future<void> Function() quietToday;
}

TokenActions tokenActions(AppDb db, String day) => TokenActions(
  rescue: (missed) => db.addTokenEvent(TokenKind.rescue, forDay: missed, onDay: day),
  restToday: () => db.addTokenEvent(TokenKind.rest, forDay: day, onDay: day),
  pauseToday: () => db.addTokenEvent(TokenKind.pause, forDay: day, onDay: day),
  restTomorrow: () => db.addTokenEvent(TokenKind.rest, forDay: nextDay(day), onDay: day),
  cancelTomorrow: () => db.cancelRest(nextDay(day), today: day),
  setAuto: (on) => db.setAuto(on, day),
  quietToday: () => db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day),
);

// kam das Token zurück oder ist heute nichts fällig, gibt es nichts mehr anzusagen
bool restShown(Standing s) => s.restToday && s.today != DayStatus.reached && s.today != DayStatus.free;

// steht statt „Heute geht nichts“, sobald heute keine Erinnerungen an Aufgaben mehr kommen
String? quietLine(Standing s, {required bool reminders}) => s.quietToday && reminders
    ? [
        if (restShown(s)) s.today == DayStatus.pause ? 'Heute ist Pause.' : 'Heute ist Ruhetag.',
        'Für heute kommen keine Erinnerungen an Aufgaben mehr.',
      ].join(' ')
    : null;
