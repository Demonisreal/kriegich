import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';

import '../data/cause.dart';
import '../data/key.dart';

enum Unlock { done, cancelled, noLock, wait, pin, failed }

abstract class Unlocker {
  // beim Start einmal aus flutter_secure_storage gelesen, danach nur noch über setOn
  bool get on;

  Future<void> setOn(bool on);

  // Fingerabdruck oder Displaysperre eingerichtet
  Future<bool> supported();

  Future<Unlock> unlock();
}

const _system = MethodChannel('schritt/system');

// solange Fotos offen sind, auch ohne App-Sperre; danach gilt wieder, was die Sperre will
Future<void> hideForPhotos(bool on) async {
  try {
    await _system.invokeMethod('hideInRecents', on || await readLockOn());
  } catch (e) {
    logCause('Vorschaubild nicht umgeschaltet', e);
  }
}

class PluginUnlocker implements Unlocker {
  final _auth = LocalAuthentication();
  // bis load durch ist, gilt gesperrt
  bool _on = true;

  Future<void> load() async {
    _on = await readLockOn();
    await _system.invokeMethod('hideInRecents', _on);
  }

  @override
  bool get on => _on;

  @override
  Future<void> setOn(bool on) async {
    await writeLockOn(on);
    _on = on;
    await _system.invokeMethod('hideInRecents', on);
  }

  @override
  Future<bool> supported() => _auth.isDeviceSupported();

  @override
  Future<Unlock> unlock() async {
    try {
      final ok = await _auth.authenticate(
        localizedReason: 'Mit deinem Fingerabdruck oder der PIN deines Handys.',
        // ohne eigene Texte stünde dort „Authentication required“
        authMessages: const [
          AndroidAuthMessages(signInTitle: 'Kriegich entsperren', signInHint: '', cancelButton: 'Abbrechen'),
        ],
      );
      return ok ? Unlock.done : Unlock.cancelled;
    } on LocalAuthException catch (e) {
      return switch (e.code) {
        LocalAuthExceptionCode.userCanceled ||
        LocalAuthExceptionCode.systemCanceled ||
        LocalAuthExceptionCode.timeout ||
        LocalAuthExceptionCode.authInProgress ||
        LocalAuthExceptionCode.userRequestedFallback => Unlock.cancelled,
        LocalAuthExceptionCode.noCredentialsSet => Unlock.noLock,
        LocalAuthExceptionCode.temporaryLockout => Unlock.wait,
        LocalAuthExceptionCode.biometricLockout => Unlock.pin,
        _ => Unlock.failed,
      };
    } on PlatformException {
      // sonst bliebe „Entsperren“ für immer ausgegraut
      return Unlock.failed;
    }
  }
}
