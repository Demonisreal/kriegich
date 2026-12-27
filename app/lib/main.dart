import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/cook/bells.dart';
import 'package:schritt/data/backup.dart' show clearBackups;
import 'package:schritt/data/cause.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/flyers.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/data/photo_files.dart' show sweepPhotos;
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/data/swap.dart';
import 'package:schritt/data/zone.dart';
import 'package:schritt/features/account/link_labels.dart' show elsewhere;
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/account/server_screen.dart';
import 'package:schritt/features/food/batch_run_screen.dart' show ringWaits;
import 'package:schritt/features/food/dish_editor.dart' show newDish;
import 'package:schritt/features/food/share_list.dart' show takeText;
import 'package:schritt/features/help/plan_screen.dart';
import 'package:schritt/features/history/pdf_export.dart' show clearShared;
import 'package:schritt/features/health/practice_screen.dart' show practiceDone;
import 'package:schritt/features/map/ways.dart' show Ways;
import 'package:schritt/features/pair/pair_scope.dart';
import 'package:schritt/features/restore/restore_screen.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/features/wake/lens.dart' show clearShots;
import 'package:schritt/features/wake/ring_main.dart' as ring;
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/start/locked_out_screen.dart';
import 'package:schritt/features/round/round_scope.dart';
import 'package:schritt/features/shell/camera_screen.dart' show PhotoKit;
import 'package:schritt/features/work/work_main.dart' as work;
import 'package:schritt/german.dart';
import 'package:schritt/jam/jam.dart';
import 'package:schritt/lock/lock_screen.dart';
import 'package:schritt/lock/unlocker.dart';
import 'package:schritt/notify/notifier.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/notify/texts.dart';
import 'package:schritt/recipe/recipe_site.dart';
import 'package:schritt/recipe/shared_text.dart';
import 'package:schritt/src/rust/api/remind.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/pair/pace.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/link.dart';
import 'package:schritt/sync/pace.dart';
import 'package:schritt/sync/sealer.dart';
import 'package:schritt/sync/sync.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/update/update_run.dart';
import 'package:schritt/update/updater.dart';
import 'package:schritt/wake/wake.dart';
import 'package:schritt/walk/walk.dart';
import 'package:schritt/watch/daily.dart';
import 'package:schritt/watch/watch.dart';
import 'package:schritt/weather/weather.dart';
import 'package:schritt/work/photo_runs.dart';
import 'package:schritt/work/work.dart';

// Einstiegspunkt der RingActivity, im Release-Build nur in der Hauptbibliothek auffindbar
@pragma('vm:entry-point')
Future<void> ringMain() => ring.ringMain();

@pragma('vm:entry-point')
Future<void> workMain() => work.workMain();

final _unlocker = PluginUnlocker();
// null: ohne UPDATE_URL gebaut
@visibleForTesting
UpdateRun? updates;

// einer für die ganze App, zwei verbrauchten sich gegenseitig das Refresh-Token; null: ohne SCHRITT_SERVER gebaut
final _api = switch (serverBase(serverUrl)) {
  null => null,
  final base => ApiClient(base),
};
final _account = switch (_api) {
  null => null,
  final api => Account(api),
};

Future<void> main() => boot(RustLib.init);

@visibleForTesting
Future<void> boot(Future<void> Function() loadRust) async {
  WidgetsFlutterBinding.ensureInitialized();
  // nichts in Kriegich blinkt, auch der Textcursor nicht; wirkt trotz des Namens im Release
  EditableText.debugDeterministicCursor = true;
  quietLog();
  if (updateBase(updateUrl) case final base?) {
    final web = WebUpdater(base);
    updates = UpdateRun(web);
    unawaited(web.tidy());
  }
  // geteilte Dateien vom letzten Mal, vor Sperre und Datenbank, sonst bleibt Klartext liegen
  unawaited(clearShared());
  try {
    await _watched(loadRust);
  } catch (e) {
    logCause('Rust lädt nicht', e);
    // ohne Rust geht nichts außer Hilfe und Update
    runApp(
      _Bare(
        home: CantOpenScreen(updates: updates, cause: e),
      ),
    );
    return;
  }
  try {
    await _watched(_unlocker.load);
  } catch (e) {
    logCause('Sperre nicht gelesen', e);
    // dann bleibt nur die Vorschau in „Zuletzt verwendet“ sichtbar
  }
  // DB, Erinnerungen und Benachrichtigungs-Tipp erst nach dem Entsperren
  if (_unlocker.on) {
    runApp(
      _Bare(
        home: LockScreen(unlocker: _unlocker, onUnlocked: start, updates: updates),
      ),
    );
    return;
  }
  await start();
}

// hängt Keystore, Datenbank oder ein Plugin, stünde sonst für immer nur das Startbild da
Future<void> _watched(Future<void> Function() open) async {
  final slow = Timer(slowAfter, () => runApp(_Bare(home: CantOpenScreen.slow(updates: updates))));
  try {
    await open();
  } finally {
    slow.cancel();
  }
}

Future<void> start({bool plan = false}) => _watched(() => _start(plan));

Future<void> _start(bool plan) async {
  AppDb? db;
  try {
    final file = await dbFile();
    final (:key, :swap) = await finishSwap(file);
    db = await AppDb.open(file, key ?? await _firstKey());
    await _run(db, swap, plan);
  } catch (e) {
    logCause('Start gescheitert', e);
    // auch Error: jede Sackgasse beim Start muss noch zum Update führen
    db?.close().ignore();
    runApp(
      _Bare(
        home: stuckOn(e, updates: updates, onStartOver: startOver, restorer: _restorer),
      ),
    );
  }
}

// läge der Schlüssel nur im Arbeitsspeicher, wären alle Einträge mit dem nächsten Start verloren
Future<void> _onDisk() async {
  if (!await const PluginRestoreHost().keepKeys()) throw const KeyUnreadable();
}

Future<String> _firstKey() async {
  final key = await createDbKey();
  await _onDisk();
  return key;
}

Future<void> _run(AppDb db, Swap? swap, bool plan) async {
  await refreshZone(db);
  await db.noteOpened(DateTime.now());
  // vor dem ersten Frame lesen, sonst blitzt nachts kurz das helle Theme auf
  final look = (await db.prefs()).themeMode;
  final notifier = PluginNotifier();
  await notifier.init();
  final launch = plan ? null : await notifier.launchPayload();
  final calendars = PluginCalendars();
  final weather = Weather(OpenMeteo());
  final replanner = Replanner(
    db,
    notifier,
    calendars,
    waker: PluginWaker(),
    vision: RustVision(),
    dir: await getApplicationSupportDirectory(),
    jams: Jams(PluginJams(), weather),
  )..start();
  unawaited(replanner.replan());
  unawaited(clearBackups());
  clearReserves(db.dir!, DateTime.now()).ignore();
  sweepPhotos(db, DateTime.now()).ignore();
  unawaited(clearShots(DateTime.now()));
  unawaited(_listLow(db));
  final rounds = PhotoRuns(db, PluginRounds());
  unawaited(_sweepRounds(rounds));
  final bells = PluginBells();
  // nach „Beenden erzwingen“ sind die Alarme weg, nach dem Einspielen der Ablauf
  unawaited(ringWaits(db, bells, DateTime.now));
  db.clearOldJourneys(DateTime.now()).ignore();
  db.clearOldTicks(DateTime.now()).ignore();
  db.dropOldFlyers().ignore();
  final pace = switch ((_api, _account)) {
    (final api?, final account?) => SyncPace(Syncer(db, account, api, const RustSealer())),
    _ => null,
  };
  final pairs = switch (_api) {
    final api? => PairPace(Together(db, api, const RustSealer(), account: _account)),
    null => null,
  };
  final watch = Watch(db, const HealthConnect());
  final restorer = _restorer(
    newKey: false,
    live: (db: db, replanner: replanner, calendars: calendars),
    pace: pace,
    pairs: pairs,
  );
  runApp(
    SchrittApp(
      db: db,
      look: look,
      notifier: notifier,
      calendars: calendars,
      replanner: replanner,
      unlocker: _unlocker,
      updates: updates,
      restorer: restorer,
      swap: swap,
      weather: weather,
      watch: watch,
      daily: Daily(db, const DailyConnect(), watch),
      ways: Ways(db, AndroidWalker()),
      rounds: rounds,
      bells: bells,
      pace: pace,
      pairs: pairs,
      link: pace == null ? null : Link(pace.syncer, restorer),
      shared: const AndroidShare(),
      launchPayload: launch,
      plan: plan,
    ),
  );
}

Future<void> _listLow(AppDb db) async {
  try {
    await db.listLow();
  } catch (e) {
    logCause('Geht bald leer nicht ausgerechnet', e);
  }
}

// stellt den Alarm der Runde neu, falls Android ihn gelöscht hat
Future<void> _sweepRounds(PhotoRuns rounds) async {
  try {
    await rounds.state();
  } catch (e) {
    logCause('Aufräum-Runde nicht gelesen', e);
  }
}

Restorer _restorer({required bool newKey, LiveApp? live, SyncPace? pace, PairPace? pairs}) =>
    Restorer(live: live, pace: pace, pairs: pairs, newKey: newKey, reopen: start, onReady: _showReady);

// die Datenbank ist zu, die Seiten darunter dürfen sie nicht mehr anfassen
void _showReady() => runApp(const _Bare(home: RestoreReadyScreen(PluginRestoreHost())));

Future<void> startOver() async {
  await startFresh(await dbFile());
  await _onDisk();
  await start();
}

// ohne DB keine gespeicherte Darstellung, darum hell oder dunkel wie das System
class _Bare extends StatelessWidget {
  const _Bare({required this.home});

  final Widget home;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return MaterialApp(
      title: 'Kriegich',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light, still: still),
      darkTheme: buildTheme(Brightness.dark, still: still),
      builder: (context, child) =>
          AnnotatedRegion<SystemUiOverlayStyle>(value: barsFor(Theme.of(context).brightness), child: child!),
      locale: const Locale('de'),
      supportedLocales: const [Locale('de')],
      localizationsDelegates: germanDelegates,
      home: home,
    );
  }
}

class SchrittApp extends StatefulWidget {
  const SchrittApp({
    super.key,
    required this.db,
    required this.notifier,
    required this.calendars,
    required this.replanner,
    required this.unlocker,
    this.look = Look.system,
    this.updates,
    this.restorer,
    this.swap,
    this.weather,
    this.watch,
    this.daily,
    this.ways,
    this.rounds,
    this.bells,
    this.shared,
    this.pace,
    this.pairs,
    this.link,
    this.recipes = const WebRecipes(),
    this.launchPayload,
    this.plan = false,
    this.now = DateTime.now,
  });

  final AppDb db;
  final Notifier notifier;
  final Calendars calendars;
  final Replanner replanner;
  final Unlocker unlocker;
  final UpdateRun? updates;
  final Restorer? restorer;
  // wie ein Einspielen beim Start ausging
  final Swap? swap;
  final Weather? weather;
  final Watch? watch;
  final Daily? daily;
  final Ways? ways;
  final PhotoRuns? rounds;
  final CookBells? bells;
  final SharedText? shared;
  // beide null: ohne SCHRITT_SERVER gebaut
  final SyncPace? pace;
  final PairPace? pairs;
  final Link? link;
  final RecipeSite recipes;
  final Look look;
  final String? launchPayload;
  final bool plan;
  final DateTime Function() now;

  static const lockAfter = Duration(minutes: 5);

  @override
  State<SchrittApp> createState() => _SchrittAppState();
}

class _SchrittAppState extends State<SchrittApp> with WidgetsBindingObserver {
  late var _look = widget.look;
  late final StreamSubscription<Setting> _prefs;
  late final StreamSubscription<String?> _taps;
  late final AppLifecycleListener _life;
  bool _locked = false;
  DateTime? _away;
  // ein Tipp während der Sperre oder der Praxis-Ansicht wartet hier, auch einer ohne Payload
  ({String? payload})? _tapped;
  late final _gate = _TapGate(widget.notifier);
  final _nav = GlobalKey<NavigatorState>();
  final _lockNav = GlobalKey<NavigatorState>();

  bool get _stale => widget.unlocker.on && _away != null && widget.now().difference(_away!) >= SchrittApp.lockAfter;

  @override
  void initState() {
    super.initState();
    // vor dem MaterialApp angemeldet, didPopRoute kommt also zuerst hier an
    WidgetsBinding.instance.addObserver(this);
    _prefs = widget.db.select(widget.db.settings).watchSingle().listen((s) {
      if (s.themeMode != _look) setState(() => _look = s.themeMode);
    });
    // der Tipp kann vor oder nach onShow ankommen
    _taps = widget.notifier.taps.listen((payload) {
      _tapped = (payload: payload);
      if (!_locked && !_stale) _passOn();
    });
    _lookUp();
    unawaited(widget.ways?.refresh());
    widget.pace?.onMoved = _moved;
    unawaited(widget.pace?.refresh());
    unawaited(widget.pairs?.refresh());
    // vor dem Listener der Heute-Ansicht angemeldet, held bremst also schon deren Neuplanen
    _life = AppLifecycleListener(onHide: _leave, onShow: _back, onResume: _takeShared);
    // Geteiltes legte sich sonst über den Plan
    if (!widget.plan) WidgetsBinding.instance.addPostFrameCallback((_) => _takeShared());
  }

  void _passOn() {
    if (practiceDone case final done?) {
      done.then((_) {
        if (mounted && !_locked && !_stale) _passOn();
      });
      return;
    }
    final tapped = _tapped;
    _tapped = null;
    if (tapped != null) _gate.pass(tapped.payload);
  }

  // unter der Sperre bleibt Geteiltes in Android liegen, bis Mika entsperrt
  Future<void> _takeShared() async {
    await practiceDone;
    if (!mounted || _locked || _stale) return;
    final text = await widget.shared?.take();
    if (text == null || !mounted) return;
    final link = linkIn(text);
    final foodOn = (await widget.db.prefs()).foodOn;
    final context = _nav.currentContext;
    if (context == null || !context.mounted) return;
    if (!foodOn) {
      snack(
        context,
        '„Essen“ ist ausgeschaltet. Einschalten geht in den Einstellungen unter „Bereiche“, '
        'danach teilst du ${link == null ? 'den Text' : 'die Seite'} noch mal.',
      );
    } else if (link == null) {
      await takeText(context, widget.db, text);
    } else {
      await newDish(context, widget.db, widget.recipes, link: link, account: widget.link?.syncer.account);
    }
  }

  // einmal, wenn es auffällt; danach steht es unter „Server“
  Future<void> _moved() async {
    await practiceDone;
    final foodOn = (await widget.db.prefs()).foodOn;
    final context = _nav.currentContext;
    if (context == null || !context.mounted) return;
    snack(
      context,
      elsewhere,
      word: 'Ansehen',
      undo: () => _nav.currentState?.push(
        MaterialPageRoute<void>(builder: (_) => ServerScreen(widget.link!.syncer.account, foodOn: foodOn)),
      ),
    );
  }

  void _leave() {
    _away = widget.now();
    widget.pace?.leave();
    widget.pairs?.leave();
    // die Antwort auf die Frage nach dem Recht kommt noch vor onShow an
    if (widget.unlocker.on) {
      widget.watch?.held = true;
      widget.daily?.held = true;
      widget.ways?.held = true;
    }
  }

  void _back() {
    if (_stale) {
      widget.replanner.held = true;
      widget.watch?.held = true;
      widget.daily?.held = true;
      widget.ways?.held = true;
      widget.pace?.held = true;
      widget.pairs?.held = true;
      setState(() => _locked = true);
    } else if (!_locked) {
      widget.watch?.held = false;
      widget.daily?.held = false;
      widget.ways?.held = false;
      widget.pace?.held = false;
      widget.pairs?.held = false;
      _lookUp();
      unawaited(widget.ways?.refresh());
      unawaited(widget.pace?.refresh());
      unawaited(widget.pairs?.refresh());
    }
    _away = null;
  }

  void _lookUp() => unawaited(widget.updates?.lookUp(widget.now()));

  void _unlock({bool plan = false}) {
    widget.replanner.held = false;
    widget.watch?.held = false;
    widget.daily?.held = false;
    widget.ways?.held = false;
    widget.pace?.held = false;
    widget.pairs?.held = false;
    if (plan) _tapped = null;
    setState(() => _locked = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // die Sperre hatte Zurück an sich gezogen, jetzt entscheidet wieder der Navigator darunter
      const NavigationNotification(canHandlePop: false).dispatch(_nav.currentState?.overlay?.context);
      if (plan) {
        openPlan(_nav.currentState!, widget.db);
      } else {
        _passOn();
      }
    });
    unawaited(widget.replanner.replan());
    unawaited(widget.weather?.refresh());
    unawaited(widget.watch?.refresh(soon: true));
    unawaited(widget.daily?.refresh(soon: true));
    unawaited(widget.ways?.refresh());
    unawaited(widget.pace?.refresh());
    unawaited(widget.pairs?.refresh());
    if (!plan) unawaited(_takeShared());
    _lookUp();
  }

  @override
  Future<bool> didPopRoute() async {
    if (!_locked) return false;
    // höchstens die Hilfe der Sperre geht zu, darunter darf nichts poppen
    await _lockNav.currentState?.maybePop();
    return true;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _prefs.cancel();
    _taps.cancel();
    _life.dispose();
    _gate.close();
    widget.pace?.dispose();
    widget.pairs?.dispose();
    super.dispose();
  }

  Widget _lockLayer() => HeroControllerScope.none(
    child: ScaffoldMessenger(
      child: Navigator(
        key: _lockNav,
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          // so meldet die Sperre dem System, dass Zurück bei ihr landet
          builder: (_) => PopScope(
            canPop: false,
            child: LockScreen(unlocker: widget.unlocker, onUnlocked: _unlock, updates: widget.updates),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    Widget app = MaterialApp(
      navigatorKey: _nav,
      title: 'Kriegich',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light, still: still),
      darkTheme: buildTheme(Brightness.dark, still: still),
      themeMode: themeModeOf(_look),
      themeAnimationStyle: still ? AnimationStyle.noAnimation : null,
      // Status- und Navigationsleiste für alle Seiten, auch solange der Heute-Bildschirm noch lädt
      builder: (context, child) {
        final theme = Theme.of(context);
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: barsFor(theme.brightness),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // bleibt unter der Sperre stehen, damit Editor, Sheets und Dialoge danach noch offen sind
              Offstage(
                offstage: _locked,
                child: TickerMode(
                  enabled: !_locked,
                  child: ExcludeFocus(
                    excluding: _locked,
                    child: Theme(
                      // die Zurück-Wischgeste geht an alle Seiten, darunter soll keine darauf anspringen
                      data: _locked ? theme.copyWith(pageTransitionsTheme: _noSwipeBack) : theme,
                      child: child!,
                    ),
                  ),
                ),
              ),
              if (_locked) _lockLayer(),
            ],
          ),
        );
      },
      locale: const Locale('de'),
      supportedLocales: const [Locale('de')],
      localizationsDelegates: germanDelegates,
      home: Shell(
        db: widget.db,
        notifier: _gate,
        calendars: widget.calendars,
        replanner: widget.replanner,
        unlocker: widget.unlocker,
        updates: widget.updates,
        restorer: widget.restorer,
        swap: widget.swap,
        weather: widget.weather,
        watch: widget.watch,
        daily: widget.daily,
        ways: widget.ways,
        account: widget.link?.syncer.account,
        recipes: widget.recipes,
        launchPayload: widget.launchPayload,
        plan: widget.plan,
      ),
    );
    if ((widget.rounds, widget.replanner.waker) case (final runs?, final waker?)) {
      app = RoundScope(
        runs: runs,
        notifier: widget.notifier,
        kit: PhotoKit(waker: waker),
        child: app,
      );
    }
    if ((widget.pairs, widget.replanner.waker) case (final pairs?, final waker?)) {
      app = PairScope(pace: pairs, waker: waker, child: app);
    }
    if (widget.bells case final bells?) app = CookScope(bells: bells, child: app);
    return switch (widget.link) {
      null => app,
      final link => ServerScope(link: link, unlocker: widget.unlocker, updates: widget.updates, child: app),
    };
  }
}

const _noSwipeBack = PageTransitionsTheme(builders: {TargetPlatform.android: FadeForwardsPageTransitionsBuilder()});

// alles geht an den echten Notifier, nur Tipps kommen erst über SchrittApp, die sie während der Sperre zurückhält
class _TapGate implements Notifier {
  _TapGate(this._real);

  final Notifier _real;
  final _taps = StreamController<String?>.broadcast();

  void pass(String? payload) => _taps.add(payload);

  Future<void> close() => _taps.close();

  @override
  Stream<String?> get taps => _taps.stream;

  @override
  Future<void> init() => _real.init();

  @override
  Future<void> cancelPending() => _real.cancelPending();

  @override
  Future<void> schedule(Ping ping, PingText text, {required bool exact, String? payload}) =>
      _real.schedule(ping, text, exact: exact, payload: payload);

  @override
  Future<void> scheduleNotice(Notice notice, {required bool exact}) => _real.scheduleNotice(notice, exact: exact);

  @override
  Future<void> clearIntakes(String day) => _real.clearIntakes(day);

  @override
  Future<void> clearPast(String day, {required bool prep, required bool leave}) =>
      _real.clearPast(day, prep: prep, leave: leave);

  @override
  Future<void> clearFocus() => _real.clearFocus();

  @override
  Future<bool> canExact() => _real.canExact();

  @override
  Future<bool> permitted() => _real.permitted();

  @override
  Future<bool> requestPermission() => _real.requestPermission();

  @override
  Future<String?> launchPayload() => _real.launchPayload();

  @override
  Future<bool> ignoresBattery() => _real.ignoresBattery();

  @override
  Future<void> requestBattery() => _real.requestBattery();

  @override
  Future<void> openSettings() => _real.openSettings();
}
