import 'package:flutter/services.dart';

import '../../data/cause.dart';

enum BathSound { playing, noSongs, alarm, failed }

// Display und Musik während der Runde
abstract interface class BathDevice {
  Future<void> stayAwake(bool on);
  Future<BathSound> start();
  Future<BathSound> next();
  Future<void> pause();
  Future<void> stop();

  // Name des Lieds, null, sobald Anruf, Kopfhörer oder Hintergrund es anhalten
  Stream<String?> get songs;
}

class PhoneBath implements BathDevice {
  const PhoneBath();

  static const _channel = MethodChannel('schritt/bath');
  static const _songs = EventChannel('schritt/bath/songs');

  @override
  Future<void> stayAwake(bool on) => _tell('awake', on);

  @override
  Future<BathSound> start() => _ask('start');

  @override
  Future<BathSound> next() => _ask('next');

  @override
  Future<void> pause() => _tell('pause');

  @override
  Future<void> stop() => _tell('stop');

  @override
  Stream<String?> get songs => _songs.receiveBroadcastStream().map((name) => name as String?);

  Future<BathSound> _ask(String what) async {
    try {
      final name = await _channel.invokeMethod<String>(what);
      return BathSound.values.asNameMap()[name] ?? BathSound.failed;
    } on PlatformException catch (e) {
      logCause('Musik im Bad', e);
      return BathSound.failed;
    }
  }

  Future<void> _tell(String what, [Object? arg]) async {
    try {
      await _channel.invokeMethod<void>(what, arg);
    } on PlatformException catch (e) {
      logCause('Musik im Bad', e);
    }
  }
}
