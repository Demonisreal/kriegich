import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart' show ClothRow;
import '../../src/rust/api/wardrobe.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import 'cut_outs.dart';
import 'outfit_picture.dart';
import 'wardrobe.dart';

const _side = EdgeInsets.symmetric(horizontal: 16);

// „Sachen“ als Zeilen für eine Seite mit inset 0, den Filter hält sie selbst; die erste Zeile ist immer der Filter
List<Widget> clothesRows(
  BuildContext context, {
  required List<ClothRow> clothes,
  required CutOuts cuts,
  required Set<String> dirty,
  required Set<String> wornToday,
  required ClothPart? part,
  required ValueChanged<ClothPart?> onPart,
  required ValueChanged<ClothRow> onOpen,
}) {
  if (clothes.isEmpty) return const [];
  final byPart = {
    for (final p in ClothPart.values)
      if (clothes.where((c) => c.part == p).toList() case final own when own.isNotEmpty) p: own,
  };
  // das letzte Teil dieser Art kann inzwischen weggegeben sein
  final only = byPart.containsKey(part) ? part : null;
  // zu dritt passt „Übergangsjacke“ nur bei normaler Schrift in eine Zeile
  final beside = switch (MediaQuery.textScalerOf(context).scale(10)) {
    <= 10 => 3,
    < 16 => 2,
    _ => 1,
  };
  Widget tile(ClothRow c) => _Tile(
    key: ValueKey(c.id),
    cloth: c,
    cuts: cuts,
    worn: wornToday.contains(c.id),
    basket: dirty.contains(c.id) && !wornToday.contains(c.id),
    lying: beside == 1,
    onOpen: () => onOpen(c),
  );
  return [
    // läuft bis an den Rand, damit klar ist, dass es seitlich weitergeht
    SingleChildScrollView(
      key: const PageStorageKey('arten'),
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      padding: _side + const EdgeInsets.only(bottom: 12),
      child: Row(
        spacing: 8,
        children: [
          PickChip('Alle', selected: only == null, onSelected: (_) => onPart(null)),
          for (final p in byPart.keys) PickChip(partHeadings[p]!, selected: only == p, onSelected: (_) => onPart(p)),
        ],
      ),
    ),
    for (final MapEntry(key: p, value: own) in byPart.entries)
      if (only == null || only == p) ...[
        if (only == null) Heading(partHeadings[p]!, padding: groupHeading + _side) else const SizedBox(height: 8),
        for (var i = 0; i < own.length; i += beside)
          Padding(
            padding: _side + const EdgeInsets.only(bottom: 8),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  for (final c in own.sublist(i, math.min(i + beside, own.length))) Expanded(child: tile(c)),
                  for (var gap = own.length - i; gap < beside; gap++) const Spacer(),
                ],
              ),
            ),
          ),
      ],
  ];
}

class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.cloth,
    required this.cuts,
    required this.worn,
    required this.basket,
    required this.lying,
    required this.onOpen,
  });

  final ClothRow cloth;
  final CutOuts cuts;
  final bool worn;
  final bool basket;
  // Bild links, Name rechts
  final bool lying;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final picture = SizedBox(
      width: 84,
      height: 92,
      child: Opacity(
        opacity: basket ? 0.42 : 1,
        child: ClothPicture(cloth: cloth, cuts: cuts),
      ),
    );
    final name = Text(
      cloth.name,
      maxLines: lying ? 3 : 2,
      overflow: TextOverflow.ellipsis,
      textAlign: lying ? TextAlign.start : TextAlign.center,
      style: Theme.of(context).textTheme.labelSmall!.copyWith(height: 1.25),
    );
    return Semantics(
      container: true,
      button: true,
      label: [cloth.name, if (worn) 'heute an', if (basket) 'im Wäschekorb'].join(', '),
      excludeSemantics: true,
      onTap: onOpen,
      child: Material(
        color: p.chip,
        borderRadius: cardRadius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Stack(
            children: [
              if (lying)
                Padding(
                  padding: EdgeInsets.fromLTRB(10, 8, basket ? 44 : 14, 8),
                  child: Row(
                    spacing: 14,
                    children: [
                      picture,
                      Expanded(child: name),
                    ],
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 10, 4, 9),
                  child: Column(
                    spacing: 7,
                    children: [
                      Center(child: picture),
                      // ein einzelnes langes Wort bräche sonst mittendrin um, zu klein soll es aber auch nicht werden
                      cloth.name.contains(RegExp('[ -]'))
                          ? name
                          : FittedBox(
                              fit: BoxFit.scaleDown,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(maxWidth: withText(context, 120)),
                                child: name,
                              ),
                            ),
                    ],
                  ),
                ),
              if (basket)
                PositionedDirectional(
                  top: 7,
                  end: 7,
                  child: Icon(Icons.local_laundry_service_rounded, size: lying ? 28 : 18, color: p.inkSoft),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
