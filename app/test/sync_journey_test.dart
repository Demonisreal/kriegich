import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/account/connect_parts.dart' show KeyCard;
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/account/server_screen.dart';
import 'package:schritt/features/today/onboarding.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/store.dart';
import 'package:schritt/theme.dart';

import 'fake_server.dart';
import 'fakes.dart';
import 'passkey_manager.dart';
import 'link_test.dart' as phones;
import 'link_test.dart' show Phone;

// Einrichten, Hochladen, Holen und Zurückholen, alles getippt; Datenbank, Rust und Schlüssel sind echt
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory base;
  late Phone a, b;
  late List<String> logs;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  Phone phone(String name) {
    final made = Phone(name, Directory('${base.path}/$name')..createSync());
    made.entries['db_key'] = '00' * 32;
    return made;
  }

  setUp(() {
    PasskeyManager().plugIn();
    logs = [];
    base = Directory.systemTemp.createTempSync('schritt_reise_');
    phones.keys
      ..entries.clear()
      ..plugIn();
    Phone.inHand = null;
    phones.server = FakeServer();
    phones.now = DateTime(2026, 12, 23, 14, 32);
    a = phone('alt');
    b = phone('neu');
  });
  tearDown(() {
    PasskeyManager().unplug();
    phones.keys.unplug();
    base.deleteSync(recursive: true);
  });

  Future<void> until(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 400 && f.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(f, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
  }

  // die Seite soll mit der Datenbank fertig sein, bevor der Test sie anfasst
  Future<void> rest(WidgetTester tester, Phone one) => settled(tester, one.db);

  Future<void> show(WidgetTester tester, Phone one, Widget page) async {
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(Brightness.light),
        builder: (_, child) => ServerScope(link: one.link, unlocker: FakeUnlocker(), child: child!),
        home: page,
      ),
    );
    await rest(tester, one);
  }

  Finder button(String word) => find.ancestor(of: find.text(word), matching: find.bySubtype<ButtonStyleButton>());

  Future<void> tap(WidgetTester tester, Finder f) async {
    await until(tester, f);
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
    await tester.pump();
  }

  Future<void> login(WidgetTester tester) async {
    await until(tester, find.text('Ersatzcode verwenden'));
    for (final (i, text) in ['ich@example.org', 'geheim', '123456'].indexed) {
      await tester.enterText(find.byType(TextField).at(i), text);
    }
    await tester.pump();
    await tap(tester, button('Anmelden').hitTestable());
  }

  Finder group(int n) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Gruppe $n'),
    matching: find.byType(TextField),
  );

  testWidgets('von Handy A auf Handy B und wieder zurück', (tester) async {
    tester.view.physicalSize = const Size(400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final printed = debugPrint;
    debugPrint = (text, {wrapWidth}) => logs.add(text ?? '');
    Widget server(Phone one) => ServerScreen(one.syncer.account, foodOn: true, now: () => phones.now);

    await tester.runAsync(() async {
      await a.open();
      await a.room('kueche');
      await a.room('bad', name: 'Bad');
    });
    await show(tester, a, server(a));
    await tap(tester, button('Anmelden'));
    await login(tester);
    await tap(tester, button('Abgleich einschalten'));
    await until(tester, find.byType(KeyCard));
    final groups = tester.widget<KeyCard>(find.byType(KeyCard)).groups;
    await tap(tester, button('Aufgeschrieben'));
    await tester.pump();
    for (var n = 1; n <= groups.length; n++) {
      if (group(n).evaluate().isNotEmpty) await tester.enterText(group(n), groups[n - 1]);
    }
    await tap(tester, button('Prüfen und einschalten'));
    await until(tester, find.text('Zuletzt gesichert: heute, 14:32'));
    await rest(tester, a);
    expect(find.text('Alles ist gesichert.'), findsOneWidget);
    expect(phones.server.records, isNotEmpty);
    await tester.runAsync(() => a.room('spaet', name: 'Keller'));

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(b.open);
    await show(tester, b, Onboarding(db: b.db, restorer: b.link.restorer));
    await tap(tester, button('Vom Server holen'));
    await login(tester);
    await until(tester, find.text('Ich habe ihn nicht'));
    await tester.enterText(find.byType(TextField), groups.join(' ').toLowerCase());
    await tap(tester, button('Prüfen'));
    await until(tester, find.textContaining('Auf deinem Server: '));
    await tap(tester, button('Vom Server holen'));
    await until(tester, find.textContaining('schließt sich kurz und öffnet sich wieder'));
    await until(tester, find.text('Gleich fertig'));
    for (var i = 0; i < 100 && !b.host.calls.contains('relaunch'); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(b.host.calls, contains('relaunch'));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await b.reopen();
      expect((await b.rows(['rooms']))['rooms']!.keys, unorderedEquals(['kueche', 'bad']));
      expect((await b.store.state()).phase, SyncPhase.active);
      a.use();
    });

    await show(tester, a, server(a));
    await tap(tester, button('Jetzt sichern'));
    await until(tester, find.text('Kriegich läuft jetzt auf einem anderen Handy.'));
    await rest(tester, a);
    expect(find.textContaining('1 Änderung ist noch nicht gesichert.'), findsOneWidget);
    await tap(tester, button('Hierher zurückholen'));
    await login(tester);
    await until(tester, find.text('Von diesem Handy'));
    expect(find.text('Vom Server'), findsOneWidget);
    await tap(tester, find.text('Von diesem Handy'));
    await tap(tester, button('Diesen Stand nehmen'));
    await until(tester, find.text('Alles ist gesichert.'));
    await rest(tester, a);
    await tester.runAsync(() async {
      phones.recovery = groups.join('-');
      expect((await phones.onServer())['rooms']!.keys, unorderedEquals(['kueche', 'bad', 'spaet']));
    });

    debugPrint = printed;
    // nichts davon darf in ein Log
    for (final secret in ['geheim', '123456', 'ich@example.org', 'Keller', ...groups]) {
      expect(logs.where((line) => line.contains(secret)), isEmpty);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      for (final one in [a, b]) {
        one.use();
        await one.close();
      }
    });
  }, timeout: const Timeout(Duration(seconds: 90)));
}
