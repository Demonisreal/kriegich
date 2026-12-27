import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show Undo;
import '../../data/wishes.dart';
import '../../theme.dart';
import '../../tv/seerr.dart';
import '../../tv/tv_net.dart';
import '../today/track.dart' show TapPause;
import 'tv.dart';
import 'tv_connect_screen.dart' show SeerrDial;
import 'wish_sheet.dart';

// „Wünschen“, „Doch nicht“ und „Merken“, auf „Etwas wünschen“ und auf „Passt zu dir“
mixin Wishing<W extends StatefulWidget> on State<W> {
  // der eine Titel, um den es gerade geht
  String? doing;
  var _sending = false;
  ({String key, TvHitch hitch})? refused;
  // die Staffeln vom letzten Versuch, für „Noch mal versuchen“ und „Merken“
  final _picked = <String, List<int>>{};
  // gemerkte Filme, die inzwischen da sind
  final there = <String>{};

  AppDb get db;
  SeerrDial get dial;
  TapPause get taps;

  // ask fragt auch Seerr, nicht nur die Datenbank
  Future<void> reloadWishes({bool ask = false});
  Future<void> connectSeerr();

  // die drei laufen in setState
  void wishListed(WishHit hit) {}
  void wishTaken(WishHit hit) {}
  void wishKept() {}

  // ohne seasons fragt es bei Serien nach
  Future<void> wish(SeerrAccess access, WishHit hit, {List<int>? seasons, String? noteId, bool kept = false}) async {
    if (doing != null || taps.blocks(hit.key)) return;
    setState(() {
      doing = hit.key;
      refused = null;
    });
    final seerr = dial(access.base);
    seasons == null ? _picked.remove(hit.key) : _picked[hit.key] = seasons;
    var picked = seasons;
    try {
      if (kept && hit.kind == WishKind.movie) {
        final film = await seerr.titleOf(access, hit.kind, hit.tmdbId);
        if (film?.stand case WishStand.there || WishStand.partly) {
          if (!mounted) return;
          return setState(() {
            doing = null;
            there.add(hit.key);
          });
        }
      }
      if (hit.kind == WishKind.tv && picked == null) {
        final all = await seerr.seasons(access, hit.tmdbId);
        if (!mounted) return;
        picked = await chooseSeasons(context, hit.title, all);
        if (!mounted) return;
        if (picked == null) return setState(() => doing = null);
        _picked[hit.key] = picked;
      }
      if (mounted) setState(() => _sending = true);
      final wished = await _deliver(seerr, access, hit, picked ?? const []);
      await _noteSent(hit, wished.seasons, noteId);
      if (!mounted) return;
      _settle(hit, null);
      final app = Navigator.of(context).context;
      snack(
        context,
        'Gewünscht: ${hit.title}',
        word: 'Doch nicht',
        undo: wished.state == WishState.asked ? () => takeBack(access, wished, hit, app) : null,
      );
      await reloadWishes(ask: true);
    } on TvError catch (e) {
      // von anderswo gewünscht, oder der letzte Versuch kam doch an
      if (e.hitch == TvHitch.listed) await _noteSent(hit, picked ?? const [], noteId);
      if (!mounted) return;
      _settle(hit, e.hitch);
      if (e.hitch != TvHitch.listed) return;
      snack(context, seerrFault(e.hitch));
      await reloadWishes(ask: true);
    }
  }

  // kam keine Antwort, steht nur in Seerr, ob der Wunsch angekommen ist
  Future<Wished> _deliver(SeerrClient seerr, SeerrAccess access, WishHit hit, List<int> seasons) async {
    try {
      return await seerr.wish(access, hit.kind, hit.tmdbId, seasons: seasons);
    } on TvError catch (e) {
      if (e.hitch != TvHitch.unsure) rethrow;
      if (mounted) {
        setState(() {
          _sending = false;
          refused = (key: hit.key, hitch: e.hitch);
        });
      }
      final arrived = await _arrived(seerr, access, hit, seasons);
      if (arrived == null) rethrow;
      return arrived;
    }
  }

  Future<Wished?> _arrived(SeerrClient seerr, SeerrAccess access, WishHit hit, List<int> seasons) async {
    try {
      final mine = await seerr.mine(access);
      return mine
          .where(
            (w) =>
                w.key == hit.key &&
                w.state != WishState.declined &&
                w.state != WishState.gone &&
                seasons.every(w.seasons.contains),
          )
          .firstOrNull;
    } on TvError {
      return null;
    }
  }

  void _settle(WishHit hit, TvHitch? hitch) => setState(() {
    doing = null;
    _sending = false;
    refused = hitch == null ? null : (key: hit.key, hitch: hitch);
    if (hitch != null && hitch != TvHitch.listed) return;
    _picked.remove(hit.key);
    wishListed(hit);
  });

  // in Seerr steht der Wunsch schon, ein Fehler hier darf ihn nicht scheitern lassen
  Future<void> _noteSent(WishHit hit, List<int> seasons, String? noteId) async {
    try {
      await db.wishSent(
        hit.title,
        year: hit.year,
        tmdbId: hit.tmdbId,
        kind: hit.kind.name,
        seasons: seasons,
        noteId: noteId,
      );
    } catch (e) {
      logCause('Wunsch nicht gespeichert', e);
    }
  }

  // app überlebt diese Seite, die Snackbar mit „Doch nicht“ steht auch danach noch da
  Future<void> takeBack(SeerrAccess access, Wished wished, WishHit hit, BuildContext app) async {
    if (doing != null) return;
    doing = hit.key;
    if (mounted) {
      setState(() {
        _sending = true;
        refused = null;
      });
    }
    var word = 'Doch nicht gewünscht: ${hit.title}';
    var gone = false;
    try {
      await dial(access.base).takeBack(access, wished.id);
      gone = true;
      await db.dropSentWish(hit.tmdbId, hit.kind.name, seasons: wished.seasons);
    } on TvError catch (e) {
      word = e.hitch == TvHitch.refused ? 'Das lässt sich nicht mehr zurücknehmen.' : seerrFault(e.hitch);
    } catch (e) {
      logCause('Wunsch nicht entfernt', e);
    }
    doing = null;
    _sending = false;
    if (app.mounted) snack(app, word);
    if (!mounted) return;
    setState(() => gone ? wishTaken(hit) : null);
    await reloadWishes(ask: true);
  }

  Future<void> keep(String title, {WishHit? hit, String? noteId}) async {
    if (taps.blocks('merken')) return;
    try {
      final undo = await db.keepWish(
        title,
        year: hit?.year,
        tmdbId: hit?.tmdbId,
        kind: hit?.kind.name,
        seasons: hit == null ? null : _picked[hit.key],
        noteId: noteId,
      );
      if (!mounted) return;
      setState(() {
        refused = null;
        wishKept();
      });
      done('Gemerkt: $title', undo);
      await reloadWishes();
    } catch (e) {
      logCause('Wunsch nicht gemerkt', e);
      taps.free('merken');
      if (mounted) snack(context, notSaved);
    }
  }

  void done(String text, Undo undo) => snack(
    context,
    text,
    undo: () async {
      try {
        await undo();
        if (mounted) await reloadWishes();
      } catch (e) {
        logCause('Wunsch nicht zurückgeholt', e);
        if (mounted) done(notSaved, undo);
      }
    },
  );

  String? wishNote(String key) {
    final fault = switch (refused) {
      (key: final at, :final hitch) when at == key && hitch != TvHitch.listed => seerrFault(hitch),
      _ => null,
    };
    if (doing != key) return fault;
    return _sending ? 'Ich sage Seerr Bescheid …' : [?fault, 'Ich schaue nach …'].join(' ');
  }

  // null heißt: hier hat gerade nichts gehakt
  List<Widget>? troubleButtons(SeerrAccess access, WishHit hit, {WishRow? row, String? noteId}) {
    final trouble = refused;
    if (trouble == null || trouble.key != hit.key || trouble.hitch == TvHitch.listed) return null;
    return [
      if (trouble.hitch == TvHitch.signedOut)
        grey('Neu verbinden', Icons.link_rounded, connectSeerr)
      else
        grey(
          'Noch mal versuchen',
          Icons.refresh_rounded,
          doing == null
              ? () => wish(
                  access,
                  hit,
                  seasons: row?.picked ?? _picked[hit.key],
                  noteId: row?.id ?? noteId,
                  kept: row != null,
                )
              : null,
        ),
      if (row == null)
        grey(
          'Merken',
          Icons.bookmark_add_outlined,
          doing == null ? () => keep(hit.title, hit: hit, noteId: noteId) : null,
          spoken: 'Merken: ${hit.title}',
        ),
    ];
  }

  Widget grey(String word, IconData icon, VoidCallback? onPressed, {String? spoken}) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word, semanticsLabel: spoken),
  );
}
