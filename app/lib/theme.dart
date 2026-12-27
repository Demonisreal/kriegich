import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'data/db.dart';
import 'symbols.dart';

// weißer bzw. fast schwarzer Grund, Farbe kommt nur über die Cover der Bereiche
const apricot = Color(0xFFFF8A4C);
const onCover = Color(0xFF1A0E06);

const areaColors = {
  Area.haushalt: apricot,
  Area.essen: Color(0xFFFFC94D),
  Area.koerper: Color(0xFF6FD3A8),
  Area.kontakt: Color(0xFF7FB3FF),
  Area.sonstiges: Color(0xFFC9C3D9),
};

// damit der Bereich nicht nur an der Farbe hängt
const areaSyms = {
  Area.haushalt: Sym.house,
  Area.essen: Sym.cutlery,
  Area.koerper: Sym.body,
  Area.kontakt: Sym.people,
  Area.sonstiges: Sym.dots,
};

class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.ground,
    required this.ink,
    required this.inkSoft,
    required this.chip,
    required this.line,
    required this.ring,
    required this.pill,
    required this.onPill,
    required this.player,
    required this.playerSoft,
    required this.now,
    required this.over,
    required this.seg,
    required this.segOn,
  });

  final Color ground;
  final Color ink;
  final Color inkSoft;
  final Color chip;
  final Color line;
  // leerer Haken, braucht 3:1 zum Grund
  final Color ring;
  final Color pill;
  final Color onPill;
  final Color player;
  // grau auf Apricot-hell kommt nur auf 4,4:1, darum aus dem Farbton gezogen
  final Color playerSoft;
  final Color now;
  // nur das überschrittene Kalorienziel, sonst gibt es kein Rot
  final Color over;
  final Color seg;
  final Color segOn;

  static const light = Palette(
    ground: Colors.white,
    ink: Color(0xFF16161A),
    inkSoft: Color(0xFF6A6A72),
    chip: Color(0xFFF1F1F4),
    line: Color(0xFFEEEEF1),
    ring: Color(0xFF84848C),
    pill: Color(0xFF16161A),
    onPill: Colors.white,
    player: Color(0xFFFFE3D2),
    playerSoft: Color(0xFF80533A),
    // #C4561A schafft auf Weiß nur 4,47:1
    now: Color(0xFFC2551A),
    over: Color(0xFFBE1230),
    seg: Color(0x2E1A0E06),
    segOn: onCover,
  );

  static const dark = Palette(
    ground: Color(0xFF121214),
    ink: Color(0xFFF2F2F4),
    inkSoft: Color(0xFFA0A0AA),
    chip: Color(0xFF222227),
    line: Color(0xFF232328),
    ring: Color(0xFF72727C),
    pill: Color(0xFFF2F2F4),
    onPill: Color(0xFF121214),
    player: Color(0xFF3A2418),
    playerSoft: Color(0xFFD9B8A4),
    now: Color(0xFFFF9D66),
    over: Color(0xFFFF7B85),
    seg: Color(0x38FFDCC8),
    segOn: Color(0xFFFFD9C2),
  );

  static Palette of(BuildContext context) => Theme.of(context).extension<Palette>()!;

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) {
    if (other == null) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return Palette(
      ground: mix(ground, other.ground),
      ink: mix(ink, other.ink),
      inkSoft: mix(inkSoft, other.inkSoft),
      chip: mix(chip, other.chip),
      line: mix(line, other.line),
      ring: mix(ring, other.ring),
      pill: mix(pill, other.pill),
      onPill: mix(onPill, other.onPill),
      player: mix(player, other.player),
      playerSoft: mix(playerSoft, other.playerSoft),
      now: mix(now, other.now),
      over: mix(over, other.over),
      seg: mix(seg, other.seg),
      segOn: mix(segOn, other.segOn),
    );
  }
}

const coverRadius = BorderRadius.all(Radius.circular(10));
// kräftiges ease-out, die eingebauten Kurven kommen zu spät in Fahrt
const easeOutStrong = Cubic(0.23, 1, 0.32, 1);
const cardRadius = BorderRadius.all(Radius.circular(14));

// Uhrzeit auf dem Klingel-Bildschirm, wirkt wie ein Cover und skaliert deshalb nicht mit
const ringTime = TextStyle(
  fontFamily: 'Figtree',
  fontSize: 64,
  fontWeight: FontWeight.w800,
  height: 1,
  letterSpacing: -1,
  fontFeatures: [FontFeature.tabularFigures()],
);

TextTheme _type(Color ink) {
  // Familie hier setzen, ThemeData.fontFamily erreicht die Knopf- und Chip-Stile nicht
  TextStyle s(double size, FontWeight w, {double spacing = 0, double height = 1.35}) => TextStyle(
    fontFamily: 'Figtree',
    fontSize: size,
    fontWeight: w,
    color: ink,
    letterSpacing: spacing,
    height: height,
  );
  return TextTheme(
    displaySmall: s(30, FontWeight.w800, spacing: -0.6, height: 1.1),
    headlineSmall: s(22, FontWeight.w800, spacing: -0.3, height: 1.2),
    titleLarge: s(22, FontWeight.w800, spacing: -0.3, height: 1.2),
    titleMedium: s(16, FontWeight.w700),
    // nur die drei Zeilen im Kopf
    titleSmall: s(14, FontWeight.w600, height: 1.5),
    bodyLarge: s(16, FontWeight.w500, height: 1.45),
    bodyMedium: s(16, FontWeight.w500, height: 1.45),
    bodySmall: s(13, FontWeight.w500),
    labelLarge: s(16, FontWeight.w700),
    labelMedium: s(13, FontWeight.w700, spacing: 0.2),
    labelSmall: s(13, FontWeight.w600),
  );
}

// Inhalt höchstens 600 breit und mittig, im Querformat nie unter Kamera oder Leiste
EdgeInsets sideInset(BuildContext context) {
  final pad = MediaQuery.paddingOf(context);
  final extra = math.max(0.0, (MediaQuery.sizeOf(context).width - pad.horizontal - 600) / 2);
  return EdgeInsets.only(left: pad.left + extra, right: pad.right + extra);
}

// Symbole auf Knöpfen und Chips wachsen mit der Schrift daneben
double iconSize(BuildContext context, [double size = 20]) => MediaQuery.textScalerOf(context).scale(size);

// Breiten nie direkt skalieren: ab Android 14 wächst kleine Schrift, große Zahlen bleiben stehen
double withText(BuildContext context, double width) => width * MediaQuery.textScalerOf(context).scale(16) / 16;

AnimationStyle? modalMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null;

// nach dem Speichern: liegt inzwischen etwas darüber oder geht es schon zu, träfe pop das Falsche
void closeRoute<T>(BuildContext context, [T? answer]) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  route.isCurrent ? Navigator.pop<T>(context, answer) : Navigator.removeRoute(context, route, answer);
}

// mit TalkBack bleibt sie, bis Mika sie schließt; ohne persist bliebe jede mit Aktion ewig stehen
const notSaved = 'Das hat nicht geklappt. Tipp noch mal.';

bool _besideAction(BuildContext context, String text, String word, {required bool closeIcon}) {
  final theme = Theme.of(context);
  double wide(String words, TextStyle? style) {
    final line = TextPainter(
      text: TextSpan(text: words, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = line.width;
    line.dispose();
    return width;
  }

  // Abstände der SnackBar: 30 außen, 16 vor dem Text, 48 um das Wort, 51 fürs Kreuz
  final free = MediaQuery.widthOf(context) - MediaQuery.paddingOf(context).horizontal - 94 - (closeIcon ? 51 : 0);
  return wide(text, theme.snackBarTheme.contentTextStyle) + wide(word, theme.textTheme.labelLarge) <= free;
}

// kept läuft, wenn die Leiste geht, ohne dass jemand auf undo getippt hat
void snack(
  BuildContext context,
  String text, {
  VoidCallback? undo,
  VoidCallback? kept,
  String word = 'Rückgängig',
  int lines = 3,
  Duration stay = const Duration(seconds: 4),
}) {
  final talkBack = MediaQuery.accessibleNavigationOf(context);
  final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
  final bar = messenger.showSnackBar(
    SnackBar(
      content: Text(text, maxLines: lines, overflow: TextOverflow.ellipsis),
      duration: stay,
      persist: talkBack,
      showCloseIcon: talkBack,
      // ohne eigene Schwelle entscheidet Flutter nur nach der Breite von „Rückgängig“
      actionOverflowThreshold: undo == null
          ? null
          : _besideAction(context, text, word, closeIcon: talkBack)
          ? 1
          : 0,
      action: undo == null ? null : SnackBarAction(label: word, onPressed: undo),
    ),
  );
  if (kept != null) bar.closed.then((why) => why == SnackBarClosedReason.action ? null : kept()).ignore();
}

// die Presets .dark/.light färben die Navigationsleiste schwarz
SystemUiOverlayStyle barsFor(Brightness brightness) {
  final icons = brightness == Brightness.dark ? Brightness.light : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarBrightness: brightness,
    statusBarIconBrightness: icons,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: icons,
  );
}

class _Fade extends PageTransitionsBuilder {
  const _Fade();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 150);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(
    opacity: animation.drive(CurveTween(curve: easeOutStrong)),
    child: child,
  );
}

ThemeMode themeModeOf(Look look) => switch (look) {
  Look.system => ThemeMode.system,
  Look.light => ThemeMode.light,
  Look.dark => ThemeMode.dark,
};

// still: Bewegung ist im System ausgeschaltet, Seiten blenden dann nur über
ThemeData buildTheme(Brightness brightness, {bool still = false}) {
  final p = brightness == Brightness.light ? Palette.light : Palette.dark;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: p.pill,
    onPrimary: p.onPill,
    secondary: apricot,
    onSecondary: onCover,
    // kein Rot in der App, Fehler bekommen den Ton der nächsten Aufgabe
    error: p.now,
    onError: p.ground,
    surface: p.ground,
    onSurface: p.ink,
    onSurfaceVariant: p.inkSoft,
    outline: p.ring,
    outlineVariant: p.line,
    surfaceContainerLowest: p.ground,
    surfaceContainerLow: p.ground,
    surfaceContainer: p.ground,
    surfaceContainerHigh: p.chip,
    surfaceContainerHighest: p.chip,
    inverseSurface: p.ink,
    onInverseSurface: p.ground,
  );
  final type = _type(p.ink);
  const pillShape = StadiumBorder();
  // Material blasst deaktivierte Schalter auf Android nicht selbst ab, sie sähen sonst bedienbar aus
  Color off(Set<WidgetState> s, Color c) => s.contains(WidgetState.disabled) ? c.withValues(alpha: 0.38) : c;

  return ThemeData(
    colorScheme: scheme,
    fontFamily: 'Figtree',
    scaffoldBackgroundColor: p.ground,
    textTheme: type,
    extensions: [p],
    splashFactory: InkRipple.splashFactory,
    pageTransitionsTheme: still ? const PageTransitionsTheme(builders: {TargetPlatform.android: _Fade()}) : null,
    appBarTheme: AppBarTheme(
      backgroundColor: p.ground,
      foregroundColor: p.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: type.titleLarge,
      systemOverlayStyle: barsFor(brightness),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.pill,
        foregroundColor: p.onPill,
        disabledBackgroundColor: p.chip,
        disabledForegroundColor: p.inkSoft,
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        shape: pillShape,
        textStyle: type.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: p.chip,
        foregroundColor: p.ink,
        side: BorderSide.none,
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        shape: pillShape,
        textStyle: type.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.ink,
        minimumSize: const Size(48, 48),
        shape: pillShape,
        textStyle: type.labelLarge,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: p.ink, minimumSize: const Size(48, 48)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.chip,
      selectedColor: p.pill,
      disabledColor: p.chip,
      checkmarkColor: p.onPill,
      showCheckmark: false,
      labelStyle: type.labelSmall!.copyWith(
        fontWeight: FontWeight.w700,
        color: WidgetStateColor.resolveWith((s) => s.contains(WidgetState.selected) ? p.onPill : p.ink),
      ),
      side: BorderSide.none,
      shape: pillShape,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        backgroundColor: p.chip,
        foregroundColor: p.ink,
        selectedBackgroundColor: p.pill,
        selectedForegroundColor: p.onPill,
        side: BorderSide.none,
        minimumSize: const Size(48, 48),
        textStyle: type.labelLarge,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateColor.resolveWith((s) => off(s, s.contains(WidgetState.selected) ? p.ground : p.ring)),
      trackColor: WidgetStateColor.resolveWith((s) => off(s, s.contains(WidgetState.selected) ? p.ink : p.chip)),
      trackOutlineColor: WidgetStateColor.resolveWith((s) => off(s, s.contains(WidgetState.selected) ? p.ink : p.ring)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.chip,
      hintStyle: type.bodyLarge!.copyWith(color: p.inkSoft),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(12)),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        borderSide: BorderSide(color: p.ink, width: 2),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: p.ink,
      contentTextStyle: type.bodyMedium!.copyWith(color: p.ground),
      actionTextColor: p.ground,
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: cardRadius),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.ground,
      modalBackgroundColor: p.ground,
      dragHandleColor: p.ring,
      elevation: 0,
      modalElevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.ground,
      elevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20))),
      titleTextStyle: type.headlineSmall,
      contentTextStyle: type.bodyLarge!.copyWith(color: p.inkSoft),
    ),
    dividerTheme: DividerThemeData(color: p.line, thickness: 1, space: 1),
  );
}

class Heading extends StatelessWidget {
  const Heading(this.text, {super.key, this.padding = const EdgeInsets.only(top: 20, bottom: 8)});

  final String text;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Semantics(
        header: true,
        child: Text(text, style: Theme.of(context).textTheme.labelMedium!.copyWith(color: Palette.of(context).inkSoft)),
      ),
    );
  }
}
