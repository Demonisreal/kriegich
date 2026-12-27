import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show Undo, calendarDay;
import '../../data/outing_tables.dart';
import '../../data/outings.dart';
import '../../data/trips.dart';
import '../../src/rust/api/outing.dart';
import '../../theme.dart';
import '../../weather/weather.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart' show parseCents;
import '../shell/pick_time.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../therapy/name_list.dart';
import '../today/today.dart' show dayAndMonth, weekdayOf;
import '../today/track.dart';
import '../trips/jam_lines.dart' show WordButton, mapsRoute;
import '../trips/trip_row.dart' show EachMinute;
import '../trips/trips.dart' show clockOf, tripFact, tripItems, tripTimes;
import 'outing.dart';
import 'outing_desk.dart';
import 'outing_parts.dart';
import 'spot_sheet.dart';

const _entries = [0, 500, 1000, 1500, 2000];

// der fertige Tag: draft ist noch nicht geplant, id schon
class OutingDayScreen extends StatefulWidget {
  const OutingDayScreen({
    super.key,
    required this.db,
    required this.calendars,
    this.weather,
    this.draft,
    this.id,
    this.spots = loadSpots,
    this.now = DateTime.now,
  }) : assert((draft == null) != (id == null));

  final AppDb db;
  final Calendars calendars;
  final Weather? weather;
  final DayDraft? draft;
  final String? id;
  final Future<OutingSpots?> Function() spots;
  final DateTime Function() now;

  @override
  State<OutingDayScreen> createState() => _OutingDayScreenState();
}

class _OutingDayScreenState extends State<OutingDayScreen> {
  OutingDesk? _desk;
  late var _draft = widget.draft;
  // was vor dem ersten Ändern dastand
  late var _start = widget.draft;
  late var _id = widget.id;
  // das Ziel an diesem Tag und die kleine Fassung dazu
  OutingPick? _pick;
  OutingPick? _small;
  var _smallReady = false;
  String? _asked;
  final _thing = TextEditingController();
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  var _failed = false;
  var _busy = false;
  // gespeichert, aber der Stand mit dem Ausflug ist noch nicht da
  var _saved = false;
  var _loads = 0;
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
    _thing.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final now = widget.now();
      final stand = await loadOutings(db, widget.calendars, now);
      final spots = await _spots();
      if (!mounted || mine != _loads) return;
      final desk = OutingDesk(db: db, stand: stand, weather: widget.weather, spots: spots, now: now);
      // „Rückgängig“ oder „Losgehen“ hat ihn weggenommen
      if ((_draft == null || _saved) && !stand.outings.any((o) => o.id == _id)) return closeRoute(context);
      setState(() {
        _desk = desk;
        if (_saved) {
          _draft = null;
          _saved = _busy = false;
        }
        _failed = false;
      });
      await _look();
    } catch (e) {
      logCause('Ausflug nicht geladen', e);
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = true;
        _busy = false;
      });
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

  DayDraft? _planned(OutingDesk desk) {
    final o = desk.stand.outings.where((o) => o.id == _id).firstOrNull;
    return o == null ? null : (outing: o, trip: desk.stand.trips[o.tripId], to: null);
  }

  // was die Zieldatei zu Tag und Ziel weiß; sonst steht einfach weniger da
  Future<void> _look() async {
    final desk = _desk;
    final o = (_draft ?? (desk == null ? null : _planned(desk)))?.outing;
    if (desk == null || o == null) return;
    final asked = [o.spot, o.day, o.size, desk.place?.lat, desk.place?.lon, desk.ahead(o.day)].join(' ');
    if (asked == _asked) return;
    _asked = asked;
    setState(() => _smallReady = false);
    try {
      final spot = o.spot == null ? null : desk.spots?.spot(id: o.spot!);
      final pick = spot == null ? null : await desk.pickOn(spot, o.day, anySky: true);
      final small = o.size == OutingSize.small ? null : await desk.smallOn(o.day, wanted: o.smallSpot);
      if (!mounted || asked != _asked) return;
      setState(() {
        _pick = pick;
        _small = small;
        _smallReady = true;
      });
    } catch (e) {
      logCause('Ziel nicht nachgesehen', e);
      _asked = null;
    }
  }

  void _change(DayDraft Function(DayDraft d) change) {
    setState(() => _draft = change(_draft!));
    _look();
  }

  // die Packliste folgt Essen, Rundweg und Ziel
  void _changeOuting(OutingRow Function(OutingRow o) change) => _change((d) {
    final next = change(d.outing);
    final trip = d.trip;
    return (
      outing: next,
      trip: trip?.copyWith(
        items: packJson(repack(packList(trip.items), _desk!.packBase(d.outing), _desk!.packBase(next))),
      ),
      to: d.to,
    );
  });

  void _changeTrip(Trip Function(Trip t) change) => _change((d) => (outing: d.outing, trip: change(d.trip!), to: d.to));

  // eigene Minuten gelten ab jetzt auch für „Losgehen“
  void _drive(int minutes) => _change(
    (d) => (outing: d.outing.copyWith(driveOwn: true), trip: d.trip!.copyWith(wayMin: minutes.clamp(5, 240)), to: d.to),
  );

  void _setItems(List<PackItem> items) => _changeTrip((t) => t.copyWith(items: packJson(items)));

  void _addItem(String name) {
    final pack = packList(_draft!.trip!.items);
    if (pack.any((i) => sameWay(i.name, name))) return;
    _setItems([...pack, (name: name.trim(), done: false)]);
  }

  void _edit() {
    final planned = _planned(_desk!)!;
    setState(() => _draft = _start = planned);
  }

  Future<void> _leave() async {
    if (!await askDiscard(context) || !mounted) return;
    if (_id == null) return Navigator.pop(context);
    setState(() => _draft = null);
    _asked = null;
    unawaited(_look());
  }

  void _done(String text, Undo undo) => outingDone(context, text, undo);

  Future<void> _save(DayDraft draft, String text) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final undo = await _desk!.save(draft);
      if (!mounted) return;
      _id = draft.outing.id;
      _saved = true;
      _done(text, undo);
      await _load();
    } catch (e) {
      logCause('Ausflug nicht gespeichert', e);
      if (!mounted) return;
      ['planen', 'klein', 'tag'].forEach(_taps.free);
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  Future<void> _plan() async {
    if (_taps.blocks('planen')) return;
    if (_thing.text.trim().isNotEmpty) _addItem(_thing.text);
    _thing.clear();
    final draft = _draft!;
    // die kleine Fassung bleibt beim Ausflug, damit sie am Tag selbst noch dieselbe ist
    final outing = draft.outing.size == OutingSize.big
        ? draft.outing.copyWith(smallSpot: Value(_small?.spot.id ?? draft.outing.smallSpot))
        : draft.outing;
    await _save((
      outing: outing,
      trip: draft.trip,
      to: draft.to,
    ), '${_id == null ? 'Geplant' : 'Geändert'}: ${outing.title}');
  }

  Future<void> _takeSmall(DayDraft big) async {
    if (_taps.blocks('klein')) return;
    final desk = _desk!.at(widget.now()), shown = _small;
    try {
      final small = await settleDay(context, desk, big.outing.day, (day) => desk.shrink(big, shown, day));
      if (!mounted) return;
      if (small == null) {
        _asked = null;
        return await _load();
      }
      final text = 'Kleine Fassung: ${small.outing.title}';
      if (_draft == null) return await _save(small, text);
      _change((_) => small);
      _done(text, () async {
        if (mounted && _draft != null) _change((_) => big);
      });
    } catch (e) {
      logCause('Kleine Fassung nicht gerechnet', e);
      _taps.free('klein');
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _otherDay(DayDraft at) async {
    if (_taps.blocks('tag')) return;
    final day = await pickOutingDay(context, _desk!, at.outing.day);
    if (day == null || day == at.outing.day || !mounted) return;
    final desk = _desk!.at(widget.now());
    try {
      final moved = await settleDay(context, desk, day, (day) => desk.moveTo(at, day));
      if (moved == null || !mounted) return;
      if (_draft != null) return _change((_) => moved);
      await _save(moved, 'Verschoben: ${moved.outing.title}');
    } catch (e) {
      logCause('Ausflug nicht verschoben', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _cancel(OutingRow o) async {
    if (_taps.blocks('absagen')) return;
    try {
      final undo = await db.cancelOuting(o.id);
      if (mounted) _done(o.spot == null ? 'Abgesagt.' : canceledText, undo);
    } catch (e) {
      logCause('Ausflug nicht abgesagt', e);
      _taps.free('absagen');
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _tick(Trip trip, PackItem item) async {
    final key = 'pack ${item.name}';
    if (_taps.blocks(key)) return;
    try {
      await db.packItem(trip.id, item.name, done: !item.done);
    } catch (e) {
      logCause('Packliste nicht gespeichert', e);
      _taps.free(key);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _tripsOn() async {
    try {
      await db.savePrefs(const SettingsCompanion(tripsOn: Value(true)));
    } catch (e) {
      logCause('Losgehen nicht eingeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _pickArrival(DateTime at) async {
    final picked = await pickTime(context, from: TimeOfDay.fromDateTime(at), help: 'Da sein um');
    if (picked == null || !mounted || _draft == null) return;
    _changeTrip((t) => t.copyWith(at: DateTime(at.year, at.month, at.day, picked.hour, picked.minute)));
  }

  @override
  Widget build(BuildContext context) => EachMinute(
    now: widget.now,
    builder: (context, now) {
      final desk = _desk;
      final shown = desk == null ? null : _draft ?? _planned(desk);
      final editing = _draft != null;
      final late = !editing || shown?.trip == null ? null : _lateText(shown!.trip!, desk!.zone, now);
      final sides = sideInset(context);
      return SaveScope(
        busy: _busy,
        changed: editing && _draft != _start,
        onLeave: _leave,
        child: Scaffold(
          appBar: AppBar(title: const Text(outingHeading)),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sides,
            children: [
              if (desk == null && _failed) LoadFailed(onRetry: _load),
              if (desk != null && shown != null) ..._day(desk, shown, now, editing: editing),
            ],
          ),
          bottomNavigationBar: desk == null || !editing
              ? null
              : SafeArea(
                  left: false,
                  right: false,
                  minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Padding(
                    padding: sides,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (late != null) ...[
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              late,
                              style: Theme.of(context).textTheme.bodyLarge!
                                  .copyWith(color: Palette.of(context).inkSoft),
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                        FilledButton.icon(
                          onPressed: late != null || _busy ? null : _plan,
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                          icon: Icon(Icons.event_available_rounded, size: iconSize(context)),
                          label: const Text('So planen'),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      );
    },
  );

  // ist er schon geplant, darf man auch unterwegs noch etwas ändern
  String? _lateText(Trip trip, String zone, DateTime now) {
    if (!trip.at.isAfter(now)) return 'Diese Uhrzeit ist schon vorbei. Wähl oben eine andere.';
    final leave = tripTimes(tripFact(trip), zone).leave;
    return _id != null || !leave.isBefore(now)
        ? null
        : 'Los wäre um ${clockOf(leave)} gewesen. Wähl oben eine andere Uhrzeit.';
  }

  List<Widget> _day(OutingDesk desk, DayDraft shown, DateTime now, {required bool editing}) {
    final (:outing, :trip, to: _) = shown;
    final today = outing.day == calendarDay(now);
    final open = editing || stillAhead(outing, trip, desk.zone, now, setS: desk.ahead(outing.day)?.setS);
    final small = outing.size == OutingSize.big && open && _smallReady
        ? SmallVersion(
            pick: _small,
            first: today && desk.stand.weary,
            rough: desk.rough(outing.day),
            today: today,
            onTake: () => _takeSmall(shown),
          )
        : null;
    return [
      _head(desk, outing),
      // an einem Tag mit wenig Kraft steht sie vor allem anderen
      if (small != null && today && desk.stand.weary) small,
      if (trip != null) _course(desk, outing, trip, editing: editing),
      if (trip == null) const SoftNote('Etwa 30 Minuten zu Fuß. Dafür gibt es keine Uhrzeit und keine Meldung.'),
      if (trip != null && editing) ...[_driving(desk, outing, trip), _food(outing)],
      if (trip != null) _packing(trip, editing: editing),
      if (trip != null) _money(desk, outing, editing: editing),
      if (small != null && !(today && desk.stand.weary)) small,
      // was schon war, bleibt, wie es war
      if (open)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (!editing && trip != null) WordButton(Icons.edit_rounded, 'Ändern', _edit),
              WordButton(Icons.calendar_today_rounded, 'Anderer Tag', () => _otherDay(shown)),
              if (!editing)
                WordButton(
                  Icons.event_busy_rounded,
                  'Absagen',
                  () => _cancel(outing),
                  spoken: 'Absagen: ${outing.title}',
                ),
            ],
          ),
        ),
    ];
  }

  Widget _head(OutingDesk desk, OutingRow o) {
    final type = Theme.of(context).textTheme;
    final sky = desk.ahead(o.day);
    final spot = o.spot == null ? null : desk.spots?.spot(id: o.spot!);
    final weather = skyLine(sky);
    final besides = [for (final other in desk.on(o.day, but: o.id)) '„${other.title}“'];
    final web = spot == null || spot.hours == SpotHours.week || !worthHours(spot) ? null : webOf(spot);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text('${weekdayOf(o.day)}, ${o.title}', style: type.headlineSmall)),
          const SizedBox(height: 4),
          Text(
            [
              [
                dayAndMonth(o.day),
                ?weather,
                if (sky?.setS case final set? when !o.indoors)
                  'dunkel ab ${clockOf(DateTime.fromMillisecondsSinceEpoch(set * 1000))}',
              ].join(', '),
              if (weather == null) noSky,
            ].join('. '),
            style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
          ),
          for (final note in [
            if (besides.isNotEmpty) 'An dem Tag steht auch ${besides.join(' und ')}.',
            if (weather != null && (_pick?.far ?? false) && _pick!.spot.id == o.spot) 'Wetter bei dir zu Hause.',
            if (sky != null && outingTipped(indoors: o.indoors, sky: skyOf(sky)))
              desk.rough(o.day) ? 'Bei dem Wetter ist es drinnen sicherer.' : 'Es soll nass werden.',
            if (o.country.isNotEmpty && maybeHoliday(country: o.country, day: o.day))
              'An dem Tag kann dort Feiertag sein. Dann gelten oft andere Zeiten.',
            if (spot != null && worthHours(spot)) hoursLine(desk.spots!, spot, o.day),
          ])
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(note, style: type.bodyLarge),
            ),
          if (web != null)
            OutLinks([(icon: Icons.open_in_new_rounded, word: 'Zur Webseite', url: web)], about: o.title),
          if (spot != null)
            WordButton(
              Icons.info_outline_rounded,
              'Mehr dazu',
              () => showSpotSheet(context, desk.spots!, spot, o.day),
              spoken: 'Mehr dazu: ${o.title}',
            ),
        ],
      ),
    );
  }

  Widget _course(OutingDesk desk, OutingRow o, Trip trip, {required bool editing}) {
    final type = Theme.of(context).textTheme;
    final times = tripTimes(tripFact(trip), desk.zone);
    final plan = planOf(o, trip, desk.zone, setS: desk.ahead(o.day)?.setS);
    DateTime at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);
    final loops = o.spot == null ? const <SpotLoop>[] : desk.spots?.spot(id: o.spot!)?.loops ?? const [];
    return SectionCard(
      heading: 'Ablauf',
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (trip.readyMin + trip.breakfastMin > 0)
              StepRow(times.start, times.fromBed ? 'Aufstehen' : 'Fertigmachen'),
            if (times.breakfast case final eat?) StepRow(eat, 'Frühstück'),
            StepRow(times.leave, 'Los'),
            StepRow(trip.at, 'Da sein'),
            StepRow(at(plan.backMs), 'Zurück'),
            StepRow(at(plan.homeMs), 'Wieder zu Hause'),
          ],
        ),
        if (!editing) Text(_wayText(o, trip), style: softText(context)),
        if (plan.loopKm case final km?) Text('Mit Rundweg, etwa ${kmText(km)}.', style: softText(context)),
        if (plan.loopDark) Text('Für die Runde wird es zu früh dunkel.', style: type.bodyLarge),
        if (arrivesDark(o, trip, desk.zone, setS: desk.ahead(o.day)?.setS))
          Text('Dann ist es schon dunkel.', style: type.bodyLarge),
        if (plan.cut) Text('Zurück geht es, bevor es dunkel wird.', style: type.bodyLarge),
        if (editing) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _pickArrival(trip.at),
              icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
              label: Text(
                'Da sein um ${clockOf(trip.at)}',
                semanticsLabel: 'Da sein um ${clockOf(trip.at)} Uhr, ändern',
              ),
            ),
          ),
          SpanRow(
            'Dableiben',
            o.stayMin,
            step: 15,
            from: shortestStay,
            to: 360,
            onChanged: (min) => _changeOuting((o) => o.copyWith(stayMin: min)),
          ),
          if (loops.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                PickChip(
                  'Ohne Rundweg',
                  selected: o.loopKm == null,
                  onSelected: (_) => _changeOuting((o) => o.copyWith(loopKm: const Value(null))),
                ),
                for (final MapEntry(key: length, value: km) in loopLengths(loops).entries)
                  PickChip(
                    'Rundweg, etwa $length',
                    selected: switch (o.loopKm) {
                      final picked? => kmText(picked) == length,
                      null => false,
                    },
                    onSelected: (_) => _changeOuting((o) => o.copyWith(loopKm: Value(km))),
                  ),
              ],
            ),
          Folded(
            'Zeiten davor',
            children: [
              SpanRow(
                'Fertigmachen',
                trip.readyMin,
                to: 180,
                onChanged: (min) => _changeTrip((t) => t.copyWith(readyMin: min)),
              ),
              SpanRow(
                'Frühstück',
                trip.breakfastMin,
                to: 120,
                onChanged: (min) => _changeTrip((t) => t.copyWith(breakfastMin: min)),
              ),
              SpanRow(
                'Puffer',
                trip.bufferMin,
                to: 120,
                zero: 'keiner',
                onChanged: (min) => _changeTrip((t) => t.copyWith(bufferMin: min)),
              ),
            ],
          ),
        ],
        if (!editing && _mapsLink(desk, o, trip) != null) OutLinks([_mapsLink(desk, o, trip)!], about: o.title),
        if (!desk.stand.prefs.tripsOn) ...[
          Text('Losgehen ist aus, darum meldet sich nichts.', style: type.bodyLarge),
          Align(
            alignment: Alignment.centerLeft,
            child: WordButton(
              Icons.notifications_active_outlined,
              'Einschalten',
              _tripsOn,
              spoken: 'Losgehen einschalten',
            ),
          ),
        ],
      ],
    );
  }

  String _wayText(OutingRow o, Trip trip) => [
    'Etwa ${spanText(trip.wayMin)} Fahrt',
    if (!o.driveOwn) o.lat == null ? ', nur geschätzt' : ', grob aus der Luftlinie geschätzt',
    '.',
  ].join();

  OutLink? _mapsLink(OutingDesk desk, OutingRow o, Trip trip) {
    final way = desk.stand.ways.where((w) => w.id == trip.wayId).firstOrNull;
    final url = switch ((o.spot, o.lat, o.lon)) {
      (_?, final lat?, final lon?) => mapsRoute(null, spot: (lat: lat, lon: lon)),
      // ein eigenes Ziel nur mit dem gesuchten Ort, nie mit seinem Titel
      _ => switch (_draft?.to ?? (way == null ? null : wayPlace(way))) {
        final to? => mapsRoute(to),
        null => null,
      },
    };
    return url == null ? null : (icon: Icons.map_outlined, word: 'In Google Maps ansehen', url: url);
  }

  Widget _driving(OutingDesk desk, OutingRow o, Trip trip) => SectionCard(
    heading: 'Fahrt',
    children: [
      Text(_wayText(o, trip), style: Theme.of(context).textTheme.bodyLarge),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (!o.driveOwn) MarkedChip(Icons.check_rounded, 'Passt', onPressed: () => _drive(trip.wayMin)),
          MarkedChip(
            Icons.remove_rounded,
            '5 weniger',
            spoken: '5 Minuten weniger',
            onPressed: () => _drive(trip.wayMin - 5),
          ),
          MarkedChip(Icons.add_rounded, '5 mehr', spoken: '5 Minuten mehr', onPressed: () => _drive(trip.wayMin + 5)),
        ],
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: OwnNumber(
          word: 'Eigene Minuten',
          hint: '40',
          read: (typed) => switch (int.tryParse(typed)) {
            final min? when min >= 5 && min <= 240 => min,
            _ => null,
          },
          onTake: _drive,
        ),
      ),
      if (_mapsLink(desk, o, trip) case final link?) OutLinks([link], about: o.title),
    ],
  );

  Widget _food(OutingRow o) => SectionCard(
    heading: 'Essen',
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: food, value: word) in foodNames.entries)
            PickChip(
              word,
              selected: o.food == food,
              onSelected: (_) => _changeOuting((o) => o.copyWith(food: food)),
            ),
        ],
      ),
    ],
  );

  Widget _packing(Trip trip, {required bool editing}) {
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    final pack = packList(trip.items);
    if (pack.isEmpty && !editing) return const SizedBox.shrink();
    return SectionCard(
      heading: 'Was muss mit?',
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in pack)
              InkWell(
                key: ValueKey(item.name),
                onTap: editing ? null : () => _tick(trip, item),
                excludeFromSemantics: true,
                child: Row(
                  children: [
                    Expanded(
                      child: ExcludeSemantics(
                        excluding: !editing,
                        child: Text(
                          item.name,
                          style: type.bodyLarge!.copyWith(
                            color: item.done ? soft : null,
                            decoration: item.done ? TextDecoration.lineThrough : null,
                            decorationColor: soft,
                          ),
                        ),
                      ),
                    ),
                    if (editing)
                      IconButton(
                        onPressed: () => _setItems([
                          for (final i in pack)
                            if (i.name != item.name) i,
                        ]),
                        tooltip: '${item.name} wegnehmen',
                        icon: Icon(Icons.close_rounded, color: soft, size: 20),
                      )
                    else
                      CheckRing(
                        done: item.done,
                        label: item.done ? '${item.name}, eingepackt. Zurücknehmen' : '${item.name} einpacken',
                        onTap: () => _tick(trip, item),
                      ),
                  ],
                ),
              ),
          ],
        ),
        if (editing)
          AddName(
            key: const ValueKey('mitnehmen'),
            what: 'Noch etwas einpacken',
            spoken: 'Etwas für die Liste',
            hint: 'Etwas Eigenes',
            ideas: tripItems,
            have: [for (final i in pack) i.name],
            text: _thing,
            onAdd: _addItem,
          ),
      ],
    );
  }

  Widget _money(OutingDesk desk, OutingRow o, {required bool editing}) {
    final km = desk.kmTo(o), entry = o.entryCents;
    final drive = km == null ? null : outingDriveCents(km: km);
    final there = o.food == OutingFood.there;
    final total = outingTotalCents(driveCents: drive ?? 0, meal: mealOf(o.food), entryCents: entry);
    final parts = [if (drive != null) 'die Fahrt', if (there) 'Essen', if ((entry ?? 0) > 0) 'Eintritt'];
    void pay(int? cents) => _changeOuting((o) => o.copyWith(entryCents: Value(cents)));
    return SectionCard(
      heading: 'Geld',
      children: [
        Text(
          [
            if (parts.isNotEmpty)
              'Etwa ${wholeEuros(total)} für ${parts.length < 2 ? parts.join() : '${parts.sublist(0, parts.length - 1).join(', ')} und ${parts.last}'}.',
            if (drive == null) 'Was die Fahrt kostet, weiß ich nicht.',
            if (entry == null) 'Eintritt steht nicht da.' else if (entry == 0) 'Eintritt frei.',
          ].join(' '),
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        if (editing) ...[
          ExcludeSemantics(child: Text('Eintritt', style: Theme.of(context).textTheme.labelMedium)),
          Semantics(
            container: true,
            explicitChildNodes: true,
            label: 'Eintritt',
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final cents in {..._entries, ?entry})
                  PickChip(wholeEuros(cents), selected: cents == entry, onSelected: (on) => pay(on ? cents : null)),
              ],
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: OwnNumber(word: 'Anderer Betrag', hint: '7,50', read: parseCents, onTake: pay),
          ),
        ],
      ],
    );
  }
}

// „Rückgängig“ steht noch da, wenn die Seite schon zu ist; scheitert es, steht es wieder da
void outingDone(BuildContext context, String text, Undo undo) {
  snack(
    context,
    text,
    undo: () async {
      try {
        await undo();
      } catch (e) {
        logCause('Ausflug nicht zurückgenommen', e);
        if (context.mounted) outingDone(context, notSaved, undo);
      }
    },
  );
}
