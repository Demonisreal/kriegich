import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'cause.dart';
import 'db.dart';
import 'swap.dart' show readyFile;

const _storage = FlutterSecureStorage(
  aOptions: AndroidOptions(
    // würde bei jedem Keystore-Fehler still alle Schlüssel löschen
    resetOnError: false,
    // festgeschrieben, ein Paket-Update mit anderem Standard schlüsselte sonst alles um
    keyCipherAlgorithm: KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding,
    storageCipherAlgorithm: StorageCipherAlgorithm.AES_GCM_NoPadding,
    migrateOnAlgorithmChange: false,
  ),
);
const _first = 'db_key';
// nennt den Eintrag, der gerade gilt; ohne ihn ist es _first
const _pointer = 'db_key_now';

// der Eintrag ist da, der Keystore gibt ihn nur gerade nicht her
class KeyUnreadable implements Exception {
  const KeyUnreadable();
}

// schritt.db ist da, ein Eintrag dazu nicht
class KeyMissing implements Exception {
  const KeyMissing();
}

// null heißt: es gibt keinen Eintrag
Future<String?> readDbKey() async {
  try {
    return await _storage.read(key: await _storage.read(key: _pointer) ?? _first);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

Future<String> createDbKey() async {
  final (:name, :key) = await newDbKey(from: 1);
  await _storage.write(key: _pointer, value: name);
  return key;
}

// gilt erst mit dem Zeiger; überschreibt nie einen Eintrag, auch keinen, der sich gerade nicht lesen lässt
Future<({String name, String key})> newDbKey({int from = 2}) async {
  String? now;
  try {
    now = await _storage.read(key: _pointer);
  } on PlatformException {
    // dann ist sein Name nur vergeben, wenn es den Eintrag noch gibt
  }
  var n = from;
  String named() => n == 1 ? _first : '${_first}_$n';
  while (named() == now || await _storage.containsKey(key: named())) {
    n++;
  }
  final name = named();
  final rnd = Random.secure();
  final key = List.generate(32, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  await _storage.write(key: name, value: key);
  if (await _storage.read(key: name) != key) throw const KeyUnreadable();
  return (name: name, key: key);
}

// der Zeiger wechselt zuletzt: bis dahin passt zu schritt.db immer noch der alte Schlüssel
Future<void> startFresh(File file) async {
  final (:name, key: _) = await newDbKey();
  await setAside(file);
  // sonst träfe jeder Start sie mit dem neuen Schlüssel an
  final ready = readyFile(file);
  if (await ready.exists()) await setAside(ready);
  await _storage.write(key: _pointer, value: name);
  for (final part in Left.values) {
    await dropLeft(part);
  }
}

// Schaltpunkt beim Einspielen mit neuem Schlüssel: bis hier gilt schritt.db samt altem Eintrag
Future<void> switchKey(File file, String name, {required Future<bool> Function() keep}) async {
  await noteKey(file, await _keyOf(file) ?? 'unbekannt');
  String? before;
  try {
    before = await _storage.read(key: _pointer);
  } on PlatformException {
    // dann bleibt nach einem Fehler nur der erste Eintrag
  }
  await _storage.write(key: _pointer, value: name);
  if (await keep()) return;
  // zuerst die Sicherung weg: stünde der Zeiger schon auf der Platte, tauschte der nächste Start sonst doch
  await setReadyAside(file);
  if (before != null) {
    await _storage.write(key: _pointer, value: before);
  } else {
    await _storage.delete(key: _pointer);
  }
  throw const KeyUnreadable();
}

// geschaltet, aber die Sicherung ist nicht mehr da: zurück zu dem Schlüssel, der zu schritt.db gehört
Future<String?> keyBack(File file, {required bool Function(String key) opens}) async {
  if (!await file.exists()) return null;
  try {
    final name = await _storage.read(key: _noteOf(file));
    if (name == null) return null;
    final now = await _storage.read(key: await _storage.read(key: _pointer) ?? _first);
    // nach einem Abbruch direkt nach dem Tausch steht der Vermerk noch an der neuen Datei
    if (now != null && opens(now)) {
      await dropKeyNote(file);
      return null;
    }
    final key = await _storage.read(key: name);
    if (key == null || !opens(key)) return null;
    if (name != (await _storage.read(key: _pointer) ?? _first)) await _storage.write(key: _pointer, value: name);
    await dropKeyNote(file);
    return key;
  } on PlatformException {
    return null;
  }
}

// fehlt schritt.db, hat sie vielleicht die einzige Akte, und der andere Name schützt deren Fotos
Future<void> setReadyAside(File file) async {
  final ready = readyFile(file);
  await file.exists() ? await setAside(ready, start: 'schritt-nicht-eingespielt') : await setAside(ready);
}

// mit dem Vermerk, welcher Schlüssel passt
Future<String> setAside(File file, {String start = 'schritt-unlesbar'}) async {
  final aside = await asideName(file, start: start);
  final own = await _keyOf(file);
  if (own != null) await _storage.write(key: 'db_key_of_$aside', value: own);
  await putAside(file, aside);
  await dropKeyNote(file);
  return aside;
}

// nur solange eine Datei einen anderen Eintrag braucht als den, auf den der Zeiger zeigt
Future<void> noteKey(File file, String name) => _storage.write(key: _noteOf(file), value: name);

Future<void> dropKeyNote(File file) => _storage.delete(key: _noteOf(file));

String _noteOf(File file) => 'db_key_of_${file.uri.pathSegments.last.replaceFirst('.db', '')}';

// null: nicht zu lesen, dann fehlt nur der Vermerk, der Eintrag selbst bleibt liegen
Future<String?> _keyOf(File file) async {
  try {
    return await _storage.read(key: _noteOf(file)) ?? await _storage.read(key: _pointer) ?? _first;
  } on PlatformException {
    return null;
  }
}

// Hauptschlüssel des Abgleichs, durchgezählt ab 1; gelöscht wird nie einer
String _syncKey(int slot) => 'sync_key_$slot';

Future<List<int>> syncSlots() async {
  final slots = <int>[];
  try {
    while (await _storage.containsKey(key: _syncKey(slots.length + 1))) {
      slots.add(slots.length + 1);
    }
  } on PlatformException {
    throw const KeyUnreadable();
  }
  return slots;
}

// null heißt: es gibt keinen Eintrag
Future<Uint8List?> readSyncKey(int slot) async {
  final String? hex;
  try {
    hex = await _storage.read(key: _syncKey(slot));
  } on PlatformException {
    throw const KeyUnreadable();
  }
  if (hex == null) return null;
  // int.parse nennt in seiner Meldung, was es nicht lesen konnte
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) throw const KeyUnreadable();
  return Uint8List.fromList([for (var i = 0; i < 64; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
}

// gibt den Platz zurück; überschreibt nie einen Eintrag, auch keinen, der sich gerade nicht lesen lässt
Future<int> newSyncKey(Uint8List master) async {
  final slot = (await syncSlots()).length + 1;
  final hex = [for (final byte in master) byte.toRadixString(16).padLeft(2, '0')].join();
  try {
    await _storage.write(key: _syncKey(slot), value: hex);
    // fängt auch zwei Aufrufe zugleich ab, die denselben Platz frei fanden
    if (await _storage.read(key: _syncKey(slot)) == hex) return slot;
  } on PlatformException {
    // dann ist er nicht sicher gespeichert
  }
  throw const KeyUnreadable();
}

const _syncRefresh = 'sync_refresh';

// null heißt: abgemeldet
Future<String?> readSyncRefresh() async {
  try {
    return await _storage.read(key: _syncRefresh);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

Future<void> writeSyncRefresh(String token) async {
  try {
    await _storage.write(key: _syncRefresh, value: token);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

Future<void> dropSyncRefresh() async {
  try {
    await _storage.delete(key: _syncRefresh);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

const _syncEmail = 'sync_email';

// bleibt stehen, wenn der Server abmeldet; null auch, wenn sie gerade nicht lesbar ist
Future<String?> readSyncEmail() async {
  try {
    return await _storage.read(key: _syncEmail);
  } on PlatformException {
    return null;
  }
}

Future<void> writeSyncEmail(String email) async {
  try {
    await _storage.write(key: _syncEmail, value: email);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

Future<void> dropSyncEmail() async {
  try {
    await _storage.delete(key: _syncEmail);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

// Adresse und Zugang von Jellyfin, unter „seerr“ der von Seerr; null heißt: nicht verbunden
Future<String?> readTv([String name = 'tv']) async {
  try {
    return await _storage.read(key: name);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

Future<void> writeTv(String entry, [String name = 'tv']) async {
  try {
    await _storage.write(key: name, value: entry);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

Future<void> dropTv([String name = 'tv']) async {
  try {
    await _storage.delete(key: name);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

// Schlüssel und Marke von „Zu zweit“, dazu Marken, die der Server noch löschen soll; sonst stehen sie nirgends
enum PairEntry {
  now('pair_now'),
  leaving('pair_leaving');

  const PairEntry(this.entry);

  final String entry;
}

// null heißt: es gibt keinen Eintrag
Future<String?> readPair(PairEntry part) async {
  try {
    return await _storage.read(key: part.entry);
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

// null löscht
Future<void> writePair(PairEntry part, String? entry) async {
  try {
    await (entry == null ? _storage.delete(key: part.entry) : _storage.write(key: part.entry, value: entry));
  } on PlatformException {
    throw const KeyUnreadable();
  }
}

// liegt hier statt in Settings, weil die DB bei aktiver Sperre noch zu ist
Future<bool> readLockOn() async {
  try {
    return await _storage.read(key: 'lock_on') == 'true';
  } on PlatformException {
    // lieber einmal zu viel fragen; entsperren geht trotzdem mit der Sperre des Handys
    return true;
  }
}

Future<void> writeLockOn(bool on) => _storage.write(key: 'lock_on', value: '$on');

// gerätebezogen und auch ohne DB lesbar
Future<void> noteSearch(DateTime at, int code) async {
  await _storage.write(key: 'update_searched', value: at.toUtc().toIso8601String());
  await _storage.write(key: 'update_shown', value: '$code');
}

Future<({DateTime? at, int shown})> readSearch() async {
  try {
    final at = await _storage.read(key: 'update_searched');
    final shown = await _storage.read(key: 'update_shown');
    return (at: at == null ? null : DateTime.tryParse(at), shown: int.tryParse(shown ?? '') ?? 0);
  } on PlatformException {
    // sonst suchte sie nie wieder von selbst; der nächste Fund überschreibt den Vermerk
    return (at: null, shown: 0);
  }
}

Future<void> noteNews(int code, List<String> news) =>
    _storage.write(key: 'update_news', value: jsonEncode({'code': code, 'news': news}));

// null: diese Version kam nicht über das Update in der App oder ist schon gesehen
Future<List<String>?> readNews(int own) async {
  final noted = await _storage.read(key: 'update_news');
  if (noted == null) return null;
  final entry = jsonDecode(noted) as Map<String, Object?>;
  return entry['code'] == own ? (entry['news'] as List<Object?>).cast<String>() : null;
}

Future<void> dropNews() => _storage.delete(key: 'update_news');

// was nach dem Einspielen fehlt; join: Bergtour, Hütte, Schlaf, Puls, Training, Wege oder Hausapotheke
enum Left {
  health('health_left'),
  join('join_left');

  const Left(this.entry);

  final String entry;
}

// bis „Schließen“ in „Heute“; daran darf weder der Tausch noch der Start scheitern
Future<void> noteLeft(Left part) async {
  try {
    await _storage.write(key: part.entry, value: 'true');
  } on PlatformException catch (e) {
    logCause('Vermerk ${part.entry} nicht geschrieben', e);
  }
}

Future<bool> readLeft(Left part) async {
  try {
    return await _storage.read(key: part.entry) == 'true';
  } on PlatformException catch (e) {
    logCause('Vermerk ${part.entry} nicht gelesen', e);
    return false;
  }
}

Future<void> dropLeft(Left part) async {
  try {
    await _storage.delete(key: part.entry);
  } on PlatformException catch (e) {
    logCause('Vermerk ${part.entry} nicht gelöscht', e);
  }
}

// Schmuck, darum hier statt in Settings: dort plant jedes Schreiben alle Wecker neu
Future<String?> readWeather() async {
  try {
    return await _storage.read(key: 'weather');
  } on PlatformException {
    return null;
  }
}

Future<void> writeWeather(String stand) => _storage.write(key: 'weather', value: stand);

// wann zuletzt Schlaf von der Uhr kam, gilt nur für dieses Handy
Future<String?> readWatch() async {
  try {
    return await _storage.read(key: 'watch');
  } on PlatformException {
    return null;
  }
}

Future<void> writeWatch(String stand) => _storage.write(key: 'watch', value: stand);

// Lesestand und Ablehnungen für Puls, Training und Schritte, getrennt vom Schlaf
Future<String?> readDaily() async {
  try {
    return await _storage.read(key: 'daily');
  } on PlatformException {
    return null;
  }
}

Future<void> writeDaily(String stand) => _storage.write(key: 'daily', value: stand);

// bis wohin die Bergtour gemerkte Wege gezählt hat: letzte Zeile und letzte Änderung
Future<String?> readCounted() async {
  try {
    return await _storage.read(key: 'walks_counted');
  } on PlatformException {
    return null;
  }
}

Future<void> writeCounted(String stand) => _storage.write(key: 'walks_counted', value: stand);

// der Tag, an dem die erste Bergwahl zum ersten Mal nach heute lag
Future<String?> readPickAhead() async {
  try {
    return await _storage.read(key: 'pick_ahead');
  } on PlatformException {
    return null;
  }
}

Future<void> writePickAhead(String? day) => _storage.write(key: 'pick_ahead', value: day);

// nach dem Einspielen und Holen liest Daily wieder ganz; false: der Eintrag ließ sich nicht ändern
Future<bool> dropReadTimes() async {
  try {
    await _storage.delete(key: 'walks_counted');
    final raw = await _storage.read(key: 'daily');
    if (raw == null || !raw.contains('"readAt"')) return true;
    if (jsonDecode(raw) case final Map<String, Object?> stand) {
      for (final kind in stand.values.whereType<Map<String, Object?>>()) {
        kind.remove('readAt');
      }
      await _storage.write(key: 'daily', value: jsonEncode(stand));
    }
    return true;
  } on FormatException {
    // damit fängt Daily von selbst neu an
    return true;
  } on PlatformException catch (e) {
    logCause('Lesestand nicht gelöscht', e);
    return false;
  }
}
