import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/cipher.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/data/restore.dart';
import 'package:schritt/data/swap.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/pair/pace.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fake_server.dart';
import 'fakes.dart';
import 'keystore.dart';

const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
const words = 'anker-birke-dose-eule-fluss-garten';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final store = Keystore();
  late Directory dir;
  late File file;
  late FakeRestoreHost host;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() {
    dir = Directory.systemTemp.createTempSync('schritt_restorer_');
    file = File('${dir.path}/schritt.db');
    messenger.setMockMethodCallHandler(paths, (_) async => dir.path);
    store
      ..entries.clear()
      ..entries['db_key'] = key
      ..plugIn();
    host = FakeRestoreHost()..source = File('test/assets/db/sicherung-v4.db');
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(paths, null);
    store.unplug();
    dir.deleteSync(recursive: true);
  });

  Set<String> names() => {for (final f in dir.listSync()) f.uri.pathSegments.lastWhere((s) => s.isNotEmpty)};

  int goal(File f, {String key = key}) {
    final raw = sqlite3.open(f.path);
    try {
      unlock(raw, key);
      return raw.select('SELECT daily_goal FROM settings').single.columnAt(0) as int;
    } finally {
      raw.close();
    }
  }

  Matcher refused(BackupFault fault) => throwsA(isA<BackupRefused>().having((e) => e.fault, 'fault', fault));

  group('laufende App', () {
    late AppDb db;
    late FakeNotifier notifier;
    late FakeCalendars calendars;
    late Replanner replanner;
    late Restorer restorer;
    var ready = 0;

    setUp(() async {
      File('test/assets/db/schritt-v1.db').copySync(file.path);
      db = await AppDb.open(file, key);
      await db.savePrefs(const SettingsCompanion(dailyGoal: Value(3), calendarOn: Value(false)));
      notifier = FakeNotifier();
      calendars = FakeCalendars();
      replanner = Replanner(db, notifier, calendars)..start();
      ready = 0;
      restorer = Restorer(
        host: host,
        live: (db: db, replanner: replanner, calendars: calendars),
        reopen: () async => fail('nur auf einer Sackgasse'),
        onReady: () => ready++,
      );
    });
    tearDown(() async {
      replanner.dispose();
      await db.close();
    });

    Future<BackupLook> look() async {
      await restorer.pick();
      return restorer.look(words);
    }

    test('bereitet vor, schließt die Datenbank und beendet die App; der nächste Start tauscht', () async {
      final backup = await look();
      var switched = false;
      expect(
        await restorer.run(
          backup,
          onSwitched: () {
            switched = true;
            expect(names(), contains('schritt-einspielen.db'));
          },
        ),
        isTrue,
      );
      expect(switched, isTrue);
      expect(host.calls, ['pick', 'wakes', 'wakes', 'keepKeys', 'relaunch']);
      expect(ready, 0);
      await expectLater(db.prefs(), throwsA(anything));

      expect(await finishSwap(file), (key: key, swap: Swap.done));
      expect(goal(file), isNot(3));
      final aside = dir.listSync().whereType<File>().singleWhere((f) => f.path.contains('vor-einspielen'));
      expect(goal(aside), 3);
      expect(store.entries, {'db_key': key});
    });

    test('stehen auf beiden Seiten andere Akten, wartet die Auswahl auf Mikas Wahl', () async {
      host.source = File('test/assets/db/sicherung-v19.db');
      await db.addCheckup(const CheckupsCompanion(title: Value('Sehtest'), lastDay: Value('2026-07-14')));
      final backup = await look();
      final phone = (await restorer.akte())!;
      expect((phone.own, backup.health.own), (true, true));
      expect(sureSide(phone: phone, backup: backup.health), isNull);
      await expectLater(restorer.run(backup, onSwitched: () => fail('geschaltet')), refused(BackupFault.health));
      expect(pickedFile(file).existsSync(), isTrue);
      expect((await db.prefs()).dailyGoal, 3);
      expect((await restorer.look(words)).health.marks, backup.health.marks);
      expect(await restorer.run(backup, health: HealthSide.backup, onSwitched: () {}), isTrue);
      expect(await finishSwap(file), (key: key, swap: Swap.done));
      final raw = sqlite3.open(file.path);
      unlock(raw, key);
      expect(raw.select('SELECT id FROM checkups').single.columnAt(0), 'v19-zahnarzt');
      raw.close();
    });

    test('ist die Akte gerade belegt, geht das Ansehen trotzdem', () async {
      final busy = sqlite3.open(file.path);
      unlock(busy, key);
      busy.execute('BEGIN EXCLUSIVE');
      expect(await restorer.akte(), isNull);
      busy
        ..execute('ROLLBACK')
        ..close();
      expect((await restorer.akte())!.own, isFalse);
    });

    test('klingelt gleich etwas, passiert nichts und die Auswahl bleibt', () async {
      final backup = await look();
      host.soon.add(true);
      expect(await restorer.run(backup, onSwitched: () => fail('geschaltet')), isFalse);
      expect(pickedFile(file).existsSync(), isTrue);
      expect(await restorer.run(backup, onSwitched: () {}), isTrue);
    });

    test('Wecker wird während des Vorbereitens fällig: alles bleibt, der Planer läuft wieder', () async {
      final backup = await look();
      host.soon.addAll([false, true]);
      await expectLater(restorer.run(backup, onSwitched: () => fail('geschaltet')), refused(BackupFault.wakeSoon));
      expect(names().intersection({'einspielen', 'schritt-einspielen.db'}), isEmpty);
      expect((await db.prefs()).dailyGoal, 3);
      await replanner.stop();
      expect(notifier.runs, 1);
    });

    test('Wecker wird erst vor dem Beenden fällig: vorbereitet ist trotzdem alles', () async {
      host.leaves = false;
      final backup = await look();
      expect(await restorer.run(backup, onSwitched: () {}), isTrue);
      expect(ready, 1);
      expect((await finishSwap(file)).swap, Swap.done);
    });

    test('„Zu zweit“ ruht beim Einspielen und beim Holen, nach einem Fehler läuft es weiter', () async {
      final together = Together(db, FakeServer(), FakeSealer());
      final pairs = PairPace(together);
      addTearDown(pairs.dispose);
      restorer = Restorer(
        host: host,
        live: (db: db, replanner: replanner, calendars: calendars),
        pairs: pairs,
        reopen: () async => fail('nur auf einer Sackgasse'),
        onReady: () => ready++,
      );
      final holding = <bool>[];
      Future<void> broken() async {
        holding.add(together.held);
        throw const BackupRefused(BackupFault.failed);
      }

      await expectLater(restorer.takeOver(broken, onSwitched: () {}), throwsA(isA<BackupRefused>()));
      expect(holding, [true]);
      expect(together.held, isFalse);
      expect(await restorer.run(await look(), onSwitched: () => holding.add(together.held)), isTrue);
      expect(holding, [true, true]);
    });

    test('ein laufendes Planen wird abgewartet', () async {
      final backup = await look();
      notifier.hold = Completer<void>();
      final planning = replanner.replan();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(notifier.runs, 1);
      var switched = false;
      final running = restorer.run(backup, onSwitched: () => switched = true);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(switched, isFalse);
      // nach dem Entsperren plant sonst jeder neu
      replanner.held = false;
      await replanner.replan();
      notifier.hold!.complete();
      expect(await running, isTrue);
      await planning;
      expect(notifier.runs, 1);
    });

    test('hängt das Planen, geht es nach der Frist weiter', () async {
      notifier.hold = Completer<void>();
      final planning = replanner.replan();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await replanner.stop(within: const Duration(milliseconds: 100));
      notifier.hold!.complete();
      await planning;
    });

    test('löscht die eigenen Termine ab heute, die alte Datenbank bleibt gleich', () async {
      final today = await db.today();
      final tasks = await db.liveTasks();
      Future<void> link(int i, String day, {bool gone = false}) async {
        final id = await calendars.create('g', '$i', DateTime.now(), DateTime.now());
        await db.customStatement(
          'INSERT INTO cal_links (task_id, local_day, calendar_id, event_id, gone, wrote_start_ms, wrote_end_ms, task_min) '
          "VALUES ('${tasks[i].id}', '$day', 'g', '$id', ${gone ? 1 : 0}, 1, 2, 3)",
        );
      }

      await db.customStatement('DELETE FROM cal_links');
      await link(0, today);
      await link(1, '2099-01-01');
      await link(2, '2020-01-01');
      await link(0, '2098-01-01', gone: true);
      await link(1, '2097-01-01');
      calendars.broken.add('e1');
      final backup = await look();
      await restorer.run(backup, onSwitched: () {});
      // e1 ließ sich nicht löschen, e3 ist vorbei, e4 hat Mika selbst gelöscht
      expect({for (final e in calendars.stored) e.id}, {'e1', 'e3', 'e4'});
      final raw = sqlite3.open(file.path);
      unlock(raw, key);
      expect(raw.select('SELECT count(*) FROM cal_links').single.columnAt(0), 5);
      raw.close();
    });

    test('die Datenbank ist zu, bevor die Termine drankommen', () async {
      final task = (await db.liveTasks()).first.id;
      final id = await calendars.create('g', 'Termin', DateTime.now(), DateTime.now());
      await db.customStatement(
        'INSERT INTO cal_links (task_id, local_day, calendar_id, event_id, wrote_start_ms, wrote_end_ms, task_min) '
        "VALUES ('$task', '2099-02-01', 'g', '$id', 1, 2, 3)",
      );
      final late = <Object>[];
      calendars.onDelete = () => db.customStatement('UPDATE settings SET daily_goal = 2').onError<Object>((e, _) {
        late.add(e);
      });
      final backup = await look();
      await restorer.run(backup, onSwitched: () {});
      expect(late, isNotEmpty);
    });

    test('scheitert der Schlüssel oder das Umbenennen, gilt die alte Datenbank weiter', () async {
      for (final how in ['Schlüssel', 'Umbenennen', 'Vorbereiten']) {
        final backup = await look();
        host.keeps = how != 'Schlüssel';
        final way = Directory('${dir.path}/schritt-einspielen.db');
        if (how == 'Umbenennen') way.createSync();
        if (how == 'Vorbereiten') pickedFile(file).writeAsStringSync('weg');
        await expectLater(
          restorer.run(backup, onSwitched: () => fail('geschaltet')),
          throwsA(isA<BackupRefused>()),
          reason: how,
        );
        if (way.existsSync()) way.deleteSync();
        expect(names().where((n) => n.contains('einspielen')), isEmpty, reason: how);
        expect((await db.prefs()).dailyGoal, 3, reason: how);
        host.keeps = true;
      }
    });
  });

  group('Sackgasse mit neuem Schlüssel', () {
    late Restorer restorer;
    var reopened = 0;

    setUp(() {
      File('test/assets/db/schritt-v1.db').copySync(file.path);
      store.entries['db_key'] = key.replaceFirst('00', 'ff');
      reopened = 0;
      restorer = Restorer(
        host: host,
        newKey: true,
        reopen: () async => reopened++,
        onReady: () => fail('kein Neustart'),
      );
    });

    test('neuer Eintrag, alte Datei mit Vermerk daneben, Start im selben Prozess', () async {
      final wrong = store.entries['db_key'];
      await restorer.pick();
      expect(await restorer.run(await restorer.look(words), onSwitched: () {}), isTrue);
      expect(reopened, 1);
      expect(await restorer.akte(), isNull);
      expect(host.calls, isNot(contains('relaunch')));
      expect(store.entries['db_key'], wrong);
      expect(store.entries['db_key_now'], 'db_key_2');
      expect((await finishSwap(file)).swap, Swap.healthLeft);
      final aside = names().singleWhere((n) => n.startsWith('schritt-unlesbar-')).replaceAll('.db', '');
      expect(
        store.entries.keys,
        unorderedEquals(['db_key', 'db_key_2', 'db_key_now', 'db_key_of_$aside', 'health_left', 'join_left']),
      );
      expect(store.entries['db_key_of_$aside'], 'db_key');
      goal(file, key: store.entries['db_key_2']!);
    });

    test('steht der Schlüssel nicht auf der Platte, wird nicht geschaltet', () async {
      host.keeps = false;
      await restorer.pick();
      final backup = await restorer.look(words);
      await expectLater(restorer.run(backup, onSwitched: () => fail('geschaltet')), refused(BackupFault.failed));
      expect(reopened, 0);
      expect(names().difference({'wake'}), {'schritt.db'});
    });

    test('scheitert das Schalten, sind nach einem Neustart die alten Einträge wieder da', () async {
      // der Keystore las ihn nur gerade nicht
      store.entries['db_key'] = key;
      final before = goal(file);
      for (final how in ['Schlüssel', 'Zeiger', 'Platte']) {
        await restorer.pick();
        final backup = await restorer.look(words);
        host.kept.addAll([how != 'Schlüssel', how != 'Platte']);
        // neuer Eintrag und zwei Vermerke gehen noch, der Zeiger nicht mehr
        if (how == 'Zeiger') store.writesLeft = 3;
        await expectLater(restorer.run(backup, onSwitched: () => fail('geschaltet')), throwsA(isA<BackupRefused>()));
        host.kept.clear();
        store.writesLeft = null;
        expect(store.entries, isNot(contains('db_key_now')), reason: how);
        expect((await finishSwap(file)).key, key, reason: how);
        expect(goal(file), before, reason: how);
      }
      expect(reopened, 0);
    });

    test('geschaltet, aber die Sicherung ist weg: mit dem alten Schlüssel zurück zu den alten Einträgen', () async {
      store.entries['db_key'] = key;
      final before = goal(file);
      for (final spoil in <void Function(File)>[(f) => f.deleteSync(), (f) => f.writeAsStringSync('kaputt' * 900)]) {
        await restorer.pick();
        await restorer.run(await restorer.look(words), onSwitched: () {});
        expect(store.entries['db_key_now'], isNot('db_key'));
        spoil(readyFile(file));
        expect((await finishSwap(file)).key, key);
        expect(store.entries['db_key_now'], 'db_key');
        expect(store.entries, isNot(contains('db_key_of_schritt')));
        expect(goal(file), before);
        expect((await finishSwap(file)).key, key);
      }
    });

    test('Abbruch direkt nach dem Tausch: der alte Vermerk führt nicht zum alten Schlüssel', () async {
      store.entries['db_key'] = key;
      await restorer.pick();
      await restorer.run(await restorer.look(words), onSwitched: () {});
      final fresh = store.entries[store.entries['db_key_now']];
      expect((await finishSwap(file)).swap, Swap.healthLeft);
      // das Löschen des Vermerks kam nicht mehr auf die Platte
      store.entries['db_key_of_schritt'] = 'db_key';
      for (var i = 0; i < 2; i++) {
        expect((await finishSwap(file)).key, fresh);
        expect(store.entries, isNot(contains('db_key_of_schritt')));
      }
      // auch wenn es den alten Eintrag gar nicht mehr gibt
      store.entries['db_key_of_schritt'] = 'db_key';
      store.entries.remove('db_key');
      expect((await finishSwap(file)).key, fresh);
      expect(store.entries, isNot(contains('db_key_of_schritt')));
    });

    test('fehlt der Eintrag ganz, bekommt der neue einen eigenen Namen', () async {
      store.entries.remove('db_key');
      await restorer.pick();
      await restorer.run(await restorer.look(words), onSwitched: () {});
      expect(store.entries['db_key_now'], 'db_key_2');
      expect(store.entries, isNot(contains('db_key')));
      expect((await finishSwap(file)).swap, Swap.healthLeft);
    });

    test('Absturz vor dem Zeiger: alter Stand; danach: die Sicherung', () async {
      store.entries['db_key'] = key;
      final before = goal(file);
      await restorer.pick();
      await restorer.run(await restorer.look(words), onSwitched: () {});
      final now = store.entries.remove('db_key_now')!;
      final ready = readyFile(file).readAsBytesSync();
      expect((await finishSwap(file)).swap, Swap.unusable);
      expect(goal(file), before);
      final aside = names().singleWhere((n) => n.startsWith('schritt-nicht-eingespielt-')).replaceAll('.db', '');
      expect(store.entries['db_key_of_$aside'], now);

      readyFile(file).writeAsBytesSync(ready);
      store.entries['db_key_now'] = now;
      expect((await finishSwap(file)).swap, Swap.healthLeft);
      goal(file, key: store.entries[now]!);
    });

    test('Wecker oder Fehler vorher: nichts bewegt sich, nur ein ungenutzter Eintrag ist da', () async {
      for (final soon in [true, false]) {
        await restorer.pick();
        final backup = await restorer.look(words);
        host.soon.addAll([false, soon]);
        if (!soon) pickedFile(file).writeAsStringSync('weg');
        await expectLater(restorer.run(backup, onSwitched: () => fail('geschaltet')), throwsA(isA<BackupRefused>()));
        host.soon.clear();
        expect(names().difference({'wake'}), {'schritt.db'});
        expect(store.entries, isNot(contains('db_key_now')));
        await expectLater(readDbKey(), completion(store.entries['db_key']));
      }
    });

    test('ein zweiter Versuch nach einem Abbruch nach dem Schaltpunkt', () async {
      await restorer.pick();
      await restorer.run(await restorer.look(words), onSwitched: () {});
      // der Schlüssel ist schon wieder weg, die vorbereitete Datei geht nicht auf
      store.entries['db_key_2'] = key.replaceFirst('00', 'ee');
      expect((await finishSwap(file)).swap, Swap.unusable);
      await expectLater(AppDb.open(file, store.entries['db_key_2']!), throwsA(isA<WrongKey>()));
      await restorer.pick();
      await restorer.run(await restorer.look(words), onSwitched: () {});
      expect((await finishSwap(file)).swap, Swap.healthLeft);
      final asides = names().where((n) => n != 'schritt.db').map((n) => n.replaceAll('.db', ''));
      expect({for (final a in asides) store.entries['db_key_of_$a']}, {'db_key', 'db_key_2'});
    });
  });

  test('beschädigte Datenbank: gleicher Schlüssel, danach Neustart', () async {
    file.writeAsStringSync('kaputt');
    final restorer = Restorer(host: host, reopen: () async => fail('Neustart erwartet'), onReady: () {});
    await restorer.pick();
    await restorer.run(await restorer.look(words), onSwitched: () {});
    expect(host.calls.last, 'relaunch');
    expect((await finishSwap(file)).swap, Swap.healthLeft);
    goal(file);
  });

  test('was Kotlin meldet, wird zum passenden Fehler', () async {
    const backup = MethodChannel('schritt/backup');
    addTearDown(() => messenger.setMockMethodCallHandler(backup, null));
    for (final (code, fault) in [
      ('empty', BackupFault.empty),
      ('notBackup', BackupFault.notBackup),
      ('noSpace', BackupFault.noSpace),
      ('unreadable', BackupFault.unreadable),
      ('neu', BackupFault.unreadable),
    ]) {
      messenger.setMockMethodCallHandler(backup, (_) async => throw PlatformException(code: code));
      await expectLater(const PluginRestoreHost().pick(File('x')), refused(fault));
    }
  });
}
