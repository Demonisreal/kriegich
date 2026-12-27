import 'package:material_ui/material_ui.dart';

import '../../data/db.dart' show PairRow;
import '../../pair/ledger.dart';
import '../../pair/together.dart';
import '../../theme.dart';
import '../../update/update_screen.dart';
import '../account/connect_parts.dart';
import '../account/server_scope.dart';
import '../shell/section_page.dart' show Panel;
import 'pair.dart';

// was gerade mit der gemeinsamen Liste ist, sonst nichts
class PairNote extends StatelessWidget {
  const PairNote(this.together, this.pair, {super.key, this.onAgain});

  final Together together;
  final PairRow? pair;
  // null auf der Seite selbst, dort steht „Jemanden einladen“ gleich darunter
  final VoidCallback? onAgain;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: together,
    builder: (context, _) {
      final pair = this.pair;
      if (pair == null || pair.state == PairState.waiting) return const SizedBox.shrink();
      if (pair.state == PairState.ended) {
        return _panel('Ihr seid nicht mehr verbunden. Deine Liste bleibt, wie sie ist.', [
          if (onAgain != null) blackPill(context, 'Neu verbinden', Icons.link_rounded, onAgain),
          greyPill(context, 'Schließen', Icons.close_rounded, together.close),
        ]);
      }
      final updates = ServerScope.maybeOf(context)?.updates;
      return switch (together) {
        Together(trouble: PairTrouble.offline) => _panel(
          'Kein Netz. Was du änderst, kommt später auf dem anderen Handy an.',
        ),
        Together(trouble: PairTrouble.unreachable) => _panel(
          'Die gemeinsame Liste ist gerade nicht erreichbar. Deine Einträge sind da.',
        ),
        Together(newer: true) => _panel('Auf dem anderen Handy läuft eine neuere Version. Hol dir das Update.', [
          if (updates != null)
            blackPill(
              context,
              'Nach Update suchen',
              Icons.system_update_rounded,
              () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => UpdateScreen(updates))),
            ),
        ]),
        Together(worn: true) => _panel(
          'Der Server nimmt für diese Verbindung nichts Neues mehr an. Beendet sie und verbindet euch neu.',
        ),
        Together(full: true) => _panel('$listFull Nimm etwas herunter, dann kommt der Rest nach.'),
        Together(fetched: false) when pair.cursor == 0 => _panel('Die gemeinsame Liste wird geholt.'),
        _ => const SizedBox.shrink(),
      };
    },
  );

  Widget _panel(String text, [List<Widget> buttons = const []]) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Say(text),
        if (buttons.isNotEmpty) ...[const SizedBox(height: 8), Acts(buttons)],
      ],
    ),
  );
}

// TalkBack hört es schon am Haken
class SharedMark extends StatelessWidget {
  const SharedMark({super.key});

  @override
  Widget build(BuildContext context) {
    final soft = Palette.of(context).inkSoft;
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.group_rounded, size: iconSize(context, 16), color: soft),
            const SizedBox(width: 4),
            Text('gemeinsam', style: Theme.of(context).textTheme.labelSmall!.copyWith(color: soft)),
          ],
        ),
      ),
    );
  }
}
