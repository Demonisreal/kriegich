import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/photo_files.dart';
import '../../data/proofs.dart';
import '../../src/rust/api/photo.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import '../wake/lens.dart';

typedef Shrink = Future<Uint8List> Function(Uint8List jpeg, int maxSide);

Future<Uint8List> _shrink(Uint8List jpeg, int maxSide) => photoShrink(jpeg: jpeg, maxSide: maxSide);

// was jede Seite mit Fotos braucht, in Tests stehen hier Fakes
class PhotoKit {
  const PhotoKit({required this.waker, this.lens = CameraLens.new, this.shrink = _shrink});

  final Waker waker;
  final Lens Function() lens;
  final Shrink shrink;

  // Pfad des neuen Fotos, null heißt ohne Foto weiter
  Future<String?> take(
    BuildContext context,
    AppDb db, {
    required String title,
    String? note,
    required String folder,
    int side = 1024,
  }) {
    final files = PhotoFiles(db.dir!);
    return _open(
      context,
      PhotoCameraScreen(
        title: title,
        note: note,
        side: side,
        keep: (jpeg) => files.save(folder, jpeg),
        drop: (path) => files.drop([path]),
        kit: this,
      ),
    );
  }

  // die Kamera bleibt offen, keep trägt jedes Foto gleich ein
  Future<void> takeMany(
    BuildContext context, {
    required String title,
    String? note,
    int side = 1024,
    required int most,
    bool saves = true,
    required Future<String> Function(Uint8List jpeg) keep,
  }) => _open(
    context,
    PhotoCameraScreen(title: title, note: note, side: side, keep: keep, most: most, saves: saves, kit: this),
  );

  // das Foto selbst, gespeichert wird es nicht; side null lässt es, wie die Kamera es liefert
  Future<Uint8List?> shoot(BuildContext context, {required String title, String? note, int? side = 1024}) =>
      _open(context, PhotoCameraScreen(title: title, note: note, side: side, keep: (jpeg) async => jpeg, kit: this));

  // null: zurück, ohne abzuhaken
  Future<ProofDraft?> prove(BuildContext context, AppDb db, {required String title}) {
    final files = PhotoFiles(db.dir!);
    return _open(
      context,
      PhotoCameraScreen(
        title: title,
        side: 1600,
        keep: (jpeg) async => ProofDraft.photo(await files.save(proofPhotos, jpeg)),
        drop: (proof) => files.drop([proof.photo!]),
        skip: (word: 'Ohne Foto abhaken', value: ProofDraft.none),
        kit: this,
      ),
    );
  }

  Future<T?> _open<T extends Object>(BuildContext context, PhotoCameraScreen<T> screen) =>
      Navigator.push<T>(context, MaterialPageRoute(builder: (_) => screen));
}

class PhotoCameraScreen<T extends Object> extends StatefulWidget {
  const PhotoCameraScreen({
    super.key,
    required this.title,
    this.note,
    this.side = 1024,
    required this.keep,
    this.drop,
    this.skip,
    this.most,
    this.saves = true,
    required this.kit,
  });

  final String title;
  // steht klein über dem Auslöser
  final String? note;
  // die längere Seite; null verkleinert nicht
  final int? side;
  // macht aus dem Foto, was die Seite zurückgibt
  final Future<T> Function(Uint8List jpeg) keep;
  // räumt weg, was keep gespeichert hat; null heißt, es speichert nichts
  final Future<void> Function(T photo)? drop;
  // null: „Ohne Foto weiter“ ist dasselbe wie Zurück
  final ({String word, T value})? skip;
  // so viele hintereinander, null schließt nach dem ersten
  final int? most;
  // false: keep behält die Fotos nur im Speicher
  final bool saves;
  final PhotoKit kit;

  @override
  State<PhotoCameraScreen<T>> createState() => _PhotoCameraScreenState<T>();
}

class _PhotoCameraScreenState<T extends Object> extends State<PhotoCameraScreen<T>> {
  late Lens _lens = widget.kit.lens();
  late final AppLifecycleListener _life;
  var _cam = Cam.starting;
  bool _torch = false;
  bool _working = false;
  bool _failed = false;
  int _count = 0;
  // false, solange eine andere Seite oder die Sperre darüberliegt
  bool _shown = true;

  bool get _front {
    final life = WidgetsBinding.instance.lifecycleState;
    return _shown && (life == null || life == AppLifecycleState.resumed);
  }

  @override
  void initState() {
    super.initState();
    // nicht erst bei onHide: da steht der Klingel-Bildschirm schon und will die Kamera selbst
    _life = AppLifecycleListener(onInactive: _close, onResume: _reopen);
    if (_front) _open();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.valuesOf(context).enabled;
    if (shown == _shown) return;
    _shown = shown;
    shown ? _reopen() : _close();
  }

  @override
  void dispose() {
    _life.dispose();
    lensCloser.close(_lens);
    super.dispose();
  }

  Future<void> _open() async {
    final lens = _lens;
    if (!await lensCloser.free()) lensCloser.done.then((_) => _retry(lens)).ignore();
    if (!mounted || !identical(lens, _lens)) return;
    Cam cam;
    try {
      cam = await lens.open() ? Cam.ready : Cam.denied;
    } catch (_) {
      cam = Cam.broken;
    }
    // inzwischen geschlossen: das Ergebnis gehört zu einer alten Linse
    if (!mounted || !identical(lens, _lens)) return;
    setState(() => _cam = cam);
    if (cam != Cam.ready) return;
    await lens.lost;
    if (mounted && identical(lens, _lens)) setState(() => _cam = Cam.broken);
  }

  void _close() {
    lensCloser.close(_lens);
    _lens = widget.kit.lens();
    setState(() {
      if (_cam == Cam.ready) _cam = Cam.starting;
      _torch = false;
    });
  }

  // hier nie nach dem Recht fragen: die Frage selbst macht die Seite kurz inaktiv, das liefe im Kreis
  Future<void> _reopen() async {
    if (!_front) return;
    final lens = _lens;
    final allowed = await widget.kit.waker.cameraAllowed();
    if (!mounted || !identical(lens, _lens)) return;
    setState(() => _cam = allowed ? Cam.starting : Cam.denied);
    if (allowed) await _open();
  }

  // nur, solange lens noch die aktuelle ist
  void _retry(Lens lens) {
    if (!mounted || !identical(lens, _lens)) return;
    _close();
    _reopen();
  }

  void _torchTo(bool on) {
    setState(() => _torch = on);
    _lens.torch(on);
  }

  Future<void> _shoot() async {
    if (_working) return;
    final lens = _lens;
    HapticFeedback.mediumImpact();
    setState(() {
      _working = true;
      _failed = false;
    });
    final T photo;
    try {
      final shot = await lens.shoot();
      photo = await widget.keep(switch (widget.side) {
        null => shot,
        final side => await widget.kit.shrink(shot, side),
      });
    } catch (e) {
      logCause('Foto nicht gemacht', e);
      if (!mounted) return;
      setState(() {
        _working = false;
        // ging nur die Kamera zu, weil etwas anderes nach vorne kam, ist nichts schiefgegangen
        _failed = identical(lens, _lens);
      });
      return;
    }
    if (widget.most case final most?) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _count++;
      });
      if (_count == most) _skip();
      return;
    }
    if (mounted && ModalRoute.of(context)!.isCurrent) return Navigator.pop(context, photo);
    if (mounted) setState(() => _working = false);
    await widget.drop?.call(photo);
  }

  void _skip() {
    if (ModalRoute.of(context)!.isCurrent) Navigator.pop(context, widget.skip?.value);
  }

  bool get _saves => widget.drop != null || widget.most != null && widget.saves;

  String? get _line => switch (_cam) {
    Cam.denied => 'Kriegich darf die Kamera nicht nutzen.',
    Cam.broken => 'Die Kamera geht gerade nicht.',
    _ when _failed && !_saves => 'Das Foto hat nicht geklappt. Versuch es noch mal.',
    _ when _failed => 'Das Foto ließ sich nicht speichern. Versuch es noch mal.',
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final camera = _cam == Cam.starting || _cam == Cam.ready;
    final type = Theme.of(context).textTheme;
    final line = switch (_line) {
      final line? => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Semantics(liveRegion: true, child: Text(line, style: type.bodyLarge)),
      ),
      null => const SizedBox.shrink(),
    };
    final controls = [
      if (widget.note case final note?)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(note, textAlign: TextAlign.center, style: type.bodySmall),
        ),
      SizedBox(
        height: 72,
        child: Row(
          children: [
            const Spacer(),
            Shutter(size: 72, onPressed: _cam == Cam.ready && !_working ? _shoot : null),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: RestartCamera(lens: _lens, cam: _cam, onPressed: () => _retry(_lens)),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 4),
      ExcludeSemantics(
        child: Text(
          switch (_working) {
            false => 'Foto aufnehmen',
            true when !_saves => 'Wird verkleinert …',
            true => 'Wird gespeichert …',
          },
          textAlign: TextAlign.center,
          style: type.titleMedium,
        ),
      ),
      if (widget.most case final most?)
        Semantics(
          liveRegion: _count > 0,
          child: Text(
            _count == 0 ? 'höchstens $most hintereinander' : '$_count von $most',
            textAlign: TextAlign.center,
            style: type.bodyLarge,
          ),
        ),
      const SizedBox(height: 12),
      _buttons(camera: true),
    ];

    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: SafeArea(
        minimum: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: camera && MediaQuery.orientationOf(context) == Orientation.landscape
            // quer bliebe über dem Auslöser nur ein Streifen für das Bild
            ? Row(
                children: [
                  Expanded(child: _picture()),
                  const SizedBox(width: 16),
                  SizedBox(
                    width: 260,
                    child: Center(
                      child: SingleChildScrollView(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [line, ...controls]),
                      ),
                    ),
                  ),
                ],
              )
            : Padding(
                padding: sideInset(context),
                child: CustomScrollView(
                  slivers: [
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          line,
                          if (camera) ...[
                            Expanded(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 280),
                                // im Stack zählt nur minHeight, sonst schöbe das Bild den Auslöser aus der Seite
                                child: Stack(children: [Positioned.fill(child: _picture())]),
                              ),
                            ),
                            const SizedBox(height: 16),
                            ...controls,
                          ] else
                            _buttons(camera: false),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buttons({required bool camera}) => Wrap(
    alignment: camera ? WrapAlignment.center : WrapAlignment.start,
    spacing: 8,
    runSpacing: 8,
    children: [
      switch (_cam) {
        Cam.denied => OutlinedButton.icon(
          onPressed: widget.kit.waker.openAppSettings,
          icon: Icon(Icons.open_in_new_rounded, size: iconSize(context)),
          label: const Text('In Android öffnen'),
        ),
        Cam.broken => OutlinedButton.icon(
          onPressed: () => _retry(_lens),
          icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
          label: const Text('Noch mal versuchen'),
        ),
        _ => OutlinedButton.icon(
          onPressed: _cam == Cam.ready ? () => _torchTo(!_torch) : null,
          icon: Icon(_torch ? Icons.flashlight_off_rounded : Icons.flashlight_on_rounded, size: iconSize(context)),
          label: Text(_torch ? 'Licht aus' : 'Licht an'),
        ),
      },
      OutlinedButton.icon(
        // sonst fehlte das letzte Foto beim Ausfüllen
        onPressed: widget.most != null && _working ? null : _skip,
        icon: Icon(
          widget.skip == null && widget.most == null ? Icons.arrow_forward_rounded : Icons.check_rounded,
          size: iconSize(context),
        ),
        label: Text(widget.most == null ? widget.skip?.word ?? 'Ohne Foto weiter' : 'Fertig'),
      ),
    ],
  );

  // die Vorschau bringt ihr Format selbst mit, hier wird nichts zugeschnitten
  Widget _picture() {
    if (_cam == Cam.ready) return ExcludeSemantics(child: _lens.view());
    final p = Palette.of(context);
    return WholeFrame(
      ratio: MediaQuery.orientationOf(context) == Orientation.portrait ? 3 / 4 : 4 / 3,
      child: ColoredBox(
        color: p.chip,
        child: Center(
          child: Text(
            'Kamera startet …',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: p.inkSoft),
          ),
        ),
      ),
    );
  }
}
