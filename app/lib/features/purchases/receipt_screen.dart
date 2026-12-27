import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/receipt_photos.dart';
import '../../data/receipts.dart';
import '../../src/rust/api/receipt.dart' show LineKind;
import '../../theme.dart';
import '../money/money.dart' show Done;
import '../history/form_sheet.dart' show SaveScope;
import '../shell/section_card.dart';
import 'purchases.dart';
import 'receipt_parts.dart';
import 'receipt_sheets.dart';
import 'shot_editor.dart' show openShot;

Future<void> openReceipt(BuildContext context, AppDb db, String id, {DateTime Function() now = DateTime.now}) async {
  final done = await Navigator.push(
    context,
    MaterialPageRoute<Done>(
      builder: (_) => ReceiptScreen(db: db, id: id, now: now),
    ),
  );
  if (done != null && context.mounted) showUndo(context, done);
}

class ReceiptScreen extends StatefulWidget {
  const ReceiptScreen({super.key, required this.db, required this.id, this.now = DateTime.now});

  final AppDb db;
  final String id;
  final DateTime Function() now;

  @override
  State<ReceiptScreen> createState() => _ReceiptScreenState();
}

class _ReceiptScreenState extends State<ReceiptScreen> {
  ReceiptPage? _page;
  bool _gone = false;
  bool _failed = false;
  bool _busy = false;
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
      final page = await db.receiptPage(widget.id);
      if (!mounted || mine != _loads) return;
      setState(() {
        _page = page;
        _gone = page == null;
        _failed = false;
      });
    } catch (e) {
      logCause('Bon nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _assign(ReceiptPage page, ReceiptLine l, String? name) async {
    final done = await showPickSheet(
      context,
      PickSheet(
        raw: lineName(l.raw, l.cents),
        cents: l.cents,
        groceries: page.groceries,
        name: name ?? '',
        write: (pick) async => (text: 'Zuordnung geändert.', undo: await db.assignLine(l, pick)),
        drop: () async => (text: 'Zeile gelöscht.', undo: await db.dropLine(l)),
      ),
    );
    if (done != null && mounted) showUndo(context, done);
  }

  Future<void> _fix(Receipt r) async {
    final done = await showFixSheet(
      context,
      FixSheet(
        shop: r.shop,
        day: r.day,
        cents: r.totalCents,
        last: widget.now(),
        write: (fix) async => (text: 'Bon geändert.', undo: await db.fixReceipt(r, fix)),
      ),
    );
    if (done != null && mounted) showUndo(context, done);
  }

  Future<void> _delete(Receipt r) async {
    if (_busy) return;
    setState(() => _busy = true);
    _changes.pause();
    try {
      final undo = await db.deleteReceipt(r.id);
      if (mounted) closeRoute(context, (text: 'Gelöscht: ${receiptText(r.shop, r.totalCents)}', undo: undo));
    } catch (e) {
      logCause('Bon nicht gelöscht', e);
      if (!mounted) return;
      _changes.resume();
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  Future<void> _dropPhoto(String shot) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final undo = await db.dropKept(widget.id, shot);
      if (mounted) showUndo(context, (text: 'Foto gelöscht.', undo: undo));
    } catch (e) {
      logCause('Foto vom Bon nicht gelöscht', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final page = _page;
    return SaveScope(
      busy: _busy,
      changed: false,
      onLeave: () {},
      child: Scaffold(
        appBar: AppBar(title: const Text('Kassenbon')),
        body: page == null
            ? Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides,
                child: _failed
                    ? LoadFailed(onRetry: _load)
                    : _gone
                    ? const SoftNote('Diesen Bon gibt es nicht mehr.')
                    : null,
              )
            : ListView(
                padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sides,
                children: _parts(page),
              ),
      ),
    );
  }

  List<Widget> _parts(ReceiptPage page) {
    final r = page.receipt;
    final names = {for (final g in page.groceries) g.id: g.name};
    final goods = [
      for (final l in page.lines)
        if (l.kind == LineKind.goods) l,
    ];
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        child: ReceiptHeader(
          shop: r.shop,
          day: r.day,
          timeMin: r.timeMin,
          cents: r.totalCents,
          today: calendarDay(widget.now()),
          onChange: () => _fix(r),
        ),
      ),
      if (goods.isNotEmpty) const Heading('Gekauft', padding: EdgeInsets.fromLTRB(20, 20, 20, 2)),
      for (final l in goods)
        AmountRow(
          key: ValueKey(l.id),
          title: lineName(l.raw, l.cents),
          meta: names[l.groceryId] ?? 'Nicht zugeordnet',
          cents: l.cents,
          onTap: () => _assign(page, l, names[l.groceryId]),
        ),
      ...sideSums([for (final l in page.lines) (l.kind, l.cents)]),
      if (r.photos > 0) ..._photos(page.kept),
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 20, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : () => _delete(r),
            icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
            label: const Text('Bon löschen'),
          ),
        ),
      ),
    ];
  }

  List<Widget> _photos(List<String> kept) {
    final soft = Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);
    String named(int i, String does) => kept.length == 1 ? 'Foto $does' : 'Foto ${i + 1} $does';
    return [
      Heading(kept.length > 1 ? 'Fotos' : 'Foto', padding: const EdgeInsets.fromLTRB(20, 20, 20, 2)),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Text(
          kept.isEmpty ? 'Das Foto liegt auf dem alten Handy.' : 'Ungeschwärzt und nur auf diesem Handy.',
          style: soft,
        ),
      ),
      for (final (i, shot) in kept.indexed)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => openShot(context, db.shotFile(shot).readAsBytes()),
                icon: Icon(Icons.zoom_in_rounded, size: iconSize(context)),
                label: Text(named(i, 'ansehen')),
              ),
              TextButton.icon(
                onPressed: _busy ? null : () => _dropPhoto(shot),
                icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
                label: Text(named(i, 'löschen')),
              ),
            ],
          ),
        ),
    ];
  }
}
