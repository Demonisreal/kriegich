import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';

// coarse: nur der ungefähre Standort ist erlaubt; off: am Handy ausgeschaltet
enum WalkRight { ready, denied, coarse, off }

// eine einzelne Messung
typedef Fix = ({double lat, double lon, double accuracyM});

class UnreadableWalk implements Exception {
  const UnreadableWalk();
}

abstract class Walker {
  Future<WalkRight> state();

  Future<WalkRight> ask();

  Future<void> openLocation();

  Future<void> openAppSettings();

  // false: die Aufnahme läuft nicht
  Future<bool> start(String id);

  // kommt zurück, wenn der letzte Punkt geschrieben ist
  Future<void> stop();

  Future<String?> running();

  // seit dem Start kam mindestens ein brauchbarer Punkt
  Future<bool> found();

  // der letzte Punkt ließ sich nicht speichern
  Future<bool> failing();

  // Aufnahmen, die noch in keiner Zeile stehen, ohne die laufende
  Future<List<String>> pending();

  // wirft UnreadableWalk, wenn der Schlüssel zu keiner Zeile passt
  Future<List<String>> read(String id);

  Future<void> drop(String id);

  Future<Uint8List?> streets();

  // null: nichts gewählt
  Future<Uint8List?> pickStreets();

  Future<void> saveStreets(Uint8List file);

  Future<void> dropStreets();

  // Standorte, solange jemand zuhört; aufgehoben wird keiner
  Stream<Fix> fixes();

  // begonnen, gefunden oder zu Ende, auch über die Meldung oder von selbst
  Stream<void> get changes;
}

class AndroidWalker implements Walker {
  AndroidWalker() {
    _walk.setMethodCallHandler((call) async {
      if (call.method != 'spot') return _changed.add(null);
      final at = call.arguments as Float64List;
      _spots.add((lat: at[0], lon: at[1], accuracyM: at[2]));
    });
  }

  static const _walk = MethodChannel('schritt/walk');
  static const _system = MethodChannel('schritt/system');
  final _changed = StreamController<void>.broadcast();
  late final StreamController<Fix> _spots = StreamController<Fix>.broadcast(
    onListen: () => _walk.invokeMethod<void>('spots').catchError(_spots.addError),
    onCancel: () => _walk.invokeMethod<void>('spotsEnd'),
  );

  @override
  Stream<void> get changes => _changed.stream;

  @override
  Stream<Fix> fixes() => _spots.stream;

  @override
  Future<WalkRight> state() async => WalkRight.values.byName((await _walk.invokeMethod<String>('state'))!);

  @override
  Future<WalkRight> ask() async => WalkRight.values.byName((await _walk.invokeMethod<String>('ask'))!);

  @override
  Future<void> openLocation() => _walk.invokeMethod('openLocation');

  @override
  Future<void> openAppSettings() => _system.invokeMethod('openAppSettings');

  @override
  Future<bool> start(String id) async => await _walk.invokeMethod<bool>('start', id) ?? false;

  @override
  Future<void> stop() => _walk.invokeMethod('stop');

  @override
  Future<String?> running() async => switch (await _walk.invokeMethod<String>('running')) {
    null || '' => null,
    final id => id,
  };

  @override
  Future<bool> found() async => await _walk.invokeMethod<bool>('found') ?? false;

  @override
  Future<bool> failing() async => await _walk.invokeMethod<bool>('failing') ?? false;

  @override
  Future<List<String>> pending() async => (await _walk.invokeListMethod<String>('pending'))!;

  @override
  Future<List<String>> read(String id) async {
    try {
      return (await _walk.invokeListMethod<String>('read', id))!;
    } on PlatformException catch (e) {
      if (e.code == 'unreadable') throw const UnreadableWalk();
      rethrow;
    }
  }

  @override
  Future<void> drop(String id) => _walk.invokeMethod('drop', id);

  @override
  Future<Uint8List?> streets() => _walk.invokeMethod('streets');

  @override
  Future<Uint8List?> pickStreets() => _walk.invokeMethod('pickStreets');

  @override
  Future<void> saveStreets(Uint8List file) => _walk.invokeMethod('saveStreets', file);

  @override
  Future<void> dropStreets() => _walk.invokeMethod('dropStreets');
}
