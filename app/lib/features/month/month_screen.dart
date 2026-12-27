import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/month.dart';
import '../../src/rust/api/booklet.dart';
import '../../theme.dart';
import '../../walk/walk.dart';
import '../map/map_painter.dart' show WayLines;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show monthNames;
import 'caption_sheet.dart';
import 'earlier_months.dart';
import 'outside.dart';

const monthHeading = 'Dein Monat';
const monthOff = 'Aus heißt: kein Heft, keine Zeile in Heute. Deine Fotos bleiben gespeichert.';

const _parts = {
  BookPart.photos: 'Fotos',
  BookPart.cooked: 'Gekocht',
  BookPart.out: 'Unternommen',
  BookPart.done: 'Geschafft',
  BookPart.outside: 'Draußen',
  BookPart.watched: 'Gesehen',
  BookPart.learned: 'Neu gelernt',
};

String monthName(String month) => monthNames[int.parse(month.substring(5, 7)) - 1];

// für die Kachel unter „Mehr“
Future<({String text, bool due})> monthStatus(AppDb db, String day) async {
  if (!(await db.prefs()).monthOn) return (text: 'Aus', due: false);
  final ready = await db.monthReady(day);
  return (text: ready == null ? 'Wird gerade gefüllt' : '${monthName(ready)} liegt bereit', due: false);
}

class MonthScreen extends StatefulWidget {
  const MonthScreen({super.key, required this.db, this.month, this.addPhoto, this.walker});

  final AppDb db;
  // erster Tag; ohne ihn das fertige Heft vom Vormonat, sonst der laufende Monat
  final String? month;
  // legt das Foto unter photos/month ab, null heißt abgebrochen; ohne fehlt „Foto dazu“
  final Future<PickedPhoto?> Function(BuildContext)? addPhoto;
  // für die Straßendatei, ohne ihn zeigt „Draußen“ die Linien
  final Walker? walker;

  @override
  State<MonthScreen> createState() => _MonthScreenState();
}

class _MonthScreenState extends State<MonthScreen> {
  MonthBook? _book;
  var _on = true;
  late String _today;
  var _failed = false;
  var _edit = false;
  var _busy = false;
  var _loads = 0;
  Town? _town;
  WayLines? _drawing;
  var _noDrawing = false;
  // das fertige Heft, einmal gemerkt, damit „Heute“ nicht noch mal darauf hinweist
  String? _seen;
  // bleibt beim selben Heft, auch wenn der Monat darunter wechselt
  late String? _month = widget.month;
  late final StreamSubscription<void> _entries;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _entries = db.entries.listen((_) => _load());
    _changes = db.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _entries.cancel();
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      if (!(await db.prefs()).monthOn) {
        if (mounted && mine == _loads) {
          setState(() {
            _on = false;
            _failed = false;
          });
        }
        return;
      }
      final today = await db.today();
      _month ??= _seen = await db.monthReady(today);
      final month = _month ??= monthOf(today);
      final book = await db.monthBook(month);
      if (!mounted || mine != _loads) return;
      setState(() {
        _on = true;
        _today = today;
        _book = book;
        _failed = false;
      });
      unawaited(_draw(book));
    } catch (e) {
      logCause('Heft nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _book == null);
      return;
    }
    final seen = _seen;
    _seen = null;
    if (seen == null) return;
    try {
      await db.monthSeen(seen);
    } catch (e) {
      logCause('Heft nicht als gesehen gemerkt', e);
    }
  }

  Future<void> _draw(MonthBook book) async {
    final ids = {
      for (final page in book.pages)
        if (page.part_ == BookPart.outside) ...[for (final entry in page.entries) entry.id],
    };
    if (ids.isEmpty) {
      _drawing = null;
      _noDrawing = false;
      return;
    }
    WayLines? lines;
    try {
      _town ??= await readTown(widget.walker);
      lines = WayLines((await monthSketch(await db.monthLines(book.month, ids), _town))!, null);
    } catch (e) {
      logCause('Wege im Heft nicht gezeichnet', e);
    }
    // nicht am Zähler: scheitert ein späteres Laden, zeichnet niemand mehr nach
    if (!mounted || !identical(_book, book)) return;
    setState(() {
      _drawing = lines;
      _noDrawing = lines == null;
    });
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(monthOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _add() async {
    if (_busy) return;
    _busy = true;
    PickedPhoto? picked;
    try {
      picked = await widget.addPhoto!(context);
      if (picked == null) return;
      final month = _book!.month;
      final last = lastDayOf(month);
      final today = await db.today();
      final taken = picked.taken;
      // außerhalb des gezeigten Monats oder mit verstellter Uhr aufgenommen zählt der Tag nicht
      final day = taken != null && monthOf(taken) == month && taken.compareTo(today) <= 0
          ? taken
          : today.compareTo(last) < 0
          ? today
          : last;
      final undo = await db.addMonthPhoto(day, picked.path);
      if (mounted) snack(context, 'Das Foto ist im Heft.', undo: undo);
    } catch (e) {
      logCause('Monatsfoto nicht gespeichert', e);
      if (picked != null) await _forget(picked.path);
      if (!mounted) return;
      snack(context, switch (e) {
        PlatformException(code: 'unreadable') => 'Dieses Bild lässt sich nicht öffnen. Nimm ein anderes.',
        PlatformException(code: 'notSaved') =>
          'Das Foto ließ sich nicht speichern. Vielleicht ist kein Platz mehr frei.',
        _ => 'Das Foto ließ sich nicht speichern. Versuch es noch mal.',
      });
    } finally {
      _busy = false;
    }
  }

  // ohne Eintrag räumt die Datei sonst niemand weg
  Future<void> _forget(String path) async {
    try {
      await File('${db.dir!.path}/$path').delete();
    } catch (e) {
      logCause('Monatsfoto nicht weggeräumt', e);
    }
  }

  Future<void> _leaveOut(BookPart part, List<BookEntry> entries) async {
    if (_busy) return;
    _busy = true;
    try {
      final undo = part == BookPart.photos
          ? await db.dropMonthPhoto(entries.single.id)
          : await db.skipEachInMonth(_book!.month, [for (final entry in entries) '${part.name}:${entry.id}']);
      if (mounted) {
        snack(context, switch (part) {
          BookPart.photos => 'Foto weggelassen.',
          BookPart.outside => 'Zeichnung weggelassen.',
          _ => 'Weggelassen: ${entries.single.title}',
        }, undo: undo);
      }
    } catch (e) {
      logCause('Nicht weggelassen', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _caption(MonthPhoto photo) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => CaptionSheet(db: db, photo: photo),
  );

  @override
  Widget build(BuildContext context) {
    final book = _on ? _book : null;
    final running = book != null && book.month == monthOf(_today);
    return SectionPage(
      title: book == null ? monthHeading : 'Dein ${monthName(book.month)}',
      photo: 'monat',
      line: !_on
          ? 'Aus'
          : book == null
          ? null
          : running
          ? 'Wird gerade gefüllt'
          : book.month.substring(0, 4),
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (!_on) AreaRow(name: monthHeading, off: monthOff, on: false, onChanged: _switch),
        if (book != null) ...[
          if (book.pages.isEmpty)
            SoftNote(
              running
                  ? 'Hier sammelt sich, was schön war. Du musst nichts dafür tun.'
                  : 'Ein ruhiger Monat. Nicht jeder füllt ein Heft, und das ist in Ordnung.'
                        '${widget.addPhoto == null ? '' : ' Wenn du magst, leg ein Foto dazu.'}',
            ),
          for (final page in book.pages)
            if (page.part_ == BookPart.photos)
              // jedes für sich, sonst liegen alle Fotos des Monats auf einmal im Speicher
              for (final (i, entry) in page.entries.indexed)
                if (i == 0)
                  SectionCard(
                    key: ValueKey(entry.id),
                    heading: _parts[page.part_]!,
                    children: [_photo(context, book.photos[entry.id]!, entry)],
                  )
                else
                  Panel(
                    key: ValueKey(entry.id),
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                    child: _photo(context, book.photos[entry.id]!, entry),
                  )
            else if (page.part_ == BookPart.outside)
              SectionCard(
                key: ValueKey(page.part_),
                heading: _parts[page.part_]!,
                children: [
                  if (_noDrawing)
                    Text('Die Zeichnung lässt sich gerade nicht zeigen.', style: Theme.of(context).textTheme.bodyLarge)
                  else
                    OutsideDrawing(_drawing),
                  if (_edit)
                    Align(alignment: Alignment.centerLeft, child: _flush(_drop(page.part_, page.entries, 'Zeichnung'))),
                ],
              )
            else
              SectionCard(
                key: ValueKey(page.part_),
                heading: _parts[page.part_]!,
                children: [for (final entry in page.entries) _line(page, entry)],
              ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.addPhoto != null)
                  OutlinedButton.icon(
                    onPressed: _add,
                    icon: Icon(Icons.add_a_photo_outlined, size: iconSize(context)),
                    label: const Text('Foto dazu'),
                  ),
                if (book.month == monthBefore(_today) && int.parse(_today.substring(8)) <= 7)
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => MonthScreen(
                          db: db,
                          month: monthOf(_today),
                          addPhoto: widget.addPhoto,
                          walker: widget.walker,
                        ),
                      ),
                    ),
                    icon: Icon(Icons.menu_book_rounded, size: iconSize(context)),
                    label: Text('${monthName(_today)} ansehen'),
                  ),
                if (book.pages.isNotEmpty || _edit)
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _edit = !_edit),
                    icon: Icon(_edit ? Icons.check_rounded : Icons.edit_rounded, size: iconSize(context)),
                    label: Text(_edit ? 'Fertig' : 'Bearbeiten'),
                  ),
                if (widget.month == null)
                  TextButton.icon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => EarlierMonths(db: db, addPhoto: widget.addPhoto, walker: widget.walker),
                      ),
                    ),
                    icon: Icon(Icons.history_rounded, size: iconSize(context)),
                    label: const Text('Frühere Hefte'),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _drop(BookPart part, List<BookEntry> entries, String name) => TextButton.icon(
    onPressed: () => _leaveOut(part, entries),
    icon: Icon(Icons.remove_circle_outline_rounded, size: iconSize(context)),
    label: Text('Weglassen', semanticsLabel: 'Weglassen: $name'),
  );

  // das Symbol bündig mit der Zeile darüber, bei großer Schrift ist der Innenabstand kleiner
  Widget _flush(Widget buttons) =>
      Transform.translate(offset: Offset(roomForSymbol(context) ? -12 : -8, 0), child: buttons);

  Widget _line(BookPage page, BookEntry entry) {
    final title = Text(entry.title, style: Theme.of(context).textTheme.bodyLarge);
    if (!_edit) return title;
    final drop = _drop(page.part_, [entry], entry.title);
    return roomForSymbol(context)
        ? Row(
            children: [
              Expanded(child: title),
              const SizedBox(width: 8),
              drop,
            ],
          )
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [title, _flush(drop)]);
  }

  Widget _photo(BuildContext context, MonthPhoto photo, BookEntry entry) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final gone = Container(
      color: p.ground,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      child: Row(
        children: [
          Icon(Icons.image_not_supported_outlined, size: iconSize(context), color: p.inkSoft),
          const SizedBox(width: 10),
          Expanded(child: Text('Das Foto ist nicht mehr da.', style: type.bodyLarge)),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: cardRadius,
          child: switch (db.dir) {
            null => gone,
            final base => Image.file(
              File('${base.path}/${photo.path}'),
              width: double.infinity,
              fit: BoxFit.fitWidth,
              semanticLabel: 'Foto',
              cacheWidth: (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context)).round(),
              // ohne Platz bis zum Laden wären alle Zeilen erst flach und damit alle Fotos auf einmal dran
              frameBuilder: (_, shot, frame, _) => frame == null
                  ? AspectRatio(
                      aspectRatio: 4 / 3,
                      child: ColoredBox(color: p.ground),
                    )
                  : shot,
              errorBuilder: (_, _, _) => gone,
            ),
          },
        ),
        if (photo.caption.isNotEmpty) ...[const SizedBox(height: 8), Text(photo.caption, style: type.bodyLarge)],
        if (_edit)
          _flush(
            Wrap(
              spacing: 4,
              children: [
                TextButton.icon(
                  onPressed: () => _caption(photo),
                  icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                  label: Text(photo.caption.isEmpty ? 'Satz dazu' : 'Satz ändern'),
                ),
                _drop(BookPart.photos, [entry], entry.title.isEmpty ? 'Foto' : entry.title),
              ],
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}
