import 'dart:async';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:camera/camera.dart' show CameraPreview;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/wake/lens.dart';

// zählt nur, wie viele Controller entstehen und wieder gehen
class FakeCameras extends CameraPlatform {
  var created = 0;
  var disposed = 0;
  MediaSettings? asked;
  // hält initializeCamera fest, bis der Test es freigibt
  Completer<void>? gate;
  // hält availableCameras fest
  Completer<void>? list;
  // läuft beim letzten Schritt des Öffnens
  void Function()? onFlash;
  // so lange braucht ein Foto
  Completer<XFile>? photo;
  final closing = StreamController<CameraClosingEvent>.broadcast();
  final errors = StreamController<CameraErrorEvent>.broadcast();

  @override
  Future<List<CameraDescription>> availableCameras() async {
    await list?.future;
    return const [CameraDescription(name: '0', lensDirection: CameraLensDirection.back, sensorOrientation: 90)];
  }

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() => const Stream.empty();

  @override
  Future<int> createCameraWithSettings(CameraDescription cameraDescription, MediaSettings mediaSettings) async {
    asked = mediaSettings;
    return ++created;
  }

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      Stream.value(CameraInitializedEvent(cameraId, 1280, 720, ExposureMode.auto, true, FocusMode.auto, true));

  // der Controller wartet mit .first darauf, ein leerer Stream wäre schon ein Fehler
  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => errors.stream;

  @override
  Stream<CameraClosingEvent> onCameraClosing(int cameraId) => closing.stream;

  @override
  Future<void> initializeCamera(int cameraId, {ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown}) async =>
      gate?.future;

  @override
  Widget buildPreview(int cameraId) => const SizedBox.expand();

  @override
  Future<void> setFlashMode(int cameraId, FlashMode mode) async => onFlash?.call();

  @override
  Future<XFile> takePicture(int cameraId) => photo!.future;

  @override
  Future<void> dispose(int cameraId) async => disposed++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeCameras cameras;

  setUp(() => CameraPlatform.instance = cameras = FakeCameras());

  test('beim Start gehen nur Aufnahmen, die nach einem Absturz liegen blieben', () async {
    final cache = Directory.systemTemp.createTempSync('schritt-cache');
    addTearDown(() => cache.deleteSync(recursive: true));
    final now = DateTime(2026, 12, 23, 12);
    void put(String name, Duration age) => File('${cache.path}/$name')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync([1])
      ..setLastModifiedSync(now.subtract(age));
    const hour = Duration(hours: 1);
    // fertig gespeichert, und noch unter dem Namen, unter dem CameraX schreibt
    put('CAP4711827364.jpg', hour);
    put('CameraX0b9f6c1e-2d3a-4f5b-8c7d-1e2f3a4b5c6d.jpg', hour);
    // die braucht vielleicht gerade der klingelnde Wecker
    put('CAP99.jpg', const Duration(seconds: 20));
    for (final other in [
      'Kriegich-sicherung.db',
      'CAP.jpg',
      'CAPTURE1.jpg',
      'foto.jpg',
      'CAP12.pdf',
      'share_plus/CAP7.jpg',
    ]) {
      put(other, hour);
    }
    await clearShots(now, dir: () async => cache);
    expect(
      {for (final f in cache.listSync(recursive: true).whereType<File>()) f.path.substring(cache.path.length + 1)},
      {
        'CAP99.jpg',
        'Kriegich-sicherung.db',
        'CAP.jpg',
        'CAPTURE1.jpg',
        'foto.jpg',
        'CAP12.pdf',
        'share_plus/CAP7.jpg', //
      },
    );
  });

  test('ohne Cache-Ordner startet die App trotzdem', () async {
    await clearShots(DateTime.now(), dir: () async => throw const FileSystemException('weg'));
    await clearShots(DateTime.now(), dir: () async => Directory('/gibt/es/nicht'));
  });

  test('zweimal open: ein Controller', () async {
    final lens = CameraLens();
    final opened = await Future.wait([lens.open(), lens.open()]);
    expect(opened, [true, true]);
    expect(await lens.open(), isTrue);
    expect(cameras.created, 1);

    await lens.close();
    expect(cameras.disposed, 1);
  });

  test('kein festes Format, sonst schneidet CameraX hochkant ein Viertel der Breite weg', () async {
    final lens = CameraLens();
    await lens.open();
    expect(cameras.asked!.resolutionPreset, isNull);
    expect(cameras.asked!.enableAudio, isFalse);
    await lens.close();
  });

  testWidgets('das Bild wird nie zugeschnitten, egal wie das Fenster steht', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final lens = CameraLens();
    await lens.open();
    const window = Key('Fenster');
    for (final size in const [Size(320, 240), Size(320, 700)]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox.fromSize(key: window, size: size, child: lens.view()),
          ),
        ),
      );
      final pic = tester.getRect(find.byType(CameraPreview));
      final frame = tester.getRect(find.byKey(window));
      expect(frame.expandToInclude(pic), frame, reason: '$size');
      expect(pic.width / pic.height, closeTo(720 / 1280, 0.01), reason: '$size');
    }
    await tester.pumpWidget(const SizedBox());
    await lens.close();
  });

  test('close während open: wartet, bis der Controller wieder freigegeben ist', () async {
    cameras.gate = Completer();
    final lens = CameraLens();
    final opening = lens.open();
    await Future<void>.delayed(Duration.zero);
    var closed = false;
    final closing = lens.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);

    cameras.gate!.complete();
    await closing;
    expect((cameras.created, cameras.disposed), (1, 1));
    expect(await opening, isFalse);
  });

  test('close, bevor die Kamera gefunden ist: es entsteht kein Controller', () async {
    cameras.list = Completer();
    final lens = CameraLens();
    final opening = lens.open();
    final closing = lens.close();
    cameras.list!.complete();
    await closing;
    expect(await opening, isFalse);
    expect(cameras.created, 0);
  });

  test('jeder Fehler beim Öffnen gibt den Controller frei, nicht nur der des Pakets', () async {
    cameras.gate = Completer()..future.ignore();
    final lens = CameraLens();
    final opening = expectLater(lens.open(), throwsA(isA<TypeError>()));
    cameras.gate!.completeError(TypeError());
    await opening;
    expect((cameras.created, cameras.disposed), (1, 1));
    await lens.close();
    expect(cameras.disposed, 1);
  });

  test('close bricht ein hängendes Foto ab, und kommt es doch noch, bleibt keine Datei liegen', () async {
    final dir = Directory.systemTemp.createTempSync('schritt_linse_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/spaet.jpg')..writeAsBytesSync([1, 2, 3]);
    cameras.photo = Completer();
    final lens = CameraLens();
    await lens.open();
    final shot = expectLater(lens.shoot().timeout(const Duration(seconds: 2)), throwsStateError);
    await lens.close();
    await shot;
    expect(cameras.disposed, 1);

    cameras.photo!.complete(XFile(file.path));
    for (var i = 0; i < 50 && file.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(file.existsSync(), isFalse);
  });

  test('close nach gescheitertem open wirft nicht', () async {
    cameras.gate = Completer();
    final lens = CameraLens();
    final opening = expectLater(lens.open(), throwsA(isA<CameraException>()));
    await Future<void>.delayed(Duration.zero);
    final closing = lens.close();
    cameras.gate!.completeError(CameraException('weg', null));
    await opening;
    await closing;
    expect(cameras.disposed, 1);
  });

  group('verloren', () {
    Future<int> count(void Function() what) async {
      final lens = CameraLens();
      await lens.open();
      var lost = 0;
      unawaited(lens.lost.then((_) => lost++));
      what();
      await Future<void>.delayed(Duration.zero);
      final seen = lost;
      await lens.close();
      cameras.closing.add(const CameraClosingEvent(1));
      await Future<void>.delayed(Duration.zero);
      expect(lost, seen);
      return seen;
    }

    test('wenn CameraX schließt oder einen Fehler meldet, nicht durch das eigene close', () async {
      expect(await count(() => cameras.closing.add(const CameraClosingEvent(1))), 1);
      expect(await count(() => cameras.errors.add(const CameraErrorEvent(1, 'belegt'))), 1);
      expect(await count(() {}), 0);
    });

    test('auch ein Fehler, der noch vor dem Zuhören kommt', () async {
      cameras.onFlash = () => cameras.errors.add(const CameraErrorEvent(1, 'belegt'));
      expect(await count(() {}), 1);
    });
  });
}
