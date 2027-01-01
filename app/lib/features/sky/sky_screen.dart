import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/sky.dart';
import '../../theme.dart';
import '../../weather/weather.dart';
import '../settings/area_row.dart';
import '../settings/place_sheet.dart';
import '../settings/weather_settings.dart' show SourceLink;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../trips/jam_lines.dart' show WordButton;
import 'sky.dart';

class SkyScreen extends StatefulWidget {
  const SkyScreen({super.key, required this.db, this.weather, this.now = DateTime.now});

  final AppDb db;
  final Weather? weather;
  final DateTime Function() now;

  @override
  State<SkyScreen> createState() => _SkyScreenState();
}

class _SkyScreenState extends State<SkyScreen> {
  SkyPage? _page;
  var _failed = false;
  var _loads = 0;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    widget.weather?.addListener(_load);
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    widget.weather?.removeListener(_load);
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final page = await skyPage(widget.db, widget.weather, widget.now());
      if (!mounted || mine != _loads) return;
      setState(() {
        _page = page;
        _failed = false;
      });
    } catch (e) {
      logCause('Himmel nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _page == null);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await widget.db.savePrefs(SettingsCompanion(skyOn: Value(on)));
      await _load();
    } catch (e) {
      logCause('Himmel nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return SectionPage(
      title: skyTitle,
      photo: 'himmel',
      line: page == null ? null : (page.on ? skyShort(page.night) : 'Aus'),
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (page != null && !page.on) AreaRow(name: skyHeading, off: skyOff, on: false, onChanged: _switch),
        if (page != null && page.on) ...[
          if (page.sun case final sun?) _sun(sun, page.now),
          if (page.night case final night?) ..._evening(night, page) else _little(page),
          _foot(page),
        ],
      ],
    );
  }

  Widget _sun(SunEclipse sun, DateTime now) {
    final type = Theme.of(context).textTheme;
    return SectionCard(
      heading: 'Sonnenfinsternis',
      children: [
        Text(sunEclipseText(sun, now), style: type.bodyLarge),
        Text(eclipseSafety, style: type.bodyLarge),
      ],
    );
  }

  List<Widget> _evening(SkyNight night, SkyPage page) {
    final now = page.now;
    final type = Theme.of(context).textTheme;
    return [
      SectionCard(
        heading: page.heading,
        children: [
          Text(skyLead(night, now), style: type.titleMedium),
          for (final note in skyNotes(night, now)) Text(note, style: type.bodyLarge),
        ],
      ),
      SectionCard(
        heading: night.clouds == SkyClouds.overcast ? 'Das steht über den Wolken' : 'Wo du hinschaust',
        children: [
          for (final (i, spot) in skySpots(night, now).indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 6),
              child: _Spot(spot),
            ),
        ],
      ),
      Folded(
        'So findest du die Richtung',
        inset: 4,
        children: [
          for (final note in compassNotes(night, now))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(note, style: type.bodyLarge),
              ),
            ),
        ],
      ),
    ];
  }

  Widget _little(SkyPage page) => SectionCard(
    heading: page.heading,
    children: [
      if (page.meteors case final meteors?) Text(showerText(meteors), style: Theme.of(context).textTheme.titleMedium),
      _Spot((name: 'Mond', text: moonWord(page.moon.shape, waxing: page.moon.waxing))),
    ],
  );

  Widget _foot(SkyPage page) {
    final SkyPage(:place, :night) = page;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        SoftNote(switch (place) {
          null => night == null ? needsPlace : noPlace,
          final at => night == null ? farPlace : 'Gerechnet für ${at.name}.',
        }),
        if (widget.weather case final weather?)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 4),
            child: place == null
                ? OutlinedButton.icon(
                    onPressed: () => showPlaceSheet(context, weather),
                    icon: Icon(Icons.place_outlined, size: iconSize(context)),
                    label: const Text('Ort suchen'),
                  )
                : WordButton(Icons.edit_rounded, 'Ort ändern', () => showPlaceSheet(context, weather)),
          ),
        for (final (source, url) in _sources(page))
          Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: SourceLink(source, url)),
      ],
    );
  }
}

List<(String, Uri)> _sources(SkyPage page) => [
  if (page.meteors != null) ('Sternschnuppen: International Meteor Organization', Uri.https('www.imo.net', '/')),
  if (page.sun != null || page.night?.eclipse != null)
    ("Eclipse Predictions by Fred Espenak, NASA's GSFC", Uri.https('eclipse.gsfc.nasa.gov', '/')),
  if (page.night?.clouds != null)
    ('Wetter: Open-Meteo, CC BY 4.0', Uri.https('creativecommons.org', '/licenses/by/4.0/')),
];

// TalkBack liest Name und Satz zusammen
class _Spot extends StatelessWidget {
  const _Spot(this.spot);

  final SkySpot spot;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(spot.name, style: type.titleMedium),
          Text(spot.text, style: type.bodyLarge),
        ],
      ),
    );
  }
}
