import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../history/form_sheet.dart' show SaveScope;

// Seite zum Bearbeiten: Karten, unten fest „Speichern“, vor dem Verwerfen eine Frage
class EditorPage extends StatelessWidget {
  const EditorPage({
    super.key,
    required this.title,
    required this.changed,
    this.missing,
    required this.onSave,
    required this.children,
  });

  final String title;
  final bool changed;
  // was vor dem Speichern noch fehlt
  final String? missing;
  // null sperrt Knopf und Zurück, solange gespeichert wird
  final VoidCallback? onSave;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    return SaveScope(
      busy: onSave == null,
      changed: changed,
      child: Scaffold(
        appBar: AppBar(title: Text(title)),
        body: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [Colors.black, Colors.transparent],
            stops: [1 - 24 / rect.height, 1],
          ).createShader(rect),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sides, children: children),
        ),
        // sitzt über der Tastatur, sonst ist „Speichern“ beim Tippen nicht erreichbar
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Padding(
              padding: sides,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (missing case final missing?) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        missing,
                        style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FilledButton.icon(
                    onPressed: onSave,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    icon: Icon(Icons.check_rounded, size: iconSize(context)),
                    label: const Text('Speichern'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// was eine Seite nach dem Zurück sagt und wie es sich zurücknehmen lässt
typedef Change = ({String text, Future<void> Function() undo});
