import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show HorizontalDragGestureRecognizer;
import 'package:flutter/physics.dart' show FrictionSimulation, Tolerance;
import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import 'eye.dart';
import 'pen.dart';
import 'scene_painter.dart';

const _round = 2 * math.pi;
const _step = _round / 8;

// der schnellste Wisch steht nach gut sechs Zehntelsekunden
const _drag = .0005;
const _fastest = 7.0;

/// Woher man gerade schaut. Finger, Knöpfe und Nachlauf bewegen dieselbe Kamera.
class Turning extends ChangeNotifier implements ValueListenable<Eye> {
  Turning({
    required TickerProvider vsync,
    required this.eyeAt,
    required this.words,
    this.start = 0,
    this.level = .12,
    this.low = .05,
    this.high = .6,
  }) : _run = AnimationController.unbounded(vsync: vsync) {
    side = ValueNotifier(_sideOf(start));
    _run.addListener(() => _look(_way(_run.value)));
  }

  final Eye Function(double turn, double tilt) eyeAt;

  /// Satz für TalkBack zu einer der acht Richtungen, 0 ist vorn, dann rechts herum.
  final String Function(int side) words;

  final double start;
  final double level;
  final double low;
  final double high;

  final AnimationController _run;
  late (double, double) Function(double) _way;
  late var _turn = start;
  late var _tilt = level;
  double? _goal;

  /// Ob es etwas zurückzudrehen gibt.
  final away = ValueNotifier(false);
  late final ValueNotifier<int> side;

  double get turn => _turn;
  double get tilt => _tilt;

  @override
  Eye get value => eyeAt(_turn, _tilt);

  static int _sideOf(double turn) => (turn / _step).round() % 8;

  // kürzester Weg, sonst liefe die Kamera nach drei Runden dreimal zurück
  static double _short(double way) => way - (way / _round).round() * _round;

  void _look((double, double) at) {
    final (turn, tilt) = (at.$1, at.$2.clamp(low, high));
    if (turn == _turn && tilt == _tilt) return;
    _turn = turn;
    _tilt = tilt;
    away.value = _short(turn - start).abs() > .03 || (tilt - level).abs() > .03;
    side.value = _sideOf(turn);
    notifyListeners();
  }

  void hold() {
    _run.stop();
    _goal = null;
  }

  void by(double turn, double tilt) {
    hold();
    _look((_turn + turn, _tilt + tilt));
  }

  void fling(double speed) {
    hold();
    final tilt = _tilt;
    _way = (turn) => (turn, tilt);
    _run.animateWith(
      FrictionSimulation(_drag, _turn, speed.clamp(-_fastest, _fastest), tolerance: const Tolerance(velocity: .05)),
    );
  }

  int next({required bool still}) {
    final goal = (((_goal ?? _turn) + _step / 2) / _step).floor() * _step + _step;
    _go(goal, _tilt, still: still);
    return _sideOf(goal);
  }

  int back({required bool still}) {
    _go(_turn + _short(start - _turn), level, still: still);
    return _sideOf(start);
  }

  void _go(double turn, double tilt, {required bool still}) {
    hold();
    if (still) return _look((turn, tilt));
    _goal = turn;
    final (fromTurn, fromTilt) = (_turn, _tilt);
    _way = (t) => (fromTurn + (turn - fromTurn) * t, fromTilt + (tilt - fromTilt) * t);
    // eine halbe Drehung in 250 ms wäre ein Ruck
    final ms = 250 + 150 * ((turn - fromTurn).abs() / math.pi).clamp(0, 1);
    _run
      ..value = 0
      ..animateTo(
        1,
        duration: Duration(milliseconds: ms.round()),
        curve: easeOutStrong,
      );
  }

  @override
  void dispose() {
    _run.dispose();
    away.dispose();
    side.dispose();
    super.dispose();
  }
}

/// Zeigt [scene] und dreht sie waagerecht mit dem Finger, senkrecht scrollt die Seite weiter.
class TurnView extends StatefulWidget {
  const TurnView({super.key, required this.turning, required this.scene, required this.sky, this.label, this.over});

  final Turning turning;

  /// Solange sie noch gebaut wird null, dann steht nur [sky] da.
  final List<Drawn>? scene;
  final Color sky;

  /// Ohne Satz bleibt das Bild für TalkBack stumm, [over] nicht.
  final String? label;

  /// Liegt über der Szene und dreht nicht von selbst mit, der Finger dreht auch darauf.
  final Widget? over;

  @override
  State<TurnView> createState() => _TurnViewState();
}

class _TurnViewState extends State<TurnView> with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(vsync: this, duration: const Duration(milliseconds: 200), value: 1)
    ..addStatusListener((s) {
      if (s.isCompleted) setState(() => _before = null);
    });
  late final _seen = CurvedAnimation(parent: _fade, curve: easeOutStrong);
  TurnView? _before;
  var _lastY = 0.0;

  Turning get _turning => widget.turning;

  @override
  void didUpdateWidget(TurnView old) {
    super.didUpdateWidget(old);
    if (old.scene == widget.scene) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _before = null;
      _fade.value = 1;
    } else {
      _before = old;
      _fade.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _seen.dispose();
    _fade.dispose();
    super.dispose();
  }

  // über die ganze Breite eine halbe Drehung, was vorn ist folgt dem Finger
  double _turned(double dx) => -dx / context.size!.width * math.pi;

  void _drag(DragUpdateDetails d) {
    final y = d.globalPosition.dy;
    _turning.by(_turned(d.delta.dx), (y - _lastY) / context.size!.width * 1.2);
    _lastY = y;
  }

  void _release(DragEndDetails d) {
    if (!MediaQuery.disableAnimationsOf(context)) _turning.fling(_turned(d.velocity.pixelsPerSecond.dx));
  }

  Widget _layer(TurnView of) => RepaintBoundary(
    key: ObjectKey(of.scene),
    child: switch (of.scene) {
      null => ColoredBox(color: of.sky),
      final scene => CustomPaint(
        painter: ScenePainter(scene: scene, eye: of.turning, sky: of.sky),
        size: Size.infinite,
      ),
    },
  );

  @override
  Widget build(BuildContext context) {
    final eye = _turning.value;
    final layers = Stack(
      fit: StackFit.expand,
      children: [
        if (_before case final before?) _layer(before),
        FadeTransition(opacity: _seen, child: _layer(widget)),
        ?widget.over,
      ],
    );
    return AspectRatio(
      aspectRatio: eye.width / eye.height,
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        gestures: {
          _Sideways: GestureRecognizerFactoryWithHandlers<_Sideways>(
            _Sideways.new,
            (sideways) => sideways
              ..rim = MediaQuery.systemGestureInsetsOf(context)
              ..screen = MediaQuery.widthOf(context)
              ..onDown = ((_) => _turning.hold())
              ..onStart = ((d) => _lastY = d.globalPosition.dy)
              ..onUpdate = _drag
              ..onEnd = _release,
          ),
        },
        child: switch (widget.label) {
          null => layers,
          final label => ValueListenableBuilder(
            valueListenable: _turning.side,
            builder: (context, side, layers) => Semantics(
              container: true,
              explicitChildNodes: widget.over != null,
              image: true,
              label: '$label ${_turning.words(side)}',
              child: layers,
            ),
            child: layers,
          ),
        },
      ),
    );
  }
}

// am Rand gehört der Finger der Zurück-Geste von Android
class _Sideways extends HorizontalDragGestureRecognizer {
  var rim = EdgeInsets.zero;
  var screen = double.infinity;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.position.dx >= rim.left && event.position.dx <= screen - rim.right && super.isPointerAllowed(event);
}

/// Dasselbe zum Antippen. „Zurückdrehen“ hält seinen Platz frei, damit beim Drehen nichts rutscht.
class TurnButtons extends StatelessWidget {
  const TurnButtons(this.turning, {super.key});

  final Turning turning;

  @override
  Widget build(BuildContext context) {
    void press(int Function({required bool still}) turn) {
      final side = turn(still: MediaQuery.disableAnimationsOf(context));
      unawaited(SemanticsService.sendAnnouncement(View.of(context), turning.words(side), TextDirection.ltr));
    }

    return Wrap(
      spacing: 4,
      children: [
        TextButton.icon(
          onPressed: () => press(turning.next),
          icon: Icon(Icons.threesixty_rounded, size: iconSize(context)),
          label: const Text('Drehen'),
        ),
        ValueListenableBuilder(
          valueListenable: turning.away,
          builder: (context, away, button) => Visibility(
            visible: away,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: button!,
          ),
          child: TextButton.icon(
            onPressed: () => press(turning.back),
            icon: Icon(Icons.undo_rounded, size: iconSize(context)),
            label: const Text('Zurückdrehen'),
          ),
        ),
      ],
    );
  }
}
