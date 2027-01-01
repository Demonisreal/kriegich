import 'dart:convert';
import 'dart:io' hide sleep;
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:drift/internal/versioned_schema.dart';
import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show mapEquals, protected, setEquals, visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/data.dart';
import 'package:uuid/uuid.dart';

import '../src/rust/api/bath.dart' show BathLength, BathPart;
import '../src/rust/api/cabinet.dart' show CabinetKind;
import '../src/rust/api/energy.dart' show MeterKind, MeterPurpose, MeterUnit, ReadingMark;
import '../src/rust/api/flyer.dart' show FlyerPer, FlyerTrust, FlyerWeekday;
import '../src/rust/api/food.dart' hide DishDay, FoodRow;
import '../src/rust/api/gifts.dart' show GiftDay, GiftState;
import '../src/rust/api/health.dart' show LabSign;
import '../src/rust/api/ideas.dart' show IdeaKind;
import '../src/rust/api/late.dart' show inLast24H;
import '../src/rust/api/money.dart' show MoneyFlow, NoticeUnit;
import '../src/rust/api/plants.dart' show PlantAct;
import '../src/rust/api/purchases.dart' show MarkKind;
import '../src/rust/api/receipt.dart' show LineKind;
import '../src/rust/api/shop.dart' show Aisle;
import '../src/rust/api/signs.dart' show SignKind;
import '../src/rust/api/motivation.dart' show Count, GoalDay, Intake, MedFacts, SlotsFrom, coverSlots, followSlots;
import '../src/rust/api/stats.dart' show DoseChangeFact;
import '../src/rust/api/weather.dart' show Feel;
import '../src/rust/api/tag.dart';
import '../src/rust/api/tasks.dart';
import '../src/rust/api/therapy.dart' show ApptKind, Complaint, Rated, SleepTimes, Substance;
import '../src/rust/api/wardrobe.dart' show Care, ClothAct, ClothPart, Tone;
import '../src/rust/api/watch.dart' show WatchNight, eveningOnly;
import '../src/rust/api/week.dart' show Load;
import '../calendar/calendar.dart' show appDayOf, dayStart;
import '../features/food/food.dart' show scaledAmount, scaledPart;
import '../features/tasks/labels.dart' show clock;
import '../features/today/today.dart' show daysBefore, nextDay, sinceDayStart;
import '../sync/store.dart' show SyncStore;
import 'bath_tables.dart';
import 'cabinet_tables.dart';
import 'car_tables.dart';
import 'cipher.dart';
import 'climb_tables.dart';
import 'cook.dart' show CookDb;
import 'cook_tables.dart';
import 'db.steps.dart';
import 'energy_tables.dart';
import 'evening_tables.dart';
import 'flyer_tables.dart';
import 'fridge_tables.dart';
import 'gifts_tables.dart';
import 'health_tables.dart';
import 'late.dart' show intakeFact;
import 'ideas_tables.dart';
import 'journey_tables.dart';
import 'migrate.dart';
import 'money_tables.dart';
import 'naps.dart' show NapsDb, eveningNight;
import 'old_names.dart';
import 'pair_tables.dart';
import 'photo_files.dart' show PhotoRows;
import 'plants_tables.dart';
import 'proof_tables.dart';
import 'proofs.dart';
import 'purchases.dart';
import 'learn_tables.dart';
import 'makeover_tables.dart';
import 'med_plan.dart';
import 'month_tables.dart';
import 'outing_tables.dart';
import 'pulse_tables.dart';
import 'purchases_tables.dart';
import 'savings_tables.dart';
import 'shops_tables.dart';
import 'signs_tables.dart';
import 'sleep_plan_tables.dart';
import 'stash.dart' show StashDb;
import 'stash_tables.dart';
import 'sync_tables.dart';
import 'trips_tables.dart';
import 'visit_tables.dart';
import 'walk_tables.dart';
import 'wardrobe_tables.dart';
import 'week_tables.dart';

export 'cipher.dart' show CipherBroken, CipherMissing, WrongKey, cipherActive;
export 'journey_tables.dart';
export 'migrate.dart' show CopyFailed, NewerData;
export 'signs_tables.dart' show SignAnswer;
export '../src/rust/api/food.dart' show ShareKind;
export 'walk_tables.dart';
export '../src/rust/api/week.dart' show Load;
export 'visit_tables.dart';
export 'week_tables.dart';
export '../src/rust/api/weather.dart' show Feel;

part 'db.g.dart';

enum Proof { none, note, photo, timer, place }

enum Reminder { off, gentle, normal, persistent }

enum TokenKind { rescue, rest, pause, quiet }

enum Area { haushalt, essen, koerper, kontakt, sonstiges }

enum Look { system, light, dark }

// wie schick es im Büro zugeht
enum Office { easy, neat, smart }

enum SleepSource { manual, diary, watch }

enum DiaryKind { feeling, urge }

enum GroceryKind { food, household }

// bls: Bundeslebensmittelschlüssel, off: Open Food Facts
enum KcalSource { own, bls, off }

// low: geht bald leer, von selbst dazugekommen; empty: über den Knopf „Leer“
enum ShopOrigin { hand, dish, low, empty }

enum PlanStage { early, high, crisis }

enum PlanKind { sign, help, skip, person }

Future<File> dbFile() async => File('${(await getApplicationSupportDirectory()).path}/schritt.db');

// noch freier Name für eine Datei, die sich nicht mehr öffnen lässt oder ersetzt wird
Future<String> asideName(File file, {String start = 'schritt-unlesbar'}) async {
  String path(String name) => '${file.parent.path}/$name.db';
  // ein Absturz zwischen Journal und Datei: beide sollen wieder denselben Namen haben
  final journal = RegExp('^($start-\\d{4}-\\d\\d-\\d\\d(-\\d+)?)\\.db-(wal|shm|journal)\$');
  await for (final f in file.parent.list()) {
    final name = journal.firstMatch(f.uri.pathSegments.last)?[1];
    if (name != null && !await File(path(name)).exists()) return name;
  }
  final now = DateTime.now();
  final day = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  var name = '$start-$day';
  for (var n = 2; await File(path(name)).exists(); n++) {
    name = '$start-$day-$n';
  }
  return name;
}

// umbenennen statt löschen, welcher Schlüssel dazu passt, steht unter db_key_of_<name>
Future<void> putAside(File file, String name) async {
  // Begleitdateien zuerst, ein liegengebliebenes Journal würde sonst in die neue DB zurückgespielt
  for (final end in ['-wal', '-shm', '-journal', '']) {
    final part = File('${file.path}$end');
    if (await part.exists()) await part.rename('${file.parent.path}/$name.db$end');
  }
}

const _uuid = Uuid();
var _lastMs = 0;

// v7 ist innerhalb derselben Millisekunde zufällig sortiert, die Liste soll aber die Anlagereihenfolge halten
String newId() {
  _lastMs = max(DateTime.now().millisecondsSinceEpoch, _lastMs + 1);
  return _uuid.v7(config: V7Options(_lastMs, null));
}

class Settings extends Table {
  IntColumn get id => integer().withDefault(const Constant(1))();
  TextColumn get timeZone => text().withDefault(const Constant('Europe/Berlin'))();
  IntColumn get dayStartMin => integer().withDefault(const Constant(240))();
  IntColumn get dailyGoal => integer().withDefault(const Constant(1))();
  TextColumn get reminderLevel => textEnum<Reminder>().withDefault(const Constant('normal'))();
  IntColumn get quietFromMin => integer().withDefault(const Constant(22 * 60))();
  IntColumn get quietToMin => integer().withDefault(const Constant(8 * 60))();
  BoolColumn get showStreak => boolean().withDefault(const Constant(true))();
  BoolColumn get onboarded => boolean().withDefault(const Constant(false))();
  TextColumn get themeMode => textEnum<Look>().withDefault(const Constant('system'))();
  BoolColumn get remindersOn => boolean().withDefault(const Constant(true))();
  // einmal gefragt, danach nur noch die Zeile in den Einstellungen
  BoolColumn get notifyAsked => boolean().withDefault(const Constant(false))();
  BoolColumn get calendarOn => boolean().withDefault(const Constant(false))();
  // JSON-Liste der Kalender-IDs auf dem Gerät
  TextColumn get readCalendarIds => text().withDefault(const Constant('[]'))();
  TextColumn get calKeywords =>
      text().withDefault(const Constant('Arzt, Dr., Praxis, Therapie, Psychiater, Psychotherap'))();
  TextColumn get targetCalendarId => text().nullable()();
  BoolColumn get wakeOn => boolean().withDefault(const Constant(false))();
  BoolColumn get moodOn => boolean().withDefault(const Constant(true))();
  BoolColumn get sleepOn => boolean().withDefault(const Constant(true))();
  BoolColumn get apptsOn => boolean().withDefault(const Constant(false))();
  BoolColumn get weekReviewOn => boolean().withDefault(const Constant(true))();
  BoolColumn get anxietyOn => boolean().withDefault(const Constant(false))();
  BoolColumn get activitiesOn => boolean().withDefault(const Constant(false))();
  BoolColumn get questionnairesOn => boolean().withDefault(const Constant(false))();
  // JSON-Liste der gewählten Bogen-IDs
  TextColumn get questionnaires => text().withDefault(const Constant('[]'))();
  BoolColumn get consumptionOn => boolean().withDefault(const Constant(false))();
  BoolColumn get symptomsOn => boolean().withDefault(const Constant(false))();
  BoolColumn get bodyOn => boolean().withDefault(const Constant(false))();
  BoolColumn get sleepDiaryOn => boolean().withDefault(const Constant(false))();
  BoolColumn get sessionOn => boolean().withDefault(const Constant(false))();
  BoolColumn get homeworkOn => boolean().withDefault(const Constant(false))();
  BoolColumn get situationsOn => boolean().withDefault(const Constant(false))();
  BoolColumn get ratingsOn => boolean().withDefault(const Constant(false))();
  BoolColumn get dbtOn => boolean().withDefault(const Constant(false))();
  // 10 bis 100 in Zehnern
  IntColumn get tensionAt => integer().withDefault(const Constant(70))();
  // erstes Öffnen am App-Tag, danach richtet sich „nach dem Aufwachen“
  DateTimeColumn get openedAt => dateTime().nullable()();
  // Schlaf aus Health Connect, braucht dort ein Recht
  BoolColumn get watchOn => boolean().withDefault(const Constant(false))();
  BoolColumn get householdOn => boolean().withDefault(const Constant(true))();
  BoolColumn get foodOn => boolean().withDefault(const Constant(true))();
  // Bundesland für den Giftnotruf, Schlüssel aus der mitgelieferten Liste
  TextColumn get region => text().nullable()();
  // App-Tag der letzten Antwort auf den Wiedereinstieg
  TextColumn get backDay => text().nullable()();
  BoolColumn get tripsOn => boolean().withDefault(const Constant(true))();
  BoolColumn get wardrobeOn => boolean().withDefault(const Constant(true))();
  BoolColumn get plantsOn => boolean().withDefault(const Constant(true))();
  BoolColumn get healthOn => boolean().withDefault(const Constant(true))();
  BoolColumn get signsOn => boolean().withDefault(const Constant(true))();
  // so viele Zeichen zugleich
  IntColumn get signsNeed => integer().withDefault(const Constant(2))();
  // Tage bis zum nächsten Hinweis nach einer Antwort
  IntColumn get signsRest => integer().withDefault(const Constant(14))();
  BoolColumn get kcalOn => boolean().withDefault(const Constant(false))();
  // rot, wenn die Summe über dem Ziel liegt
  BoolColumn get kcalAlertOn => boolean().withDefault(const Constant(true))();
  // wie gewählt, gezeigt wird das aus ownGoal
  IntColumn get kcalGoal => integer().nullable()();
  // das Gewicht dazu steht in weights
  IntColumn get heightCm => integer().nullable()();
  IntColumn get birthYear => integer().nullable()();
  TextColumn get formula => textEnum<Formula>().nullable()();
  // 1,4 fast nur sitzen bis 2,0 schwere Arbeit
  RealColumn get activity => real().nullable()();
  BoolColumn get sleepPlanOn => boolean().withDefault(const Constant(true))();
  BoolColumn get moneyOn => boolean().withDefault(const Constant(true))();
  // „Mein Monat beginnt am“, 1 bis 28; 31 heißt am letzten Tag
  IntColumn get moneyStartDay => integer().withDefault(const Constant(31))();
  BoolColumn get giftsOn => boolean().withDefault(const Constant(true))();
  BoolColumn get ideasOn => boolean().withDefault(const Constant(true))();
  // „Geht bald leer“
  BoolColumn get lowOn => boolean().withDefault(const Constant(true))();
  // „Vorrat“ für schlechte Tage
  BoolColumn get stashOn => boolean().withDefault(const Constant(true))();
  // „Einkaufen“ unter „Mehr“ und „Im Laden“
  BoolColumn get shopOn => boolean().withDefault(const Constant(true))();
  BoolColumn get mapOn => boolean().withDefault(const Constant(true))();
  // „Kassenbons fotografieren“
  BoolColumn get receiptsOn => boolean().withDefault(const Constant(true))();
  BoolColumn get weekPlanOn => boolean().withDefault(const Constant(true))();
  // zuletzt übernommen, gilt nur ohne Eintrag zum Antrieb
  TextColumn get weekLoad => textEnum<Load>().nullable()();
  // Ruhetag 1 Montag bis 7 Sonntag, 0 heißt keiner
  IntColumn get weekFree => integer().withDefault(const Constant(7))();
  BoolColumn get visitOn => boolean().withDefault(const Constant(true))();
  BoolColumn get journeyOn => boolean().withDefault(const Constant(true))();
  BoolColumn get bathOn => boolean().withDefault(const Constant(true))();
  BoolColumn get bathMusic => boolean().withDefault(const Constant(true))();
  // die Aufgabe, die jede Bad-Runde abhakt
  TextColumn get bathTaskId => text().nullable()();
  IntColumn get barberWeeks => integer().withDefault(const Constant(6))();
  TextColumn get barberDay => text().nullable()();
  // der Termin, nach dem schon gefragt wurde
  TextColumn get barberAsked => text().nullable()();
  // „Gerade nicht“, ab diesem Tag darf der Friseur wieder dran sein
  TextColumn get barberQuiet => text().nullable()();
  BoolColumn get learnOn => boolean().withDefault(const Constant(true))();
  BoolColumn get monthOn => boolean().withDefault(const Constant(true))();
  TextColumn get office => textEnum<Office>().withDefault(const Constant('neat'))();
  // „Heute Abend läuft“
  BoolColumn get tvOn => boolean().withDefault(const Constant(true))();
  // höchste Altersfreigabe bei Vorschlägen, leer heißt alle
  IntColumn get filmAge => integer().nullable()();
  // JSON-Liste von Genres aus TMDB, die nie vorgeschlagen werden
  TextColumn get filmNever => text().nullable()();
  BoolColumn get savingsOn => boolean().withDefault(const Constant(true))();
  // so viel bleibt immer auf dem Konto
  IntColumn get savingsKeepCents => integer().withDefault(const Constant(10000))();
  // eigene Schätzung für den Alltag, leer heißt aus den Kontoständen
  IntColumn get savingsMonthCents => integer().nullable()();
  BoolColumn get carOn => boolean().withDefault(const Constant(true))();
  BoolColumn get climbOn => boolean().withDefault(const Constant(true))();
  BoolColumn get hutOn => boolean().withDefault(const Constant(true))();
  TextColumn get hutName => text().nullable()();
  TextColumn get dogName => text().nullable()();
  // „Vorkochen“
  BoolColumn get batchOn => boolean().withDefault(const Constant(true))();
  BoolColumn get outingsOn => boolean().withDefault(const Constant(true))();
  // „Zimmer schöner machen“
  BoolColumn get makeoverOn => boolean().withDefault(const Constant(true))();
  BoolColumn get pulseOn => boolean().withDefault(const Constant(true))();
  // „Puls und Sauerstoff als Zahl“
  BoolColumn get pulseShown => boolean().withDefault(const Constant(true))();
  // „Frag Kriegich“
  BoolColumn get askOn => boolean().withDefault(const Constant(true))();
  // „Kühlschrank auf“
  BoolColumn get fridgeOn => boolean().withDefault(const Constant(true))();
  // JSON-Liste, was Mika nie essen will
  TextColumn get foodNever => text().withDefault(const Constant('[]'))();
  BoolColumn get pricesOn => boolean().withDefault(const Constant(true))();
  // ab diesem Unterschied lohnt sich ein zweiter Laden, 0 heißt nie
  IntColumn get secondShopCents => integer().withDefault(const Constant(500))();
  // „Zu zweit“
  BoolColumn get togetherOn => boolean().withDefault(const Constant(true))();
  BoolColumn get cabinetOn => boolean().withDefault(const Constant(true))();
  BoolColumn get skyOn => boolean().withDefault(const Constant(true))();
  BoolColumn get energyOn => boolean().withDefault(const Constant(true))();
  // die Aufgabe „Zähler ablesen“
  TextColumn get energyTask => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Tasks extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get area => textEnum<Area>().withDefault(const Constant('sonstiges'))();
  // Minuten ab Mitternacht, Termine kommen erst mit dem Kalender
  IntColumn get timeMin => integer().nullable()();
  TextColumn get repeatKind => textEnum<RepeatKind>()();
  IntColumn get weekdays => integer().withDefault(const Constant(0))();
  IntColumn get perWeek => integer().withDefault(const Constant(0))();
  IntColumn get everyN => integer().withDefault(const Constant(0))();
  TextColumn get startDay => text()();
  TextColumn get proofMode => textEnum<Proof>().withDefault(const Constant('none'))();
  TextColumn get reminderLevel => textEnum<Reminder>().withDefault(const Constant('off'))();
  BoolColumn get calendarSync => boolean().withDefault(const Constant(false))();
  // aus der Therapie, sonst eine Aufgabe wie jede andere
  BoolColumn get homework => boolean().withDefault(const Constant(false))();
  // nur bei Haushaltssachen, dann gilt immer RepeatKind.loose
  TextColumn get roomId => text().nullable().references(Rooms, #id)();
  // geschätzte Dauer, leer heißt unbekannt
  IntColumn get minutes => integer().nullable()();
  // der Wenn-Teil des Wenn-dann-Plans, ohne „Wenn“
  TextColumn get cue => text().withDefault(const Constant(''))();
  // Dauer des Timers, leer heißt 10
  IntColumn get timerMin => integer().nullable()();
  TextColumn get placeId => text().nullable()();
  IntColumn get version => integer().withDefault(const Constant(1))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  // lokaler Tag des Löschens, ab dem die Aufgabe in der Motivation nicht mehr fällig ist
  TextColumn get deletedDay => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Rooms extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  IntColumn get position => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// eine Regeländerung gilt ab from_day, frühere Tage behalten ihre alte Regel
class TaskRules extends Table {
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get fromDay => text()();
  TextColumn get repeatKind => textEnum<RepeatKind>()();
  IntColumn get weekdays => integer()();
  IntColumn get perWeek => integer()();
  IntColumn get everyN => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {taskId, fromDay};
}

class Subtasks extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get title => text()();
  IntColumn get position => integer()();
  // Schlüssel aus stepPeriod statt bool, damit Teilschritte mit der Periode wieder leer sind
  TextColumn get donePeriod => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Completions extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get localDay => text()();
  TextColumn get timeZone => text()();
  DateTimeColumn get doneAt => dateTime()();
  TextColumn get proofType => textEnum<Proof>().withDefault(const Constant('none'))();
  TextColumn get proofData => text().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {taskId, localDay},
  ];
}

// Ein geändertes Tagesziel gilt ab from_day, frühere Tage behalten ihres
class Goals extends Table {
  TextColumn get fromDay => text()();
  IntColumn get goal => integer()();

  @override
  Set<Column> get primaryKey => {fromDay};
}

// Ziel für genau einen Tag („Voller Tag“), geht in Rust vor die Ziel-Historie
@DataClassName('GoalDayRow')
class GoalDays extends Table {
  TextColumn get id => text()();
  TextColumn get day => text().unique()();
  IntColumn get goal => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// Rettung (for_day ist der verpasste Tag), Ruhetag oder stiller Tag; ob es gilt, entscheidet erst Rust
class TokenEvents extends Table {
  TextColumn get id => text()();
  TextColumn get kind => textEnum<TokenKind>()();
  TextColumn get forDay => text()();
  TextColumn get onDay => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class AutoRescue extends Table {
  TextColumn get fromDay => text()();
  BoolColumn get on => boolean()();

  @override
  Set<Column> get primaryKey => {fromDay};
}

class Meds extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get dose => text().withDefault(const Constant(''))();
  RealColumn get perIntake => real()();
  IntColumn get warnDays => integer().withDefault(const Constant(7))();
  TextColumn get startDay => text()();
  // Absetztag, ab dem es nicht mehr fällig ist; vergangene Tage zählen weiter
  TextColumn get deletedDay => text().nullable()();
  // wieder aufgenommen: der abgesetzte Eintrag davor
  TextColumn get restartOf => text().nullable().references(Meds, #id)();
  // bei Bedarf, dann ohne Einnahmezeiten
  BoolColumn get asNeeded => boolean().withDefault(const Constant(false))();
  // Mikas eigene Grenze in Stück
  RealColumn get maxIn24h => real().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// je Medikament und Tag eine Zeile, auch gelöscht; day ist der erste Tag mit der neuen Dosis
class DoseChanges extends Table {
  TextColumn get id => text()();
  TextColumn get medId => text().references(Meds, #id)();
  TextColumn get day => text()();
  TextColumn get fromDose => text()();
  TextColumn get toDose => text()();
  RealColumn get fromPerIntake => real()();
  RealColumn get toPerIntake => real()();
  // JSON-Liste aus [Minute, Stück], null heißt überall gleich viele
  TextColumn get fromPlan => text().nullable()();
  TextColumn get toPlan => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {medId, day},
  ];
}

// wie task_rules: geänderte Einnahmezeiten gelten ab from_day
class MedSlots extends Table {
  TextColumn get id => text()();
  TextColumn get medId => text().references(Meds, #id)();
  TextColumn get fromDay => text()();
  // JSON-Liste der Minuten ab Mitternacht
  TextColumn get slots => text()();
  // JSON-Liste der Stück in derselben Reihenfolge, null heißt überall meds.per_intake
  TextColumn get pieces => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {medId, fromDay},
  ];
}

// eindeutig je Einnahmezeit nur unter den nicht gelöschten
@TableIndex.sql('CREATE UNIQUE INDEX intakes_live ON intakes (med_id, local_day, slot_min) WHERE deleted_at IS NULL')
@DataClassName('IntakeRow')
class Intakes extends Table {
  TextColumn get id => text()();
  TextColumn get medId => text().references(Meds, #id)();
  TextColumn get localDay => text()();
  IntColumn get slotMin => integer()();
  RealColumn get amount => real()();
  DateTimeColumn get takenAt => dateTime()();
  // aus heißt später nachgetragen, taken_at ist dann nur die geplante Zeit
  BoolColumn get timeKnown => boolean().withDefault(const Constant(true))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class MedCounts extends Table {
  TextColumn get id => text()();
  TextColumn get medId => text().references(Meds, #id)();
  RealColumn get amount => real()();
  DateTimeColumn get countedAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// Funktionsbereich an oder aus ab from_day, damit Abschalten keinen vergangenen Tag ändert
@DataClassName('AreaSwitch')
class AreaSwitches extends Table {
  TextColumn get id => text()();
  TextColumn get area => text()();
  BoolColumn get on => boolean()();
  TextColumn get fromDay => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {area, fromDay},
  ];
}

// welche Termine im Kalender von schritt stammen; Termin-IDs gelten nur auf diesem Gerät, darum ohne UUID
class CalLinks extends Table {
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get localDay => text()();
  TextColumn get calendarId => text()();
  TextColumn get eventId => text()();
  // von Hand gelöscht, wird nicht wieder angelegt
  BoolColumn get gone => boolean().withDefault(const Constant(false))();
  // von Hand verschoben, die Zeit bleibt dann, bis sich die Uhrzeit der Aufgabe ändert
  BoolColumn get moved => boolean().withDefault(const Constant(false))();
  // was schritt zuletzt als Zeit geschrieben hat
  IntColumn get wroteStartMs => integer()();
  IntColumn get wroteEndMs => integer()();
  IntColumn get taskMin => integer()();

  @override
  Set<Column> get primaryKey => {taskId, localDay};
}

// „Nein danke“ zu einem Vorschlag in Heute, gilt für den App-Tag; bleibt auf dem Gerät
class HintsDismissed extends Table {
  TextColumn get day => text()();
  TextColumn get what => text()();

  @override
  Set<Column> get primaryKey => {day, what};
}

class WakeTargets extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  RealColumn get threshold => real()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class WakeRefs extends Table {
  TextColumn get id => text()();
  TextColumn get targetId => text().references(WakeTargets, #id)();
  // f32 little endian
  BlobColumn get embedding => blob()();
  TextColumn get model => text()();
  // relativ zum App-Speicher: wake/thumbs/<id>.jpg
  TextColumn get thumbPath => text()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('AlarmRow')
class Alarms extends Table {
  TextColumn get id => text()();
  IntColumn get timeMin => integer()();
  // Mo=1 … So=64
  IntColumn get weekdays => integer()();
  TextColumn get targetId => text().references(WakeTargets, #id)();
  IntColumn get escapeMin => integer().withDefault(const Constant(5))();
  BoolColumn get on => boolean().withDefault(const Constant(true))();
  // Weckerreihe: 1 ist ein einzelner Wecker
  IntColumn get count => integer().withDefault(const Constant(1))();
  IntColumn get gapMin => integer().withDefault(const Constant(5))();
  // jedes Mal ein anderer Gegenstand, targetId bleibt trotzdem gespeichert
  BoolColumn get shuffle => boolean().withDefault(const Constant(true))();
  // Extra-Wecker: Kalendertag, an dem er einmal klingelt, auch vor 04:00
  TextColumn get onlyDay => text().nullable()();
  // ohne Fremdschlüssel, die Wecker bleiben beim Abgleich auf dem Gerät und die Wege nicht
  TextColumn get tripId => text().nullable()();
  // für dieses Aufstehen gestellt; weicht der Weg davon ab, fragt die App nach
  DateTimeColumn get tripStart => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

enum RingEnd { photo, escape, missed, emergency, killed }

// id ist die UUID aus Kotlin
class WakeLog extends Table {
  TextColumn get id => text()();
  TextColumn get alarmId => text()();
  DateTimeColumn get startedAt => dateTime()();
  DateTimeColumn get endedAt => dateTime()();
  TextColumn get how => textEnum<RingEnd>()();

  @override
  Set<Column> get primaryKey => {id};
}

// je Tag höchstens eine nicht gelöschte Zeile
@TableIndex.sql('CREATE UNIQUE INDEX moods_live ON moods (day) WHERE deleted_at IS NULL')
class Moods extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  IntColumn get mood => integer().nullable()();
  IntColumn get drive => integer().nullable()();
  TextColumn get word => text().nullable()();
  // „Ungewöhnlich aufgedreht?“, null heißt nicht beantwortet
  BoolColumn get elevated => boolean().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex.sql('CREATE UNIQUE INDEX sleep_live ON sleep (day) WHERE deleted_at IS NULL')
@DataClassName('SleepRow')
class Sleep extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  IntColumn get minutes => integer()();
  TextColumn get source => textEnum<SleepSource>().withDefault(const Constant('manual'))();
  // ab hier aus dem Schlaftagebuch; Bettzeit, Aufstehzeit und wach gelegen auch von der Uhr
  DateTimeColumn get bedAt => dateTime().nullable()();
  IntColumn get latencyMin => integer().nullable()();
  IntColumn get wakings => integer().nullable()();
  IntColumn get awakeMin => integer().nullable()();
  DateTimeColumn get upAt => dateTime().nullable()();
  // 1 gar nicht bis 5 sehr gut
  IntColumn get rested => integer().nullable()();
  // was die Uhr für diese Nacht gemeldet hat, bleibt auch nach Mikas Änderung stehen
  IntColumn get watchMin => integer().nullable()();
  // Mika hat „ins Bett“ und „aufgestanden“ beide selbst gewählt
  BoolColumn get timesOwn => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// was die Uhr oder die Samsung-Datei neben der Nacht gemeldet hat; Gelöschtes bringt keine von beiden zurück
@DataClassName('NapRow')
class Naps extends Table {
  TextColumn get id => text()();
  // der App-Tag, zu dem es zählt, ab 18:00 der nächste
  TextColumn get day => text()();
  DateTimeColumn get startAt => dateTime()();
  DateTimeColumn get endAt => dateTime()();
  // ohne Wachphasen
  IntColumn get minutes => integer()();
  // in einer Pause der Nacht, die dort als wach steht; zählt trotz der Überschneidung
  BoolColumn get inPause => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// Tassen, Gläser oder Zigaretten; 0 ist ein Eintrag
class Consumption extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get kind => textEnum<Substance>()();
  IntColumn get amount => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {day, kind},
  ];
}

class Symptoms extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get kind => textEnum<Complaint>()();
  // 0 keine bis 3 stark
  IntColumn get strength => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {day, kind},
  ];
}

@DataClassName('AppetiteRow')
class Appetite extends Table {
  TextColumn get id => text()();
  TextColumn get day => text().unique()();
  // 1 kaum bis 5 viel
  IntColumn get level => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// getrennt vom Appetit, damit Rückgängig im Abend-Check kein Gewicht mitnimmt
class Weights extends Table {
  TextColumn get id => text()();
  TextColumn get day => text().unique()();
  IntColumn get weightG => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class SideEffects extends Table {
  TextColumn get id => text()();
  TextColumn get medId => text().references(Meds, #id)();
  TextColumn get day => text()();
  TextColumn get what => text()();
  // 1 leicht, 2 mittel, 3 stark
  IntColumn get strength => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Appointments extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get kind => textEnum<ApptKind>().withDefault(const Constant('other'))();
  DateTimeColumn get at => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// eine Liste für alle Termine, nicht je Termin
class AppointmentNotes extends Table {
  TextColumn get id => text()();
  TextColumn get body => text()();
  DateTimeColumn get doneAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// die vier Aussagen 1 gar nicht bis 5 ganz
class SessionReviews extends Table {
  TextColumn get id => text()();
  TextColumn get appointmentId => text().unique().references(Appointments, #id)();
  IntColumn get understood => integer().nullable()();
  IntColumn get topics => integer().nullable()();
  IntColumn get approach => integer().nullable()();
  IntColumn get overall => integer().nullable()();
  TextColumn get takeaway => text().withDefault(const Constant(''))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// day ist der Tag der Erledigung; ohne lebende Erledigung zählt die Zeile nicht
class TaskNotes extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get day => text()();
  TextColumn get note => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {taskId, day},
  ];
}

// wie task_notes; Aktivitäten tragen ihre Bewertung in activity_log
class TaskRatings extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get day => text()();
  IntColumn get mastery => integer().nullable()();
  IntColumn get pleasure => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {taskId, day},
  ];
}

// day ist der App-Tag von at, gerechnet beim Speichern
class Situations extends Table {
  TextColumn get id => text()();
  DateTimeColumn get at => dateTime()();
  TextColumn get day => text()();
  TextColumn get situation => text()();
  TextColumn get feeling => text().nullable()();
  // 0 bis 10
  IntColumn get strength => integer().nullable()();
  TextColumn get thought => text().nullable()();
  TextColumn get behavior => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('TensionRow')
class TensionLog extends Table {
  TextColumn get id => text()();
  DateTimeColumn get at => dateTime()();
  TextColumn get day => text()();
  // 0 bis 100 in Zehnern
  IntColumn get value => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Skills extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  // für ab der Schwelle, sonst darunter
  BoolColumn get high => boolean()();
  IntColumn get position => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class DiaryFields extends Table {
  TextColumn get id => text()();
  TextColumn get label => text()();
  TextColumn get kind => textEnum<DiaryKind>()();
  IntColumn get position => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class DiaryCards extends Table {
  TextColumn get id => text()();
  TextColumn get day => text().unique()();
  // JSON: Feld-ID zu 0 bis 5
  TextColumn get values => text()();
  // JSON-Listen: Drang-Felder mit „gehandelt“, genutzte Skills
  TextColumn get acted => text()();
  TextColumn get skills => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

const milestoneTotals = [30, 100, 365];

// eine Zeile entsteht mit der Belohnung oder beim ersten Sehen
class Milestones extends Table {
  IntColumn get total => integer()();
  TextColumn get reward => text().withDefault(const Constant(''))();
  DateTimeColumn get seenAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {total};
}

// day ist der App-Tag von at, gerechnet beim Speichern
@DataClassName('AnxietyRow')
class AnxietyLog extends Table {
  TextColumn get id => text()();
  DateTimeColumn get at => dateTime()();
  TextColumn get day => text()();
  // 0 bis 10
  IntColumn get strength => integer()();
  IntColumn get minutes => integer().nullable()();
  TextColumn get trigger => text().nullable()();
  TextColumn get helped => text().nullable()();
  // Stärke danach, 0 bis 10
  IntColumn get after => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Activities extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// before und after sind Stimmungen 1 bis 5 wie in moods
@DataClassName('ActivityRow')
class ActivityLog extends Table {
  TextColumn get id => text()();
  TextColumn get activityId => text().references(Activities, #id)();
  TextColumn get day => text()();
  DateTimeColumn get startedAt => dateTime()();
  IntColumn get before => integer().nullable()();
  IntColumn get after => integer().nullable()();
  // Bewältigung und Freude, 0 bis 10
  IntColumn get mastery => integer().nullable()();
  IntColumn get pleasure => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// key aus diagnoses.json, null bei einer eigenen Diagnose
class Diagnoses extends Table {
  TextColumn get id => text()();
  TextColumn get key => text().nullable()();
  TextColumn get label => text()();
  TextColumn get icd => text().withDefault(const Constant(''))();
  BoolColumn get suspected => boolean()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// complete false: nach einem Treffer der Sicherheitsfrage gespeichert, aber nicht mit „Fertig“ beendet
class QuestionnaireAnswers extends Table {
  TextColumn get id => text()();
  TextColumn get bogenId => text()();
  IntColumn get version => integer()();
  TextColumn get day => text()();
  DateTimeColumn get at => dateTime()();
  // JSON {Frage-ID: Wert}, null für unbeantwortet
  TextColumn get answers => text()();
  BoolColumn get complete => boolean()();
  // höchster Wert, der an einer Sicherheitsfrage getippt wurde
  IntColumn get safetyMax => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('Dish')
class Dishes extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get effort => textEnum<Effort>()();
  IntColumn get servings => integer().withDefault(const Constant(2))();
  // ein Schritt je Zeile, höchstens 20.000 Zeichen
  TextColumn get steps => text().withDefault(const Constant(''))();
  TextColumn get sourceUrl => text().nullable()();
  // JSON, je Schritt Fingerabdruck, Zeiten und Herkunft; leer heißt noch nie vorgekocht
  TextColumn get timing => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('Grocery')
class Groceries extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get kind => textEnum<GroceryKind>()();
  RealColumn get kcal100 => real().nullable()();
  // Gramm je 100 g
  RealColumn get protein100 => real().nullable()();
  RealColumn get fat100 => real().nullable()();
  RealColumn get carbs100 => real().nullable()();
  // Gramm je Stück
  RealColumn get pieceG => real().nullable()();
  TextColumn get source => textEnum<KcalSource>().nullable()();
  // Schlüssel im Bundeslebensmittelschlüssel oder die Nummer der Packung
  TextColumn get sourceKey => text().nullable()();
  // „Immer da haben“, bei Haushaltssachen ab Werk an
  BoolColumn get keep => boolean().withDefault(const Constant(false))();
  // von Hand gewählter Gang, leer heißt Vorgabe aus de.json
  TextColumn get aisle => textEnum<Aisle>().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('DishLine')
class Ingredients extends Table {
  TextColumn get id => text()();
  TextColumn get dishId => text().references(Dishes, #id)();
  IntColumn get position => integer()();
  // wie getippt, „2-3 Zwiebeln“ soll beim nächsten Öffnen wieder so dastehen
  TextColumn get raw => text()();
  TextColumn get name => text()();
  RealColumn get amount => real().nullable()();
  TextColumn get unit => textEnum<FoodUnit>().nullable()();
  // erst, wenn die Zutat einmal auf der Einkaufsliste stand
  TextColumn get groceryId => text().nullable().references(Groceries, #id)();
  // von Hand, gilt vor der Rechnung aus Menge und Einheit
  RealColumn get grams => real().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// parts als JSON [{name, amount?, unit?, groceryId?, grams?, kcal100?, protein100?, fat100?, carbs100?}], ein später geändertes Rezept ändert den alten Topf nicht
class Pots extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get dishId => text().nullable().references(Dishes, #id)();
  TextColumn get name => text()();
  RealColumn get servings => real()();
  TextColumn get parts => text()();
  // das fertige Essen ohne Topf, nur dagegen rechnen Gramm
  IntColumn get weightG => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Meals extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  // nur bei „Heute“ eingetragen, sonst weiß niemand mehr, wann
  DateTimeColumn get at => dateTime().nullable()();
  TextColumn get name => text()();
  TextColumn get dishId => text().nullable().references(Dishes, #id)();
  TextColumn get potId => text().nullable().references(Pots, #id)();
  RealColumn get share => real().nullable()();
  TextColumn get shareKind => textEnum<ShareKind>().nullable()();
  // 1 „eher nicht“ bis 3 „gern“
  IntColumn get liked => integer().nullable()();
  // nur ohne Topf, sonst rechnet Rust beim Lesen
  IntColumn get kcalMin => integer().nullable()();
  IntColumn get kcalMax => integer().nullable()();
  // in Gramm, auch nur ohne Topf
  RealColumn get proteinMin => real().nullable()();
  RealColumn get proteinMax => real().nullable()();
  RealColumn get fatMin => real().nullable()();
  RealColumn get fatMax => real().nullable()();
  RealColumn get carbsMin => real().nullable()();
  RealColumn get carbsMax => real().nullable()();
  // „Nehme ich“ und „Gegessen“ im Vorrat
  TextColumn get stashId => text().nullable().references(StashItems, #id)();
  // so viele Portionen fehlen dort gerade wegen dieser Mahlzeit
  IntColumn get stashTook => integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('PlanDay')
class MealPlan extends Table {
  TextColumn get id => text()();
  TextColumn get day => text()();
  TextColumn get dishId => text().references(Dishes, #id)();
  // seitdem stehen die Zutaten auf der Einkaufsliste
  DateTimeColumn get listedAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {day, dishId},
  ];
}

@DataClassName('ShopItem')
class Shopping extends Table {
  TextColumn get id => text()();
  TextColumn get groceryId => text().references(Groceries, #id)();
  RealColumn get amount => real().nullable()();
  TextColumn get unit => textEnum<FoodUnit>().nullable()();
  TextColumn get origin => textEnum<ShopOrigin>()();
  DateTimeColumn get doneAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Barcodes extends Table {
  TextColumn get id => text()();
  // 13 oder 8 Stellen, wie ean() sie zurückgibt
  TextColumn get ean => text().unique()();
  TextColumn get groceryId => text().references(Groceries, #id)();
  RealColumn get packAmount => real().nullable()();
  TextColumn get packUnit => textEnum<FoodUnit>().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class PlanItems extends Table {
  TextColumn get id => text()();
  TextColumn get stage => textEnum<PlanStage>()();
  TextColumn get kind => textEnum<PlanKind>()();
  TextColumn get body => text()();
  // nur bei person
  TextColumn get phone => text().nullable()();
  IntColumn get position => integer()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// toDay leer heißt weggelegt
class TaskAways extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get fromDay => text()();
  // erster Tag, an dem sie wieder dran ist
  TextColumn get toDay => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

const _medsArea = 'meds';

// Tabelle und ihr Tag; Regeln, Geplantes, Merker und Nächte von der Uhr zählen nicht als Eintrag von Mika
const traced = {
  'completions': 'local_day',
  'token_events': "CASE kind WHEN 'rescue' THEN on_day ELSE for_day END",
  'intakes': 'local_day',
  'moods': 'day',
  // eine Schätzung, die der Uhr gewichen ist, zählt weiter, wie in _guessed
  'sleep':
      "CASE WHEN source != 'watch' "
      "OR day IN (SELECT day FROM sleep WHERE source = 'manual' AND watch_min IS NOT NULL) THEN day END",
  'consumption': 'day',
  'symptoms': 'day',
  'appetite': 'day',
  'weights': 'day',
  'side_effects': 'day',
  'task_notes': 'day',
  'task_ratings': 'day',
  'situations': 'day',
  'tension_log': 'day',
  'diary_cards': 'day',
  'anxiety_log': 'day',
  'activity_log': 'day',
  'questionnaire_answers': 'day',
  'pots': 'day',
  'meals': 'day',
  'idea_log': 'day',
  'clothes_log': 'day',
  'plant_log': 'day',
  'purchases': 'day',
  'watched': 'day',
  'walks': 'day',
  'sign_days': 'day',
  'bath_rounds': 'day',
  'morsels': 'read_day',
};

typedef Rating = ({int? mastery, int? pleasure});

const Rating noRating = (mastery: null, pleasure: null);

// Tagebuchkarte: Stärke 0 bis 5 je Feld-ID, Drang-Felder mit „gehandelt“, genutzte Skills
typedef Diary = ({Map<String, int> values, Set<String> acted, Set<String> skills});

const Diary noDiary = (values: {}, acted: {}, skills: {});

bool sameDiary(Diary a, Diary b) =>
    mapEquals(a.values, b.values) && setEquals(a.acted, b.acted) && setEquals(a.skills, b.skills);

// was der Abend-Check zeigt; ein fehlender Wert löscht beim Speichern den Eintrag
class DayLogDraft {
  const DayLogDraft({
    this.mood,
    this.drive,
    this.word,
    this.elevated,
    this.sleepMin,
    this.sleepFrom,
    this.appetite,
    this.consumption = const {},
    this.symptoms = const {},
    this.after = const {},
    this.ratings = const {},
    this.diary = noDiary,
  });

  final int? mood;
  final int? drive;
  final String? word;
  final bool? elevated;
  final int? sleepMin;
  // null heißt: noch kein Schlaf eingetragen
  final SleepSource? sleepFrom;
  final int? appetite;
  final Map<Substance, int> consumption;
  final Map<Complaint, int> symptoms;
  // Nachher-Werte je Eintrag in activity_log
  final Map<String, int?> after;
  // Bewältigung und Freude, noRating löscht
  final Map<Rated, Rating> ratings;
  final Diary diary;

  // hat Uhrzeiten, die ein Stepper nur runden würde; ändern geht im Schlaftagebuch
  bool get sleepTimed => sleepFrom == SleepSource.diary || sleepFrom == SleepSource.watch;

  @override
  bool operator ==(Object other) =>
      other is DayLogDraft &&
      mood == other.mood &&
      drive == other.drive &&
      word == other.word &&
      elevated == other.elevated &&
      sleepMin == other.sleepMin &&
      sleepFrom == other.sleepFrom &&
      appetite == other.appetite &&
      mapEquals(consumption, other.consumption) &&
      mapEquals(symptoms, other.symptoms) &&
      mapEquals(after, other.after) &&
      mapEquals(ratings, other.ratings) &&
      sameDiary(diary, other.diary);

  @override
  int get hashCode => Object.hash(mood, drive, word, elevated, sleepMin, sleepFrom, appetite);
}

// moods und sleep als ganze Zeile, der Rest hat je Tag eine feste Zeile und kommt mit dem Wert zurück
// guessed: Mika hatte seinen Schlaf schon selbst angegeben
typedef DayLogBefore = ({Mood? mood, SleepRow? slept, bool guessed, DayLogDraft draft});

class StepDraft {
  StepDraft(this.title, {this.id});

  final String? id;
  final String title;
}

class RefDraft {
  RefDraft({required this.id, required this.thumbPath, required this.embedding, required this.model});

  final String id;
  final String thumbPath;
  final Float32List embedding;
  final String model;
}

// was auf die Einkaufsliste soll; line ist die Zutat, die sich ihr Lebensmittel merkt
typedef ShopWish = ({String name, double? amount, FoodUnit? unit, GroceryKind kind, String? line});

// was in einem Topf ist; Gramm und Nährwert fehlen, wo sie beim Kochen nicht bekannt waren
typedef PotItem = ({
  String name,
  double? amount,
  FoodUnit? unit,
  String? groceryId,
  double? grams,
  double? kcal100,
  Macros macros100,
});

// wo ein Nährwert oder Gramm fehlen
sealed class FoodSpot {
  const FoodSpot();
}

class LineSpot extends FoodSpot {
  const LineSpot(this.line);

  final String line;
}

class PotSpot extends FoodSpot {
  const PotSpot(this.pot, this.at);

  final String pot;
  // Stelle in potParts
  final int at;
}

// 100 g reines Fett haben 900 kcal, mehr ist vertippt oder in kJ
const maxKcal100 = 900;
const maxMacro100 = 100;
const maxGrams = 100000;
const maxKcal = 100000;

// missing sind die Zutaten, zu denen Gramm oder Nährwert fehlen
typedef MealCount = ({Meal meal, Pot? pot, MealKcal kcal, MacroRanges macros, List<String> missing});

// ein Teil des Rückgängig; now ist false, wenn seitdem neu gewählt wurde
typedef UndoPart = ({Future<bool> Function() now, Future<void> Function() back});

typedef KcalDay = ({List<MealCount> meals, DaySum sum, MacroSums macros, int? goal});

class WakeRuleError implements Exception {
  const WakeRuleError(this.message);

  final String message;

  @override
  String toString() => message;
}

@DriftDatabase(
  tables: [
    Settings,
    Tasks,
    Rooms,
    TaskRules,
    Subtasks,
    Completions,
    Goals,
    GoalDays,
    TokenEvents,
    AutoRescue,
    Meds,
    DoseChanges,
    MedSlots,
    Intakes,
    MedCounts,
    AreaSwitches,
    CalLinks,
    HintsDismissed,
    WakeTargets,
    WakeRefs,
    Alarms,
    WakeLog,
    Moods,
    Sleep,
    Naps,
    Consumption,
    Symptoms,
    Appetite,
    Weights,
    SideEffects,
    Appointments,
    AppointmentNotes,
    Milestones,
    AnxietyLog,
    Activities,
    ActivityLog,
    Diagnoses,
    QuestionnaireAnswers,
    SessionReviews,
    TaskNotes,
    TaskRatings,
    Situations,
    TensionLog,
    Skills,
    DiaryFields,
    DiaryCards,
    Dishes,
    Groceries,
    Ingredients,
    Pots,
    Meals,
    MealPlan,
    Shopping,
    PlanItems,
    TaskAways,
    Barcodes,
    SleepPrograms,
    MoneyItems,
    Balances,
    Expenses,
    Ways,
    Trips,
    GiftPeople,
    Gifts,
    Ideas,
    IdeaLog,
    Clothes,
    ClothesLog,
    ClothMatches,
    ClothesAsked,
    Plants,
    PlantLog,
    Checkups,
    LabReports,
    LabValues,
    Shots,
    Findings,
    Purchases,
    GroceryMarks,
    Receipts,
    ReceiptLines,
    ReceiptNames,
    ReceiptDrafts,
    StashItems,
    Shops,
    ShelfPrices,
    ShopTicks,
    Walks,
    WeekItems,
    Visits,
    VisitSteps,
    Signs,
    SignDays,
    SignNotes,
    SmallViews,
    Journeys,
    BathSteps,
    BathRounds,
    Topics,
    Morsels,
    Watched,
    Wishes,
    MonthPhotos,
    MonthSkips,
    Proofs,
    Places,
    FocusRuns,
    FilmMarks,
    SaveGoals,
    SaveSteps,
    Cars,
    CarLog,
    ClimbDays,
    ClimbPicks,
    HutDays,
    HutPicks,
    CookDays,
    CookRuns,
    Outings,
    OutingMarks,
    Makeovers,
    MakeoverIdeas,
    PulseHours,
    OxygenNights,
    Workouts,
    FridgeRounds,
    Pairs,
    PairItems,
    Flyers,
    FlyerOffers,
    FlyerNames,
    CabinetItems,
    EnergyDeals,
    Meters,
    MeterReadings,
    MeterRates,
    SyncState,
    Outbox,
  ],
)
class AppDb extends _$AppDb {
  AppDb(super.e, {this.dir});

  // Basis für die Vorschaubilder, ohne (Tests) bleiben Dateien liegen
  final Directory? dir;

  static Future<AppDb> open(File file, String key) => openAs(file, key, AppDb.new);

  // eigener Konstruktor, damit Tests eine spätere Fassung unterschieben können
  @visibleForTesting
  static Future<T> openAs<T extends AppDb>(
    File file,
    String key,
    T Function(QueryExecutor e, {Directory? dir}) make,
  ) async {
    late final T db;
    // lazy, weil schemaVersion erst mit db feststeht
    final lazy = LazyDatabase(
      () => NativeDatabase.createInBackground(file, setup: _setup(file.path, key, db.schemaVersion)),
    );
    db = make(lazy, dir: file.parent);
    try {
      await db.customSelect('SELECT 1').get();
    } catch (e) {
      await db.close();
      final cause = e is DriftRemoteException ? e.remoteCause : null;
      switch (cause) {
        case CipherMissing() || CipherBroken() || WrongKey() || NewerData() || CopyFailed():
          throw cause!;
        default:
          rethrow;
      }
    }
    return db;
  }

  // läuft im Isolate von drift, darum ohne Bezug auf db
  static DatabaseSetup _setup(String path, String key, int version) => (raw) {
    unlock(raw, key);
    // Gelöschtes soll auch aus den freien Seiten der Datei verschwinden
    raw.execute('PRAGMA secure_delete = ON');
    guardVersion(raw, path, key, version);
  };

  // jede Schemaänderung erhöht um genau 1
  @override
  int get schemaVersion => 23;

  // dieselbe Zahl ohne offene Datenbank, für das Einspielen
  static const newest = 23;

  @protected
  MigrationStepWithVersion get upgrades => migrationSteps(
    from1To2: (m, schema) async {
      for (final table in [schema.consumption, schema.symptoms, schema.appetite, schema.weights]) {
        await m.createTable(table);
      }
      final Schema2(:settings, :moods, :sleep) = schema;
      for (final on in [settings.consumptionOn, settings.symptomsOn, settings.bodyOn, settings.sleepDiaryOn]) {
        await m.addColumn(settings, on);
      }
      await m.addColumn(moods, moods.elevated);
      final night = [
        sleep.source,
        sleep.bedAt,
        sleep.latencyMin,
        sleep.wakings,
        sleep.awakeMin,
        sleep.upAt,
        sleep.rested,
      ];
      for (final column in night) {
        await m.addColumn(sleep, column);
      }
    },
    from2To3: (m, schema) async {
      for (final table in [schema.sessionReviews, schema.taskNotes, schema.taskRatings, schema.situations]) {
        await m.createTable(table);
      }
      final Schema3(:settings, :tasks, :anxietyLog, :activityLog) = schema;
      for (final on in [settings.sessionOn, settings.homeworkOn, settings.situationsOn, settings.ratingsOn]) {
        await m.addColumn(settings, on);
      }
      await m.addColumn(tasks, tasks.homework);
      await m.addColumn(anxietyLog, anxietyLog.after);
      await m.addColumn(activityLog, activityLog.mastery);
      await m.addColumn(activityLog, activityLog.pleasure);
    },
    from3To4: (m, schema) async {
      for (final table in [schema.tensionLog, schema.skills, schema.diaryFields, schema.diaryCards]) {
        await m.createTable(table);
      }
      final Schema4(:settings, :alarms) = schema;
      await m.addColumn(settings, settings.dbtOn);
      await m.addColumn(settings, settings.tensionAt);
      await m.addColumn(alarms, alarms.count);
      await m.addColumn(alarms, alarms.gapMin);
    },
    from4To5: (m, schema) async {
      await m.addColumn(schema.settings, schema.settings.openedAt);
      await allAreasOn();
    },
    from5To6: (m, schema) async {
      final Schema6(:settings, :sleep, :tasks, :rooms) = schema;
      await m.addColumn(settings, settings.watchOn);
      await m.addColumn(sleep, sleep.watchMin);
      await m.createTable(rooms);
      await m.addColumn(tasks, tasks.roomId);
      await m.addColumn(tasks, tasks.minutes);
      await m.addColumn(settings, settings.householdOn);
    },
    from6To7: (m, schema) async {
      final Schema7(:dishes, :groceries, :ingredients, :pots, :meals, :mealPlan, :shopping) = schema;
      for (final table in [dishes, groceries, ingredients, pots, meals, mealPlan, shopping]) {
        await m.createTable(table);
      }
      await m.addColumn(schema.settings, schema.settings.foodOn);
    },
    // gilt auch für vorhandene Wecker, darum steht der Standard auf an
    from7To8: (m, schema) async {
      await m.addColumn(schema.alarms, schema.alarms.shuffle);
      // der Tag liegt weit vorn, weil dismissHint ältere wegräumt
      await m.database.customStatement(
        "INSERT INTO hints_dismissed (day, what) SELECT '9999-12-31', 'shuffle-news' "
        'WHERE EXISTS (SELECT 1 FROM alarms WHERE deleted_at IS NULL) '
        'AND (SELECT count(*) FROM wake_targets WHERE deleted_at IS NULL) > 1',
      );
    },
    from8To9: (m, schema) async {
      final Schema9(:settings, :tasks, :meds, :planItems, :taskAways) = schema;
      await m.createTable(planItems);
      await m.createTable(taskAways);
      await m.addColumn(meds, meds.asNeeded);
      await m.addColumn(meds, meds.maxIn24h);
      await m.addColumn(tasks, tasks.cue);
      await m.addColumn(settings, settings.region);
      await m.addColumn(settings, settings.backDay);
    },
    from9To10: (m, schema) async {
      final Schema10(:settings, :groceries, :ingredients, :pots, :meals, :barcodes) = schema;
      await m.createTable(barcodes);
      for (final column in [groceries.kcal100, groceries.pieceG, groceries.source, groceries.sourceKey]) {
        await m.addColumn(groceries, column);
      }
      await m.addColumn(ingredients, ingredients.grams);
      await m.addColumn(pots, pots.weightG);
      await m.addColumn(meals, meals.kcalMin);
      await m.addColumn(meals, meals.kcalMax);
      final kcal = [
        settings.kcalOn,
        settings.kcalAlertOn,
        settings.kcalGoal,
        settings.heightCm,
        settings.birthYear,
        settings.formula,
        settings.activity,
      ];
      for (final column in kcal) {
        await m.addColumn(settings, column);
      }
    },
    from10To11: (m, schema) async {
      final Schema11(
        :sleepPrograms,
        :moneyItems,
        :balances,
        :expenses,
        :ways,
        :trips,
        :giftPeople,
        :gifts,
        :ideas,
        :ideaLog,
        :clothes,
        :clothesLog,
        :plants,
        :plantLog,
        :checkups,
        :receipts,
        :receiptLines,
        :receiptNames,
        :receiptDrafts,
        :purchases,
        :groceryMarks,
        :stashItems,
        :shops,
        :weekItems,
        :visits,
        :visitSteps,
        :signs,
        :signDays,
        :signNotes,
        :smallViews,
        :journeys,
        :bathSteps,
        :bathRounds,
        :topics,
        :morsels,
        :monthPhotos,
        :monthSkips,
        :walks,
        :settings,
        :sleep,
        :groceries,
        :meals,
      ) = schema;
      final tables = [
        sleepPrograms, moneyItems, balances, expenses, ways, trips, //
        giftPeople, gifts, ideas, ideaLog, clothes, clothesLog, plants, plantLog, checkups,
        receipts, receiptLines, receiptNames, receiptDrafts, purchases, groceryMarks, stashItems, shops,
        weekItems, visits, visitSteps, signs, signDays, signNotes, smallViews,
        journeys, bathSteps, bathRounds, topics, morsels, monthPhotos, monthSkips, walks,
      ];
      for (final table in tables) {
        await m.createTable(table);
      }
      await m.createIndex(schema.sleepProgramsLive);
      await m.createIndex(schema.signsLive);
      final prefs = [
        settings.sleepPlanOn,
        settings.moneyOn,
        settings.moneyStartDay,
        settings.tripsOn,
        settings.giftsOn,
        settings.ideasOn,
        settings.wardrobeOn,
        settings.plantsOn,
        settings.healthOn,
        settings.lowOn,
        settings.stashOn,
        settings.shopOn,
        settings.weekPlanOn,
        settings.weekLoad,
        settings.weekFree,
        settings.visitOn,
        settings.signsOn,
        settings.signsNeed,
        settings.signsRest,
        settings.journeyOn,
        settings.bathOn,
        settings.bathMusic,
        settings.bathTaskId,
        settings.barberWeeks,
        settings.barberDay,
        settings.barberAsked,
        settings.barberQuiet,
        settings.learnOn,
        settings.monthOn,
        settings.mapOn,
      ];
      for (final column in prefs) {
        await m.addColumn(settings, column);
      }
      for (final column in [groceries.keep, groceries.aisle]) {
        await m.addColumn(groceries, column);
      }
      await m.database.customStatement("UPDATE groceries SET keep = 1 WHERE kind = 'household'");
      for (final column in [meals.stashId, meals.stashTook]) {
        await m.addColumn(meals, column);
      }
      await m.addColumn(sleep, sleep.timesOwn);
      // ohne Uhr kann im Tagebuch nur stehen, was Mika selbst gewählt hat
      await m.database.customStatement("UPDATE sleep SET times_own = 1 WHERE source = 'diary' AND watch_min IS NULL");
      await _addDentist();
    },
    from11To12: (m, schema) async {
      final Schema12(:medSlots, :doseChanges, :intakes) = schema;
      await m.addColumn(medSlots, medSlots.pieces);
      await m.addColumn(doseChanges, doseChanges.fromPlan);
      await m.addColumn(doseChanges, doseChanges.toPlan);
      await m.addColumn(intakes, intakes.timeKnown);
    },
    from12To13: (m, schema) async {
      final Schema13(:groceries, :meals, :plants) = schema;
      for (final column in [groceries.protein100, groceries.fat100, groceries.carbs100]) {
        await m.addColumn(groceries, column);
      }
      final grams = [
        meals.proteinMin, meals.proteinMax, meals.fatMin, meals.fatMax, meals.carbsMin, meals.carbsMax, //
      ];
      for (final column in grams) {
        await m.addColumn(meals, column);
      }
      await m.addColumn(plants, plants.water);
      await m.addColumn(plants, plants.fromPhoto);
      await m.createTable(schema.syncState);
      await m.createTable(schema.outbox);
      await m.createTable(schema.clothMatches);
      await m.createTable(schema.clothesAsked);
      await m.database.customStatement('INSERT INTO sync_state DEFAULT VALUES');
    },
    from13To14: (m, schema) async {
      await m.addColumn(schema.settings, schema.settings.receiptsOn);
      await m.addColumn(schema.receiptLines, schema.receiptLines.unclear);
      // ob die Menge zum Betrag passte, wurde bisher nicht gespeichert
      await m.database.customStatement('UPDATE receipt_lines SET unclear = 1 WHERE packs > 1');
      for (final table in [schema.labReports, schema.labValues, schema.shots, schema.findings, schema.shelfPrices]) {
        await m.createTable(table);
      }
    },
    from14To15: (m, schema) async {
      final alarms = schema.alarms;
      for (final column in [alarms.onlyDay, alarms.tripId, alarms.tripStart]) {
        await m.addColumn(alarms, column);
      }
    },
    from15To16: (m, schema) async {
      final Schema16(:tasks, :proofs, :places, :focusRuns) = schema;
      await m.addColumn(tasks, tasks.timerMin);
      await m.addColumn(tasks, tasks.placeId);
      for (final table in [proofs, places, focusRuns]) {
        await m.createTable(table);
      }
    },
    from16To17: (m, schema) async {
      final Schema17(:clothes, :clothMatches, :settings, :naps) = schema;
      await m.addColumn(clothes, clothes.formal);
      await m.addColumn(clothes, clothes.delicate);
      await m.addColumn(clothMatches, clothMatches.style);
      await m.addColumn(settings, settings.office);
      await m.createTable(naps);
    },
    from17To18: (m, schema) async {
      final Schema18(:settings, :journeys, :shopTicks, :watched, :focusRuns) = schema;
      await m.addColumn(settings, settings.tvOn);
      await m.addColumn(journeys, journeys.tripId);
      await m.createTable(shopTicks);
      await m.createTable(watched);
      // task_id darf jetzt leer sein, das geht in SQLite nur mit neuer Tabelle
      await m.alterTable(TableMigration(focusRuns, newColumns: [focusRuns.startAt, focusRuns.gapMin, focusRuns.runId]));
    },
    from18To19: (m, schema) async {
      final Schema19(:ways, :wishes) = schema;
      await m.addColumn(ways, ways.roads);
      await m.addColumn(ways, ways.place);
      await m.createTable(wishes);
    },
    from19To20: (m, schema) async {
      final Schema20(:settings, :dishes, :moneyItems, :monthPhotos, :walks) = schema;
      for (final column in [
        settings.filmAge, settings.filmNever, //
        settings.savingsOn, settings.savingsKeepCents, settings.savingsMonthCents, settings.carOn,
        settings.climbOn, settings.hutOn, settings.hutName, settings.dogName,
        settings.batchOn, settings.outingsOn, settings.makeoverOn,
        settings.pulseOn, settings.pulseShown, settings.askOn,
      ]) {
        await m.addColumn(settings, column);
      }
      for (final table in [
        schema.filmMarks, schema.saveGoals, schema.saveSteps, schema.cars, schema.carLog, //
        schema.climbDays, schema.climbPicks, schema.hutDays, schema.hutPicks,
        schema.cookDays, schema.cookRuns, schema.outings, schema.outingMarks,
        schema.makeovers, schema.makeoverIdeas, schema.pulseHours, schema.oxygenNights, schema.workouts,
      ]) {
        await m.createTable(table);
      }
      await m.addColumn(dishes, dishes.timing);
      await m.addColumn(moneyItems, moneyItems.carId);
      await m.addColumn(monthPhotos, monthPhotos.outingId);
      await m.addColumn(walks, walks.zone);
      await customStatement('UPDATE walks SET zone = (SELECT time_zone FROM settings)');
    },
    from20To21: (m, schema) async {
      final Schema21(:settings, :receiptLines, :fridgeRounds, :pairs, :pairItems) = schema;
      for (final column in [
        settings.fridgeOn,
        settings.foodNever,
        settings.pricesOn,
        settings.secondShopCents,
        settings.togetherOn,
      ]) {
        await m.addColumn(settings, column);
      }
      await m.addColumn(receiptLines, receiptLines.wrong);
      for (final table in [fridgeRounds, pairs, pairItems]) {
        await m.createTable(table);
      }
      await m.createIndex(schema.pairItemsLocal);
    },
    from21To22: (m, schema) async {
      for (final table in [schema.flyers, schema.flyerOffers, schema.flyerNames]) {
        await m.createTable(table);
      }
    },
    from22To23: (m, schema) async {
      final Schema23(:settings, :cabinetItems, :energyDeals, :meters, :meterReadings, :meterRates) = schema;
      for (final column in [settings.cabinetOn, settings.skyOn, settings.energyOn, settings.energyTask]) {
        await m.addColumn(settings, column);
      }
      for (final table in [cabinetItems, energyDeals, meters, meterReadings, meterRates]) {
        await m.createTable(table);
      }
    },
  );

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => inOneGo(this, schemaVersion, () async {
      await m.createAll();
      await into(settings).insert(const SettingsCompanion(wakeOn: Value(true), apptsOn: Value(true)));
      await into(syncState).insert(const SyncStateCompanion());
      await _addDentist();
    }),
    onUpgrade: (m, from, to) =>
        inOneGo(this, to, () => VersionedSchema.runMigrationSteps(migrator: m, from: from, to: to, steps: upgrades)),
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      // nur Tests öffnen noch ältere Fassungen
      if (details.versionNow < 23) return;
      await SyncStore(this).installTriggers();
    },
  );

  // einmal beim Umstellen auf Fassung 5; roh, weil die Tabellen später anders aussehen können
  @protected
  Future<void> allAreasOn() async {
    await customStatement(
      'UPDATE settings SET mood_on = 1, sleep_on = 1, sleep_diary_on = 1, consumption_on = 1, symptoms_on = 1, '
      'body_on = 1, appts_on = 1, week_review_on = 1, anxiety_on = 1, activities_on = 1, session_on = 1, '
      'homework_on = 1, situations_on = 1, ratings_on = 1, dbt_on = 1, questionnaires_on = 1',
    );
    await customStatement(
      "UPDATE settings SET questionnaires = '[\"who5\",\"phq9\",\"gad7\"]' WHERE questionnaires = '[]'",
    );
    // ein stillgelegter Wecker soll nach dem Update nicht von selbst wieder klingeln
    await customStatement(
      'UPDATE settings SET wake_on = 1 '
      'WHERE NOT EXISTS (SELECT 1 FROM alarms WHERE "on" = 1 AND deleted_at IS NULL)',
    );
    final now = DateTime.now();
    final start = await customSelect('SELECT COALESCE(max(day_start_min), 240) AS m FROM settings').getSingle();
    final day = appDayOf(now, start.read<int>('m'));
    if (!await medsOn(day)) {
      await customInsert(
        'INSERT INTO area_switches (id, area, "on", from_day, updated_at) VALUES (?, ?, 1, ?, ?) '
        'ON CONFLICT (area, from_day) DO UPDATE SET "on" = 1, updated_at = excluded.updated_at, deleted_at = NULL',
        variables: [Variable(newId()), const Variable(_medsArea), Variable(day), Variable(now)],
      );
    }
    if ((await customSelect('SELECT 1 FROM diary_fields LIMIT 1').get()).isNotEmpty) return;
    for (final (i, (label, kind)) in _diaryStart.indexed) {
      await customInsert(
        'INSERT INTO diary_fields (id, label, kind, position, updated_at) VALUES (?, ?, ?, ?, ?)',
        variables: [Variable(newId()), Variable(label), Variable(kind.name), Variable(i), Variable(now)],
      );
    }
  }

  // ohne Datum meldet er sich nicht; roh, weil die Tabelle später anders aussehen kann
  Future<void> _addDentist() => customInsert(
    'INSERT INTO checkups (id, title, preset, months, updated_at) VALUES (?, ?, ?, 6, ?)',
    variables: [Variable(newId()), const Variable('Zahnarzt'), const Variable(dentist), Variable(DateTime.now())],
  );

  // ohne calLinks und wakeLog: Neuplanen schreibt dort selbst, das gäbe eine Schleife
  Stream<void> get changes => tableUpdates(
    TableUpdateQuery.onAllTables([
      settings,
      tasks,
      rooms,
      taskRules,
      subtasks,
      completions,
      goals,
      goalDays,
      tokenEvents,
      autoRescue,
      meds,
      medSlots,
      intakes,
      medCounts,
      areaSwitches,
      alarms,
      wakeTargets,
      wakeRefs,
      appointments,
      taskAways,
      moneyItems,
      trips,
      smallViews,
      focusRuns,
      cars,
    ]),
  );

  // was Heute und „Mehr“ zeigen, aber nichts neu plant; outing_marks und Puls fehlen, die schreibt schon das Ansehen
  Stream<void> get entries => tableUpdates(
    TableUpdateQuery.onAllTables([
      moods,
      sleep,
      naps,
      consumption,
      symptoms,
      appetite,
      diaryCards,
      activityLog,
      taskRatings,
      sessionReviews,
      questionnaireAnswers,
      hintsDismissed,
      dishes,
      meals,
      mealPlan,
      pots,
      planItems,
      sleepPrograms,
      balances,
      giftPeople,
      gifts,
      ideas,
      clothes,
      plants,
      plantLog,
      checkups,
      labReports,
      shots,
      findings,
      stashItems,
      purchases,
      groceryMarks,
      walks,
      weekItems,
      visits,
      visitSteps,
      signs,
      signDays,
      signNotes,
      journeys,
      // ein verschobener Tag ändert, ob die Tabletten für eine Reise reichen
      doseChanges,
      bathSteps,
      bathRounds,
      topics,
      morsels,
      watched,
      wishes,
      monthPhotos,
      monthSkips,
      proofs,
      places,
      filmMarks,
      saveGoals,
      saveSteps,
      carLog,
      climbDays,
      climbPicks,
      hutDays,
      hutPicks,
      cookDays,
      outings,
      makeovers,
      makeoverIdeas,
      workouts,
      cabinetItems,
      energyDeals,
      meters,
      meterReadings,
      meterRates,
    ]),
  );

  // alles, was „Essen“ und seine Unterseiten zeigen
  Stream<void> get foodChanges => tableUpdates(
    TableUpdateQuery.onAllTables([
      dishes,
      groceries,
      ingredients,
      pots,
      meals,
      mealPlan,
      shopping,
      barcodes,
      purchases,
      groceryMarks,
      stashItems,
      shops,
      shelfPrices,
      receipts,
      receiptLines,
      receiptDrafts,
      cookDays,
      cookRuns,
      fridgeRounds,
      flyers,
      flyerOffers,
      flyerNames,
    ]),
  );

  Future<Setting> prefs() => (select(settings)..where((s) => s.id.equals(1))).getSingle();

  Future<String> today() async {
    final p = await prefs();
    return todayLocal(timeZone: p.timeZone, dayStartMin: p.dayStartMin);
  }

  Future<void> savePrefs(SettingsCompanion prefs) => (update(settings)..where((s) => s.id.equals(1))).write(prefs);

  Future<void> setRegion(String? region) => savePrefs(SettingsCompanion(region: Value(region)));

  Future<void> setBackDay(String? day) => savePrefs(SettingsCompanion(backDay: Value(day)));

  // Tage, an denen Mika etwas eingetragen hat, jeder einmal und der Reihe nach
  Future<List<String>> traces(String from) async {
    final days = [
      for (final MapEntry(key: table, value: tag) in traced.entries)
        'SELECT $tag AS d FROM $table WHERE deleted_at IS NULL',
    ].join(' UNION ');
    // jeder Tag einer kleineren Ansicht
    const small =
        'WITH RECURSIVE small(d, last) AS (SELECT from_day, to_day FROM small_views '
        'WHERE deleted_at IS NULL AND from_day <= to_day '
        "UNION SELECT date(d, '+1 day'), last FROM small WHERE d < last)";
    final rows = await customSelect(
      '$small SELECT d FROM ($days UNION SELECT d FROM small) WHERE d >= ? ORDER BY d',
      variables: [Variable.withString(from)],
    ).get();
    return [for (final r in rows) r.read<String>('d')];
  }

  // je App-Tag nur das erste Mal
  Future<void> noteOpened(DateTime at) async {
    final Setting(:openedAt, :dayStartMin) = await prefs();
    if (openedAt != null && appDayOf(openedAt, dayStartMin) == appDayOf(at, dayStartMin)) return;
    await savePrefs(SettingsCompanion(openedAt: Value(at)));
  }

  Future<List<Task>> liveTasks() =>
      (select(tasks)
            ..where((t) => t.deletedAt.isNull())
            ..orderBy([(t) => OrderingTerm.asc(t.timeMin, nulls: NullsOrder.last), (t) => OrderingTerm.asc(t.id)]))
          .get();

  Future<Task> task(String id) => (select(tasks)..where((t) => t.id.equals(id))).getSingle();

  Future<List<Subtask>> steps({String? taskId}) {
    final q = select(subtasks)
      ..where((s) => s.deletedAt.isNull())
      ..orderBy([(s) => OrderingTerm.asc(s.position)]);
    if (taskId != null) q.where((s) => s.taskId.equals(taskId));
    return q.get();
  }

  Future<List<Completion>> liveCompletions() => (select(completions)..where((c) => c.deletedAt.isNull())).get();

  Future<String> saveTask(TasksCompanion task, List<StepDraft> stepDrafts) {
    final now = DateTime.now();
    final id = task.id.present ? task.id.value : newId();
    return transaction(() async {
      final old = task.id.present ? await this.task(id) : null;
      if (old != null) {
        await (update(
          tasks,
        )..where((t) => t.id.equals(id))).write(task.copyWith(version: Value(old.version + 1), updatedAt: Value(now)));
      } else {
        await into(tasks).insert(task.copyWith(id: Value(id), updatedAt: Value(now)));
      }

      final saved = await this.task(id);
      if (old == null || !_sameRepeat(old, saved)) {
        final day = await today();
        // zweite Änderung am selben Tag überschreibt die erste; vor startDay gilt nie eine Regel (Zeitzonenreise)
        await into(taskRules).insertOnConflictUpdate(
          TaskRulesCompanion.insert(
            taskId: id,
            fromDay: old == null || saved.startDay.compareTo(day) > 0 ? saved.startDay : day,
            repeatKind: saved.repeatKind,
            weekdays: saved.weekdays,
            perWeek: saved.perWeek,
            everyN: Value(saved.everyN),
          ),
        );
        if (old != null) await fetchBack(id);
      }

      final kept = {for (final s in stepDrafts) ?s.id};
      await (update(subtasks)..where((s) => s.taskId.equals(id) & s.id.isNotIn(kept) & s.deletedAt.isNull())).write(
        SubtasksCompanion(deletedAt: Value(now), updatedAt: Value(now)),
      );
      for (final (i, s) in stepDrafts.indexed) {
        if (s.id == null) {
          await into(subtasks)
              .insert(SubtasksCompanion.insert(id: newId(), taskId: id, title: s.title, position: i, updatedAt: now));
        } else {
          await (update(subtasks)..where((row) => row.id.equals(s.id!))).write(
            SubtasksCompanion(title: Value(s.title), position: Value(i), updatedAt: Value(now)),
          );
        }
      }
      return id;
    });
  }

  Future<void> deleteTask(String id) async => _setDeleted(id, DateTime.now(), await today());

  Future<void> restoreTask(String id) => _setDeleted(id, null, null);

  Future<void> _setDeleted(String id, DateTime? at, String? day) => transaction(() async {
    final old = await task(id);
    final now = DateTime.now();
    await (update(tasks)..where((t) => t.id.equals(id))).write(
      TasksCompanion(
        deletedAt: Value(at),
        deletedDay: Value(day),
        version: Value(old.version + 1),
        updatedAt: Value(now),
      ),
    );
    if (old.placeId case final placeId?) {
      await (update(
        places,
      )..where((p) => p.id.equals(placeId))).write(PlacesCompanion(deletedAt: Value(at), updatedAt: Value(now)));
    }
    if (at != null) await (delete(focusRuns)..where((r) => r.taskId.equals(id) & r.gapMin.isNull())).go();
  });

  Future<List<TaskAway>> _awayRows([String? taskId]) {
    final q = select(taskAways)
      ..where((a) => a.deletedAt.isNull())
      ..orderBy([(a) => OrderingTerm.asc(a.id)]);
    if (taskId != null) q.where((a) => a.taskId.equals(taskId));
    return q.get();
  }

  // je Aufgabe die Zeiten, in denen sie verschoben oder weggelegt ist
  Future<Map<String, List<Away>>> aways() async {
    final byTask = <String, List<Away>>{};
    for (final a in await _awayRows()) {
      byTask.putIfAbsent(a.taskId, () => []).add(_away(a));
    }
    return byTask;
  }

  // ohne toDay weggelegt; zurück kommt „Rückgängig“
  Future<Future<void> Function()> shiftTask(String taskId, String? toDay) => transaction(() async {
    final rows = await _awayRows(taskId);
    final steps = shift(aways: [for (final a in rows) _away(a)], today: await today(), toDay: toDay);
    return _saveShifts(taskId, rows, steps);
  });

  // null, wenn nichts verschoben war
  Future<Future<void> Function()?> fetchBack(String taskId) => transaction(() async {
    final rows = await _awayRows(taskId);
    final steps = _backSteps(rows, await today());
    return steps.isEmpty ? null : _saveShifts(taskId, rows, steps);
  });

  Future<Future<void> Function()> _saveShifts(String taskId, List<TaskAway> rows, List<Shift> steps) async {
    Future<void> write(String id, Away a) => (update(taskAways)..where((row) => row.id.equals(id))).write(
      TaskAwaysCompanion(fromDay: Value(a.fromDay), toDay: Value(a.toDay), updatedAt: Value(DateTime.now())),
    );
    final shifted = await task(taskId);
    final written = <(String, Away, Away?)>[];
    for (final Shift(:row, :now, :was) in steps) {
      final id = row == null ? newId() : rows[row].id;
      written.add((id, now, was));
      if (row != null) {
        await write(id, now);
        continue;
      }
      await into(taskAways).insert(
        TaskAwaysCompanion.insert(
          id: id,
          taskId: taskId,
          fromDay: now.fromDay,
          toDay: Value(now.toDay),
          updatedAt: DateTime.now(),
        ),
      );
    }
    return () => transaction(() async {
      // seitdem geändert: dann bleibt alles, sonst wäre etwa eine jetzt tägliche Aufgabe wieder weggelegt
      if (!_sameRepeat(shifted, await task(taskId))) return;
      for (final (id, now, _) in written) {
        final still = select(taskAways)
          ..where(
            (a) =>
                a.id.equals(id) &
                a.fromDay.equals(now.fromDay) &
                a.toDay.equalsNullable(now.toDay) &
                a.deletedAt.isNull(),
          );
        if (await still.getSingleOrNull() == null) return;
      }
      for (final (id, _, was) in written) {
        if (was != null) {
          await write(id, was);
          continue;
        }
        final now = Value(DateTime.now());
        await (update(
          taskAways,
        )..where((a) => a.id.equals(id))).write(TaskAwaysCompanion(deletedAt: now, updatedAt: now));
      }
    });
  }

  Future<List<Room>> liveRooms() =>
      (select(rooms)
            ..where((r) => r.deletedAt.isNull())
            ..orderBy([(r) => OrderingTerm.asc(r.position), (r) => OrderingTerm.asc(r.id)]))
          .get();

  Future<String> addRoom(String name) => transaction(() async {
    final last = await customSelect('SELECT COALESCE(max(position), -1) AS p FROM rooms').getSingle();
    final id = newId();
    await into(
      rooms,
    ).insert(RoomsCompanion.insert(id: id, name: name, position: last.read<int>('p') + 1, updatedAt: DateTime.now()));
    return id;
  });

  Future<void> renameRoom(String id, String name) => (update(
    rooms,
  )..where((r) => r.id.equals(id))).write(RoomsCompanion(name: Value(name), updatedAt: Value(DateTime.now())));

  // gibt die mitgelöschten Aufgaben zurück, nur die holt restoreRoom wieder
  Future<List<String>> deleteRoom(String id) => transaction(() async {
    final inside = [
      for (final t in await (select(tasks)..where((t) => t.roomId.equals(id) & t.deletedAt.isNull())).get()) t.id,
    ];
    for (final task in inside) {
      await deleteTask(task);
    }
    final now = DateTime.now();
    await (update(
      rooms,
    )..where((r) => r.id.equals(id))).write(RoomsCompanion(deletedAt: Value(now), updatedAt: Value(now)));
    return inside;
  });

  Future<void> restoreRoom(String id, List<String> inside) => transaction(() async {
    await (update(rooms)..where((r) => r.id.equals(id))).write(
      RoomsCompanion(deletedAt: const Value(null), updatedAt: Value(DateTime.now())),
    );
    for (final task in inside) {
      await restoreTask(task);
    }
  });

  Future<void> complete(
    String taskId,
    String day,
    String zone, {
    ProofDraft proof = ProofDraft.none,
    DateTime? doneAt,
  }) => transaction(() async {
    final now = DateTime.now();
    final at = doneAt ?? now;
    await into(completions).insert(
      CompletionsCompanion.insert(
        id: newId(),
        taskId: taskId,
        localDay: day,
        timeZone: zone,
        doneAt: at,
        proofType: Value(proof.kind),
      ),
      onConflict: DoUpdate(
        (_) => CompletionsCompanion(
          doneAt: Value(at),
          timeZone: Value(zone),
          proofType: Value(proof.kind),
          deletedAt: const Value(null),
        ),
        target: [completions.taskId, completions.localDay],
      ),
    );
    if (proof.kind == Proof.none) {
      await dropProof(taskId, day, now);
    } else {
      await into(proofs).insertOnConflictUpdate(
        ProofsCompanion.insert(
          taskId: taskId,
          localDay: day,
          kind: proof.kind,
          note: Value(proof.note),
          photo: Value(proof.photo),
          minutes: Value(proof.minutes),
          placeId: Value(proof.placeId),
          updatedAt: now,
          deletedAt: const Value(null),
        ),
      );
    }
    // sonst hakte der Timer dieselbe Aufgabe später noch einmal ab
    await (delete(focusRuns)..where((r) => r.taskId.equals(taskId) & r.localDay.equals(day) & r.gapMin.isNull())).go();
  });

  Future<void> undo(String taskId, String day) => transaction(() async {
    final now = DateTime.now();
    await (update(completions)..where((c) => c.taskId.equals(taskId) & c.localDay.equals(day))).write(
      CompletionsCompanion(deletedAt: Value(now)),
    );
    await dropProof(taskId, day, now);
  });

  Future<void> markStep(String stepId, String? period) => (update(subtasks)..where((s) => s.id.equals(stepId))).write(
    SubtasksCompanion(donePeriod: Value(period), updatedAt: Value(DateTime.now())),
  );

  Future<void> setGoal(int goal, String fromDay) => transaction(() async {
    await savePrefs(SettingsCompanion(dailyGoal: Value(goal)));
    await into(goals).insertOnConflictUpdate(GoalsCompanion.insert(fromDay: fromDay, goal: goal));
  });

  Future<int> goalOn(String day) async {
    final row = await customSelect(
      'SELECT COALESCE((SELECT goal FROM goal_days WHERE day = ?1 AND deleted_at IS NULL), '
      '(SELECT goal FROM goals WHERE from_day <= ?1 ORDER BY from_day DESC LIMIT 1), 1) AS g',
      variables: [Variable.withString(day)],
      readsFrom: {goals, goalDays},
    ).getSingle();
    return row.read<int>('g');
  }

  // ein zweiter Tipp am selben Tag überschreibt; ältere Tage fliegen raus, sonst blieben Termintitel liegen
  Future<void> dismissHint(String day, String what) => transaction(() async {
    await (delete(hintsDismissed)..where((h) => h.day.isSmallerThanValue(day))).go();
    await into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: day, what: what));
  });

  // anders als sonst steht die Zeile da, solange der Hinweis offen ist; from7To8 legt sie an
  static const _news = 'shuffle-news';

  Future<bool> shuffleNews() async =>
      (await (select(hintsDismissed)..where((h) => h.what.equals(_news))).get()).isNotEmpty;

  Future<void> closeShuffleNews() => (delete(hintsDismissed)..where((h) => h.what.equals(_news))).go();

  static const _backup = 'backup-row';

  // solange die Zeile da ist, wartet die Erinnerung; gezählt wird sonst ab dem ersten Tag
  Future<bool> backupDue(String day) async {
    final rows = await (select(hintsDismissed)..where((h) => h.what.equals(_backup))).get();
    if (rows.any((h) => h.day.compareTo(day) > 0)) return false;
    final first = await firstDay();
    return first != null && daysBefore(first, -30).compareTo(day) <= 0;
  }

  Future<void> quietBackup(String day, {int days = 30}) => transaction(() async {
    await (delete(hintsDismissed)..where((h) => h.what.equals(_backup))).go();
    await into(hintsDismissed).insert(HintsDismissedCompanion.insert(day: daysBefore(day, -days), what: _backup));
  });

  Future<void> undoHint(String day, String what) =>
      (delete(hintsDismissed)..where((h) => h.day.equals(day) & h.what.equals(what))).go();

  Future<void> clearHints(String day, String prefix) =>
      (delete(hintsDismissed)..where((h) => h.day.equals(day) & h.what.like('$prefix%'))).go();

  Future<void> saveReward(int total, String reward) => into(milestones).insert(
    MilestonesCompanion.insert(total: Value(total), reward: Value(reward)),
    onConflict: DoUpdate((_) => MilestonesCompanion(reward: Value(reward))),
  );

  Future<Map<int, Milestone>> milestoneRows() async => {for (final m in await select(milestones).get()) m.total: m};

  // alle Grenzen bis einschließlich total, ein früheres Sehen bleibt stehen
  Future<void> markSeen(int total) => transaction(() async {
    final rows = await milestoneRows();
    final now = DateTime.now();
    for (final t in milestoneTotals) {
      if (t > total || rows[t]?.seenAt != null) continue;
      await into(milestones).insert(
        MilestonesCompanion.insert(total: Value(t), seenAt: Value(now)),
        onConflict: DoUpdate((_) => MilestonesCompanion(seenAt: Value(now))),
      );
    }
  });

  Future<Set<String>> dismissedHints(String day) async => {
    for (final h in await (select(hintsDismissed)..where((h) => h.day.equals(day))).get()) h.what,
  };

  Future<void> setGoalDay(String day, int goal) {
    final now = DateTime.now();
    return into(goalDays).insert(
      GoalDaysCompanion.insert(id: newId(), day: day, goal: goal, updatedAt: now),
      onConflict: DoUpdate(
        (_) => GoalDaysCompanion(goal: Value(goal), updatedAt: Value(now), deletedAt: const Value(null)),
        target: [goalDays.day],
      ),
    );
  }

  Future<void> clearGoalDay(String day) {
    final now = DateTime.now();
    return (update(
      goalDays,
    )..where((g) => g.day.equals(day))).write(GoalDaysCompanion(updatedAt: Value(now), deletedAt: Value(now)));
  }

  Future<List<GoalDay>> goalDayRows() async => [
    for (final g in await (select(goalDays)..where((g) => g.deletedAt.isNull())).get())
      GoalDay(day: g.day, goal: g.goal),
  ];

  Future<String?> firstDay() async {
    final row = await customSelect('SELECT MIN(from_day) AS d FROM goals', readsFrom: {goals}).getSingle();
    return row.read<String?>('d');
  }

  Future<String> addTokenEvent(TokenKind kind, {required String forDay, required String onDay}) async {
    final id = newId();
    await into(
      tokenEvents,
    ).insert(TokenEventsCompanion.insert(id: id, kind: kind, forDay: forDay, onDay: onDay, createdAt: DateTime.now()));
    return id;
  }

  // ein heutiger oder vergangener Ruhetag ist schon abgerechnet und bleibt
  Future<void> cancelRest(String forDay, {required String today}) async {
    if (forDay.compareTo(today) <= 0) return;
    await (update(tokenEvents)..where(
          (e) => e.kind.isInValues([TokenKind.rest, TokenKind.pause]) & e.forDay.equals(forDay) & e.deletedAt.isNull(),
        ))
        .write(TokenEventsCompanion(deletedAt: Value(DateTime.now())));
  }

  Future<void> setAuto(bool on, String fromDay) =>
      into(autoRescue).insertOnConflictUpdate(AutoRescueCompanion.insert(fromDay: fromDay, on: on));

  // gelöschte bleiben drin, Rust braucht sie bis zu ihrem Löschtag
  Future<List<Task>> allTasks() => select(tasks).get();

  Future<List<Goal>> goalRows() => select(goals).get();

  Future<List<TaskRule>> ruleRows() =>
      (select(taskRules)..orderBy([(r) => OrderingTerm.asc(r.taskId), (r) => OrderingTerm.asc(r.fromDay)])).get();

  Future<List<AutoRescueData>> autoRows() => select(autoRescue).get();

  // Reihenfolge ergibt seq: wer zuerst angelegt wurde, gilt zuerst
  Future<List<TokenEvent>> liveTokenEvents() =>
      (select(tokenEvents)
            ..where((e) => e.deletedAt.isNull())
            ..orderBy([(e) => OrderingTerm.asc(e.createdAt), (e) => OrderingTerm.asc(e.id)]))
          .get();

  Future<bool> restPlanned(String forDay) async {
    final rows =
        await (select(tokenEvents)..where(
              (e) =>
                  e.kind.isInValues([TokenKind.rest, TokenKind.pause]) & e.forDay.equals(forDay) & e.deletedAt.isNull(),
            ))
            .get();
    return rows.isNotEmpty;
  }

  Future<bool> autoOn(String day) async {
    final row = await customSelect(
      'SELECT COALESCE((SELECT "on" FROM auto_rescue WHERE from_day <= ? ORDER BY from_day DESC LIMIT 1), 1) AS a',
      variables: [Variable.withString(day)],
      readsFrom: {autoRescue},
    ).getSingle();
    return row.read<bool>('a');
  }

  Future<List<Med>> liveMeds() =>
      (select(meds)
            ..where((m) => m.deletedAt.isNull())
            ..orderBy([(m) => OrderingTerm.asc(m.id)]))
          .get();

  Future<Med> med(String id) => (select(meds)..where((m) => m.id.equals(id))).getSingle();

  // abgesetzte ohne Wiederaufnahme, zuletzt abgesetzte zuerst
  Future<List<Med>> stoppedMeds() {
    final next = alias(meds, 'next');
    return (select(meds)
          ..where(
            (m) =>
                m.deletedAt.isNotNull() &
                notExistsQuery(
                  selectOnly(next)
                    ..addColumns([next.id])
                    ..where(next.restartOf.equalsExp(m.id)),
                ),
          )
          ..orderBy([(m) => OrderingTerm.desc(m.deletedAt)]))
        .get();
  }

  // neuer Eintrag statt resumeMed, sonst wären die Tage der Pause nachträglich fällig
  Future<String> restartMed(String id) => transaction(() async {
    if (await _successor(id) case final next?) return next;
    final old = await med(id);
    final day = await today();
    final plan = await _planOn(old, day);
    final slots = [for (final (s, _) in plan) s];
    final pieces = [for (final (_, n) in plan) n];
    final fresh = await _succeed(old, day, asNeeded: old.asNeeded, slots: slots, pieces: pieces);
    await _moveIntakes(id, fresh, day);
    return fresh;
  });

  // neuer Eintrag wie bei restartMed, damit alte Tage ihre Regel behalten
  Future<String> switchMed(String id, {required bool asNeeded, List<int> slots = const [], required DateTime at}) =>
      transaction(() async {
        if (await _successor(id) case final next?) return next;
        final old = await med(id);
        // auf Bedarf bleibt heute Genommenes beim alten Eintrag, sonst wäre der Tag nicht mehr geschafft
        final covered = asNeeded ? const <(IntakeRow, int?)>[] : await coveredBy(id, slots, at);
        final day = await today();
        final each = onePieces(await _planOn(old, day), old.perIntake);
        if (old.deletedAt == null) await stopMed(id);
        final fresh = await _succeed(
          old.copyWith(perIntake: each),
          day,
          asNeeded: asNeeded,
          slots: slots,
        );
        for (final (t, slot) in covered) {
          // eine Einnahme ohne Zeit dazu verdeckte sonst stumm die nächste Zeit des Tages
          if (slot != null) await _moveIntake(t, fresh, slot);
        }
        return fresh;
      });

  // alle von heute, die früheste zuerst; ohne Zeit deckt sie nach dem Umstellen keine ab
  Future<List<(IntakeRow, int?)>> coveredBy(String id, List<int> slots, DateTime at) => transaction(() async {
    final day = await today();
    final taken = <(IntakeRow, int?)>[];
    for (String? from = id; from != null;) {
      final entry = await med(from);
      for (final t in await _takenOn(entry.id, day)) {
        taken.add((t, entry.asNeeded ? null : t.slotMin));
      }
      from = entry.restartOf;
    }
    taken.sort((a, b) => a.$1.takenAt.compareTo(b.$1.takenAt));
    final local = at.toLocal();
    // eine spätere Uhrzeit belegt keine Einnahme, die schon war; die eigene feste Zeit bleibt abgehakt
    bool ahead((IntakeRow, int?) e) => e.$1.takenAt.isAfter(at) && !slots.contains(e.$2);
    final before = taken.where((e) => !ahead(e)).toList();
    final covers = coverSlots(
      taken: [for (final (_, own) in before) own],
      slots: slots,
      atMin: local.hour * 60 + local.minute,
      dayStartMin: (await prefs()).dayStartMin,
    );
    return [
      for (final (i, (t, _)) in before.indexed) (t, covers[i]),
      for (final (t, _) in taken.where(ahead)) (t, null),
    ];
  });

  // ein doppelter Tipp bekommt denselben Nachfolger
  Future<String?> _successor(String id) async =>
      (await (select(meds)..where((m) => m.restartOf.equals(id))).getSingleOrNull())?.id;

  Future<String> _succeed(
    Med old,
    String day, {
    required bool asNeeded,
    required List<int> slots,
    List<double>? pieces,
  }) => saveMed(
    MedsCompanion(
      name: Value(old.name),
      dose: Value(old.dose),
      perIntake: Value(old.perIntake),
      warnDays: Value(old.warnDays),
      startDay: Value(day),
      restartOf: Value(old.id),
      asNeeded: Value(asNeeded),
      maxIn24h: Value(old.maxIn24h),
    ),
    slots,
    pieces: pieces,
  );

  // sonst böte der neue Eintrag eine heute schon genommene Dosis noch einmal an
  Future<void> _moveIntakes(String from, String to, String day) async {
    for (final t in await _takenOn(from, day)) {
      await _moveIntake(t, to, await _freeSlot(to, day, t.slotMin));
    }
  }

  Future<List<IntakeRow>> _takenOn(String medId, String day) =>
      (select(intakes)..where((t) => t.medId.equals(medId) & t.localDay.equals(day) & t.deletedAt.isNull())).get();

  Future<void> _moveIntake(IntakeRow t, String to, int slot) async {
    final now = DateTime.now();
    await (update(
      intakes,
    )..where((i) => i.id.equals(t.id))).write(IntakesCompanion(deletedAt: Value(now), updatedAt: Value(now)));
    await into(intakes).insert(t.copyWith(id: newId(), medId: to, slotMin: slot, updatedAt: now));
  }

  // sonst verwirft der Index intakes_live die zweite Einnahme; am Ende des App-Tags geht es rückwärts
  Future<int> _freeSlot(String medId, String day, int min) async {
    final used = {for (final t in await _takenOn(medId, day)) t.slotMin};
    if (!used.contains(min)) return min;
    final start = (await prefs()).dayStartMin;
    final since = sinceDayStart(min, start);
    return [
      for (var m = since + 1; m < 24 * 60; m++) m,
      for (var m = since - 1; m >= 0; m--) m,
    ].map((m) => (m + start) % (24 * 60)).firstWhere((m) => !used.contains(m));
  }

  Future<List<MedSlot>> _slotRows(String medId) =>
      (select(medSlots)
            ..where((s) => s.medId.equals(medId) & s.deletedAt.isNull())
            ..orderBy([(s) => OrderingTerm.asc(s.fromDay)]))
          .get();

  MedSlot? _rowOn(List<MedSlot> rows, String day) => rows.where((s) => s.fromDay.compareTo(day) <= 0).lastOrNull;

  // nur für heute und später, davor gehört zu einer Zeile ohne eigene Zahlen die Zahl aus den Dosis-Änderungen
  MedPlan _planIn(MedSlot? row, double perIntake) {
    if (row == null) return const [];
    final slots = _minutes(row.slots);
    return ownPlan(slots, row.pieces) ?? evenPlan(slots, perIntake);
  }

  Future<MedPlan> _planOn(Med med, String day) async => _planIn(_rowOn(await _slotRows(med.id), day), med.perIntake);

  Future<void> _putSlots(String medId, String day, String slots, String? pieces) {
    final now = DateTime.now();
    return into(medSlots).insert(
      MedSlotsCompanion.insert(
        id: newId(),
        medId: medId,
        fromDay: day,
        slots: slots,
        pieces: Value(pieces),
        updatedAt: now,
      ),
      onConflict: DoUpdate(
        (_) => MedSlotsCompanion(slots: Value(slots), pieces: Value(pieces), updatedAt: Value(now)),
        target: [medSlots.medId, medSlots.fromDay],
      ),
    );
  }

  // die Zeiten bleiben, nur die Zahlen der Tage von first bis vor end ändern sich; each gilt danach ohne eigene Zahlen
  Future<void> _setPieces(String medId, MedPlan plan, double each, {String? first, String? end}) async {
    final start = (await prefs()).dayStartMin;
    final rows = await _slotRows(medId);
    final facts = (await medFacts()).firstWhere((f) => f.id == medId);
    final even = plan.every((e) => e.$2 == each);
    String? fresh(MedSlot row) {
      // eine Zeile mit einer Zahl für alle Zeiten bleibt so
      if (even && row.pieces == null) return null;
      final day = first != null && row.fromDay.compareTo(first) < 0 ? first : row.fromDay;
      return writePieces(carried(plan, planOn(facts, day, _minutes(row.slots)), start), each);
    }

    if (end != null) {
      final row = _rowOn(rows, end);
      if (row != null && row.pieces != fresh(row)) await _putSlots(medId, end, row.slots, row.pieces);
    }
    if (first != null) {
      final row = _rowOn(rows, first);
      if (row != null && row.pieces != fresh(row)) await _putSlots(medId, first, row.slots, fresh(row));
    }
    for (final row in rows) {
      if (first != null && row.fromDay.compareTo(first) < 0 || end != null && row.fromDay.compareTo(end) >= 0) continue;
      if (row.pieces != fresh(row)) await _putSlots(medId, row.fromDay, row.slots, fresh(row));
    }
  }

  // doseFrom ist der erste Tag mit der neuen Dosis, ohne ihn entsteht keine Dosis-Änderung; pieces gehört zu slots
  Future<String> saveMed(MedsCompanion med, List<int> slots, {List<double>? pieces, double? count, String? doseFrom}) {
    final id = med.id.present ? med.id.value : newId();
    return transaction(() async {
      final before = med.id.present ? await this.med(id) : null;
      final day = await today();
      final startDay = med.startDay.present ? med.startDay.value : before!.startDay;
      final fromDay = before == null || startDay.compareTo(day) > 0 ? startDay : day;
      final wanted = med.perIntake.present ? med.perIntake.value : before!.perIntake;
      final plan = pieces == null ? evenPlan(slots, wanted) : planOf(slots, pieces);
      final old = before == null ? const <(int, double)>[] : await _planOn(before, fromDay);

      var perIntake = evenPieces(plan) ?? wanted;
      if (before != null) {
        final dose = med.dose.present ? med.dose.value : before.dose;
        final (each, :changed) = await _newDose(before, old, dose, plan, wanted, doseFrom);
        perIntake = each;
        // die alte Grenze in Stück passt nicht zur neuen Stärke
        if (changed && !med.maxIn24h.present) med = med.copyWith(maxIn24h: const Value(null));
      }

      final written = med.copyWith(id: Value(id), perIntake: Value(perIntake), updatedAt: Value(DateTime.now()));
      if (before == null) {
        await into(meds).insert(written);
      } else {
        await (update(meds)..where((m) => m.id.equals(id))).write(written);
      }

      final json = jsonEncode(slots);
      final own = writePieces(plan, perIntake);
      final row = _rowOn(await _slotRows(id), fromDay);
      if (row == null || row.slots != json || row.pieces != own) await _putSlots(id, fromDay, json, own);
      if (fromDay == day) await _followSlots(id, day, [for (final (s, _) in old) s], slots);
      if (count != null) await addCount(id, count);
      return id;
    });
  }

  // schreibt die Dosis-Änderung und die Zahlen der Tage davor, gibt die Zahl ohne eigene je Zeit zurück
  Future<(double, {bool changed})> _newDose(
    Med before,
    MedPlan old,
    String dose,
    MedPlan plan,
    double wanted,
    String? doseFrom,
  ) async {
    final start = (await prefs()).dayStartMin;
    final other = !sameDose(old, before.perIntake, plan, wanted, start);
    final changed = other || dose != before.dose;
    final from = doseFrom == null ? null : await _doseChangeOn(before.id, doseFrom);
    final fromPlan = switch (from) {
      null => old,
      DoseChange(:final fromPlan?) => readPlan(fromPlan),
      DoseChange(:final fromPerIntake) => evenPlan([for (final (s, _) in old) s], fromPerIntake),
    };
    // eine zweite Änderung am selben Tag berichtigt die erste, die Dosis davor bleibt
    final back = from != null && dose == from.fromDose && sameDose(fromPlan, from.fromPerIntake, plan, wanted, start);
    // Zeilen ohne eigene Zahlen lesen perIntake, darum ändert es sich nur mit der Dosis
    final each = plan.isEmpty ? wanted : evenPieces(plan);
    final perIntake = back ? from.fromPerIntake : (other ? each : null) ?? before.perIntake;

    if (other || perIntake != before.perIntake) {
      final first = doseFrom ?? (await doseChangesOf(before.id)).lastOrNull?.day;
      await _setPieces(before.id, plan, perIntake, first: first);
    }
    if (back) {
      await _dropDoseChange(from.id);
    } else if (doseFrom != null && changed) {
      final fromPerIntake = from?.fromPerIntake ?? before.perIntake;
      final split = fromPlan.any((e) => e.$2 != fromPerIntake) || plan.any((e) => e.$2 != perIntake);
      await _putDoseChange(
        DoseChangesCompanion(
          medId: Value(before.id),
          day: Value(doseFrom),
          fromDose: Value(from?.fromDose ?? before.dose),
          toDose: Value(dose),
          fromPerIntake: Value(fromPerIntake),
          toPerIntake: Value(perIntake),
          fromPlan: Value(split ? writePlan(fromPlan) : null),
          toPlan: Value(split ? writePlan(plan) : null),
        ),
      );
    }
    return (perIntake, changed: changed);
  }

  // dieselbe Zeile, damit „Rückgängig“ von vorher sie noch findet; Menge und Zeitpunkt bleiben, also auch der Bestand
  Future<void> _followSlots(String medId, String day, List<int> old, List<int> slots) async {
    final taken = await _takenOn(medId, day)
      ..sort((a, b) => a.takenAt.compareTo(b.takenAt));
    final moved = followSlots(
      old: old,
      new_: slots,
      taken: [
        for (final t in taken)
          if (t.takenAt.toLocal() case final at) (t.slotMin, at.hour * 60 + at.minute),
      ],
      dayStartMin: (await prefs()).dayStartMin,
    );
    for (final (from, to) in moved) {
      await (update(intakes)..where((t) => t.id.equals(taken.firstWhere((t) => t.slotMin == from).id))).write(
        IntakesCompanion(slotMin: Value(to), updatedAt: Value(DateTime.now())),
      );
    }
  }

  Future<DoseChange?> _doseChangeOn(String medId, String day) => (select(
    doseChanges,
  )..where((c) => c.medId.equals(medId) & c.day.equals(day) & c.deletedAt.isNull())).getSingleOrNull();

  Future<void> _putDoseChange(DoseChangesCompanion change) {
    final written = change.copyWith(updatedAt: Value(DateTime.now()), deletedAt: const Value(null));
    return into(doseChanges).insert(
      written.copyWith(id: Value(newId())),
      onConflict: DoUpdate((_) => written, target: [doseChanges.medId, doseChanges.day]),
    );
  }

  Future<void> moveDoseChange(String id, String day) => transaction(() async {
    final old = await (select(doseChanges)..where((c) => c.id.equals(id))).getSingle();
    // sonst behielten die Tage dazwischen ihre alten Zahlen
    if (day.compareTo(old.day) < 0) {
      await _setPieces(old.medId, await _planAfter(old), old.toPerIntake, first: day, end: old.day);
    } else {
      await _setPieces(old.medId, await _planBefore(old), old.fromPerIntake, first: old.day, end: day);
    }
    await _dropDoseChange(id);
    await _putDoseChange(
      DoseChangesCompanion(
        medId: Value(old.medId),
        day: Value(day),
        fromDose: Value(old.fromDose),
        toDose: Value(old.toDose),
        fromPerIntake: Value(old.fromPerIntake),
        toPerIntake: Value(old.toPerIntake),
        fromPlan: Value(old.fromPlan),
        toPlan: Value(old.toPlan),
      ),
    );
  });

  // die Tage davor bekommen die neue Dosis, beim Zurückholen wieder die alte
  Future<void> deleteDoseChange(String id, {bool deleted = true}) => transaction(() async {
    final old = await (select(doseChanges)..where((c) => c.id.equals(id))).getSingle();
    final prev = (await doseChangesOf(old.medId)).where((c) => c.day.compareTo(old.day) < 0).lastOrNull;
    final (plan, each) = deleted
        ? (await _planAfter(old), old.toPerIntake)
        : (await _planBefore(old), old.fromPerIntake);
    await _setPieces(old.medId, plan, each, first: prev?.day, end: old.day);
    await _dropDoseChange(id, deleted: deleted);
  });

  // was ab dem Tag der Änderung gilt, die Zeiten können seitdem andere sein als im gespeicherten Plan
  Future<MedPlan> _planAfter(DoseChange c) async => _planIn(_rowOn(await _slotRows(c.medId), c.day), c.toPerIntake);

  Future<MedPlan> _planBefore(DoseChange c) async => c.fromPlan == null
      ? evenPlan([for (final (s, _) in await _planAfter(c)) s], c.fromPerIntake)
      : readPlan(c.fromPlan!);

  Future<void> _dropDoseChange(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(doseChanges)..where((c) => c.id.equals(id))).write(
      DoseChangesCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<List<DoseChange>> doseChangesOf(String medId) =>
      (select(doseChanges)
            ..where((c) => c.deletedAt.isNull() & c.medId.equals(medId))
            ..orderBy([(c) => OrderingTerm.asc(c.day)]))
          .get();

  Future<List<DoseChange>> doseChangesBetween(String from, String to) =>
      (select(doseChanges)
            ..where((c) => c.deletedAt.isNull() & c.day.isBetweenValues(from, to))
            ..orderBy([(c) => OrderingTerm.asc(c.day)]))
          .get();

  // ein doppelter Tipp bleibt eine Einnahme, der Index intakes_live lässt die zweite fallen
  Future<String> take(String medId, String day, int slotMin, double amount) => transaction(() async {
    final now = DateTime.now();
    await into(intakes).insert(
      IntakesCompanion.insert(
        id: newId(),
        medId: medId,
        localDay: day,
        slotMin: slotMin,
        amount: amount,
        takenAt: now,
        updatedAt: now,
      ),
      mode: InsertMode.insertOrIgnore,
    );
    return (await _takenOn(medId, day)).firstWhere((t) => t.slotMin == slotMin).id;
  });

  Future<void> undoTake(String medId, String day, int slotMin) {
    final now = DateTime.now();
    return (update(intakes)..where(
          (t) => t.medId.equals(medId) & t.localDay.equals(day) & t.slotMin.equals(slotMin) & t.deletedAt.isNull(),
        ))
        .write(IntakesCompanion(deletedAt: Value(now), updatedAt: Value(now)));
  }

  Future<String> takeAsNeeded(String medId, DateTime at, double amount) => transaction(() async {
    final day = appDayOf(at, (await prefs()).dayStartMin);
    final local = at.toLocal();
    final id = newId();
    await into(intakes).insert(
      IntakesCompanion.insert(
        id: id,
        medId: medId,
        localDay: day,
        slotMin: await _freeSlot(medId, day, local.hour * 60 + local.minute),
        amount: amount,
        takenAt: at,
        updatedAt: DateTime.now(),
      ),
    );
    return id;
  });

  // false, wenn sie schon weg ist, etwa beim Umstellen umgezogen
  Future<bool> undoIntake(String id) async {
    final now = Value(DateTime.now());
    final hit = await (update(
      intakes,
    )..where((t) => t.id.equals(id) & t.deletedAt.isNull())).write(IntakesCompanion(deletedAt: now, updatedAt: now));
    return hit > 0;
  }

  // dieselbe Zeile, darum stimmen Zeit, Menge und Bestand wieder; false, wenn es nicht geht
  Future<bool> restoreIntake(String id) => transaction(() async {
    final t = await (select(intakes)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (t == null || t.deletedAt == null) return false;
    final slot = await _freeSlot(t.medId, t.localDay, t.slotMin);
    // eine feste Zeit ist inzwischen neu abgehakt
    if (slot != t.slotMin && !(await med(t.medId)).asNeeded) return false;
    await (update(intakes)..where((i) => i.id.equals(id))).write(
      IntakesCompanion(slotMin: Value(slot), deletedAt: const Value(null), updatedAt: Value(DateTime.now())),
    );
    return true;
  });

  // die letzten 24 Stunden wie in Rust und alles mit späterer Uhrzeit
  Future<List<(IntakeRow, Med)>> recentIntakes(String medId, DateTime now) async {
    final p = await prefs();
    return [
      for (final row in await _chainIntakes(medId))
        if (row.$1.takenAt.isAfter(now) || inLast24H(intake: intakeFact(row.$1, p), nowMs: now.millisecondsSinceEpoch))
          row,
    ];
  }

  // sieben Tage, damit auch eine falsch datierte wieder weggeht; die zuletzt eingetragene immer, die neueste zuerst
  Future<List<(IntakeRow, Med)>> erasableIntakes(String medId, DateTime now) async {
    final rows = await _chainIntakes(medId);
    final since = now.subtract(const Duration(days: 7));
    final last = rows.where((row) => !row.$1.takenAt.isAfter(now)).lastOrNull;
    return [
      for (final row in rows.reversed)
        if (row == last || row.$1.takenAt.isAfter(since)) row,
    ];
  }

  // auch von den Einträgen vor dem Umstellen, die früheste zuerst
  Future<List<(IntakeRow, Med)>> _chainIntakes(String medId) async {
    final found = <(IntakeRow, Med)>[];
    for (String? from = medId; from != null;) {
      final entry = await med(from);
      final live = select(intakes)..where((t) => t.medId.equals(entry.id) & t.deletedAt.isNull());
      found.addAll([for (final t in await live.get()) (t, entry)]);
      from = entry.restartOf;
    }
    return found..sort((a, b) => a.$1.takenAt.compareTo(b.$1.takenAt));
  }

  Future<void> addCount(String medId, double amount) {
    final now = DateTime.now();
    return into(medCounts)
        .insert(MedCountsCompanion.insert(id: newId(), medId: medId, amount: amount, countedAt: now, updatedAt: now));
  }

  Future<void> stopMed(String id) async => _setStopped(id, DateTime.now(), await today());

  Future<void> resumeMed(String id) => _setStopped(id, null, null);

  Future<void> _setStopped(String id, DateTime? at, String? day) => (update(meds)..where((m) => m.id.equals(id))).write(
    MedsCompanion(deletedAt: Value(at), deletedDay: Value(day), updatedAt: Value(DateTime.now())),
  );

  // ohne Eintrag ist der Bereich aus
  Future<bool> medsOn(String day) async {
    final row = await customSelect(
      'SELECT COALESCE((SELECT "on" FROM area_switches WHERE area = ? AND from_day <= ? AND deleted_at IS NULL '
      'ORDER BY from_day DESC LIMIT 1), 0) AS a',
      variables: [Variable.withString(_medsArea), Variable.withString(day)],
      readsFrom: {areaSwitches},
    ).getSingle();
    return row.read<bool>('a');
  }

  Future<void> setMedsOn(bool on, String fromDay) {
    final now = DateTime.now();
    return into(areaSwitches).insert(
      AreaSwitchesCompanion.insert(id: newId(), area: _medsArea, on: on, fromDay: fromDay, updatedAt: now),
      onConflict: DoUpdate(
        (_) => AreaSwitchesCompanion(on: Value(on), updatedAt: Value(now)),
        target: [areaSwitches.area, areaSwitches.fromDay],
      ),
    );
  }

  Future<List<AreaSwitch>> medsOnRows() =>
      (select(areaSwitches)..where((a) => a.area.equals(_medsArea) & a.deletedAt.isNull())).get();

  // je Medikament die Einnahmezeiten, die an diesem Tag gelten
  Future<Map<String, List<int>>> medSlotsOn(String day) async {
    final rows = await customSelect(
      'SELECT med_id, slots FROM med_slots s WHERE deleted_at IS NULL AND from_day = '
      '(SELECT MAX(from_day) FROM med_slots WHERE med_id = s.med_id AND from_day <= ? AND deleted_at IS NULL)',
      variables: [Variable.withString(day)],
      readsFrom: {medSlots},
    ).get();
    return {for (final r in rows) r.read<String>('med_id'): _minutes(r.read<String>('slots'))};
  }

  // abgesetzte bleiben drin, Rust braucht sie bis zu ihrem Absetztag
  Future<List<MedFacts>> medFacts() async {
    final slots = <String, List<SlotsFrom>>{};
    for (final s
        in await (select(medSlots)
              ..where((s) => s.deletedAt.isNull())
              ..orderBy([(s) => OrderingTerm.asc(s.fromDay)]))
            .get()) {
      slots
          .putIfAbsent(s.medId, () => [])
          .add(
            SlotsFrom(
              fromDay: s.fromDay,
              slotsMin: Uint16List.fromList(_minutes(s.slots)),
              pieces: Float32List.fromList(s.pieces == null ? const [] : readPieces(s.pieces!)),
            ),
          );
    }
    final p = await prefs();
    final taken = <String, List<Intake>>{};
    for (final t in await (select(intakes)..where((t) => t.deletedAt.isNull())).get()) {
      taken.putIfAbsent(t.medId, () => []).add(intakeFact(t, p));
    }
    final counts = <String, List<Count>>{};
    for (final c in await (select(medCounts)..where((c) => c.deletedAt.isNull())).get()) {
      counts
          .putIfAbsent(c.medId, () => [])
          .add(Count(amount: c.amount, countedAtMs: c.countedAt.millisecondsSinceEpoch));
    }
    final changes = <String, List<DoseChange>>{};
    for (final c in await select(doseChanges).get()) {
      changes.putIfAbsent(c.medId, () => []).add(c);
    }
    return [
      for (final m in await select(meds).get())
        MedFacts(
          id: m.id,
          startDay: m.startDay,
          deletedDay: m.deletedDay,
          slots: slots[m.id] ?? const [],
          intakes: taken[m.id] ?? const [],
          counts: counts[m.id] ?? const [],
          doseChanges: [
            for (final c in changes[m.id] ?? const <DoseChange>[])
              if (c.deletedAt == null) doseFact(c),
          ],
          // auch gelöschte: der Bestand ist deshalb nicht der neue
          strengthSinceMs: (changes[m.id] ?? const <DoseChange>[])
              .where((c) => c.fromDose != m.dose || c.toDose != m.dose)
              .map((c) => c.updatedAt.millisecondsSinceEpoch)
              .fold<int?>(null, (last, at) => last == null || at > last ? at : last),
          perIntake: m.perIntake,
          warnDays: m.warnDays,
          restartOf: m.restartOf,
          asNeeded: m.asNeeded,
          maxIn24H: m.maxIn24h,
        ),
    ];
  }

  Future<List<CalLink>> linksFrom(String day) =>
      (select(calLinks)..where((l) => l.localDay.isBiggerOrEqualValue(day))).get();

  Future<Set<String>> ownEventIds() async => {for (final l in await select(calLinks).get()) l.eventId};

  Future<void> saveLink(
    String taskId,
    String day,
    String calendarId,
    String eventId,
    DateTime start,
    DateTime end,
    int taskMin,
  ) => into(calLinks).insertOnConflictUpdate(
    CalLinksCompanion.insert(
      taskId: taskId,
      localDay: day,
      calendarId: calendarId,
      eventId: eventId,
      wroteStartMs: start.millisecondsSinceEpoch,
      wroteEndMs: end.millisecondsSinceEpoch,
      taskMin: taskMin,
    ),
  );

  Future<void> markWritten(CalLink l, DateTime start, DateTime end, int taskMin) =>
      (update(calLinks)..where((r) => r.taskId.equals(l.taskId) & r.localDay.equals(l.localDay))).write(
        CalLinksCompanion(
          moved: const Value(false),
          wroteStartMs: Value(start.millisecondsSinceEpoch),
          wroteEndMs: Value(end.millisecondsSinceEpoch),
          taskMin: Value(taskMin),
        ),
      );

  Future<void> markMoved(CalLink l) =>
      (update(calLinks)..where((r) => r.taskId.equals(l.taskId) & r.localDay.equals(l.localDay))).write(
        const CalLinksCompanion(moved: Value(true)),
      );

  Future<void> markGone(CalLink l) =>
      (update(calLinks)..where((r) => r.taskId.equals(l.taskId) & r.localDay.equals(l.localDay))).write(
        const CalLinksCompanion(gone: Value(true)),
      );

  Future<void> dropLink(CalLink l) =>
      (delete(calLinks)..where((r) => r.taskId.equals(l.taskId) & r.localDay.equals(l.localDay))).go();

  Future<CalLink?> lastLinkBefore(String taskId, String day) =>
      (select(calLinks)
            ..where((l) => l.taskId.equals(taskId) & l.localDay.isSmallerThanValue(day))
            ..orderBy([(l) => OrderingTerm.desc(l.localDay)])
            ..limit(1))
          .getSingleOrNull();

  // derselbe Termin wandert auf einen anderen Tag, gone und moved kommen mit
  Future<void> moveLink(CalLink l, String day) =>
      (update(calLinks)..where((r) => r.taskId.equals(l.taskId) & r.localDay.equals(l.localDay))).write(
        CalLinksCompanion(localDay: Value(day)),
      );

  Future<void> setWakeOn(bool on) => savePrefs(SettingsCompanion(wakeOn: Value(on)));

  Future<List<AlarmRow>> liveAlarms() =>
      (select(alarms)
            ..where((a) => a.deletedAt.isNull())
            ..orderBy([(a) => OrderingTerm.asc(a.id)]))
          .get();

  // nur der erste Wecker schaltet den Wecker in Kriegich ein, danach bleibt der Schalter, wie er steht
  Future<String> saveAlarm(AlarmsCompanion alarm) {
    final now = DateTime.now();
    final id = alarm.id.present ? alarm.id.value : newId();
    return transaction(() async {
      if ((await liveAlarms()).isEmpty) await setWakeOn(true);
      if (alarm.id.present) {
        await (update(alarms)..where((a) => a.id.equals(id))).write(alarm.copyWith(updatedAt: Value(now)));
      } else {
        await into(alarms).insert(alarm.copyWith(id: Value(id), updatedAt: Value(now)));
      }
      return id;
    });
  }

  Future<void> deleteAlarm(String id) {
    final now = DateTime.now();
    return (update(
      alarms,
    )..where((a) => a.id.equals(id))).write(AlarmsCompanion(deletedAt: Value(now), updatedAt: Value(now)));
  }

  // Rückgängig nach dem Löschen, ohne den Schalter anzufassen wie saveAlarm
  Future<void> restoreAlarm(String id) => (update(alarms)..where((a) => a.id.equals(id))).write(
    AlarmsCompanion(deletedAt: const Value(null), updatedAt: Value(DateTime.now())),
  );

  Future<List<WakeRef>> _refsOf(String targetId) =>
      (select(wakeRefs)
            ..where((r) => r.targetId.equals(targetId))
            ..orderBy([(r) => OrderingTerm.asc(r.createdAt), (r) => OrderingTerm.asc(r.id)]))
          .get();

  // nicht gelöschte Gegenstände, jeder mit seinen Referenzen
  Future<List<(WakeTarget, List<WakeRef>)>> liveTargets() => transaction(() async {
    final live =
        await (select(wakeTargets)
              ..where((t) => t.deletedAt.isNull())
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    return [for (final t in live) (t, await _refsOf(t.id))];
  });

  Future<String> saveTarget({
    String? id,
    required String name,
    required List<RefDraft> refs,
    required double threshold,
  }) async {
    if (refs.length < 3 || refs.length > 5) throw const WakeRuleError('Ein Gegenstand braucht 3 bis 5 Fotos.');
    final now = DateTime.now();
    final targetId = id ?? newId();
    final gone = await transaction(() async {
      await into(wakeTargets).insertOnConflictUpdate(
        WakeTargetsCompanion.insert(id: targetId, name: name, threshold: threshold, updatedAt: now),
      );
      final kept = {for (final r in refs) r.id};
      final dropped = [
        for (final r in await _refsOf(targetId))
          if (!kept.contains(r.id)) r,
      ];
      await (delete(wakeRefs)..where((r) => r.targetId.equals(targetId) & r.id.isNotIn(kept))).go();
      for (final r in refs) {
        await into(wakeRefs).insert(
          _refRow(targetId, r, now),
          onConflict: DoUpdate(
            (_) => WakeRefsCompanion(
              embedding: Value(_blob(r.embedding)),
              model: Value(r.model),
              thumbPath: Value(r.thumbPath),
            ),
          ),
        );
      }
      return [for (final r in dropped) r.thumbPath];
    });
    await dropPhotos(gone);
    return targetId;
  }

  Future<void> replaceRef(String refId, RefDraft draft, double threshold) async {
    final now = DateTime.now();
    final old = await transaction(() async {
      final old = await (select(wakeRefs)..where((r) => r.id.equals(refId))).getSingle();
      await (delete(wakeRefs)..where((r) => r.id.equals(refId))).go();
      await into(wakeRefs).insert(_refRow(old.targetId, draft, now));
      await _setThreshold(old.targetId, threshold, now);
      return old;
    });
    await dropPhotos([old.thumbPath]);
  }

  Future<void> deleteRef(String refId, double threshold) async {
    final old = await transaction(() async {
      final old = await (select(wakeRefs)..where((r) => r.id.equals(refId))).getSingle();
      if ((await _refsOf(old.targetId)).length <= 3) throw const WakeRuleError('Mindestens 3 Fotos müssen bleiben.');
      await (delete(wakeRefs)..where((r) => r.id.equals(refId))).go();
      await _setThreshold(old.targetId, threshold, DateTime.now());
      return old;
    });
    await dropPhotos([old.thumbPath]);
  }

  // auch ein ausgeschalteter Wecker hält seinen Gegenstand fest; model wie in Vision, ältere vergleicht niemand
  Future<void> deleteTarget(String id, {required String model}) async {
    final gone = await transaction(() async {
      final live = await liveAlarms();
      final users = [
        for (final a in live)
          if (!a.shuffle && a.targetId == id) clock(a.timeMin),
      ];
      if (users.isNotEmpty) {
        throw WakeRuleError(
          users.length == 1
              ? 'Den nutzt noch dein Wecker um ${users.single}.'
              : 'Den nutzen noch deine Wecker um ${users.join(', ')}.',
        );
      }
      final shuffled = [
        for (final a in live)
          if (a.shuffle) clock(a.timeMin),
      ];
      final all = await liveTargets();
      final others = all.where((t) => t.$1.id != id);
      final usable = {
        for (final (t, refs) in all)
          if (refs.isNotEmpty && refs.every((r) => r.model == model)) t.id,
      };
      if (shuffled.isNotEmpty && (others.isEmpty || usable.length == 1 && usable.contains(id))) {
        final why = others.isEmpty
            ? 'Das ist dein einziger Gegenstand.'
            : 'Deine anderen Gegenstände gehen gerade nicht. Fotografier einen davon neu.';
        final need = shuffled.length == 1
            ? 'Dein Wecker um ${shuffled.single} braucht ihn.'
            : 'Deine Wecker um ${shuffled.join(', ')} brauchen ihn.';
        throw WakeRuleError('$why $need');
      }
      final refs = await _refsOf(id);
      await (delete(wakeRefs)..where((r) => r.targetId.equals(id))).go();
      final now = DateTime.now();
      await (update(
        wakeTargets,
      )..where((t) => t.id.equals(id))).write(WakeTargetsCompanion(deletedAt: Value(now), updatedAt: Value(now)));
      return [for (final r in refs) r.thumbPath];
    });
    await dropPhotos(gone);
  }

  Future<void> _setThreshold(String targetId, double threshold, DateTime now) =>
      (update(wakeTargets)..where((t) => t.id.equals(targetId))).write(
        WakeTargetsCompanion(threshold: Value(threshold), updatedAt: Value(now)),
      );

  WakeRefsCompanion _refRow(String targetId, RefDraft r, DateTime now) => WakeRefsCompanion.insert(
    id: r.id,
    targetId: targetId,
    embedding: _blob(r.embedding),
    model: r.model,
    thumbPath: r.thumbPath,
    createdAt: now,
  );

  // ist der Schalter aus, gibt es nichts zu stellen
  Future<({List<AlarmRow> alarms, List<(WakeTarget, List<WakeRef>)> targets})> activeWake() => transaction(() async {
    if (!(await prefs()).wakeOn) return (alarms: <AlarmRow>[], targets: <(WakeTarget, List<WakeRef>)>[]);
    final on = [
      for (final a in await liveAlarms())
        if (a.on) a,
    ];
    final shuffled = on.any((a) => a.shuffle);
    final used = {for (final a in on) a.targetId};
    return (
      alarms: on,
      targets: [
        for (final t in await liveTargets())
          if (shuffled || used.contains(t.$1.id)) t,
      ],
    );
  });

  Future<void> addWakeLog(List<WakeLogCompanion> entries) =>
      batch((b) => b.insertAllOnConflictUpdate(wakeLog, entries));

  // wann an diesem App-Tag der erste Wecker beendet wurde; verschlafene zählen nicht
  Future<DateTime?> alarmOff(String day) async {
    final start = (await prefs()).dayStartMin;
    final rows =
        await (select(wakeLog)
              ..orderBy([(w) => OrderingTerm.desc(w.endedAt)])
              ..limit(40))
            .get();
    final ends = [
      for (final w in rows)
        if (w.how != RingEnd.missed && w.how != RingEnd.killed && appDayOf(w.endedAt, start) == day) w.endedAt,
    ];
    return ends.isEmpty ? null : ends.reduce((a, b) => a.isBefore(b) ? a : b);
  }

  Future<(Mood?, SleepRow?)> dayLog(String day) async => (
    await (select(moods)..where((m) => m.day.equals(day) & m.deletedAt.isNull())).getSingleOrNull(),
    await (select(sleep)..where((s) => s.day.equals(day) & s.deletedAt.isNull())).getSingleOrNull(),
  );

  // das Schlaftagebuch kommt morgens und darf die Frage am Abend nicht erledigen
  Future<bool> checkDone(String day) async {
    final (mood, slept) = await dayLog(day);
    if (mood?.mood != null || mood?.drive != null || mood?.word != null) return true;
    if (slept == null) return false;
    if (await _guessed(day, slept)) return true;
    final p = await prefs();
    if (p.moodOn) return false;
    // die Uhr antwortet nicht für Mika, höchstens fragt der Abend-Check sonst nichts
    return slept.source == SleepSource.diary ||
        !(p.consumptionOn || p.symptomsOn || p.bodyOn || p.dbtOn || p.ratingsOn) ||
        await _restEntered(day, p);
  }

  // eine Schätzung, die der Uhr gewichen ist, trägt deren watchMin
  Future<bool> _guessed(String day, SleepRow? slept) async =>
      slept != null && (slept.source == SleepSource.manual || (await _replacedGuesses(day)).isNotEmpty);

  Future<List<SleepRow>> _replacedGuesses(String day) => (select(
    sleep,
  )..where((s) => s.day.equals(day) & s.source.equalsValue(SleepSource.manual) & s.watchMin.isNotNull())).get();

  // für „Heute ändern“ im Verlauf und die Kachel; ohne Stimmung und Schlaf zählen die übrigen Felder
  Future<bool> dayEntered(String day) async {
    if (await checkDone(day)) return true;
    final p = await prefs();
    return !p.moodOn && !p.sleepOn && await _restEntered(day, p);
  }

  Future<bool> _restEntered(String day, Setting p) async {
    final homework = {
      for (final t in await allTasks())
        if (t.homework) t.id,
    };
    final done = {
      for (final c in await liveCompletions())
        if (c.localDay == day && homework.contains(c.taskId)) c.taskId,
    };
    return p.consumptionOn && (await consumptionBetween(day, day)).isNotEmpty ||
        p.symptomsOn && (await symptomsBetween(day, day)).isNotEmpty ||
        p.bodyOn && (await appetiteBetween(day, day)).isNotEmpty ||
        p.dbtOn && (await diaryCardsBetween(day, day)).isNotEmpty ||
        p.ratingsOn &&
            ((await taskRatingsBetween(
                  day,
                  day,
                )).any((r) => done.contains(r.taskId) && (r.mastery != null || r.pleasure != null)) ||
                (await activityLogBetween(day, day)).any((a) => a.mastery != null || a.pleasure != null));
  }

  Future<DayLogBefore> dayLogBefore(
    String day, {
    Iterable<String> activities = const [],
    Iterable<Rated> rated = const [],
  }) async {
    final (mood, slept) = await dayLog(day);
    final entries = await (select(activityLog)..where((a) => a.id.isIn(activities))).get();
    final eaten = await appetiteBetween(day, day);
    // nach nur einer Stunde auf dem Sofa fragt der Abend-Check trotzdem nach der Nacht
    final night = slept != null && eveningNight(slept, (await prefs()).timeZone) ? null : slept;
    return (
      mood: mood,
      slept: slept,
      guessed: await _guessed(day, slept),
      draft: DayLogDraft(
        mood: mood?.mood,
        drive: mood?.drive,
        word: mood?.word,
        elevated: mood?.elevated,
        sleepMin: night?.minutes,
        sleepFrom: night?.source,
        appetite: eaten.firstOrNull?.level,
        consumption: {for (final c in await consumptionBetween(day, day)) c.kind: c.amount},
        symptoms: {for (final c in await symptomsBetween(day, day)) c.kind: c.strength},
        after: {for (final a in entries) a.id: a.after},
        ratings: {for (final r in rated) r: await rating(r)},
        diary: switch (await diaryCardsBetween(day, day)) {
          [final card] => diaryOf(card),
          _ => noDiary,
        },
      ),
    );
  }

  // gibt den Stand davor zurück, für Rückgängig
  Future<DayLogBefore> saveDayLog(String day, DayLogDraft draft) => transaction(() async {
    final before = await dayLogBefore(day, activities: draft.after.keys, rated: draft.ratings.keys);
    final (:mood, :slept, guessed: _, draft: had) = before;
    final now = DateTime.now();
    final feeling = MoodsCompanion(
      mood: Value(draft.mood),
      drive: Value(draft.drive),
      word: Value(draft.word),
      elevated: Value(draft.elevated),
      updatedAt: Value(now),
    );
    if (draft.mood == null && draft.drive == null && draft.word == null && draft.elevated == null) {
      if (mood != null) {
        await (update(
          moods,
        )..where((m) => m.id.equals(mood.id))).write(MoodsCompanion(deletedAt: Value(now), updatedAt: Value(now)));
      }
    } else if (mood == null) {
      await into(moods).insert(feeling.copyWith(id: Value(newId()), day: Value(day)));
    } else {
      await (update(moods)..where((m) => m.id.equals(mood.id))).write(feeling);
    }

    // eine Nacht mit Uhrzeiten ändert nur das Tagebuch, auch wenn sie erst kam, als der Abend-Check schon offen war
    if (!had.sleepTimed && !draft.sleepTimed) {
      if (draft.sleepMin case final minutes?) {
        if (slept == null) {
          await into(sleep).insert(SleepCompanion.insert(id: newId(), day: day, minutes: minutes, updatedAt: now));
        } else if (slept.source == SleepSource.watch) {
          await _guessOverEvening(slept, minutes);
        } else {
          await (update(
            sleep,
          )..where((s) => s.id.equals(slept.id))).write(SleepCompanion(minutes: Value(minutes), updatedAt: Value(now)));
        }
      } else if (slept != null && slept.source != SleepSource.watch) {
        await (update(
          sleep,
        )..where((s) => s.id.equals(slept.id))).write(SleepCompanion(deletedAt: Value(now), updatedAt: Value(now)));
      }
    } else if ((slept, draft) case (
      SleepRow(source: SleepSource.watch, :final watchMin),
      DayLogDraft(sleepTimed: false, sleepMin: final minutes?),
    )) {
      // unberührt liegt die Schätzung schon als gelöscht da
      if (!(await _replacedGuesses(day)).any((s) => s.minutes == minutes)) {
        await into(sleep).insert(
          SleepCompanion.insert(
            id: newId(),
            day: day,
            minutes: minutes,
            watchMin: Value(watchMin),
            updatedAt: now,
            deletedAt: Value(now),
          ),
        );
      }
    }
    await _saveDayFields(day, had, draft);
    return before;
  });

  // Mikas Zahl ist die Nacht, der Schlaf davor wird ein Nickerchen
  Future<void> _guessOverEvening(SleepRow evening, int minutes) async {
    await (update(sleep)..where((s) => s.id.equals(evening.id))).write(
      SleepCompanion(
        minutes: Value(minutes),
        source: const Value(SleepSource.manual),
        bedAt: const Value(null),
        upAt: const Value(null),
        awakeMin: const Value(null),
        watchMin: const Value(null),
        updatedAt: Value(DateTime.now()),
      ),
    );
    await keepAsNap(evening);
  }

  Future<void> _saveDayFields(String day, DayLogDraft had, DayLogDraft draft) async {
    if (draft.appetite != had.appetite) await _setAppetite(day, draft.appetite);
    for (final kind in Substance.values) {
      final amount = draft.consumption[kind];
      if (amount != had.consumption[kind]) await _setConsumption(day, kind, amount);
    }
    for (final kind in Complaint.values) {
      final strength = draft.symptoms[kind];
      if (strength != had.symptoms[kind]) await _setSymptom(day, kind, strength);
    }
    for (final MapEntry(key: id, value: after) in draft.after.entries) {
      if (after != had.after[id]) await setAfter(id, after);
    }
    for (final MapEntry(key: of, value: rating) in draft.ratings.entries) {
      if (rating != had.ratings[of]) await rate(of, rating);
    }
    if (!sameDiary(draft.diary, had.diary)) await _setDiary(day, draft.diary);
  }

  // eine leere Karte ist keine
  Future<void> _setDiary(String day, Diary diary) {
    final now = Value(DateTime.now());
    if (sameDiary(diary, noDiary)) {
      return (update(
        diaryCards,
      )..where((c) => c.day.equals(day))).write(DiaryCardsCompanion(deletedAt: now, updatedAt: now));
    }
    final card = DiaryCardsCompanion(
      values: Value(jsonEncode(diary.values)),
      acted: Value(jsonEncode([...diary.acted])),
      skills: Value(jsonEncode([...diary.skills])),
      updatedAt: now,
      deletedAt: const Value(null),
    );
    return into(diaryCards).insert(
      card.copyWith(id: Value(newId()), day: Value(day)),
      onConflict: DoUpdate((_) => card, target: [diaryCards.day]),
    );
  }

  // hier und in den drei folgenden heißt null: Eintrag löschen
  Future<void> _setAppetite(String day, int? level) {
    final now = Value(DateTime.now());
    if (level == null) {
      return (update(
        appetite,
      )..where((a) => a.day.equals(day))).write(AppetiteCompanion(deletedAt: now, updatedAt: now));
    }
    final eaten = AppetiteCompanion(level: Value(level), updatedAt: now, deletedAt: const Value(null));
    return into(appetite).insert(
      eaten.copyWith(id: Value(newId()), day: Value(day)),
      onConflict: DoUpdate((_) => eaten, target: [appetite.day]),
    );
  }

  Future<void> _setConsumption(String day, Substance kind, int? amount) {
    final now = Value(DateTime.now());
    if (amount == null) {
      return (update(consumption)..where((c) => c.day.equals(day) & c.kind.equalsValue(kind))).write(
        ConsumptionCompanion(deletedAt: now, updatedAt: now),
      );
    }
    final used = ConsumptionCompanion(amount: Value(amount), updatedAt: now, deletedAt: const Value(null));
    return into(consumption).insert(
      used.copyWith(id: Value(newId()), day: Value(day), kind: Value(kind)),
      onConflict: DoUpdate((_) => used, target: [consumption.day, consumption.kind]),
    );
  }

  Future<void> _setSymptom(String day, Complaint kind, int? strength) {
    final now = Value(DateTime.now());
    if (strength == null) {
      return (update(symptoms)..where((c) => c.day.equals(day) & c.kind.equalsValue(kind))).write(
        SymptomsCompanion(deletedAt: now, updatedAt: now),
      );
    }
    final felt = SymptomsCompanion(strength: Value(strength), updatedAt: now, deletedAt: const Value(null));
    return into(symptoms).insert(
      felt.copyWith(id: Value(newId()), day: Value(day), kind: Value(kind)),
      onConflict: DoUpdate((_) => felt, target: [symptoms.day, symptoms.kind]),
    );
  }

  // gibt das Gewicht davor zurück, für Rückgängig
  Future<int?> saveWeight(String day, int? grams) => transaction(() async {
    final before = (await weightsBetween(day, day)).firstOrNull?.weightG;
    final now = Value(DateTime.now());
    if (grams == null) {
      await (update(weights)..where((w) => w.day.equals(day))).write(WeightsCompanion(deletedAt: now, updatedAt: now));
      return before;
    }
    final weighed = WeightsCompanion(weightG: Value(grams), updatedAt: now, deletedAt: const Value(null));
    await into(weights).insert(
      weighed.copyWith(id: Value(newId()), day: Value(day)),
      onConflict: DoUpdate((_) => weighed, target: [weights.day]),
    );
    return before;
  });

  Future<void> restoreDayLog(String day, DayLogBefore before) => transaction(() async {
    final (:mood, :slept, :guessed, :draft) = before;
    final now = DateTime.now();
    // erst alles Heutige löschen, sonst stößt die alte Zeile beim Zurückholen an moods_live
    await (update(moods)..where((m) => m.day.equals(day) & m.deletedAt.isNull())).write(
      MoodsCompanion(deletedAt: Value(now), updatedAt: Value(now)),
    );
    // toCompanion(false), sonst fiele deletedAt = null beim Upsert weg und die Zeile bliebe gelöscht
    if (mood != null) {
      await into(moods).insertOnConflictUpdate(mood.toCompanion(false).copyWith(updatedAt: Value(now)));
    }
    // kam inzwischen die Nacht von der Uhr, bleibt sie, sonst gälte sie als von Mika gelöscht
    if (!draft.sleepTimed && (await dayLog(day)).$2?.source != SleepSource.watch) await restoreSleep(day, slept);
    if (!guessed) {
      await (update(sleep)..where((s) => s.day.equals(day) & s.source.equalsValue(SleepSource.manual))).write(
        const SleepCompanion(watchMin: Value(null)),
      );
    }
    final current = await dayLogBefore(day, activities: draft.after.keys, rated: draft.ratings.keys);
    await _saveDayFields(day, current.draft, draft);
  });

  // ersetzt den Schlaf dieser Nacht
  Future<void> saveSleepDiary(
    String day,
    SleepTimes times, {
    int? latencyMin,
    int? wakings,
    int? awakeMin,
    int? rested,
    // beide Uhrzeiten eben selbst gewählt; einmal gesetzt bleibt es
    bool own = false,
  }) => transaction(() async {
    final (_, slept) = await dayLog(day);
    final night = SleepCompanion(
      minutes: Value(times.minutes),
      source: const Value(SleepSource.diary),
      bedAt: Value(DateTime.fromMillisecondsSinceEpoch(times.bedAtMs.toInt())),
      upAt: Value(DateTime.fromMillisecondsSinceEpoch(times.upAtMs.toInt())),
      latencyMin: Value(latencyMin),
      wakings: Value(wakings),
      awakeMin: Value(awakeMin),
      rested: Value(rested),
      timesOwn: own ? const Value(true) : const Value.absent(),
      updatedAt: Value(DateTime.now()),
    );
    if (slept == null) {
      await into(sleep).insert(night.copyWith(id: Value(newId()), day: Value(day)));
    } else {
      await (update(sleep)..where((s) => s.id.equals(slept.id))).write(night);
    }
  });

  // auch eine, die Mika seitdem geändert oder gelöscht hat
  Future<SleepRow?> lastWatchNight() =>
      (select(sleep)
            ..where((s) => s.watchMin.isNotNull())
            ..orderBy([(s) => OrderingTerm.desc(s.day), (s) => OrderingTerm.asc(s.deletedAt, nulls: NullsOrder.first)])
            ..limit(1))
          .getSingleOrNull();

  SleepCompanion _ofWatch(WatchNight n, DateTime now) => SleepCompanion(
    minutes: Value(n.minutes),
    source: const Value(SleepSource.watch),
    bedAt: Value(DateTime.fromMillisecondsSinceEpoch(n.bedAtMs.toInt())),
    awakeMin: Value(n.awakeMin),
    upAt: Value(DateTime.fromMillisecondsSinceEpoch(n.upAtMs.toInt())),
    watchMin: Value(n.minutes),
    updatedAt: Value(now),
  );

  // zurück kommen die, neben denen schon Mikas eigene Nacht zu einer anderen Zeit steht
  Future<List<WatchNight>> saveWatchNights(List<WatchNight> nights) => transaction(() async {
    final now = Value(DateTime.now());
    final zone = (await prefs()).timeZone;
    final beside = <WatchNight>[];
    for (final n in nights) {
      final bedAt = DateTime.fromMillisecondsSinceEpoch(n.bedAtMs.toInt());
      final upAt = DateTime.fromMillisecondsSinceEpoch(n.upAtMs.toInt());
      final near = await (select(sleep)..where((s) => s.day.isIn([daysBefore(n.day, 1), n.day, nextDay(n.day)]))).get();
      // nach einer Reise fiele dieselbe Nacht auf einen anderen Tag, auch wenn Mika ihre Zeiten geändert hat
      if (near.any(
        (s) =>
            s.day != n.day &&
            s.watchMin != null &&
            (s.bedAt?.isBefore(upAt) ?? false) &&
            (s.upAt?.isAfter(bedAt) ?? false),
      )) {
        continue;
      }
      final rows = near.where((s) => s.day == n.day).toList();
      bool same(SleepRow s) => s.bedAt!.isBefore(upAt) && s.upAt!.isAfter(bedAt);
      // seit der Übernahme geändert oder gelöscht: ab da gehört die Nacht Mika
      if (rows.any(
        (s) =>
            s.watchMin != null &&
            (s.source == SleepSource.diary || s.source == SleepSource.watch && s.deletedAt != null) &&
            same(s),
      )) {
        continue;
      }
      final slept = rows.where((s) => s.deletedAt == null).firstOrNull;
      // auf Reisen rücken alle Nächte einen Tag weiter, hier steht schon die davor; daheim passt es wieder
      if (slept?.source == SleepSource.watch &&
          nights.any(
            (other) =>
                other.day != n.day &&
                other.bedAtMs.toInt() < slept!.upAt!.millisecondsSinceEpoch &&
                other.upAtMs.toInt() > slept.bedAt!.millisecondsSinceEpoch,
          )) {
        continue;
      }
      final evening = eveningOnly(bedAtMs: n.bedAtMs, upAtMs: n.upAtMs, timeZone: zone);
      final stays = switch (slept?.source) {
        // was Mika als Nickerchen weggenommen hat, soll nicht als Nacht wiederkommen
        null => evening && await napDropped(bedAt, upAt),
        SleepSource.manual => evening,
        SleepSource.diary => !same(slept!),
        SleepSource.watch => !same(slept!) && (evening || n.minutes <= slept.minutes && !eveningNight(slept, zone)),
      };
      if (stays) {
        beside.add(n);
        continue;
      }
      final night = _ofWatch(n, now.value);
      switch (slept?.source) {
        case SleepSource.diary:
          await (update(sleep)..where((s) => s.id.equals(slept!.id))).write(SleepCompanion(watchMin: Value(n.minutes)));
        case SleepSource.watch:
          final kept =
              slept!.minutes == n.minutes &&
              slept.awakeMin == n.awakeMin &&
              slept.bedAt!.isAtSameMomentAs(bedAt) &&
              slept.upAt!.isAtSameMomentAs(upAt);
          if (!kept) await (update(sleep)..where((s) => s.id.equals(slept.id))).write(night);
          if (!same(slept)) await keepAsNap(slept);
        case SleepSource.manual || null:
          if (slept != null) {
            await (update(sleep)..where((s) => s.id.equals(slept.id))).write(
              SleepCompanion(watchMin: Value(n.minutes), deletedAt: now, updatedAt: now),
            );
          }
          await into(sleep).insert(night.copyWith(id: Value(newId()), day: Value(n.day)));
      }
    }
    return beside;
  });

  // nur Tage, zu denen gar nichts dasteht, auch nichts Gelöschtes, oder nur der frühe Abend
  Future<List<WatchNight>> missingNights(List<WatchNight> nights) async {
    final known = await select(sleep).get();
    final zone = (await prefs()).timeZone;
    final days = {for (final s in known) s.day};
    final evenings = {
      for (final s in known)
        if (s.deletedAt == null && eveningNight(s, zone)) s.day,
    };
    bool open(WatchNight n) =>
        !days.contains(n.day) ||
        evenings.contains(n.day) && !eveningOnly(bedAtMs: n.bedAtMs, upAtMs: n.upAtMs, timeZone: zone);
    // nach einer Reise steht dieselbe Nacht am Nachbartag
    bool elsewhere(WatchNight n) => known.any(
      (s) =>
          s.bedAt != null &&
          s.upAt != null &&
          s.bedAt!.millisecondsSinceEpoch < n.upAtMs.toInt() &&
          s.upAt!.millisecondsSinceEpoch > n.bedAtMs.toInt(),
    );
    return [
      for (final n in nights)
        if (open(n) && !elsewhere(n)) n,
    ];
  }

  // alte Nächte aus der Datei von Samsung Health; gibt zurück, welche dazugekommen sind
  Future<List<WatchNight>> saveOldNights(List<WatchNight> nights) => transaction(() async {
    // seit dem Einlesen kann die Uhr etwas gebracht haben
    final missing = await missingNights(nights);
    final now = DateTime.now();
    final there = {for (final s in await (select(sleep)..where((s) => s.deletedAt.isNull())).get()) s.day: s};
    await batch(
      (b) => b.insertAll(sleep, [
        for (final n in missing)
          if (!there.containsKey(n.day)) _ofWatch(n, now).copyWith(id: Value(newId()), day: Value(n.day)),
      ]),
    );
    for (final n in missing) {
      if (there[n.day] case final s?) {
        await (update(sleep)..where((r) => r.id.equals(s.id))).write(_ofWatch(n, now));
        await keepAsNap(s);
      }
    }
    return missing;
  });

  // null löscht die Nacht
  Future<void> restoreSleep(String day, SleepRow? before) => transaction(() async {
    final now = DateTime.now();
    await (update(sleep)..where((s) => s.day.equals(day) & s.deletedAt.isNull())).write(
      SleepCompanion(deletedAt: Value(now), updatedAt: Value(now)),
    );
    if (before != null) {
      await into(sleep).insertOnConflictUpdate(before.toCompanion(false).copyWith(updatedAt: Value(now)));
    }
  });

  // bringt before die Uhr nicht mit, hat Mika ihre Nacht nur überschrieben und nicht gelöscht
  Future<void> undoSleep(String day, SleepRow? before) => transaction(() async {
    if (before?.watchMin == null) {
      await (update(
        sleep,
      )..where((s) => s.day.equals(day) & s.deletedAt.isNull())).write(const SleepCompanion(watchMin: Value(null)));
    }
    await restoreSleep(day, before);
  });

  Future<Rating> rating(Rated of) async {
    if (of.logId case final id?) {
      final a = await (select(activityLog)..where((a) => a.id.equals(id))).getSingle();
      return (mastery: a.mastery, pleasure: a.pleasure);
    }
    final t = await (select(
      taskRatings,
    )..where((r) => r.taskId.equals(of.taskId!) & r.day.equals(of.day!) & r.deletedAt.isNull())).getSingleOrNull();
    return (mastery: t?.mastery, pleasure: t?.pleasure);
  }

  Future<void> rate(Rated of, Rating rating) {
    final now = Value(DateTime.now());
    final (:mastery, :pleasure) = rating;
    if (of.logId case final id?) {
      return (update(activityLog)..where((a) => a.id.equals(id))).write(
        ActivityLogCompanion(mastery: Value(mastery), pleasure: Value(pleasure), updatedAt: now),
      );
    }
    final rated = TaskRatingsCompanion(
      mastery: Value(mastery),
      pleasure: Value(pleasure),
      updatedAt: now,
      deletedAt: Value(rating == noRating ? now.value : null),
    );
    return into(taskRatings).insert(
      rated.copyWith(id: Value(newId()), taskId: Value(of.taskId!), day: Value(of.day!)),
      onConflict: DoUpdate((_) => rated, target: [taskRatings.taskId, taskRatings.day]),
    );
  }

  Future<List<TaskRating>> taskRatingsBetween(String from, String to) =>
      (select(taskRatings)
            ..where((r) => r.deletedAt.isNull() & r.day.isBetweenValues(from, to))
            ..orderBy([(r) => OrderingTerm.asc(r.day), (r) => OrderingTerm.asc(r.id)]))
          .get();

  // ein leerer Text löscht die Notiz
  Future<void> saveTaskNote(String taskId, String day, String note) {
    final now = DateTime.now();
    final text = note.trim();
    if (text.isEmpty) {
      return (update(taskNotes)..where((n) => n.taskId.equals(taskId) & n.day.equals(day))).write(
        TaskNotesCompanion(deletedAt: Value(now), updatedAt: Value(now)),
      );
    }
    final noted = TaskNotesCompanion(note: Value(text), updatedAt: Value(now), deletedAt: const Value(null));
    return into(taskNotes).insert(
      noted.copyWith(id: Value(newId()), taskId: Value(taskId), day: Value(day)),
      onConflict: DoUpdate((_) => noted, target: [taskNotes.taskId, taskNotes.day]),
    );
  }

  Future<List<TaskNote>> taskNotesBetween(String from, String to) =>
      (select(taskNotes)
            ..where((n) => n.deletedAt.isNull() & n.day.isBetweenValues(from, to))
            ..orderBy([(n) => OrderingTerm.asc(n.day), (n) => OrderingTerm.asc(n.id)]))
          .get();

  Future<List<ConsumptionData>> consumptionBetween(String from, String to) =>
      (select(consumption)
            ..where((c) => c.deletedAt.isNull() & c.day.isBetweenValues(from, to))
            ..orderBy([(c) => OrderingTerm.asc(c.day)]))
          .get();

  Future<List<Symptom>> symptomsBetween(String from, String to) =>
      (select(symptoms)
            ..where((c) => c.deletedAt.isNull() & c.day.isBetweenValues(from, to))
            ..orderBy([(c) => OrderingTerm.asc(c.day)]))
          .get();

  Future<List<AppetiteRow>> appetiteBetween(String from, String to) =>
      (select(appetite)
            ..where((a) => a.deletedAt.isNull() & a.day.isBetweenValues(from, to))
            ..orderBy([(a) => OrderingTerm.asc(a.day)]))
          .get();

  Future<List<Weight>> weightsBetween(String from, String to) =>
      (select(weights)
            ..where((w) => w.deletedAt.isNull() & w.day.isBetweenValues(from, to))
            ..orderBy([(w) => OrderingTerm.asc(w.day)]))
          .get();

  Future<List<Mood>> moodsBetween(String from, String to) =>
      (select(moods)
            ..where((m) => m.deletedAt.isNull() & m.day.isBetweenValues(from, to))
            ..orderBy([(m) => OrderingTerm.asc(m.day)]))
          .get();

  Future<List<SleepRow>> sleepBetween(String from, String to) =>
      (select(sleep)
            ..where((s) => s.deletedAt.isNull() & s.day.isBetweenValues(from, to))
            ..orderBy([(s) => OrderingTerm.asc(s.day)]))
          .get();

  Future<bool> sleptUntil(String day) async {
    final night = select(sleep)
      ..where((s) => s.deletedAt.isNull() & s.day.isSmallerOrEqualValue(day))
      ..limit(1);
    final nap = select(naps)
      ..where((n) => n.deletedAt.isNull() & n.day.isSmallerOrEqualValue(day))
      ..limit(1);
    return await night.getSingleOrNull() != null || await nap.getSingleOrNull() != null;
  }

  Future<String> saveAppointment({
    String? id,
    required String title,
    required DateTime at,
    required ApptKind kind,
  }) async {
    final now = DateTime.now();
    final key = id ?? newId();
    await into(appointments).insertOnConflictUpdate(
      AppointmentsCompanion.insert(id: key, title: title, kind: Value(kind), at: at, updatedAt: now),
    );
    return key;
  }

  Future<void> deleteAppointment(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(appointments)..where((a) => a.id.equals(id))).write(
      AppointmentsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<Appointment> appointment(String id) => (select(appointments)..where((a) => a.id.equals(id))).getSingle();

  Future<List<Appointment>> liveAppointments() =>
      (select(appointments)
            ..where((a) => a.deletedAt.isNull())
            ..orderBy([(a) => OrderingTerm.asc(a.at)]))
          .get();

  // der aktuelle Termin: heute ab der Tagesgrenze oder später, frühester zuerst
  Future<Appointment?> currentAppointment(String today, int dayStartMin) =>
      (select(appointments)
            ..where((a) => a.deletedAt.isNull() & a.at.isBiggerOrEqualValue(dayStart(today, dayStartMin)))
            ..orderBy([(a) => OrderingTerm.asc(a.at)])
            ..limit(1))
          .getSingleOrNull();

  // der letzte vor `until`, mit id zusätzlich vor diesem Termin
  Future<Appointment?> previousAppointment(String? id, {ApptKind? kind, required DateTime until}) async {
    final self = id == null ? null : (await appointment(id)).at;
    final end = self != null && self.isBefore(until) ? self : until;
    return (select(appointments)
          ..where(
            (a) =>
                a.deletedAt.isNull() &
                a.at.isSmallerThanValue(end) &
                (kind == null ? const Constant(true) : a.kind.equalsValue(kind)),
          )
          ..orderBy([(a) => OrderingTerm.desc(a.at)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<List<Appointment>> appointmentsOn(String day, int dayStartMin) =>
      (select(appointments)
            ..where(
              (a) =>
                  a.deletedAt.isNull() &
                  a.at.isBiggerOrEqualValue(dayStart(day, dayStartMin)) &
                  a.at.isSmallerThanValue(dayStart(nextDay(day), dayStartMin)),
            )
            ..orderBy([(a) => OrderingTerm.asc(a.at)]))
          .get();

  Future<void> saveSessionReview(
    String appointmentId, {
    int? understood,
    int? topics,
    int? approach,
    int? overall,
    String takeaway = '',
  }) {
    final review = SessionReviewsCompanion(
      understood: Value(understood),
      topics: Value(topics),
      approach: Value(approach),
      overall: Value(overall),
      takeaway: Value(takeaway.trim()),
      updatedAt: Value(DateTime.now()),
      deletedAt: const Value(null),
    );
    return into(sessionReviews).insert(
      review.copyWith(id: Value(newId()), appointmentId: Value(appointmentId)),
      onConflict: DoUpdate((_) => review, target: [sessionReviews.appointmentId]),
    );
  }

  Future<void> deleteSessionReview(String appointmentId, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(sessionReviews)..where((r) => r.appointmentId.equals(appointmentId))).write(
      SessionReviewsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<SessionReview?> sessionReview(String appointmentId) => (select(
    sessionReviews,
  )..where((r) => r.appointmentId.equals(appointmentId) & r.deletedAt.isNull())).getSingleOrNull();

  // alle Stunden bis jetzt, die neueste zuerst; ohne Rückblick ist er null
  Future<List<(Appointment, SessionReview?)>> pastSessions(DateTime now) async {
    final rows =
        await (select(appointments).join([
                leftOuterJoin(
                  sessionReviews,
                  sessionReviews.appointmentId.equalsExp(appointments.id) & sessionReviews.deletedAt.isNull(),
                ),
              ])
              ..where(
                appointments.deletedAt.isNull() &
                    appointments.kind.equalsValue(ApptKind.therapy) &
                    appointments.at.isSmallerOrEqualValue(now),
              )
              ..orderBy([OrderingTerm.desc(appointments.at)]))
            .get();
    return [for (final r in rows) (r.readTable(appointments), r.readTableOrNull(sessionReviews))];
  }

  Future<String> addNote(String body) {
    final now = DateTime.now();
    final id = newId();
    return into(appointmentNotes)
        .insert(AppointmentNotesCompanion.insert(id: id, body: body, createdAt: now, updatedAt: now))
        .then((_) => id);
  }

  Future<void> setNoteDone(String id, bool done) {
    final now = DateTime.now();
    return (update(appointmentNotes)..where((n) => n.id.equals(id))).write(
      AppointmentNotesCompanion(doneAt: Value(done ? now : null), updatedAt: Value(now)),
    );
  }

  Future<void> deleteNote(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(appointmentNotes)..where((n) => n.id.equals(id))).write(
      AppointmentNotesCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<List<AppointmentNote>> openNotes() =>
      (select(appointmentNotes)
            ..where((n) => n.deletedAt.isNull() & n.doneAt.isNull())
            ..orderBy([(n) => OrderingTerm.asc(n.createdAt)]))
          .get();

  // offene zuerst, dann die heute abgehakten; früher abgehakte fallen weg
  Future<List<AppointmentNote>> prepNotes(String today, int dayStartMin) async {
    final from = dayStart(today, dayStartMin);
    final done =
        await (select(appointmentNotes)
              ..where((n) => n.deletedAt.isNull() & n.doneAt.isBiggerOrEqualValue(from))
              ..orderBy([(n) => OrderingTerm.asc(n.doneAt)]))
            .get();
    return [...await openNotes(), ...done];
  }

  Future<String> addSideEffect({
    required String medId,
    required String day,
    required String what,
    required int strength,
  }) {
    final id = newId();
    return into(sideEffects)
        .insert(
          SideEffectsCompanion.insert(
            id: id,
            medId: medId,
            day: day,
            what: what,
            strength: strength,
            updatedAt: DateTime.now(),
          ),
        )
        .then((_) => id);
  }

  Future<void> deleteSideEffect(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(sideEffects)..where((e) => e.id.equals(id))).write(
      SideEffectsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // alle oder keine, damit nach einem Fehler nichts doppelt eingetragen wird
  Future<List<String>> addSideEffects({
    required String medId,
    required String day,
    required Map<String, int> strengths,
  }) => transaction(
    () async => [
      for (final MapEntry(key: what, value: strength) in strengths.entries)
        await addSideEffect(medId: medId, day: day, what: what, strength: strength),
    ],
  );

  Future<void> deleteSideEffects(List<String> ids) => transaction(() async {
    for (final id in ids) {
      await deleteSideEffect(id);
    }
  });

  Future<List<SideEffect>> sideEffectsOf(String medId) =>
      (select(sideEffects)
            ..where((e) => e.deletedAt.isNull() & e.medId.equals(medId))
            ..orderBy([(e) => OrderingTerm.desc(e.day)]))
          .get();

  Future<List<SideEffect>> sideEffectsBetween(String from, String to) =>
      (select(sideEffects)
            ..where((e) => e.deletedAt.isNull() & e.day.isBetweenValues(from, to))
            ..orderBy([(e) => OrderingTerm.asc(e.day)]))
          .get();

  // leere Stichwörter werden null, damit Rust sie nicht als Auslöser zählt
  Future<String> addAnxiety({
    required DateTime at,
    required int strength,
    int? minutes,
    String? trigger,
    String? helped,
    int? after,
  }) async {
    final prefs = await this.prefs();
    final id = newId();
    await into(anxietyLog).insert(
      AnxietyLogCompanion.insert(
        id: id,
        at: at,
        day: appDayOf(at, prefs.dayStartMin),
        strength: strength,
        minutes: Value(minutes),
        trigger: Value(_keyword(trigger)),
        helped: Value(_keyword(helped)),
        after: Value(after),
        updatedAt: DateTime.now(),
      ),
    );
    return id;
  }

  // Zeitpunkt und Tag bleiben, auch wenn der Tagesbeginn inzwischen ein anderer ist
  Future<void> changeAnxiety(
    String id, {
    required int strength,
    int? minutes,
    String? trigger,
    String? helped,
    int? after,
  }) => (update(anxietyLog)..where((a) => a.id.equals(id))).write(
    AnxietyLogCompanion(
      strength: Value(strength),
      minutes: Value(minutes),
      trigger: Value(_keyword(trigger)),
      helped: Value(_keyword(helped)),
      after: Value(after),
      updatedAt: Value(DateTime.now()),
    ),
  );

  Future<void> deleteAnxiety(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(anxietyLog)..where((a) => a.id.equals(id))).write(
      AnxietyLogCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<List<AnxietyRow>> anxietyBetween(String from, String to) =>
      (select(anxietyLog)
            ..where((a) => a.deletedAt.isNull() & a.day.isBetweenValues(from, to))
            ..orderBy([(a) => OrderingTerm.asc(a.at)]))
          .get();

  Future<String> addSituation({
    required DateTime at,
    required String situation,
    String? feeling,
    int? strength,
    String? thought,
    String? behavior,
  }) async {
    final prefs = await this.prefs();
    final id = newId();
    await into(situations).insert(
      SituationsCompanion.insert(
        id: id,
        at: at,
        day: appDayOf(at, prefs.dayStartMin),
        situation: situation.trim(),
        feeling: Value(_keyword(feeling)),
        strength: Value(strength),
        thought: Value(_keyword(thought)),
        behavior: Value(_keyword(behavior)),
        updatedAt: DateTime.now(),
      ),
    );
    return id;
  }

  Future<void> changeSituation(
    String id, {
    required String situation,
    String? feeling,
    int? strength,
    String? thought,
    String? behavior,
  }) => (update(situations)..where((s) => s.id.equals(id))).write(
    SituationsCompanion(
      situation: Value(situation.trim()),
      feeling: Value(_keyword(feeling)),
      strength: Value(strength),
      thought: Value(_keyword(thought)),
      behavior: Value(_keyword(behavior)),
      updatedAt: Value(DateTime.now()),
    ),
  );

  Future<void> deleteSituation(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(situations)..where((s) => s.id.equals(id))).write(
      SituationsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<List<Situation>> situationsBetween(String from, String to) =>
      (select(situations)
            ..where((s) => s.deletedAt.isNull() & s.day.isBetweenValues(from, to))
            ..orderBy([(s) => OrderingTerm.asc(s.at)]))
          .get();

  // beim ersten Einschalten die üblichen Felder; wer sie später alle entfernt, bekommt sie nicht wieder
  Future<void> setDbtOn(bool on) => transaction(() async {
    await savePrefs(SettingsCompanion(dbtOn: Value(on)));
    if (!on || (await (select(diaryFields)..limit(1)).get()).isNotEmpty) return;
    for (final (label, kind) in _diaryStart) {
      await addDiaryField(label, kind);
    }
  });

  Future<String> addTension(DateTime at, int value) async {
    final prefs = await this.prefs();
    final id = newId();
    await into(tensionLog).insert(
      TensionLogCompanion.insert(
        id: id,
        at: at,
        day: appDayOf(at, prefs.dayStartMin),
        value: value,
        updatedAt: DateTime.now(),
      ),
    );
    return id;
  }

  Future<void> deleteTension(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(tensionLog)..where((t) => t.id.equals(id))).write(
      TensionLogCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<List<TensionRow>> tensionBetween(String from, String to) =>
      (select(tensionLog)
            ..where((t) => t.deletedAt.isNull() & t.day.isBetweenValues(from, to))
            ..orderBy([(t) => OrderingTerm.asc(t.at)]))
          .get();

  Future<List<Skill>> liveSkills() =>
      (select(skills)
            ..where((s) => s.deletedAt.isNull())
            ..orderBy([(s) => OrderingTerm.asc(s.position), (s) => OrderingTerm.asc(s.id)]))
          .get();

  Future<void> addSkill(String name, {required bool high}) => transaction(() async {
    final last = (await select(skills).get()).fold(-1, (top, s) => max(top, s.position));
    await into(skills).insert(
      SkillsCompanion.insert(id: newId(), name: name.trim(), high: high, position: last + 1, updatedAt: DateTime.now()),
    );
  });

  Future<void> deleteSkill(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(skills)..where((s) => s.id.equals(id))).write(
      SkillsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // nur die Reihenfolge innerhalb einer Gruppe zählt, gleiche Plätze in zwei Gruppen stören nicht
  Future<void> orderSkills(List<String> ids) => transaction(() async {
    final now = Value(DateTime.now());
    for (final (i, id) in ids.indexed) {
      await (update(skills)..where((s) => s.id.equals(id))).write(SkillsCompanion(position: Value(i), updatedAt: now));
    }
  });

  Future<List<PlanItem>> livePlanItems(PlanStage stage) =>
      (select(planItems)
            ..where((p) => p.deletedAt.isNull() & p.stage.equalsValue(stage))
            ..orderBy([(p) => OrderingTerm.asc(p.position), (p) => OrderingTerm.asc(p.id)]))
          .get();

  // ein neuer Eintrag kommt ans Ende
  Future<String> savePlanItem({
    String? id,
    required PlanStage stage,
    required PlanKind kind,
    required String body,
    String? phone,
  }) => transaction(() async {
    final written = PlanItemsCompanion(
      stage: Value(stage),
      kind: Value(kind),
      body: Value(body.trim()),
      phone: Value(_keyword(phone)),
      updatedAt: Value(DateTime.now()),
    );
    if (id != null) {
      await (update(planItems)..where((p) => p.id.equals(id))).write(written);
      return id;
    }
    final last = (await select(planItems).get()).fold(-1, (top, p) => max(top, p.position));
    final fresh = newId();
    await into(planItems).insert(written.copyWith(id: Value(fresh), position: Value(last + 1)));
    return fresh;
  });

  // wie orderSkills nur innerhalb einer Liste
  Future<void> sortPlanItems(List<String> ids) => transaction(() async {
    final now = Value(DateTime.now());
    for (final (i, id) in ids.indexed) {
      await (update(
        planItems,
      )..where((p) => p.id.equals(id))).write(PlanItemsCompanion(position: Value(i), updatedAt: now));
    }
  });

  Future<void> deletePlanItem(String id) => _setPlanDeleted(id, DateTime.now());

  Future<void> restorePlanItem(String id) => _setPlanDeleted(id, null);

  Future<void> _setPlanDeleted(String id, DateTime? at) => (update(
    planItems,
  )..where((p) => p.id.equals(id))).write(PlanItemsCompanion(deletedAt: Value(at), updatedAt: Value(DateTime.now())));

  // Gefühle vor Drang, wie auf der Karte
  static final _fieldOrder = <OrderClauseGenerator<$DiaryFieldsTable>>[
    (f) => OrderingTerm.asc(f.kind),
    (f) => OrderingTerm.asc(f.position),
    (f) => OrderingTerm.asc(f.id),
  ];

  Future<List<DiaryField>> liveDiaryFields() =>
      (select(diaryFields)
            ..where((f) => f.deletedAt.isNull())
            ..orderBy(_fieldOrder))
          .get();

  // auch entfernte, damit alte Karten ihre Namen behalten
  Future<List<DiaryField>> allDiaryFields() => (select(diaryFields)..orderBy(_fieldOrder)).get();

  Future<void> addDiaryField(String label, DiaryKind kind) => transaction(() async {
    final last = (await select(diaryFields).get()).fold(-1, (top, f) => max(top, f.position));
    await into(diaryFields).insert(
      DiaryFieldsCompanion.insert(
        id: newId(),
        label: label.trim(),
        kind: kind,
        position: last + 1,
        updatedAt: DateTime.now(),
      ),
    );
  });

  Future<void> renameDiaryField(String id, String label) => (update(diaryFields)..where((f) => f.id.equals(id))).write(
    DiaryFieldsCompanion(label: Value(label.trim()), updatedAt: Value(DateTime.now())),
  );

  Future<void> deleteDiaryField(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(diaryFields)..where((f) => f.id.equals(id))).write(
      DiaryFieldsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<void> orderDiaryFields(List<String> ids) => transaction(() async {
    final now = Value(DateTime.now());
    for (final (i, id) in ids.indexed) {
      await (update(
        diaryFields,
      )..where((f) => f.id.equals(id))).write(DiaryFieldsCompanion(position: Value(i), updatedAt: now));
    }
  });

  Future<List<DiaryCard>> diaryCardsBetween(String from, String to) =>
      (select(diaryCards)
            ..where((c) => c.deletedAt.isNull() & c.day.isBetweenValues(from, to))
            ..orderBy([(c) => OrderingTerm.asc(c.day)]))
          .get();

  Future<String> addActivity(String name) async {
    final id = newId();
    await into(activities).insert(ActivitiesCompanion.insert(id: id, name: name.trim(), updatedAt: DateTime.now()));
    return id;
  }

  Future<void> deleteActivity(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(activities)..where((a) => a.id.equals(id))).write(
      ActivitiesCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<List<Activity>> liveActivities() =>
      (select(activities)
            ..where((a) => a.deletedAt.isNull())
            ..orderBy([(a) => OrderingTerm.asc(a.name.collate(Collate.noCase))]))
          .get();

  // auch gelöschte, damit alte Einträge im Verlauf ihren Namen behalten
  Future<Map<String, String>> activityNames() async => {for (final a in await select(activities).get()) a.id: a.name};

  Future<String> startActivity(String activityId, int before) async {
    final id = newId();
    final now = DateTime.now();
    await into(activityLog).insert(
      ActivityLogCompanion.insert(
        id: id,
        activityId: activityId,
        day: await today(),
        startedAt: now,
        before: Value(before),
        updatedAt: now,
      ),
    );
    return id;
  }

  Future<void> setAfter(String id, int? after) => (update(
    activityLog,
  )..where((a) => a.id.equals(id))).write(ActivityLogCompanion(after: Value(after), updatedAt: Value(DateTime.now())));

  Future<void> deleteActivityRow(String id) => (update(activityLog)..where((a) => a.id.equals(id))).write(
    ActivityLogCompanion(deletedAt: Value(DateTime.now()), updatedAt: Value(DateTime.now())),
  );

  // nur Aktivitäten, die noch nicht gelöscht sind; die Nachher-Frage gilt nur am selben App-Tag
  Future<List<(ActivityRow, String)>> openActivities(String day) async {
    final rows =
        await (select(activityLog).join([innerJoin(activities, activities.id.equalsExp(activityLog.activityId))])
              ..where(
                activityLog.deletedAt.isNull() &
                    activities.deletedAt.isNull() &
                    activityLog.day.equals(day) &
                    activityLog.after.isNull(),
              )
              ..orderBy([OrderingTerm.asc(activityLog.startedAt)]))
            .get();
    return [for (final r in rows) (r.readTable(activityLog), r.readTable(activities).name)];
  }

  Future<List<ActivityRow>> activityLogBetween(String from, String to) =>
      (select(activityLog)
            ..where((a) => a.deletedAt.isNull() & a.day.isBetweenValues(from, to))
            ..orderBy([(a) => OrderingTerm.asc(a.startedAt)]))
          .get();

  Future<List<Diagnose>> liveDiagnoses() =>
      (select(diagnoses)
            ..where((d) => d.deletedAt.isNull())
            ..orderBy([(d) => OrderingTerm.asc(d.id)]))
          .get();

  Future<void> saveDiagnose(DiagnosesCompanion d) {
    final now = Value(DateTime.now());
    return d.id.present
        ? (update(diagnoses)..where((row) => row.id.equals(d.id.value))).write(d.copyWith(updatedAt: now))
        : into(diagnoses).insert(d.copyWith(id: Value(newId()), updatedAt: now));
  }

  // mehrere auf einmal; zurück kommt „Rückgängig“
  Future<Future<void> Function()> addDiagnoses(List<DiagnosesCompanion> picked) => transaction(() async {
    final ids = <String>[];
    for (final d in picked) {
      ids.add(newId());
      await into(diagnoses).insert(d.copyWith(id: Value(ids.last), updatedAt: Value(DateTime.now())));
    }
    return () => transaction(() async {
      for (final id in ids) {
        await deleteDiagnose(id);
      }
    });
  });

  Future<void> deleteDiagnose(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(diagnoses)..where((d) => d.id.equals(id))).write(
      DiagnosesCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // jeder Tipp nach einem Treffer schreibt dieselbe Zeile neu
  Future<void> saveAnswers(QuestionnaireAnswersCompanion row) => transaction(() async {
    final now = Value(DateTime.now());
    await into(questionnaireAnswers)
        .insertOnConflictUpdate(row.copyWith(day: Value(await today()), at: now, updatedAt: now));
  });

  Future<List<QuestionnaireAnswer>> liveAnswers() =>
      (select(questionnaireAnswers)
            ..where((a) => a.deletedAt.isNull())
            ..orderBy([(a) => OrderingTerm.asc(a.at)]))
          .get();

  // App-Tag des letzten beendeten Ausfüllens je Bogen
  Future<Map<String, String>> lastFills() async {
    final last = questionnaireAnswers.day.max();
    final rows =
        await (selectOnly(questionnaireAnswers)
              ..addColumns([questionnaireAnswers.bogenId, last])
              ..where(questionnaireAnswers.deletedAt.isNull() & questionnaireAnswers.complete.equals(true))
              ..groupBy([questionnaireAnswers.bogenId]))
            .get();
    return {for (final r in rows) r.read(questionnaireAnswers.bogenId)!: r.read(last)!};
  }

  Future<List<Dish>> liveDishes() =>
      (select(dishes)
            ..where((d) => d.deletedAt.isNull())
            ..orderBy([(d) => OrderingTerm.asc(d.name.collate(Collate.noCase)), (d) => OrderingTerm.asc(d.id)]))
          .get();

  // gelöschte bleiben drin, ihre Mahlzeiten zählen weiter mit
  Future<List<Dish>> allDishes() => (select(dishes)..orderBy([(d) => OrderingTerm.asc(d.id)])).get();

  Future<Dish> dish(String id) => (select(dishes)..where((d) => d.id.equals(id))).getSingle();

  Future<List<DishLine>> dishLines(String dishId) =>
      (select(ingredients)
            ..where((i) => i.dishId.equals(dishId) & i.deletedAt.isNull())
            ..orderBy([(i) => OrderingTerm.asc(i.position)]))
          .get();

  // lines wie getippt, eine Zutat je Zeile
  Future<String> saveDish(DishesCompanion dish, String lines) => transaction(() async {
    final now = DateTime.now();
    final id = dish.id.present ? dish.id.value : newId();
    if (dish.id.present) {
      await (update(dishes)..where((d) => d.id.equals(id))).write(dish.copyWith(updatedAt: Value(now)));
    } else {
      await into(dishes).insert(dish.copyWith(id: Value(id), updatedAt: Value(now)));
    }
    final had = await dishLines(id);
    final old = [
      for (final i in had)
        Ingredient(
          id: i.id,
          raw: i.raw,
          name: i.name,
          amount: i.amount,
          unit: i.unit,
          groceryId: i.groceryId,
          grams: i.grams,
        ),
    ];
    final typed = matchIngredients(old: old, text: lines);
    final kept = {for (final i in typed) ?i.id};
    // Rust rechnet mit f32, aus 33,3 würde sonst 33,29999
    final weighed = {for (final i in had) i.id: i.grams};
    await (update(ingredients)..where((i) => i.dishId.equals(id) & i.id.isNotIn(kept) & i.deletedAt.isNull())).write(
      IngredientsCompanion(deletedAt: Value(now), updatedAt: Value(now)),
    );
    for (final (n, i) in typed.indexed) {
      await into(ingredients).insertOnConflictUpdate(
        IngredientsCompanion.insert(
          id: i.id ?? newId(),
          dishId: id,
          position: n,
          raw: i.raw,
          name: i.name,
          amount: Value(i.amount),
          unit: Value(i.unit),
          groceryId: Value(i.groceryId),
          grams: Value(i.grams == null ? null : weighed[i.id]),
          updatedAt: now,
        ),
      );
    }
    return id;
  });

  Future<void> deleteDish(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(dishes)..where((d) => d.id.equals(id))).write(
      DishesCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // servings, wenn es anders viele werden als im Rezept
  Future<Pot> cook(Dish dish, String day, {int? servings}) => transaction(
    () async => into(pots).insertReturning(
      PotsCompanion.insert(
        id: newId(),
        day: day,
        dishId: Value(dish.id),
        name: dish.name,
        servings: (servings ?? dish.servings).toDouble(),
        parts: _partsJson([
          for (final p in await dishParts(dish.id)) scaledPart(p, from: dish.servings, to: servings ?? dish.servings),
        ]),
        updatedAt: DateTime.now(),
      ),
    ),
  );

  Future<void> deletePot(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(pots)..where((p) => p.id.equals(id))).write(
      PotsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // der neueste zuerst
  Future<List<Pot>> potsBetween(String from, String to) =>
      (select(pots)
            ..where((p) => p.deletedAt.isNull() & p.day.isBetweenValues(from, to))
            ..orderBy([(p) => OrderingTerm.desc(p.day), (p) => OrderingTerm.desc(p.id)]))
          .get();

  // ohne aufgegessene; also bleibt dabei, auch wenn nichts mehr drin ist
  Future<List<Pot>> potsLeft(String from, String to, {String? also}) async {
    final cooked = await potsBetween(from, to);
    final gone = await potsGone(cooked);
    return _withMacros([
      for (final p in cooked)
        // zehnmal 0,1 ergibt nicht genau 1
        if (p.id == also || (gone[p.id] ?? 0) < 1 - 1e-6) p,
    ]);
  }

  // welcher Teil gegessen oder eingefroren ist, je Topf
  Future<Map<String, double>> potsGone(List<Pot> of) async {
    final cooked = {for (final p in of) p.id: p};
    final eaten = <String, double>{};
    final fromPot = select(meals)..where((m) => m.deletedAt.isNull() & m.potId.isIn(cooked.keys));
    for (final m in await fromPot.get()) {
      final pot = cooked[m.potId]!;
      final whole = switch (m.shareKind) {
        ShareKind.portion => pot.servings,
        ShareKind.fraction => 1,
        // ohne Topfgewicht ist nicht zu sagen, wie viel davon weg ist
        _ => pot.weightG ?? double.infinity,
      };
      // was aus dem Gefrierfach kam, zählt schon beim Einfrieren
      eaten[pot.id] = (eaten[pot.id] ?? 0) + max(0, (m.share ?? 0) / whole - m.stashTook / pot.servings);
    }
    // auch gelöschte: was aus dem Gefrierfach weg ist, liegt nicht wieder im Topf
    for (final s in await (select(stashItems)..where((s) => s.potId.isIn(cooked.keys))).get()) {
      final pot = cooked[s.potId]!;
      eaten[pot.id] = (eaten[pot.id] ?? 0) + s.frozen / pot.servings;
    }
    return eaten;
  }

  Future<String> saveMeal(MealsCompanion entry) => transaction(() async {
    final was = entry.id.present
        ? await (select(meals)..where((m) => m.id.equals(entry.id.value))).getSingleOrNull()
        : null;
    final id = entry.id.present ? entry.id.value : newId();
    final meal = _ownWorth(
      entry,
      was,
    ).copyWith(id: Value(id), stashTook: const Value.absent(), updatedAt: Value(DateTime.now()));
    if (entry.id.present) {
      await (update(meals)..where((m) => m.id.equals(id))).write(meal);
    } else {
      await into(meals).insert(meal);
    }
    await followStash(id);
    return id;
  });

  Future<void> deleteMeal(String id, {bool deleted = true}) => transaction(() async {
    final now = DateTime.now();
    await (update(meals)..where((m) => m.id.equals(id))).write(
      MealsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
    await followStash(id);
  });

  Future<List<Meal>> liveMeals() =>
      (select(meals)
            ..where((m) => m.deletedAt.isNull())
            ..orderBy([(m) => OrderingTerm.asc(m.day), (m) => OrderingTerm.asc(m.id)]))
          .get();

  // ohne gelöschte Gerichte
  Future<List<(PlanDay, Dish)>> planBetween(String from, String to) async {
    final rows =
        await (select(mealPlan).join([innerJoin(dishes, dishes.id.equalsExp(mealPlan.dishId))])
              ..where(mealPlan.deletedAt.isNull() & dishes.deletedAt.isNull() & mealPlan.day.isBetweenValues(from, to))
              ..orderBy([OrderingTerm.asc(mealPlan.day), OrderingTerm.asc(mealPlan.id)]))
            .get();
    return [for (final r in rows) (r.readTable(mealPlan), r.readTable(dishes))];
  }

  Future<PlanDay> planDish(String day, String dishId) => transaction(() async {
    final now = DateTime.now();
    final row = await into(mealPlan).insertReturning(
      MealPlanCompanion.insert(id: newId(), day: day, dishId: dishId, updatedAt: now),
      onConflict: DoUpdate(
        (_) => MealPlanCompanion(updatedAt: Value(now), deletedAt: const Value(null)),
        target: [mealPlan.day, mealPlan.dishId],
      ),
    );
    // neu eingetragen gehört die Zeile keinem Besuch mehr, sonst nähme er sie beim Ändern wieder mit
    await (update(
      visits,
    )..where((v) => v.planId.equals(row.id))).write(VisitsCompanion(planId: const Value(null), updatedAt: Value(now)));
    return row;
  });

  Future<void> unplan(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(mealPlan)..where((p) => p.id.equals(id))).write(
      MealPlanCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<List<Grocery>> liveGroceries() =>
      (select(groceries)
            ..where((g) => g.deletedAt.isNull())
            ..orderBy([(g) => OrderingTerm.asc(g.name.collate(Collate.noCase))]))
          .get();

  // offene zuerst, Abgehaktes nur noch am selben App-Tag
  Future<List<(ShopItem, Grocery)>> shoppingList() async {
    final p = await prefs();
    final day = todayLocal(timeZone: p.timeZone, dayStartMin: p.dayStartMin);
    final rows =
        await (select(shopping).join([innerJoin(groceries, groceries.id.equalsExp(shopping.groceryId))])
              ..where(shopping.deletedAt.isNull())
              ..orderBy([OrderingTerm.asc(shopping.doneAt, nulls: NullsOrder.first), OrderingTerm.asc(shopping.id)]))
            .get();
    return [
      for (final r in rows)
        if (r.readTable(shopping).doneAt case final done
            when done == null ||
                dayAt(atMs: done.millisecondsSinceEpoch, timeZone: p.timeZone, dayStartMin: p.dayStartMin) == day)
          (r.readTable(shopping), r.readTable(groceries)),
    ];
  }

  // ein Haken ist ein Kauf
  Future<void> tickItem(String id, {bool done = true}) => transaction(() async {
    final now = DateTime.now();
    await (update(
      shopping,
    )..where((s) => s.id.equals(id))).write(ShoppingCompanion(doneAt: Value(done ? now : null), updatedAt: Value(now)));
    await (done ? buyTicked(id) : unbuyTicked(id));
  });

  Future<void> deleteItem(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(shopping)..where((s) => s.id.equals(id))).write(
      ShoppingCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // Zeilen der Einkaufsliste, die auch auf dem anderen Handy stehen
  Future<Set<String>> sharedRows() async => {for (final r in await select(pairItems).get()) ?r.localId};

  // gibt das Rückgängig zurück, null, wenn alles schon auf der Liste steht
  Future<Future<void> Function()?> putOnList(
    List<ShopWish> wishes, {
    int dishServings = 1,
    double servings = 1,
    PlanDay? plan,
    bool guests = false,
  }) => transaction(() async {
    final now = DateTime.now();
    final live = await liveGroceries();
    final foods = {for (final g in live) g.id: g.name};
    final rows = await (select(shopping)..where((s) => s.deletedAt.isNull() & s.doneAt.isNull())).get();
    final listed = {for (final s in rows) s.groceryId};
    // eine höhere Menge dort verriete der anderen Person, was hier gekocht wird
    final shared = await sharedRows();
    final open = rows.where((s) => !shared.contains(s.id)).toList();
    final household = {
      for (final g in live)
        if (g.kind == GroceryKind.household) g.id,
    };
    // drüben ist eine Haushaltssache ohne Menge eine Packung
    final there = {
      for (final s in rows)
        if (shared.contains(s.id) &&
            (s.amount == null || s.amount == 1 && s.unit == FoodUnit.pack && household.contains(s.groceryId)))
          s.groceryId,
    };
    final known = <String, String>{};
    final lines = select(ingredients)..where((i) => i.id.isIn([for (final w in wishes) ?w.line]));
    // eine gescannte oder umbenannte Zutat heißt anders als ihr Lebensmittel
    final linked = {
      for (final i in await lines.get())
        if (foods.containsKey(i.groceryId)) i.id: i.groceryId!,
    };
    final needs = <ShopNeed>[];
    final made = <String>[];
    for (final w in wishes) {
      final key = nameKey(name: w.name);
      var food = linked[w.line] ?? known[key] ?? foodNamed(live, w.name, w.unit, open: listed)?.id;
      if (food == null) {
        food = known[key] = newId();
        made.add(food);
        await into(groceries).insert(
          GroceriesCompanion.insert(
            id: food,
            name: w.name,
            kind: w.kind,
            keep: Value(w.kind == GroceryKind.household),
            updatedAt: now,
          ),
        );
      }
      if (w.amount != null || !there.contains(food)) {
        needs.add(
          ShopNeed(
            groceryId: food,
            amount: scaledAmount(w.amount, w.unit, from: dishServings, to: servings),
            unit: w.unit,
          ),
        );
      }
      if (w.line case final line?) {
        await (update(
          ingredients,
        )..where((i) => i.id.equals(line))).write(IngredientsCompanion(groceryId: Value(food), updatedAt: Value(now)));
      }
    }
    // eine alte Zeile wird erst zur Packung, wenn eine dazukommt und noch keine dasteht
    final packs =
        {
          for (final n in needs)
            if (n.unit == FoodUnit.pack) n.groceryId,
        }.difference({
          for (final s in open)
            if (s.unit == FoodUnit.pack) s.groceryId,
        });
    final changes = mergeShopping(
      list: [
        for (final s in open)
          if (s.origin != ShopOrigin.low)
            packs.contains(s.groceryId)
                ? asPacks(s, foods[s.groceryId] ?? '')
                : ShopRow(id: s.id, groceryId: s.groceryId, amount: s.amount, unit: s.unit, done: false),
      ],
      needs: needs,
      // schon umgerechnet
      dishServings: 1,
      servings: 1,
    );
    // eine Vermutung wird zur richtigen Zeile, statt daneben stehen zu bleiben
    final guessed = {
      for (final s in open)
        if (s.origin == ShopOrigin.low) s.groceryId: s.id,
    };
    final settled = <String>[];
    final fresh = <String>[];
    final origin = plan == null ? ShopOrigin.hand : ShopOrigin.dish;
    // selbst aufgeschrieben, die Zeile gehört nicht mehr zu „Leer“
    final wanted = {for (final n in needs) n.groceryId};
    final emptied = [
      for (final s in open)
        if (s.origin == ShopOrigin.empty && wanted.contains(s.groceryId)) s.id,
    ];
    await (update(
      shopping,
    )..where((s) => s.id.isIn(emptied))).write(ShoppingCompanion(origin: Value(origin), updatedAt: Value(now)));
    for (final c in changes) {
      if (c.id case final id?) {
        await (update(shopping)..where((s) => s.id.equals(id))).write(
          ShoppingCompanion(amount: Value(c.amount), unit: Value(c.unit), updatedAt: Value(now)),
        );
        continue;
      }
      if (guessed.remove(c.groceryId) case final id?) {
        settled.add(id);
        await (update(shopping)..where((s) => s.id.equals(id))).write(
          ShoppingCompanion(amount: Value(c.amount), unit: Value(c.unit), origin: Value(origin), updatedAt: Value(now)),
        );
        continue;
      }
      final id = newId();
      fresh.add(id);
      await into(shopping).insert(
        ShoppingCompanion.insert(
          id: id,
          groceryId: c.groceryId,
          amount: Value(c.amount),
          unit: Value(c.unit),
          origin: origin,
          updatedAt: now,
        ),
      );
    }
    final uncount = plan == null || guests ? null : await countForCook(plan, servings);
    if (plan != null) await _setListed(plan.id, now);
    if (plan != null && !guests && servings < dishServings) await noteLess(now, plan.day, servings.floor());
    if (changes.isEmpty) return null;
    final raised = {for (final c in changes) ?c.id};
    return () => transaction(() async {
      for (final id in fresh) {
        await deleteItem(id);
      }
      await (update(shopping)..where((s) => s.id.isIn(settled))).write(
        ShoppingCompanion(
          amount: const Value(null),
          unit: const Value(null),
          origin: const Value(ShopOrigin.low),
          updatedAt: Value(DateTime.now()),
        ),
      );
      for (final s in open.where((s) => raised.contains(s.id) || emptied.contains(s.id))) {
        await (update(shopping)..where((row) => row.id.equals(s.id))).write(
          ShoppingCompanion(
            amount: Value(s.amount),
            unit: Value(s.unit),
            origin: Value(s.origin),
            updatedAt: Value(DateTime.now()),
          ),
        );
      }
      if (plan != null) await _setListed(plan.id, plan.listedAt);
      await uncount?.call();
      await dropUnused(made);
    });
  });

  // mit Gramm und Nährwert nur, solange Kalorien an sind; hidden rechnet trotzdem, für eine schon gespeicherte Zahl
  Future<List<PotItem>> dishParts(String dishId, {bool hidden = false}) async {
    final lines = await dishLines(dishId);
    if (!hidden && !kcalShown(await prefs())) {
      return [
        for (final i in lines)
          (
            name: i.name,
            amount: i.amount,
            unit: i.unit,
            groceryId: i.groceryId,
            grams: null,
            kcal100: null,
            macros100: const Macros(),
          ),
      ];
    }
    final live = await liveGroceries();
    final byId = {for (final g in live) g.id: g};
    final byName = {for (final g in live) nameKey(name: g.name): g};
    return [
      for (final i in lines)
        if (byId[i.groceryId] ?? byName[nameKey(name: i.name)] case final food)
          (
            name: i.name,
            amount: i.amount,
            unit: i.unit,
            groceryId: food?.id,
            grams: i.grams ?? _weigh(i.amount, i.unit, food?.pieceG),
            kcal100: food?.kcal100,
            macros100: food == null ? const Macros() : macrosOf(food),
          ),
    ];
  }

  // gilt ab jetzt für das Lebensmittel in jedem Gericht, von den Töpfen ändert sich nur die getippte Stelle
  Future<Future<void> Function()> pickKcal(
    FoodSpot spot, {
    Value<double?> kcal100 = const Value.absent(),
    // null lässt stehen, was da ist
    Macros? macros,
    Value<KcalSource?> source = const Value.absent(),
    Value<String?> sourceKey = const Value.absent(),
    Value<double?> pieceG = const Value.absent(),
    Value<double?> grams = const Value.absent(),
  }) => transaction(() async {
    final (name, id) = switch (spot) {
      LineSpot(:final line) => await _line(line).then((i) => (i.name, i.groceryId)),
      PotSpot(:final pot, :final at) => await potRow(
        pot,
      ).then((p) => (potParts(p)[at].name, potParts(p)[at].groceryId)),
    };
    final (food, made) = await _grocery(name, id: id);
    final part = spot is PotSpot ? potParts(await potRow(spot.pot))[spot.at] : null;
    // im Topf ist noch die alte Sorte, ihre Gramm gehören nicht ans Lebensmittel
    if (macros != null && !kcal100.present && part != null && part.kcal100 != food.kcal100) {
      final unpiece = pieceG.present ? await _rate(food, GroceriesCompanion(pieceG: pieceG)) : null;
      final unfill = await _fill(spot, groceryId: food.id, grams: grams, newPiece: pieceG.present, macros: macros);
      return undoAll([?unpiece, unfill], made: made ? food.id : null);
    }
    final unrate = await _rate(
      food,
      GroceriesCompanion(
        kcal100: kcal100,
        protein100: macros == null ? const Value.absent() : Value(macros.protein),
        fat100: macros == null ? const Value.absent() : Value(macros.fat),
        carbs100: macros == null ? const Value.absent() : Value(macros.carbs),
        pieceG: pieceG,
        source: source,
        sourceKey: sourceKey,
      ),
    );
    final unfill = await _fill(
      spot,
      groceryId: food.id,
      grams: grams,
      newPiece: pieceG.present,
      newKcal: kcal100.present || macros != null,
    );
    return undoAll([unrate, unfill], made: made ? food.id : null);
  });

  // alles zurück oder gar nichts, sonst fehlte dem Topf das Lebensmittel
  Future<void> Function() undoAll(List<UndoPart> steps, {String? made}) =>
      () => transaction(() async {
        for (final step in steps) {
          if (!await step.now()) return;
        }
        for (final step in steps) {
          await step.back();
        }
        if (made != null) await dropUnused([made]);
      });

  // nur Gramm oder ein schon bekanntes Lebensmittel; grams null rechnet wieder aus Menge und Einheit
  Future<Future<void> Function()> fillSpot(
    FoodSpot spot, {
    String? groceryId,
    Value<double?> grams = const Value.absent(),
  }) => transaction(() async => undoAll([await _fill(spot, groceryId: groceryId, grams: grams)]));

  Future<UndoPart> _fill(
    FoodSpot spot, {
    String? groceryId,
    required Value<double?> grams,
    bool newPiece = false,
    bool newKcal = true,
    // nur für diesen Topf
    Macros? macros,
  }) async {
    if (grams.present) _within(grams.value, maxGrams, 'Gramm');
    switch (spot) {
      case LineSpot(:final line):
        Future<void> write(String? food, double? weight) =>
            (update(ingredients)..where((i) => i.id.equals(line))).write(
              IngredientsCompanion(groceryId: Value(food), grams: Value(weight), updatedAt: Value(DateTime.now())),
            );
        final was = await _line(line);
        final (food, weight) = (groceryId ?? was.groceryId, grams.present ? grams.value : was.grams);
        await write(food, weight);
        return (
          now: () async => switch (await _line(line)) {
            final now => now.groceryId == food && now.grams == weight,
          },
          back: () => write(was.groceryId, was.grams),
        );
      case PotSpot(:final pot, :final at):
        final was = potParts(await potRow(pot))[at];
        final id = groceryId ?? was.groceryId;
        final food = await (select(groceries)..where((g) => g.id.equalsNullable(id))).getSingleOrNull();
        // im Topf ist nicht zu sehen, ob die alten Gramm gerechnet waren, darum gilt das neue Stückgewicht
        final keep = newPiece && was.unit == FoodUnit.piece ? null : was.grams;
        final kept = macros != null || groceryId == null || (!newKcal && was.kcal100 != null);
        final filled = (
          name: was.name,
          amount: was.amount,
          unit: was.unit,
          groceryId: id,
          grams: (grams.present ? grams.value : keep) ?? _weigh(was.amount, was.unit, food?.pieceG),
          kcal100: kept ? was.kcal100 : food?.kcal100,
          macros100: kept
              ? macros ?? was.macros100
              : food == null
              ? const Macros()
              : macrosOf(food),
        );
        await _setPart(pot, at, filled);
        return (now: () async => potParts(await potRow(pot))[at] == filled, back: () => _setPart(pot, at, was));
    }
  }

  Future<DishLine> _line(String id) => (select(ingredients)..where((i) => i.id.equals(id))).getSingle();

  Future<Pot> potRow(String id) async =>
      (await _withMacros([await (select(pots)..where((p) => p.id.equals(id))).getSingle()])).single;

  // vor Fassung 13 gekocht: solange das Lebensmittel noch dieselben Kalorien hat, gelten seine drei Werte
  Future<List<Pot>> _withMacros(List<Pot> cooked) async {
    bool bare(PotItem part) => part.groceryId != null && part.kcal100 != null && part.macros100 == const Macros();
    final ids = {
      for (final pot in cooked)
        for (final part in potParts(pot))
          if (bare(part)) part.groceryId!,
    };
    if (ids.isEmpty) return cooked;
    final foods = await (select(groceries)..where((g) => g.id.isIn(ids))).get();
    final now = {for (final g in foods) g.id: (g.kcal100, macrosOf(g))};
    PotItem fill(PotItem part) {
      if (!bare(part)) return part;
      final (kcal100, macros100) = now[part.groceryId] ?? (null, const Macros());
      return kcal100 == part.kcal100 ? _withWorth(part, macros100) : part;
    }

    return [
      for (final pot in cooked) pot.copyWith(parts: _partsJson([for (final part in potParts(pot)) fill(part)])),
    ];
  }

  Future<void> _setPart(String pot, int at, PotItem part) async {
    final parts = _partsJson(potParts(await potRow(pot))..[at] = part);
    await (update(
      pots,
    )..where((p) => p.id.equals(pot))).write(PotsCompanion(parts: Value(parts), updatedAt: Value(DateTime.now())));
  }

  // das vorhandene, sonst ein neues; true, wenn es dabei entstanden ist
  Future<(Grocery, bool)> _grocery(String name, {String? id}) async {
    final live = await liveGroceries();
    final key = nameKey(name: name);
    final known =
        live.where((g) => g.id == id).firstOrNull ?? live.where((g) => nameKey(name: g.name) == key).lastOrNull;
    if (known != null) return (known, false);
    final made = GroceriesCompanion.insert(
      id: newId(),
      name: name.trim(),
      kind: GroceryKind.food,
      updatedAt: DateTime.now(),
    );
    return (await into(groceries).insertReturning(made), true);
  }

  Future<UndoPart> _rate(Grocery food, GroceriesCompanion worth) async {
    if (worth.kcal100.present) _within(worth.kcal100.value, maxKcal100, 'Nährwert');
    for (final grams in [worth.protein100, worth.fat100, worth.carbs100]) {
      if (grams.present) _within(grams.value, maxMacro100, 'Nährwert');
    }
    if (worth.pieceG.present) _within(worth.pieceG.value, maxGrams, 'Gramm je Stück', least: 0.1);
    Future<Grocery> read() => (select(groceries)..where((g) => g.id.equals(food.id))).getSingle();
    Future<void> write(GroceriesCompanion row) =>
        (update(groceries)..where((g) => g.id.equals(food.id))).write(row.copyWith(updatedAt: Value(DateTime.now())));
    await write(worth);
    final rated = await read();
    return (
      now: () async => (await read()).copyWith(updatedAt: rated.updatedAt) == rated,
      back: () => write(food.toCompanion(false)),
    );
  }

  Future<Future<void> Function()> setPotWeight(String id, int? weight) => transaction(() async {
    _within(weight, maxGrams, 'Topfgewicht', least: 1);
    final before = (await potRow(id)).weightG;
    Future<void> write(int? weight) => (update(
      pots,
    )..where((p) => p.id.equals(id))).write(PotsCompanion(weightG: Value(weight), updatedAt: Value(DateTime.now())));
    await write(weight);
    return undoAll([(now: () async => (await potRow(id)).weightG == weight, back: () => write(before))]);
  });

  // was Summe und Ziel ändert
  Stream<void> get kcalChanges =>
      tableUpdates(TableUpdateQuery.onAllTables([meals, pots, groceries, weights, settings]));

  // null, solange Kalorien aus sind oder nichts eingetragen ist; Ziel und Rot nur für heute
  Future<KcalDay?> kcalDay(String day) => transaction(() async {
    final p = await prefs();
    if (!kcalShown(p)) return null;
    final counted = (await countedMeals(day, day))[day];
    if (counted == null) return null;
    final goal = day == await today() ? await kcalGoal() : null;
    return (
      meals: counted,
      sum: daySum(meals: [for (final m in counted) m.kcal.range], goal: p.kcalAlertOn ? goal : null),
      macros: dayMacros(meals: [for (final m in counted) m.macros]),
      goal: goal,
    );
  });

  // je Tag mit Mahlzeiten, der früheste zuerst
  Future<Map<String, List<MealCount>>> countedMeals(String from, String to) async {
    final eaten =
        await (select(meals)
              ..where((m) => m.deletedAt.isNull() & m.day.isBetweenValues(from, to))
              ..orderBy([(m) => OrderingTerm.asc(m.day), (m) => OrderingTerm.asc(m.id)]))
            .get();
    // auch gelöschte, ihre Mahlzeiten rechnen weiter mit ihnen
    final cooked = select(pots)..where((t) => t.id.isIn({for (final m in eaten) ?m.potId}));
    final made = {for (final t in await _withMacros(await cooked.get())) t.id: t};
    final byDay = <String, List<MealCount>>{};
    for (final m in eaten) {
      byDay.putIfAbsent(m.day, () => []).add(_count(m, made[m.potId]));
    }
    return byDay;
  }

  // dieses Ziel wird gezeigt und verglichen, in settings steht nur die Wahl
  Future<int?> kcalGoal() async {
    final p = await prefs();
    final wanted = p.kcalGoal;
    if (wanted == null || !kcalShown(p)) return null;
    return ownGoal(wanted: wanted.clamp(0, maxKcal), body: await needInput());
  }

  Future<Future<void> Function()> setKcalGoal(int? goal) => transaction(() async {
    _within(goal, maxKcal, 'Kalorienziel');
    final before = (await prefs()).kcalGoal;
    Future<void> write(int? goal) => savePrefs(SettingsCompanion(kcalGoal: Value(goal)));
    await write(goal);
    return undoAll([(now: () async => (await prefs()).kcalGoal == goal, back: () => write(before))]);
  });

  // das Ziel samt den Angaben, aus denen es geschätzt ist
  Future<UndoPart> takeNeed({required int goal, int? heightCm, int? birthYear, Formula? formula, double? activity}) =>
      transaction(() async {
        _within(goal, maxKcal, 'Kalorienziel');
        Future<SettingsCompanion> read() async => switch (await prefs()) {
          final p => SettingsCompanion(
            kcalGoal: Value(p.kcalGoal),
            heightCm: Value(p.heightCm),
            birthYear: Value(p.birthYear),
            formula: Value(p.formula),
            activity: Value(p.activity),
          ),
        };
        final before = await read();
        final taken = SettingsCompanion(
          kcalGoal: Value(goal),
          heightCm: Value(heightCm),
          birthYear: Value(birthYear),
          formula: Value(formula),
          activity: Value(activity),
        );
        await savePrefs(taken);
        return (now: () async => await read() == taken, back: () => savePrefs(before));
      });

  Future<UndoPart> weigh(String day, int grams) => transaction(() async {
    final before = await saveWeight(day, grams);
    return (
      now: () async => (await weightsBetween(day, day)).firstOrNull?.weightG == grams,
      back: () => saveWeight(day, before),
    );
  });

  Future<NeedInput> needInput() async {
    final p = await prefs();
    final last = select(weights)
      ..where((w) => w.deletedAt.isNull())
      ..orderBy([(w) => OrderingTerm.desc(w.day)])
      ..limit(1);
    final weighed = await last.getSingleOrNull();
    final year = int.parse((await today()).substring(0, 4));
    return NeedInput(
      weightKg: weighed == null ? null : weighed.weightG / 1000,
      heightCm: _upTo(300, p.heightCm),
      age: _upTo(150, p.birthYear == null ? null : year - p.birthYear!),
      formula: p.formula,
      activity: p.activity,
    );
  }

  // null heißt: noch nie gespeichert, oder ean() sagt, dass sich die Nummer nicht nachschlagen lässt
  Future<(Barcode, Grocery)?> packOf(String code) async {
    final read = ean(digits: code).code;
    if (read == null) return null;
    final row = await (select(barcodes).join([
      innerJoin(groceries, groceries.id.equalsExp(barcodes.groceryId)),
    ])..where(barcodes.ean.equals(read) & barcodes.deletedAt.isNull())).getSingleOrNull();
    return row == null ? null : (row.readTable(barcodes), row.readTable(groceries));
  }

  // Einheit der Nährwerte je Lebensmittel, so weit eine andere Packung mit Größe sie verrät
  Future<Map<String, FoodUnit>> worthUnits({String except = ''}) async {
    final sized = select(barcodes)
      ..where((b) => b.deletedAt.isNull() & b.packUnit.isNotNull() & b.ean.isNotValue(except));
    return {for (final b in await sized.get()) b.groceryId: b.packUnit!};
  }

  // Lebensmittel, an denen noch eine andere Packung hängt
  Future<Set<String>> foodsPacked({required String except}) async {
    final others = select(barcodes)..where((b) => b.deletedAt.isNull() & b.ean.isNotValue(except));
    return {for (final b in await others.get()) b.groceryId};
  }

  // 900 ml zu Werten je 100 g wären zu viel
  Future<bool> _clash(Grocery food, String code, FoodUnit? unit) async =>
      unit != null && food.kcal100 != null && ((await worthUnits(except: code))[food.id] ?? unit) != unit;

  // erst nach „Stimmt das?“; ohne kcal100 oder amount bleibt stehen, was davon schon bekannt ist
  Future<Future<void> Function()> savePack(
    String code, {
    required String name,
    // sonst entscheidet der Name
    String? groceryId,
    required double? kcal100,
    Macros macros = const Macros(),
    // stand im Blatt; was davon fehlt, hat Mika gelöscht
    Macros had = const Macros(),
    required KcalSource source,
    double? amount,
    FoodUnit? unit,
    // wie had, für Kalorien und Packungsgröße
    bool hadKcal = false,
    bool hadAmount = false,
    Value<double?> pieceG = const Value.absent(),
    FoodSpot? spot,
    Value<double?> grams = const Value.absent(),
  }) => transaction(() async {
    final read = ean(digits: code).code ?? (throw ArgumentError('keine Nummer zum Speichern'));
    _within(amount, maxGrams, 'Packungsgröße');
    final (food, made) = await _grocery(name, id: groceryId);
    final gone = kcal100 == null && hadKcal;
    // zu neuen Kalorien passen die alten drei Werte nicht mehr
    final fresh = kcal100 != null && kcal100 != food.kcal100;
    Value<double?> grams100(double? grams, double? had) =>
        fresh || had != null ? Value(grams) : Value.absentIfNull(grams);
    final unrate = await _rate(
      food,
      GroceriesCompanion(
        kcal100: gone ? const Value(null) : Value.absentIfNull(kcal100),
        protein100: grams100(macros.protein, had.protein),
        fat100: grams100(macros.fat, had.fat),
        carbs100: grams100(macros.carbs, had.carbs),
        pieceG: pieceG,
        source: gone
            ? const Value(null)
            : kcal100 == null
            ? const Value.absent()
            : Value(source),
        sourceKey: gone
            ? const Value(null)
            : kcal100 == null
            ? const Value.absent()
            : Value(source == KcalSource.off ? read : null),
      ),
    );
    final clash = kcal100 == null && !gone && await _clash(food, read, unit);
    final unlink = await (amount == null && !hadAmount
        ? _link(read, food.id)
        : _link(read, food.id, amount: Value(clash ? null : amount), unit: Value(clash ? null : unit)));
    final unfill = spot == null ? null : await _fill(spot, groceryId: food.id, grams: grams, newPiece: pieceG.present);
    return undoAll([unrate, ?unfill, unlink], made: made ? food.id : null);
  });

  Future<Future<void> Function()> setPieceG(String groceryId, double grams) => transaction(() async {
    final food = await (select(groceries)..where((g) => g.id.equals(groceryId))).getSingle();
    return undoAll([await _rate(food, GroceriesCompanion(pieceG: Value(grams)))]);
  });

  // dieselbe Packung, anderes Lebensmittel; die Größe bleibt, wenn sie zu dessen Nährwerten passt
  Future<Future<void> Function()> movePack(
    String code,
    String name, {
    FoodSpot? spot,
    Value<double?> grams = const Value.absent(),
  }) => transaction(() async {
    final (pack, _) = await packOf(code) ?? (throw ArgumentError('unbekannte Nummer'));
    final (food, made) = await _grocery(name);
    final unlink = await (await _clash(food, pack.ean, pack.packUnit)
        ? _link(pack.ean, food.id, amount: const Value(null), unit: const Value(null))
        : _link(pack.ean, food.id));
    final unfill = spot == null ? null : await _fill(spot, groceryId: food.id, grams: grams);
    return undoAll([?unfill, unlink], made: made ? food.id : null);
  });

  Future<UndoPart> _link(
    String code,
    String groceryId, {
    Value<double?> amount = const Value.absent(),
    Value<FoodUnit?> unit = const Value.absent(),
  }) async {
    final row = select(barcodes)..where((b) => b.ean.equals(code));
    final was = await row.getSingleOrNull();
    // eine gelöschte Nummer kommt ohne ihre alte Größe wieder
    final revived = was?.deletedAt != null;
    final pack = BarcodesCompanion(
      groceryId: Value(groceryId),
      packAmount: revived && !amount.present ? const Value(null) : amount,
      packUnit: revived && !unit.present ? const Value(null) : unit,
      updatedAt: Value(DateTime.now()),
      deletedAt: const Value(null),
    );
    final linked = await into(barcodes).insertReturning(
      pack.copyWith(id: Value(newId()), ean: Value(code)),
      onConflict: DoUpdate((_) => pack, target: [barcodes.ean]),
    );
    return (
      now: () async => (await row.getSingle()).copyWith(updatedAt: linked.updatedAt) == linked,
      back: () {
        final now = Value(DateTime.now());
        return (update(barcodes)..where((b) => b.id.equals(linked.id))).write(
          was == null
              ? BarcodesCompanion(deletedAt: now, updatedAt: now)
              : was.toCompanion(false).copyWith(updatedAt: now),
        );
      },
    );
  }

  // was inzwischen auf der Liste oder im Vorrat steht, gekauft ist, Preis, Nährwert oder Packung hat, bleibt
  Future<void> dropUnused(List<String> ids) async {
    final listed = selectOnly(shopping)
      ..addColumns([shopping.groceryId])
      ..where(shopping.deletedAt.isNull());
    final packed = selectOnly(barcodes)
      ..addColumns([barcodes.groceryId])
      ..where(barcodes.deletedAt.isNull());
    final bought = selectOnly(purchases)
      ..addColumns([purchases.groceryId])
      ..where(purchases.deletedAt.isNull());
    final shelved = selectOnly(stashItems)
      ..addColumns([stashItems.groceryId])
      ..where(stashItems.deletedAt.isNull() & stashItems.groceryId.isNotNull());
    final priced = selectOnly(shelfPrices)
      ..addColumns([shelfPrices.groceryId])
      ..where(shelfPrices.deletedAt.isNull());
    final spare = select(groceries)
      ..where(
        (g) =>
            g.id.isIn(ids) &
            g.kcal100.isNull() &
            coalesce([g.protein100, g.fat100, g.carbs100]).isNull() &
            g.pieceG.isNull() &
            g.id.isNotInQuery(listed) &
            g.id.isNotInQuery(packed) &
            g.id.isNotInQuery(bought) &
            g.id.isNotInQuery(shelved) &
            g.id.isNotInQuery(priced),
      );
    final unused = [for (final g in await spare.get()) g.id];
    final now = DateTime.now();
    await (update(ingredients)..where((i) => i.groceryId.isIn(unused))).write(
      IngredientsCompanion(groceryId: const Value(null), updatedAt: Value(now)),
    );
    await (update(
      groceries,
    )..where((g) => g.id.isIn(unused))).write(GroceriesCompanion(deletedAt: Value(now), updatedAt: Value(now)));
  }

  Future<void> _setListed(String planId, DateTime? at) => (update(
    mealPlan,
  )..where((p) => p.id.equals(planId))).write(MealPlanCompanion(listedAt: Value(at), updatedAt: Value(DateTime.now())));
}

// Kalorien gibt es nur innerhalb von „Essen“
bool kcalShown(Setting prefs) => prefs.foodOn && prefs.kcalOn;

List<PotItem> potParts(Pot pot) => [
  for (final part in (jsonDecode(pot.parts) as List).cast<Map<String, dynamic>>())
    (
      name: part['name'] as String,
      amount: (part['amount'] as num?)?.toDouble(),
      unit: FoodUnit.values.asNameMap()[part['unit']],
      groceryId: part['groceryId'] as String?,
      grams: (part['grams'] as num?)?.toDouble(),
      kcal100: (part['kcal100'] as num?)?.toDouble(),
      macros100: Macros(
        protein: (part['protein100'] as num?)?.toDouble(),
        fat: (part['fat100'] as num?)?.toDouble(),
        carbs: (part['carbs100'] as num?)?.toDouble(),
      ),
    ),
];

PotItem _withWorth(PotItem part, Macros macros100) => (
  name: part.name,
  amount: part.amount,
  unit: part.unit,
  groceryId: part.groceryId,
  grams: part.grams,
  kcal100: part.kcal100,
  macros100: macros100,
);

// vor Fassung 13 gewählt: dann stehen die drei Werte nur im Lebensmittelschlüssel
Macros macrosOf(Grocery g) {
  final own = Macros(protein: g.protein100, fat: g.fat100, carbs: g.carbs100);
  if (own != const Macros() || g.source != KcalSource.bls || g.sourceKey == null) return own;
  return foodByKey(key: g.sourceKey!)?.macros100 ?? own;
}

String _partsJson(List<PotItem> parts) => jsonEncode([
  for (final p in parts)
    {
      'name': p.name,
      'amount': ?p.amount,
      'unit': ?p.unit?.name,
      'groceryId': ?p.groceryId,
      'grams': ?p.grams,
      'kcal100': ?p.kcal100,
      'protein100': ?p.macros100.protein,
      'fat100': ?p.macros100.fat,
      'carbs100': ?p.macros100.carbs,
    },
]);

PotFact potFact(Pot pot) => PotFact(
  parts: [for (final p in potParts(pot)) PotPart(grams: p.grams, kcal100: p.kcal100, macros100: p.macros100)],
  servings: pot.servings,
  weightG: pot.weightG,
);

MealCount _count(Meal meal, Pot? pot) {
  final (min, max) = (meal.kcalMin?.toDouble(), meal.kcalMax?.toDouble());
  const unknown = MealKcal(needsWeight: false);
  if (pot == null) {
    final range = _stored(min, max);
    final none = max == 0 ? range : null;
    return (
      meal: meal,
      pot: null,
      kcal: MealKcal(range: range, needsWeight: false),
      macros: MacroRanges(
        protein: _stored(meal.proteinMin, meal.proteinMax) ?? none,
        fat: _stored(meal.fatMin, meal.fatMax) ?? none,
        carbs: _stored(meal.carbsMin, meal.carbsMax) ?? none,
      ),
      missing: const [],
    );
  }
  final (fact, parts) = (potFact(pot), potParts(pot));
  return (
    meal: meal,
    pot: pot,
    kcal: switch ((meal.share, meal.shareKind)) {
      (final share?, final kind?) => mealKcal(pot: fact, share: share, kind: kind),
      _ => unknown,
    },
    macros: switch ((meal.share, meal.shareKind)) {
      (final share?, final kind?) => mealMacros(pot: fact, share: share, kind: kind),
      _ => const MacroRanges(),
    },
    missing: [for (final at in potKcal(parts: fact.parts).missing) parts[at].name],
  );
}

KcalRange? _stored(double? min, double? max) =>
    min == null || max == null ? null : KcalRange(min: min, max: max, atLeast: false);

// ein Wert allein ist beide Enden der Spanne; mit Topf oder nach einem Wechsel der Speise gilt der alte nicht mehr
MealsCompanion _ownWorth(MealsCompanion meal, Meal? was) {
  final pot = meal.potId.present ? meal.potId.value : was?.potId;
  final other = was != null && !_sameMeal(meal, was);
  (Value<T?>, Value<T?>) ends<T extends num>(Value<T?> min, Value<T?> max, num most, String what) {
    if (pot != null) return (Value<T?>(null), Value<T?>(null));
    if (!min.present && !max.present) return other ? (Value<T?>(null), Value<T?>(null)) : (min, max);
    final known = [
      for (final end in [min, max])
        if (end.present) ?end.value,
    ]..sort();
    _within(known.firstOrNull, most, what);
    _within(known.lastOrNull, most, what);
    return (Value(known.firstOrNull), Value(known.lastOrNull));
  }

  final (kcalMin, kcalMax) = ends(meal.kcalMin, meal.kcalMax, maxKcal, 'Kalorien');
  final (proteinMin, proteinMax) = ends(meal.proteinMin, meal.proteinMax, maxGrams, 'Eiweiß');
  final (fatMin, fatMax) = ends(meal.fatMin, meal.fatMax, maxGrams, 'Fett');
  final (carbsMin, carbsMax) = ends(meal.carbsMin, meal.carbsMax, maxGrams, 'Kohlenhydrate');
  return meal.copyWith(
    kcalMin: kcalMin,
    kcalMax: kcalMax,
    proteinMin: proteinMin,
    proteinMax: proteinMax,
    fatMin: fatMin,
    fatMax: fatMax,
    carbsMin: carbsMin,
    carbsMax: carbsMax,
  );
}

bool _sameMeal(MealsCompanion meal, Meal was) =>
    (!meal.name.present || nameKey(name: meal.name.value) == nameKey(name: was.name)) &&
    (!meal.dishId.present || was.dishId == null || meal.dishId.value == was.dishId);

// aus einer absurd großen Menge wird unendlich, das kennt JSON nicht
double? _weigh(double? amount, FoodUnit? unit, double? pieceG) =>
    switch (grams(amount: amount, unit: unit, pieceG: pieceG)) {
      final weight? when weight.isFinite => weight,
      _ => null,
    };

// die Zahl selbst fehlt in der Meldung, die könnte in einem Log landen
void _within(num? n, num most, String what, {num least = 0}) {
  if (n != null && !(n >= least && n <= most)) throw ArgumentError(what);
}

// was nicht sein kann, zählt als nicht angegeben
int? _upTo(int most, int? n) => n != null && n > 0 && n <= most ? n : null;

const _diaryStart = [
  ('Traurigkeit', DiaryKind.feeling),
  ('Angst', DiaryKind.feeling),
  ('Wut', DiaryKind.feeling),
  ('Scham', DiaryKind.feeling),
  ('Freude', DiaryKind.feeling),
  ('Selbstverletzung', DiaryKind.urge),
  ('Suizidgedanken', DiaryKind.urge),
  ('Substanzen', DiaryKind.urge),
];

Diary diaryOf(DiaryCard card) => (
  values: (jsonDecode(card.values) as Map<String, Object?>).cast(),
  acted: (jsonDecode(card.acted) as List).cast<String>().toSet(),
  skills: (jsonDecode(card.skills) as List).cast<String>().toSet(),
);

String? _keyword(String? text) {
  final t = text?.trim() ?? '';
  return t.isEmpty ? null : t;
}

bool _sameRepeat(Task a, Task b) =>
    a.repeatKind == b.repeatKind && a.weekdays == b.weekdays && a.perWeek == b.perWeek && a.everyN == b.everyN;

// innerhalb von AppDb verdeckt dessen fetchBack die Funktion aus Rust
List<Shift> _backSteps(List<TaskAway> rows, String today) =>
    fetchBack(aways: [for (final a in rows) _away(a)], today: today);

Away _away(TaskAway a) => Away(fromDay: a.fromDay, toDay: a.toDay);

List<int> _minutes(String json) => (jsonDecode(json) as List).cast<int>();

DoseChangeFact doseFact(DoseChange c) => DoseChangeFact(
  id: c.id,
  medId: c.medId,
  day: c.day,
  fromDose: c.fromDose,
  fromPieces: c.fromPerIntake,
  fromPlan: c.fromPlan == null ? const [] : readPlan(c.fromPlan!),
);

Uint8List _blob(Float32List embedding) {
  final bytes = ByteData(embedding.length * 4);
  for (final (i, f) in embedding.indexed) {
    bytes.setFloat32(i * 4, f, Endian.little);
  }
  return bytes.buffer.asUint8List();
}

// kopiert statt View: ein Blob aus SQLite muss nicht auf 4 Bytes ausgerichtet sein
Float32List floats(Uint8List blob) {
  final bytes = ByteData.sublistView(blob);
  return Float32List.fromList([for (var i = 0; i < blob.length ~/ 4; i++) bytes.getFloat32(i * 4, Endian.little)]);
}
