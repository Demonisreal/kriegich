import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/swap.dart' show Swap;
import '../../food/open_food.dart';
import '../../lock/unlocker.dart';
import '../../notify/notifier.dart';
import '../../notify/planner.dart';
import '../../recipe/recipe_site.dart';
import '../../sync/account.dart';
import '../../theme.dart';
import '../../update/update_run.dart';
import '../../watch/daily.dart';
import '../../watch/watch.dart';
import '../../weather/weather.dart';
import '../food/batch_run_screen.dart';
import '../food/food_screen.dart';
import '../food/scan_kit.dart';
import '../food/scanner.dart';
import '../help/plan_screen.dart';
import '../map/map_screen.dart' show openMap;
import '../map/ways.dart' show Ways;
import '../more/more_screen.dart';
import '../restore/restorer.dart';
import '../round/round_done_screen.dart';
import '../round/round_scope.dart';
import '../tasks/all_tasks_screen.dart';
import '../therapy/questionnaires.dart';
import '../today/player.dart';
import '../today/spot.dart' show isRow;
import '../today/today.dart';
import '../today/today_screen.dart';
import '../wake/wake_screen.dart';
import 'camera_screen.dart' show PhotoKit;
import 'section_bar.dart';

// die Hauptseiten über der Leiste, Unterseiten legen sich als Route darüber
class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.db,
    required this.notifier,
    required this.calendars,
    required this.replanner,
    required this.unlocker,
    this.updates,
    this.restorer,
    this.swap,
    this.weather,
    this.watch,
    this.daily,
    this.ways,
    this.recipes = const WebRecipes(),
    this.openFood = const OpenFoodFacts(),
    this.account,
    this.scanner = CameraScanner.new,
    this.kit,
    this.launchPayload,
    this.plan = false,
    this.now = DateTime.now,
    this.boegen = loadQuestionnaires,
  });

  final AppDb db;
  final Notifier notifier;
  final Calendars calendars;
  final Replanner replanner;
  final Unlocker unlocker;
  final UpdateRun? updates;
  final Restorer? restorer;
  final Swap? swap;
  final Weather? weather;
  final Watch? watch;
  final Daily? daily;
  final Ways? ways;
  final RecipeSite recipes;
  final OpenFood openFood;
  // null: ohne eigenen Server gebaut
  final Account? account;
  final Scanner Function() scanner;
  final PhotoKit? kit;
  final String? launchPayload;
  // an der Sperre gewählt: der Sicherheitsplan wartet nicht auf Heute
  final bool plan;
  final DateTime Function() now;
  final LoadBoegen boegen;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late var _at = widget.launchPayload == wakePayload ? Section.wake : Section.today;
  // eine Seite entsteht erst beim ersten Öffnen
  late final _opened = {Section.today, _at};
  // Uhrzeit für einen neuen Wecker, die Wecker-Seite öffnet damit den Editor
  final _wakeAt = ValueNotifier<int?>(null);
  // der Wecker, der nach einem Tipp auf seine Meldung über einer anderen Seite liegt
  Route<void>? _wakeOver;
  var _roundOpen = false;
  // ebenso Heute, damit eine angefangene Eingabe darunter bleibt; es können mehrere übereinander liegen
  final _todayOver = <Route<void>, GlobalKey<TodayScreenState>>{};
  // null, solange Heute noch nicht geladen ist; dann fehlt auch die Leiste
  final _live = ValueNotifier<Today?>(null);
  final _today = GlobalKey<TodayScreenState>();
  final _scroll = {for (final s in Section.values) s: ScrollController()};
  late final StreamSubscription<String?> _taps;

  @override
  void initState() {
    super.initState();
    // vor Heute angemeldet: erst wechselt die Leiste, dann öffnet Heute das Sheet
    _taps = widget.notifier.taps.listen(
      (payload) => switch (payload) {
        wakePayload => _openWake(),
        walkPayload => _openWays(),
        roundPayload => _openRound(),
        cookPayload => _openCook(),
        final row? when isRow(row) => _openRow(row),
        _ => _go(Section.today),
      },
    );
    _live.addListener(_foodOff);
    if (widget.launchPayload == walkPayload) WidgetsBinding.instance.addPostFrameCallback((_) => _openWays());
    if (widget.launchPayload == roundPayload) WidgetsBinding.instance.addPostFrameCallback((_) => _openRound());
    if (widget.launchPayload == cookPayload) WidgetsBinding.instance.addPostFrameCallback((_) => _openCook());
    if (widget.plan) {
      WidgetsBinding.instance.addPostFrameCallback((_) => openPlan(Navigator.of(context), widget.db));
    }
  }

  @override
  void dispose() {
    _taps.cancel();
    _live.dispose();
    _wakeAt.dispose();
    for (final c in _scroll.values) {
      c.dispose();
    }
    super.dispose();
  }

  // ausgeschaltet verschwindet der Punkt, dann darf die Seite nicht stehen bleiben
  void _foodOff() {
    if (_live.value?.prefs.foodOn ?? true) return;
    if (_at == Section.food) _go(Section.today);
    if (_opened.remove(Section.food)) setState(() {});
  }

  ScanKit? get _scan => switch (widget.replanner.waker) {
    null => null,
    final waker => (
      web: widget.openFood,
      waker: waker,
      scanner: widget.scanner,
      plates: switch (widget.account) {
        null => null,
        final account => (account: account, photos: PhotoKit(waker: waker)),
      },
    ),
  };

  // liegt schon eine Seite darüber, kommt der Wecker obendrauf, sonst ginge dort Getipptes verloren
  void _openWake() {
    if (!Navigator.canPop(context)) return _go(Section.wake);
    if (_wakeOver?.isActive ?? false) return;
    unawaited(Navigator.push(context, _wakeOver = MaterialPageRoute<void>(builder: (_) => _wakeScreen())));
  }

  void _openWays() {
    if (widget.ways case final ways?) unawaited(openMap(context, ways));
  }

  void _openCook() {
    if (!BatchRunScreen.open) unawaited(openCookRun(context, widget.db));
  }

  // „Ansehen“ nach dem letzten Klingeln; ist das Ergebnis schon weg, bleibt es bei „Heute“
  Future<void> _openRound() async {
    if (!Navigator.canPop(context)) _go(Section.today);
    if (_roundOpen) return;
    _roundOpen = true;
    try {
      final done = (await RoundScope.maybeOf(context)?.runs.state())?.done;
      if (done != null && mounted) await showRoundDone(context, widget.db, done);
    } catch (e) {
      logCause('Ergebnis der Runde nicht geöffnet', e);
    } finally {
      _roundOpen = false;
    }
  }

  void _openRow(String payload) {
    if (!Navigator.canPop(context)) {
      _go(Section.today);
      return _today.currentState!.seek(payload);
    }
    _todayOver.removeWhere((page, _) => !page.isActive);
    for (final MapEntry(key: page, value: key) in _todayOver.entries) {
      if (page.isCurrent) return key.currentState?.seek(payload);
    }
    final key = GlobalKey<TodayScreenState>();
    final page = MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(),
        body: _todayScreen(key: key, over: true, launch: payload),
      ),
    );
    _todayOver[page] = key;
    unawaited(Navigator.push(context, page));
  }

  void _newAlarm(int timeMin) {
    _go(Section.wake);
    _wakeAt.value = timeMin;
  }

  void _go(Section to) {
    if (to == _at) return;
    setState(() {
      _at = to;
      _opened.add(to);
    });
  }

  void _tap(Section to) {
    if (to != _at) return _go(to);
    final scroll = _scroll[to]!;
    if (!scroll.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      scroll.jumpTo(0);
    } else {
      scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: easeOutStrong);
    }
  }

  Widget _page(Section s) {
    final selected = s == _at;
    return switch (s) {
      Section.today => _todayScreen(key: _today, launch: widget.launchPayload, selected: selected),
      Section.tasks => AllTasksScreen(db: widget.db, live: _live, selected: selected),
      Section.food => FoodScreen(db: widget.db, live: _live, selected: selected, recipes: widget.recipes, scan: _scan),
      Section.wake => _wakeScreen(fresh: _wakeAt, selected: selected),
      Section.more => MoreScreen(
        db: widget.db,
        live: _live,
        notifier: widget.notifier,
        calendars: widget.calendars,
        unlocker: widget.unlocker,
        waker: widget.replanner.waker!,
        vision: widget.replanner.vision,
        arm: widget.replanner.arm,
        jams: widget.replanner.jams,
        onWake: () => _go(Section.wake),
        onNewAlarm: _newAlarm,
        onBack: () {
          if (_at == Section.today) _today.currentState?.back();
        },
        updates: widget.updates,
        restorer: widget.restorer,
        weather: widget.weather,
        watch: widget.watch,
        daily: widget.daily,
        ways: widget.ways,
        account: widget.account,
        selected: selected,
        now: widget.now,
        boegen: widget.boegen,
      ),
    };
  }

  Widget _todayScreen({required Key key, String? launch, bool selected = true, bool over = false}) => TodayScreen(
    key: key,
    db: widget.db,
    notifier: widget.notifier,
    calendars: widget.calendars,
    replanner: widget.replanner,
    scan: _scan,
    kit: widget.kit,
    walker: widget.ways?.walker,
    live: _live,
    selected: selected,
    onWake: over ? _openWake : () => _go(Section.wake),
    updates: over ? null : widget.updates,
    restorer: widget.restorer,
    swap: over ? null : widget.swap,
    weather: widget.weather,
    watch: widget.watch,
    daily: widget.daily,
    launchPayload: launch,
    over: over,
    now: widget.now,
    boegen: widget.boegen,
  );

  Widget _wakeScreen({ValueNotifier<int?>? fresh, bool selected = true}) => WakeScreen(
    db: widget.db,
    notifier: widget.notifier,
    // Wecker und Bildvergleich hängen schon am Planer, die Seite nimmt dieselben
    waker: widget.replanner.waker!,
    vision: widget.replanner.vision!,
    arm: widget.replanner.arm,
    fresh: fresh,
    selected: selected,
  );

  Widget _player(Today today) {
    final next = today.next;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10) + sideInset(context),
      child: MiniPlayer(
        next: next,
        onCheck: () => _today.currentState!.check(next!),
        onOpen: () => _today.currentState!.open(next),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _at == Section.today,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _go(Section.today);
      },
      child: ValueListenableBuilder(
        valueListenable: _live,
        // ein Scaffold um alles: läge der Player in Heute, stünde jede Snackbar über ihm
        builder: (context, today, pages) => Scaffold(
          body: pages,
          bottomNavigationBar: today == null || today.fresh
              ? null
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_at == Section.today && !today.calmView && (today.open.isNotEmpty || today.done.isNotEmpty))
                      _player(today),
                    SectionBar(
                      at: _at,
                      onTap: _tap,
                      sections: [
                        for (final s in Section.values)
                          if (s != Section.food || today.prefs.foodOn) s,
                      ],
                    ),
                  ],
                ),
        ),
        child: IndexedStack(
          index: _at.index,
          sizing: StackFit.expand,
          children: [
            for (final s in Section.values)
              if (_opened.contains(s))
                PrimaryScrollController(
                  controller: _scroll[s]!,
                  // IndexedStack verdeckt nur, das Wetterfoto liefe darunter weiter
                  child: TickerMode(enabled: s == _at, child: _page(s)),
                )
              else
                const SizedBox.shrink(),
          ],
        ),
      ),
    );
  }
}
