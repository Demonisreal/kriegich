import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/account/connect_screen.dart';
import 'package:schritt/features/account/login_screen.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/account/server_screen.dart';
import 'package:schritt/features/food/in_shop_screen.dart' show screenChannel;
import 'package:schritt/sync/account.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/link.dart';
import 'package:schritt/sync/sync.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'keystore.dart';
import 'passkey_manager.dart';
import 'pictures.dart';

const mail = 'test@example.org';
const secret = 'geheim geheim geheim';
const badCode = 'E-Mail, Passwort oder Code stimmen nicht. Jeder Code geht nur einmal, nimm den nächsten.';
const badSpare = 'E-Mail, Passwort oder Ersatzcode stimmen nicht. Jeder Ersatzcode geht nur einmal.';
const offline = 'Gerade kein Netz, oder dein Server ist nicht zu erreichen.';

// so viel vom eigenen Server, wie die Anmeldung braucht
class SignInServer {
  final logins = <Map<String, Object?>>[];
  final logouts = <String>[];
  // je Endpunkt die nächsten Antworten, ohne Eintrag wie ein Server ohne Domain
  final passkey = <String, List<Object>>{};
  final passkeyCalls = <(String, Map<String, Object?>?, bool)>[];
  FutureOr<http.Response> Function()? login;
  FutureOr<http.Response> Function()? refresh;
  var refreshes = 0;
  var _turns = 0;

  static http.Response reply(Object? json, [int status = 200, Map<String, String> headers = const {}]) =>
      http.Response.bytes(utf8.encode(jsonEncode(json)), status, headers: headers);

  Map<String, Object?> _tokens() {
    _turns++;
    return {'access_token': 'a$_turns', 'access_expires_in': 900, 'refresh_token': 'r$_turns'};
  }

  http.Response welcome({String? email}) =>
      reply({'user_id': 'u', 'epoch': 'e1', 'tokens': _tokens(), 'email': ?email});

  static http.Response task(String ticket) => reply({
    'ticket': ticket,
    'options': {'challenge': 'zu $ticket'},
  });

  Future<http.Response> call(http.Request request) async {
    switch (request.url.path) {
      case '/v1/login':
        logins.add(jsonDecode(request.body) as Map<String, Object?>);
        return await login?.call() ?? welcome();
      case '/v1/refresh':
        refreshes++;
        return await refresh?.call() ?? reply(_tokens());
      case final path when path.startsWith('/v1/passkey/'):
        final name = path.split('/').last;
        passkeyCalls.add((
          name,
          request.body.isEmpty ? null : jsonDecode(request.body) as Map<String, Object?>,
          request.headers.containsKey('Authorization'),
        ));
        final next = passkey[name];
        if (next == null || next.isEmpty) return http.Response('', 404);
        final answer = next.length == 1 ? next.single : next.removeAt(0);
        if (answer is Exception) throw answer;
        return answer is Completer<http.Response> ? answer.future : answer as http.Response;
      default:
        logouts.add(request.url.path);
        return http.Response('', 204);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Keystore store;
  late SignInServer server;
  late DateTime now;
  late PasskeyManager manager;
  // was an FLAG_SECURE ging
  late List<Object?> covered;
  late DatedDb db;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    return loadFonts(always: true);
  });
  setUp(() {
    db = DatedDb(NativeDatabase.memory())..day = '2026-12-23';
    store = Keystore()..plugIn();
    server = SignInServer();
    manager = PasskeyManager()..plugIn();
    now = DateTime(2026, 12, 23, 14, 31, 20);
    covered = [];
    messenger.setMockMethodCallHandler(screenChannel, (call) async {
      if (call.method == 'secure') covered.add(call.arguments);
      return null;
    });
  });
  tearDown(() async {
    store.unplug();
    manager.unplug();
    messenger.setMockMethodCallHandler(screenChannel, null);
    await db.close();
  });

  void signedIn() => store.entries.addAll({'sync_refresh': 'r0', 'sync_email': mail});

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 1400,
    bool food = true,
  }) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final api = ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call));
    final account = Account(api, pauses: const []);
    final link = Link(
      Syncer(db, account, api, FakeSealer(), now: () => now),
      Restorer(host: FakeRestoreHost(), reopen: () async {}, onReady: () {}),
    );
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => ServerScope(
          link: link,
          unlocker: FakeUnlocker(),
          child: RepaintBoundary(key: pictureFrame, child: page!),
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => ServerScreen(account, foodOn: food, now: () => now),
              ),
            ),
            child: const Text('Los'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Los'));
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );
  final email = field('E-Mail');
  final password = field('Passwort');
  final code = field('Code aus der Authenticator-App');
  final spare = field('Ersatzcode');
  final go = find.descendant(of: find.byType(LoginScreen), matching: find.widgetWithText(FilledButton, 'Anmelden'));

  String typed(WidgetTester tester, Finder f) => tester.widget<TextField>(f).controller!.text;

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> toLogin(WidgetTester tester) async {
    await tap(tester, find.widgetWithText(FilledButton, 'Anmelden'));
    expect(find.byType(LoginScreen), findsOneWidget);
  }

  Future<void> fill(WidgetTester tester, {String digits = '123456'}) async {
    await tester.enterText(email, ' $mail ');
    await tester.enterText(password, secret);
    await tester.enterText(code, digits);
    await tester.pump();
  }

  // ohne Abgleich, wie nur für Fotos
  Future<void> only(WidgetTester tester) => tap(tester, find.text('Nur anmelden'));

  http.Response no(String code, int status, [Map<String, String> headers = const {}]) =>
      SignInServer.reply({'error': code}, status, headers);

  group('mit Passkey anmelden', () {
    final withPasskey = find.widgetWithText(OutlinedButton, 'Mit Passkey anmelden');
    const failed = 'Mit dem Passkey hat es nicht geklappt. Melde dich mit E-Mail, Passwort und Code an.';

    Future<void> start(WidgetTester tester) async {
      manager.able = true;
      await open(tester);
      await toLogin(tester);
      await fill(tester);
    }

    void unchanged(WidgetTester tester) {
      expect((typed(tester, email), typed(tester, password), typed(tester, code)), (' $mail ', secret, '123456'));
      expect(tester.widget<OutlinedButton>(withPasskey).enabled, isTrue);
      expect(tester.widget<FilledButton>(go).enabled, isTrue);
      expect(store.entries, isEmpty);
    }

    testWidgets('ohne E-Mail, Passwort und Code, die E-Mail kommt vom Server', (tester) async {
      server.passkey['ask'] = [SignInServer.task('t1')];
      server.passkey['login'] = [server.welcome(email: mail)];
      manager.able = true;
      await open(tester);
      await toLogin(tester);
      expect(tester.getTopLeft(withPasskey).dy, lessThan(tester.getTopLeft(email).dy));
      await tap(tester, withPasskey);
      expect(manager.asked, [('passkeyGet', '{"challenge":"zu t1"}')]);
      expect(
        '${server.passkeyCalls}',
        '${[
          ('ask', null, false),
          ('login', {
            'ticket': 't1',
            'credential': {'id': 'pk'},
          }, false),
        ]}',
      );
      await only(tester);
      expect(server.logins, isEmpty);
      expect(store.entries, {'sync_refresh': 'r1', 'sync_email': mail});
      // wer schon einen hat, wird nicht nach einem gefragt
      expect(find.text('Nächstes Mal mit Passkey anmelden?'), findsNothing);
      expect(server.passkeyCalls, hasLength(2));
      expect(find.text('Angemeldet.'), findsOneWidget);
    });

    testWidgets('abgebrochen bleibt alles, wie es ist', (tester) async {
      server.passkey['ask'] = [SignInServer.task('t1')];
      manager.answer = null;
      await start(tester);
      await tap(tester, withPasskey);
      expect(manager.asked, hasLength(1));
      expect(server.passkeyCalls, hasLength(1));
      expect(find.text(failed), findsNothing);
      unchanged(tester);
    });

    testWidgets('kein passender Passkey im Manager', (tester) async {
      server.passkey['ask'] = [SignInServer.task('t1')];
      manager.answer = PlatformException(code: 'android.credentials.GetCredentialException.TYPE_NO_CREDENTIAL');
      await start(tester);
      await tap(tester, withPasskey);
      expect(find.text(failed), findsOneWidget);
      expect(server.passkeyCalls, hasLength(1));
      unchanged(tester);
    });

    testWidgets('ein Server ohne Passkeys', (tester) async {
      await start(tester);
      await tap(tester, withPasskey);
      expect(find.text(failed), findsOneWidget);
      expect(manager.asked, isEmpty);
      unchanged(tester);
    });

    testWidgets('der Server lehnt ab, danach geht es mit Passwort weiter', (tester) async {
      server.passkey['ask'] = [SignInServer.task('t1')];
      server.passkey['login'] = [no('bad_login', 401)];
      await start(tester);
      await tap(tester, withPasskey);
      expect(find.text(failed), findsOneWidget);
      expect(find.text(badCode), findsNothing);
      unchanged(tester);
      await tap(tester, go);
      expect(find.text(failed), findsNothing);
      expect(server.logins, hasLength(1));
    });

    testWidgets('ohne Netz und nach zu vielen Anmeldungen hilft auch das Passwort nicht', (tester) async {
      server.passkey['ask'] = [const SocketException('weg'), SignInServer.task('t1')];
      server.passkey['login'] = [
        no('too_many', 429, {'retry-after': '600'}),
      ];
      await start(tester);
      await tap(tester, withPasskey);
      expect(find.textContaining(offline), findsOneWidget);
      await tap(tester, withPasskey);
      expect(find.text('Zu viele Versuche. Ab 14:42 Uhr geht es wieder.'), findsOneWidget);
      expect(find.text(failed), findsNothing);
    });

    testWidgets('zu oft nach einer Aufgabe gefragt: das Passwort geht sofort', (tester) async {
      server.passkey['ask'] = [
        no('too_many', 429, {'retry-after': '600'}),
      ];
      await start(tester);
      await tap(tester, withPasskey);
      expect(find.text(failed), findsOneWidget);
      expect(find.textContaining('Zu viele Versuche'), findsNothing);
      unchanged(tester);
    });

    testWidgets('zwei schnelle Tipps geben die Knöpfe nicht zu früh frei', (tester) async {
      server.passkey['ask'] = [SignInServer.task('t1')];
      final picking = Completer<Object?>();
      manager.answer = picking;
      await start(tester);
      await tester.tap(withPasskey);
      await tester.tap(withPasskey);
      await tester.pump();
      expect(tester.widget<OutlinedButton>(withPasskey).enabled, isFalse);
      expect(find.text('Wird angemeldet …'), findsOneWidget);
      expect(manager.asked, hasLength(1));
      picking.complete(null);
      await tester.pumpAndSettle();
      unchanged(tester);
    });

    testWidgets('wer zurückgeht, bevor der Server antwortet, bekommt keinen Passwortmanager', (tester) async {
      final asking = Completer<http.Response>();
      server.passkey['ask'] = [asking];
      await start(tester);
      await tester.tap(withPasskey);
      await tester.pump();
      await tester.tap(find.byType(BackButton).last);
      await tester.pump();
      asking.complete(SignInServer.task('t1'));
      await tester.pumpAndSettle();
      expect(manager.asked, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('beim Warten ist alles gesperrt, wer zurückgeht, ist nicht angemeldet', (tester) async {
      server.passkey['ask'] = [SignInServer.task('t1')];
      final picking = Completer<Object?>();
      manager.answer = picking;
      await start(tester);
      await tester.tap(withPasskey);
      await tester.pump();
      expect(tester.widget<OutlinedButton>(withPasskey).enabled, isFalse);
      expect(tester.widget<FilledButton>(go).enabled, isFalse);
      expect(find.text('Wird angemeldet …'), findsOneWidget);
      await tap(tester, find.byType(BackButton).last);
      server.passkey['login'] = [server.welcome(email: mail)];
      picking.complete('{"id":"pk"}');
      await tester.pumpAndSettle();
      expect(server.logouts, ['/v1/logout']);
      expect(store.entries, isEmpty);
    });

    testWidgets('vor Android 14 gibt es weder Knopf noch Angebot', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1')];
      await open(tester);
      await toLogin(tester);
      expect(withPasskey, findsNothing);
      await fill(tester);
      await tap(tester, go);
      await only(tester);
      expect(server.passkeyCalls, isEmpty);
      expect(find.text('Angemeldet.'), findsOneWidget);
      expect(find.byType(ConnectScreen), findsNothing);
    });
  });

  group('Angebot nach der Anmeldung mit Passwort', () {
    const question = 'Nächstes Mal mit Passkey anmelden?';
    const tooLate =
        'Zu deinem Konto ist kein Passkey angelegt. Das geht nur kurz nach dem Anmelden: '
        'Melde dich ab und dann mit Passwort neu an.';
    const leftover =
        'Im Passwortmanager liegt jetzt ein Passkey, der vielleicht nicht geht. Du kannst ihn dort löschen.';
    final create = find.widgetWithText(FilledButton, 'Passkey anlegen');

    Future<void> signIn(WidgetTester tester) async {
      manager.able = true;
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      await tap(tester, go);
      expect(find.text(question), findsNothing);
      await only(tester);
      expect(store.entries, {'sync_refresh': 'r1', 'sync_email': mail});
    }

    void done() {
      expect(find.byType(ConnectScreen), findsNothing);
      expect(store.entries, {'sync_refresh': 'r1', 'sync_email': mail});
      expect(server.logouts, isEmpty);
    }

    testWidgets('annehmen: mit frischem Ticket, und was der Passkey nicht kann', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1'), SignInServer.task('t2')];
      server.passkey['save'] = [http.Response('', 204)];
      await signIn(tester);
      expect(find.text(question), findsOneWidget);
      expect(find.text('Angemeldet.'), findsOneWidget);
      expect(find.textContaining('nicht deine Einträge'), findsOneWidget);
      expect(manager.asked, isEmpty);
      await tap(tester, create);
      expect(manager.asked, [('passkeyNew', '{"challenge":"zu t2"}')]);
      expect(
        '${server.passkeyCalls}',
        '${[
          ('new', null, true),
          ('new', null, true),
          ('save', {
            'ticket': 't2',
            'credential': {'id': 'pk'},
          }, true),
        ]}',
      );
      expect(find.text('Passkey angelegt.'), findsOneWidget);
      done();
    });

    testWidgets('ablehnen oder zurück: angemeldet bleibt Mika trotzdem', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1')];
      await signIn(tester);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Nein danke'));
      expect(server.passkeyCalls, hasLength(1));
      done();

      store.entries.clear();
      server = SignInServer()..passkey['new'] = [SignInServer.task('t1')];
      await signIn(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      done();
    });

    testWidgets('im Manager abgebrochen bleibt die Frage stehen', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1')];
      server.passkey['save'] = [http.Response('', 204)];
      manager.answer = null;
      await signIn(tester);
      await tap(tester, create);
      expect(find.text(question), findsOneWidget);
      expect(server.passkeyCalls.map((c) => c.$1), ['new', 'new']);
      manager.answer = '{"id":"pk"}';
      await tap(tester, create);
      expect(find.text('Passkey angelegt.'), findsOneWidget);
      done();
    });

    for (final (name, answer) in [
      ('kein Passkey am Server', no('not_found', 404)),
      ('fünf sind schon da', no('passkeys_full', 409)),
      ('die Anmeldung ist zu alt', no('login_again', 403)),
      ('kein Netz', const SocketException('weg')),
    ]) {
      testWidgets('kein Angebot und kein Fehler: $name', (tester) async {
        server.passkey['new'] = [answer];
        await signIn(tester);
        expect(server.passkeyCalls, hasLength(1));
        expect(find.text('Angemeldet.'), findsOneWidget);
        done();
      });
    }

    testWidgets('die Anmeldung wartet nicht auf die Antwort', (tester) async {
      final held = Completer<http.Response>();
      server.passkey['new'] = [held];
      await signIn(tester);
      done();
      held.complete(SignInServer.task('t1'));
      await tester.pumpAndSettle();
      expect(find.text(question), findsNothing);
    });

    testWidgets('fünf sind erst beim Tippen da', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1'), no('passkeys_full', 409)];
      await signIn(tester);
      await tap(tester, create);
      expect(find.text('Zu deinem Konto gibt es schon fünf Passkeys. Mehr gehen nicht.'), findsOneWidget);
      expect(find.text(question), findsNothing);
      expect(create, findsNothing);
      expect(manager.asked, isEmpty);
      await tap(tester, find.widgetWithText(FilledButton, 'Weiter'));
      done();
    });

    testWidgets('fünf sind erst beim Speichern da', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1')];
      server.passkey['save'] = [no('passkeys_full', 409)];
      await signIn(tester);
      await tap(tester, create);
      expect(find.text('Zu deinem Konto gibt es schon fünf Passkeys. Mehr gehen nicht.'), findsOneWidget);
      expect(create, findsNothing);
      expect(server.logouts, isEmpty);
    });

    testWidgets('hat der Manager schon einen für das Konto, verschwindet es ohne Fehler', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1')];
      manager.answer = PlatformException(code: 'passkey_there');
      await signIn(tester);
      await tap(tester, create);
      expect(find.text(question), findsNothing);
      expect(find.text('Passkey angelegt.'), findsNothing);
      expect(server.passkeyCalls.map((c) => c.$1), ['new', 'new']);
      done();
    });

    testWidgets('ist die Frist um, steht da, dass keiner angelegt ist und wie es geht', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1'), no('login_again', 403)];
      await signIn(tester);
      await tap(tester, create);
      expect(find.text(tooLate), findsOneWidget);
      expect(find.text(leftover), findsNothing);
      expect(find.text(question), findsNothing);
      expect(create, findsNothing);
      expect(manager.asked, isEmpty);
      await tap(tester, find.widgetWithText(FilledButton, 'Weiter'));
      done();
    });

    testWidgets('ist die Frist erst beim Speichern um, liegt schon einer im Manager', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1')];
      server.passkey['save'] = [no('login_again', 403)];
      await signIn(tester);
      await tap(tester, create);
      expect(find.text(tooLate), findsOneWidget);
      expect(find.text(leftover), findsOneWidget);
      expect(find.text('Passkey angelegt.'), findsNothing);
      await tap(tester, find.widgetWithText(FilledButton, 'Weiter'));
      done();
    });

    testWidgets('bricht das Netz vor dem Speichern ab, lässt sich der im Manager löschen', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1'), const SocketException('weg'), SignInServer.task('t2')];
      server.passkey['save'] = [const SocketException('weg'), http.Response('', 204)];
      await signIn(tester);
      await tap(tester, create);
      expect(find.textContaining(offline), findsOneWidget);
      expect(find.text(leftover), findsNothing);
      await tap(tester, create);
      expect(find.textContaining(offline), findsOneWidget);
      expect(find.text(leftover), findsOneWidget);
      await tap(tester, create);
      expect(find.text('Passkey angelegt.'), findsOneWidget);
      done();
    });

    testWidgets('kommt die Antwort kaputt aus dem Manager, kann dort trotzdem einer liegen', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1')];
      manager.answer = PlatformException(code: 'bad_answer');
      await signIn(tester);
      await tap(tester, create);
      expect(find.text('Das hat nicht geklappt. Versuch es noch mal.'), findsOneWidget);
      expect(find.text(leftover), findsOneWidget);
      expect(server.passkeyCalls.map((c) => c.$1), ['new', 'new']);
      manager.answer = PlatformException(code: 'android.credentials.CreateCredentialException.TYPE_NO_CREATE_OPTIONS');
      await tap(tester, create);
      expect(find.text(leftover), findsNothing);
    });

    testWidgets('zwei schnelle Tipps fragen nur einmal', (tester) async {
      server.passkey['new'] = [SignInServer.task('t1')];
      final making = Completer<Object?>();
      manager.answer = making;
      await signIn(tester);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(create);
      await tester.tap(create);
      await tester.pump();
      expect(manager.asked, hasLength(1));
      expect(tester.widget<FilledButton>(create).enabled, isFalse);
      making.complete(null);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(create).enabled, isTrue);
    });

    testWidgets('wer zurückgeht, bevor der Server antwortet, legt keinen an', (tester) async {
      final asking = Completer<http.Response>();
      server.passkey['new'] = [SignInServer.task('t1'), asking];
      await signIn(tester);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(create);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump();
      asking.complete(SignInServer.task('t2'));
      await tester.pumpAndSettle();
      expect(manager.asked, isEmpty);
      expect(tester.takeException(), isNull);
      done();
    });

    testWidgets('scheitert es anders, geht es noch mal', (tester) async {
      server.passkey['new'] = [for (var i = 1; i < 4; i++) SignInServer.task('t$i')];
      server.passkey['save'] = [no('bad_passkey', 400), http.Response('', 204)];
      await signIn(tester);
      await tap(tester, create);
      expect(find.text('Das hat nicht geklappt. Versuch es noch mal.'), findsOneWidget);
      await tap(tester, create);
      expect(find.text('Passkey angelegt.'), findsOneWidget);
      // jedes Ticket gilt nur einmal
      expect(
        [
          for (final c in server.passkeyCalls)
            if (c.$1 == 'save') c.$2!['ticket'],
        ],
        ['t2', 't3'],
      );
      done();
    });
  });

  group('anmelden', () {
    testWidgets('alles geht in einem Aufruf hin, gemerkt werden nur Token und E-Mail', (tester) async {
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      final typedIn = [
        for (final f in [password, code]) tester.widget<TextField>(f).controller!,
      ];
      final gone = <String>[];
      for (final one in typedIn) {
        one.addListener(() => gone.add(one.text));
      }
      await tap(tester, go);
      expect(server.logins, [
        {'email': mail, 'password': secret, 'code': '123456'},
      ]);
      expect(store.entries, isEmpty);
      await only(tester);
      expect(store.entries, {'sync_refresh': 'r1', 'sync_email': mail});
      // die Felder sind geleert, nicht nur weg
      expect(gone, ['', '']);
      expect(find.byType(ConnectScreen), findsNothing);
      expect(find.text(mail), findsOneWidget);
      expect(find.text('Angemeldet.'), findsOneWidget);
    });

    testWidgets('mit Ersatzcode geht nur der hin, egal wie er getippt ist', (tester) async {
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      await tap(tester, find.text('Ersatzcode verwenden'));
      expect(code, findsNothing);
      expect(typed(tester, spare), '');
      await tester.enterText(spare, 'abcd efgh-JKMN pqrs ');
      await tap(tester, go);
      expect(server.logins, [
        {'email': mail, 'password': secret, 'recovery_code': 'abcdefghJKMNpqrs'},
      ]);
      await only(tester);
      expect(store.entries, hasLength(2));
    });

    testWidgets('zurück zum Code aus der App, E-Mail und Passwort bleiben', (tester) async {
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      await tap(tester, find.text('Ersatzcode verwenden'));
      await tap(tester, find.text('Code aus der App verwenden'));
      expect((typed(tester, email), typed(tester, password), typed(tester, code)), (' $mail ', secret, ''));
    });

    testWidgets('fehlt etwas, fragt die Seite danach statt den Server', (tester) async {
      await open(tester);
      await toLogin(tester);
      await tap(tester, go);
      expect(find.text('Trag deine E-Mail ein.'), findsOneWidget);
      await tester.enterText(email, mail);
      await tap(tester, go);
      expect(find.text('Trag deine E-Mail ein.'), findsNothing);
      expect(find.text('Trag dein Passwort ein.'), findsOneWidget);
      await tester.enterText(password, secret);
      await tester.enterText(code, '12345');
      await tap(tester, go);
      expect(find.text('Der Code hat 6 Ziffern.'), findsOneWidget);
      await tap(tester, find.text('Ersatzcode verwenden'));
      await tester.enterText(spare, 'ABCD-EFGH');
      await tap(tester, go);
      expect(find.text('Ein Ersatzcode hat 16 Zeichen.'), findsOneWidget);
      expect(server.logins, isEmpty);
    });

    testWidgets('der Code lässt sich mit Lücke einfügen, bleibt beim Tippen stehen und schickt nichts ab', (
      tester,
    ) async {
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        return switch (call.method) {
          'Clipboard.getData' => {'text': ' 123 456\n'},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await open(tester);
      await toLogin(tester);
      await tester.enterText(email, mail);
      await tester.enterText(password, secret);
      await tester.tap(code);
      await tester.pump();
      final before = tester.getRect(code);
      final typing = tester.state<EditableTextState>(find.descendant(of: code, matching: find.byType(EditableText)));
      await tester.runAsync(() => typing.pasteText(SelectionChangedCause.toolbar));
      await tester.pumpAndSettle();
      expect(typed(tester, code), '123456');
      expect(tester.getRect(code), before);
      expect(typing.widget.focusNode.hasFocus, isTrue);
      expect(server.logins, isEmpty);
    });

    testWidgets('das Passwort ist verdeckt und lässt sich zeigen', (tester) async {
      await open(tester);
      await toLogin(tester);
      expect(tester.widget<TextField>(password).obscureText, isTrue);
      await tap(tester, find.text('Passwort zeigen'));
      expect(tester.widget<TextField>(password).obscureText, isFalse);
      await tap(tester, find.text('Passwort verbergen'));
      final hidden = tester.widget<TextField>(password);
      expect((hidden.obscureText, hidden.enableSuggestions, hidden.autocorrect), (true, false, false));
    });

    testWidgets('„Weiter“ auf der Tastatur springt vom Passwort zum Code, auch zum Ersatzcode', (tester) async {
      await open(tester);
      await toLogin(tester);
      for (final (box, swap) in [(code, 'Ersatzcode verwenden'), (field('Ersatzcode'), 'Code aus der App verwenden')]) {
        await tester.showKeyboard(password);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pumpAndSettle();
        final typing = tester.widget<EditableText>(find.descendant(of: box, matching: find.byType(EditableText)));
        expect(typing.focusNode.hasFocus, isTrue);
        await tap(tester, find.text(swap));
      }
    });

    testWidgets('der Passwortmanager erkennt die Felder und fragt erst nach dem Erfolg', (tester) async {
      List<Object?> ended() => [
        for (final call in tester.testTextInput.log)
          if (call.method == 'TextInput.finishAutofillContext') call.arguments,
      ];
      await open(tester);
      await toLogin(tester);
      expect(tester.widget<TextField>(email).autofillHints, contains(AutofillHints.username));
      expect(tester.widget<TextField>(password).autofillHints, [AutofillHints.password]);
      expect(tester.widget<TextField>(code).autofillHints, [AutofillHints.oneTimeCode]);
      final group = find.ancestor(of: email, matching: find.byType(AutofillGroup));
      expect(find.descendant(of: group, matching: code), findsOneWidget);
      await tap(tester, find.text('Ersatzcode verwenden'));
      // null heißt: der Passwortmanager bekommt ihn nie zu sehen
      expect(tester.widget<TextField>(spare).autofillHints, isNull);

      await tap(tester, find.byType(BackButton).last);
      expect(ended(), [false]);
      await toLogin(tester);
      await fill(tester);
      await tap(tester, go);
      expect(ended().sublist(1).first, true);
    });

    testWidgets('ein Doppeltipp fragt nur einmal, beim Warten ist alles gesperrt', (tester) async {
      final held = Completer<http.Response>();
      server.login = () => held.future;
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      await tester.tap(go);
      await tester.tap(go, warnIfMissed: false);
      await tester.pump();
      expect(find.text('Wird angemeldet …'), findsOneWidget);
      expect(tester.widget<TextField>(password).enabled, isFalse);
      expect(server.logins, hasLength(1));
      held.complete(server.welcome());
      await tester.pumpAndSettle();
      expect(find.byType(LoginScreen), findsNothing);
    });

    testWidgets('wer beim Warten zurückgeht, ist nicht angemeldet, auch nicht auf dem Server', (tester) async {
      final held = Completer<http.Response>();
      server.login = () => held.future;
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      await tester.tap(go);
      await tester.pump();
      await tester.binding.handlePopRoute();
      // noch während die Seite hinausgleitet
      await tester.pump(const Duration(milliseconds: 50));
      held.complete(server.welcome());
      await tester.pumpAndSettle();
      expect(store.entries, isEmpty);
      expect(server.logouts, ['/v1/logout']);
      expect(find.byType(ServerScreen), findsOneWidget);
      expect(find.text(mail), findsNothing);
    });

    testWidgets('öffnet beim Warten eine Meldung eine andere Seite, gilt die Anmeldung trotzdem', (tester) async {
      final held = Completer<http.Response>();
      server.login = () => held.future;
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      await tester.tap(go);
      await tester.pump();
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const Text('Medikament'))));
      await tester.pumpAndSettle();
      held.complete(server.welcome());
      await tester.pumpAndSettle();
      expect(find.text('Medikament'), findsOneWidget);
      nav.pop();
      await tester.pumpAndSettle();
      expect(find.byType(LoginScreen), findsNothing);
      await only(tester);
      expect(store.entries, {'sync_refresh': 'r1', 'sync_email': mail});
      expect(find.text(mail), findsOneWidget);
    });

    testWidgets('klemmt der Keystore, gilt die Anmeldung nicht', (tester) async {
      store.stuck.add('sync_refresh');
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      await tap(tester, go);
      await only(tester);
      expect(
        find.text('Dein Handy konnte die Anmeldung nicht speichern. Versuch es mit einem neuen Code noch mal.'),
        findsOneWidget,
      );
      expect(typed(tester, email), mail);
      expect(store.entries, isEmpty);
    });
  });

  group('Fehler', () {
    Future<void> fails(WidgetTester tester, String text, {bool withSpare = false}) async {
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      if (withSpare) {
        await tap(tester, find.text('Ersatzcode verwenden'));
        await tester.enterText(spare, 'ABCD-EFGH-JKMN-PQRS');
      }
      await tap(tester, go);
      expect(find.text(text), findsOneWidget);
      expect((typed(tester, email).trim(), typed(tester, password)), (mail, secret));
      expect(tester.widget<FilledButton>(go).onPressed, isNotNull);
      expect(store.entries, isEmpty);
    }

    http.Response refused(String error, int status, {Duration? late}) =>
        SignInServer.reply({'error': error}, status, {if (late != null) 'date': HttpDate.format(now.add(late))});

    testWidgets('falsche Angaben: der verbrauchte Code ist weg, das Passwort bleibt', (tester) async {
      server.login = () => refused('bad_login', 401);
      await fails(tester, badCode);
      expect(typed(tester, code), '');
    });

    testWidgets('falscher Ersatzcode: er bleibt zum Nachsehen stehen', (tester) async {
      server.login = () => refused('bad_login', 401, late: const Duration(hours: 1));
      await fails(tester, badSpare, withSpare: true);
      expect(typed(tester, spare), 'ABCD-EFGH-JKMN-PQRS');
    });

    for (final (late, text) in const [
      (Duration(seconds: 29), badCode),
      (Duration(seconds: -29), badCode),
      (
        Duration(seconds: 50),
        'Die Uhr deines Handys geht etwa 1 Minute nach, darum passt der Code wahrscheinlich nicht. '
            'Stell in Android die automatische Uhrzeit ein und nimm dann einen neuen Code.',
      ),
      (
        Duration(minutes: -4),
        'Die Uhr deines Handys geht etwa 4 Minuten vor, darum passt der Code wahrscheinlich nicht. '
            'Stell in Android die automatische Uhrzeit ein und nimm dann einen neuen Code.',
      ),
      (
        Duration(hours: 5),
        'Die Uhr deines Handys geht falsch, darum passt der Code wahrscheinlich nicht. '
            'Stell in Android die automatische Uhrzeit ein und nimm dann einen neuen Code.',
      ),
    ]) {
      testWidgets('Uhr des Handys ${late.inSeconds} s daneben', (tester) async {
        server.login = () => refused('bad_login', 401, late: late);
        await fails(tester, text);
      });
    }

    testWidgets('zu viele Versuche: die Uhrzeit, ab der es geht', (tester) async {
      server.login = () => SignInServer.reply({'error': 'too_many', 'retry_after': 820}, 429);
      await fails(tester, 'Zu viele Versuche. Ab 14:45 Uhr geht es wieder.');
    });

    testWidgets('zu viele Versuche ohne Zeitangabe', (tester) async {
      server.login = () => http.Response('', 429);
      await fails(tester, 'Zu viele Versuche. Warte eine Viertelstunde und versuch es dann noch mal.');
    });

    testWidgets('kein Netz oder Server aus', (tester) async {
      server.login = () => throw const SocketException('Failed host lookup');
      await fails(tester, '$offline Versuch es gleich noch mal.');
    });

    testWidgets('das Zertifikat gilt nicht, etwa weil das Datum falsch ist', (tester) async {
      server.login = () => throw const HandshakeException(
        'Handshake error in client',
        OSError('CERTIFICATE_VERIFY_FAILED: certificate is not yet valid(handshake.cc:393)'),
      );
      await fails(
        tester,
        'Keine sichere Verbindung zu deinem Server. Prüf, ob Datum und Uhrzeit auf deinem Handy stimmen.',
      );
    });

    for (final (name, status) in const [('der Proxy davor', 502), ('eine fremde Seite', 200)]) {
      testWidgets('nur $name antwortet', (tester) async {
        server.login = () => http.Response('<html></html>', status);
        await fails(tester, 'Dein Server antwortet gerade nicht richtig. Versuch es später noch mal.');
      });
    }

    testWidgets('bricht der Server nach 10 Sekunden ab, wartet die App so lange und sagt es', (tester) async {
      server.login = () => Future.delayed(const Duration(seconds: 10), () => refused('internal', 500));
      await open(tester);
      await toLogin(tester);
      await fill(tester);
      await tester.tap(go);
      await tester.pump(const Duration(seconds: 9));
      expect(find.text('Wird angemeldet …'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Dein Server antwortet gerade nicht richtig. Versuch es später noch mal.'), findsOneWidget);
    });

    testWidgets('ein Code, den diese Version nicht kennt', (tester) async {
      server.login = () => refused('teapot', 418);
      await fails(tester, 'Das hat nicht geklappt. Versuch es noch mal.');
    });

    testWidgets('nichts davon steht im Log', (tester) async {
      final lines = <String?>[];
      final before = debugPrint;
      debugPrint = (line, {wrapWidth}) => lines.add(line);
      try {
        server.login = () => refused('bad_login', 401);
        await fails(tester, badCode);
      } finally {
        debugPrint = before;
      }
      expect(lines, isNotEmpty);
      expect(lines.join(), isNot(anyOf(contains(mail), contains('geheim'), contains('123456'))));
    });

    testWidgets('der Satz steht im Bild und TalkBack sagt ihn an', (tester) async {
      final talk = tester.ensureSemantics();
      server.login = () => refused('bad_login', 401);
      await open(tester, height: 640, scale: 2);
      await toLogin(tester);
      await fill(tester);
      await tap(tester, go);
      final told = find.text(badCode);
      expect(told.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(told).dy, lessThanOrEqualTo(640));
      expect(tester.getSemantics(told).flagsCollection.isLiveRegion, isTrue);
      talk.dispose();
    });
  });

  group('Seite „Server“', () {
    const why =
        'Dein Server kann deine Einträge laufend sichern, verschlüsselt. Und du kannst dein Essen fotografieren, dann '
        'schlägt dir Kriegich den Eintrag vor. Alles andere geht auch ohne.';
    const over =
        'Du bist nicht mehr angemeldet. Das ist normal, ohne Abgleich gilt eine Anmeldung höchstens 30 Tage. '
        'An deinen Einträgen hat sich nichts geändert.';

    testWidgets('noch nie angemeldet: wozu es gut ist, und kein Aufruf', (tester) async {
      await open(tester);
      expect(find.text(why), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Anmelden'), findsOneWidget);
      expect(find.text('Abmelden'), findsNothing);
      expect(server.refreshes, 0);
    });

    testWidgets('angemeldet: E-Mail und Abmelden', (tester) async {
      signedIn();
      await open(tester);
      expect(find.text('Angemeldet als'), findsOneWidget);
      expect(find.text(mail), findsOneWidget);
      expect(tester.widgetList(find.byType(FilledButton)), hasLength(1));
      expect(find.widgetWithText(FilledButton, 'Abgleich einschalten'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Abmelden'), findsOneWidget);
      // gefragt wird der Server, sonst fiele das Ende der Anmeldung erst beim Foto auf
      expect(server.refreshes, 1);
    });

    for (final error in ['session_revoked', 'refresh_invalid']) {
      testWidgets('vom Server abgemeldet ($error) sieht normal aus, die E-Mail steht schon da', (tester) async {
        signedIn();
        server.refresh = () => SignInServer.reply({'error': error}, 401);
        await open(tester);
        expect(find.text(over), findsOneWidget);
        expect(find.text(mail), findsNothing);
        expect(store.entries, {'sync_email': mail});
        await tap(tester, find.widgetWithText(FilledButton, 'Neu anmelden'));
        expect(typed(tester, email), mail);
        await tester.enterText(password, secret);
        await tester.enterText(code, '123456');
        await tap(tester, go);
        await only(tester);
        expect(find.text('Angemeldet als'), findsOneWidget);
      });
    }

    for (final (name, answer, text) in [
      ('ohne Netz', () => throw const SocketException('aus'), offline),
      ('Server gestört', () => http.Response('', 502), 'Dein Server antwortet gerade nicht richtig.'),
    ]) {
      testWidgets('$name bleibt man angemeldet', (tester) async {
        signedIn();
        server.refresh = answer;
        await open(tester);
        expect(find.text(mail), findsOneWidget);
        expect(find.text(text), findsOneWidget);
        expect(store.entries['sync_refresh'], 'r0');
      });
    }

    testWidgets('ist „Essen“ aus, steht da, was für Fotos fehlt', (tester) async {
      const missing = 'Für Fotos vom Essen muss in den Einstellungen unter „Bereiche“ auch „Essen“ an sein.';
      await open(tester, food: false);
      expect(find.text(missing), findsOneWidget);
      signedIn();
      await open(tester, food: false);
      expect(find.text(missing), findsOneWidget);
      expect(find.textContaining('stehen beim Eintragen'), findsNothing);
      server.refresh = () => SignInServer.reply({'error': 'session_revoked'}, 401);
      await open(tester, food: false);
      expect(find.text(over), findsOneWidget);
      expect(find.text(missing), findsOneWidget);
      expect(find.textContaining('gehen wieder'), findsNothing);

      signedIn();
      server.refresh = null;
      await open(tester);
      expect(find.text(missing), findsNothing);
      expect(find.textContaining('stehen beim Eintragen'), findsOneWidget);
    });

    testWidgets('abmelden fragt nach; danach ist nichts mehr da', (tester) async {
      signedIn();
      await open(tester);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Abmelden'));
      expect(find.text('Abmelden?'), findsOneWidget);
      expect(
        find.text(
          'Fotos vom Essen gehen dann erst wieder, wenn du dich neu anmeldest. An deinen Einträgen ändert sich nichts.',
        ),
        findsOneWidget,
      );
      await tap(tester, find.widgetWithText(TextButton, 'Angemeldet bleiben'));
      expect(store.entries, hasLength(2));

      await tap(tester, find.widgetWithText(OutlinedButton, 'Abmelden'));
      await tap(tester, find.widgetWithText(TextButton, 'Abmelden'));
      expect(store.entries, isEmpty);
      expect(server.logouts, ['/v1/logout']);
      expect(find.text(why), findsOneWidget);
      expect(find.text('Abgemeldet.'), findsOneWidget);
    });

    testWidgets('abmelden geht auch ohne Netz', (tester) async {
      signedIn();
      server.refresh = () => throw const SocketException('aus');
      await open(tester);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Abmelden'));
      await tap(tester, find.widgetWithText(TextButton, 'Abmelden'));
      expect(store.entries, isEmpty);
      expect(find.text(why), findsOneWidget);
      expect(find.text(offline), findsNothing);
    });

    testWidgets('keine Screenshots, solange eine der Seiten offen ist', (tester) async {
      await open(tester);
      expect(covered, [true]);
      await toLogin(tester);
      await tap(tester, find.byType(BackButton).last);
      expect(covered, [true]);
      await tap(tester, find.byType(BackButton));
      expect(covered, [true, false]);
    });
  });

  group('Aussehen', () {
    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        final kind = '${look.name}-${(scale * 100).round()}';
        testWidgets('passt auf 360 dp, $kind', (tester) async {
          final talk = tester.ensureSemantics();
          Future<void> fits(String name) async {
            tester.view.physicalSize = const Size(360, 740);
            await tester.pumpAndSettle();
            await takePicture(tester, '$name-$kind');
            expect(tester.takeException(), isNull, reason: name);
            // am Rand Angeschnittenes zählte sonst als zu klein
            tester.view.physicalSize = const Size(360, 2400);
            await tester.pumpAndSettle();
            await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
            await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }

          await open(tester, scale: scale, look: look);
          await fits('neu');
          await toLogin(tester);
          await fits('formular');
          await fill(tester);
          server.login = () => SignInServer.reply({'error': 'bad_login'}, 401);
          await tap(tester, go);
          await fits('fehler');
          await tap(tester, find.text('Ersatzcode verwenden'));
          await fits('ersatzcode');
          signedIn();
          store.entries['sync_email'] = 'eine.ziemlich.lange.adresse@verein.example.org';
          await open(tester, scale: scale, look: look);
          await fits('angemeldet');
          await tap(tester, find.widgetWithText(OutlinedButton, 'Abmelden'));
          await fits('frage');
          server.refresh = () => SignInServer.reply({'error': 'session_revoked'}, 401);
          signedIn();
          await open(tester, scale: scale, look: look);
          await fits('abgelaufen');
          talk.dispose();
        });
      }
    }

    testWidgets('mit offener Tastatur bleibt „Anmelden“ erreichbar', (tester) async {
      await open(tester, height: 740);
      await toLogin(tester);
      await tester.tap(code);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(code).dy, lessThanOrEqualTo(440));
      await tester.ensureVisible(go);
      await tester.pumpAndSettle();
      expect(go.hitTestable(), findsOneWidget);
    });
  });
}
