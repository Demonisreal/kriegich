import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/trips.dart';
import '../../jam/jam.dart';
import '../../src/rust/api/trip.dart';
import '../../theme.dart';
import '../../weather/weather.dart' show Place;
import '../history/form_sheet.dart';
import '../settings/place_sheet.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../tasks/labels.dart' show dayShort;
import '../therapy/name_list.dart';
import '../today/today.dart' show dateLabel, nextDay;
import 'road_sheet.dart';
import 'trips.dart';

typedef SavedTrip = ({String title, Future<void> Function() undo});

// ein Termin zum Übernehmen, appointmentId nur aus „Termine“
typedef TripSpot = ({String title, DateTime at, String? appointmentId});

// away sind die Abfahrten der Reisen
typedef TripChoices = ({List<TripSpot> spots, List<WayRow> ways, List<Trip> last, Set<String> away, String zone});

const _shownSpots = 5;

Future<TripChoices> loadTripChoices(AppDb db, Calendars calendars, DateTime now) async {
  final until = DateTime(now.year, now.month, now.day + 8);
  final prefs = await db.prefs();
  final planned = await db.tripsAfter(now);
  final spots = <TripSpot>[
    if (prefs.apptsOn)
      for (final a in await db.liveAppointments())
        if (a.at.isAfter(now) && a.at.isBefore(until)) (title: a.title, at: a.at, appointmentId: a.id),
  ];
  if (prefs.calendarOn) {
    try {
      for (final e in await upcomingEvents(calendars, db, readIds(prefs), now, until)) {
        final title = e.title.trim().isEmpty ? 'Termin' : e.title.trim();
        // derselbe Termin steht oft in beiden
        if (spots.any((s) => sameWay(s.title, title) && s.at.isAtSameMomentAs(e.start))) continue;
        spots.add((title: title, at: e.start, appointmentId: null));
      }
    } catch (e) {
      logCause('Kalender für Losgehen nicht gelesen', e);
    }
  }
  spots.removeWhere(
    (s) => planned.any(
      (t) =>
          (s.appointmentId != null && t.appointmentId == s.appointmentId) ||
          (sameWay(t.title, s.title) && t.at.isAtSameMomentAs(s.at)),
    ),
  );
  return (
    spots: spots..sort((a, b) => a.at.compareTo(b.at)),
    ways: await db.liveWays(),
    last: await db.lastTrips(),
    away: await db.journeyTrips(),
    zone: prefs.timeZone,
  );
}

Future<SavedTrip?> showTripSheet(
  BuildContext context,
  AppDb db,
  Calendars calendars, {
  Trip? trip,
  DayWeatherOf? dayWeather,
  Jams? jams,
  DateTime Function() now = DateTime.now,
}) async {
  final choices = await loadTripChoices(db, calendars, now());
  if (!context.mounted) return null;
  return showModalBottomSheet<SavedTrip>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => TripSheet(db: db, choices: choices, trip: trip, dayWeather: dayWeather, jams: jams, now: now),
  );
}

class TripSheet extends StatefulWidget {
  const TripSheet({
    super.key,
    required this.db,
    required this.choices,
    this.trip,
    this.dayWeather,
    this.jams,
    required this.now,
  });

  final AppDb db;
  final TripChoices choices;
  // zum Ändern
  final Trip? trip;
  final DayWeatherOf? dayWeather;
  final Jams? jams;
  final DateTime Function() now;

  @override
  State<TripSheet> createState() => _TripSheetState();
}

// woher Titel und Zeit kommen; none: noch nichts gewählt
enum _Source { none, appointment, calendar, journey, own }

class _TripSheetState extends State<TripSheet> {
  late final _title = TextEditingController(text: widget.trip?.title);
  final _thing = TextEditingController();
  late var _source = switch (widget.trip) {
    null => widget.choices.spots.isEmpty ? _Source.own : _Source.none,
    final t when widget.choices.away.contains(t.id) => _Source.journey,
    final t => t.appointmentId == null ? _Source.own : _Source.appointment,
  };
  late var _appointmentId = widget.trip?.appointmentId;
  late DateTime _at = widget.trip?.at ?? _tomorrowTen();
  // null: noch nicht angefasst, dann gilt der Vorschlag für das Ziel
  late int? _way = widget.trip?.wayMin;
  late int? _ready = widget.trip?.readyMin;
  late int? _breakfast = widget.trip?.breakfastMin;
  late int? _buffer = widget.trip?.bufferMin;
  late List<PackItem>? _items = switch (widget.trip) {
    null => null,
    final t => packList(t.items),
  };
  Drive? _drive;
  var _allSpots = false;
  var _noMaps = false;
  var _busy = false;
  var _failed = false;
  // der zweite Tipp auf „Weg planen“ oder „Nehmen“ träfe sonst, was jetzt dort steht
  late Timer _settling;
  late final String _start;

  @override
  void initState() {
    super.initState();
    _start = _shape();
    _settle();
    _title.addListener(_redraw);
    _thing.addListener(_redraw);
  }

  @override
  void dispose() {
    _settling.cancel();
    _title.dispose();
    _thing.dispose();
    super.dispose();
  }

  void _redraw() => setState(() {});

  void _settle() => _settling = Timer(const Duration(milliseconds: 400), () {});

  DateTime _tomorrowTen() {
    final now = widget.now();
    return DateTime(now.year, now.month, now.day + 1, 10);
  }

  String _shape() => [
    _title.text.trim(),
    _thing.text.trim(),
    _appointmentId,
    _at,
    _way,
    _ready,
    _breakfast,
    _buffer,
    _items,
    ...?_drive?.roads,
    _drive?.to,
  ].join('\n');

  TripPrefill get _hint =>
      prefill(_title.text.trim(), _at, widget.choices.ways, widget.choices.last, widget.choices.zone);

  List<PackItem> _pack(TripPrefill hint) => _items ?? [for (final name in hint.items) (name: name, done: false)];

  TripFact _fact(TripPrefill hint) => TripFact(
    id: '',
    atMs: _at.millisecondsSinceEpoch,
    way: _way ?? hint.way,
    ready: _ready ?? hint.ready,
    breakfast: _breakfast ?? hint.breakfast,
    buffer: _buffer ?? hint.buffer,
  );

  Drive _driven(TripPrefill hint) {
    if (_drive case final drive?) return drive;
    final trip = widget.trip;
    // heißt der Termin inzwischen anders, kennt nur sein Weg noch die Autobahnen
    final own = trip == null ? null : widget.choices.ways.where((w) => w.id == trip.wayId).firstOrNull;
    return own != null && (!hint.known || sameWay(_title.text, trip!.title))
        ? (roads: wayRoads(own), to: wayPlace(own))
        : (roads: hint.roads, to: hint.to);
  }

  void _setRoads(Iterable<String> roads) => setState(() => _drive = (roads: [...roads], to: _driven(_hint).to));

  Future<void> _addRoad() async {
    final have = _driven(_hint).roads;
    final ways = [...widget.choices.ways]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final road = await pickRoad(context, recent: {for (final w in ways) ...wayRoads(w)}.toList(), have: have);
    if (road != null && mounted) _setRoads([...have, road]);
  }

  Future<void> _pickPlace(Jams jams) {
    final drive = _driven(_hint);
    return pickPlace(
      context,
      jams.weather.service,
      title: 'Wohin ungefähr?',
      about:
          'Die nächste größere Stadt reicht. Open-Meteo bekommt den Ortsnamen zum Suchen und sieht deine IP-Adresse. '
          'Gemerkt wird die Lage auf rund 10 km genau. '
          'Google Maps bekommt den Ort erst, wenn du auf „In Google Maps ansehen“ tippst.',
      chosen: drive.to != null,
      onPick: (to) => setState(() => _drive = (roads: drive.roads, to: to)),
    );
  }

  void _take(TripSpot spot) {
    if (_settling.isActive) return;
    _settle();
    setState(() {
      _source = spot.appointmentId == null ? _Source.calendar : _Source.appointment;
      _appointmentId = spot.appointmentId;
      _at = spot.at;
    });
    _title.text = spot.title;
  }

  void _own() {
    if (_settling.isActive) return;
    _settle();
    setState(() => _source = _Source.own);
  }

  void _again() {
    if (_settling.isActive) return;
    _settle();
    setState(() {
      _source = _Source.none;
      _appointmentId = null;
      _at = _tomorrowTen();
    });
    _title.clear();
  }

  void _setDay(DateTime day) => setState(() => _at = DateTime(day.year, day.month, day.day, _at.hour, _at.minute));

  Future<void> _pickDay() async {
    final now = widget.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await pickDate(
      context,
      from: _at.isBefore(today) ? today : _at,
      first: today,
      last: DateTime(now.year + 1, now.month, now.day),
      help: 'Dort sein am',
    );
    if (picked != null) _setDay(picked);
  }

  Future<void> _pickTime() async {
    final picked = await pickTime(context, from: TimeOfDay.fromDateTime(_at), help: 'Dort sein um');
    if (picked == null) return;
    setState(() => _at = DateTime(_at.year, _at.month, _at.day, picked.hour, picked.minute));
  }

  Future<void> _maps() async {
    var opened = false;
    try {
      // ohne Ziel, sonst erführe die Karten-App, wohin Mika will
      opened = await launchUrl(Uri.parse('geo:0,0'));
    } catch (e) {
      logCause('Karten nicht geöffnet', e);
    }
    if (mounted) setState(() => _noMaps = !opened);
  }

  void _add(String name) {
    final pack = _pack(_hint);
    if (pack.any((i) => sameWay(i.name, name))) return;
    setState(() => _items = [...pack, (name: name.trim(), done: false)]);
  }

  void _remove(String name) => setState(
    () => _items = [
      for (final i in _pack(_hint))
        if (i.name != name) i,
    ],
  );

  Future<void> _save() async {
    if (_busy || _settling.isActive) return;
    if (_thing.text.trim().isNotEmpty) _add(_thing.text);
    setState(() {
      _busy = true;
      _failed = false;
    });
    final hint = _hint;
    final fact = _fact(hint);
    final title = _title.text.trim();
    try {
      final undo = await widget.db.saveTrip(
        TripsCompanion(
          id: widget.trip == null ? const Value.absent() : Value(widget.trip!.id),
          title: Value(title),
          at: Value(_at),
          appointmentId: Value(_appointmentId),
          wayMin: Value(fact.way),
          readyMin: Value(fact.ready),
          breakfastMin: Value(fact.breakfast),
          bufferMin: Value(fact.buffer),
          items: Value(packJson(_pack(hint))),
        ),
        drive: widget.jams == null ? null : _driven(hint),
      );
      if (mounted) closeRoute<SavedTrip>(context, (title: title, undo: undo));
    } catch (e) {
      logCause('Weg nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final past = !_at.isAfter(widget.now());
    final ready = _source != _Source.none && _title.text.trim().isNotEmpty && !past && !_busy;
    return FormSheet(
      changed: _shape() != _start,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: ready ? _save : null,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(
          header: true,
          child: Text(widget.trip == null ? 'Weg planen' : 'Weg ändern', style: type.headlineSmall),
        ),
        const Heading('Wohin?'),
        ..._where(type),
        if (_source != _Source.none) ...[
          const Heading('Wie lange?', padding: EdgeInsets.only(top: 28, bottom: 8)),
          ..._howLong(type, past: past),
          if (_source != _Source.journey) ...[
            const Heading('Was muss mit?', padding: EdgeInsets.only(top: 28, bottom: 8)),
            ..._what(type),
          ],
        ],
      ],
    );
  }

  List<Widget> _where(TextTheme type) {
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final spots = widget.choices.spots;
    return switch (_source) {
      _Source.none => [
        for (final spot in _allSpots ? spots : spots.take(_shownSpots))
          _SpotRow(spot, now: widget.now(), onTake: _take),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _own,
              icon: Icon(Icons.edit_rounded, size: iconSize(context)),
              label: const Text('Etwas anderes'),
            ),
            if (!_allSpots && spots.length > _shownSpots)
              TextButton.icon(
                onPressed: () => setState(() => _allSpots = true),
                icon: Icon(Icons.unfold_more_rounded, size: iconSize(context)),
                label: const Text('Alle zeigen'),
              ),
          ],
        ),
      ],
      _Source.appointment || _Source.calendar || _Source.journey => [
        Text(_title.text, style: type.titleMedium),
        const SizedBox(height: 2),
        Text('${dayWord(_at, widget.now())}, ${clockOf(_at)}', style: type.bodyLarge),
        const SizedBox(height: 4),
        Text(switch (_source) {
          _Source.calendar => 'Änderst du den Termin im Kalender, ändere ihn auch hier.',
          _Source.journey => 'Kommt aus „Wegfahren“. Änderst du Ziel oder Uhrzeit dort, stimmt es auch hier.',
          _ => 'Kommt aus „Termine“. Änderst du ihn dort, stimmt es auch hier.',
        }, style: soft),
        if (widget.trip == null) _textButton(Icons.undo_rounded, 'Doch etwas anderes', _again),
      ],
      _Source.own => [
        FillChips(names: tripTitles, text: _title),
        Semantics(
          label: 'Wohin?',
          child: TextField(
            controller: _title,
            maxLength: 60,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Ein Wort reicht', counterText: ''),
          ),
        ),
        const Heading('Wann musst du dort sein?'),
        _days(),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _pickTime,
            icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
            label: Text('${clockOf(_at)}\u00a0Uhr', semanticsLabel: '${clockOf(_at)} Uhr, ändern'),
          ),
        ),
        if (widget.trip == null && spots.isNotEmpty)
          _textButton(Icons.undo_rounded, 'Zurück zu deinen Terminen', _again),
      ],
    };
  }

  Widget _days() {
    final now = widget.now();
    final today = dateOf(now), tomorrow = nextDay(today), day = dateOf(_at);
    final other = day != today && day != tomorrow;
    // mit Wochentag, nach Mitternacht ist sonst unklar, welcher Morgen gemeint ist
    String named(String word, String day) => '$word, ${dayShort[DateTime.parse(day).weekday - 1]}';
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        PickChip(named('Heute', today), selected: day == today, onSelected: (_) => _setDay(DateTime.parse(today))),
        PickChip(
          named('Morgen', tomorrow),
          selected: day == tomorrow,
          onSelected: (_) => _setDay(DateTime.parse(tomorrow)),
        ),
        PickChip(other ? dateLabel(day) : 'Anderer Tag', selected: other, onSelected: (_) => _pickDay()),
      ],
    );
  }

  List<Widget> _howLong(TextTheme type, {required bool past}) {
    final p = Palette.of(context);
    final soft = type.bodySmall!.copyWith(color: p.inkSoft);
    final hint = _hint;
    final fact = _fact(hint);
    final now = widget.now();
    final away = _source == _Source.journey;
    final times = tripTimes(fact, widget.choices.zone);
    final ahead = [for (final (:at, :what) in stepsAhead(times, now)) '$what\u00a0${clockOf(at)}'].join(' · ');
    return [
      if (!away) ...[
        _Minutes('Weg', fact.way, from: 5, to: 240, zero: '', onChanged: (min) => setState(() => _way = min)),
        if (_way == null)
          Text(
            hint.known ? 'Wie beim letzten Mal.' : 'Nur geschätzt. Stell ein, wie lange du wirklich brauchst.',
            style: soft,
          ),
        _textButton(Icons.map_outlined, 'In Karten nachsehen', _maps),
        if (_noMaps)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(liveRegion: true, child: Text('Ich finde keine Karten-App.', style: type.bodyLarge)),
          ),
        if (widget.jams case final jams?) ..._autobahn(type, jams, _driven(hint)),
      ],
      _Minutes('Fertigmachen', fact.ready, to: 180, zero: 'keins', onChanged: (min) => setState(() => _ready = min)),
      _Minutes(
        'Frühstück',
        fact.breakfast,
        to: 120,
        zero: 'keins',
        onChanged: (min) => setState(() => _breakfast = min),
      ),
      if (!away)
        _Minutes('Puffer', fact.buffer, to: 120, zero: 'keiner', onChanged: (min) => setState(() => _buffer = min)),
      const SizedBox(height: 12),
      if (past)
        Text(
          away ? 'Diese Uhrzeit ist schon vorbei.' : 'Diese Uhrzeit ist schon vorbei. Wähl oben eine andere.',
          style: type.bodyLarge,
        )
      else ...[
        if (ahead.isNotEmpty)
          Text(ahead, style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        if (tripNow(fact, times, now) case final text?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(text, style: type.bodyLarge),
          ),
      ],
    ];
  }

  List<Widget> _autobahn(TextTheme type, Jams jams, Drive drive) {
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    String named(Place at) => [at.name, if (at.region.isNotEmpty) at.region].join(', ');
    return [
      const SizedBox(height: 4),
      Text('Fährst du über die Autobahn?', style: type.titleMedium),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final road in drive.roads)
            MarkedChip(
              Icons.close_rounded,
              road,
              spoken: '$road wegnehmen',
              onPressed: () => _setRoads(drive.roads.where((r) => r != road)),
            ),
          if (drive.roads.length < mostRoads) MarkedChip(Icons.add_rounded, 'Autobahn dazu', onPressed: _addRoad),
        ],
      ),
      if (drive.roads.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(
          'Kriegich sieht vor dem Losgehen nach, ob dort Stau ist. Die Autobahn GmbH erfährt nur, um welche Autobahn es geht, und deine IP-Adresse.',
          style: soft,
        ),
        const SizedBox(height: 16),
        Text('Wohin ungefähr?', style: type.titleMedium),
        if (drive.to case final to?) Text(named(to), style: type.bodyLarge),
        _textButton(Icons.place_outlined, drive.to == null ? 'Ort suchen' : 'Anderer Ort', () => _pickPlace(jams)),
        ListenableBuilder(
          listenable: jams.weather,
          builder: (context, _) => switch (jams.weather.place) {
            final from? => Text('Los geht es in ${from.name}, wie beim Wetterfoto.', style: soft),
            null => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Und wo startest du? Der Ort gilt auch fürs Wetterfoto.', style: type.bodyLarge),
                _textButton(
                  Icons.home_outlined,
                  'Startort suchen',
                  () => showPlaceSheet(context, jams.weather, title: 'Wo startest du?'),
                ),
              ],
            ),
          },
        ),
      ],
      const SizedBox(height: 16),
    ];
  }

  List<Widget> _what(TextTheme type) {
    final p = Palette.of(context);
    final pack = _pack(_hint);
    final rain = widget.dayWeather?.call(dateOf(_at))?.rain ?? false;
    return [
      if (rain && !pack.any((i) => sameWay(i.name, umbrella)))
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('Für den Tag ist Regen angesagt.', style: type.bodyLarge),
        ),
      for (final item in pack)
        Row(
          key: ValueKey(item.name),
          children: [
            Expanded(child: Text(item.name, style: type.bodyLarge)),
            IconButton(
              onPressed: () => _remove(item.name),
              tooltip: '${item.name} wegnehmen',
              icon: Icon(Icons.close_rounded, color: p.inkSoft, size: 20),
            ),
          ],
        ),
      const SizedBox(height: 4),
      AddName(
        key: const ValueKey('mitnehmen'),
        what: 'Etwas mitnehmen',
        spoken: 'Etwas für die Liste',
        hint: 'Etwas Eigenes',
        ideas: [
          if (rain) umbrella,
          for (final name in tripItems)
            if (!rain || name != umbrella) name,
        ],
        have: [for (final i in pack) i.name],
        text: _thing,
        onAdd: _add,
      ),
    ];
  }

  Widget _textButton(IconData icon, String word, VoidCallback onTap) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: onTap,
      style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word),
    ),
  );
}

class _SpotRow extends StatelessWidget {
  const _SpotRow(this.spot, {required this.now, required this.onTake});

  final TripSpot spot;
  final DateTime now;
  final ValueChanged<TripSpot> onTake;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final when = '${dayWord(spot.at, now)}, ${clockOf(spot.at)}';
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(spot.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: type.titleMedium),
        const SizedBox(height: 2),
        Text(when, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
      ],
    );
    final take = OutlinedButton.icon(
      onPressed: () => onTake(spot),
      icon: Icon(Icons.check_rounded, size: iconSize(context)),
      label: Text('Nehmen', semanticsLabel: 'Nehmen: ${spot.title}, $when'),
    );
    // bei großer Schrift bliebe neben dem Knopf nur ein halbes Wort
    final stacked = MediaQuery.textScalerOf(context).scale(10) >= 15;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: stacked
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [words, const SizedBox(height: 6), take])
          : Row(
              children: [
                Expanded(child: words),
                const SizedBox(width: 12),
                take,
              ],
            ),
    );
  }
}

// Dauer in Fünferschritten, Name links und Stepper rechts
class _Minutes extends StatelessWidget {
  const _Minutes(
    this.name,
    this.minutes, {
    this.from = 0,
    required this.to,
    required this.zero,
    required this.onChanged,
  });

  final String name;
  final int minutes;
  final int from;
  final int to;
  // steht statt „0 min“
  final String zero;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final stepper = CountStepper(
      label: name,
      count: minutes ~/ 5,
      min: from ~/ 5,
      max: to ~/ 5,
      text: (n) => n == 0 ? zero : '${n * 5}\u00a0min',
      lessTip: '$name kürzer',
      moreTip: '$name länger',
      onChanged: (n) => onChanged(n * 5),
    );
    final word = ExcludeSemantics(child: Text(name, style: Theme.of(context).textTheme.titleMedium));
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: MediaQuery.textScalerOf(context).scale(10) >= 15
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [word, const SizedBox(height: 4), stepper])
          : Row(
              children: [
                Expanded(child: word),
                SizedBox(width: 48 * 2 + 32 + withText(context, 60), child: stepper),
              ],
            ),
    );
  }
}
