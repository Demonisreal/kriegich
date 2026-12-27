import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../tv/seerr.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart' show PickChip;

// „Staffel 2“, „Staffel 1 und 2“, „Staffel 1 bis 4“, „Staffel 1, 3 und 5“
String seasonWords(List<int> numbers) {
  final (first, last) = (numbers.first, numbers.last);
  if (numbers.length == 1) return 'Staffel $first';
  if (numbers.length > 2 && last - first == numbers.length - 1) return 'Staffel $first bis $last';
  return 'Staffel ${numbers.sublist(0, numbers.length - 1).join(', ')} und $last';
}

// null heißt: doch nicht
Future<List<int>?> chooseSeasons(BuildContext context, String title, List<WishSeason> seasons) =>
    showModalBottomSheet<List<int>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _SeasonSheet(title, seasons),
    );

class _SeasonSheet extends StatefulWidget {
  const _SeasonSheet(this.title, this.seasons);

  final String title;
  final List<WishSeason> seasons;

  @override
  State<_SeasonSheet> createState() => _SeasonSheetState();
}

class _SeasonSheetState extends State<_SeasonSheet> {
  late final _open = _with(WishStand.open);
  late var _picked = {..._open.take(1)};
  var _own = false;

  List<int> _with(WishStand stand) => [
    for (final s in widget.seasons)
      if (s.stand == stand) s.number,
  ];

  void _pick(Iterable<int> numbers, {bool own = false}) => setState(() {
    _picked = {...numbers};
    _own = own;
  });

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);
    final all = _picked.length == _open.length;
    return FormSheet(
      foot: _open.isEmpty
          ? OutlinedButton.icon(
              onPressed: () => closeRoute<List<int>>(context),
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: const Text('Schließen'),
            )
          : FilledButton.icon(
              onPressed: _picked.isEmpty ? null : () => closeRoute(context, [..._picked]..sort()),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Wünschen'),
            ),
      children: [
        Semantics(header: true, child: Text('Welche Staffeln?', style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(widget.title, style: type.bodyLarge),
        for (final (stand, word) in const [
          (WishStand.there, 'Schon da'),
          (WishStand.partly, 'Zum Teil da'),
          (WishStand.listed, 'Schon auf der Liste'),
        ])
          if (_with(stand) case final numbers when numbers.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('$word: ${seasonWords(numbers)}', style: soft),
          ],
        const SizedBox(height: 16),
        if (_open.isEmpty)
          Text('Mehr Staffeln gibt es noch nicht.', style: type.bodyLarge)
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PickChip(
                'Staffel ${_open.first}',
                selected: !_own && _picked.length == 1,
                onSelected: (_) => _pick(_open.take(1)),
              ),
              if (_open.length > 1)
                PickChip(
                  _open.length == widget.seasons.length ? 'Alle Staffeln' : 'Alle, die fehlen',
                  selected: !_own && all,
                  onSelected: (_) => _pick(_open),
                ),
              if (_open.length > 2)
                PickChip('Selbst aussuchen', selected: _own, onSelected: (_) => _pick(_picked, own: true)),
            ],
          ),
        if (_own) ...[
          const Heading('Diese Staffeln'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final number in _open)
                PickChip(
                  '$number',
                  spoken: 'Staffel $number',
                  selected: _picked.contains(number),
                  onSelected: (on) => _pick(on ? {..._picked, number} : _picked.difference({number}), own: true),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
