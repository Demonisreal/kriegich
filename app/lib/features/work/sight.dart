import 'dart:typed_data';

import '../../src/rust/api/photo.dart';
import '../../src/rust/api/work.dart';
import '../../wake/wake.dart' show RustVision;

// der Blick auf das Foto, in Tests steht ein Fake an seiner Stelle
abstract class Sight {
  Future<void> load();

  Future<WorkLook> look(Uint8List jpeg, Float32List? last);

  Future<Uint8List> shrink(Uint8List jpeg);
}

class RustSight implements Sight {
  var _model = RustVision();

  @override
  Future<void> load() async {
    try {
      await _model.load();
    } catch (_) {
      // RustVision merkt sich auch das gescheiterte Laden
      _model = RustVision();
      rethrow;
    }
  }

  @override
  Future<WorkLook> look(Uint8List jpeg, Float32List? last) async {
    await load();
    return workLook(jpeg: jpeg, last: last);
  }

  @override
  Future<Uint8List> shrink(Uint8List jpeg) => photoShrink(jpeg: jpeg, maxSide: 1024);
}
