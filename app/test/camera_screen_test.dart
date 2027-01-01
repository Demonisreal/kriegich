import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const frame = ValueKey('bild');

class _Lens extends FakeLens {
  @override
  Widget view() => Builder(
    builder: (context) => Center(
      child: AspectRatio(
        aspectRatio: MediaQuery.orientationOf(context) == Orientation.portrait ? 3 / 4 : 4 / 3,
        child: const ColoredBox(key: frame, color: Color(0xFF6B7A5E)),
      ),
    ),
  );
}

class _Waker extends FakeWaker {
  var settings = 0;

  @override
  Future<bool> cameraAllowed() async => camera;

  @override
  Future<void> openAppSettings() async => settings++;
}

// ohne Platte, echtes Schreiben käme im Testtakt nie zurück
class _Files implements PhotoFiles {
  final saved = <String>[];
  final dropped = <String>[];
  var full = false;

  @override
  Directory get base => Directory.systemTemp;

  @override
  Future<String> save(String folder, Uint8List jpeg) async {
    if (full) throw const FileSystemException('voll');
    saved.add('$folder/${saved.length + 1}.jpg');
    return saved.last;
  }

  @override
  Future<void> drop(Iterable<String> paths) async => dropped.addAll(paths);

  @override
  Future<void> sweep(Iterable<(String, DateTime?)> rows, DateTime before) async {}
}

void main() {
  late List<_Lens> lenses;
  late _Lens Function() make;
  late _Waker waker;
  late _Files files;
  late GlobalKey<NavigatorState> nav;
  // je Schließen der Seite einmal, null heißt ohne Foto
  final back = <String?>[];
  final sides = <int>[];
  // hält das Verkleinern fest, da ist das Foto schon gemacht
  Completer<void>? shrinking;

  setUpAll(() => loadFonts(always: true));
  setUp(() {
    lensCloser.forget();
    lenses = [];
    make = _Lens.new;
    waker = _Waker();
    files = _Files();
    nav = GlobalKey();
    back.clear();
    sides.clear();
    shrinking = null;
  });

  Future<void> life(WidgetTester tester, AppLifecycleState state) => tester.binding.defaultBinaryMessenger
      .handlePlatformMessage('flutter/lifecycle', const StringCodec().encodeMessage('$state'), (_) {});

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(412, 892),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    if (tester.binding.lifecycleState == null) await life(tester, AppLifecycleState.resumed);
    final kit = PhotoKit(
      waker: waker,
      lens: () {
        lenses.add(make());
        return lenses.last;
      },
      shrink: (jpeg, side) async {
        sides.add(side);
        await shrinking?.future;
        return jpeg;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => back.add(
              await Navigator.push<String>(
                context,
                MaterialPageRoute(
                  builder: (_) => PhotoCameraScreen(
                    title: 'Foto machen',
                    keep: (jpeg) => files.save(plantPhotos, jpeg),
                    drop: (path) => files.drop([path]),
                    kit: kit,
                  ),
                ),
              ),
            ),
            child: const Text('Pflanze'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Pflanze'));
    await tester.pumpAndSettle();
  }

  final shutter = find.byType(Shutter);
  // offen heißt: geholt und nicht wieder geschlossen
  int live() => lenses.where((l) => l.closed == 0).length;

  testWidgets('ein Foto kommt klein gerechnet in den Ordner, der Pfad kommt zurück', (tester) async {
    await open(tester);
    await tester.tap(shutter);
    await tester.pumpAndSettle();
    expect(back, ['photos/plants/1.jpg']);
    expect(sides, [1024]);
    expect(files.dropped, isEmpty);
    expect(live(), 0);
  });

  testWidgets('take reicht den Satz über dem Auslöser durch', (tester) async {
    final db = (await tester.runAsync(() => bareDb(dir: Directory.systemTemp)))!;
    addTearDown(() => tester.runAsync(db.close));
    await open(tester);
    await tester.tap(find.text('Ohne Foto weiter'));
    await tester.pumpAndSettle();
    final kit = PhotoKit(waker: waker, lens: _Lens.new);
    kit.take(nav.currentContext!, db, title: 'Foto machen', note: 'Helles auf Dunkles.', folder: clothPhotos).ignore();
    await tester.pumpAndSettle();
    expect(find.text('Helles auf Dunkles.'), findsOneWidget);
  });

  testWidgets('Doppeltipp auf den Auslöser macht ein Foto', (tester) async {
    await open(tester);
    await tester.tap(shutter);
    await tester.tap(shutter);
    await tester.pumpAndSettle();
    expect((files.saved.length, back.length), (1, 1));
  });

  testWidgets('„Ohne Foto weiter“ geht immer', (tester) async {
    for (final broken in [false, true]) {
      make = () => _Lens()..broken = broken;
      await open(tester);
      await tester.tap(find.text('Ohne Foto weiter'));
      await tester.pumpAndSettle();
    }
    make = () => _Lens()..allowed = false;
    await open(tester);
    await tester.tap(find.text('Ohne Foto weiter'));
    await tester.pumpAndSettle();
    expect(back, [null, null, null]);
    expect(files.saved, isEmpty);
  });

  group('mehrere hintereinander', () {
    Future<void> many(WidgetTester tester, {required Future<String> Function() keep, double scale = 1}) async {
      await open(tester, size: const Size(360, 780), scale: scale);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      final kit = PhotoKit(waker: waker, lens: make, shrink: (jpeg, _) async => jpeg);
      kit
          .takeMany(nav.currentContext!, title: 'Fotos machen', most: 3, keep: (_) => keep())
          .then((_) => back.add('zu'))
          .ignore();
      await tester.pumpAndSettle();
    }

    testWidgets('die Kamera bleibt offen, zählt mit und geht beim letzten zu', (tester) async {
      var kept = 0;
      await many(tester, keep: () async => '${++kept}');
      back.clear();
      expect(find.text('höchstens 3 hintereinander'), findsOneWidget);
      for (final told in ['1 von 3', '2 von 3']) {
        await tester.tap(shutter);
        await tester.pumpAndSettle();
        expect(find.text(told), findsOneWidget);
      }
      expect(back, isEmpty);
      await tester.tap(shutter);
      await tester.pumpAndSettle();
      expect((kept, back.single, live()), (3, 'zu', 0));
    });

    testWidgets('solange ein Foto gespeichert wird, wartet „Fertig“, ein misslungenes zählt nicht', (tester) async {
      final held = Completer<String>();
      await many(tester, keep: () => held.future);
      back.clear();
      await tester.tap(shutter);
      await tester.pump();
      await tester.tap(find.text('Fertig'));
      await tester.pump();
      expect(shutter, findsOneWidget);
      held.completeError('voll');
      await tester.pumpAndSettle();
      expect(find.text('Das Foto ließ sich nicht speichern. Versuch es noch mal.'), findsOneWidget);
      expect(find.text('höchstens 3 hintereinander'), findsOneWidget);
      await tester.tap(find.text('Fertig'));
      await tester.pumpAndSettle();
      expect(back, ['zu']);
    });

    testWidgets('mit 200 % Schrift bleibt „Fertig“ zu sehen', (tester) async {
      await many(tester, keep: () async => '', scale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('Fertig').hitTestable(), findsOneWidget);
      await takePicture(tester, 'kamera-mehrere-200');
    });
  });

  group('Nachweis', () {
    const skip = (word: 'Ohne Foto abhaken', value: 'ohne');

    Future<String?> prove() => nav.currentState!.push(
      MaterialPageRoute<String>(
        builder: (_) => PhotoCameraScreen(
          title: 'Wäsche waschen',
          keep: (jpeg) => files.save(proofPhotos, jpeg),
          skip: skip,
          kit: PhotoKit(waker: waker, lens: make, shrink: (jpeg, _) async => jpeg),
        ),
      ),
    );

    testWidgets('unten steht „Ohne Foto abhaken“ und liefert den Wert, Zurück nicht', (tester) async {
      final got = <String?>[];
      final looks = <_Lens Function()>[_Lens.new, () => _Lens()..broken = true, () => _Lens()..allowed = false];
      for (final (i, lens) in looks.indexed) {
        make = lens;
        await open(tester);
        nav.currentState!.pop();
        await tester.pumpAndSettle();
        for (final leave in [() => tester.tap(find.text(skip.word)), () => tester.binding.handlePopRoute()]) {
          prove().then(got.add).ignore();
          await tester.pumpAndSettle();
          expect(find.text('Ohne Foto weiter'), findsNothing);
          await leave();
          await tester.pumpAndSettle();
        }
        expect(got.skip(i * 2), ['ohne', null]);
      }
      expect(files.saved, isEmpty);
    });

    testWidgets('hell, dunkel und mit 200 % Schrift auf 360 dp', (tester) async {
      for (final (scale, look) in [(1.0, Brightness.light), (1.0, Brightness.dark), (2.0, Brightness.light)]) {
        for (final (state, lens) in [('bereit', _Lens.new), ('abgelehnt', () => _Lens()..allowed = false)]) {
          make = lens;
          await open(tester, size: const Size(360, 780), scale: scale, look: look);
          nav.currentState!.pop();
          await tester.pumpAndSettle();
          prove().ignore();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$state $scale');
          expect(find.text(skip.word).hitTestable(), findsOneWidget, reason: '$state $scale');
          await takePicture(tester, 'nachweis-kamera-$state-${look.name}-$scale');
          nav.currentState!.pop();
          await tester.pumpAndSettle();
        }
      }
    });
  });

  group('Der Wecker geht vor', () {
    testWidgets('sobald die Seite nicht mehr vorne ist, ist die Kamera zu', (tester) async {
      await open(tester);
      expect(live(), 1);
      await life(tester, AppLifecycleState.inactive);
      await tester.pump();
      expect(lenses.first.closed, 1);
      expect(find.text('Kamera startet …'), findsOneWidget);
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.tap(shutter);
      await tester.pumpAndSettle();
      expect(back, hasLength(1));
    });

    testWidgets('während sie weg ist, macht sie keine neue auf', (tester) async {
      var opened = 0;
      make = () => _Lens()..onOpen = () => opened++;
      await open(tester);
      expect(opened, 1);
      await life(tester, AppLifecycleState.paused);
      await tester.pumpAndSettle();
      expect(opened, 1);
    });

    testWidgets('schiebt sich eine Seite darüber, geht die Kamera zu und danach wieder auf', (tester) async {
      var opened = 0;
      make = () => _Lens()..onOpen = () => opened++;
      await open(tester);
      unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Wecker')))));
      await tester.pumpAndSettle();
      expect(find.text('Wecker'), findsOneWidget);
      expect((opened, lenses.first.closed), (1, 1));
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(opened, 2);
      expect(back, isEmpty);
    });

    testWidgets('kommt der Wecker mitten im Foto, bleibt keine Datei liegen und keine Fehlermeldung', (tester) async {
      final hold = shrinking = Completer();
      await open(tester);
      await tester.tap(shutter);
      await tester.pump();
      unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Wecker')))));
      await tester.pumpAndSettle();
      hold.complete();
      await tester.pumpAndSettle();
      expect(files.saved, hasLength(1));
      expect(files.dropped, files.saved);
      expect(find.text('Wecker'), findsOneWidget);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.textContaining('ließ sich nicht speichern'), findsNothing);
      expect(tester.widget<Shutter>(shutter).onPressed, isNotNull);
    });
  });

  group('Kamera startet noch', () {
    late Completer<void> gate;
    var opened = 0;
    setUp(() {
      opened = 0;
      make = () => _Lens()
        ..gate = lenses.isEmpty ? gate = Completer() : null
        ..onOpen = () => opened++;
    });

    testWidgets('der Wecker kommt: sie geht zu und keine neue auf', (tester) async {
      await open(tester);
      await life(tester, AppLifecycleState.paused);
      expect(lenses.first.closed, 1);
      gate.complete();
      await tester.pumpAndSettle();
      expect(opened, 1);
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(opened, 2);
      expect(tester.widget<Shutter>(shutter).onPressed, isNotNull);
    });

    testWidgets('Rechte-Frage: die nächste wartet, bis die erste zu ist', (tester) async {
      await open(tester);
      await life(tester, AppLifecycleState.inactive);
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(find.text('Kamera startet …'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(opened, 2);
      expect(tester.widget<Shutter>(shutter).onPressed, isNotNull);
    });
  });

  testWidgets('gleich wieder geöffnet: die neue Seite wartet, bis die alte Kamera zu ist', (tester) async {
    var opened = 0;
    late Completer<void> gate;
    make = () => _Lens()
      ..gate = lenses.isEmpty ? gate = Completer() : null
      ..onOpen = () => opened++;
    await open(tester);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pflanze'));
    await tester.pumpAndSettle();
    expect((opened, lenses.length), (1, 2));
    gate.complete();
    await tester.pumpAndSettle();
    expect(opened, 2);
    expect(tester.widget<Shutter>(shutter).onPressed, isNotNull);
  });

  testWidgets('hängt die alte, geht es nach 3 Sekunden weiter und danach noch einmal auf', (tester) async {
    var opened = 0;
    late Completer<void> gate;
    make = () => _Lens()
      ..gate = lenses.isEmpty ? gate = Completer() : null
      ..onOpen = () => opened++;
    await open(tester);
    await life(tester, AppLifecycleState.inactive);
    await life(tester, AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(opened, 2);
    expect(tester.widget<Shutter>(shutter).onPressed, isNotNull);
    lenses.first.takes = lenses.last;
    gate.complete();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(opened, 3);
    expect(lenses.last.blind, isFalse);
    expect(tester.widget<Shutter>(shutter).onPressed, isNotNull);
  });

  testWidgets('Kamera geht verloren: ein Satz, danach noch mal versuchen', (tester) async {
    await open(tester);
    lenses.last.lose();
    await tester.pumpAndSettle();
    expect(find.text('Die Kamera geht gerade nicht.'), findsOneWidget);
    await tester.tap(find.text('Noch mal versuchen'));
    await tester.pumpAndSettle();
    expect(tester.widget<Shutter>(shutter).onPressed, isNotNull);
  });

  group('„Kamera neu starten“', () {
    final restart = find.widgetWithText(TextButton, 'Kamera\nneu starten');
    VoidCallback? press(WidgetTester tester) => tester.widget<TextButton>(restart).onPressed;

    testWidgets('holt ein Bild zurück, das still verschwunden ist', (tester) async {
      await open(tester);
      lenses.last.blind = true;
      await tester.tap(restart);
      await tester.pumpAndSettle();
      expect(lenses, hasLength(2));
      expect(live(), 1);
      await tester.tap(shutter);
      await tester.pumpAndSettle();
      expect(back, ['photos/plants/1.jpg']);
    });

    testWidgets('hängt das Auslösen, geht es danach mit einem neuen Foto weiter', (tester) async {
      make = () => _Lens()..hold = lenses.isEmpty ? Completer() : null;
      await open(tester);
      await tester.tap(shutter);
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Wird gespeichert …'), findsOneWidget);
      await tester.tap(restart);
      await tester.pumpAndSettle();
      expect(find.textContaining('ließ sich nicht speichern'), findsNothing);
      await tester.tap(shutter);
      await tester.pumpAndSettle();
      expect(back, ['photos/plants/1.jpg']);
    });

    testWidgets('ist in den ersten 3 Sekunden des Öffnens gesperrt', (tester) async {
      final gate = Completer<void>();
      make = () => _Lens()..gate = gate;
      await open(tester);
      for (var i = 1; i < 3; i++) {
        await tester.pump(const Duration(seconds: 2));
        expect(press(tester), isNull);
        await tester.pump(const Duration(seconds: 1));
        expect(press(tester), isNotNull);
        await tester.tap(restart);
        await tester.pumpAndSettle();
        expect(lenses, hasLength(i + 1));
      }
      gate.complete();
      await tester.pumpAndSettle();
      expect(press(tester), isNotNull);
    });

    testWidgets('nimmt dem Bild nichts weg', (tester) async {
      for (final (size, scale) in [
        (const Size(412, 892), 1.0),
        (const Size(360, 640), 2.0),
        (const Size(892, 412), 1.0),
      ]) {
        await open(tester, size: size, scale: scale);
        final knob = tester.getRect(shutter);
        final button = tester.getRect(restart);
        expect(button.top, greaterThanOrEqualTo(knob.top), reason: '$size');
        expect(button.bottom, lessThanOrEqualTo(knob.bottom), reason: '$size');
        expect(button.left - knob.right, greaterThanOrEqualTo(12), reason: '$size');
        expect(tester.getRect(find.text('Foto aufnehmen')).top, closeTo(knob.bottom + 4, 0.1), reason: '$size');
        nav.currentState!.pop();
        await tester.pumpAndSettle();
      }
    });
  });

  testWidgets('Zurück mitten im Foto: die Datei verschwindet wieder', (tester) async {
    final hold = shrinking = Completer();
    await open(tester);
    await tester.tap(shutter);
    await tester.pump();
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    hold.complete();
    await tester.pumpAndSettle();
    expect(back, [null]);
    expect(files.saved, hasLength(1));
    expect(files.dropped, files.saved);
  });

  testWidgets('voller Speicher: Satz, die Seite bleibt, danach geht es', (tester) async {
    files.full = true;
    await open(tester);
    await tester.tap(shutter);
    await tester.pumpAndSettle();
    expect(find.text('Das Foto ließ sich nicht speichern. Versuch es noch mal.'), findsOneWidget);
    await takePicture(tester, 'kamera_voll');
    files.full = false;
    await tester.tap(shutter);
    await tester.pumpAndSettle();
    expect(back, ['photos/plants/1.jpg']);
  });

  testWidgets('ohne Recht führt ein Knopf zu Android, nach dem Erlauben geht es weiter', (tester) async {
    make = () {
      final lens = _Lens();
      return lens..onOpen = () => lens.allowed = waker.camera;
    };
    waker.camera = false;
    await open(tester);
    expect(find.text('Kriegich darf die Kamera nicht nutzen.'), findsOneWidget);
    expect(shutter, findsNothing);
    await tester.tap(find.text('In Android öffnen'));
    expect(waker.settings, 1);
    await life(tester, AppLifecycleState.paused);
    waker.camera = true;
    await life(tester, AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(shutter, findsOneWidget);
  });

  testWidgets('kaputte Kamera: noch mal versuchen', (tester) async {
    var broken = true;
    make = () => _Lens()..broken = broken;
    await open(tester);
    expect(find.text('Die Kamera geht gerade nicht.'), findsOneWidget);
    broken = false;
    await tester.tap(find.text('Noch mal versuchen'));
    await tester.pumpAndSettle();
    expect(shutter, findsOneWidget);
  });

  testWidgets('Licht an und aus, beim Schließen wieder aus', (tester) async {
    await open(tester);
    await tester.tap(find.text('Licht an'));
    await tester.pump();
    expect(lenses.last.torchOn, isTrue);
    expect(find.text('Licht aus'), findsOneWidget);
    await life(tester, AppLifecycleState.inactive);
    await life(tester, AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Licht an'), findsOneWidget);
  });

  testWidgets('das ganze Bild ist zu sehen, groß genug und neben dem Auslöser', (tester) async {
    for (final (size, scale, least) in [
      (const Size(412, 892), 1.0, 360.0),
      (const Size(360, 640), 2.0, 200.0),
      (const Size(892, 412), 1.0, 360.0),
      (const Size(740, 360), 2.0, 300.0),
    ]) {
      await open(tester, size: size, scale: scale);
      final reason = '$size $scale';
      final seen = tester.getRect(find.byKey(frame));
      expect(seen.width / seen.height, closeTo(size.width < size.height ? 3 / 4 : 4 / 3, 0.01), reason: reason);
      expect(seen.width, greaterThanOrEqualTo(least), reason: reason);
      expect((Offset.zero & size).intersect(seen), seen, reason: reason);
      for (final clip in find.ancestor(of: find.byKey(frame), matching: find.byType(ClipRRect)).evaluate()) {
        expect(clip.size!.aspectRatio, closeTo(seen.size.aspectRatio, 0.01), reason: reason);
      }
      if (scale == 1) expect(shutter.hitTestable(), findsOneWidget, reason: reason);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('200 % Schrift, schmal und quer: nichts läuft über, alles groß genug', (tester) async {
    for (final (size, scale, look, name) in [
      (const Size(412, 892), 1.0, Brightness.light, 'kamera_hell'),
      (const Size(412, 892), 1.0, Brightness.dark, 'kamera_dunkel'),
      (const Size(360, 640), 2.0, Brightness.light, 'kamera_200'),
      (const Size(892, 412), 1.0, Brightness.light, 'kamera_quer'),
    ]) {
      await open(tester, size: size, scale: scale, look: look);
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await takePicture(tester, name);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
    }
  });
}
