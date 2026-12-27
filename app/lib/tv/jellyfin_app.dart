import 'package:flutter/services.dart';

const _system = MethodChannel('schritt/system');

// öffnet nur die App, einen Sprung zum Titel kennt sie nicht; false heißt: nicht installiert
Future<bool> openJellyfin() async {
  try {
    return await _system.invokeMethod<bool>('openJellyfin') ?? false;
  } on PlatformException {
    return false;
  }
}
