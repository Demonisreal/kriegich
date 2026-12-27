import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/wake.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import '../history/form_sheet.dart' show SaveScope;
import '../settings/missing.dart';
import '../shell/suggestions.dart';
import '../tasks/editor_screen.dart' show Edited;
import 'labels.dart';
import 'lens.dart';

class _Photo {
  _Photo({required this.id, required this.thumbPath, required this.embedding, required this.model, this.fresh = false});

  final String id;
  final String thumbPath;
  final Float32List embedding;
  final String model;
  // erst in diesem Editor aufgenommen, ohne Speichern muss das Vorschaubild wieder weg
  final bool fresh;
}

const _slots = 5;

class TargetScreen extends StatefulWidget {
  const TargetScreen({
    super.key,
    required this.db,
    required this.vision,
    required this.waker,
    this.target,
    this.lens = CameraLens.new,
  });

  final AppDb db;
  final Vision vision;
  final Waker waker;
  final (WakeTarget, List<WakeRef>)? target;
  final Lens Function() lens;

  @override
  State<TargetScreen> createState() => _TargetScreenState();
}

class _TargetScreenState extends State<TargetScreen> {
  late final _name = TextEditingController(text: widget.target?.$1.name ?? '');
  final _nameFocus = FocusNode();
  late final _photos = [
    for (final r in widget.target?.$2 ?? const <WakeRef>[])
      _Photo(id: r.id, thumbPath: r.thumbPath, embedding: floats(r.embedding), model: r.model),
  ];
  late final String _start = _shape();
  late final Directory _dir = widget.db.dir!;
  late Lens _lens = widget.lens();
  late final AppLifecycleListener _life;
  var _cam = Cam.starting;
  bool _torch = false;
  // Platz, an dem gerade ein Foto verarbeitet wird
  int? _working;
  int? _replacing;
  double? _threshold;
  List<int> _outliers = const [];
  bool _testing = false;
  WakeCheck? _tested;
  bool _dark = false;
  bool _shotFailed = false;
  bool _tried = false;
  bool _busy = false;
  bool _saved = false;
  String? _deleteError;

  bool get _isNew => widget.target == null;

  @override
  void initState() {
    super.initState();
    // nicht erst bei onHide: da steht der Klingel-Bildschirm schon und will die Kamera selbst
    _life = AppLifecycleListener(onInactive: _close, onResume: _reopen);
    final life = WidgetsBinding.instance.lifecycleState;
    if (life == null || life == AppLifecycleState.resumed) _open();
    if (_photos.length >= 3) _calibrate();
  }

  @override
  void dispose() {
    _life.dispose();
    lensCloser.close(_lens);
    _name.dispose();
    _nameFocus.dispose();
    if (!_saved) {
      for (final p in _photos) {
        if (p.fresh) _drop(p);
      }
    }
    super.dispose();
  }

  Future<void> _open() async {
    final lens = _lens;
    if (!await lensCloser.free()) unawaited(lensCloser.done.then((_) => _retry(lens)));
    if (!mounted || !identical(lens, _lens)) return;
    Cam cam;
    try {
      cam = await lens.open() ? Cam.ready : Cam.denied;
    } catch (_) {
      cam = Cam.broken;
    }
    // inzwischen verborgen oder geschlossen: das Ergebnis gehört zu einer alten Linse
    if (!mounted || !identical(lens, _lens)) return;
    setState(() => _cam = cam);
    if (cam != Cam.ready) return;
    await lens.lost;
    if (mounted && identical(lens, _lens)) setState(() => _cam = Cam.broken);
  }

  // nur, solange lens noch die aktuelle ist
  void _retry(Lens lens) {
    if (!mounted || !identical(lens, _lens)) return;
    _close();
    _reopen();
  }

  void _close() {
    lensCloser.close(_lens);
    _lens = widget.lens();
    setState(() {
      if (_cam == Cam.ready) _cam = Cam.starting;
      _torch = false;
    });
  }

  // hier nie nach dem Recht fragen: die Frage selbst macht die Seite kurz inaktiv, das liefe im Kreis
  Future<void> _reopen() async {
    final lens = _lens;
    final allowed = await widget.waker.cameraAllowed();
    if (!mounted || !identical(lens, _lens)) return;
    setState(() => _cam = allowed ? Cam.starting : Cam.denied);
    if (allowed) await _open();
  }

  void _drop(_Photo p) => File('${_dir.path}/${p.thumbPath}').delete().ignore();

  String _shape() => [_name.text.trim(), for (final p in _photos) p.id].join('\n');

  String? get _missing {
    if (_name.text.trim().isEmpty) return 'Gib dem Gegenstand noch einen Namen.';
    if (_photos.length < 3) return 'Nimm mindestens 3 Fotos auf.';
    return null;
  }

  Future<void> _calibrate() async {
    if (_photos.length < 2) {
      setState(() {
        _threshold = null;
        _outliers = const [];
      });
      return;
    }
    final calib = await widget.vision.calibrate([for (final p in _photos) p.embedding]);
    if (!mounted) return;
    setState(() {
      _threshold = calib.threshold;
      // bei zwei Fotos ist jedes das Ausreißerfoto des anderen, das sagt noch nichts
      _outliers = _photos.length >= 3 ? calib.outliers.toList() : const [];
    });
  }

  Future<void> _torchTo(bool on) async {
    setState(() => _torch = on);
    await _lens.torch(on);
  }

  Future<void> _shoot() async {
    final slot = _replacing ?? _photos.length;
    final lens = _lens;
    unawaited(HapticFeedback.mediumImpact());
    setState(() {
      _working = slot;
      _shotFailed = false;
      _tested = null;
    });
    try {
      final other = [
        for (final (i, p) in _photos.indexed)
          if (i != slot) File('${_dir.path}/${p.thumbPath}'),
      ].firstOrNull;
      final like = other != null && other.existsSync() ? await other.readAsBytes() : null;
      final thumb = await widget.vision.thumb(await lens.shoot(), like: like);
      final id = newId();
      final path = 'wake/thumbs/$id.jpg';
      final file = File('${_dir.path}/$path');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(thumb, flush: true);
      final photo = _Photo(
        id: id,
        thumbPath: path,
        embedding: await widget.vision.embed(thumb),
        model: widget.vision.model,
        fresh: true,
      );
      if (!mounted) {
        _drop(photo);
        return;
      }
      setState(() {
        if (slot < _photos.length) {
          // ein altes Foto aus der DB räumt saveTarget weg, ein frisches liegt nur hier
          final old = _photos[slot];
          if (old.fresh) _drop(old);
          _photos[slot] = photo;
        } else {
          _photos.add(photo);
        }
        _replacing = null;
      });
      await _calibrate();
    } catch (_) {
      // ging nur die Kamera zu, weil etwas anderes nach vorne kam, ist nichts schiefgegangen
      if (mounted) setState(() => _shotFailed = identical(lens, _lens));
    } finally {
      if (mounted) setState(() => _working = null);
    }
  }

  void _remove(int i) {
    setState(() {
      final old = _photos.removeAt(i);
      if (old.fresh) _drop(old);
      _replacing = null;
      _tested = null;
    });
    _calibrate();
  }

  Future<void> _test() async {
    final lens = _lens;
    // geht die Kamera während der Prüfung zu, ist die Lampe aus
    final lit = _torch;
    setState(() {
      _testing = true;
      _tested = null;
      _shotFailed = false;
    });
    try {
      final refs = [for (final p in _photos) p.embedding];
      final threshold = _threshold ?? (await widget.vision.calibrate(refs)).threshold;
      final checked = await widget.vision.check(await lens.shoot(), refs, threshold);
      if (!mounted) return;
      setState(() {
        _tested = checked;
        _dark = checked.dark && !lit;
      });
    } catch (_) {
      if (mounted) setState(() => _shotFailed = identical(lens, _lens));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _openPhoto(int i) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (sheet) => _PhotoSheet(file: File('${_dir.path}/${_photos[i].thumbPath}'), index: i),
    );
    if (!mounted) return;
    if (picked == 'replace') setState(() => _replacing = i);
    if (picked == 'delete') _remove(i);
  }

  Future<void> _trySave() async {
    if (_missing != null) {
      setState(() => _tried = true);
      if (_name.text.trim().isEmpty) _nameFocus.requestFocus();
      return;
    }
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() => _busy = true);
    try {
      final refs = [for (final p in _photos) p.embedding];
      final calib = await widget.vision.calibrate(refs);
      final id = await widget.db.saveTarget(
        id: widget.target?.$1.id,
        name: _name.text.trim(),
        refs: [
          for (final p in _photos) RefDraft(id: p.id, thumbPath: p.thumbPath, embedding: p.embedding, model: p.model),
        ],
        threshold: calib.threshold,
      );
      _saved = true;
      final note = _isNew ? null : await _lockNote();
      if (!mounted) return;
      if (note != null) snack(context, note);
      Navigator.pop<Edited>(context, (id: id, deleted: false));
    } catch (e) {
      _failed('Gegenstand nicht gespeichert', e);
    }
  }

  void _failed(String what, Object e) {
    logCause(what, e);
    // nach dem Zurück bleibt _busy, sonst ließe sich während der Animation doppelt tippen
    if (!mounted) return;
    setState(() => _busy = false);
    snack(context, notSaved);
  }

  // bei jedem Gegenstand, sonst verriete er, welcher gleich dran ist; klemmt Kotlin, fehlt nur der Satz
  Future<String?> _lockNote() async => lockNote(await lockedOrNull(widget.waker) ?? const []);

  // ohne Rückgängig: die Vorschaubilder sind nach dem Löschen weg
  Future<void> _delete() async {
    final sure = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Gegenstand löschen?'),
        content: const Text('Die Fotos sind dann auch weg.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Abbrechen')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Löschen')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final id = widget.target!.$1.id;
    setState(() {
      _busy = true;
      _deleteError = null;
    });
    try {
      await widget.db.deleteTarget(id, model: widget.vision.model);
      final note = await _lockNote();
      if (!mounted) return;
      if (note != null) snack(context, note);
      Navigator.pop<Edited>(context, (id: id, deleted: true));
    } on WakeRuleError catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleteError = e.message;
        });
      }
    } catch (e) {
      _failed('Gegenstand nicht gelöscht', e);
    }
  }

  Future<void> _leave() async {
    final discard = await showDialog<bool>(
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
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  String? get _testLine => switch (_tested) {
    null => null,
    WakeCheck(pass: true) => 'Passt.',
    _ when _dark => 'Zu dunkel. Taschenlampe an?',
    _ => 'Passt nicht. Halte es in die Mitte, so nah wie auf deinen Fotos.',
  };

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: p.inkSoft);
    final ready = _cam == Cam.ready && _working == null && !_testing;
    final full = _photos.length >= _slots && _replacing == null;
    final outlier = _outliers.where((i) => i < _photos.length).firstOrNull;

    // beim Tippen ändern sich nur Zurück-Schutz und Hinweis, nicht die Kamera-Vorschau
    return ListenableBuilder(
      listenable: _name,
      builder: (context, page) => SaveScope(busy: _busy, changed: _shape() != _start, onLeave: _leave, child: page!),
      child: Scaffold(
        appBar: AppBar(title: const Text('Gegenstand')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24) + sideInset(context),
          children: [
            const Heading('Name'),
            FillChips(names: wakeTargets, text: _name),
            Semantics(
              label: 'Name',
              child: TextField(
                controller: _name,
                focusNode: _nameFocus,
                maxLength: 40,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
              ),
            ),
            const Heading('Fotos'),
            if (_cam == Cam.denied)
              Missing(
                text: 'Kriegich darf die Kamera nicht nutzen. Ohne Fotos lässt sich kein Gegenstand einrichten.',
                onOpen: widget.waker.openAppSettings,
              )
            else ...[
              // hochkant passt der Auslöser darunter mit auf den Bildschirm
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
                child: _cam == Cam.ready
                    ? ExcludeSemantics(child: _lens.view())
                    : WholeFrame(
                        ratio: 3 / 4,
                        child: ColoredBox(
                          color: p.chip,
                          child: Center(
                            child: _cam == Cam.broken
                                ? Text('Die Kamera geht gerade nicht.', style: type.bodyLarge)
                                : Text('Kamera startet …', style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                          ),
                        ),
                      ),
              ),
              const SizedBox(height: 12),
              if (_cam == Cam.broken)
                Center(
                  child: OutlinedButton.icon(
                    onPressed: () => _retry(_lens),
                    icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
                    label: const Text('Noch mal versuchen'),
                  ),
                )
              else
                SizedBox(
                  height: 64,
                  child: Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Torch(
                            on: _torch,
                            lit: _torch,
                            onPressed: _cam == Cam.ready ? () => _torchTo(!_torch) : null,
                          ),
                        ),
                      ),
                      Shutter(
                        size: 64,
                        label: _replacing == null ? 'Foto aufnehmen' : 'Foto ${_replacing! + 1} neu aufnehmen',
                        onPressed: ready && !full ? _shoot : null,
                        quiet: true,
                      ),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: RestartCamera(lens: _lens, cam: _cam, onPressed: () => _retry(_lens)),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < _slots; i++)
                  _Slot(
                    file: i < _photos.length ? File('${_dir.path}/${_photos[i].thumbPath}') : null,
                    index: i,
                    working: _working == i,
                    marked: _replacing == i,
                    odd: outlier == i,
                    onTap: i < _photos.length && _working == null ? () => _openPhoto(i) : null,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '3 bis 5 Fotos, jedes aus einem anderen Winkel, der Gegenstand in der Mitte. Eins gern mit Taschenlampe.',
              style: note,
            ),
            if (_shotFailed) ...[
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text('Das Foto hat nicht geklappt. Versuch es noch mal.', style: type.bodyLarge),
              ),
            ],
            if (outlier != null) ...[
              const SizedBox(height: 16),
              _Outlier(
                file: File('${_dir.path}/${_photos[outlier].thumbPath}'),
                onReplace: () => setState(() => _replacing = outlier),
                onDelete: _photos.length > 3 && _working == null ? () => _remove(outlier) : null,
              ),
            ],
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: _photos.length >= 3 && ready ? _test : null,
                child: Text(_testing ? 'Moment …' : 'Jetzt testen'),
              ),
            ),
            if (_testLine case final line?) ...[
              const SizedBox(height: 8),
              Semantics(liveRegion: true, child: Text(line, style: type.bodyLarge)),
              // nur im Debug-Build, zum Kalibrieren der Schwelle
              if (kDebugMode && _threshold != null)
                Text(
                  'Ähnlichkeit ${_tested!.score.toStringAsFixed(2)}, Schwelle ${_threshold!.toStringAsFixed(2)}',
                  style: note,
                ),
            ] else if (_photos.length < 3) ...[
              const SizedBox(height: 8),
              Text('Testen geht ab 3 Fotos.', style: note),
            ],
            if (!_isNew) ...[
              const SizedBox(height: 24),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _busy ? null : _delete,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Gegenstand löschen'),
                ),
              ),
              if (_deleteError case final error?)
                Semantics(liveRegion: true, child: Text(error, style: type.bodyLarge)),
            ],
          ],
        ),
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Padding(
              padding: sideInset(context),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListenableBuilder(
                    listenable: _name,
                    builder: (context, _) => switch (_tried ? _missing : null) {
                      final missing? => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(missing, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                        ),
                      ),
                      null => const SizedBox.shrink(),
                    },
                  ),
                  FilledButton.icon(
                    onPressed: _busy || _working != null ? null : _trySave,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    icon: Icon(Icons.check_rounded, size: iconSize(context)),
                    label: const Text('Speichern'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RefThumb extends StatelessWidget {
  const RefThumb(this.file, {super.key, this.size = 56});

  final File file;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: size < 40 ? BorderRadius.circular(6) : coverRadius,
      child: Image.file(
        file,
        width: size,
        height: size,
        fit: BoxFit.cover,
        // ein kaputtes Vorschaubild soll den Editor nicht sprengen
        errorBuilder: (context, _, _) => ColoredBox(color: Palette.of(context).chip),
      ),
    );
  }
}

class _Slot extends StatelessWidget {
  const _Slot({
    required this.file,
    required this.index,
    required this.working,
    required this.marked,
    required this.odd,
    this.onTap,
  });

  final File? file;
  final int index;
  final bool working;
  // wird beim nächsten Auslösen ersetzt
  final bool marked;
  // das Ausreißerfoto aus der Zeile darunter
  final bool odd;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final shot = file;
    final Widget face;
    if (working) {
      face = Padding(
        padding: const EdgeInsets.all(16),
        child: CircularProgressIndicator(strokeWidth: 2.5, color: p.ink, backgroundColor: p.line),
      );
    } else if (shot != null) {
      face = Opacity(opacity: marked ? 0.4 : 1, child: RefThumb(shot));
    } else {
      face = const SizedBox.shrink();
    }
    return Semantics(
      button: onTap != null,
      label: shot == null ? 'Foto ${index + 1}, leer' : 'Foto ${index + 1}',
      value: working
          ? 'wird verarbeitet'
          : marked
          ? 'wird ersetzt'
          : odd
          ? 'passt nicht zu den anderen'
          : null,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: coverRadius,
        child: Container(
          width: 56,
          height: 56,
          foregroundDecoration: marked || odd || shot == null || working
              ? BoxDecoration(
                  borderRadius: coverRadius,
                  border: Border.all(color: marked || odd ? p.ink : p.ring, width: marked || odd ? 2 : 1.5),
                )
              : null,
          child: face,
        ),
      ),
    );
  }
}

class _Outlier extends StatelessWidget {
  const _Outlier({required this.file, required this.onReplace, this.onDelete});

  final File file;
  final VoidCallback onReplace;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            ExcludeSemantics(child: RefThumb(file, size: 42)),
            const SizedBox(width: 12),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text('Dieses Foto passt nicht zu den anderen.', style: type.bodyLarge),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          children: [
            Transform.translate(
              offset: const Offset(-12, 0),
              child: TextButton(onPressed: onReplace, child: const Text('Ersetzen')),
            ),
            if (onDelete != null)
              Transform.translate(
                offset: const Offset(-12, 0),
                child: TextButton(onPressed: onDelete, child: const Text('Löschen')),
              ),
          ],
        ),
      ],
    );
  }
}

class _PhotoSheet extends StatelessWidget {
  const _PhotoSheet({required this.file, required this.index});

  final File file;
  final int index;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Foto ${index + 1}', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
            child: WholeFrame(
              ratio: 3 / 4,
              child: ColoredBox(
                color: Palette.of(context).chip,
                child: Image.file(file, fit: BoxFit.contain, errorBuilder: (_, _, _) => const SizedBox.expand()),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(onPressed: () => Navigator.pop(context, 'replace'), child: const Text('Ersetzen')),
              TextButton(onPressed: () => Navigator.pop(context, 'delete'), child: const Text('Löschen')),
            ],
          ),
        ],
      ),
    );
  }
}
