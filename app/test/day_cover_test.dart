import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/today/day_cover.dart';
import 'package:schritt/src/rust/api/weather.dart';
import 'package:schritt/theme.dart';

const motions = {
  Photo.sun: Motion.water,
  Photo.fog: Motion.fog,
  Photo.rain: Motion.rain,
  Photo.snow: Motion.snow,
  Photo.thunder: Motion.heavyRain,
};

WeatherScene sceneOf(Photo photo) => WeatherScene(
  photo: photo,
  motion: photo == Photo.night ? Motion.stars : motions[photo] ?? Motion.still,
  mayFetch: false,
);

// ein Paket ohne Fotos, alles andere kommt wie sonst
class _NoPhotos extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) =>
      key.startsWith('assets/weather/') ? Future.error(FlutterError('fehlt: $key')) : rootBundle.load(key);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final figtree = FontLoader('Figtree');
    for (final cut in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      figtree.addFont(rootBundle.load('assets/fonts/Figtree-$cut.ttf'));
    }
    await figtree.load();
  });
  setUp(() {
    rootBundle.clear();
    imageCache.clear();
  });

  // bis Foto und Shader da sind, ohne dass viel Zeit vergeht
  Future<void> load(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<void> show(
    WidgetTester tester,
    Photo? photo, {
    String weekday = 'Montag',
    Brightness brightness = Brightness.light,
    bool still = false,
    bool ticking = true,
    AssetBundle? bundle,
  }) async {
    Widget cover = DayCover(weekday: weekday, scene: photo == null ? null : sceneOf(photo));
    if (bundle != null) cover = DefaultAssetBundle(bundle: bundle, child: cover);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: TickerMode(enabled: ticking, child: child!),
        ),
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Align(alignment: Alignment.topLeft, child: cover),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 3000)),
            ],
          ),
        ),
      ),
    );
    await load(tester);
  }

  final sheet = find.descendant(of: find.byType(DayCover), matching: find.byType(CustomPaint));

  // nur Foto, Bewegung und Verlauf, ohne den Text darüber
  Future<Uint8List> pixels(WidgetTester tester) async {
    final painter = tester.widget<CustomPaint>(sheet).painter!;
    final recorder = ui.PictureRecorder();
    painter.paint(Canvas(recorder)..scale(3), const Size.square(132));
    final picture = recorder.endRecording();
    final bytes = await tester.runAsync(() async {
      final img = await picture.toImage(396, 396);
      final raw = (await img.toByteData())!;
      img.dispose();
      return raw.buffer.asUint8List();
    });
    return bytes!;
  }

  // Anteil der Bildpunkte, die deutlich anders sind
  Future<double> changed(WidgetTester tester, Uint8List old) async {
    final now = await pixels(tester);
    var off = 0;
    for (var i = 0; i < now.length; i += 4) {
      if ((now[i] - old[i]).abs() > 40) off++;
    }
    return off / (now.length / 4);
  }

  double worst(WidgetTester tester, Uint8List rgba, Finder text) {
    final at = tester.getRect(text).shift(-tester.getTopLeft(find.byType(DayCover)));
    var brightest = 0.0;
    for (var y = (at.top * 3).floor(); y < math.min(396, (at.bottom * 3).ceil()); y++) {
      for (var x = (at.left * 3).floor(); x < math.min(396, (at.right * 3).ceil()); x++) {
        final i = (y * 396 + x) * 4;
        brightest = math.max(brightest, Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]).computeLuminance());
      }
    }
    return 1.05 / (brightest + 0.05);
  }

  for (final photo in Photo.values) {
    testWidgets('Kontrast auf dem hellsten Punkt hinter dem Text: ${photo.name}', (tester) async {
      await show(tester, photo, weekday: 'Mittwoch');
      var small = 21.0;
      var big = 21.0;
      for (var i = 0; i < (motions.containsKey(photo) ? 24 : 1); i++) {
        final rgba = await pixels(tester);
        small = math.min(small, worst(tester, rgba, find.text('Kriegich')));
        big = math.min(big, worst(tester, rgba, find.text('Dein\nMittwoch')));
        await tester.pump(const Duration(milliseconds: 400));
      }
      printOnFailure('Kriegich $small, Tag $big');
      expect(small, greaterThanOrEqualTo(4.5));
      expect(big, greaterThanOrEqualTo(3));
    });
  }

  for (final photo in motions.keys) {
    testWidgets('bewegt sich 8 Sekunden, klingt aus und steht: ${photo.name}', (tester) async {
      await show(tester, photo);
      expect(tester.binding.hasScheduledFrame, isTrue);
      final first = await pixels(tester);
      await tester.pump(const Duration(milliseconds: 7500));
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(await pixels(tester), isNot(orderedEquals(first)));

      await tester.pump(const Duration(milliseconds: 2500));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
      final last = await pixels(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(await pixels(tester), orderedEquals(last));
    });
  }

  testWidgets('Sterne, Wolken und Jahreszeiten stehen von Anfang an', (tester) async {
    for (final photo in Photo.values.where((p) => !motions.containsKey(p))) {
      await tester.pumpWidget(const SizedBox());
      await show(tester, photo);
      expect(tester.binding.hasScheduledFrame, isFalse, reason: photo.name);
      final first = await pixels(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(await pixels(tester), orderedEquals(first), reason: photo.name);
    }
  });

  group('kein geplanter Frame mehr', () {
    testWidgets('bei reduzierter Bewegung, auch das Wasser steht', (tester) async {
      await show(tester, Photo.sun, still: true);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await show(tester, Photo.sun);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await show(tester, Photo.sun, still: true);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('unter der Sperre', (tester) async {
      await show(tester, Photo.rain);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await show(tester, Photo.rain, ticking: false);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('App nicht vorn; nach der Rückkehr läuft es wieder 8 Sekunden', (tester) async {
      await show(tester, Photo.snow);
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 7));
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('nach einem Fotowechsel zeigt die Rückkehr nie wieder das alte Foto', (tester) async {
      await show(tester, Photo.winter);
      await show(tester, Photo.night);
      await tester.pump(const Duration(seconds: 11));
      final night = await pixels(tester);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.takeException(), isNull);
      expect(await changed(tester, night), lessThan(0.05));
    });

    testWidgets('Pause mitten im Überblenden springt danach nicht zurück', (tester) async {
      await show(tester, Photo.winter);
      await show(tester, Photo.night);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      final night = await pixels(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(await changed(tester, night), lessThan(0.05));
    });

    testWidgets('unter einer anderen Seite; danach läuft nur der Rest', (tester) async {
      await show(tester, Photo.rain);
      await tester.pump(const Duration(seconds: 5));
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())).ignore();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);

      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('unter einem Sheet', (tester) async {
      await show(tester, Photo.fog);
      final before = await pixels(tester);
      showModalBottomSheet<void>(
        context: tester.element(find.byType(DayCover)),
        builder: (_) => const SizedBox(height: 200),
      ).ignore();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(await pixels(tester), orderedEquals(before));
    });

    testWidgets('aus dem Bild gescrollt, auch wenn nur noch die Statusleiste darüber liegt', (tester) async {
      tester.view.padding = FakeViewPadding(top: 30 * tester.view.devicePixelRatio);
      addTearDown(tester.view.reset);
      await show(tester, Photo.snow);
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable)).position;
      scroll.jumpTo(101);
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isTrue);
      scroll.jumpTo(102);
      await tester.pump();
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
      scroll.jumpTo(0);
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isTrue);
    });
  });

  testWidgets('ein Wechsel blendet über, bei reduzierter Bewegung springt er', (tester) async {
    await show(tester, Photo.winter);
    final winter = await pixels(tester);
    await show(tester, Photo.clouds);
    final half = await pixels(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    final clouds = await pixels(tester);
    expect(half, isNot(orderedEquals(winter)));
    expect(half, isNot(orderedEquals(clouds)));

    await show(tester, Photo.winter, still: true);
    expect(await pixels(tester), orderedEquals(winter));
  });

  Color inkOf(WidgetTester tester) => tester.widget<Text>(find.text('Kriegich')).style!.color!;

  testWidgets('ohne Szene oder ohne ladbares Foto die Apricot-Fläche mit dunkler Schrift', (tester) async {
    await show(tester, null);
    expect(find.byWidgetPredicate((w) => w is ColoredBox && w.color == apricot), findsOneWidget);
    expect((sheet.evaluate().length, inkOf(tester)), (0, onCover));

    await show(tester, Photo.rain, bundle: _NoPhotos());
    expect(find.byWidgetPredicate((w) => w is ColoredBox && w.color == apricot), findsOneWidget);
    expect((sheet.evaluate().length, inkOf(tester)), (0, onCover));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('für TalkBack nicht da und nicht antippbar', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, Photo.clouds);
    expect(find.semantics.byLabel(RegExp('Kriegich|Montag')), findsNothing);
    expect(find.descendant(of: find.byType(DayCover), matching: find.byType(GestureDetector)), findsNothing);
    semantics.dispose();
  });

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('Größe und weiße Schrift bleiben: ${brightness.name}, Schrift $scale', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        for (final photo in Photo.values) {
          await show(tester, photo, weekday: 'Donnerstag', brightness: brightness);
          expect(tester.getSize(find.byType(DayCover)), const Size.square(132));
          expect(inkOf(tester), Colors.white);
          final cover = tester.getRect(find.byType(DayCover)).deflate(11.9);
          expect(cover.expandToInclude(tester.getRect(find.text('Kriegich'))), cover);
          expect(cover.expandToInclude(tester.getRect(find.text('Dein\nDonnerstag'))), cover);
        }
      });
    }
  }
}
