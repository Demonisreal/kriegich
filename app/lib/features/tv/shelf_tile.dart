import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/shelf.dart' show ShelfTitle;
import '../../theme.dart';
import '../../tv/poster_store.dart';
import '../../tv/tv_title.dart';
import '../shell/section_card.dart';
import 'poster.dart';
import 'tv.dart';

const _gap = 8.0;
const _plate = 104.0;

// null heißt: untereinander, für Plakate nebeneinander ist die Schrift zu groß oder der Platz zu schmal
int? shelfColumns(BuildContext context) {
  final wide = MediaQuery.widthOf(context);
  if (MediaQuery.textScalerOf(context).scale(10) >= 13 || wide < 340) return null;
  return (wide - sideInset(context).horizontal - 32 + _gap) ~/ (_plate + _gap);
}

ImageProvider? posterOf(PosterStore store, TvTitle title) =>
    title.cover == null ? null : PosterImage(store, (itemId: title.id, tag: title.cover!));

String _spoken(ShelfTitle title) => [
  title.name,
  kindWord(title),
  if (title.year case final year?) '$year',
  progressWord(title).toLowerCase(),
  'ansehen',
].join(', ');

class ShelfRow extends StatelessWidget {
  const ShelfRow(this.titles, {super.key, required this.columns, required this.posters, required this.onOpen});

  final List<TvTitle> titles;
  final int columns;
  final PosterStore posters;
  final ValueChanged<TvTitle> onOpen;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: LayoutBuilder(
      builder: (context, room) {
        final width = (room.maxWidth - _gap * (columns - 1)) / columns;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: _gap,
          children: [for (final title in titles) SizedBox(width: width, child: _tile(context, title, width))],
        );
      },
    ),
  );

  Widget _tile(BuildContext context, TvTitle title, double width) {
    final p = Palette.of(context);
    final words = Theme.of(context).textTheme.bodySmall!.copyWith(fontWeight: FontWeight.w700, height: 1.2);
    // immer zwei Zeilen hoch, sonst stünden die Knöpfe einer Reihe verschieden tief
    final tall = MediaQuery.textScalerOf(context).scale(words.fontSize!) * words.height! * 2 + 16;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        ClipRRect(
          borderRadius: coverRadius,
          child: Poster(posterOf(posters, title), width: width, ground: p.chip),
        ),
        Semantics(
          button: true,
          label: _spoken(title.facts),
          excludeSemantics: true,
          onTap: () => onOpen(title),
          child: Material(
            color: p.chip,
            borderRadius: coverRadius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => onOpen(title),
              child: Container(
                height: tall < 48 ? 48 : tall,
                padding: const EdgeInsets.only(left: 8, right: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(title.facts.name, style: words, maxLines: 2, overflow: TextOverflow.ellipsis),
                    ),
                    Icon(Icons.chevron_right_rounded, size: iconSize(context, 18)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class ShelfLine extends StatelessWidget {
  const ShelfLine(this.title, {super.key, required this.posters, required this.onOpen});

  final TvTitle title;
  final PosterStore posters;
  final ValueChanged<TvTitle> onOpen;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final facts = title.facts;
    final button = OutlinedButton.icon(
      onPressed: () => onOpen(title),
      icon: Icon(Icons.chevron_right_rounded, size: iconSize(context)),
      label: Text('Ansehen', semanticsLabel: _spoken(facts)),
    );
    final beside = roomForSymbol(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: coverRadius,
                child: Poster(posterOf(posters, title), width: 72, ground: p.chip),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // der Knopf sagt beides noch einmal
                    ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(facts.name, style: cardTitle(context)),
                          const SizedBox(height: 2),
                          Text(
                            [kindWord(facts), if (facts.year case final year?) '$year'].join(' · '),
                            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft),
                          ),
                        ],
                      ),
                    ),
                    if (beside) ...[const SizedBox(height: 10), button],
                  ],
                ),
              ),
            ],
          ),
          if (!beside) button,
        ],
      ),
    );
  }
}
