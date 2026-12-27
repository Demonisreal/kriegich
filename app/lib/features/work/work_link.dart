import 'dart:async';

import 'package:flutter/foundation.dart' show Float32List;
import 'package:flutter/services.dart';

import '../../data/db.dart' show floats;

typedef WorkNow = ({
  String id,
  int dueAt,
  // null: das Vorher-Foto fehlt noch
  int? endAt,
  bool ringing,
  int misses,
  Float32List? last,
  // nur bei entsperrtem Handy
  String? latest,
});

enum WorkNews { changed, unlocked }

class WorkLink {
  WorkLink() {
    _work.setMethodCallHandler((call) async => _news.add(WorkNews.values.byName(call.method)));
  }

  static const _work = MethodChannel('schritt/work');

  final _news = StreamController<WorkNews>.broadcast(sync: true);
  Stream<WorkNews> get news => _news.stream;

  // null: keine Runde, Kotlin schließt die Activity dann selbst
  Future<WorkNow?> now() async {
    final live = await _work.invokeMapMethod<String, Object?>('now');
    if (live == null) return null;
    return (
      id: live['id'] as String,
      dueAt: live['dueAt'] as int,
      endAt: live['endAt'] as int?,
      ringing: live['ringing'] as bool,
      misses: live['misses'] as int,
      last: switch (live['last']) {
        final Uint8List last => floats(last),
        _ => null,
      },
      latest: live['latest'] as String?,
    );
  }

  Future<bool> shot(String id, String photo, Float32List last) => _said('shot', {
    'id': id,
    'photo': photo,
    'last': last.buffer.asUint8List(last.offsetInBytes, last.lengthInBytes),
  });

  Future<int> miss(String id) async => (await _work.invokeMethod<int>('miss', id))!;

  Future<bool> skip(String id) => _said('skip', id);

  Future<bool> over(String id) => _said('over', id);

  Future<bool> stop(String id) => _said('stop', id);

  Future<void> openResult() => _work.invokeMethod('result');

  Future<bool> _said(String method, Object about) async => (await _work.invokeMethod<bool>(method, about))!;
}
