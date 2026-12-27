import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/evening.dart';
import '../../data/film_marks.dart';
import '../../data/money.dart' show Undo;
import '../../src/rust/api/evening.dart' show tvMinutesLeft;
import '../../src/rust/api/shelf.dart';
import '../../src/rust/api/suggest.dart' show filmGenreIds;
import '../../theme.dart';
import '../../tv/jellyfin.dart';
import '../../tv/tv_title.dart';
import '../food/food.dart' show likedLabels;
import '../shell/section_card.dart';
import '../shell/suggestions.dart' show PickChip;
import '../today/track.dart' show TapPause;
import 'cast.dart';
import 'poster.dart';
import 'tv.dart';

const _firstLines = 6;

// womit die Seite zugeht, wenn das Regal etwas tun soll
enum TitleLeft { signedOut, gone }

class TitleScreen extends StatefulWidget {
  const TitleScreen({
    super.key,
    required this.db,
    required this.title,
    required this.access,
    required this.jellyfin,
    this.poster,
  });

  final AppDb db;
  // was das Regal weiß, bis Jellyfin antwortet
  final TvTitle title;
  final TvAccess access;
  final JellyfinClient jellyfin;
  final ImageProvider? poster;

  @override
  State<TitleScreen> createState() => _TitleScreenState();
}

class _TitleScreenState extends State<TitleScreen> with Casting {
  late var _title = widget.title;
  // null heißt: noch nicht gefragt oder keine Antwort
  String? _about;
  // nur bei Serien; null nach der letzten Folge
  TvItem? _next;
  TvHitch? _hitch;
  var _gone = false;
  Completer<void>? _stop;

  WatchedRow? _running;
  FilmMarkRow? _judged;
  // „Doch nicht“ rückt an die Stelle von „Das läuft“, ein Doppeltipp nähme es gleich zurück
  @override
  final taps = TapPause(across: const Duration(milliseconds: 600));
  late final StreamSubscription<void> _entries;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  // was starten würde
  String? get _itemId => _title.facts.series ? _next?.id : _title.id;

  @override
  void initState() {
    super.initState();
    _entries = db.entries.listen((_) => _loadKept());
    // vielleicht hat er inzwischen in Jellyfin weitergeschaut
    _life = AppLifecycleListener(onResume: _ask);
    _loadKept();
    _ask();
  }

  @override
  void dispose() {
    _stop?.complete();
    _entries.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _loadKept() async {
    try {
      final running = await db.runningOn(await db.today());
      final judged = await db.filmMarkOf(series: _title.facts.series, tmdbId: _title.tmdbId, itemId: _title.id);
      if (!mounted) return;
      setState(() {
        _running = running;
        _judged = judged;
      });
    } catch (e) {
      logCause('Titel nicht aus der Datenbank geladen', e);
    }
  }

  Future<void> _ask() async {
    _stop?.complete();
    final stop = _stop = Completer<void>();
    if (_hitch != null) setState(() => _hitch = null);
    try {
      final found = await widget.jellyfin.about(widget.access, _title.id, stop: stop.future);
      if (stop.isCompleted) return;
      final next = found != null && found.title.facts.series
          ? await widget.jellyfin.nextOf(widget.access, _title.id, stop: stop.future)
          : null;
      if (stop.isCompleted) return;
      setState(() {
        _stop = null;
        _gone = found == null;
        if (found == null) return;
        // bei Serien kennt die Länge oft nur das Regal
        final minutes = found.title.facts.minutes ?? _title.facts.minutes;
        final title = found.title.begun(found.title.facts.resumed || (next?.positionTicks ?? 0) > 0);
        _title = minutes == null ? title : title.lasting(minutes);
        _about = found.about;
        _next = next;
      });
    } on TvError catch (e) {
      if (stop.isCompleted) return;
      setState(() {
        _stop = null;
        _hitch = e.hitch;
      });
    }
  }

  @override
  void castSignedOut() => _hitch = TvHitch.signedOut;

  void _done(String text, Undo undo) => snack(
    context,
    text,
    undo: () async {
      try {
        await undo();
      } catch (e) {
        logCause('Titel nicht zurückgenommen', e);
        if (mounted) _done(notSaved, undo);
      }
    },
  );

  Future<void> _mark(String itemId) async {
    if (taps.blocks(itemId)) return;
    final facts = _title.facts;
    try {
      final undo = await db.addWatched(
        await db.today(),
        itemId: itemId,
        title: facts.series ? _next!.title : facts.name,
        series: facts.series ? facts.name : null,
      );
      if (mounted) _done('Läuft: ${facts.name}', undo);
    } catch (e) {
      logCause('Titel nicht gespeichert', e);
      taps.free(itemId);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _unmark(WatchedRow row) async {
    if (taps.blocks(row.id)) return;
    try {
      final undo = await db.dropWatched(row.id);
      if (mounted) _done('Läuft doch nicht: ${_title.facts.name}', undo);
    } catch (e) {
      logCause('Titel nicht entfernt', e);
      taps.free(row.id);
      if (mounted) snack(context, notSaved);
    }
  }

  // nochmal tippen nimmt es zurück
  Future<void> _judge(int mark, bool on) async {
    if (taps.blocks('urteil-$mark')) return;
    final facts = _title.facts;
    try {
      if (on) {
        await db.markFilm(
          facts.name,
          series: facts.series,
          tmdbId: _title.tmdbId,
          itemId: _title.id,
          year: facts.year,
          genres: filmGenreIds(names: facts.genres),
          mark: mark,
        );
      } else {
        await db.dropFilmMark(_judged!.id);
      }
    } catch (e) {
      logCause('Urteil nicht gespeichert', e);
      taps.free('urteil-$mark');
      if (mounted) snack(context, notSaved);
    }
  }

  String get _progress {
    if (_next case final next?) {
      final place = switch ((next.season, next.episode)) {
        (final season? && > 0, final episode?) => 'Staffel\u00a0$season, Folge\u00a0$episode',
        // Extras zählt Jellyfin als Staffel 0
        _ => next.title,
      };
      return 'Als Nächstes: $place';
    }
    final left = tvMinutesLeft(runtimeTicks: _title.runtimeTicks, positionTicks: _title.positionTicks);
    if (shelfProgress(title: _title.facts) == ShelfProgress.started && !_title.facts.series && left != null) {
      return 'Noch $left\u00a0Min';
    }
    return progressWord(_title.facts);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<TitleLeft>(
      canPop: !_gone,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) Navigator.pop(context, TitleLeft.gone);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(kindWord(_title.facts))),
        body: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 4, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _head(context),
              const SizedBox(height: 16),
              if (_gone) _said(tvFault(TvHitch.gone)) else ..._open(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _head(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: p.inkSoft);
    final poster = ClipRRect(
      borderRadius: coverRadius,
      child: Poster(widget.poster, width: 120, ground: p.chip),
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Semantics(header: true, child: Text(_title.facts.name, style: type.headlineSmall)),
        Text(titleLine(_title), style: soft),
        if (_title.facts.genres.isNotEmpty) Text(_title.facts.genres.join(', '), style: soft),
      ],
    );
    // neben dem Bild bräche ein langes Wort mit großer Schrift mittendrin
    if (!roomForSymbol(context)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 14, children: [poster, words]);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        poster,
        Expanded(child: words),
      ],
    );
  }

  Widget _said(String text) => Semantics(liveRegion: true, child: SoftNote(text));

  Widget _left(Widget button) => Align(alignment: Alignment.centerLeft, child: button);

  List<Widget> _open(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final size = iconSize(context);
    final hitch = _hitch;
    final about = _about;
    final itemId = _itemId;
    final running = _running?.itemId == itemId ? _running : null;
    // nach der letzten Folge gibt es nichts zu starten, vorher ist sie nur noch nicht bekannt
    final finished = itemId == null && about != null;
    return [
      Text(_progress, style: type.titleMedium),
      const SizedBox(height: 8),
      if (hitch != null) ...[
        _said(tvFault(hitch)),
        _left(
          hitch == TvHitch.signedOut
              ? FilledButton.icon(
                  onPressed: () => Navigator.pop(context, TitleLeft.signedOut),
                  icon: Icon(Icons.link_rounded, size: size),
                  label: const Text('Neu verbinden'),
                )
              : OutlinedButton.icon(
                  onPressed: _ask,
                  icon: Icon(Icons.refresh_rounded, size: size),
                  label: const Text('Noch mal versuchen'),
                ),
        ),
        const SizedBox(height: 8),
      ] else if (about == null)
        _said('Ich schaue nach …'),
      if (about != null && about.isNotEmpty) _About(about),
      const SizedBox(height: 12),
      if (!finished && hitch != TvHitch.signedOut) ...[
        _left(
          FilledButton.icon(
            onPressed: itemId == null || casting ? null : () => cast(widget.jellyfin, widget.access, itemId),
            icon: Icon(Icons.tv_rounded, size: size),
            label: const Text('Auf dem Fernseher starten'),
          ),
        ),
        if (castNote case final note?) ...[const SizedBox(height: 8), _said(note)] else const SizedBox(height: 8),
      ],
      _left(
        OutlinedButton.icon(
          onPressed: openOnPhone,
          icon: Icon(Icons.open_in_new_rounded, size: size),
          label: const Text('In Jellyfin öffnen'),
        ),
      ),
      const SizedBox(height: 4),
      const SoftNote('Such dort nach dem Titel.'),
      if (running != null) ...[
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text('Das läuft heute.', style: type.bodyLarge),
        ),
        _left(
          TextButton.icon(
            onPressed: () => _unmark(running),
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.close_rounded, size: size),
            label: const Text('Doch nicht'),
          ),
        ),
      ] else if (!finished)
        _left(
          OutlinedButton.icon(
            onPressed: itemId == null ? null : () => _mark(itemId),
            icon: Icon(Icons.play_arrow_rounded, size: size),
            label: const Text('Das läuft'),
          ),
        ),
      if (shelfProgress(title: _title.facts) != ShelfProgress.unseen) ...[
        const Heading('Wie war’s?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: mark, value: word) in likedLabels.entries)
              PickChip(word, selected: _judged?.mark == mark, onSelected: (on) => _judge(mark, on)),
          ],
        ),
      ],
    ];
  }
}

class _About extends StatefulWidget {
  const _About(this.text);

  final String text;

  @override
  State<_About> createState() => _AboutState();
}

class _AboutState extends State<_About> {
  var _all = false;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyLarge!;
    return LayoutBuilder(
      builder: (context, room) {
        final measured = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: _firstLines,
        )..layout(maxWidth: room.maxWidth);
        final long = measured.didExceedMaxLines;
        measured.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              style: style,
              maxLines: _all ? null : _firstLines,
              overflow: _all ? null : TextOverflow.ellipsis,
            ),
            if (long)
              TextButton.icon(
                onPressed: () => setState(() => _all = !_all),
                style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                icon: Icon(_all ? Icons.unfold_less_rounded : Icons.unfold_more_rounded, size: iconSize(context)),
                label: Text(_all ? 'Weniger zeigen' : 'Mehr lesen'),
              ),
          ],
        );
      },
    );
  }
}
