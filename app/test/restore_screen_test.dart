import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/key.dart' show KeyMissing, KeyUnreadable;
import 'package:schritt/data/restore.dart';
import 'package:schritt/features/help/hotlines.dart';
import 'package:schritt/features/restore/restore_screen.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/features/settings/backup_screen.dart';
import 'package:schritt/features/start/locked_out_screen.dart';
import 'package:schritt/features/today/onboarding.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/update/update_run.dart';

import 'fakes.dart';
import 'pictures.dart';

const words = 'anker-birke-dose-eule-fluss-garten';
final now = DateTime(2026, 12, 22, 9, 30);

AlarmRow alarm(int at, {int weekdays = 31, int count = 1, int gap = 5}) => AlarmRow(
  id: '$at',
  timeMin: at,
  weekdays: weekdays,
  targetId: 't',
  escapeMin: 5,
  on: true,
  count: count,
  gapMin: gap,
  shuffle: true,
  updatedAt: DateTime(2026),
);

HealthLook akteOf(Set<String> marks, {DateTime? last}) => (own: marks.isNotEmpty, last: last, marks: marks);

BackupLook contents({
  int tasks = 38,
  List<AlarmRow>? alarms,
  DateTime? last,
  bool calendar = true,
  HealthLook? health,
}) => (
  password: words,
  tasks: tasks,
  alarms: alarms ?? [alarm(390, count: 4), alarm(540, weekdays: 32)],
  last: last ?? DateTime(2026, 12, 21, 22, 14),
  calendar: calendar,
  health: health ?? akteOf(const {}),
);

// ohne Dateien und Isolates, jeder Schritt wartet auf den Test
class ScriptedRestorer extends Restorer {
  ScriptedRestorer(this.fake, {super.live, super.newKey}) : super(host: fake, reopen: () async {}, onReady: () {});

  final FakeRestoreHost fake;
  String? name = 'Kriegich-sicherung-2026-12-21.db';
  BackupRefused? pickFails;
  BackupRefused? lookFails;
  BackupRefused? runFails;
  BackupLook backup = contents();
  // null: lässt sich gerade nicht lesen
  HealthLook? phone = akteOf(const {});
  HealthSide? chosen;
  final asked = <String>[];
  var cancelled = 0;
  Completer<void>? hold;
  Completer<void>? leaving;

  @override
  Future<String?> pick() async {
    await hold?.future;
    if (pickFails case final e?) throw e;
    return name;
  }

  @override
  Future<BackupLook> look(String typed) async {
    asked.add(typed);
    await hold?.future;
    if (lookFails case final e?) throw e;
    return backup;
  }

  @override
  Future<HealthLook?> akte() async => newKey ? null : phone;

  @override
  Future<bool> run(BackupLook backup, {HealthSide? health, required VoidCallback onSwitched}) async {
    chosen = health;
    if ((await fake.wakes()).soon) return false;
    await hold?.future;
    if (runFails case final e?) throw e;
    onSwitched();
    await leaving?.future;
    return true;
  }

  @override
  Future<void> cancel() async => cancelled++;
}

void main() {
  late AppDb db;
  late FakeRestoreHost host;
  late ScriptedRestorer restorer;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts();
  });
  setUp(() {
    db = AppDb(NativeDatabase.memory());
    host = FakeRestoreHost();
    restorer = ScriptedRestorer(host);
  });
  tearDown(() => db.close());

  LiveApp live() {
    final notifier = FakeNotifier();
    final calendars = FakeCalendars();
    return (db: db, replanner: Replanner(db, notifier, calendars), calendars: calendars);
  }

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    Brightness look = Brightness.light,
    double scale = 1,
    bool root = false,
  }) async {
    final open = Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => home)),
          child: const Text('auf'),
        ),
      ),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          locale: const Locale('de'),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: root ? home : open,
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (root) return;
    await tester.tap(find.text('auf'));
    await tester.pumpAndSettle();
  }

  Widget screen({bool unreadable = false, UpdateRun? updates}) =>
      RestoreScreen(restorer, unreadable: unreadable, updates: updates, now: () => now);

  Future<void> tap(WidgetTester tester, String word) async {
    if (find.text(word).evaluate().isEmpty) {
      await tester.scrollUntilVisible(find.text(word), 120, scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(find.text(word));
    await tester.pumpAndSettle();
    await tester.tap(find.text(word));
    await settle(tester);
  }

  Future<void> toPassword(WidgetTester tester) => tap(tester, 'Datei wählen');

  Future<void> toSummary(WidgetTester tester, {String typed = words}) async {
    await toPassword(tester);
    await tester.enterText(find.byType(TextField), typed);
    await tap(tester, 'Prüfen');
  }

  group('Gesundheitsakte', () {
    const none = 'In der Sicherung steht keine Gesundheitsakte.';
    const question = 'Welche Gesundheitsakte soll gelten?';

    Future<void> summary(WidgetTester tester, {HealthLook? phone, required HealthLook backup}) async {
      restorer
        ..phone = phone
        ..backup = contents(health: backup);
      await show(tester, screen());
      await toSummary(tester);
    }

    testWidgets('ohne Frage steht da, welche gilt', (tester) async {
      restorer = ScriptedRestorer(host, live: live());
      final empty = akteOf(const {});
      for (final (phone, backup, line) in [
        (akteOf(const {'a'}), empty, 'Die Gesundheitsakte auf diesem Handy bleibt.'),
        (akteOf(const {'a', 'b'}), akteOf(const {'a'}), 'Die Gesundheitsakte auf diesem Handy bleibt.'),
        (empty, akteOf(const {'a'}), 'Die Gesundheitsakte kommt aus der Sicherung.'),
        (akteOf(const {'a'}), akteOf(const {'a', 'b'}), 'Die Gesundheitsakte kommt aus der Sicherung.'),
        (empty, empty, none),
        (
          null,
          akteOf(const {'a'}),
          'Die Gesundheitsakte auf diesem Handy lässt sich gerade nicht lesen. '
              'Bleibt das so, gilt die aus der Sicherung. Die alte Datei bleibt auf dem Handy.',
        ),
        (
          null,
          empty,
          'Die Gesundheitsakte auf diesem Handy lässt sich gerade nicht lesen. $none '
              'Die alte Datei bleibt auf dem Handy.',
        ),
      ]) {
        await summary(tester, phone: phone, backup: backup);
        expect(find.text(line), findsOneWidget);
        expect(find.textContaining('Gesundheitsakte'), findsOneWidget, reason: line);
        expect(find.text(question), findsNothing);
        await tap(tester, 'Jetzt einspielen');
        expect(restorer.chosen, isNull);
      }
    });

    testWidgets('mit neuem Schlüssel kommt sie aus der Sicherung oder steckt nur in der alten Datei', (tester) async {
      restorer = ScriptedRestorer(host, newKey: true);
      await summary(tester, backup: akteOf(const {'a'}));
      expect(find.text('Die Gesundheitsakte kommt aus der Sicherung.'), findsOneWidget);
      await summary(tester, backup: akteOf(const {}));
      expect(find.text('$none Sie steckt nur noch in der alten Datei, die auf dem Handy bleibt.'), findsOneWidget);
    });

    testWidgets('unterscheiden sich beide, fragt die Seite, vorgewählt ist die jüngere', (tester) async {
      final older = DateTime(2026, 12, 3, 18, 5), newer = DateTime(2026, 12, 22, 7, 40);
      const lost = 'Was nur in der Akte auf diesem Handy steht, fehlt danach.';
      for (final (phone, backup, first, other, there) in [
        (older, newer, HealthSide.backup, 'Von diesem Handy', HealthSide.phone),
        (newer, older, HealthSide.phone, 'Aus der Sicherung', HealthSide.backup),
        (older, older, HealthSide.phone, 'Aus der Sicherung', HealthSide.backup),
      ]) {
        final (here, saved) = (akteOf(const {'a'}, last: phone), akteOf(const {'b'}, last: backup));
        await summary(tester, phone: here, backup: saved);
        await tap(tester, 'Jetzt einspielen');
        expect(restorer.chosen, first);

        await summary(tester, phone: here, backup: saved);
        await tester.scrollUntilVisible(find.text('Jetzt einspielen'), 120, scrollable: find.byType(Scrollable).first);
        expect(find.text(question), findsOneWidget);
        expect(find.textContaining(lost), first == HealthSide.backup ? findsOneWidget : findsNothing);
        await tap(tester, other);
        expect(find.textContaining(lost), there == HealthSide.backup ? findsOneWidget : findsNothing);
        await tap(tester, 'Jetzt einspielen');
        expect(restorer.chosen, there);
      }
    });

    testWidgets('jede Möglichkeit nennt Tag, Uhrzeit und ob sie gewählt ist', (tester) async {
      final semantics = tester.ensureSemantics();
      await summary(
        tester,
        phone: akteOf(const {'a'}, last: DateTime(2026, 12, 22, 7, 40)),
        backup: akteOf(const {'b'}, last: DateTime(2025, 11, 3, 18, 5)),
      );
      await tester.scrollUntilVisible(find.text('Jetzt einspielen'), 120, scrollable: find.byType(Scrollable).first);
      for (final (name, last, on) in [
        ('Von diesem Handy', 'Zuletzt geändert: heute, 07:40', true),
        ('Aus der Sicherung', 'Zuletzt geändert: 3.\u00a0November 2025, 18:05', false),
      ]) {
        expect(
          tester.getSemantics(find.text(name)),
          isSemantics(
            label: '$name\n$last',
            hasCheckedState: true,
            isChecked: on,
            isInMutuallyExclusiveGroup: true,
            hasTapAction: true,
          ),
        );
      }
      semantics.dispose();
    });

    testWidgets('zeigt sich erst beim Einspielen, dass sie sich unterscheiden, fragt die Seite dann', (tester) async {
      await summary(tester, backup: akteOf(const {'b'}));
      restorer
        ..runFails = const BackupRefused(BackupFault.health)
        ..phone = akteOf(const {'a'});
      await tap(tester, 'Jetzt einspielen');
      await tester.scrollUntilVisible(find.text(question), 120, scrollable: find.byType(Scrollable).first);
      expect(find.text('Noch ist nichts passiert. Wähl erst, welche Gesundheitsakte gelten soll.'), findsOneWidget);
      expect(restorer.asked, [words, words]);
      restorer.runFails = null;
      await tap(tester, 'Jetzt einspielen');
      expect(restorer.chosen, HealthSide.phone);
      expect(find.textContaining('Gleich fertig.'), findsOneWidget);
    });
  });

  testWidgets('von der Datei bis zum Neustart', (tester) async {
    await show(tester, screen());
    expect(find.textContaining('Sie heißt „Kriegich-sicherung“ mit Datum'), findsOneWidget);
    expect(find.text('Im Passwortmanager heißt das Passwort „Sicherung“ mit Datum.'), findsOneWidget);
    expect(find.textContaining('Starte vorher das Handy neu'), findsNothing);

    await toSummary(tester);
    expect(restorer.asked, [words]);
    expect(find.text('In der Sicherung: 38 Aufgaben. Letzter Eintrag am 21. Dezember 2026 um 22:14.'), findsOneWidget);
    expect(find.text('Danach klingelt: Mo–Fr 06:30 bis 06:45, Sa 09:00.'), findsOneWidget);
    expect(
      find.textContaining('Läge einer davon in der nächsten Stunde, klingelt er erst beim nächsten Mal.'),
      findsOneWidget,
    );
    expect(find.text('Deine jetzigen Wecker sind danach weg.'), findsNothing);
    expect(find.text('Die Datei, die sich nicht öffnen lässt, bleibt auf dem Handy.'), findsOneWidget);
    expect(find.text('In der Sicherung steht keine Gesundheitsakte.'), findsOneWidget);
    expect(find.text('Erst Sicherung speichern'), findsNothing);

    restorer
      ..hold = Completer()
      ..leaving = Completer();
    await tap(tester, 'Jetzt einspielen');
    expect(find.textContaining('Lass Kriegich offen'), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.textContaining('Lass Kriegich offen'), findsOneWidget);
    expect(restorer.cancelled, 0);

    restorer.hold!.complete();
    await settle(tester);
    expect(find.textContaining('Gleich fertig.'), findsOneWidget);
    restorer.leaving!.complete();
    await settle(tester);
  });

  testWidgets('nichts gewählt: wieder am Anfang, ohne Meldung; Zurück räumt auf', (tester) async {
    restorer.name = null;
    await show(tester, screen());
    await toPassword(tester);
    expect(find.text('Datei wählen'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(restorer.cancelled, 1);
  });

  testWidgets('Schlüssel unlesbar: erst neu starten, das steht vor der Dateiauswahl', (tester) async {
    await show(tester, screen(unreadable: true));
    final hint = tester.getTopLeft(find.textContaining('Starte vorher das Handy neu.'));
    expect(hint.dy, lessThan(tester.getTopLeft(find.text('Datei wählen')).dy));
  });

  testWidgets('falsches Passwort: das Feld bleibt gefüllt, Tippen nimmt die Meldung weg', (tester) async {
    restorer.lookFails = const BackupRefused(BackupFault.password);
    await show(tester, screen());
    await toSummary(tester, typed: 'anker-birke-dose');
    expect(find.textContaining('Das Passwort passt nicht.'), findsOneWidget);
    expect(find.text('anker-birke-dose'), findsOneWidget);
    await tester.enterText(find.byType(TextField), words);
    await tester.pump();
    expect(find.textContaining('Das Passwort passt nicht.'), findsNothing);
    restorer.lookFails = const BackupRefused(BackupFault.short);
    await tap(tester, 'Prüfen');
    expect(find.text('Das Passwort hat mindestens 15 Zeichen.'), findsOneWidget);
  });

  testWidgets('jeder Fehler hat seinen Satz und einen Knopf, der weiterführt', (tester) async {
    final fake = FakeUpdater();
    final run = UpdateRun(fake);
    addTearDown(run.dispose);
    for (final (fault, text, button) in [
      (BackupFault.notBackup, 'Das ist keine Sicherung von Kriegich.', 'Andere Datei'),
      (BackupFault.empty, 'Die Datei ist leer.', 'Andere Datei'),
      (BackupFault.damaged, 'Die Sicherung ist beschädigt', 'Andere Datei'),
      (BackupFault.unreadable, 'Die Datei lässt sich nicht lesen.', 'Andere Datei'),
      (BackupFault.noSpace, 'Zu wenig Platz auf dem Handy.', 'Noch mal versuchen'),
      (BackupFault.failed, 'Das Einspielen hat nicht geklappt.', 'Noch mal versuchen'),
      (BackupFault.newer, 'Hol erst das Update.', 'Nach Update suchen'),
    ]) {
      restorer.pickFails = BackupRefused(fault);
      await show(tester, screen(updates: run));
      await toPassword(tester);
      expect(find.textContaining(text), findsOneWidget, reason: '$fault');
      expect(find.widgetWithText(FilledButton, button), findsOneWidget, reason: '$fault');
      expect(find.byType(FilledButton), findsOneWidget, reason: '$fault');
    }
    // ohne Adresse gibt es kein Update zu suchen
    await show(tester, screen());
    await toPassword(tester);
    expect(find.text('Nach Update suchen'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Andere Datei'), findsOneWidget);
  });

  testWidgets('scheitert das Einspielen, steht die Ursache nur als Name da und es geht von vorn', (tester) async {
    restorer.runFails = const BackupRefused(BackupFault.failed, 'SqliteException 1');
    await show(tester, screen());
    await toSummary(tester);
    await tap(tester, 'Jetzt einspielen');
    expect(find.text('Das Einspielen hat nicht geklappt. Deine Einträge sind unverändert.'), findsOneWidget);
    expect(find.text('Fehler: SqliteException 1'), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);
    await tap(tester, 'Noch mal versuchen');
    expect(find.text('Datei wählen'), findsOneWidget);
  });

  group('Zusammenfassung über vorhandenen Einträgen', () {
    setUp(() => restorer = ScriptedRestorer(host, live: live()));

    Future<void> own(WidgetTester tester, String last) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
        await db
            .into(db.goalDays)
            .insert(GoalDaysCompanion.insert(id: 'z', day: '2026-12-01', goal: 1, updatedAt: now));
        await db.customStatement("UPDATE goal_days SET updated_at = '$last'");
      });
    }

    testWidgets('ältere Sicherung: warnt, was fehlt', (tester) async {
      host.planned = true;
      await own(tester, '2026-12-22T08:12:00.000');
      await show(tester, screen());
      await toSummary(tester);
      expect(
        find.text(
          'Das ersetzt alles, was jetzt in Kriegich steht. Die Hausapotheke wird zusammengeführt. '
          'Dein letzter Eintrag hier ist von heute, 08:12.',
        ),
        findsOneWidget,
      );
      expect(find.text('Was nach der Sicherung dazukam, fehlt dann.'), findsOneWidget);
      expect(find.text('Deine jetzigen Wecker sind danach weg.'), findsOneWidget);
      expect(find.textContaining('bleiben mindestens 30 Tage als Reserve'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Jetzt einspielen'), 120, scrollable: find.byType(Scrollable).first);
      expect(find.widgetWithText(OutlinedButton, 'Erst Sicherung speichern'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Jetzt einspielen'), findsOneWidget);
    });

    testWidgets('läuft der Abgleich, steht vorher da, dass er danach aus ist', (tester) async {
      final off = find.textContaining('Der Abgleich mit deinem Server ist danach aus.');
      await own(tester, '2026-12-22T08:12:00.000');
      await show(tester, screen());
      await toSummary(tester);
      expect(off, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => db.customStatement("UPDATE sync_state SET phase = 'active'"));
      await show(tester, screen());
      await toSummary(tester);
      expect(off, findsOneWidget);
    });

    testWidgets('neuere Sicherung: warnt nicht', (tester) async {
      await own(tester, '2026-12-20T08:12:00.000');
      await show(tester, screen());
      await toSummary(tester);
      expect(find.textContaining('hier ist vom 20. Dezember 2026, 08:12.'), findsOneWidget);
      expect(find.text('Was nach der Sicherung dazukam, fehlt dann.'), findsNothing);
    });

    testWidgets('frisch installiert: nichts wird ersetzt', (tester) async {
      await show(tester, screen());
      await toSummary(tester);
      expect(find.textContaining('Das ersetzt alles'), findsNothing);
      expect(find.textContaining('nicht öffnen lässt'), findsNothing);
      expect(find.text('Erst Sicherung speichern'), findsNothing);
    });
  });

  testWidgets('ohne aktiven Wecker steht das da, ab dem vierten nur eine Zahl', (tester) async {
    restorer.backup = contents(alarms: [], calendar: false, tasks: 1);
    await show(tester, screen());
    await toSummary(tester);
    expect(find.text('Danach klingelt kein Wecker.'), findsOneWidget);
    expect(find.textContaining('Läge einer davon'), findsNothing);
    expect(find.textContaining('doppelt werden'), findsNothing);
    expect(find.textContaining('In der Sicherung: 1 Aufgabe.'), findsOneWidget);

    restorer.backup = contents(alarms: [for (var i = 0; i < 5; i++) alarm(400 + i, weekdays: 1 << i)]);
    await show(tester, screen());
    await toSummary(tester);
    expect(find.text('Danach klingelt: Mo 06:40, Di 06:41, Mi 06:42 und 2 weitere.'), findsOneWidget);
  });

  testWidgets('Wecker nah: kein Einspielen, erneut fragen gibt es frei', (tester) async {
    host.soon.addAll([true, true, false]);
    await show(tester, screen());
    await toSummary(tester);
    expect(find.textContaining('In der nächsten Stunde klingelt dein Wecker.'), findsOneWidget);
    expect(find.text('Jetzt einspielen'), findsNothing);
    await tap(tester, 'Noch mal versuchen');
    expect(find.text('Jetzt einspielen'), findsNothing);
    await tap(tester, 'Noch mal versuchen');
    expect(find.text('Jetzt einspielen'), findsOneWidget);

    // zwischen Anzeige und Tipp ist er nah gekommen
    host.soon.add(true);
    await tap(tester, 'Jetzt einspielen');
    expect(find.textContaining('In der nächsten Stunde klingelt dein Wecker.'), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);
  });

  testWidgets('Bereit: Neu öffnen fragt jedes Mal neu, Zurück bleibt gesperrt', (tester) async {
    host.leaves = false;
    await show(tester, RestoreReadyScreen(host), root: true);
    host.soon.add(true);
    await tap(tester, 'Neu öffnen');
    expect(find.text('In der nächsten Stunde klingelt noch ein Wecker. Danach geht es.'), findsOneWidget);
    await tap(tester, 'Neu öffnen');
    expect(find.textContaining('Schließ Kriegich ganz'), findsOneWidget);
    expect(host.calls, ['relaunch', 'wakes', 'relaunch', 'wakes']);
    expect(find.byType(BackButton), findsNothing);

    await tap(tester, 'Hilfe');
    expect(find.byType(HotlinesPage), findsOneWidget);
  });

  testWidgets('Bereit: zurück in der App versucht es von selbst', (tester) async {
    await show(tester, RestoreReadyScreen(host), root: true);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    expect(host.calls, ['relaunch']);
  });

  group('Der Knopf steht', () {
    testWidgets('in den Einstellungen unter „Sicherung speichern“ und im Einrichten', (tester) async {
      await show(tester, BackupScreen(db, restorer: restorer));
      expect(find.textContaining('Holt alle Einträge aus einer Sicherungsdatei zurück.'), findsOneWidget);
      await tap(tester, 'Sicherung einspielen');
      expect(find.text('Datei wählen'), findsOneWidget);

      await show(tester, Onboarding(db: db, restorer: restorer));
      await settle(tester);
      expect(find.text('Du hattest Kriegich schon? Dann hol dir deine Einträge zurück.'), findsOneWidget);
      await tap(tester, 'Sicherung einspielen');
      expect(find.text('Datei wählen'), findsOneWidget);
    });

    testWidgets('auf jeder Sackgasse, die eine Sicherung lösen kann, und nur dort', (tester) async {
      SqliteException sqlite(int code) => SqliteException(extendedResultCode: code, message: 'x');
      final asked = <bool>[];
      for (final (cause, newKey, text) in <(Object, bool?, String)>[
        (const WrongKey(), true, ''),
        (const KeyMissing(), true, ''),
        (const KeyUnreadable(), true, ''),
        (sqlite(11), false, 'ist beschädigt'),
        (sqlite(26), false, 'ist beschädigt'),
        (sqlite(1), false, 'Hilft das auf Dauer nicht, spiel eine Sicherung ein.'),
        (sqlite(1034), false, 'Hilft das auf Dauer nicht'),
        (sqlite(5), null, ''),
        (sqlite(13), null, ''),
        (const NewerData(), null, ''),
        (const CopyFailed(), null, ''),
        (const CipherMissing(), null, ''),
        (const CipherBroken(1), null, ''),
        (StateError('x'), null, ''),
      ]) {
        asked.clear();
        await show(
          tester,
          stuckOn(
            cause,
            onStartOver: () async {},
            restorer: ({required newKey}) {
              asked.add(newKey);
              return restorer;
            },
          ),
          root: true,
        );
        expect(find.text('Sicherung einspielen'), newKey == null ? findsNothing : findsOneWidget, reason: '$cause');
        if (newKey != null) expect(asked, [newKey], reason: '$cause');
        if (text.isNotEmpty) expect(find.textContaining(text), findsOneWidget, reason: '$cause');
        expect(find.textContaining('beschädigt'), text.contains('beschädigt') ? findsOneWidget : findsNothing);
      }
      await show(tester, const CantOpenScreen.slow(), root: true);
      expect(find.text('Sicherung einspielen'), findsNothing);
    });
  });

  // jeder Zustand einmal: passt, ist groß genug zum Tippen, hat höchstens eine Schwarz-Pille
  final states = <String, Future<void> Function(WidgetTester tester, Brightness look, double scale)>{
    'anfang': (t, look, scale) => show(t, screen(unreadable: true), look: look, scale: scale),
    'passwort': (t, look, scale) async {
      await show(t, screen(), look: look, scale: scale);
      await toPassword(t);
    },
    'passwort_falsch': (t, look, scale) async {
      restorer.lookFails = const BackupRefused(BackupFault.password);
      await show(t, screen(), look: look, scale: scale);
      await toSummary(t);
    },
    'geholt': (t, look, scale) async {
      restorer.hold = Completer();
      await show(t, screen(), look: look, scale: scale);
      await toPassword(t);
    },
    'zusammenfassung': (t, look, scale) async {
      restorer = ScriptedRestorer(host..planned = true, live: live());
      await t.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
        await db
            .into(db.goalDays)
            .insert(GoalDaysCompanion.insert(id: 'z', day: '2026-12-01', goal: 1, updatedAt: now));
        await db.customStatement("UPDATE goal_days SET updated_at = '2026-12-22T08:12:00.000'");
        await db.customStatement("UPDATE sync_state SET phase = 'active'");
      });
      await show(t, screen(), look: look, scale: scale);
      await toSummary(t);
    },
    'akte_frage': (t, look, scale) async {
      restorer = ScriptedRestorer(host, live: live())
        ..phone = akteOf(const {'a'}, last: DateTime(2026, 12, 22, 7, 40))
        ..backup = contents(health: akteOf(const {'b'}, last: DateTime(2025, 11, 3, 18, 5)));
      await t.runAsync(() => db.savePrefs(const SettingsCompanion(onboarded: Value(true))));
      await show(t, screen(), look: look, scale: scale);
      await toSummary(t);
      await t.scrollUntilVisible(find.text('Jetzt einspielen'), 300, scrollable: find.byType(Scrollable).first);
    },
    'wecker_nah': (t, look, scale) async {
      host.soon.add(true);
      restorer.backup = contents(alarms: const []);
      await show(t, screen(), look: look, scale: scale);
      await toSummary(t);
    },
    'neuer': (t, look, scale) async {
      final run = UpdateRun(FakeUpdater());
      addTearDown(run.dispose);
      restorer.pickFails = const BackupRefused(BackupFault.newer);
      await show(
        t,
        screen(updates: run),
        look: look,
        scale: scale,
      );
      await toPassword(t);
    },
    'fehler': (t, look, scale) async {
      restorer.pickFails = const BackupRefused(BackupFault.failed, 'SqliteException 1');
      await show(t, screen(), look: look, scale: scale);
      await toPassword(t);
    },
    'laeuft': (t, look, scale) async {
      await show(t, screen(), look: look, scale: scale);
      await toSummary(t);
      restorer.hold = Completer();
      await tap(t, 'Jetzt einspielen');
    },
    'neustart': (t, look, scale) async {
      await show(t, screen(), look: look, scale: scale);
      await toSummary(t);
      restorer.leaving = Completer();
      await tap(t, 'Jetzt einspielen');
    },
    'bereit': (t, look, scale) => show(t, RestoreReadyScreen(host), look: look, scale: scale, root: true),
    'einstellungen': (t, look, scale) => show(
      t,
      BackupScreen(db, restorer: restorer),
      look: look,
      scale: scale,
    ),
    'einrichten': (t, look, scale) async {
      await show(
        t,
        Onboarding(db: db, restorer: restorer),
        look: look,
        scale: scale,
      );
      await settle(t);
    },
    'sackgasse_schluessel': (t, look, scale) {
      final run = UpdateRun(FakeUpdater());
      addTearDown(run.dispose);
      return show(
        t,
        LockedOutScreen(onStartOver: () async {}, updates: run, cause: const WrongKey(), restorer: restorer),
        look: look,
        scale: scale,
        root: true,
      );
    },
    'sackgasse_beschaedigt': (t, look, scale) {
      final run = UpdateRun(FakeUpdater());
      addTearDown(run.dispose);
      return show(
        t,
        CantOpenScreen(
          updates: run,
          cause: SqliteException(extendedResultCode: 11, message: 'x'),
          restorer: restorer,
        ),
        look: look,
        scale: scale,
        root: true,
      );
    },
  };

  for (final MapEntry(key: name, value: open) in states.entries) {
    for (final (kind, look, scale, size) in [
      ('hell', Brightness.light, 1.0, const Size(412, 892)),
      ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
      ('200', Brightness.light, 2.0, const Size(320, 640)),
    ]) {
      testWidgets('$name, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        rootBundle.clear();
        await open(tester, look, scale);
        expect(tester.takeException(), isNull);
        expect(find.byType(FilledButton).evaluate().length, lessThanOrEqualTo(1));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        // mit echter Schrift misst sie bei 13 dp nur die Kantenglättung
        if (pictures == null) await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, '${name}_$kind');
        semantics.dispose();
      });
    }
  }
}
