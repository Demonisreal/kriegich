import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../shell/suggestions.dart';

// Stand 25.12.2026 aus verkehr.autobahn.de/o/autobahn/
// dart format off
const autobahns = [
  'A1', 'A2', 'A3', 'A4', 'A5', 'A6', 'A7', 'A8', 'A9', 'A10', 'A11', 'A12', 'A13', 'A14', 'A15', 'A17', 'A19',
  'A20', 'A21', 'A23', 'A24', 'A27', 'A28', 'A29', 'A30', 'A31', 'A33', 'A36', 'A38', 'A39', 'A40', 'A42', 'A43',
  'A44', 'A45', 'A46', 'A48', 'A49', 'A52', 'A57', 'A59', 'A60', 'A61', 'A62', 'A63', 'A64', 'A64a', 'A65', 'A66',
  'A67', 'A70', 'A71', 'A72', 'A73', 'A81', 'A92', 'A93', 'A94', 'A95', 'A96', 'A98', 'A99', 'A100', 'A103', 'A111',
  'A115', 'A117', 'A143', 'A210', 'A215', 'A226', 'A255', 'A261', 'A281', 'A320', 'A352', 'A391', 'A392', 'A445',
  'A448', 'A480', 'A516', 'A524', 'A535', 'A544', 'A553', 'A555', 'A560', 'A562', 'A565', 'A571', 'A620', 'A640',
  'A643', 'A648', 'A656', 'A659', 'A661', 'A671', 'A995',
];
// dart format on

// mehr fragt JamPlan.kt je Weg nicht ab
const mostRoads = 5;

// recent sind die Autobahnen anderer Wege, die letzte zuerst
Future<String?> pickRoad(BuildContext context, {required List<String> recent, required List<String> have}) =>
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _RoadSheet(recent: recent, have: have),
    );

class _RoadSheet extends StatefulWidget {
  const _RoadSheet({required this.recent, required this.have});

  final List<String> recent;
  final List<String> have;

  @override
  State<_RoadSheet> createState() => _RoadSheetState();
}

class _RoadSheetState extends State<_RoadSheet> {
  final _number = TextEditingController();

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text('Welche Autobahn?', style: type.headlineSmall)),
            const SizedBox(height: 16),
            Semantics(
              label: 'Nummer der Autobahn',
              child: TextField(
                controller: _number,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(hint: SilentHint('Nummer, zum Beispiel 61')),
              ),
            ),
            const SizedBox(height: 16),
            ListenableBuilder(listenable: _number, builder: (context, _) => _hits(context)),
          ],
        ),
      ),
    );
  }

  Widget _hits(BuildContext context) {
    final typed = _number.text.replaceAll(RegExp(r'\D'), '');
    final open = [
      for (final road in autobahns)
        if (!widget.have.contains(road) && road.startsWith('A$typed')) road,
    ];
    if (open.isEmpty) {
      return Semantics(
        liveRegion: true,
        child: Text(
          widget.have.contains('A$typed') ? 'Die A$typed ist schon dabei.' : 'Eine A$typed gibt es nicht.',
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      );
    }
    final recent = typed.isEmpty ? widget.recent.where(open.contains).toList() : const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (recent.isNotEmpty) ...[
          const Heading('Zuletzt', padding: EdgeInsets.only(bottom: 8)),
          _chips(recent),
          const Heading('Alle', padding: EdgeInsets.only(top: 20, bottom: 8)),
        ],
        _chips([
          for (final road in open)
            if (!recent.contains(road)) road,
        ]),
      ],
    );
  }

  Widget _chips(List<String> roads) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final road in roads)
        MarkedChip(Icons.add_rounded, road, spoken: '$road dazu', onPressed: () => Navigator.pop(context, road)),
    ],
  );
}
