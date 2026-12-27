import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/purchases.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../today/track.dart';
import 'purchases.dart';
import 'receipts_screen.dart';
import 'thing_sheet.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  HomePage? _page;
  bool _failed = false;
  int _loads = 0;
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.homeChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final page = await db.homePage();
      if (!mounted || mine != _loads) return;
      setState(() {
        _page = page;
        _failed = false;
      });
    } catch (e) {
      logCause('Zuhause nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _empty(Grocery g) async {
    if (_taps.blocks(g.id)) return;
    try {
      final undo = await db.usedUp(g.id);
      if (mounted) showUndo(context, (text: 'Auf der Liste: ${g.name}', undo: undo));
    } catch (e) {
      logCause('Leer nicht gespeichert', e);
      _taps.free(g.id);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final page = _page;
    return Scaffold(
      appBar: AppBar(title: const Text(homeHeading)),
      body: page == null
          ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null)
          : _list(page, sides),
    );
  }

  Widget _list(HomePage page, EdgeInsets sides) {
    List<HomeThing> of(GroceryKind kind) => [
      for (final t in page.things)
        if (t.grocery.kind == kind) t,
    ];
    final rows = [
      for (final (heading, things) in [('Lebensmittel', of(GroceryKind.food)), ('Haushalt', of(GroceryKind.household))])
        if (things.isNotEmpty) ...[heading, ...things],
    ];
    final bills = page.receipts + page.drafts > 0;
    return ListView.builder(
      padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sides,
      itemCount: rows.length + (rows.isEmpty ? 1 : 0) + (bills ? 1 : 0),
      itemBuilder: (context, i) => switch (rows.elementAtOrNull(i)) {
        final HomeThing t => _row(t, page.day),
        final String heading => Heading(heading, padding: EdgeInsets.fromLTRB(20, i == 0 ? 4 : 20, 20, 2)),
        _ when rows.isEmpty && i == 0 => const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: SoftNote(homeEmpty),
        ),
        _ => _bills(page),
      },
    );
  }

  Widget _row(HomeThing t, String today) {
    final g = t.grocery;
    final meta = [boughtText(t.bought.first.day, today), if (t.listed) 'steht auf der Liste'].join(' · ');
    // am Kauftag geht der neue Kauf vor, „Leer“ täte dann nichts
    final empty = t.bought.first.day.compareTo(today) >= 0
        ? null
        : TextButton.icon(
            onPressed: () => _empty(g),
            icon: Icon(Icons.add_shopping_cart_rounded, size: iconSize(context)),
            label: Text('Leer', semanticsLabel: '${g.name} ist leer'),
          );
    final beside = roomForSymbol(context);
    return Column(
      key: ValueKey(g.id),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TrackRow(
          area: Area.essen,
          cover: false,
          title: g.name,
          meta: meta,
          onTap: () => showThing(context, db, g.id),
          trailing: beside ? empty : null,
        ),
        if (!beside && empty != null) Padding(padding: const EdgeInsets.only(left: 8), child: empty),
      ],
    );
  }

  Widget _bills(HomePage page) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      child: MergeSemantics(
        child: Semantics(
          button: true,
          child: Panel(
            onTap: () => openReceipts(context, db),
            child: Row(
              children: [
                if (roomForSymbol(context)) ...[
                  Icon(Icons.receipt_long_rounded, size: 28, color: p.ink),
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(receiptsHeading, style: cardTitle(context)),
                      Text(
                        page.drafts > 0
                            ? draftsText(page.drafts)
                            : (page.receipts == 1 ? '1 Bon' : '${page.receipts} Bons'),
                        style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: p.inkSoft),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
