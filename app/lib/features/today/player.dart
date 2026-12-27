import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../proof/labels.dart';
import '../tasks/labels.dart';
import '../tasks/task_sym.dart';
import 'today.dart';
import 'track.dart';

const _swap = Duration(milliseconds: 180);

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, required this.next, required this.onCheck, required this.onOpen});

  // null heißt: alles für heute erledigt
  final TodayTask? next;
  final VoidCallback onCheck;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    final t = next;
    final step = t?.current;
    final focus = t?.focus;
    final key = t == null ? 'fertig' : '${t.task.id}/${step?.id}';

    final Widget text;
    if (t == null) {
      text = _Lines(key: ValueKey(key), big: 'Für heute geschafft.');
    } else if (step == null) {
      text = _Lines(
        key: ValueKey(key),
        big: t.task.title,
        // nur eine Zeile Platz, ein langes „Wenn“ verdrängte den Rest
        small: focus == null ? metaLine(t.task, t.due, t.day, cue: false) : runsText(focus.endsAt),
      );
    } else {
      text = _Lines(key: ValueKey(key), big: step.title, small: focus == null ? t.task.title : runsText(focus.endsAt));
    }

    return Semantics(
      container: true,
      label: t == null ? null : 'Als Nächstes:',
      child: Material(
        color: p.player,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, 10, 6, t == null ? 10 : 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  t == null
                      ? const Cover(apricot, size: 42, child: Icon(Icons.check_rounded, color: onCover, size: 22))
                      : AreaCover(t.task.area, size: 42, sym: taskSym(t.task.title)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: InkWell(
                      onTap: t == null ? null : onOpen,
                      borderRadius: const BorderRadius.all(Radius.circular(8)),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: ClipRect(
                          child: AnimatedSwitcher(
                            duration: still ? const Duration(milliseconds: 120) : _swap,
                            reverseDuration: Duration(milliseconds: still ? 80 : 120),
                            switchInCurve: easeOutStrong,
                            // der alte Text läuft rückwärts ab, mit flipped verschwindet er gleich zu Beginn
                            switchOutCurve: easeOutStrong.flipped,
                            layoutBuilder: (current, previous) =>
                                Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
                            transitionBuilder: (child, anim) => SlideTransition(
                              position: Tween(
                                begin: still ? Offset.zero : Offset(0, child.key == ValueKey(key) ? 0.6 : -0.6),
                                end: Offset.zero,
                              ).animate(anim),
                              child: FadeTransition(opacity: anim, child: child),
                            ),
                            child: text,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (t != null)
                    Semantics(
                      container: true,
                      button: true,
                      label: focus != null
                          ? focusOpenLabel(t.task.title)
                          : step == null
                          ? '${t.task.title} abhaken'
                          : 'Teilschritt ${step.title} abhaken',
                      onTap: onCheck,
                      excludeSemantics: true,
                      child: IconButton(
                        onPressed: onCheck,
                        style: IconButton.styleFrom(
                          backgroundColor: p.pill,
                          foregroundColor: p.onPill,
                          fixedSize: const Size(42, 42),
                          minimumSize: const Size(42, 42),
                          tapTargetSize: MaterialTapTargetSize.padded,
                        ),
                        icon: const Icon(Icons.check_rounded),
                      ),
                    ),
                ],
              ),
              if (t != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 8, 6, 10),
                  child: Segments(
                    key: ValueKey(t.task.id),
                    filled: t.steps.isEmpty ? const [false] : [for (final s in t.steps) t.stepDone(s)],
                    on: p.segOn,
                    off: p.seg,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Lines extends StatelessWidget {
  const _Lines({super.key, required this.big, this.small});

  final String big;
  final String? small;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(big, maxLines: 2, overflow: TextOverflow.ellipsis, style: type.titleMedium),
          if (small != null)
            Text(
              small!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodySmall!.copyWith(color: Palette.of(context).playerSoft),
            ),
        ],
      ),
    );
  }
}

class Segments extends StatelessWidget {
  const Segments({super.key, required this.filled, required this.on, required this.off, this.height = 4});

  final List<bool> filled;
  final Color on;
  final Color off;
  final double height;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return ExcludeSemantics(
      child: Row(
        children: [
          for (final (i, done) in filled.indexed) ...[
            if (i > 0) SizedBox(width: height < 5 ? 4 : 3),
            Expanded(
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: done ? 1 : 0),
                duration: still ? Duration.zero : _swap,
                curve: easeOutStrong,
                builder: (context, v, _) => CustomPaint(
                  size: Size.fromHeight(height),
                  painter: _Fill(v, on: on, off: off),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// nur neu malen statt jedes Frame neu layouten; die Radien bleiben dabei rund
class _Fill extends CustomPainter {
  _Fill(this.v, {required this.on, required this.off});

  final double v;
  final Color on;
  final Color off;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, r), Paint()..color = off);
    if (v > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & Size(size.width * v, size.height), r),
        Paint()..color = on,
      );
    }
  }

  @override
  bool shouldRepaint(_Fill old) => old.v != v || old.on != on || old.off != off;
}
