import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/bath.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/bath.dart' show BathLength;
import '../../theme.dart';
import '../shell/section_card.dart' show roomForSymbol;
import '../tasks/labels.dart' show aboutMinutes;
import '../today/today.dart' show dayAndMonth, nextDay;
import '../today/track.dart' show TapPause;
import '../wake/tones_screen.dart' show toneTitle;
import 'bath_device.dart';

enum RoundEnd { overview, restock }

String roughMinutes(int secs) => switch ((secs / 60).round()) {
  _ when secs < 45 => 'weniger als eine Minute',
  1 => 'etwa 1 Minute',
  final n => 'etwa $n Minuten',
};

// der Stand liegt außerhalb der Seite, damit „Weitermachen“ dort anfängt, wo aufgehört wurde
class RoundMark {
  var at = 0;
  final finished = <int>{};
  // das Endbild war da, seitdem ist nichts mehr offen
  var over = false;
}

class RoundScreen extends StatefulWidget {
  const RoundScreen({
    super.key,
    required this.db,
    required this.steps,
    required this.length,
    required this.mark,
    this.device,
    this.music = false,
    this.onPickSongs,
    this.elapsed,
  });

  final AppDb db;
  final List<BathStepRow> steps;
  final BathLength length;
  final RoundMark mark;
  // null: das Display bleibt nicht an, und Musik gibt es keine
  final BathDevice? device;
  final bool music;
  final Future<void> Function(BuildContext)? onPickSongs;

  final Duration Function()? elapsed;

  @override
  State<RoundScreen> createState() => _RoundScreenState();
}

class _RoundScreenState extends State<RoundScreen> {
  // nasse Finger tippen schnell doppelt, und der nächste Knopf liegt oft an derselben Stelle
  late final _taps = TapPause(elapsed: widget.elapsed);
  var _busy = false;
  // steht als Zeile da, eine Snackbar läge über „Weiter“
  var _failed = false;
  var _allSkipped = false;
  var _undone = false;
  BathDone? _saved;

  RoundMark get _mark => widget.mark;
  int get _at => _mark.at;
  Set<int> get _finished => _mark.finished;
  bool get _tooSoon => _busy || _taps.blocks('runde', const Duration(milliseconds: 400));

  @override
  void initState() {
    super.initState();
    widget.device?.stayAwake(true);
  }

  @override
  void dispose() {
    widget.device?.stayAwake(false);
    super.dispose();
  }

  void _move({required bool finished}) {
    if (_tooSoon) return;
    if (_at + 1 < widget.steps.length) {
      return setState(() {
        finished ? _finished.add(_at) : _finished.remove(_at);
        _mark.at++;
        _failed = false;
      });
    }
    if (!finished && _finished.difference({_at}).isEmpty) {
      _mark.over = true;
      return setState(() => _allSkipped = true);
    }
    _finish();
  }

  void _back() {
    if (_tooSoon) return;
    setState(() {
      _finished.remove(--_mark.at);
      _failed = false;
    });
  }

  void _enough() {
    if (!_tooSoon) _finish();
  }

  // vom Endbild zurück zum Schritt, auf dem die Runde stand
  void _again() {
    if (_tooSoon) return;
    _mark.over = false;
    setState(() {
      _saved = null;
      _allSkipped = _undone = _failed = false;
    });
  }

  void _leave(RoundEnd end) {
    if (!_tooSoon) Navigator.pop(context, end);
  }

  Future<void> _finish() async {
    setState(() => _busy = true);
    try {
      final saved = await widget.db.finishBath(widget.length);
      _mark.over = true;
      if (mounted) {
        setState(() {
          _saved = saved;
          _failed = false;
        });
      }
    } catch (e) {
      logCause('Bad-Runde nicht gespeichert', e);
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo() async {
    if (_tooSoon) return;
    setState(() => _busy = true);
    try {
      await _saved!.undo();
      if (mounted) {
        setState(() {
          _undone = true;
          _failed = false;
        });
      }
    } catch (e) {
      logCause('Bad-Runde nicht zurückgenommen', e);
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final over = _allSkipped || _saved != null;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16) + sideInset(context),
          child: over ? _end(context) : _step(context),
        ),
      ),
    );
  }

  Widget _unsaved(TextTheme type) => Semantics(liveRegion: true, child: Text(notSaved, style: type.bodyLarge));

  Widget _step(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final step = widget.steps[_at];
    final after = _at + 1 < widget.steps.length ? widget.steps[_at + 1].name : 'Fertig';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: _flush(
            context,
            TextButton.icon(
              onPressed: () => Navigator.pop(context),
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: const Text('Aufhören'),
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              child: Semantics(
                container: true,
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Schritt ${_at + 1} von ${widget.steps.length}', style: soft),
                    const SizedBox(height: 8),
                    Text(step.name, style: type.displaySmall),
                    const SizedBox(height: 8),
                    if (step.id == brushStep)
                      BrushTime(key: ValueKey(_at), secs: step.secs)
                    else
                      Text(roughMinutes(step.secs), style: type.titleMedium),
                    const SizedBox(height: 20),
                    Text('Danach: $after', style: soft),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_failed) _unsaved(type),
        if (widget.device case final device? when widget.music)
          _MusicBar(device: device, onPickSongs: widget.onPickSongs),
        _flush(
          context,
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: _at == 0 || _busy ? null : _back,
                icon: Icon(Icons.arrow_back_rounded, size: iconSize(context)),
                label: const Text('Zurück'),
              ),
              TextButton.icon(
                onPressed: _busy ? null : () => _move(finished: false),
                icon: Icon(Icons.redo_rounded, size: iconSize(context)),
                label: const Text('Überspringen'),
              ),
              if (_finished.isNotEmpty)
                TextButton.icon(
                  onPressed: _busy ? null : _enough,
                  icon: Icon(Icons.done_all_rounded, size: iconSize(context)),
                  label: const Text('Reicht für heute'),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: () => _move(finished: true),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(76), textStyle: type.titleLarge),
          icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context, 26)),
          label: const Text('Weiter'),
        ),
      ],
    );
  }

  Widget _end(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final saved = _saved;
    final (head, line) = switch (saved) {
      null => ('Heute nichts davon. Das ist in Ordnung.', null),
      _ when _undone => ('Rückgängig gemacht. Nichts ist eingetragen.', null),
      (tick: BathTick.ticked, :final task, day: _, next: _, undo: _) => (_thanks, '‚$task‘ ist abgehakt.'),
      (tick: BathTick.weekDone, :final task, day: _, next: _, undo: _) => (
        _thanks,
        '‚$task‘ ist für diese Woche schon geschafft. $_counts',
      ),
      (tick: BathTick.later, :final task, :final day, :final next?, undo: _) => (
        _thanks,
        '‚$task‘ steht erst ${next == nextDay(day) ? 'morgen' : 'am ${dayAndMonth(next)}'} an. $_counts',
      ),
      (tick: BathTick.notDue, :final task, day: _, next: _, undo: _) => (
        _thanks,
        'Heute war ‚$task‘ nicht dran. $_counts',
      ),
      _ => (_thanks, null),
    };
    return Column(
      // sonst verwandelt sich „Weiter“ in „Zur Übersicht“, und die Schriftstile lassen sich nicht überblenden
      key: const ValueKey('ende'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    container: true,
                    liveRegion: true,
                    header: true,
                    // „eingetragen“ bräche sonst bei großer Schrift mitten im Wort
                    child: Text(head, style: roomForSymbol(context) ? type.displaySmall : type.headlineSmall),
                  ),
                  if (line != null) ...[const SizedBox(height: 12), Text(line, style: type.bodyLarge)],
                  if (_failed) ...[const SizedBox(height: 12), _unsaved(type)],
                  const SizedBox(height: 12),
                  if (saved == null)
                    OutlinedButton.icon(
                      onPressed: _again,
                      icon: Icon(Icons.arrow_back_rounded, size: iconSize(context)),
                      label: const Text('Zurück'),
                    )
                  else if (_undone)
                    OutlinedButton.icon(
                      onPressed: _again,
                      icon: Icon(Icons.play_arrow_rounded, size: iconSize(context)),
                      label: const Text('Weitermachen'),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _undo,
                      icon: Icon(Icons.undo_rounded, size: iconSize(context)),
                      label: const Text('Rückgängig'),
                    ),
                ],
              ),
            ),
          ),
        ),
        OutlinedButton.icon(
          onPressed: () => _leave(RoundEnd.restock),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          icon: Icon(Icons.shopping_basket_outlined, size: iconSize(context)),
          label: const Text('Etwas ist leer'),
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: () => _leave(RoundEnd.overview),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(60)),
          icon: Icon(Icons.check_rounded, size: iconSize(context)),
          label: const Text('Zur Übersicht'),
        ),
      ],
    );
  }
}

const _thanks = 'Fertig. Schön, dass du dich gekümmert hast.';
const _counts = 'Die Runde zählt trotzdem.';

// das Symbol bündig mit dem Text, bei großer Schrift ist der Innenabstand kleiner
Widget _flush(BuildContext context, Widget buttons) =>
    Transform.translate(offset: Offset(roomForSymbol(context) ? -12 : -8, 0), child: buttons);

// höchstens alle 30 Sekunden neu, damit keine Zahl läuft
class BrushTime extends StatefulWidget {
  const BrushTime({super.key, required this.secs});

  final int secs;

  @override
  State<BrushTime> createState() => _BrushTimeState();
}

class _BrushTimeState extends State<BrushTime> {
  late int _left = widget.secs;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (timer) {
      setState(() => _left -= 30);
      if (_left <= 0) timer.cancel();
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(
    _left <= 0 ? 'Fertig geputzt, wann du magst.' : aboutMinutes(_left),
    style: Theme.of(context).textTheme.titleMedium,
  );
}

class _MusicBar extends StatefulWidget {
  const _MusicBar({required this.device, required this.onPickSongs});

  final BathDevice device;
  final Future<void> Function(BuildContext)? onPickSongs;

  @override
  State<_MusicBar> createState() => _MusicBarState();
}

class _MusicBarState extends State<_MusicBar> {
  BathSound? _sound;
  String? _song;
  late final StreamSubscription<String?> _songs;

  @override
  void initState() {
    super.initState();
    _songs = widget.device.songs.listen((song) => setState(() => _song = song == null ? null : toneTitle(song)));
    _play(widget.device.start);
  }

  @override
  void dispose() {
    _songs.cancel();
    widget.device.stop();
    super.dispose();
  }

  Future<void> _play(Future<BathSound> Function() ask) async {
    final sound = await ask();
    if (mounted) setState(() => _sound = sound);
  }

  Future<void> _pick(Future<void> Function(BuildContext) pick) async {
    await pick(context);
    if (mounted) await _play(widget.device.start);
  }

  Future<void> _pause() async {
    await widget.device.pause();
    if (mounted) setState(() => _song = null);
  }

  @override
  Widget build(BuildContext context) {
    final song = _song;
    final said = switch (_sound) {
      BathSound.noSongs => 'Noch keine Lieder gewählt.',
      BathSound.alarm => 'Solange der Wecker läuft, bleibt die Musik aus.',
      BathSound.failed => 'Die Musik geht gerade nicht.',
      BathSound.playing || null => song,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (said != null)
          Text(said, maxLines: song == said && !roomForSymbol(context) ? 1 : 2, overflow: TextOverflow.ellipsis),
        _flush(
          context,
          Wrap(
            spacing: 4,
            children: [
              if (_sound == BathSound.noSongs)
                if (widget.onPickSongs case final pick?)
                  TextButton.icon(
                    onPressed: () => _pick(pick),
                    icon: Icon(Icons.library_music_rounded, size: iconSize(context)),
                    label: const Text('Lieder wählen'),
                  )
                else
                  const SizedBox.shrink()
              else if (_sound == BathSound.playing && song != null) ...[
                TextButton.icon(
                  onPressed: _pause,
                  icon: Icon(Icons.pause_rounded, size: iconSize(context)),
                  label: const Text('Pause'),
                ),
                TextButton.icon(
                  onPressed: () => _play(widget.device.next),
                  icon: Icon(Icons.skip_next_rounded, size: iconSize(context)),
                  label: const Text('Nächstes Lied'),
                ),
              ] else if (_sound != null)
                TextButton.icon(
                  onPressed: () => _play(widget.device.start),
                  icon: Icon(Icons.play_arrow_rounded, size: iconSize(context)),
                  label: const Text('Musik an'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
