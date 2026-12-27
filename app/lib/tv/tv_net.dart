import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient, IOException;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' show IOClient;

// unreachable ist auch alles, was nicht vom richtigen Dienst stammt, etwa die Anmeldeseite eines fremden WLANs
enum TvHitch {
  unreachable,
  signedOut,
  unencrypted,
  homeOnly,
  quickOff,
  codeExpired,
  wrongLogin,
  locked,
  noTv,
  refused,
  gone,
  listed,
  unsure,
}

class TvError implements Exception {
  const TvError(this.hitch);

  final TvHitch hitch;

  @override
  String toString() => 'TvError ${hitch.name}';
}

// was Mika als Adresse tippt; ohne Schema gilt https
Uri tvBase(String typed) {
  final text = typed.trim();
  final Uri at;
  try {
    at = Uri.parse(text.contains('://') ? text : 'https://$text');
  } on FormatException {
    throw const TvError(TvHitch.unreachable);
  }
  if (at.isScheme('http')) throw const TvError(TvHitch.unencrypted);
  if (!at.isScheme('https') || at.host.isEmpty || at.userInfo.isNotEmpty) throw const TvError(TvHitch.unreachable);
  return Uri(
    scheme: 'https',
    host: at.host,
    port: at.hasPort ? at.port : null,
    path: at.path.endsWith('/') ? at.path : '${at.path}/',
  );
}

// Klasse statt Record, dessen toString nennte das Geheimnis
class QuickCode {
  const QuickCode({required this.code, required this.secret});

  // die Zahl, die Mika in Jellyfin eintippt
  final String code;
  final String secret;
}

// so melden sich Jellyfin und Seerr an, A ist der Zugang
abstract interface class TvSignIn<A> {
  Future<QuickCode> quickStart();
  // null heißt abgebrochen; nach unreachable gilt dieselbe Zahl weiter
  Future<A?> quickWait(QuickCode quick, {required Future<void> stop});
  Future<A> login(String name, String password);
  Future<void> logout(A access);
}

Future<A?> waitForCode<A>({
  required Future<bool> Function(Future<void> halt) ready,
  required Future<A> Function() signIn,
  required Future<void> Function(A access) logout,
  required Duration pause,
  required Future<void> stop,
}) async {
  var stopped = false;
  final halt = stop.whenComplete(() => stopped = true);
  try {
    while (!await ready(halt)) {
      await _rest(pause, halt);
      if (stopped) return null;
    }
    if (stopped) return null;
    final access = await signIn();
    if (!stopped) return access;
    // sonst bliebe dort ein Gerät angemeldet, das niemand kennt
    await logout(access);
    return null;
  } on TvError {
    if (stopped) return null;
    rethrow;
  }
}

Future<void> _rest(Duration pause, Future<void> stop) async {
  final over = Completer<void>();
  final timer = Timer(pause, over.complete);
  await Future.any([stop, over.future]);
  timer.cancel();
}

T must<T>(Object? field) => field is T ? field : throw const FormatException('Feld passt nicht');

T? maybe<T>(Object? field) => field is T? ? field : throw const FormatException('Feld passt nicht');

// fremder Text, für eine Zeile
String oneLine(Object? text, {int most = 40}) =>
    (maybe<String>(text) ?? '').replaceAll(RegExp(r'\s+'), ' ').trim().characters.take(most).toString();

T readTvJson<T, J>(Uint8List bytes, T Function(J json) read) {
  try {
    return read(must(jsonDecode(utf8.decode(bytes))));
  } on FormatException {
    throw const TvError(TvHitch.unreachable);
  }
}

const _maxReply = 4 << 20;

typedef TvReply = ({int status, List<String> cookies, Uint8List bytes});

// abbrechen lässt sich eine Anfrage erst, wenn die Verbindung steht, der Aufbau braucht seine eigene Grenze
http.Client tvWeb() => IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 8));

// eine Verbindung für viele Anfragen; close() nach jeder Anfrage tut hier nichts
class OpenLine extends http.BaseClient {
  OpenLine(this._web);

  final http.Client _web;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _web.send(request);

  void hangUp() => _web.close();
}

// within gilt für die ganze Anfrage, nicht je Schritt
Future<TvReply> sendTv(
  http.Client Function() client,
  http.Request request,
  Duration within, {
  Future<void>? stop,
}) async {
  // Dart hält sich nicht sicher an Androids Verbot von Klartext
  if (!request.url.isScheme('https')) throw const TvError(TvHitch.unencrypted);
  final late = Completer<void>();
  final sent = http.AbortableRequest(request.method, request.url, abortTrigger: Future.any([late.future, ?stop]))
    ..headers.addAll(request.headers)
    ..bodyBytes = request.bodyBytes
    ..followRedirects = false;
  final web = client();
  try {
    return await _fetch(web, sent).timeout(within);
  } on FormatException {
    throw const TvError(TvHitch.unreachable);
  } on TimeoutException {
    // close() schließt eine gemeinsame Verbindung nicht, die Anfrage liefe sonst weiter
    late.complete();
    throw const TvError(TvHitch.unreachable);
  } on IOException {
    throw const TvError(TvHitch.unreachable);
  } on http.ClientException {
    throw const TvError(TvHitch.unreachable);
  } finally {
    web.close();
  }
}

Future<TvReply> _fetch(http.Client web, http.Request request) async {
  final reply = await web.send(request);
  final bytes = BytesBuilder(copy: false);
  await for (final piece in reply.stream) {
    bytes.add(piece);
    if (bytes.length > _maxReply) throw const TvError(TvHitch.unreachable);
  }
  return (
    status: reply.statusCode,
    cookies: reply.headersSplitValues['set-cookie'] ?? const [],
    bytes: bytes.takeBytes(),
  );
}
