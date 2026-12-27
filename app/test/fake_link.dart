import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/copy.dart' show Gaps;
import 'package:schritt/sync/link.dart';
import 'package:schritt/sync/sync.dart';

import 'fake_server.dart';
import 'fakes.dart';

Restorer idleRestorer() => Restorer(host: FakeRestoreHost(), reopen: () async {}, onReady: () {});

// ein echter Link zu einer Anmeldung aus dem Test
Link linkFor(AppDb db, Account account) => Link(
  Syncer(
    db,
    account,
    ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient((_) async => http.Response('', 500))),
    FakeSealer(),
  ),
  idleRestorer(),
);

// zählt nur die Läufe und endet, wie der Test es sagt
class CountedSyncer extends Syncer {
  CountedSyncer(AppDb db) : super(db, Account(FakeServer()), FakeServer(), FakeSealer());

  var runs = 0;
  var end = SyncEnd.done;
  Duration? again;

  @override
  Duration? get retryIn => again;

  @override
  Future<SyncEnd> run() async {
    if (super.held) return SyncEnd.held;
    runs++;
    notifyListeners();
    return end;
  }
}

// spielt vor, was der Test sagt: Next, SyncEnd, LinkRefused oder ein Completer dafür
class FakeLink extends Link {
  FakeLink(AppDb db, Account account) : super(linkFor(db, account).syncer, idleRestorer());

  final calls = <String>[];
  final answers = <Object?>[];
  // kommt in dieser Reihenfolge zur Frage
  final gaps = <Gaps>[];

  void show(LinkStep step, [int rows = 0]) => progress.value = (step: step, rows: rows);

  Future<Object?> _next(String call) async {
    calls.add(call);
    var answer = answers.isEmpty ? null : answers.removeAt(0);
    if (answer is Completer<Object?>) answer = await answer.future;
    progress.value = null;
    if (answer is LinkRefused) throw answer;
    return answer;
  }

  @override
  Future<Next> login(String email, String password, {String? code, String? recoveryCode}) async =>
      (await _next('login'))! as Next;

  // ob der Server einen Passkey anlegen ließe
  var offers = false;

  @override
  Future<bool> offersPasskey() async => offers;

  @override
  Future<PasskeyEnd> addPasskey(Future<String?> Function(String options) manager) async =>
      (await _next('addPasskey'))! as PasskeyEnd;

  @override
  Future<Next> recover(String text) async => (await _next('recover $text'))! as Next;

  @override
  Future<void> signInOnly() => _next('signInOnly');

  @override
  Future<String> showKey() async => (await _next('showKey'))! as String;

  @override
  Future<SyncEnd> setUp() async => (await _next('setUp'))! as SyncEnd;

  @override
  Future<SyncEnd> resume() async => (await _next('resume'))! as SyncEnd;

  Future<bool> _asked(Future<bool> Function(Gaps gaps) ask) async {
    while (gaps.isNotEmpty) {
      show(LinkStep.copying);
      if (!await ask(gaps.removeAt(0))) {
        progress.value = null;
        return false;
      }
    }
    return true;
  }

  @override
  Future<SyncEnd?> sendPhone({required Future<bool> Function(Gaps gaps) ask}) async {
    if (!await _asked(ask)) return null;
    return (await _next('sendPhone'))! as SyncEnd;
  }

  @override
  Future<bool> takeServer({
    required Future<bool> Function(Gaps gaps) ask,
    required void Function() onSwitched,
    bool withoutBroken = false,
  }) async {
    if (!await _asked(ask)) return false;
    await _next(withoutBroken ? 'takeServer ohne' : 'takeServer');
    onSwitched();
    return true;
  }

  @override
  Future<void> cancel() async => calls.add('cancel');

  @override
  Future<void> signOut() => _next('signOut');

  @override
  void stop() => calls.add('stop');
}
