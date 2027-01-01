import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';

// Karte aus Zeilen, die bis an den Rand tippbar sind
class Lines extends StatelessWidget {
  const Lines({super.key, required this.heading, this.top = const [], required this.rows, this.foot = const []});

  final String heading;
  final List<Widget> top;
  final List<Widget> rows;
  final List<Widget> foot;

  @override
  Widget build(BuildContext context) {
    Widget inset(Widget child) => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: child);
    return Panel(
      padding: const EdgeInsets.only(top: 14, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Semantics(container: true, header: true, child: Text(heading, style: cardTitle(context))),
          ),
          const SizedBox(height: 4),
          for (final child in top) inset(child),
          ...rows,
          for (final child in foot) inset(child),
        ],
      ),
    );
  }
}

class Line extends StatelessWidget {
  const Line({super.key, required this.title, required this.meta, this.spoken, this.edit = true, required this.onTap});

  final String title;
  final String meta;
  final String? spoken;
  // der Stift zeigt, dass ein Tipp ändert
  final bool edit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    return Semantics(
      container: true,
      button: true,
      label: spoken ?? '$title, $meta',
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                      Text(meta, style: type.bodySmall!.copyWith(color: soft)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Icon(
                  edit ? Icons.edit_rounded : Icons.chevron_right_rounded,
                  size: iconSize(context, edit ? 18 : 22),
                  color: soft,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
