import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:sqlite3/sqlite3.dart';

import 'cause.dart';
import 'cipher.dart';
import 'db.dart';
import 'health_tables.dart';
import 'key.dart';

// healthLeft und joinLeft: eingespielt, aber nicht alles vom Handy steht in der neuen Datei
enum Swap { done, healthLeft, joinLeft, unusable }

const _aside = 'schritt-vor-einspielen';
const _broken = {SqlError.SQLITE_CORRUPT, SqlError.SQLITE_NOTADB};

// „akte“ als application_id: gewählt ist die Gesundheitsakte aus der Sicherung, nicht die vom Handy
const healthChosen = 0x616b7465;

// „rest“ ebenso: Bergtour, Schlaf, Puls und Ähnliches kam nicht ganz mit; beides zusammen mit ^
const joinLeft = 0x72657374;

// fertig vorbereitet: liegt sie da, gilt sie statt schritt.db
File readyFile(File file) => File('${file.parent.path}/schritt-einspielen.db');

Directory workDir(File file) => Directory('${file.parent.path}/einspielen');

// nur vor AppDb.open aufrufen: mit offener Datenbank läge deren Journal neben der neuen Datei
Future<({String? key, Swap? swap})> finishSwap(
  File file, {
  @visibleForTesting void Function(String step)? after,
}) async {
  final ready = readyFile(file);
  await dropWork(file);
  final key = await readDbKey();
  if (key == null) {
    if (await file.exists() || await ready.exists()) throw const KeyMissing();
    return (key: null, swap: null);
  }
  if (!await ready.exists()) {
    if (await _readsLeft(file).exists()) await _forgetReads(file);
    final back = await keyBack(file, opens: (old) => _settle(file, old));
    return (key: back ?? key, swap: await _stillLeft());
  }
  after?.call('T0');

  final bool chosen, short;
  try {
    (:chosen, :short) = _checkReady(ready, key);
  } on Object catch (e) {
    // belegt oder kurz nicht lesbar geht vorbei, dann versucht es der nächste Start
    final unusable = e is WrongKey || e is SqliteException && _broken.contains(e.resultCode);
    if (!unusable || !await file.exists()) rethrow;
    await setReadyAside(file);
    return (key: await keyBack(file, opens: (old) => _settle(file, old)) ?? key, swap: Swap.unusable);
  }
  after?.call('T1');

  final settled = _settle(file, key);
  final moved = !await file.exists() || chosen || _healthMoved(file, ready, key);
  // vor T3, danach liegt die alte Datei beiseite und lässt sich nicht mehr vergleichen
  if (!moved) await noteLeft(Left.health);
  if (short) await noteLeft(Left.join);
  after?.call('T2');

  if (await file.exists()) {
    final String name;
    if (settled && moved && !short) {
      name = await asideName(file, start: _aside);
      await putAside(file, name);
    } else {
      // vielleicht sind das die einzigen Einträge seit der Sicherung oder die einzige Akte, darum ohne Frist
      name = await setAside(file);
    }
    after?.call('T3');
    _flush(File('${file.parent.path}/$name.db'));
  } else {
    // eigener Name, sonst läge ein fremdes Journal später neben einer echten Reserve
    await putAside(file, '${await asideName(file, start: _aside)}-rest');
    after?.call('T3');
  }
  after?.call('T4');

  // erst jetzt, davor braucht ein zweiter Anlauf sie noch
  await dropKeyNote(file);
  await dropKeyNote(ready);
  await _forgetReads(file);
  await ready.rename(file.path);
  after?.call('T5');
  if (!moved) return (key: key, swap: Swap.healthLeft);
  return (key: key, swap: await _stillLeft() ?? (short ? Swap.joinLeft : Swap.done));
}

// fehlt beides, zeigt „Heute“ das zweite nach dem „Schließen“ des ersten
Future<Swap?> _stillLeft() async => await readLeft(Left.health)
    ? Swap.healthLeft
    : await readLeft(Left.join)
    ? Swap.joinLeft
    : null;

// liegt nur da, solange sich der Lesestand nicht löschen ließ
File _readsLeft(File file) => File('${file.parent.path}/lesestand-alt');

// daran darf kein Start scheitern
Future<void> _forgetReads(File file) async {
  final left = _readsLeft(file);
  final gone = await dropReadTimes();
  try {
    if (!gone) {
      await left.create();
    } else if (await left.exists()) {
      await left.delete();
    }
  } on FileSystemException catch (e) {
    logCause('Vermerk zum Lesestand', e);
  }
}

// neben die abgelösten Datenbanken, für sie gilt dieselbe Frist
Future<File> keepReserve(File file, File built) async =>
    built.rename('${file.parent.path}/${await asideName(file, start: _aside)}.db');

Future<void> dropWork(File file) async {
  try {
    await workDir(file).delete(recursive: true);
  } on FileSystemException {
    // Reste stören nicht
  }
}

// chosen: fehlt danach etwas aus der Akte vom Handy, ist das gewollt
({bool chosen, bool short}) _checkReady(File ready, String key) {
  final raw = sqlite3.open(ready.path, mode: OpenMode.readOnly);
  try {
    unlock(raw, key);
    // leer: dieselbe Sackgasse wie bei einem Schlüssel, der nicht passt
    if (raw.userVersion == 0) throw const WrongKey();
    if (raw.userVersion > AppDb.newest) throw const NewerData();
    final mark = raw.select('PRAGMA application_id').single.columnAt(0);
    const both = healthChosen ^ joinLeft;
    return (chosen: mark == healthChosen || mark == both, short: mark == joinLeft || mark == both);
  } finally {
    raw.close();
  }
}

// schreibend, das rollt ein altes Journal zurück; ohne sein Journal wäre die alte Datei halb geändert
// false: sie geht nicht auf, beschädigt oder mit einem anderen Schlüssel
bool _settle(File file, String key) {
  if (!file.existsSync()) return true;
  Database? raw;
  try {
    raw = sqlite3.open(file.path);
    unlock(raw, key);
    return true;
  } catch (e) {
    if (e is SqliteException && e.resultCode == SqlError.SQLITE_BUSY) rethrow;
    return false;
  } finally {
    raw?.close();
  }
}

// fehlt etwas aus der Akte in der neuen Datei, bleibt die alte
bool _healthMoved(File file, File ready, String key) {
  try {
    return _health(ready, key).containsAll(_health(file, key));
  } catch (_) {
    // auch Error, sonst scheiterte jeder Start
    return false;
  }
}

Set<String> _health(File file, String key) {
  final raw = sqlite3.open(file.path, mode: OpenMode.readOnly);
  try {
    unlock(raw, key);
    return healthMarks(raw);
  } finally {
    raw.close();
  }
}

// auch das Umbenennen soll auf der Platte sein, bevor die neue Datei den Namen bekommt
void _flush(File reserve) {
  try {
    reserve.openSync(mode: FileMode.append)
      ..flushSync()
      ..closeSync();
  } on FileSystemException {
    // die alte Datei lässt sich nicht lesen, daran darf kein Start scheitern
  }
}

Future<void> clearReserves(Directory dir, DateTime now) async {
  final old = now.subtract(const Duration(days: 30));
  final since = <File, DateTime>{};
  await for (final f in dir.list()) {
    if (f is! File) continue;
    final name = f.uri.pathSegments.last;
    final changed = await f.lastModified();
    // die Änderungszeit allein wäre der letzte Eintrag vor dem Einspielen, der Tag allein eine vielleicht falsche Uhr
    final day = RegExp('^$_aside-(\\d{4}-\\d\\d-\\d\\d)').firstMatch(name)?[1];
    if (day != null) {
      final named = DateTime.parse(day);
      since[f] = named.isAfter(changed) ? named : changed;
    } else if (RegExp(r'^schritt-vor-v\d+\.db$').hasMatch(name)) {
      since[f] = changed;
    }
  }
  // von beiden Arten bleibt die jüngste immer, sonst löschte eine verstellte Uhr alles auf einmal
  final keep = <String>{};
  for (final kind in ['/$_aside-', '/schritt-vor-v']) {
    final own = since.keys.where((f) => f.path.endsWith('.db') && f.path.contains(kind)).toList()
      ..sort((a, b) => since[a]!.compareTo(since[b]!));
    if (own.isNotEmpty) keep.add(own.last.path);
  }
  for (final MapEntry(key: f, value: at) in since.entries) {
    if (at.isBefore(old) && !keep.any(f.path.startsWith)) await f.delete();
  }
}
