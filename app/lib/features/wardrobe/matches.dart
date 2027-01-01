import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/wardrobe.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import '../shell/ask_line.dart';
import '../shell/camera_screen.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import 'cloth_agreed.dart';
import 'cut_outs.dart';
import 'today_view.dart';
import 'wardrobe.dart';

// mehr nimmt der Server nicht an, das Foto als Base64 gerechnet
const _maxPhoto = 256 * 1024 ~/ 3 * 4;
const _maxPhotos = 7 << 20;
const _maxAvoid = 50;

Future<String?> _small(AppDb db, PhotoKit kit, ClothRow cloth) async {
  final path = cloth.photo;
  if (path == null) return null;
  try {
    final jpeg = await kit.shrink(await File('${db.dir!.path}/$path').readAsBytes(), 512);
    final sent = base64Encode(jpeg);
    return sent.length > _maxPhoto ? null : sent;
  } catch (e) {
    // dann gehen nur Name, Art und Farbe mit
    logCause('Foto der Sache nicht gelesen', e);
    return null;
  }
}

// die Nummer ist der Platz in der Liste, ab 1
Future<List<SentPiece>> _numbered(AppDb db, PhotoKit kit, List<ClothRow> clothes) async {
  final pieces = <SentPiece>[];
  var room = _maxPhotos;
  for (final (i, c) in clothes.indexed) {
    final photo = await _small(db, kit, c);
    room -= photo?.length ?? 0;
    pieces.add(
      SentPiece(
        number: i + 1,
        part: c.part.name,
        name: c.name,
        // andere Farben kennt der Server nicht
        color: clothesColors.containsKey(c.color) ? c.color : null,
        image: room < 0 ? null : photo,
      ),
    );
  }
  return pieces;
}

Future<OutfitsReq> _request(AppDb db, PhotoKit kit, List<ClothRow> clothes, List<List<ClothRow>> refused) async {
  final number = {for (final (i, c) in clothes.indexed) c.id: i + 1};
  final avoid = <Set<int>>[];
  for (final look in refused) {
    final combo = {for (final c in look) ?number[c.id]};
    if (combo.length == look.length && !avoid.any((a) => setEquals(a, combo))) avoid.add(combo);
  }
  return OutfitsReq(
    pieces: await _numbered(db, kit, clothes),
    avoid: [for (final combo in avoid.take(_maxAvoid)) combo.toList()],
  );
}

typedef Verdict = ({Set<String> ids, int occasion, String why, int style});

// Claudes Antworten seit dem Öffnen der Seite, stehen dieselben Teile wieder da, gelten sie wieder
class Told {
  final _all = <Verdict>[];

  void add(Verdict verdict) => _all.add(verdict);

  Verdict? of(Iterable<String> ids, int occasion) =>
      _all.where((v) => v.occasion == occasion && setEquals(v.ids, ids.toSet())).lastOrNull;

  List<Verdict> forget(Iterable<String> ids) {
    final gone = _all.where((v) => setEquals(v.ids, ids.toSet())).toList();
    _all.removeWhere(gone.contains);
    return gone;
  }

  void restore(List<Verdict> gone) => _all.insertAll(0, gone);
}

// was zu einem Outfit dasteht und was damit noch geht
class Judged {
  Judged(this.clothes, {this.match, this.told});

  final List<ClothRow> clothes;
  final MatchRow? match;
  final Verdict? told;

  late final _ids = {for (final c in clothes) c.id};
  late final _pieces = switch (match) {
    null => const <String>{},
    final m => matchPieces(m).toSet(),
  };
  late final exact = match != null && setEquals(_pieces, _ids);

  bool get canAsk => told == null && match?.style == null && CheckLine.fits(clothes.length);

  bool get canKeep => told != null && wholeLook(clothes) && !(exact && (match!.style != null || match!.why.isNotEmpty));

  bool get canRefuse => wholeLook(clothes) || exact;

  // null: dazu gibt es weder Note noch Satz
  OutfitNote? get note {
    if (told case final told? when match?.style == null || !exact) {
      return OutfitNote(why: told.why, style: told.style, fresh: true);
    }
    final saved = match;
    if (saved == null || saved.style == null && saved.why.isEmpty) return null;
    return OutfitNote(
      why: saved.why,
      style: saved.style,
      judged: _pieces.containsAll(_ids)
          ? const []
          : [
              for (final c in clothes)
                if (_pieces.contains(c.id)) c.name,
            ],
      fresh: told != null,
    );
  }
}

String? originOf(MatchRow? match, [Verdict? told]) => switch ((match?.style ?? told?.style, match?.why)) {
  (final style?, _) => fitText(style),
  (_, '') => 'Selbst gespeichert',
  _ => null,
};

// steht unter dem Outfit, das gerade dasteht, und fragt nur auf Tipp
class CheckLine extends StatelessWidget {
  const CheckLine({
    super.key,
    required this.db,
    required this.kit,
    required this.ai,
    required this.pieces,
    required this.occasion,
    required this.onAsking,
    required this.onFound,
  });

  // mehr nimmt der Server nicht an
  static bool fits(int pieces) => pieces >= 2 && pieces <= 8;

  final AppDb db;
  final PhotoKit kit;
  final AskAi ai;
  final List<ClothRow> pieces;
  final int occasion;
  // solange gefragt ist, darf darüber nichts zugehen, sonst wäre die Antwort weg
  final ValueChanged<bool> onAsking;
  final Future<void> Function(Verdict told) onFound;

  @override
  Widget build(BuildContext context) => AskLine(
    agreed: (context) => clothAgreed(context, db, ClothSend.check),
    label: 'Claude fragen',
    icon: Icons.forum_rounded,
    waiting: 'Claude schaut sich das Outfit an. Das kann zwei Minuten dauern, bleib solange hier …',
    unreadable: 'Dazu kam keine brauchbare Antwort.',
    rest: 'Anziehen kannst du es auch so.',
    ask: (stop) async {
      onAsking(true);
      stop.whenComplete(() => onAsking(false)).ignore();
      try {
        final req = OutfitCheckReq(pieces: await _numbered(db, kit, pieces), occasion: occasionWords[occasion]!);
        return await ai.account.authed((access) => ai.api.outfitCheck(access, req, stop: stop));
      } finally {
        onAsking(false);
      }
    },
    onFound: (seen) async {
      if (seen.style < 1 || seen.style > 10) return 'Dazu kam keine brauchbare Antwort.';
      await onFound((ids: {for (final c in pieces) c.id}, occasion: occasion, why: seen.why, style: seen.style));
      return '';
    },
  );
}

class OutfitNote extends StatelessWidget {
  const OutfitNote({super.key, required this.why, this.style, this.judged = const [], this.fresh = false});

  final String why;
  // null: vor Fassung 17 gespeichert
  final int? style;
  // nur wenn Claude weniger Teile kennt, als dastehen
  final List<String> judged;
  // gerade erst angekommen
  final bool fresh;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: fresh,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (style case final style?) ...[
            Text(styleText(style, judged), style: type.titleMedium),
            const SizedBox(height: 4),
          ],
          if (why.isNotEmpty) Text(why, style: type.bodyLarge),
        ],
      ),
    );
  }
}

class MatchPanel extends StatelessWidget {
  const MatchPanel({
    super.key,
    required this.db,
    required this.kit,
    required this.cuts,
    required this.ai,
    required this.going,
    required this.fresh,
    required this.matches,
    required this.refused,
    required this.onOpen,
  });

  final AppDb db;
  final PhotoKit kit;
  final CutOuts cuts;
  // null: ohne Anmeldung, dann bleibt nur, was schon gespeichert ist
  final AskAi? ai;
  // gehen beim nächsten Fragen mit
  final List<ClothRow> going;
  final int fresh;
  final List<MatchRow> matches;
  final List<List<ClothRow>> refused;
  final void Function(List<ClothRow> clothes, MatchRow match) onOpen;

  Future<String> _keep(List<ClothRow> asked, OutfitsResp seen) async {
    final found = [
      for (final (:numbers, :why, :style) in seen.outfits)
        if (numbers.every((n) => n >= 1 && n <= asked.length))
          (ids: [for (final n in numbers) asked[n - 1].id], why: why, style: style),
    ];
    try {
      final kept = await db.keepMatches([for (final c in asked) c.id], found);
      return switch (kept) {
        0 => 'Diesmal war nichts Neues dabei.',
        1 => '1 neues Outfit. Es steht oben, sobald Wetter und Anlass passen.',
        _ => '$kept neue Outfits. Sie stehen oben, sobald Wetter und Anlass passen.',
      };
    } catch (e) {
      logCause('Outfits nicht gespeichert', e);
      return notSaved;
    }
  }

  @override
  Widget build(BuildContext context) => Panel(
    padding: EdgeInsets.fromLTRB(16, 16, 16, matches.isEmpty ? 16 : 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          ai == null ? '${outfitCount(matches.length)} gespeichert.' : freshText(fresh, matches.length),
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        if (ai case final ai? when going.isNotEmpty) ...[
          const SizedBox(height: 12),
          AskLine(
            agreed: (context) => clothAgreed(context, db, ClothSend.outfits),
            label: 'Was passt zusammen?',
            icon: Icons.checkroom_rounded,
            waiting: 'Kriegich stellt Outfits zusammen. Das kann zwei Minuten dauern, bleib solange auf dieser Seite …',
            unreadable: 'Daraus ließ sich nichts zusammenstellen.',
            rest: 'Die Outfits oben gibt es auch so.',
            ask: (stop) async {
              final asked = going;
              final req = await _request(db, kit, asked, refused);
              return (asked, await ai.account.authed((access) => ai.api.outfits(access, req, stop: stop)));
            },
            onFound: (seen) => _keep(seen.$1, seen.$2),
          ),
        ],
        if (matches.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Transform.translate(
              offset: const Offset(-12, 0),
              child: TextButton.icon(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => MatchesScreen(db: db, cuts: cuts, onOpen: onOpen),
                  ),
                ),
                icon: Icon(Icons.list_rounded, size: iconSize(context)),
                label: const Text('Outfits ansehen'),
              ),
            ),
          ),
      ],
    ),
  );
}

typedef _Stand = ({Map<String, ClothRow> clothes, List<MatchRow> matches});

class MatchesScreen extends StatefulWidget {
  const MatchesScreen({super.key, required this.db, required this.cuts, required this.onOpen});

  final AppDb db;
  final CutOuts cuts;
  final void Function(List<ClothRow> clothes, MatchRow match) onOpen;

  @override
  State<MatchesScreen> createState() => _MatchesScreenState();
}

class _MatchesScreenState extends State<MatchesScreen> {
  _Stand? _stand;
  bool _failed = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.wardrobeChanges.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final (clothes, matches) = await db.transaction(() async => (await db.liveClothes(), await db.liveMatches()));
      if (!mounted || mine != _loads) return;
      final byId = {for (final c in clothes) c.id: c};
      setState(() {
        _stand = (clothes: byId, matches: bestFirst(wearable(matches, byId)));
        _failed = false;
      });
    } catch (e) {
      logCause('Outfits nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final rows = stand == null
        ? const <Widget>[]
        : outfitRows(context, [
            for (final m in stand.matches)
              if (headToToe(matchPieces(m).map((id) => stand.clothes[id]!)) case final clothes)
                (clothes: clothes, origin: originOf(m), missing: const [], onOpen: () => widget.onOpen(clothes, m)),
          ], widget.cuts);
    return Scaffold(
      appBar: AppBar(title: const Text('Outfits')),
      body: ListView.builder(
        padding: EdgeInsets.fromLTRB(0, 8, 0, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        itemCount: rows.length + 1,
        itemBuilder: (_, i) => i > 0
            ? rows[i - 1]
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_failed) LoadFailed(onRetry: _load),
                    if (stand != null && stand.matches.isEmpty) const SoftNote('Gerade ist kein Outfit gespeichert.'),
                  ],
                ),
              ),
      ),
    );
  }
}
