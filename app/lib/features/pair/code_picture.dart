import 'package:barcode/barcode.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme.dart';

const _least = 240.0;
const _most = 320.0;

// auch im Dunkeln schwarz auf weiß, manche Kameras lesen es umgekehrt nicht
class CodePicture extends StatelessWidget {
  const CodePicture(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: 'Der Code zum Scannen',
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: _least, maxWidth: _most),
        child: AspectRatio(
          aspectRatio: 1,
          child: DecoratedBox(
            decoration: const BoxDecoration(color: Colors.white, borderRadius: cardRadius),
            child: Padding(
              // vier Kästchen Rand gehören zum Code
              padding: const EdgeInsets.all(24),
              child: CustomPaint(painter: _Code(text)),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Code extends CustomPainter {
  _Code(this.text);

  final String text;

  @override
  void paint(Canvas canvas, Size size) {
    final black = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (final bar in Barcode.qrCode().make(text, width: size.width, height: size.height)) {
      if (bar is BarcodeBar && bar.black) {
        canvas.drawRect(Rect.fromLTWH(bar.left, bar.top, bar.width, bar.height), black);
      }
    }
  }

  @override
  bool shouldRepaint(_Code old) => old.text != text;
}
