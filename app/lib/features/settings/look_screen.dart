import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../../weather/weather.dart';
import 'weather_settings.dart';

class LookScreen extends StatefulWidget {
  const LookScreen({super.key, required this.db, this.weather});

  final AppDb db;
  // ohne weather fehlen „Wetterfoto“ und der Ort
  final Weather? weather;

  @override
  State<LookScreen> createState() => _LookScreenState();
}

class _LookScreenState extends State<LookScreen> {
  Look? _look;

  @override
  void initState() {
    super.initState();
    widget.db.prefs().then((prefs) {
      if (mounted) setState(() => _look = prefs.themeMode);
    });
  }

  void _pick(Look look) {
    setState(() => _look = look);
    widget.db.savePrefs(SettingsCompanion(themeMode: Value(look)));
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return Scaffold(
      appBar: AppBar(title: const Text('Aussehen')),
      body: switch (_look) {
        null => null,
        final picked => ListView(
          padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
          children: [
            const Heading('Darstellung', padding: EdgeInsets.zero),
            const SizedBox(height: 8),
            SegmentedButton<Look>(
              showSelectedIcon: false,
              segments: [
                for (final MapEntry(key: look, value: name) in lookNames.entries)
                  // bei 200 % bräche „System“ sonst mitten im Wort um
                  ButtonSegment(
                    value: look,
                    label: FittedBox(fit: BoxFit.scaleDown, child: Text(name, softWrap: false)),
                  ),
              ],
              selected: {picked},
              onSelectionChanged: (now) => _pick(now.single),
            ),
            const SizedBox(height: 8),
            Text(
              'Gilt sofort. „System“ folgt der Einstellung deines Handys, auch dem Zeitplan für den dunklen Modus.',
              style: note,
            ),
            if (widget.weather case final weather?) WeatherSettings(weather),
          ],
        ),
      },
    );
  }
}

const lookNames = {Look.system: 'System', Look.light: 'Hell', Look.dark: 'Dunkel'};
