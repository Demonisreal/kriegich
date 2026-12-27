import 'dart:io';

import 'cause.dart';

// Bildschirmfotos vom Prospekt liegen hier nur, bis sie gelesen sind
const flyerFolder = 'photos/flyer';

// before ist der Start der App: was seitdem ausgewählt wurde, bleibt
Future<void> clearFlyer(Directory base, {DateTime? before}) async {
  final folder = Directory('${base.path}/$flyerFolder');
  try {
    if (!await folder.exists()) return;
    if (before == null) {
      await folder.delete(recursive: true);
      return;
    }
    await for (final file in folder.list()) {
      if ((await file.stat()).modified.isBefore(before)) await file.delete(recursive: true);
    }
  } catch (e) {
    // der nächste Start räumt noch einmal auf
    logCause('Bilder vom Prospekt nicht gelöscht', e);
  }
}
