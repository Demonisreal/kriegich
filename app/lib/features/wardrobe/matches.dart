import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
import 'outfit_picture.dart';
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

Future<OutfitsReq> _request(AppDb db, PhotoKit kit, List<ClothRow> clothes, List<MatchRow> refused) async {
  final number = {for (final (i, c) in clothes.indexed) c.id: i + 1};
  final avoid = [
    for (final m in refused)
      if (matchPieces(m) case final ids when ids.every(number.containsKey)) [for (final id in ids) number[id]!],
  ];
  return OutfitsReq(pieces: await _numbered(db, kit, clothes), avoid: avoid.take(_maxAvoid).toList());
}

// steht unter dem Outfit, das gerade dasteht, und fragt nur auf Tipp
class CheckLine extends StatelessWidget {
  const CheckLine({
    super.key,
    required this.db,
    required this.kit,
    required this.ai,
    required this.pieces,
    required this.occasion,
    required this.onFound,
  });

  // mehr nimmt der Server nicht an
  static bool fits(int pieces) => pieces >= 2 && pieces <= 8;

  final AppDb db;
  final PhotoKit kit;
  final AskAi ai;
  final List<ClothRow> pieces;
  final int occasion;
  final Future<void> Function(OutfitCheckResp seen) onFound;

  @override
  Widget build(BuildContext context) => AskLine(
    agreed: (context) => clothAgreed(context, db, ClothSend.check),
    label: 'Claude fragen',
    icon: Icons.forum_rounded,
    waiting: 'Claude schaut sich das Outfit an. Das kann zwei Minuten dauern, bleib solange auf dieser Seite …',
    unreadable: 'Dazu kam keine brauchbare Antwort.',
    rest: 'Anziehen kannst du es auch so.',
    ask: (stop) async {
      final req = OutfitCheckReq(pieces: await _numbered(db, kit, pieces), occasion: occasionWords[occasion]!);
      return ai.account.authed((access) => ai.api.outfitCheck(access, req, stop: stop));
    },
    onFound: (seen) async {
      if (seen.style < 1 || seen.style > 10) return 'Dazu kam keine brauchbare Antwort.';
      await onFound(seen);
      return '';
    },
  );
}

// zeichnet neu, sobald ein Foto freigestellt ist
class OutfitView extends StatelessWidget {
  const OutfitView({super.key, required this.db, required this.cuts, required this.clothes, this.onTap});

  final AppDb db;
  final Listenable cuts;
  final List<ClothRow> clothes;
  final void Function(String id)? onTap;

  File? _photo(ClothRow c) => switch ((db.dir, c.photo)) {
    (final dir?, final path?) => File('${dir.path}/$path'),
    _ => null,
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: cuts,
    builder: (_, _) => OutfitPicture(
      pieces: [
        for (final c in clothes)
          PicturePiece(id: c.id, name: c.name, part: c.part, photo: _photo(c), cut: cutFile(db.dir, c.photo)),
      ],
      onTap: onTap,
    ),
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
          Text(why, style: type.bodyLarge),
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
  });

  final AppDb db;
  final PhotoKit kit;
  final Listenable cuts;
  // null: ohne Anmeldung, dann bleibt nur, was schon gespeichert ist
  final AskAi? ai;
  // gehen beim nächsten Fragen mit
  final List<ClothRow> going;
  final int fresh;
  final List<MatchRow> matches;
  final List<MatchRow> refused;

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
        1 => '1 neues Outfit. Es kommt jetzt oben im Vorschlag mit vor.',
        _ => '$kept neue Outfits. Sie kommen jetzt oben im Vorschlag mit vor.',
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
            rest: 'Der Vorschlag oben geht auch so.',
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
                    builder: (_) => MatchesScreen(db: db, cuts: cuts),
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
  const MatchesScreen({super.key, required this.db, required this.cuts});

  final AppDb db;
  final Listenable cuts;

  @override
  State<MatchesScreen> createState() => _MatchesScreenState();
}

class _MatchesScreenState extends State<MatchesScreen> {
  _Stand? _stand;
  bool _failed = false;
  bool _busy = false;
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

  Future<void> _refuse(MatchRow match) async {
    if (_busy) return;
    _busy = true;
    try {
      await db.refuseMatch(match.id);
      if (mounted) snack(context, matchGone, undo: () => _back(match));
    } catch (e) {
      logCause('„Passt nicht“ nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _back(MatchRow match) async {
    try {
      await db.refuseMatch(match.id, refused: false);
    } catch (e) {
      logCause('Rückgängig ging nicht', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Outfits')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24) + sides,
        children: [
          if (_failed) LoadFailed(onRetry: _load),
          if (_stand case final stand?) ...[
            if (stand.matches.isEmpty) const SoftNote('Gerade ist kein Outfit gespeichert.'),
            for (final m in stand.matches)
              _MatchCard(
                key: ValueKey(m.id),
                db: db,
                cuts: widget.cuts,
                pieces: [for (final id in matchPieces(m)) stand.clothes[id]!],
                match: m,
                onRefuse: () => _refuse(m),
              ),
          ],
        ],
      ),
    );
  }
}

class _MatchCard extends StatelessWidget {
  const _MatchCard({
    super.key,
    required this.db,
    required this.cuts,
    required this.pieces,
    required this.match,
    required this.onRefuse,
  });

  final AppDb db;
  final Listenable cuts;
  final List<ClothRow> pieces;
  final MatchRow match;
  final VoidCallback onRefuse;

  @override
  Widget build(BuildContext context) {
    final names = pieces.map((c) => c.name).join(', ');
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OutfitView(db: db, cuts: cuts, clothes: pieces),
          const SizedBox(height: 12),
          Text(names, style: cardTitle(context)),
          const SizedBox(height: 4),
          OutfitNote(why: match.why, style: match.style),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: RefuseButton(onRefuse, spoken: '$names passt nicht'),
          ),
        ],
      ),
    );
  }
}

class RefuseButton extends StatelessWidget {
  const RefuseButton(this.onRefuse, {super.key, required this.spoken});

  final VoidCallback? onRefuse;
  final String spoken;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onRefuse,
    icon: Icon(Icons.block_rounded, size: iconSize(context)),
    label: Text('Passt nicht', semanticsLabel: spoken),
  );
}
