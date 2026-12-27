import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import 'photos.dart';

// Seite eines Bereichs: Foto über die volle Breite, Titel darauf, darunter der Inhalt auf rundem Blatt
class SectionPage extends StatefulWidget {
  const SectionPage({
    super.key,
    required this.title,
    required this.photo,
    this.line,
    this.widest,
    this.inset = 16,
    required this.children,
  });

  final String title;
  // Eintrag aus `headPages`
  final String photo;
  // Stand in einem Satz, null solange noch geladen wird
  final String? line;
  // längste Fassung einer Zeile, die sich von selbst ändert
  final String? widest;
  // 0 für Zeilen, die bis an den Rand tippbar sind
  final double inset;
  final List<Widget> children;

  @override
  State<SectionPage> createState() => _SectionPageState();
}

class _SectionPageState extends State<SectionPage> {
  final _head = GlobalKey();
  // sobald der Titel hinter die Leiste gerutscht ist
  final _past = ValueNotifier(false);
  final _scrolled = ValueNotifier(0.0);

  @override
  void dispose() {
    _past.dispose();
    _scrolled.dispose();
    super.dispose();
  }

  bool _moved(ScrollMetrics m) {
    // der Kopf beginnt schon unter der Leiste
    final end = _head.currentContext!.size!.height - _sheet;
    _scrolled.value = m.pixels.clamp(0.0, end);
    _past.value = m.pixels >= end;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final side = sideInset(context);
    return Scaffold(
      body: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => n.depth == 0 && _moved(n.metrics),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) => n.depth == 0 && _moved(n.metrics),
          child: CustomScrollView(
            slivers: [
              // angeheftet statt darübergelegt: so rollt nichts, was TalkBack ansteuert, unter die Leiste
              PinnedHeaderSliver(
                child: ValueListenableBuilder(
                  valueListenable: _past,
                  // nach Zeit statt nach Weg: eine kurze Seite endete sonst mitten im Überblenden
                  builder: (context, over, _) => TweenAnimationBuilder(
                    tween: Tween(end: over ? 1.0 : 0.0),
                    duration: Duration(milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 150),
                    curve: easeOutStrong,
                    builder: (context, past, _) => AppBar(
                      backgroundColor: p.ground.withValues(alpha: past),
                      foregroundColor: Color.lerp(Colors.white, p.ink, past),
                      // über dem Foto stehen Uhr und Akku in Weiß
                      systemOverlayStyle: past < 0.5 ? barsFor(Brightness.dark) : null,
                      leading: Navigator.canPop(context) && ModalRoute.of(context)?.isFirst == false
                          ? const BackButton()
                          : null,
                      automaticallyImplyLeading: false,
                      title: past < 1 ? null : ExcludeSemantics(child: Text(widget.title)),
                    ),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: _Head(
                  key: _head,
                  title: widget.title,
                  photo: widget.photo,
                  line: widget.line,
                  widest: widget.widest,
                  scrolled: _scrolled,
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom),
                sliver: SliverList.list(
                  children: [
                    for (final child in widget.children)
                      Padding(
                        // sonst verliert eine Zeile ihren Zustand, sobald darüber eine dazukommt
                        key: child.key,
                        padding: EdgeInsets.symmetric(horizontal: widget.inset) + side,
                        child: child,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const _sheet = 20.0;

class _Head extends StatelessWidget {
  const _Head({
    super.key,
    required this.title,
    required this.photo,
    required this.line,
    required this.widest,
    required this.scrolled,
  });

  final String title;
  final String photo;
  final String? line;
  final String? widest;
  final ValueNotifier<double> scrolled;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    // das Foto reicht hinter der durchsichtigen Leiste bis an den oberen Rand
    final bar = MediaQuery.paddingOf(context).top + kToolbarHeight;
    // mit großer Schrift reicht der Titel bis in die helle Mitte des Fotos
    final grown = (MediaQuery.textScalerOf(context).scale(34) / 34 - 1) / 0.3;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: -bar,
          left: 0,
          right: 0,
          // endet unter dem Blatt, sonst blitzt an dessen Unterkante das Foto durch
          bottom: 1,
          child: Image.asset(
            headPhoto(photo, DateTime.now()),
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF3B4A52)),
          ),
        ),
        Positioned(
          top: -bar,
          left: 0,
          right: 0,
          bottom: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  const Color(0x73000000),
                  Color.lerp(const Color(0x40000000), const Color(0x73000000), grown.clamp(0, 1))!,
                  // ab hier steht der Titel, auch auf Wolken und Schnee
                  const Color(0x7A000000),
                  const Color(0xB8000000),
                ],
                stops: const [0, 0.3, 0.5, 1],
              ),
            ),
          ),
        ),
        ValueListenableBuilder(
          valueListenable: scrolled,
          // sonst stünde der Titel beim Scrollen unter dem Zurück-Pfeil
          builder: (context, gone, text) => ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (box) => ui.Gradient.linear(Offset(0, gone), Offset(0, gone + gone.clamp(0.1, 20)), const [
              Colors.transparent,
              Colors.white,
            ]),
            child: text,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: 196 - kToolbarHeight, minWidth: double.infinity),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, _sheet + 14) + sideInset(context),
              child: Align(
                alignment: Alignment.bottomLeft,
                heightFactor: 1,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      // bei 200 % Schrift bräche „Aktivitäten“ sonst mitten im Wort
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(title, style: type.displaySmall!.copyWith(fontSize: 34, color: Colors.white)),
                      ),
                    ),
                    if (line case final line?) ...[
                      const SizedBox(height: 4),
                      SteadyText(
                        line,
                        widest: widest,
                        style: type.titleMedium!.copyWith(fontWeight: FontWeight.w600, color: Colors.white),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: _sheet,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: p.ground,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(_sheet)),
            ),
          ),
        ),
      ],
    );
  }
}

// hält so viel Platz frei, wie widest braucht, damit darunter nichts rutscht
class SteadyText extends StatelessWidget {
  const SteadyText(this.text, {super.key, this.widest, required this.style});

  final String text;
  final String? widest;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      if (widest case final widest?)
        Visibility(
          visible: false,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: Text(widest, style: style),
        ),
      Text(text, style: style),
    ],
  );
}

const panelRadius = BorderRadius.all(Radius.circular(18));

// eine Karte je Sache; due ist der Ton für das, was heute ansteht
class Panel extends StatelessWidget {
  const Panel({
    super.key,
    this.due = false,
    this.onTap,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 12, 14),
    required this.child,
  });

  final bool due;
  final VoidCallback? onTap;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final inside = Padding(padding: padding, child: child);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: due ? p.player : p.chip,
        borderRadius: panelRadius,
        clipBehavior: Clip.antiAlias,
        // graue Knöpfe und Pillen verschwänden auf der grauen Karte
        child: OutlinedButtonTheme(
          data: OutlinedButtonThemeData(
            style: Theme.of(context).outlinedButtonTheme.style!
                .copyWith(backgroundColor: WidgetStatePropertyAll(p.ground)),
          ),
          child: ChipTheme(
            data: ChipTheme.of(context).copyWith(backgroundColor: p.ground),
            child: InputDecorationTheme(
              data: Theme.of(context).inputDecorationTheme.copyWith(fillColor: p.ground),
              child: onTap == null ? inside : InkWell(onTap: onTap, child: inside),
            ),
          ),
        ),
      ),
    );
  }
}
