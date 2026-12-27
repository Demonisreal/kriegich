import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/stash.dart';
import '../../src/rust/api/food.dart' show nameKey;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/money.dart' show Done;
import '../money/sheets.dart' show Saving, SheetFoot;
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import 'stash.dart';

const _homeChips = 6;
const _dishChips = 4;

// dishes stehen vorn unter den Vorschlägen; gekauft ist home und kept, im Vorrat steht davon erst kept
typedef StashChoice = ({List<Dish> dishes, List<Grocery> home, List<StashItem> kept});

Future<Done?> showStashSheet(BuildContext context, AppDb db, {required StashChoice choice, Stashed? edit}) =>
    showModalBottomSheet<Done>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => edit == null ? StashSheet(db: db, choice: choice) : StashEditSheet(db: db, stashed: edit),
    );

({StashPlace place, String own}) _placeOf(String typed) {
  final own = typed.trim();
  for (final MapEntry(key: place, value: label) in stashPlaces.entries) {
    if (label.toLowerCase() == own.toLowerCase()) return (place: place, own: '');
  }
  return (place: StashPlace.other, own: own);
}

Widget _title(BuildContext context, String text) =>
    Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.headlineSmall));

class _PlacePart extends StatelessWidget {
  const _PlacePart({required this.text, this.onPicked});

  final TextEditingController text;
  final VoidCallback? onPicked;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Heading('Wo?'),
      FillChips(names: [...stashPlaces.values], text: text, onPicked: onPicked),
      Semantics(
        label: 'Anderer Ort',
        child: TextField(
          controller: text,
          maxLength: 40,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hint: SilentHint('Anderer Ort'), counterText: ''),
          onChanged: (_) => onPicked?.call(),
        ),
      ),
    ],
  );
}

class _CountPart extends StatelessWidget {
  const _CountPart({required this.kind, required this.count, required this.onChanged, this.had = 0});

  final StashKind kind;
  final int count;
  final ValueChanged<int> onChanged;
  // aus einem großen Topf können es mehr sein, als man sonst wählen kann
  final int had;

  @override
  Widget build(BuildContext context) {
    final piece = kind == StashKind.food ? 'Eine Portion' : 'Ein Stück';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Heading('Wie viele?'),
        CountStepper(
          label: 'Wie viele?',
          count: count,
          min: 1,
          max: max(maxPortions, had),
          text: (n) => countText(kind, n),
          lessTip: '$piece weniger',
          moreTip: '$piece mehr',
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class StashSheet extends StatefulWidget {
  const StashSheet({super.key, required this.db, required this.choice});

  final AppDb db;
  final StashChoice choice;

  @override
  State<StashSheet> createState() => _StashSheetState();
}

class _StashSheetState extends State<StashSheet> with Saving {
  final _name = TextEditingController();
  final _place = TextEditingController(text: stashPlaces[StashPlace.freezer]);
  var _kind = StashKind.food;
  var _count = 1;
  // danach ändert ein anderer Name den Ort nicht mehr
  var _placed = false;
  var _tried = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(_suggestPlace));
  }

  @override
  void dispose() {
    _name.dispose();
    _place.dispose();
    super.dispose();
  }

  bool _same(String name) => nameKey(name: name) == nameKey(name: _name.text);

  List<Grocery> get _home {
    final kind = _kind == StashKind.food ? GroceryKind.food : GroceryKind.household;
    return [...widget.choice.home.where((g) => g.kind == kind)];
  }

  StashItem? get _kept => widget.choice.kept.where((s) => s.kind == _kind && _same(s.name)).firstOrNull;

  // steht es schon da, ändert sich nur die Zeile
  ({String id, String name})? get _bought {
    if (_kept case final s?) return (id: s.groceryId!, name: s.name);
    final g = _home.where((g) => _same(g.name)).firstOrNull;
    return g == null ? null : (id: g.id, name: g.name);
  }

  void _suggestPlace() {
    if (_placed) return;
    if (_kept case final s?) {
      _place.text = stashPlaces[s.place] ?? s.placeName;
      return;
    }
    final usual = stashFood.keys.where(_same).firstOrNull;
    final place = _kind == StashKind.thing
        ? (_same('Wasser am Bett') ? StashPlace.bedside : null)
        : usual != null
        ? stashFood[usual]
        : _bought != null
        ? StashPlace.pantry
        : StashPlace.freezer;
    _place.text = stashPlaces[place] ?? '';
  }

  void _pickKind(StashKind kind) => setState(() {
    if (kind == _kind) return;
    _kind = kind;
    _name.clear();
    _suggestPlace();
  });

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) return setState(() => _tried = true);
    final bought = _bought;
    final (:place, :own) = _placeOf(_place.text);
    save('Vorrat', () async {
      final undo = await widget.db.putAway(
        StashItemsCompanion(
          kind: Value(_kind),
          name: Value(bought?.name ?? name),
          groceryId: Value(bought?.id),
          dishId: Value(widget.choice.dishes.where((d) => _kind == StashKind.food && _same(d.name)).firstOrNull?.id),
          left: Value(bought == null ? _count : 1),
          place: Value(place),
          placeName: Value(own),
        ),
      );
      return (text: 'Im Vorrat: ${bought?.name ?? name}', undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) {
    final food = _kind == StashKind.food;
    final home = [for (final g in _home.take(_homeChips)) g.name];
    final own = [if (food) ...widget.choice.dishes.take(_dishChips).map((d) => d.name)];
    final taken = {
      for (final n in [...home, ...own]) nameKey(name: n),
    };
    return FormSheet(
      changed: _name.text.trim().isNotEmpty,
      busy: busy,
      failed: failed,
      foot: SheetFoot(
        word: 'In den Vorrat',
        missing: _tried && _name.text.trim().isEmpty ? 'Tipp etwas an oder schreib einen Namen.' : null,
        onPressed: _save,
      ),
      children: [
        _title(context, 'Was kommt in den Vorrat?'),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (kind, word) in const [(StashKind.food, 'Zum Essen'), (StashKind.thing, 'Etwas anderes')])
              PickChip(word, selected: _kind == kind, onSelected: (_) => _pickKind(kind)),
          ],
        ),
        if (home.isNotEmpty) ...[const Heading('Schon zuhause'), FillChips(names: home, text: _name)],
        const Heading('Vorschläge', padding: EdgeInsets.only(top: 8, bottom: 8)),
        FillChips(
          names: [
            ...own,
            for (final n in food ? stashFood.keys : stashThings)
              if (!taken.contains(nameKey(name: n))) n,
          ],
          text: _name,
        ),
        Semantics(
          label: 'Eigener Name',
          child: TextField(
            controller: _name,
            maxLength: 60,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Etwas Eigenes', counterText: ''),
          ),
        ),
        if (_bought == null)
          _CountPart(kind: _kind, count: _count, onChanged: (n) => setState(() => _count = n))
        else
          const Padding(padding: EdgeInsets.only(top: 12), child: Text(stashBought)),
        _PlacePart(text: _place, onPicked: () => _placed = true),
      ],
    );
  }
}

class StashEditSheet extends StatefulWidget {
  const StashEditSheet({super.key, required this.db, required this.stashed});

  final AppDb db;
  final Stashed stashed;

  @override
  State<StashEditSheet> createState() => _StashEditSheetState();
}

class _StashEditSheetState extends State<StashEditSheet> with Saving {
  StashItem get _item => widget.stashed.item;
  late final String _had = stashPlaces[_item.place] ?? _item.placeName;
  late final _place = TextEditingController(text: _had);
  late var _count = _item.left;

  @override
  void initState() {
    super.initState();
    _place.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _place.dispose();
    super.dispose();
  }

  void _save() {
    final (:place, :own) = _placeOf(_place.text);
    save('Vorrat', () async {
      final undo = await widget.db.putAway(
        StashItemsCompanion(id: Value(_item.id), left: Value(_count), place: Value(place), placeName: Value(own)),
      );
      return (text: 'Geändert: ${_item.name}', undo: undo);
    });
  }

  void _drop() => save(
    'Vorrat',
    () async => (text: leftText(_item.name, _item.kind, 0), undo: await widget.db.dropStashed(_item.id)),
  );

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _count != _item.left || _place.text.trim() != _had,
    busy: busy,
    failed: failed,
    foot: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetFoot(word: 'Speichern', onPressed: _save),
        const SizedBox(height: 4),
        TextButton.icon(
          onPressed: _drop,
          icon: Icon(Icons.remove_circle_outline_rounded, size: iconSize(context)),
          label: const Text('Aus dem Vorrat nehmen'),
        ),
      ],
    ),
    children: [
      _title(context, _item.name),
      if (widget.stashed.bought)
        const Padding(padding: EdgeInsets.only(top: 8), child: Text(stashBought))
      else
        _CountPart(kind: _item.kind, count: _count, had: _item.left, onChanged: (n) => setState(() => _count = n)),
      _PlacePart(text: _place),
    ],
  );
}
