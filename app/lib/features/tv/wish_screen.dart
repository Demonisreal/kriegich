import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/key.dart' show KeyUnreadable;
import '../../data/wishes.dart';
import '../../theme.dart';
import '../../tv/seerr.dart';
import '../../tv/tv_net.dart';
import '../../tv/tv_store.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart' show MarkedChip;
import '../today/track.dart' show TapPause;
import 'tv.dart';
import 'tv_connect_screen.dart';
import 'wish_flow.dart';
import 'wish_sheet.dart';

const _firstHits = 5;
const _noteChips = 6;

class WishScreen extends StatefulWidget {
  const WishScreen({super.key, required this.db, this.dial = SeerrClient.new, this.words = ''});

  final AppDb db;
  final SeerrDial dial;
  // danach sucht die Seite gleich beim Öffnen
  final String words;

  @override
  State<WishScreen> createState() => _WishScreenState();
}

class _WishScreenState extends State<WishScreen> with Wishing {
  late final _words = TextEditingController(text: widget.words);
  // ohne Seerr erst nach dem Verbinden
  late var _searchDue = widget.words.isNotEmpty;
  final _wordsFocus = FocusNode();
  @override
  final taps = TapPause();
  late final AppLifecycleListener _life;

  // access null heißt: nicht verbunden
  ({SeerrAccess? access, List<WishRow> rows})? _stand;
  var _failed = false;
  var _loads = 0;
  var _opening = false;

  // was Seerr zu Mikas Wünschen sagt, null: noch nichts
  List<Wished>? _mine;
  final _titles = <String, WishHit>{};
  Completer<void>? _asking;
  // nur diese Liste fehlt, suchen und wünschen geht trotzdem
  TvHitch? _mineHitch;

  List<WishHit>? _hits;
  Completer<void>? _searching;
  var _all = false;
  // der gemerkte Titel, nach dem gerade gesucht wird
  WishRow? _note;
  String? _missing;
  // betrifft die ganze Seite, nicht einen einzelnen Titel
  TvHitch? _hitch;

  @override
  AppDb get db => widget.db;

  @override
  SeerrDial get dial => widget.dial;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(
      onResume: () {
        const away = {TvHitch.unreachable, TvHitch.homeOnly};
        if (away.contains(_hitch) || away.contains(_mineHitch)) _again();
      },
    );
    reloadWishes(ask: true);
  }

  @override
  void dispose() {
    _asking?.complete();
    _searching?.complete();
    _life.dispose();
    _words.dispose();
    _wordsFocus.dispose();
    super.dispose();
  }

  @override
  Future<void> reloadWishes({bool ask = false}) async {
    final mine = ++_loads;
    try {
      final rows = await db.wishRows();
      final access = await readSeerrAccess();
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _stand = (access: access, rows: rows);
      });
      if (_searchDue && access != null) {
        _searchDue = false;
        unawaited(_search());
      }
      if (ask && access != null) await _askMine(access);
    } catch (e) {
      logCause('Wünsche nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _stand == null);
    }
  }

  Future<void> _askMine(SeerrAccess access) async {
    _asking?.complete();
    final stop = _asking = Completer<void>();
    _mineHitch = null;
    final seerr = dial(access.base);
    try {
      final mine = await seerr.mine(access, stop: stop.future);
      if (stop.isCompleted) return;
      final known = {for (final row in _stand!.rows) ?_hitOf(row)?.key};
      final unknown = [
        for (final w in mine)
          if (!known.contains(w.key) && !_titles.containsKey(w.key)) w,
      ];
      // zu viert, mehr auf einmal nähme ein kleiner Server übel
      for (var i = 0; i < unknown.length; i += 4) {
        await Future.wait([for (final w in unknown.skip(i).take(4)) _fetchTitle(seerr, access, w, stop.future)]);
        if (stop.isCompleted) return;
      }
      setState(() {
        _mine = mine;
        _asking = null;
      });
    } on TvError catch (e) {
      if (stop.isCompleted) return;
      setState(() {
        _asking = null;
        // abgemeldet betrifft auch die Suche
        e.hitch == TvHitch.signedOut ? _hitch = e.hitch : _mineHitch = e.hitch;
      });
    }
  }

  Future<void> _fetchTitle(SeerrClient seerr, SeerrAccess access, Wished wished, Future<void> stop) async {
    try {
      final hit = await seerr.titleOf(access, wished.kind, wished.tmdbId, stop: stop);
      if (hit != null) _titles[wished.key] = hit;
    } on TvError {
      // dann steht „Ein Film“ da, der Stand stimmt trotzdem
    }
  }

  static WishHit? _hitOf(WishRow row) => switch ((WishKind.values.asNameMap()[row.kind], row.tmdbId)) {
    (final kind?, final id?) => WishHit(kind: kind, tmdbId: id, title: row.title, year: row.year),
    _ => null,
  };

  void _again() {
    final access = _stand?.access;
    if (access == null) return;
    final searched = _hitch != null;
    setState(() => _hitch = null);
    unawaited(_askMine(access));
    if (searched && _words.text.trim().isNotEmpty) unawaited(_search(note: _note));
  }

  String? _typed() {
    final words = _words.text.trim();
    if (words.isNotEmpty) return words;
    setState(() => _missing = 'Schreib erst einen Titel hinein.');
    _wordsFocus.requestFocus();
    return null;
  }

  Future<void> _search({WishRow? note}) async {
    final access = _stand?.access;
    final words = _typed();
    if (access == null || words == null) return;
    _wordsFocus.unfocus();
    _searching?.complete();
    final stop = _searching = Completer<void>();
    setState(() {
      _note = note;
      _hits = _missing = _hitch = refused = null;
      _all = false;
    });
    try {
      final hits = await dial(access.base).search(access, words, stop: stop.future);
      if (stop.isCompleted) return;
      setState(() {
        _hits = hits;
        _searching = null;
      });
    } on TvError catch (e) {
      if (stop.isCompleted) return;
      setState(() {
        _hitch = e.hitch;
        _searching = null;
      });
    }
  }

  void _searchNote(WishRow row) {
    _words.text = row.title;
    unawaited(_search(note: row));
  }

  // ein neuer Titel, die alten Treffer passen nicht mehr
  void _retyped(String _) {
    if (_hits == null && _searching == null && _missing == null) return;
    _searching?.complete();
    setState(() {
      _searching = null;
      _hits = _note = _missing = refused = null;
    });
  }

  @override
  void wishListed(WishHit hit) {
    _note = null;
    final hits = _hits;
    if (hits == null) return;
    // sonst bliebe „Dazu finde ich nichts.“ unter dem Gewünschten stehen
    if (hits.isEmpty) return _hits = null;
    _hits = [
      for (final h in hits)
        h.key != hit.key
            ? h
            : WishHit(kind: h.kind, tmdbId: h.tmdbId, title: h.title, year: h.year, stand: WishStand.listed),
    ];
  }

  // sonst stünde bei dem Treffer weiter „auf der Liste“
  @override
  void wishTaken(WishHit hit) => _hits = null;

  @override
  void wishKept() => _note = null;

  Future<void> _drop(WishRow row) async {
    if (taps.blocks(row.id)) return;
    try {
      final undo = await db.dropWish(row.id);
      if (!mounted) return;
      done('Gelöscht: ${row.title}', undo);
      await reloadWishes();
    } catch (e) {
      logCause('Wunsch nicht gelöscht', e);
      taps.free(row.id);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Future<void> connectSeerr() async {
    if (_opening) return;
    _opening = true;
    final ok = await Navigator.push(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => SeerrConnectScreen(old: _stand?.access, dial: widget.dial),
      ),
    );
    _opening = false;
    if (ok != true || !mounted) return;
    setState(() => _hitch = refused = null);
    await reloadWishes(ask: true);
  }

  Future<void> _leave(SeerrAccess access) async {
    final sure = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Von Seerr abmelden?'),
        content: const Text(
          'Wünsche kannst du dir dann nur noch merken. Was du schon gewünscht hast, bleibt in Seerr stehen.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Verbunden bleiben')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Abmelden')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    var word = 'Abgemeldet.';
    // was gerade noch lädt, kennt den alten Zugang
    _loads++;
    final leaving = leaveSeerr(dial(access.base), access);
    _asking?.complete();
    _searching?.complete();
    // ohne Netz dauert das Abmelden, auf dem Handy ist der Zugang da schon weg
    setState(() {
      _asking = _searching = null;
      _stand = (access: null, rows: _stand!.rows);
      _hits = _mine = _hitch = _mineHitch = refused = null;
      _titles.clear();
    });
    try {
      if (!await leaving) word = 'Abgemeldet. In Seerr gilt die Anmeldung noch, bis sie abläuft.';
    } on KeyUnreadable catch (e) {
      logCause('Zugang zu Seerr nicht gelöscht', e);
      word = notSaved;
    }
    await reloadWishes(ask: true);
    if (mounted) snack(context, word);
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return Scaffold(
      appBar: AppBar(title: const Text('Etwas wünschen')),
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_failed) LoadFailed(onRetry: () => reloadWishes(ask: true)),
            if (stand != null) ...[
              ..._top(context, stand.access, stand.rows),
              ..._own(context, stand.access, stand.rows),
              if (stand.access case final access?) ...[
                const SizedBox(height: 16),
                _left(
                  TextButton.icon(
                    onPressed: () => _leave(access),
                    style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                    icon: Icon(Icons.logout_rounded, size: iconSize(context)),
                    label: const Text('Von Seerr abmelden'),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _left(Widget button) => Align(alignment: Alignment.centerLeft, child: button);

  Widget _wrap(List<Widget> buttons) => Wrap(spacing: 8, runSpacing: 8, children: buttons);

  Widget _said(String text) => Semantics(liveRegion: true, child: SoftNote(text));

  Widget _black(String word, IconData icon, VoidCallback onPressed) => FilledButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  Widget get _keepButton => grey('Merken', Icons.bookmark_add_outlined, () {
    if (_typed() case final words?) keep(words);
  });

  List<Widget> _top(BuildContext context, SeerrAccess? access, List<WishRow> rows) {
    final hitch = _hitch;
    final notes = [
      for (final row in rows)
        if (row.sentAt == null && _hitOf(row) == null) row,
    ];
    return [
      const Heading('Film oder Serie'),
      Semantics(
        label: 'Film oder Serie',
        child: TextField(
          controller: _words,
          focusNode: _wordsFocus,
          autocorrect: false,
          textInputAction: access == null ? TextInputAction.done : TextInputAction.search,
          onChanged: _retyped,
          onSubmitted: access == null ? null : (_) => _search(),
        ),
      ),
      if (_missing case final missing?)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Semantics(liveRegion: true, child: Text(missing, style: Theme.of(context).textTheme.bodyLarge)),
        ),
      const SizedBox(height: 16),
      if (access == null) ...[
        const SoftNote('Mit Seerr kann ich suchen und wünschen. Ohne merke ich mir den Titel.'),
        _wrap([_black('Seerr verbinden', Icons.link_rounded, connectSeerr), _keepButton]),
      ] else if (hitch != null) ...[
        _said(seerrFault(hitch)),
        _wrap([
          hitch == TvHitch.signedOut
              ? _black('Neu verbinden', Icons.link_rounded, connectSeerr)
              : _black('Noch mal versuchen', Icons.refresh_rounded, _again),
          _keepButton,
        ]),
      ] else ...[
        _wrap([
          _black('Suchen', Icons.search_rounded, _search),
          // ohne Netz soll Merken nicht erst eine Suche brauchen
          if (_mineHitch != null && _hits == null) _keepButton,
        ]),
        if (notes.isNotEmpty && _hits == null && _searching == null) ...[
          const Heading('Schon gemerkt'),
          _wrap([
            for (final row in notes.take(_noteChips))
              MarkedChip(
                Icons.search_rounded,
                row.title,
                spoken: '${row.title} suchen',
                onPressed: () => _searchNote(row),
              ),
          ]),
        ],
        if (_searching != null) ...[const SizedBox(height: 16), _said('Ich schaue nach …')],
        if (_hits case final hits?) ..._found(context, access, hits),
      ],
    ];
  }

  List<Widget> _found(BuildContext context, SeerrAccess access, List<WishHit> hits) {
    if (hits.isEmpty) {
      return [const SizedBox(height: 16), _said('Dazu finde ich nichts.'), _left(_keepButton)];
    }
    return [
      Heading(hits.length == 1 ? '1 Treffer' : '${hits.length} Treffer'),
      for (final hit in _all ? hits : hits.take(_firstHits)) _hitLine(access, hit),
      if (hits.length > _firstHits)
        _left(
          TextButton.icon(
            onPressed: () => setState(() => _all = !_all),
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(_all ? Icons.unfold_less_rounded : Icons.unfold_more_rounded, size: iconSize(context)),
            label: Text(_all ? 'Weniger zeigen' : 'Alle ${hits.length} zeigen'),
          ),
        ),
    ];
  }

  Widget _hitLine(SeerrAccess access, WishHit hit) {
    final series = hit.kind == WishKind.tv;
    final word = switch (hit.stand) {
      WishStand.open => 'Wünschen',
      WishStand.listed || WishStand.partly when series => 'Mehr Staffeln',
      _ => null,
    };
    return _WishLine(
      key: ValueKey(hit.key),
      title: hit.title,
      meta: _meta(hit),
      stand: switch (hit.stand) {
        WishStand.open => null,
        WishStand.listed => 'Das steht schon auf der Liste.',
        WishStand.partly when series => 'Ein Teil ist schon da.',
        WishStand.partly || WishStand.there => 'Das ist schon da.',
        WishStand.blocked => 'Das steht in Seerr auf der Sperrliste.',
      },
      note: wishNote(hit.key),
      buttons:
          troubleButtons(access, hit, noteId: _note?.id) ??
          [
            if (word != null)
              grey(
                word,
                Icons.add_rounded,
                doing == null ? () => wish(access, hit, noteId: _note?.id) : null,
                spoken: '$word: ${hit.title}',
              ),
          ],
    );
  }

  static String _meta(WishHit hit, [List<int> seasons = const []]) => [
    hit.kind == WishKind.tv ? 'Serie' : 'Film',
    if (hit.year case final year?) '$year',
    if (seasons.isNotEmpty) seasonWords(seasons),
  ].join(' · ');

  List<Widget> _own(BuildContext context, SeerrAccess? access, List<WishRow> rows) {
    final usable = _hitch == null ? access : null;
    final mine = _mine;
    final titles = {..._titles, for (final hit in rows.map(_hitOf).nonNulls) hit.key: hit};
    Widget line(Wished w) {
      final hit =
          titles[w.key] ??
          WishHit(kind: w.kind, tmdbId: w.tmdbId, title: w.kind == WishKind.tv ? 'Eine Serie' : 'Ein Film');
      return _WishLine(
        key: ValueKey('wunsch-${w.id}'),
        title: hit.title,
        meta: _meta(hit, w.seasons),
        stand: wishLine(w),
        note: wishNote(hit.key),
        buttons: [
          if (w.state == WishState.asked && usable != null)
            grey(
              'Doch nicht',
              Icons.close_rounded,
              doing == null ? () => takeBack(usable, w, hit, Navigator.of(context).context) : null,
              spoken: 'Doch nicht: ${hit.title}',
            ),
        ],
      );
    }

    final kept = [
      for (final row in rows)
        if (row.sentAt == null) _keptLine(usable, row),
    ];
    bool over(Wished w) => w.state == WishState.there || w.state == WishState.gone;
    final sent = mine == null
        ? [
            for (final row in rows)
              if (row.sentAt != null)
                if (_hitOf(row) case final hit?)
                  _WishLine(
                    key: ValueKey(row.id),
                    title: hit.title,
                    meta: _meta(hit, row.picked ?? const []),
                    stand: 'Abgeschickt',
                  ),
          ]
        : [
            for (final w in mine)
              if (!over(w)) line(w),
          ];
    final past = [
      for (final w in mine ?? const <Wished>[])
        if (over(w)) line(w),
    ];
    final looking = _asking != null && mine == null;
    // scheitert auch die Suche, steht der Satz schon oben
    final fault = _hitch == null && access != null ? _mineHitch : null;
    if (kept.isEmpty && sent.isEmpty && past.isEmpty && !looking && fault == null) {
      return access == null ? const [] : const [Heading('Deine Wünsche'), SoftNote('Noch keine.')];
    }
    return [
      const Heading('Deine Wünsche', padding: EdgeInsets.only(top: 28, bottom: 8)),
      ...kept,
      if (fault != null) ...[
        _said(seerrFault(fault)),
        _left(grey('Noch mal versuchen', Icons.refresh_rounded, _again)),
      ],
      if (looking) _said('Ich schaue nach …') else ...sent,
      if (past.isNotEmpty) Folded('Schon da', children: past),
    ];
  }

  Widget _keptLine(SeerrAccess? access, WishRow row) {
    final hit = _hitOf(row);
    final arrived = there.contains(hit?.key);
    return _WishLine(
      key: ValueKey(row.id),
      title: row.title,
      meta: hit == null ? null : _meta(hit, row.picked ?? const []),
      stand: 'Gemerkt',
      note: arrived
          ? 'Das ist schon da.'
          : hit == null
          ? null
          : wishNote(hit.key),
      buttons: [
        if (access != null && !arrived)
          if (hit == null)
            grey('Suchen', Icons.search_rounded, () => _searchNote(row), spoken: 'Suchen: ${row.title}')
          else
            ...troubleButtons(access, hit, row: row) ??
                [
                  grey(
                    'Abschicken',
                    Icons.send_rounded,
                    doing == null ? () => wish(access, hit, seasons: row.picked, noteId: row.id, kept: true) : null,
                    spoken: 'Abschicken: ${row.title}',
                  ),
                ],
        TextButton.icon(
          onPressed: doing == null ? () => _drop(row) : null,
          icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
          label: Text('Löschen', semanticsLabel: 'Löschen: ${row.title}'),
        ),
      ],
    );
  }
}

class _WishLine extends StatelessWidget {
  const _WishLine({super.key, required this.title, this.meta, this.stand, this.note, this.buttons = const []});

  final String title;
  final String? meta;
  final String? stand;
  // was gerade passiert oder nicht ging
  final String? note;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final words = MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: type.titleMedium),
          if (meta case final meta?) Text(meta, style: type.bodySmall!.copyWith(color: p.inkSoft)),
          if (stand case final stand?) Text(stand, style: type.bodyMedium),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: LayoutBuilder(
        builder: (context, room) {
          // zwei Knöpfe, große Schrift oder ein schmales Handy nähmen dem Titel den Platz
          final beside = buttons.length == 1 && room.maxWidth >= 340 && roomForSymbol(context);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              if (beside)
                Row(
                  children: [
                    Expanded(child: words),
                    const SizedBox(width: 12),
                    buttons.single,
                  ],
                )
              else
                words,
              if (note case final note?)
                Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(note, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
                ),
              if (!beside && buttons.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: buttons),
            ],
          );
        },
      ),
    );
  }
}
