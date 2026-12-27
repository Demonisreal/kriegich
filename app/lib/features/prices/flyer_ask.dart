import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/flyers.dart';
import '../../src/rust/api/flyer.dart' show FlyerOffer;
import '../../theme.dart';
import '../money/money.dart' show showDone;
import '../today/track.dart' show TapPause;

const _most = 3;

// höchstens drei, solange die Seite offen ist; wer sie lädt, hört auf foodChanges
class FlyerAsks extends StatefulWidget {
  const FlyerAsks({super.key, required this.db, required this.asks});

  final AppDb db;
  final List<FlyerAsk> asks;

  @override
  State<FlyerAsks> createState() => _FlyerAsksState();
}

class _FlyerAsksState extends State<FlyerAsks> {
  final _shown = <String>{};
  // die nächste Frage rückt unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));

  String _key(FlyerAsk ask) => '${ask.grocery.id} ${ask.offer.brand} ${ask.offer.name}';

  Future<void> _answer(FlyerAsk ask, bool fits) async {
    if (_taps.blocks(_key(ask))) return;
    final (:grocery, :offer) = ask;
    try {
      final undo = await widget.db.answerFit(grocery.id, offer, fits: fits);
      if (!mounted) return;
      showDone(context, (text: 'Gemerkt: ${offer.raw} ${fits ? 'passt' : 'passt nicht'}.', undo: undo));
    } catch (e) {
      logCause('Antwort zum Angebot nicht gespeichert', e);
      _taps.free(_key(ask));
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final asks = [
      for (final ask in widget.asks)
        if (_shown.contains(_key(ask)) || _shown.length < _most && _shown.add(_key(ask))) ask,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, ask) in asks.indexed)
          Padding(
            key: ValueKey(_key(ask)),
            padding: EdgeInsets.only(top: i == 0 ? 0 : 16),
            child: _question(ask),
          ),
      ],
    );
  }

  Widget _question(FlyerAsk ask) {
    final FlyerOffer(:raw) = ask.offer;
    final name = ask.grocery.name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Ist „$raw“ für dich $name?', style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => _answer(ask, true),
              icon: Icon(Icons.check_rounded, size: iconSize(context)),
              label: Text('Passt', semanticsLabel: 'Passt, $raw ist $name'),
            ),
            TextButton.icon(
              onPressed: () => _answer(ask, false),
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: Text('Passt nicht', semanticsLabel: 'Passt nicht, $raw ist nicht $name'),
            ),
          ],
        ),
      ],
    );
  }
}
