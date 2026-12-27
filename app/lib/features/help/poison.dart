import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import 'hotlines.dart';

const chooseRegion = 'Bundesland wählen';
const poisonNote =
    'Bei Vergiftung oder zu viel von einem Medikament, auch wenn du noch nichts merkst. '
    'Bei Beschwerden oder wenn niemand abnimmt: 112.';

typedef PoisonCenter = ({String key, String land, String name, String? number});

// die Nummern stehen belegt in assets/help/HERKUNFT.md, nie von Hand ändern
Future<List<PoisonCenter>> loadPoison() async => [
  for (final c in jsonDecode(await rootBundle.loadString('assets/help/giftnotruf.json')) as List)
    (
      key: c['key'] as String,
      land: c['land'] as String,
      name: c['stelle'] as String,
      number: switch (c['nummer'] as String?) {
        null || '' => null,
        final number => number,
      },
    ),
];

class PoisonCard extends StatefulWidget {
  const PoisonCard(this.db, {super.key, this.load = loadPoison});

  // null an der Sperre und auf den Fehlerseiten, die Wahl gilt dann nur für diese Seite
  final AppDb? db;
  final Future<List<PoisonCenter>> Function() load;

  @override
  State<PoisonCard> createState() => _PoisonCardState();
}

class _PoisonCardState extends State<PoisonCard> {
  List<PoisonCenter>? _centers;
  String? _region;
  StreamSubscription<void>? _changes;

  @override
  void initState() {
    super.initState();
    // dieselbe Karte steht auch im Plan darüber, dort kann er ein anderes Land wählen
    _changes = widget.db?.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final centers = _centers ?? await widget.load();
    var region = _region;
    try {
      if (widget.db case final db?) region = (await db.prefs().timeout(const Duration(seconds: 2))).region;
    } catch (_) {
      // nicht lesbar, dann gilt weiter, was er hier gewählt hat
    }
    if (!mounted) return;
    setState(() {
      _centers = centers;
      _region = region;
    });
  }

  Future<void> _choose() async {
    final key = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _RegionSheet(centers: _centers!, at: _region),
    );
    if (key == null || !mounted) return;
    // die Nummer steht sofort da, auch wenn sich die Wahl nicht speichern lässt
    setState(() => _region = key);
    try {
      await widget.db?.setRegion(key);
    } catch (_) {
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final centers = _centers;
    if (centers == null) return const SizedBox(height: 80);
    final type = Theme.of(context).textTheme;
    final center = centers.where((c) => c.key == _region).firstOrNull;
    final icon = Icon(Icons.place_rounded, size: iconSize(context));
    if (center == null || center.number == null) {
      return HelpCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Giftnotruf', style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
            const SizedBox(height: 4),
            Text(poisonNote, style: type.bodyLarge),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _choose,
              style: OutlinedButton.styleFrom(backgroundColor: Palette.of(context).ground),
              icon: icon,
              label: const Text(chooseRegion),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CallCard(name: 'Giftnotruf', number: center.number!, note: '${center.name}\n${center.land}'),
        Text(poisonNote, style: type.bodyLarge),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: TextButton.icon(onPressed: _choose, icon: icon, label: const Text(chooseRegion)),
        ),
      ],
    );
  }
}

class _RegionSheet extends StatelessWidget {
  const _RegionSheet({required this.centers, required this.at});

  final List<PoisonCenter> centers;
  final String? at;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Semantics(header: true, child: Text(chooseRegion, style: type.headlineSmall)),
            ),
            for (final c in centers)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                title: Text(c.land, style: type.bodyLarge),
                selected: c.key == at,
                selectedColor: Palette.of(context).ink,
                trailing: c.key == at ? const Icon(Icons.check_rounded) : null,
                onTap: () => Navigator.pop(context, c.key),
              ),
          ],
        ),
      ),
    );
  }
}
