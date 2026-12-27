import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import 'section_page.dart';

const groupHeading = EdgeInsets.fromLTRB(4, 14, 4, 8);

// Karte mit eigener Überschrift, etwa eine Kurve mit ihrem Satz darunter
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.heading, required this.children});

  final String heading;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(container: true, header: true, child: Text(heading, style: cardTitle(context))),
          for (final (i, c) in children.indexed) ...[SizedBox(height: i == 0 ? 10 : 8), c],
        ],
      ),
    );
  }
}

// ab hier nähme das Symbol langen Wörtern wie „Psychotherapie“ den Platz
bool roomForSymbol(BuildContext context) => MediaQuery.textScalerOf(context).scale(10) < 16;

TextStyle cardTitle(BuildContext context) =>
    Theme.of(context).textTheme.titleMedium!.copyWith(fontSize: 18, fontWeight: FontWeight.w800, height: 1.2);

class LoadFailed extends StatelessWidget {
  const LoadFailed({super.key, this.padding = EdgeInsets.zero, required this.onRetry});

  final EdgeInsets padding;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SoftNote('Das ließ sich gerade nicht laden. Deine Einträge sind noch da.'),
        OutlinedButton.icon(
          onPressed: onRetry,
          icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
          label: const Text('Noch mal versuchen'),
        ),
      ],
    ),
  );
}

// Vergangenes steht zugeklappt unter dem, was noch kommt
class Folded extends StatelessWidget {
  const Folded(this.title, {super.key, this.inset = 0, required this.children});

  final String title;
  final double inset;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final soft = Palette.of(context).inkSoft;
    return ExpansionTile(
      tilePadding: const EdgeInsets.symmetric(horizontal: 4),
      childrenPadding: EdgeInsets.fromLTRB(inset, 0, inset, 8),
      shape: const Border(),
      collapsedShape: const Border(),
      iconColor: soft,
      collapsedIconColor: soft,
      expansionAnimationStyle: modalMotion(context),
      title: Text(title, style: Theme.of(context).textTheme.titleMedium),
      children: children,
    );
  }
}

// leerer Abschnitt oder Hinweis, ohne Karte
class SoftNote extends StatelessWidget {
  const SoftNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
    child: Text(text, style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
  );
}
