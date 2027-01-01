import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/cabinet.dart';
import '../../data/car.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/focus.dart';
import '../../data/key.dart' show Left, dropLeft, readLeft;
import '../../data/med_plan.dart';
import '../../data/money.dart';
import '../../data/outing_pages.dart';
import '../../data/photo_files.dart' show PhotoFiles;
import '../../data/proofs.dart';
import '../../data/swap.dart' show Swap;
import '../../data/trips.dart';
import '../../data/zone.dart';
import '../../notify/notifier.dart';
import '../../notify/planner.dart';
import '../../src/rust/api/calendar.dart';
import '../../src/rust/api/day.dart' show OneThing, oneThingSkip;
import '../../src/rust/api/motivation.dart';
import '../../src/rust/api/questionnaire.dart';
import '../../src/rust/api/food.dart' show Effort;
import '../../src/rust/api/remind.dart' show Busy;
import '../../src/rust/api/journey.dart' show MedHint;
import '../../src/rust/api/proof.dart' show proofNear;
import '../../src/rust/api/rows.dart';
import '../../src/rust/api/tag.dart';
import '../../src/rust/api/tasks.dart' show RepeatKind;
import '../../src/rust/api/therapy.dart' show apptKind;
import '../../symbols.dart';
import '../../sync/store.dart' show SyncPhase, leftByHand;
import '../../theme.dart';
import '../../update/update_run.dart';
import '../../update/update_screen.dart';
import '../../walk/walk.dart' show Walker;
import '../../watch/daily.dart';
import '../../watch/watch.dart';
import '../../jam/jam.dart' show JamStand;
import '../../weather/weather.dart';
import '../../work/work.dart' show RoundState;
import '../account/link_labels.dart' show elsewhere;
import '../account/server_scope.dart';
import '../account/server_screen.dart';
import '../food/dish_screen.dart' show openDish;
import '../food/food.dart' show lastEaten;
import '../food/meal_sheet.dart' show eatDish;
import '../food/scan_kit.dart';
import '../gifts/gift_row.dart';
import '../gifts/gifts.dart' show GiftAsk, giftAsk;
import '../gifts/gifts_screen.dart';
import '../cabinet/cabinet.dart' show cabinetOver, quietCabinetRow;
import '../cabinet/cabinet_screen.dart';
import '../car/car_screen.dart';
import '../car/due.dart';
import '../health/checkup_row.dart';
import '../health/health.dart' show CheckupAsk, checkupAsk, restoredText;
import '../health/health_screen.dart';
import '../help/help_screen.dart';
import '../history/activities_screen.dart';
import '../history/day_grid.dart' show mondayOf;
import '../history/evening_check.dart';
import '../history/sleep_diary.dart';
import '../history/labels.dart' show weekRowText, apptGone, sessionQuestion;
import '../history/milestone_sheet.dart';
import '../history/prep_screen.dart' show openPrep;
import '../history/review_screen.dart';
import '../household/household_screen.dart';
import '../journey/journey.dart' show JourneyDue, journeyKey, journeyText, journeysDue;
import '../journey/journey_screen.dart';
import '../meds/med_editor_screen.dart';
import '../meds/slot_sheet.dart';
import '../money/deadline.dart';
import '../money/money_screen.dart';
import '../month/month_row.dart';
import '../month/photo_pick.dart';
import '../outing/outing_ask.dart';
import '../plants/plant_row.dart';
import '../plants/plants.dart' show PlantAsk, plantAsk, plantRowKey;
import '../plants/plants_screen.dart';
import '../proof/focus_screen.dart';
import '../proof/labels.dart';
import '../proof/place_sheet.dart';
import '../proof/proof_sheet.dart';
import '../restore/restorer.dart';
import '../round/labels.dart' show roundHeading, roundMeta;
import '../round/round_done_screen.dart';
import '../round/round_row.dart';
import '../round/round_scope.dart';
import '../round/round_sheet.dart' show openRound;
import '../settings/areas_screen.dart';
import '../settings/backup_sheet.dart';
import '../settings/missing.dart' show wakeWarning;
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/photos.dart';
import '../signs/my_plan_screen.dart' show openMyPlan, planIcon;
import '../signs/notice_row.dart';
import '../signs/signs.dart' show SignsHint, SignsHints, myPlan;
import '../signs/small_view.dart' show SmallDay;
import '../sky/sky.dart' show skyAsk, skyRowKey, skyRowText;
import '../sky/sky_screen.dart';
import '../start/locked_out_screen.dart' show CantOpenScreen, slowAfter;
import '../stash/stash.dart' show eatReady, stashRowText;
import '../tasks/editor_screen.dart';
import '../tasks/labels.dart';
import '../tasks/task_sym.dart';
import '../tasks/templates.dart';
import '../therapy/questionnaire_screen.dart';
import '../therapy/questionnaires.dart';
import '../therapy/session_sheet.dart';
import '../trips/trip_pings.dart' show tripPayload;
import '../trips/trip_row.dart';
import '../trips/trips.dart' show shownTrips, tripRowKey;
import '../trips/trips_screen.dart';
import '../week_plan/week_plan.dart' show openWeekPlan, weekAskText;
import 'agenda.dart';
import 'calm.dart';
import 'day_cover.dart';
import 'onboarding.dart';
import 'spot.dart';
import 'today.dart';
import 'token_sheet.dart';
import 'track.dart';

// bleibt bei „Andere Sache“ gleich, sonst verliert TalkBack den Fokus
const _choreKey = ValueKey('chore');
const _oneKey = ValueKey('one');
const _muteKey = 'notify-row';
const _unsaved = {
  SyncPhase.moved: '$elsewhere Hier wird nichts mehr gesichert.',
  SyncPhase.signedOut: 'Du bist nicht mehr angemeldet. Es wird nichts gesichert.',
};
const _underAll = 'Sie steht unter „Alle zeigen“.';

class TodayScreen extends StatefulWidget {
  const TodayScreen({
    super.key,
    required this.db,
    required this.notifier,
    required this.calendars,
    required this.replanner,
    this.scan,
    this.kit,
    this.walker,
    required this.live,
    required this.selected,
    this.onWake,
    this.updates,
    this.restorer,
    this.swap,
    this.weather,
    this.watch,
    this.daily,
    this.launchPayload,
    this.over = false,
    this.now = DateTime.now,
    this.boegen = loadQuestionnaires,
  });

  final AppDb db;
  final Notifier notifier;
  final Calendars calendars;
  final Replanner replanner;
  final ScanKit? scan;
  final PhotoKit? kit;
  final Walker? walker;
  // gehört der Hülle, Sheet, Hilfe und Leiste zeigen denselben Stand
  final ValueNotifier<Today?> live;
  // false, solange ein anderer Punkt der Leiste gewählt ist
  final bool selected;
  final VoidCallback? onWake;
  final UpdateRun? updates;
  final Restorer? restorer;
  // wie ein Einspielen beim Start ausging
  final Swap? swap;
  // ohne weather bleibt das Tagesfeld apricot
  final Weather? weather;
  final Watch? watch;
  final Daily? daily;
  final String? launchPayload;
  // liegt über einer anderen Seite, Tipps auf Meldungen nimmt dann das Heute in der Leiste an
  final bool over;
  final DateTime Function() now;
  final LoadBoegen boegen;

  @override
  State<TodayScreen> createState() => TodayScreenState();
}

class TodayScreenState extends State<TodayScreen> {
  Today? _today;
  // ohne geladenen Tag bliebe der Bildschirm sonst ohne jeden Knopf leer
  Object? _failure;
  bool _slow = false;
  late final Timer _slowTimer;
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  late final StreamSubscription<void> _entries;
  StreamSubscription<String?>? _taps;
  Timer? _dayEnd;
  Timer? _focusEnd;
  // false hinter der Sperre, einer anderen Seite oder einem anderen Punkt der Leiste
  bool _shown = true;
  late final AppLifecycleListener _life;
  bool _asked = false;
  final _rings = TapPause(across: const Duration(milliseconds: 350));
  // bis der neue Stand geladen ist, steht der Vorschlag noch da und ein zweiter Tipp käme durch
  final _tapped = <String>{};
  // Termine nur im Speicher; neu gelesen beim Öffnen, bei der Rückkehr und wenn sich Tag oder Auswahl ändern
  List<DayEvent> _events = const [];
  List<Own> _own = const [];
  int _busyMin = 0;
  String? _readFor;
  int _reads = 0;
  Timer? _agendaTick;
  // hat sich die Liste gerade umgeräumt, liegt unter dem Finger etwas anderes als eben
  Timer? _moved;
  // beim Start über eine Benachrichtigung kommt erst deren Sheet oder Bildschirm
  late bool _held = _leads(widget.launchPayload) || isRow(widget.launchPayload);
  // die Meldung, deren Zeile nach dem nächsten Laden dran ist
  late String? _sought = isRow(widget.launchPayload) ? widget.launchPayload : null;
  int _jumps = 0;
  String? _lit;
  Timer? _unlit;
  // am weggeräumten Tag steht diese Aufgabe trotzdem da
  (String day, String id)? _called;
  late Swap? _swap = widget.swap;
  // vom ersten Laden, sonst wechselte der Satz nach dem ersten Eintrag in die Akte
  String? _restored;
  String? _wakeWarning;
  var _muted = false;
  List<Trip> _trips = const [];
  Map<String, JamStand> _stands = const {};
  Deadline? _deadline;
  CarAsk? _car;
  GiftAsk? _gift;
  CheckupAsk? _checkup;
  var _cabinet = false;
  PlantAsk? _plant;
  // merkt sich das Ergebnis, sonst lädt jeder Aufruf alle Einträge
  late final _hints = SignsHints(db);
  SignsHint? _hint;
  List<JourneyDue> _journeys = const [];
  // fehlt ohne SCHRITT_SERVER
  late final _syncer = ServerScope.maybeOf(context)?.link.syncer;
  SyncPhase? _phase;
  // fehlt, wo es keinen Wecker gibt
  late final _runs = RoundScope.maybeOf(context)?.runs;
  StreamSubscription<void>? _rounds;
  StreamSubscription<void>? _jams;
  RoundState? _round;
  // die Aufgabe der laufenden Runde
  String? _roundTask;
  int _roundReads = 0;
  String? _month;
  OutingRow? _outing;
  String? _sky;
  var _backup = false;
  // nur diese beiden zeichnen Heute neu, nicht jedes Prozent beim Laden
  ({bool newer, List<String>? news})? _update;

  AppDb get db => widget.db;

  PhotoKit get _kit => widget.kit ?? PhotoKit(waker: widget.replanner.waker!);

  @override
  void initState() {
    super.initState();
    _slowTimer = Timer(slowAfter, () => setState(() => _slow = true));
    _changes = db.changes.listen((_) => _load());
    _entries = db.entries.listen((_) => _load());
    if (!widget.over) _taps = widget.notifier.taps.listen(_follow);
    _life = AppLifecycleListener(onHide: _pause, onResume: _resume);
    widget.updates?.addListener(_onUpdate);
    widget.watch?.addListener(_onWatch);
    widget.weather?.addListener(_onSky);
    _syncer?.addListener(_readPhase);
    _rounds = _runs?.changes.listen((_) => _readRound());
    _jams = widget.replanner.jams?.changes.listen((_) => _load());
    unawaited(_readRound());
    _onUpdate();
    // erst nach dem ersten Bild, der Keystore soll den Start nicht aufhalten
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.weather?.refresh();
      widget.watch?.refresh();
      widget.daily?.refresh();
    });
    _load().then((_) {
      if (_today == null) return null;
      if (mounted) unawaited(_finish());
      if (mounted) unawaited(_follow(widget.launchPayload));
      return _armDayEnd();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.valuesOf(context).enabled;
    if (shown && !_shown) unawaited(_finish());
    _shown = shown;
  }

  @override
  void didUpdateWidget(TodayScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _load();
  }

  // das Angebot kommt oder geht
  void _onWatch() => setState(() {});

  String? _skyOf(Today today) {
    if (!today.prefs.skyOn || today.dismissed.contains(skyRowKey) || (today.standing?.quietToday ?? false)) return null;
    try {
      return skyRowText(skyAsk(today.prefs, widget.weather, widget.now()));
    } catch (e) {
      logCause('Zeile zum Himmel nicht gerechnet', e);
      return null;
    }
  }

  // mit den Wolken kann die Zeile gehen
  void _onSky() {
    final today = _today;
    if (today == null) return;
    final sky = _skyOf(today);
    if (sky == _sky) return;
    _settle();
    setState(() => _sky = sky);
  }

  void _onUpdate() {
    final run = widget.updates;
    if (run == null) return;
    final update = (newer: run.newer, news: run.news);
    if (update != _update) setState(() => _update = update);
  }

  void _pause() {
    _dayEnd?.cancel();
    _focusEnd?.cancel();
    _agendaTick?.cancel();
  }

  Future<void> _resume() async {
    // unter der Sperre nicht, danach fragt SchrittApp
    if (!widget.replanner.held) unawaited(widget.weather?.refresh());
    await refreshZone(db);
    unawaited(_finish());
    unawaited(_readRound());
    // erst mit der neuen Zone, sie bestimmt den Tag der Nacht
    unawaited(widget.watch?.refresh());
    unawaited(widget.daily?.refresh());
    await db.noteOpened(DateTime.now());
    unawaited(widget.replanner.replan());
    _readFor = null;
    await _load();
    await _armDayEnd();
  }

  // hakt ab, wenn der Timer um ist; ungesehen liefe die Meldung dazu ab
  Future<void> _finish() async {
    final life = WidgetsBinding.instance.lifecycleState;
    if (widget.replanner.held || (life != null && life != AppLifecycleState.resumed)) return;
    try {
      final (_, zone) = await _dayAndZone();
      final done = await db.finishFocus(widget.now(), zone);
      if (done != null && mounted) snack(context, 'Erledigt: ${done.title}', undo: done.undo);
    } catch (e) {
      logCause('Timer nicht abgeschlossen', e);
    }
  }

  // was beim Laden schon länger um ist, wartet auf die nächste Rückkehr
  void _armFocus(FocusRun? run) {
    _focusEnd?.cancel();
    final left = run?.endsAt.add(const Duration(seconds: 1)).difference(widget.now());
    if (left == null || left.isNegative) return;
    _focusEnd = Timer(left, _finish);
  }

  Future<void> _armDayEnd() async {
    final prefs = await db.prefs();
    if (!mounted) return;
    _dayEnd?.cancel();
    final ms = millisUntilNextDay(timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin).toInt();
    // eine Sekunde Luft, damit todayLocal sicher schon den neuen Tag liefert
    _dayEnd = Timer(Duration(milliseconds: ms + 1000), () async {
      await _load();
      unawaited(widget.replanner.replan());
      await _armDayEnd();
    });
  }

  @override
  void dispose() {
    _changes.cancel();
    _entries.cancel();
    _taps?.cancel();
    _unlit?.cancel();
    _slowTimer.cancel();
    _dayEnd?.cancel();
    _focusEnd?.cancel();
    _agendaTick?.cancel();
    _moved?.cancel();
    _life.dispose();
    widget.updates?.removeListener(_onUpdate);
    widget.watch?.removeListener(_onWatch);
    widget.weather?.removeListener(_onSky);
    _syncer?.removeListener(_readPhase);
    _rounds?.cancel();
    _jams?.cancel();
    super.dispose();
  }

  Future<(String, String)> _dayAndZone() async {
    final prefs = await db.prefs();
    return (await db.today(), prefs.timeZone);
  }

  // für die Hülle: eine Seite über Heute ist zu, ein Meilenstein darf jetzt kommen
  void back() => _load();

  Future<void> _load() async {
    // standing() läuft im Thread-Pool, ein älterer Load kann nach dem neueren fertig werden
    final mine = ++_loads;
    final Today today;
    try {
      final (day, _) = await _dayAndZone();
      today = await loadToday(db, day, now: widget.now, boegen: widget.boegen);
      // sonst steht erst ein anderes Foto da als das gemerkte
      if (_today == null) await widget.weather?.ready;
    } catch (e) {
      logCause('Heute nicht geladen', e);
      if (mounted && _today == null) setState(() => _failure = e);
      return;
    }
    final now = widget.now();
    final trips = today.prefs.tripsOn ? await _ahead(() => db.tripsAfter(now)) : null;
    final jams = trips == null || trips.isEmpty ? null : await widget.replanner.jams?.stands();
    final deadline = await _ahead(() => db.nextDeadline(now));
    final car = await _ahead(() => db.nextCarAsk(now));
    final gift = today.prefs.giftsOn ? await _ahead(() => giftAsk(db)) : null;
    final checkup = await checkupAsk(db, today.day);
    final cabinet = await _ahead(() => db.cabinetSpeaks(today.day)) ?? false;
    final plant = await _ahead(() => plantAsk(db, today.day));
    final hint = await _hints.load(today.day, comeback: today.comebackDue || today.backToday);
    final journeys = await _ahead(() => journeysDue(db, now: now, dismissed: today.dismissed));
    final own = await ownToday(db, today.prefs, today.day);
    final quiet = today.standing?.quietToday ?? false;
    final month = await _ahead(() => monthRowFor(db, today.day, quiet: quiet, dismissed: today.dismissed));
    final outing = await _ahead(() => db.outingToAsk(today.day));
    final backup = await _ahead(() => db.backupDue(today.day)) ?? false;
    if (_swap == Swap.done) _restored ??= await _ahead(() => restoredText(db));
    if (!mounted || mine != _loads) return;
    _slowTimer.cancel();
    // um 04:00 oder mit dem letzten Haken kommt oder geht die Zeile, darunter verrutscht alles
    if (_today case final old? when old.welcome != today.welcome) _settle();
    setState(() {
      _today = today;
      _own = own;
      _trips = trips ?? const [];
      _stands = jams ?? const {};
      _deadline = deadline;
      _car = car;
      _gift = gift;
      _checkup = checkup;
      _cabinet = cabinet;
      _plant = plant;
      _hint = hint;
      _journeys = journeys ?? const [];
      _month = month;
      _outing = outing;
      // ohne Warten davor, sonst überholen neue Wolken den Stand
      _sky = _skyOf(today);
      _backup = backup;
    });
    widget.live.value = today;
    _armAgenda();
    _armFocus(today.focus);
    final p = today.prefs;
    final readFor = '${p.calendarOn} ${p.readCalendarIds} ${today.day}';
    if (readFor != _readFor) {
      _readFor = readFor;
      unawaited(_readCalendar(p, today.day));
    }
    // Einnahmen kommen auch ohne Erinnerungen an Aufgaben
    final pings = (today.prefs.remindersOn && today.withReminder) || today.meds.isNotEmpty;
    // erst nach dem Meilenstein, sonst lägen zwei Sheets übereinander
    if (!today.prefs.notifyAsked && (pings || today.prefs.wakeOn) && !_asked && today.milestoneSeen) {
      unawaited(_setUp(pings: pings));
    }
    unawaited(_readRights(today.prefs));
    unawaited(_readPhase());
    // eine sichtbare Einnahme-Benachrichtigung bliebe sonst nach dem Abhaken in der Leiste
    if (today.meds.every((m) => m.done)) unawaited(widget.notifier.clearIntakes(today.day));
    if (!today.milestoneSeen) unawaited(_milestone(today.milestone!));
    if (_sought != null) unawaited(_jump());
  }

  // ein Tipp auf eine Meldung; erst neu laden, der Stand kann noch von gestern sein
  void seek(String payload) {
    _sought = payload;
    _held = true;
    unawaited(_load());
  }

  Future<void> _jump() async {
    final mine = ++_jumps;
    final today = _today!;
    final payload = _sought!;
    _sought = null;
    final id = rowOf(today, payload);
    if (id == null) {
      _held = false;
      return snack(context, spotGone);
    }
    if (today.one case final one? when one.id != id && today.openIds.contains(id)) {
      // „Nur eine Sache“ bleibt an, die eine ist jetzt diese
      try {
        await _skip(today.day, today.openIds.takeWhile((other) => other != id));
        _sought = payload;
        return await _load();
      } catch (e) {
        logCause('Aufgabe nicht nach vorn geholt', e);
        _held = false;
        if (mounted) snack(context, _underAll);
        return;
      }
    }
    final still = MediaQuery.disableAnimationsOf(context);
    _settle();
    _unlit?.cancel();
    setState(() {
      if (today.calmView) _called = (today.day, id);
      _lit = id;
    });
    _unlit = Timer(const Duration(milliseconds: 2500), () => setState(() => _lit = null));
    await WidgetsBinding.instance.endOfFrame;
    final row = mounted && mine == _jumps ? litRow(context) : null;
    if (row != null) {
      await Scrollable.ensureVisible(
        row,
        alignment: 0.3,
        duration: still ? Duration.zero : const Duration(milliseconds: 250),
        curve: easeOutStrong,
      );
      await WidgetsBinding.instance.endOfFrame;
      if (row.mounted) rowTap(row)?.renderObject?.sendSemanticsEvent(const FocusSemanticEvent());
    }
    if (mine == _jumps) _held = false;
  }

  // Wege, Frist, Geschenke, Pflanzen, Reisen und Heft, jedes für sich; scheitert eins, steht der Tag trotzdem da
  Future<T?> _ahead<T>(Future<T> Function() read) async {
    try {
      return await read();
    } catch (e) {
      logCause('Zeile für Heute nicht geladen', e);
      return null;
    }
  }

  Future<void> _readRights(Setting prefs) async {
    final waker = widget.replanner.waker;
    try {
      final warning = waker == null ? null : await wakeWarning(db, prefs, widget.notifier, waker);
      final muted = !await widget.notifier.permitted();
      if (!mounted || (warning == _wakeWarning && muted == _muted)) return;
      setState(() {
        _wakeWarning = warning;
        _muted = muted;
      });
    } catch (e) {
      logCause('Rechte nicht gelesen', e);
    }
  }

  Future<void> _readPhase() async {
    final syncer = _syncer;
    if (syncer == null) return;
    final state = await _ahead(syncer.store.state);
    if (!mounted || state == null) return;
    final phase = state.lastError == leftByHand ? null : state.phase;
    if (phase != _phase) setState(() => _phase = phase);
  }

  Future<void> _readRound() async {
    final runs = _runs;
    if (runs == null) return;
    final mine = ++_roundReads;
    final round = await _ahead(runs.state);
    final run = round?.live == null ? null : await _ahead(db.photoRun);
    if (!mounted || mine != _roundReads) return;
    setState(() {
      _round = round;
      _roundTask = run?.taskId;
    });
  }

  Future<void> _stopRound() => _once('round', () async {
    await _runs!.stop(_round!.live!.id);
    final left = await _runs.state();
    // mit zwei Fotos steht jetzt das Ergebnis da
    if (mounted && left.live == null && left.done == null) snack(context, 'Ist okay. Bis später.');
  });

  Future<void> _openServer() async {
    final page = ServerScreen(_syncer!.account, foodOn: _today!.prefs.foodOn);
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    await _readPhase();
  }

  static bool _leads(String? payload) =>
      payload == eveningPayload ||
      payload == deadlinePayload ||
      payload == carPayload ||
      (payload?.startsWith(prepPayload) ?? false) ||
      (payload?.startsWith(tripPayload) ?? false);

  Future<void> _follow(String? payload) async {
    if (!_leads(payload)) return;
    _held = true;
    await switch (payload!) {
      eveningPayload => _askToday(),
      deadlinePayload => _openMoney(),
      carPayload => _openCar(),
      final trip when trip.startsWith(tripPayload) => _openTrips(),
      final prep => _prepFor(prep.substring(prepPayload.length).split('@').first),
    };
    _held = false;
    if (mounted) await _load();
  }

  Future<void> _openTrips() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => TripsScreen(
        db: db,
        calendars: widget.calendars,
        notifier: widget.notifier,
        waker: widget.replanner.waker,
        vision: widget.replanner.vision,
        arm: widget.replanner.arm,
        onWake: widget.onWake ?? () {},
        dayWeather: widget.weather?.dayWeather,
        jams: widget.replanner.jams,
        weather: widget.weather,
        now: widget.now,
      ),
    ),
  );

  Future<void> _openMoney() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => MoneyScreen(db: db, now: widget.now),
    ),
  );

  Future<void> _openCar() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => CarScreen(db: db, now: widget.now),
    ),
  );

  Future<void> _openGifts() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => GiftsScreen(db: db, live: widget.live, kit: _kit),
    ),
  );

  Future<void> _openHealth() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => HealthScreen(db: db, kit: _kit),
    ),
  );

  Future<void> _openSky() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SkyScreen(db: db, weather: widget.weather, now: widget.now),
    ),
  );

  Future<void> _openCabinet() =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => CabinetScreen(db: db)));

  Future<void> _openPlants() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => PlantsScreen(
        ai: switch (_syncer?.account) {
          null => null,
          final account => (account: account, api: account.api),
        },
        db: db,
        kit: _kit,
        onHelp: _openHelp,
      ),
    ),
  );

  Future<void> _openJourney(String id) async {
    if (_moving) return;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => JourneyScreen(db: db, id: id, boegen: widget.boegen, watch: widget.watch, now: widget.now),
      ),
    );
    await _load();
  }

  bool get _onTop => widget.selected && !_held && (ModalRoute.of(context)?.isCurrent ?? false);

  // nur wenn Heute oben liegt, sonst beim nächsten Laden; gesehen schon vor dem Öffnen
  Future<void> _milestone(int total) async {
    if (!_onTop || !_tapped.add('milestone')) return;
    final reward = (await db.milestoneRows())[total]?.reward ?? '';
    // während des Lesens kann ein anderes Sheet aufgegangen sein
    if (!mounted || !_onTop) {
      _tapped.remove('milestone');
      return;
    }
    // ignore() nur gegen die Meldung als unbehandelter Fehler, solange das Sheet offen ist
    final seen = db.markSeen(total)..ignore();
    try {
      await showMilestoneSheet(context, total, reward);
      await seen;
    } finally {
      _tapped.remove('milestone');
    }
    await _load();
  }

  Future<void> _readCalendar(Setting p, String day) async {
    final mine = ++_reads;
    final ids = p.calendarOn ? readIds(p) : const <String>[];
    var events = const <DayEvent>[];
    var minutes = 0;
    if (ids.isNotEmpty) {
      events = await todayEvents(widget.calendars, db, ids);
      final days = await busyDays(
        events: [
          for (final e in events)
            if (!e.free) Busy(fromMs: e.start.millisecondsSinceEpoch, toMs: e.end.millisecondsSinceEpoch),
        ],
        timeZone: p.timeZone,
        dayStartMin: p.dayStartMin,
      );
      minutes = days.where((d) => d.day == day).firstOrNull?.minutes ?? 0;
    }
    if (!mounted || mine != _reads) return;
    setState(() {
      _events = events;
      _busyMin = minutes;
    });
    _armAgenda();
  }

  List<DayItem> _agenda(Today today) => agendaOf(
    _events,
    _own,
    from: dayStart(today.day, today.prefs.dayStartMin),
    to: dayStart(nextDay(today.day), today.prefs.dayStartMin),
  );

  Future<void> _openOwn(Own own) => _once(
    'own',
    () => switch (own.kind) {
      OwnKind.appt => _prepFor(own.id),
      OwnKind.trip => _openTrips(),
    },
  );

  Future<void> _wholeDay() => _once('agenda', () async {
    final own = await showAgenda(context, _agenda(_today!), widget.now());
    if (own != null && mounted) await _openOwn(own);
  });

  // weckt zum nächsten Beginn oder Ende, damit Vergangenes ohne Neustart verschwindet
  void _armAgenda() {
    _agendaTick?.cancel();
    final now = widget.now();
    DateTime? next;
    for (final i in _agenda(_today!)) {
      for (final t in [?i.at, ?i.end]) {
        if (t.isAfter(now) && (next == null || t.isBefore(next))) next = t;
      }
    }
    if (next == null) return;
    _agendaTick = Timer(next.difference(now), () {
      if (!mounted) return;
      setState(() {});
      _armAgenda();
    });
  }

  Future<void> _dismiss(String what) => _rearrange('dismiss', () async {
    final day = _today!.day;
    await db.dismissHint(day, what);
    if (mounted) {
      snack(
        context,
        'Für heute ausgeblendet.',
        undo: () async {
          await db.undoHint(day, what);
          await _load();
        },
      );
    }
  });

  // ein zweiter Tipp wartet, und nach einem Fehler geht der Knopf wieder
  Future<void> _once(String key, Future<void> Function() then) async {
    if (!_tapped.add(key)) return;
    try {
      await then();
    } catch (e) {
      logCause('Tipp auf Heute gescheitert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _tapped.remove(key);
    }
  }

  bool get _moving => _moved?.isActive ?? false;

  void _settle() {
    _moved?.cancel();
    if (mounted) _moved = Timer(const Duration(milliseconds: 400), () {});
  }

  // HintsDismissed steht nicht in db.changes, darum jedes Mal selbst neu laden
  Future<void> _rearrange(String key, Future<void> Function() write) async {
    if (_moving) return;
    await _once(key, () async {
      await write();
      await _load();
      _settle();
    });
  }

  Future<void> _show(String what) => _rearrange('list', () => db.dismissHint(_today!.day, what));

  Future<void> _fold() => _rearrange('list', () => db.undoHint(_today!.day, calmOpenKey));

  Future<void> _otherThing() => _rearrange('list', () async {
    final today = _today!;
    await _skip(today.day, oneThingSkip(open: today.openIds, skipped: today.skipped, current: today.one!.id));
  });

  Future<void> _skip(String day, Iterable<String> ids) => db.transaction(() async {
    await db.clearHints(day, skipPrefix);
    for (final id in ids) {
      await db.dismissHint(day, '$skipPrefix$id');
    }
  });

  Future<void> _allThings() => _rearrange('list', () async {
    final day = _today!.day;
    await db.transaction(() async {
      await db.undoHint(day, oneThingKey);
      await db.clearHints(day, skipPrefix);
    });
  });

  Future<void> _order(Med med) => _rearrange('order', () async {
    final day = _today!.day;
    final title = orderTitle(med);
    // heute fällig wäre der geschaffte Tag wieder offen
    final later = _today!.standing?.today == DayStatus.reached;
    // ohne Erinnerung und Kalender, dort hat der Name des Medikaments nichts verloren
    final id = await db.saveTask(
      TasksCompanion(
        title: Value(title),
        area: const Value(Area.koerper),
        repeatKind: const Value(RepeatKind.once),
        startDay: Value(later ? nextDay(day) : day),
      ),
      const [],
    );
    await _load();
    if (mounted) _added(id, title, later: later);
  });

  Future<void> _activities(String idea) async {
    if (_moving) return;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ActivitiesScreen(db: db, start: idea),
      ),
    );
    await _load();
  }

  Future<void> _ask(String title) => _once('ask:$title', () async {
    final id = await db.saveTask(
      TasksCompanion(
        title: Value(title),
        area: const Value(Area.kontakt),
        repeatKind: const Value(RepeatKind.once),
        startDay: Value(await db.today()),
        reminderLevel: Value(_today!.prefs.reminderLevel),
      ),
      const [],
    );
    await _load();
    if (mounted) _added(id, title);
  });

  void _added(String id, String title, {bool later = false}) => snack(
    context,
    [later ? 'Für morgen angelegt: $title' : 'Angelegt: $title', if (_behind(id)) _underAll].join('. '),
    undo: () => db.deleteTask(id),
  );

  Future<void> _prepare(DayEvent e) async {
    final title = e.title.trim();
    await _once('prep:$title', () async {
      final id = await db.saveAppointment(
        title: title,
        at: e.start,
        kind: apptKind(title: title),
      );
      if (mounted) await openPrep(context, db, id);
    });
  }

  // der Termin kann seit der Erinnerung gelöscht sein
  Future<void> _prepFor(String id) async {
    final appts = await db.liveAppointments();
    if (!mounted) return;
    if (!appts.any((a) => a.id == id)) return snack(context, apptGone);
    await openPrep(context, db, id);
  }

  Future<void> _fullDay() => _once('fullDay', () async {
    final day = _today!.day;
    await db.setGoalDay(day, 1);
    if (mounted) snack(context, 'Für heute reicht eine Sache.', undo: () => db.clearGoalDay(day));
    await _load();
  });

  Future<void> _welcomed({required bool easy}) => _rearrange('back', () async {
    // kurz nach 04:00 steht noch der alte Tag da, gemeint ist der neue
    final day = await db.today();
    final (before, lowered) = await db.transaction(() async {
      final before = (await db.prefs()).backDay;
      final lower = easy && await db.goalOn(day) > 1;
      if (lower) await db.setGoalDay(day, 1);
      await db.setBackDay(day);
      return (before, lower);
    });
    if (!mounted) return;
    snack(
      context,
      easy ? 'Für heute reicht eine Sache.' : 'Dein Ziel bleibt, wie es ist.',
      undo: () => _once(
        'unback',
        () => db.transaction(() async {
          if (lowered) await db.clearGoalDay(day);
          await db.setBackDay(before);
        }),
      ),
    );
  });

  // nur einmal: wer ablehnt, findet beides danach in den Einstellungen
  Future<void> _setUp({required bool pings}) async {
    _asked = true;
    final wakes = widget.replanner.waker != null && (await db.activeWake()).alarms.isNotEmpty;
    if (!pings && !wakes) {
      _asked = false;
      return;
    }
    final notify = !await widget.notifier.permitted();
    final battery = !await widget.notifier.ignoresBattery();
    if (!mounted) return;
    // liegt etwas über Heute, fragt der nächste Load
    if ((notify || battery) && !_onTop) {
      _asked = false;
      return;
    }
    final asked = db.savePrefs(const SettingsCompanion(notifyAsked: Value(true)));
    if (!notify && !battery) return asked;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _SetupSheet(notifier: widget.notifier, notify: notify, battery: battery, wakes: wakes),
    );
    await asked;
    // eben erst abgelehnt, die Zeile dazu wartet bis morgen
    if (!await widget.notifier.permitted()) await db.dismissHint(await db.today(), _muteKey);
    if (mounted) await _load();
  }

  // auch ohne Änderung neu laden, inzwischen kann es 18 Uhr sein
  Future<void> _askToday() async {
    final done = await showTokenSheet(context, widget.live, (day) => tokenActions(db, day), askToday: true);
    if (done != null && mounted) snack(context, done);
    await _load();
  }

  Future<void> _openTokens() async {
    await showTokenSheet(context, widget.live, (day) => tokenActions(db, day));
    await _load();
  }

  Future<void> _week() => _once('week', () async {
    final day = _today!.day;
    await db.dismissHint(day, 'week-row');
    if (mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) =>
              ReviewScreen(db: db, monday: mondayOf(day), onPlan: _today!.prefs.weekPlanOn ? _openWeekPlan : null),
        ),
      );
    }
    await _load();
  });

  Future<void> _openWeekPlan() => openWeekPlan(
    context,
    db,
    widget.live,
    widget.calendars,
    onAreas: () => Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => AreasScreen(db: db, boegen: widget.boegen, watch: widget.watch),
      ),
    ),
  );

  Future<void> _planWeek() => _once('week', () async {
    await db.dismissHint(_today!.day, 'week-row');
    if (mounted) await _openWeekPlan();
    await _load();
  });

  Future<void> _night() => _once('night', () async {
    await showSleepDiary(context, db, _today!.day, watch: widget.watch, onUndo: _load);
    await _load();
  });

  // hält auch „Eintragen“ fest, das nach dem Tipp an derselben Stelle steht
  Future<void> _connect() async {
    if (!_tapped.add('night')) return;
    final watch = widget.watch!;
    await watch.setOn(true);
    _tapped.remove('night');
    if (mounted && watch.last?.day != _today!.day) {
      snack(context, 'Noch kein Schlaf da. Was fehlt, steht unter „Eintragen“.');
    }
  }

  void _noWatch() {
    final watch = widget.watch!..offer(answered: true);
    snack(context, 'Das geht später auch unter „Eintragen“.', undo: () => watch.offer(answered: false));
  }

  Widget _nightRow(Today today) => widget.watch?.offers ?? false
      ? _Suggestion(
          text: 'Soll dein Schlaf von der Uhr kommen?',
          action: ('Verbinden', Icons.watch_rounded),
          onAction: _connect,
          onDismiss: _noWatch,
        )
      : _Suggestion(
          text: today.watched == null ? nightQuestion : '$nightQuestion ${nightText(today.watched!)} von der Uhr.',
          action: today.watched == null ? ('Eintragen', Icons.edit_rounded) : ('Ansehen', Icons.arrow_forward_rounded),
          onAction: _night,
          onDismiss: () => _dismiss('night-row'),
        );

  Future<void> _session(Appointment a) => _once('session', () async {
    await showSessionSheet(context, db, a, onUndo: _load);
    await _load();
  });

  Future<void> _fillIn(String id) => _once('q', () async {
    final bogen = (await widget.boegen()).firstWhere((b) => b.id == id);
    if (mounted) await openQuestionnaire(context, db, bogen);
    await _load();
  });

  Future<void> _eat(Dish dish) => _rearrange('food', () async {
    final id = await eatDish(db, dish);
    if (mounted) snack(context, 'Eingetragen: ${dish.name}', undo: () => db.deleteMeal(id));
  });

  Future<void> _evening() => _once('check', () async {
    await showEveningCheck(context, db, _today!.day, onUndo: _load);
    await _load();
  });

  // mit dem letzten Teilschritt in einer Transaktion, sonst lädt die Liste zweimal
  Future<bool> _complete(TodayTask t, [Subtask? lastStep]) async {
    final asked = _today!.asksProof(t) ? askedProof(t.task) : Proof.none;
    // vor der Frage, nach 04:00 zählt noch der Tag des Tipps
    final (day, zone) = await _dayAndZone();
    Future<void> write(ProofDraft proof) => db.transaction(() async {
      if (lastStep != null) await db.markStep(lastStep.id, t.period);
      await db.complete(t.task.id, day, zone, proof: proof);
    });
    switch (asked) {
      case Proof.note:
        if (!mounted || !await showNoteSheet(context, title: t.task.title, write: write)) return false;
      case Proof.photo:
        if (!mounted) return false;
        final proof = await _kit.prove(context, db, title: t.task.title);
        if (proof == null) return false;
        try {
          await write(proof);
        } catch (_) {
          if (proof.photo case final path?) await PhotoFiles(db.dir!).drop([path]);
          rethrow;
        }
      case Proof.timer:
        // räumt auch eine Sitzung weg, deren Aufgabe es nicht mehr gibt
        await _finish();
        final other = (await db.focusRun())?.taskId;
        final running = other == null ? null : (await db.task(other)).title;
        final last = _runs == null ? null : await _ahead(_runs.state);
        // zuerst ansehen, der Timer nähme dem Ergebnis sonst Aufgabe und Nachweis weg
        if (last?.done case final done?) {
          if (!mounted || await showRoundDone(context, db, done) != RoundEnd.closed) return false;
        }
        if (!mounted) return false;
        final ticked = await showTimerSheet(
          context,
          title: t.task.title,
          minutes: t.task.timerMin!,
          running: running,
          round: last?.live != null,
          start: () => _startFocus(t, lastStep, day),
          write: write,
        );
        if (!ticked) return _openFocus(t);
      case Proof.place when widget.walker != null:
        final id = t.task.placeId;
        final place = id == null ? null : await db.place(id);
        if (!mounted) return false;
        final walker = widget.walker!;
        final ticked = await showPlaceSheet(
          context,
          title: t.task.title,
          placeId: place?.id,
          walker: walker,
          fixes: walker.fixes,
          check: (at) =>
              proofNear(spotLat: place!.lat, spotLon: place.lon, lat: at.lat, lon: at.lon, accuracyM: at.accuracyM),
          keep: (at) =>
              db.transaction(() async => write(ProofDraft.place(await db.savePlace(t.task.id, t.task.title, at)))),
          write: write,
        );
        if (!ticked) return false;
      case Proof.none || Proof.place:
        await write(ProofDraft.none);
    }
    if (!mounted) return true;
    snack(
      context,
      'Erledigt: ${t.task.title}',
      undo: () => db.transaction(() async {
        await db.undo(t.task.id, day);
        if (lastStep != null) await db.markStep(lastStep.id, null);
      }),
    );
    return true;
  }

  Future<void> _startFocus(TodayTask t, Subtask? lastStep, String day) async {
    if (!await widget.notifier.permitted()) await widget.notifier.requestPermission();
    await db.startFocus(t, lastStep: lastStep, day: day, now: widget.now());
    // nicht erst nach der halben Sekunde, vielleicht geht das Handy gleich in die Tasche
    unawaited(widget.replanner.replan());
  }

  Future<bool> _openFocus(TodayTask t) async {
    final run = await db.focusRun();
    if (run?.taskId != t.task.id || !mounted) return false;
    ({String title, Future<void> Function() undo})? done;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => FocusScreen(
          title: t.task.title,
          cover: AreaCover(t.task.area, size: 96, sym: taskSym(t.task.title)),
          startedAt: run!.startedAt,
          minutes: run.minutes,
          onTick: () async {
            final (_, zone) = await _dayAndZone();
            done = await db.finishFocus(widget.now(), zone, early: true);
          },
          onStop: db.stopFocus,
          now: widget.now,
        ),
      ),
    );
    if (done case final done? when mounted) snack(context, 'Erledigt: ${done.title}', undo: done.undo);
    return done != null;
  }

  Future<bool> _untick(TodayTask t) async {
    await db.undo(t.task.id, t.day);
    // ohne Nachweis reicht ein neuer Haken
    if (mounted && t.proofToday != Proof.none) {
      snack(context, 'Zurückgenommen: ${t.task.title}', undo: () => db.restoreDone(t.task.id, t.day));
    }
    return true;
  }

  // write sagt, ob sich etwas geändert hat
  Future<void> _tick(String id, Future<bool> Function() write, [Duration pause = const Duration(seconds: 1)]) async {
    if (_moving || _rings.blocks(id, pause)) return;
    await _once('tick:$id', () async {
      try {
        if (!await write()) return _rings.free(id);
      } catch (_) {
        _rings.free(id);
        rethrow;
      }
      // mit der vorletzten offenen verschwindet „Nur eine Sache“ und alles rückt hoch
      _settle();
    });
  }

  Future<void> _ring(TodayTask t, {required bool done}) => _tick(t.task.id, () {
    if (done) return _untick(t);
    return t.focus == null ? _complete(t) : _openFocus(t);
  });

  // nach dem Neuladen steht die nächste Einnahme am selben Haken, ein schneller zweiter Tipp nähme sie mit
  Future<void> _take(TodayMed m) async {
    if (_moving) return;
    final day = _today!.day;
    var slot = m.nextSlot!;
    if (isSplit(m.openPlan)) {
      if (_rings.blocks(m.med.id, const Duration(seconds: 2))) return;
      final over = ValueNotifier(false);
      void check() => over.value = _today!.day != day;
      widget.live.addListener(check);
      final int? picked;
      try {
        picked = await pickOpenSlot(context, name: m.med.name, open: m.openPlan, over: over);
      } finally {
        widget.live.removeListener(check);
      }
      // die Auswahl selbst darf an der Sperre nicht hängen bleiben
      _rings.free(m.med.id);
      if (picked == null || !mounted) return;
      final still = await db.today() == day;
      if (!mounted) return;
      if (!still) return snack(context, newDayTap);
      slot = picked;
    }
    await _tick(m.med.id, () async {
      final n = m.piecesAt(slot);
      final id = await db.take(m.med.id, day, slot, n);
      if (!mounted) return true;
      snack(
        context,
        [
          'Genommen: ${m.med.name}',
          if (m.slots.length > 1) slotLabel(slot),
          if (isSplit(m.plan)) pieceText(n),
        ].join(', '),
        // über die Zeile, denn die Zeit kann inzwischen verschoben sein
        undo: () => db.undoIntake(id),
      );
      return true;
    }, const Duration(seconds: 2));
  }

  // dieselbe Sperre wie oben, sonst nimmt ein Doppeltipp die Tablette gleich wieder zurück
  Future<void> _untake(TodayMed m) => _tick(m.med.id, () async {
    await db.undoTake(m.med.id, _today!.day, m.lastTaken!);
    return true;
  }, const Duration(seconds: 2));

  Future<void> _openMed(Med med) async {
    if (_moving) return;
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) => MedEditorScreen(db: db, med: med),
      ),
    );
    if (edited != null && edited.deleted && mounted) {
      snack(context, 'Abgesetzt: ${med.name}', undo: () => db.resumeMed(med.id));
    }
  }

  Future<void> open(TodayTask? t) async {
    if (t != null && _moving) return;
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) => EditorScreen(db: db, prefs: _today!.prefs, task: t?.task, steps: t?.steps ?? const []),
      ),
    );
    if (edited == null || !mounted) return;
    if (edited.deleted) {
      snack(context, 'Gelöscht: ${t!.task.title}', undo: () => db.restoreTask(edited.id));
      return;
    }
    // Haushaltssachen stehen nie an
    if ((await db.task(edited.id)).roomId != null) return;
    await _load();
    if (!mounted) return;
    final today = _today!;
    final due = [...today.open, ...today.done].any((e) => e.task.id == edited.id);
    if (!due) return snack(context, 'Gespeichert. Heute steht sie nicht an.');
    if (today.calmView && !today.shown.any((e) => e.task.id == edited.id)) {
      return snack(context, 'Gespeichert. Für heute ist sie weggeräumt.');
    }
    if (_behind(edited.id)) snack(context, 'Gespeichert. $_underAll');
  }

  // offen, aber hinter „Nur eine Sache“
  bool _behind(String id) {
    final today = _today!;
    return today.one != null && today.one!.id != id && today.openIds.contains(id);
  }

  // ohne Rückmeldung, die nächste Sache steht gleich da
  Future<void> _otherChore(Task t) => _rearrange('chore', () => db.dismissHint(_today!.day, '$chorePrefix${t.id}'));

  void _pickGoal() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (sheet) => _GoalSheet(
        goal: _today!.prefs.dailyGoal,
        onPick: (n) {
          db.setGoal(n, nextDay(_today!.day));
          Navigator.pop(sheet);
        },
      ),
    );
  }

  Future<void> check(TodayTask t) {
    final step = t.current;
    // der nächste Teilschritt soll keine Sekunde warten müssen
    return _tick(step?.id ?? t.task.id, () async {
      if (t.focus != null) return _openFocus(t);
      if (step == null || t.lastStepLeft) return _complete(t, step);
      await db.markStep(step.id, t.period);
      if (mounted) snack(context, 'Erledigt: ${step.title}', undo: () => db.markStep(step.id, null));
      return true;
    });
  }

  Future<void> _showNews(List<String> news) async {
    unawaited(widget.updates!.closeNews());
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _NewsSheet(news),
    );
  }

  void _openHelp() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => HelpScreen(db: db, today: widget.live),
    ),
  );

  Future<void> _swapSeen(Swap swap) async {
    setState(() => _swap = null);
    if (swap == Swap.joinLeft) return dropLeft(Left.join);
    if (swap != Swap.healthLeft) return;
    await dropLeft(Left.health);
    if (await readLeft(Left.join) && mounted) setState(() => _swap = Swap.joinLeft);
  }

  @override
  Widget build(BuildContext context) {
    final today = _today;
    if (today == null) {
      if (_failure case final e?) return CantOpenScreen(updates: widget.updates, cause: e, restorer: widget.restorer);
      return _slow ? CantOpenScreen.slow(updates: widget.updates) : const Scaffold();
    }
    if (today.fresh) return Onboarding(db: db, restorer: widget.restorer, updates: widget.updates);

    final p = Palette.of(context);
    final sides = sideInset(context);
    final next = today.next;
    final s = today.standing;
    // nur solange heute noch offen ist; nach dem Tipp ist das Ziel 1 und der Vorschlag weg
    final fullDay =
        s != null &&
        s.today == DayStatus.open &&
        // abends lohnt es nicht mehr, das Ziel zu senken
        !today.checkDue &&
        today.one == null &&
        !today.dismissed.contains('fullDay') &&
        fullDayHint(minutes: _busyMin, goalToday: s.goalToday);
    final check =
        today.checkDue && (today.moodOn || today.sleepOn) && !today.checkDone && !today.dismissed.contains('check-row');
    final week = today.weekRowDue && today.weekReviewOn && s != null && !today.dismissed.contains('week-row');
    final night = today.nightDue && !today.dismissed.contains('night-row');
    final sessions = today.sessionsDue.where((a) => !today.dismissed.contains('session-row:${a.id}'));
    final now = widget.now();
    final events = _events.where((e) => e.end.isAfter(now)).toList();
    final agenda = _agenda(today).where((i) => !i.over(now)).toList();
    final words = keywords(today.prefs);
    // mit Bereich Termine wird aus dem Vorschlag ein Termin statt einer Aufgabe
    final prep = today.prefs.calendarOn && today.apptsOn;
    // je Aufgabentitel ein Vorschlag, auch wenn der Termin zweimal im Kalender steht; ab Terminbeginn ist es zu spät
    final asks = <String, DayEvent>{};
    for (final e in events) {
      final task = 'Fragen für ${e.title.trim()} aufschreiben';
      if (e.start.isAfter(now) &&
          words.any(e.title.toLowerCase().contains) &&
          !agenda.any((i) => i.event == e && i.own?.kind == OwnKind.appt) &&
          !(prep ? today.appointmentTitles.contains(e.title.trim()) : today.titles.contains(task)) &&
          !today.dismissed.contains('ask:$task')) {
        asks.putIfAbsent(task, () => e);
      }
    }

    final due = today.questionnairePicks.isEmpty || today.dismissed.contains('q-row')
        ? null
        : questionnaireDue(
            picks: today.questionnairePicks,
            today: today.day,
            // welche von mehreren Fragen dasteht, entscheidet quietRow
            othersVisible: false,
          );
    final idea = today.chore == null && !today.dismissed.contains('idea-row') ? today.idea : null;
    final food = today.food;
    final dish = food?.dish;
    final ready = food?.ready;
    final justEat = food != null && !food.planned && dish?.effort == Effort.none;
    final foodKey = foodRowKey(quiet: s?.quietToday ?? false);
    // nie zwei Fragen zugleich; ist eine beantwortet, rückt die nächste nach
    final questions = [
      if (_deadline case final next?)
        (
          RowKind.deadline,
          DeadlineRow(
            next: next,
            now: now,
            onPlan: () => _rearrange('deadline', () => planDeadline(context, db, next)),
            onDismiss: () => _rearrange('deadline', () => quietDeadline(context, db, next)),
          ),
        ),
      if (today.welcome)
        (
          RowKind.comeback,
          _Suggestion(
            text: 'Schön, dass du da bist. Heute reicht eine Sache.',
            action: ('So machen', Icons.check_rounded),
            onAction: () => _welcomed(easy: true),
            extra: today.prefs.signsOn
                ? TextButton.icon(
                    onPressed: () => openMyPlan(Navigator.of(context), db, onHelp: (_) => _openHelp()),
                    icon: Icon(planIcon, size: iconSize(context)),
                    label: const Text(myPlan),
                  )
                : null,
            onDismiss: () => _welcomed(easy: false),
          ),
        ),
      for (final a in sessions)
        (
          RowKind.session,
          _Suggestion(
            text: sessionQuestion,
            about: a.id,
            action: ('Eintragen', Icons.edit_rounded),
            onAction: () => _session(a),
            onDismiss: () => _dismiss('session-row:${a.id}'),
          ),
        ),
      for (final due in _journeys)
        (
          due.row.meds == MedHint.short ? RowKind.journeyShort : RowKind.journey,
          _Suggestion(
            text: journeyText(due),
            about: due.journey.id,
            action: ('Ansehen', Icons.arrow_forward_rounded),
            onAction: () => _openJourney(due.journey.id),
            onDismiss: () => _dismiss(journeyKey(due)),
          ),
        ),
      if (night) (RowKind.night, _nightRow(today)),
      if (fullDay)
        (
          RowKind.fullDay,
          _Suggestion(
            text: 'Voller Tag. Heute reicht eine Sache?',
            action: ('Ziel heute auf 1', Icons.flag_rounded),
            onAction: _fullDay,
            onDismiss: () => _dismiss('fullDay'),
          ),
        ),
      // steht bei den Terminen, nicht hier oben
      if (asks.isNotEmpty) (asks.values.any((e) => e.start.hour < 12) ? RowKind.askEarly : RowKind.ask, null),
      if (check)
        (
          RowKind.check,
          _Suggestion(
            text: 'Wie war dein Tag?',
            action: ('Eintragen', Icons.edit_rounded),
            onAction: _evening,
            onDismiss: () => _dismiss('check-row'),
          ),
        ),
      if (week)
        (
          RowKind.week,
          _Suggestion(
            text: weekRowText,
            action: ('Ansehen', Icons.arrow_forward_rounded),
            onAction: _week,
            onDismiss: () => _dismiss('week-row'),
          ),
        )
      else if (today.weekAsk)
        (
          RowKind.week,
          _Suggestion(
            text: weekAskText,
            action: ('Ansehen', Icons.arrow_forward_rounded),
            onAction: _planWeek,
            onDismiss: () => _dismiss('week-row'),
          ),
        ),
      if (_hint case final hint?)
        (
          RowKind.signs,
          SignsRow(key: ValueKey(hint.text), db: db, day: today.day, hint: hint, onHelp: (_) => _openHelp()),
        ),
      if (_gift case final gift?)
        (
          RowKind.gift,
          GiftRow(
            key: ValueKey(gift.text),
            ask: gift,
            onShow: _openGifts,
            // das Ablehnen gilt länger als heute und steht bei der Person, nicht in den ausgeblendeten Hinweisen
            onDismiss: () => _rearrange('gift', () => quietGiftRow(context, db, gift)),
          ),
        ),
      if (ready != null)
        (
          RowKind.foodReady,
          _Suggestion(
            text: stashRowText(ready),
            action: ('Nehme ich', Icons.check_rounded),
            onAction: () => _rearrange('food', () => eatReady(context, db, ready)),
            onDismiss: () => _dismiss(foodKey),
          ),
        ),
      if (food != null && dish != null)
        (
          food.warm || dish.effort == Effort.none ? RowKind.foodReady : RowKind.foodToCook,
          // was gekocht wird, trägt erst das Gericht ein, sonst fehlt der Topf
          _Suggestion(
            text: food.planned
                ? 'Heute gibt es ${dish.name}.${food.warm ? ' Nur warm machen.' : ''}'
                : ['Vielleicht ${dish.name}?', ?lastEaten(food.lastDay, today.day)].join(' '),
            action: justEat ? ('Gibt es', Icons.check_rounded) : ('Ansehen', Icons.arrow_forward_rounded),
            onAction: () => justEat ? _eat(dish) : openDish(context, db, widget.live, dish, scan: widget.scan),
            onDismiss: () => _dismiss(foodKey),
          ),
        ),
      if (due != null)
        (
          RowKind.form,
          _Suggestion(
            text: 'Ein Fragebogen ist dran.',
            action: ('Ausfüllen', Icons.edit_rounded),
            onAction: () => _fillIn(due),
            onDismiss: () => _dismiss('q-row'),
          ),
        ),
      if (_checkup case final ask?)
        (
          RowKind.checkup,
          CheckupRow(
            key: ValueKey(ask.id),
            ask: ask,
            onShow: _openHealth,
            onLater: () => _rearrange('checkup', () => quietCheckupRow(context, db, ask)),
          ),
        ),
      if (_cabinet)
        (
          RowKind.cabinet,
          CheckupRow(
            key: const ValueKey('hausapotheke'),
            ask: const (id: 'hausapotheke', text: cabinetOver),
            onShow: _openCabinet,
            onLater: () => _rearrange('cabinet', () => quietCabinetRow(context, db)),
          ),
        ),
      if (_car case final ask?)
        (
          RowKind.car,
          _Suggestion(
            text: carText(ask, now),
            action: ('Als Aufgabe anlegen', Icons.add_rounded),
            onAction: () => _rearrange('car', () => planCar(context, db, ask)),
            dismiss: 'Später',
            onDismiss: () => _rearrange('car', () => quietCarRow(context, db, ask, now)),
          ),
        ),
      if (_outing case final outing?)
        (RowKind.booklet, OutingPhotosRow(key: ValueKey(outing.id), db: db, outing: outing, day: today.day)),
      if (_month case final month?)
        (
          RowKind.booklet,
          MonthRow(db: db, month: month, day: today.day, addPhoto: (_) => pickMonthPhoto(db), walker: widget.walker),
        ),
      if (_plant case final ask?)
        (RowKind.plant, PlantRow(ask: ask, onShow: _openPlants, onDismiss: () => _dismiss(plantRowKey))),
      if (_sky case final sky?)
        (
          RowKind.sky,
          _Suggestion(
            text: sky,
            action: ('Ansehen', Icons.arrow_forward_rounded),
            onAction: _openSky,
            onDismiss: () => _dismiss(skyRowKey),
          ),
        ),
      // steht bei der leeren Liste, nicht hier oben
      if (idea != null)
        (
          RowKind.idea,
          _Suggestion(
            text: 'Vielleicht „$idea“?',
            action: ('Ansehen', Icons.arrow_forward_rounded),
            onAction: () => _activities(idea),
            onDismiss: () => _dismiss('idea-row'),
          ),
        ),
    ];
    final trips = _journeys.iterator;
    final picked = quietRow(
      candidates: [
        for (final (kind, _) in questions)
          RowCandidate(
            kind: kind,
            days: switch (kind) {
              RowKind.deadline => daysLeft(_deadline!, now),
              RowKind.car => plaqueLeft(_car!, now),
              RowKind.journey || RowKind.journeyShort => (trips..moveNext()).current.row.days,
              _ => null,
            },
          ),
      ],
      dayIsQuiet: s?.quietToday ?? false,
      backToday: today.backToday,
    );
    final question = picked == null ? null : questions[picked];

    // was von der App selbst kommt, wartet an einem Tag mit Ruhe
    final calm = s != null && (restShown(s) || s.quietToday);
    final news = calm ? null : _update?.news;
    final newer = !calm && (_update?.newer ?? false) && !today.dismissed.contains('update-row');
    // an einem ruhigen Tag erinnert Kriegich nur an Medikamente, vor der ersten Frage steht noch das Blatt an
    final tasksPing = today.prefs.remindersOn && today.withReminder && today.small == null && !(s?.quietToday ?? false);
    final mutedPings = _muted && today.prefs.notifyAsked && (tasksPing || today.meds.isNotEmpty);

    Widget row(TodayTask t) {
      final done = today.done.contains(t);
      return TrackRow(
        key: ValueKey(t.task.id),
        area: t.task.area,
        sym: taskSym(t.task.title),
        title: t.task.title,
        meta: t.focus != null
            ? runsText(t.focus!.endsAt)
            : t.task.id == _roundTask && !done
            ? roundMeta(_round!.live!)
            : t == next && t.steps.isNotEmpty
            ? '${areaLabels[t.task.area]} · ${t.steps.where(t.stepDone).length} von ${t.steps.length} Schritten'
            : t.task.roomId != null
            ? choreLine(t.task, room: today.roomNames[t.task.roomId])
            : metaLine(t.task, t.due, t.day),
        titleColor: done
            ? p.inkSoft
            : t == next
            ? p.now
            : null,
        struck: done,
        onTap: () => open(t),
        trailing: CheckRing(
          done: done,
          label: done
              ? '${t.task.title}, erledigt. Zurücknehmen'
              : t.focus == null
              ? '${t.task.title} abhaken'
              : focusOpenLabel(t.task.title),
          onTap: () => _ring(t, done: done),
        ),
      );
    }

    Widget wordButton(IconData icon, String word, VoidCallback onTap, {String? spoken}) => TextButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word, semanticsLabel: spoken),
    );

    Widget oneRow(OneThing one) => Padding(
      key: _oneKey,
      // fluchtet mit dem Titel wie unter der Haushaltssache
      padding: const EdgeInsets.fromLTRB(86 - 12, 0, 8, 8),
      child: Wrap(
        children: [
          if (one.more)
            wordButton(
              Icons.shuffle_rounded,
              'Etwas anderes',
              _otherThing,
              spoken: 'Etwas anderes statt ${next!.task.title}',
            ),
          wordButton(Icons.unfold_more_rounded, 'Alle zeigen', _allThings),
        ],
      ),
    );

    Widget choreRow(TodayChore c) {
      final t = c.entry.task;
      final size = iconSize(context);
      return Column(
        key: _choreKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TrackRow(
            area: t.area,
            sym: taskSym(t.title),
            title: t.title,
            meta: choreLine(t, room: today.roomNames[t.roomId]),
            onTap: () => open(c.entry),
            trailing: CheckRing(done: false, label: '${t.title} abhaken', onTap: () => _ring(c.entry, done: false)),
          ),
          Padding(
            // 12 Innenabstand des Textknopfs abgezogen, so fluchtet er mit dem Titel
            padding: const EdgeInsets.fromLTRB(86 - 12, 0, 8, 8),
            child: Wrap(
              children: [
                if (c.more)
                  TextButton.icon(
                    onPressed: () => _otherChore(t),
                    icon: Icon(Icons.refresh_rounded, size: size),
                    label: Text('Andere Sache', semanticsLabel: 'Andere Sache statt ${t.title}'),
                  ),
                TextButton.icon(
                  onPressed: () => openHousehold(context, db),
                  icon: Symbol(Sym.house, size: size, ink: p.ink, spark: p.ground),
                  label: const Text('Alle Räume'),
                ),
                TextButton.icon(
                  onPressed: () => _dismiss('chore-row'),
                  style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                  icon: Icon(Icons.close_rounded, size: size),
                  label: Text('Heute nicht', semanticsLabel: '${t.title} heute nicht'),
                ),
              ],
            ),
          ),
        ],
      );
    }

    Widget medRow(TodayMed m) {
      final name = m.med.name;
      return Column(
        key: ValueKey('med-${m.med.id}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TrackRow(
            area: Area.koerper,
            sym: Sym.pill,
            title: name,
            meta: _medMeta(m),
            titleColor: m.done ? p.inkSoft : null,
            struck: m.done,
            onTap: () => _openMed(m.med),
            trailing: CheckRing(
              done: m.done,
              label: m.done
                  ? '$name, für heute genommen. Zurücknehmen'
                  : isSplit(m.openPlan)
                  ? '$name abhaken, Uhrzeit wählen'
                  : '$name ${slotAt(m.nextSlot!)} abhaken',
              onTap: () => m.done ? _untake(m) : _take(m),
            ),
          ),
          // ohne Icon und ohne Signalfarbe, eingerückt unter den Titel
          if (m.stock case final s? when s.low)
            Padding(
              padding: const EdgeInsets.fromLTRB(86, 0, 20, 10),
              child: Text(stockLine(name, s), style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.ink)),
            ),
          if (m.canOrder && today.ordersOn)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(86 - 12, 0, 8, 8),
                child: wordButton(
                  Icons.add_rounded,
                  'Rezept holen',
                  () => _order(m.med),
                  spoken: 'Rezept holen für $name',
                ),
              ),
            ),
        ],
      );
    }

    // der Schlüssel sitzt auch außen an der Zeile, daran findet die Liste sie wieder
    final entries = <(Key, Widget Function())>[
      for (final t in today.shown) (ValueKey(t.task.id), () => row(t)),
      if (today.calmView && _called?.$1 == today.day)
        for (final t in [...today.open, ...today.done])
          if (t.task.id == _called!.$2 && !today.shown.contains(t)) (ValueKey(t.task.id), () => row(t)),
      if (today.one case final one?) (_oneKey, () => oneRow(one)),
      if (today.chore case final chore? when today.one == null) (_choreKey, () => choreRow(chore)),
      if (!today.calmView)
        for (final t in today.done) (ValueKey(t.task.id), () => row(t)),
    ];

    return Scaffold(
      body: Stack(
        children: [
          CustomScrollView(
            // solange gesprungen wird, steht die ganze Liste, sonst gibt es die Zeile weiter unten noch nicht
            scrollCacheExtent: _lit == null ? null : const ScrollCacheExtent.pixels(50000),
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: sides,
                  child: _Header(today: today, weather: widget.weather, onGoal: _pickGoal, onTokens: _openTokens),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8) + sides,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () => open(null),
                        icon: Icon(Icons.add_rounded, size: iconSize(context)),
                        label: const Text('Aufgabe'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _openHelp,
                        icon: Symbol(Sym.help, size: iconSize(context), ink: p.ink, spark: p.chip),
                        label: const Text('Hilfe'),
                      ),
                      if (_runs != null && _round?.live == null)
                        OutlinedButton.icon(
                          onPressed: () => _once('round', () => openRound(context, db, now: widget.now)),
                          icon: Symbol(Sym.broom, size: iconSize(context), ink: p.ink, spark: p.chip),
                          label: const Text(roundHeading),
                        ),
                    ],
                  ),
                ),
              ),
              if (_round case final round? when round.live != null || round.done != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 0) + sides,
                    child: RoundRow(
                      round: round,
                      now: widget.now,
                      onPhoto: () => _once('round', () => _runs!.rounds.open(round.live!.id)),
                      onStop: _stopRound,
                      onShow: () => _once('round', () => showRoundDone(context, db, round.done!)),
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20) + sides,
                  child: _Hints(
                    first: [
                      if (_swap case final swap?)
                        _Suggestion(
                          text: switch (swap) {
                            Swap.done => _restored ?? 'Deine Einträge sind wieder da.',
                            Swap.healthLeft =>
                              'Deine Einträge sind wieder da. Die Gesundheitsakte ließ sich nicht ganz übernehmen. '
                                  'Die alte Datei bleibt auf dem Handy.',
                            Swap.joinLeft =>
                              'Deine Einträge sind wieder da. Bergtour, Hütte, Schlaf, Puls, Training, Wege oder '
                                  'Hausapotheke ließen sich nicht ganz übernehmen. Heb die Sicherung auf, die alte Datei bleibt auf dem Handy.',
                            Swap.unusable => 'Das Einspielen hat nicht geklappt. Deine Einträge sind unverändert.',
                          },
                          dismiss: 'Schließen',
                          onDismiss: () => _swapSeen(swap),
                        ),
                      if (_wakeWarning case final warning? when !today.dismissed.contains('wake-row'))
                        _Suggestion(
                          text: warning,
                          action: ('Wecker ansehen', Icons.alarm_rounded),
                          onAction: widget.onWake,
                          onDismiss: () => _dismiss('wake-row'),
                        )
                      else if (_wakeWarning == null && mutedPings && !today.dismissed.contains(_muteKey))
                        _Suggestion(
                          text: 'Erinnerungen kommen gerade nicht an.',
                          action: ('Einschalten', Icons.notifications_active_rounded),
                          onAction: widget.notifier.openSettings,
                          onDismiss: () => _dismiss(_muteKey),
                        ),
                    ],
                    trip: TripRow(
                      trips: shownTrips(_trips, today.dismissed),
                      jams: _stands,
                      prefs: today.prefs,
                      now: widget.now,
                      onOpen: _openTrips,
                      onDismiss: (id) => _dismiss(tripRowKey(id)),
                    ),
                    last: [
                      if (_unsaved[_phase] case final line? when !calm && !today.dismissed.contains('server-row'))
                        _Suggestion(
                          text: line,
                          action: ('Ansehen', Icons.arrow_forward_rounded),
                          onAction: _openServer,
                          onDismiss: () => _dismiss('server-row'),
                        ),
                      if (news != null)
                        _Suggestion(
                          text: 'Kriegich ist aktualisiert.',
                          action: news.isEmpty ? null : ('Was ist neu', Icons.arrow_forward_rounded),
                          onAction: () => _showNews(news),
                          dismiss: 'Schließen',
                          onDismiss: widget.updates!.closeNews,
                        ),
                      if (newer)
                        _Suggestion(
                          text: 'Neue Version da.',
                          action: ('Ansehen', Icons.arrow_forward_rounded),
                          onAction: () => openUpdates(context, widget.updates!),
                          onDismiss: () => _dismiss('update-row'),
                        ),
                      if (_backup && !calm && news == null && !newer && question == null)
                        _Suggestion(
                          text: 'Speicher mal wieder eine Sicherung. Dann ist nichts weg, wenn das Handy kaputtgeht.',
                          action: ('Sicherung speichern', Icons.save_alt_rounded),
                          onAction: () => _rearrange('backup', () => showBackupSheet(context, db)),
                          dismiss: 'Später',
                          onDismiss: () => _rearrange('backup', () => db.quietBackup(today.day, days: 7)),
                        ),
                    ],
                    standing: s,
                    calm: today.calmView,
                    question: question?.$1 == RowKind.idea ? null : question?.$2,
                  ),
                ),
              ),
              if (agenda.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8) + sides,
                    child: _AgendaAsks(
                      agenda: Agenda(items: agenda, now: now, onOpen: _openOwn, onAll: _wholeDay),
                      asks: asks,
                      asking: const [RowKind.askEarly, RowKind.ask].contains(question?.$1),
                      action: prep
                          ? ('Vorbereiten', Icons.edit_note_rounded)
                          : ('Als Aufgabe anlegen', Icons.add_rounded),
                      onAsk: prep ? (task) => _prepare(asks[task]!) : _ask,
                      onNoAsk: (task) => _dismiss('ask:$task'),
                    ),
                  ),
                ),
              if (today.meds.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: sides,
                    child: const Heading('Medikamente', padding: EdgeInsets.fromLTRB(20, 12, 20, 2)),
                  ),
                ),
                SliverPadding(
                  padding: sides,
                  sliver: SliverList.builder(
                    itemCount: today.meds.length,
                    itemBuilder: (context, i) {
                      final id = 'med-${today.meds[i].med.id}';
                      return Spot(key: ValueKey(id), lit: _lit == id, child: medRow(today.meds[i]));
                    },
                    findChildIndexCallback: (key) {
                      final i = today.meds.indexWhere((m) => ValueKey('med-${m.med.id}') == key);
                      return i < 0 ? null : i;
                    },
                  ),
                ),
                if (!today.calmView)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: sides,
                      child: const Heading('Aufgaben', padding: EdgeInsets.fromLTRB(20, 12, 20, 2)),
                    ),
                  ),
              ],
              if (today.open.isEmpty && today.done.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 0) + sides,
                    child: today.hasTasks
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Heute steht nichts an.', style: Theme.of(context).textTheme.bodyLarge),
                              if (question case (RowKind.idea, final line?)) ...[const SizedBox(height: 4), line],
                            ],
                          )
                        : _EmptyStart(db: db),
                  ),
                ),
              if (today.small case final small?)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: sides,
                    child: SmallDay(
                      db: db,
                      view: small,
                      onUnfold: today.calmView ? () => _show(calmOpenKey) : null,
                      onHelp: (_) => _openHelp(),
                    ),
                  ),
                )
              else if (today.calmView)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: sides,
                    child: CalmList(
                      text: today.meds.isEmpty && agenda.isEmpty && entries.isEmpty
                          ? 'Für heute ist alles weggeräumt.'
                          : 'Für heute ist alles andere weggeräumt.',
                      buttons: [wordButton(Icons.unfold_more_rounded, 'Doch etwas machen', () => _show(calmOpenKey))],
                    ),
                  ),
                ),
              if (today.one == null && !today.calmView && today.shown.length > 1)
                SliverToBoxAdapter(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20 - 12) + sides,
                      child: wordButton(Icons.filter_1_rounded, 'Nur eine Sache', () => _show(oneThingKey)),
                    ),
                  ),
                ),
              if (entries.isNotEmpty)
                SliverPadding(
                  padding: sides,
                  sliver: SliverList.builder(
                    itemCount: entries.length,
                    itemBuilder: (context, i) {
                      final (key, entry) = entries[i];
                      if (key == _oneKey || key == _choreKey) return entry();
                      return Spot(key: key, lit: _lit != null && key == ValueKey(_lit!), child: entry());
                    },
                    // erledigte Zeilen rutschen ans Ende, ohne das verliert TalkBack dabei den Fokus
                    findChildIndexCallback: (key) {
                      final i = entries.indexWhere((e) => e.$1 == key);
                      return i < 0 ? null : i;
                    },
                  ),
                ),
              if (today.canFold)
                SliverToBoxAdapter(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20 - 12) + sides,
                      child: wordButton(Icons.unfold_less_rounded, 'Wieder einklappen', _fold),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
            ],
          ),
          // beim Scrollen soll keine Liste unter den Statusleisten-Symbolen durchlaufen
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: MediaQuery.paddingOf(context).top,
            child: ColoredBox(color: p.ground),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.today, required this.weather, required this.onGoal, required this.onTokens});

  final Today today;
  final Weather? weather;
  final VoidCallback onGoal;
  final VoidCallback onTokens;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final stat = type.titleSmall!;
    final s = today.standing;
    // ohne Standing (noch kein Ziel) wird selbst gezählt, sonst entscheidet Rust
    final goal = s?.goalToday ?? today.goal;
    final reached = s?.doneToday ?? today.done.length + today.meds.where((m) => m.done).length;
    final met = s == null ? reached >= goal : s.today == DayStatus.reached;
    // nach „Beenden“ bleibt der Tag frei, obwohl die Aufgaben wieder dastehen
    final free = s?.today == DayStatus.free && s?.goalToday == 0;
    final open = today.open.length + today.meds.where((m) => !m.done).length;
    final left = met
        ? 'geschafft'
        : today.one != null
        ? 'Eine Sache reicht'
        : switch (open) {
            0 => 'nichts offen',
            _ => '$open offen',
          };

    return SafeArea(
      bottom: false,
      left: false,
      right: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 8, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (weather case final weather?)
                  ListenableBuilder(
                    listenable: weather,
                    builder: (_, _) => DayCover(
                      weekday: weekdayOf(today.day),
                      turn: photoTurn(DateTime.parse(today.day)),
                      scene: weather.scene(today.prefs.timeZone),
                    ),
                  )
                else
                  DayCover(weekday: weekdayOf(today.day)),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(dayAndMonth(today.day), style: type.labelSmall!.copyWith(color: p.inkSoft)),
                      Semantics(header: true, child: Text('Heute', style: type.displaySmall)),
                      if (today.calmView)
                        Text('Heute ist Ruhe', style: stat)
                      else
                        _Tap(
                          label: free
                              ? 'Heute ist nichts fällig. Tagesziel ändern'
                              : met
                              ? 'Tagesziel erreicht, ändern'
                              : 'Tagesziel $reached von $goal, ändern',
                          onTap: onGoal,
                          child: free
                              ? Text('Heute ist nichts fällig', style: stat)
                              // mehr als das Ziel zählt nicht doppelt, „Ziel 4/1“ liest sich schief
                              : Text.rich(
                                  TextSpan(
                                    text: 'Ziel ',
                                    children: [
                                      TextSpan(
                                        text: '${met ? goal : reached}',
                                        style: TextStyle(color: p.now, fontWeight: FontWeight.w800),
                                      ),
                                      TextSpan(text: '/$goal · $left'),
                                    ],
                                  ),
                                  style: stat,
                                ),
                        ),
                      if (s != null) ...[
                        // bricht die Zeile um, steht der Punkt vorn in der zweiten Zeile statt hinten in der ersten
                        Semantics(
                          label: [
                            s.total == 1 ? '1 Tag gesamt' : '${s.total} Tage gesamt',
                            if (today.prefs.showStreak && s.streak > 0) '${s.streak} in Folge',
                          ].join(', '),
                          excludeSemantics: true,
                          child: IgnorePointer(
                            child: Wrap(
                              spacing: 4,
                              children: [
                                Text(s.total == 1 ? '1 Tag gesamt' : '${s.total} Tage gesamt', style: stat),
                                if (today.prefs.showStreak && s.streak > 0)
                                  Text('·\u00a0${s.streak}\u00a0in\u00a0Folge', style: stat),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        _Tap(
                          label: 'Tokens: ${s.tokens}. ${s.points} von ${s.pointsPerToken} Punkten',
                          onTap: onTokens,
                          radius: const BorderRadius.all(Radius.circular(14)),
                          child: Ink(
                            padding: const EdgeInsets.fromLTRB(12, 3, 6, 3),
                            decoration: BoxDecoration(
                              color: p.chip,
                              borderRadius: const BorderRadius.all(Radius.circular(14)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    s.tokens == 1 ? '1 Token' : '${s.tokens} Tokens',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: stat,
                                  ),
                                ),
                                Icon(Icons.chevron_right_rounded, size: 18, color: p.inkSoft),
                              ],
                            ),
                          ),
                        ),
                      ],
                      // die Tippfläche der Pille reicht bis hier, sie muss noch im Block liegen
                      const SizedBox(height: 12),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// unter den Knöpfen, damit „Hilfe“ mit und ohne Vorschlag an derselben Stelle steht
class _Hints extends StatelessWidget {
  const _Hints({
    required this.first,
    required this.trip,
    required this.last,
    required this.standing,
    required this.calm,
    required this.question,
  });

  final List<Widget> first;
  // kommt und geht von selbst, der Abstand darunter mit ihr
  final Widget trip;
  final List<Widget> last;
  final Standing? standing;
  // dann steht „Heute ist Ruhe“ schon im Kopf
  final bool calm;
  final Widget? question;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final s = standing;
    final hints = [
      if (s?.yesterday == DayStatus.rescued) 'Ein Token hat gestern deinen Streak gehalten.',
      if (s != null && restShown(s))
        if (s.today == DayStatus.pause) 'Heute ist Pause.' else if (!calm) 'Heute ist Ruhetag.',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final hint in hints)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(hint, style: type.bodySmall!.copyWith(color: p.inkSoft)),
          ),
        for (final row in first) Padding(padding: const EdgeInsets.only(bottom: 8), child: row),
        trip,
        for (final row in [?question, ...last]) Padding(padding: const EdgeInsets.only(bottom: 8), child: row),
      ],
    );
  }
}

String _at(DateTime t) => clock(t.hour * 60 + t.minute);

class _AgendaAsks extends StatelessWidget {
  const _AgendaAsks({
    required this.agenda,
    required this.asks,
    required this.asking,
    required this.action,
    required this.onAsk,
    required this.onNoAsk,
  });

  final Agenda agenda;
  final Map<String, DayEvent> asks;
  final bool asking;
  final (String, IconData) action;
  final ValueChanged<String> onAsk;
  final ValueChanged<String> onNoAsk;

  @override
  Widget build(BuildContext context) {
    final shown = Agenda.shown(agenda.items);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        agenda,
        for (final MapEntry(key: task, value: e) in asks.entries.take(asking ? 1 : 0))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _Suggestion(
              // bei zwei Treffern oder einem Termin hinter den drei sichtbaren zeigt die Uhrzeit, welcher gemeint ist
              text: asks.length > 1 || !shown.any((i) => i.event == e)
                  ? '${_at(e.start)} Fragen aufschreiben?'
                  : 'Fragen aufschreiben?',
              action: action,
              onAction: () => onAsk(task),
              onDismiss: () => onNoAsk(task),
            ),
          ),
      ],
    );
  }
}

// ein Vorschlag handelt erst über seine Aktion, damit er nicht wie „Aufgabe“ oder „Hilfe“ aussieht
class _Suggestion extends StatefulWidget {
  const _Suggestion({
    required this.text,
    this.about,
    this.action,
    this.onAction,
    this.extra,
    this.dismiss = 'Nein danke',
    required this.onDismiss,
  });

  final String text;
  // unterscheidet zwei Fragen mit demselben Satz
  final String? about;
  final (String, IconData)? action;
  final VoidCallback? onAction;
  // zweiter Weg neben action, beantwortet die Frage nicht
  final Widget? extra;
  final String dismiss;
  final VoidCallback onDismiss;

  @override
  State<_Suggestion> createState() => _SuggestionState();
}

class _SuggestionState extends State<_Suggestion> {
  // eben stand hier vielleicht noch eine andere Frage, etwa die Frist
  Timer? _settling = Timer(const Duration(milliseconds: 400), () {});

  @override
  void didUpdateWidget(_Suggestion old) {
    super.didUpdateWidget(old);
    // an derselben Stelle steht jetzt eine andere Frage, ein Doppeltipp träfe sie mit
    if (old.text == widget.text && old.about == widget.about) return;
    _settling?.cancel();
    _settling = Timer(const Duration(milliseconds: 400), () {});
  }

  @override
  void dispose() {
    _settling?.cancel();
    super.dispose();
  }

  void _tap(VoidCallback? then) {
    if (!(_settling?.isActive ?? false)) then?.call();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final _Suggestion(:text, :action, :dismiss) = widget;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft)),
        // Textknöpfe haben 12 Innenabstand, so fluchtet die Aktion mit dem Satz darüber
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Wrap(
            children: [
              // für TalkBack einzeln angesteuert fehlt sonst der Satz, auf den sich der Knopf bezieht
              if (action case (final word, final icon))
                TextButton.icon(
                  onPressed: () => _tap(widget.onAction),
                  icon: Icon(icon, size: iconSize(context)),
                  label: Text(word, semanticsLabel: '$word, $text'),
                ),
              ?widget.extra,
              TextButton.icon(
                onPressed: () => _tap(widget.onDismiss),
                style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                icon: Icon(Icons.close_rounded, size: iconSize(context)),
                label: Text(dismiss, semanticsLabel: '$dismiss, $text'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

String _medMeta(TodayMed m) {
  final each = evenPieces(m.plan);
  return [
    if (m.med.dose.isNotEmpty) m.med.dose,
    if (each != null && each != 1) '${pieces(each)} Stück',
    if (m.done) 'für heute genommen' else if (each != null) slotLabel(m.nextSlot!) else planText(m.openPlan),
    // bei großer Schrift reicht der Platz sonst nicht für alle Zeiten
    if (!m.done && m.slots.length > 1 && (each != null || m.open.length < m.slots.length))
      '${m.slots.length - m.open.length} von ${m.slots.length} genommen',
  ].join(' · ');
}

// die Zeilen im Kopf bleiben 21 hoch, getippt werden kann trotzdem auf 48
class _Tap extends StatelessWidget {
  const _Tap({
    required this.label,
    required this.onTap,
    required this.child,
    this.radius = const BorderRadius.all(Radius.circular(8)),
  });

  final String label;
  final VoidCallback onTap;
  final Widget child;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    // _Reach muss außen sitzen, jede Box darüber prüft sonst wieder nur ihre eigene Größe
    return _Reach(
      child: Semantics(
        button: true,
        label: label,
        onTap: onTap,
        excludeSemantics: true,
        child: InkWell(onTap: onTap, borderRadius: radius, child: child),
      ),
    );
  }
}

class _Reach extends SingleChildRenderObjectWidget {
  const _Reach({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderReach();
}

class _RenderReach extends RenderProxyBox {
  double get _reach => math.max(0.0, (48 - size.height) / 2);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (position.dx < 0 || position.dx > size.width || position.dy < -_reach || position.dy > size.height + _reach) {
      return false;
    }
    return child!.hitTest(result, position: Offset(position.dx, position.dy.clamp(0, size.height - 1)));
  }

  // der TalkBack-Rahmen soll so groß sein wie die Trefferfläche, nicht wie die 21er Zeile
  @override
  Rect get semanticBounds => Rect.fromLTRB(0, -_reach, size.width, size.height + _reach);

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..isMergingSemanticsOfDescendants = true;
  }
}

class _EmptyStart extends StatefulWidget {
  const _EmptyStart({required this.db});

  final AppDb db;

  @override
  State<_EmptyStart> createState() => _EmptyStartState();
}

class _EmptyStartState extends State<_EmptyStart> {
  final _templates = loadTemplates();

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Noch keine Aufgaben.', style: type.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Nimm eine davon oder leg mit „Aufgabe“ eine eigene an.',
          style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
        ),
        const SizedBox(height: 12),
        FutureBuilder(
          future: _templates,
          builder: (context, snap) {
            final all = {
              for (final g in snap.data ?? <TemplateGroup>[])
                for (final t in g.templates) t.title: t,
            };
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final title in const ['Etwas essen', 'Zähne putzen', 'Lüften'])
                  if (all[title] case final t?)
                    ActionChip(
                      avatar: AreaDot(areaColors[t.area]!),
                      label: Text(t.title),
                      onPressed: () async => t.addTo(widget.db, await widget.db.today()),
                    ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _GoalSheet extends StatelessWidget {
  const _GoalSheet({required this.goal, required this.onPick});

  final int goal;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(header: true, child: Text('Tagesziel', style: type.headlineSmall)),
            const SizedBox(height: 4),
            Text('Ein Tag zählt als geschafft ab', style: type.bodyLarge),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var n = 1; n <= 5; n++)
                  ChoiceChip(
                    label: Text(n == 1 ? '1 Aufgabe' : '$n Aufgaben'),
                    selected: n == goal,
                    onSelected: (_) => onPick(n),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Gilt ab morgen.', style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
          ],
        ),
      ),
    );
  }
}

class _NewsSheet extends StatelessWidget {
  const _NewsSheet(this.news);

  final List<String> news;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text('Was ist neu', style: type.headlineSmall)),
            for (final line in news) ...[const SizedBox(height: 12), Text(line, style: type.bodyLarge)],
          ],
        ),
      ),
    );
  }
}

class _SetupSheet extends StatefulWidget {
  const _SetupSheet({required this.notifier, required this.notify, required this.battery, required this.wakes});

  final Notifier notifier;
  final bool notify;
  final bool battery;
  final bool wakes;

  @override
  State<_SetupSheet> createState() => _SetupSheetState();
}

class _SetupSheetState extends State<_SetupSheet> {
  late bool _onBattery = !widget.notify;
  bool _busy = false;

  Future<void> _allowNotify() async {
    setState(() => _busy = true);
    await widget.notifier.requestPermission();
    if (!mounted) return;
    if (widget.battery) {
      setState(() {
        _busy = false;
        _onBattery = true;
      });
    } else {
      closeRoute(context);
    }
  }

  Future<void> _allowBattery() async {
    setState(() => _busy = true);
    await widget.notifier.requestBattery();
    if (mounted) closeRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // liveRegion: TalkBack sagt den zweiten Schritt an
            Semantics(
              header: true,
              liveRegion: true,
              child: Text(
                _onBattery
                    ? 'Im Hintergrund erreichbar'
                    : widget.wakes
                    ? 'Wecker'
                    : 'Erinnerungen',
                style: type.headlineSmall,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _onBattery
                  ? 'Android legt Apps schlafen, um Akku zu sparen. Dann kommen Erinnerungen zu spät oder gar nicht. '
                        'Mit einer Ausnahme vom Akkusparen bleibt Kriegich erreichbar.'
                  : widget.wakes
                  ? 'Damit du deinen Wecker siehst und ausschalten kannst, fragt Android gleich nach '
                        'Benachrichtigungen.'
                  : 'Damit deine Erinnerungen ankommen, fragt Android gleich nach Benachrichtigungen. '
                        'Darin steht nie, um welche Aufgabe es geht.',
              style: type.bodyLarge,
            ),
            if (_onBattery) ...[
              const SizedBox(height: 8),
              Text(
                'Auf deinem Samsung trag Kriegich zusätzlich unter Akku bei „Nie schlafende Apps“ ein.',
                style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
              ),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _busy ? null : (_onBattery ? _allowBattery : _allowNotify),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              child: Text(_onBattery ? 'Ausnahme erlauben' : 'Weiter'),
            ),
            const SizedBox(height: 8),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Nicht jetzt')),
          ],
        ),
      ),
    );
  }
}
