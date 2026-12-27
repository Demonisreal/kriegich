import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import 'kcal.dart';
import 'macros.dart';

// nur für heute; kein Rest bis zum Ziel, der lüde zum Auffüllen ein
class KcalLine extends StatelessWidget {
  const KcalLine(this.today, {super.key});

  final KcalDay today;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final (:meals, :sum, :macros, :goal) = today;
    final gaps = [for (final m in meals) ?gapOf(m)];

    final over = sum.over == null ? null : '${thousands(sum.over!)} über dem Ziel';
    final aim = goal == null ? null : 'Ziel ${thousands(goal)}';
    final strong = TextStyle(fontWeight: FontWeight.w800, color: over == null ? p.ink : p.over);
    final soft = TextStyle(color: p.inkSoft);
    // Stücke, die nicht mitten im Wort umbrechen sollen
    String whole(String text) => text.replaceAll(' ', '\u00a0');

    return Padding(
      key: const ValueKey('kalorien'),
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!anyKnown(sum))
            Text('Kalorien für heute sind noch unbekannt.', style: type.bodyLarge)
          else
            Semantics(
              container: true,
              label: [
                ['Eingetragen: ${sumText(sum)}', ?over].join(', '),
                ?aim,
              ].map((s) => '$s.').join(' '),
              excludeSemantics: true,
              child: roomForSymbol(context)
                  ? Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: 'Eingetragen: ', style: soft),
                          TextSpan(text: whole(sumText(sum)), style: strong),
                          if (over != null) ...[
                            TextSpan(text: ', ', style: strong),
                            TextSpan(text: whole(over), style: strong),
                          ],
                          if (aim != null) ...[
                            TextSpan(text: ' · ', style: soft),
                            TextSpan(text: whole(aim), style: soft),
                          ],
                        ],
                      ),
                      style: type.bodyLarge,
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Eingetragen:', style: type.bodyLarge!.merge(soft)),
                        Text(sumText(sum), style: type.bodyLarge!.merge(strong)),
                        if (over != null) Text(over, style: type.bodyLarge!.merge(strong)),
                        if (aim != null) Text(aim, style: type.bodyLarge!.merge(soft)),
                      ],
                    ),
            ),
          if (gaps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text('Es fehlt: ${gaps.toSet().join(', ')}', style: type.bodySmall!.merge(soft)),
            ),
          if (anyMacro(macros))
            Padding(padding: const EdgeInsets.only(top: 10), child: MacroLines(macros))
          else if (anyKnown(sum))
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(macrosUnknown, style: type.bodySmall!.merge(soft)),
            ),
        ],
      ),
    );
  }
}
