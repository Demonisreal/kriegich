import '../../data/ask_texts.dart';
import '../../src/rust/api/ask.dart';
import '../../symbols.dart';
import '../history/labels.dart';
import '../household/rooms.dart' show householdHeading;
import '../money/amounts.dart' show nearDay;
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart';

const askHeading = 'Frag Kriegich';
const askOff = 'Aus heißt: keine Fragen an deine Einträge. Die Einträge selbst bleiben.';
const askState = 'Such in deinen Einträgen';
const askLine = 'Deine Frage bleibt auf dem Handy';
const askHint = 'Was möchtest du wissen?';
const helpKnob = 'Geht es dir nicht gut? Hilfe';
const nothingFound = 'Dazu habe ich nichts gefunden.';
const nothingAtAll =
    'Das habe ich nicht verstanden und auch nichts gefunden. Versuch es mit einem Wort, zum Beispiel „Lasagne“.';
const notUnderstood = 'Die Frage verstehe ich nicht. Hier kommen deine Wörter vor:';
const leftOut = 'In Gesundheit und Therapie habe ich nicht gesucht.';
const noAdvice = 'Das kann ich dir nicht beantworten. Ich kann nur nachsehen, was du eingetragen hast.';

String areaName(AskTopic topic) => switch (topic) {
  AskTopic.barber || AskTopic.bath => 'Bad',
  AskTopic.tasks => 'Aufgaben',
  AskTopic.taskNotes => 'Notizen',
  AskTopic.rooms => householdHeading,
  AskTopic.meals => 'Essen',
  AskTopic.mealPlan => 'Essensplan',
  AskTopic.recipes => 'Gerichte',
  AskTopic.calories => 'Kalorien',
  AskTopic.stash => 'Vorrat',
  AskTopic.shopping => 'Einkaufsliste',
  AskTopic.purchases => 'Einkäufe',
  AskTopic.prices || AskTopic.shops => 'Kassenbons',
  AskTopic.foodMoney || AskTopic.spending || AskTopic.money => 'Geld',
  AskTopic.meds || AskTopic.doseChanges => 'Medikamente',
  AskTopic.sideEffects => 'Nebenwirkungen',
  AskTopic.appointments => apptsHeading,
  AskTopic.checkups || AskTopic.shots || AskTopic.labs => 'Gesundheitsakte',
  AskTopic.diagnoses => 'Diagnosen',
  AskTopic.sleep => 'Schlaf',
  AskTopic.sleepPlan => 'Schlafprogramm',
  AskTopic.anxiety => 'Angst-Protokoll',
  AskTopic.mood => 'Stimmung',
  AskTopic.weight => bodyHeading,
  AskTopic.symptoms => symptomsHeading,
  AskTopic.consumption => consumptionHeading,
  AskTopic.forms => 'Fragebögen',
  AskTopic.therapy => 'Therapie',
  AskTopic.situations => situationsHeading,
  AskTopic.diaryCard => dbtName,
  AskTopic.signs => 'Mein Plan',
  AskTopic.safetyPlan => 'Sicherheitsplan',
  AskTopic.wardrobe || AskTopic.laundry => 'Kleiderschrank',
  AskTopic.plants => 'Pflanzen',
  AskTopic.gifts || AskTopic.birthdays => 'Geschenke',
  AskTopic.journeys => 'Wegfahren',
  AskTopic.leaving => 'Losgehen',
  AskTopic.map => 'Deine Wege',
  AskTopic.alarms => 'Wecker',
  AskTopic.visits => 'Besuch',
  AskTopic.watched => 'Heute Abend',
  AskTopic.wishes => 'Film wünschen',
  AskTopic.ideas => 'Ideen für heute',
  AskTopic.activities => activitiesHeading,
  AskTopic.learn => 'Etwas Neues',
  AskTopic.weekPlan => 'Woche planen',
  AskTopic.month => 'Dein Monat',
  AskTopic.history => 'Verlauf',
  AskTopic.settings => 'Einstellungen',
};

const _several = {
  AskTopic.tasks,
  AskTopic.taskNotes,
  AskTopic.recipes,
  AskTopic.calories,
  AskTopic.purchases,
  AskTopic.prices,
  AskTopic.shops,
  AskTopic.meds,
  AskTopic.doseChanges,
  AskTopic.sideEffects,
  AskTopic.appointments,
  AskTopic.diagnoses,
  AskTopic.weight,
  AskTopic.symptoms,
  AskTopic.forms,
  AskTopic.situations,
  AskTopic.diaryCard,
  AskTopic.plants,
  AskTopic.gifts,
  AskTopic.birthdays,
  AskTopic.ideas,
  AskTopic.activities,
  AskTopic.map,
  AskTopic.settings,
};

// der Name des Schalters, nicht der Seite
String offText(AskTopic topic) {
  final area = switch (topic) {
    AskTopic.mealPlan || AskTopic.recipes || AskTopic.shopping || AskTopic.purchases => AskTopic.meals,
    AskTopic.diagnoses => AskTopic.forms,
    AskTopic.wishes => AskTopic.watched,
    _ => topic,
  };
  return '${areaName(area)} ${_several.contains(area) ? 'sind' : 'ist'} gerade aus.';
}

String pageName(AskPage page) => switch (page) {
  AskPage.tasks => 'Aufgaben',
  AskPage.day || AskPage.history => 'Verlauf',
  AskPage.household => householdHeading,
  AskPage.bath => 'Bad',
  AskPage.eaten => 'Früher gegessen',
  AskPage.dish || AskPage.dishes => 'Gerichte',
  AskPage.mealPlan => 'Essensplan',
  AskPage.kcal => 'Kalorien',
  AskPage.stash => 'Vorrat',
  AskPage.fridge => 'Kühlschrank auf',
  AskPage.shopping => 'Einkaufsliste',
  AskPage.home => 'Zuhause',
  AskPage.receipt || AskPage.receipts => 'Alte Bons',
  AskPage.money => 'Geld',
  AskPage.meds => 'Medikamente',
  AskPage.appts => apptsHeading,
  AskPage.health => 'Gesundheitsakte',
  AskPage.sleep => 'Schlaf',
  AskPage.forms => 'Fragebögen',
  AskPage.therapy => 'Therapie',
  AskPage.plan => 'Mein Plan',
  AskPage.safety => 'Sicherheitsplan',
  AskPage.wardrobe => 'Kleiderschrank',
  AskPage.plants => 'Pflanzen',
  AskPage.gifts => 'Geschenke',
  AskPage.journey || AskPage.journeys => 'Wegfahren',
  AskPage.trips => 'Losgehen',
  AskPage.map => 'Deine Wege',
  AskPage.wake => 'Wecker',
  AskPage.visits => 'Besuch',
  AskPage.tv => 'Heute Abend',
  AskPage.shelf => 'Filmregal',
  AskPage.wishes => 'Etwas wünschen',
  AskPage.ideas => 'Ideen für heute',
  AskPage.activities => activitiesHeading,
  AskPage.learn => 'Etwas Neues',
  AskPage.weekPlan => 'Woche planen',
  AskPage.month => 'Dein Monat',
  AskPage.settings => 'Einstellungen',
  AskPage.areas => 'Bereiche',
  AskPage.car => 'Auto',
  AskPage.savings => 'Sparen',
  AskPage.outings => 'Ausflüge',
  AskPage.makeover => 'Zimmer',
  AskPage.prices => 'Preise',
  AskPage.cabinet => 'Hausapotheke',
  AskPage.energy => 'Strom und Heizung',
  AskPage.sky => 'Himmel',
};

// diese Seiten haben kein eigenes Thema, sonst stünde bei einem Sparwunsch „Geld“
String sourceName(AskText source) => switch (source.page) {
  AskPage.shelf ||
  AskPage.car ||
  AskPage.savings ||
  AskPage.energy ||
  AskPage.cabinet ||
  AskPage.outings ||
  AskPage.makeover => pageName(source.page),
  _ => areaName(source.topic),
};

Sym areaSym(AskTopic topic) => switch (topic) {
  AskTopic.barber || AskTopic.bath => Sym.shower,
  AskTopic.tasks || AskTopic.taskNotes => Sym.tasks,
  AskTopic.rooms => Sym.house,
  AskTopic.meals || AskTopic.mealPlan || AskTopic.calories => Sym.cutlery,
  AskTopic.recipes => Sym.pot,
  AskTopic.stash => Sym.fridge,
  AskTopic.shopping || AskTopic.purchases => Sym.cart,
  AskTopic.prices || AskTopic.shops || AskTopic.foodMoney || AskTopic.spending || AskTopic.money => Sym.bill,
  AskTopic.meds || AskTopic.doseChanges || AskTopic.sideEffects => Sym.pill,
  AskTopic.appointments => Sym.appt,
  AskTopic.checkups || AskTopic.shots || AskTopic.labs => Sym.doctor,
  AskTopic.sleep || AskTopic.sleepPlan => Sym.bed,
  AskTopic.anxiety ||
  AskTopic.mood ||
  AskTopic.weight ||
  AskTopic.symptoms ||
  AskTopic.consumption ||
  AskTopic.history => Sym.history,
  AskTopic.diagnoses || AskTopic.forms => Sym.form,
  AskTopic.therapy || AskTopic.situations || AskTopic.diaryCard => Sym.therapy,
  AskTopic.signs || AskTopic.safetyPlan => Sym.plan,
  AskTopic.wardrobe || AskTopic.laundry => Sym.hanger,
  AskTopic.plants => Sym.plant,
  AskTopic.gifts || AskTopic.birthdays => Sym.gift,
  AskTopic.journeys => Sym.suitcase,
  AskTopic.leaving => Sym.door,
  AskTopic.map => Sym.way,
  AskTopic.alarms => Sym.wake,
  AskTopic.visits => Sym.people,
  AskTopic.watched => Sym.screen,
  AskTopic.wishes => Sym.films,
  AskTopic.ideas => Sym.bulb,
  AskTopic.activities => Sym.sun,
  AskTopic.learn => Sym.book,
  AskTopic.weekPlan => Sym.week,
  AskTopic.month => Sym.album,
  AskTopic.settings => Sym.gear,
};

String weekdayText(String day, String today) => '${weekdayOf(day)}, ${nearDay(day, today)}';

String agoText(int days) => switch (days) {
  0 => 'heute',
  1 => 'gestern',
  _ => 'vor $days\u00a0Tagen',
};

// ein laufender Monat hört heute auf und heißt trotzdem so
String spanText(AskSpan span, String today) {
  final (from, to) = (span.from, span.to);
  if (from == to) {
    return switch (daysFrom(from, today)) {
      0 => 'heute',
      1 => 'gestern',
      _ => 'am ${nearDay(from, today)}',
    };
  }
  final year = from.substring(0, 4);
  final other = year == today.substring(0, 4) ? '' : ' $year';
  final done = to == today || nextDay(to).endsWith('-01');
  if (done && from.endsWith('-01') && from.substring(0, 7) == to.substring(0, 7)) {
    return 'im ${monthNames[int.parse(from.substring(5, 7)) - 1]}$other';
  }
  if (from.endsWith('-01-01') && to.startsWith(year) && (to == today || to.endsWith('-12-31'))) return 'im Jahr $year';
  return daysText(from, to, today);
}

String daysText(String from, String to, String today) => from.substring(0, 7) == to.substring(0, 7)
    ? 'vom ${int.parse(from.substring(8))}. bis ${nearDay(to, today)}'
    : 'vom ${dayAndMonth(from)} bis ${nearDay(to, today)}';

String capital(String text) => text[0].toUpperCase() + text.substring(1);

String wordFor(Asked ask) => switch ((ask.topic, ask.want)) {
  (AskTopic.meals, _) => 'gegessen',
  (AskTopic.purchases, _) => 'gekauft',
  (AskTopic.tasks, _) => 'abgehakt',
  (AskTopic.plants, _) => 'gegossen',
  (AskTopic.journeys, _) => 'unterwegs',
  (AskTopic.meds, AskWant.stock) => 'Bestand',
  (AskTopic.meds, _) => 'eingenommen',
  (final topic, _) => areaName(topic),
};
