import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/focus.dart';
import '../../data/health.dart' show Undo;
import '../../data/photo_files.dart';
import '../../data/proofs.dart';
import '../../theme.dart';
import '../../work/photo_runs.dart';
import '../../work/work.dart';
import '../today/today.dart' show askedProof;
import 'labels.dart';
import 'round_scope.dart';

// left: zurück, das Ergebnis wartet weiter; ticked: „Aufgabe abhaken“ getippt, auch wenn es nichts mehr abzuhaken gab
enum RoundEnd { left, closed, ticked }

Future<RoundEnd> showRoundDone(BuildContext context, AppDb db, DoneRound done) async {
  final runs = RoundScope.maybeOf(context)!.runs;
  Undo? undo;
  String? title;
  final closed = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) =>
          RoundDoneScreen(db: db, runs: runs, done: done, onTicked: (task, back) => (title, undo) = (task.title, back)),
    ),
  );
  if (title == null) return closed ?? false ? RoundEnd.closed : RoundEnd.left;
  if (context.mounted) {
    snack(
      context,
      undo == null ? 'Nichts abgehakt. Schau bei „$title“ noch mal nach.' : 'Erledigt: $title',
      undo: undo,
    );
  }
  return RoundEnd.ticked;
}

class RoundDoneScreen extends StatefulWidget {
  const RoundDoneScreen({super.key, required this.db, required this.runs, required this.done, required this.onTicked});

  final AppDb db;
  final PhotoRuns runs;
  final DoneRound done;
  final void Function(Task task, Undo? undo) onTicked;

  @override
  State<RoundDoneScreen> createState() => _RoundDoneScreenState();
}

class _RoundDoneScreenState extends State<RoundDoneScreen> {
  // null: keine Aufgabe, oder sie ist schon abgehakt
  Task? _task;
  var _loaded = false;
  var _busy = false;

  DoneRound get done => widget.done;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    Task? task;
    try {
      task = await widget.db.roundTask(done.id);
    } catch (e) {
      logCause('Aufgabe zur Runde nicht gelesen', e);
    }
    if (!mounted) return;
    setState(() {
      _task = task;
      _loaded = true;
    });
  }

  // Haushaltssachen in einem Raum fragen nie nach einem Nachweis
  Proof _proofFor(Task task) => switch (task.roomId == null ? askedProof(task) : Proof.none) {
    Proof.photo when done.latest != null => Proof.photo,
    Proof.timer when done.full => Proof.timer,
    _ => Proof.none,
  };

  Future<ProofDraft> _proof(Task task) async {
    switch (_proofFor(task)) {
      case Proof.photo:
        final latest = File('${widget.db.dir!.path}/${done.latest}');
        if (!await latest.exists()) return ProofDraft.none;
        return ProofDraft.photo(await PhotoFiles(widget.db.dir!).save(proofPhotos, await latest.readAsBytes()));
      case Proof.timer:
        return ProofDraft.timer(done.minutes);
      default:
        return ProofDraft.none;
    }
  }

  Future<void> _tick(Task task) => _leave(() async {
    final proof = await _proof(task);
    final Undo? undo;
    try {
      undo = await widget.db.tickRound(done, (await widget.db.prefs()).timeZone, proof);
    } catch (_) {
      await widget.db.dropPhotos([?proof.photo]);
      rethrow;
    }
    if (undo == null) await widget.db.dropPhotos([?proof.photo]);
    widget.onTicked(task, undo);
    try {
      await widget.runs.close(done.id);
    } catch (e) {
      // abgehakt ist es, das Ergebnis steht dann nur noch einmal da
      logCause('Ergebnis nach dem Abhaken nicht geschlossen', e);
    }
  });

  Future<void> _leave(Future<void> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await write();
      if (mounted) closeRoute(context, true);
    } catch (e) {
      logCause('Ergebnis nicht geschlossen', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    final task = _task;
    final icon = iconSize(context);
    const wide = Size.fromHeight(52);
    void close() => _leave(() => widget.runs.close(done.id));
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Deine Runde')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24) + sides,
          children: [
            Semantics(header: true, child: Text(donePraise(done), style: type.headlineSmall)),
            if (task != null) ...[
              const SizedBox(height: 4),
              Text(task.title, style: type.bodyLarge!.copyWith(color: soft)),
            ],
            if ((done.first, done.latest, widget.db.dir) case (final first?, final latest?, final dir?)) ...[
              const SizedBox(height: 20),
              _Pair(before: File('${dir.path}/$first'), after: File('${dir.path}/$latest')),
              const SizedBox(height: 16),
              if (_loaded)
                Text(
                  task != null && _proofFor(task) == Proof.photo
                      ? 'Hakst du ab, bleibt das letzte Foto als Nachweis. Sonst werden beide gelöscht.'
                      : 'Die Fotos werden danach gelöscht.',
                  style: type.bodySmall!.copyWith(color: soft),
                ),
            ],
          ],
        ),
        bottomNavigationBar: SafeArea(
          left: false,
          right: false,
          minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Padding(
            padding: sides,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // erst wenn klar ist, ob es etwas abzuhaken gibt, sonst rutscht „Fertig“ unter dem Finger weg
                if (_loaded && task != null) ...[
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _tick(task),
                    style: FilledButton.styleFrom(minimumSize: wide),
                    icon: Icon(Icons.check_rounded, size: icon),
                    label: const Text('Aufgabe abhaken'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : close,
                    style: OutlinedButton.styleFrom(minimumSize: wide),
                    icon: Icon(Icons.close_rounded, size: icon),
                    label: const Text('Fertig'),
                  ),
                ] else if (_loaded)
                  FilledButton.icon(
                    onPressed: _busy ? null : close,
                    style: FilledButton.styleFrom(minimumSize: wide),
                    icon: Icon(Icons.close_rounded, size: icon),
                    label: const Text('Fertig'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Pair extends StatelessWidget {
  const _Pair({required this.before, required this.after});

  final File before;
  final File after;

  @override
  Widget build(BuildContext context) {
    final shots = [_shot(context, before, 'Vorher'), _shot(context, after, 'Jetzt')];
    if (MediaQuery.textScalerOf(context).scale(10) >= 15) {
      return Column(children: [shots.first, const SizedBox(height: 16), shots.last]);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: shots.first),
        const SizedBox(width: 12),
        Expanded(child: shots.last),
      ],
    );
  }

  Widget _shot(BuildContext context, File photo, String word) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(child: Text(word, style: Theme.of(context).textTheme.titleMedium)),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: cardRadius,
          child: AspectRatio(
            aspectRatio: 3 / 4,
            child: ColoredBox(
              color: p.chip,
              child: Image.file(
                photo,
                fit: BoxFit.cover,
                semanticLabel: 'Foto: $word',
                cacheWidth: (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context)).round(),
                errorBuilder: (_, _, _) => Center(
                  child: Icon(Icons.image_not_supported_rounded, size: iconSize(context, 28), color: p.inkSoft),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
