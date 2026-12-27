import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/shelf.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart' show PickChip;

const _firstGenres = 8;

const _whats = {ShelfWhat.any: 'Alles', ShelfWhat.movies: 'Filme', ShelfWhat.series: 'Serien'};
const _lengths = {null: 'Egal', 45: 'bis 45\u00a0Min', 90: 'bis 90\u00a0Min', 120: 'bis 2\u00a0Std'};
const _eras = {
  null: 'Egal',
  ShelfEra.twenties: '2020er',
  ShelfEra.tens: '2010er',
  ShelfEra.noughties: '2000er',
  ShelfEra.nineties: '90er',
  ShelfEra.eighties: '80er',
  ShelfEra.older: 'Älter',
};
const _orders = {
  ShelfOrder.added: 'Zuletzt dazugekommen',
  ShelfOrder.name: 'Nach Titel',
  ShelfOrder.newest: 'Neueste zuerst',
  ShelfOrder.rating: 'Beste Bewertung',
  ShelfOrder.shortest: 'Kürzeste zuerst',
};

// was im Regal gewählt ist, ohne die Suche
class ShelfFilter {
  var stand = ShelfStand.all;
  var what = ShelfWhat.any;
  // in der Reihenfolge, in der sie angetippt wurden
  final genres = <String>{};
  int? maxMinutes;
  ShelfEra? era;
  var order = ShelfOrder.added;

  // der Stand hat eigene Chips auf der Seite und steht hier nicht
  String get words => [
    if (what != ShelfWhat.any) _whats[what]!,
    ...genres,
    if (maxMinutes != null) _lengths[maxMinutes]!,
    if (era != null) era == ShelfEra.older ? 'vor 1980' : _eras[era]!,
    if (order != ShelfOrder.added) _orders[order]!,
  ].join(', ');

  bool get narrows =>
      stand != ShelfStand.all || what != ShelfWhat.any || genres.isNotEmpty || maxMinutes != null || era != null;

  ShelfAsk ask(String search, {bool anyLength = false}) => ShelfAsk(
    search: search,
    stand: stand,
    what: what,
    genres: [...genres],
    maxMinutes: anyLength ? null : maxMinutes,
    era: era,
    order: order,
  );
}

// ändert filter selbst und sagt es nach jedem Tipp
Future<void> showShelfFilter(
  BuildContext context,
  ShelfFilter filter, {
  required List<String> genres,
  required VoidCallback onChanged,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _FilterSheet(filter, genres, onChanged),
);

class _FilterSheet extends StatefulWidget {
  const _FilterSheet(this.filter, this.genres, this.onChanged);

  final ShelfFilter filter;
  // das häufigste zuerst
  final List<String> genres;
  final VoidCallback onChanged;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  // sonst wäre ein gewähltes Genre nicht zu sehen
  late var _allGenres = widget.genres.skip(_firstGenres).any(widget.filter.genres.contains);

  void _set(VoidCallback change) {
    setState(change);
    widget.onChanged();
  }

  Widget _one<T>(Map<T, String> words, T now, ValueChanged<T> pick) => _chips([
    for (final MapEntry(key: value, value: word) in words.entries)
      PickChip(word, selected: value == now, onSelected: (_) => _set(() => pick(value))),
  ]);

  Widget _chips(List<Widget> chips) => Wrap(spacing: 8, runSpacing: 8, children: chips);

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final filter = widget.filter;
    final genres = widget.genres;
    return FormSheet(
      foot: FilledButton.icon(
        onPressed: () => closeRoute<void>(context),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Fertig'),
      ),
      children: [
        Semantics(header: true, child: Text('Filter', style: type.headlineSmall)),
        const Heading('Was', padding: EdgeInsets.only(top: 12, bottom: 8)),
        _one(_whats, filter.what, (what) => filter.what = what),
        if (genres.isNotEmpty) ...[
          const Heading('Genre'),
          _chips([
            for (final genre in _allGenres ? genres : genres.take(_firstGenres))
              PickChip(
                genre,
                selected: filter.genres.contains(genre),
                onSelected: (on) => _set(() => on ? filter.genres.add(genre) : filter.genres.remove(genre)),
              ),
          ]),
          if (!_allGenres && genres.length > _firstGenres)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _allGenres = true),
                style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                icon: Icon(Icons.unfold_more_rounded, size: iconSize(context)),
                label: const Text('Mehr Genres'),
              ),
            ),
        ],
        const Heading('Wie lang'),
        _one(_lengths, filter.maxMinutes, (minutes) => filter.maxMinutes = minutes),
        const SizedBox(height: 8),
        Text('Bei Serien zählt eine Folge.', style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
        const Heading('Aus welcher Zeit'),
        _one(_eras, filter.era, (era) => filter.era = era),
        const Heading('Reihenfolge'),
        _one(_orders, filter.order, (order) => filter.order = order),
      ],
    );
  }
}
