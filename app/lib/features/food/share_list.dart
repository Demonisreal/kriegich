import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/old_names.dart';
import '../../src/rust/api/food.dart';
import '../../src/rust/api/share_text.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../purchases/purchases.dart' show lowMeta;
import 'food.dart';
import 'in_shop.dart' show things;

const nothingInside = 'Darin steht nichts für die Liste.';
const _long = 'Das ist ein langer Text. Hier stehen die ersten 40 Zeilen.';

typedef Pick = ({String id, String name, String meta});

typedef ListRow = (ShopItem, Grocery);

// was die App nur vermutet, geht nie ohne eigenen Tipp hinaus
Set<String> ownPicks(List<ListRow> open) => {
  for (final (row, _) in open)
    if (row.origin == ShopOrigin.hand || row.origin == ShopOrigin.dish) row.id,
};

List<Pick> listPicks(List<ListRow> open) => [
  for (final (row, g) in open)
    (
      id: row.id,
      name: g.name,
      meta: [
        if (row.amount != null) amountText(row.amount, row.unit),
        if (row.origin == ShopOrigin.low) lowMeta,
      ].join(' · '),
    ),
];

Future<void> sendList(BuildContext context, List<ListRow> open) async {
  final sent = await showModalBottomSheet<List<ListRow>>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _SendSheet(open: open),
  );
  if (sent == null) return;
  final text = listText(
    rows: [for (final (row, g) in sent) IngredientLine(amount: row.amount, unit: row.unit, name: g.name)],
  );
  try {
    await SharePlus.instance.share(ShareParams(text: text));
  } catch (e) {
    logCause('Liste nicht geteilt', e);
    if (context.mounted) snack(context, 'Das Teilen hat nicht geklappt. Tipp noch mal.');
  }
}

// Text aus der Zwischenablage oder einer anderen App
Future<void> takeText(BuildContext context, AppDb db, String text) async {
  final pasted = readList(text: text);
  if (pasted.lines.isEmpty) return snack(context, nothingInside);
  try {
    final ideas = await loadFoodIdeas();
    final (list, known) = await db.transaction(() async => (await db.shoppingList(), await db.liveGroceries()));
    if (!context.mounted) return;
    final put = await showModalBottomSheet<_Put>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _TakeSheet(
        db: db,
        pasted: pasted,
        ideas: ideas,
        known: known,
        open: [
          for (final (row, g) in list)
            if (row.doneAt == null) (row, g),
        ],
      ),
    );
    if (put == null || !context.mounted) return;
    if (put.undo case final undo?) {
      snack(context, 'Auf der Liste: ${things(put.count)}', undo: undo);
    } else {
      snack(context, 'Steht alles schon auf der Liste.');
    }
  } catch (e) {
    logCause('Text nicht übernommen', e);
    if (context.mounted) snack(context, notSaved);
  }
}

class PickRows extends StatelessWidget {
  const PickRows({super.key, required this.picks, required this.on, required this.onChanged});

  final List<Pick> picks;
  final Set<String> on;
  final ValueChanged<Set<String>> onChanged;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      children: [
        for (final (:id, :name, :meta) in picks)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: on.contains(id),
            onChanged: (tick) => onChanged(tick! ? {...on, id} : on.difference({id})),
            title: Text(name, style: type.titleMedium),
            subtitle: meta.isEmpty
                ? null
                : Text(meta, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
          ),
      ],
    );
  }
}

class _SendSheet extends StatefulWidget {
  const _SendSheet({required this.open});

  final List<ListRow> open;

  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  late var _on = ownPicks(widget.open);

  @override
  Widget build(BuildContext context) => FormSheet(
    foot: FilledButton.icon(
      onPressed: _on.isEmpty
          ? null
          : () => closeRoute<List<ListRow>>(context, [
              for (final row in widget.open)
                if (_on.contains(row.$1.id)) row,
            ]),
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      icon: Icon(Icons.share_rounded, size: iconSize(context)),
      label: Text(_on.isEmpty ? 'Nichts angehakt' : '${things(_on.length)} schicken'),
    ),
    children: [
      Semantics(header: true, child: Text('Was willst du schicken?', style: Theme.of(context).textTheme.headlineSmall)),
      const SizedBox(height: 8),
      PickRows(picks: listPicks(widget.open), on: _on, onChanged: (on) => setState(() => _on = on)),
    ],
  );
}

// ohne undo stand alles schon da
typedef _Put = ({int count, Future<void> Function()? undo});

class _TakeSheet extends StatefulWidget {
  const _TakeSheet({
    required this.db,
    required this.pasted,
    required this.ideas,
    required this.known,
    required this.open,
  });

  final AppDb db;
  final Pasted pasted;
  final FoodIdeas ideas;
  final List<Grocery> known;
  final List<ListRow> open;

  @override
  State<_TakeSheet> createState() => _TakeSheetState();
}

class _TakeSheetState extends State<_TakeSheet> {
  late final _rows = [for (final (i, line) in widget.pasted.lines.indexed) ('$i', line, _foodOf(line))];
  // kommt die eigene Liste ergänzt zurück, zählte sonst alles doppelt
  late var _on = {
    for (final (id, line, food) in _rows)
      if (!_listed(line, food)) id,
  };
  bool _busy = false;
  bool _failed = false;

  Grocery? _foodOf(IngredientLine line) =>
      foodNamed(widget.known, line.name, line.unit, open: {for (final (_, g) in widget.open) g.id});

  bool _listed(IngredientLine line, Grocery? food) => widget.open.any((own) {
    final (row, g) = own;
    return g.id == food?.id &&
        row.origin != ShopOrigin.low &&
        row.unit == line.unit &&
        (row.amount ?? 0) >= (line.amount ?? 0);
  });

  Future<void> _put() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final undo = await widget.db.putOnList([
        for (final (id, line, food) in _rows)
          if (_on.contains(id))
            (
              name: food?.name ?? line.name,
              amount: line.amount,
              unit: line.unit,
              kind: food?.kind ?? widget.ideas.kindOf(line.name),
              line: null,
            ),
      ]);
      if (mounted) closeRoute<_Put>(context, (count: _on.length, undo: undo));
    } catch (e) {
      logCause('Text nicht auf der Liste', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    return FormSheet(
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _on.isEmpty || _busy ? null : _put,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.playlist_add_rounded, size: iconSize(context)),
        label: Text(_on.isEmpty ? 'Nichts angehakt' : '${things(_on.length)} aufschreiben'),
      ),
      children: [
        Semantics(header: true, child: Text('Das steht darin', style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text('Was soll auf die Liste?', style: soft),
        if (widget.pasted.more) ...[const SizedBox(height: 8), Text(_long, style: soft)],
        const SizedBox(height: 8),
        PickRows(
          picks: [
            for (final (id, line, food) in _rows)
              (
                id: id,
                name: food?.name ?? line.name,
                meta: [
                  if (line.amount != null) amountText(line.amount, line.unit),
                  if (_listed(line, food)) 'steht schon auf der Liste',
                ].join(' · '),
              ),
          ],
          on: _on,
          onChanged: (on) => setState(() => _on = on),
        ),
      ],
    );
  }
}
