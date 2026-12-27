import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show Undo;
import '../../data/purchases.dart';
import '../../src/rust/api/food.dart' show nameKey;
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';

const bathSupplies = [
  'Zahnpasta',
  'Zahnbürste',
  'Zahnseide',
  'Shampoo',
  'Spülung',
  'Duschgel',
  'Gesichtscreme',
  'Bodylotion',
  'Deo',
  'Rasierklingen',
  'Haarwachs',
  'Wattestäbchen',
];

class RestockCard extends StatefulWidget {
  const RestockCard({super.key, this.anchor, required this.db, required this.foodOn, required this.listed});

  // eigenes Feld, weil SectionPage den key einer Zeile selbst noch mal vergibt
  final Key? anchor;
  final AppDb db;
  final bool foodOn;
  // was offen auf der Einkaufsliste steht, als nameKey
  final Set<String> listed;

  @override
  State<RestockCard> createState() => _RestockCardState();
}

class _RestockCardState extends State<RestockCard> {
  final _own = TextEditingController();
  var _busy = false;

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  Future<Undo?> _empty(String name) async {
    final key = nameKey(name: name);
    final known = (await widget.db.liveGroceries()).where((g) => nameKey(name: g.name) == key).firstOrNull;
    return known == null ? _write(name) : widget.db.usedUp(known.id);
  }

  Future<Undo?> _write(String name) =>
      widget.db.putOnList([(name: name, amount: null, unit: null, kind: GroceryKind.household, line: null)]);

  Future<bool> _list(String name, Future<Undo?> Function(String) put) async {
    if (_busy) return false;
    _busy = true;
    try {
      final there = widget.listed.contains(nameKey(name: name));
      final undo = await put(name);
      final said = there || undo == null ? 'Steht schon auf der Liste.' : '$name steht auf der Liste.';
      if (mounted) snack(context, said, undo: undo);
      return true;
    } catch (e) {
      logCause('Nachkauf nicht eingetragen', e);
      if (mounted) snack(context, notSaved);
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<void> _addOwn() async {
    final name = _own.text.trim();
    if (name.isNotEmpty && await _list(name, _write) && mounted) _own.clear();
  }

  Future<void> _foodOn() async {
    try {
      await widget.db.savePrefs(const SettingsCompanion(foodOn: Value(true)));
      if (!mounted) return;
      snack(context, 'Essen ist an.', undo: () => widget.db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
    } catch (e) {
      logCause('Essen nicht eingeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    if (!widget.foodOn) {
      return SectionCard(
        key: widget.anchor,
        heading: 'Nachkaufen',
        children: [
          Text('Die Einkaufsliste gehört zu Essen, das ist aus.', style: type.bodyLarge),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _foodOn,
              icon: Icon(Icons.power_settings_new_rounded, size: iconSize(context)),
              label: const Text('Einschalten'),
            ),
          ),
        ],
      );
    }
    return SectionCard(
      key: widget.anchor,
      heading: 'Nachkaufen',
      children: [
        Text('Tipp an, was leer ist. Es kommt auf die Einkaufsliste.', style: type.bodyLarge),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final name in bathSupplies)
              if (widget.listed.contains(nameKey(name: name)))
                MarkedChip(
                  Icons.check_rounded,
                  name,
                  spoken: '$name, auf der Liste',
                  onPressed: () => _list(name, _empty),
                )
              else
                MarkedChip(
                  Icons.add_rounded,
                  name,
                  spoken: '$name auf die Liste',
                  onPressed: () => _list(name, _empty),
                ),
          ],
        ),
        Semantics(
          container: true,
          label: 'Etwas anderes',
          child: TextField(
            controller: _own,
            // nichts blinkt, den Fokus zeigt der Rand
            showCursor: false,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hint: SilentHint('Etwas anderes'), counterText: ''),
            onSubmitted: (_) => _addOwn(),
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: ListenableBuilder(
            listenable: _own,
            builder: (context, _) => OutlinedButton.icon(
              onPressed: _own.text.trim().isEmpty ? null : _addOwn,
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Auf die Liste'),
            ),
          ),
        ),
      ],
    );
  }
}
