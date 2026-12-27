import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/weather.dart';
import '../../theme.dart';
import '../shell/photos.dart';

const _files = {
  Photo.sun: 'sonne',
  Photo.night: 'nacht',
  Photo.clouds: 'wolken',
  Photo.fog: 'nebel',
  Photo.rain: 'regen',
  Photo.snow: 'schnee',
  Photo.thunder: 'gewitter',
  Photo.spring: 'fruehling',
  Photo.summer: 'sommer',
  Photo.autumn: 'herbst',
  Photo.winter: 'winter',
};

// alles in Millisekunden
const _run = 8000.0;
const _fade = 2000.0;
const _blend = 500.0;

// läuft gleichmäßig, wird in den letzten zwei Sekunden langsamer und steht
double _glide(double ran) {
  if (ran <= _run) return ran;
  final u = math.min(ran - _run, _fade);
  return _run + u - u * u / (2 * _fade);
}

typedef _Shot = ({ImageInfo info, Motion motion});

// Schmuck, nie ein Knopf; ohne Szene oder ohne ladbares Foto die Apricot-Fläche
class DayCover extends StatefulWidget {
  const DayCover({super.key, required this.weekday, this.scene, this.turn = 0});

  final String weekday;
  // zählt die Tage, jeder nimmt das nächste Foto der Wetterlage
  final int turn;
  final WeatherScene? scene;

  @override
  State<DayCover> createState() => _DayCoverState();
}

class _DayCoverState extends State<DayCover> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  late final AppLifecycleListener _life;
  final _beat = _Beat();

  (Photo, int)? _wanted;
  ImageStream? _stream;
  ImageStreamListener? _ear;
  bool _broken = false;
  _Shot? _shown;
  _Shot? _before;
  ui.FragmentShader? _water;

  // nichts liegt darüber, und Bewegung ist im System erlaubt
  bool _free = false;
  bool _still = false;
  ScrollPosition? _scroll;

  // Bewegung seit dem letzten Neubeginn, Pausen zählen nicht mit
  double _ran = 0;
  double _from = 0;
  double _base = 0;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onHide: () => setState(_again), onStateChange: (_) => _sync());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    _free = !_still && TickerMode.valuesOf(context).enabled && (ModalRoute.isCurrentOf(context) ?? true);
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_sync);
      _scroll = scroll?..addListener(_sync);
    }
    _fetch();
    _sync();
  }

  @override
  void didUpdateWidget(DayCover old) {
    super.didUpdateWidget(old);
    _fetch();
  }

  @override
  void dispose() {
    _life.dispose();
    _scroll?.removeListener(_sync);
    _hush();
    _ticker.dispose();
    _shown?.info.dispose();
    _before?.info.dispose();
    _water?.dispose();
    _beat.dispose();
    super.dispose();
  }

  void _hush() {
    if (_ear case final ear?) _stream!.removeListener(ear);
    _ear = null;
  }

  void _fetch() {
    final scene = widget.scene;
    final photo = scene?.photo;
    final nth = widget.turn % coverPhotos;
    final wanted = photo == null ? null : (photo, nth);
    if (wanted == _wanted) return;
    _wanted = wanted;
    _hush();
    if (scene == null || photo == null) return _show(null);
    // der Shader kennt nur den Wasserfall im ersten Sonnenfoto
    final motion = scene.motion == Motion.water && nth != 0 ? Motion.still : scene.motion;
    if (motion == Motion.water && _water == null) _loadWater();
    _ear = ImageStreamListener((info, _) => _show((info: info, motion: motion)), onError: (_, _) => _show(null));
    _stream = AssetImage(
      'assets/weather/${_files[photo]}${nth == 0 ? '' : '-${nth + 1}'}.webp',
    ).resolve(createLocalImageConfiguration(context))..addListener(_ear!);
  }

  Future<void> _loadWater() async {
    final ui.FragmentProgram program;
    try {
      program = await ui.FragmentProgram.fromAsset('shaders/wasser.frag');
    } catch (_) {
      // dann steht das Wasser, das Foto bleibt
      return;
    }
    if (!mounted || _water != null) return;
    setState(() => _water = program.fragmentShader());
    _sync();
  }

  void _show(_Shot? shot) {
    _again();
    setState(() {
      _before = _shown;
      _shown = shot;
      _broken = shot == null && _wanted != null;
    });
    if (_before != null) _beat.move(_beat.phase, 0);
    _sync();
  }

  // die nächste Bewegung schließt da an, wo die letzte stehen geblieben ist
  void _again() {
    if (_ticker.isActive) _ticker.stop();
    _base = _beat.phase;
    _ran = 0;
    _drop();
  }

  void _drop() {
    _before?.info.dispose();
    _before = null;
  }

  double get _length => switch (_shown?.motion) {
    null => 0,
    Motion.still || Motion.stars => _before == null ? 0 : _blend,
    Motion.water when _water == null => _before == null ? 0 : _blend,
    _ => _run + _fade,
  };

  bool get _inView {
    final scroll = _scroll;
    final box = context.findRenderObject();
    if (scroll == null || box is! RenderBox || !box.hasSize) return true;
    final top = RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset;
    // unter dem Streifen der Statusleiste ist es auch weg; MediaQuery sagt hier 0, wegen der SafeArea darüber
    final view = View.of(context);
    return scroll.pixels < top + box.size.height - view.padding.top / view.devicePixelRatio;
  }

  void _sync() {
    final front = (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) == AppLifecycleState.resumed;
    final go = _free && front && _ran < _length && _inView;
    if (go && !_ticker.isActive) {
      _from = _ran;
      _ticker.start();
    } else if (!go) {
      _ticker.stop();
      // sonst bliebe ein halb übergeblendetes Foto stehen
      _beat.move(_beat.phase, 1);
    }
  }

  void _tick(Duration elapsed) {
    _ran = math.min(_from + elapsed.inMicroseconds / 1000, _length);
    // nie zurück, sonst blitzt nach einer Pause das alte Foto auf
    _beat.move(_base + _glide(_ran), math.max(_beat.blend, easeOutStrong.transform(math.min(1, _ran / _blend))));
    if (_ran == _length) _ticker.stop();
    if (_beat.blend == 1 && _before != null) setState(_drop);
  }

  @override
  Widget build(BuildContext context) {
    final photo = _wanted != null && !_broken;
    final ink = photo ? Colors.white : onCover;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: 132,
        child: ClipRRect(
          borderRadius: cardRadius,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (photo)
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _ScenePainter(_beat, shown: _shown, before: _before, water: _still ? null : _water),
                  ),
                )
              else
                const ColoredBox(color: apricot),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Kriegich',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: ink),
                      textScaler: TextScaler.noScaling,
                    ),
                    // „Donnerstag“ passt in 25 nicht ganz rein, darum schrumpft das Wort statt umzubrechen
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.bottomLeft,
                      child: Text(
                        'Dein\n${widget.weekday}',
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w800,
                          height: 0.95,
                          letterSpacing: -0.8,
                          color: ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Beat extends ChangeNotifier {
  double phase = 0;
  // 0 zeigt noch das alte Foto, 1 nur das neue
  double blend = 1;

  void move(double phase, double blend) {
    if (phase == this.phase && blend == this.blend) return;
    this.phase = phase;
    this.blend = blend;
    notifyListeners();
  }
}

typedef _Speck = ({double x, double y, double r, double p});

List<_Speck> _specks(int seed, int n) {
  final rnd = math.Random(seed);
  return [
    for (var i = 0; i < n; i++)
      (x: rnd.nextDouble() * 400, y: rnd.nextDouble() * 330, r: rnd.nextDouble(), p: rnd.nextDouble() * 6),
  ];
}

final _flakes = _specks(1, 34);
final _drops = _specks(2, 90);
final _stars = _specks(3, 26);

// die Zahlen gelten für ein 330 breites Feld
class _ScenePainter extends CustomPainter {
  _ScenePainter(this.beat, {required this.shown, required this.before, required this.water}) : super(repaint: beat);

  final _Beat beat;
  final _Shot? shown;
  final _Shot? before;
  final ui.FragmentShader? water;

  // 0,6 hinter „Kriegich“ hält auch auf reinem Weiß 4,5:1, 0,46 hinter „Dein <Tag>“ noch 3:1
  static final _shade = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      for (final alpha in const [0.62, 0.6, 0.53, 0.38, 0.28, 0.25, 0.3, 0.41, 0.47, 0.74])
        Palette.light.ink.withValues(alpha: alpha),
    ],
    stops: const [0, 0.22, 0.27, 0.32, 0.37, 0.41, 0.46, 0.51, 0.56, 1],
  );

  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size;
    canvas.drawRect(all, Paint()..color = Palette.light.ink);
    if (before case final old? when beat.blend < 1) {
      _shot(canvas, all, old);
      canvas.saveLayer(all, Paint()..color = Colors.white.withValues(alpha: beat.blend));
      _shot(canvas, all, shown!);
      canvas.restore();
    } else if (shown case final shot?) {
      _shot(canvas, all, shot);
    }
    canvas.drawRect(all, Paint()..shader = _shade.createShader(all));
  }

  void _shot(Canvas canvas, Rect all, _Shot shot) {
    final img = shot.info.image;
    final wet = shot.motion == Motion.water ? water : null;
    if (wet != null) {
      wet
        ..setFloat(0, all.width)
        ..setFloat(1, all.height)
        ..setFloat(2, beat.phase / 1700)
        ..setImageSampler(0, img, filterQuality: FilterQuality.low);
      canvas.drawRect(all, Paint()..shader = wet);
      return;
    }
    canvas.drawImageRect(
      img,
      Offset.zero & Size(img.width.toDouble(), img.height.toDouble()),
      all,
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.save();
    canvas.scale(all.width / 330);
    switch (shot.motion) {
      case Motion.rain:
        _rain(canvas, 60, 1);
      case Motion.heavyRain:
        _rain(canvas, 90, 1.35);
      case Motion.snow:
        _snow(canvas);
      case Motion.fog:
        _fog(canvas);
      case Motion.stars:
        _sky(canvas);
      case Motion.water || Motion.still:
    }
    canvas.restore();
  }

  void _rain(Canvas canvas, int n, double speed) {
    final line = Paint()..strokeCap = StrokeCap.round;
    for (final d in _drops.take(n)) {
      final y = (d.y + beat.phase / 1000 * (330 + d.r * 200) * speed) % 380 - 30;
      final x = d.x - y * 0.16;
      final len = 16 + d.r * 16;
      line
        ..color = const Color(0xFFE4EEF5).withValues(alpha: 0.3 + d.r * 0.45)
        ..strokeWidth = 1.2 + d.r * 1.3;
      canvas.drawLine(Offset(x, y), Offset(x - len * 0.16, y + len), line);
    }
  }

  void _snow(Canvas canvas) {
    final white = Paint()..color = Colors.white.withValues(alpha: 0.85);
    for (final f in _flakes) {
      final x = f.x + math.sin(beat.phase / 1700 + f.p) * 12;
      final y = (f.y + beat.phase / 1000 * (34 + f.r * 28)) % 340 - 5;
      canvas.drawCircle(Offset(x, y), 1.6 + f.r * 3, white);
    }
  }

  void _fog(Canvas canvas) {
    final puff = Paint()..shader = ui.Gradient.radial(Offset.zero, 170, const [Color(0x80F0F4F4), Color(0x00F0F4F4)]);
    for (var i = 0; i < 4; i++) {
      canvas.save();
      canvas.translate((beat.phase / 1000 * (7 + i * 3) + i * 170) % 660 - 165, 110 + i * 48);
      canvas.drawCircle(Offset.zero, 170, puff);
      canvas.restore();
    }
  }

  // die Sterne stehen, in Kriegich flackert nichts
  void _sky(Canvas canvas) {
    final white = Paint();
    for (final s in _stars) {
      final glow = math.sin(s.p);
      white.color = Colors.white.withValues(alpha: 0.35 + 0.45 * glow * glow);
      canvas.drawCircle(Offset(s.x * 0.82, s.y * 0.55), 0.8 + s.r * 1.3, white);
    }
  }

  @override
  bool shouldRepaint(_ScenePainter old) => shown != old.shown || before != old.before || water != old.water;
}
