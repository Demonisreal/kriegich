import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// der sichere Speicher, wie das Plugin ihn auf Android sieht
class Keystore {
  static const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  final entries = <String, String>{};
  // da, aber nicht zu entschlüsseln
  final sealed = <String>{};
  // lassen sich weder schreiben noch löschen
  final stuck = <String>{};
  // so viele Schreibzugriffe gehen noch durch, dann „stürzt“ die App ab
  int? writesLeft;
  // so lange wartet jedes Lesen, der Eintrag ist der von vorher
  Future<void>? hold;

  void plugIn() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      final name = (call.arguments as Map)['key'] as String;
      switch (call.method) {
        case 'read':
          if (sealed.contains(name)) throw PlatformException(code: 'Exception encountered');
          final entry = entries[name];
          await hold;
          return entry;
        case 'containsKey':
          return entries.containsKey(name);
        case 'delete':
          if (stuck.contains(name)) throw PlatformException(code: 'voll');
          entries.remove(name);
          return null;
        case 'write':
          if (stuck.contains(name)) throw PlatformException(code: 'voll');
          if (writesLeft case final left?) {
            if (left == 0) throw PlatformException(code: 'aus');
            writesLeft = left - 1;
          }
          entries[name] = (call.arguments as Map)['value'] as String;
          return null;
        default:
          throw UnimplementedError(call.method);
      }
    });
  }

  void unplug() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
}
