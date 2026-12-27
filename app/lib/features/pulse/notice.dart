import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../shell/section_page.dart';

typedef NoticeAction = ({String name, String? spoken, IconData icon, VoidCallback tap});

// ein Satz und höchstens ein Knopf; ohne card steht er schon in einer Karte
class Notice extends StatelessWidget {
  const Notice(this.text, {super.key, this.note, this.action, this.first = false, this.card = true});

  final String text;
  final String? note;
  final NoticeAction? action;
  // das Einzige, was es auf der Seite zu tun gibt
  final bool first;
  final bool card;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final said = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(container: true, liveRegion: true, child: Text(text, style: type.bodyLarge)),
        if (note case final note?) ...[
          const SizedBox(height: 8),
          Text(note, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
        ],
        if (action case (:final name, :final spoken, :final icon, :final tap)) ...[
          const SizedBox(height: 12),
          (first ? FilledButton.icon : OutlinedButton.icon)(
            onPressed: tap,
            icon: Icon(icon, size: iconSize(context)),
            label: Text(name, semanticsLabel: spoken),
          ),
        ],
      ],
    );
    if (!card) return said;
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: SizedBox(width: double.infinity, child: said),
    );
  }
}
