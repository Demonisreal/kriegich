import 'dart:async';
import 'dart:io' show Directory;
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/film_marks.dart';
import '../../data/money.dart' show Undo;
import '../../data/signs.dart';
import '../../data/wishes.dart';
import '../../src/rust/api/evening.dart' show TvMood;
import '../../src/rust/api/shelf.dart' show ShelfWhat;
import '../../src/rust/api/suggest.dart';
import '../../theme.dart';
import '../../tv/jellyfin.dart';
import '../../tv/poster_store.dart';
import '../../tv/seerr.dart';
import '../../tv/shelf.dart';
import '../../tv/suggest.dart';
import '../../tv/tv_store.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../shell/suggestions.dart' show PickChip;
import '../today/track.dart' show TapPause;
import 'poster.dart';
import 'suggest_sheet.dart';
import 'tv.dart';
import 'tv_connect_screen.dart';
import 'wish_flow.dart';
import 'wish_screen.dart';

const _rounds = 4;
const _perRound = 3;
// mit weniger Titeln wäre alles nur geraten
const _fewest = 3;
const _looking = 'Ich schaue, was zu dir passt …';
const _tmdb =
    'This application uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB.';

const _moods = [TvMood.any, TvMood.light, TvMood.funny, TvMood.tense];

const _whats = {ShelfWhat.any: 'Egal', ShelfWhat.movies: 'Film', ShelfWhat.series: 'Serie'};

class SuggestScreen extends StatefulWidget {
  const SuggestScreen({
    super.key,
    required this.db,
    required this.shelf,
    required this.access,
    required this.jellyfin,
    this.dial = SeerrClient.new,
    this.now = DateTime.now,
    this.cache = getTemporaryDirectory,
  });

  final AppDb db;
  final TvShelf shelf;
  final TvAccess access;
  final JellyfinClient jellyfin;
  final SeerrDial dial;
  final DateTime Function() now;
  final Future<Directory> Function() cache;

  @override
  State<SuggestScreen> createState() => _SuggestScreenState();
}

// alles, was am Zugang zu Seerr hängt
class _Line {
  _Line(this.access, this.seerr, Future<Directory> Function() cache) {
    seerr.keepLine();
    posters = PosterStore(cache, (poster, stop) => seerr.poster(access, poster.tag, stop: stop));
  }

  final SeerrAccess access;
  final SeerrClient seerr;
  late final PosterStore posters;
  final gone = Completer<void>();
  var measuring = false;

  void close() {
    gone.complete();
    posters.close();
    seerr.hangUp();
  }
}

class _SuggestScreenState extends State<SuggestScreen> with Wishing {
  // access null heißt: Seerr ist nicht verbunden
  ({SeerrAccess? access, String today, bool small, int? maxAge, List<WishRow> rows})? _stand;
  var _failed = false;
  var _loads = 0;
  var _opening = false;

  _Line? _line;
  FindDay? _day;
  FilmTaste? _taste;
  TvHitch? _hitch;
  // gesetzt, solange Seerr gefragt wird
  Completer<void>? _stop;
  // Seerr hat gerade gesagt, dass es keine Plakate weitergibt
  var _bare = false;

  var _mood = TvMood.any;
  var _what = ShelfWhat.any;
  var _finds = <FilmId, Find>{};
  var _picks = <FilmPick>[];
  var _round = 0;
  // über der ersten Karte
  final _top = GlobalKey();
  // zählt mit, „Rückgängig“ nach einem anderen Chip hat keinen alten Platz mehr
  var _drawn = 0;

  // rückt eine Karte nach, träfe ein Doppeltipp schon den nächsten Film
  @override
  final taps = TapPause(across: const Duration(milliseconds: 600));
  late final AppLifecycleListener _life;

  @override
  AppDb get db => widget.db;

  @override
  SeerrDial get dial => widget.dial;

  late final _store = switch (db.dir) {
    null => null,
    final dir => FindStore(dir),
  };

  // von einem anderen Tag oder nur halb
  bool get _old => _day == null || _day!.day != _stand!.today;

  bool get _enough => widget.shelf.titles.where((title) => title.tmdbId != null).length >= _fewest;

  int get _per => _stand!.small ? 1 : _perRound;

  List<FilmPick> get _shown => [..._picks.skip(_round * _per).take(_per)];

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: () => reloadWishes(ask: true));
    reloadWishes();
  }

  @override
  void dispose() {
    _stop?.complete();
    _line?.close();
    _taste?.dispose();
    _life.dispose();
    super.dispose();
  }

  @override
  Future<void> reloadWishes({bool ask = false}) async {
    final mine = ++_loads;
    try {
      final today = await db.today();
      final small = await db.smallView(today) != null;
      final rows = await db.wishRows();
      final votes = await db.filmStand();
      final access = await readSeerrAccess();
      final day = _day ?? await _store?.read(widget.shelf, widget.now());
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _stand = (access: access, today: today, small: small, maxAge: votes.maxAge, rows: rows);
        _day ??= day;
        // kein dispose, ein laufendes Laden rechnet noch mit dem alten
        _taste = tasteOf(widget.shelf.titles, votes, rows);
        if (_picks.length < _per) _refill();
      });
      final other = _line?.access.cookie != access?.cookie;
      if (other) {
        _stop?.complete();
        _stop = null;
        _line?.close();
        _line = access == null ? null : _Line(access, widget.dial(access.base), widget.cache);
        _hitch = null;
      }
      // nach einem Fehler erst wieder beim Zurückkommen oder nach einem Tipp
      if (_stop == null && (ask || _hitch == null)) await _ask();
      await _askPosters();
      if (ask || other) await _measure();
    } catch (e) {
      logCause('Vorschläge nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _stand == null);
    }
  }

  // einmal am Tag, dazu je Laune höchstens einmal
  Future<void> _ask() async {
    final line = _line;
    if (line == null || !_enough || _stop != null) return;
    final day = _day;
    final old = _old;
    final mood = _mood;
    if (!old && (mood == TvMood.any || _picks.length >= _perRound || day!.moods.contains(mood.name))) {
      if (_hitch != null) setState(() => _hitch = null);
      return;
    }
    final stop = _stop = Completer<void>();
    setState(() => _hitch = null);
    try {
      if (old) {
        final fresh = await findFilms(
          line.seerr,
          line.access,
          _taste!,
          shelf: widget.shelf,
          today: _stand!.today,
          now: widget.now(),
          strict: day != null,
          stop: stop,
        );
        if (fresh == null) return;
        // was unterwegs auf „Nicht jetzt“ kam, gilt auch für die neuen
        final before = day?.day == null ? const <FilmId>{} : day!.later;
        final putOff = _day?.later.difference(before) ?? const <FilmId>{};
        _day = putOff.fold<FindDay>(fresh, (day, id) => day.putOff(id));
      } else {
        final more = await findForMood(
          line.seerr,
          line.access,
          _taste!,
          mood: mood,
          series: _what == ShelfWhat.series,
          known: {for (final find in day!.finds) find.id},
          today: _stand!.today,
          stop: stop,
        );
        if (more == null) return;
        _day = _day!.adding(mood, more);
      }
    } on TvError catch (e) {
      if (stop.isCompleted) return;
      return setState(() {
        _stop = null;
        _hitch = e.hitch;
      });
    }
    // die Karten wechseln, ein Tipp in diesem Moment gälte noch der alten
    taps.blocks('neu');
    setState(() {
      _stop = null;
      if (_day!.day == null) _hitch = TvHitch.unreachable;
      old ? _choose() : _refill();
    });
    await _store?.write(_day!);
    if (!mounted || line != _line) return;
    if (old) unawaited(_measure());
    // vielleicht ist inzwischen eine andere Laune gewählt
    if (_hitch == null) await _ask();
  }

  // sonst kämen nach dem Einschalten in Seerr bis morgen keine Plakate
  Future<void> _askPosters() async {
    final line = _line;
    if (line == null || _day == null || _day!.posters) return;
    final bool given;
    try {
      given = await line.seerr.hasPosters(stop: line.gone.future);
    } on TvError {
      return;
    }
    if (!mounted || line != _line) return;
    setState(() {
      _bare = !given;
      if (given) _day = _day!.withPosters();
    });
    if (given) await _store?.write(_day!);
  }

  // holt nach, was beim letzten Besuch abbrach oder scheiterte
  Future<void> _measure() async {
    final line = _line;
    if (line == null || line.measuring || _day == null || (_day!.space?.whole ?? false)) return;
    line.measuring = true;
    final space = await askSpace(widget.jellyfin, widget.access, line.seerr, line.access, stop: line.gone);
    line.measuring = false;
    if (!mounted || line != _line || !space.whole && _day!.space != null) return;
    setState(() => _day = _day!.measured(space));
    await _store?.write(_day!);
  }

  // in setState rufen; was gerade gewünscht wurde, bleibt an seinem Platz stehen
  void _choose({bool keep = true}) {
    final day = _day;
    if (day == null) return;
    final held = {
      if (keep)
        for (final (at, pick) in _shown.indexed)
          if (_rowOf(pick.id) != null || doing == _finds[pick.id]!.hit.key) pick.id: (at: at, pick: pick),
    };
    final finds = {for (final find in day.finds) find.id: find};
    final picks = _chosen(day)..removeWhere((pick) => held.containsKey(pick.id));
    for (final MapEntry(key: id, value: (:at, :pick)) in held.entries) {
      picks.insert(min(at, picks.length), pick);
      finds.putIfAbsent(id, () => _finds[id]!);
    }
    _picks = picks;
    _finds = finds;
    _round = 0;
    _drawn++;
  }

  // in setState rufen; was schon dasteht, bleibt an seinem Platz
  void _refill() {
    final day = _day;
    if (day == null) return;
    final known = {for (final pick in _picks) pick.id};
    _picks.addAll(_chosen(day).where((pick) => !known.contains(pick.id)));
    for (final find in day.finds) {
      _finds[find.id] = find;
    }
  }

  List<FilmPick> _chosen(FindDay day) => _taste!.choose(
    found: [
      for (final find in day.finds)
        if (!day.later.contains(find.id)) find.film,
    ],
    ask: FilmAsk(mood: _mood, what: _what, maxAge: _stand!.maxAge),
    today: _stand!.today,
  );

  WishRow? _rowOf(FilmId id) => _stand!.rows.where((row) => wishedId(row) == id).firstOrNull;

  void _change(VoidCallback chip) {
    setState(() {
      chip();
      _choose(keep: false);
    });
    // sonst fragte nach einem Fehler jeder Chip alles neu
    if (_hitch == null || !_old) unawaited(_ask());
  }

  void _page() {
    final rounds = min(_rounds, (_picks.length / _per).ceil());
    setState(() => _round = (_round + 1) % rounds);
    // der Knopf steht unter den Karten, die neuen fangen weiter oben an
    unawaited(Scrollable.ensureVisible(_top.currentContext!));
  }

  Future<void> _refuse(FilmPick pick) async {
    final find = _finds[pick.id]!;
    if (taps.blocks(find.hit.key)) return;
    try {
      final undo = await db.refuseFilm(find.film.name, pick.id, year: find.hit.year, genres: find.film.genres);
      if (!mounted) return;
      _drop(pick, 'Kommt nicht wieder: ${find.film.name}', undo);
      await reloadWishes();
    } catch (e) {
      logCause('Titel nicht weggelassen', e);
      taps.free(find.hit.key);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _putOff(FilmPick pick) async {
    final find = _finds[pick.id]!;
    if (taps.blocks(find.hit.key)) return;
    _day = _day!.putOff(pick.id);
    _drop(pick, 'Heute nicht mehr: ${find.film.name}', () async {
      _day = _day!.backAgain(pick.id);
      await _store?.write(_day!);
    });
    if (_picks.length < _per) setState(_refill);
    await _store?.write(_day!);
  }

  // die nächste rückt nach
  void _drop(FilmPick pick, String text, Undo undo) {
    final at = _picks.indexOf(pick);
    final drawn = _drawn;
    setState(() {
      _picks.remove(pick);
      if (_shown.isEmpty) _round = 0;
    });
    done(text, () async {
      await undo();
      if (!mounted) return;
      if (drawn == _drawn) return setState(() => _picks.insert(min(at, _picks.length), pick));
      await reloadWishes();
      if (mounted) setState(_choose);
    });
  }

  Future<T?> _push<T>(Widget page) async {
    if (_opening) return null;
    _opening = true;
    final answer = await Navigator.push(context, MaterialPageRoute<T>(builder: (_) => page));
    _opening = false;
    return answer;
  }

  @override
  Future<void> connectSeerr() async {
    if (await _push<bool>(SeerrConnectScreen(old: _stand?.access, dial: widget.dial)) != true || !mounted) return;
    setState(() => _hitch = refused = null);
    await reloadWishes(ask: true);
  }

  Future<void> _rules() async {
    if (_opening) return;
    _opening = true;
    final changed = await showSuggestRules(context, db);
    _opening = false;
    if (!changed || !mounted) return;
    await reloadWishes();
    if (mounted) setState(_choose);
  }

  Future<void> _wishOther() async {
    await _push<void>(WishScreen(db: db, dial: widget.dial));
    if (mounted) await reloadWishes();
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return Scaffold(
      appBar: AppBar(title: const Text(suggestHeading)),
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_failed) LoadFailed(onRetry: () => reloadWishes(ask: true)),
            if (stand != null)
              if (!_enough) ...[
                const SizedBox(height: 8),
                const SoftNote('Dafür ist noch zu wenig da. Such dir etwas aus.'),
                _left(_black('Etwas wünschen', Icons.add_rounded, _wishOther)),
              ] else if (stand.access case final access?)
                ..._open(context, access)
              else ...[
                const SizedBox(height: 8),
                const SoftNote('Für neue Titel brauche ich Seerr.'),
                _left(_black('Seerr verbinden', Icons.link_rounded, connectSeerr)),
              ],
          ],
        ),
      ),
    );
  }

  Widget _left(Widget button) => Align(alignment: Alignment.centerLeft, child: button);

  Widget _said(String text) => Semantics(liveRegion: true, child: SoftNote(text));

  Widget _black(String word, IconData icon, VoidCallback onPressed) => FilledButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  List<Widget> _open(BuildContext context, SeerrAccess access) {
    final hitch = _hitch;
    final day = _day;
    final shown = _shown;
    final any = _mood == TvMood.any && _what == ShelfWhat.any;
    return [
      const Heading('Wonach ist dir?'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final mood in _moods)
            PickChip(tvMoods[mood]!, selected: _mood == mood, onSelected: (_) => _change(() => _mood = mood)),
        ],
      ),
      const Heading('Was?'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: what, value: word) in _whats.entries)
            PickChip(word, selected: _what == what, onSelected: (_) => _change(() => _what = what)),
        ],
      ),
      SizedBox(key: _top, height: 20),
      if (hitch != null) ...[
        _said(seerrFault(hitch)),
        _left(
          hitch == TvHitch.signedOut
              ? _black('Neu verbinden', Icons.link_rounded, connectSeerr)
              : grey('Noch mal versuchen', Icons.refresh_rounded, _ask),
        ),
        const SizedBox(height: 16),
      ] else if (_stop != null)
        _said(_looking),
      for (final pick in shown) _card(access, day!, pick),
      if (shown.isEmpty && _stop == null && hitch == null && day != null) ...[
        const SoftNote('Dazu finde ich gerade nichts.'),
        if (!any)
          _left(
            grey(
              'Egal wonach',
              Icons.clear_all_rounded,
              () => _change(() {
                _mood = TvMood.any;
                _what = ShelfWhat.any;
              }),
            ),
          ),
      ],
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (_picks.length > _per) grey('Andere', Icons.shuffle_rounded, _page),
          grey(rulesHeading, Icons.tune_rounded, _rules),
        ],
      ),
      if (day != null) ...[
        const SizedBox(height: 20),
        if (_bare && !day.posters)
          const SoftNote(
            'Die Bilder fehlen, weil Seerr sie nicht weitergibt. Schalte dort unter „Einstellungen“ und „Allgemein“ das „Bild-Caching“ ein.',
          ),
        if (freeWord(day) case final free?) SoftNote(free),
        // TMDB verlangt Logo und Satz so, den Satz in normaler Größe
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Image.asset(
                'assets/tmdb/logo.png',
                height: 16,
                semanticLabel: 'TMDB',
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
              Text.rich(
                const TextSpan(text: _tmdb, locale: Locale('en')),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ],
          ),
        ),
      ],
    ];
  }

  Widget _card(SeerrAccess access, FindDay day, FilmPick pick) {
    final find = _finds[pick.id]!;
    final row = _rowOf(pick.id);
    final hit = find.hit;
    final title = find.film.name;
    final free = doing == null;
    return _FindCard(
      key: ValueKey(hit.key),
      find: find,
      reason: reasonWord(pick),
      need: needWord(find, day),
      poster: day.posters && find.poster != null && _line != null
          ? PosterImage(_line!.posters, (itemId: 'tmdb', tag: find.poster!))
          : null,
      stand: switch (row) {
        null => null,
        WishRow(sentAt: null) => 'Gemerkt.',
        _ => 'Steht auf der Liste.',
      },
      note: wishNote(hit.key),
      buttons: row != null
          ? const []
          : troubleButtons(access, hit) ??
                [
                  _hitch == null
                      ? grey(
                          'Wünschen',
                          Icons.add_rounded,
                          free ? () => wish(access, hit) : null,
                          spoken: 'Wünschen: $title',
                        )
                      : grey(
                          'Merken',
                          Icons.bookmark_add_outlined,
                          free ? () => keep(title, hit: hit) : null,
                          spoken: 'Merken: $title',
                        ),
                ],
      away: row != null
          ? const []
          : [
              _plain('Nicht jetzt', Icons.schedule_rounded, free ? () => _putOff(pick) : null, title),
              _plain('Nichts für mich', Icons.not_interested_rounded, free ? () => _refuse(pick) : null, title),
            ],
    );
  }

  Widget _plain(String word, IconData icon, VoidCallback? onPressed, String title) => TextButton.icon(
    onPressed: onPressed,
    style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word, semanticsLabel: '$word: $title'),
  );
}

class _FindCard extends StatelessWidget {
  const _FindCard({
    super.key,
    required this.find,
    required this.reason,
    this.need,
    this.poster,
    this.stand,
    this.note,
    required this.buttons,
    required this.away,
  });

  final Find find;
  final String reason;
  final String? need;
  final ImageProvider? poster;
  // gewünscht oder gemerkt
  final String? stand;
  // was gerade passiert oder nicht ging
  final String? note;
  final List<Widget> buttons;
  // „Nicht jetzt“ und „Nichts für mich“, immer in eigener Zeile
  final List<Widget> away;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: p.inkSoft);
    final words = MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(find.film.name, style: cardTitle(context)),
          Text(findLine(find), style: soft),
          Text(reason, style: type.bodyMedium),
          if (need case final need?) Text(need, style: soft),
        ],
      ),
    );
    final picture = ClipRRect(
      borderRadius: coverRadius,
      child: Poster(poster, width: 72, ground: p.ground),
    );
    return Panel(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          // neben dem Bild bräche ein langes Wort mit großer Schrift mittendrin
          if (roomForSymbol(context))
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 14,
              children: [
                picture,
                Expanded(child: words),
              ],
            )
          else ...[
            picture,
            words,
          ],
          if (stand case final stand?)
            Semantics(container: true, liveRegion: true, child: Text(stand, style: type.titleMedium)),
          if (note case final note?) Semantics(container: true, liveRegion: true, child: Text(note, style: soft)),
          if (buttons.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: buttons),
          if (away.isNotEmpty) Wrap(spacing: 8, children: away),
        ],
      ),
    );
  }
}
