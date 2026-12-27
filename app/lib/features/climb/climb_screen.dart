import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/climb.dart';
import '../../data/db.dart';
import '../../data/zone.dart';
import '../../src/rust/api/climb.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../../watch/daily.dart';
import '../map/map_screen.dart' show openMap;
import '../map/ways.dart' show Ways, mapHeading;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show dayAndMonth, monthNames;
import '../today/track.dart' show TapPause;
import 'climb.dart';
import 'height_bar.dart';
import 'origins_screen.dart';
import 'peak_relief.dart';
import 'peak_view.dart';
import 'peaks_screen.dart';
import 'steps_notice.dart';

class ClimbScreen extends StatefulWidget {
  const ClimbScreen({
    super.key,
    required this.db,
    this.ways,
    this.daily,
    this.now = DateTime.now,
    this.mountains = loadMountains,
    this.relief = loadRelief,
  });

  final AppDb db;
  final Ways? ways;
  // null: es zählen nur gemerkte Wege
  final Daily? daily;
  final DateTime Function() now;
  final Future<List<Mountain>> Function() mountains;
  final Future<PeakRelief?> Function(Mountain) relief;

  @override
  State<ClimbScreen> createState() => _ClimbScreenState();
}

class _ClimbScreenState extends State<ClimbScreen> {
  static const _steps = {DailyKind.steps};

  ClimbStand? _stand;
  // null: für diesen Berg steht die Höhenleiste da
  PeakRelief? _relief;
  String? _reliefOf;
  var _failed = false;
  var _mapOn = false;
  // seit dem Öffnen erreicht, bis ein anderer Berg dran ist
  Stage? _arrived;
  var _loading = false;
  var _again = false;
  // Uhr und Handy nur beim Öffnen und Zurückkommen fragen, nicht nach jeder Änderung
  var _stepsDue = true;
  var _reading = false;
  // die Sperre kam dazwischen, nach dem Entsperren meldet sich Daily
  var _missed = false;
  final _taps = TapPause();
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.climbChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _loadSteps);
    widget.daily?.addListener(_heard);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    widget.daily?.removeListener(_heard);
    super.dispose();
  }

  void _loadSteps() {
    _stepsDue = true;
    _load();
  }

  // takeSteps meldet sich auch selbst, darum neu lesen nur, wenn es ausfiel
  void _heard() {
    if (_missed && !widget.daily!.held) return _loadSteps();
    setState(() {});
  }

  // eins nach dem anderen, sonst ginge zwischen zwei Läufen eine erreichte Etappe verloren
  Future<void> _load() async {
    _again = true;
    if (_loading) return;
    _loading = true;
    while (_again && mounted) {
      _again = false;
      try {
        await _count();
        _failed = false;
      } catch (e) {
        logCause('Bergtour nicht geladen', e);
        _failed = true;
      }
      _reading = false;
      if (mounted) setState(() {});
    }
    _loading = false;
  }

  Future<void> _count() async {
    if (_stepsDue) await refreshZone(db);
    final mountains = await widget.mountains();
    final before = await loadClimb(db, mountains, widget.now());
    final first = before.on ? await db.climbStart(before.day) : null;
    if (first == null) return _show(before);
    await db.countWalks(firstPick: first, today: before.day);
    final daily = widget.daily;
    _reading = _stepsDue && daily != null && !daily.held;
    await _show(await loadClimb(db, mountains, widget.now()), since: before);
    if (!_stepsDue || daily == null || !mounted) return;
    _stepsDue = _missed = false;
    final took = await daily.takeSteps(firstPick: first, save: db.saveClimbDays);
    _missed = !took && !daily.failed(_steps);
    await _show(await loadClimb(db, mountains, widget.now()), since: before);
  }

  Future<void> _show(ClimbStand stand, {ClimbStand? since}) async {
    final mapOn = (await db.prefs()).mapOn;
    // vor dem Berg geladen, sonst spränge die Karte von der Leiste zum Bild
    if (stand.mountain case final m? when stand.on && m.id != _reliefOf) {
      _relief = await widget.relief(m);
      _reliefOf = m.id;
    }
    if (!mounted) return;
    final now = stand.climb.now;
    final was = since?.climb.now;
    setState(() {
      if (_stand?.climb.now?.peak != now?.peak) _arrived = null;
      if ((stand.mountain, now, was) case (final m?, final now?, final was?) when now.peak == was.peak) {
        _arrived = stageBetween(m, was.height, now.height) ?? _arrived;
      }
      _stand = stand;
      _mapOn = mapOn;
    });
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(climbOn: Value(on)));
    } catch (e) {
      logCause('Bergtour nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _mapSwitch() async {
    if (_taps.blocks('wege')) return;
    try {
      await (widget.ways?.setOn(true) ?? db.savePrefs(const SettingsCompanion(mapOn: Value(true))));
    } catch (e) {
      logCause('Wege nicht eingeschaltet', e);
      _taps.free('wege');
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _choose(ClimbStand stand, Mountain to) async {
    if (_taps.blocks(to.id)) return;
    final from = stand.mountain;
    if (from != null && !stand.climb.now!.top && !await _sure(from, to)) return _taps.free(to.id);
    try {
      _stepsDue = true;
      // draußen gewesen, während die Liste offen war: das gehört noch zum Berg davor
      if (await db.climbStart(stand.day) case final first?) {
        await db.countWalks(firstPick: first, today: stand.day);
      }
      await db.choosePeak([for (final m in stand.mountains) m.peak], to.id, today: stand.day);
    } catch (e) {
      logCause('Berg nicht gewählt', e);
      _taps.free(to.id);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<bool> _sure(Mountain from, Mountain to) async =>
      mounted &&
      (await showDialog<bool>(
            context: context,
            animationStyle: modalMotion(context),
            builder: (dialog) => AlertDialog(
              scrollable: true,
              title: Text('${to.to} wechseln?'),
              content: const Text('Deine Höhe hier bleibt. Du kannst jederzeit zurück.'),
              actions: [
                TextButton.icon(
                  onPressed: () => Navigator.pop(dialog, false),
                  icon: Icon(Icons.close_rounded, size: iconSize(dialog)),
                  label: const Text('Hier bleiben'),
                ),
                TextButton.icon(
                  onPressed: () => Navigator.pop(dialog, true),
                  icon: Icon(Icons.arrow_forward_rounded, size: iconSize(dialog)),
                  label: Text(to.to),
                ),
              ],
            ),
          ) ??
          false);

  Future<void> _all(ClimbStand stand) async {
    if (_taps.blocks('alle')) return;
    final to = await Navigator.push(context, MaterialPageRoute<Mountain>(builder: (_) => PeaksScreen(stand: stand)));
    _taps.free('alle');
    if (to != null && mounted) await _choose(_stand!, to);
  }

  Future<void> _origins(ClimbStand stand) async {
    if (_taps.blocks('herkunft')) return;
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => OriginsScreen(mountains: stand.mountains)));
    _taps.free('herkunft');
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: climbHeading,
      photo: 'bergtour',
      line: switch (stand) {
        null => null,
        ClimbStand(on: false) => 'Aus',
        ClimbStand(mountain: null) => noPeakYet,
        ClimbStand(mountain: final m?) => '${m.name}, ${metersOf(stand.climb.now!.height)}',
      },
      children: [
        if (_failed) LoadFailed(onRetry: _loadSteps),
        if (stand != null)
          if (!stand.on)
            AreaRow(name: climbHeading, off: climbOff, on: false, onChanged: _switch)
          else ...[
            if (stand.mountain case final m?) ..._climbing(stand, m) else _start(stand),
            if (stand.climb.summits.isNotEmpty) _summits(stand),
            _below(stand),
          ],
      ],
    );
  }

  TextStyle get _body => Theme.of(context).textTheme.bodyLarge!;

  Widget _start(ClimbStand stand) => Panel(
    padding: const EdgeInsets.only(top: 14, bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Semantics(container: true, header: true, child: Text(whichPeak, style: cardTitle(context))),
        ),
        for (final id in firstPeaks)
          if (stand.of(id) case final m? when stand.open(m))
            PeakRow(key: ValueKey(m.id), mountain: m, stand: stand, onTap: () => _choose(stand, m)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Wrap(
            children: [
              TextButton.icon(
                onPressed: () => _all(stand),
                icon: Icon(Icons.format_list_bulleted_rounded, size: iconSize(context)),
                label: const Text('Alle Berge'),
              ),
              TextButton.icon(
                onPressed: () => _choose(stand, anyOf(stand.allOpen())),
                icon: Icon(Icons.shuffle_rounded, size: iconSize(context)),
                label: const Text('Such du aus'),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  List<Widget> _climbing(ClimbStand stand, Mountain m) {
    final now = stand.climb.now!;
    final arrived = now.top ? m.stages.last : _arrived;
    final photos = wayPhotos(m, now.height);
    final fresh = arrived == null ? null : photos.where((w) => w.height == arrived.height).firstOrNull;
    final next = nextStage(m, now.height);
    return [
      SectionCard(
        key: const ValueKey('berg'),
        heading: m.name,
        children: [
          if (_relief case final relief?) Text(relief.way, style: _body.copyWith(color: Palette.of(context).inkSoft)),
          if (fresh != null) _WayShot(fresh),
          Semantics(
            liveRegion: true,
            child: Text(
              now.top
                  ? 'Du stehst ${m.on}. ${metersOf(m.top)}.'
                  : arrived == null
                  ? 'Du bist auf ${metersOf(now.height)}.'
                  : arrived.height == now.height
                  ? 'Du bist ${arrived.at}. ${metersOf(now.height)}.'
                  : '${arrived.name} erreicht. Du bist auf ${metersOf(now.height)}.',
              style: _body,
            ),
          ),
          if (next != null)
            Text(
              'Als Nächstes: ${next == m.stages.last ? 'der ' : ''}${next.name} auf ${metersOf(next.height)}.',
              style: _body,
            ),
          if (now.waits) Text('Du bist schon weitergelaufen. Das zählt am nächsten Berg.', style: _body),
          Padding(
            // am Gipfel ändern sich die Zeilen darüber und darunter, der Punkt soll trotzdem hinaufgehen
            key: ValueKey(m.id),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: switch (_relief) {
              final relief? => PeakView(mountain: m, relief: relief, height: now.height),
              null => HeightBar(mountain: m, height: now.height),
            },
          ),
          if (now.top)
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: () => _all(stand),
                icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
                label: const Text('Nächsten Berg aussuchen'),
              ),
            ),
        ],
      ),
      _today(stand, now),
      if (widget.daily case final daily?) StepsNotice(daily, key: const ValueKey('schritte'), onRead: _loadSteps),
      if (photos.any((w) => w != fresh))
        SectionCard(
          key: const ValueKey('fotos'),
          heading: 'Fotos vom Weg',
          children: [
            for (final w in photos)
              if (w != fresh) _WayShot(w),
          ],
        ),
    ];
  }

  // ob die Schritte erlaubt sind; null, solange Health Connect noch nicht geantwortet hat
  bool? get _hears => switch (widget.daily) {
    final daily? when daily.phone != null => daily.allows(DailyKind.steps),
    _ => null,
  };

  Widget _today(ClimbStand stand, ClimbNow now) {
    final since = stand.book.picks.first.on_;
    final year = since.substring(0, 4);
    final soft = _body.copyWith(color: Palette.of(context).inkSoft);
    return Panel(
      key: const ValueKey('heute'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(
            stand.todayM > 0
                ? 'Heute etwa ${stand.todayM} Höhenmeter.'
                : _reading && _hears != false
                ? 'Schritte werden gelesen.'
                : 'Heute ist Hüttentag. Du bleibst auf ${metersOf(now.height)}.',
            style: _body,
          ),
          Text(
            'Gezählt wird ab dem Tag deiner ersten Wahl, dem ${dayAndMonth(since)}${stand.day.startsWith(year) ? '' : ' $year'}.',
            style: soft,
          ),
          if (widget.daily == null || _hears == false)
            if (!_mapOn) ...[
              Text('Es zählen gemerkte Wege. „$mapHeading“ ist gerade aus.', style: soft),
              OutlinedButton.icon(onPressed: _mapSwitch, icon: _way, label: const Text('$mapHeading einschalten')),
            ] else if (widget.daily == null) ...[
              Text('Es zählen die Wege, die du mit „Weg merken“ aufnimmst.', style: soft),
              if (widget.ways case final ways?)
                OutlinedButton.icon(
                  onPressed: () => openMap(context, ways),
                  icon: _way,
                  label: const Text('Zu deinen Wegen'),
                ),
            ],
        ],
      ),
    );
  }

  Widget get _way {
    final ink = Palette.of(context).ink;
    return Symbol(Sym.way, size: iconSize(context), ink: ink, spark: ink);
  }

  Widget _summits(ClimbStand stand) => SectionCard(
    key: const ValueKey('gipfel'),
    heading: 'Oben gewesen',
    children: [
      for (final s in stand.climb.summits.reversed)
        if (stand.of(s.goal) case final m?)
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${m.name}, ${metersOf(m.top)}', style: Theme.of(context).textTheme.titleMedium),
                Text(
                  '${monthNames[int.parse(s.on_.substring(5, 7)) - 1]} ${s.on_.substring(0, 4)}',
                  style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                ),
              ],
            ),
          ),
    ],
  );

  Widget _below(ClimbStand stand) => Wrap(
    key: const ValueKey('unten'),
    children: [
      if (stand.mountain != null && !stand.climb.now!.top)
        TextButton.icon(
          onPressed: () => _all(stand),
          icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
          label: const Text('Anderer Berg'),
        ),
      TextButton.icon(
        onPressed: () => _origins(stand),
        icon: Icon(Icons.info_outline_rounded, size: iconSize(context)),
        label: Text(originsHeading(stand.mountains)),
      ),
    ],
  );
}

class _WayShot extends StatelessWidget {
  const _WayShot(this.shot);

  final WayPhoto shot;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final (:where, :height, :photo) = shot;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: cardRadius,
          child: AspectRatio(
            aspectRatio: 4 / 3,
            child: Image.asset('assets/peaks/${photo.file}', fit: BoxFit.cover, semanticLabel: 'Foto: ${photo.title}'),
          ),
        ),
        const SizedBox(height: 8),
        Text('$where, ${metersOf(height)}', style: type.titleMedium),
        Text(
          'Foto: ${photo.author}, ${photo.license.replaceAll(' ', '\u00a0')}, zugeschnitten',
          style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
        ),
      ],
    );
  }
}
