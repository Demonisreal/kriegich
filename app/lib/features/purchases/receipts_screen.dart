import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/receipts.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../shell/section_card.dart';
import '../today/track.dart';
import 'check_screen.dart';
import 'purchases.dart';
import 'receipt_parts.dart';
import 'receipt_screen.dart';

Future<void> openReceipts(BuildContext context, AppDb db, {DateTime Function() now = DateTime.now}) => Navigator.push(
  context,
  MaterialPageRoute<void>(
    builder: (_) => ReceiptsScreen(db: db, now: now),
  ),
);

class ReceiptsScreen extends StatefulWidget {
  const ReceiptsScreen({super.key, required this.db, this.now = DateTime.now});

  final AppDb db;
  final DateTime Function() now;

  @override
  State<ReceiptsScreen> createState() => _ReceiptsScreenState();
}

class _ReceiptsScreenState extends State<ReceiptsScreen> {
  // Überschriften zwischen Entwürfen und Eingetragenem
  List<Object>? _rows;
  bool _failed = false;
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
      final (drafts, receipts) = await db.transaction(
        () async => ([for (final d in await db.openDrafts()) await db.checkPage(d.id)], await db.liveReceipts()),
      );
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _rows = [
          if (drafts.isNotEmpty) ...['Noch nicht eingetragen', ...drafts],
          if (drafts.isNotEmpty && receipts.isNotEmpty) 'Eingetragen',
          ...receipts,
        ];
      });
    } catch (e) {
      logCause('Alte Bons nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final today = calendarDay(widget.now());
    final rows = _rows;
    return Scaffold(
      appBar: AppBar(title: const Text(receiptsHeading)),
      body: switch (rows) {
        null when _failed => LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load),
        null => null,
        [] => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides,
          child: const SoftNote('Noch keine Bons.'),
        ),
        _ => ListView.builder(
          padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sides,
          itemCount: rows.length,
          itemBuilder: (context, i) => switch (rows[i]) {
            final Receipt r => AmountRow(
              key: ValueKey(r.id),
              title: shopName(r.shop),
              meta: [nearDay(r.day, today), if (r.photos > 0) 'mit Foto'].join(' · '),
              cents: r.totalCents,
              onTap: () => openReceipt(context, db, r.id, now: widget.now),
            ),
            final CheckPage d => _draft(d, today),
            final heading => Heading('$heading', padding: EdgeInsets.fromLTRB(20, i == 0 ? 4 : 20, 20, 2)),
          },
        ),
      },
    );
  }

  Widget _draft(CheckPage d, String today) {
    void open() => openCheck(context, db, d.draft, now: widget.now);
    return switch (d.totalCents) {
      final cents? => AmountRow(
        key: ValueKey(d.draft),
        title: shopName(d.shop),
        meta: nearDay(d.day.day, today),
        cents: cents,
        onTap: open,
      ),
      null => TrackRow(
        key: ValueKey(d.draft),
        area: Area.essen,
        cover: false,
        title: shopName(d.shop),
        meta: '${nearDay(d.day.day, today)} · Summe fehlt noch',
        onTap: open,
      ),
    };
  }
}
