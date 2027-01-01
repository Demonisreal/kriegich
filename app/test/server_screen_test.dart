import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/account/connect_screen.dart';
import 'package:schritt/features/account/key_steps.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/account/server_screen.dart';
import 'package:schritt/features/account/server_stand.dart';
import 'package:schritt/lock/unlocker.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/link.dart';
import 'package:schritt/sync/store.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/update/update_run.dart';

import 'fake_link.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'passkey_manager.dart';
import 'pictures.dart';

const mail = 'ich@example.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late FakeLink link;
  late Keystore store;
  late FakeUnlocker unlocker;
  late UpdateRun updates;
  final now = DateTime(2026, 12, 23, 14, 45);
  late DateTime clock;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    return loadFonts(always: true);
  });
  setUp(() {
    PasskeyManager().plugIn();
    clock = now;
    db = DatedDb(NativeDatabase.memory())..day = '2026-12-23';
    store = Keystore()..plugIn();
    store.entries.addAll({'sync_refresh': 'r0', 'sync_email': mail});
    final api = ApiClient(
      Uri.parse('https://sicherung.example/'),
      client: () => MockClient((_) async => http.Response('', 500)),
    );
    link = FakeLink(db, Account(api, pauses: const []));
    unlocker = FakeUnlocker();
    updates = UpdateRun(FakeUpdater());
  });
  tearDown(() async {
    PasskeyManager().unplug();
    updates.dispose();
    store.unplug();
    await db.close();
  });

  // der Stand, wie ihn der Sender hinterlässt
  Future<void> left(
    SyncPhase phase, {
    DateTime? ok,
    String? error,
    int waiting = 0,
    int stuck = 0,
    int broken = 0,
    int surplus = 0,
    bool checking = false,
    bool clearing = false,
    DateTime? due,
  }) async {
    await db.customStatement(
      'UPDATE sync_state SET phase = ?, slot = 1, epoch = phase, email = ?, broken = ?, surplus = ?, last_ok_at = NULL, '
      'last_error = NULL, checking = ?, clearing = ?, check_due = ? WHERE id = 1',
      [
        phase.text,
        mail,
        broken,
        surplus,
        checking ? 1 : 0,
        clearing ? 1 : 0,
        (due ?? DateTime(2027)).millisecondsSinceEpoch ~/ 1000,
      ],
    );
    if (ok != null) await link.syncer.store.succeeded(ok);
    if (error != null) await link.syncer.store.note(error);
    await db.customStatement('DELETE FROM outbox');
    for (var i = 0; i < waiting + stuck; i++) {
      final day = i.isEven ? '2026-12-23' : '2026-12-07';
      await db.customStatement(
        "INSERT OR REPLACE INTO rooms (id, name, position, updated_at) VALUES (?, 'Küche', 0, ?)",
        ['raum-$i', '${day}T10:00:00.000Z'],
      );
      await db.customStatement("INSERT OR REPLACE INTO outbox (tbl, row_key, stuck) SELECT 'rooms', 'raum-$i', ?", [
        i < stuck ? 1 : 0,
      ]);
    }
  }

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 2400,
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
          unlocker: unlocker,
          updates: updates,
          child: RepaintBoundary(key: pictureFrame, child: page),
        ),
        home: ServerScreen(link.syncer.account, foodOn: true, now: () => clock),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder saying(String text) => find.textContaining(text);

  Future<void> tap(WidgetTester tester, String word) async {
    await tester.ensureVisible(find.text(word));
    await tester.pumpAndSettle();
    await tester.tap(find.text(word));
    await tester.pumpAndSettle();
  }

  final ok = DateTime(2026, 12, 23, 14, 32);

  group('läuft', () {
    testWidgets('alles gesichert', (tester) async {
      await left(SyncPhase.active, ok: ok);
      await open(tester);
      for (final line in [
        mail,
        'Zuletzt gesichert: heute, 14:32',
        'Alles ist gesichert.',
        'Öffnest du Kriegich 90 Tage lang nicht, meldest du dich danach neu an.',
      ]) {
        expect(find.text(line), findsOneWidget, reason: line);
      }
      expect(saying('Nicht dabei sind Fotos, Gesundheitsakte, Hausapotheke, Wege und Wecker.'), findsOneWidget);
      expect(find.text('Noch nicht gesichert'), findsNothing);
      expect(find.byType(FilledButton), findsOneWidget);
    });

    testWidgets('solange verglichen wird, heißt es nicht „gesichert“', (tester) async {
      for (final (name, check) in [
        ('läuft', () => left(SyncPhase.active, ok: ok, checking: true)),
        ('nach „Von diesem Handy“', () => left(SyncPhase.active, ok: ok, clearing: true)),
        ('fällig', () => left(SyncPhase.active, ok: ok, due: now)),
      ]) {
        await check();
        await open(tester);
        expect(find.text('Alles ist gesichert.'), findsNothing, reason: name);
        expect(saying('Wird noch verglichen.'), findsOneWidget, reason: name);
        expect(serverLine(await standOf(link, link.syncer.account), now), endsWith('Wird noch verglichen'));
      }
      expect(find.text('Zuletzt gesichert: heute, 14:32'), findsOneWidget);

      await left(SyncPhase.active, ok: ok, clearing: true, waiting: 2);
      await open(tester);
      expect(find.text('2 Änderungen sind noch nicht gesichert. Der Rest wird noch verglichen.'), findsOneWidget);
      expect(find.text('Noch nicht ganz gesichert'), findsOneWidget);
    });

    testWidgets('was wartet, steht nach Bereich und Tag da', (tester) async {
      await left(SyncPhase.active, ok: ok, waiting: 3);
      await open(tester);
      expect(find.text('3 Änderungen sind noch nicht gesichert.'), findsOneWidget);
      await tap(tester, 'Noch nicht gesichert');
      expect(find.text('Aufgaben und Alltag'), findsOneWidget);
      expect(find.text('heute: 2 · 7.\u00a0Dezember: 1'), findsOneWidget);
    });

    testWidgets('abgelehnt, defekt und überzählig sagen, was zu tun ist', (tester) async {
      await left(SyncPhase.active, ok: ok, stuck: 1, broken: 2, surplus: 1);
      await open(tester);
      expect(find.text('Alles andere ist gesichert.'), findsOneWidget);
      expect(saying('1 Eintrag lässt sich nicht sichern: Aufgaben und Alltag. Änderst du ihn'), findsOneWidget);
      expect(saying('2 Datensätze auf dem Server lassen sich nicht öffnen.'), findsOneWidget);
      expect(saying('1 Eintrag steht nur auf dem Server.'), findsOneWidget);

      await left(SyncPhase.active, ok: ok, stuck: 1, waiting: 2);
      await open(tester);
      await tap(tester, 'Noch nicht gesichert');
      expect(find.text('heute: 2 · 7.\u00a0Dezember: 1'), findsOneWidget);
    });

    for (final (error, line) in const [
      ('offline', 'Gerade keine Verbindung.'),
      ('refused', 'Der Server antwortet nicht wie erwartet.'),
      ('key', 'Starte dein Handy neu'),
      ('newer', 'Bitte aktualisiere Kriegich zuerst.'),
      ('failed', 'Kriegich versucht es wieder.'),
    ]) {
      testWidgets('letzter Fehler: $error', (tester) async {
        await left(SyncPhase.active, error: error, waiting: 1);
        await open(tester);
        expect(find.text('Noch nicht ganz gesichert'), findsOneWidget);
        expect(saying(line), findsOneWidget);
        expect(saying('Deine Einträge sind auf dem Handy gespeichert.'), findsOneWidget);
        expect(find.text(error == 'newer' ? 'Nach Update suchen' : 'Jetzt sichern'), findsOneWidget);
      });
    }

    testWidgets('ein Lauf im Hintergrund ändert die offene Seite', (tester) async {
      await left(SyncPhase.active, waiting: 1);
      await open(tester);
      expect(find.text('1 Änderung ist noch nicht gesichert.'), findsOneWidget);
      // ohne Schlüssel im Speicher endet jeder Lauf sofort
      await tester.tap(find.text('Jetzt sichern'));
      // der Lauf gehört zur echten Zeit, die Seite zur Uhr des Tests
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(saying('Der Schlüssel ist gerade nicht lesbar.'), findsOneWidget);
    });

    testWidgets('den Schlüssel gibt es nur nach dem Entsperren', (tester) async {
      await left(SyncPhase.active, ok: ok);
      await open(tester);
      for (final (next, line) in [
        (Unlock.noLock, 'Dafür braucht dein Handy eine Displaysperre.'),
        (Unlock.wait, 'Zu viele Versuche. Warte kurz, dann geht es wieder.'),
        (Unlock.pin, 'Nimm die PIN deines Handys.'),
        (Unlock.failed, 'Das hat nicht geklappt. Versuch es noch mal.'),
      ]) {
        unlocker.next = next;
        await tap(tester, 'Schlüssel zeigen');
        expect(find.text(line), findsOneWidget);
      }
      unlocker.next = Unlock.cancelled;
      await tap(tester, 'Schlüssel zeigen');
      expect(link.calls, isEmpty);

      unlocker.next = Unlock.done;
      link.answers.addAll([const LinkRefused(LinkFault.keyUnreadable), 'AB10-AB11-AB12']);
      await tap(tester, 'Schlüssel zeigen');
      expect(saying('Starte dein Handy neu'), findsOneWidget);
      await tap(tester, 'Schlüssel zeigen');
      expect(find.byType(KeyAgain), findsOneWidget);
      expect(find.text('AB11'), findsOneWidget);
      await tap(tester, 'Fertig');
      expect(find.byType(KeyAgain), findsNothing);
    });

    testWidgets('nach mehr als einer Minute im Hintergrund geht der gezeigte Schlüssel zu', (tester) async {
      await left(SyncPhase.active, ok: ok);
      await open(tester);
      link.answers.add('AB10-AB11-AB12');
      await tap(tester, 'Schlüssel zeigen');
      expect(find.text('AB11'), findsOneWidget);
      Future<void> away(Duration gone) async {
        for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        clock = clock.add(gone);
        for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pumpAndSettle();
      }

      // zweimal in den Passwortmanager und zurück
      await away(const Duration(seconds: 50));
      await away(const Duration(seconds: 50));
      expect(find.text('AB11'), findsOneWidget);
      await away(const Duration(seconds: 61));
      expect(find.byType(KeyAgain), findsNothing);
      expect(find.byType(ServerScreen), findsOneWidget);
    });

    testWidgets('abmelden, während noch hochgeladen wird', (tester) async {
      await left(SyncPhase.active, ok: ok);
      await open(tester);
      link.answers.add(const LinkRefused(LinkFault.busy));
      await tap(tester, 'Abmelden');
      await tester.tap(find.widgetWithText(TextButton, 'Abmelden'));
      await tester.pumpAndSettle();
      expect(find.text('Gerade wird noch gesichert. Melde dich danach ab.'), findsOneWidget);
      expect(store.entries.keys, contains('sync_email'));
    });

    testWidgets('abmelden sagt, dass nichts mehr gesichert wird', (tester) async {
      await left(SyncPhase.active, ok: ok);
      await open(tester);
      await tap(tester, 'Abmelden');
      expect(saying('Danach wird nichts mehr gesichert, bis du dich neu anmeldest.'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Abmelden'));
      await tester.pumpAndSettle();
      expect(link.calls, ['signOut']);
      expect(store.entries.keys, isNot(contains('sync_email')));
    });
  });

  group('läuft nicht', () {
    testWidgets('abgemeldet: die Einträge bleiben, neu anmelden mit der alten E-Mail', (tester) async {
      await left(SyncPhase.signedOut, ok: DateTime(2026, 12, 22, 9), waiting: 2);
      await open(tester);
      expect(find.text('Bitte melde dich neu an. Dann wird weiter gesichert.'), findsOneWidget);
      expect(find.text('Zuletzt gesichert: gestern, 09:00'), findsOneWidget);
      expect(
        find.text('2 Änderungen sind noch nicht gesichert. Deine Einträge sind auf dem Handy gespeichert.'),
        findsOneWidget,
      );
      await tap(tester, 'Neu anmelden');
      expect(find.widgetWithText(TextField, mail), findsOneWidget);
    });

    testWidgets('auf einem anderen Handy: zurückholen fragt nach dem Stand', (tester) async {
      await left(SyncPhase.moved, ok: ok, waiting: 1);
      await open(tester);
      expect(find.text('Kriegich läuft jetzt auf einem anderen Handy.'), findsOneWidget);
      expect(saying('1 Änderung ist noch nicht gesichert.'), findsOneWidget);
      expect(saying('den Stand vom anderen Handy oder den von diesem'), findsOneWidget);
      expect(saying('Warst du das nicht? Setz zuerst auf deinem Server Passwort und Code neu'), findsOneWidget);
      await tap(tester, 'Hierher zurückholen');
      expect(find.byType(ConnectScreen), findsOneWidget);
    });

    testWidgets('fehlt der Vergleich noch, ist unbekannt, was dort fehlt', (tester) async {
      for (final phase in [SyncPhase.moved, SyncPhase.signedOut]) {
        for (final (name, stop) in [
          ('mittendrin', () => left(phase, ok: ok, checking: true)),
          ('vorher', () => left(phase, ok: ok, clearing: true)),
          ('nie', () => left(phase, ok: ok, due: DateTime.fromMillisecondsSinceEpoch(0))),
        ]) {
          await stop();
          await open(tester);
          expect(saying('Bisher fehlt dort nichts von hier.'), findsNothing, reason: name);
          expect(saying('Ob auf dem Server etwas von hier fehlt, weiß Kriegich nicht.'), findsOneWidget, reason: name);
        }
        await left(phase, ok: ok, clearing: true, waiting: 1);
        await open(tester);
        expect(
          saying('1 Änderung ist noch nicht gesichert. Vielleicht fehlt auf dem Server noch mehr.'),
          findsOneWidget,
        );
      }
      // der nächste Vergleich wäre längst dran, bis zur Übernahme fehlte aber nichts
      await left(SyncPhase.moved, ok: ok, due: DateTime(2026, 12));
      await open(tester);
      expect(saying('Bisher fehlt dort nichts von hier.'), findsOneWidget);
    });

    testWidgets('den Schlüssel gibt es auch nach dem Abmelden noch', (tester) async {
      store.entries.remove('sync_refresh');
      for (final phase in [SyncPhase.signedOut, SyncPhase.moved]) {
        await left(phase, ok: ok);
        await open(tester);
        expect(find.text('Abmelden'), findsNothing);
        link.answers.add('AB10-AB11-AB12');
        await tap(tester, 'Schlüssel zeigen');
        expect(find.text('AB11'), findsOneWidget, reason: phase.name);
      }
    });

    testWidgets('nach einer eingespielten Sicherung ist er aus, nicht „nie an“', (tester) async {
      store.entries
        ..clear()
        ..addAll({'sync_key_1': 'x'});
      await open(tester);
      expect(saying('Der Abgleich ist aus.'), findsOneWidget);
      expect(find.text('Neu anmelden'), findsOneWidget);
    });
  });

  group('Aussehen', () {
    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        final kind = '${look.name}-${(scale * 100).round()}';
        testWidgets('passt auf 360 dp, $kind', (tester) async {
          final talk = tester.ensureSemantics();
          Future<void> fits(String name, {bool unfold = false}) async {
            await open(tester, scale: scale, look: look, height: 3600);
            if (unfold) await tap(tester, 'Noch nicht gesichert');
            tester.view.physicalSize = Size(360, scale == 1 ? 900 : 1700);
            await tester.pumpAndSettle();
            await takePicture(tester, 'server-$name-$kind');
            expect(tester.takeException(), isNull, reason: name);
            tester.view.physicalSize = const Size(360, 3600);
            await tester.pumpAndSettle();
            await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
            await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }

          await fits('fotos');
          await left(SyncPhase.active, ok: ok);
          await fits('ruhig');
          await left(SyncPhase.active, ok: ok, clearing: true, waiting: 2);
          await fits('vergleich');
          await left(SyncPhase.active, ok: ok, error: 'offline', waiting: 12, stuck: 2, broken: 1, surplus: 3);
          await fits('viel', unfold: true);
          await left(SyncPhase.active, error: 'newer', waiting: 4);
          await fits('update');
          await left(SyncPhase.signedOut, ok: ok, waiting: 2);
          await fits('abgemeldet');
          await left(SyncPhase.moved, ok: ok, waiting: 2);
          await fits('anderswo', unfold: true);
          await left(SyncPhase.moved, ok: ok, clearing: true);
          await fits('unbekannt');
          talk.dispose();
        });
      }
    }
  });
}
