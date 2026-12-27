import 'package:material_ui/material_ui.dart';

import '../../data/prices.dart';
import '../../src/rust/api/prices.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../purchases/purchases.dart' show packsText;
import '../shell/section_card.dart' show cardTitle;
import 'prices.dart';

// je verglichenem Laden, was in den Vergleich eingeht und was nicht
class ListPricesSheet extends StatelessWidget {
  const ListPricesSheet({super.key, required this.book, required this.names, required this.list});

  final PriceBook book;
  final Map<String, String> names;
  final ListPrices list;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    final packs = <String, int>{};
    for (final w in list.wanted) {
      packs.update(w.groceryId, (n) => n + w.packs, ifAbsent: () => w.packs);
    }
    final usual = shopOf(book, list.all.usualShop!);
    return FormSheet(
      foot: const SizedBox.shrink(),
      children: [
        Semantics(header: true, child: Text('Alle Sachen', style: type.headlineSmall)),
        for (final vs in list.all.others) ...[
          Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Semantics(
              header: true,
              child: Text('${shopOf(book, vs.shop)} und $usual', style: cardTitle(context)),
            ),
          ),
          for (final Counted(:groceryId, :usualCents, :otherCents) in vs.counted)
            _Thing(
              title: [names[groceryId]!, if (packs[groceryId]! > 1) packsText(packs[groceryId]!)].join(', '),
              prices: [(shopOf(book, vs.shop), otherCents), (usual, usualCents)],
            ),
          if (vs.skipped.isNotEmpty) const Heading('Zählt nicht mit', padding: EdgeInsets.only(top: 16)),
          for (final Skipped(:groceryId, :reason) in vs.skipped)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: MergeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(names[groceryId]!, style: type.bodyLarge),
                    Text(skipText(reason), style: type.bodySmall!.copyWith(color: soft)),
                  ],
                ),
              ),
            ),
        ],
        const SizedBox(height: 20),
        Text('Pfand und Rabatte sind nicht dabei.', style: type.bodyMedium!.copyWith(color: soft)),
      ],
    );
  }
}

class _Thing extends StatelessWidget {
  const _Thing({required this.title, required this.prices});

  final String title;
  final List<(String, int)> prices;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      label: [title, for (final (shop, cents) in prices) '$shop ${spokenEuros(cents)}'].join(', '),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: type.titleMedium),
            for (final (shop, cents) in prices)
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 12,
                children: [
                  Text(shop, style: type.bodyLarge),
                  Text(
                    euros(cents),
                    softWrap: false,
                    style: type.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
