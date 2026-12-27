import 'dart:convert';
import 'dart:typed_data';

import '../data/key.dart';
import '../update/sha256.dart';

class PairSecrets {
  const PairSecrets({required this.id, required this.key, required this.mark});

  final String id;
  final Uint8List key;
  final String mark;
}

// 32 Bytes ergeben 43 Zeichen, so verlangt es der Server
String markOf(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

String hashOf(String mark) {
  final hex = (Sha256()..add(utf8.encode(mark))).close();
  return base64.encode([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
}

String inviteText(String secret, Uint8List key) => 'kriegich:1:$secret:${markOf(key)}';

typedef Invite = ({String secret, Uint8List key});

// null: kein Code von hier oder einer aus einer neueren Fassung
Invite? readInvite(String code) {
  final parts = RegExp(r'^kriegich:1:([\w-]{43}):([\w-]{43})$').firstMatch(code);
  if (parts == null) return null;
  try {
    return (secret: parts[1]!, key: base64Url.decode('${parts[2]}='));
  } on FormatException {
    return null;
  }
}

Future<PairSecrets?> readSecrets() async {
  final raw = await readPair(PairEntry.now);
  if (raw == null) return null;
  try {
    if (jsonDecode(raw) case {'id': final String id, 'key': final String key, 'mark': final String mark}) {
      return PairSecrets(id: id, key: base64.decode(key), mark: mark);
    }
  } on FormatException {
    // die Meldung nennt den Eintrag, darum nur der eigene Fehler
  }
  throw const KeyUnreadable();
}

Future<void> writeSecrets(PairSecrets now) =>
    writePair(PairEntry.now, jsonEncode({'id': now.id, 'key': base64.encode(now.key), 'mark': now.mark}));

Future<void> dropSecrets() => writePair(PairEntry.now, null);

Future<List<String>> readLeaving() async {
  final raw = await readPair(PairEntry.leaving);
  return raw == null ? const [] : raw.split(' ');
}

Future<void> _writeLeaving(Iterable<String> marks) =>
    writePair(PairEntry.leaving, marks.isEmpty ? null : marks.join(' '));

// zuerst der Auftrag ans Löschen, sonst wüsste nach einem Absturz niemand mehr die Marke
Future<void> retireSecrets(String mark) async {
  await _writeLeaving({...await readLeaving(), mark});
  await dropSecrets();
}

Future<void> left(String mark) async => _writeLeaving({...await readLeaving()}..remove(mark));
