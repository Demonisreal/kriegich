import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart' show Undo;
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
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/track.dart' show TapPause;
import 'add_cloth.dart';
import 'cloth_agreed.dart';
import 'cloth_editor.dart';
import 'cloth_sheet.dart';
import 'clothes_view.dart';
import 'combine_screen.dart';
import 'cut_outs.dart';
import 'laundry.dart';
import 'matches.dart';
import 'new_shots.dart';
import 'outfit_sheet.dart';
import 'today_view.dart';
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

enum _View { today, clothes, laundry }

const _viewLabels = {_View.today: 'Heute', _View.clothes: 'Sachen', _View.laundry: 'Wäsche'};

// so viele Outfits kommen je Tipp dazu, bei 18 ist Schluss
const _step = 6;
const _most = 18;

class _Stand {
  _Stand({
    required this.on,
    required this.clothes,
    required this.log,
    required this.matches,
    required this.asked,
    required this.day,
    required this.placeHint,
    required this.officeOpen,
    required this.office,
  });

  final bool on;
  final List<ClothRow> clothes;
  final List<ClothEvent> log;
  final List<MatchRow> matches;
  final Map<String, DateTime> asked;
  final String day;
  final bool placeHint;
  final bool officeOpen;
  final Office office;

  late final byId = {for (final c in clothes) c.id: c};
  late final facts = [for (final c in clothes) clothFact(c)];
  late final marks = [for (final e in log) clothMark(e)];
  late final basket = clothBasket(clothes: facts, log: marks);
  late final dirty = {
    for (final load in basket.loads) ...load.ids,
    ...basket.rest,
    ...basket.alone,
    ...basket.colorless,
  };
  late final saved = wearable(matches, byId);
  late final refused = [
    for (final m in matches)
      if (m.refused) m,
  ];
  late final refusedLooks = [
    for (final m in refused)
      if (matchPieces(m) case final ids when ids.every(byId.containsKey)) lookOf([for (final id in ids) byId[id]!]),
  ];
  late final combine = clothCombine(
    clothes: [
      for (final c in clothes)
        ClothCandidate(
          id: c.id,
          part_: c.part,
          occasions: c.occasions,
          combinedMs: asked[c.id]?.millisecondsSinceEpoch,
        ),
    ],
  );
  // je Sache der letzte Tag, nichts aus der Zukunft
  late final lastWorn = () {
    final last = <String, String>{};
    for (final e in log) {
      if (e.what != ClothAct.worn || e.day.compareTo(day) > 0) continue;
      if (e.day.compareTo(last[e.clothId] ?? '') > 0) last[e.clothId] = e.day;
    }
    return last;
  }();
  late final worn = headToToe(clothes.where((c) => lastWorn[c.id] == day));
}

class _WardrobeScreenState extends State<WardrobeScreen> {
  _Stand? _stand;
  // nur mit Anmeldung
  AskAi? _ai;
  bool _failed = false;
  bool _adding = false;
  bool _busy = false;
  // die nächste Sache rückt unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  // null, bis klar ist, ob schon etwas im Schrank ist
  _View? _view;
  ClothPart? _part;
  // null heißt: wie das Wetter
  ClothFeel? _picked;
  int _occasion = everyday;
  int _many = _step;
  // trotz „Das hast du heute an“ wieder das Raster
  bool _again = false;
  // null, solange das Wetter unbekannt ist
  ClothChoice? _choice;
  final _told = Told();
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
        return _Stand(
          on: prefs.wardrobeOn,
          clothes: await db.liveClothes(),
          log: await db.clothEvents(),
          matches: await db.liveMatches(),
          asked: await db.askedClothes(),
          day: await db.today(),
          placeHint: await db.placeHintOpen(),
          officeOpen: prefs.office == Office.neat && await db.officeOpen(),
          office: prefs.office,
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        if (_stand case final old? when old.day != stand.day) {
          _picked = null;
          _many = _step;
          _again = false;
        }
        _stand = stand;
        _ai = ai;
        _failed = false;
        if (stand.on) _view ??= stand.clothes.isEmpty ? _View.clothes : _View.today;
        _choose();
      });
    } catch (e) {
      logCause('Kleiderschrank nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  ClothFeel? _feel(_Stand stand) =>
      _picked ??
      switch (widget.sky?.call(stand.day)?.max) {
        null => null,
        final max => clothFeel(max: max),
      };

  ClothAsk _askFor(_Stand stand, ClothFeel feel) {
    final sky = widget.sky?.call(stand.day);
    final (from, to) = officeSpan(stand.office);
    return ClothAsk(
      feel: feel,
      min: sky?.min,
      rain: sky?.rain ?? false,
      occasion: _occasion,
      today: stand.day,
      turn: 0,
      officeFrom: from,
      officeTo: to,
    );
  }

  bool _dressed(_Stand stand) => !_again && wholeLook(stand.worn);

  // nur wenn sich etwas ändert, nie beim Bauen
  void _choose() {
    final stand = _stand;
    if (stand == null || !stand.on) return;
    final feel = _feel(stand);
    final worn = [for (final c in stand.worn) c.id];
    _choice = feel == null || _dressed(stand)
        ? null
        : clothOutfits(
            clothes: stand.facts,
            log: stand.marks,
            matches: [
              for (final m in stand.matches)
                if (!m.refused) clothMatch(m),
            ],
            refused: [
              for (final m in stand.refused) matchPieces(m),
              // „Doch etwas anderes“ zeigt nicht noch einmal dasselbe
              if (_again) worn,
            ],
            worn: _again ? const [] : worn,
            ask: _askFor(stand, feel),
            most: _many,
          );
    _cuts
        .offer(
          {
            if (_dressed(stand))
              for (final c in stand.worn) ?c.photo,
            for (final outfit in _choice?.outfits ?? const <Outfit>[])
              for (final id in outfit.ids) ?stand.byId[id]!.photo,
            for (final c in stand.clothes) ?c.photo,
          }.toList(),
        )
        .ignore();
  }

  void _change(VoidCallback change) => setState(() {
    change();
    _many = _step;
    _choose();
  });

  void _show(_View view) {
    setState(() => _view = view);
    final page = PrimaryScrollController.maybeOf(context);
    if (page != null && page.hasClients) page.jumpTo(0);
  }

  // ein Schreiben zur Zeit, ein Doppeltipp käme sonst zweimal an
  Future<void> _write(String done, Future<Undo?> Function(String day) change) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final undo = await change(await db.today());
      if (mounted) snack(context, done, undo: undo == null ? null : () => _undo(undo));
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
        builder: (_) => ClothEditor(db: db, kit: widget.kit, cloth: cloth, cuts: _cuts, ai: _ai, more: more),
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
      note: clothShotNote,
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
    final path = await widget.kit.take(context, db, title: 'Foto machen', note: clothShotNote, folder: clothPhotos);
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
          cuts: _cuts,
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
    final path = await widget.kit.take(context, db, title: 'Foto machen', note: clothShotNote, folder: clothPhotos);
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

  Future<void> _setOffice(Office office) async {
    try {
      await db.savePrefs(SettingsCompanion(office: Value(office)));
      await db.closeOffice();
      await _load();
    } catch (e) {
      logCause('Büro nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  // ein gespeichertes Outfit von Claude behält das Urteil gleich, ein eigenes erst mit „Behalten“
  Future<void> _judged(Verdict verdict, MatchRow? match) async {
    _told.add(verdict);
    if (mounted) setState(() {});
    if (match == null || match.why.isEmpty || !setEquals(matchPieces(match).toSet(), verdict.ids)) return;
    try {
      await db.judgeMatch(match.id, why: verdict.why, style: verdict.style);
    } catch (e) {
      logCause('Urteil nicht gespeichert', e);
    }
  }

  void _askDay(_Stand stand) {
    void close(BuildContext sheet, VoidCallback then) {
      Navigator.pop(sheet);
      then();
    }

    showDayAsk(
      context,
      (sheet) => [
        WeatherAsk(
          feel: _feel(stand),
          onFeel: (feel) => close(sheet, () => _change(() => _picked = feel)),
          onPlace: _placeOpen(stand) ? () => close(sheet, _enterPlace) : null,
          onNoPlace: () => close(sheet, _noHint),
        ),
        if (_occasion == atOffice && !stand.officeOpen)
          OfficeAsk(office: stand.office, onOffice: (office) => close(sheet, () => _setOffice(office))),
      ],
    ).ignore();
  }

  bool _placeOpen(_Stand stand) {
    final weather = widget.weather;
    return weather != null && weather.on && weather.place == null && stand.placeHint;
  }

  void _enterPlace() => showPlaceSheet(context, widget.weather!);

  List<String> _hints(_Stand stand, List<ClothRow> clothes, List<ClothPart> missing) => [
    if (missing.isNotEmpty) nothingClean(missing),
    if (_occasion == atOffice) ?officeText(clothes, stand.office),
    ?umbrellaText(clothes, rain: widget.sky?.call(stand.day)?.rain ?? false, occasion: _occasion),
  ];

  Future<void> _openOutfit(List<ClothRow> clothes, MatchRow? match, {List<ClothPart> missing = const []}) async {
    final step = await showOutfit(
      context,
      db: db,
      kit: widget.kit,
      cuts: _cuts,
      ai: _ai,
      clothes: clothes,
      hints: _hints(_stand!, clothes, missing),
      occasion: _occasion,
      match: match,
      told: _told,
      onJudged: _judged,
    );
    if (step == null || !mounted) return;
    final ids = [for (final c in clothes) c.id];
    switch (step) {
      case OutfitStep.wear:
        await _write('Eingetragen.', (day) async {
          final undo = await db.wear(ids, day);
          _again = false;
          return undo;
        });
      case OutfitStep.change:
        await _combine(clothes);
      case OutfitStep.refuse:
        await _write(matchGone, (_) async {
          final undo = await db.refuseOutfit(ids);
          final gone = _told.forget(ids);
          return () async {
            await undo();
            _told.restore(gone);
            if (mounted) setState(() {});
          };
        });
      case OutfitStep.keep:
        final told = _told.of(ids, _occasion)!;
        await _write('Outfit gespeichert.', (_) => db.keepOutfit(ids, why: told.why, style: told.style));
    }
  }

  Future<void> _combine([List<ClothRow> brought = const []]) async {
    final stand = _stand!;
    final undo = await Navigator.push<Undo>(
      context,
      MaterialPageRoute(
        builder: (_) => CombineScreen(
          db: db,
          kit: widget.kit,
          cuts: _cuts,
          ai: _ai,
          clothes: [
            for (final c in stand.clothes)
              if (!isShot(c)) c,
          ],
          log: stand.log,
          matches: stand.matches,
          worn: stand.worn,
          brought: brought,
          // ohne Wetter ist nichts zu warm und nichts zu kalt
          ask: _askFor(stand, _feel(stand) ?? ClothFeel.mild),
          office: stand.office,
          told: _told,
          onJudged: _judged,
        ),
      ),
    );
    if (undo == null || !mounted) return;
    _change(() => _again = false);
    snack(context, 'Eingetragen.', undo: () => _undo(undo));
  }

  Future<void> _openCloth(ClothRow cloth) async {
    final stand = _stand!;
    final last = stand.lastWorn[cloth.id];
    final step = await showCloth(
      context,
      cloth: cloth,
      cuts: _cuts,
      wornToday: last == stand.day,
      dirty: stand.dirty.contains(cloth.id),
      lastWorn: last == null ? null : DateTime.parse(last),
    );
    if (step == null || !mounted) return;
    switch (step) {
      case ClothStep.wear:
        await _write('Heute an: ${cloth.name}', (day) async {
          final undo = await db.wearPiece(
            cloth.id,
            day,
            instead: [
              for (final c in stand.worn)
                if (cloth.part != ClothPart.extra && sameSpot(c.part, cloth.part)) c.id,
            ],
          );
          _again = false;
          return undo;
        });
      case ClothStep.takeOff:
        await _write('Doch nicht an: ${cloth.name}', (day) => db.takeOff(cloth.id, day));
      case ClothStep.washed:
        await _wash([cloth.id]);
      case ClothStep.basket:
        await _write('Im Wäschekorb: ${cloth.name}', (day) => db.markClothes([cloth.id], day, ClothAct.basket));
      case ClothStep.change:
        await _edit(cloth);
      case ClothStep.combine:
        await _combine([cloth]);
      case ClothStep.photo:
        await _photo(cloth);
    }
  }

  Future<void> _wash(List<String> ids) => _write(
    ids.length == 1 ? 'Gewaschen: ${_stand!.byId[ids.single]!.name}' : 'Gewaschen: ${clothCount(ids.length)}',
    (day) => db.markClothes(ids, day, ClothAct.washed),
  );

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: wardrobeHeading,
      photo: 'kleiderschrank',
      inset: 0,
      line: switch (stand) {
        null => null,
        _ when !stand.on => 'Aus',
        _ when stand.clothes.isEmpty => clothCount(0),
        _ => skyText(widget.sky?.call(stand.day)) ?? clothCount(stand.clothes.length),
      },
      children: [
        if (_failed) _set(LoadFailed(padding: const EdgeInsets.only(top: 4), onRetry: _load)),
        if (stand == null && !_failed) ...[
          _views(),
          _dayBar(null),
          _set(const LateNote('Outfits werden zusammengestellt.')),
        ],
        if (stand != null && !stand.on)
          _set(AreaRow(name: wardrobeHeading, off: wardrobeOff, on: false, onChanged: _switch)),
        if (stand != null && stand.on) ...[
          _views(),
          ...switch (_view!) {
            _View.today => _today(stand),
            _View.clothes => _clothes(stand),
            _View.laundry => [_laundry(stand)],
          },
          if (stand.saved.isNotEmpty || _ai != null && stand.combine.ids.isNotEmpty) _fromClaude(stand),
        ],
      ],
    );
  }

  // jede Zeile rückt sich selbst ein, nur die rollenden gehen bis an den Rand
  Widget _set(Widget child, {Key? key, EdgeInsets padding = EdgeInsets.zero}) =>
      Padding(key: key, padding: const EdgeInsets.symmetric(horizontal: 16) + padding, child: child);

  Widget _views() => _set(
    key: const ValueKey('ansicht'),
    padding: const EdgeInsets.only(bottom: 12),
    SegmentedButton<_View>(
      showSelectedIcon: false,
      segments: [
        for (final MapEntry(key: view, value: name) in _viewLabels.entries)
          ButtonSegment(
            value: view,
            label: FittedBox(fit: BoxFit.scaleDown, child: Text(name, softWrap: false)),
          ),
      ],
      selected: {_view ?? _View.today},
      onSelectionChanged: (now) => setState(() => _view = now.single),
    ),
  );

  Widget _dayBar(_Stand? stand) => Padding(
    key: const ValueKey('kopfzeile'),
    padding: const EdgeInsets.only(bottom: 12),
    child: DayBar(
      feel: stand == null ? null : _feel(stand),
      occasion: _occasion,
      onWeather: stand == null ? null : () => _askDay(stand),
      onOccasion: (bit) => _change(() => _occasion = bit),
    ),
  );

  List<Widget> _today(_Stand stand) {
    final icon = iconSize(context);
    if (stand.clothes.isEmpty) {
      return [
        _set(const SoftNote(nothingOwned)),
        _set(
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: () => setState(() {
                _view = _View.clothes;
                _adding = true;
              }),
              icon: Icon(Icons.add_rounded, size: icon),
              label: const Text('Sache', semanticsLabel: 'Sache eintragen'),
            ),
          ),
        ),
      ];
    }
    final dressed = _dressed(stand);
    final loads = stand.basket.loads.length;
    return [
      if (dressed)
        _set(
          WearingCard(
            clothes: stand.worn,
            cuts: _cuts,
            onChange: _combine,
            onOther: () => _change(() => _again = true),
          ),
        )
      else ...[
        _dayBar(stand),
        ..._outfits(stand),
        _set(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if ((_choice?.more ?? false) && _many < _most)
                OutlinedButton.icon(
                  onPressed: () => setState(() {
                    _many += _step;
                    _choose();
                  }),
                  icon: Icon(Icons.expand_more_rounded, size: icon),
                  label: const Text('Mehr Outfits'),
                ),
              OutlinedButton.icon(
                onPressed: _combine,
                icon: Icon(Icons.swap_horiz_rounded, size: icon),
                label: const Text('Selbst kombinieren'),
              ),
            ],
          ),
        ),
      ],
      if (loads > 0) _set(padding: const EdgeInsets.only(top: 10), _toLaundry(fullLoads(loads))),
    ];
  }

  Widget _toLaundry(String text, {bool open = true}) => LeadOn(
    text,
    word: 'Zur Wäsche',
    icon: Icons.local_laundry_service_rounded,
    onTap: open ? () => _show(_View.laundry) : null,
  );

  List<Widget> _outfits(_Stand stand) {
    final feel = _feel(stand);
    final outfits = _choice?.outfits ?? const <Outfit>[];
    final missing = {for (final outfit in outfits) ...outfit.missing}.toList();
    return [
      if (widget.sky?.call(stand.day)?.rain ?? false) _set(const LeadOn('Regen angesagt.')),
      if (_occasion == atOffice && (stand.officeOpen || feel == null))
        _set(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 18),
          OfficeAsk(office: stand.officeOpen ? null : stand.office, onOffice: _setOffice),
        ),
      if (feel == null)
        _set(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
          WeatherAsk(
            onFeel: (feel) => _change(() => _picked = feel),
            onPlace: _placeOpen(stand) ? _enterPlace : null,
            onNoPlace: _noHint,
          ),
        )
      else ...[
        if (outfits.isNotEmpty && stand.worn.isNotEmpty && !_again)
          _set(const Heading('Dazu passt', padding: EdgeInsets.fromLTRB(4, 0, 4, 8))),
        if (outfits.isNotEmpty)
          ListenableBuilder(
            listenable: _cuts,
            builder: (_, _) =>
                _cuts.running ? _set(const LateNote('Deine Fotos werden noch freigestellt.')) : const SizedBox.shrink(),
          ),
        if (missing.isNotEmpty)
          _set(
            _toLaundry(
              nothingClean(missing),
              // sonst führte der Knopf zu einem Korb, in dem davon nichts liegt
              open: stand.clothes.any((c) => missing.contains(c.part) && stand.dirty.contains(c.id)),
            ),
          ),
        ...outfitRows(context, [for (final outfit in outfits) _look(stand, outfit)], _cuts),
        if (outfits.isEmpty) _set(const SoftNote('Für dieses Wetter und diesen Anlass ist nichts eingetragen.')),
        if (outfits.length == 1 && !_choice!.more)
          _set(const SoftNote('Mehr passt gerade nicht zu diesem Wetter und Anlass.')),
      ],
    ];
  }

  OutfitLook _look(_Stand stand, Outfit outfit) {
    final clothes = [for (final id in outfit.ids) stand.byId[id]!];
    final match = matchFor(stand.matches, outfit.ids.toSet(), matchId: outfit.matchId, picked: outfit.ids);
    return (
      clothes: clothes,
      origin: originOf(match, _told.of(outfit.ids, _occasion)),
      missing: outfit.missing,
      onOpen: () => _openOutfit(clothes, match, missing: outfit.missing),
    );
  }

  // bleibt in jeder Ansicht im Baum, sonst bräche der Wechsel eine bezahlte Frage ab
  Widget _fromClaude(_Stand stand) => Offstage(
    key: const ValueKey('claude'),
    offstage: _view != _View.today,
    child: _set(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Heading(_ai == null ? 'Gespeichert' : 'Von Claude', padding: groupHeading),
          MatchPanel(
            db: db,
            kit: widget.kit,
            cuts: _cuts,
            ai: _ai,
            going: [for (final id in stand.combine.ids) stand.byId[id]!],
            fresh: stand.combine.fresh,
            matches: stand.saved,
            refused: stand.refusedLooks,
            onOpen: _openOutfit,
          ),
        ],
      ),
    ),
  );

  Widget _laundry(_Stand stand) => _set(
    Laundry(
      basket: stand.basket,
      clothes: stand.byId,
      onWashed: _busy ? null : _wash,
      onTone: (id, tone) => _tone(stand.byId[id]!, tone),
    ),
  );

  List<Widget> _clothes(_Stand stand) {
    final shots = [
      for (final c in stand.clothes)
        if (isShot(c) || _filler.seen.contains(c.id)) c,
    ];
    final rows = clothesRows(
      context,
      clothes: [
        for (final c in stand.clothes)
          if (!shots.contains(c)) c,
      ],
      cuts: _cuts,
      dirty: stand.dirty,
      wornToday: {for (final c in stand.worn) c.id},
      part: _part,
      onPart: (part) => setState(() => _part = part),
      onOpen: _openCloth,
    );
    void add() => setState(() => _adding = true);
    final plus = Icon(Icons.add_rounded, size: iconSize(context));
    const word = Text('Sache', semanticsLabel: 'Sache eintragen');
    return [
      if (stand.clothes.isEmpty) _set(const SoftNote(wardrobeEmpty)),
      // die erste Zeile ist der Filter
      ...rows.take(1),
      _set(
        key: const ValueKey('neu'),
        padding: const EdgeInsets.only(bottom: 10),
        _adding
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
                child: stand.clothes.isEmpty
                    ? FilledButton.icon(onPressed: add, icon: plus, label: word)
                    : OutlinedButton.icon(onPressed: add, icon: plus, label: word),
              ),
      ),
      if (shots.isNotEmpty)
        _set(
          key: const ValueKey('fotografiert'),
          NewShots(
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
        ),
      ...rows.skip(1),
    ];
  }
}
