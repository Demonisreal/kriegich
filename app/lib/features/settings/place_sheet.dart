import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../weather/weather.dart';
import '../shell/suggestions.dart' show SilentHint;

Future<void> showPlaceSheet(BuildContext context, Weather weather, {String title = 'Ort fürs Wetter'}) => pickPlace(
  context,
  weather.service,
  title: title,
  about:
      'Open-Meteo bekommt den Ortsnamen zum Suchen, danach die Lage auf rund 10 km genau. '
      'Deine IP-Adresse sieht der Dienst dabei auch.',
  chosen: weather.place != null,
  onPick: weather.setPlace,
);

// chosen: es gibt schon einen, dann lässt er sich entfernen und onPick bekommt null
Future<void> pickPlace(
  BuildContext context,
  WeatherService service, {
  required String title,
  required String about,
  required bool chosen,
  required ValueChanged<Place?> onPick,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _PlaceSheet(service: service, title: title, about: about, chosen: chosen, onPick: onPick),
);

class _PlaceSheet extends StatefulWidget {
  const _PlaceSheet({
    required this.service,
    required this.title,
    required this.about,
    required this.chosen,
    required this.onPick,
  });

  final WeatherService service;
  final String title;
  final String about;
  final bool chosen;
  final ValueChanged<Place?> onPick;

  @override
  State<_PlaceSheet> createState() => _PlaceSheetState();
}

class _PlaceSheetState extends State<_PlaceSheet> {
  final _name = TextEditingController();
  List<Place> _hits = const [];
  String? _hint;
  int _searches = 0;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    FocusScope.of(context).unfocus();
    final mine = ++_searches;
    setState(() {
      _hits = const [];
      _hint = 'Sucht …';
    });
    List<Place>? hits;
    try {
      hits = await widget.service.find(name);
    } catch (_) {
      // steht gleich als Satz da
    }
    if (!mounted || mine != _searches) return;
    setState(() {
      _hits = hits ?? const [];
      _hint = switch (hits) {
        null => 'Die Suche hat nicht geklappt. Versuch es später noch mal.',
        [] => 'Kein Ort gefunden.',
        [_] => '1 Ort gefunden.',
        final some => '${some.length} Orte gefunden.',
      };
    });
  }

  void _pick(Place? place) {
    widget.onPick(place);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);

    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text(widget.title, style: type.headlineSmall)),
            const SizedBox(height: 8),
            Text(widget.about, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
            const SizedBox(height: 16),
            Semantics(
              label: 'Ortsname',
              child: TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                decoration: const InputDecoration(hint: SilentHint('Ortsname')),
              ),
            ),
            const SizedBox(height: 12),
            ValueListenableBuilder(
              valueListenable: _name,
              builder: (_, typed, _) => FilledButton(
                onPressed: typed.text.trim().isEmpty ? null : _search,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                child: const Text('Suchen'),
              ),
            ),
            if (_hint case final hint?) ...[
              const SizedBox(height: 16),
              Semantics(liveRegion: true, child: Text(hint, style: type.bodyLarge)),
            ],
            if (_hits.isNotEmpty) const SizedBox(height: 8),
            for (final at in _hits)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(at.name, style: type.titleMedium),
                subtitle: Text(
                  [at.region, at.country].where((s) => s.isNotEmpty).join(', '),
                  style: type.bodySmall!.copyWith(color: p.inkSoft),
                ),
                onTap: () => _pick(at),
              ),
            if (widget.chosen) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => _pick(null),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  child: const Text('Ort entfernen'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
