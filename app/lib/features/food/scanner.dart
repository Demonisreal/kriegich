import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

// liest Strichcodes von der Packung; in Tests steht ein Fake an ihrer Stelle
abstract class Scanner {
  // false: kein Recht auf die Kamera; andere Fehler werfen
  Future<bool> open();

  // muss schon beim Öffnen auf der Seite stehen, sonst startet das Paket nicht
  Widget view();

  // was im Bild ist, dieselbe Nummer immer wieder
  Stream<String> get codes;

  Future<void> torch(bool on);

  Future<void> close();
}

class CameraScanner implements Scanner {
  CameraScanner([this._formats = const [BarcodeFormat.ean13, BarcodeFormat.ean8, BarcodeFormat.upcA]]);

  final List<BarcodeFormat> _formats;
  late final _cam = MobileScannerController(autoStart: false, formats: _formats);
  // close() kann kommen, während start() noch läuft
  bool _closed = false;

  @override
  Future<bool> open() async {
    // das Paket gibt nach 500 ms auf, wenn view() bis dahin nicht gebaut ist
    await WidgetsBinding.instance.endOfFrame;
    if (_closed) return true;
    await _cam.start();
    final fault = _closed ? null : _cam.value.error;
    if (fault == null) return true;
    if (fault.errorCode == MobileScannerErrorCode.permissionDenied) return false;
    throw fault;
  }

  @override
  Widget view() => MobileScanner(
    key: ObjectKey(_cam),
    controller: _cam,
    placeholderBuilder: (_) => const SizedBox.expand(),
    errorBuilder: (_, _) => const SizedBox.expand(),
  );

  // Fehler betreffen immer nur ein einzelnes Bild, das nächste kommt gleich
  @override
  Stream<String> get codes =>
      _cam.barcodes.handleError((_) {}).expand((seen) => [for (final code in seen.barcodes) ?code.rawValue]);

  // das Paket kann nur umschalten
  @override
  Future<void> torch(bool on) async {
    if (on != (_cam.value.torchState == TorchState.on)) await _cam.toggleTorch();
  }

  // läuft start() noch, lässt das Paket die Kamera gleich danach wieder los
  @override
  Future<void> close() {
    _closed = true;
    return _cam.dispose();
  }
}
