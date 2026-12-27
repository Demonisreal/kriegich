import 'dart:io';

import 'cause.dart';
import 'db.dart';

// ein Foto vom Essen liegt hier nur, bis es gelesen ist
const plateFolder = 'photos/plate';

Future<void> clearPlate(Directory base) async {
  final folder = Directory('${base.path}/$plateFolder');
  try {
    if (await folder.exists()) await folder.delete(recursive: true);
  } catch (e) {
    // der nächste Start räumt noch einmal auf
    logCause('Foto vom Essen nicht gelöscht', e);
  }
}

extension PlateNotice on AppDb {
  static const _told = 'plate-told';

  // ob Mika schon gelesen hat, was mit dem Foto verschickt wird
  Future<bool> plateTold() async =>
      (await (select(hintsDismissed)..where((h) => h.what.equals(_told))).get()).isNotEmpty;

  // gilt für immer wie closePlaceHint
  Future<void> notePlateTold() =>
      into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: '9999-12-31', what: _told));
}
