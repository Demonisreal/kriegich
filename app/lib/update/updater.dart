import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../data/key.dart';
import 'release.dart';
import 'sha256.dart';

enum Hitch { offline, server, garbled, cut, checksum, noSpace, wakeSoon, notAllowed, blocked, failed }

class UpdateError implements Exception {
  const UpdateError(this.hitch, [this.detail]);

  final Hitch hitch;
  // was Android dazu sagt, nur bei blocked und failed
  final String? detail;
}

// metered ist auch ohne Netz wahr
typedef Phone = ({int code, bool mayInstall, bool metered, bool wakeSoon});

// ohne DB und ohne Rust, damit ein Update auch hilft, wenn eins davon klemmt
abstract class Updater {
  Future<Phone> phone();

  // wirft UpdateError
  Future<Release> check();

  // liegt schon ganz und heil auf dem Handy
  Future<bool> loaded(Release release);

  Future<void> download(Release release, void Function(int bytes) onProgress);

  // kommt zurück, sobald Android die Datei hat; wie es ausging, sagt outcomes
  Future<void> install(Release release);

  // null heißt abgebrochen; bei Erfolg beendet Android die App
  Stream<UpdateError?> get outcomes;

  Future<void> openInstallSetting();
}

const updateUrl = String.fromEnvironment('UPDATE_URL');

// null: ohne Adresse gibt es keinen Update-Abschnitt
Uri? updateBase(String url, {bool debug = kDebugMode}) {
  if (url.isEmpty) return null;
  final base = Uri.parse(url.endsWith('/') ? url : '$url/');
  return base.isScheme('https') || debug && base.isScheme('http') ? base : null;
}

class WebUpdater implements Updater {
  WebUpdater(
    this.base, {
    this.dir = getTemporaryDirectory,
    this.answerWithin = const Duration(seconds: 15),
    this.quietFor = const Duration(seconds: 30),
  }) {
    _android.setMethodCallHandler((call) async {
      if (call.method != 'result') return;
      final told = (call.arguments as Map).cast<String, Object?>();
      final message = told['message'] as String?;
      switch (told['status']) {
        case 'success':
          break;
        case 'aborted':
          _outcomes.add(null);
        case 'noSpace':
          _outcomes.add(const UpdateError(Hitch.noSpace));
        case 'wakeSoon':
          _outcomes.add(const UpdateError(Hitch.wakeSoon));
        case 'blocked':
          _outcomes.add(UpdateError(Hitch.blocked, message));
        default:
          _outcomes.add(UpdateError(Hitch.failed, message));
      }
    });
  }

  final Uri base;
  final Future<Directory> Function() dir;
  final Duration answerWithin;
  final Duration quietFor;

  static const _android = MethodChannel('schritt/update');
  final _outcomes = StreamController<UpdateError?>.broadcast();
  Future<void>? _tidied;

  @override
  Stream<UpdateError?> get outcomes => _outcomes.stream;

  @override
  Future<Phone> phone() async {
    final state = (await _android.invokeMapMethod<String, Object?>('state'))!;
    return (
      code: state['code'] as int,
      mayInstall: state['mayInstall'] as bool,
      metered: state['metered'] as bool,
      wakeSoon: state['wakeSoon'] as bool,
    );
  }

  @override
  Future<void> openInstallSetting() => _android.invokeMethod('openInstallSetting');

  // einmal je Start: halbe Downloads weg, ebenso alles, was schon installiert ist
  Future<void> tidy() => _tidied ??= _tidy();

  Future<void> _tidy() async {
    try {
      final own = (await phone()).code;
      await for (final f in (await dir()).list()) {
        final apk = RegExp(r'^schritt-(\d+)\.apk(\.part)?$').firstMatch(f.uri.pathSegments.last);
        if (apk == null || f is! File) continue;
        if (apk[2] != null || int.parse(apk[1]!) <= own) await f.delete();
      }
    } catch (_) {
      // Reste stören nicht, geladen wird trotzdem
    }
  }

  @override
  Future<Release> check() => _online((client) async {
    final reply = await _get(client, 'stand.json');
    final bytes = BytesBuilder(copy: false);
    await for (final piece in reply.timeout(answerWithin)) {
      bytes.add(piece);
      if (bytes.length > maxStand) throw const UpdateError(Hitch.garbled);
    }
    final Release release;
    try {
      release = readStand(bytes.takeBytes());
    } on FormatException {
      throw const UpdateError(Hitch.garbled);
    }
    noteSearch(DateTime.now(), release.code).ignore();
    return release;
  });

  Future<T> _online<T>(Future<T> Function(HttpClient client) run) async {
    final client = HttpClient()
      ..connectionTimeout = answerWithin
      ..autoUncompress = false;
    try {
      return await run(client);
    } on SocketException catch (e) {
      // 101 ist ENETUNREACH; ohne Netz scheitert sonst schon die Namensauflösung
      final offline = e.message.startsWith('Failed host lookup') || e.osError?.errorCode == 101;
      throw UpdateError(offline ? Hitch.offline : Hitch.server);
    } on FileSystemException {
      rethrow;
    } on IOException {
      throw const UpdateError(Hitch.server);
    } on TimeoutException {
      throw const UpdateError(Hitch.server);
    } finally {
      client.close(force: true);
    }
  }

  Future<HttpClientResponse> _get(HttpClient client, String name) => () async {
    final request = await client.getUrl(base.resolve(name));
    request.followRedirects = false;
    // gepackt stimmten Länge und Prüfsumme nicht
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final reply = await request.close();
    if (reply.statusCode != HttpStatus.ok) throw const UpdateError(Hitch.server);
    return reply;
  }().timeout(answerWithin);

  Future<File> _apk(Release release) async => File('${(await dir()).path}/${release.file}');

  @override
  Future<bool> loaded(Release release) async {
    final apk = await _apk(release);
    try {
      if (!await apk.exists() || await apk.length() != release.size) return false;
      final sum = Sha256();
      await apk.openRead().forEach(sum.add);
      return sum.close() == release.sha256;
    } on FileSystemException {
      return false;
    }
  }

  @override
  Future<void> download(Release release, void Function(int bytes) onProgress) async {
    await tidy();
    final apk = await _apk(release);
    final part = File('${apk.path}.part');
    try {
      await _online((client) async => _save(await _get(client, release.file), part, release, onProgress));
      await part.rename(apk.path);
    } on FileSystemException {
      await _drop(part);
      throw const UpdateError(Hitch.noSpace);
    } catch (_) {
      await _drop(part);
      rethrow;
    }
  }

  Future<void> _save(HttpClientResponse reply, File part, Release release, void Function(int bytes) onProgress) async {
    final sum = Sha256();
    var got = 0;
    final out = await part.open(mode: FileMode.write);
    try {
      await for (final piece in reply.timeout(quietFor)) {
        got += piece.length;
        if (got > release.size) throw const UpdateError(Hitch.checksum);
        await out.writeFrom(piece);
        sum.add(piece);
        onProgress(got);
      }
      await out.flush();
    } on FileSystemException {
      rethrow;
    } on IOException {
      throw const UpdateError(Hitch.cut);
    } on TimeoutException {
      throw const UpdateError(Hitch.cut);
    } finally {
      await out.close();
    }
    if (got < release.size) throw const UpdateError(Hitch.cut);
    if (sum.close() != release.sha256) throw const UpdateError(Hitch.checksum);
  }

  Future<void> _drop(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // war gar nicht erst da
    }
  }

  @override
  Future<void> install(Release release) async {
    final apk = await _apk(release);
    try {
      await noteNews(release.code, release.news);
    } catch (_) {
      // dann fehlt nach dem Update nur „Was ist neu“
    }
    try {
      await _android.invokeMethod('install', {'path': apk.path, 'sha256': release.sha256});
    } on PlatformException catch (e) {
      switch (e.code) {
        case 'wakeSoon':
          throw const UpdateError(Hitch.wakeSoon);
        case 'notAllowed':
          throw const UpdateError(Hitch.notAllowed);
        case 'noSpace':
          throw const UpdateError(Hitch.noSpace);
        case 'checksum':
          await _drop(apk);
          throw const UpdateError(Hitch.checksum);
        default:
          throw UpdateError(Hitch.failed, e.message);
      }
    }
  }
}
