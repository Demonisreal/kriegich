import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/flyers.dart';
import '../../theme.dart';
import '../money/money.dart' show showDone;
import '../shell/section_card.dart';
import 'flyer_ask.dart';
import 'offers.dart';

class FlyerCard extends StatefulWidget {
  const FlyerCard({super.key, required this.db, required this.offers, this.onRead, this.onLook});

  final AppDb db;
  final OffersCard offers;
  // null ohne Anmeldung
  final VoidCallback? onRead;
  final ValueChanged<String>? onLook;

  @override
  State<FlyerCard> createState() => _FlyerCardState();
}

class _FlyerCardState extends State<FlyerCard> {
  final _open = <String>{};
  bool _busy = false;

  Future<void> _drop(Flyer flyer) async {
    if (_busy) return;
    _busy = true;
    try {
      final undo = await widget.db.dropFlyer(flyer.id);
      if (mounted) showDone(context, (text: 'Prospekt gelöscht.', undo: undo));
    } catch (e) {
      logCause('Prospekt nicht gelöscht', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final (:flyers, :waiting, :asks, :day, listed: _) = widget.offers;
    final type = Theme.of(context).textTheme;
    return SectionCard(
      heading: 'Angebote',
      children: [
        if (flyers.isEmpty && waiting.isEmpty) Text(flyerHint, style: type.bodyLarge),
        for (final flyer in waiting) _waiting(flyer),
        for (final line in flyers) _flyer(line, day),
        if (asks.isNotEmpty) FlyerAsks(db: widget.db, asks: asks),
        if (widget.onRead case final read?)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: read,
              icon: Icon(Icons.photo_library_rounded, size: iconSize(context)),
              label: const Text('Prospekt einlesen'),
            ),
          ),
      ],
    );
  }

  Widget _waiting(Flyer flyer) => Column(
    key: ValueKey(flyer.id),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Ein Prospekt wartet noch.', style: Theme.of(context).textTheme.bodyLarge),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (widget.onLook case final look?)
            OutlinedButton.icon(
              onPressed: () => look(flyer.id),
              icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
              label: const Text('Ansehen'),
            ),
          _dropButton(flyer),
        ],
      ),
    ],
  );

  Widget _flyer(FlyerLine line, String day) {
    final type = Theme.of(context).textTheme;
    final flyer = line.flyer;
    final open = _open.contains(flyer.id);
    return Column(
      key: ValueKey(flyer.id),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(flyerText(line, day), style: type.bodyLarge),
        for (final note in [
          for (final name in line.unread) unreadText(flyer.shop, name),
          if (widget.offers.listed && line.nothing) 'Von deiner Liste ist hier nichts dabei.',
        ])
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(note, style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft)),
          ),
        Transform.translate(
          // bündig mit dem Text darüber
          offset: const Offset(-12, 0),
          child: Wrap(
            children: [
              Semantics(
                expanded: open,
                child: TextButton.icon(
                  onPressed: () => setState(() => open ? _open.remove(flyer.id) : _open.add(flyer.id)),
                  icon: Icon(open ? Icons.expand_less_rounded : Icons.more_horiz_rounded, size: iconSize(context)),
                  label: Text(
                    open ? 'Weniger' : 'Mehr',
                    semanticsLabel: '${open ? 'Weniger' : 'Mehr'} zum Prospekt von ${flyer.shop}',
                  ),
                ),
              ),
              if (open) _dropButton(flyer),
            ],
          ),
        ),
      ],
    );
  }

  Widget _dropButton(Flyer flyer) => TextButton.icon(
    onPressed: () => _drop(flyer),
    icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
    label: Text(
      'Prospekt löschen',
      semanticsLabel: ['Prospekt', if (flyer.shop case final shop?) 'von $shop', 'löschen'].join(' '),
    ),
  );
}
