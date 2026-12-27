import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/photo.dart' show Bar;
import 'cause.dart';
import 'db.dart';
import 'money.dart' show Undo, calendarDay;

const receiptFolder = 'receipts';
// mehr nimmt der Server nicht an
const maxShots = 3;
const _keptDays = 14;
// aufgehobene, ungeschwärzt; sie gehen in keine Sicherung und keinen Abgleich
const _keptFolder = 'keep';
// hängt am Namen, sobald ein aufgehobenes Foto gelöscht werden soll
const _dropped = '.weg';
final _keptName = RegExp(r'^(.+)-\d\.jpg(\.weg)?$');
// die anderen beiseitegelegten kennen kein aufgehobenes Foto, das hier fehlt
final _asideName = RegExp(r'^schritt-(unlesbar|vor-einspielen)-(\d{4}-\d\d-\d\d).*\.db$');

// aus einer Sicherung könnte hier sonst ein fremder Pfad stehen
final _ownName = RegExp(r'^[A-Za-z0-9-]+$');

// top und bottom fallen weg, alles in Anteilen der Höhe; fits heißt „Passt“
typedef ReceiptShot = ({String id, double top, double bottom, List<Bar> bars, bool fits});

// fotografiert, aber noch nicht gelesen; until ist der letzte Tag
typedef WaitingDraft = ({String id, String until, List<ReceiptShot> shots});

List<ReceiptShot> _shotsOf(ReceiptDraft draft) => [
  for (final cut in (jsonDecode(draft.cuts) as List).cast<Map<String, dynamic>>())
    if (cut['id'] case final String id when _ownName.hasMatch(id))
      (
        id: id,
        top: (cut['top'] as num).toDouble(),
        bottom: (cut['bottom'] as num).toDouble(),
        bars: [
          for (final bar in (cut['bars'] as List).cast<List<dynamic>>())
            Bar(from: (bar.first as num).toDouble(), to: (bar.last as num).toDouble()),
        ],
        fits: cut['fits'] == true,
      ),
];

ReceiptDraftsCompanion _with(List<ReceiptShot> shots) => ReceiptDraftsCompanion(
  photos: Value(shots.length),
  cuts: Value(
    jsonEncode([
      for (final s in shots)
        {
          'id': s.id,
          'top': s.top,
          'bottom': s.bottom,
          'bars': [
            for (final bar in s.bars) [bar.from, bar.to],
          ],
          if (s.fits) 'fits': true,
        },
    ]),
  ),
  updatedAt: Value(DateTime.now()),
);

String _lastDay(ReceiptDraft draft) => daysBefore(calendarDay(draft.createdAt.toLocal()), -_keptDays);

extension ReceiptPhotos on AppDb {
  File shotFile(String shot) => File('${dir!.path}/$receiptFolder/$shot.jpg');

  Future<ReceiptDraft?> _open(String id, {bool closed = false}) =>
      (select(receiptDrafts)..where(
            (d) => d.id.equals(id) & d.answer.isNull() & (closed ? d.deletedAt.isNotNull() : d.deletedAt.isNull()),
          ))
          .getSingleOrNull();

  Future<void> _change(String id, ReceiptDraftsCompanion change) =>
      (update(receiptDrafts)..where((d) => d.id.equals(id))).write(change);

  Future<List<WaitingDraft>> waitingDrafts() async => [
    for (final d
        in await (select(receiptDrafts)
              ..where((d) => d.deletedAt.isNull() & d.answer.isNull() & d.photos.isBiggerThanValue(0))
              ..orderBy([(d) => OrderingTerm.asc(d.id)]))
            .get())
      (id: d.id, until: _lastDay(d), shots: _shotsOf(d)),
  ];

  // ohne Entwurf beginnt ein neuer; zurück kommt seine ID
  Future<String> addShot(String? draftId, Uint8List jpeg) async {
    final shot = (id: newId(), top: 0.0, bottom: 0.0, bars: const <Bar>[], fits: false);
    final file = shotFile(shot.id);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(jpeg, flush: true);
    try {
      return await transaction(() async {
        if (draftId != null) {
          final draft = (await _open(draftId))!;
          await _change(draftId, _with([..._shotsOf(draft), shot]));
          return draftId;
        }
        final now = DateTime.now();
        final id = newId();
        await into(receiptDrafts).insert(ReceiptDraftsCompanion.insert(id: id, createdAt: now, updatedAt: now));
        await _change(id, _with([shot]));
        return id;
      });
    } catch (_) {
      await file.delete();
      rethrow;
    }
  }

  // ist der Bon inzwischen gelesen oder verworfen, bleibt alles, wie es ist
  Future<void> setShot(String draftId, ReceiptShot shot) => transaction(() async {
    final draft = await _open(draftId);
    if (draft == null) return;
    await _change(draftId, _with([for (final s in _shotsOf(draft)) s.id == shot.id ? shot : s]));
  });

  // mit dem letzten Foto geht auch der Entwurf
  Future<Undo> dropShot(String draftId, String shot) => letGo(
    [shot],
    () => transaction(() async {
      final left = _shotsOf((await _open(draftId))!);
      final at = left.indexWhere((s) => s.id == shot);
      final gone = left.removeAt(at);
      await _change(draftId, _with(left).copyWith(deletedAt: Value(left.isEmpty ? DateTime.now() : null)));
      return () => _putBack(draftId, at, gone, closed: left.isEmpty);
    }),
  );

  // nur dieses Foto, an den anderen kann sich inzwischen etwas geändert haben
  Future<void> _putBack(String draftId, int at, ReceiptShot shot, {required bool closed}) async {
    final back = await transaction(() async {
      final draft = await _open(draftId, closed: closed);
      final now = draft == null ? null : _shotsOf(draft);
      if (now == null || now.length >= maxShots) return false;
      now.insert(min(at, now.length), (id: shot.id, top: shot.top, bottom: shot.bottom, bars: shot.bars, fits: false));
      await _change(draftId, _with(now).copyWith(deletedAt: const Value(null)));
      return true;
    });
    // gelesen, ohne dieses Foto verschickt oder schon drei: dann gehört es zu keinem Bon mehr
    if (!back) await _erase(shotFile(shot.id));
  }

  Future<List<ReceiptShot>> shotsOf(String draftId) async =>
      _shotsOf(await (select(receiptDrafts)..where((d) => d.id.equals(draftId))).getSingle());

  // erst schreiben, dann löschen; zurück kommen die Bilder nur aus dem Speicher
  Future<Undo> letGo(List<String> shots, Future<Undo> Function() write) async {
    final held = {
      for (final s in shots)
        if (await shotFile(s).exists()) s: await shotFile(s).readAsBytes(),
    };
    final undo = await write();
    await eraseShots([...held.keys]);
    return () async {
      for (final MapEntry(key: s, value: jpeg) in held.entries) {
        await shotFile(s).writeAsBytes(jpeg, flush: true);
      }
      await undo();
    };
  }

  Future<List<String>> keptShots(String receiptId) async => [
    if (dir != null && _ownName.hasMatch(receiptId))
      for (var n = 1; n <= maxShots; n++)
        if (await shotFile('$_keptFolder/$receiptId-$n').exists()) '$_keptFolder/$receiptId-$n',
  ];

  // erst umbenannt: endet die App mittendrin oder scheitert das Löschen, erkennt der nächste Start sie daran
  Future<Undo> letKeptGo(List<String> shots, Future<Undo> Function() write) async {
    final held = {for (final s in shots) s: await shotFile(s).readAsBytes()};
    File dropped(String shot) => File('${shotFile(shot).path}$_dropped');
    final Undo undo;
    try {
      for (final s in shots) {
        await shotFile(s).rename(dropped(s).path);
      }
      undo = await write();
    } catch (_) {
      for (final s in shots) {
        if (await dropped(s).exists()) await dropped(s).rename(shotFile(s).path);
      }
      rethrow;
    }
    for (final s in shots) {
      await _erase(dropped(s));
    }
    return () async {
      for (final MapEntry(key: s, value: jpeg) in held.entries) {
        await shotFile(s).writeAsBytes(jpeg, flush: true);
      }
      await undo();
    };
  }

  // Kopien, der Entwurf räumt seine Fotos selbst weg
  Future<List<String>> keepShots(String draftId, String receiptId) async {
    await Directory('${dir!.path}/$receiptFolder/$_keptFolder').create(recursive: true);
    for (final (i, s) in (await shotsOf(draftId)).indexed) {
      if (await shotFile(s.id).exists()) await shotFile(s.id).copy(shotFile('$_keptFolder/$receiptId-${i + 1}').path);
    }
    return keptShots(receiptId);
  }

  Future<void> eraseShots(List<String> shots) async {
    for (final s in shots) {
      await _erase(shotFile(s));
    }
  }

  Future<void> _erase(File file) async {
    try {
      await file.delete();
    } catch (e) {
      // der nächste Start räumt noch einmal auf
      logCause('Foto vom Bon nicht gelöscht', e);
    }
  }

  // nach 14 Tagen geht das Foto, ungelesen auch der Entwurf; dasselbe, wenn die Bilder auf einem anderen Handy liegen
  Future<void> tidyShots(DateTime now) async {
    // ohne Ordner (Tests) gibt es keine Dateien
    if (dir == null) return;
    try {
      final today = calendarDay(now);
      final known = <String>{};
      for (final d in await (select(receiptDrafts)..where((d) => d.photos.isBiggerThanValue(0))).get()) {
        final shots = _shotsOf(d);
        final here = [for (final s in shots) await shotFile(s.id).exists()];
        if (today.compareTo(_lastDay(d)) <= 0 && shots.length == d.photos && !here.contains(false)) {
          known.addAll([for (final s in shots) s.id]);
          continue;
        }
        await _change(d.id, _with(const []).copyWith(deletedAt: d.answer == null ? Value(now) : const Value.absent()));
      }
      final folder = Directory('${dir!.path}/$receiptFolder');
      if (!await folder.exists()) return;
      // ein eben gemachtes hat vielleicht noch keine Zeile
      final old = now.subtract(const Duration(minutes: 1));
      await for (final file in folder.list()) {
        if (file is! File || known.contains(file.uri.pathSegments.last.replaceFirst('.jpg', ''))) continue;
        if ((await file.lastModified()).isBefore(old)) await file.delete();
      }
      await _tidyKept(now);
    } catch (e) {
      logCause('Fotos von Bons nicht aufgeräumt', e);
    }
  }

  Future<void> _tidyKept(DateTime now) async {
    final folder = Directory('${dir!.path}/$receiptFolder/$_keptFolder');
    if (!await folder.exists()) return;
    final old = now.subtract(const Duration(minutes: 1));
    final rows = {for (final r in await select(receipts).get()) r.id: r};
    final aside = await newestAside(dir!, now);
    final gone = <File>[];
    final here = <String, int>{};
    final dropped = <String>{};
    await for (final file in folder.list()) {
      final name = _keptName.firstMatch(file.uri.pathSegments.last);
      if (file is! File || name == null) continue;
      final id = name[1]!;
      if (name[2] != null) {
        dropped.add(id);
        gone.add(file);
        continue;
      }
      final row = rows[id];
      if (row != null && row.deletedAt == null) {
        here[id] = (here[id] ?? 0) + 1;
        continue;
      }
      final made = await file.lastModified();
      // ohne Zeile kennt den Bon vielleicht nur eine Datenbank, die nach dem Foto beiseitegelegt wurde
      if (row == null && aside != null && !made.isAfter(aside)) continue;
      if (made.isBefore(old)) gone.add(file);
    }
    // erst die Zahl, sonst fehlte nach einem Abbruch der Hinweis darauf
    for (final id in {...here.keys, ...dropped}) {
      final row = rows[id];
      final count = here[id] ?? 0;
      if (row == null || row.photos == count || row.photos > count && !dropped.contains(id)) continue;
      await (update(receipts)..where((r) => r.id.equals(id))).write(
        ReceiptsCompanion(photos: Value(count), updatedAt: Value(DateTime.now())),
      );
    }
    for (final file in gone) {
      await file.delete();
    }
  }
}

// letzte Änderung der jüngsten beiseitegelegten Datenbank, die Bons oder Nachweise kennen kann, die hier fehlen
Future<DateTime?> newestAside(Directory base, DateTime now) async {
  final old = now.subtract(const Duration(days: 30));
  DateTime? newest;
  await for (final file in base.list()) {
    final name = _asideName.firstMatch(file.uri.pathSegments.last);
    if (file is! File || name == null) continue;
    final changed = await file.lastModified();
    // clearReserves lässt die jüngste Reserve für immer liegen, hier endet ihre Frist trotzdem
    final spent = name[1] == 'vor-einspielen' && changed.isBefore(old) && DateTime.parse(name[2]!).isBefore(old);
    if (!spent && (newest == null || changed.isAfter(newest))) newest = changed;
  }
  return newest;
}
