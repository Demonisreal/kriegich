import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../tv/jellyfin.dart';
import '../../tv/jellyfin_app.dart';
import '../today/track.dart' show TapPause;
import 'tv.dart';
import 'tv_set_sheet.dart';

// „Auf dem Fernseher starten“ und „In Jellyfin öffnen“, auf „Heute Abend“ und auf der Einzelseite
mixin Casting<W extends StatefulWidget> on State<W> {
  // solange gesetzt, geht gerade etwas an den Fernseher
  Completer<void>? _casting;
  String? castNote;

  bool get casting => _casting != null;

  TapPause get taps;

  // läuft in setState; dann hilft nur „Neu verbinden“
  void castSignedOut();

  @override
  void dispose() {
    _casting?.complete();
    super.dispose();
  }

  Future<void> openOnPhone() async {
    if (taps.blocks('öffnen')) return;
    if (await openJellyfin() || !mounted) return;
    snack(context, 'Ich finde Jellyfin auf diesem Handy nicht.');
  }

  // in setState rufen
  void dropCast() {
    _casting?.complete();
    _casting = null;
    castNote = null;
  }

  Future<void> cast(JellyfinClient jellyfin, TvAccess access, String itemId) async {
    if (casting || taps.blocks('fernseher')) return;
    final stop = _casting = Completer<void>();
    setState(() => castNote = 'Ich schaue nach …');
    try {
      final sets = await jellyfin.tvSets(access, stop: stop.future);
      if (stop.isCompleted || !mounted) return;
      if (sets.isEmpty) throw const TvError(TvHitch.noTv);
      final only = sets.length == 1 ? sets.single : null;
      // sonst nähme der Tipp vielleicht jemandem den Film weg
      final set = only != null && only.owner == null && !only.busy ? only : await chooseTv(context, sets);
      if (stop.isCompleted) return;
      if (set != null) {
        // was die Seite weiß, kann alt sein, inzwischen lief es vielleicht am Handy weiter
        final item = await jellyfin.item(access, itemId, stop: stop.future);
        if (stop.isCompleted) return;
        if (item == null) throw const TvError(TvHitch.gone);
        await jellyfin.playOn(access, set, itemId, positionTicks: item.positionTicks, stop: stop.future);
        if (stop.isCompleted || !mounted) return;
        snack(context, 'Startet auf: ${set.name}');
      }
      setState(dropCast);
    } on TvError catch (e) {
      if (stop.isCompleted) return;
      setState(() {
        dropCast();
        e.hitch == TvHitch.signedOut ? castSignedOut() : castNote = tvFault(e.hitch);
      });
    }
  }
}
