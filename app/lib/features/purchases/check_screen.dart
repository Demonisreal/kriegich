import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/receipt_photos.dart';
import '../../data/receipts.dart';
import '../../src/rust/api/receipt.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/money.dart' show Done;
import '../money/same_question.dart';
import '../history/form_sheet.dart' show SaveScope;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../shell/suggestions.dart';
import 'purchases.dart';
import 'receipt_parts.dart';
import 'receipt_screen.dart';
import 'receipt_sheets.dart';
import 'shot_editor.dart' show openShot;

Future<void> openCheck(BuildContext context, AppDb db, String draftId, {DateTime Function() now = DateTime.now}) async {
  final done = await Navigator.push(
    context,
    MaterialPageRoute<Done>(
      builder: (_) => CheckScreen(db: db, draftId: draftId, now: now),
    ),
  );
  if (done != null && context.mounted) showUndo(context, done);
}

class CheckScreen extends StatefulWidget {
  const CheckScreen({super.key, required this.db, required this.draftId, this.now = DateTime.now});

  final AppDb db;
  final String draftId;
  final DateTime Function() now;

  @override
  State<CheckScreen> createState() => _CheckScreenState();
}

class _CheckScreenState extends State<CheckScreen> {
  CheckPage? _page;
  // was offen war, bleibt an seinem Platz, sonst rückt beim Tippen alles nach
  final _asked = <String>{};
  bool _failed = false;
  bool _busy = false;
  bool _keep = false;
  int? _same;
  int _loads = 0;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.receiptChanges.listen((_) => _load());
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
      final page = await db.checkPage(widget.draftId);
      if (!mounted || mine != _loads) return;
      setState(() {
        // die Antwort galt für andere Zahlungen
        if (!setEquals(_paidThere(_page), _paidThere(page))) _same = null;
        _page = page;
        _failed = false;
        _asked.addAll([
          for (final l in _goods(page))
            if (_open(l)) l.key,
        ]);
      });
    } catch (e) {
      logCause('Bon nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Set<String> _paidThere(CheckPage? page) => {...?page?.there.map((paid) => paid.spend.id)};

  Iterable<CheckLine> _goods(CheckPage page) => page.lines.where((l) => l.line.kind == LineKind.goods);

  bool _open(CheckLine l) => l.name == null && !(l.pick?.skip ?? l.match == MatchKind.skip);

  Future<void> _pick(CheckLine l, Pick? pick) async {
    try {
      await db.pickLine(widget.draftId, l.key, pick);
    } catch (e) {
      logCause('Bonzeile nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _other(CheckPage page, CheckLine l) async {
    final done = await showPickSheet(
      context,
      PickSheet(
        raw: lineName(l.line.raw, l.line.cents),
        cents: l.line.cents,
        groceries: page.groceries,
        ideas: l.ideas,
        name: l.name ?? (l.ideas.isEmpty ? l.line.guess ?? '' : ''),
        household: l.pick?.household ?? l.line.household,
        write: (pick) async {
          final undo = await db.pickLine(widget.draftId, l.key, pick);
          return (text: pick.skip ? 'Wird nicht gemerkt.' : 'Zugeordnet: ${_nameOf(page, pick)}', undo: undo);
        },
        drop: () => _dropped(l),
      ),
    );
    if (done != null && mounted) showUndo(context, done);
  }

  Future<Done> _dropped(CheckLine l) async =>
      (text: 'Zeile gelöscht.', undo: await db.dropDraftLine(widget.draftId, l));

  Future<void> _drop(CheckLine l) async {
    if (_busy) return;
    _busy = true;
    try {
      final done = await _dropped(l);
      if (mounted) showUndo(context, done);
      await _load();
    } catch (e) {
      logCause('Bonzeile nicht gelöscht', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  String _nameOf(CheckPage page, Pick pick) =>
      pick.name ?? page.groceries.where((g) => g.id == pick.id).firstOrNull?.name ?? '';

  Future<void> _fix(CheckPage page) async {
    final done = await showFixSheet(
      context,
      FixSheet(
        shop: page.shop,
        day: page.day.day,
        cents: page.totalCents,
        last: DateTime.parse(page.taken),
        write: (fix) async => (text: 'Bon geändert.', undo: await db.fixDraft(widget.draftId, fix)),
      ),
    );
    if (done != null && mounted) showUndo(context, done);
  }

  Future<void> _finish(Future<Done> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    // der Entwurf ist danach weg, ein Neuladen fände nichts mehr
    _changes.pause();
    try {
      final done = await write();
      if (mounted) closeRoute(context, done);
    } catch (e) {
      logCause('Bon nicht eingetragen', e);
      if (!mounted) return;
      _changes.resume();
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  void _enter(CheckPage page) => _finish(() async {
    final (id: _, :undo) = await db.enterReceipt(
      widget.draftId,
      keep: _keep,
      replaces: _same == 0 ? _paidThere(page) : const {},
    );
    return (text: 'Eingetragen: ${receiptText(page.shop, page.totalCents!)}', undo: undo);
  });

  void _discard() => _finish(() async => (text: 'Bon verworfen.', undo: await db.deleteDraft(widget.draftId)));

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final page = _page;
    return SaveScope(
      busy: _busy,
      changed: false,
      onLeave: () {},
      child: Scaffold(
        appBar: AppBar(title: const Text('Bon prüfen')),
        body: page == null
            ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null)
            : ListView(padding: const EdgeInsets.only(bottom: 24) + sides, children: _parts(page)),
        bottomNavigationBar: page == null ? null : _foot(page, sides),
      ),
    );
  }

  List<Widget> _parts(CheckPage page) {
    final soft = Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final today = calendarDay(widget.now());
    final goods = _goods(page).toList();
    final asked = [
      for (final l in goods)
        if (_asked.contains(l.key)) l,
    ];
    final known = [
      for (final l in goods)
        if (!_asked.contains(l.key)) l,
    ];
    final open = goods.where(_open).length;
    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Text(text, style: soft),
    );
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        child: ReceiptHeader(
          shop: page.shop,
          day: page.day.day,
          timeMin: page.timeMin,
          cents: page.totalCents,
          today: today,
          onChange: () => _fix(page),
        ),
      ),
      if (page.shots.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, shot) in page.shots.indexed)
                OutlinedButton.icon(
                  onPressed: () => openShot(context, db.shotFile(shot.id).readAsBytes()),
                  icon: Icon(Icons.zoom_in_rounded, size: iconSize(context)),
                  label: Text(page.shots.length == 1 ? 'Foto ansehen' : 'Foto ${i + 1} ansehen'),
                ),
            ],
          ),
        ),
      if (!page.day.printed) note('Auf dem Bon war kein Tag zu lesen. Genommen ist der Tag vom Foto.'),
      if (page.dropped > 0)
        note(
          page.dropped == 1
              ? '1 Zeile nicht übernommen, sah nach einem Medikament aus.'
              : '${page.dropped} Zeilen nicht übernommen, sahen nach Medikamenten aus.',
        ),
      if (page.paid case Expense(:final day, :final cents))
        note(
          'Am ${nearDay(day, today)} steht schon eine Ausgabe über ${euros(cents)} unter „Geld“. '
          'Ist das derselbe Einkauf, lösch sie dort, sonst zählt er doppelt.',
        ),
      if (page.there.isNotEmpty && !(page.twin?.sure ?? false))
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Question(
            thereText(page.there, today),
            answers: sameAnswers,
            picked: _same,
            onPick: (i) => setState(() => _same = i),
          ),
        ),
      if (page.twin case final twin?) _twin(twin, today),
      if (goods.isNotEmpty)
        note(switch (goods.length) {
          1 when open == 0 => 'Erkannt.',
          final n when open == 0 => 'Alle $n erkannt.',
          final n => '${n - open} von $n erkannt.',
        }),
      const SizedBox(height: 16),
      for (final l in asked) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _question(page, l)),
      if (known.isNotEmpty)
        ExpansionTile(
          key: const ValueKey('erkannt'),
          shape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 20),
          initiallyExpanded: known.any((l) => l.line.check),
          title: Text('${known.length} erkannt', style: cardTitle(context)),
          children: [
            for (final l in known)
              AmountRow(
                title: lineName(l.line.raw, l.line.cents),
                meta: [l.name ?? 'Nicht gemerkt', if (l.line.check) _checkText].join(' · '),
                cents: l.line.cents,
                onTap: () => _other(page, l),
              ),
          ],
        ),
      ...sideSums([for (final l in page.lines) (l.line.kind, l.line.cents)]),
      if (page.shots.isNotEmpty && !(page.twin?.sure ?? false))
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: AreaRow(
            name: page.shots.length == 1 ? 'Foto aufheben' : 'Fotos aufheben',
            off: 'Zum Beispiel für die Garantie. Ungeschwärzt und nur auf diesem Handy.',
            on: _keep,
            onChanged: (on) => setState(() => _keep = on),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 20, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : _discard,
            icon: Icon(Icons.close_rounded, size: iconSize(context)),
            label: const Text('Bon verwerfen'),
          ),
        ),
      ),
    ];
  }

  Widget _question(CheckPage page, CheckLine l) {
    final skipped = l.pick?.skip ?? l.match == MatchKind.skip;
    final guess = l.line.guess;
    final raw = lineName(l.line.raw, l.line.cents);
    final named = l.name;
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AmountRow(title: raw, meta: l.line.check ? _checkText : '', cents: l.line.cents, padding: EdgeInsets.zero),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final g in l.ideas)
                PickChip(
                  g.name,
                  spoken: '$raw: ${g.name}',
                  selected: named == g.name,
                  onSelected: (on) => _pick(l, on ? pickKnown(g) : null),
                ),
              if (named != null && !l.ideas.any((g) => g.name == named))
                PickChip(named, spoken: '$raw: $named', selected: true, onSelected: (_) => _pick(l, null))
              else if (named == null && l.ideas.isEmpty && guess != null)
                PickChip(
                  guess,
                  spoken: '$raw: $guess',
                  selected: false,
                  onSelected: (_) => _pick(l, pickNew(guess, household: l.line.household)),
                ),
              MarkedChip(
                Icons.edit_rounded,
                'Anderes',
                spoken: '$raw ist etwas anderes',
                onPressed: () => _other(page, l),
              ),
              PickChip(
                'Nicht merken',
                mark: Icons.close_rounded,
                spoken: '$raw nicht merken',
                selected: skipped,
                onSelected: (on) => _pick(l, on ? skipLine : null),
              ),
              MarkedChip(
                Icons.visibility_off_rounded,
                'Medikament',
                spoken: '$raw ist ein Medikament',
                onPressed: () => _drop(l),
              ),
            ],
          ),
          if (skipped) ...[
            const SizedBox(height: 8),
            Text(
              'Der Text bleibt auf dem Bon.',
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
            ),
          ],
        ],
      ),
    );
  }

  Widget _twin(Twin twin, String today) {
    final Receipt(:day, :totalCents) = twin.receipt;
    final when = nearDay(day, today);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              twin.sure
                  ? 'Den Bon vom $when über ${euros(totalCents)} hast du schon eingetragen.'
                  : 'Vom $when gibt es schon einen Bon über ${euros(totalCents)}. Ist es derselbe?',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => openReceipt(context, db, twin.receipt.id, now: widget.now),
            icon: Icon(Icons.receipt_long_rounded, size: iconSize(context)),
            label: const Text('Ansehen'),
          ),
        ],
      ),
    );
  }

  Widget _foot(CheckPage page, EdgeInsets sides) {
    final total = page.totalCents;
    final missing = total == null ? 0 : missingCents([for (final l in page.lines) l.line.cents], total);
    final twin = page.twin;
    final (icon, word, act) = switch (total) {
      null => (Icons.edit_rounded, 'Summe eintragen', () => _fix(page)),
      _ when twin != null && twin.sure => (Icons.close_rounded, 'Verwerfen', _discard),
      _ => (Icons.check_rounded, twin == null ? 'Eintragen' : 'Trotzdem eintragen', () => _enter(page)),
    };
    return SafeArea(
      left: false,
      right: false,
      minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Padding(
        padding: sides,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (missing != 0) ...[
              Text(
                [
                  missing > 0 ? 'Es fehlen ${euros(missing)} zur Summe.' : '${euros(-missing)} zu viel.',
                  if (page.shots.any((s) => s.bars.isNotEmpty)) 'Du hast etwas geschwärzt, das kann der Grund sein.',
                ].join(' '),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 8),
            ],
            FilledButton.icon(
              onPressed: _busy ? null : act,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(icon, size: iconSize(context)),
              label: Text(word),
            ),
          ],
        ),
      ),
    );
  }
}

const _checkText = 'Menge unsicher, daraus lernt Kriegich keinen Preis.';
