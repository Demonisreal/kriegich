import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/photo_files.dart';
import '../../data/wardrobe.dart';
import '../../src/rust/api/wardrobe.dart';
import '../../theme.dart';
import '../../weather/weather.dart';
import '../settings/area_row.dart';
import '../settings/place_sheet.dart';
import '../shell/ask_line.dart';
import '../shell/camera_screen.dart';
import '../shell/editor_page.dart';
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../today/track.dart' show TapPause;
import 'add_cloth.dart';
import 'cloth_agreed.dart';
import 'cloth_editor.dart';
import 'cut_outs.dart';
import 'laundry.dart';
import 'matches.dart';
import 'new_shots.dart';
import 'wardrobe.dart';

class WardrobeScreen extends StatefulWidget {
  const WardrobeScreen({super.key, required this.db, required this.kit, this.ai, this.weather, this.sky});

  final AppDb db;
  final PhotoKit kit;
  // null: ohne eigenen Server gebaut
  final AskAi? ai;
  // für „Ort eintragen“
  final Weather? weather;
  final DaySky? Function(String day)? sky;

  @override
  State<WardrobeScreen> createState() => _WardrobeScreenState();
}

// swapFor ist das vorgeschlagene Teil, um das es geht; null, wenn es schon als angezogen eingetragen ist
typedef _Piece = ({ClothRow cloth, String? swapFor});

typedef _Verdict = ({Set<String> ids, int occasion, String why, int style});

typedef _Stand = ({
  bool on,
  List<ClothRow> clothes,
  List<ClothEvent> log,
  List<MatchRow> matches,
  Map<String, DateTime> asked,
  String day,
  bool hint,
  Office office,
});

// ohne Fotos im Schrank sagt das große Bild nicht mehr als die Liste darunter
bool _pictured(_Stand stand) => stand.clothes.any((c) => c.photo != null);

class _WardrobeScreenState extends State<WardrobeScreen> {
  _Stand? _stand;
  // nur mit Anmeldung
  AskAi? _ai;
  bool _failed = false;
  bool _adding = false;
  bool _busy = false;
  // die nächste Sache rückt unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  // null heißt: wie das Wetter
  ClothFeel? _picked;
  int _occasion = everyday;
  int _turn = 0;
  bool _onlyOne = false;
  // trotz „Das hast du heute an“ ein neuer Vorschlag
  bool _again = false;
  // ein Teil eingetragen, der Rest vom Vorschlag bleibt stehen
  bool _more = false;
  // vorgeschlagen gegen selbst gewählt
  final _swaps = <String, String>{};
  // was beim Antippen eines Teils dastand, sonst würfelte die Regel den Rest neu
  List<ClothRow>? _held;
  // dafür passt nichts anderes
  final _alone = <String>{};
  // Claudes Antworten seit dem Öffnen, beim Zurücktauschen gelten sie wieder
  final _told = <_Verdict>[];
  late final _filler = ShotFiller(widget.db, widget.kit)..addListener(() => setState(() {}));
  late final _cuts = CutOuts(widget.db);
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.wardrobeChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    widget.weather?.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.weather?.removeListener(_load);
    _changes.cancel();
    _life.dispose();
    _filler.dispose();
    _cuts.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final open = widget.ai;
      final ai = open != null && await open.account.signedIn() ? open : null;
      final stand = await db.transaction(() async {
        final prefs = await db.prefs();
        return (
          on: prefs.wardrobeOn,
          clothes: await db.liveClothes(),
          log: await db.clothEvents(),
          matches: await db.liveMatches(),
          asked: await db.askedClothes(),
          day: await db.today(),
          hint: await db.placeHintOpen(),
          office: prefs.office,
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        if (_stand case final old? when old.day != stand.day) {
          _picked = null;
          _turn = 0;
          _again = _more = false;
          _swaps.clear();
          _held = null;
        }
        _onlyOne = false;
        _alone.clear();
        if (_again) _turnFrom(_turn, _wornToday(stand), stand);
        _stand = stand;
        _ai = ai;
        _failed = false;
      });
      if (stand.on) _cuts.offer([for (final c in stand.clothes) ?c.photo]).ignore();
    } catch (e) {
      logCause('Kleiderschrank nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // ein Schreiben zur Zeit, ein Doppeltipp käme sonst zweimal an
  Future<void> _write(String done, Future<Future<void> Function()> Function(String day) change) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final undo = await change(await db.today());
      if (mounted) snack(context, done, undo: () => _undo(undo));
    } catch (e) {
      logCause('Kleiderschrank nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo(Future<void> Function() undo) async {
    try {
      await undo();
    } catch (e) {
      logCause('Rückgängig ging nicht', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(wardrobeOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _edit(ClothRow cloth, {bool more = false}) async {
    final change = await Navigator.push<Change>(
      context,
      MaterialPageRoute(
        builder: (_) => ClothEditor(db: db, kit: widget.kit, cloth: cloth, ai: _ai, more: more),
      ),
    );
    if (change != null && mounted) snack(context, change.text, undo: () => _undo(change.undo));
  }

  Future<bool> _maySend() async {
    try {
      return await clothAgreed(context, db, ClothSend.photo) && mounted;
    } catch (e) {
      logCause('Hinweis zum Verschicken ging nicht', e);
      if (mounted) snack(context, notSaved);
      return false;
    }
  }

  Future<void> _shootMany() async {
    if (!await _maySend()) return;
    final today = await db.today();
    if (!mounted) return;
    final ids = <String>[];
    await widget.kit.takeMany(
      context,
      title: 'Fotos machen',
      most: 10,
      keep: (jpeg) async {
        final path = await PhotoFiles(db.dir!).save(clothPhotos, jpeg);
        try {
          ids.add(await db.addCloth(shotCloth(path, today: today)));
        } catch (_) {
          await db.dropPhotos([path]);
          rethrow;
        }
        return path;
      },
    );
    if (!mounted || ids.isEmpty) return;
    setState(() => _adding = false);
    _fill(ids);
  }

  void _fill(List<String> ids) {
    if (_ai case final ai?) _filler.fill(ai, ids).ignore();
  }

  Future<bool> _shootNew(String name, ClothPart? part) async {
    if (!await _maySend() || !mounted) return false;
    final path = await widget.kit.take(context, db, title: 'Foto machen', folder: clothPhotos);
    if (path == null) return false;
    final today = await db.today();
    if (!mounted) {
      await db.dropPhotos([path]);
      return false;
    }
    final change = await Navigator.push<Change>(
      context,
      MaterialPageRoute(
        builder: (_) => ClothEditor(
          db: db,
          kit: widget.kit,
          cloth: draftCloth(name, part, photo: path, today: today),
          ai: _ai,
          partPicked: part != null,
        ),
      ),
    );
    if (change != null && mounted) snack(context, change.text, undo: () => _undo(change.undo));
    return change != null;
  }

  Future<void> _tone(ClothRow cloth, Tone tone) async {
    if (_taps.blocks(cloth.id)) return;
    await _write(
      'Farbe von ${cloth.name}: ${toneLabels[tone]}',
      (_) => db.changeCloth(cloth.id, ClothesCompanion(tone: Value(tone))),
    );
  }

  Future<void> _photo(ClothRow cloth) async {
    final path = await widget.kit.take(context, db, title: 'Foto machen', folder: clothPhotos);
    if (path == null) return;
    try {
      await db.changeCloth(cloth.id, ClothesCompanion(photo: Value(path)));
    } catch (e) {
      logCause('Foto nicht eingetragen', e);
      await db.dropPhotos([path]);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _noHint() async {
    try {
      await db.closePlaceHint();
      await _load();
    } catch (e) {
      logCause('Hinweis nicht geschlossen', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _setOffice(_Stand stand, Office office) async {
    try {
      await db.savePrefs(SettingsCompanion(office: Value(office)));
      if (mounted) _ask(stand, () {});
    } catch (e) {
      logCause('Büro nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  // ein gespeichertes Outfit aus genau diesen Teilen behält das Urteil gleich
  Future<void> _judged(_Verdict told, MatchRow? match) async {
    try {
      if (match != null && setEquals(matchPieces(match).toSet(), told.ids)) {
        await db.keepOutfit(matchPieces(match), why: told.why, style: told.style);
        await _load();
      }
    } catch (e) {
      logCause('Urteil nicht gespeichert', e);
    }
    if (mounted) setState(() => _told.add(told));
  }

  Outfit _outfit(_Stand stand, ClothFeel feel, int turn, {ClothPart? only}) {
    final sky = widget.sky?.call(stand.day);
    final (from, to) = officeSpan(stand.office);
    final worn = _pinned(stand);
    // zur Hose, die er anhat, passt kein Kleid
    final noDress = worn.any((c) => c.part == ClothPart.top || c.part == ClothPart.bottom);
    final of = {
      for (final c in stand.clothes)
        if (only == null ? !noDress || c.part != ClothPart.whole : c.part == only) c.id: c,
    };
    return clothOutfit(
      clothes: [for (final c in of.values) clothFact(c)],
      log: [
        for (final e in stand.log)
          if (of.containsKey(e.clothId)) clothMark(e),
      ],
      matches: [
        if (only == null)
          for (final m in stand.matches)
            if (!m.refused) clothMatch(m),
      ],
      worn: [for (final c in worn) c.id],
      ask: ClothAsk(
        feel: feel,
        min: sky?.min,
        rain: sky?.rain ?? false,
        occasion: _occasion,
        today: stand.day,
        turn: turn,
        officeFrom: from,
        officeTo: to,
      ),
    );
  }

  ClothFeel? _feel(_Stand stand) =>
      _picked ??
      switch (widget.sky?.call(stand.day)?.max) {
        null => null,
        final max => clothFeel(max: max),
      };

  Set<String> _wornToday(_Stand stand) => {
    for (final e in stand.log)
      if (e.what == ClothAct.worn && e.day == stand.day) e.clothId,
  };

  // was schon eingetragen ist und beim Weitersuchen stehen bleibt
  List<ClothRow> _pinned(_Stand stand) {
    if (_again) return const [];
    final worn = _wornToday(stand);
    return [
      for (final c in stand.clothes)
        if (worn.contains(c.id)) c,
    ];
  }

  // nur nach dieser Art gefragt kommt dieselbe Reihe wie bei „Anderes Outfit“, der Rest bleibt liegen
  List<String> _choices(_Stand stand, ClothFeel feel, ClothPart part) => {
    for (var turn = 0; turn < stand.clothes.where((c) => c.part == part).length; turn++)
      ..._outfit(stand, feel, turn, only: part).ids.take(1),
  }.toList();

  // was davon in der Wäsche liegt oder weg ist, für das rückt etwas nach
  List<String> _suggested(_Stand stand, ClothFeel feel, Outfit outfit) {
    final held = _held;
    if (held == null) return outfit.ids;
    final parts = {for (final c in stand.clothes) c.id: c.part};
    final worn = {for (final c in _pinned(stand)) c.id};
    final ids = <String>[];
    for (final c in held) {
      final part = parts[c.id] ?? c.part;
      final fits = _choices(stand, feel, part);
      final next = worn.contains(c.id) || fits.contains(c.id)
          ? c.id
          : fits.where((id) => !ids.contains(id) && !held.any((h) => h.id == id)).firstOrNull;
      if (next != null) ids.add(next);
    }
    return [
      ...ids,
      for (final id in outfit.ids)
        if (parts[id] != ClothPart.extra && !ids.any((own) => sameSpot(parts[own]!, parts[id]!))) id,
    ];
  }

  List<_Piece> _pieces(_Stand stand, ClothFeel feel, List<String> ids) {
    final byId = {for (final c in stand.clothes) c.id: c};
    final worn = _pinned(stand);
    final left = [...worn];
    final pieces = <_Piece>[];
    for (final id in ids) {
      final part = byId[id]!.part;
      final own =
          left.where((c) => c.id == _swaps[id]).firstOrNull ??
          left.where((c) => c.id == id).firstOrNull ??
          left.where((c) => sameSpot(c.part, part) && !ids.contains(c.id) && !_swaps.containsValue(c.id)).firstOrNull;
      if (own != null) {
        left.remove(own);
        pieces.add((cloth: own, swapFor: null));
        continue;
      }
      if (part != ClothPart.extra && worn.any((c) => sameSpot(c.part, part))) continue;
      final swapped = _swaps[id];
      // inzwischen in der Wäsche oder weggegeben
      final fits = swapped != null && _choices(stand, feel, part).contains(swapped);
      final shown = byId[fits ? swapped : id]!;
      if (!pieces.any((p) => p.cloth.id == shown.id)) pieces.add((cloth: shown, swapFor: id));
    }
    return [...pieces, for (final c in left) (cloth: c, swapFor: null)];
  }

  Set<String> _look(_Stand stand, ClothFeel feel, int turn) => {
    for (final p in _pieces(stand, feel, _outfit(stand, feel, turn).ids)) p.cloth.id,
  };

  void _swap(_Stand stand, ClothFeel feel, _Piece piece, Set<String> shown) {
    final all = _choices(stand, feel, piece.cloth.part);
    final at = all.indexOf(piece.cloth.id);
    final next = [...all.skip(at + 1), ...all.take(at)].where((id) => !shown.contains(id)).firstOrNull;
    setState(() => next == null ? _alone.add(piece.swapFor!) : _swaps[piece.swapFor!] = next);
  }

  Future<void> _wear(_Stand stand, List<_Piece> shown, ClothRow cloth, {required bool on}) async {
    if (_busy || _taps.blocks(cloth.id)) return;
    final worn = _wornToday(stand);
    await _write(on ? 'Heute an: ${cloth.name}' : 'Doch nicht an: ${cloth.name}', (day) async {
      final undo = await (on
          ? db.wearPiece(
              cloth.id,
              day,
              instead: [
                for (final c in stand.clothes)
                  if (cloth.part != ClothPart.extra && worn.contains(c.id) && sameSpot(c.part, cloth.part)) c.id,
              ],
            )
          : db.takeOff(cloth.id, day));
      if (on) _again = false;
      _more = true;
      _held = shown.isEmpty ? null : [for (final p in shown) p.cloth];
      _swaps.clear();
      return undo;
    });
  }

  // weiterdrehen, bis wirklich etwas anderes dasteht
  void _turnFrom(int first, Set<String> shown, _Stand stand) {
    final feel = _feel(stand);
    if (feel == null) return;
    for (var turn = first; turn < first + stand.clothes.length + stand.matches.length; turn++) {
      if (setEquals(_look(stand, feel, turn), shown)) continue;
      _turn = turn;
      return;
    }
    _onlyOne = true;
  }

  void _ask(_Stand stand, VoidCallback change) => setState(() {
    change();
    _turn = 0;
    _onlyOne = false;
    _swaps.clear();
    _held = null;
    _alone.clear();
    if (_again) _turnFrom(0, _wornToday(stand), stand);
  });

  List<Widget> _note(List<ClothRow> pieces, Set<String> shown, MatchRow? match) {
    final judged = match == null ? const <String>{} : matchPieces(match).toSet();
    final told = _told.where((t) => t.occasion == _occasion && setEquals(t.ids, shown)).lastOrNull;
    final settled = match?.style != null && (told == null || setEquals(judged, shown));
    final parts = {for (final c in pieces) c.part};
    final whole = parts.contains(ClothPart.whole) || parts.containsAll([ClothPart.top, ClothPart.bottom]);
    return [
      if (told != null && !settled) ...[
        OutfitNote(why: told.why, style: told.style, fresh: true),
        if (whole)
          Transform.translate(
            offset: const Offset(-12, 0),
            child: TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => _write(
                      'Outfit gespeichert.',
                      (_) => db.keepOutfit([for (final c in pieces) c.id], why: told.why, style: told.style),
                    ),
              icon: Icon(Icons.bookmark_add_outlined, size: iconSize(context)),
              label: const Text('Behalten', semanticsLabel: 'Dieses Outfit behalten'),
            ),
          ),
        SizedBox(height: whole ? 8 : 16),
      ] else if (match != null) ...[
        OutfitNote(
          why: match.why,
          style: match.style,
          judged: judged.containsAll(shown)
              ? const []
              : [
                  for (final c in pieces)
                    if (judged.contains(c.id)) c.name,
                ],
          fresh: told != null,
        ),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: RefuseButton(
            _busy
                ? null
                : () => _write(matchGone, (_) async {
                    await db.refuseMatch(match.id);
                    _told.removeWhere((t) => setEquals(t.ids, shown));
                    return () => db.refuseMatch(match.id, refused: false);
                  }),
            spoken: 'Dieses Outfit passt nicht',
          ),
        ),
        const SizedBox(height: 8),
      ],
      if (_ai case final ai? when told == null && match?.style == null && CheckLine.fits(pieces.length))
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: CheckLine(
            // steht etwas anderes da, gilt die Antwort nicht mehr
            key: ValueKey('$_occasion ${([...shown]..sort()).join(' ')}'),
            db: db,
            kit: widget.kit,
            ai: ai,
            pieces: pieces,
            occasion: _occasion,
            onFound: (seen) => _judged((ids: shown, occasion: _occasion, why: seen.why, style: seen.style), match),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: wardrobeHeading,
      photo: 'kleiderschrank',
      line: switch (stand) {
        null => null,
        _ when !stand.on => 'Aus',
        _ when stand.clothes.isEmpty => clothCount(0),
        _ => skyText(widget.sky?.call(stand.day)) ?? clothCount(stand.clothes.length),
      },
      children: [
        if (_failed) LoadFailed(padding: const EdgeInsets.only(top: 4), onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: wardrobeHeading, off: wardrobeOff, on: false, onChanged: _switch),
        if (stand != null && stand.on) ..._content(stand),
      ],
    );
  }

  List<Widget> _content(_Stand stand) {
    final byId = {for (final c in stand.clothes) c.id: c};
    final basket = clothBasket(
      clothes: [for (final c in stand.clothes) clothFact(c)],
      log: [for (final e in stand.log) clothMark(e)],
    );
    final dirty = {for (final load in basket.loads) ...load.ids, ...basket.rest, ...basket.alone, ...basket.colorless};
    final worn = <String, String>{};
    for (final e in stand.log) {
      if (e.what != ClothAct.worn || e.day.compareTo(stand.day) > 0) continue;
      if (e.day.compareTo(worn[e.clothId] ?? '') > 0) worn[e.clothId] = e.day;
    }
    final matches = wearable(stand.matches, byId);
    final combine = clothCombine(
      clothes: [
        for (final c in stand.clothes)
          ClothCandidate(
            id: c.id,
            part_: c.part,
            occasions: c.occasions,
            combinedMs: stand.asked[c.id]?.millisecondsSinceEpoch,
          ),
      ],
    );
    final shots = [
      for (final c in stand.clothes)
        if (isShot(c) || _filler.seen.contains(c.id)) c,
    ];
    final owned = [
      for (final c in stand.clothes)
        if (!shots.contains(c)) c,
    ];
    void add() => setState(() => _adding = true);
    final plus = Icon(Icons.add_rounded, size: iconSize(context));
    const cloth = Text('Sache', semanticsLabel: 'Sache eintragen');
    return [
      if (stand.clothes.isEmpty) const SoftNote(wardrobeEmpty),
      if (stand.clothes.isNotEmpty) ...[
        const Heading('Heute anziehen', padding: groupHeading),
        _wearCard(stand, [
          for (final c in stand.clothes)
            if (worn[c.id] == stand.day) c,
        ]),
        if (matches.isNotEmpty || _ai != null && combine.ids.isNotEmpty) ...[
          const Heading('Outfits', padding: groupHeading),
          MatchPanel(
            key: const ValueKey('outfits'),
            db: db,
            kit: widget.kit,
            cuts: _cuts,
            ai: _ai,
            going: [for (final id in combine.ids) byId[id]!],
            fresh: combine.fresh,
            matches: matches,
            refused: [
              for (final m in stand.matches)
                if (m.refused) m,
            ],
          ),
        ],
        const Heading('Wäsche', padding: groupHeading),
        Laundry(
          basket: basket,
          clothes: byId,
          onWashed: _busy
              ? null
              : (ids) => _write(
                  ids.length == 1 ? 'Gewaschen: ${byId[ids.single]!.name}' : 'Gewaschen: ${clothCount(ids.length)}',
                  (day) => db.markClothes(ids, day, ClothAct.washed),
                ),
          onTone: (id, tone) => _tone(byId[id]!, tone),
        ),
        const Heading('Meine Sachen', padding: groupHeading),
      ],
      Padding(
        key: const ValueKey('neu'),
        padding: const EdgeInsets.only(top: 4, bottom: 10),
        child: _adding
            ? AddCloth(
                clothes: stand.clothes,
                onAdd: (idea) async {
                  final id = await db.addCloth(clothFrom(idea, today: await db.today()));
                  await _load();
                  return id;
                },
                onPhoto: _photo,
                onMore: (cloth) => _edit(cloth, more: true),
                onDone: () => setState(() => _adding = false),
                onShoot: _ai == null ? null : _shootNew,
                onShootMany: _shootMany,
              )
            : Align(
                alignment: Alignment.centerLeft,
                // sobald etwas da ist, ist „Habe ich alles an“ der schwarze Knopf
                child: stand.clothes.isEmpty
                    ? FilledButton.icon(onPressed: add, icon: plus, label: cloth)
                    : OutlinedButton.icon(onPressed: add, icon: plus, label: cloth),
              ),
      ),
      if (shots.isNotEmpty)
        NewShots(
          key: const ValueKey('fotografiert'),
          db: db,
          clothes: shots,
          filler: _filler,
          onFill: _ai == null
              ? null
              : (ids) async {
                  if (await _maySend()) _fill(ids);
                },
          onEdit: (cloth) {
            _filler.skip(cloth.id);
            _edit(cloth);
          },
        ),
      for (final part in ClothPart.values)
        if (owned.any((c) => c.part == part)) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
            child: Semantics(
              header: true,
              child: Text(
                partHeadings[part]!,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
              ),
            ),
          ),
          for (final c in owned)
            if (c.part == part)
              _ClothCard(
                key: ValueKey(c.id),
                db: db,
                cloth: c,
                line: dirty.contains(c.id) ? 'im Wäschekorb' : wornText(worn[c.id], stand.day),
                onBasket: dirty.contains(c.id) || _busy
                    ? null
                    : () => _write('Im Wäschekorb: ${c.name}', (day) => db.markClothes([c.id], day, ClothAct.basket)),
                inBasket: dirty.contains(c.id),
                onEdit: () => _edit(c),
              ),
        ],
    ];
  }

  Widget _wearCard(_Stand stand, List<ClothRow> wornToday) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final icon = iconSize(context);
    final feel = _feel(stand);
    final outfit = feel == null ? null : _outfit(stand, feel, _turn);
    final pieces = outfit == null ? const <_Piece>[] : _pieces(stand, feel!, _suggested(stand, feel, outfit));
    final open = pieces.any((p) => p.swapFor != null);
    if (wornToday.isNotEmpty && !_again && !(_more && open)) {
      return Panel(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Das hast du heute an.', style: type.bodyLarge),
            const SizedBox(height: 12),
            if (wornToday.length > 1 && _pictured(stand)) ...[
              OutfitView(db: db, cuts: _cuts, clothes: wornToday),
              const SizedBox(height: 16),
            ],
            for (final c in wornToday)
              _PieceRow(
                key: ValueKey(c.id),
                db: db,
                cloth: c,
                on: true,
                onWear: () => _wear(stand, pieces, c, on: false),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (open)
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _more = true),
                    icon: Icon(Icons.add_rounded, size: icon),
                    label: const Text('Noch etwas dazu'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => _ask(stand, () => _again = true),
                  icon: Icon(Icons.refresh_rounded, size: icon),
                  label: const Text('Doch etwas anderes'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final sky = widget.sky?.call(stand.day);
    final worn = {for (final c in wornToday) c.id};
    final shown = {for (final p in pieces) p.cloth.id};
    final match = outfit == null ? null : matchFor(stand.matches, shown, matchId: outfit.matchId, picked: outfit.ids);
    final office = _occasion == atOffice ? officeText([for (final p in pieces) p.cloth], stand.office) : null;
    final missing = [
      for (final part in outfit?.missing ?? const <ClothPart>[])
        if (!pieces.any((p) => sameSpot(p.cloth.part, part))) part,
    ];
    VoidCallback? swapOf(_Piece p) => p.swapFor == null || worn.contains(p.cloth.id) || _alone.contains(p.swapFor)
        ? null
        : () => _swap(stand, feel!, p, shown);
    final weather = widget.weather;
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Question(
            'Wie ist es draußen?',
            chips: [
              for (final MapEntry(key: at, value: word) in feelLabels.entries)
                PickChip(word, selected: feel == at, onSelected: (_) => _ask(stand, () => _picked = at)),
            ],
          ),
          if (weather != null && weather.on && weather.place == null && stand.hint) ...[
            const SizedBox(height: 10),
            Text('Mit Ort wählt Kriegich das Wetter selbst.', style: type.bodyMedium!.copyWith(color: soft.color)),
            Transform.translate(
              offset: const Offset(-12, 0),
              child: Wrap(
                children: [
                  TextButton.icon(
                    onPressed: () => showPlaceSheet(context, weather),
                    icon: Icon(Icons.place_rounded, size: icon),
                    label: const Text('Ort eintragen'),
                  ),
                  TextButton.icon(
                    onPressed: _noHint,
                    style: TextButton.styleFrom(foregroundColor: soft.color),
                    icon: Icon(Icons.close_rounded, size: icon),
                    label: const Text('Nein danke'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          _Question(
            'Wofür?',
            chips: [
              for (final MapEntry(key: bit, value: word) in occasionLabels.entries)
                PickChip(word, selected: _occasion == bit, onSelected: (_) => _ask(stand, () => _occasion = bit)),
            ],
          ),
          if (_occasion == atOffice) ...[
            const SizedBox(height: 14),
            _Question(
              'Wie ist es bei dir im Büro?',
              chips: [
                for (final MapEntry(key: office, value: word) in officeLabels.entries)
                  PickChip(
                    word,
                    spoken: 'im Büro: $word',
                    selected: stand.office == office,
                    onSelected: (_) => _setOffice(stand, office),
                  ),
              ],
            ),
          ],
          if (outfit != null) ...[
            const SizedBox(height: 18),
            if (sky?.rain ?? false)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _umbrella(outfit, pieces) ? 'Regen angesagt. Nimm einen Schirm mit.' : 'Regen angesagt.',
                  style: type.bodyLarge,
                ),
              ),
            if (pieces.length > 1 && _pictured(stand)) ...[
              OutfitView(
                db: db,
                cuts: _cuts,
                clothes: [for (final p in pieces) p.cloth],
                onTap: (id) => swapOf(pieces.firstWhere((p) => p.cloth.id == id))?.call(),
              ),
              const SizedBox(height: 16),
            ],
            for (final p in pieces)
              _PieceRow(
                key: ValueKey(p.swapFor ?? p.cloth.id),
                db: db,
                cloth: p.cloth,
                on: worn.contains(p.cloth.id),
                onWear: () => _wear(stand, pieces, p.cloth, on: !worn.contains(p.cloth.id)),
                onSwap: swapOf(p),
                alone: _alone.contains(p.swapFor),
              ),
            if (missing.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(nothingClean(missing), style: soft),
              ),
            if (office != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(office, style: type.bodyLarge),
              ),
            ..._note([for (final p in pieces) p.cloth], shown, match),
            if (_onlyOne)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Semantics(
                  liveRegion: true,
                  child: Text('Mehr passt gerade nicht zu diesem Wetter und Anlass.', style: soft),
                ),
              ),
            if (pieces.isNotEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _write('Eingetragen.', (day) async {
                            final undo = await db.wear(shown.toList(), day);
                            _again = _more = false;
                            _held = null;
                            _swaps.clear();
                            return undo;
                          }),
                    icon: Icon(Icons.check_rounded, size: icon),
                    label: const Text('Habe ich alles an'),
                  ),
                  if (!_onlyOne)
                    OutlinedButton.icon(
                      onPressed: () => setState(() {
                        _swaps.clear();
                        _held = null;
                        _alone.clear();
                        _turnFrom(_turn + 1, shown, stand);
                      }),
                      icon: Icon(Icons.refresh_rounded, size: icon),
                      label: const Text('Anderes Outfit'),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}

// eine schon eingetragene Jacke zählt mehr als die vorgeschlagene
bool _umbrella(Outfit outfit, List<_Piece> pieces) {
  final jacket = pieces.where((p) => p.swapFor == null && p.cloth.part == ClothPart.jacket).firstOrNull;
  return jacket == null ? outfit.umbrella : !jacket.cloth.rain;
}

class _Question extends StatelessWidget {
  const _Question(this.text, {required this.chips});

  final String text;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(text, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: chips),
    ],
  );
}

class _PieceRow extends StatelessWidget {
  const _PieceRow({
    super.key,
    required this.db,
    required this.cloth,
    required this.on,
    required this.onWear,
    this.onSwap,
    this.alone = false,
  });

  final AppDb db;
  final ClothRow cloth;
  final bool on;
  final VoidCallback onWear;
  final VoidCallback? onSwap;
  final bool alone;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OwnPhoto(dir: db.dir, path: cloth.photo, sym: partSyms[cloth.part]!),
              const SizedBox(width: 14),
              Expanded(child: Text(cloth.name, style: type.bodyLarge)),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PickChip(
                'Habe ich an',
                mark: on ? Icons.check_rounded : Icons.add_rounded,
                spoken: '${cloth.name}, habe ich an',
                selected: on,
                onSelected: (_) => onWear(),
              ),
              if (onSwap != null)
                TextButton.icon(
                  onPressed: onSwap,
                  icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
                  label: Text('Tauschen', semanticsLabel: '${cloth.name} tauschen'),
                ),
            ],
          ),
          if (alone)
            Semantics(
              liveRegion: true,
              child: Text(
                'Dafür passt gerade nichts anderes.',
                style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
              ),
            ),
        ],
      ),
    );
  }
}

class _ClothCard extends StatelessWidget {
  const _ClothCard({
    super.key,
    required this.db,
    required this.cloth,
    required this.line,
    required this.inBasket,
    required this.onBasket,
    required this.onEdit,
  });

  final AppDb db;
  final ClothRow cloth;
  final String? line;
  final bool inBasket;
  final VoidCallback? onBasket;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              OwnPhoto(dir: db.dir, path: cloth.photo, sym: partSyms[cloth.part]!),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(cloth.name, style: cardTitle(context)),
                    if (line case final line?)
                      Text(
                        line,
                        style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                      ),
                  ],
                ),
              ),
            ],
          ),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Wrap(
              children: [
                if (!inBasket)
                  TextButton.icon(
                    onPressed: onBasket,
                    icon: Icon(Icons.local_laundry_service_rounded, size: icon),
                    label: Text('In die Wäsche', semanticsLabel: '${cloth.name} in die Wäsche'),
                  ),
                TextButton.icon(
                  onPressed: onEdit,
                  icon: Icon(Icons.edit_rounded, size: icon),
                  label: Text('Ändern', semanticsLabel: '${cloth.name} ändern'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
