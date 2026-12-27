import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// BILDER=<Ordner> flutter test … legt jeden Zustand als Bild ab
final pictures = Platform.environment['BILDER'];

final pictureFrame = GlobalKey();

// ohne Bilder nur auf Wunsch, die Ersatzschrift der Tests ist viel breiter
Future<void> loadFonts({bool always = false}) async {
  if (pictures == null && !always) return;
  final figtree = FontLoader('Figtree');
  for (final cut in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    figtree.addFont(rootBundle.load('assets/fonts/Figtree-$cut.ttf'));
  }
  await figtree.load();
  final root = Platform.environment['FLUTTER_ROOT'];
  final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}

Future<void> takePicture(WidgetTester tester, String name) async {
  if (pictures == null) return;
  await tester.runAsync(() async {
    final box = pictureFrame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final png = await (await box.toImage(pixelRatio: 1.5)).toByteData(format: ui.ImageByteFormat.png);
    File('$pictures/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(png!.buffer.asUint8List());
  });
}
