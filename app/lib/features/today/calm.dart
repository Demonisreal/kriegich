import 'package:material_ui/material_ui.dart';

// steht da, wo sonst die Aufgaben stehen
class CalmList extends StatelessWidget {
  const CalmList({super.key, required this.text, required this.buttons});

  final String text;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: Theme.of(context).textTheme.bodyLarge),
        // Textknöpfe haben 12 Innenabstand, so fluchten sie mit dem Satz darüber
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Wrap(children: buttons),
        ),
      ],
    ),
  );
}
