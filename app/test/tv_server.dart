import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

typedef Asked = ({String method, Uri uri, String? auth, String? cookie, String? guard, String body});

// Jellyfin oder Seerr mit erfundenen Titeln, über ein Zertifikat, das nur dieser Test kennt
class TvServer {
  TvServer._(this._server) {
    _server.listen(_take, onError: (_) => refusedHandshakes++);
  }

  static Future<TvServer> open(SecurityContext? tls) async => TvServer._(
    tls == null
        ? await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
        : await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls),
  );

  final HttpServer _server;
  final asked = <Asked>[];
  final answers = <String, FutureOr<void> Function(HttpRequest request)>{};
  var refusedHandshakes = 0;

  int get port => _server.port;

  // gerade offene Verbindungen
  int get lines => _server.connectionsInfo().total;

  void json(String path, Object? body, [int status = 200]) => answers[path] = (request) {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(body is String ? body : jsonEncode(body));
  };

  Future<void> _take(HttpRequest request) async {
    final body = await utf8.decodeStream(request);
    asked.add((
      method: request.method,
      uri: request.uri,
      auth: request.headers.value('authorization'),
      cookie: request.headers.value('cookie'),
      guard: request.headers.value('x-xsrf-token'),
      body: body,
    ));
    final answer = answers[request.uri.path];
    if (answer == null) request.response.statusCode = 404;
    await answer?.call(request);
    // der Klient darf schon weg sein
    await request.response.close().catchError((_) {});
  }

  Future<void> close() => _server.close(force: true);
}

Future<({SecurityContext server, SecurityContext client})> madeTls(Directory dir) async {
  final made = await Process.run('openssl', [
    'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=localhost', //
    '-addext', 'subjectAltName=DNS:localhost,IP:127.0.0.1',
    '-keyout', '${dir.path}/key.pem', '-out', '${dir.path}/cert.pem',
  ]);
  expect(made.exitCode, 0, reason: '${made.stderr}');
  return (
    server: SecurityContext()
      ..useCertificateChain('${dir.path}/cert.pem')
      ..usePrivateKey('${dir.path}/key.pem'),
    client: SecurityContext(withTrustedRoots: false)..setTrustedCertificates('${dir.path}/cert.pem'),
  );
}
