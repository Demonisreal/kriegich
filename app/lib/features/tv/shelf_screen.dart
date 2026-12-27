import 'dart:async';
import 'dart:io' show Directory;

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/shelf.dart';
import '../../theme.dart';
import '../../tv/jellyfin.dart';
import '../../tv/poster_store.dart';
import '../../tv/seerr.dart';
import '../../tv/shelf.dart';
import '../../tv/shelf_store.dart';
import '../../tv/tv_store.dart';
import '../../tv/tv_title.dart';
import '../account/link_labels.dart' show moment;
import '../food/kcal.dart' show thousands;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart' show PickChip, SilentHint;
import 'shelf_filter_sheet.dart';
import 'shelf_tile.dart';
import 'suggest_screen.dart';
import 'title_screen.dart';
import 'tv.dart';
import 'tv_connect_screen.dart';
import 'wish_screen.dart';

const _stale = Duration(minutes: 30);
const _looking = 'Ich schaue, was alles da ist …';

const _stands = {
  ShelfStand.all: 'Alles',
  ShelfStand.unseen: 'Noch nicht gesehen',
  ShelfStand.started: 'Angefangen',
  ShelfStand.seen: 'Gesehen',
  ShelfStand.fresh: 'Neu da',
};

class ShelfScreen extends StatefulWidget {
  const ShelfScreen({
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
  State<ShelfScreen> createState() => _ShelfScreenState();
}

// alles, was an einem Zugang hängt
class _Line {
  _Line(this.access, this.jellyfin, Future<Directory> Function() cache) {
    jellyfin.keepLine();
    posters = PosterStore(cache, (poster, stop) => jellyfin.poster(access, poster, stop: stop));
  }

  final TvAccess access;
  final JellyfinClient jellyfin;
  late final PosterStore posters;

  void close() {
    posters.close();
    jellyfin.hangUp();
  }
}

class _ShelfScreenState extends State<ShelfScreen> {
  // access null heißt: nicht verbunden
  ({bool on, TvAccess? access, String today})? _stand;
  var _failed = false;
  var _loads = 0;

  _Line? _line;
  // null, solange noch nie alles geladen wurde
  TvShelf? _kept;
  TvHitch? _hitch;
  // gesetzt, solange Jellyfin gefragt wird
  Completer<void>? _stop;
  // zählt mit, damit fehlende Plakate nach einem Fehler noch einmal versucht werden
  var _round = 0;

  FilmShelf? _shelf;
  var _byId = <String, TvTitle>{};
  var _genres = <String>[];
  var _found = <TvTitle>[];
  // so viele Serien fehlen nur, weil ihre Länge nicht bekannt ist
  var _unmeasured = 0;
  final _words = TextEditingController();
  var _filter = ShelfFilter();

  var _opening = false;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  late final _store = switch (db.dir) {
    null => null,
    final dir => ShelfStore(dir, widget.cache),
  };

  @override
  void initState() {
    super.initState();
    _changes = db.changes.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _back);
    _load();
  }

  @override
  void dispose() {
    _halt();
    _line?.close();
    _shelf?.dispose();
    _changes.cancel();
    _life.dispose();
    _words.dispose();
    super.dispose();
  }

  Future<void> _back() async {
    await _load();
    // was schon lädt, läuft weiter
    if (mounted && _stop == null) await _ask();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final on = (await db.prefs()).tvOn;
      final today = await db.today();
      final access = await readTvAccess();
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _stand = (on: on, access: access, today: today);
        if (_shelf != null) _find();
      });
      if (on && access != null && _line?.access.token != access.token) await _open(access);
    } catch (e) {
      logCause('Filmregal nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _stand == null);
    }
  }

  Future<void> _open(TvAccess access) async {
    _halt();
    _line?.close();
    final line = _line = _Line(access, widget.dial(access.base, access.deviceId), widget.cache);
    final kept = await _store?.read(access, widget.now());
    if (!mounted || line != _line) return;
    setState(() {
      _hitch = null;
      // was der alte Zugang nicht mehr holen konnte
      _round++;
      _kept = kept;
      _fill(kept?.titles ?? const []);
    });
    unawaited(line.posters.sweep(widget.now()));
    await _ask();
  }

  void _halt() {
    _stop?.complete();
    _stop = null;
  }

  // ganz höchstens einmal am Tag, dazwischen nur, was sich geändert haben kann
  Future<void> _ask({bool whole = false}) async {
    final line = _line;
    if (line == null) return;
    final now = widget.now();
    final kept = _kept;
    final all = whole || kept == null || !DateUtils.isSameDay(kept.whole, now);
    if (!all && _hitch == null && now.difference(kept.asked) < _stale) return;
    _halt();
    final stop = _stop = Completer<void>();
    setState(() => _hitch = null);
    final TvShelf? fresh;
    try {
      fresh = all
          ? await loadShelf(
              line.jellyfin,
              line.access,
              now: now,
              stop: stop,
              first: kept != null
                  ? null
                  : (titles) {
                      line.posters.offline = false;
                      setState(() => _fill(titles));
                    },
            )
          : await freshenShelf(line.jellyfin, line.access, kept, now: now, stop: stop);
    } on TvError catch (e) {
      if (stop.isCompleted) return;
      setState(() {
        _stop = null;
        _hitch = e.hitch;
        line.posters.offline = true;
        // ein halbes Regal sähe aus wie das ganze
        if (kept == null) _fill(const []);
      });
      return;
    }
    if (fresh == null) return;
    setState(() {
      _stop = null;
      _kept = fresh;
      if (line.posters.offline) _round++;
      line.posters.offline = false;
      _fill(fresh!.titles);
    });
    await _store?.write(fresh);
  }

  // in setState rufen
  void _fill(List<TvTitle> titles) {
    _shelf?.dispose();
    final shelf = _shelf = FilmShelf(titles: [for (final title in titles) title.facts]);
    _byId = {for (final title in titles) title.id: title};
    _genres = shelf.genres();
    _find();
  }

  // in setState rufen
  void _find() {
    List<TvTitle> matching({bool anyLength = false}) => [
      for (final id in _shelf!.ids(
        ask: _filter.ask(_words.text, anyLength: anyLength),
        today: _stand!.today,
      ))
        _byId[id]!,
    ];
    _found = matching();
    _unmeasured = _filter.maxMinutes == null
        ? 0
        : matching(anyLength: true).where((title) => title.facts.series && title.facts.minutes == null).length;
  }

  void _clear() => setState(() {
    _filter = ShelfFilter();
    _find();
  });

  Future<T?> _push<T>(Widget page) async {
    if (_opening) return null;
    _opening = true;
    // sonst ginge beim Zurückkommen die Tastatur wieder auf
    FocusScope.of(context).unfocus();
    final answer = await Navigator.push(context, MaterialPageRoute<T>(builder: (_) => page));
    _opening = false;
    return answer;
  }

  Future<void> _show(TvTitle title) async {
    final line = _line!;
    final left = await _push<TitleLeft>(
      TitleScreen(
        db: db,
        title: title,
        access: line.access,
        jellyfin: line.jellyfin,
        poster: posterOf(line.posters, title),
      ),
    );
    if (!mounted) return;
    switch (left) {
      case TitleLeft.signedOut:
        await _connect();
      case TitleLeft.gone when _kept != null:
        final kept = _kept!.without(title.id);
        setState(() {
          _kept = kept;
          _fill(kept.titles);
        });
        await _store?.write(kept);
      case _:
    }
  }

  Future<void> _suggest(TvShelf kept) => _push<void>(
    SuggestScreen(
      db: db,
      shelf: kept,
      access: _line!.access,
      jellyfin: _line!.jellyfin,
      dial: widget.seerr,
      now: widget.now,
      cache: widget.cache,
    ),
  );

  Future<void> _connect() async {
    if (await _push<bool>(TvConnectScreen(old: _stand?.access, dial: widget.dial)) == true && mounted) await _load();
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
      title: shelfHeading,
      photo: 'filmregal',
      line: switch (stand) {
        null => null,
        (on: false, access: _, today: _) => 'Aus',
        (access: null, on: _, today: _) => 'Nicht verbunden',
        _ => switch (_kept) {
          null => 'Aus deinem Jellyfin',
          final kept => _countLine(kept.titles),
        },
      },
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: shelfHeading, off: shelfOff, on: false, onChanged: _turnOn),
        if (stand != null && stand.on)
          if (stand.access == null) ..._unconnected(context) else ..._whole(context),
      ],
    );
  }

  static String _countLine(List<TvTitle> titles) {
    final series = titles.where((title) => title.facts.series).length;
    final movies = titles.length - series;
    if (titles.isEmpty) return 'Noch leer';
    return [
      if (movies > 0) movies == 1 ? '1 Film' : '${thousands(movies)} Filme',
      if (series > 0) series == 1 ? '1 Serie' : '${thousands(series)} Serien',
    ].join(' und ');
  }

  Widget _left(Widget button) => Align(alignment: Alignment.centerLeft, child: button);

  Widget _said(String text) => Semantics(liveRegion: true, child: SoftNote(text));

  Widget _black(String word, IconData icon, VoidCallback onPressed) => FilledButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  Widget _grey(String word, IconData icon, VoidCallback? onPressed) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  List<Widget> _unconnected(BuildContext context) => [
    const SoftNote('Verbinde dein Jellyfin. Dann zeige ich dir, was alles da ist.'),
    _left(_black('Jellyfin verbinden', Icons.link_rounded, _connect)),
  ];

  List<Widget> _whole(BuildContext context) {
    final hitch = _hitch;
    final kept = _kept;
    return [
      if (hitch != null) ..._trouble(hitch, kept),
      if (_byId.isNotEmpty) ...[
        ..._controls(context),
        if (_found.isNotEmpty) ..._rows(context) else ..._nothing(),
      ] else if (kept != null) ...[
        const SoftNote('In Jellyfin ist noch nichts.'),
        if (hitch == null) _left(_reload),
      ] else if (_stop != null)
        _said(_looking),
    ];
  }

  List<Widget> _trouble(TvHitch hitch, TvShelf? kept) => [
    _said(switch (hitch) {
      TvHitch.unreachable when kept != null =>
        'Stand von ${moment(kept.asked, widget.now())}. Ich erreiche Jellyfin gerade nicht.',
      TvHitch.homeOnly when kept != null =>
        'Stand von ${moment(kept.asked, widget.now())}. Der Server antwortet nur zu Hause oder mit VPN.',
      _ => tvFault(hitch),
    }),
    _left(
      hitch == TvHitch.signedOut
          ? _black('Neu verbinden', Icons.link_rounded, _connect)
          : _grey('Noch mal versuchen', Icons.refresh_rounded, _ask),
    ),
    const SizedBox(height: 16),
  ];

  Widget get _reload => _grey(
    _stop == null ? 'Neu laden' : 'Lädt …',
    Icons.refresh_rounded,
    _stop == null ? () => _ask(whole: true) : null,
  );

  List<Widget> _controls(BuildContext context) {
    final p = Palette.of(context);
    final words = _filter.words;
    return [
      // beim ersten Laden ist der Bestand noch nicht vollständig
      if (_kept case final kept?) ...[
        _left(_black(suggestHeading, Icons.favorite_border_rounded, () => _suggest(kept))),
        const SizedBox(height: 16),
      ],
      Semantics(
        label: 'Titel suchen',
        child: TextField(
          controller: _words,
          autocorrect: false,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hint: const SilentHint('Titel suchen'),
            prefixIcon: Icon(Icons.search_rounded, color: p.inkSoft, size: iconSize(context)),
          ),
          onChanged: (_) => setState(_find),
        ),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: stand, value: word) in _stands.entries)
            PickChip(
              word,
              selected: stand == _filter.stand,
              onSelected: (_) => setState(() {
                _filter.stand = stand;
                _find();
              }),
            ),
        ],
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _grey(
            'Filter',
            Icons.tune_rounded,
            () => showShelfFilter(context, _filter, genres: _genres, onChanged: () => setState(_find)),
          ),
          // nach einem Fehler steht oben „Noch mal versuchen“
          if (_hitch == null) _reload,
        ],
      ),
      if (words.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(left: 4, top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(words[0].toUpperCase() + words.substring(1), style: Theme.of(context).textTheme.bodyLarge),
              // beim ersten Laden kommen die Längen erst nach den Titeln
              if (_unmeasured > 0 && _kept != null)
                Text(
                  _unmeasured == 1
                      ? 'Bei einer Serie kenne ich die Länge nicht.'
                      : 'Bei ${thousands(_unmeasured)} Serien kenne ich die Länge nicht.',
                  style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft),
                ),
              if (_found.isNotEmpty)
                TextButton.icon(
                  onPressed: _clear,
                  style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                  icon: Icon(Icons.clear_all_rounded, size: iconSize(context)),
                  label: const Text('Filter leeren'),
                ),
            ],
          ),
        ),
      const SizedBox(height: 16),
    ];
  }

  List<Widget> _nothing() {
    // was hier fehlt, kommt vielleicht mit den nächsten Seiten
    if (_kept == null) return [_said(_looking)];
    final searched = _words.text.trim();
    final onlyFresh = _filter.stand == ShelfStand.fresh && _filter.words.isEmpty && searched.isEmpty;
    return [
      _said(onlyFresh ? 'In den letzten 30 Tagen kam nichts dazu.' : 'Dazu ist nichts da.'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (_filter.narrows && !onlyFresh) _grey('Filter leeren', Icons.clear_all_rounded, _clear),
          if (searched.isNotEmpty)
            _grey(
              'In Seerr suchen',
              Icons.search_rounded,
              () => _push<void>(WishScreen(db: db, dial: widget.seerr, words: searched)),
            ),
        ],
      ),
    ];
  }

  // jede Reihe ein eigenes Kind, damit die Liste nur baut, was zu sehen ist
  List<Widget> _rows(BuildContext context) {
    final posters = _line!.posters;
    final columns = shelfColumns(context);
    if (columns == null) {
      return [
        for (final title in _found)
          ShelfLine(title, key: ValueKey((title.id, _round)), posters: posters, onOpen: _show),
      ];
    }
    return [
      for (var i = 0; i < _found.length; i += columns)
        ShelfRow(
          _found.sublist(i, (i + columns).clamp(0, _found.length)),
          key: ValueKey((_found[i].id, _round)),
          columns: columns,
          posters: posters,
          onOpen: _show,
        ),
    ];
  }
}
