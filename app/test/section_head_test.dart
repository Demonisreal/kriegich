import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show ByteData, CachingAssetBundle, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/shell/photos.dart';
import 'package:schritt/features/shell/section_page.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

class _Only extends CachingAssetBundle {
  _Only(this.photo);

  final String photo;

  @override
  Future<ByteData> load(String key) => rootBundle.load(key.startsWith('assets/heads/') ? photo : key);
}

void main() {
  setUpAll(loadFonts);

  // sonst hängt es vom Datum ab, welches Foto geprüft wird
  testWidgets('Titel und Zeile sind auf jedem Seitenkopf lesbar', (tester) async {
    tester.view
      ..physicalSize = const Size(360, 780)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Leerzeichen: gemessen wird nur, was hinter dem Text liegt
    final (title, line) = ('\u00a0' * 20, '\u00a0' * 40);
    for (var n = 1; n <= headPhotos; n++) {
      final photo = 'assets/heads/${'$n'.padLeft(2, '0')}.webp';
      await tester.pumpWidget(
        DefaultAssetBundle(
          bundle: _Only(photo),
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
            home: SectionPage(key: ValueKey(n), title: title, photo: 'schlaf', line: line, children: const []),
          ),
        ),
      );
      final shown = tester.element(find.byType(Image).first);
      await tester.runAsync(() => precacheImage((shown.widget as Image).image, shown));
      await tester.pump();
      final rgba = (await tester.runAsync(() async {
        final box = pictureFrame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final shot = await box.toImage();
        return (await shot.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      }))!;
      double contrast(String text) {
        final at = tester.getRect(find.text(text));
        final light = <double>[
          for (var y = at.top.ceil(); y < at.bottom; y++)
            for (var x = 20; x < math.min(at.right, 340); x++)
              Color.fromARGB(
                255,
                rgba.getUint8((y * 360 + x) * 4),
                rgba.getUint8((y * 360 + x) * 4 + 1),
                rgba.getUint8((y * 360 + x) * 4 + 2),
              ).computeLuminance(),
        ]..sort();
        // einzelne helle Punkte stören beim Lesen nicht
        return 1.05 / (light[(light.length * .99).floor()] + .05);
      }

      expect(contrast(title), greaterThanOrEqualTo(3), reason: '$photo, Titel');
      expect(contrast(line), greaterThanOrEqualTo(4.5), reason: '$photo, Zeile');
    }
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('beim Scrollen steht kein Titel unter dem Zurück-Pfeil, Schrift ${scale * 100}', (tester) async {
      tester.view
        ..physicalSize = const Size(360, 780)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: const Size(360, 780), textScaler: TextScaler.linear(scale)),
          child: MaterialApp(
            navigatorKey: nav,
            theme: buildTheme(Brightness.dark),
            builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
            home: const Scaffold(),
          ),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const SectionPage(
            title: 'Schlaf',
            photo: 'sleep',
            line: 'Nacht zum Donnerstag, 24. Dezember',
            children: [SizedBox(height: 1500)],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      for (var far = 0.0; far <= 130; far += 10) {
        scroll.jumpTo(far);
        await tester.pump();
        if (far % 40 == 0) await takePicture(tester, 'kopf-${scale.round()}-${far.round()}');
        final bright = (await tester.runAsync(() async {
          final box = pictureFrame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final shot = await box.toImage();
          final rgba = (await shot.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          var n = 0;
          // rechts vom Pfeil, bis zur Unterkante der Leiste
          for (var y = 0; y < kToolbarHeight; y++) {
            for (var x = 60; x < 360; x++) {
              if (rgba.getUint8((y * shot.width + x) * 4) > 200) n++;
            }
          }
          return n;
        }))!;
        final shown = find.descendant(of: find.byType(AppBar), matching: find.text('Schlaf')).evaluate().isNotEmpty;
        if (!shown) expect(bright, 0, reason: 'bei $far gescrollt');
      }
    });
  }

  testWidgets('das Blatt deckt nichts vom Inhalt zu, darüber blitzt kein Foto durch', (tester) async {
    addTearDown(tester.view.reset);
    const red = Color(0xFFFF0000);
    final first = find.byWidgetPredicate((w) => w is ColoredBox && w.color == red);
    for (final dpr in [1.0, 2.0, 2.625, 3.0]) {
      tester.view
        ..physicalSize = Size(360 * dpr, 780 * dpr)
        ..devicePixelRatio = dpr;
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(dpr),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
          home: const SectionPage(
            title: 'Haushalt',
            photo: 'haushalt',
            line: '2 Räume',
            inset: 0,
            children: [
              ColoredBox(color: red, child: SizedBox(height: 100)),
              SizedBox(height: 1500),
            ],
          ),
        ),
      );
      final photo = find.byType(Image);
      await tester.runAsync(() => precacheImage(tester.widget<Image>(photo).image, tester.element(photo)));
      await tester.pumpAndSettle();
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      for (final far in [0.0, 0.3, 7.5, 20.7]) {
        scroll.jumpTo(far);
        await tester.pump();
        final edge = tester.getTopLeft(first).dy * dpr;
        final (above, within) = (await tester.runAsync(() async {
          final box = pictureFrame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final shot = await box.toImage(pixelRatio: dpr);
          final rgba = (await shot.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          // Rot und Grün in der Mitte, Weiß ist (255, 255), der Inhalt (255, 0)
          (int, int) at(int y) {
            final i = (y * shot.width + shot.width ~/ 2) * 4;
            return (rgba.getUint8(i), rgba.getUint8(i + 1));
          }

          return ([for (var y = edge.floor() - 8; y <= edge.ceil(); y++) at(y).$1], at(edge.ceil()).$2);
        }))!;
        expect(above, everyElement(255), reason: 'Foto über dem Inhalt, $dpr bei $far');
        expect(within, 0, reason: 'erste Zeile des Inhalts, $dpr bei $far');
      }
    }
  });

  for (final still in [false, true]) {
    testWidgets('die Leiste ist im Stand ganz Foto oder ganz Leiste, ohne Bewegung: $still', (tester) async {
      tester.view
        ..physicalSize = const Size(360, 780)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Color bar() => tester.widget<AppBar>(find.byType(AppBar)).backgroundColor!;
      final barTitle = find.descendant(of: find.byType(AppBar), matching: find.text('Schlaf'));
      final seen = <double>{};
      for (var rest = 600.0; rest <= 900; rest += 10) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(rest),
            theme: buildTheme(Brightness.light),
            builder: (context, page) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: still),
              child: page!,
            ),
            home: SectionPage(
              title: 'Schlaf',
              photo: 'sleep',
              line: 'Eine Nacht',
              children: [SizedBox(height: rest)],
            ),
          ),
        );
        final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pump();
        await tester.pump();
        if (!still) await tester.pumpAndSettle();
        expect(bar().a, anyOf(0, 1), reason: 'Ende bei ${scroll.maxScrollExtent}');
        expect(barTitle, bar().a == 1 ? findsOneWidget : findsNothing);
        seen.add(bar().a);
      }
      expect(seen, {0, 1});
    });
  }
}
