import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../data/cause.dart';
import '../food/in_shop_screen.dart' show screenChannel;

// keine Screenshots und kein Bild in „Zuletzt verwendet“, solange so eine Seite offen ist
mixin Secure<T extends StatefulWidget> on State<T> {
  static int _open = 0;

  @override
  void initState() {
    super.initState();
    if (_open++ == 0) unawaited(_cover(true));
  }

  @override
  void dispose() {
    if (--_open == 0) unawaited(_cover(false));
    super.dispose();
  }

  Future<void> _cover(bool on) async {
    try {
      await screenChannel.invokeMethod<void>('secure', on);
    } on Exception catch (e) {
      logCause('Bildschirm nicht geschützt', e);
    }
  }
}
