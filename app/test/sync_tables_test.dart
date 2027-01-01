import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health_tables.dart';
import 'package:schritt/sync/tables.dart';

import 'fake_server.dart';
import 'fakes.dart';
import 'new_areas.dart' show pulseTables;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() => db = AppDb(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('jede Tabelle der Datenbank ist genau einmal eingeordnet', () async {
    final there = [
      for (final row
          in await db
              .customSelect("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
              .get())
        row.read<String>('name'),
    ]..sort();
    expect([for (final t in syncTables) t.name, ...deviceTables]..sort(), there);
    expect(syncTables, hasLength(111));
  });

  test('Akte, Wege, Wecker und Puls gehen nie mit', () {
    final sent = {for (final t in syncTables) t.name};
    for (final name in [
      ...healthTables,
      'checkups',
      'walks',
      'alarms',
      'wake_refs',
      'cabinet_items',
      'month_photos',
      'outbox',
      'focus_runs',
      'cook_runs',
      'fridge_rounds',
      'flyers',
      'flyer_offers',
      'pair_items',
      ...pulseTables,
    ]) {
      expect(sent, isNot(contains(name)));
    }
  });

  test('Schlüssel und Spalten passen zur Datenbank', () async {
    for (final t in syncTables) {
      final columns = await db.customSelect('PRAGMA table_info("${t.name}")').get();
      final keyed = columns.where((c) => c.read<int>('pk') > 0).toList()
        ..sort((a, b) => a.read<int>('pk').compareTo(b.read<int>('pk')));
      expect(t.pk, [for (final c in keyed) c.read<String>('name')], reason: t.name);
      expect({for (final c in columns) c.read<String>('name')}, containsAll(t.local), reason: t.name);
      // JSON kennt keine Bytes
      expect([for (final c in columns) c.read<String>('type')], isNot(contains('BLOB')), reason: t.name);
      if (t.changedAt case final at?) await db.customSelect('SELECT $at FROM "${t.name}"').get();
    }
  });

  test('jede Zeile übersteht den Weg durch JSON', () async {
    for (final t in syncTables) {
      final row = await someRow(db, t.name, 7);
      final body = jsonDecode(jsonEncode(bodyOf(t, row, 12))) as Map<String, Object?>;
      expect(body['_v'], 12);
      expect(rowKey(t, body), rowKey(t, row), reason: t.name);
      expect(rowOf(t, {...body, '_gone': 1}), {...row}..removeWhere((c, _) => t.local.contains(c)), reason: t.name);
      expect(body.keys.toSet().intersection(t.local), isEmpty);
    }
  });

  test('der Schlüsseltext ist in SQL und Dart gleich und zerfällt wieder in seine Werte', () async {
    final rules = syncTables.firstWhere((t) => t.name == 'task_rules');
    final key = rowKey(rules, {'task_id': 'a', 'from_day': '2026-12-23'});
    expect(key, 'a\u001f2026-12-23');
    final made = await db
        .customSelect("SELECT ${keySql(rules, 'r')} AS k FROM (SELECT 'a' AS task_id, '2026-12-23' AS from_day) r")
        .getSingle();
    expect(made.read<String>('k'), key);

    final sealer = FakeSealer(), master = Uint8List(32);
    expect(serverId(sealer, master, rules, key), sealer.keyId(master, 'task_rules', ['a', '2026-12-23']));
    final milestones = syncTables.firstWhere((t) => t.name == 'milestones');
    expect(rowKey(milestones, {'total': 50}), '50');
  });
}
