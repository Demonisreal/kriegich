import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/ideas.dart';
import '../../data/money.dart' show Undo, calendarDay;
import '../../data/outing_tables.dart';
import '../../data/outings.dart';
import '../../src/rust/api/ideas.dart' show IdeaKind;
import '../../src/rust/api/outing.dart';
import '../../theme.dart';
import '../../weather/weather.dart';
import '../settings/area_row.dart';
import '../settings/place_sheet.dart';
import '../settings/weather_settings.dart' show SourceLink;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show dateLabel, weekdayOf;
import '../today/track.dart';
import '../trips/jam_lines.dart' show WordButton;
import '../trips/trip_row.dart' show EachMinute;
import '../trips/trips.dart' show tripFact, tripTimes;
import 'outing.dart';
import 'outing_after.dart';
import 'outing_ask.dart';
import 'outing_day_screen.dart';
import 'outing_desk.dart';
import 'outing_page_screen.dart';
import 'outing_parts.dart';
import 'own_sheet.dart';
import 'spot_sheet.dart';

const _atOnce = 3;

class OutingScreen extends StatefulWidget {
  const OutingScreen({
    super.key,
    required this.db,
    required this.calendars,
    this.weather,
    this.wish = SpotWish.any,
    this.spots = loadSpots,
    this.now = DateTime.now,
  });

  final AppDb db;
  final Calendars calendars;
  final Weather? weather;
  // aus „Ideen für heute“ steht schon da, worauf man Lust hat
  final SpotWish wish;
  final Future<OutingSpots?> Function() spots;
  final DateTime Function() now;

  @override
  State<OutingScreen> createState() => _OutingScreenState();
}

class _OutingScreenState extends State<OutingScreen> {
  OutingDesk? _desk;
  // war gerade und hat noch keine Seite
  OutingRow? _asking;
  // null, bis man selbst wählt
  String? _day;
  int? _energy;
  int? _cost;
  int? _drive;
  late var _wish = widget.wish;
  var _inRain = false;
  var _choosing = false;
  // Vorschläge bleiben stehen, bis sich an der Wahl oder am Wetter etwas ändert
  List<OutingPick>? _picks;
  var _rainOnly = false;
  var _page = 0;
  String? _asked;
  OutingPick? _small;
  String? _smallAsked;
  // erst dann steht fest, ob es ein Ziel oder die Runde wird
  var _smallReady = false;
  var _broken = false;
  var _failed = false;
  var _loads = 0;
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.outingChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    widget.weather?.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    widget.weather?.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      await widget.weather?.ready;
      final now = widget.now();
      final stand = await loadOutings(db, widget.calendars, now);
      final asking = await askingOuting(db, now, weather: widget.weather);
      final spots = stand.prefs.outingsOn ? await _spots() : null;
      if (!mounted || mine != _loads) return;
      setState(() {
        _desk = OutingDesk(db: db, stand: stand, weather: widget.weather, spots: spots, now: now);
        _asking = asking;
        _broken = spots == null;
        _failed = false;
        if (_day case final day? when day.compareTo(calendarDay(now)) < 0) _day = null;
      });
      await Future.wait([_search(), _lookSmall()]);
    } catch (e) {
      logCause('Ausflug nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<OutingSpots?> _spots() async {
    try {
      return await widget.spots();
    } catch (e) {
      logCause('Zieldatei nicht gelesen', e);
      return null;
    }
  }

  // ein Tag, an dem schon etwas geplant ist, wird nicht vorgewählt
  String _dayOf(OutingDesk desk) {
    final week = weekFrom(desk.now);
    return _day ?? desk.bestDay(week.where((d) => desk.on(d).isEmpty)) ?? week.first;
  }

  int _energyOf(OutingDesk desk) => _energy ?? desk.stand.energy;
  int _driveOf(OutingDesk desk) => _drive ?? outingDriveLimit(energy: _energyOf(desk));

  OutingAsk _ask(OutingDesk desk) => desk.ask(
    _dayOf(desk),
    energy: _energyOf(desk),
    cost: _cost ?? desk.stand.cost,
    maxDrive: _driveOf(desk),
    wish: _wish,
    inRain: _inRain,
  );

  Future<void> _search({bool again = false}) async {
    final desk = _desk;
    if (desk == null || desk.spots == null || desk.place == null) return;
    final ask = _ask(desk);
    // die Uhr allein ändert nichts, sonst wechselten die Karten beim Lesen
    final asked = [
      ask.day,
      ask.energy,
      ask.cost,
      ask.maxDrive,
      ask.wish,
      ask.inRain,
      ask.lat,
      ask.lon,
      desk.ahead(ask.day),
    ].join(' ');
    if (asked == _asked && !again) return;
    _asked = asked;
    try {
      final found = await desk.find(ask);
      if (!mounted || asked != _asked) return;
      setState(() {
        _picks = found.picks;
        _rainOnly = found.rainOnly;
        _page = 0;
      });
      await _seen();
    } catch (e) {
      logCause('Ziele nicht gesucht', e);
      _asked = null;
      if (mounted) setState(() => _failed = true);
    }
  }

  List<OutingPick> get _cards => [...?_picks?.skip(_page * _atOnce).take(_atOnce)];

  Future<void> _seen() async {
    try {
      await db.markShown([for (final p in _cards) (spot: p.spot.id, title: p.spot.name)], calendarDay(widget.now()));
    } catch (e) {
      logCause('Gezeigte Ziele nicht gemerkt', e);
    }
  }

  List<OutingRow> _ahead(OutingDesk desk, DateTime now) => [
    for (final o in desk.stand.outings)
      if (stillAhead(o, desk.stand.trips[o.tripId], desk.zone, now, setS: desk.ahead(o.day)?.setS)) o,
  ];

  // nur wenn heute etwas geplant ist und wenig Kraft da ist
  OutingRow? _tired(OutingDesk desk, DateTime now) => !desk.stand.weary
      ? null
      : _ahead(desk, now).where((o) => o.day == calendarDay(now) && o.size == OutingSize.big).firstOrNull;

  Future<void> _lookSmall() async {
    final desk = _desk;
    final o = desk == null ? null : _tired(desk, desk.now);
    if (o == null) return;
    final asked = '${o.id} ${desk!.place?.lat} ${desk.place?.lon} ${desk.ahead(o.day)}';
    if (asked == _smallAsked) return;
    _smallAsked = asked;
    setState(() => _smallReady = false);
    try {
      final small = await desk.smallOn(o.day, wanted: o.smallSpot);
      if (!mounted || asked != _smallAsked) return;
      setState(() {
        _small = small;
        _smallReady = true;
      });
    } catch (e) {
      logCause('Kleine Fassung nicht gesucht', e);
      _smallAsked = null;
    }
  }

  void _pick(VoidCallback set) {
    setState(() {
      _inRain = false;
      set();
    });
    _search();
  }

  Future<void> _write(String key, Future<void> Function() change) async {
    if (_taps.blocks(key)) return;
    try {
      await change();
    } catch (e) {
      logCause('Ausflug nicht gespeichert', e);
      _taps.free(key);
      if (mounted) snack(context, notSaved);
    }
  }

  void _done(String text, Undo undo) => outingDone(context, text, undo);

  Future<void> _open(DayDraft draft) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => OutingDayScreen(
          db: db,
          calendars: widget.calendars,
          weather: widget.weather,
          draft: draft,
          spots: widget.spots,
          now: widget.now,
        ),
      ),
    );
  }

  // ohne Seite geht es gleich mit den Fragen los
  void _showPage(OutingRow o) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => OutingPageScreen(db: db, id: o.id, writing: o.wentAt == null, now: widget.now),
    ),
  );

  void _show(OutingRow o) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => OutingDayScreen(
        db: db,
        calendars: widget.calendars,
        weather: widget.weather,
        id: o.id,
        spots: widget.spots,
        now: widget.now,
      ),
    ),
  );

  // die Karten bleiben stehen, gerechnet wird ab dem Tippen
  Future<void> _settle(Future<DayDraft> Function(OutingDesk desk, String day) on) async {
    final desk = _desk!.at(widget.now());
    final draft = await settleDay(context, desk, _dayOf(_desk!), (day) => on(desk, day));
    if (draft != null && mounted) await _open(draft);
  }

  Future<void> _planSpot(OutingSpot spot) =>
      _write('plan ${spot.id}', () => _settle((desk, day) => desk.fromSpot(spot, day, energy: _energyOf(desk))));

  Future<void> _planSaved(OutingMarkRow mark) async {
    if (_desk!.spots?.spot(id: mark.spot) case final spot?) return _planSpot(spot);
    // fehlt das Ziel in der neuen Datei, bleibt wenigstens sein Name
    await _write(
      'plan ${mark.spot}',
      () => _settle((desk, day) async => desk.own((title: mark.title, place: null, indoors: false), day)),
    );
  }

  Future<void> _own() => _write('eigenes', () async {
    final desk = _desk!;
    final ways = [...desk.stand.ways]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final places = [
      for (final i in await db.liveIdeas())
        if (i.kind == IdeaKind.place) i.title,
    ];
    if (!mounted) return;
    final goal = await showOwnSheet(
      context,
      ideas: [...ways.take(4).map((w) => w.name), ...places.take(4)],
      search: widget.weather?.service,
    );
    if (goal != null && mounted) await _settle((desk, day) async => desk.own(goal, day));
  });

  Future<void> _save(OutingSpot spot) => _write('merken ${spot.id}', () async {
    final undo = await db.markSpot((spot: spot.id, title: spot.name), SpotMark.saved);
    if (mounted) _done('Gemerkt: ${spot.name}', undo);
  });

  Future<void> _hide(OutingSpot spot) => _write('weg ${spot.id}', () async {
    final undo = await db.markSpot((spot: spot.id, title: spot.name), SpotMark.hidden);
    if (!mounted) return;
    final before = _picks;
    setState(
      () => _picks = [
        for (final p in _picks!)
          if (p.spot.id != spot.id) p,
      ],
    );
    if (_page > 0 && _cards.isEmpty) setState(() => _page--);
    unawaited(_seen());
    _done('Kommt nicht mehr: ${spot.name}', () async {
      await undo();
      if (mounted) setState(() => _picks = before);
    });
  });

  Future<void> _forget(OutingMarkRow mark) => _write('vergessen ${mark.spot}', () async {
    final undo = await db.markSpot((spot: mark.spot, title: mark.title), null);
    if (mounted) _done('Nicht mehr gemerkt: ${mark.title}', undo);
  });

  Future<void> _cancel(OutingRow o) => _write('absagen', () async {
    final undo = await db.cancelOuting(o.id);
    if (mounted) _done(o.spot == null ? 'Abgesagt.' : canceledText, undo);
  });

  Future<void> _takeSmall(OutingRow o) => _write('klein', () async {
    final desk = _desk!.at(widget.now()), shown = _small;
    final DayDraft big = (outing: o, trip: desk.stand.trips[o.tripId], to: null);
    final small = await settleDay(context, desk, o.day, (day) => desk.shrink(big, shown, day));
    if (small == null) {
      _smallAsked = null;
      return _load();
    }
    final undo = await desk.save(small);
    if (mounted) _done('Kleine Fassung: ${small.outing.title}', undo);
  });

  Future<void> _switch(bool on) => _write('schalter', () => db.savePrefs(SettingsCompanion(outingsOn: Value(on))));

  @override
  Widget build(BuildContext context) => EachMinute(
    now: widget.now,
    builder: (context, now) {
      final desk = _desk;
      final on = desk?.stand.prefs.outingsOn ?? false;
      final ahead = desk == null || !on ? const <OutingRow>[] : _ahead(desk, now);
      return SectionPage(
        title: outingHeading,
        photo: 'ausflug',
        line: desk == null
            ? null
            : on
            ? outingLine(ahead.firstOrNull, calendarDay(now))
            : 'Aus',
        children: [
          if (desk == null && _failed) LoadFailed(onRetry: _load),
          if (desk != null && !on) AreaRow(name: outingHeading, off: outingOff, on: false, onChanged: _switch),
          if (desk != null && on) ...[
            if (_smallReady)
              if (_tired(desk, now) case final o?)
                SmallVersion(
                  pick: _small,
                  first: true,
                  rough: desk.rough(o.day),
                  today: true,
                  onTake: () => _takeSmall(o),
                ),
            if (_asking case final o?) OutingAskCard(key: ValueKey('seite ${o.id}'), db: db, outing: o),
            for (final o in ahead) _planned(desk, o, now),
            if (ahead.isEmpty) ..._planner(desk) else Folded('Noch einen Tag planen', children: _planner(desk)),
            ..._foot(desk, ahead),
          ],
        ],
      );
    },
  );

  Widget _planned(OutingDesk desk, OutingRow o, DateTime now) {
    final type = Theme.of(context).textTheme;
    final today = o.day == calendarDay(now);
    final trip = desk.stand.trips[o.tripId];
    final sky = desk.ahead(o.day);
    final soft = today ? Palette.of(context).playerSoft : Palette.of(context).inkSoft;
    return Panel(
      key: ValueKey(o.id),
      due: today,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text(o.title, style: cardTitle(context))),
          const SizedBox(height: 2),
          Text(
            [today ? 'Heute' : '${weekdayOf(o.day)}, ${shortDate(o.day).substring(3)}', ?skyLine(sky)].join(' · '),
            style: type.bodyMedium!.copyWith(color: soft),
          ),
          if (trip != null) ...[
            const SizedBox(height: 10),
            StepRow(tripTimes(tripFact(trip), desk.zone).leave, 'Los'),
            StepRow(
              DateTime.fromMillisecondsSinceEpoch(planOf(o, trip, desk.zone, setS: sky?.setS).homeMs),
              'Wieder zu Hause',
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: () => _show(o),
                icon: Icon(Icons.event_note_rounded, size: iconSize(context)),
                label: Text('Ansehen', semanticsLabel: 'Ansehen: ${o.title}'),
              ),
              WordButton(Icons.event_busy_rounded, 'Absagen', () => _cancel(o), spoken: 'Absagen: ${o.title}'),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _planner(OutingDesk desk) {
    if (desk.place == null) {
      return [
        SectionCard(
          heading: 'Von wo aus?',
          children: [
            Text('Ein ungefährer Ort reicht.', style: Theme.of(context).textTheme.bodyLarge),
            if (widget.weather case final weather?)
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  onPressed: () => showPlaceSheet(context, weather, title: 'Von wo aus?'),
                  icon: Icon(Icons.home_outlined, size: iconSize(context)),
                  label: const Text('Ort suchen'),
                ),
              ),
          ],
        ),
      ];
    }
    return [
      _when(desk),
      _howMuch(desk),
      if (_broken)
        const SoftNote('Die Ziele lassen sich gerade nicht lesen. Eigene Ziele gehen.')
      else if (_failed && _picks == null)
        LoadFailed(onRetry: _load)
      else if (_picks == null)
        const SoftNote('Ich suche Ziele …')
      else if (_picks!.isEmpty)
        _nothing(desk)
      else ...[
        for (final (i, pick) in _cards.indexed) _goal(desk, pick, first: i == 0),
        SourceLink('Ziele: © OpenStreetMap-Mitwirkende', Uri.https('www.openstreetmap.org', '/copyright')),
        if (_picks!.length > _atOnce)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: OutlinedButton.icon(
                onPressed: () {
                  if (_taps.blocks('andere')) return;
                  setState(() => _page = (_page + 1) % (_picks!.length / _atOnce).ceil());
                  _seen();
                },
                icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
                label: const Text('Andere Ziele'),
              ),
            ),
          ),
      ],
    ];
  }

  Widget _when(OutingDesk desk) {
    final day = _dayOf(desk), days = weekFrom(desk.now);
    final sky = desk.ahead(day);
    return SectionCard(
      heading: 'Wann?',
      children: [
        DayChips(desk: desk, at: day, onPicked: (d) => _pick(() => _day = d)),
        if (skyLine(sky) == null)
          Text(noSky, style: softText(context))
        else if (days.indexOf(day) >= 3)
          Text('Das Wetter kann sich bis dahin noch ändern.', style: softText(context)),
        if (desk.rough(day))
          Text(
            'Für den Tag ist ${skyWord(sky!)} angesagt. Draußen schlage ich darum nichts vor.',
            style: softText(context),
          )
        else if (sky != null && !_inRain && outingTipped(indoors: false, sky: skyOf(sky)))
          Text('Es soll nass werden. Darum stehen hier Ziele drinnen.', style: softText(context)),
      ],
    );
  }

  Widget _howMuch(OutingDesk desk) {
    final energy = _energyOf(desk), cost = _cost ?? desk.stand.cost, drive = _driveOf(desk);
    final type = Theme.of(context).textTheme;
    return SectionCard(
      heading: 'Wie viel?',
      children: [
        if (!_choosing) ...[
          Text(
            [
              const {1: 'Wenig Kraft', 2: 'Etwas Kraft', 3: 'Viel Kraft'}[energy]!,
              switch (cost) {
                0 => 'kein Geld',
                1 => 'wenig Geld',
                _ => 'Geld ist egal',
              },
              'bis etwa $drive\u00a0Minuten Fahrt',
              if (_wish != SpotWish.any) wishNames[_wish]!,
            ].join(', '),
            style: type.bodyLarge,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: WordButton(
              Icons.tune_rounded,
              'Ändern',
              () => setState(() => _choosing = true),
              spoken: 'Kraft, Geld, Fahrt und Art ändern',
            ),
          ),
        ] else ...[
          _Row(
            label: 'Kraft',
            words: energyNames,
            at: energy,
            onPicked: (n) => _pick(() {
              _energy = n;
              _drive = null;
            }),
          ),
          _Row(label: 'Geld', words: costNames, at: cost, onPicked: (n) => _pick(() => _cost = n)),
          _Row(
            label: 'Fahrt',
            words: {
              for (final e in energyNames.keys)
                outingDriveLimit(energy: e): 'bis etwa ${outingDriveLimit(energy: e)}\u00a0Minuten',
            },
            at: drive,
            onPicked: (n) => _pick(() => _drive = n),
          ),
          Semantics(header: true, child: Text('Worauf hast du Lust?', style: type.titleMedium)),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final MapEntry(key: wish, value: word) in wishNames.entries)
                PickChip(word, selected: wish == _wish, onSelected: (_) => _pick(() => _wish = wish)),
            ],
          ),
        ],
      ],
    );
  }

  Widget _nothing(OutingDesk desk) {
    final day = _dayOf(desk), drive = _driveOf(desk);
    final today = day == calendarDay(desk.now), rough = desk.rough(day);
    final next = desk.bestDay(weekFrom(desk.now).where((d) => d != day && desk.on(d).isEmpty));
    final farther = [
      for (final e in energyNames.keys)
        if (outingDriveLimit(energy: e) case final limit when limit > drive) limit,
    ].firstOrNull;
    return SectionCard(
      heading: 'Nichts gefunden',
      children: [
        Text(
          rough && _wish == SpotWish.any
              ? betterHome(today: today)
              : _rainOnly
              ? 'Bei Regen finde ich in der Nähe nichts Passendes.'
              : today && !rough
              ? 'Für heute finde ich in der Nähe nichts mehr.'
              : 'Dafür finde ich in der Nähe nichts.',
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (_rainOnly)
              OutlinedButton.icon(
                onPressed: () {
                  setState(() => _inRain = true);
                  _search();
                },
                icon: Icon(Icons.umbrella_rounded, size: iconSize(context)),
                label: const Text('Trotzdem zeigen'),
              ),
            if ((_rainOnly || rough || today) && next != null)
              OutlinedButton.icon(
                onPressed: () => _pick(() => _day = next),
                icon: Icon(Icons.calendar_today_rounded, size: iconSize(context)),
                label: const Text('Anderer Tag'),
              ),
            if (!_rainOnly && !rough && farther != null)
              OutlinedButton.icon(
                onPressed: () => _pick(() => _drive = farther),
                icon: Icon(Icons.near_me_rounded, size: iconSize(context)),
                label: const Text('Weiter weg suchen'),
              ),
            if (!_rainOnly)
              OutlinedButton.icon(
                onPressed: () => _pick(() {
                  _energy = energyNames.keys.last;
                  _cost = costNames.keys.last;
                  _drive = null;
                  _wish = SpotWish.any;
                }),
                icon: Icon(Icons.visibility_outlined, size: iconSize(context)),
                label: const Text('Alles zeigen'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _goal(OutingDesk desk, OutingPick pick, {required bool first}) {
    final type = Theme.of(context).textTheme;
    final spot = pick.spot;
    final saved = desk.stand.saved.any((m) => m.spot == spot.id);
    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(spot.name, style: cardTitle(context))),
        Text(spot.line, style: softText(context)),
      ],
    );
    final planIcon = Icon(Icons.event_available_rounded, size: iconSize(context));
    final planWord = Text('Diesen Tag planen', semanticsLabel: 'Diesen Tag planen: ${spot.name}');
    return Panel(
      key: ValueKey(spot.id),
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (roomForSymbol(context))
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1, right: 10),
                  child: ExcludeSemantics(child: Icon(kindIcon(spot.kind), size: iconSize(context, 22))),
                ),
                Expanded(child: name),
              ],
            )
          else
            name,
          const SizedBox(height: 8),
          Text(
            [
              'Etwa ${spanText(pick.drive)} Fahrt.',
              if (pick.walk case final walk?) 'Rundweg etwa ${kmText(walk.km)}.',
              '${entryLine(spot)}.',
            ].join(' '),
            style: type.bodyLarge,
          ),
          if (pick.visited) Text('Da warst du schon.', style: softText(context)),
          const SizedBox(height: 10),
          first
              ? FilledButton.icon(onPressed: () => _planSpot(spot), icon: planIcon, label: planWord)
              : OutlinedButton.icon(onPressed: () => _planSpot(spot), icon: planIcon, label: planWord),
          Wrap(
            spacing: 4,
            children: [
              WordButton(
                Icons.info_outline_rounded,
                'Mehr dazu',
                () => showSpotSheet(context, desk.spots!, spot, _dayOf(desk)),
                spoken: 'Mehr dazu: ${spot.name}',
              ),
              saved
                  ? WordButton(Icons.bookmark_rounded, 'Gemerkt', () {
                      _forget(desk.stand.saved.firstWhere((m) => m.spot == spot.id));
                    }, spoken: '${spot.name} ist gemerkt. Nicht mehr merken')
                  : WordButton(
                      Icons.bookmark_border_rounded,
                      'Merken',
                      () => _save(spot),
                      spoken: 'Merken: ${spot.name}',
                    ),
              WordButton(
                Icons.visibility_off_outlined,
                'Nicht mehr zeigen',
                () => _hide(spot),
                spoken: 'Nicht mehr zeigen: ${spot.name}',
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _foot(OutingDesk desk, List<OutingRow> ahead) {
    final type = Theme.of(context).textTheme;
    final past = [
      for (final o in desk.stand.outings.reversed)
        if (!ahead.contains(o)) o,
    ];
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          child: OutlinedButton.icon(
            onPressed: _own,
            icon: Icon(Icons.edit_location_alt_outlined, size: iconSize(context)),
            label: const Text('Eigenes Ziel'),
          ),
        ),
      ),
      if (desk.stand.saved.isNotEmpty)
        Folded(
          'Gemerkte Ziele',
          key: const ValueKey('gemerkte'),
          children: [
            for (final mark in desk.stand.saved)
              Padding(
                key: ValueKey(mark.spot),
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(mark.title, style: type.titleMedium),
                    if (desk.spots?.spot(id: mark.spot)?.line case final line?) Text(line, style: softText(context)),
                    Wrap(
                      spacing: 4,
                      children: [
                        WordButton(
                          Icons.event_available_rounded,
                          'Planen für ${weekdayOf(_dayOf(desk))}',
                          () => _planSaved(mark),
                          spoken: '${mark.title} planen für ${weekdayOf(_dayOf(desk))}',
                        ),
                        WordButton(
                          Icons.bookmark_remove_outlined,
                          'Nicht mehr merken',
                          () => _forget(mark),
                          spoken: 'Nicht mehr merken: ${mark.title}',
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      if (past.isNotEmpty)
        Folded(
          'Frühere Ausflüge',
          key: const ValueKey('frühere'),
          children: [
            for (final o in past)
              Align(
                key: ValueKey(o.id),
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                  child: WordButton(
                    Icons.auto_stories_rounded,
                    '${shortDate(o.day)}${o.day.substring(0, 4)}, ${o.title}',
                    () => _showPage(o),
                    spoken: 'Seite zu ${o.title}, ${dateLabel(o.day)}',
                  ),
                ),
              ),
          ],
        ),
      const Heading('Woher das kommt', padding: EdgeInsets.fromLTRB(4, 20, 4, 0)),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Wrap(
          spacing: 16,
          children: [
            SourceLink(
              'Ziele: © OpenStreetMap-Mitwirkende, Lizenz ODbL',
              Uri.https('opendatacommons.org', '/licenses/odbl/'),
            ),
            SourceLink('Wetter: Open-Meteo, CC BY 4.0', Uri.https('creativecommons.org', '/licenses/by/4.0/')),
          ],
        ),
      ),
    ];
  }
}

// Name links, bei großer Schrift darüber
class _Row<T> extends StatelessWidget {
  const _Row({required this.label, required this.words, required this.at, required this.onPicked});

  final String label;
  final Map<T, String> words;
  final T at;
  final ValueChanged<T> onPicked;

  @override
  Widget build(BuildContext context) {
    final name = ExcludeSemantics(
      child: Text(label, style: Theme.of(context).textTheme.labelMedium!.copyWith(color: Palette.of(context).inkSoft)),
    );
    final chips = Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final MapEntry(key: choice, value: word) in words.entries)
          PickChip(word, selected: choice == at, onSelected: (_) => onPicked(choice)),
      ],
    );
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: label,
      child: roomForSymbol(context)
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // so hoch wie die Tippfläche der ersten Reihe
                Container(
                  width: 60,
                  constraints: const BoxConstraints(minHeight: 48),
                  alignment: Alignment.centerLeft,
                  child: name,
                ),
                Expanded(child: chips),
              ],
            )
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, const SizedBox(height: 6), chips]),
    );
  }
}
