import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// spielt vor, was hinter schritt/passwords steckt: Android und der Passwortmanager
class PasskeyManager {
  static const _channel = MethodChannel('schritt/passwords');

  // ab Android 14
  bool able = false;
  // null: abgebrochen, sonst das JSON, eine PlatformException oder ein Completer
  Object? answer = '{"id":"pk"}';
  final asked = <(String, Object?)>[];

  void plugIn() => _handle((call) async {
    if (call.method == 'passkeys') return able;
    asked.add((call.method, call.arguments));
    var told = answer;
    if (told is Completer<Object?>) told = await told.future;
    if (told is PlatformException) throw told;
    return told;
  });

  void unplug() => _handle(null);

  void _handle(Future<Object?>? Function(MethodCall call)? handler) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, handler);
}
