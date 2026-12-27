import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/purchases.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart' show nearDay;
import '../shell/section_card.dart';
import 'purchases.dart';

const _shown = 6;

Future<void> showThing(BuildContext context, AppDb db, String groceryId) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => ThingSheet(db: db, groceryId: groceryId),
);

typedef _Seen = ({HomeThing thing, String day, bool low});

class ThingSheet extends StatefulWidget {
  const ThingSheet({super.key, required this.db, required this.groceryId});

  final AppDb db;
  final String groceryId;

  @override
  State<ThingSheet> createState() => _ThingSheetState();
}

class _ThingSheetState extends State<ThingSheet> {
  _Seen? _seen;
  // gelöschte bleiben stehen, solange das Sheet offen ist, daneben liegt ihr Rückgängig
  List<Purchase> _bought = const [];
  final _gone = <String>{};
  bool _failed = false;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final seen = await db.transaction(() async {
        final thing = await db.homeThing(widget.groceryId);
        return thing == null ? null : (thing: thing, day: await db.today(), low: (await db.prefs()).lowOn);
      });
      if (!mounted || seen == null) return;
      setState(() {
        if (_seen == null) _bought = [...seen.thing.bought.take(_shown)];
        _seen = seen;
      });
    } catch (e) {
      logCause('Vorrat nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _write(Future<void> Function() change) async {
    try {
      await change();
      if (mounted) setState(() => _failed = false);
    } catch (e) {
      logCause('Vorrat nicht gespeichert', e);
      if (mounted) setState(() => _failed = true);
    }
    await _load();
  }

  Future<void> _delete(Purchase bought, {required bool deleted}) => _write(() async {
    await db.deletePurchase(bought.id, deleted: deleted);
    deleted ? _gone.add(bought.id) : _gone.remove(bought.id);
  });

  @override
  Widget build(BuildContext context) {
    final seen = _seen;
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    return FormSheet(
      failed: _failed,
      foot: const SizedBox.shrink(),
      children: [
        if (seen != null) ...[
          Semantics(header: true, child: Text(seen.thing.grocery.name, style: type.headlineSmall)),
          if (seen.low) ...[
            const SizedBox(height: 4),
            Text(
              supplyText(seen.thing.supply, days: {for (final p in seen.thing.bought) p.day}.length),
              style: type.bodyLarge!.copyWith(color: soft),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: seen.thing.grocery.keep,
              onChanged: (keep) => _write(() => db.setKeep(widget.groceryId, keep)),
              title: Text('Immer da haben', style: type.titleMedium),
              subtitle: Text(
                'Kommt von selbst auf die Einkaufsliste, bevor es ausgeht.',
                style: type.bodySmall!.copyWith(color: soft),
              ),
            ),
          ],
          if (_bought.isNotEmpty) const Heading('Letzte Käufe'),
          for (final p in _bought) _purchase(p, seen.day),
        ],
      ],
    );
  }

  Widget _purchase(Purchase bought, String today) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final gone = _gone.contains(bought.id);
    final day = nearDay(bought.day, today);
    final text = Text(
      [day, if (bought.packs > 1) packsText(bought.packs)].join(', '),
      semanticsLabel: gone ? '$day, gelöscht' : null,
      style: type.bodyLarge!.copyWith(
        color: gone ? p.inkSoft : null,
        decoration: gone ? TextDecoration.lineThrough : null,
        decorationColor: p.inkSoft,
      ),
    );
    final button = gone
        ? TextButton.icon(
            onPressed: () => _delete(bought, deleted: false),
            icon: Icon(Icons.undo_rounded, size: iconSize(context)),
            label: Text('Rückgängig', semanticsLabel: 'Kauf vom $day zurückholen'),
          )
        : IconButton(
            tooltip: 'Kauf vom $day löschen',
            onPressed: () => _delete(bought, deleted: true),
            icon: Icon(Icons.close_rounded, size: iconSize(context), color: p.inkSoft),
          );
    if (gone && !roomForSymbol(context)) {
      return Column(key: ValueKey(bought.id), crossAxisAlignment: CrossAxisAlignment.start, children: [text, button]);
    }
    return ConstrainedBox(
      key: ValueKey(bought.id),
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          Expanded(child: text),
          button,
        ],
      ),
    );
  }
}
