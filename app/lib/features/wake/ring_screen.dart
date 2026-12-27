import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../wake/wake.dart';
import '../tasks/labels.dart';
import '../today/track.dart';
import 'labels.dart' show ringClock;
import 'lens.dart';

typedef RingTarget = ({String name, List<Float32List> refs, double threshold, List<File> photos});

enum _End { photo, escape, emergency }

const _swap = Duration(milliseconds: 180);

class RingScreen extends StatefulWidget {
  const RingScreen({
    super.key,
    required this.target,
    required this.escape,
    required this.emergencyLeft,
    required this.quietUntil,
    required this.ended,
    required this.escapeAt,
    required this.vision,
    required this.stop,
    this.lens = CameraLens.new,
    this.now = DateTime.now,
  });

  // null: Gegenstand fehlt oder passt nicht zum Modell, dann bleibt nur der Notausgang
  final RingTarget? target;
  final ValueListenable<bool> escape;
  // null: Kotlin konnte den Stand nicht nennen
  final int? emergencyLeft;
  // Pause in einer Reihe: Zeitpunkt der nächsten Weckzeit, null heißt, es klingelt
  final ValueListenable<int?> quietUntil;
  // das Klingeln ist vorbei, egal wodurch
  final ValueListenable<bool> ended;
  // ab dann ist „Geht heute nicht“ da; als feste Uhrzeit, ein Countdown würde drängeln
  final DateTime escapeAt;
  final Vision vision;
  // false: Kotlin hat abgelehnt, es klingelt weiter
  final Future<bool> Function(String how) stop;
  final Lens Function() lens;
  final DateTime Function() now;

  @override
  State<RingScreen> createState() => _RingScreenState();
}

class _RingScreenState extends State<RingScreen> {
  late Lens _lens = widget.lens();
  late final AppLifecycleListener _life;
  var _cam = Cam.starting;
  // von selbst neu geöffnet, seit zuletzt jemand etwas getan hat
  int _tries = 0;
  Timer? _again;
  bool _torch = false;
  bool _checking = false;
  int _failsInRow = 0;
  // der letzte Fehlversuch steht noch im Satz
  bool _miss = false;
  bool _dark = false;
  // Kamera oder Modell haben gestreikt; das ist kein Fehlversuch
  bool _glitch = false;
  bool _hint = false;
  Timer? _hintOff;
  late int? _left = widget.emergencyLeft;
  bool _refused = false;
  _End? _end;

  @override
  void initState() {
    super.initState();
    _open();
    widget.escape.addListener(_escaped);
    widget.quietUntil.addListener(_phase);
    // nicht erst bei onHide: da hat die App darunter ihre Kamera schon offen, und dieses Schließen nähme sie ihr
    widget.ended.addListener(_close);
    // Ein/Aus-Taste beim Klingeln: danach ist der Zustand der Kamera nicht mehr sicher
    _life = AppLifecycleListener(onHide: _close, onShow: _show);
  }

  @override
  void dispose() {
    _hintOff?.cancel();
    _again?.cancel();
    _life.dispose();
    widget.escape.removeListener(_escaped);
    widget.quietUntil.removeListener(_phase);
    widget.ended.removeListener(_close);
    lensCloser.close(_lens);
    super.dispose();
  }

  Future<void> _open() async {
    final lens = _lens;
    bool stale() => !mounted || !identical(lens, _lens) || widget.target == null || widget.ended.value || _end != null;
    if (stale()) return;
    // hängt das Schließen, geht der Wecker vor; geht die alte dann zu, nimmt sie dieser still das Bild
    if (!await lensCloser.free()) unawaited(lensCloser.done.then((_) => _reopenSoon(lens)));
    if (stale()) return;
    Cam cam;
    var failed = false;
    try {
      // ohne Erlaubnis lässt sich hier über der Sperre nichts tun, das zählt wie kaputt
      cam = await lens.open() ? Cam.ready : Cam.broken;
    } catch (_) {
      cam = Cam.broken;
      failed = true;
    }
    if (stale()) return;
    setState(() => _cam = cam);
    if (failed) _reopenSoon(lens);
    if (cam != Cam.ready) return;
    await lens.lost;
    _reopenSoon(lens);
  }

  // höchstens dreimal, eine kaputte Kamera ginge sonst immer wieder auf und zu
  void _reopenSoon(Lens lens) {
    if (!mounted || !identical(lens, _lens) || _end != null) return;
    // sonst stünde „Zeit für dein Foto.“ über einem schwarzen Bild
    if (_tries == 3) return setState(() => _cam = Cam.broken);
    _tries++;
    _again?.cancel();
    // ein laufendes Foto geht vor
    _again = Timer.periodic(const Duration(seconds: 1), (_) => _checking ? null : _retry());
  }

  void _show() {
    _tries = 0;
    _open();
  }

  Future<void> _close() async {
    if (widget.target == null || _end != null) return;
    _again?.cancel();
    final old = _lens;
    _lens = widget.lens();
    setState(() {
      _cam = Cam.starting;
      _torch = false;
    });
    await lensCloser.close(old);
  }

  void _escaped() {
    if (!widget.escape.value || _end != null) return;
    setState(() {});
    unawaited(
      SemanticsService.sendAnnouncement(View.of(context), '„Geht heute nicht“ ist jetzt da.', TextDirection.ltr),
    );
  }

  // beim Wechsel zählt, ob es klingelt; eine Prüfung läuft weiter, die Kamera auch
  void _phase() {
    setState(() {
      _miss = false;
      _glitch = false;
      _refused = false;
    });
    _tries = 0;
    if (_cam == Cam.broken) _retry();
  }

  void _retry() {
    _close();
    _open();
  }

  void _restart() {
    _tries = 0;
    _glitch = false;
    _retry();
  }

  void _short() {
    _hintOff?.cancel();
    setState(() => _hint = true);
    _hintOff = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _hint = false);
    });
  }

  Future<void> _torchTo(bool on) async {
    setState(() => _torch = on);
    await _lens.torch(on);
  }

  Future<void> _shoot() async {
    final target = widget.target!;
    final lens = _lens;
    // geht die Kamera während der Prüfung zu, ist die Lampe aus
    final lit = _torch;
    unawaited(HapticFeedback.mediumImpact());
    _hintOff?.cancel();
    _tries = 0;
    setState(() {
      _checking = true;
      _glitch = false;
      _hint = false;
      _refused = false;
    });
    Uint8List? jpeg;
    try {
      jpeg = await lens.shoot();
      final checked = await widget.vision.check(jpeg, target.refs, target.threshold);
      if (!mounted) return;
      if (checked.pass) {
        unawaited(HapticFeedback.heavyImpact());
        unawaited(_finish(_End.photo));
        return;
      }
      setState(() {
        _failsInRow++;
        _miss = true;
        _dark = checked.dark && !lit;
      });
    } catch (_) {
      // ging nur die Kamera zu, ist nichts schiefgegangen
      if (mounted && identical(lens, _lens)) {
        _glitch = true;
        jpeg == null ? _retry() : setState(() {});
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _finish(_End end) async {
    setState(() => _end = end);
    _again?.cancel();
    unawaited(lensCloser.close(_lens));
    bool stopped;
    try {
      // Kotlin schließt den Bildschirm, sobald das Klingeln vorbei ist
      stopped = await widget.stop(end.name);
    } on Exception {
      stopped = false;
    }
    if (stopped || !mounted) return;
    _lens = widget.lens();
    setState(() {
      _end = null;
      _cam = Cam.starting;
      _torch = false;
      if (end == _End.emergency) {
        _left = 0;
        _refused = true;
      }
    });
    await _open();
  }

  void _emergency() {
    unawaited(_finish(_End.emergency));
    unawaited(HapticFeedback.heavyImpact());
  }

  String _line() {
    final at = widget.escapeAt;
    final later = widget.escape.value ? '' : ' Um ${clock(at.hour * 60 + at.minute)} kannst du aufhören.';
    final until = widget.quietUntil.value;
    final hour = widget.now().hour;
    final calm = until == null ? '' : 'Ruhe bis ${ringClock(until)}. ';
    return switch (_end) {
      _End.photo => 'Passt. Schönen Tag.',
      _End.escape => 'Ist okay. Ruh dich aus.',
      _End.emergency => 'Der Wecker ist aus.',
      null when _checking => 'Moment …',
      null when _hint => '3 Sekunden halten.',
      null when _refused => 'Keine Notabschaltung mehr übrig.',
      null when widget.target == null => '${calm}Heute klappt das Foto nicht.$later',
      null when _cam == Cam.broken => '${calm}Die Kamera geht gerade nicht.$later',
      null when _glitch => 'Das Foto hat nicht geklappt. Versuch es noch mal.',
      null when _miss && _dark => 'Passt noch nicht. Taschenlampe an?',
      null when _miss && _failsInRow >= 3 => 'Passt noch nicht. Halte es in die Mitte, so nah wie auf deinen Fotos.',
      null when _miss => 'Passt noch nicht.',
      null when until != null => '${calm}Ein Foto beendet die Reihe.',
      null => '${hour >= 4 && hour < 11 ? 'Guten Morgen. ' : ''}Zeit für dein Foto.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final still = MediaQuery.disableAnimationsOf(context);
    final line = _line();
    final live = _end == null;
    final named = live && widget.target != null;
    final canShoot = live && widget.target != null && _cam == Cam.ready && !_checking;
    final camera = widget.target != null && _cam != Cam.broken;
    // nach einem dunklen Fehlversuch zeigt die Taschenlampe auf sich, der Satz oben sagt warum
    final glow = _torch || (_miss && _dark);

    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          minimum: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          // quer laufen Kamera und Pillen sonst über die ganze Breite
          child: Builder(
            builder: (context) => Padding(
              padding: sideInset(context),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // bei großer Schrift schrumpft die Kamera bis 280, dann scrollt nur dieser Teil; die Knöpfe bleiben unten
                  Expanded(
                    child: CustomScrollView(
                      slivers: [
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    // neben dem Foto wird es auf schmalen Displays in der Pause eng
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        spacing: 16,
                                        children: [
                                          _Clock(now: widget.now),
                                          if (live && widget.quietUntil.value != null)
                                            Icon(
                                              Icons.volume_off_rounded,
                                              size: 40,
                                              color: p.ink,
                                              semanticLabel: 'Gerade leise',
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (named) ...[
                                    const SizedBox(width: 12),
                                    _OwnPhoto(widget.target!.photos, name: widget.target!.name),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 12),
                              // steht immer da: welcher es ist, erfährt Mika erst jetzt
                              if (named) ...[
                                Semantics(
                                  liveRegion: true,
                                  child: Text('Gesucht: ${widget.target!.name}', style: type.headlineSmall),
                                ),
                                const SizedBox(height: 6),
                              ],
                              Semantics(
                                liveRegion: true,
                                child: ClipRect(
                                  child: AnimatedSwitcher(
                                    duration: still ? const Duration(milliseconds: 120) : _swap,
                                    reverseDuration: Duration(milliseconds: still ? 80 : 120),
                                    switchInCurve: easeOutStrong,
                                    switchOutCurve: easeOutStrong.flipped,
                                    // der gehende Satz bleibt für TalkBack still, sonst kommen beide an
                                    layoutBuilder: (current, previous) => Stack(
                                      alignment: Alignment.topLeft,
                                      children: [
                                        for (final gone in previous) ExcludeSemantics(key: gone.key, child: gone),
                                        if (current != null)
                                          ExcludeSemantics(key: current.key, excluding: false, child: current),
                                      ],
                                    ),
                                    transitionBuilder: (child, anim) => SlideTransition(
                                      position: Tween(
                                        begin: still
                                            ? Offset.zero
                                            : Offset(0, child.key == ValueKey(line) ? 0.6 : -0.6),
                                        end: Offset.zero,
                                      ).animate(anim),
                                      child: FadeTransition(opacity: anim, child: child),
                                    ),
                                    child: Text(
                                      line,
                                      key: ValueKey(line),
                                      style: named ? type.bodyLarge : type.headlineSmall,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                              Expanded(
                                // die Kamera meldet sonst ihre eigene Höhe und schiebt sich hinter die Knöpfe
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(minHeight: 280),
                                  child: Stack(
                                    children: [
                                      Positioned.fill(
                                        child: AnimatedSwitcher(
                                          duration: Duration(milliseconds: still ? 120 : 200),
                                          reverseDuration: const Duration(milliseconds: 120),
                                          switchInCurve: easeOutStrong,
                                          transitionBuilder: (child, anim) => FadeTransition(
                                            opacity: anim,
                                            child: still
                                                ? child
                                                : ScaleTransition(
                                                    scale: Tween(begin: 0.95, end: 1.0).animate(anim),
                                                    child: child,
                                                  ),
                                          ),
                                          child: switch (_end) {
                                            _End.photo => const Center(
                                              key: ValueKey('passt'),
                                              child: ExcludeSemantics(
                                                child: Cover(
                                                  apricot,
                                                  size: 132,
                                                  child: Icon(Icons.check_rounded, color: onCover, size: 64),
                                                ),
                                              ),
                                            ),
                                            _End() => const SizedBox.expand(key: ValueKey('aus')),
                                            // ohne Kamera keine graue Fläche, die nach „lädt noch“ aussieht
                                            null when !camera => const SizedBox.expand(key: ValueKey('ohne')),
                                            null when _cam == Cam.ready => ExcludeSemantics(
                                              key: const ValueKey('kamera'),
                                              child: _lens.view(),
                                            ),
                                            null => ClipRRect(
                                              key: const ValueKey('startet'),
                                              borderRadius: const BorderRadius.all(Radius.circular(16)),
                                              child: ColoredBox(
                                                color: p.chip,
                                                child: Center(
                                                  child: Text(
                                                    'Kamera startet …',
                                                    style: type.bodyLarge!.copyWith(color: p.inkSoft),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (live) ...[
                    const SizedBox(height: 16),
                    if (camera) ...[
                      SizedBox(
                        height: 80,
                        child: Row(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Torch(
                                  on: _torch,
                                  lit: glow,
                                  onPressed: _cam == Cam.ready ? () => _torchTo(!_torch) : null,
                                ),
                              ),
                            ),
                            Shutter(size: 80, onPressed: canShoot ? _shoot : null),
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: RestartCamera(lens: _lens, cam: _cam, onPressed: _restart),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                    ] else if (widget.target != null) ...[
                      OutlinedButton.icon(
                        onPressed: _restart,
                        icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
                        label: const Text('Noch mal versuchen'),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (_left != 0) _HoldPill(left: _left, onDone: _emergency, onShort: _short),
                    if (widget.escape.value) ...[
                      const SizedBox(height: 8),
                      OutlinedButton(onPressed: () => _finish(_End.escape), child: const Text('Geht heute nicht')),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// so hoch wie die Uhr, damit die Kamera darunter nichts verliert
class _OwnPhoto extends StatelessWidget {
  const _OwnPhoto(this.files, {required this.name});

  final List<File> files;
  final String name;

  @override
  Widget build(BuildContext context) {
    if (files.isEmpty) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: coverRadius,
      child: Image.file(
        files.first,
        width: ringTime.fontSize,
        height: ringTime.fontSize,
        fit: BoxFit.cover,
        semanticLabel: 'Dein Foto: $name',
        errorBuilder: (_, _, _) => _OwnPhoto(files.sublist(1), name: name),
      ),
    );
  }
}

// zur vollen Minute neu, und nur die Uhr; die Kamera-Vorschau bleibt dabei stehen
class _Clock extends StatefulWidget {
  const _Clock({required this.now});

  final DateTime Function() now;

  @override
  State<_Clock> createState() => _ClockState();
}

class _ClockState extends State<_Clock> {
  Timer? _next;

  @override
  void initState() {
    super.initState();
    _wait();
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  void _wait() {
    final ms = widget.now().millisecondsSinceEpoch;
    _next = Timer(Duration(milliseconds: 60000 - ms % 60000), () {
      if (!mounted) return;
      setState(() {});
      _wait();
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = widget.now();
    return Text(
      clock(now.hour * 60 + now.minute),
      style: ringTime.copyWith(color: Palette.of(context).ink),
      textScaler: TextScaler.noScaling,
    );
  }
}

// muss 3 Sekunden gehalten werden, damit ein Griff beim Fotografieren nichts auslöst
class _HoldPill extends StatefulWidget {
  const _HoldPill({required this.left, required this.onDone, required this.onShort});

  final int? left;
  final VoidCallback onDone;
  final VoidCallback onShort;

  @override
  State<_HoldPill> createState() => _HoldPillState();
}

class _HoldPillState extends State<_HoldPill> with SingleTickerProviderStateMixin {
  // linear, die Füllung ist eine Uhr
  late final _fill = AnimationController(vsync: this, duration: const Duration(seconds: 3))
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) widget.onDone();
    });

  @override
  void dispose() {
    _fill.dispose();
    super.dispose();
  }

  int? _finger;

  void _lift(int pointer) {
    // nach der Notabschaltung ist die Pille schon weg, wenn der Finger hochgeht
    if (pointer != _finger || !mounted) return;
    setState(() => _finger = null);
    _let();
  }

  void _let() {
    if (_fill.isCompleted) return;
    // ein kurzer Tipp sieht sonst aus wie ein Knopf, der nicht geht
    if (_fill.value < 0.15) widget.onShort();
    _fill.animateBack(0, duration: const Duration(milliseconds: 200), curve: easeOutStrong);
  }

  String _label(BuildContext context, TextStyle style, double room) {
    if (widget.left == null) return 'Notabschaltung halten';
    final one = 'Notabschaltung halten · noch ${widget.left}';
    final painter = TextPainter(
      text: TextSpan(text: one, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final fits = painter.width <= room;
    painter.dispose();
    // bei großer Schrift lieber sauber zweizeilig als mit hängendem Punkt
    return fits ? one : 'Notabschaltung halten\nnoch ${widget.left}';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final style = Theme.of(context).textTheme.labelLarge!;

    return LayoutBuilder(
      builder: (context, box) {
        final label = _label(context, style, box.maxWidth - 36);
        Widget face(Color fill, Color ink) => Container(
          color: fill,
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: style.copyWith(color: ink),
          ),
        );

        return Semantics(
          button: true,
          label: 'Notabschaltung, 3 Sekunden halten',
          value: widget.left == null ? null : 'noch ${widget.left}',
          excludeSemantics: true,
          child: Listener(
            onPointerDown: (e) {
              // ein zweiter Finger darf das Halten nicht beenden
              if (_finger != null) return;
              setState(() => _finger = e.pointer);
              _fill.forward();
            },
            onPointerUp: (e) => _lift(e.pointer),
            onPointerCancel: (e) => _lift(e.pointer),
            child: AnimatedScale(
              scale: _finger == null ? 1 : 0.97,
              duration: const Duration(milliseconds: 100),
              curve: easeOutStrong,
              child: ClipRRect(
                borderRadius: const BorderRadius.all(Radius.circular(999)),
                child: AnimatedBuilder(
                  animation: _fill,
                  builder: (context, _) => Stack(
                    children: [
                      face(Colors.transparent, p.inkSoft),
                      Positioned.fill(
                        child: ClipRect(clipper: _Upto(_fill.value), child: face(p.inkSoft, p.ground)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Upto extends CustomClipper<Rect> {
  _Upto(this.share);

  final double share;

  @override
  Rect getClip(Size size) => Offset.zero & Size(size.width * share, size.height);

  @override
  bool shouldReclip(_Upto old) => old.share != share;
}
