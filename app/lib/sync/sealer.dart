import 'dart:typed_data';

import '../src/rust/api/seal.dart' as rust;

export '../src/rust/api/seal.dart' show Opened, SealItem;

// typo: Prüfzeichen passen nicht; format: keine 56 gültigen Zeichen
class RecoveryError implements Exception {
  const RecoveryError(this.code);

  final String code;
}

// der Hauptschlüssel hat überall 32 Bytes
abstract class Sealer {
  Uint8List newMaster();

  String recoveryText(Uint8List master);

  // wirft RecoveryError
  Uint8List parseRecovery(String text);

  String keyCheck(Uint8List master);

  String tableTag(Uint8List master, String table);

  // Text und ganze Zahlen, so wie sie in SQLite stehen
  String keyId(Uint8List master, String table, List<Object> parts);

  Future<List<String>> sealMany(Uint8List master, List<rust.SealItem> items);

  // so viele und in der Reihenfolge wie items, auch wenn einer nicht aufgeht
  Future<List<rust.Opened>> openMany(Uint8List master, List<rust.SealItem> items);
}

class RustSealer implements Sealer {
  const RustSealer();

  @override
  Uint8List newMaster() => rust.newMaster();

  @override
  String recoveryText(Uint8List master) => rust.recoveryText(master: master);

  @override
  Uint8List parseRecovery(String text) {
    try {
      return rust.parseRecovery(text: text);
    } on String catch (code) {
      throw RecoveryError(code);
    }
  }

  @override
  String keyCheck(Uint8List master) => rust.keyCheck(master: master);

  @override
  String tableTag(Uint8List master, String table) => rust.tableTag(master: master, table: table);

  @override
  String keyId(Uint8List master, String table, List<Object> parts) =>
      rust.keyId(master: master, table: table, parts: keyParts(parts));

  @override
  Future<List<String>> sealMany(Uint8List master, List<rust.SealItem> items) =>
      rust.sealMany(master: master, items: items);

  @override
  Future<List<rust.Opened>> openMany(Uint8List master, List<rust.SealItem> items) =>
      rust.openMany(master: master, items: items);
}

// ein Kommawert oder Wahrheitswert ergäbe still eine andere ID als auf dem nächsten Handy
List<String> keyParts(List<Object> parts) => [
  for (final part in parts)
    switch (part) {
      String() => part,
      int() => '$part',
      _ => throw ArgumentError('${part.runtimeType} taugt nicht als Schlüsselwert'),
    },
];
