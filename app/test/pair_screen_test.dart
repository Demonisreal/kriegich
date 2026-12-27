import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/food/food.dart' show amountText;
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/pair/code_picture.dart';
import 'package:schritt/features/pair/pair.dart';
import 'package:schritt/features/pair/pair_scope.dart';
import 'package:schritt/features/pair/pair_screen.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/pair/ledger.dart';
import 'package:schritt/pair/pace.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/sealer.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_link.dart';
import 'fake_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late FakeServer server;
  late Account account;
  late Together together;
  late PairPace pace;
  late Keystore store;
  late FakeScanners scanners;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        foodOn: Value(true),
        shopOn: Value(true),
        togetherOn: Value(true),
        onboarded: Value(true),
      ),
    );
    server = FakeServer();
    account = Account(server);
    together = Together(db, server, const RustSealer(), account: account, pause: Duration.zero);
    pace = PairPace(together);
    store = Keystore()..plugIn();
    scanners = FakeScanners();
  });
  tearDown(() async {
    pace.dispose();
    store.unplug();
    await db.close();
  });

  // ohne Abfrage: nach einer Antwort vom Speicher hält eine Transaktion die Datenbank bis zum nächsten pump
  Future<void> settled(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 40 && !seen(f); i++) {
      await settled(tester);
    }
    expect(f, findsWidgets);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester);
  }

  Future<void> show(
    WidgetTester tester,
    Widget page,
    Finder there, {
    bool signedIn = true,
    double scale = 1,
    Brightness look = Brightness.light,
  }) async {
    if (signedIn) {
      await tester.runAsync(() async {
        await account.login('', '');
        await account.keep();
      });
    }
    tester.view.physicalSize = const Size(360, 1100);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      ServerScope(
        link: linkFor(db, account),
        unlocker: FakeUnlocker(),
        child: PairScope(
          pace: pace,
          waker: FakeWaker(),
          child: MaterialApp(
            key: UniqueKey(),
            debugShowCheckedModeBanner: false,
            theme: buildTheme(look),
            builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
            home: page,
          ),
        ),
      ),
    );
    await until(tester, there);
  }

  PairScreen page() => PairScreen(scanner: scanners.call);

  Future<void> put(String name, {double? amount, FoodUnit? unit}) =>
      db.putOnList([(name: name, amount: amount, unit: unit, kind: GroceryKind.food, line: null)]);

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  Future<void> connected({bool addShared = false}) async {
    store.plugIn();
    await account.login('', '');
    await account.keep();
    await put('Milch', amount: 2000, unit: FoodUnit.ml);
    await put('Brot');
    final milk = (await db.shoppingList()).firstWhere((own) => own.$2.name == 'Milch').$1.id;
    await together.invite(label: 'Familie', sameHome: true, ids: [milk]);
    await together.confirm();
    await together.change(addShared: addShared);
  }

  testWidgets('einladen: drei Fragen, der Code, dann erst das Ja', (tester) async {
    await tester.runAsync(() async {
      await put('Milch', amount: 2000, unit: FoodUnit.ml);
      await put('Brot');
    });
    await show(tester, page(), find.text('Jemanden einladen'));
    expect(find.text('Noch niemand verbunden'), findsOneWidget);
    await takePicture(tester, 'zuzweit/hell/leer');
    await tap(tester, find.text('Jemanden einladen'));
    await takePicture(tester, 'zuzweit/hell/name');
    await tap(tester, find.text('Familie'));
    await tap(tester, find.text('Weiter'));
    await takePicture(tester, 'zuzweit/hell/haushalt');
    await tap(tester, find.widgetWithText(PickChip, 'Nein'));
    // nichts ist vorher angehakt
    expect(find.text('Nichts davon'), findsOneWidget);
    await tap(tester, find.text('Milch'));
    await takePicture(tester, 'zuzweit/hell/teilen');
    await tap(tester, find.text('1 Sache teilen'));
    await until(tester, find.byType(CodePicture));
    expect(tester.getSize(find.byType(AspectRatio)).width, greaterThanOrEqualTo(240));
    await takePicture(tester, 'zuzweit/hell/code');
    final code = tester.widget<CodePicture>(find.byType(CodePicture)).text;

    final kim = (await tester.runAsync(bareDb))!;
    await tester.runAsync(() async {
      // der Speicher des anderen Handys
      store.unplug();
      final theirs = Keystore()..plugIn();
      await Together(kim, server, const RustSealer()).join(code);
      theirs.unplug();
      store.plugIn();
    });
    await tester.pump(const Duration(seconds: 6));
    await until(tester, find.textContaining('Steht auf dem anderen Handy'));
    expect(server.pairSent, isEmpty);
    expect(find.textContaining('Steht dort „Dieser Code gilt nicht“'), findsOneWidget);
    await takePicture(tester, 'zuzweit/hell/frage');
    await tap(tester, find.text('Ja'));
    await until(tester, find.text('Zur Einkaufsliste'));
    await settled(tester);
    expect(server.pairSent, hasLength(1));
    await takePicture(tester, 'zuzweit/hell/verbunden');
    await tap(tester, find.text('Fertig'));
    await until(tester, find.text('Verbunden: Familie'));
    expect(find.text('1 Sache gemeinsam'), findsOneWidget);
    await takePicture(tester, 'zuzweit/hell/seite');
    await close(tester);
    await tester.runAsync(kim.close);
  });

  testWidgets('der abgelaufene Code verschwindet, ein neuer kommt auf Tipp', (tester) async {
    await show(tester, page(), find.text('Jemanden einladen'));
    await tap(tester, find.text('Jemanden einladen'));
    await tap(tester, find.text('Freunde'));
    await tap(tester, find.text('Weiter'));
    await tap(tester, find.widgetWithText(PickChip, 'Ja'));
    await tap(tester, find.text('Weiter'));
    await until(tester, find.byType(CodePicture));
    final first = tester.widget<CodePicture>(find.byType(CodePicture)).text;
    await tester.pump(const Duration(minutes: 10));
    await until(tester, find.text('Der Code ist abgelaufen.'));
    expect(find.byType(CodePicture), findsNothing);
    await tap(tester, find.text('Neuen Code zeigen'));
    await until(tester, find.byType(CodePicture));
    expect(tester.widget<CodePicture>(find.byType(CodePicture)).text, isNot(first));
    await close(tester);
  });

  testWidgets('ohne Konto geht nur Scannen, ein fremder Code sagt es, der richtige verbindet', (tester) async {
    final theirDb = (await tester.runAsync(bareDb))!;
    final code = await tester.runAsync(() async {
      store.unplug();
      final theirs = Keystore()..plugIn();
      final host = Account(server);
      await host.login('', '');
      final inviting = Together(theirDb, server, const RustSealer(), account: host);
      final code = (await inviting.invite(label: 'Kim', sameHome: false, ids: [])).code;
      theirs.unplug();
      store.plugIn();
      return code;
    });
    await show(tester, page(), find.text('Einladung scannen'), signedIn: false);
    expect(find.text('Anmelden'), findsOneWidget);
    await tap(tester, find.text('Einladung scannen'));
    expect(find.text('Nummer eintippen'), findsNothing);
    expect(find.text('Halte die Kamera auf den Code von der anderen Person.'), findsOneWidget);
    scanners.show('https://example.org');
    await settled(tester);
    expect(find.text(badCode), findsOneWidget);
    await takePicture(tester, 'zuzweit/hell/scannen');
    scanners.show(code!);
    await until(tester, find.text('Verbunden. Es fehlen noch drei Antworten.'));
    expect((await tester.runAsync(together.ledger.pair))!.state, PairState.waiting);
    await tap(tester, find.text('Zuhause'));
    await tap(tester, find.text('Weiter'));
    await tap(tester, find.widgetWithText(PickChip, 'Nein'));
    await tap(tester, find.text('Weiter'));
    await until(tester, find.text('Verbunden.'));
    expect((await tester.runAsync(together.ledger.pair))!.label, 'Zuhause');
    await close(tester);
    await tester.runAsync(theirDb.close);
  });

  testWidgets('auf der Liste: Zeichen, Wahl über dem Feld, aus dem Blatt wieder nur für mich', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.runAsync(connected);
    await show(tester, ShoppingScreen(db: db), find.text('gemeinsam'), signedIn: false);
    expect(find.text('gemeinsam'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Milch, 2.l, gemeinsam abhaken')), findsOneWidget);
    await takePicture(tester, 'zuzweit/hell/liste');

    await tap(tester, find.text('Gemeinsam'));
    expect((await tester.runAsync(together.ledger.pair))!.addShared, isTrue);
    await tester.enterText(find.byType(TextField), 'Reis');
    await tap(tester, find.byTooltip('Auf die Liste'));
    await until(tester, find.text('Gemeinsam auf der Liste: Reis'));
    expect(find.text('gemeinsam'), findsNWidgets(2));

    await tap(tester, find.bySemanticsLabel(RegExp('Menge von Milch ändern')));
    await takePicture(tester, 'zuzweit/hell/blatt');
    await tap(tester, find.widgetWithText(OutlinedButton, 'Nur für mich'));
    await until(tester, find.text('Nur für dich: Milch'));
    expect(find.text('gemeinsam'), findsOneWidget);
    handle.dispose();
    await close(tester);
  });

  testWidgets('Rückgängig trennt in der Liste wieder, was „Gemeinsam machen“ zusammengelegt hat', (tester) async {
    await tester.runAsync(connected);
    await tester.runAsync(() async {
      final milk = (await db.liveGroceries()).firstWhere((g) => g.name == 'Milch').id;
      await db
          .into(db.shopping)
          .insert(
            ShoppingCompanion.insert(
              id: newId(),
              groceryId: milk,
              amount: const Value(500),
              unit: const Value(FoodUnit.ml),
              origin: ShopOrigin.hand,
              updatedAt: DateTime.now(),
            ),
          );
    });
    Future<List<double?>> amounts() async => [
      for (final (row, g) in (await tester.runAsync(db.shoppingList))!)
        if (g.name == 'Milch') row.amount,
    ];
    final handle = tester.ensureSemantics();
    await show(tester, ShoppingScreen(db: db), find.text('gemeinsam'), signedIn: false);
    final own = find.byWidgetPredicate(
      (w) => w is Text && w.semanticsLabel == '${amountText(500, FoodUnit.ml)}, Menge von Milch ändern',
    );
    await tap(tester, own);
    await tap(tester, find.widgetWithText(OutlinedButton, 'Gemeinsam machen'));
    await until(tester, find.text('Gemeinsam: Milch'));
    expect(await amounts(), [2500]);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, own);
    expect(await amounts(), unorderedEquals([2000, 500]));
    expect(await tester.runAsync(db.sharedRows), hasLength(1));
    handle.dispose();
    await close(tester);
  });

  testWidgets('Bereich aus: Gemeinsames bleibt markiert, Neues ist nur für mich', (tester) async {
    await tester.runAsync(() => connected(addShared: true));
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(togetherOn: Value(false))));
    await show(tester, ShoppingScreen(db: db), find.text('gemeinsam'), signedIn: false);
    expect(find.widgetWithText(PickChip, 'Gemeinsam'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Salz');
    await tap(tester, find.byTooltip('Auf die Liste'));
    await until(tester, find.text('Salz'));
    final salt = (await tester.runAsync(db.shoppingList))!.firstWhere((own) => own.$2.name == 'Salz').$1.id;
    expect(await tester.runAsync(db.sharedRows), isNot(contains(salt)));
    expect(find.textContaining('gemeinsame Liste'), findsNothing);
    await close(tester);
  });

  testWidgets('kein Netz, nicht erreichbar und beendet stehen als Satz da', (tester) async {
    await tester.runAsync(connected);
    server.pairFault = (_) => const Offline();
    await show(tester, ShoppingScreen(db: db), find.textContaining('Kein Netz.'), signedIn: false);
    await takePicture(tester, 'zuzweit/hell/netz');
    server.pairFault = (_) => const ApiError('internal');
    unawaited(together.run());
    await until(tester, find.textContaining('gerade nicht erreichbar'));
    server
      ..pairFault = null
      ..endPair();
    unawaited(together.run());
    await until(tester, find.textContaining('nicht mehr verbunden'));
    expect(find.text('Milch'), findsOneWidget);
    expect(find.text('gemeinsam'), findsNothing);
    await takePicture(tester, 'zuzweit/hell/beendet');
    await tap(tester, find.text('Schließen'));
    await until(tester, find.text('Text einfügen'));
    expect(find.textContaining('nicht mehr verbunden'), findsNothing);
    await close(tester);
  });

  testWidgets('auf einem neuen Handy fehlt der Schlüssel, die Seite sagt es', (tester) async {
    await tester.runAsync(() async {
      await connected();
      store.entries.removeWhere((name, _) => name.startsWith('pair'));
      await together.run();
    });
    await show(tester, page(), find.text('Verbindung beendet'), signedIn: false);
    expect(find.text('Auf einem neuen Handy verbindet ihr euch einmal neu.'), findsOneWidget);
    expect(find.text('Jemanden einladen'), findsOneWidget);
    expect(find.text('Neu verbinden'), findsNothing);
    await takePicture(tester, 'zuzweit/hell/neues-handy');
    await close(tester);
  });

  testWidgets('hat die andere Person beendet, ist vom neuen Handy keine Rede', (tester) async {
    await tester.runAsync(() async {
      await connected();
      server.endPair();
      await together.run();
    });
    await show(tester, page(), find.text('Verbindung beendet'), signedIn: false);
    expect(find.textContaining('neuen Handy'), findsNothing);
    await close(tester);
  });

  testWidgets('Beenden fragt nach, die Liste bleibt', (tester) async {
    await tester.runAsync(connected);
    await show(tester, page(), find.text('Verbunden: Familie'), signedIn: false);
    await tap(tester, find.text('Verbindung beenden'));
    await tap(tester, find.text('Verbunden bleiben'));
    expect(server.pairThere, isTrue);
    await tap(tester, find.text('Verbindung beenden'));
    await tap(tester, find.text('Beenden'));
    await until(tester, find.text('Noch niemand verbunden'));
    expect(server.pairThere, isFalse);
    expect(store.entries.keys.where((name) => name.startsWith('pair')), isEmpty);
    expect(await tester.runAsync(db.shoppingList), hasLength(2));
    await close(tester);
  });

  for (final (name, look, scale) in [('dunkel', Brightness.dark, 1.0), ('gross', Brightness.light, 2.0)]) {
    testWidgets('$name: nichts läuft über', (tester) async {
      await show(tester, page(), find.text('Jemanden einladen'), look: look, scale: scale);
      await takePicture(tester, 'zuzweit/$name/leer');
      await tap(tester, find.text('Jemanden einladen'));
      await tap(tester, find.text('Familie'));
      await takePicture(tester, 'zuzweit/$name/name');
      await tap(tester, find.text('Weiter'));
      await takePicture(tester, 'zuzweit/$name/haushalt');
      await tap(tester, find.widgetWithText(PickChip, 'Ja'));
      await tap(tester, find.text('Weiter'));
      await until(tester, find.byType(CodePicture));
      expect(tester.getSize(find.byType(AspectRatio)).width, greaterThanOrEqualTo(240));
      await takePicture(tester, 'zuzweit/$name/code');
      await close(tester);
    });

    testWidgets('$name: Liste und Seite mit Verbindung', (tester) async {
      await tester.runAsync(connected);
      await show(
        tester,
        ShoppingScreen(db: db),
        find.text('gemeinsam'),
        signedIn: false,
        look: look,
        scale: scale,
      );
      await takePicture(tester, 'zuzweit/$name/liste');
      await show(tester, page(), find.text('Verbunden: Familie'), signedIn: false, look: look, scale: scale);
      await takePicture(tester, 'zuzweit/$name/seite');
      await close(tester);
    });
  }
}
