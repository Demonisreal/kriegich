import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/walks.dart';
import '../../theme.dart';
import '../../walk/walk.dart';
import '../settings/area_row.dart';
import '../settings/weather_settings.dart' show SourceLink;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../tasks/labels.dart';
import '../today/track.dart' show TapPause;
import 'map_painter.dart';
import 'ways.dart';

const _mapRoute = 'wege';

Future<void> openMap(BuildContext context, Ways ways) async {
  final nav = Navigator.of(context);
  var there = false;
  nav.popUntil((top) {
    there = top.settings.name == _mapRoute;
    return true;
  });
  // ein Tipp auf die Meldung, und die Seite liegt schon oben
  if (there) return;
  await nav.push(
    MaterialPageRoute<void>(
      settings: const RouteSettings(name: _mapRoute),
      builder: (_) => MapScreen(ways: ways),
    ),
  );
}

const wipeAsk =
    'Das lässt sich nicht zurückholen. In älteren Sicherungen und in den Kopien '
    'von vor einem Update oder Einspielen stehen sie noch.';

const goneText = 'Weg gelöscht. In älteren Sicherungen steht er noch.';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key, required this.ways});

  final Ways ways;

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  // gelöscht rückt die nächste Zeile nach
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  var _busy = false;
  var _justLoaded = false;
  static const _atOnce = 10;
  var _all = false;
  late final AppLifecycleListener _life;

  Ways get ways => widget.ways;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: ways.refresh);
    ways.refresh();
  }

  @override
  void dispose() {
    _life.dispose();
    ways.forget();
    super.dispose();
  }

  // solange etwas läuft, gilt kein zweiter Tipp
  Future<void> _try(String what, Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } on BadStreets {
      if (mounted) snack(context, 'Mit dieser Datei kann ich nichts anfangen.');
    } catch (e) {
      logCause(what, e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _offerUndo(String text, Future<void> Function() back) {
    // die Snackbar steht noch da, wenn diese Seite schon zu ist
    final below = Navigator.of(context).context;
    snack(
      context,
      text,
      undo: () async {
        try {
          await back();
        } catch (e) {
          logCause('Wege nicht zurückgenommen', e);
          if (below.mounted) snack(below, notSaved);
        }
      },
    );
  }

  Future<void> _delete(Walk walk) async {
    if (_taps.blocks(walk.id)) return;
    try {
      await ways.db.deleteWalk(walk.id);
      if (mounted) _offerUndo(goneText, () => ways.db.deleteWalk(walk.id, deleted: false));
    } catch (e) {
      _taps.free(walk.id);
      logCause('Weg nicht gelöscht', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _loadStreets() => _try('Straßen nicht geladen', () async {
    final back = await ways.loadStreets();
    if (back == null || !mounted) return;
    setState(() => _justLoaded = true);
    _offerUndo('Die Straßen sind da.', back);
  });

  Future<void> _dropStreets() => _try('Straßen nicht entfernt', () async {
    final back = await ways.dropStreets();
    _justLoaded = false;
    if (mounted) _offerUndo('Die Straßen sind weg.', back);
  });

  Future<void> _wipe() async {
    final sure = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('Alle gemerkten Wege löschen?'),
        content: Text(ways.streets == null ? wipeAsk : '$wipeAsk Die Straßendatei bleibt.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Abbrechen')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Alle löschen')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await _try('Wege nicht gelöscht', () async {
      await ways.wipe();
      if (mounted) snack(context, 'Alle Wege sind gelöscht.');
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: ways,
    builder: (context, _) => SectionPage(
      title: mapHeading,
      photo: 'wege',
      line: !ways.loaded
          ? null
          : !ways.on
          ? 'Aus'
          : ways.running != null
          ? (_stuck ? 'Gerade nicht gemerkt' : 'Dein Weg wird gemerkt')
          : ways.walks.isEmpty
          ? 'Noch kein Weg'
          : 'Hier warst du schon',
      children: [
        if (ways.failed && !ways.reading) LoadFailed(onRetry: ways.refresh),
        if (ways.reading) const SoftNote('Einen Moment, dein Weg kommt gleich dazu.'),
        if (ways.loaded)
          if (ways.on)
            ..._map(context)
          else ...[
            AreaRow(name: mapHeading, off: mapOff, on: false, onChanged: ways.setOn),
            const SizedBox(height: 16),
            _settings(context),
          ],
      ],
    ),
  );

  bool get _stuck => ways.hitch != null || ways.failing;

  List<Widget> _map(BuildContext context) {
    final sketch = ways.sketch;
    final home = ways.home;
    final earlier = [
      for (final w in ways.walks.reversed)
        if (w.id != home?.walk.id) w,
    ];
    return [
      if (sketch != null) WaysBoard(key: const ValueKey('karte'), sketch: sketch, streets: ways.streets),
      if (ways.streets != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SourceLink('Straßen: © OpenStreetMap-Mitwirkende', Uri.https('www.openstreetmap.org', '/copyright')),
          ),
        ),
      if (ways.walks.isEmpty && ways.running == null && ways.lineless.isEmpty && !ways.reading)
        const SoftNote('Hier erscheinen deine Wege. Der erste darf ganz kurz sein.'),
      if (ways.walks.isNotEmpty && ways.streets != null && sketch?.onStreets == false)
        const SoftNote('Hier habe ich keine Straßen. Deine Linie merke ich mir trotzdem.'),
      if (home != null) _homeCard(context, home),
      if (ways.lineless.isNotEmpty) _linelessCard(context, other: home != null),
      if (ways.unread.isNotEmpty) _unreadCard(context),
      ways.running == null ? _start(context) : _going(context),
      if (earlier.isNotEmpty) ...[const Heading('Frühere Wege', padding: _group), _earlier(context, earlier)],
      const Heading('Einstellen', padding: _group),
      if (ways.streets == null) const SoftNote('Ohne Straßendaten siehst du nur deine eigenen Linien.'),
      _settings(context),
      if (_justLoaded && ways.streets != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Semantics(
            liveRegion: true,
            child: const SoftNote('Lösch die Datei jetzt aus den Downloads und am PC, sie zeigt deine Gegend.'),
          ),
        ),
    ];
  }

  static const _group = EdgeInsets.fromLTRB(4, 24, 4, 8);

  Widget _homeCard(BuildContext context, Home home) => Panel(
    key: const ValueKey('danach'),
    padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(liveRegion: true, child: Text(homeText(home.fresh), style: cardTitle(context))),
        if (homeMore(home.ending) case final more?) ...[const SizedBox(height: 4), Text(more, style: _body(context))],
        TextButton.icon(
          onPressed: () => _delete(home.walk),
          style: _flush,
          icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
          label: const Text('Diesen Weg löschen'),
        ),
      ],
    ),
  );

  Widget _linelessCard(BuildContext context, {required bool other}) {
    WidgetsBinding.instance.addPostFrameCallback((_) => ways.seen());
    return Panel(
      key: const ValueKey('ohne linie'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          if (!other) Semantics(liveRegion: true, child: Text(homeText(null), style: cardTitle(context))),
          for (final ending in ways.lineless) Text(linelessText(ending, other: other), style: _body(context)),
        ],
      ),
    );
  }

  Widget _unreadCard(BuildContext context) => Panel(
    key: const ValueKey('unlesbar'),
    padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Eine Aufnahme kann ich nicht mehr lesen.', style: _body(context)),
        TextButton.icon(
          onPressed: _busy ? null : () => _try('Aufnahme nicht gelöscht', ways.dropUnread),
          style: _flush,
          icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
          label: const Text('Aufnahme löschen'),
        ),
      ],
    ),
  );

  Widget _start(BuildContext context) => Column(
    key: const ValueKey('losgehen'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      FilledButton.icon(
        onPressed: _busy ? null : () => _try('Weg nicht begonnen', ways.begin),
        icon: Icon(Icons.directions_walk_rounded, size: iconSize(context)),
        label: const Text('Weg merken'),
      ),
      const Padding(
        padding: EdgeInsets.only(top: 8),
        child: SoftNote('Es beginnt sofort und läuft, bis du „Fertig“ tippst.'),
      ),
      if (ways.hitch case final hitch?)
        Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 0), child: _inTheWay(context, hitch)),
    ],
  );

  Widget _going(BuildContext context) => Panel(
    key: const ValueKey('unterwegs'),
    due: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            _stuck ? 'Dein Weg wird gerade nicht gemerkt.' : 'Kriegich merkt sich deinen Weg.',
            style: cardTitle(context),
          ),
        ),
        const SizedBox(height: 10),
        if (ways.hitch case final hitch?) ...[
          _inTheWay(context, hitch),
          const SizedBox(height: 10),
        ] else if (ways.failing) ...[
          Text('Das Speichern klappt gerade nicht. Vielleicht ist der Speicher voll.', style: _body(context)),
          const SizedBox(height: 10),
        ] else if (ways.lost) ...[
          Text('Ich finde dich gerade nicht. Draußen klappt es meist nach einer Minute.', style: _body(context)),
          const SizedBox(height: 10),
        ],
        FilledButton.icon(
          onPressed: _busy ? null : () => _try('Weg nicht beendet', ways.finish),
          icon: Icon(Icons.check_rounded, size: iconSize(context)),
          label: const Text('Fertig'),
        ),
      ],
    ),
  );

  TextStyle _body(BuildContext context) => Theme.of(context).textTheme.bodyLarge!;

  Widget _inTheWay(BuildContext context, WalkRight hitch) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        liveRegion: true,
        child: Text(switch (hitch) {
          WalkRight.off => 'Der Standort ist am Handy aus.',
          WalkRight.coarse => 'Mit dem ungefähren Standort treffe ich die Straßen nicht. Erlaube den genauen.',
          _ => 'Ohne Standort kann ich keinen Weg merken.',
        }, style: _body(context)),
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: hitch == WalkRight.off ? ways.walker.openLocation : ways.walker.openAppSettings,
        icon: Icon(
          hitch == WalkRight.off ? Icons.location_on_outlined : Icons.open_in_new_rounded,
          size: iconSize(context),
        ),
        label: Text(hitch == WalkRight.off ? 'Einschalten' : 'In Android öffnen'),
      ),
    ],
  );

  Widget _earlier(BuildContext context, List<Walk> earlier) {
    final days = <String, int>{};
    for (final w in ways.walks) {
      days.update(w.day, (n) => n + 1, ifAbsent: () => 1);
    }
    return Panel(
      key: const ValueKey('früher'),
      padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final w in _all ? earlier : earlier.take(_atOnce)) _row(context, w, clocked: days[w.day]! > 1),
          if (earlier.length > _atOnce)
            TextButton.icon(
              onPressed: () => setState(() => _all = !_all),
              style: _flush,
              icon: Icon(_all ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: iconSize(context)),
              label: Text(_all ? 'Weniger zeigen' : 'Alle ${earlier.length} zeigen'),
            ),
        ],
      ),
    );
  }

  // die Uhrzeit nur, wenn der Tag zweimal dasteht
  Widget _row(BuildContext context, Walk walk, {required bool clocked}) {
    final at = walk.startedAt.toLocal();
    final when = '${walkDay(walk.day, DateTime.now().year)}${clocked ? ', ${clock(at.hour * 60 + at.minute)}' : ''}';
    // bei großer Schrift rutscht „Löschen“ unter das Datum
    return SizedBox(
      key: ValueKey(walk.id),
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(when, style: _body(context)),
                if (walk.partial)
                  Text(
                    'Unvollständig',
                    style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                  ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: () => _delete(walk),
            icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
            label: Text('Löschen', semanticsLabel: 'Weg vom $when löschen'),
          ),
        ],
      ),
    );
  }

  Widget _settings(BuildContext context) => Wrap(
    key: const ValueKey('einstellen'),
    spacing: 8,
    runSpacing: 8,
    children: [
      if (ways.on)
        OutlinedButton.icon(
          onPressed: _busy ? null : _loadStreets,
          icon: Icon(Icons.file_open_outlined, size: iconSize(context)),
          label: const Text('Straßen laden'),
        ),
      if (ways.streets != null)
        OutlinedButton.icon(
          onPressed: _busy ? null : _dropStreets,
          icon: Icon(Icons.close_rounded, size: iconSize(context)),
          label: const Text('Straßen entfernen'),
        ),
      // was nicht eingelesen ist, liegt trotzdem auf dem Handy
      if (ways.stored || ways.unread.isNotEmpty || ways.failed)
        OutlinedButton.icon(
          onPressed: _busy ? null : _wipe,
          icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
          label: const Text('Alle Wege löschen'),
        ),
    ],
  );
}

final _flush = TextButton.styleFrom(padding: const EdgeInsets.only(right: 12));

// ein anderes Jahr steht dabei, sonst sähe der letzte Winter wie dieser aus
String walkDay(String day, int year) =>
    day.startsWith('$year') ? shortDay(day) : '${shortDay(day)}${day.substring(0, 4)}';
