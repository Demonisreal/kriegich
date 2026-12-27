import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/proofs.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';
import 'labels.dart';

// hakt ab; wirft, wenn es nicht geschrieben ist
typedef WriteProof = Future<void> Function(ProofDraft proof);

typedef Hold = Future<void> Function(Future<void> writing);

// true: abgehakt, auch wenn das Blatt weg ist, bevor es geschrieben war
Future<bool> openProofSheet(BuildContext context, Widget Function(Hold hold) sheet) async {
  Future<bool>? ticked;
  Future<void> hold(Future<void> writing) {
    ticked = writing.then((_) => true, onError: (_) => false);
    return writing;
  }

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => sheet(hold),
  );
  return await ticked ?? false;
}

Future<bool> showNoteSheet(BuildContext context, {required String title, required WriteProof write}) =>
    openProofSheet(context, (hold) => NoteSheet(title: title, write: (proof) => hold(write(proof))));

class ProofTitle extends StatelessWidget {
  const ProofTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) =>
      Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.headlineSmall));
}

class NoteSheet extends StatefulWidget {
  const NoteSheet({super.key, required this.title, required this.write});

  final String title;
  final WriteProof write;

  @override
  State<NoteSheet> createState() => _NoteSheetState();
}

class _NoteSheetState extends State<NoteSheet> {
  final _note = TextEditingController();
  bool _busy = false;
  bool _failed = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.write(ProofDraft.note(_note.text));
      if (mounted) closeRoute<void>(context);
    } catch (e) {
      logCause('Notiz nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: _note,
      builder: (context, _) => FormSheet(
        changed: _note.text.trim().isNotEmpty,
        busy: _busy,
        failed: _failed,
        foot: FilledButton.icon(
          onPressed: _busy ? null : _done,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          icon: Icon(Icons.check_rounded, size: iconSize(context)),
          label: const Text('Abhaken'),
        ),
        children: [
          ProofTitle(widget.title),
          const SizedBox(height: 16),
          FillChips(names: noteChips, text: _note),
          Semantics(
            label: 'Notiz',
            child: TextField(
              controller: _note,
              minLines: 1,
              maxLines: 4,
              inputFormatters: [LengthLimitingTextInputFormatter(280)],
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Was hast du gemacht?'),
            ),
          ),
          const SizedBox(height: 8),
          Text('Mit Notiz zählt es doppelt.', style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
        ],
      ),
    );
  }
}

// running: Titel der Aufgabe, für die schon ein Timer läuft
Future<bool> showTimerSheet(
  BuildContext context, {
  required String title,
  required int minutes,
  String? running,
  bool round = false,
  required Future<void> Function() start,
  required WriteProof write,
}) => openProofSheet(
  context,
  (hold) => TimerSheet(
    title: title,
    minutes: minutes,
    running: running,
    round: round,
    start: start,
    write: (proof) => hold(write(proof)),
  ),
);

class TimerSheet extends StatefulWidget {
  const TimerSheet({
    super.key,
    required this.title,
    required this.minutes,
    this.running,
    this.round = false,
    required this.start,
    required this.write,
  });

  final String title;
  final int minutes;
  final String? running;
  // eine Aufräum-Runde läuft
  final bool round;
  final Future<void> Function() start;
  final WriteProof write;

  @override
  State<TimerSheet> createState() => _TimerSheetState();
}

class _TimerSheetState extends State<TimerSheet> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _do(Future<void> Function() step) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await step();
      if (mounted) closeRoute<void>(context);
    } catch (e) {
      logCause('Timer nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final running = widget.running;
    return FormSheet(
      busy: _busy,
      failed: _failed,
      foot: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (running == null && !widget.round) ...[
            FilledButton.icon(
              onPressed: _busy ? null : () => _do(widget.start),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(Icons.play_arrow_rounded, size: icon),
              label: const Text('Los'),
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _do(() => widget.write(ProofDraft.none)),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.check_rounded, size: icon),
            label: const Text('Ohne Timer abhaken'),
          ),
        ],
      ),
      children: [
        ProofTitle(widget.title),
        const SizedBox(height: 8),
        Text(
          widget.round
              ? 'Gerade läuft schon eine Aufräum-Runde.'
              : running == null
              ? '${minutesWord(widget.minutes)}. Danach hakt Kriegich die Aufgabe ab, sobald du die App öffnest.'
              : 'Gerade läuft schon ein Timer für „$running“.',
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      ],
    );
  }
}
