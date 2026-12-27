import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/sealer.dart';

import 'fakes.dart';

const sealer = RustSealer();

Uint8List unhex(String hex) =>
    Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

SealItem row(String body, {String table = 'tasks', String id = 'a', bool deleted = false}) =>
    SealItem(table: table, id: id, deleted: deleted, body: body);

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  final vectors = jsonDecode(File('../crates/seal/fixtures/vectors.json').readAsStringSync()) as Map<String, Object?>;
  final master = unhex(vectors['master'] as String);
  List<Map<String, Object?>> cases(String name) => (vectors[name] as List<Object?>).cast();

  test('Prüfwert, Blindmarken und IDs wie in den Vektoren', () {
    expect(sealer.keyCheck(master), vectors['key_check']);
    for (final c in cases('table_tag')) {
      expect(sealer.tableTag(master, c['table'] as String), c['tag']);
    }
    expect(cases('key_id'), hasLength(greaterThan(5)));
    for (final c in cases('key_id')) {
      final parts = (c['parts'] as List<Object?>).cast<Object>();
      expect(sealer.keyId(master, c['table'] as String, parts), c['id'], reason: '${c['table']}');
    }
  });

  test('ganze Zahlen zählen wie ihr Text, anderes wird abgelehnt', () {
    expect(sealer.keyId(master, 'milestones', [100]), sealer.keyId(master, 'milestones', ['100']));
    for (final wrong in [1.0, true]) {
      expect(() => sealer.keyId(master, 'milestones', [wrong]), throwsArgumentError);
    }
  });

  test('öffnet die Umschläge aus den Vektoren', () async {
    final opened = await sealer.openMany(master, [
      for (final c in cases('seal'))
        row(c['envelope'] as String, table: c['table'] as String, id: c['id'] as String, deleted: c['deleted'] as bool),
    ]);
    expect([for (final o in opened) o.body], [for (final c in cases('seal')) c['body']]);
    expect(opened.map((o) => o.ok), everyElement(isTrue));
  });

  test('Wiederherstellungsschlüssel samt Tippfehlern aus den Vektoren', () {
    final recovery = vectors['recovery'] as Map<String, Object?>;
    expect(sealer.recoveryText(master), recovery['text']);
    expect(sealer.parseRecovery((recovery['text'] as String).toLowerCase().replaceAll('-', ' ')), master);
    for (final typo in (recovery['typos'] as List<Object?>).cast<Map<String, Object?>>()) {
      expect(
        () => sealer.parseRecovery(typo['text'] as String),
        throwsA(isA<RecoveryError>().having((e) => e.code, 'code', typo['error'])),
      );
    }
  });

  test('ein Schlüssel mit falscher Länge versiegelt nichts und steht nicht im Fehler', () async {
    for (final short in [Uint8List(0), Uint8List.fromList(List.filled(31, 211))]) {
      await expectLater(
        sealer.sealMany(short, [row('{}')]),
        throwsA(allOf(contains('statt 32 Bytes'), isNot(contains('211')))),
      );
      expect(() => sealer.keyCheck(short), throwsA(contains('statt 32 Bytes')));
    }
  });

  // die Attrappe muss dasselbe versprechen, sonst prüfen die Tests von Sender und Umzug etwas anderes
  for (final (name, make) in [('Rust', () => sealer as Sealer), ('Attrappe', FakeSealer.new)]) {
    group(name, () {
      late Sealer s;
      late Uint8List mine;
      setUp(() {
        s = make();
        mine = s.newMaster();
      });

      test('Umschlag geht nur mit Schlüssel, Tabelle, ID und Löschmarke von vorher auf', () async {
        const body = '{"title":"Wäsche","note":null}';
        final sealed = await s.sealMany(mine, [row(body), row('{}', deleted: true)]);
        final opened = await s.openMany(mine, [row(sealed[0]), row('kein Umschlag'), row(sealed[1], deleted: true)]);
        expect(opened, const [Opened(ok: true, body: body), Opened(ok: false, body: ''), Opened(ok: true, body: '{}')]);
        expect(
          (await s.openMany(mine, [
            row(sealed[0], table: 'meds'),
            row(sealed[0], id: 'b'),
            row(sealed[0], deleted: true),
          ])).map((o) => o.ok),
          everyElement(isFalse),
        );
        expect((await s.openMany(s.newMaster(), [row(sealed[0])])).single.ok, isFalse);
        expect(await s.sealMany(mine, []), isEmpty);
      });

      test('Kennungen haben die Form, die der Server verlangt', () {
        expect(mine, hasLength(32));
        expect(base64Decode(s.keyCheck(mine)), hasLength(32));
        expect(s.tableTag(mine, 'tasks'), matches(RegExp(r'^~[A-Za-z0-9_-]{16}$')));
        final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
        expect(s.keyId(mine, 'tasks', ['a']), matches(uuid));
        expect(s.keyId(mine, 'tasks', ['a']), s.keyId(mine, 'tasks', ['a']));
        expect({
          s.keyId(mine, 'tasks', ['a']),
          s.keyId(mine, 'tasks', ['a', '1']),
          s.keyId(mine, 'meds', ['a']),
          s.keyId(s.newMaster(), 'tasks', ['a']),
        }, hasLength(4));
      });

      test('Wiederherstellungsschlüssel hin und zurück', () {
        final text = s.recoveryText(mine);
        expect(s.parseRecovery(text), mine);
        final swapped = (text.startsWith('0') ? '1' : '0') + text.substring(1);
        expect(() => s.parseRecovery(swapped), throwsA(isA<RecoveryError>().having((e) => e.code, 'code', 'typo')));
        expect(() => s.parseRecovery(''), throwsA(isA<RecoveryError>().having((e) => e.code, 'code', 'format')));
      });
    });
  }
}
