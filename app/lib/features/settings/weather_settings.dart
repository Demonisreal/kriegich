import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../theme.dart';
import '../../weather/weather.dart';
import 'place_sheet.dart';

// steht auf „Aussehen“ unter der Darstellung, darum ohne eigene Überschrift
class WeatherSettings extends StatelessWidget {
  const WeatherSettings(this.weather, {super.key});

  final Weather weather;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: p.inkSoft);

    return ListenableBuilder(
      listenable: weather,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: weather.on,
            onChanged: weather.setOn,
            title: Text('Wetterfoto', style: type.titleMedium),
            subtitle: Text('Aus heißt: ein oranges Feld in Heute und keine Abfrage beim Wetterdienst.', style: note),
          ),
          if (weather.on) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Ort fürs Wetter', style: type.titleMedium),
              subtitle: Text(switch (weather.place) {
                null => 'Noch kein Ort. Bis dahin passt das Foto zur Jahreszeit.',
                final at => [at.name, if (at.region.isNotEmpty) at.region].join(', '),
              }, style: note),
              trailing: Icon(Icons.chevron_right_rounded, color: p.inkSoft),
              onTap: () => showPlaceSheet(context, weather),
            ),
            Wrap(
              spacing: 16,
              children: [
                SourceLink('Wetter: Open-Meteo.com', Uri.https('open-meteo.com', '/')),
                SourceLink('Orte: GeoNames', Uri.https('www.geonames.org', '/')),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// die Lizenz (CC BY 4.0) verlangt die Quelle mit Link
class SourceLink extends StatelessWidget {
  const SourceLink(this.text, this.url, {super.key});

  final String text;
  final Uri url;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      link: true,
      linkUrl: url,
      child: InkWell(
        onTap: () => launchUrl(url, mode: LaunchMode.externalApplication),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1,
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall!
                  .copyWith(color: p.inkSoft, decoration: TextDecoration.underline, decorationColor: p.inkSoft),
            ),
          ),
        ),
      ),
    );
  }
}
