import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/photo_files.dart';
import '../../src/rust/api/work.dart';
import '../../theme.dart';
import '../tasks/labels.dart';
import '../today/track.dart';
import '../wake/labels.dart' show ringClock;
import '../wake/lens.dart';
import 'sight.dart';
import 'work_link.dart';

// folgt aus der Runde, wie WorkGuard.stand in Kotlin
enum _Stand { start, photo, calm, end }

// Kamera aus bis zum nächsten Klingeln oder bis Mika wiederkommt
enum _Rest { photo, skip }

enum _End { photo, over, stop }

const _swap = Duration(milliseconds: 180);
// so lange vor dem Schluss beendet ein Foto die Runde, wie in WorkGuard.shot
const _lastMs = 60000;
// bleibt frei, wenn der Auslöser weg ist, sonst träfe ein zweiter Tipp darauf den nächsten Knopf
const _shutter = 80.0;

class WorkScreen extends StatefulWidget {
  const WorkScreen({
    super.key,
    required this.live,
    required this.link,
    required this.sight,
    required this.base,
    this.lens = CameraLens.new,
    this.now = DateTime.now,
  });

  final WorkNow live;
  final WorkLink link;
  final Sight sight;
  // der App-Speicher
  final Directory base;
  final Lens Function() lens;
  final DateTime Function() now;

  @override
  State<WorkScreen> createState() => _WorkScreenState();
}

class _WorkScreenState extends State<WorkScreen> {
  late WorkNow _live = widget.live;
  late int _misses = _live.misses;
  late String? _latest = _live.latest;
  late final StreamSubscription<WorkNews> _news;
  late final AppLifecycleListener _life;
  Timer? _atEnd;
  // der nächste Hauptknopf steht genau auf dem vorigen, ein Doppeltipp ginge durch
  Timer? _settling;

  late Lens _lens = widget.lens();
  var _cam = Cam.starting;
  // die Frage nach dem Kamerarecht macht die Seite selbst kurz inaktiv
  Lens? _opening;
  int _tries = 0;
  Timer? _again;
  bool _torch = false;
  bool _noModel = false;
  // etwas liegt darüber, die Kamera gehört dann vielleicht schon dem Wecker
  late bool _away;
  bool _hidden = false;

  bool _checking = false;
  bool _busy = false;
  WorkLook? _miss;
  bool _missLit = false;
  double? _score;
  // Kamera oder Prüfung haben gestreikt, das ist kein Fehlversuch
  bool _glitch = false;
  bool _unsaved = false;
  _Rest? _rest;
  // „Gut. Fang mit einer Sache an.“ statt der nächsten Uhrzeit
  bool _begun = false;
  _End? _end;
  bool _gone = false;

  _Stand get _stand => switch (_live.endAt) {
    null => _Stand.start,
    _ when !_live.ringing => _Stand.calm,
    final endAt when widget.now().millisecondsSinceEpoch < endAt => _Stand.photo,
    _ => _Stand.end,
  };

  bool get _over => _end != null || _gone;

  bool get _wantsCamera => mounted && !_over && !_away && !_noModel && _rest == null;

  // ohne Kamera oder Modell geht hier kein Foto
  bool get _down => _noModel || _cam == Cam.broken || _cam == Cam.denied;

  @override
  void initState() {
    super.initState();
    final life = WidgetsBinding.instance.lifecycleState;
    _away = life != null && life != AppLifecycleState.resumed;
    _life = AppLifecycleListener(onInactive: _leave, onHide: _hide, onResume: _back);
    _news = widget.link.news.listen(_hear);
    // was seit dem now in workMain kam, hat niemand gehört
    _read();
    _waitForEnd();
    _load();
    _open();
  }

  @override
  void dispose() {
    _news.cancel();
    _life.dispose();
    _atEnd?.cancel();
    _settling?.cancel();
    _again?.cancel();
    lensCloser.close(_lens);
    super.dispose();
  }

  void _hear(WorkNews news) {
    // nach dem Schluss antwortet Kotlin mit null und schlösse die Seite samt „Ansehen“
    if (news == WorkNews.unlocked && _end != null) return;
    _read();
  }

  // Kotlin schließt den Bildschirm, die Kamera muss vorher frei sein
  void _lost() {
    _gone = true;
    _close();
  }

  Future<void> _read() async {
    final WorkNow? live;
    try {
      live = await widget.link.now();
    } on Exception catch (e) {
      // ohne Seite kommt das Banner mit „Aufhören“ wieder
      logCause('Runde nicht gelesen', e);
      return SystemNavigator.pop();
    }
    if (!mounted) return;
    live == null ? _lost() : _take(live);
  }

  void _take(WorkNow live) {
    final before = _wantsCamera;
    final other = live.id != _live.id;
    setState(() {
      if (other) {
        _end = null;
        _gone = false;
      }
      if (other || live.ringing && !_live.ringing) {
        _forget();
        _rest = null;
      }
      _live = live;
      _misses = live.misses;
      _latest = live.latest;
    });
    _waitForEnd();
    if (!before && _wantsCamera) _open();
  }

  void _forget() {
    _miss = null;
    _glitch = false;
    _unsaved = false;
  }

  // klingelt es über das Ende hinaus, wird daraus der Schluss, ohne dass Kotlin es meldet
  void _waitForEnd() {
    _atEnd?.cancel();
    final left = (_live.endAt ?? 0) - widget.now().millisecondsSinceEpoch;
    if (left > 0) _atEnd = Timer(Duration(milliseconds: left), () => setState(_forget));
  }

  Future<void> _load() async {
    try {
      await widget.sight.load();
    } catch (e) {
      logCause('Modell nicht geladen', e);
      if (!mounted) return;
      _noModel = true;
      _close();
    }
  }

  Future<void> _open() async {
    final lens = _lens;
    bool stale() => !_wantsCamera || !identical(lens, _lens);
    if (stale()) return;
    // hängt das Schließen, geht das Foto vor; geht die alte dann zu, nimmt sie dieser still das Bild
    if (!await lensCloser.free()) unawaited(lensCloser.done.then((_) => _reopenSoon(lens)));
    if (stale()) return;
    _opening = lens;
    Cam cam;
    try {
      cam = await lens.open() ? Cam.ready : Cam.denied;
    } catch (_) {
      cam = Cam.broken;
    }
    if (!mounted || !identical(lens, _lens)) return;
    _opening = null;
    if (cam == Cam.ready && !_wantsCamera) return _close();
    setState(() => _cam = cam);
    if (cam == Cam.broken) _reopenSoon(lens);
    if (cam != Cam.ready) return;
    await lens.lost;
    _reopenSoon(lens);
  }

  // höchstens dreimal, eine kaputte Kamera ginge sonst immer wieder auf und zu
  void _reopenSoon(Lens lens) {
    if (!_wantsCamera || !identical(lens, _lens)) return;
    if (_tries == 3) return setState(() => _cam = Cam.broken);
    _tries++;
    _again?.cancel();
    // ein laufendes Foto geht vor
    _again = Timer.periodic(const Duration(seconds: 1), (_) => _checking ? null : _retry());
  }

  void _close() {
    _again?.cancel();
    _opening = null;
    final old = _lens;
    _lens = widget.lens();
    setState(() {
      // kaputt bleibt stehen, bis wieder ein Bild da ist, sonst wechselte der Satz bei jedem Versuch
      if (_cam == Cam.ready) _cam = Cam.starting;
      _torch = false;
    });
    lensCloser.close(old);
  }

  void _retry() {
    _close();
    _open();
  }

  void _restart() {
    _tries = 0;
    _glitch = false;
    _cam = Cam.starting;
    if (_noModel) {
      _noModel = false;
      _load();
    }
    _retry();
  }

  void _leave() {
    _away = true;
    if (_opening == null) _close();
  }

  void _hide() {
    _hidden = true;
    _rest = null;
    // beim nächsten Mal liegt vielleicht die Sperre darunter
    _latest = null;
    _close();
  }

  void _back() {
    _away = false;
    // die Antwort „Nein“ holt die Seite auch zurück, noch mal fragen liefe im Kreis
    final refused = _cam == Cam.denied && !_hidden;
    _hidden = false;
    if (refused || _opening != null) return;
    _tries = 0;
    _open();
  }

  void _torchTo(bool on) {
    setState(() => _torch = on);
    _lens.torch(on);
  }

  Future<void> _shoot() async {
    final lens = _lens;
    final lit = _torch;
    unawaited(HapticFeedback.mediumImpact());
    _tries = 0;
    setState(() => _checking = true);
    Uint8List? jpeg;
    try {
      jpeg = await lens.shoot();
      final look = await widget.sight.look(jpeg, _live.last);
      if (!mounted || _over) return;
      _score = look.score;
      if (_stand != _Stand.end && (look.dark || look.same)) return await _missed(look, lit);
      await _keep(jpeg, look);
    } catch (e) {
      logCause('Foto nicht geprüft', e);
      // ging nur die Kamera zu, ist nichts schiefgegangen
      if (!mounted || _over || jpeg == null && !identical(lens, _lens)) return;
      _forget();
      _glitch = true;
      if (jpeg == null) _retry();
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _missed(WorkLook look, bool lit) async {
    int misses;
    try {
      misses = await widget.link.miss(_live.id);
    } on Exception {
      misses = _misses + 1;
    }
    if (!mounted || _over) return;
    final before = _canSkip;
    setState(() {
      _forget();
      _miss = look;
      _missLit = lit;
      _misses = misses;
    });
    if (before || !_canSkip) return;
    unawaited(
      SemanticsService.sendAnnouncement(View.of(context), '„Trotzdem weiter“ ist jetzt da.', TextDirection.ltr),
    );
  }

  Future<void> _keep(Uint8List jpeg, WorkLook look) async {
    final String photo;
    try {
      photo = await PhotoFiles(widget.base).save('work', await widget.sight.shrink(jpeg));
    } on FileSystemException catch (e) {
      logCause('Foto der Runde nicht gespeichert', e);
      if (!mounted) return;
      _forget();
      _unsaved = true;
      return;
    }
    final begun = _live.endAt == null;
    final last = !begun && widget.now().millisecondsSinceEpoch >= _live.endAt! - _lastMs;
    if (!await widget.link.shot(_live.id, photo, look.emb)) {
      await File('${widget.base.path}/$photo').delete();
      if (!_over) await _read();
      return;
    }
    if (!mounted || _over) return;
    unawaited(HapticFeedback.heavyImpact());
    // nicht neu lesen: ohne Runde schlösse Kotlin die Seite, bevor „Ansehen“ dasteht
    last ? _finish(_End.photo) : await _pause(_Rest.photo, begun: begun);
  }

  Future<void> _pause(_Rest rest, {required bool begun}) async {
    await _read();
    if (!mounted || _over) return;
    _forget();
    // klingelt schon der Schluss, muss „Ausmachen“ dastehen
    if (_live.ringing) return setState(() {});
    _rest = rest;
    _begun = begun;
    _settle();
    _close();
  }

  void _finish(_End end) {
    _end = end;
    _settle();
    _close();
  }

  void _settle() {
    _settling?.cancel();
    _settling = Timer(const Duration(milliseconds: 600), () {});
  }

  void _settled(VoidCallback go) {
    if (_settling?.isActive ?? false) return;
    go();
  }

  Future<void> _skip() async {
    if (_busy) return;
    _busy = true;
    final begun = _live.endAt == null;
    try {
      await widget.link.skip(_live.id) ? await _pause(_Rest.skip, begun: begun) : await _read();
    } on Exception catch (e) {
      logCause('Runde nicht weitergestellt', e);
      await _read();
    } finally {
      _busy = false;
    }
  }

  Future<void> _quit(_End end, Future<bool> Function(String id) say) async {
    if (_busy) return;
    _busy = true;
    // die Kamera geht gleich zu, nicht erst mit der Antwort
    _finish(end);
    bool stopped;
    try {
      stopped = await say(_live.id);
    } on Exception catch (e) {
      logCause('Runde nicht beendet', e);
      stopped = false;
    }
    _busy = false;
    if (stopped || !mounted) return;
    await _read();
    if (!mounted || _gone) return;
    setState(() => _end = null);
    unawaited(_open());
  }

  bool get _noPhoto => _down || _glitch || _unsaved;

  bool get _canSkip => _stand != _Stand.end && (_noPhoto || _misses >= 2);

  String get _next {
    final at = ringClock(_live.dueAt);
    return _live.dueAt == _live.endAt ? 'Um $at ist Schluss.' : 'Nächstes Foto um $at.';
  }

  String _line() => switch ((_end, _rest, _stand)) {
    (_End.stop, _, _) => 'Ist okay. Bis später.',
    (_End.over, _, _) => 'Die Zeit ist um.',
    (_End.photo, _, _) => 'Passt. Die Zeit ist um.',
    _ when _gone => 'Deine Runde ist vorbei.',
    (_, _?, _) when _begun => 'Gut. Fang mit einer Sache an.',
    (_, _Rest.photo, _) => 'Passt. $_next',
    (_, _Rest.skip, _) => 'Gut. $_next',
    _ when _unsaved => 'Das Foto ließ sich nicht speichern.',
    _ when _glitch && !_down => 'Das Foto hat nicht geklappt. Versuch es noch mal.',
    (_, _, _Stand.end) => 'Die Zeit ist um. Du kannst aufhören.',
    _ when _down => 'Die Kamera geht gerade nicht.',
    _ when _miss?.dark == true => _missLit ? 'Zu dunkel. Geh etwas näher ran.' : 'Zu dunkel. Licht an?',
    _ when _miss != null => 'Sieht noch fast gleich aus. Geh etwas näher ran, wo du etwas gemacht hast.',
    (_, _, _Stand.start) => 'Mach ein Foto, wie es jetzt aussieht.',
    (_, _, _Stand.photo) => 'Zeit für ein Foto. Eine Kleinigkeit reicht.',
    (_, _, _Stand.calm) => _live.dueAt == _live.endAt ? '$_next Ein Foto geht jetzt auch.' : '$_next Jetzt geht auch.',
  };

  @override
  Widget build(BuildContext context) {
    final line = _line();
    // auf kleinen Displays bliebe bei großer Schrift sonst kein Bild übrig, die Uhrzeit steht auch in der Statusleiste
    final tight = _bigText(context) && MediaQuery.sizeOf(context).height < 720;

    return Scaffold(
      body: SafeArea(
        minimum: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Builder(
          builder: (context) => Padding(
            padding: sideInset(context),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // bei großer Schrift schrumpft erst die Kamera, dann scrollt nur dieser Teil; die Knöpfe bleiben unten
                Expanded(
                  child: CustomScrollView(
                    slivers: [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (!tight) ...[
                              Row(
                                children: [
                                  Expanded(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: _Clock(now: widget.now),
                                    ),
                                  ),
                                  if (_latest case final latest? when !_over) ...[
                                    const SizedBox(width: 12),
                                    _LastPhoto(File('${widget.base.path}/$latest')),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 12),
                            ],
                            _Said(_checking && !_over ? 'Moment …' : line, room: line),
                            const SizedBox(height: 16),
                            Expanded(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 100),
                                // die Kamera meldet sonst ihre eigene Höhe und schiebt sich hinter die Knöpfe
                                child: Stack(
                                  children: [
                                    Positioned.fill(child: _picture(context)),
                                    if (kDebugMode && _score != null)
                                      Positioned(
                                        left: 8,
                                        bottom: 8,
                                        child: ColoredBox(
                                          color: Palette.of(context).ground,
                                          child: Text(
                                            'Ähnlichkeit ${_score!.toStringAsFixed(3)}',
                                            textScaler: TextScaler.noScaling,
                                            style: Theme.of(context).textTheme.bodySmall,
                                          ),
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
                ..._buttons(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _picture(BuildContext context) {
    final p = Palette.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    final passed = _end == _End.photo || _end == _End.over || !_over && _rest == _Rest.photo;

    return AnimatedSwitcher(
      duration: Duration(milliseconds: still ? 120 : 200),
      reverseDuration: const Duration(milliseconds: 120),
      switchInCurve: easeOutStrong,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        // das Kamerabild löst nur seine Fläche ab, da wächst nichts
        child: still || child.key != const ValueKey('passt')
            ? child
            : ScaleTransition(scale: Tween(begin: 0.95, end: 1.0).animate(anim), child: child),
      ),
      child: passed
          ? const Center(
              key: ValueKey('passt'),
              child: ExcludeSemantics(
                child: Cover(apricot, size: 132, child: Icon(Icons.check_rounded, color: onCover, size: 64)),
              ),
            )
          // ohne Kamera keine graue Fläche, die nach „lädt noch“ aussieht
          : _over || _rest != null || _down
          ? const SizedBox.expand(key: ValueKey('ohne'))
          : _cam == Cam.ready
          // unten am Auslöser, sonst wanderte das Bild mit jeder Zeile im Satz
          ? Align(
              key: const ValueKey('kamera'),
              alignment: Alignment.bottomCenter,
              child: ExcludeSemantics(child: _lens.view()),
            )
          : Align(
              key: const ValueKey('startet'),
              alignment: Alignment.bottomCenter,
              child: WholeFrame(
                ratio: 3 / 4,
                child: ColoredBox(
                  color: p.chip,
                  child: Center(
                    child: Text(
                      'Kamera startet …',
                      style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: p.inkSoft),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  List<Widget> _buttons(BuildContext context) {
    Icon icon(IconData symbol) => Icon(symbol, size: iconSize(context));

    if (_end == _End.photo || _end == _End.over) {
      return [
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () => _settled(widget.link.openResult),
          icon: icon(Icons.arrow_forward_rounded),
          label: const Text('Ansehen'),
        ),
        const SizedBox(height: 8 + _shutter + 8),
        TextButton.icon(
          onPressed: SystemNavigator.pop,
          icon: icon(Icons.close_rounded),
          label: const Text('Schließen'),
        ),
      ];
    }
    if (_over) return const [];
    return [
      const SizedBox(height: 16),
      if (_rest == null) ...[
        // über dem Auslöser, darunter rückte er weg und ein zweiter Tipp träfe diese Knöpfe
        if (_canSkip) ...[
          if (_down)
            FilledButton.icon(
              onPressed: _skip,
              icon: icon(Icons.arrow_forward_rounded),
              label: const Text('Ohne Foto weiter'),
            )
          else
            OutlinedButton.icon(
              onPressed: _checking ? null : _skip,
              icon: icon(Icons.arrow_forward_rounded),
              label: Text(_noPhoto ? 'Ohne Foto weiter' : 'Trotzdem weiter'),
            ),
          const SizedBox(height: 8),
        ],
        if (_stand == _Stand.end) ...[
          FilledButton.icon(
            onPressed: () => _quit(_End.over, widget.link.over),
            icon: icon(Icons.check_rounded),
            label: const Text('Ausmachen'),
          ),
          const SizedBox(height: 8),
        ],
        if (_down)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _shutter),
            child: Center(
              heightFactor: 1,
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _restart,
                  icon: icon(Icons.refresh_rounded),
                  label: const Text('Noch mal versuchen'),
                ),
              ),
            ),
          )
        else
          SizedBox(
            height: _shutter,
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _Torch(
                      on: _torch,
                      // nach einem dunklen Foto zeigt sie auf sich, der Satz oben sagt warum
                      lit: _torch || _miss?.dark == true,
                      onPressed: _cam == Cam.ready ? () => _torchTo(!_torch) : null,
                    ),
                  ),
                ),
                Shutter(size: _shutter, onPressed: _cam == Cam.ready && !_checking ? _shoot : null),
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
      ],
      // sonst wäre „Aufhören“ der einzige Knopf und beendete die Runde, wo Mika nur die Seite schließen will
      if (_rest != null) ...[
        FilledButton.icon(
          onPressed: () => _settled(SystemNavigator.pop),
          icon: icon(Icons.arrow_forward_rounded),
          label: const Text('Weiter aufräumen'),
        ),
        const SizedBox(height: 8 + _shutter + 8),
      ],
      TextButton.icon(
        onPressed: () => _quit(_End.stop, widget.link.stop),
        icon: icon(Icons.close_rounded),
        label: const Text('Aufhören'),
      ),
    ];
  }
}

bool _bigText(BuildContext context) => MediaQuery.textScalerOf(context).scale(16) > 21;

class _Said extends StatelessWidget {
  const _Said(this.line, {required this.room});

  final String line;
  // hält während „Moment …“ den Platz des alten Satzes, sonst spränge die Kamera bei jedem Foto
  final String room;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    // bei großer Schrift bliebe unter der Überschrift nichts von der Kamera zu sehen
    final style = (_bigText(context) ? type.titleMedium : type.headlineSmall)!;
    // gleich weit, egal wie viele Zeilen der Satz hat
    final row = MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;
    final still = MediaQuery.disableAnimationsOf(context);
    return Stack(
      children: [
        if (line != room)
          ExcludeSemantics(
            child: Opacity(opacity: 0, child: Text(room, style: style)),
          ),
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
                  if (current != null) ExcludeSemantics(key: current.key, excluding: false, child: current),
                ],
              ),
              transitionBuilder: (child, anim) {
                final from = still ? 0.0 : (child.key == ValueKey(line) ? 0.6 : -0.6) * row;
                return AnimatedBuilder(
                  animation: anim,
                  builder: (_, child) => Transform.translate(offset: Offset(0, from * (1 - anim.value)), child: child),
                  child: FadeTransition(opacity: anim, child: child),
                );
              },
              child: Text(line, key: ValueKey(line), style: style),
            ),
          ),
        ),
      ],
    );
  }
}

// gebaut wie RestartCamera auf der anderen Seite des Auslösers
class _Torch extends StatelessWidget {
  const _Torch({required this.on, required this.lit, required this.onPressed});

  final bool on;
  final bool lit;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          backgroundColor: lit ? p.ink : p.chip,
          foregroundColor: lit ? p.ground : p.ink,
          disabledBackgroundColor: p.chip,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: const RoundedRectangleBorder(borderRadius: coverRadius),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(on ? Icons.flashlight_off_rounded : Icons.flashlight_on_rounded, size: iconSize(context)),
              Text(on ? 'Licht aus' : 'Licht an'),
            ],
          ),
        ),
      ),
    );
  }
}

class _LastPhoto extends StatelessWidget {
  const _LastPhoto(this.file);

  final File file;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: coverRadius,
    child: Image.file(
      file,
      width: ringTime.fontSize,
      height: ringTime.fontSize,
      cacheWidth: (ringTime.fontSize! * MediaQuery.devicePixelRatioOf(context)).round(),
      fit: BoxFit.cover,
      semanticLabel: 'Dein letztes Foto',
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    ),
  );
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
