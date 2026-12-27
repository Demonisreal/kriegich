import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../settings/weather_settings.dart' show SourceLink;
import 'climb.dart';

typedef _Shot = ({Mountain mountain, String where, PeakPhoto photo});

List<_Shot> _shots(List<Mountain> mountains) => [
  for (final m in mountains)
    for (final s in m.stages) ...[
      if (s.halfway case final photo?) (mountain: m, where: 'unterwegs', photo: photo),
      if (s.photo case final photo?) (mountain: m, where: s.name, photo: photo),
    ],
];

String originsHeading(List<Mountain> mountains) =>
    _shots(mountains).isEmpty ? 'Woher Höhen und Wege sind' : 'Fotos und Namen';

// so vorgeschrieben für angepasste Daten, darum nicht übersetzt
const copernicusNotice =
    'produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 '
    'provided under COPERNICUS by the European Union and ESA; all rights reserved';
const _copernicusLimits =
    'Die Organisationen, die per Gesetz oder im Auftrag für das Copernicus-Programm zuständig sind, haften nicht '
    'für die Nutzung des Copernicus WorldDEM-30.';

class OriginsScreen extends StatelessWidget {
  const OriginsScreen({super.key, required this.mountains});

  final List<Mountain> mountains;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final small = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final shots = _shots(mountains);
    return Scaffold(
      appBar: AppBar(title: Text(originsHeading(mountains))),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          Text('Die Höhen stimmen, Weg und Gelände sind vereinfacht.', style: type.bodyLarge),
          const SizedBox(height: 8),
          Text(
            'Am Eiger, am Tödi, am Piz Bernina und am K2 fehlt in der Karte ein Stück Weg. Es ist gestrichelt.',
            style: type.bodyLarge,
          ),
          Wrap(
            spacing: 16,
            children: [
              SourceLink('Höhen: Wikidata, CC0', Uri.https('www.wikidata.org', '/wiki/Wikidata:Licensing')),
              SourceLink('Wege: © OpenStreetMap-Mitwirkende', Uri.https('www.openstreetmap.org', '/copyright')),
            ],
          ),
          const SizedBox(height: 8),
          Text('Gelände', style: type.titleMedium),
          const SizedBox(height: 4),
          Text(copernicusNotice, style: small),
          const SizedBox(height: 8),
          Text(_copernicusLimits, style: small),
          if (shots.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              'Die zugeschnittenen Fotos stehen unter derselben Lizenz wie das Original.',
              style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
            ),
          ],
          for (final (:mountain, :where, :photo) in shots)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${mountain.name}, $where', style: type.titleMedium),
                  Text(
                    ['„${photo.title}“', photo.author, ?photo.notice, 'zugeschnitten und verkleinert'].join(', '),
                    style: small,
                  ),
                  Wrap(
                    spacing: 16,
                    children: [SourceLink(photo.license, photo.licenseUrl), SourceLink('Zum Original', photo.page)],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
