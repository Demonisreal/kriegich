import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/journeys.dart';
import '../../data/money.dart' show Undo;
import '../../data/outings.dart';
import '../../data/trips.dart';
import '../../jam/jam.dart';
import '../../notify/notifier.dart';
import '../../notify/planner.dart' show busyAhead, quietDays;
import '../../src/rust/api/tag.dart' show dayAt;
import '../../src/rust/api/trip.dart' show TripExtra, tripExtra, tripRing;
import '../../src/rust/api/wake.dart' show WakeSlot, wakeInTime;
import '../../theme.dart';
import '../../wake/wake.dart';
import '../../weather/weather.dart' show Place, Weather;
import '../outing/outing_day_screen.dart';
import '../settings/area_row.dart';
import '../settings/missing.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show motivationInput;
import '../tasks/labels.dart' show clock;
import '../today/track.dart';
import '../wake/extra.dart';
import '../wake/labels.dart' show loudSlots, tooTight;
import '../wake/lens.dart';
import 'jam_lines.dart';
import 'trip_pings.dart';
import 'trip_row.dart';
import 'trip_sheet.dart';
import 'trips.dart';

class TripsScreen extends StatefulWidget {
  const TripsScreen({
    super.key,
    required this.db,
    required this.calendars,
    required this.notifier,
    required this.onWake,
    this.waker,
    this.vision,
    this.arm,
    this.lens = CameraLens.new,
    this.dayWeather,
    this.jams,
    this.weather,
    this.now = DateTime.now,
  });

  final AppDb db;
  final Calendars calendars;
  final Notifier notifier;
  // wechselt in der Leiste zu „Wecker“
  final VoidCallback onWake;
  // weiß, welche Termine ausfallen
  final Waker? waker;
  // ohne beide stellt die Seite keinen Extra-Wecker
  final Vision? vision;
  final Future<bool> Function()? arm;
  final Lens Function() lens;
  final DayWeatherOf? dayWeather;
  // ohne jams fragt die Seite nie nach der Autobahn
  final Jams? jams;
  // für die Seite des Ausflugs
  final Weather? weather;
  final DateTime Function() now;

  @override
  State<TripsScreen> createState() => _TripsScreenState();
}

// was die Meldung am Vorabend schiebt oder ausfallen lässt
typedef _Hush = ({List<(DateTime, DateTime)> busy, Map<String, DateTime?> quiet});

// off: Extra-Wecker, die für ihren Tag ausgemacht sind
typedef _Stand = ({
  Setting prefs,
  List<Trip> trips,
  // Abfahrten von Reisen
  Set<String> away,
  // Wege, die zu einem Ausflug gehören, mit dessen Kennung
  Map<String, String> outings,
  _Hush? hush,
  List<WakeSlot> slots,
  List<AlarmRow> extras,
  Set<String> off,
  // je Weg über die Autobahn
  Map<String, Drive> drives,
  Map<String, JamStand> jams,
  bool notify,
  bool battery,
});

class _TripsScreenState extends State<TripsScreen> {
  _Stand? _stand;
  var _failed = false;
  var _opening = false;
  // „Fällt aus“ rückt die nächste Karte unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  final _rings = TapPause();
  // wo gerade nachgesehen wird, und wann diese Seite es zuletzt von selbst tat
  final _looking = <String>{};
  final _looked = <String, DateTime>{};
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  StreamSubscription<void>? _jams;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.changes.listen((_) => _load());
    _jams = widget.jams?.changes.listen((ids) {
      ids.forEach(_looked.remove);
      _looking.removeAll(ids);
      _load();
    });
    _life = AppLifecycleListener(onResume: _load);
    wakeFailed.addListener(_repaint);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _jams?.cancel();
    _life.dispose();
    wakeFailed.removeListener(_repaint);
    super.dispose();
  }

  void _repaint() => setState(() {});

  Future<void> _load() async {
    final mine = ++_loads;
    final _Stand stand;
    try {
      final now = widget.now();
      final (prefs, trips, away, outings, ways, alarms, all) = await db.transaction(
        () async => (
          await db.prefs(),
          await db.tripsAfter(now),
          await db.journeyTrips(),
          await db.outingTrips(),
          await db.liveWays(),
          (await db.activeWake()).alarms,
          await db.liveAlarms(),
        ),
      );
      final extras = [
        for (final a in all)
          if (a.tripId != null && extraDay(a) != null) a,
      ];
      stand = (
        prefs: prefs,
        trips: trips,
        away: away,
        outings: prefs.outingsOn ? outings : const {},
        hush: trips.isEmpty ? null : await _hush(prefs, now),
        slots: await loudSlots(widget.waker, alarms, prefs.timeZone, now),
        extras: extras,
        off: extras.isEmpty ? const {} : await _turnedOff(extras),
        drives: widget.jams == null ? const {} : _drives(trips, ways),
        jams: await widget.jams?.stands() ?? const {},
        notify: await widget.notifier.permitted(),
        battery: await widget.notifier.ignoresBattery(),
      );
    } catch (e) {
      logCause('Wege nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
      return;
    }
    if (!mounted || mine != _loads) return;
    setState(() {
      _failed = false;
      _stand = stand;
    });
    if (stand.prefs.tripsOn) unawaited(_lookSoon(stand));
  }

  Map<String, Drive> _drives(List<Trip> trips, List<WayRow> ways) {
    final byId = {for (final w in ways) w.id: w};
    return {
      for (final t in trips)
        if (byId[t.wayId] case final way? when wayRoads(way).isNotEmpty)
          t.id: (roads: wayRoads(way), to: wayPlace(way)),
    };
  }

  // beim Öffnen von selbst, höchstens alle zehn Minuten
  Future<void> _lookSoon(_Stand stand) async {
    final now = widget.now();
    final due = [
      for (final t in stand.trips)
        if (stand.jams[t.id] case final jam? when stand.drives.containsKey(t.id))
          if (jamNear(tripTimes(tripFact(t), stand.prefs.timeZone), now) && jamStale(jam, now))
            if (!_looking.contains(t.id) && !(_looked[t.id]?.add(const Duration(minutes: 10)).isAfter(now) ?? false))
              t.id,
    ];
    if (due.isEmpty) return;
    for (final id in due) {
      _looked[id] = now;
    }
    await _look(due);
  }

  Future<void> _look(List<String> ids) async {
    setState(() => _looking.addAll(ids));
    try {
      await widget.jams!.look(ids);
    } catch (e) {
      logCause('Nach Stau nicht gesehen', e);
      if (mounted) snack(context, 'Nachsehen ging gerade nicht.');
    }
    if (!mounted) return;
    await _load();
    if (mounted) setState(() => _looking.removeAll(ids));
  }

  Future<Set<String>> _turnedOff(List<AlarmRow> extras) async {
    final off = {
      for (final a in extras)
        if (!a.on) a.id,
    };
    try {
      return {...off, for (final d in (await widget.waker?.near())?.off ?? const <Dropped>[]) d.alarmId};
    } on Exception catch (e) {
      logCause('Nahe Wecker nicht gelesen', e);
      return off;
    }
  }

  // null, wenn es nicht zu lesen ist; dann verspricht die Karte keine Zeit
  Future<_Hush?> _hush(Setting prefs, DateTime now) async {
    try {
      final day = dayAt(atMs: now.millisecondsSinceEpoch, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
      return (
        busy: await busyAhead(db, widget.calendars, prefs, now),
        quiet: await quietDays(db, day, now, await db.transaction(() => motivationInput(db, day))),
      );
    } catch (e) {
      logCause('Zeiten der Meldungen nicht gelesen', e);
      return null;
    }
  }

  Future<bool> _write(Future<void> Function() change) async {
    try {
      await change();
      return true;
    } catch (e) {
      logCause('Weg nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
      return false;
    }
  }

  // scheitert „Rückgängig“, steht es wieder da
  void _done(String text, Future<void> Function() undo) => snack(
    context,
    text,
    undo: () async {
      try {
        await undo();
      } catch (e) {
        logCause('Weg nicht zurückgenommen', e);
        if (mounted) _done(notSaved, undo);
      }
    },
  );

  Future<void> _plan([Trip? trip]) async {
    // bis das Sheet da ist, käme ein zweiter Tipp durch
    if (_opening) return;
    _opening = true;
    try {
      final saved = await showTripSheet(
        context,
        db,
        widget.calendars,
        trip: trip,
        dayWeather: widget.dayWeather,
        jams: widget.jams,
        now: widget.now,
      );
      if (saved == null || !mounted) return;
      _done('${trip == null ? 'Geplant' : 'Geändert'}: ${saved.title}', saved.undo);
    } catch (e) {
      logCause('Weg planen nicht geöffnet', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _opening = false;
    }
  }

  Future<void> _drop(Trip trip) async {
    if (_taps.blocks(trip.id)) return;
    final away = _stand!.away.contains(trip.id);
    late final Undo undo;
    if (!await _write(() async => undo = await db.cancelTrip(trip.id))) return _taps.free(trip.id);
    if (!mounted) return;
    _done('${away ? 'Abfahrt entfernt' : 'Fällt aus'}: ${trip.title}', undo);
  }

  Future<void> _pack(Trip trip, PackItem item) async {
    final key = '${trip.id} ${item.name}';
    if (_rings.blocks(key)) return;
    if (!await _write(() => db.packItem(trip.id, item.name, done: !item.done))) return _rings.free(key);
    if (item.done || !mounted) return;
    _done('Eingepackt: ${item.name}', () => db.packItem(trip.id, item.name, done: false));
  }

  // ein Doppeltipp stellte sonst zwei
  Future<void> _wake(Future<void> Function(ExtraDesk desk) change) async {
    final (waker, vision, arm) = (widget.waker, widget.vision, widget.arm);
    if (_opening || waker == null || vision == null || arm == null) return;
    _opening = true;
    try {
      await change(
        ExtraDesk(context, db: db, waker: waker, vision: vision, arm: arm, now: widget.now, lens: widget.lens),
      );
      await _load();
    } catch (e) {
      logCause('Extra-Wecker nicht gestellt', e);
      if (mounted) snack(context, notArmed);
    } finally {
      _opening = false;
    }
  }

  void _toOuting(String id) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) =>
          OutingDayScreen(db: db, calendars: widget.calendars, weather: widget.weather, id: id, now: widget.now),
    ),
  );

  void _toWake() {
    Navigator.popUntil(context, (route) => route.isFirst);
    widget.onWake();
  }

  _Extra _extraOf(Trip t, _Stand stand, Map<String, MovedExtra> moved, DateTime now) {
    final fact = tripFact(t);
    final zone = stand.prefs.timeZone;
    final nowMs = now.millisecondsSinceEpoch;
    final own = stand.extras
        .where((a) => a.tripId == t.id && wakeInTime(alarm: wakeAlarm(a), nowMs: nowMs, timeZone: zone))
        .firstOrNull;
    TripExtra? offer;
    if (own == null && widget.arm != null && widget.vision != null && widget.waker != null) {
      final ring = tripRing(trip: fact, slots: stand.slots, timeZone: zone);
      if (ring?.late_ ?? true) offer = tripExtra(trip: fact, nowMs: nowMs, timeZone: zone);
    }
    return (
      offer: offer,
      off: own != null && (!stand.prefs.wakeOn || stand.off.contains(own.id)) ? own : null,
      moved: moved[own?.id],
      onSet: () => _wake((desk) => desk.set(t, old: own)),
      onDrop: () => _wake((desk) => desk.drop(own!)),
    );
  }

  _Jam? _jamOf(Trip t, _Stand stand, DateTime now) {
    final drive = stand.drives[t.id];
    if (drive == null) return null;
    final own = tripTimes(tripFact(t), stand.prefs.timeZone);
    final looking = _looking.contains(t.id);
    return (
      lines: jamLines(
        drive.roads,
        stand.jams[t.id],
        own,
        now,
        placed: drive.to != null && widget.jams!.weather.place != null,
        looking: looking,
      ),
      near: jamNear(own, now),
      to: drive.to,
      onLook: looking ? null : () => _look([t.id]),
    );
  }

  @override
  Widget build(BuildContext context) => EachMinute(
    now: widget.now,
    builder: (context, now) {
      final stand = _stand;
      final trips = [
        for (final t in stand?.trips ?? const <Trip>[])
          if (t.at.isAfter(now)) t,
      ];
      final due = stand == null ? null : tripDue(trips, stand.prefs, now)?.id;
      final moved = stand == null || !stand.prefs.wakeOn
          ? const <String, MovedExtra>{}
          : movedExtras(
              [
                for (final a in stand.extras)
                  if (!stand.off.contains(a.id)) a,
              ],
              trips,
              stand.prefs.timeZone,
              now,
            );
      return SectionPage(
        title: tripsHeading,
        photo: 'losgehen',
        line: stand == null
            ? null
            : stand.prefs.tripsOn
            ? tripLine(trips, stand.prefs, now, jams: stand.jams)
            : 'Aus',
        children: [
          if (stand == null && _failed) LoadFailed(onRetry: _load),
          if (stand != null && !stand.prefs.tripsOn)
            AreaRow(
              name: tripsHeading,
              off: tripsOff,
              on: false,
              onChanged: (on) => _write(() => db.savePrefs(SettingsCompanion(tripsOn: Value(on)))),
            ),
          if (stand != null && stand.prefs.tripsOn) ...[
            if (trips.isEmpty)
              const SoftNote('Sag, wann du wo sein musst. Kriegich rechnet zurück, wann du anfängst und losgehst.'),
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 14),
                child: FilledButton.icon(
                  onPressed: _plan,
                  icon: Icon(Icons.add_rounded, size: iconSize(context)),
                  label: const Text('Weg planen'),
                ),
              ),
            ),
            for (final m in moved.values)
              if (m.trip == null)
                Panel(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
                  child: ExtraNote(m, onAdjust: () {}, onDrop: () => _wake((desk) => desk.drop(m.alarm))),
                ),
            for (final t in trips)
              _TripCard(
                key: ValueKey(t.id),
                trip: t,
                early: jamMin(t, stand.jams, now),
                away: stand.away.contains(t.id),
                due: t.id == due,
                zone: stand.prefs.timeZone,
                pings: switch (stand.hush) {
                  final hush? when stand.notify => pingText(
                    t,
                    stand.prefs,
                    now,
                    jam: jamMin(t, stand.jams, now),
                    busy: hush.busy,
                    silent: hush.quiet.containsKey,
                  ),
                  _ => null,
                },
                slots: stand.slots,
                extra: _extraOf(t, stand, moved, now),
                jam: _jamOf(t, stand, now),
                now: now,
                onPack: (item) => _pack(t, item),
                onWake: _toWake,
                onOuting: switch (stand.outings[t.id]) {
                  final id? => () => _toOuting(id),
                  null => null,
                },
                onEdit: () => _plan(t),
                onDrop: () => _drop(t),
              ),
            if (trips.isNotEmpty && !(stand.notify && stand.battery))
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                child: stand.notify
                    ? Missing(
                        text: 'Android darf Kriegich anhalten. Dann kommt die Meldung vor dem Losgehen vielleicht zu spät.',
                        onOpen: widget.notifier.requestBattery,
                      )
                    : Missing(
                        text: 'Benachrichtigungen sind aus. Vor dem Losgehen kommt dann keine Meldung.',
                        onOpen: widget.notifier.openSettings,
                      ),
              ),
          ],
        ],
      );
    },
  );
}

// was die Karte zum Extra-Wecker zeigt, höchstens eins davon
typedef _Extra = ({TripExtra? offer, AlarmRow? off, MovedExtra? moved, VoidCallback onSet, VoidCallback onDrop});

typedef _Jam = ({List<String> lines, bool near, Place? to, VoidCallback? onLook});

class _TripCard extends StatelessWidget {
  const _TripCard({
    super.key,
    required this.trip,
    required this.early,
    required this.away,
    required this.due,
    required this.zone,
    required this.pings,
    required this.slots,
    required this.extra,
    required this.jam,
    required this.now,
    required this.onPack,
    required this.onWake,
    required this.onOuting,
    required this.onEdit,
    required this.onDrop,
  });

  final Trip trip;
  // Minuten früher wegen Stau
  final int early;
  final bool away;
  final bool due;
  final String zone;
  final String? pings;
  final List<WakeSlot> slots;
  final _Extra extra;
  final _Jam? jam;
  final DateTime now;
  final ValueChanged<PackItem> onPack;
  final VoidCallback onWake;
  // null: kein Ausflug
  final VoidCallback? onOuting;
  final VoidCallback onEdit;
  final VoidCallback onDrop;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = due ? p.playerSoft : p.inkSoft;
    final fact = tripFact(trip);
    final own = tripTimes(fact, zone);
    final times = earlier(own, early);
    // liegt das Losgehen schon vor dem Aufstehen, wäre „Passt.“ falsch
    final ring = switch (times.start == own.start ? ringText(fact, own, slots, zone, now) : null) {
      _? when wakeFailed.value => 'Ob dein Wecker klingelt, ist gerade unklar. Sieh unter „Wecker“ nach.',
      final text => text,
    };
    final pack = packList(trip.items);
    return Panel(
      due: due,
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text(trip.title, style: cardTitle(context))),
          const SizedBox(height: 2),
          Text('${dayWord(trip.at, now)}, ${clockOf(trip.at)}', style: type.bodySmall!.copyWith(color: soft)),
          const SizedBox(height: 12),
          for (final (:at, :what) in stepsAhead(times, now))
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: MergeSemantics(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    SizedBox(
                      width: withText(context, 56),
                      child: Text(
                        clockOf(at),
                        style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ),
                    Expanded(child: Text(what, style: type.bodyLarge)),
                  ],
                ),
              ),
            ),
          if (tripNow(fact, times, now, jam: early) case final text?)
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 8),
              child: Text(text, style: type.bodyLarge),
            ),
          if (jam case final jam? when jam.near || jam.lines.isNotEmpty) ...[
            const SizedBox(height: 8),
            JamBlock(lines: jam.lines, near: jam.near, title: trip.title, to: jam.to, soft: soft, onLook: jam.onLook),
          ],
          if (ring != null) ...[
            const SizedBox(height: 8),
            Text(ring, style: type.bodyMedium!.copyWith(color: soft)),
            if (extra.off case final off?)
              Text(
                'Dein Extra-Wecker um ${clock(off.timeMin)} ist aus.',
                style: type.bodyMedium!.copyWith(color: soft),
              ),
            if (extra.offer case TripExtra(tooClose: true))
              Text(tooTight, style: type.bodyMedium!.copyWith(color: soft)),
            Wrap(
              spacing: 4,
              children: [
                if (extra.offer case TripExtra(:final timeMin, tooClose: false))
                  WordButton(
                    Icons.alarm_add_rounded,
                    'Wecker für ${clock(timeMin)} stellen',
                    extra.onSet,
                    spoken: 'Wecker für ${clock(timeMin)} stellen: ${trip.title}',
                  ),
                WordButton(Icons.alarm_rounded, 'Wecker ansehen', onWake),
              ],
            ),
          ],
          if (extra.moved case final moved?) ...[
            const SizedBox(height: 8),
            ExtraNote(moved, soft: soft, onAdjust: extra.onSet, onDrop: extra.onDrop),
          ],
          if (pings case final pings?) ...[
            const SizedBox(height: 8),
            Text(pings, style: type.bodyMedium!.copyWith(color: soft)),
          ],
          if (away) ...[
            const SizedBox(height: 8),
            Text('Die Packliste steht unter „Wegfahren“.', style: type.bodyMedium!.copyWith(color: soft)),
          ],
          if (onOuting case final open?) ...[
            const SizedBox(height: 8),
            Text('Gehört zu deinem Ausflug.', style: type.bodyMedium!.copyWith(color: soft)),
            WordButton(Icons.backpack_outlined, 'Zum Ausflug', open, spoken: 'Zum Ausflug: ${trip.title}'),
          ],
          if (pack.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 2),
              child: Semantics(
                header: true,
                child: Text('Was muss mit?', style: type.labelMedium!.copyWith(color: soft)),
              ),
            ),
            for (final item in pack) _packRow(context, item, soft),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            children: [
              WordButton(Icons.edit_rounded, 'Ändern', onEdit, spoken: 'Ändern: ${trip.title}'),
              away
                  ? WordButton(
                      Icons.remove_circle_outline_rounded,
                      'Abfahrt entfernen',
                      onDrop,
                      spoken: 'Abfahrt entfernen: ${trip.title}',
                    )
                  : WordButton(Icons.event_busy_rounded, 'Fällt aus', onDrop, spoken: 'Fällt aus: ${trip.title}'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _packRow(BuildContext context, PackItem item, Color soft) => InkWell(
    onTap: () => onPack(item),
    excludeFromSemantics: true,
    child: Row(
      children: [
        Expanded(
          child: ExcludeSemantics(
            child: Text(
              item.name,
              style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                color: item.done ? soft : null,
                decoration: item.done ? TextDecoration.lineThrough : null,
                decorationColor: soft,
              ),
            ),
          ),
        ),
        CheckRing(
          done: item.done,
          label: item.done ? '${item.name}, eingepackt. Zurücknehmen' : '${item.name} einpacken',
          onTap: () => onPack(item),
        ),
      ],
    ),
  );
}
