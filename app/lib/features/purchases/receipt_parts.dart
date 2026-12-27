import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/receipt.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../shell/section_card.dart';
import '../tasks/labels.dart' show clock;
import 'purchases.dart';

// Bon-Namen brechen um und werden nie gekürzt, sonst sieht „1,5“ aus wie „3,8“
class AmountRow extends StatelessWidget {
  const AmountRow({
    super.key,
    required this.title,
    this.meta = '',
    required this.cents,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 7),
  });

  final String title;
  final String meta;
  final int cents;
  final VoidCallback? onTap;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final beside = roomForSymbol(context);
    final sum = Text(
      euros(cents),
      softWrap: false,
      style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    );
    return Semantics(
      container: true,
      button: onTap != null,
      label: [title, spokenEuros(cents), if (meta.isNotEmpty) meta].join(', '),
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: onTap == null ? 0 : 56),
          child: Padding(
            padding: padding,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: type.titleMedium),
                      if (!beside) sum,
                      if (meta.isNotEmpty)
                        Text(meta, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
                    ],
                  ),
                ),
                if (beside) Padding(padding: const EdgeInsets.only(left: 12), child: sum),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String lineName(String raw, int cents) => raw.isEmpty ? 'Nicht lesbar' : receiptTitle(raw: raw, cents: cents);

class ReceiptHeader extends StatelessWidget {
  const ReceiptHeader({
    super.key,
    required this.shop,
    required this.day,
    required this.timeMin,
    required this.cents,
    required this.today,
    required this.onChange,
  });

  final String shop;
  final String day;
  final int? timeMin;
  // null, wenn auf dem Bon keine Summe zu lesen war
  final int? cents;
  final String today;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(shopName(shop), style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(
          [
            nearDay(day, today),
            if (timeMin case final min?) '${clock(min)}\u00a0Uhr',
            if (cents case final cents?) euros(cents),
          ].join(' · '),
          style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: onChange,
          icon: Icon(Icons.edit_rounded, size: iconSize(context)),
          label: const Text('Ändern', semanticsLabel: 'Laden, Tag und Summe ändern'),
        ),
      ],
    );
  }
}

// Pfand, Rabatt und Sonstiges je als eine Summe
List<Widget> sideSums(Iterable<(LineKind, int)> lines) {
  int? sum(LineKind kind) => lines.where((l) => l.$1 == kind).map((l) => l.$2).fold(null, (a, b) => (a ?? 0) + b);
  return [
    for (final (kind, word) in const [
      (LineKind.deposit, 'Pfand'),
      (LineKind.depositReturn, 'Pfand zurück'),
      (LineKind.discount, 'Rabatt'),
      (LineKind.other, 'Sonstiges'),
    ])
      if (sum(kind) case final cents?) AmountRow(title: word, cents: cents),
  ];
}
