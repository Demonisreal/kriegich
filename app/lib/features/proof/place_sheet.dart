import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/proofs.dart';
import '../../src/rust/api/proof.dart';
import '../../theme.dart';
import '../../walk/walk.dart';
import '../history/form_sheet.dart';
import 'labels.dart';
import 'proof_sheet.dart';

const _searchFor = Duration(seconds: 20);
// ungenauer lohnt sich das Merken nicht, „da“ hieße sonst zwei Straßen weiter
const _sharpEnough = 100.0;

// Android meldet eine fehlende Genauigkeit als 0, das hieße hier exakt
Fix _honest(Fix at) => at.accuracyM > 0 ? at : (lat: at.lat, lon: at.lon, accuracyM: double.infinity);

Future<bool> showPlaceSheet(
  BuildContext context, {
  required String title,
  required String? placeId,
  required Walker walker,
  required Stream<Fix> Function() fixes,
  required PlaceCheck Function(Fix at) check,
  required Future<void> Function(Fix at) keep,
  required WriteProof write,
}) => openProofSheet(
  context,
  (hold) => PlaceSheet(
    title: title,
    placeId: placeId,
    walker: walker,
    fixes: fixes,
    check: check,
    keep: (at) => hold(keep(at)),
    write: (proof) => hold(write(proof)),
  ),
);

class PlaceSheet extends StatefulWidget {
  const PlaceSheet({
    super.key,
    required this.title,
    required this.placeId,
    required this.walker,
    required this.fixes,
    required this.check,
    required this.keep,
    required this.write,
  });

  final String title;
  // null: noch keiner gemerkt
  final String? placeId;
  final Walker walker;
  final Stream<Fix> Function() fixes;
  final PlaceCheck Function(Fix at) check;
  // merkt den Ort und hakt ab, beides oder nichts; ein alter Ort geht erst dabei
  final Future<void> Function(Fix at) keep;
  final WriteProof write;

  @override
  State<PlaceSheet> createState() => _PlaceSheetState();
}

enum _Step { fresh, search, there, away, vague, coarse, nowhere, denied, off }

class _PlaceSheetState extends State<PlaceSheet> {
  late final AppLifecycleListener _life;
  late var _step = _known ? _Step.search : _Step.fresh;
  // „Ort neu merken“, der alte gilt weiter, bis der neue steht
  var _renew = false;
  var _meters = 0;
  var _busy = false;
  var _failed = false;
  // jede Suche hat ihre Nummer, eine späte Antwort der alten zählt nicht
  var _round = 0;
  StreamSubscription<Fix>? _fixes;
  Timer? _limit;

  bool get _known => widget.placeId != null && !_renew;

  @override
  void initState() {
    super.initState();
    // nicht onResume: die Frage nach dem Recht macht die App selbst kurz inaktiv
    _life = AppLifecycleListener(onHide: _hide, onShow: _back);
    if (_known) _search();
  }

  @override
  void dispose() {
    _life.dispose();
    _stop();
    super.dispose();
  }

  void _stop() {
    _round++;
    _limit?.cancel();
    _fixes?.cancel();
    _fixes = null;
  }

  void _hide() {
    if (!_busy) _stop();
  }

  Future<void> _back() async {
    if (_busy || _step == _Step.fresh) return;
    final blocked = const {_Step.denied, _Step.off, _Step.coarse}.contains(_step);
    if (!blocked && _step != _Step.search) return;
    final round = ++_round;
    try {
      final right = await widget.walker.state();
      if (!mounted || round != _round) return;
      if (_stepFor(right) case final step?) return _show(step);
      if (_step == _Step.coarse && right == WalkRight.coarse) return;
    } catch (e) {
      logCause('Standort nicht gefragt', e);
      return;
    }
    _known ? _search() : _show(_Step.fresh);
  }

  void _show(_Step step) => setState(() => _step = step);

  _Step? _stepFor(WalkRight right) => switch (right) {
    WalkRight.denied => _Step.denied,
    WalkRight.off => _Step.off,
    WalkRight.coarse || WalkRight.ready => null,
  };

  Future<void> _search() async {
    _stop();
    final round = _round;
    setState(() {
      _step = _Step.search;
      _failed = false;
    });
    WalkRight right;
    try {
      right = await widget.walker.state();
      if (right == WalkRight.denied && mounted && round == _round) right = await widget.walker.ask();
    } catch (e) {
      logCause('Standort nicht gefragt', e);
      if (mounted && round == _round) _show(_Step.nowhere);
      return;
    }
    if (!mounted || round != _round) return;
    if (_stepFor(right) case final step?) return _show(step);

    var last = _Step.nowhere;
    void over() {
      if (_busy) return;
      _stop();
      // grob kann mehrere Kilometer daneben liegen, das ist kein „weg“
      _show(right == WalkRight.coarse && last != _Step.nowhere ? _Step.coarse : last);
    }

    _limit = Timer(_searchFor, over);
    final spots = widget.fixes().map(_honest);
    _fixes = spots.listen(
      (at) {
        // beim Zugehen lebt das Sheet noch einen Moment
        if (!mounted || _busy || !ModalRoute.of(context)!.isCurrent) return;
        if (!_known) {
          if (at.accuracyM <= _sharpEnough) {
            _write(() => widget.keep(at), otherwise: _Step.fresh);
          } else {
            last = _Step.vague;
          }
          return;
        }
        final seen = widget.check(at);
        switch (seen.verdict) {
          case Verdict.inside:
            _tickHere();
          case Verdict.outside:
            last = _Step.away;
            _meters = seen.meters;
          case Verdict.unsure:
            last = _Step.vague;
        }
      },
      onError: (Object e) {
        logCause('Standort nicht gelesen', e);
        over();
      },
    );
  }

  void _tickHere() => _write(() => widget.write(ProofDraft.place(widget.placeId!)), otherwise: _Step.there);

  // otherwise: was dasteht, wenn es nicht geschrieben ist
  Future<void> _write(Future<void> Function() step, {required _Step otherwise}) async {
    if (_busy) return;
    _stop();
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await step();
      if (mounted) closeRoute<void>(context);
    } catch (e) {
      logCause('Ort nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
        _step = otherwise;
      });
    }
  }

  void _skip() => _write(
    () => widget.write(ProofDraft.none),
    // die Suche ist zu Ende, „wird gesucht“ stimmte nicht mehr
    otherwise: _step != _Step.search ? _step : (_known ? _Step.nowhere : _Step.fresh),
  );

  String get _line => switch (_step) {
    _Step.fresh when _renew => 'Der neue Ort ersetzt den alten. Bist du gerade dort?',
    _Step.fresh => 'Noch kein Ort gemerkt. Bist du gerade dort?',
    _Step.search => 'Standort wird gesucht …',
    _Step.there => 'Du bist da.',
    _Step.away => 'Du bist noch ${distanceText(_meters)} weg.',
    _Step.vague when !_known => 'Dein Standort ist gerade zu ungenau, um ihn zu merken.',
    _Step.vague || _Step.coarse => 'Dein Standort ist gerade zu ungenau.',
    _Step.nowhere => 'Kriegich findet deinen Standort gerade nicht.',
    _Step.denied => 'Kriegich darf deinen Standort nicht sehen.',
    _Step.off => 'Der Standort ist am Handy aus.',
  };

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    const wide = Size.fromHeight(52);
    Widget grey(IconData mark, String word, VoidCallback onTap) => OutlinedButton.icon(
      onPressed: _busy ? null : onTap,
      style: OutlinedButton.styleFrom(minimumSize: wide),
      icon: Icon(mark, size: icon),
      label: Text(word),
    );
    Widget black(IconData mark, String word, VoidCallback onTap) => FilledButton.icon(
      onPressed: _busy ? null : onTap,
      style: FilledButton.styleFrom(minimumSize: wide),
      icon: Icon(mark, size: icon),
      label: Text(word),
    );

    return FormSheet(
      busy: _busy,
      failed: _failed,
      foot: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          ?switch (_step) {
            _Step.fresh => black(Icons.place_rounded, 'Hier merken und abhaken', _search),
            _Step.search => null,
            _Step.there => black(Icons.check_rounded, 'Abhaken', _tickHere),
            _Step.away || _Step.vague || _Step.nowhere => grey(Icons.refresh_rounded, 'Noch mal', _search),
            _Step.coarse => grey(Icons.open_in_new_rounded, 'Genauen Standort erlauben', widget.walker.openAppSettings),
            _Step.denied => grey(Icons.open_in_new_rounded, 'In Android öffnen', widget.walker.openAppSettings),
            _Step.off => grey(Icons.location_on_outlined, 'Einschalten', widget.walker.openLocation),
          },
          grey(Icons.check_rounded, 'Ohne Nachweis abhaken', _skip),
        ],
      ),
      children: [
        ProofTitle(widget.title),
        const SizedBox(height: 8),
        Semantics(liveRegion: true, child: Text(_line, style: type.bodyLarge)),
        if (_step == _Step.away)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _renew = true;
                      _step = _Step.fresh;
                    }),
              style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
              icon: Icon(Icons.place_rounded, size: icon),
              label: const Text('Ort neu merken'),
            ),
          ),
      ],
    );
  }
}
