import 'package:material_ui/material_ui.dart';

import '../../symbols.dart';
import '../../theme.dart';

// null heißt: kommt noch oder gibt es nicht
class Poster extends StatelessWidget {
  const Poster(this.image, {super.key, required this.width, required this.ground});

  final ImageProvider? image;
  final double width;
  // muss sich von der Fläche darunter abheben
  final Color ground;

  @override
  Widget build(BuildContext context) {
    final bare = ColoredBox(
      color: ground,
      child: Center(
        child: Symbol(Sym.screen, size: 40, ink: Palette.of(context).inkSoft, spark: ground),
      ),
    );
    return SizedBox(
      width: width,
      height: width * 1.5,
      child: switch (image) {
        null => bare,
        final image => ColoredBox(
          color: ground,
          child: Image(
            image: ResizeImage(image, width: (width * MediaQuery.devicePixelRatioOf(context)).round()),
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => bare,
          ),
        ),
      },
    );
  }
}
