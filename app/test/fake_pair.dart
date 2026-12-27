import 'dart:convert';
import 'dart:math';

import 'package:schritt/pair/vault.dart' show hashOf;
import 'package:schritt/sync/api.dart';

class _Room {
  final members = <String>[];
  final records = <String, PairRecord>{};
  String? invited;
  var lastSeq = 0;
}

// verhält sich wie crates/api/src/pair.rs
mixin FakePair {
  _Room? _room;

  var pairFull = 5000;
  var pairPage = 200;
  final pairWays = <String>[];
  final pairSent = <PairChange>[];
  // so oft kommt die Änderung an, die Antwort aber nicht
  var losePairPush = 0;
  var loseJoins = 0;
  var loseNews = 0;
  Exception? Function(String way)? pairFault;
  Future<void> Function(String way)? pairMeanwhile;

  Map<String, PairRecord> get pairRecords => _room!.records;
  bool get pairThere => _room != null;
  List<String> get pairHashes => _room?.members ?? const [];

  void expireInvite() => _room!.invited = null;

  void endPair() => _room = null;

  Future<void> _way(String way) async {
    pairWays.add(way);
    if (pairFault?.call(way) case final fault?) throw fault;
  }

  Future<_Room> _member(String way, String mark) async {
    await _way(way);
    final room = _room;
    if (room == null || !room.members.contains(hashOf(mark))) throw const ApiError('pair_gone');
    return room;
  }

  Future<void> pairNew(String access, {required String markHash}) async {
    await _way('new');
    _room = _Room()..members.add(markHash);
    if (loseNews > 0) {
      loseNews--;
      throw const Offline();
    }
  }

  Future<void> pairInvite(String mark, {required String secretHash}) async {
    final room = await _member('invite', mark);
    if (room.members.length > 1) throw const ApiError('pair_taken');
    room.invited = secretHash;
  }

  Future<void> pairJoin({required String secret, required String markHash}) async {
    await _way('join');
    final room = _room;
    if (room == null || room.invited != hashOf(secret)) throw const ApiError('invite_invalid');
    if (room.members.length > 1 && room.members.last != markHash) throw const ApiError('invite_invalid');
    if (room.members.length == 1) room.members.add(markHash);
    if (loseJoins > 0) {
      loseJoins--;
      throw const Offline();
    }
  }

  Future<PairPushResp> pairPush(String mark, PairPushReq req) async {
    final room = await _member('push', mark);
    if (req.changes.length > 50) throw const ApiError('too_large');
    final results = <PairResult>[];
    for (final change in req.changes) {
      if (!RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$').hasMatch(change.id) ||
          base64.decode(change.sealed).length > 4096) {
        results.add(PairResult(id: change.id, status: PairStatus.invalid));
        continue;
      }
      final there = room.records[change.id];
      if (change.base != (there?.version ?? 0)) {
        results.add(PairResult(id: change.id, status: PairStatus.conflict, current: there));
        continue;
      }
      if (there == null && room.records.length >= pairFull) {
        results.add(PairResult(id: change.id, status: PairStatus.full));
        continue;
      }
      pairSent.add(change);
      room.records[change.id] = PairRecord(
        id: change.id,
        version: change.base + 1,
        seq: ++room.lastSeq,
        deleted: change.deleted,
        sealed: change.sealed,
      );
      results.add(PairResult(id: change.id, status: PairStatus.ok, version: change.base + 1));
    }
    if (losePairPush > 0) {
      losePairPush--;
      throw const Offline();
    }
    await pairMeanwhile?.call('push');
    return PairPushResp(results: results);
  }

  Future<PairPullResp> pairPull(String mark, int cursor) async {
    final room = await _member('pull', mark);
    final after = room.records.values.where((r) => r.seq > cursor).toList()..sort((a, b) => a.seq.compareTo(b.seq));
    final page = after.sublist(0, min(pairPage, after.length));
    final joined = room.members.length > 1;
    await pairMeanwhile?.call('pull');
    return PairPullResp(
      cursor: page.isEmpty ? cursor : page.last.seq,
      more: page.length < after.length,
      joined: joined,
      records: page,
    );
  }

  Future<void> pairLeave(String mark) async {
    await _member('leave', mark);
    _room = null;
  }
}
