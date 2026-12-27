import 'dart:math';

import 'package:flutter/semantics.dart' show FocusSemanticEvent;
import 'package:material_ui/material_ui.dart';

import '../../theme.dart';

Future<bool> askDiscard(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Änderungen verwerfen?'),
        content: const Text('Was du hier geändert hast, ist noch nicht gespeichert.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Weiter bearbeiten')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Verwerfen')),
        ],
      ),
    ) ??
    false;

// beim Speichern zu für Finger, TalkBack und Tastatur, sonst träfe das Schließen danach ein neues Fenster
class SaveScope extends StatelessWidget {
  const SaveScope({super.key, this.busy = false, required this.changed, this.onLeave, required this.child});

  final bool busy;
  final bool changed;
  // Zurück mit ungespeicherten Änderungen; ohne eigenes fragt es nach und geht zu
  final VoidCallback? onLeave;
  final Widget child;

  Future<void> _ask(BuildContext context) async {
    if (await askDiscard(context) && context.mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !changed && !busy,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && !busy) onLeave == null ? _ask(context) : onLeave!();
    },
    child: AbsorbPointer(
      absorbing: busy,
      child: ExcludeFocus(excluding: busy, child: child),
    ),
  );
}

// fehlt eine Pflichtangabe, fragt „Speichern“ dort nach, statt ohne Grund grau zu sein
class AskLine extends StatelessWidget {
  const AskLine(this.question, {super.key, this.about});

  final String question;
  // worum es geht, wenn es mehrere gibt
  final String? about;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (about case final about?) Text(about, style: type.titleMedium),
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(question, style: type.bodyLarge),
          ),
        ],
      ),
    );
  }
}

// erst nach dem setState rufen, das die Frage zeigt
Future<void> leadTo(GlobalKey line) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await WidgetsBinding.instance.endOfFrame;
  final there = line.currentContext;
  if (there == null || !there.mounted) return;
  await Scrollable.ensureVisible(
    there,
    // die Überschrift darüber und die Auswahl darunter sollen mit zu sehen sein
    alignment: 0.15,
    duration: MediaQuery.disableAnimationsOf(there) ? Duration.zero : const Duration(milliseconds: 250),
    curve: easeOutStrong,
  );
  await WidgetsBinding.instance.endOfFrame;
  if (there.mounted) there.findRenderObject()?.sendSemanticsEvent(const FocusSemanticEvent());
}

// Formular im Sheet: foot bleibt unter dem scrollenden Teil stehen, egal wie viel aufgeklappt ist
class FormSheet extends StatelessWidget {
  const FormSheet({
    super.key,
    required this.children,
    required this.foot,
    this.changed = false,
    this.busy = false,
    this.failed = false,
  });

  final List<Widget> children;
  final Widget foot;
  // fragt vor dem Schließen nach
  final bool changed;
  // solange gespeichert wird, geht es weder zu noch fragt es
  final bool busy;
  // eine Snackbar läge unter dem Sheet
  final bool failed;

  @override
  Widget build(BuildContext context) {
    return SaveScope(
      busy: busy,
      changed: changed,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                // läuft unten aus wie der Editor, statt halb abgeschnitten über dem Knopf zu hängen
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) => LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: const [Colors.black, Colors.transparent],
                    stops: [max(0, 1 - 24 / rect.height), 1],
                  ).createShader(rect),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
                  ),
                ),
              ),
              if (failed)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(notSaved, style: Theme.of(context).textTheme.bodyLarge),
                  ),
                ),
              Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 24), child: foot),
            ],
          ),
        ),
      ),
    );
  }
}
