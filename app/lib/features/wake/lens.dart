import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart' show CameraPlatform, MediaSettings;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/cause.dart';
import '../../theme.dart';

// die Kamera für Gegenstand und Klingel-Bildschirm; in Tests steht ein Fake an ihrer Stelle
abstract class Lens {
  // false: keine Kamera-Berechtigung; andere Fehler werfen
  Future<bool> open();

  Widget view();

  Future<void> torch(bool on);

  // close() bricht es ab, ein hängendes käme sonst nie zurück
  Future<Uint8List> shoot();

  // kommt, wenn die Kamera weg ist, ohne dass jemand close() gerufen hat
  Future<void> get lost;

  Future<void> close();
}

// high bis ultraHigh sind 16:9 und kosten hochkant ein Viertel der Breite, max zöge auch die Vorschau auf volle Auflösung
class _WideCamera extends CameraController {
  _WideCamera(CameraDescription camera) : super(camera, ResolutionPreset.max, enableAudio: false);

  @override
  MediaSettings get mediaSettings => const MediaSettings();
}

// CameraX gibt beim Schließen jede Kamera im Prozess frei: wer neu öffnet, wartet erst auf free
class LensCloser {
  Future<void>? _running;

  // jedes Schließen, das bis jetzt läuft
  Future<void> get done => _running ?? Future.value();

  Future<void> close(Lens lens) {
    final all = Future.wait([?_running, lens.close()]).then((_) {}, onError: (_) {});
    _running = all;
    return all.whenComplete(() {
      if (identical(_running, all)) _running = null;
    });
  }

  @visibleForTesting
  void forget() => _running = null;

  // false: nach 3 Sekunden hängt noch eine alte
  Future<bool> free() async {
    final running = _running;
    if (running == null) return true;
    return running.then((_) => true).timeout(const Duration(seconds: 3), onTimeout: () => false);
  }
}

// einer für alle Seiten, sonst träfe die alte Seite beim Zurückgehen die Kamera der nächsten
final lensCloser = LensCloser();

class CameraLens implements Lens {
  CameraController? _cam;
  // close() kann kommen, während initialize() noch läuft
  bool _closed = false;
  final _lost = Completer<void>();
  final _gone = Completer<Never>()..future.ignore();
  StreamSubscription<void>? _closing;
  // zweimal open() darf nicht zwei Controller auf dieselbe Kamera setzen
  Future<bool>? _opening;

  @override
  Future<bool> open() => _opening ??= _init();

  Future<bool> _init() async {
    final cams = await availableCameras();
    if (_closed) return false;
    final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
    final cam = _WideCamera(back);
    try {
      await cam.initialize();
      // Licht gibt es nur über die Taschenlampe, kein Blitz von selbst beim Auslösen
      await cam.setFlashMode(FlashMode.off);
    } catch (e) {
      await cam.dispose();
      if (e is CameraException && e.code == 'CameraAccessDenied') return false;
      rethrow;
    }
    if (_closed) {
      await cam.dispose();
      return false;
    }
    _cam = cam;
    // auch der Klingel-Bildschirm und die App darunter teilen sich den Prozess
    _closing = CameraPlatform.instance.onCameraClosing(cam.cameraId).listen((_) => _lose());
    void check() {
      if (cam.value.hasError) _lose();
    }

    cam.addListener(check);
    // was beim Öffnen kam, meldet der Listener nicht nach
    check();
    return true;
  }

  void _lose() {
    if (!_closed && !_lost.isCompleted) _lost.complete();
  }

  // CameraPreview kennt das Format und die Drehung selbst
  @override
  Widget view() => Center(
    heightFactor: 1,
    child: ClipRRect(borderRadius: cardRadius, child: CameraPreview(_cam!)),
  );

  @override
  Future<void> torch(bool on) => _cam!.setFlashMode(on ? FlashMode.torch : FlashMode.off);

  // die Kamera-Datei liegt im Cache; sie wird gleich gelöscht, nichts landet in der Galerie
  @override
  Future<Uint8List> shoot() async {
    // am Controller vorbei, nach dispose wirft der und verliert den Pfad eines späten Fotos
    final photo = CameraPlatform.instance.takePicture(_cam!.cameraId);
    final XFile shot;
    try {
      shot = await Future.any([photo, _gone.future]);
    } catch (_) {
      // kommt es doch noch, bliebe es sonst im Cache liegen
      photo.then((late) => File(late.path).delete()).ignore();
      rethrow;
    }
    try {
      return await shot.readAsBytes();
    } finally {
      await File(shot.path).delete();
    }
  }

  @override
  Future<void> get lost => _lost.future;

  @override
  Future<void> close() async {
    _closed = true;
    if (!_gone.isCompleted) _gone.completeError(StateError('Kamera zu'));
    unawaited(_closing?.cancel());
    // läuft das Öffnen noch, gibt _init die Kamera selbst wieder frei
    await _opening?.then((_) {}, onError: (_) {});
    final cam = _cam;
    _cam = null;
    await cam?.dispose();
  }
}

// so nennt das Kamera-Plugin seine Fotos im Cache, CameraX davor beim Schreiben
final _shot = RegExp(r'^(CAP\d+|CameraX[0-9a-f-]{36})\.jpg$');

// was shoot() nach einem Absturz nicht mehr löschen konnte
Future<void> clearShots(DateTime now, {Future<Directory> Function() dir = getTemporaryDirectory}) async {
  // jüngere liest vielleicht gerade der Klingel-Bildschirm, er teilt sich den Cache
  final old = now.subtract(const Duration(minutes: 1));
  try {
    await for (final f in (await dir()).list()) {
      if (f is! File || !_shot.hasMatch(f.uri.pathSegments.last)) continue;
      if ((await f.lastModified()).isBefore(old)) await f.delete();
    }
  } catch (e) {
    // der nächste Start räumt noch einmal auf
    logCause('Kamerabild nicht gelöscht', e);
  }
}

// so groß wie es geht und nie zugeschnitten
class WholeFrame extends StatelessWidget {
  const WholeFrame({super.key, required this.ratio, required this.child});

  final double ratio;
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    // sonst nähme es die ganze erlaubte Höhe und ließe darunter eine Lücke
    heightFactor: 1,
    child: AspectRatio(
      aspectRatio: ratio,
      child: ClipRRect(borderRadius: cardRadius, child: child),
    ),
  );
}

enum Cam { starting, ready, denied, broken }

// steht immer da: ready heißt nur, dass die Kamera gebunden ist, ein schwarzes Bild meldet niemand
class RestartCamera extends StatefulWidget {
  // je Linse ein eigener, damit die Sperre mit jedem Öffnen neu beginnt
  RestartCamera({required Lens lens, required this.cam, required this.onPressed}) : super(key: ObjectKey(lens));

  final Cam cam;
  final VoidCallback onPressed;

  @override
  State<RestartCamera> createState() => _RestartCameraState();
}

class _RestartCameraState extends State<RestartCamera> {
  late final Timer _wait;
  // ungeduldiges Tippen finge das Öffnen sonst immer wieder von vorn an
  bool _locked = true;

  @override
  void initState() {
    super.initState();
    _wait = Timer(const Duration(seconds: 3), () => setState(() => _locked = false));
  }

  @override
  void dispose() {
    _wait.cancel();
    super.dispose();
  }

  // der Abstand liegt außen, sonst reichte die Tippfläche bei großer Schrift bis an den Auslöser
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 12),
    child: TextButton(
      onPressed: widget.cam == Cam.starting && _locked ? null : widget.onPressed,
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        shape: const RoundedRectangleBorder(borderRadius: coverRadius),
      ),
      // neben dem Auslöser ist es schmal, bei großer Schrift schrumpft beides, statt umzubrechen
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.refresh_rounded, size: iconSize(context)),
            const Text('Kamera\nneu starten', semanticsLabel: 'Kamera neu starten', textAlign: TextAlign.center),
          ],
        ),
      ),
    ),
  );
}

// gegenüber von RestartCamera, das Wort schrumpft genauso
class Torch extends StatelessWidget {
  const Torch({super.key, required this.on, required this.lit, required this.onPressed});

  final bool on;
  // auch aus, wenn der Satz oben gerade nach ihr fragt
  final bool lit;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: MergeSemantics(
        child: Semantics(
          toggled: on,
          child: TextButton(
            onPressed: onPressed,
            style: TextButton.styleFrom(
              backgroundColor: lit ? p.ink : p.chip,
              foregroundColor: lit ? p.ground : p.ink,
              disabledBackgroundColor: p.chip,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              shape: const RoundedRectangleBorder(borderRadius: coverRadius),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(on ? Icons.flashlight_on_rounded : Icons.flashlight_on_outlined, size: iconSize(context)),
                  const Text('Taschenlampe'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class Shutter extends StatefulWidget {
  const Shutter({
    super.key,
    required this.size,
    required this.onPressed,
    this.label = 'Foto aufnehmen',
    this.quiet = false,
  });

  final double size;
  final VoidCallback? onPressed;
  final String label;
  // grau statt schwarz, wenn daneben schon die Schwarz-Pille „Speichern“ steht
  final bool quiet;

  @override
  State<Shutter> createState() => _ShutterState();
}

class _ShutterState extends State<Shutter> {
  bool _down = false;
  bool _focused = false;

  void _press(bool down) {
    if (widget.onPressed != null) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final on = widget.onPressed != null;
    final Color face;
    final Color ring;
    if (widget.quiet) {
      face = p.chip;
      ring = on ? p.ink : p.ring;
    } else {
      face = on ? p.pill : p.chip;
      ring = on ? p.onPill : p.ring;
    }
    return Semantics(
      button: true,
      enabled: on,
      label: widget.label,
      onTap: widget.onPressed,
      excludeSemantics: true,
      child: FocusableActionDetector(
        enabled: on,
        mouseCursor: on ? SystemMouseCursors.click : MouseCursor.defer,
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onPressed?.call())},
        child: GestureDetector(
          onTapDown: (_) => _press(true),
          onTapUp: (_) => _press(false),
          onTapCancel: () => _press(false),
          onTap: widget.onPressed,
          child: AnimatedScale(
            scale: _down ? 0.97 : 1,
            duration: const Duration(milliseconds: 100),
            curve: easeOutStrong,
            child: Container(
              width: widget.size,
              height: widget.size,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(color: face, shape: BoxShape.circle),
              foregroundDecoration: _focused
                  ? BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: p.ring, width: 3),
                    )
                  : null,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: ring, width: 2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
