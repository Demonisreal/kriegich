import 'package:flutter/services.dart';

abstract class SharedText {
  // was eine andere App zuletzt geteilt hat, danach ist es weg
  Future<String?> take();
}

class AndroidShare implements SharedText {
  const AndroidShare();

  static const _android = MethodChannel('schritt/share');

  @override
  Future<String?> take() => _android.invokeMethod<String>('take');
}
