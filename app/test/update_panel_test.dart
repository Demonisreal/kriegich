import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/update/release.dart';
import 'package:schritt/update/update_run.dart';
import 'package:schritt/update/update_screen.dart';
import 'package:schritt/update/updater.dart';

import 'fakes.dart';

void main() {
  late FakeUpdater fake;
  late UpdateRun run;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    fake = FakeUpdater();
    run = UpdateRun(fake);
  });
  tearDown(() => run.dispose());

  Future<void> show(WidgetTester tester, {Brightness look = Brightness.light, double scale = 1}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(look),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: UpdateScreen(run),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<void> comeBack(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, String label) => tester
      .widget<ButtonStyleButton>(find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>()))
      .enabled;

  testWidgets('gleiche und ältere Version: Kriegich ist aktuell', (tester) async {
    await show(tester);
    expect(find.text('Version 1.0.12'), findsOneWidget);
    for (final code in [12, 11]) {
      fake.release = Release(code: code, name: '1.0.$code', file: 'schritt-$code.apk', size: 1, sha256: '');
      await tap(tester, 'Nach Update suchen');
      expect(find.text('Kriegich ist aktuell.'), findsOneWidget);
      expect(find.text('Aktualisieren'), findsNothing);
    }
  });

  testWidgets('von der Suche bis zur Übergabe an Android', (tester) async {
    fake
      ..release = const Release(
        code: 13,
        name: '1.0.13',
        file: 'schritt-13.apk',
        size: 48211002,
        sha256: 'ab',
        news: ['Der Verlauf lädt schneller.', 'Neu: Wochenplan'],
      )
      ..holdDownload = Completer()
      ..holdInstall = Completer();
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    expect(find.text('Version 1.0.13 ist da.'), findsOneWidget);
    expect(find.text('Der Verlauf lädt schneller.'), findsOneWidget);
    expect(find.text('Neu: Wochenplan'), findsOneWidget);
    expect(find.text('46 MB. Kriegich schließt sich dabei. Öffne es danach wieder.'), findsOneWidget);
    expect(find.byType(FilledButton), findsOneWidget);

    await tap(tester, 'Aktualisieren');
    fake.progress!(12 << 20);
    await tester.pump();
    expect(find.text('Lädt Version 1.0.13: 12 von 46 MB'), findsOneWidget);
    expect(find.bySubtype<ButtonStyleButton>(), findsNothing);
    final spoken = tester.getSemantics(find.bySemanticsLabel('Lädt Version 1.0.13'));
    expect(spoken.value, '26 Prozent');

    fake.holdDownload!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Übergibt das Update an Android …'), findsOneWidget);
    expect(find.bySubtype<ButtonStyleButton>(), findsNothing);

    fake.holdInstall!.complete();
    await tester.pumpAndSettle();
    expect(
      find.text('Android installiert das Update. Kriegich schließt sich dabei. Öffne es danach wieder.'),
      findsOneWidget,
    );
    expect(fake.calls, ['check', 'check', 'download', 'install']);
  });

  testWidgets('das Laden läuft weiter, wenn die Seite zugeht', (tester) async {
    fake.holdDownload = Completer();
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    await tap(tester, 'Aktualisieren');
    await tester.pumpWidget(const SizedBox());
    fake.progress!(24 << 20);
    await show(tester);
    expect(find.text('Lädt Version 1.0.13: 24 von 46 MB'), findsOneWidget);
    // ein zweiter Anlauf, etwa vom Sperrbildschirm aus, startet nichts Neues
    await run.search();
    expect(fake.calls, ['check', 'check', 'download']);
    fake.holdDownload!.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('mobiles Netz fragt einmal, ein neuer Versuch danach nicht mehr', (tester) async {
    fake
      ..state = (code: 12, mayInstall: true, metered: true, wakeSoon: false)
      ..downloadFails = const UpdateError(Hitch.cut);
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    await tap(tester, 'Aktualisieren');
    expect(find.text('Du bist nicht im WLAN. Das Update hat 46 MB.'), findsOneWidget);
    expect(fake.calls, isNot(contains('download')));

    await tap(tester, 'Trotzdem laden');
    expect(find.text('Das Laden ist abgebrochen. Versuch es noch mal.'), findsOneWidget);
    fake.downloadFails = null;
    await tap(tester, 'Noch mal versuchen');
    expect(fake.calls.last, 'install');
  });

  testWidgets('ohne Netz heißt es nie „nicht im WLAN“', (tester) async {
    fake.state = (code: 12, mayInstall: true, metered: true, wakeSoon: false);
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    fake.checkFails = const UpdateError(Hitch.offline);
    await tap(tester, 'Aktualisieren');
    expect(find.textContaining('Kein Netz.'), findsOneWidget);
    expect(find.textContaining('nicht im WLAN'), findsNothing);
  });

  testWidgets('schon geladen: kein Netz nötig, auch keine Frage nach dem WLAN', (tester) async {
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    fake
      ..onPhone = true
      ..state = (code: 12, mayInstall: true, metered: true, wakeSoon: false)
      ..checkFails = const UpdateError(Hitch.offline);
    await tap(tester, 'Aktualisieren');
    expect(fake.calls, ['check', 'install']);
  });

  testWidgets('fehlendes Recht: Erlauben, danach geht es von selbst weiter', (tester) async {
    fake.state = (code: 12, mayInstall: false, metered: false, wakeSoon: false);
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    await tap(tester, 'Aktualisieren');
    expect(find.textContaining('Android fragt einmal'), findsOneWidget);
    expect(fake.calls, isNot(contains('download')));

    // ohne Haken zurück: die Frage bleibt stehen
    await tap(tester, 'Erlauben');
    await comeBack(tester);
    expect(find.text('Erlauben'), findsOneWidget);

    await tap(tester, 'Erlauben');
    fake.state = (code: 12, mayInstall: true, metered: false, wakeSoon: false);
    await comeBack(tester);
    expect(fake.calls.last, 'install');
  });

  testWidgets('Kotlin meldet notAllowed: dieselbe Frage, kein Fehler', (tester) async {
    fake.installFails = const UpdateError(Hitch.notAllowed);
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    await tap(tester, 'Aktualisieren');
    expect(find.text('Erlauben'), findsOneWidget);
  });

  testWidgets('Wecker in der nächsten Stunde', (tester) async {
    fake.state = (code: 12, mayInstall: true, metered: false, wakeSoon: true);
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    await tap(tester, 'Aktualisieren');
    expect(find.text('In der nächsten Stunde klingelt dein Wecker. Danach geht das Update.'), findsOneWidget);
    expect(fake.calls, ['check']);
    fake.state = (code: 12, mayInstall: true, metered: false, wakeSoon: false);
    await tap(tester, 'Noch mal versuchen');
    expect(fake.calls.last, 'install');
  });

  testWidgets('abgebrochen ist kein Fehler, das Update steht wieder da', (tester) async {
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    await tap(tester, 'Aktualisieren');
    fake.told.add(null);
    await tester.pumpAndSettle();
    expect(find.text('Version 1.0.13 ist da.'), findsOneWidget);
    expect(enabled(tester, 'Aktualisieren'), isTrue);
  });

  testWidgets('kommt aus dem Dialog keine Antwort, ist es nach der Rückkehr wieder bedienbar', (tester) async {
    await show(tester);
    await tap(tester, 'Nach Update suchen');
    await tap(tester, 'Aktualisieren');
    await comeBack(tester);
    expect(enabled(tester, 'Aktualisieren'), isTrue);
    // die Antwort kommt doch noch
    fake.told.add(const UpdateError(Hitch.blocked, '2: Blocked by Auto Blocker'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Dein Handy hat das Update blockiert.'), findsOneWidget);
    expect(find.text('2: Blocked by Auto Blocker'), findsOneWidget);
  });

  testWidgets('nach failed und blocked sucht „Noch mal versuchen“ neu und findet die nächste Version', (tester) async {
    await show(tester);
    for (final hitch in [Hitch.failed, Hitch.blocked]) {
      fake
        ..release = const Release(code: 13, name: '1.0.13', file: 'schritt-13.apk', size: 1, sha256: 'ab')
        ..installFails = UpdateError(hitch, '4: INSTALL_FAILED_INVALID_APK');
      await run.search();
      await tester.pumpAndSettle();
      await tap(tester, 'Aktualisieren');
      expect(find.text('4: INSTALL_FAILED_INVALID_APK'), findsOneWidget);

      fake.release = const Release(code: 14, name: '1.0.14', file: 'schritt-14.apk', size: 1, sha256: 'cd');
      await tap(tester, 'Noch mal versuchen');
      expect(find.text('Version 1.0.14 ist da.'), findsOneWidget);
    }
  });

  testWidgets('jeder Fehler hat einen Satz und einen Knopf', (tester) async {
    await show(tester);
    final said = <String>{};
    for (final hitch in Hitch.values) {
      fake.checkFails = UpdateError(hitch);
      await run.search();
      await tester.pumpAndSettle();
      expect(enabled(tester, 'Noch mal versuchen'), isTrue);
      said.addAll([for (final t in tester.widgetList<Text>(find.byType(Text))) t.data!]);
    }
    // je Fehler ein eigener Satz, dazu Titel, Version und Knopf
    expect(said, hasLength(Hitch.values.length + 3));
  });

  testWidgets('geht die Suche unerwartet schief, bleibt der Knopf bedienbar', (tester) async {
    await show(tester);
    fake.release = _Bomb();
    await tap(tester, 'Nach Update suchen');
    expect(find.text('Das Update hat nicht geklappt. Es hat sich nichts geändert.'), findsOneWidget);
    expect(enabled(tester, 'Noch mal versuchen'), isTrue);
  });

  for (final look in Brightness.values) {
    testWidgets('Schrift 200 %, schmal, lange Neuigkeiten, $look', (tester) async {
      tester.view
        ..physicalSize = const Size(320, 640)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      fake
        ..release = Release(
          code: 13,
          name: '1.0.13',
          file: 'schritt-13.apk',
          size: 48211002,
          sha256: 'ab',
          news: ['Wochenplanübersichtsbildschirm ' * 6, 'b' * 200],
        )
        ..holdDownload = Completer();
      await show(tester, look: look, scale: 2);
      await tap(tester, 'Nach Update suchen');
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Aktualisieren'));
      await tester.pumpAndSettle();
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await tap(tester, 'Aktualisieren');
      expect(tester.takeException(), isNull);
      fake.holdDownload!.complete();
      await tester.pumpAndSettle();
      semantics.dispose();
    });
  }
}

class _Bomb implements Release {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('kaputt');
}
