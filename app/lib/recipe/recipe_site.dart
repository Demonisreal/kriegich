import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import '../src/rust/api/food.dart';

// offline heißt auch: den Namen kennt keiner, beides sieht von hier gleich aus
enum RecipeHitch { offline, slow, closed, umlaut, noRecipe }

class RecipeError implements Exception {
  const RecipeError(this.hitch);

  final RecipeHitch hitch;
}

abstract class RecipeSite {
  // wirft RecipeError
  Future<RecipeDraft> fetch(Uri page);
}

const _maxPage = 3 << 20;
const _maxHops = 3;
const _maxLink = 2000;
const _maxTries = 4;

const _shareTags = {
  'fbclid', 'gclid', 'dclid', 'gbraid', 'wbraid', 'msclkid', 'yclid', 'igsh', 'igshid', 'mibextid', 'mc_cid', //
  'mc_eid', 'srsltid', 'epik',
};

// Geteiltes bringt oft einen Satz mit, getippt fehlt meist das https
Uri? linkIn(String text) {
  final alone = text.trim();
  final found =
      RegExp(r'https?://[^\s<>"„“”»«]+', caseSensitive: false).stringMatch(text) ??
      (alone.length > _maxLink
          ? null
          : RegExp(
              r"""^[(\[<"'„“»«‚‘]*([\p{L}\p{N}_-]+(\.[\p{L}\p{N}_-]+)+([/?#][^\s<>"„“”»«]*)?)[^\s\p{L}\p{N}/?#]*$""",
              unicode: true,
            ).firstMatch(alone)?[1]);
  if (found == null || found.length > _maxLink) return null;
  final typed = Uri.tryParse(_untagged(_bare(found)));
  if (typed == null) return null;
  final link = (typed.hasScheme ? typed.replace(scheme: 'https') : Uri.tryParse('https://$typed'))?.removeFragment();
  return link == null || link.host.isEmpty || link.userInfo.isNotEmpty ? null : link;
}

// Satzzeichen dahinter und die Klammer drumherum, aber nicht die aus „suppe_(rot)“
String _bare(String found) {
  var link = found;
  bool extra(String open, String shut) =>
      link.endsWith(shut) && shut.allMatches(link).length > open.allMatches(link).length;
  while (link.isNotEmpty && ".,;:!?…'‘’".contains(link[link.length - 1]) || extra('(', ')') || extra('[', ']')) {
    link = link.substring(0, link.length - 1);
  }
  return link;
}

// was nur zählt, woher jemand kommt
String _untagged(String link) {
  final [page, ...rest] = link.split('#').first.split('?');
  if (rest.isEmpty) return page;
  final parts = rest.join('?').split('&');
  final kept = parts.where((part) {
    final key = part.split('=').first.toLowerCase();
    return !key.startsWith('utm_') && !_shareTags.contains(key);
  });
  return kept.isEmpty ? page : '$page?${kept.join('&')}';
}

String siteName(Uri page) {
  final host = page.host.replaceFirst(RegExp(r'^www\.'), '');
  try {
    final name = Uri.decodeComponent(host);
    // alles andere kann einen fremden Namen vortäuschen
    return RegExp(r'^[a-z0-9äöüß.-]+$').hasMatch(name) ? name : host;
  } on FormatException {
    return host;
  }
}

class WebRecipes implements RecipeSite {
  const WebRecipes({
    this.lookup = InternetAddress.lookup,
    this.dial = Socket.startConnect,
    this.secure = _secure,
    this.within = const Duration(seconds: 15),
  });

  final Future<List<InternetAddress>> Function(String host) lookup;
  final Future<ConnectionTask<Socket>> Function(InternetAddress at, int port) dial;
  final Future<Socket> Function(Socket plain, String host) secure;
  // für alles zusammen, samt Weiterleitungen
  final Duration within;

  @override
  Future<RecipeDraft> fetch(Uri page) async {
    final line = _Line();
    final client = HttpClient()
      ..userAgent = null
      ..findProxy = null
      ..connectionFactory = (page, _, _) => _connect(page, line);
    try {
      final (bytes, type) = await _load(client, page).timeout(within);
      return await recipeFromPage(page: bytes, contentType: type) ?? (throw const RecipeError(RecipeHitch.noRecipe));
    } on RecipeError {
      rethrow;
    } on TimeoutException {
      throw const RecipeError(RecipeHitch.slow);
    } on SocketException catch (e) {
      // 101 ist ENETUNREACH, 110 ETIMEDOUT
      throw RecipeError(switch (e.osError?.errorCode) {
        101 => RecipeHitch.offline,
        110 => RecipeHitch.slow,
        _ when e.message.startsWith('Failed host lookup') => RecipeHitch.offline,
        _ => RecipeHitch.closed,
      });
    } catch (_) {
      // auch Error: eine Weiterleitung ohne Rechnernamen ist für HttpClient ein ArgumentError
      throw const RecipeError(RecipeHitch.closed);
    } finally {
      line.hangUp();
      client.close(force: true);
    }
  }

  Future<(Uint8List, String?)> _load(HttpClient client, Uri page) async {
    var at = page;
    for (var hops = 0; ; hops++) {
      if (!at.isScheme('https') || at.userInfo.isNotEmpty) throw const RecipeError(RecipeHitch.closed);
      // Uri kodiert Umlaute im Namen mit %, den fände kein Nachschlagen
      if (at.host.contains('%')) throw const RecipeError(RecipeHitch.umlaut);
      final request = await client.getUrl(at);
      request.followRedirects = false;
      final reply = await request.close();
      if (reply.isRedirect) {
        final to = reply.headers.value(HttpHeaders.locationHeader);
        if (to == null || hops == _maxHops) throw const RecipeError(RecipeHitch.closed);
        at = at.resolve(to);
        continue;
      }
      if (reply.statusCode != HttpStatus.ok) throw const RecipeError(RecipeHitch.closed);
      final type = reply.headers.value(HttpHeaders.contentTypeHeader);
      if (type != null && !type.toLowerCase().contains('html')) throw const RecipeError(RecipeHitch.noRecipe);
      return (await _read(reply), type);
    }
  }

  Future<Uint8List> _read(HttpClientResponse reply) async {
    final bytes = BytesBuilder(copy: false);
    await for (final piece in reply) {
      bytes.add(piece);
      if (bytes.length > _maxPage) throw const RecipeError(RecipeHitch.closed);
    }
    return bytes.takeBytes();
  }

  // verbunden wird mit genau der geprüften Adresse, ein zweites Nachschlagen könnte schon ins Heimnetz zeigen
  Future<ConnectionTask<Socket>> _connect(Uri page, _Line line) async {
    final open = (await lookup(page.host)).where(isPublic).take(_maxTries).toList();
    if (open.isEmpty) throw const RecipeError(RecipeHitch.closed);
    return ConnectionTask.fromSocket(_reach(open, page, line), line.hangUp);
  }

  Future<Socket> _reach(List<InternetAddress> open, Uri page, _Line line) async {
    for (final at in open.take(open.length - 1)) {
      try {
        return await _open(at, page, line);
      } on IOException {
        // die nächste Adresse kann trotzdem gehen, etwa IPv4 statt IPv6
      }
    }
    return _open(open.last, page, line);
  }

  Future<Socket> _open(InternetAddress at, Uri page, _Line line) async {
    line.check();
    final task = await dial(at, page.port);
    line.cut = task.cancel;
    final plain = await task.socket.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        task.cancel();
        throw const SocketException('', osError: OSError('', 110));
      },
    );
    // greift nur bis zum Handschlag, danach hält SecureSocket den Socket
    line.cut = plain.destroy;
    line.check();
    try {
      return await secure(plain, page.host);
    } finally {
      line.cut = null;
    }
  }
}

// ist der Abruf vorbei, wird nichts mehr gewählt
class _Line {
  bool _over = false;
  void Function()? _cut;

  set cut(void Function()? cut) {
    _cut = cut;
    if (_over) cut?.call();
  }

  void check() {
    if (_over) throw const RecipeError(RecipeHitch.slow);
  }

  void hangUp() {
    _over = true;
    _cut?.call();
    _cut = null;
  }
}

Future<Socket> _secure(Socket plain, String host) => SecureSocket.secure(plain, host: host);

// nicht das Handy selbst, nicht das Heimnetz, nichts Reserviertes
bool isPublic(InternetAddress at) => switch (at.rawAddress) {
  final ip when ip.length == 4 => _publicV4(ip),
  // eingepackte IPv4: ::ffff:0:0/96 und 64:ff9b::/96, das nutzt Mobilfunk ohne eigene IPv4
  [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, ...final ip] => _publicV4(ip),
  [0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0, ...final ip] => _publicV4(ip),
  // Tunnel und Beispielnetze
  [0x20, 0x01, 0 || 1, ...] || [0x20, 0x01, 0x0d, 0xb8, ...] || [0x20, 0x02, ...] => false,
  [final first, ...] => first & 0xe0 == 0x20,
  _ => false,
};

bool _publicV4(List<int> ip) => switch (ip) {
  [0 || 10 || 127 || >= 224, ...] => false,
  [100, >= 64 && <= 127, ...] || [169, 254, ...] || [172, >= 16 && <= 31, ...] || [192, 168, ...] => false,
  [192, 0, 0 || 2, _] || [198, 18 || 19, ...] || [198, 51, 100, _] || [203, 0, 113, _] => false,
  _ => true,
};
