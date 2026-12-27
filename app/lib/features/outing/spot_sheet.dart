import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/outing.dart';
import '../../theme.dart';
import '../trips/jam_lines.dart' show mapsRoute;
import 'outing.dart';
import 'outing_parts.dart';

Uri wikiPage(String article) => Uri.https('de.wikipedia.org', '/wiki/${article.replaceAll(' ', '_')}');

// „Mehr dazu“: nur, was in der Zieldatei belegt ist, was fehlt, sagt es selbst
Future<void> showSpotSheet(BuildContext context, OutingSpots spots, OutingSpot spot, String day) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _SpotSheet(spots: spots, spot: spot, day: day),
    );

class _SpotSheet extends StatelessWidget {
  const _SpotSheet({required this.spots, required this.spot, required this.day});

  final OutingSpots spots;
  final OutingSpot spot;
  final String day;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final web = webOf(spot);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text(spot.name, style: type.headlineSmall)),
            const SizedBox(height: 4),
            Text(spot.line, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
            const SizedBox(height: 16),
            for (final line in [
              hoursLine(spots, spot, day),
              '${entryLine(spot)}.',
              for (final l in spot.loops) 'Rundweg „${l.name}“, etwa ${kmText(l.km)}.',
              if (spot.loops.isNotEmpty) 'Höhenmeter und Sperrungen stehen nicht da.',
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(line, style: type.bodyLarge),
              ),
            OutLinks([
              if (web != null) (icon: Icons.open_in_new_rounded, word: 'Zur Webseite', url: web),
              if (spot.article case final article?)
                (icon: Icons.menu_book_rounded, word: 'Bilder und Text bei Wikipedia', url: wikiPage(article)),
              (
                icon: Icons.map_outlined,
                word: 'In Google Maps ansehen',
                url: mapsRoute(null, spot: (lat: spot.lat, lon: spot.lon)),
              ),
            ], about: spot.name),
          ],
        ),
      ),
    );
  }
}
