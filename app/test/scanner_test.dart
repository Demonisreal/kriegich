import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:schritt/features/food/scan_screen.dart';
import 'package:schritt/features/food/scanner.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';

// zählt, was wirklich an der Kamera ankommt
class FakeCamera extends MobileScannerPlatform {
  final starts = <StartOptions>[];
  var stops = 0;
  var running = false;
  var toggled = 0;
  MobileScannerErrorCode? fault;
  // hält start fest, bis der Test es freigibt
  Completer<void>? gate;
  final seen = StreamController<BarcodeCapture?>.broadcast();
  final torches = StreamController<TorchState>.broadcast();

  @override
  Stream<BarcodeCapture?> get barcodesStream => seen.stream;

  @override
  Stream<TorchState> get torchStateStream => torches.stream;

  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();

  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async {
    starts.add(startOptions);
    await gate?.future;
    if (fault case final code?) throw MobileScannerException(errorCode: code);
    running = true;
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.off,
      size: Size(1080, 1920),
    );
  }

  @override
  Future<void> stop() async {
    if (running) stops++;
    running = false;
  }

  @override
  Future<void> updateScanWindow(Rect? window) async {}

  @override
  Widget buildCameraView() => const SizedBox.expand();

  @override
  Future<void> toggleTorch() async {
    toggled++;
    torches.add(toggled.isOdd ? TorchState.on : TorchState.off);
  }

  @override
  Future<void> dispose() => stop();
}

void main() {
  late FakeCamera camera;

  setUp(() {
    MobileScannerController.resetPlatformSessionOwner();
    MobileScannerPlatform.instance = camera = FakeCamera();
  });

  Future<bool?> opened(WidgetTester tester, Scanner scanner) async {
    bool? may;
    await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: scanner.view()));
    unawaited(scanner.open().then((ok) => may = ok));
    await tester.pump();
    await tester.pump();
    return may;
  }

  testWidgets('öffnet einmal, nur für Nummern auf Packungen und ohne Bilder herauszugeben', (tester) async {
    final scanner = CameraScanner();
    expect(await opened(tester, scanner), isTrue);
    final how = camera.starts.single;
    expect(how.formats, unorderedEquals([BarcodeFormat.ean13, BarcodeFormat.ean8, BarcodeFormat.upcA]));
    expect(how.returnImage, isFalse);
    expect(how.torchEnabled, isFalse);
    expect(how.cameraDirection, CameraFacing.back);

    await scanner.close();
    expect((camera.running, camera.stops), (false, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('gibt die Ziffern weiter, ein kaputtes Bild zwischendurch stört nicht', (tester) async {
    final scanner = CameraScanner();
    final digits = <String>[];
    scanner.codes.listen(digits.add);
    await opened(tester, scanner);
    camera.seen
      ..add(
        const BarcodeCapture(
          barcodes: [
            Barcode(rawValue: '4006381333931'),
            Barcode(),
          ],
        ),
      )
      ..addError(const MobileScannerBarcodeException('Bild kaputt'))
      ..add(null)
      ..add(const BarcodeCapture(barcodes: [Barcode(rawValue: '96385074')]));
    await tester.pump();
    expect(digits, ['4006381333931', '96385074']);
    await scanner.close();
  });

  testWidgets('Licht an und aus, zweimal an schaltet es nicht wieder aus', (tester) async {
    final scanner = CameraScanner();
    await opened(tester, scanner);
    await scanner.torch(true);
    await tester.pump();
    await scanner.torch(true);
    expect(camera.toggled, 1);
    await scanner.torch(false);
    expect(camera.toggled, 2);
    await scanner.close();
  });

  testWidgets('kein Recht ist false, alles andere wirft', (tester) async {
    camera.fault = MobileScannerErrorCode.permissionDenied;
    var scanner = CameraScanner();
    expect(await opened(tester, scanner), isFalse);
    await scanner.close();

    camera.fault = MobileScannerErrorCode.unsupported;
    scanner = CameraScanner();
    await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: scanner.view()));
    Object? trouble;
    unawaited(scanner.open().then((_) {}, onError: (Object e) => trouble = e));
    await tester.pump();
    await tester.pump();
    expect(trouble, isA<MobileScannerException>());
    await scanner.close();
  });

  testWidgets('close während open: die Kamera geht gleich wieder zu', (tester) async {
    camera.gate = Completer();
    final scanner = CameraScanner();
    await opened(tester, scanner);
    expect(camera.starts, hasLength(1));
    await scanner.close();
    camera.gate!.complete();
    await tester.pump();
    expect((camera.running, camera.stops), (false, 1));
  });

  testWidgets('close vor dem ersten Bild: die Kamera geht gar nicht erst auf', (tester) async {
    final scanner = CameraScanner();
    await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: scanner.view()));
    final opening = scanner.open();
    await scanner.close();
    await tester.pump();
    await tester.pump();
    expect(await opening, isTrue);
    expect(camera.starts, isEmpty);
  });

  testWidgets('der nächste wartet, bis der vorige die Kamera losgelassen hat', (tester) async {
    final first = CameraScanner();
    camera.gate = Completer();
    await opened(tester, first);
    await first.close();
    final second = CameraScanner();
    await opened(tester, second);
    expect(camera.starts, hasLength(1));

    camera.gate!.complete();
    camera.gate = null;
    await tester.pump();
    await tester.pump();
    expect((camera.starts.length, camera.stops, camera.running), (2, 1, true));
    await second.close();
    expect(camera.running, isFalse);
  });

  group('auf der Seite', () {
    Future<void> life(WidgetTester tester, AppLifecycleState state) => tester.binding.defaultBinaryMessenger
        .handlePlatformMessage('flutter/lifecycle', const StringCodec().encodeMessage('$state'), (_) {});

    Future<void> show(WidgetTester tester, {Size size = const Size(360, 780)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ScanScreen(check: (digits) => (ean: null, store: true), waker: FakeWaker()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    testWidgets('hochkant und quer: Bild da, Rahmen ganz zu sehen', (tester) async {
      for (final size in [const Size(360, 780), const Size(780, 360)]) {
        await show(tester, size: size);
        expect(camera.running, isTrue);
        expect(find.text('Kamera startet …'), findsNothing);
        final frame = tester.getRect(find.byType(AspectRatio));
        final buttons = tester.getRect(find.text('Nummer eintippen'));
        expect(frame.bottom, lessThan(buttons.top), reason: '$size');
        expect(tester.getSize(find.byType(MobileScanner)).height, greaterThanOrEqualTo(96));
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        expect(camera.running, isFalse);
      }
    });

    testWidgets('klingelt es, ist die Kamera frei, danach liest sie wieder', (tester) async {
      await show(tester);
      await life(tester, AppLifecycleState.inactive);
      expect((camera.running, camera.stops), (false, 1));
      await life(tester, AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 5));
      expect(camera.starts, hasLength(1));

      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect((camera.running, camera.starts.length), (true, 2));
      camera.seen.add(const BarcodeCapture(barcodes: [Barcode(rawValue: '2912345678905')]));
      await tester.pumpAndSettle();
      expect(find.textContaining('Diese Nummer hat der Laden selbst vergeben.'), findsOneWidget);
    });

    testWidgets('klingelt es, während sie startet, geht sie gleich danach zu', (tester) async {
      camera.gate = Completer();
      await show(tester);
      expect(camera.starts, hasLength(1));
      await life(tester, AppLifecycleState.inactive);
      camera.gate!.complete();
      await tester.pumpAndSettle();
      expect((camera.running, camera.stops), (false, 1));
    });

    testWidgets('viele schnelle Wechsel lassen sie nicht offen', (tester) async {
      await show(tester);
      for (var i = 0; i < 8; i++) {
        camera.gate = Completer();
        await life(tester, AppLifecycleState.inactive);
        await life(tester, AppLifecycleState.resumed);
        if (i.isEven) await tester.pump();
        camera.gate!.complete();
      }
      await life(tester, AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(camera.running, isFalse);
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(camera.running, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(camera.running, isFalse);
    });
  });
}
