import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../theme.dart';
import '../shell/section_page.dart' show Panel;
import '../tasks/labels.dart' show aboutMinutes;
import 'labels.dart';

// schließt sich, wenn die Zeit um ist; das Abhaken danach macht „Heute“
class FocusScreen extends StatefulWidget {
  const FocusScreen({
    super.key,
    required this.title,
    required this.cover,
    required this.startedAt,
    required this.minutes,
    required this.onTick,
    required this.onStop,
    this.now = DateTime.now,
  });

  final String title;
  final Widget cover;
  final DateTime startedAt;
  final int minutes;
  final Future<void> Function() onTick;
  final Future<void> Function() onStop;
  final DateTime Function() now;

  @override
  State<FocusScreen> createState() => _FocusScreenState();
}

class _FocusScreenState extends State<FocusScreen> {
  late final AppLifecycleListener _life;
  Timer? _next;
  bool _busy = false;

  DateTime get _end => widget.startedAt.add(Duration(minutes: widget.minutes));

  // nach einer verstellten Uhr nie mehr als die ganze Zeit
  Duration get _left {
    final whole = Duration(minutes: widget.minutes), left = _end.difference(widget.now());
    return left > whole ? whole : left;
  }

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onHide: () => _next?.cancel(), onShow: _turn);
    _arm();
  }

  @override
  void dispose() {
    _life.dispose();
    _next?.cancel();
    super.dispose();
  }

  void _arm() {
    _next?.cancel();
    final ms = _left.inMilliseconds;
    // bis die nächste Minute voll ist, damit die Zahl nur einmal je Minute springt
    _next = Timer(Duration(milliseconds: ms <= 0 ? 0 : (ms - 1) % Duration.millisecondsPerMinute + 1), _turn);
  }

  void _turn() {
    if (!mounted) return;
    if (_left > Duration.zero) {
      setState(() {});
      _arm();
    } else if (!_busy) {
      closeRoute<void>(context);
    }
  }

  Future<void> _leave(Future<void> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await write();
      if (mounted) closeRoute<void>(context);
    } catch (e) {
      logCause('Timer nicht beendet', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
      _turn();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final secs = max(1, (_left.inMilliseconds / 1000).ceil());
    // nur volle Minuten, der Balken steht dazwischen still
    final gone = widget.minutes - (secs / 60).ceil();
    final sides = sideInset(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Timer')),
      body: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Colors.black, Colors.transparent],
          stops: [max(0, 1 - 24 / rect.height), 1],
        ).createShader(rect),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24) + sides,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: ExcludeSemantics(child: widget.cover),
            ),
            const SizedBox(height: 20),
            Semantics(header: true, child: Text(widget.title, style: type.headlineSmall)),
            const SizedBox(height: 16),
            Panel(
              due: true,
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(aboutMinutes(secs), style: type.displaySmall),
                  const SizedBox(height: 4),
                  Text(
                    untilText(_end),
                    style: type.bodyLarge!.copyWith(
                      color: p.playerSoft,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(height: 16),
                  _Bar(gone / widget.minutes),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Leg das Handy ruhig weg. Ist die Zeit um, hakt Kriegich beim nächsten Öffnen ab.',
              style: type.bodyLarge!.copyWith(color: p.inkSoft),
            ),
          ],
        ),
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
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _leave(widget.onTick),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: Icon(Icons.check_rounded, size: icon),
                label: const Text('Jetzt abhaken'),
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: _busy ? null : () => _leave(widget.onStop),
                icon: Icon(Icons.close_rounded, size: icon),
                label: const Text('Timer abbrechen'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar(this.share);

  final double share;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: share),
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 160),
        curve: easeOutStrong,
        builder: (_, filled, _) => LinearProgressIndicator(
          value: filled,
          minHeight: 4,
          borderRadius: const BorderRadius.all(Radius.circular(2)),
          color: p.segOn,
          backgroundColor: p.seg,
        ),
      ),
    );
  }
}
