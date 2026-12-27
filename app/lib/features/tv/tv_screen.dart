import 'dart:async';
import 'dart:io' show Directory;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show Uint8List, listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/evening.dart';
import '../../data/key.dart' show KeyUnreadable;
import '../../data/money.dart' show Undo;
import '../../src/rust/api/evening.dart';
import '../../theme.dart';
import '../../tv/jellyfin.dart';
import '../../tv/offers.dart';
import '../../tv/seerr.dart';
import '../../tv/tv_store.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart' show PickChip;
import '../today/track.dart' show TapPause;
import 'cast.dart';
import 'poster.dart';
import 'tv.dart';
import 'tv_connect_screen.dart';
import 'wish_screen.dart';

// danach hat Mika vielleicht schon etwas zu Ende gesehen
const _stale = Duration(minutes: 30);

class TvScreen extends StatefulWidget {
  const TvScreen({
    super.key,
    required this.db,
    this.dial = JellyfinClient.new,
    this.seerr = SeerrClient.new,
    this.now = DateTime.now,
    this.cache = getTemporaryDirectory,
  });

  final AppDb db;
  final TvDial dial;
  final SeerrDial seerr;
  final DateTime Function() now;
  final Future<Directory> Function() cache;

  @override
  State<TvScreen> createState() => _TvScreenState();
}

// access null heißt: nicht verbunden
typedef _Stand = ({bool on, TvAccess? access, WatchedRow? running});

class _TvScreenState extends State<TvScreen> with Casting {
  _Stand? _stand;
  var _failed = false;
  var _loads = 0;

  // null, solange die Sammlung noch nicht da ist
  List<TvOffer>? _offers;
  var _items = <String, TvItem>{};
  DateTime? _asked;
  // beim nächsten Laden auch Jellyfin fragen
  var _due = true;
  TvHitch? _hitch;
  // bricht ab, was noch bei Jellyfin unterwegs ist
  Completer<void>? _stop;

  int? _minutes = 45;
  var _mood = TvMood.any;
  var _turn = 0;
  var _shown = <TvOffer>[];
  var _further = false;
  // nur solange die Seite offen ist, null heißt: kommt noch oder gibt es nicht
  final _posters = <String, Uint8List?>{};

  // „Das läuft“ macht an derselben Stelle „In Jellyfin öffnen“ Platz, ein Doppeltipp träfe das
  @override
  final taps = TapPause(across: const Duration(milliseconds: 600));
  var _opening = false;
  late final StreamSubscription<void> _entries;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  JellyfinClient _client(TvAccess access) => widget.dial(access.base, access.deviceId);

  @override
  void initState() {
    super.initState();
    _entries = db.entries.listen((_) => _load());
    _changes = db.changes.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _back);
    _load();
  }

  @override
  void dispose() {
    _halt();
    _entries.cancel();
    _changes.cancel();
    _life.dispose();
    super.dispose();
  }

  // vielleicht ist er inzwischen im richtigen Netz
  void _back() {
    final asked = _asked;
    final away = _hitch == TvHitch.unreachable || _hitch == TvHitch.homeOnly;
    if (away || asked != null && widget.now().difference(asked) > _stale) _due = true;
    _load();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final on = (await db.prefs()).tvOn;
      final running = await db.runningOn(await db.today());
      final access = await readTvAccess();
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        if (running?.itemId != _stand?.running?.itemId) dropCast();
        _stand = (on: on, access: access, running: running);
      });
      if (!_due || !on || access == null) return;
      _due = false;
      await _ask(access);
    } catch (e) {
      logCause('Heute Abend nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _stand == null);
    }
  }

  void _halt() {
    _stop?.complete();
    _stop = null;
  }

  Future<void> _ask(TvAccess access) async {
    _halt();
    final stop = _stop = Completer<void>();
    setState(() => _hitch = null);
    final jellyfin = _client(access);
    try {
      final resume = await jellyfin.resume(access, stop: stop.future);
      if (stop.isCompleted) return;
      final nextUp = await jellyfin.nextUp(access, stop: stop.future);
      if (stop.isCompleted) return;
      final movies = <TvItem>[];
      for (int? from = 0; from != null;) {
        final page = await jellyfin.movies(access, from: from, stop: stop.future);
        if (stop.isCompleted) return;
        movies.addAll(page.movies);
        from = page.next;
      }
      final genres = await jellyfin.seriesGenres(access, {
        for (final item in [...resume, ...nextUp]) ?item.seriesId,
      }, stop: stop.future);
      if (stop.isCompleted) return;
      setState(() {
        _asked = widget.now();
        _items = {
          for (final item in [...movies, ...nextUp, ...resume]) item.id: item,
        };
        _offers = tvOffers(resume: resume, nextUp: nextUp, movies: movies, genres: genres);
        _pick();
      });
    } on TvError catch (e) {
      if (stop.isCompleted) return;
      setState(() {
        _hitch = e.hitch;
        _offers = null;
      });
    }
  }

  // in setState rufen
  void _pick({int turn = 0}) {
    final offers = _offers;
    if (offers == null) return;
    final byId = {for (final o in offers) o.id: o};
    List<String> ids(int turn) => tvTonight(
      offers: offers,
      wish: TvWish(minutes: _minutes, mood: _mood),
      turn: turn,
    );
    final now = ids(turn);
    _turn = turn;
    _shown = [for (final id in now) byId[id]!];
    _further = !listEquals(ids(turn + 1), now);
    if (_stand?.access case final access?) {
      for (final o in _shown) {
        unawaited(_fetchPoster(access, _items[o.id]!));
      }
    }
  }

  Future<void> _fetchPoster(TvAccess access, TvItem item) async {
    final poster = item.poster;
    if (poster == null || _posters.containsKey(poster.tag)) return;
    _posters[poster.tag] = null;
    try {
      final bytes = await _client(access).poster(access, poster);
      if (mounted) setState(() => _posters[poster.tag] = bytes);
    } on TvError {
      // beim nächsten Blättern noch einmal
      _posters.remove(poster.tag);
    }
  }

  void _done(String text, Undo undo) => snack(
    context,
    text,
    undo: () async {
      if (mounted) setState(dropCast);
      try {
        await undo();
      } catch (e) {
        logCause('Titel nicht zurückgenommen', e);
        if (mounted) _done(notSaved, undo);
      }
    },
  );

  Future<void> _mark(TvItem item) async {
    if (taps.blocks(item.id)) return;
    setState(dropCast);
    try {
      final undo = await db.addWatched(await db.today(), itemId: item.id, title: item.title, series: item.series);
      if (mounted) _done('Läuft: ${item.series ?? item.title}', undo);
    } catch (e) {
      logCause('Titel nicht gespeichert', e);
      taps.free(item.id);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _unmark(WatchedRow row) async {
    if (taps.blocks(row.id)) return;
    // nicht erst nach dem Neuladen, bis dahin liefe es schon
    setState(dropCast);
    try {
      final undo = await db.dropWatched(row.id);
      if (mounted) _done('Läuft doch nicht: ${row.series ?? row.title}', undo);
    } catch (e) {
      logCause('Titel nicht entfernt', e);
      taps.free(row.id);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  void castSignedOut() {
    _halt();
    _hitch = TvHitch.signedOut;
    _offers = null;
  }

  Future<void> _connect() async {
    if (_opening) return;
    _opening = true;
    final ok = await Navigator.push(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => TvConnectScreen(old: _stand?.access, dial: widget.dial),
      ),
    );
    _opening = false;
    if (ok != true || !mounted) return;
    _due = true;
    await _load();
  }

  Future<void> _leave(TvAccess access) async {
    final sure = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Von Jellyfin abmelden?'),
        content: const Text(
          'Vorschläge und Filmregal gibt es erst wieder, wenn du dich neu verbindest. Das Regal verschwindet vom '
          'Handy, in Jellyfin ändert sich nichts.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Verbunden bleiben')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Abmelden')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    _halt();
    var word = 'Abgemeldet.';
    final leaving = leaveTv(_client(access), access, base: db.dir, cache: widget.cache);
    // ohne Netz dauert das Abmelden, auf dem Handy ist der Zugang da schon weg
    setState(() {
      dropCast();
      _stand = (on: true, access: null, running: _stand?.running);
      _offers = _hitch = null;
      _shown = [];
      _posters.clear();
    });
    try {
      if (!await leaving) word = 'Abgemeldet. In Jellyfin steht das Handy noch unter den Geräten.';
    } on KeyUnreadable catch (e) {
      logCause('Zugang zu Jellyfin nicht gelöscht', e);
      word = notSaved;
      _due = true;
      await _load();
    }
    if (mounted) snack(context, word);
  }

  Future<void> _turnOn(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(tvOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: 'Heute Abend läuft',
      photo: 'abend',
      line: switch (stand) {
        null => null,
        (on: false, access: _, running: _) => 'Aus',
        (running: final running?, on: _, access: _) => running.series ?? running.title,
        (access: null, on: _, running: _) => 'Nicht verbunden',
        _ => 'Aus deiner Sammlung',
      },
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: tvHeading, off: tvOff, on: false, onChanged: _turnOn),
        if (stand != null && stand.on) ...[
          if (stand.access case final access?) ..._evening(context, access) else ..._unconnected(context),
        ],
      ],
    );
  }

  Future<void> _wishes() async {
    if (_opening) return;
    _opening = true;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => WishScreen(db: db, dial: widget.seerr),
      ),
    );
    _opening = false;
  }

  Widget get _wishButton => _left(
    OutlinedButton.icon(
      onPressed: _wishes,
      icon: Icon(Icons.add_rounded, size: iconSize(context)),
      label: const Text('Etwas wünschen'),
    ),
  );

  Widget _left(Widget button) => Align(alignment: Alignment.centerLeft, child: button);

  List<Widget> _unconnected(BuildContext context) => [
    if (_stand!.running case final running?) _runningCard(running),
    const SoftNote('Verbinde dein Jellyfin. Dann schlage ich dir abends bis zu drei Sachen daraus vor.'),
    _left(
      FilledButton.icon(
        onPressed: _connect,
        icon: Icon(Icons.link_rounded, size: iconSize(context)),
        label: const Text('Jellyfin verbinden'),
      ),
    ),
    const SizedBox(height: 8),
    _wishButton,
  ];

  List<Widget> _evening(BuildContext context, TvAccess access) {
    final running = _stand!.running;
    final hitch = _hitch;
    return [
      const Heading('Wie viel Zeit?', padding: EdgeInsets.fromLTRB(4, 4, 4, 8)),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (minutes, word) in tvTimes)
            PickChip(
              word,
              selected: minutes == _minutes,
              onSelected: (_) => setState(() {
                _minutes = minutes;
                _pick();
              }),
            ),
        ],
      ),
      const Heading('Wonach ist dir?', padding: EdgeInsets.fromLTRB(4, 16, 4, 8)),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: mood, value: word) in tvMoods.entries)
            PickChip(
              word,
              selected: mood == _mood,
              onSelected: (_) => setState(() {
                _mood = mood;
                _pick();
              }),
            ),
        ],
      ),
      const SizedBox(height: 18),
      if (running != null && (hitch != null || !_shown.any((o) => o.id == running.itemId))) _runningCard(running),
      if (hitch != null)
        ..._trouble(context, access, hitch)
      else if (_offers == null)
        Semantics(liveRegion: true, child: const SoftNote('Ich schaue nach …'))
      else
        ..._suggestions(context, running),
      const SizedBox(height: 8),
      _wishButton,
      _left(
        TextButton.icon(
          onPressed: () => _leave(access),
          icon: Icon(Icons.logout_rounded, size: iconSize(context)),
          label: const Text('Von Jellyfin abmelden'),
        ),
      ),
    ];
  }

  List<Widget> _trouble(BuildContext context, TvAccess access, TvHitch hitch) => [
    Semantics(liveRegion: true, child: SoftNote(tvFault(hitch))),
    _left(
      hitch == TvHitch.signedOut
          ? FilledButton.icon(
              onPressed: _connect,
              icon: Icon(Icons.link_rounded, size: iconSize(context)),
              label: const Text('Neu verbinden'),
            )
          : OutlinedButton.icon(
              onPressed: () => _ask(access),
              icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
              label: const Text('Noch mal versuchen'),
            ),
    ),
  ];

  List<Widget> _suggestions(BuildContext context, WatchedRow? running) {
    if (_offers!.isEmpty) return const [SoftNote('In Jellyfin ist noch nichts, was ich vorschlagen kann.')];
    if (_shown.isEmpty) {
      final time = tvTimes.indexWhere((t) => t.$1 == _minutes);
      return [
        Semantics(
          liveRegion: true,
          child: SoftNote(_minutes == null ? 'Dazu finde ich gerade nichts.' : 'Für diese Zeit passt gerade nichts.'),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (time < tvTimes.length - 1)
              OutlinedButton.icon(
                onPressed: () => setState(() {
                  _minutes = tvTimes[time + 1].$1;
                  _pick();
                }),
                icon: Icon(Icons.more_time_rounded, size: iconSize(context)),
                label: const Text('Mehr Zeit'),
              ),
            if (_mood != TvMood.any)
              OutlinedButton.icon(
                onPressed: () => setState(() {
                  _mood = TvMood.any;
                  _pick();
                }),
                icon: Icon(Icons.clear_all_rounded, size: iconSize(context)),
                label: const Text('Egal wonach'),
              ),
          ],
        ),
      ];
    }
    return [
      for (final o in _shown)
        if (_items[o.id] case final item?)
          _TvCard(
            key: ValueKey(o.id),
            title: item.series ?? item.title,
            line: offerLine(item, o),
            poster: _posters[item.poster?.tag],
            onMark: () => _mark(item),
            running: running?.itemId == o.id ? _acts(running!) : null,
          ),
      if (_further)
        _left(
          OutlinedButton.icon(
            onPressed: () => setState(() => _pick(turn: _turn + 1)),
            icon: Icon(Icons.shuffle_rounded, size: iconSize(context)),
            label: const Text('Andere'),
          ),
        ),
    ];
  }

  // was heute läuft, auch wenn es nicht mehr unter den Vorschlägen steht
  Widget _runningCard(WatchedRow row) => _TvCard(
    key: ValueKey(row.itemId),
    title: row.series ?? row.title,
    line: row.series == null ? null : row.title,
    poster: _posters[_items[row.itemId]?.poster?.tag],
    running: _acts(row),
  );

  _Acts _acts(WatchedRow row) {
    final access = _stand?.access;
    return (
      open: openOnPhone,
      drop: () => _unmark(row),
      // abgemeldet hilft nur „Neu verbinden“
      cast: access == null || _hitch == TvHitch.signedOut
          ? null
          : (start: casting ? null : () => cast(_client(access), access, row.itemId), note: castNote),
    );
  }
}

typedef _Acts = ({VoidCallback open, VoidCallback drop, ({VoidCallback? start, String? note})? cast});

class _TvCard extends StatelessWidget {
  const _TvCard({super.key, required this.title, this.line, this.poster, this.onMark, this.running});

  final String title;
  final String? line;
  final Uint8List? poster;
  final VoidCallback? onMark;
  // gesetzt, wenn genau das heute läuft
  final _Acts? running;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final size = iconSize(context);
    final cast = running?.cast;
    // neben dem Bild bräche „Auf dem Fernseher starten“ um, mit großer Schrift auch „In Jellyfin öffnen“
    final beside = cast == null && roomForSymbol(context);
    final buttons = switch (running) {
      null => OutlinedButton.icon(
        onPressed: onMark,
        icon: Icon(Icons.play_arrow_rounded, size: size),
        label: Text('Das läuft', semanticsLabel: 'Das läuft: $title'),
      ),
      (:final open, :final drop, cast: _) => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: open,
            icon: Icon(Icons.open_in_new_rounded, size: size),
            label: const Text('In Jellyfin öffnen'),
          ),
          if (cast != null)
            OutlinedButton.icon(
              onPressed: cast.start,
              icon: Icon(Icons.tv_rounded, size: size),
              label: Text('Auf dem Fernseher starten', semanticsLabel: 'Auf dem Fernseher starten: $title'),
            ),
          TextButton.icon(
            onPressed: drop,
            icon: Icon(Icons.close_rounded, size: size),
            label: Text('Doch nicht', semanticsLabel: 'Doch nicht: $title'),
          ),
        ],
      ),
    };
    return Panel(
      due: running != null,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: coverRadius,
                child: Poster(poster == null ? null : MemoryImage(poster!), width: 72, ground: p.ground),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: cardTitle(context)),
                    if (line case final line?) ...[
                      const SizedBox(height: 2),
                      Text(line, style: type.bodyMedium!.copyWith(color: running == null ? p.inkSoft : p.playerSoft)),
                    ],
                    if (beside) ...[const SizedBox(height: 10), buttons],
                  ],
                ),
              ),
            ],
          ),
          if (!beside) buttons,
          if (cast?.note case final note?)
            Semantics(
              // sonst läse TalkBack den Titel jedes Mal mit
              container: true,
              liveRegion: true,
              child: Text(note, style: type.bodyMedium!.copyWith(color: p.playerSoft)),
            ),
        ],
      ),
    );
  }
}
