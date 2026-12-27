import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../src/rust/api/hut.dart' show HutLight;
import '../../symbols.dart';
import '../../theme.dart';
import '../scene/turn_view.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show monthNames;
import '../today/track.dart' show TapPause;
import 'hut.dart';
import 'hut_colors.dart';
import 'hut_picture.dart';
import 'hut_sheets.dart';
import 'hut_space.dart';

class HutView extends StatefulWidget {
  const HutView({
    super.key,
    required this.hut,
    this.pictured,
    this.failed = false,
    required this.onRetry,
    required this.light,
    this.quiet = false,
    this.on = true,
    required this.onSwitch,
    required this.onChoose,
    required this.onName,
    this.raise = hutSpaceAside,
  });

  final HutStand? hut;
  final Set<HutPart>? pictured;
  final bool failed;
  final VoidCallback onRetry;
  final HutLight light;
  final bool quiet;
  final bool on;
  final ValueChanged<bool> onSwitch;
  final Future<void> Function(HutPart part) onChoose;
  final Future<void> Function(String? name) onName;
  final HutRaise raise;

  @override
  State<HutView> createState() => _HutViewState();
}

const _overlap = 44.0;
const _sheet = 20.0;
const _clear = 40.0;

enum _Bar { sky, plain, titled }

class _HutViewState extends State<HutView> with SingleTickerProviderStateMixin {
  final _title = GlobalKey();
  final _bar = ValueNotifier(_Bar.sky);
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final Turning _turning;
  // im Querformat hängt das Bild woanders, gebaut wird es deshalb nicht neu
  final _pictureKey = GlobalKey();
  var _drawn = true;

  @override
  void initState() {
    super.initState();
    // leicht gedreht sieht man Front und Giebel und damit, dass es sich drehen lässt
    _turning = Turning(
      vsync: this,
      eyeAt: hutEye,
      words: hutSeen,
      start: degrees(20),
      level: hutTilt,
      low: hutTilt,
      high: hutTilt,
    );
  }

  @override
  void dispose() {
    _turning.dispose();
    _bar.dispose();
    super.dispose();
  }

  bool _moved(ScrollMetrics m) {
    final title = _title.currentContext?.findRenderObject() as RenderBox?;
    if (title == null || !title.attached) return false;
    final line = MediaQuery.paddingOf(context).top + kToolbarHeight;
    _bar.value = title.localToGlobal(Offset(0, title.size.height)).dy <= line
        ? _Bar.titled
        : m.pixels > _clear
        ? _Bar.plain
        : _Bar.sky;
    return false;
  }

  Future<void> _choose(HutPart part) async {
    if (_taps.blocks(part.id)) return;
    try {
      await widget.onChoose(part);
    } catch (e) {
      logCause('Teil der Hütte nicht gewählt', e);
      _taps.free(part.id);
      if (mounted) snack(context, notSaved);
    }
  }

  void _surprise(HutStand hut) {
    final open = [
      for (final p in HutPart.values)
        if (p != hut.building && !hut.parts.contains(p)) p,
    ];
    _choose(open[math.Random().nextInt(open.length)]);
  }

  Future<void> _all(HutStand hut) async {
    final part = await showParts(context, hut);
    if (part != null && part != hut.building) await _choose(part);
  }

  @override
  Widget build(BuildContext context) {
    final side = sideInset(context);
    final hut = widget.hut;
    final wide = MediaQuery.widthOf(context) > 600;
    return Scaffold(
      body: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => n.depth == 0 && _moved(n.metrics),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) => n.depth == 0 && _moved(n.metrics),
          child: CustomScrollView(
            slivers: [
              PinnedHeaderSliver(child: _appBar(context, wide: wide)),
              SliverToBoxAdapter(
                child: wide
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16) + side,
                        child: ClipRRect(borderRadius: panelRadius, child: _picture()),
                      )
                    : _head(context),
              ),
              SliverPadding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16) +
                    EdgeInsets.only(top: wide ? 16 : 0, bottom: 24 + MediaQuery.paddingOf(context).bottom) +
                    side,
                sliver: SliverList.list(
                  children: [
                    _name(context),
                    if (hut != null) ...[const SizedBox(height: 4), _turn()],
                    SizedBox(height: hut == null ? 16 : 8),
                    if (hut == null && widget.failed) LoadFailed(onRetry: widget.onRetry),
                    if (hut != null && !widget.on)
                      AreaRow(name: hutHeading, off: hutOff, on: false, onChanged: widget.onSwitch),
                    if (hut != null && widget.on) ..._cards(context, hut),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _appBar(BuildContext context, {required bool wide}) {
    final p = Palette.of(context);
    final onSky = widget.light.night ? Palette.dark.ink : Palette.light.ink;
    return ValueListenableBuilder(
      valueListenable: _bar,
      builder: (context, bar, _) => TweenAnimationBuilder(
        tween: Tween(end: wide || bar != _Bar.sky ? 1.0 : 0.0),
        duration: Duration(milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 150),
        curve: easeOutStrong,
        builder: (context, past, _) => AppBar(
          backgroundColor: p.ground.withValues(alpha: past),
          foregroundColor: Color.lerp(onSky, p.ink, past),
          systemOverlayStyle: past < 0.5 ? barsFor(widget.light.night ? Brightness.dark : Brightness.light) : null,
          leading: Navigator.canPop(context) && ModalRoute.of(context)?.isFirst == false ? const BackButton() : null,
          automaticallyImplyLeading: false,
          title: bar == _Bar.titled ? ExcludeSemantics(child: Text(widget.hut?.name ?? hutHeading)) : null,
        ),
      ),
    );
  }

  Widget _picture() => switch (widget.hut) {
    null => AspectRatio(
      aspectRatio: 4 / 3,
      child: ColoredBox(color: skyOf(widget.light.season, night: widget.light.night)),
    ),
    final hut => HutPicture(
      HutScene(
        parts: widget.pictured ?? hut.parts,
        season: widget.light.season,
        night: widget.light.night,
        lit: widget.quiet,
      ),
      key: _pictureKey,
      turning: _turning,
      onDrawn: (drawn) => drawn == _drawn ? null : setState(() => _drawn = drawn),
      raise: widget.raise,
    ),
  };

  Widget _turn() => _drawn
      ? _flush(TurnButtons(_turning))
      : const SoftNote('Das Bild lässt sich gerade nicht zeichnen. An deiner Hütte fehlt nichts.');

  Widget _head(BuildContext context) {
    final bar = MediaQuery.paddingOf(context).top + kToolbarHeight;
    return SizedBox(
      height: MediaQuery.widthOf(context) * 3 / 4 - _overlap,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: -bar,
            left: 0,
            right: 0,
            bottom: _sheet,
            child: ColoredBox(color: skyOf(widget.light.season, night: widget.light.night)),
          ),
          Positioned(top: -_overlap, left: 0, right: 0, child: _picture()),
          Positioned(
            left: 0,
            right: 0,
            bottom: -1,
            height: _sheet + 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Palette.of(context).ground,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(_sheet)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _name(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final hut = widget.hut;
    final name = hut?.name ?? hutHeading;
    final title = Text(
      name,
      style: roomForSymbol(context) ? type.displaySmall!.copyWith(fontSize: 34) : type.headlineSmall,
    );
    return Padding(
      key: _title,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: name.contains(' ') ? title : FittedBox(fit: BoxFit.scaleDown, child: title),
          ),
          if (hut != null) ...[
            const SizedBox(height: 4),
            Text(
              !widget.on
                  ? 'Aus'
                  : widget.quiet
                  ? 'Heute ist es ruhig hier. Im Fenster brennt Licht.'
                  : hut.done.isEmpty
                  ? '$bareHut.'
                  : '${hut.done.last.$1.article} ${hut.done.last.$1.there}.',
              style: type.titleMedium!.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _cards(BuildContext context, HutStand hut) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final rename = TextButton.icon(
      onPressed: () => showHutName(context, hut.name, widget.onName),
      icon: Icon(Icons.edit_rounded, size: iconSize(context)),
      label: Text(hut.name == null ? 'Hütte benennen' : 'Namen ändern'),
    );
    return [
      if (hut.whole)
        const SoftNote('Alles steht. Neues kommt mit einem Update.')
      else
        SectionCard(
          heading: 'Wird gerade gebaut',
          children: [Semantics(liveRegion: true, child: Text(buildingLine(hut), style: type.bodyLarge))],
        ),
      if (hut.next.isNotEmpty)
        SectionCard(
          heading: 'Lieber etwas anderes?',
          children: [
            Text(switchNote, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final part in hut.next)
                  OutlinedButton.icon(
                    onPressed: () => _choose(part),
                    icon: Symbol(part.sym, size: iconSize(context, 24), ink: p.ink, spark: apricot),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(part.label, semanticsLabel: part.buildNow),
                    ),
                  ),
              ],
            ),
            if (hut.next.length > 1)
              _flush(
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: () => _all(hut),
                      icon: Icon(Icons.format_list_bulleted_rounded, size: iconSize(context)),
                      label: const Text('Alle Teile'),
                    ),
                    TextButton.icon(
                      onPressed: () => _surprise(hut),
                      icon: Icon(Icons.shuffle_rounded, size: iconSize(context)),
                      label: const Text('Such du aus'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      if (hut.done.isEmpty)
        Align(alignment: Alignment.centerLeft, child: rename)
      else
        SectionCard(
          heading: 'Schon da',
          children: [
            for (final (part, on) in hut.done.reversed)
              MergeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(part.label, style: type.titleMedium),
                    Text('${monthNames[on.month - 1]} ${on.year}', style: type.bodySmall!.copyWith(color: p.inkSoft)),
                  ],
                ),
              ),
            _flush(Align(alignment: Alignment.centerLeft, child: rename)),
          ],
        ),
    ];
  }

  Widget _flush(Widget buttons) =>
      Transform.translate(offset: Offset(roomForSymbol(context) ? -12 : -8, 0), child: buttons);
}
