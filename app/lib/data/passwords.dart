import 'package:flutter/services.dart';

class Passwords {
  const Passwords();

  static const _android = MethodChannel('schritt/passwords');

  // false: im Passwortmanager abgebrochen
  Future<bool> save(String name, String password) async =>
      await _android.invokeMethod<bool>('save', {'name': name, 'password': password}) ?? false;

  // erst ab Android 14 geht es ohne die Bibliothek von Google
  Future<bool> passkeys() async => await _android.invokeMethod<bool>('passkeys') ?? false;

  // die Aufgabe vom Server, zurück kommt die Antwort für ihn; null: abgebrochen
  Future<String?> passkeyNew(String options) => _android.invokeMethod('passkeyNew', options);

  Future<String?> passkeyGet(String options) => _android.invokeMethod('passkeyGet', options);

  Future<void> copy(String password) => _android.invokeMethod('copy', password);
}
