import '../features/therapy/therapy_parts.dart' show therapyOn;
import '../src/rust/api/ask.dart';
import 'db.dart';

// die letzten vier haben noch keine Seite
enum AskPage {
  tasks,
  day,
  history,
  household,
  bath,
  eaten,
  dish,
  dishes,
  mealPlan,
  kcal,
  stash,
  fridge,
  shopping,
  home,
  receipt,
  receipts,
  money,
  meds,
  appts,
  health,
  sleep,
  forms,
  therapy,
  plan,
  safety,
  wardrobe,
  plants,
  gifts,
  journey,
  journeys,
  trips,
  map,
  wake,
  visits,
  tv,
  shelf,
  wishes,
  ideas,
  activities,
  learn,
  weekPlan,
  month,
  settings,
  areas,
  car,
  savings,
  outings,
  makeover,
  prices,
  cabinet,
  energy,
  sky,
}

// id und Tag nur, wo die Seite damit etwas anfängt
typedef AskPlace = ({AskPage page, String? id, String? day});

AskPage pageOf(AskTopic topic) => switch (topic) {
  AskTopic.barber || AskTopic.bath => AskPage.bath,
  AskTopic.tasks || AskTopic.taskNotes => AskPage.tasks,
  AskTopic.rooms => AskPage.household,
  AskTopic.meals => AskPage.eaten,
  AskTopic.mealPlan => AskPage.mealPlan,
  AskTopic.recipes => AskPage.dishes,
  AskTopic.calories => AskPage.kcal,
  AskTopic.stash => AskPage.stash,
  AskTopic.shopping => AskPage.shopping,
  AskTopic.purchases => AskPage.home,
  AskTopic.prices => AskPage.prices,
  AskTopic.shops => AskPage.receipts,
  AskTopic.foodMoney || AskTopic.spending || AskTopic.money => AskPage.money,
  AskTopic.meds || AskTopic.doseChanges || AskTopic.sideEffects => AskPage.meds,
  AskTopic.appointments => AskPage.appts,
  AskTopic.checkups || AskTopic.shots || AskTopic.labs => AskPage.health,
  AskTopic.sleep || AskTopic.sleepPlan => AskPage.sleep,
  AskTopic.anxiety ||
  AskTopic.mood ||
  AskTopic.weight ||
  AskTopic.symptoms ||
  AskTopic.consumption ||
  AskTopic.history => AskPage.history,
  AskTopic.diagnoses || AskTopic.forms => AskPage.forms,
  AskTopic.therapy || AskTopic.situations || AskTopic.diaryCard => AskPage.therapy,
  AskTopic.signs => AskPage.plan,
  AskTopic.safetyPlan => AskPage.safety,
  AskTopic.wardrobe || AskTopic.laundry => AskPage.wardrobe,
  AskTopic.plants => AskPage.plants,
  AskTopic.gifts || AskTopic.birthdays => AskPage.gifts,
  AskTopic.journeys => AskPage.journeys,
  AskTopic.leaving => AskPage.trips,
  AskTopic.map => AskPage.map,
  AskTopic.alarms => AskPage.wake,
  AskTopic.visits => AskPage.visits,
  AskTopic.watched => AskPage.tv,
  AskTopic.wishes => AskPage.wishes,
  AskTopic.ideas => AskPage.ideas,
  AskTopic.activities => AskPage.activities,
  AskTopic.learn => AskPage.learn,
  AskTopic.weekPlan => AskPage.weekPlan,
  AskTopic.month => AskPage.month,
  AskTopic.settings => AskPage.settings,
};

bool topicOn(AskTopic topic, Setting p, {required bool meds}) => switch (topic) {
  AskTopic.barber => true,
  AskTopic.tasks || AskTopic.taskNotes || AskTopic.history || AskTopic.settings || AskTopic.safetyPlan => true,
  AskTopic.rooms => p.householdOn,
  AskTopic.bath => p.bathOn,
  AskTopic.meals || AskTopic.mealPlan || AskTopic.recipes || AskTopic.shopping || AskTopic.purchases => p.foodOn,
  AskTopic.calories => p.foodOn && p.kcalOn,
  AskTopic.stash => p.stashOn,
  AskTopic.prices || AskTopic.shops => p.foodOn && p.receiptsOn,
  AskTopic.foodMoney || AskTopic.spending || AskTopic.money => p.moneyOn,
  AskTopic.meds || AskTopic.doseChanges || AskTopic.sideEffects => meds,
  AskTopic.appointments => p.apptsOn,
  AskTopic.checkups || AskTopic.shots || AskTopic.labs => p.healthOn,
  AskTopic.diagnoses || AskTopic.forms => p.questionnairesOn,
  AskTopic.sleep => p.sleepOn,
  AskTopic.sleepPlan => p.sleepPlanOn,
  AskTopic.anxiety => p.anxietyOn,
  AskTopic.mood => p.moodOn,
  AskTopic.weight => p.bodyOn,
  AskTopic.symptoms => p.symptomsOn,
  AskTopic.consumption => p.consumptionOn,
  AskTopic.therapy => therapyOn(p),
  AskTopic.situations => p.situationsOn,
  AskTopic.diaryCard => p.dbtOn,
  AskTopic.signs => p.signsOn,
  AskTopic.wardrobe || AskTopic.laundry => p.wardrobeOn,
  AskTopic.plants => p.plantsOn,
  AskTopic.gifts || AskTopic.birthdays => p.giftsOn,
  AskTopic.journeys => p.journeyOn || p.tripsOn,
  AskTopic.leaving => p.tripsOn,
  AskTopic.map => p.mapOn,
  AskTopic.alarms => p.wakeOn,
  AskTopic.visits => p.visitOn,
  AskTopic.watched || AskTopic.wishes => p.tvOn,
  AskTopic.ideas => p.ideasOn,
  AskTopic.activities => p.activitiesOn,
  AskTopic.learn => p.learnOn,
  AskTopic.weekPlan => p.weekPlanOn,
  AskTopic.month => p.monthOn,
};

// from ist immer t; day, about, marked und open sind SQL
class AskText {
  const AskText(
    this.table,
    this.column,
    this.topic,
    this.page, {
    this.join = '',
    this.alive = 't.deleted_at IS NULL',
    this.day = 'NULL',
    this.about = 'NULL',
    this.marked = '0',
    this.open = 'NULL',
    this.on,
  });

  final String table;
  final String column;
  final AskTopic topic;
  final AskPage page;
  final String join;
  final String alive;
  final String day;
  // woran der Eintrag hängt, etwa der Titel der Aufgabe zu einer Notiz
  final String about;
  // wahr, wenn schon die Zeile sagt, dass sie heikel ist
  final String marked;
  final String open;
  // wenn der Schalter des Themas nicht reicht
  final bool Function(Setting p)? on;
}

const _ofTask = 'JOIN tasks o ON o.id = t.task_id';
const _taskAlive = 't.deleted_at IS NULL AND o.deleted_at IS NULL';
const _apptKind = "IN ('psychiatry', 'therapy')";

// das Thema ist auch an, wenn nur „Losgehen“ an ist
bool _journeys(Setting p) => p.journeyOn;

// jede Spalte mit eigenem Text; was hier fehlt, steht mit Grund in askSkips
final askTexts = [
  const AskText('tasks', 'title', AskTopic.tasks, AskPage.tasks, marked: 't.homework'),
  const AskText('tasks', 'note', AskTopic.tasks, AskPage.tasks, about: 't.title', marked: 't.homework'),
  const AskText('tasks', 'cue', AskTopic.tasks, AskPage.tasks, about: 't.title', marked: 't.homework'),
  const AskText(
    'subtasks',
    'title',
    AskTopic.tasks,
    AskPage.tasks,
    join: _ofTask,
    alive: _taskAlive,
    about: 'o.title',
    marked: 'o.homework',
  ),
  const AskText(
    'task_notes',
    'note',
    AskTopic.taskNotes,
    AskPage.day,
    join: _ofTask,
    day: 't.day',
    about: 'o.title',
    marked: 'o.homework',
  ),
  const AskText(
    'proofs',
    'note',
    AskTopic.taskNotes,
    AskPage.day,
    join: _ofTask,
    day: 't.local_day',
    about: 'o.title',
    marked: 'o.homework',
  ),
  const AskText('places', 'name', AskTopic.tasks, AskPage.tasks),
  const AskText('milestones', 'reward', AskTopic.settings, AskPage.areas, alive: '1'),
  const AskText('rooms', 'name', AskTopic.rooms, AskPage.household),
  const AskText('bath_steps', 'name', AskTopic.bath, AskPage.bath),
  const AskText('meals', 'name', AskTopic.meals, AskPage.eaten, day: 't.day'),
  const AskText('dishes', 'name', AskTopic.recipes, AskPage.dish, open: 't.id'),
  const AskText('dishes', 'steps', AskTopic.recipes, AskPage.dish, about: 't.name', open: 't.id'),
  const AskText(
    'ingredients',
    'raw',
    AskTopic.recipes,
    AskPage.dish,
    join: 'JOIN dishes o ON o.id = t.dish_id',
    alive: _taskAlive,
    about: 'o.name',
    open: 't.dish_id',
  ),
  const AskText('pots', 'name', AskTopic.calories, AskPage.kcal, day: 't.day'),
  const AskText('groceries', 'name', AskTopic.purchases, AskPage.home),
  const AskText('stash_items', 'name', AskTopic.stash, AskPage.stash, alive: _stashed, day: 't.since_day'),
  const AskText(
    'stash_items',
    'place_name',
    AskTopic.stash,
    AskPage.stash,
    alive: _stashed,
    day: 't.since_day',
    about: 't.name',
  ),
  const AskText('receipts', 'shop', AskTopic.shops, AskPage.receipt, day: 't.day', open: 't.id'),
  const AskText(
    'receipt_lines',
    'raw',
    AskTopic.shops,
    AskPage.receipt,
    join: 'JOIN receipts o ON o.id = t.receipt_id',
    alive: _taskAlive,
    day: 'o.day',
    about: 'o.shop',
    open: 't.receipt_id',
  ),
  const AskText('shops', 'name', AskTopic.shopping, AskPage.shopping),
  const AskText('expenses', 'what', AskTopic.spending, AskPage.money, day: 't.day'),
  const AskText('money_items', 'title', AskTopic.money, AskPage.money),
  AskText('save_goals', 'title', AskTopic.money, AskPage.savings, on: (p) => p.savingsOn),
  AskText('save_goals', 'note', AskTopic.money, AskPage.savings, about: 't.title', on: (p) => p.savingsOn),
  AskText('meters', 'title', AskTopic.money, AskPage.energy, on: (p) => p.energyOn),
  const AskText(
    'appointments',
    'title',
    AskTopic.appointments,
    AskPage.appts,
    day: "date(t.at, 'localtime')",
    marked: 't.kind $_apptKind',
  ),
  const AskText('wake_targets', 'name', AskTopic.alarms, AskPage.wake),
  const AskText('clothes', 'name', AskTopic.wardrobe, AskPage.wardrobe),
  const AskText('clothes', 'color', AskTopic.wardrobe, AskPage.wardrobe, about: 't.name'),
  const AskText('cloth_matches', 'why', AskTopic.wardrobe, AskPage.wardrobe),
  const AskText('plants', 'name', AskTopic.plants, AskPage.plants),
  const AskText('plants', 'species', AskTopic.plants, AskPage.plants, about: 't.name'),
  const AskText('plants', 'place', AskTopic.plants, AskPage.plants, about: 't.name'),
  const AskText(
    'plant_log',
    'note',
    AskTopic.plants,
    AskPage.plants,
    join: 'JOIN plants o ON o.id = t.plant_id',
    alive: _taskAlive,
    day: 't.day',
    about: 'o.name',
  ),
  const AskText('gift_people', 'name', AskTopic.gifts, AskPage.gifts),
  const AskText(
    'gifts',
    'what',
    AskTopic.gifts,
    AskPage.gifts,
    join: 'JOIN gift_people o ON o.id = t.person_id',
    alive: _taskAlive,
    about: 'o.name',
  ),
  const AskText(
    'gifts',
    'note',
    AskTopic.gifts,
    AskPage.gifts,
    join: 'JOIN gift_people o ON o.id = t.person_id',
    alive: _taskAlive,
    about: 'o.name',
  ),
  AskText('journeys', 'place', AskTopic.journeys, AskPage.journey, day: 't.start_day', open: 't.id', on: _journeys),
  AskText('journeys', 'kind', AskTopic.journeys, AskPage.journey, day: 't.start_day', open: 't.id', on: _journeys),
  const AskText('ways', 'name', AskTopic.leaving, AskPage.trips),
  // mit Termin nur eine Kopie, die womöglich einen alten Titel trägt
  const AskText(
    'trips',
    'title',
    AskTopic.leaving,
    AskPage.trips,
    alive: 't.deleted_at IS NULL AND t.appointment_id IS NULL',
    day: "date(t.at, 'localtime')",
  ),
  const AskText('visits', 'who', AskTopic.visits, AskPage.visits, day: "date(t.at, 'localtime')"),
  const AskText(
    'visit_steps',
    'title',
    AskTopic.visits,
    AskPage.visits,
    join: 'JOIN visits o ON o.id = t.visit_id',
    alive: _taskAlive,
    day: 't.day',
    about: 'o.who',
  ),
  const AskText('ideas', 'title', AskTopic.ideas, AskPage.ideas),
  const AskText('activities', 'name', AskTopic.activities, AskPage.activities),
  const AskText('watched', 'title', AskTopic.watched, AskPage.tv, day: 't.day'),
  const AskText('watched', 'series', AskTopic.watched, AskPage.tv, day: 't.day', about: 't.title'),
  const AskText('wishes', 'title', AskTopic.wishes, AskPage.wishes),
  const AskText('film_marks', 'title', AskTopic.watched, AskPage.shelf),
  const AskText('topics', 'name', AskTopic.learn, AskPage.learn),
  const AskText('morsels', 'title', AskTopic.learn, AskPage.learn, alive: _read, day: 't.read_day'),
  const AskText('morsels', 'short', AskTopic.learn, AskPage.learn, alive: _read, day: 't.read_day', about: 't.title'),
  const AskText('morsels', 'body', AskTopic.learn, AskPage.learn, alive: _read, day: 't.read_day', about: 't.title'),
  const AskText('month_photos', 'caption', AskTopic.month, AskPage.month, day: 't.day'),
  AskText('cars', 'title', AskTopic.leaving, AskPage.car, on: (p) => p.carOn),
  AskText('car_log', 'what', AskTopic.leaving, AskPage.car, day: 't.day', on: (p) => p.carOn),
  AskText('outings', 'title', AskTopic.journeys, AskPage.outings, day: 't.day', on: (p) => p.outingsOn),
  AskText(
    'outings',
    'words',
    AskTopic.journeys,
    AskPage.outings,
    day: 't.day',
    about: 't.title',
    on: (p) => p.outingsOn,
  ),
  AskText('makeovers', 'own_wish', AskTopic.rooms, AskPage.makeover, day: 't.day', on: (p) => p.makeoverOn),
  AskText('makeover_ideas', 'title', AskTopic.rooms, AskPage.makeover, on: (p) => p.makeoverOn),
  AskText('makeover_ideas', 'effect', AskTopic.rooms, AskPage.makeover, about: 't.title', on: (p) => p.makeoverOn),
  // ab hier nur auf „Dort auch suchen“; Medikamente ohne deleted_at, abgesetzte stehen weiter auf ihrer Seite
  const AskText('meds', 'name', AskTopic.meds, AskPage.meds, alive: '1'),
  const AskText('side_effects', 'what', AskTopic.sideEffects, AskPage.meds, day: 't.day'),
  const AskText('checkups', 'title', AskTopic.checkups, AskPage.health, alive: '1', day: 't.last_day'),
  const AskText('shots', 'name', AskTopic.shots, AskPage.health, alive: '1', day: 't.day'),
  const AskText('findings', 'title', AskTopic.checkups, AskPage.health, alive: '1', day: 't.day'),
  const AskText('findings', 'place', AskTopic.checkups, AskPage.health, alive: '1', day: 't.day', about: 't.title'),
  const AskText('findings', 'note', AskTopic.checkups, AskPage.health, alive: '1', day: 't.day', about: 't.title'),
  const AskText('lab_reports', 'lab', AskTopic.labs, AskPage.health, alive: '1', day: 't.day'),
  const AskText('lab_reports', 'note', AskTopic.labs, AskPage.health, alive: '1', day: 't.day'),
  const AskText(
    'lab_values',
    'name',
    AskTopic.labs,
    AskPage.health,
    join: 'JOIN lab_reports o ON o.id = t.report_id',
    alive: '1',
    day: 'o.day',
  ),
  AskText('cabinet_items', 'name', AskTopic.meds, AskPage.cabinet, on: (p) => p.cabinetOn),
  const AskText('moods', 'word', AskTopic.mood, AskPage.day, day: 't.day'),
  const AskText('anxiety_log', '"trigger"', AskTopic.anxiety, AskPage.day, day: 't.day'),
  const AskText('anxiety_log', 'helped', AskTopic.anxiety, AskPage.day, day: 't.day'),
  const AskText('diagnoses', 'label', AskTopic.diagnoses, AskPage.forms),
  const AskText('appointment_notes', 'body', AskTopic.therapy, AskPage.therapy, day: "date(t.done_at, 'localtime')"),
  const AskText(
    'session_reviews',
    'takeaway',
    AskTopic.therapy,
    AskPage.therapy,
    join: 'JOIN appointments o ON o.id = t.appointment_id',
    alive: _taskAlive,
    day: "date(o.at, 'localtime')",
  ),
  const AskText('situations', 'situation', AskTopic.situations, AskPage.therapy, day: 't.day'),
  const AskText('situations', 'feeling', AskTopic.situations, AskPage.therapy, day: 't.day', about: 't.situation'),
  const AskText('situations', 'thought', AskTopic.situations, AskPage.therapy, day: 't.day', about: 't.situation'),
  const AskText('situations', 'behavior', AskTopic.situations, AskPage.therapy, day: 't.day', about: 't.situation'),
  const AskText('skills', 'name', AskTopic.diaryCard, AskPage.therapy),
  const AskText('diary_fields', 'label', AskTopic.diaryCard, AskPage.therapy),
  const AskText('signs', 'label', AskTopic.signs, AskPage.plan),
  const AskText('plan_items', 'body', AskTopic.safetyPlan, AskPage.safety),
];

const _stashed = 't.deleted_at IS NULL AND t."left" > 0';
const _read = 't.deleted_at IS NULL AND t.read_day IS NOT NULL';

// Spalten ohne eigenen Text, nach Grund; * steht für einen beliebigen Anfang
const askSkips = {
  'Schlüssel und Tage': '*.id *_id *.day *_day',
  'Einstellungen, keine Einträge':
      'settings.time_zone settings.reminder_level settings.theme_mode settings.read_calendar_ids '
      'settings.cal_keywords settings.questionnaires settings.region settings.formula settings.week_load '
      'settings.barber_asked settings.barber_quiet settings.office settings.film_never settings.hut_name '
      'settings.dog_name settings.food_never settings.energy_task',
  'Puls, Sauerstoff und Training stehen nur auf ihrer Seite': 'workouts.kind',
  'Medikamente: eine Dosis ohne Namen beantwortet nichts, der Name wird durchsucht':
      'meds.dose dose_changes.from_dose dose_changes.to_dose dose_changes.from_plan dose_changes.to_plan '
      'med_slots.slots med_slots.pieces',
  'Blutwerte: eine Zahl ohne Namen beantwortet nichts, der Name wird durchsucht':
      'lab_values.raw lab_values.sign lab_values.unit lab_values.ref_low lab_values.ref_high',
  'Hausapotheke: ein Ort ohne Namen beantwortet nichts, der Name wird durchsucht': 'cabinet_items.place_name',
  'Fragebögen und Tagebuchkarte: Antworten als Zahlen':
      'questionnaire_answers.answers diary_cards.values diary_cards.acted diary_cards.skills',
  'Listen als JSON':
      'dishes.timing pots.parts sleep_programs.rules sleep_programs.quiet cars.quiet cars.tasks '
      'money_items.cancel_tasks balances.open_dues balances.early_dues ways.items ways.roads ways.place trips.items '
      'cloth_matches.pieces plants.from_photo findings.photos shops.aisles walks.line sign_notes.sign_ids '
      'journeys.packing journeys.leaving journeys.med_pieces morsels.sources wishes.seasons film_marks.genres '
      'cook_days.picks cook_runs.done cook_runs.waits makeovers.wishes makeovers.keep makeover_ideas.steps '
      'makeover_ideas.have makeover_ideas.buys fridge_rounds.here fridge_rounds.ideas pair_items.base '
      'pair_items.mine energy_deals.advances',
  'Zu zweit: ein Name ohne Eintrag beantwortet nichts': 'pairs.label',
  'Prospekte: fremder Text, nur für die Einkaufsliste':
      'flyers.shop flyers.shop_key flyer_offers.raw flyer_offers.brand flyer_offers.name flyer_offers.also '
      'flyer_offers.per flyer_offers.unit flyer_offers.trust flyer_offers.from_weekday flyer_names.name_key',
  'Fotos und Adressen im Netz':
      'wake_refs.thumb_path dishes.source_url clothes.photo clothes.label_photo plants.photo plant_log.photo '
      'month_photos.path proofs.photo save_goals.link save_goals.photo makeovers.photo makeovers.after_photo',
  'Telefonnummern bleiben in der Hilfe': 'plan_items.phone',
  'Vorgegeben, nicht selbst geschrieben':
      'tasks.area tasks.repeat_kind tasks.proof_mode tasks.reminder_level task_rules.repeat_kind '
      'completions.proof_type token_events.kind sleep.source consumption.kind symptoms.kind appointments.kind '
      'diary_fields.kind dishes.effort groceries.kind groceries.source groceries.aisle ingredients.unit '
      'stash_items.kind stash_items.place meals.share_kind shopping.unit shopping.origin plan_items.stage '
      'plan_items.kind cars.fuel cars.inspection money_items.flow money_items.term_end money_items.notice_unit '
      'money_items.keep_until gift_people.quiet_until gifts.state gifts.occasion ideas.kind clothes.part '
      'clothes.tone clothes.care clothes_log.what plants.light plants.water plant_log.what '
      'checkups.quiet_until receipt_lines.kind grocery_marks.kind shop_ticks.aisle visits.serve signs.kind '
      'sign_notes.answer journeys.feel bath_steps.part bath_rounds.length wishes.kind proofs.kind film_marks.kind '
      'save_goals.state save_steps.way car_log.kind climb_picks.peak hut_picks.part cook_days.state outings.spot '
      'outings.kind outings.country outings.size outings.food outings.small_spot outing_marks.spot '
      'outing_marks.mark outing_marks.title outing_marks.shown_on makeovers.kind makeover_ideas.state pairs.state '
      'cabinet_items.kind cabinet_items.place cabinet_items.expires meters.kind meters.purpose meters.unit '
      'meter_readings.mark',
  'Technik':
      'subtasks.done_period completions.time_zone walks.zone completions.proof_data meds.restart_of area_switches.area '
      'hints_dismissed.what wake_refs.model wake_log.how diagnoses.key diagnoses.icd groceries.source_key '
      'ingredients.name barcodes.ean barcodes.pack_unit checkups.preset receipts.shop_key receipts.number '
      'receipt_names.shop_key receipt_names.raw_key receipt_drafts.cuts receipt_drafts.answer receipt_drafts.picks '
      'shop_ticks.visit topics.starter month_skips.month month_skips.key focus_runs.step_period sync_state.phase '
      'sync_state.email sync_state.epoch sync_state.asked_epoch sync_state.spared sync_state.last_error outbox.tbl '
      'outbox.row_key pair_items.their_buy',
};
