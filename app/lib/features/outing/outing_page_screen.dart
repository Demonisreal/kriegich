import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show Undo;
import '../../data/month.dart';
import '../../data/outing_pages.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../ideas/ideas.dart' show ideaLiked;
import '../money/amounts.dart' show euros;
import '../money/money.dart' show showDone;
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show dateLabel;
import '../today/track.dart' show TapPause;
import '../trips/jam_lines.dart' show WordButton;
import 'cost_sheet.dart';
import 'outing.dart';
import 'outing_after.dart';
import 'outing_parts.dart' show softText;
import 'outing_photos.dart';

// die Seite zu einem gewesenen Ausflug; jeder Tipp ist sofort gespeichert
class OutingPageScreen extends StatefulWidget {
  const OutingPageScreen({
    super.key,
    required this.db,
    required this.id,
    this.writing = false,
    this.pick = pickOutingPhotos,
    this.now = DateTime.now,
  });

  final AppDb db;
  final String id;
  // gleich mit den Fragen, sonst die fertige Seite
  final bool writing;
  final PickPhotos pick;
  final DateTime Function() now;

  @override
  State<OutingPageScreen> createState() => _OutingPageScreenState();
}

class _OutingPageScreenState extends State<OutingPageScreen> {
  OutingPage? _page;
  late var _writing = widget.writing;
  var _failed = false;
  var _picking = false;
  var _paying = false;
  var _loads = 0;
  final _taps = TapPause();
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.outingPageChanges.listen((_) => _load());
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
      final page = await db.outingPage(widget.id);
      if (!mounted || mine != _loads) return;
      if (page == null) return closeRoute(context);
      setState(() {
        _page = page;
        _failed = false;
      });
    } catch (e) {
      logCause('Seite zum Ausflug nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _page == null);
    }
  }

  // true: gespeichert
  Future<bool> _write(Future<Undo> Function() change, String text) async {
    try {
      final undo = await change();
      if (mounted) snack(context, text, undo: undo);
      return true;
    } catch (e) {
      logCause('Seite zum Ausflug nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
      return false;
    }
  }

  // noch mal auf dieselbe Antwort nimmt sie weg
  void _rate(int liked, bool on) => _write(
    () => db.writeOutingPage(widget.id, liked: Value(on ? liked : null)),
    on ? 'Gemerkt: ${ideaLiked[liked]}' : 'Ohne Bewertung.',
  );

  Future<bool> _say(String words) => _write(
    () => db.writeOutingPage(widget.id, words: Value(words)),
    words.isEmpty ? 'Ohne Satz.' : 'Der Satz steht da.',
  );

  Future<void> _addPhotos() async {
    if (_picking) return;
    setState(() => _picking = true);
    var fresh = const <String>[];
    try {
      final picked = await widget.pick(db);
      if (picked == null) return;
      fresh = picked.paths;
      final (:taken, :undo) = await db.addOutingPhotos(widget.id, picked.paths);
      final left = [...picked.paths.where((path) => !taken.contains(path))];
      fresh = const [];
      await forgetPhotos(db, left);
      if (mounted) snack(context, _added(taken.length, picked.lost, left.length), undo: taken.isEmpty ? null : undo);
    } catch (e) {
      logCause('Ausflugsfotos nicht gespeichert', e);
      await forgetPhotos(db, fresh);
      if (!mounted) return;
      snack(context, switch (e) {
        PlatformException(code: 'notSaved') =>
          'Die Fotos ließen sich nicht speichern. Vielleicht ist kein Platz mehr frei.',
        _ => 'Die Fotos ließen sich nicht speichern. Versuch es noch mal.',
      });
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  static String _added(int taken, int lost, int left) => [
    switch (taken) {
      0 => 'Kein Foto dazugekommen.',
      1 => '1 Foto ist dabei.',
      _ => '$taken Fotos sind dabei.',
    },
    if (lost > 0) lost == 1 ? 'Eins ließ sich nicht öffnen.' : '$lost ließen sich nicht öffnen.',
    if (left > 0) 'Mehr als $outingPhotosMost passen nicht dazu.',
  ].join(' ');

  Future<void> _drop(MonthPhoto photo) async {
    if (_taps.blocks(photo.id)) return;
    if (!await _write(() => db.dropMonthPhoto(photo.id), 'Foto weggelassen, auch aus dem Heft.')) _taps.free(photo.id);
  }

  Future<void> _ownWords() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _WordsSheet(words: _page!.outing.words, onSave: _say),
  );

  Future<void> _pay() async {
    if (_paying) return;
    _paying = true;
    final done = await showCostSheet(context, db, page: _page!, now: widget.now());
    _paying = false;
    if (done != null && mounted) showDone(context, done);
  }

  Future<void> _unpay(OutingPage page) async {
    if (_taps.blocks('kosten')) return;
    final stays = page.moneyOn && page.cost!.there && page.outing.spendId != page.outing.id;
    final text = stays ? 'Hier gelöscht. In „Geld“ bleibt die Zahlung.' : 'Betrag gelöscht.';
    if (!await _write(() => db.unpayOuting(widget.id), text)) _taps.free('kosten');
  }

  // auch ohne eine einzige Angabe ist es danach eine Seite
  Future<void> _finish() async {
    try {
      if (_page!.outing.wentAt == null) await db.writeOutingPage(widget.id);
      if (mounted) setState(() => _writing = false);
    } catch (e) {
      logCause('Seite zum Ausflug nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final sides = sideInset(context);
    return Scaffold(
      appBar: AppBar(title: const Text(outingHeading)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sides,
        children: [
          if (page == null && _failed) LoadFailed(onRetry: _load),
          if (page != null) ...[
            _head(page.outing),
            if (_writing) ...[_rating(page), _photos(page), _words(page), _cost(page)] else ..._finished(page),
          ],
        ],
      ),
      bottomNavigationBar: page == null || !_writing
          ? null
          : SafeArea(
              left: false,
              right: false,
              minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Padding(
                padding: sides,
                child: FilledButton.icon(
                  onPressed: _picking ? null : _finish,
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: const Text('Fertig'),
                ),
              ),
            ),
    );
  }

  Widget _head(OutingRow o) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(o.title, style: Theme.of(context).textTheme.headlineSmall)),
        const SizedBox(height: 4),
        Text(
          '${dateLabel(o.day)} ${o.day.substring(0, 4)}',
          style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
        ),
      ],
    ),
  );

  Widget _rating(OutingPage page) => SectionCard(
    heading: 'Wie war es?',
    children: [
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final MapEntry(key: liked, value: word) in ideaLiked.entries)
            PickChip(word, selected: page.liked == liked, onSelected: (on) => _rate(liked, on)),
        ],
      ),
    ],
  );

  Widget _photos(OutingPage page) {
    final type = Theme.of(context).textTheme;
    final full = page.photos.length >= outingPhotosMost;
    return SectionCard(
      heading: 'Fotos dazu',
      children: [
        Text(
          full
              ? 'Mehr als $outingPhotosMost Fotos passen nicht auf die Seite.'
              : 'Sie stehen dann auch in deinem Monatsheft. Höchstens $outingPhotosMost.',
          style: softText(context),
        ),
        if (page.photos.isNotEmpty)
          LayoutBuilder(
            builder: (context, room) {
              final wide = roomForSymbol(context) ? (room.maxWidth - 8) / 2 : room.maxWidth;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (i, photo) in page.photos.indexed)
                    SizedBox(
                      key: ValueKey(photo.id),
                      width: wide,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _Shot(
                            db: db,
                            photo: photo,
                            name: 'Foto ${i + 1}',
                            width: wide,
                            back: Palette.of(context).ground,
                          ),
                          WordButton(
                            Icons.remove_circle_outline_rounded,
                            'Weglassen',
                            () => _drop(photo),
                            spoken: 'Foto ${i + 1} weglassen',
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        if (_picking)
          Semantics(liveRegion: true, child: Text('Ich lege die Fotos dazu …', style: type.bodyLarge))
        else if (!full)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _addPhotos,
              icon: Icon(Icons.add_photo_alternate_outlined, size: iconSize(context)),
              label: Text(page.photos.isEmpty ? 'Fotos aussuchen' : 'Noch mehr Fotos'),
            ),
          ),
      ],
    );
  }

  Widget _words(OutingPage page) {
    final said = page.outing.words;
    final own = said.isNotEmpty && !outingWords.contains(said);
    return SectionCard(
      heading: 'Ein Satz',
      children: [
        if (own) Text(said, style: Theme.of(context).textTheme.bodyLarge),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final words in outingWords)
              PickChip(words, selected: said == words, onSelected: (on) => _say(on ? words : '')),
            MarkedChip(Icons.edit_rounded, own ? 'Satz ändern' : 'Eigener Satz', onPressed: _ownWords),
          ],
        ),
      ],
    );
  }

  Widget _cost(OutingPage page) {
    final cost = page.cost, cents = cost?.cents;
    return SectionCard(
      heading: 'Hat es etwas gekostet?',
      children: [
        if (cost == null)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _pay,
              icon: Icon(Icons.euro_rounded, size: iconSize(context)),
              label: const Text('Betrag eintragen'),
            ),
          )
        else ...[
          Text(cents == null ? 'Der Betrag fehlt hier.' : euros(cents), style: Theme.of(context).textTheme.bodyLarge),
          if (page.moneyOn)
            Text(cost.there ? 'Steht in „Geld“.' : 'In „Geld“ steht es nicht mehr.', style: softText(context)),
          Wrap(
            spacing: 4,
            children: [
              WordButton(Icons.edit_rounded, 'Betrag ändern', _pay),
              WordButton(Icons.delete_outline_rounded, 'Betrag löschen', () => _unpay(page)),
            ],
          ),
        ],
      ],
    );
  }

  List<Widget> _finished(OutingPage page) => [
    for (final (r, row) in photoRows(page.photos, pairs: roomForSymbol(context)).indexed)
      Padding(
        key: ValueKey(row.first.id),
        padding: const EdgeInsets.only(bottom: 8),
        child: LayoutBuilder(
          builder: (context, room) {
            final wide = (room.maxWidth - 8 * (row.length - 1)) / row.length;
            return Row(
              spacing: 8,
              children: [
                for (final photo in row)
                  _Shot(
                    db: db,
                    photo: photo,
                    name: 'Foto ${page.photos.indexOf(photo) + 1} von ${page.photos.length}',
                    width: wide,
                    // das erste ganz, die anderen in einer Reihe gleich hoch
                    shape: r == 0
                        ? null
                        : row.length == 2
                        ? 1
                        : 3 / 2,
                  ),
              ],
            );
          },
        ),
      ),
    if (page.outing.words.isNotEmpty)
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
        child: Text(page.outing.words, style: Theme.of(context).textTheme.titleLarge),
      ),
    Align(
      alignment: Alignment.centerLeft,
      child: WordButton(
        Icons.edit_rounded,
        'Ändern',
        () => setState(() => _writing = true),
        spoken: 'Seite zu ${page.outing.title} ändern',
      ),
    ),
  ];
}

class _Shot extends StatelessWidget {
  const _Shot({
    required this.db,
    required this.photo,
    required this.name,
    required this.width,
    this.shape = 4 / 3,
    this.back,
  });

  final AppDb db;
  final MonthPhoto photo;
  final String name;
  final double width;
  // Breite durch Höhe, null zeigt das ganze Foto
  final double? shape;
  // Fläche, solange kein Foto da ist; auf einer Karte wäre das übliche Grau unsichtbar
  final Color? back;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final gone = Container(
      width: width,
      color: back ?? p.chip,
      padding: const EdgeInsets.all(16),
      child: Text('Das Foto ist nicht mehr da.', style: Theme.of(context).textTheme.bodyLarge),
    );
    return ClipRRect(
      borderRadius: cardRadius,
      child: switch (db.dir) {
        null => gone,
        final base => Image.file(
          File('${base.path}/${photo.path}'),
          width: width,
          height: shape == null ? null : width / shape!,
          fit: shape == null ? BoxFit.fitWidth : BoxFit.cover,
          semanticLabel: photo.caption.isEmpty ? name : '$name, ${photo.caption}',
          // Hochformat deckt eine breite Fläche erst mit der vollen Breite
          cacheWidth: (width * MediaQuery.devicePixelRatioOf(context)).round(),
          // bis zum Laden schon so hoch, sonst springt die Seite
          frameBuilder: (_, shot, frame, _) => frame == null
              ? ColoredBox(
                  color: back ?? p.chip,
                  child: SizedBox(width: width, height: width / (shape ?? 4 / 3)),
                )
              : shot,
          errorBuilder: (_, _, _) => gone,
        ),
      },
    );
  }
}

class _WordsSheet extends StatefulWidget {
  const _WordsSheet({required this.words, required this.onSave});

  final String words;
  final Future<bool> Function(String words) onSave;

  @override
  State<_WordsSheet> createState() => _WordsSheetState();
}

class _WordsSheetState extends State<_WordsSheet> {
  late final _text = TextEditingController(text: widget.words);
  var _busy = false;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final kept = await widget.onSave(_text.text.trim());
    if (!mounted) return;
    if (kept) return closeRoute(context);
    setState(() {
      _busy = false;
      _failed = true;
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _text.text.trim() != widget.words,
    busy: _busy,
    failed: _failed,
    foot: FilledButton.icon(
      onPressed: _busy ? null : _save,
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      icon: Icon(Icons.check_rounded, size: iconSize(context)),
      label: const Text('Speichern'),
    ),
    children: [
      Semantics(header: true, child: Text('Ein Satz zum Ausflug', style: Theme.of(context).textTheme.headlineSmall)),
      const SizedBox(height: 16),
      Semantics(
        label: 'Satz zum Ausflug',
        child: TextField(
          controller: _text,
          autofocus: true,
          maxLength: 200,
          maxLines: null,
          keyboardType: TextInputType.text,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Eigener Satz', counterText: ''),
        ),
      ),
    ],
  );
}
