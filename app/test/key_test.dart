import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart' show asideName;
import 'package:schritt/data/key.dart';

const old = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

Uint8List master(int first) => Uint8List.fromList([for (var i = 0; i < 32; i++) (first + i) & 0xff]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  // der Keystore, wie das Plugin ihn auf Android sieht
  late Map<String, String> store;
  // da, aber nicht zu entschlüsseln
  final sealed = <String>{};
  // so viele Schreibzugriffe gehen noch durch, dann „stürzt“ die App ab
  int? writesLeft;
  late Directory dir;
  late File file;

  setUp(() {
    store = {'db_key': old};
    sealed.clear();
    writesLeft = null;
    dir = Directory.systemTemp.createTempSync('schritt_key_');
    file = File('${dir.path}/schritt.db')..writeAsStringSync('alt');
    messenger.setMockMethodCallHandler(channel, (call) async {
      final name = (call.arguments as Map)['key'] as String;
      switch (call.method) {
        case 'read':
          if (sealed.contains(name)) throw PlatformException(code: 'Exception encountered');
          return store[name];
        case 'containsKey':
          return store.containsKey(name);
        case 'delete':
          store.remove(name);
          return null;
        case 'write':
          if (writesLeft case final left?) {
            if (left == 0) throw PlatformException(code: 'aus');
            writesLeft = left - 1;
          }
          store[name] = (call.arguments as Map)['value'] as String;
          return null;
        default:
          throw UnimplementedError(call.method);
      }
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    dir.deleteSync(recursive: true);
  });

  test('kein Eintrag ist null, ein unlesbarer ist KeyUnreadable', () async {
    expect(await readDbKey(), old);
    sealed.add('db_key');
    await expectLater(readDbKey(), throwsA(isA<KeyUnreadable>()));
    sealed.clear();
    store.clear();
    expect(await readDbKey(), isNull);
  });

  test('das Verfahren steht fest, ein Paket-Update schlüsselt nichts um und löscht nichts', () async {
    late Map<Object?, Object?> options;
    messenger.setMockMethodCallHandler(channel, (call) async {
      options = (call.arguments as Map)['options'] as Map;
      return old;
    });
    await readDbKey();
    expect(options['keyCipherAlgorithm'], 'RSA_ECB_OAEPwithSHA_256andMGF1Padding');
    expect(options['storageCipherAlgorithm'], 'AES_GCM_NoPadding');
    expect(options['migrateOnAlgorithmChange'], 'false');
    expect(options['resetOnError'], 'false');
  });

  test('der erste Schlüssel heißt wie bisher db_key', () async {
    store.clear();
    final key = await createDbKey();
    expect(key, hasLength(64));
    expect(store, {'db_key': key, 'db_key_now': 'db_key'});
  });

  test('Neu anfangen: neuer Name, alter Eintrag bleibt und ist der alten Datei zugeordnet', () async {
    final aside = await asideName(file);
    store.addAll({'health_left': 'true', 'join_left': 'true'});
    await startFresh(file);
    // sonst hieße es in der leeren App, die Einträge seien wieder da
    expect(store.keys, isNot(anyOf(contains('health_left'), contains('join_left'))));

    expect(store['db_key'], old);
    expect(store['db_key_now'], 'db_key_2');
    expect(await readDbKey(), allOf(isNot(old), store['db_key_2']));
    expect(store['db_key_of_$aside'], 'db_key');
    expect(file.existsSync(), isFalse);
    expect(File('${dir.path}/$aside.db').readAsStringSync(), 'alt');

    file.writeAsStringSync('zweite');
    await startFresh(file);
    expect(store['db_key'], old);
    expect(store['db_key_now'], 'db_key_3');
    expect(store['db_key_of_$aside-2'], 'db_key_2');
  });

  test('auch ein unlesbarer Eintrag wird nicht überschrieben', () async {
    sealed.add('db_key');
    await startFresh(file);
    expect(store['db_key'], old);
    expect(await readDbKey(), store['db_key_2']);
  });

  test('Abbruch an jeder Stelle: die Datei passt zum geltenden Schlüssel oder liegt daneben', () async {
    for (var n = 0; n < 3; n++) {
      store = {'db_key': old};
      writesLeft = n;
      await expectLater(startFresh(file), throwsA(anything));
      expect(store['db_key'], old, reason: 'nach $n Schreibzugriffen');
      expect(await readDbKey(), old, reason: 'nach $n Schreibzugriffen');
      final aside = dir.listSync().where((f) => f.path.contains('unlesbar'));
      expect(file.existsSync() ? 1 : aside.length, 1);
      for (final f in aside) {
        expect(store['db_key_of_${f.uri.pathSegments.last.replaceAll('.db', '')}'], 'db_key');
        f.deleteSync();
      }
      file.writeAsStringSync('alt');
    }
  });

  test('scheitert das Umbenennen, gilt weiter der alte Schlüssel', () async {
    final day = (await asideName(file));
    // ein Ordner an der Stelle lässt rename scheitern
    Directory('${dir.path}/$day.db').createSync();
    await expectLater(startFresh(file), throwsA(isA<FileSystemException>()));
    expect(file.readAsStringSync(), 'alt');
    expect(await readDbKey(), old);
  });

  group('Hauptschlüssel des Abgleichs', () {
    test('kommt so zurück, wie er war, und lässt den Datenbankschlüssel in Ruhe', () async {
      expect(await syncSlots(), isEmpty);
      expect(await readSyncKey(1), isNull);

      expect(await newSyncKey(master(0)), 1);
      expect(await newSyncKey(master(240)), 2);
      expect(await syncSlots(), [1, 2]);
      expect(await readSyncKey(1), master(0));
      expect(await readSyncKey(2), master(240));
      expect(store.keys, unorderedEquals(['db_key', 'sync_key_1', 'sync_key_2']));
      expect(await readDbKey(), old);
    });

    test('ein unlesbarer Eintrag ist da, wird gemeldet und nicht überschrieben', () async {
      await newSyncKey(master(0));
      final first = store['sync_key_1'];
      sealed.add('sync_key_1');
      await expectLater(readSyncKey(1), throwsA(isA<KeyUnreadable>()));
      expect(await syncSlots(), [1]);
      expect(await newSyncKey(master(1)), 2);
      expect(store['sync_key_1'], first);
    });

    test('ein kaputter Eintrag ist unlesbar und steht in keiner Meldung', () async {
      for (final broken in ['', 'abc', 'z' * 64, '0' * 66]) {
        store['sync_key_1'] = broken;
        await expectLater(readSyncKey(1), throwsA(isA<KeyUnreadable>()));
      }
    });

    test('was sich nicht zurücklesen lässt, gilt nicht als gespeichert', () async {
      sealed.add('sync_key_1');
      await expectLater(newSyncKey(master(0)), throwsA(isA<KeyUnreadable>()));
      sealed.clear();
      writesLeft = 0;
      await expectLater(newSyncKey(master(1)), throwsA(isA<KeyUnreadable>()));
    });

    test('zwei zugleich: wer einen Platz bekommt, dessen Schlüssel liegt dort', () async {
      Future<int?> save(int first) async {
        try {
          return await newSyncKey(master(first));
        } on KeyUnreadable {
          return null;
        }
      }

      final slots = await Future.wait([save(0), save(1), save(2)]);
      expect(slots, contains(isNotNull));
      for (final (first, slot) in slots.indexed) {
        if (slot != null) expect(await readSyncKey(slot), master(first));
      }
    });

    test('„Neu anfangen“ lässt Hauptschlüssel und Anmeldung stehen', () async {
      await newSyncKey(master(0));
      await writeSyncRefresh('r1');
      await startFresh(file);
      expect(await readSyncKey(1), master(0));
      expect(await readSyncRefresh(), 'r1');
    });

    test('Refresh-Token: keiner ist null, unlesbar ist KeyUnreadable', () async {
      expect(await readSyncRefresh(), isNull);
      await writeSyncRefresh('r1');
      sealed.add('sync_refresh');
      await expectLater(readSyncRefresh(), throwsA(isA<KeyUnreadable>()));
      await dropSyncRefresh();
      sealed.clear();
      expect(await readSyncRefresh(), isNull);
      writesLeft = 0;
      await expectLater(writeSyncRefresh('r2'), throwsA(isA<KeyUnreadable>()));
    });
  });
}
