import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart' show Uint8List;

import '../data/cause.dart';
import 'shelf_store.dart' show tvKept;
import 'tv_net.dart';

typedef PosterAt = ({String itemId, String tag});

const _atOnce = 4;

// geändert heißt geladen, zugegriffen heißt zuletzt gezeigt
class PosterStore {
  PosterStore(this._cache, this._fetch, {this._most = 60 << 20});

  final Future<Directory> Function() _cache;
  final Future<Uint8List> Function(PosterAt poster, Future<void> stop) _fetch;
  final int _most;

  final _stop = Completer<void>();
  final _waiting = <Completer<void>>[];
  var _busy = 0;
  var _size = 0;
  Future<Directory>? _found;

  // ohne Netz nur, was schon da ist
  var offline = false;

  Future<Directory> _dir() =>
      _found ??= _cache().then((c) => Directory('${c.path}/tv/plakate').create(recursive: true));

  // wirft TvError, wenn das Plakat nicht kommt
  Future<Uint8List> load(PosterAt poster) async {
    final file = await _fileOf(poster);
    final kept = await _read(file);
    if (kept != null) return kept;
    if (offline) throw const TvError(TvHitch.unreachable);
    await _turn();
    try {
      if (_stop.isCompleted) throw const TvError(TvHitch.unreachable);
      final bytes = await _fetch(poster, _stop.future);
      await _keep(file, bytes);
      return bytes;
    } finally {
      _next();
    }
  }

  // ohne Ablage geht es auch, dann kommt jedes Plakat neu aus Jellyfin
  Future<File?> _fileOf(PosterAt poster) async {
    try {
      return File('${(await _dir()).path}/${Uri.encodeComponent('${poster.itemId}-${poster.tag}')}.webp');
    } on FileSystemException {
      return null;
    }
  }

  Future<Uint8List?> _read(File? file) async {
    try {
      final bytes = await file?.readAsBytes();
      await file?.setLastAccessed(DateTime.now());
      return bytes;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _keep(File? file, Uint8List bytes) async {
    if (file == null) return;
    try {
      final aside = File('${file.path}.neu');
      await aside.writeAsBytes(bytes);
      await aside.rename(file.path);
      _size += bytes.length;
      if (_size > _most) await sweep(DateTime.now());
    } on FileSystemException catch (e) {
      logCause('Plakat nicht gespeichert', e);
    }
  }

  Future<void> _turn() {
    if (_busy < _atOnce) {
      _busy++;
      return Future.value();
    }
    final mine = Completer<void>();
    _waiting.add(mine);
    return mine.future;
  }

  // das zuletzt Gefragte zuerst, das steht gerade auf dem Bildschirm
  void _next() => _waiting.isEmpty ? _busy-- : _waiting.removeLast().complete();

  Future<void> sweep(DateTime now) async {
    try {
      final kept = <(File, FileStat)>[];
      await for (final entry in (await _dir()).list()) {
        if (entry is! File) continue;
        final stat = await entry.stat();
        // eine .neu-Datei heißt inzwischen vielleicht schon anders
        if (stat.type == FileSystemEntityType.notFound) continue;
        now.difference(stat.modified) > tvKept ? await _delete(entry) : kept.add((entry, stat));
      }
      _size = kept.fold(0, (sum, one) => sum + one.$2.size);
      if (_size <= _most) return;
      kept.sort((a, b) => a.$2.accessed.compareTo(b.$2.accessed));
      // etwas Luft, sonst räumte jedes neue Plakat wieder auf
      for (final (file, stat) in kept) {
        if (_size <= _most * 0.9) break;
        await _delete(file);
        _size -= stat.size;
      }
    } on FileSystemException catch (e) {
      logCause('Plakate nicht aufgeräumt', e);
    }
  }

  // was sich nicht zeigen lässt, holt der nächste Blick darauf neu
  Future<void> drop(PosterAt poster) async {
    final file = await _fileOf(poster);
    try {
      if (file != null) await _delete(file);
    } on FileSystemException catch (e) {
      logCause('Plakat nicht gelöscht', e);
    }
  }

  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      return;
    }
  }

  void close() => _stop.complete();
}

// als Bildquelle: bei schnellem Rollen fragt Image von selbst nicht nach
class PosterImage extends ImageProvider<PosterImage> {
  const PosterImage(this.store, this.poster);

  final PosterStore store;
  final PosterAt poster;

  @override
  Future<PosterImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(PosterImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _codec(decode), scale: 1)
        // ein halbes Bild fällt erst beim Zeichnen auf, nicht schon in _codec
        ..addEphemeralErrorListener((e, _) {
          if (e is! TvError) unawaited(store.drop(poster));
        });

  Future<ui.Codec> _codec(ImageDecoderCallback decode) async =>
      decode(await ui.ImmutableBuffer.fromUint8List(await store.load(poster)));

  // dasselbe Plakat bleibt über die Seite hinaus im Speicher
  @override
  bool operator ==(Object other) => other is PosterImage && other.poster == poster;

  @override
  int get hashCode => poster.hashCode;
}
