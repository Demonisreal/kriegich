import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../data/outing_tables.dart';
import '../../data/outings.dart';
import '../../data/signs.dart';
import '../../data/trips.dart';
import '../../notify/planner.dart' show busyAhead;
import '../../src/rust/api/ideas.dart' show ideaEnergy;
import '../../src/rust/api/money.dart' show MoneyInput;
import '../../src/rust/api/outing.dart';
import '../../src/rust/api/remind.dart' show Busy;
import '../../src/rust/api/trip.dart' show TripFact;
import '../../weather/weather.dart';
import '../today/today.dart' show daysBefore;
import '../trips/trips.dart';
import 'outing.dart';

// to ist der gesuchte Ort eines eigenen Ziels, ohne trip gibt es keinen Weg
typedef DayDraft = ({OutingRow outing, Trip? trip, Place? to});

// warum ein Tag nicht passt
enum DayTrouble { storm, shut, late }

typedef OwnGoal = ({String title, Place? place, bool indoors});

typedef OutingStand = ({
  Setting prefs,
  List<OutingRow> outings,
  Map<String, Trip> trips,
  List<SpotNote> notes,
  List<OutingMarkRow> saved,
  // Minuten je Ziel, klein geschrieben
  Map<String, int> drives,
  List<WayRow> ways,
  List<Trip> last,
  // Vorgaben für „Wie viel?“
  int energy,
  int cost,
  // heute wenig Kraft oder die kleinere Ansicht
  bool weary,
  List<Busy> busy,
});

Future<OutingStand> loadOutings(AppDb db, Calendars calendars, DateTime now) async {
  final stand = await db.transaction(() async {
    final prefs = await db.prefs();
    final day = await db.today(), yesterday = daysBefore(day, 1);
    final drive = {for (final m in await db.moodsBetween(yesterday, day)) m.day: m.drive};
    final outings = await db.liveOutings();
    final own = await db.outingTrips();
    return (
      prefs: prefs,
      outings: outings,
      trips: {for (final o in outings) ?o.tripId: ?await db.liveTrip(o.tripId!)},
      notes: await db.spotNotes(calendarDay(now)),
      saved: await db.spotMarks(SpotMark.saved),
      drives: await db.knownDrives(),
      ways: await db.liveWays(),
      last: await db.lastTrips(),
      energy: ideaEnergy(today: drive[day], yesterday: drive[yesterday]),
      cost: prefs.moneyOn ? _costOf(await db.moneyPage(now)) : 1,
      weary: await db.smallView(day) != null || drive[day] != null && ideaEnergy(today: drive[day]) == 1,
      busy: [
        if (prefs.apptsOn)
          for (final a in await db.liveAppointments())
            if (a.at.isAfter(now)) _at(a.at),
        for (final t in await db.tripsAfter(now))
          if (!own.containsKey(t.id)) _at(t.at),
      ],
    );
  });
  try {
    for (final (start, end) in await busyAhead(db, calendars, stand.prefs, now)) {
      stand.busy.add(Busy(fromMs: start.millisecondsSinceEpoch, toMs: end.millisecondsSinceEpoch));
    }
  } catch (e) {
    logCause('Kalender für Ausflug nicht gelesen', e);
  }
  return stand;
}

// eine Minute lang, ein Termin ohne Dauer träfe sonst nichts
Busy _at(DateTime at) => Busy(fromMs: at.millisecondsSinceEpoch, toMs: at.millisecondsSinceEpoch + 60000);

int _costOf(MoneyPage page) =>
    triedRule(
      () => outingCostLevel(
        money: MoneyInput(
          today: page.day,
          startDay: page.prefs.moneyStartDay,
          stand: page.stand == null ? null : standOf(page.stand!),
          items: [for (final m in page.items) factOf(m)],
          spends: [for (final s in page.spent) spendOf(s)],
        ),
      ),
    ) ??
    1;

// rechnet mit dem, was beim Laden galt; die Regeln stehen alle in Rust
class OutingDesk {
  OutingDesk({required this.db, required this.stand, required this.weather, required this.spots, required this.now});

  final AppDb db;
  final OutingStand stand;
  final Weather? weather;
  // null, wenn sich die Zieldatei nicht lesen lässt
  final OutingSpots? spots;
  final DateTime now;

  // derselbe Stand, nur die Uhr ist weiter
  OutingDesk at(DateTime now) => OutingDesk(db: db, stand: stand, weather: weather, spots: spots, now: now);

  String get zone => stand.prefs.timeZone;
  Place? get place => weather?.place;

  DayAhead? ahead(String day) => weather?.dayAhead(day);

  // draußen zu gefährlich
  bool rough(String day) => switch (ahead(day)) {
    final sky? => stormy(sky),
    null => false,
  };

  TripPrefill _habit(DateTime at) => prefill('', at, stand.ways, stand.last, zone);

  OutingAsk ask(
    String day, {
    required int energy,
    required int cost,
    int? maxDrive,
    SpotWish wish = SpotWish.any,
    bool inRain = false,
    bool anySky = false,
  }) {
    final from = place!, sky = ahead(day);
    final habit = _habit(DateTime.parse('$day 11:00'));
    return OutingAsk(
      lat: from.lat,
      lon: from.lon,
      day: day,
      nowMs: now.millisecondsSinceEpoch,
      timeZone: zone,
      beforeDrive: habit.ready + habit.buffer,
      energy: energy,
      cost: cost,
      maxDrive: maxDrive,
      wish: wish,
      sky: anySky ? null : skyOf(sky),
      sunsetMs: sky?.setS == null ? null : sky!.setS! * 1000,
      inRain: inRain,
    );
  }

  String? bestDay(Iterable<String> days) => outingBestDay(
    days: [for (final d in days) OutingDay(day: d, sky: skyOf(ahead(d)))],
    events: stand.busy,
    nowMs: now.millisecondsSinceEpoch,
    timeZone: zone,
  );

  // Luftlinie vom Wetterort, null ohne Ort
  double? kmTo(OutingRow o) => o.lat == null || o.lon == null || place == null ? null : _wayTo(o.lat!, o.lon!).km;

  OutingWay _wayTo(double lat, double lon) => outingWay(fromLat: place!.lat, fromLon: place!.lon, lat: lat, lon: lon);

  int? knownDrive(String title) => stand.drives[title.trim().toLowerCase()];

  List<String> packBase(OutingRow o) => outingPack(
    sky: skyOf(ahead(o.day)),
    kind: kindOf(o),
    withLoop: o.loopKm != null,
    meal: mealOf(o.food),
    abroad: o.country != 'DE',
  );

  List<OutingRow> on(String day, {String? but}) => [
    for (final o in stand.outings)
      if (o.day == day && o.id != but) o,
  ];

  SpotNote? _own(OutingPick? pick) => switch (pick) {
    OutingPick(estimated: true, :final spot) when knownDrive(spot.name) != null => SpotNote(
      spot: spot.id,
      saved: false,
      hidden: false,
      ownDrive: knownDrive(spot.name),
    ),
    _ => null,
  };

  // Ziele, die nur unter ihrem Namen in „Losgehen“ stehen, kennt Rust erst beim zweiten Mal
  Future<OutingFound> find(OutingAsk ask) async {
    final found = await spots!.find(notes: stand.notes, ask: ask);
    final known = [for (final p in found.picks) ?_own(p)];
    return known.isEmpty ? found : spots!.find(notes: [...stand.notes, ...known], ask: ask);
  }

  // ein bestimmtes Ziel an einem bestimmten Tag, ab from; null: zu, zu spät oder draußen bei Sturm
  Future<OutingPick?> pickOn(
    OutingSpot spot,
    String day, {
    int? energy,
    bool small = false,
    DateTime? from,
    bool anySky = false,
  }) async {
    if (place == null || spots == null) return null;
    final known = knownDrive(spot.name);
    final drive = known ?? _wayTo(spot.lat, spot.lon).drive;
    final there = from ?? (small ? _arrive(day, drive, small: true) : null);
    final habit = _habit(DateTime.parse('$day 11:00'));
    final start = there?.subtract(Duration(minutes: habit.ready + habit.buffer + drive));
    final found = await spots!.find(
      notes: [
        for (final n in stand.notes)
          if (n.spot == spot.id && !n.hidden) n,
        SpotNote(spot: spot.id, saved: false, hidden: false, ownDrive: known),
      ],
      ask: at(start != null && start.isAfter(now) ? start : now).ask(
        day,
        energy: small ? 1 : energy ?? stand.energy,
        cost: 2,
        maxDrive: drive,
        inRain: !spot.indoors,
        anySky: anySky,
      ),
    );
    return found.picks.where((p) => p.spot.id == spot.id).firstOrNull;
  }

  // bei einem geplanten Ausflug bleibt die kleine Fassung, die schon dort stand
  Future<OutingPick?> smallOn(String day, {String? wanted, int? cost}) async {
    if (spots == null || place == null) return null;
    final notes = [...stand.notes, if (wanted != null) SpotNote(spot: wanted, saved: true, hidden: false)];
    while (true) {
      final pick = await spots!.small(
        notes: notes,
        ask: ask(day, energy: stand.energy, cost: cost ?? stand.cost),
      );
      final known = _own(pick);
      if (known == null) return pick;
      notes.add(known);
    }
  }

  // eine Stunde oder weniger war mit wenig Kraft geplant
  int _energyFor(OutingRow o) => o.stayMin <= 60 ? 1 : energyNames.keys.last;

  Future<DayTrouble?> trouble(DayDraft draft) async {
    final (:outing, :trip, to: _) = draft;
    final day = outing.day;
    final spot = outing.spot == null ? null : spots?.spot(id: outing.spot!);
    if (rough(day) && !outing.indoors && (spot != null || trip == null)) return DayTrouble.storm;
    if (_shut(outing, day)) return DayTrouble.shut;
    if (trip != null && calendarDay(trip.at) != day) return DayTrouble.late;
    if (spot == null || place == null) return null;
    final fits = await pickOn(spot, day, energy: _energyFor(outing), small: outing.size == OutingSize.small);
    return fits == null ? DayTrouble.late : null;
  }

  bool _shut(OutingRow o, String day) => o.spot != null && (spots?.openOn(id: o.spot!, day: day)?.isEmpty ?? false);

  // eine Viertelstunde vor der Tür zu warten ist in Ordnung; ganz zu fragt schon trouble
  bool _openAt(OutingRow o, DateTime at) {
    final open = o.spot == null ? null : spots?.openOn(id: o.spot!, day: calendarDay(at));
    if (open == null || open.isEmpty) return true;
    final from = at.hour * 60 + at.minute;
    return open.any((span) => span.from - from < 15 && from + o.stayMin <= span.to);
  }

  // der nächste Tag, den auch die Vorschläge nähmen
  Future<DayDraft?> nextFit(DayDraft refused, Future<DayDraft> Function(String day) on) async {
    final o = refused.outing;
    for (var i = 1; i <= 14; i++) {
      final day = daysBefore(o.day, -i);
      final wet = (o.spot != null || refused.trip == null) && outingTipped(indoors: o.indoors, sky: skyOf(ahead(day)));
      if (wet || _shut(o, day) || this.on(day, but: o.id).isNotEmpty) continue;
      final draft = await on(day);
      if (await trouble(draft) == null) return draft;
    }
    return null;
  }

  Trip _trip(String title, DateTime at, int way) {
    final habit = _habit(at);
    TripFact fact(int breakfast) => TripFact(
      id: '',
      atMs: at.millisecondsSinceEpoch,
      way: way,
      ready: habit.ready,
      breakfast: breakfast,
      buffer: habit.buffer,
    );
    // für heute Vormittag reicht es oft nicht mehr zum Frühstück
    final late = tripTimes(fact(habit.breakfast), zone).start.isBefore(now);
    return Trip(
      id: '',
      title: title,
      at: at,
      wayMin: way,
      readyMin: habit.ready,
      breakfastMin: late ? 0 : habit.breakfast,
      bufferMin: habit.buffer,
      items: '[]',
      updatedAt: now,
    );
  }

  DayDraft _packed(
    OutingRow outing,
    Trip trip, {
    Place? to,
    List<PackItem> had = const [],
    List<String> before = const [],
  }) => (outing: outing, trip: trip.copyWith(items: packJson(repack(had, before, packBase(outing)))), to: to);

  DateTime _arrive(String day, int drive, {bool small = false}) {
    final habit = _habit(DateTime.parse('$day 11:00'));
    return DateTime.fromMillisecondsSinceEpoch(
      outingArrive(
        day: day,
        small: small,
        untilThere: habit.ready + habit.buffer + drive,
        nowMs: now.millisecondsSinceEpoch,
        timeZone: zone,
      ),
    );
  }

  OutingRow _row(OutingSpot spot, String day, {required int stay, required bool driveOwn, double? loopKm}) => OutingRow(
    id: newId(),
    day: day,
    spot: spot.id,
    title: spot.name,
    kind: spot.kind.name,
    country: spot.country,
    indoors: spot.indoors,
    lat: spot.lat,
    lon: spot.lon,
    size: OutingSize.big,
    stayMin: stay,
    loopKm: loopKm,
    food: OutingFood.take,
    entryCents: spot.entry == SpotEntry.free ? 0 : null,
    driveOwn: driveOwn,
    words: '',
    updatedAt: now,
  );

  DayDraft fromPick(OutingPick pick, String day) => _packed(
    _row(pick.spot, day, stay: pick.stay, driveOwn: !pick.estimated, loopKm: pick.walk?.km),
    _trip(pick.spot.name, DateTime.fromMillisecondsSinceEpoch(pick.arriveMs), pick.drive),
  );

  Future<DayDraft> fromSpot(OutingSpot spot, String day, {int? energy}) async {
    if (await pickOn(spot, day, energy: energy) case final pick?) return fromPick(pick, day);
    final known = knownDrive(spot.name);
    final drive = known ?? (place == null ? _habit(now).way : _wayTo(spot.lat, spot.lon).drive);
    return _packed(
      _row(
        spot,
        day,
        stay: outingStay(kind: spot.kind),
        driveOwn: known != null,
      ),
      _trip(spot.name, _arrive(day, drive), drive),
    );
  }

  DayDraft own(OwnGoal goal, String day) {
    final way = stand.ways.where((w) => sameWay(w.name, goal.title)).firstOrNull;
    final to = goal.place ?? (way == null ? null : wayPlace(way));
    final known = knownDrive(goal.title);
    final drive = known ?? (to == null || place == null ? _habit(now).way : _wayTo(to.lat, to.lon).drive);
    return _packed(
      OutingRow(
        id: newId(),
        day: day,
        title: goal.title.trim(),
        country: _codeOf(to),
        indoors: goal.indoors,
        lat: to?.lat,
        lon: to?.lon,
        size: OutingSize.big,
        stayMin: 90,
        food: OutingFood.take,
        driveOwn: known != null,
        words: '',
        updatedAt: now,
      ),
      _trip(goal.title.trim(), _arrive(day, drive), drive),
      to: to,
    );
  }

  // derselbe Ausflug, derselbe Weg, nur kürzer und ab jetzt gerechnet; ohne Ziel in der Nähe eine Runde ohne Weg
  Future<DayDraft> shrink(DayDraft big, OutingPick? shown, String day) async {
    final o = big.outing;
    if (shown == null) {
      return (
        outing: OutingRow(
          id: o.id,
          day: day,
          title: doorRound,
          country: 'DE',
          indoors: false,
          size: OutingSize.small,
          stayMin: 30,
          food: OutingFood.home,
          driveOwn: false,
          words: o.words,
          updatedAt: now,
        ),
        trip: null,
        to: null,
      );
    }
    final pick = await pickOn(shown.spot, day, small: true) ?? shown;
    final small = _row(
      pick.spot,
      day,
      stay: pick.stay,
      driveOwn: !pick.estimated,
    ).copyWith(id: o.id, size: OutingSize.small, food: OutingFood.home, words: o.words);
    final at = identical(pick, shown)
        ? _arrive(day, pick.drive, small: true)
        : DateTime.fromMillisecondsSinceEpoch(pick.arriveMs);
    final trip = _trip(pick.spot.name, at, pick.drive);
    return _packed(small, trip, had: packList(big.trip?.items ?? '[]'), before: packBase(o));
  }

  // eine selbst gewählte Uhrzeit zieht mit um, eine vorgeschlagene wird neu gerechnet
  Future<DayDraft> moveTo(DayDraft draft, String day) async {
    final (:outing, :trip, :to) = draft;
    final moved = outing.copyWith(day: day);
    if (trip == null) return (outing: moved, trip: null, to: to);
    final small = outing.size == OutingSize.small;
    final spot = outing.spot == null ? null : spots?.spot(id: outing.spot!);
    final plain = _arrive(day, trip.wayMin, small: small);
    Future<DateTime?> open(String on, {DateTime? from}) async {
      final pick = spot == null ? null : await pickOn(spot, on, energy: _energyFor(outing), small: small, from: from);
      return pick == null ? null : DateTime.fromMillisecondsSinceEpoch(pick.arriveMs);
    }

    final wanted = await open(day) ?? plain;
    final date = DateTime.parse(day);
    final same = DateTime(date.year, date.month, date.day, trip.at.hour, trip.at.minute);
    final usual = await open(outing.day) ?? _arrive(outing.day, trip.wayMin, small: small);
    var at = trip.at == usual || same.isBefore(wanted) && day == calendarDay(now) ? wanted : same;
    if (at != wanted) {
      // stünde man dort um die Zeit vor der Tür, gilt die nächste offene
      final later = await open(day, from: same);
      if (later != null && later.isAfter(plain) && later.difference(same).inMinutes >= 15) {
        at = later;
      } else if (!_openAt(outing, same)) {
        at = wanted;
      }
    }
    return _packed(
      moved,
      trip.copyWith(at: at, breakfastMin: _trip(trip.title, at, trip.wayMin).breakfastMin),
      to: to,
      had: packList(trip.items),
      before: packBase(outing),
    );
  }

  Future<Undo> save(DayDraft draft) =>
      db.planOuting(draft.outing.toCompanion(false), trip: draft.trip?.toCompanion(false), to: draft.to);
}

// das Land kommt aus der Ortssuche als Wort; leer heißt anderswo im Ausland
String _codeOf(Place? at) => at == null || at.country.isEmpty
    ? 'DE'
    : const [
        'DE',
        'AT',
        'BE',
        'CH',
        'CZ',
        'DK',
        'FR',
        'LU',
        'NL',
        'PL',
      ].firstWhere((code) => countryName(code: code) == at.country, orElse: () => '');
