import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/ask_texts.dart' show AskPage, AskPlace;
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../lock/unlocker.dart';
import '../../notify/notifier.dart';
import '../../recipe/recipe_site.dart' show WebRecipes;
import '../../src/rust/api/questionnaire.dart';
import '../../symbols.dart';
import '../../sync/account.dart';
import '../../theme.dart';
import '../../update/update_run.dart';
import '../../wake/wake.dart';
import '../../watch/daily.dart';
import '../../watch/watch.dart';
import '../../jam/jam.dart';
import '../../weather/weather.dart';
import '../ask/ask_labels.dart' show askHeading, askState;
import '../ask/ask_screen.dart';
import '../bath/bath_device.dart' show PhoneBath;
import '../bath/bath_screen.dart';
import '../cabinet/cabinet.dart' show cabinetHeading, cabinetStatus;
import '../cabinet/cabinet_screen.dart';
import '../energy/energy.dart' show energyHeading, energyStatus;
import '../energy/energy_screen.dart';
import '../sky/sky.dart' show skyHeading, skyStatus;
import '../sky/sky_screen.dart';
import '../car/car.dart' show carHeading, carStatus;
import '../car/car_screen.dart';
import '../climb/climb.dart' show climbHeading, climbStatus;
import '../climb/climb_screen.dart';
import '../food/dish_screen.dart';
import '../food/dishes_screen.dart';
import '../food/earlier_screen.dart';
import '../food/in_shop.dart' show shopStatus, shoppingHeading;
import '../food/kcal_screen.dart';
import '../food/plan_screen.dart' as food show PlanScreen;
import '../food/shopping_screen.dart';
import '../fridge/fridge.dart' show fridgeHeading, fridgeStatus;
import '../fridge/fridge_screen.dart';
import '../gifts/gifts.dart' show giftsHeading, giftsStatus;
import '../gifts/gifts_screen.dart';
import '../health/health.dart' show healthHeading, healthStatus;
import '../health/health_screen.dart';
import '../help/help_screen.dart';
import '../help/plan_screen.dart' show PlanScreen;
import '../history/activities_screen.dart';
import '../history/appointments_screen.dart';
import '../history/day_screen.dart';
import '../history/evening_check.dart';
import '../history/history_screen.dart';
import '../history/labels.dart' show sleepHeading;
import '../hut/hut.dart' show hutHeading;
import '../hut/hut_screen.dart';
import '../household/household_screen.dart';
import '../ideas/ideas.dart' show ideasHeading, ideasStatus;
import '../ideas/ideas_screen.dart';
import '../journey/journey.dart' show journeyStatus, journeysHeading;
import '../journey/journey_screen.dart';
import '../journey/journeys_screen.dart';
import '../learn/learn_screen.dart';
import '../makeover/makeover.dart' show makeoverHeading, makeoverStatus;
import '../makeover/makeover_screen.dart';
import '../map/map_screen.dart' show openMap;
import '../map/ways.dart' show Ways, mapHeading, mapStatus;
import '../meds/as_needed.dart' show needHeading;
import '../meds/meds_screen.dart';
import '../money/money.dart' show moneyHeading, moneyStatus;
import '../money/money_screen.dart';
import '../month/month_screen.dart';
import '../month/photo_pick.dart';
import '../outing/outing.dart' show outingHeading, outingStatus;
import '../outing/outing_screen.dart';
import '../pair/pair.dart' show pairHeading, pairStatus;
import '../pair/pair_scope.dart';
import '../pair/pair_screen.dart';
import '../plants/plants.dart' show plantsHeading, plantsStatus;
import '../plants/plants_screen.dart';
import '../prices/prices.dart' show pricesHeading, pricesStatus;
import '../prices/prices_screen.dart';
import '../pulse/labels.dart' show moveHeading, moveStatus;
import '../pulse/pulse_screen.dart';
import '../purchases/home_screen.dart';
import '../purchases/receipt_screen.dart';
import '../purchases/receipts_screen.dart';
import '../restore/restorer.dart';
import '../savings/savings.dart' show savingsHeading, savingsStatus;
import '../savings/savings_screen.dart';
import '../settings/areas_screen.dart';
import '../settings/missing.dart';
import '../settings/settings_screen.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/section_card.dart' show groupHeading;
import '../signs/my_plan_screen.dart' show MyPlanScreen;
import '../signs/signs.dart' show myPlan, planStatus;
import '../sleep/sleep_screen.dart';
import '../stash/stash.dart' show stashHeading, stashStatus;
import '../stash/stash_screen.dart';
import '../tasks/all_tasks_screen.dart';
import '../tasks/labels.dart';
import '../therapy/boegen_screen.dart';
import '../therapy/questionnaires.dart';
import '../therapy/therapy_parts.dart' show therapyOn;
import '../therapy/therapy_screen.dart';
import '../today/today.dart';
import '../trips/trips.dart' show tripStatus, tripsHeading;
import '../trips/trips_screen.dart';
import '../tv/shelf_screen.dart';
import '../tv/tv.dart' show shelfHeading, shelfStatus, tvHeading, tvStatus;
import '../tv/tv_screen.dart';
import '../tv/wish_screen.dart';
import '../visit/visit.dart' show visitHeading, visitStatus;
import '../visit/visits_screen.dart';
import '../wake/tones_screen.dart' show ToneShelf, TonesScreen;
import '../wall/wall_screen.dart';
import '../wardrobe/wardrobe.dart' show DaySky, wardrobeHeading, wardrobeStatus;
import '../wardrobe/wardrobe_screen.dart';
import '../week_plan/week_plan.dart' show weekPlanHeading, weekStatus;
import '../week_plan/week_plan_screen.dart';
import 'tile.dart';

class MoreScreen extends StatefulWidget {
  const MoreScreen({
    super.key,
    required this.db,
    required this.live,
    required this.notifier,
    required this.calendars,
    required this.unlocker,
    required this.selected,
    required this.waker,
    this.vision,
    this.arm,
    this.jams,
    required this.onWake,
    this.onNewAlarm,
    required this.onBack,
    this.updates,
    this.restorer,
    this.weather,
    this.watch,
    this.daily,
    this.ways,
    this.account,
    this.now = DateTime.now,
    this.boegen = loadQuestionnaires,
  });

  final AppDb db;
  final ValueListenable<Today?> live;
  final Notifier notifier;
  final Calendars calendars;
  final Unlocker unlocker;
  final bool selected;
  final Waker waker;
  final Vision? vision;
  final Future<bool> Function()? arm;
  final Jams? jams;
  // wechselt in der Leiste zu „Wecker“
  final VoidCallback onWake;
  // öffnet den Editor für einen neuen Wecker mit dieser Uhrzeit
  final ValueChanged<int>? onNewAlarm;
  final VoidCallback onBack;
  final UpdateRun? updates;
  final Restorer? restorer;
  final Weather? weather;
  final Watch? watch;
  final Daily? daily;
  final Ways? ways;
  final Account? account;
  final DateTime Function() now;
  final LoadBoegen boegen;

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

// was eine Kachel zeigt; due nur, wenn Heute dasselbe gerade vorschlägt
typedef _Status = ({String text, bool due});

class _MoreScreenState extends State<MoreScreen> {
  _Status? _meds;
  _Status? _forms;
  // beides fehlt, bis es an ist; Fragebögen auch dann, wenn keiner beiliegt
  late var _formsOn = widget.live.value?.questionnairePicks.isNotEmpty ?? false;
  late var _planOn = widget.live.value?.prefs.signsOn ?? false;
  _Status? _check;
  _Status? _therapy;
  _Status? _trips;
  _Status? _outing;
  _Status? _sleep;
  String? _move;
  _Status? _money;
  _Status? _savings;
  String? _cabinet;
  String? _energy;
  String? _night;
  _Status? _ideas;
  _Status? _gifts;
  _Status? _car;
  _Status? _wardrobe;
  _Status? _plants;
  _Status? _health;
  String? _stash;
  String? _fridge;
  String? _shop;
  String? _mate;
  String? _prices;
  _Status? _week;
  _Status? _visits;
  _Status? _plan;
  _Status? _journeys;
  _Status? _bath;
  _Status? _learn;
  _Status? _month;
  String? _tv;
  String? _films;
  String? _makeover;
  String? _map;
  String? _climb;
  String? _hut;
  // die laufende Aufnahme beim letzten Hinsehen
  String? _walk;
  // gleich aus dem Stand von Heute, sonst schöbe sich die Kachel erst nach dem Laden dazwischen
  late var _therapyOn = switch (widget.live.value) {
    null => false,
    final today => therapyOn(today.prefs),
  };
  String? _appt;
  String? _activities;
  String? _ask;
  String? _setup;
  var _checking = false;
  var _loads = 0;
  String? _day;
  late final StreamSubscription<void> _changes;
  late final StreamSubscription<void> _entries;
  StreamSubscription<void>? _jams;
  late final AppLifecycleListener _life;

  // überlebt die Seite wie im Wecker, kopierte Lieder kommen auch danach noch an
  late final _bathSongs = ToneShelf(widget.waker, db);

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.changes.listen((_) => _loadShown());
    _entries = db.entries.listen((_) => _loadShown());
    _jams = widget.jams?.changes.listen((_) => _loadShown());
    _walk = widget.ways?.running;
    widget.ways?.addListener(_walked);
    _day = widget.live.value?.day;
    widget.live.addListener(_newDay);
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void didUpdateWidget(MoreScreen old) {
    super.didUpdateWidget(old);
    if (widget.selected && !old.selected) _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _entries.cancel();
    _jams?.cancel();
    widget.ways?.removeListener(_walked);
    widget.live.removeListener(_newDay);
    _life.dispose();
    super.dispose();
  }

  void _loadShown() {
    if (widget.selected) _load();
  }

  // eine Aufnahme kann enden, ohne dass eine Zeile entsteht
  void _walked() {
    final running = widget.ways?.running;
    if (running == _walk) return;
    _walk = running;
    _loadShown();
  }

  // um 04:00 lädt Heute von selbst, alle anderen hängen sich daran
  void _newDay() {
    final day = widget.live.value?.day;
    if (day == _day) return;
    _day = day;
    _loadShown();
  }

  // scheitert das Laden, bleiben die Kacheln stehen, dahinter liegen Hilfe und Updates
  Future<void> _load() async {
    final mine = ++_loads;
    final day = await db.today();
    final Today today;
    final List<Bogen> boegen;
    try {
      today = await loadToday(db, day, now: widget.now, boegen: widget.boegen);
      boegen = today.questionnairesOn ? await widget.boegen() : const [];
    } catch (e) {
      logCause('Mehr nicht geladen', e);
      return;
    }
    final prefs = today.prefs;
    final medsOn = await db.medsOn(day);
    final meds = medsOn ? await db.liveMeds() : const <Med>[];
    final entered = await db.dayEntered(day);
    final appt = prefs.apptsOn ? await db.currentAppointment(day, prefs.dayStartMin) : null;
    final missing =
        await remindersMissing(widget.notifier) ??
        await calendarMissing(widget.calendars, prefs) ??
        await wakeMissing(db, prefs, widget.notifier, widget.waker) ??
        watchMissing(widget.watch);
    final jams = await widget.jams?.stands() ?? const {};
    final trips = await _own(tripStatus(db, day, now: widget.now(), jams: jams));
    final outing = await _own(outingStatus(db, widget.now(), weather: widget.weather));
    final sleep = await _own(sleepStatus(db, now: widget.now()));
    final move = await _own(moveStatus(db, now: widget.now()));
    final money = await _own(moneyStatus(db, now: widget.now()));
    final savings = await _own(savingsStatus(db).then((text) => (text: text, due: false)));
    final ideas = await _own(ideasStatus(db));
    final gifts = await _own(giftsStatus(db));
    final car = await _own(carStatus(db, now: widget.now()));
    final wardrobe = await _own(wardrobeStatus(db, sky: _sky(day)));
    final plants = await _own(plantsStatus(db, day));
    final health = await healthStatus(db, day);
    final stash = await _own(stashStatus(db));
    final fridge = await _own(fridgeStatus(db));
    final shop = await _own(shopStatus(db));
    final prices = await _own(pricesStatus(db));
    final week = await _own(weekStatus(db).then((text) => (text: text, due: today.weekAsk)));
    final visits = await _own(visitStatus(db, widget.now()).then((text) => (text: text, due: false)));
    final plan = await _own(planStatus(db, day).then((text) => (text: text, due: false)));
    final journeys = await _own(journeyStatus(db, now: widget.now()));
    final bath = await _own(bathStatus(db, day));
    final learn = await _own(learnStatus(db, day, today));
    final month = await _own(monthStatus(db, day));
    final tv = await _own(tvStatus(db));
    final films = await _own(shelfStatus(db));
    final makeover = await _own(makeoverStatus(db));
    final map = switch (widget.ways) {
      null => null,
      final ways => await _own(mapStatus(db, ways.walker)),
    };
    final climb = await _own(climbStatus(db, widget.now()));
    final hut = await _own(hutStatus(db));
    final mate = await _own(pairStatus(db));
    final cabinet = await _own(cabinetStatus(db));
    final energy = await _own(energyStatus(db, now: widget.now()));
    final night = await _own(skyStatus(db, weather: widget.weather, now: widget.now()));
    if (!mounted || mine != _loads) return;
    setState(() {
      _meds = _medStatus(today, on: medsOn, meds: meds);
      _forms = _formStatus(today, boegen);
      _formsOn = boegen.isNotEmpty;
      _planOn = prefs.signsOn;
      _check = _checkStatus(today, entered: entered);
      _therapyOn = therapyOn(prefs);
      _therapy = _therapyStatus(today);
      _trips = trips;
      _outing = outing;
      _sleep = sleep;
      _move = move;
      _money = money;
      _savings = savings;
      _ideas = ideas;
      _gifts = gifts;
      _car = car;
      _wardrobe = wardrobe;
      _plants = plants;
      _health = health;
      _stash = stash;
      _fridge = fridge;
      _shop = shop;
      _mate = mate;
      _cabinet = cabinet;
      _energy = energy;
      _night = night;
      _prices = prices;
      _week = week;
      _visits = visits;
      _plan = plan;
      _journeys = journeys;
      _bath = bath;
      _learn = learn;
      _month = month;
      _tv = tv;
      _films = films;
      _makeover = makeover;
      _map = map;
      _climb = climb;
      _hut = hut;
      _appt = !prefs.apptsOn
          ? 'Aus'
          : appt == null
          ? 'Keine geplant'
          : '${_when(appt.at, day)}, ${appt.title}';
      _ask = prefs.askOn ? askState : 'Aus';
      _activities = prefs.activitiesOn ? 'Was dir guttut' : 'Aus';
      _setup = missing ?? 'Alles eingerichtet';
    });
  }

  // scheitert ein Bereich, stimmt der Rest trotzdem
  Future<T?> _own<T>(Future<T> status) async {
    try {
      return await status;
    } catch (e) {
      logCause('Kachel nicht geladen', e);
      return null;
    }
  }

  DaySky? _sky(String day) => switch (widget.weather?.dayWeather(day)) {
    null => null,
    final d => (max: d.max, min: d.min, rain: d.rain),
  };

  _Status _medStatus(Today today, {required bool on, required List<Med> meds}) {
    if (!on) return (text: 'Aus', due: false);
    if (meds.isEmpty) return (text: 'Noch keine', due: false);
    final low = today.meds.any((m) => m.stock?.low ?? false) ? ', Bestand knapp' : '';
    // offene stehen vorn, nach der nächsten Einnahme sortiert
    final slot = today.meds.firstOrNull?.nextSlot;
    // „Heute keine Einnahme“ klänge, als wäre nichts eingetragen
    if (meds.every((m) => m.asNeeded)) return (text: needHeading, due: false);
    if (slot == null) {
      return (text: today.meds.isEmpty ? 'Heute keine Einnahme' : 'Für heute genommen$low', due: false);
    }
    final start = today.prefs.dayStartMin;
    final now = widget.now();
    final min = now.hour * 60 + now.minute;
    if (slot == wakeSlot) {
      // in der Ruhezeit schläft er vielleicht noch
      final up = !inQuiet(min, today.prefs);
      return (text: '${up ? 'Noch offen: nach' : 'Nach'} dem Aufwachen$low', due: up);
    }
    final late = sinceDayStart(slot, start) <= sinceDayStart(min, start);
    return (text: '${late ? 'Noch offen: ${clock(slot)}' : 'Nächste um ${clock(slot)}'}$low', due: late);
  }

  _Status _formStatus(Today today, List<Bogen> boegen) {
    if (!today.questionnairesOn) return (text: 'Aus', due: false);
    if (today.questionnairePicks.isEmpty) return (text: 'Noch keiner gewählt', due: false);
    final id = questionnaireDue(picks: today.questionnairePicks, today: today.day, othersVisible: false);
    if (id == null) return (text: 'Nichts fällig', due: false);
    return (text: '${boegen.firstWhere((b) => b.id == id).name} ist dran', due: !today.dismissed.contains('q-row'));
  }

  _Status _checkStatus(Today today, {required bool entered}) {
    if (!eveningOn(today.prefs)) return (text: 'Aus', due: false);
    if (entered) return (text: 'Eingetragen', due: false);
    return (
      text: 'Heute noch offen',
      due: today.checkDue && (today.moodOn || today.sleepOn) && !today.dismissed.contains('check-row'),
    );
  }

  _Status _therapyStatus(Today today) {
    if (today.sessionsDue.isEmpty) return (text: 'Für deine Stunden', due: false);
    return (
      text: 'Rückblick noch offen',
      due: today.sessionsDue.any((a) => !today.dismissed.contains('session-row:${a.id}')),
    );
  }

  String _when(DateTime at, String today) {
    final days = DateTime.utc(at.year, at.month, at.day).difference(DateTime.parse('${today}T00:00:00Z')).inDays;
    if (days >= 7) return dayAndMonth(at.toIso8601String().substring(0, 10));
    return '${days <= 0 ? 'Heute' : dayShort[at.weekday - 1]}\u00a0${clock(at.hour * 60 + at.minute)}';
  }

  Widget get _weekPlan => WeekPlanScreen(
    db: db,
    live: widget.live,
    calendars: widget.calendars,
    onAreas: () => Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => AreasScreen(db: db, boegen: widget.boegen, watch: widget.watch),
      ),
    ),
  );

  void _nextWeek() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => _weekPlan));

  Future<void> _help() => _go(HelpScreen(db: db, today: widget.live));

  Future<void> _go(Widget page) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    await _back();
  }

  // inzwischen kann die Leiste auf Heute stehen
  Future<void> _back() async {
    if (!mounted) return;
    widget.onBack();
    await _load();
  }

  Future<void> _dish(String id) async {
    final dish = await (db.select(db.dishes)..where((d) => d.id.equals(id))).getSingleOrNull();
    if (dish != null && mounted) await _go(DishScreen(db: db, live: widget.live, dish: dish));
  }

  void _toWake() {
    Navigator.popUntil(context, (route) => route.isFirst);
    widget.onWake();
  }

  Future<void> _pickSongs(BuildContext context) =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => TonesScreen(shelf: _bathSongs)));

  Future<void> _evening() async {
    if (_checking) return;
    _checking = true;
    final prefs = await db.prefs();
    final day = await db.today();
    if (!mounted) return;
    if (eveningOn(prefs)) {
      await showEveningCheck(context, db, day, onUndo: _load);
      await _back();
    } else {
      await _go(AreasScreen(db: db, boegen: widget.boegen, watch: widget.watch));
    }
    _checking = false;
  }

  @override
  Widget build(BuildContext context) {
    // darüber bräche „Benachrichtigungen“ in halber Breite mitten im Wort um
    final single = MediaQuery.textScalerOf(context).scale(10) >= 11;
    final meds = MoreTile(
      wide: single,
      sym: Sym.pill,
      name: 'Medikamente',
      status: _meds?.text,
      due: _meds?.due ?? false,
      symbol: 48,
      onTap: () => _go(MedsScreen(db: db, live: widget.live, now: widget.now)),
    );
    final forms = MoreTile(
      wide: single,
      sym: Sym.form,
      name: 'Fragebögen',
      status: _forms?.text,
      due: _forms?.due ?? false,
      symbol: _therapyOn ? 44 : 48,
      onTap: () => _go(BoegenScreen(db: db, boegen: widget.boegen)),
    );
    final therapy = MoreTile(
      wide: single,
      sym: Sym.therapy,
      name: 'Therapie',
      status: _therapy?.text,
      due: _therapy?.due ?? false,
      onTap: () => _go(TherapyScreen(db: db)),
    );
    final check = MoreTile(
      wide: single,
      sym: Sym.evening,
      name: 'Abend-Check',
      status: _check?.text,
      due: _check?.due ?? false,
      onTap: _evening,
    );
    final appts = MoreTile(
      wide: single,
      sym: Sym.appt,
      name: 'Termine',
      status: _appt,
      onTap: () => _go(AppointmentsScreen(db: db)),
    );
    final trips = MoreTile(
      wide: single,
      sym: Sym.door,
      name: tripsHeading,
      status: _trips?.text,
      due: _trips?.due ?? false,
      symbol: 48,
      onTap: () => _go(
        TripsScreen(
          db: db,
          calendars: widget.calendars,
          notifier: widget.notifier,
          waker: widget.waker,
          vision: widget.vision,
          arm: widget.arm,
          onWake: widget.onWake,
          dayWeather: widget.weather?.dayWeather,
          jams: widget.jams,
          weather: widget.weather,
          now: widget.now,
        ),
      ),
    );
    final outing = MoreTile(
      wide: single,
      sym: Sym.backpack,
      name: outingHeading,
      status: _outing?.text,
      due: _outing?.due ?? false,
      symbol: 48,
      onTap: () => _go(OutingScreen(db: db, calendars: widget.calendars, weather: widget.weather, now: widget.now)),
    );
    final sleep = MoreTile(
      wide: single,
      sym: Sym.bed,
      name: sleepHeading,
      status: _sleep?.text,
      onTap: () => _go(
        SleepScreen(
          db: db,
          live: widget.live,
          onWake: widget.onWake,
          onNewAlarm: widget.onNewAlarm,
          watch: widget.watch,
          waker: widget.waker,
          now: widget.now,
        ),
      ),
    );
    final move = MoreTile(
      wide: single,
      sym: Sym.heart,
      name: moveHeading,
      status: _move,
      symbol: 48,
      onTap: () => _go(PulseScreen(db: db, daily: widget.daily!, now: widget.now)),
    );
    final money = MoreTile(
      wide: single,
      sym: Sym.bill,
      name: moneyHeading,
      status: _money?.text,
      due: _money?.due ?? false,
      symbol: 48,
      onTap: () => _go(MoneyScreen(db: db, now: widget.now)),
    );
    final savings = MoreTile(
      wide: single,
      sym: Sym.jar,
      name: savingsHeading,
      status: _savings?.text,
      symbol: 48,
      onTap: () => _go(
        SavingsScreen(
          db: db,
          kit: PhotoKit(waker: widget.waker),
          now: widget.now,
        ),
      ),
    );
    final energy = MoreTile(
      wide: single,
      sym: Sym.meter,
      name: energyHeading,
      status: _energy,
      symbol: 48,
      onTap: () => _go(EnergyScreen(db: db, now: widget.now)),
    );
    final ideas = MoreTile(
      wide: single,
      sym: Sym.bulb,
      name: ideasHeading,
      status: _ideas?.text,
      onTap: () => _go(IdeasScreen(db: db, live: widget.live, weather: widget.weather, calendars: widget.calendars)),
    );
    final car = MoreTile(
      wide: single,
      sym: Sym.car,
      symbol: 48,
      name: carHeading,
      status: _car?.text,
      due: _car?.due ?? false,
      onTap: () => _go(CarScreen(db: db, now: widget.now)),
    );
    final gifts = MoreTile(
      wide: single,
      sym: Sym.gift,
      name: giftsHeading,
      status: _gifts?.text,
      due: _gifts?.due ?? false,
      onTap: () => _go(
        GiftsScreen(
          db: db,
          live: widget.live,
          kit: PhotoKit(waker: widget.waker),
        ),
      ),
    );
    final ai = switch (widget.account) {
      null => null,
      final account => (account: account, api: account.api),
    };
    final wardrobe = MoreTile(
      wide: single,
      sym: Sym.hanger,
      name: wardrobeHeading,
      status: _wardrobe?.text,
      onTap: () => _go(
        WardrobeScreen(
          ai: ai,
          db: db,
          kit: PhotoKit(waker: widget.waker),
          weather: widget.weather,
          sky: _sky,
        ),
      ),
    );
    final plants = MoreTile(
      wide: single,
      sym: Sym.plant,
      name: plantsHeading,
      status: _plants?.text,
      due: _plants?.due ?? false,
      onTap: () => _go(
        PlantsScreen(
          ai: ai,
          db: db,
          kit: PhotoKit(waker: widget.waker),
          onHelp: _help,
        ),
      ),
    );
    final stash = MoreTile(
      wide: single,
      sym: Sym.fridge,
      name: stashHeading,
      status: _stash,
      symbol: 48,
      onTap: () => _go(StashScreen(db: db)),
    );
    final receiptAi = switch (widget.account) {
      null => null,
      final account => (account: account, photos: PhotoKit(waker: widget.waker)),
    };
    final fridge = MoreTile(
      wide: single,
      sym: Sym.fridgeOpen,
      name: fridgeHeading,
      status: _fridge,
      onTap: () => _go(FridgeScreen(db: db, live: widget.live, ai: receiptAi)),
    );
    final shop = MoreTile(
      wide: single,
      sym: Sym.cart,
      name: shoppingHeading,
      status: _shop,
      onTap: () => _go(ShoppingScreen(db: db, ai: receiptAi)),
    );
    final prices = MoreTile(
      wide: single,
      sym: Sym.tag,
      name: pricesHeading,
      status: _prices,
      onTap: () => _go(PricesScreen(db: db, ai: receiptAi, now: widget.now)),
    );
    final map = switch (widget.ways) {
      null => null,
      final ways => MoreTile(
        wide: single,
        sym: Sym.way,
        name: mapHeading,
        status: _map,
        onTap: () async {
          await openMap(context, ways);
          await _back();
        },
      ),
    };
    final climb = MoreTile(
      wide: single,
      sym: Sym.peak,
      name: climbHeading,
      status: _climb,
      symbol: 48,
      onTap: () => _go(ClimbScreen(db: db, ways: widget.ways, daily: widget.daily, now: widget.now)),
    );
    final cabinet = MoreTile(
      wide: single,
      sym: Sym.plaster,
      name: cabinetHeading,
      status: _cabinet,
      symbol: 48,
      onTap: () => _go(CabinetScreen(db: db)),
    );
    final health = MoreTile(
      wide: single,
      sym: Sym.doctor,
      name: healthHeading,
      status: _health?.text,
      due: _health?.due ?? false,
      symbol: 48,
      onTap: () => _go(
        HealthScreen(
          db: db,
          kit: PhotoKit(waker: widget.waker),
        ),
      ),
    );
    final week = MoreTile(
      wide: single,
      sym: Sym.week,
      name: weekPlanHeading,
      status: _week?.text,
      due: _week?.due ?? false,
      onTap: () => _go(_weekPlan),
    );
    final visits = MoreTile(
      wide: single,
      sym: Sym.people,
      name: visitHeading,
      status: _visits?.text,
      onTap: () => _go(VisitsScreen(db: db, live: widget.live, calendars: widget.calendars, now: widget.now)),
    );
    // ohne Server im Bau gibt es niemanden zum Verbinden
    final together = PairScope.maybeOf(context) == null
        ? null
        : MoreTile(wide: single, sym: Sym.mugs, name: pairHeading, status: _mate, onTap: () => _go(const PairScreen()));
    final plan = MoreTile(
      wide: single,
      sym: Sym.plan,
      name: myPlan,
      status: _plan?.text,
      symbol: 48,
      onTap: () => _go(MyPlanScreen(db: db, onHelp: (_) => _help())),
    );
    final journeys = MoreTile(
      wide: single,
      sym: Sym.suitcase,
      name: journeysHeading,
      status: _journeys?.text,
      due: _journeys?.due ?? false,
      symbol: map == null ? 48 : 44,
      onTap: () => _go(JourneysScreen(db: db, boegen: widget.boegen, watch: widget.watch, now: widget.now)),
    );
    final hut = MoreTile(
      wide: single,
      sym: Sym.house,
      name: hutHeading,
      status: _hut,
      symbol: 48,
      onTap: () => _go(HutScreen(db: db, live: widget.live, weather: widget.weather, now: widget.now)),
    );
    final bath = MoreTile(
      wide: single,
      sym: Sym.shower,
      name: bathHeading,
      status: _bath?.text,
      due: _bath?.due ?? false,
      onTap: () => _go(BathScreen(db: db, device: const PhoneBath(), onPickSongs: _pickSongs)),
    );
    final learn = MoreTile(
      wide: single,
      sym: Sym.book,
      name: learnHeading,
      status: _learn?.text,
      onTap: () => _go(LearnScreen(db: db, live: widget.live)),
    );
    final month = MoreTile(
      wide: single,
      sym: Sym.album,
      name: monthHeading,
      status: _month?.text,
      onTap: () => _go(MonthScreen(db: db, addPhoto: (_) => pickMonthPhoto(db), walker: widget.ways?.walker)),
    );
    final evening = MoreTile(
      wide: single,
      sym: Sym.screen,
      name: tvHeading,
      status: _tv,
      onTap: () => _go(TvScreen(db: db)),
    );
    final shelf = MoreTile(
      wide: single,
      sym: Sym.films,
      name: shelfHeading,
      status: _films,
      onTap: () => _go(ShelfScreen(db: db)),
    );
    final makeover = MoreTile(
      wide: single,
      sym: Sym.armchair,
      name: makeoverHeading,
      status: _makeover,
      symbol: 48,
      onTap: () => _go(MakeoverScreen(db: db, live: widget.live)),
    );
    final wall = MoreTile(
      wide: single,
      sym: Sym.wall,
      name: wallHeading,
      status: 'Zum Ansehen',
      symbol: 48,
      onTap: () => _go(WallScreen(db: db, calendars: widget.calendars, weather: widget.weather, now: widget.now)),
    );
    final sky = MoreTile(
      wide: single,
      sym: Sym.sky,
      name: skyHeading,
      status: _night,
      symbol: 48,
      onTap: () => _go(SkyScreen(db: db, weather: widget.weather, now: widget.now)),
    );
    final history = MoreTile(
      wide: single,
      sym: Sym.history,
      name: 'Verlauf',
      status: 'Letzte 30 Tage',
      symbol: 48,
      onTap: () => _go(HistoryScreen(db: db, onPlan: widget.live.value?.prefs.weekPlanOn ?? false ? _nextWeek : null)),
    );
    final activities = MoreTile(
      wide: single,
      sym: Sym.sun,
      name: 'Aktivitäten',
      status: _activities,
      onTap: () => _go(ActivitiesScreen(db: db)),
    );
    final help = MoreTile(
      wide: single,
      sym: Sym.help,
      name: 'Hilfe',
      status: 'Nummern und Pause',
      height: 106,
      symbol: 38,
      onTap: _help,
    );
    final settings = MoreTile(
      wide: single,
      sym: Sym.gear,
      name: 'Einstellungen',
      status: _setup,
      height: 106,
      symbol: 38,
      onTap: () => _go(
        SettingsScreen(
          db: db,
          notifier: widget.notifier,
          calendars: widget.calendars,
          unlocker: widget.unlocker,
          updates: widget.updates,
          restorer: widget.restorer,
          weather: widget.weather,
          watch: widget.watch,
          account: widget.account,
          boegen: widget.boegen,
        ),
      ),
    );
    void show(AskPlace at) => switch (at.page) {
      AskPage.tasks => _go(AllTasksScreen(db: db, live: widget.live, selected: true)),
      AskPage.day => _go(DayScreen(db: db, day: at.day!)),
      AskPage.history => history.onTap(),
      AskPage.household => _go(HouseholdScreen(db: db)),
      AskPage.bath => bath.onTap(),
      AskPage.eaten => _go(EarlierScreen(db: db, live: widget.live)),
      AskPage.dish => _dish(at.id!),
      AskPage.dishes => _go(DishesScreen(db: db, live: widget.live)),
      AskPage.mealPlan => db.today().then((day) => _go(food.PlanScreen(db: db, live: widget.live, day: day))),
      AskPage.kcal => _go(KcalScreen(db: db, live: widget.live, recipes: const WebRecipes())),
      AskPage.stash => stash.onTap(),
      AskPage.fridge => fridge.onTap(),
      AskPage.shopping => shop.onTap(),
      AskPage.home => _go(HomeScreen(db: db)),
      AskPage.receipt => _go(ReceiptScreen(db: db, id: at.id!, now: widget.now)),
      AskPage.receipts => _go(ReceiptsScreen(db: db, now: widget.now)),
      AskPage.money => money.onTap(),
      AskPage.meds => meds.onTap(),
      AskPage.appts => appts.onTap(),
      AskPage.health => health.onTap(),
      AskPage.sleep => sleep.onTap(),
      AskPage.forms => forms.onTap(),
      AskPage.therapy => therapy.onTap(),
      AskPage.plan => plan.onTap(),
      AskPage.safety => _go(PlanScreen(db: db)),
      AskPage.wardrobe => wardrobe.onTap(),
      AskPage.plants => plants.onTap(),
      AskPage.gifts => gifts.onTap(),
      AskPage.journey => _go(
        JourneyScreen(db: db, id: at.id!, boegen: widget.boegen, watch: widget.watch, now: widget.now),
      ),
      AskPage.journeys => journeys.onTap(),
      AskPage.trips => trips.onTap(),
      AskPage.map => map?.onTap(),
      AskPage.wake => _toWake(),
      AskPage.visits => visits.onTap(),
      AskPage.tv => evening.onTap(),
      AskPage.shelf => shelf.onTap(),
      AskPage.wishes => _go(WishScreen(db: db)),
      AskPage.ideas => ideas.onTap(),
      AskPage.activities => activities.onTap(),
      AskPage.learn => learn.onTap(),
      AskPage.weekPlan => week.onTap(),
      AskPage.month => month.onTap(),
      AskPage.settings => settings.onTap(),
      AskPage.areas => _go(AreasScreen(db: db, boegen: widget.boegen, watch: widget.watch)),
      AskPage.car => car.onTap(),
      AskPage.savings => savings.onTap(),
      AskPage.outings => outing.onTap(),
      AskPage.makeover => makeover.onTap(),
      AskPage.prices => prices.onTap(),
      AskPage.cabinet => cabinet.onTap(),
      AskPage.energy => energy.onTap(),
      AskPage.sky => sky.onTap(),
    };
    final ask = MoreTile(
      wide: single,
      sym: Sym.lens,
      name: askHeading,
      status: _ask,
      onTap: () => _go(AskScreen(db: db, open: show, onHelp: _help, now: widget.now)),
    );
    List<Widget> row(Widget left, Widget right) => single ? [left, right] : [_pair(left, right)];
    return Scaffold(
      body: SafeArea(
        left: false,
        right: false,
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 16) + sideInset(context),
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Semantics(header: true, child: Text('Mehr', style: Theme.of(context).textTheme.displaySmall)),
            ),
            const SizedBox(height: 14),
            ask,
            for (final (group, rows) in [
              (
                'Zuhause',
                [
                  ...row(week, shop),
                  ...row(fridge, stash),
                  ...row(prices, money),
                  ...row(energy, savings),
                  ...row(plants, wardrobe),
                  ...row(makeover, wall),
                ],
              ),
              (
                'Unterwegs und Leute',
                [
                  trips,
                  outing,
                  if (map == null) journeys else ...row(journeys, map),
                  ...row(climb, hut),
                  ...row(visits, gifts),
                  if (together == null) car else ...row(car, together),
                ],
              ),
              (
                'Für dich',
                [...row(ideas, activities), ...row(evening, shelf), ...row(learn, month), ...row(sky, history)],
              ),
              (
                'Gesundheit',
                [
                  meds,
                  ...row(check, appts),
                  if (_therapyOn)
                    if (_formsOn) ...row(therapy, forms) else therapy
                  else if (_formsOn)
                    forms,
                  ...row(sleep, bath),
                  move,
                  if (_planOn) plan,
                  ...row(health, cabinet),
                ],
              ),
              ('App', row(help, settings)),
            ]) ...[
              Heading(group, padding: groupHeading),
              for (final (i, tile) in rows.indexed) ...[if (i > 0) const SizedBox(height: 10), tile],
            ],
          ],
        ),
      ),
    );
  }
}

// beide gleich hoch, auch wenn nur in einer der Satz umbricht
Widget _pair(Widget left, Widget right) => IntrinsicHeight(
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(child: left),
      const SizedBox(width: 10),
      Expanded(child: right),
    ],
  ),
);
