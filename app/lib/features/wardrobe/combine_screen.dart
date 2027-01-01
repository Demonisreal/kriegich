import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart' show Undo;
import '../../data/wardrobe.dart';
import '../../src/rust/api/wardrobe.dart';
import '../../theme.dart';
import '../shell/ask_line.dart';
import '../shell/camera_screen.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import 'cut_outs.dart';
import 'matches.dart';
import 'outfit_picture.dart';
import 'wardrobe.dart';

const _parts = [
  ClothPart.jacket,
  ClothPart.layer,
  ClothPart.top,
  ClothPart.whole,
  ClothPart.bottom,
  ClothPart.shoes,
  ClothPart.extra,
];
// Anteil am Platz im Verhältnis wie angezogen, Oberteile sind 1
const _shares = {ClothPart.bottom: 1.6, ClothPart.whole: 2.6};
const _least = 72.0;
// Schuhe und Zubehör wachsen nicht mit
const _low = {ClothPart.shoes: 48.0, ClothPart.extra: 48.0};

class _Row {
  _Row(this.part, {required this.owned, required this.ids, required this.fits, required this.at});

  final ClothPart part;
  final bool owned;
  final List<String> ids;
  final Set<String> fits;
  int at;
}

// gibt zurück, womit sich „Habe ich an“ wieder aufheben lässt
class CombineScreen extends StatefulWidget {
  const CombineScreen({
    super.key,
    required this.db,
    required this.kit,
    required this.cuts,
    required this.ai,
    required this.clothes,
    required this.log,
    required this.matches,
    required this.worn,
    this.brought = const [],
    required this.ask,
    required this.office,
    required this.told,
    required this.onJudged,
    this.dice,
  });

  final AppDb db;
  final PhotoKit kit;
  final CutOuts cuts;
  final AskAi? ai;
  final List<ClothRow> clothes;
  final List<ClothEvent> log;
  final List<MatchRow> matches;
  // „Habe ich an“ ersetzt den ganzen Tag, deshalb steht das hier zuerst da
  final List<ClothRow> worn;
  final List<ClothRow> brought;
  final ClothAsk ask;
  final Office office;
  final Told told;
  final Future<void> Function(Verdict verdict, MatchRow? match) onJudged;
  final Random? dice;

  @override
  State<CombineScreen> createState() => _CombineScreenState();
}

class _CombineScreenState extends State<CombineScreen> {
  late final _byId = {for (final c in widget.clothes) c.id: c};
  late final _dice = widget.dice ?? Random();
  late final List<_Row> _rows;
  final _on = <ClothPart>{};
  late var _matches = widget.matches;
  late final StreamSubscription<void> _changes;
  bool _busy = false;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _changes = widget.db.wardrobeChanges.listen((_) => _loadMatches());
    final brought = widget.brought;
    final start = [
      for (final c in widget.worn)
        if (!brought.any((b) => b.id == c.id || b.part != ClothPart.extra && sameSpot(b.part, c.part))) c,
      ...brought,
    ];
    final shelves = clothShelves(
      clothes: [for (final c in widget.clothes) clothFact(c)],
      log: [for (final e in widget.log) clothMark(e)],
      keep: [for (final c in start) c.id],
      ask: widget.ask,
    );
    _on.addAll(start.map((c) => c.part));
    if (widget.ask.occasion != atHome) _on.add(ClothPart.shoes);
    _rows = [
      for (final part in _parts)
        ..._rowsOf(shelves.where((s) => s.part_ == part).firstOrNull, part, [
          for (final c in start)
            if (c.part == part) c.id,
        ]),
    ];
  }

  Iterable<_Row> _rowsOf(ClothShelf? shelf, ClothPart part, List<String> brought) sync* {
    final all = shelf?.ids ?? const <String>[];
    final start = brought.where(all.contains).toList();
    for (var i = 0; i < max(1, start.length); i++) {
      final ids = [
        for (final id in all)
          if (!start.contains(id) || id == start[i]) id,
      ];
      yield _Row(
        part,
        owned: shelf != null,
        ids: ids,
        fits: all.take(shelf?.fitting ?? 0).toSet(),
        at: start.isEmpty ? 0 : ids.indexOf(start[i]),
      );
    }
  }

  void _pick(_Row row, int at) {
    if (at == row.at) return;
    final (off, on) = (row.ids[row.at], row.ids[at]);
    row.at = at;
    for (final other in _rows) {
      if (other != row && other.part == row.part) other.ids[other.ids.indexOf(on)] = off;
    }
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _loadMatches() async {
    try {
      final matches = await widget.db.liveMatches();
      if (mounted) setState(() => _matches = matches);
    } catch (e) {
      logCause('Outfits nicht geladen', e);
    }
  }

  bool _shows(ClothPart part) => switch (part) {
    ClothPart.top || ClothPart.bottom => !_on.contains(ClothPart.whole),
    _ => _on.contains(part),
  };

  List<_Row> get _open => [
    for (final row in _rows)
      if (_shows(row.part)) row,
  ];

  List<ClothRow> get _chosen {
    final ids = {
      for (final row in _open)
        if (row.ids.isNotEmpty) row.ids[row.at],
    };
    return headToToe(ids.map((id) => _byId[id]!));
  }

  void _mix() {
    final open = _open.where((row) => row.ids.isNotEmpty).toList();
    List<String> choice(_Row row) {
      final fitting = row.ids.where(row.fits.contains).toList();
      return fitting.isEmpty ? row.ids : fitting;
    }

    Set<String> shown() => {for (final row in open) row.ids[row.at]};
    final before = shown();
    // dieselben Teile noch einmal sähen aus, als ginge der Knopf nicht
    do {
      for (final row in open) {
        final from = choice(row);
        _pick(row, row.ids.indexOf(from[_dice.nextInt(from.length)]));
      }
    } while (open.any((row) => choice(row).length > 1) && setEquals(shown(), before));
    setState(() {});
    SemanticsService.sendAnnouncement(
      View.of(context),
      listed([for (final c in _chosen) c.name]),
      TextDirection.ltr,
    ).ignore();
  }

  Future<void> _write(Future<void> Function() change) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await change();
    } catch (e) {
      logCause('Outfit nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo(Undo undo) async {
    try {
      await undo();
    } catch (e) {
      logCause('Rückgängig ging nicht', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _keep({String why = '', int? style}) => _write(() async {
    final undo = await widget.db.keepOutfit([for (final c in _chosen) c.id], why: why, style: style);
    if (!mounted) return;
    undo == null
        ? snack(context, 'Das ist schon gespeichert.')
        : snack(context, 'Outfit gespeichert.', undo: () => _undo(undo));
  });

  Future<void> _wear() => _write(() async {
    final undo = await widget.db.wear([for (final c in _chosen) c.id], await widget.db.today());
    if (mounted) closeRoute<Undo>(context, undo);
  });

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final icon = iconSize(context);
    final chosen = _chosen;
    final still = _busy || _asking;
    final tools = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: still || _open.every((row) => row.ids.length < 2) ? null : _mix,
          icon: Icon(Icons.shuffle_rounded, size: icon),
          label: const Text('Mischen'),
        ),
        OutlinedButton.icon(
          onPressed: still || !wholeLook(chosen) ? null : _keep,
          icon: Icon(Icons.bookmark_add_outlined, size: icon),
          label: const Text('Speichern'),
        ),
      ],
    );
    // mit großer Schrift nähme der feste Fuß den Reihen den Platz
    final fixed = roomForSymbol(context);
    final wide = MediaQuery.widthOf(context) > MediaQuery.heightOf(context);
    final wear = FilledButton.icon(
      onPressed: still || chosen.isEmpty ? null : _wear,
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      icon: Icon(Icons.check_rounded, size: icon),
      label: const Text('Habe ich an'),
    );
    return PopScope(
      canPop: !_asking,
      child: Scaffold(
        appBar: AppBar(title: const Text('Selbst kombinieren')),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!wide) _toggles(sides, still),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (wide) _toggles(sides, still),
                      ..._shelves(box.maxHeight, sides, still),
                      Padding(padding: const EdgeInsets.symmetric(horizontal: 16) + sides, child: _below(chosen)),
                      if (!fixed) Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 12) + sides, child: tools),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          // links und rechts steckt schon in sides
          left: false,
          right: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, wide ? 8 : 20) + sides,
            child: fixed && wide
                ? Row(
                    spacing: 8,
                    children: [
                      tools,
                      Expanded(child: wear),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (fixed) ...[tools, const SizedBox(height: 8)],
                      wear,
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _toggles(EdgeInsets sides, bool still) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8) + sides,
    child: Row(
      spacing: 8,
      children: [
        for (final part in const [ClothPart.layer, ClothPart.jacket, ClothPart.shoes, ClothPart.extra, ClothPart.whole])
          if (part != ClothPart.whole || widget.clothes.any((c) => c.part == part))
            IgnorePointer(
              ignoring: still,
              child: PickChip(
                shelfWords[part]!.name,
                selected: _on.contains(part),
                onSelected: (on) => setState(() => on ? _on.add(part) : _on.remove(part)),
              ),
            ),
      ],
    ),
  );

  List<Widget> _shelves(double height, EdgeInsets sides, bool still) {
    final scaler = MediaQuery.textScalerOf(context);
    final open = _open;
    final full = open.where((row) => row.ids.isNotEmpty);
    final name = scaler.scale(13) * 1.45 + 6;
    // Platz für das, was unter den Reihen steht, sonst sprängen sie beim Wischen
    final below =
        (widget.ai == null ? 0 : 60) +
        [widget.ask.occasion == atOffice, widget.ask.rain].where((line) => line).length * (scaler.scale(16) * 1.45 + 8);
    double share(ClothPart part) => _low.containsKey(part) ? 0 : _shares[part] ?? 1;
    final low = full.fold(0.0, (sum, row) => sum + (_low[row.part] ?? 0));
    final room = height - below - (open.length - full.length) * 56 - full.length * name - low;
    final unit = max(_least, room / max(1, full.fold(0.0, (sum, row) => sum + share(row.part))));
    return [
      for (final (i, row) in open.indexed)
        if (row.ids.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4) + sides,
            child: SoftNote(row.owned ? shelfWords[row.part]!.dirty : shelfWords[row.part]!.none),
          )
        else
          ShelfRow(
            key: ValueKey('${row.part.name} ${open.take(i).where((r) => r.part == row.part).length}'),
            part: row.part,
            clothes: [for (final id in row.ids) _byId[id]!],
            cuts: widget.cuts,
            at: row.at,
            height: _low[row.part] ?? min(unit * share(row.part), 260),
            onAt: still ? null : (at) => setState(() => _pick(row, at)),
          ),
    ];
  }

  Widget _below(List<ClothRow> chosen) {
    final type = Theme.of(context).textTheme;
    final ids = [for (final c in chosen) c.id];
    final match = matchFor(_matches, ids.toSet(), matchId: null, picked: const []);
    final told = widget.told.of(ids, widget.ask.occasion);
    final judged = Judged(chosen, match: match, told: told);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in [
          if (widget.ask.occasion == atOffice) ?officeText(chosen, widget.office),
          ?umbrellaText(chosen, rain: widget.ask.rain, occasion: widget.ask.occasion),
        ])
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(line, style: type.bodyLarge),
          ),
        if (judged.note case final note?) Padding(padding: const EdgeInsets.only(top: 10), child: note),
        if (told != null && judged.canKeep)
          Transform.translate(
            offset: const Offset(-12, 0),
            child: TextButton.icon(
              onPressed: _busy ? null : () => _keep(why: told.why, style: told.style),
              icon: Icon(Icons.bookmark_add_outlined, size: iconSize(context)),
              label: const Text('Behalten', semanticsLabel: 'Dieses Outfit behalten'),
            ),
          ),
        if (widget.ai case final ai? when judged.canAsk)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: CheckLine(
              // steht etwas anderes da, passt ein Satz von eben nicht mehr
              key: ValueKey(([...ids]..sort()).join(' ')),
              db: widget.db,
              kit: widget.kit,
              ai: ai,
              pieces: chosen,
              occasion: widget.ask.occasion,
              onAsking: (on) {
                if (mounted) setState(() => _asking = on);
              },
              onFound: (verdict) async {
                await widget.onJudged(verdict, match);
                if (mounted) setState(() {});
              },
            ),
          ),
      ],
    );
  }
}

// eine Art zum Durchwischen: das gewählte Teil in der Mitte, die Nachbarn blass daneben
class ShelfRow extends StatefulWidget {
  const ShelfRow({
    super.key,
    required this.part,
    required this.clothes,
    required this.cuts,
    required this.at,
    required this.height,
    required this.onAt,
  });

  final ClothPart part;
  final List<ClothRow> clothes;
  final CutOuts cuts;
  final int at;
  final double height;
  // null, solange gespeichert oder gefragt wird
  final ValueChanged<int>? onAt;

  @override
  State<ShelfRow> createState() => _ShelfRowState();
}

const _apart = 158.0;
// weiter gleitet eine Reihe nicht, den Rest überspringt sie
const _farthest = 3;

class _ShelfRowState extends State<ShelfRow> {
  PageController? _pages;
  late int _aim = widget.at;
  // jeder neue Weg löst den vorigen ab
  int _glides = 0;
  bool _gliding = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final part = min(1.0, _apart / MediaQuery.widthOf(context));
    if (_pages?.viewportFraction == part) return;
    final old = _pages;
    _pages = PageController(initialPage: _aim, viewportFraction: part);
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  @override
  void didUpdateWidget(ShelfRow old) {
    super.didUpdateWidget(old);
    if (widget.at != _aim) _glide(widget.at);
  }

  @override
  void dispose() {
    _pages!.dispose();
    super.dispose();
  }

  Future<void> _glide(int to) async {
    _aim = to;
    final pages = _pages!;
    final mine = ++_glides;
    _gliding = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      // mitten im Bauen darf die Reihe nicht melden, dass sie gesprungen ist
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || mine != _glides) return;
      pages.jumpToPage(to);
    } else {
      final way = to - pages.page!;
      if (way.abs() > _farthest) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || mine != _glides) return;
        pages.jumpToPage(to - _farthest * way.sign.toInt());
      }
      await pages.animateToPage(to, duration: const Duration(milliseconds: 220), curve: easeOutStrong);
    }
    if (!mounted || mine != _glides) return;
    _gliding = false;
    // unterwegs mit dem Finger angehalten
    _landed(pages.page!.round());
  }

  void _landed(int at) {
    if (_gliding || at == _aim) return;
    _aim = at;
    widget.onAt?.call(at);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final sides = sideInset(context);
    final words = shelfWords[widget.part]!;
    final clothes = widget.clothes;
    final (at, last) = (widget.at, clothes.length - 1);
    final onAt = widget.onAt;
    final back = onAt == null || at == 0 ? null : () => onAt(at - 1);
    final next = onAt == null || at == last ? null : () => onAt(at + 1);
    String said(int i) => '${clothes[i].name}, ${i + 1} von ${clothes.length}';
    final round = IconButton.styleFrom(
      backgroundColor: p.chip,
      disabledBackgroundColor: p.chip,
      fixedSize: const Size.square(36),
      minimumSize: const Size.square(36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.padded,
    );
    return Semantics(
      container: true,
      slider: true,
      label: words.name,
      value: said(at),
      increasedValue: next == null ? null : said(at + 1),
      decreasedValue: back == null ? null : said(at - 1),
      onIncrease: next,
      onDecrease: back,
      child: Column(
        children: [
          SizedBox(
            height: widget.height,
            child: Stack(
              children: [
                Positioned.fill(
                  child: ExcludeSemantics(
                    child: PageView.builder(
                      controller: _pages,
                      // der übernächste Nachbar ist dann schon geladen
                      allowImplicitScrolling: true,
                      physics: onAt == null ? const NeverScrollableScrollPhysics() : null,
                      itemCount: clothes.length,
                      onPageChanged: _landed,
                      itemBuilder: (_, i) => _piece(i),
                    ),
                  ),
                ),
                if (last > 0) ...[
                  Positioned(
                    left: 6 + sides.left,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: IconButton(
                        tooltip: words.back,
                        onPressed: back,
                        style: round,
                        icon: const Icon(Icons.chevron_left_rounded),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 6 + sides.right,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: IconButton(
                        tooltip: words.next,
                        onPressed: next,
                        style: round,
                        icon: const Icon(Icons.chevron_right_rounded),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding:
                const EdgeInsets.fromLTRB(16, 2, 16, 4) +
                EdgeInsets.symmetric(horizontal: max(sides.left, sides.right)),
            child: ExcludeSemantics(
              child: Text(
                clothes[at].name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.labelSmall!.copyWith(color: p.inkSoft, height: 1.45),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _piece(int i) => AnimatedBuilder(
    animation: _pages!,
    builder: (_, picture) {
      final pages = _pages!;
      final page = pages.hasClients && pages.position.haveDimensions ? pages.page! : _aim.toDouble();
      // nicht über Image.opacity, ein neuer Wert malt dort nicht neu
      return Opacity(opacity: 1 - 0.62 * min(1, (page - i).abs()), child: picture);
    },
    child: Center(
      child: SizedBox(
        // sonst wären Shorts und Schuhe breiter als das Hemd
        width: switch (widget.part) {
          ClothPart.shoes => 96,
          ClothPart.bottom => min(_apart - 8, widget.height * 0.75),
          _ => _apart - 8,
        },
        height: widget.height,
        child: ClothPicture(cloth: widget.clothes[i], cuts: widget.cuts, big: widget.height > 120),
      ),
    ),
  );
}
