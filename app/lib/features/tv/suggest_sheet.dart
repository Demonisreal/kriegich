import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/film_marks.dart';
import '../../data/money.dart' show Undo;
import '../../src/rust/api/suggest.dart' show filmGenres;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart' show PickChip;
import '../today/track.dart' show TapPause;

const rulesHeading = 'Was ich vorschlage';

const _firstLeft = 5;

const _ages = {null: 'Alles', 16: 'bis 16', 12: 'bis 12'};

// Krieg hat bei Filmen und Serien eine andere Nummer
const _firstNever = {
  'Horror': {27},
  'Krieg': {10752, 10768},
  'Thriller': {53},
  'Krimi': {80},
  'Reality': {10764},
};

// true, wenn sich etwas geändert hat
Future<bool> showSuggestRules(BuildContext context, AppDb db) async {
  final FilmStand stand;
  final List<FilmMarkRow> left;
  try {
    (stand, left) = await (db.filmStand(), db.leftOutFilms()).wait;
  } catch (e) {
    logCause('Regeln für Vorschläge nicht geladen', e);
    if (context.mounted) snack(context, notSaved);
    return false;
  }
  if (!context.mounted) return false;
  var changed = false;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _RulesSheet(db, stand, left, () => changed = true),
  );
  return changed;
}

class _RulesSheet extends StatefulWidget {
  const _RulesSheet(this.db, this.stand, this.left, this.onChanged);

  final AppDb db;
  final FilmStand stand;
  final List<FilmMarkRow> left;
  final VoidCallback onChanged;

  @override
  State<_RulesSheet> createState() => _RulesSheetState();
}

class _RulesSheetState extends State<_RulesSheet> {
  late var _age = widget.stand.maxAge;
  late var _never = {...widget.stand.never};
  // was hier gerade zurückkam, bleibt bis zum Schließen stehen
  final _back = <String, Undo>{};
  final _taps = TapPause();
  var _allLeft = false;
  var _failed = false;

  late final _rest = [
    for (final genre in filmGenres())
      if (!_firstNever.values.any((numbers) => numbers.contains(genre.number))) genre,
  ]..sort((a, b) => a.name.compareTo(b.name));
  late var _allGenres = _rest.any((genre) => _never.contains(genre.number));

  Future<bool> _save(Future<void> Function() write) async {
    widget.onChanged();
    try {
      await write();
      if (mounted && _failed) setState(() => _failed = false);
      return true;
    } catch (e) {
      logCause('Regeln für Vorschläge nicht gespeichert', e);
      if (mounted) setState(() => _failed = true);
      return false;
    }
  }

  Future<void> _setAge(int? age) async {
    final old = _age;
    if (age == old) return;
    setState(() => _age = age);
    if (!await _save(() => widget.db.setFilmAge(age)) && mounted) setState(() => _age = old);
  }

  Future<void> _setNever(Set<int> numbers, bool on) async {
    final old = _never;
    setState(() => _never = on ? {...old, ...numbers} : old.difference(numbers));
    final never = _never;
    if (!await _save(() => widget.db.setFilmNever(never)) && mounted) setState(() => _never = old);
  }

  Future<void> _turn(FilmMarkRow mark) async {
    if (_taps.blocks(mark.id)) return;
    final again = _back[mark.id];
    Undo? undo;
    final saved = await _save(() async => again == null ? undo = await widget.db.dropFilmMark(mark.id) : await again());
    if (!saved) _taps.free(mark.id);
    if (!saved || !mounted) return;
    setState(() => undo == null ? _back.remove(mark.id) : _back[mark.id] = undo!);
  }

  Widget _chips(List<Widget> chips) => Wrap(spacing: 8, runSpacing: 8, children: chips);

  Widget _neverChip(String word, Set<int> numbers) =>
      PickChip(word, selected: _never.containsAll(numbers), onSelected: (on) => _setNever(numbers, on));

  Widget _more(String word, VoidCallback onPressed) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
      icon: Icon(Icons.unfold_more_rounded, size: iconSize(context)),
      label: Text(word),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final left = widget.left;
    return FormSheet(
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: () => closeRoute<void>(context),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Fertig'),
      ),
      children: [
        Semantics(header: true, child: Text(rulesHeading, style: type.headlineSmall)),
        const Heading('Altersfreigabe', padding: EdgeInsets.only(top: 12, bottom: 8)),
        _chips([
          for (final MapEntry(key: age, value: word) in _ages.entries)
            PickChip(word, selected: age == _age, onSelected: (_) => _setAge(age)),
        ]),
        if (_age != null) ...[
          const SizedBox(height: 8),
          Text(
            'Titel ohne bekannte Freigabe lasse ich dann auch weg.',
            style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
          ),
        ],
        const Heading('Nie vorschlagen'),
        _chips([
          for (final MapEntry(key: word, value: numbers) in _firstNever.entries) _neverChip(word, numbers),
          if (_allGenres)
            for (final genre in _rest) _neverChip(genre.name, {genre.number}),
        ]),
        if (!_allGenres) _more('Mehr Genres', () => setState(() => _allGenres = true)),
        if (left.isNotEmpty) ...[
          const Heading('Weggelassen'),
          for (final mark in _allLeft ? left : left.take(_firstLeft))
            _LeftOut(mark, back: _back.containsKey(mark.id), onTurn: () => _turn(mark)),
          if (!_allLeft && left.length > _firstLeft)
            _more('Alle ${left.length} zeigen', () => setState(() => _allLeft = true)),
        ],
      ],
    );
  }
}

class _LeftOut extends StatelessWidget {
  const _LeftOut(this.mark, {required this.back, required this.onTurn});

  final FilmMarkRow mark;
  final bool back;
  final VoidCallback onTurn;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final word = back ? 'Weglassen' : 'Doch wieder zeigen';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(mark.title, style: type.titleMedium),
                Text(
                  [mark.series ? 'Serie' : 'Film', if (mark.year case final year?) '$year'].join(' · '),
                  style: soft,
                ),
              ],
            ),
          ),
          if (back)
            Semantics(container: true, liveRegion: true, child: Text('Darf wieder vorkommen.', style: type.bodyMedium)),
          TextButton.icon(
            onPressed: onTurn,
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(back ? Icons.not_interested_rounded : Icons.undo_rounded, size: iconSize(context)),
            label: Text(word, semanticsLabel: '$word: ${mark.title}'),
          ),
        ],
      ),
    );
  }
}
