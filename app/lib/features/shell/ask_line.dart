import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../sync/account.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import 'ai_notice.dart';

typedef AskAi = ({Account account, ApiClient api});

// ein Knopf, der den eigenen Server fragt; darüber steht, was gerade ist
class AskLine<T> extends StatefulWidget {
  const AskLine({
    super.key,
    required this.agreed,
    this.first,
    required this.label,
    required this.icon,
    required this.waiting,
    required this.unreadable,
    this.rest = byHand,
    this.offer = true,
    this.now = false,
    required this.ask,
    required this.onFound,
  });

  // zeigt beim ersten Mal, was verschickt wird; false heißt: nichts verschicken
  final Future<bool> Function(BuildContext context) agreed;
  // was vor dem Fragen noch fehlt, etwa ein Foto; false heißt: doch nicht
  final Future<bool> Function()? first;
  final String label;
  final IconData icon;
  final String waiting;
  final String unreadable;
  final String rest;
  // false: es gibt nichts mehr zu fragen, der Satz bleibt stehen
  final bool offer;
  // gleich fragen, zugestimmt ist schon
  final bool now;
  final Future<T> Function(Future<void> stop) ask;
  // trägt es ein und sagt das in einem Satz
  final FutureOr<String> Function(T seen) onFound;

  @override
  State<AskLine<T>> createState() => _AskLineState<T>();
}

class _AskLineState<T> extends State<AskLine<T>> with AutomaticKeepAliveClientMixin {
  // solange der Server gefragt ist; complete() bricht ab
  Completer<void>? _asking;
  bool _open = false;
  bool _out = false;
  String? _said;

  // weggescrollt bräche die Liste sonst eine bezahlte Frage ab
  @override
  bool get wantKeepAlive => _asking != null || _said != null;

  @override
  void initState() {
    super.initState();
    if (widget.now) _ask();
  }

  @override
  void dispose() {
    _asking?.complete();
    super.dispose();
  }

  void _stop() {
    final asking = _asking;
    if (asking == null) return;
    setState(() => _asking = null);
    updateKeepAlive();
    asking.complete();
  }

  Future<void> _go() async {
    if (_open || _asking != null) return;
    _open = true;
    try {
      if (!await widget.agreed(context)) return;
      if (widget.first case final first? when !await first()) return;
    } catch (e) {
      logCause('Frage an die KI nicht vorbereitet', e);
      if (!mounted) return;
      setState(() => _said = aiHint(e, unreadable: widget.unreadable, rest: widget.rest));
      updateKeepAlive();
      return;
    } finally {
      _open = false;
    }
    if (mounted) await _ask();
  }

  Future<void> _ask() async {
    final asking = Completer<void>();
    setState(() {
      _asking = asking;
      _said = null;
    });
    updateKeepAlive();
    String said;
    var out = false;
    try {
      final seen = await widget.ask(asking.future);
      if (!mounted || !identical(asking, _asking)) return;
      said = await widget.onFound(seen);
    } catch (e) {
      if (!mounted || !identical(asking, _asking)) return;
      logCause('Frage an die KI ging nicht', e);
      said = aiHint(e, unreadable: widget.unreadable, rest: widget.rest);
      out = signedOut(e);
    }
    if (!mounted || !identical(asking, _asking)) return;
    setState(() {
      _asking = null;
      _said = said;
      _out = out;
    });
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final icon = iconSize(context);
    final asking = _asking != null;
    final line = asking ? widget.waiting : _said;
    final button = asking || widget.offer && !_out;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (line != null)
          Padding(
            padding: EdgeInsets.only(bottom: button ? 10 : 0),
            // ohne eigenen Knoten landet der Satz im Textfeld der Karte, und Android verschluckt ihn
            child: Semantics(
              container: true,
              liveRegion: true,
              child: Text(line, style: Theme.of(context).textTheme.bodyLarge),
            ),
          ),
        if (button)
          OutlinedButton.icon(
            onPressed: asking ? _stop : _go,
            icon: Icon(asking ? Icons.close_rounded : widget.icon, size: icon),
            label: Text(asking ? 'Abbrechen' : widget.label),
          ),
      ],
    );
  }
}
