import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/wardrobe.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import 'wardrobe.dart';

const _freshDye = 'Nach Farbe sortiert. Neue rote oder dunkle Sachen wäschst du die ersten Male lieber allein.';

// was zusammen in eine Maschine passt, und was noch wartet
class Laundry extends StatelessWidget {
  const Laundry({super.key, required this.basket, required this.clothes, required this.onWashed, required this.onTone});

  final Basket basket;
  final Map<String, ClothRow> clothes;
  // null, solange gespeichert wird
  final ValueChanged<List<String>>? onWashed;
  final void Function(String id, Tone tone) onTone;

  // für eine Ladung sind es noch zu wenige, oder es geht nicht in die Maschine
  String _waiting(ClothRow cloth) => switch (cloth.care) {
    Care.hand || Care.clean => careLabels[cloth.care]!,
    final care => loadTitle(cloth.tone!, care ?? Care.c30),
  };

  VoidCallback? _washed(String id) => onWashed == null ? null : () => onWashed!([id]);

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);
    if ([basket.loads, basket.rest, basket.alone, basket.colorless].every((ids) => ids.isEmpty)) {
      return const SoftNote('Der Wäschekorb ist leer.');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, load) in basket.loads.indexed) ...[
          SectionCard(
            heading: '${loadTitle(load.tone, load.care)}: ${clothCount(load.ids.length)}',
            children: [
              Text([for (final id in load.ids) clothes[id]!.name].join(', '), style: soft),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: onWashed == null ? null : () => onWashed!(load.ids),
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: Text('Gewaschen', semanticsLabel: '${loadTitle(load.tone, load.care)} gewaschen'),
                ),
              ),
            ],
          ),
          if (i == 0) const SoftNote(_freshDye),
        ],
        if (basket.colorless.isNotEmpty)
          SectionCard(
            heading: 'Farbe fehlt noch',
            children: [
              for (final id in basket.colorless)
                _Single(name: clothes[id]!.name, onWashed: _washed(id), onTone: (tone) => onTone(id, tone)),
            ],
          ),
        if (basket.alone.isNotEmpty)
          SectionCard(
            heading: 'Lieber einzeln',
            children: [
              Text('Schau hier kurz aufs Etikett.', style: soft),
              for (final id in basket.alone) _Single(name: clothes[id]!.name, onWashed: _washed(id)),
            ],
          ),
        if (basket.rest.isNotEmpty)
          SectionCard(
            heading: 'Noch im Korb',
            children: [
              for (final id in basket.rest)
                _Single(name: clothes[id]!.name, line: _waiting(clothes[id]!), onWashed: _washed(id)),
            ],
          ),
      ],
    );
  }
}

class _Single extends StatelessWidget {
  const _Single({required this.name, this.line, required this.onWashed, this.onTone});

  final String name;
  final String? line;
  final VoidCallback? onWashed;
  final ValueChanged<Tone>? onTone;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: type.bodyLarge),
        if (line case final line?) Text(line, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
        if (onTone case final pick?)
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final MapEntry(key: tone, value: word) in toneLabels.entries)
                  PickChip(word, spoken: '$name: $word', selected: false, onSelected: (_) => pick(tone)),
              ],
            ),
          ),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: TextButton.icon(
            onPressed: onWashed,
            icon: Icon(Icons.check_rounded, size: iconSize(context)),
            label: Text('Gewaschen', semanticsLabel: '$name gewaschen'),
          ),
        ),
      ],
    );
  }
}
