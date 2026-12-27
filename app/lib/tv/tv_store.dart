import 'dart:convert';
import 'dart:io';

import '../data/key.dart';
import 'jellyfin.dart';
import 'seerr.dart';
import 'shelf_store.dart' show dropShelf;
import 'tv_net.dart' show TvSignIn;

const _seerr = 'seerr';

// null heißt: nicht verbunden; wirft KeyUnreadable, wenn der Keystore gerade nicht will
Future<TvAccess?> readTvAccess() async => _parse(await readTv(), TvAccess.fromJson);

Future<SeerrAccess?> readSeerrAccess() async => _parse(await readTv(_seerr), SeerrAccess.fromJson);

A? _parse<A>(String? raw, A Function(Object? json) read) {
  if (raw == null) return null;
  try {
    return read(jsonDecode(raw));
  } on FormatException {
    // damit lässt sich nichts anfangen, neu verbinden überschreibt es
    return null;
  }
}

Future<void> writeTvAccess(TvAccess access) => writeTv(jsonEncode(access));

Future<void> writeSeerrAccess(SeerrAccess access) => writeTv(jsonEncode(access), _seerr);

// false: das Handy ist abgemeldet, der Schlüssel gilt in Jellyfin aber noch
Future<bool> leaveTv(
  JellyfinClient jellyfin,
  TvAccess access, {
  required Directory? base,
  required Future<Directory> Function() cache,
}) => _leave(dropTv().then((_) => dropShelf(base, cache)), jellyfin, access);

Future<bool> leaveSeerr(SeerrClient seerr, SeerrAccess access) => _leave(dropTv(_seerr), seerr, access);

Future<bool> _leave<A>(Future<void> dropped, TvSignIn<A> service, A access) async {
  await dropped;
  try {
    await service.logout(access);
    return true;
  } on TvError {
    return false;
  }
}
