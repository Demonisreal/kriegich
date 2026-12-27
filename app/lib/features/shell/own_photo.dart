import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../symbols.dart';
import '../../theme.dart';

// steht immer neben dem Namen und ist nie ein Knopf; ohne Foto oder ohne Datei das Symbol
class OwnPhoto extends StatelessWidget {
  const OwnPhoto({
    super.key,
    required this.dir,
    required this.path,
    required this.sym,
    this.size = 56,
    this.whole = false,
  });

  final Directory? dir;
  final String? path;
  final Sym sym;
  final double size;
  // das ganze Foto im Format der Kamera statt eines Quadrats
  final bool whole;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final drawn = Center(
      child: Symbol(sym, size: (size * 0.6).roundToDouble(), ink: p.ink, spark: apricot),
    );
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: coverRadius,
        child: ColoredBox(
          color: p.ground,
          child: SizedBox(
            width: size,
            height: whole && path != null ? size * 4 / 3 : size,
            child: switch ((dir, path)) {
              (final dir?, final path?) => Image.file(
                File('${dir.path}/$path'),
                fit: whole ? BoxFit.contain : BoxFit.cover,
                // klein geladen, sonst liegen zwanzig Fotos in voller Größe im Speicher
                cacheWidth: (size * MediaQuery.devicePixelRatioOf(context) * 1.5).round(),
                errorBuilder: (_, _, _) => drawn,
              ),
              _ => drawn,
            },
          ),
        ),
      ),
    );
  }
}

// so hoch, wie das Foto ist, damit man ein Blatt lesen kann
class WholePhoto extends StatelessWidget {
  const WholePhoto({
    super.key,
    required this.dir,
    required this.path,
    required this.label,
    required this.gone,
    this.zoomed = false,
  });

  final Directory? dir;
  final String path;
  final String label;
  // steht da, wenn die Datei fehlt
  final String gone;
  // lädt das Foto in voller Größe, sonst wird es beim Vergrößern unscharf
  final bool zoomed;

  @override
  Widget build(BuildContext context) {
    final missing = Text(
      gone,
      style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
    );
    if (dir == null) return missing;
    return Image.file(
      File('${dir!.path}/$path'),
      width: double.infinity,
      fit: BoxFit.fitWidth,
      semanticLabel: label,
      cacheWidth: zoomed ? null : (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context)).round(),
      frameBuilder: (_, shown, _, _) => ClipRRect(borderRadius: coverRadius, child: shown),
      errorBuilder: (_, _, _) => missing,
    );
  }
}
