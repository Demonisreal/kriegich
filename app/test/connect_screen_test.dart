import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/account/connect_screen.dart';
import 'package:schritt/features/account/key_steps.dart';
import 'package:schritt/features/account/login_screen.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/food/in_shop_screen.dart' show screenChannel;
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/copy.dart' show Gaps;
import 'package:schritt/sync/link.dart';
import 'package:schritt/sync/sync.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/update/update_run.dart';

import 'fake_link.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'passkey_manager.dart';
import 'pictures.dart';

const unchanged = 'An deinen Einträgen hier hat sich nichts geändert.';
const mail = 'ich@example.org';
// erfunden, nur für die Oberfläche
final text = [for (var i = 0; i < 14; i++) 'AB${(i + 10).toString()}'].join('-');

const Gaps full = (left: {}, cleared: {}, broken: {}, unsent: 0);
final server = (last: DateTime(2026, 12, 20, 9, 5), count: 1234, waiting: 0);
final phone = (last: DateTime(2026, 12, 23, 8, 0), count: 12, waiting: 3);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late FakeLink link;
  late Keystore store;
  late PasskeyManager manager;
  late UpdateRun updates;
  late List<Object?> closed;
  late List<(String, Object?)> screen;
  final now = DateTime(2026, 12, 23, 14, 32);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    return loadFonts(always: true);
  });
  setUp(() {
    db = DatedDb(NativeDatabase.memory())..day = '2026-12-23';
    store = Keystore()..plugIn();
    manager = PasskeyManager()..plugIn();
    final api = ApiClient(
      Uri.parse('https://sicherung.example/'),
      client: () => MockClient((_) async => http.Response('', 500)),
    );
    link = FakeLink(db, Account(api, pauses: const []));
    updates = UpdateRun(FakeUpdater());
    closed = [];
    screen = [];
    messenger.setMockMethodCallHandler(screenChannel, (call) async {
      screen.add((call.method, call.arguments));
      return null;
    });
  });
  tearDown(() async {
    updates.dispose();
    store.unplug();
    manager.unplug();
    messenger.setMockMethodCallHandler(screenChannel, null);
    await db.close();
  });

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 1600,
    bool fetching = false,
  }) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => ServerScope(
          link: link,
          unlocker: FakeUnlocker(),
          updates: updates,
          child: RepaintBoundary(key: pictureFrame, child: page),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => closed.add(
                await Navigator.push<Object?>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ConnectScreen(fetching: fetching, now: () => now),
                  ),
                ),
              ),
              child: const Text('Los'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Los'));
    await tester.pumpAndSettle();
  }

  // der Titel der Seite heißt manchmal wie der Knopf
  Finder button(String word) => find.ancestor(of: find.text(word), matching: find.bySubtype<ButtonStyleButton>());

  Future<void> tap(WidgetTester tester, String word) async {
    final f = button(word).evaluate().isEmpty ? find.text(word) : button(word);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  bool on(WidgetTester tester, String word) => tester.widget<ButtonStyleButton>(button(word)).enabled;

  Future<void> login(WidgetTester tester, Object? answer) async {
    link.answers.add(answer);
    await tester.enterText(find.byType(TextField).at(0), mail);
    await tester.enterText(find.byType(TextField).at(1), 'geheim');
    await tester.enterText(find.byType(TextField).at(2), '123456');
    await tester.pump();
    final go = find.widgetWithText(FilledButton, 'Anmelden');
    await tester.ensureVisible(go);
    await tester.tap(go);
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Finder field(int group) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Gruppe $group'),
    matching: find.byType(TextField),
  );

  List<int> asked(WidgetTester tester) => [
    for (var i = 1; i <= 14; i++)
      if (field(i).evaluate().isNotEmpty) i,
  ];

  Future<void> copyGroups(WidgetTester tester) async {
    for (final group in asked(tester)) {
      await tester.enterText(field(group), text.split('-')[group - 1].toLowerCase());
    }
    await tester.pump();
  }

  Future<void> toCheck(WidgetTester tester) async {
    await open(tester);
    await login(tester, SetUp(text));
    await tap(tester, 'Abgleich einschalten');
    await tap(tester, 'Aufgeschrieben');
  }

  group('Einrichten', () {
    testWidgets('einschalten, aufschreiben, abtippen, hochladen', (tester) async {
      await open(tester);
      await login(tester, SetUp(text));
      expect(find.text('Einträge sichern'), findsOneWidget);
      expect(find.text('Nicht dabei sind Fotos, Gesundheitsakte, Hausapotheke, Wege und Wecker.'), findsOneWidget);
      await tap(tester, 'Abgleich einschalten');
      expect(find.text(keyNeeded), findsOneWidget);
      for (final group in text.split('-')) {
        expect(find.text(group), findsOneWidget);
      }
      expect(find.byType(SelectableText), findsNothing);
      await tap(tester, 'Aufgeschrieben');
      expect(asked(tester), hasLength(2));

      await tap(tester, 'Prüfen und einschalten');
      expect(find.textContaining('passen nicht. Vergleich sie mit deinem Zettel.'), findsOneWidget);
      await copyGroups(tester);
      expect(find.textContaining('passen nicht'), findsNothing);
      final [first, _] = asked(tester);
      await tester.enterText(field(first), 'ZZZZ');
      await tap(tester, 'Prüfen und einschalten');
      expect(find.text('Gruppe $first passt nicht. Vergleich sie mit deinem Zettel.'), findsOneWidget);
      expect(link.calls, ['login']);

      await copyGroups(tester);
      final sending = Completer<Object?>();
      link.answers.add(sending);
      await tap(tester, 'Prüfen und einschalten');
      expect(find.text('Einen Moment …'), findsOneWidget);
      link.show(LinkStep.claiming);
      await tester.pump();
      expect(find.byType(BackButton), findsNothing);
      await back(tester);
      expect(closed, isEmpty);
      link.show(LinkStep.sending);
      await tester.pump();
      expect(find.text('Deine Einträge werden gesichert …'), findsOneWidget);
      expect(screen, contains(('keepOn', true)));
      sending.complete(SyncEnd.done);
      await tester.pumpAndSettle();
      expect(closed, [true]);
      expect(find.text('Deine Einträge sind gesichert.'), findsOneWidget);
      expect(link.calls, ['login', 'setUp']);
      expect(screen.last, anyOf(('keepOn', false), ('secure', false)));
    });

    testWidgets('ohne Netz ist der Abgleich an, behauptet wird nicht mehr', (tester) async {
      await toCheck(tester);
      await copyGroups(tester);
      link.answers.add(SyncEnd.offline);
      await tap(tester, 'Prüfen und einschalten');
      expect(find.text('Der Abgleich ist an.'), findsOneWidget);
    });

    testWidgets('nebenbei weiter: die Seite geht zu, abgebrochen wird nichts', (tester) async {
      await toCheck(tester);
      await copyGroups(tester);
      final sending = Completer<Object?>();
      link.answers.add(sending);
      await tap(tester, 'Prüfen und einschalten');
      link.show(LinkStep.sending);
      await tester.pump();
      await tap(tester, 'Nebenbei weiter');
      expect(closed, [true]);
      sending.complete(SyncEnd.done);
      await tester.pumpAndSettle();
      expect(link.calls, ['login', 'setUp']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('scheitert es, geht derselbe Weg noch mal, ohne neues Abtippen', (tester) async {
      await toCheck(tester);
      await copyGroups(tester);
      link.answers.addAll([const LinkRefused(LinkFault.offline), SyncEnd.done]);
      await tap(tester, 'Prüfen und einschalten');
      expect(find.textContaining('Gerade kein Netz'), findsOneWidget);
      expect(find.text(unchanged), findsOneWidget);
      await tap(tester, 'Noch mal versuchen');
      expect(closed, [true]);
      expect(link.calls, ['login', 'setUp', 'setUp']);
    });

    testWidgets('Zurück geht eine Seite zurück, ganz hinaus meldet wieder ab', (tester) async {
      await toCheck(tester);
      final before = asked(tester);
      expect(before.toSet(), hasLength(2));
      await back(tester);
      expect(find.text('Aufgeschrieben'), findsOneWidget);
      await back(tester);
      expect(find.text('Abgleich einschalten'), findsOneWidget);
      await back(tester);
      expect(closed, [null]);
      expect(link.calls, ['login', 'cancel']);
    });

    testWidgets('nur anmelden, auch wenn das Handy es nicht speichern kann', (tester) async {
      await open(tester);
      await login(tester, SetUp(text));
      link.answers.add(const LinkRefused(LinkFault.keyUnreadable));
      await tap(tester, 'Nur anmelden');
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.textContaining('konnte die Anmeldung nicht speichern'), findsOneWidget);
      expect(find.widgetWithText(TextField, mail), findsOneWidget);
      await login(tester, SetUp(text));
      await tap(tester, 'Nur anmelden');
      expect(closed, [true]);
      expect(link.calls, ['login', 'signInOnly', 'login', 'signInOnly']);
    });

    testWidgets('nur anmelden ohne Netz: derselbe Weg geht gleich noch mal', (tester) async {
      await open(tester);
      await login(tester, SetUp(text));
      link.answers.add(const LinkRefused(LinkFault.offline));
      await tap(tester, 'Nur anmelden');
      expect(find.textContaining('konnte die Anmeldung nicht speichern'), findsNothing);
      expect(find.textContaining('Gerade kein Netz'), findsOneWidget);
      await tap(tester, 'Nur anmelden');
      expect(closed, [true]);
      expect(link.calls, ['login', 'signInOnly', 'signInOnly']);
    });

    testWidgets('der Schlüssel im Passwortmanager bekommt einen eigenen Namen', (tester) async {
      manager.answer = PlatformException(code: 'nein');
      await open(tester);
      await login(tester, SetUp(text));
      await tap(tester, 'Abgleich einschalten');
      await tap(tester, 'Im Passwortmanager speichern');
      expect(find.textContaining('hat den Schlüssel nicht angenommen'), findsOneWidget);
      manager.answer = true;
      await tap(tester, 'Im Passwortmanager speichern');
      expect(find.text('Der Schlüssel liegt im Passwortmanager.'), findsOneWidget);
      expect('${manager.asked.last}', allOf(contains('Wiederherstellungsschlüssel'), contains(text)));
    });
  });

  group('Passkey', () {
    const question = 'Nächstes Mal mit Passkey anmelden?';

    setUp(() {
      manager.able = true;
      link.offers = true;
    });

    testWidgets('kommt, sobald der Abgleich läuft', (tester) async {
      await open(tester);
      final comparing = Completer<Object?>();
      link.answers.addAll([const Continue(), comparing]);
      await tester.enterText(find.byType(TextField).at(0), mail);
      await tester.enterText(find.byType(TextField).at(1), 'geheim');
      await tester.enterText(find.byType(TextField).at(2), '123456');
      await tap(tester, 'Anmelden');
      expect(find.text(question), findsNothing);
      comparing.complete(SyncEnd.done);
      await tester.pumpAndSettle();
      expect(find.text('Deine Einträge sind gesichert.'), findsOneWidget);
      expect(find.text(question), findsOneWidget);
      expect(closed, isEmpty);
      await tap(tester, 'Nein danke');
      expect(closed, [true]);
      expect(link.calls, ['login', 'resume']);
    });

    testWidgets('kommt auch bei „Nebenbei weiter“ und bleibt, wenn das Sichern fertig ist', (tester) async {
      await toCheck(tester);
      await copyGroups(tester);
      final sending = Completer<Object?>();
      link.answers.add(sending);
      await tap(tester, 'Prüfen und einschalten');
      link.show(LinkStep.sending);
      await tester.pump();
      await tap(tester, 'Nebenbei weiter');
      expect(find.text(question), findsOneWidget);
      sending.complete(SyncEnd.done);
      await tester.pumpAndSettle();
      expect(find.text(question), findsOneWidget);
      link.answers.add(PasskeyEnd.made);
      await tap(tester, 'Passkey anlegen');
      expect(closed, [true]);
      expect(link.calls, ['login', 'setUp', 'addPasskey']);
    });

    testWidgets('nicht beim Holen vom Server, da öffnet sich die App neu', (tester) async {
      await open(tester, fetching: true);
      await login(tester, Fetch(server, broken: 0));
      await tap(tester, 'Vom Server holen');
      expect(find.textContaining('schließt sich kurz'), findsOneWidget);
      expect(find.text(question), findsNothing);
    });

    testWidgets('das Angebot passt auch bei 200 %', (tester) async {
      for (final look in Brightness.values) {
        for (final scale in [1.0, 2.0]) {
          closed.clear();
          await open(tester, look: look, scale: scale, height: 740);
          await takePicture(tester, 'login-${look.name}-$scale');
          await login(tester, SetUp(text));
          await tap(tester, 'Nur anmelden');
          expect(find.text(question), findsOneWidget);
          await takePicture(tester, 'angebot-${look.name}-$scale');
          // die Meldung „Angemeldet.“ liegt sonst noch über den Knöpfen
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
          link.answers.add(const LinkRefused(LinkFault.offline, leftover: true));
          await tap(tester, 'Passkey anlegen');
          expect(find.textContaining('Du kannst ihn dort löschen.'), findsOneWidget);
          await tester.ensureVisible(button('Nein danke'));
          await tester.pumpAndSettle();
          await takePicture(tester, 'netz-${look.name}-$scale');
          link.answers.add(const LinkRefused(LinkFault.signInAgain, leftover: true));
          await tap(tester, 'Passkey anlegen');
          await tester.ensureVisible(button('Weiter'));
          await tester.pumpAndSettle();
          await takePicture(tester, 'frist-${look.name}-$scale');
          await tap(tester, 'Weiter');
          expect(closed, [true]);
        }
      }
    });
  });

  group('Neues Handy', () {
    Future<void> toKey(WidgetTester tester, {bool unreadable = false}) async {
      await open(tester, fetching: true);
      await login(tester, NeedsKey(unreadable: unreadable));
    }

    testWidgets('Schlüssel eingeben, holen, neu öffnen', (tester) async {
      await toKey(tester);
      expect(find.textContaining('Vielleicht liegt er schon auf diesem Handy'), findsNothing);
      link.answers.add(const LinkRefused(LinkFault.typo));
      await tester.enterText(find.byType(TextField), 'abc');
      await tap(tester, 'Prüfen');
      expect(find.text('Da stimmt etwas nicht. Prüf die Gruppen noch mal.'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'abc'), findsOneWidget);
      link.answers.add(const LinkRefused(LinkFault.wrongKey));
      await tap(tester, 'Prüfen');
      expect(find.textContaining('gehört aber nicht zu diesen Einträgen'), findsOneWidget);
      link.answers.add(Fetch(server, broken: 0));
      await tap(tester, 'Prüfen');

      expect(
        find.text('Auf deinem Server: 1.234 Einträge. Letzter Eintrag: 20.\u00a0Dezember, 09:05.'),
        findsOneWidget,
      );
      expect(find.text('Was du danach auf dem alten Handy eingetragen hast, fehlt hier.'), findsOneWidget);
      final taking = Completer<Object?>();
      link.answers.add(taking);
      link.gaps.add(full);
      await tap(tester, 'Vom Server holen');
      expect(find.text('Trotzdem holen'), findsNothing);
      link.show(LinkStep.switching);
      await tester.pump();
      expect(find.byType(BackButton), findsNothing);
      taking.complete(null);
      await tester.pumpAndSettle();
      expect(find.textContaining('schließt sich kurz und öffnet sich wieder'), findsOneWidget);
      await back(tester);
      expect(closed, isEmpty);
      expect(link.calls.last, 'takeServer');
    });

    testWidgets('liegt dort noch nichts, übernimmt es nicht ungefragt', (tester) async {
      await toKey(tester);
      link.answers.add(const NothingYet());
      await tester.enterText(find.byType(TextField), text);
      await tap(tester, 'Prüfen');
      expect(link.calls, ['login', 'recover $text']);
      expect(find.text('Auf deinem Server liegt noch nichts zum Holen.'), findsOneWidget);
      expect(find.textContaining('sichert das andere nichts mehr'), findsOneWidget);
      await tap(tester, 'Neu anmelden');
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(link.calls.last, 'cancel');

      await login(tester, const NothingYet());
      link.answers.add(SyncEnd.done);
      await tap(tester, 'Mit diesem Handy anfangen');
      expect(link.calls.last, 'resume');
      expect(closed, [true]);
    });

    testWidgets('auch über die Seite „Server“ kommt erst die Frage', (tester) async {
      await open(tester);
      await login(tester, const NothingYet());
      expect(link.calls, ['login']);
      expect(find.text('Einträge sichern'), findsOneWidget);
      expect(find.text('Ein anderes Handy hat auf deinem Server schon angefangen.'), findsOneWidget);
      expect(find.text('Auf deinem Server liegt noch nichts zum Holen.'), findsNothing);
      link.answers.add(SyncEnd.done);
      await tap(tester, 'Mit diesem Handy anfangen');
      expect(link.calls, ['login', 'resume']);
    });

    testWidgets('sicherte schon dieses Handy, geht es auch beim Holen ohne Frage weiter', (tester) async {
      await open(tester, fetching: true);
      link.answers.addAll([const Continue(), SyncEnd.done]);
      await tester.enterText(find.byType(TextField).at(0), mail);
      await tester.enterText(find.byType(TextField).at(1), 'geheim');
      await tester.enterText(find.byType(TextField).at(2), '123456');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Anmelden'));
      await tester.pumpAndSettle();
      expect(link.calls, ['login', 'resume']);
    });

    testWidgets('alles defekt: das steht schon vor dem Holen da', (tester) async {
      await open(tester, fetching: true);
      await login(tester, const Fetch((last: null, count: 0, waiting: null), broken: 7));
      expect(find.textContaining('0 Einträge'), findsNothing);
      expect(find.text('Auf deinem Server lässt sich kein Eintrag öffnen.'), findsOneWidget);
      expect(find.text('7 Datensätze dort lassen sich nicht öffnen.'), findsOneWidget);
    });

    testWidgets('unlesbarer Schlüssel, und was hilft, wenn man ihn nicht hat', (tester) async {
      await toKey(tester, unreadable: true);
      expect(find.textContaining('Vielleicht liegt er schon auf diesem Handy'), findsOneWidget);
      expect(find.textContaining('reset-keys'), findsNothing);
      await tap(tester, 'Ich habe ihn nicht');
      expect(find.textContaining('reset-keys'), findsOneWidget);
      expect(find.textContaining('„Schlüssel zeigen“'), findsOneWidget);
    });

    testWidgets('Lesen abbrechen: der Schlüssel bleibt stehen', (tester) async {
      await toKey(tester);
      final reading = Completer<Object?>();
      link.answers.add(reading);
      await tester.enterText(find.byType(TextField), 'abc');
      await tap(tester, 'Prüfen');
      link.show(LinkStep.reading, 1500);
      await tester.pump();
      expect(find.text('Dein Server wird gelesen … 1.500 Datensätze bisher.'), findsOneWidget);
      await tap(tester, 'Abbrechen');
      expect(find.text('Wird abgebrochen …'), findsOneWidget);
      expect(on(tester, 'Abbrechen'), isFalse);
      reading.complete(const LinkRefused(LinkFault.paused));
      await tester.pumpAndSettle();
      expect(find.textContaining('im Hintergrund'), findsNothing);
      expect(find.widgetWithText(TextField, 'abc'), findsOneWidget);
      expect(link.calls, ['login', 'recover abc', 'stop']);
    });

    testWidgets('verlassen, während gelesen wird, meldet danach ab', (tester) async {
      await toKey(tester);
      final reading = Completer<Object?>();
      link.answers.add(reading);
      await tester.enterText(find.byType(TextField), 'abc');
      await tap(tester, 'Prüfen');
      await back(tester);
      expect(closed, [null]);
      reading.complete(const LinkRefused(LinkFault.paused));
      await tester.pumpAndSettle();
      expect(link.calls.last, 'cancel');
      expect(tester.takeException(), isNull);
    });

    testWidgets('was schon auf der Seite stand, wird nicht noch einmal gefragt, Neues schon', (tester) async {
      const few = (last: null, count: 40, waiting: 7);
      await open(tester);
      await login(tester, const Fetch(few, broken: 0));
      expect(find.textContaining('7 Änderungen vom anderen Handy fehlen dort noch.'), findsOneWidget);
      link.gaps.add((left: {}, cleared: {}, broken: {}, unsent: 7));
      await tap(tester, 'Vom Server holen');
      expect(link.calls.last, 'takeServer');

      await open(tester);
      await login(tester, const Fetch(few, broken: 0));
      link.gaps.add((left: {'completions': 2}, cleared: {'tasks': 1}, broken: {}, unsent: null));
      await tap(tester, 'Vom Server holen');
      expect(find.text('Nicht alles kommt mit.'), findsOneWidget);
      expect(find.textContaining('2 Einträge passen nicht hinein oder lassen sich nicht lesen'), findsOneWidget);
      expect(find.textContaining('Bei einem Eintrag fehlt eine Verknüpfung'), findsOneWidget);
      expect(find.textContaining('hat nicht gemeldet, ob es fertig war'), findsOneWidget);
      expect(find.text('Bisher ist nichts geändert.'), findsOneWidget);
      await tap(tester, 'Noch nicht');
      expect(find.text('Trotzdem holen'), findsNothing);
      expect(on(tester, 'Vom Server holen'), isTrue);

      link.gaps.add((left: {'completions': 2}, cleared: {}, broken: {}, unsent: 7));
      await tap(tester, 'Vom Server holen');
      await back(tester);
      expect(find.text('Trotzdem holen'), findsNothing);
      link.gaps.add((left: {'completions': 2}, cleared: {}, broken: {}, unsent: 7));
      await tap(tester, 'Vom Server holen');
      await tap(tester, 'Trotzdem holen');
      expect(link.calls.last, 'takeServer');
    });

    testWidgets('defekte Datensätze: ohne sie oder zurück', (tester) async {
      await open(tester);
      await login(tester, Fetch(server, broken: 3));
      const refused = LinkRefused(LinkFault.broken, count: 3, broken: {'tasks': 1, 'meals': 2});
      link.answers.add(refused);
      await tap(tester, 'Vom Server holen');
      expect(find.textContaining('3 Datensätze auf dem Server lassen sich nicht öffnen'), findsOneWidget);
      expect(find.textContaining('Essen und Einkauf\u00a0(2)'), findsOneWidget);
      await tap(tester, 'Zurück');
      expect(on(tester, 'Vom Server holen'), isTrue);
      link.answers.addAll([refused, null]);
      await tap(tester, 'Vom Server holen');
      await tap(tester, 'Ohne diese 3 Datensätze holen');
      expect(link.calls.last, 'takeServer ohne');
    });

    testWidgets('abbrechen beim Kopieren führt zurück, und nichts ist anders', (tester) async {
      await open(tester);
      await login(tester, Fetch(server, broken: 0));
      final taking = Completer<Object?>();
      link.answers.add(taking);
      await tap(tester, 'Vom Server holen');
      link.show(LinkStep.copying);
      await tester.pump();
      await back(tester);
      expect(find.text('Wird abgebrochen …'), findsOneWidget);
      taking.complete(const LinkRefused(LinkFault.paused));
      await tester.pumpAndSettle();
      expect(find.text('Abgebrochen. $unchanged'), findsOneWidget);
      expect(link.calls, ['login', 'takeServer', 'stop']);
    });
  });

  group('Welcher Stand', () {
    testWidgets('der neuere ist gewählt, die Folge steht als Satz da', (tester) async {
      await open(tester);
      await login(tester, Choose(phone: phone, server: server, broken: 0));
      expect(find.text('Zuletzt: heute, 08:00'), findsOneWidget);
      expect(find.text('Was nur auf dem Server steht, gilt danach nicht mehr.'), findsOneWidget);
      expect(find.text('Erst Sicherung speichern'), findsNothing);
      await tap(tester, 'Vom Server');
      expect(find.textContaining('Dazu gehört, was noch nicht gesichert ist.'), findsOneWidget);
      expect(find.text('Erst Sicherung speichern'), findsOneWidget);
      await tap(tester, 'Diesen Stand nehmen');
      expect(link.calls.last, 'takeServer');

      await open(tester);
      await login(tester, Choose(phone: phone, server: server, broken: 0));
      link.gaps.add((left: {'tasks': 1}, cleared: {}, broken: {'meals': 1}, unsent: 0));
      link.answers.add(SyncEnd.done);
      await tap(tester, 'Diesen Stand nehmen');
      expect(find.text('Nicht alles vom Server passt in die Reserve.'), findsOneWidget);
      await tap(tester, 'Trotzdem hochladen');
      expect(link.calls.last, 'sendPhone');
      expect(closed, [true]);
    });

    testWidgets('ist der Server neuer, ist er gewählt', (tester) async {
      await open(tester);
      await login(tester, Choose(phone: server, server: phone, broken: 0));
      expect(find.text('Erst Sicherung speichern'), findsOneWidget);
    });

    testWidgets('nach einer eingespielten Sicherung ist unbekannt, was hier wartet', (tester) async {
      await open(tester);
      await login(tester, Choose(phone: (last: phone.last, count: 12, waiting: null), server: server, broken: 0));
      expect(find.text('Ob davon etwas noch nicht gesichert ist, weiß Kriegich nicht.'), findsOneWidget);
      await tap(tester, 'Vom Server');
      expect(find.textContaining('Vielleicht ist etwas dabei, das noch nicht gesichert ist.'), findsOneWidget);
    });

    testWidgets('defekte Datensätze stehen dabei, und gewählt ist dann nichts', (tester) async {
      await open(tester);
      await login(tester, Choose(phone: phone, server: (last: null, count: 0, waiting: null), broken: 7));
      expect(find.text('Noch kein Eintrag'), findsNothing);
      expect(find.text('0 Einträge'), findsNothing);
      expect(find.text('Kein Eintrag lässt sich öffnen'), findsOneWidget);
      expect(find.text('7 Datensätze dort lassen sich nicht öffnen.'), findsOneWidget);
      expect(on(tester, 'Diesen Stand nehmen'), isFalse);
      link.answers.add(SyncEnd.done);
      await tap(tester, 'Von diesem Handy');
      await tap(tester, 'Diesen Stand nehmen');
      expect(link.calls, ['login', 'sendPhone']);

      await open(tester);
      await login(tester, Choose(phone: phone, server: server, broken: 1));
      expect(find.text('1.234 Einträge'), findsOneWidget);
      expect(find.text('1 Datensatz dort lässt sich nicht öffnen.'), findsOneWidget);
      expect(on(tester, 'Diesen Stand nehmen'), isFalse);
    });

    testWidgets('dasselbe Handy macht ohne Frage weiter', (tester) async {
      await open(tester);
      link.answers.add(SyncEnd.done);
      // die Antwort auf login kommt zuerst
      link.answers.insert(0, const Continue());
      await tester.enterText(find.byType(TextField).at(0), mail);
      await tester.enterText(find.byType(TextField).at(1), 'geheim');
      await tester.enterText(find.byType(TextField).at(2), '123456');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Anmelden'));
      await tester.pumpAndSettle();
      expect(link.calls, ['login', 'resume']);
      expect(closed, [true]);
    });
  });

  group('Jeder Fehler sagt, was los ist und was hilft', () {
    const lines = {
      LinkFault.offline: 'Gerade kein Netz',
      LinkFault.untrusted: 'Datum und Uhrzeit',
      LinkFault.server: 'antwortet gerade nicht richtig',
      LinkFault.badLogin: 'stimmen nicht',
      LinkFault.tooMany: 'Ab 14:41 Uhr geht es wieder.',
      LinkFault.signInAgain: 'Melde dich noch mal an.',
      LinkFault.typo: 'Prüf die Gruppen noch mal.',
      LinkFault.wrongKey: 'Hast du noch einen anderen?',
      LinkFault.passkeysFull: 'schon fünf Passkeys',
      LinkFault.keyUnreadable: 'Starte dein Handy neu',
      LinkFault.newer: 'Bitte aktualisiere Kriegich zuerst.',
      LinkFault.broken: 'Ein Datensatz auf dem Server lässt sich nicht öffnen',
      LinkFault.allBroken: 'kein einziger Datensatz',
      LinkFault.noSpace: 'Zu wenig Platz',
      LinkFault.wakeSoon: 'klingelt dein Wecker',
      LinkFault.paused: 'im Hintergrund',
      LinkFault.busy: 'Der letzte Versuch läuft noch.',
      LinkFault.failed: 'Das hat nicht geklappt.',
    };
    const ways = {
      LinkFault.signInAgain: 'Neu anmelden',
      LinkFault.newer: 'Nach Update suchen',
      LinkFault.broken: 'Ohne diesen Datensatz holen',
      LinkFault.allBroken: 'Zurück',
    };
    for (final fault in LinkFault.values) {
      testWidgets('beim Holen: ${fault.name}', (tester) async {
        await open(tester);
        await login(tester, Fetch(server, broken: 0));
        link.answers.add(
          LinkRefused(
            fault,
            count: 1,
            broken: const {'meals': 1},
            retryAfter: const Duration(minutes: 9),
            cause: fault == LinkFault.failed ? 'SqliteException 13' : null,
          ),
        );
        await tap(tester, 'Vom Server holen');
        expect(find.textContaining(lines[fault]!), findsOneWidget);
        expect(find.text(unchanged), findsOneWidget);
        expect(on(tester, ways[fault] ?? 'Vom Server holen'), isTrue);
        expect(find.byType(FilledButton), fault == LinkFault.allBroken ? findsNothing : findsOneWidget);
        expect(find.text('Fehler: SqliteException 13'), fault == LinkFault.failed ? findsOneWidget : findsNothing);
        if (fault == LinkFault.signInAgain) {
          await tap(tester, 'Neu anmelden');
          expect(find.byType(LoginScreen), findsOneWidget);
          expect(link.calls.last, 'cancel');
        }
      });
    }
  });

  group('Aussehen', () {
    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        final kind = '${look.name}-${(scale * 100).round()}';
        testWidgets('passt auf 360 dp, $kind', (tester) async {
          final talk = tester.ensureSemantics();
          Future<void> fits(String name) async {
            tester.view.physicalSize = Size(360, scale == 1 ? 740 : 1500);
            await tester.pump(const Duration(seconds: 1));
            await takePicture(tester, 'verbinden-$name-$kind');
            expect(tester.takeException(), isNull, reason: name);
            tester.view.physicalSize = const Size(360, 3200);
            await tester.pump(const Duration(seconds: 1));
            await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
            await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }

          Future<void> start(Next next) async {
            await open(tester, scale: scale, look: look, height: 3200);
            await login(tester, next);
          }

          await start(SetUp(text));
          await fits('angebot');
          await tap(tester, 'Abgleich einschalten');
          await fits('schluessel');
          await tap(tester, 'Aufgeschrieben');
          await tap(tester, 'Prüfen und einschalten');
          await fits('abtippen');
          await copyGroups(tester);
          final sending = Completer<Object?>();
          link.answers.add(sending);
          await tap(tester, 'Prüfen und einschalten');
          link.show(LinkStep.sending);
          await fits('senden');
          sending.complete(SyncEnd.done);
          await tester.pumpAndSettle();

          await start(const NeedsKey(unreadable: true));
          await tap(tester, 'Ich habe ihn nicht');
          await tester.enterText(find.byType(TextField), text);
          link.answers.add(const LinkRefused(LinkFault.wrongKey));
          await tap(tester, 'Prüfen');
          await fits('eingeben');

          await start(Fetch((last: server.last, count: 1234, waiting: null), broken: 0));
          await fits('holen');
          link.gaps.add((left: {'completions': 2, 'meals': 1}, cleared: {'tasks': 3}, broken: {}, unsent: null));
          await tap(tester, 'Vom Server holen');
          await fits('luecken');
          await tap(tester, 'Noch nicht');
          link.answers.add(const LinkRefused(LinkFault.broken, count: 3, broken: {'tasks': 1, 'meals': 2}));
          await tap(tester, 'Vom Server holen');
          await fits('defekt');
          await tap(tester, 'Ohne diese 3 Datensätze holen');
          await fits('neustart');

          await start(Choose(phone: phone, server: server, broken: 0));
          await fits('wahl');
          await tap(tester, 'Vom Server');
          final reading = Completer<Object?>();
          await fits('wahl-server');
          link.answers.add(reading);
          await tap(tester, 'Diesen Stand nehmen');
          link.show(LinkStep.reading, 1500);
          await fits('lesen');
          reading.complete(const LinkRefused(LinkFault.offline));
          await tester.pumpAndSettle();
          await fits('fehler');

          await start(Choose(phone: (last: phone.last, count: 12, waiting: null), server: server, broken: 2));
          await fits('wahl-offen');
          await tap(tester, 'Vom Server');
          await fits('wahl-unbekannt');
          await start(Choose(phone: phone, server: (last: null, count: 0, waiting: 0), broken: 7));
          await fits('wahl-defekt');
          await start(const Fetch((last: null, count: 0, waiting: 0), broken: 7));
          await fits('holen-defekt');
          await open(tester, scale: scale, look: look, height: 3200, fetching: true);
          await login(tester, const NothingYet());
          await fits('leer');
          await start(const NothingYet());
          await fits('leer-server');
          talk.dispose();
        });
      }
    }
  });
}
