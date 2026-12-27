import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/shops.dart';
import '../../src/rust/api/shop.dart';
import '../../theme.dart';
import '../purchases/purchases.dart' show showUndo;
import 'in_shop.dart';

class AisleOrderScreen extends StatefulWidget {
  const AisleOrderScreen({super.key, required this.db, required this.shop});

  final AppDb db;
  final Shop shop;

  @override
  State<AisleOrderScreen> createState() => _AisleOrderScreenState();
}

class _AisleOrderScreenState extends State<AisleOrderScreen> {
  // Sonstiges steht immer am Ende und lässt sich nicht verschieben
  late List<Aisle> _order = _movable(widget.shop);
  int _loads = 0;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  static List<Aisle> _movable(Shop shop) => [...aislesOf(shop).where((a) => a != Aisle.other)];

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _load());
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final shop = (await db.liveShops()).where((s) => s.id == widget.shop.id).firstOrNull;
      if (mounted && mine == _loads && shop != null) setState(() => _order = _movable(shop));
    } catch (e) {
      logCause('Gänge nicht geladen', e);
    }
  }

  Future<void> _move(int from, int to) async {
    if (from == to) return;
    // ein noch laufendes Laden brächte die alte Reihenfolge zurück
    _loads++;
    final order = [..._order];
    order.insert(to, order.removeAt(from));
    setState(() => _order = order);
    try {
      final undo = await db.sortAisles(widget.shop.id, order);
      if (mounted) showUndo(context, (text: 'Neue Reihenfolge für ${widget.shop.name}.', undo: undo));
    } catch (e) {
      logCause('Reihenfolge nicht gespeichert', e);
      if (!mounted) return;
      snack(context, notSaved);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Gänge sortieren')),
      body: ReorderableListView.builder(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 24) + sideInset(context),
        buildDefaultDragHandles: false,
        proxyDecorator: (child, _, _) => Material(color: p.chip, borderRadius: cardRadius, child: child),
        header: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Text(
            'So läufst du durch ${widget.shop.name}. Sonstiges kommt immer zuletzt.',
            style: type.bodyLarge!.copyWith(color: p.inkSoft),
          ),
        ),
        itemCount: _order.length,
        onReorderItem: _move,
        itemBuilder: (context, i) {
          final name = aisleNames[_order[i]]!;
          return ConstrainedBox(
            key: ValueKey(_order[i]),
            constraints: const BoxConstraints(minHeight: 60),
            child: Row(
              children: [
                ReorderableDragStartListener(
                  index: i,
                  // TalkBack verschiebt über die Aktionen der Liste
                  child: ExcludeSemantics(
                    child: SizedBox.square(dimension: 48, child: Icon(Icons.drag_handle_rounded, color: p.inkSoft)),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(child: Text(name, style: type.titleMedium)),
                IconButton(
                  tooltip: '$name weiter nach oben',
                  onPressed: i == 0 ? null : () => _move(i, i - 1),
                  icon: Icon(Icons.arrow_upward_rounded, size: iconSize(context)),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
