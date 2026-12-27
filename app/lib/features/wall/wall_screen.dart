import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/wall.dart';
import '../../theme.dart';
import '../../weather/weather.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import 'wall_facts.dart';
import 'wall_view.dart';

const wallHeading = 'Wand';

class WallScreen extends StatelessWidget {
  const WallScreen({super.key, required this.db, required this.calendars, this.weather, this.now = DateTime.now});

  final AppDb db;
  final Calendars calendars;
  final Weather? weather;
  final DateTime Function() now;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SectionPage(
      title: wallHeading,
      photo: 'wand',
      line: 'Zum Ansehen',
      children: [
        Panel(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('So sähe deine Wand aus. Verschickt wird hier nichts.', style: type.bodyLarge),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => WallPreview(db: db, calendars: calendars, weather: weather, now: now),
                  ),
                ),
                icon: Icon(Icons.visibility_rounded, size: iconSize(context)),
                label: const Text('Vorschau ansehen'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        const SoftNote(
          'Namen deiner Termine und deine eigenen Aufgaben stehen dort nie. '
          'Termine, die nur in Kriegich stehen, auch nicht.',
        ),
        const SoftNote('Nachts, ab 22:00, ist sie dunkel.'),
      ],
    );
  }
}

// ein Tablet mit 10 bis 11 Zoll
const _tablet = Size(1280, 800);

class WallPreview extends StatefulWidget {
  const WallPreview({super.key, required this.db, required this.calendars, this.weather, required this.now});

  final AppDb db;
  final Calendars calendars;
  final Weather? weather;
  final DateTime Function() now;

  @override
  State<WallPreview> createState() => _WallPreviewState();
}

class _WallPreviewState extends State<WallPreview> {
  WallFactsIn? _facts;
  var _zone = '';
  late var _now = widget.now().toLocal();
  Timer? _minute;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _minute?.cancel();
    _life.dispose();
    SystemChrome.setPreferredOrientations(const []);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _tick() {
    _minute?.cancel();
    setState(() => _now = widget.now().toLocal());
    _minute = Timer(Duration(seconds: 60 - _now.second), _tick);
  }

  Future<void> _load() async {
    _tick();
    try {
      await widget.weather?.ready;
      final facts = await loadWallFacts(widget.db, widget.calendars, _now);
      final zone = (await widget.db.prefs()).timeZone;
      if (!mounted) return;
      setState(() {
        _facts = facts;
        _zone = zone;
      });
    } catch (e) {
      // Foto und Uhr stehen trotzdem da
      logCause('Vorschau der Wand nicht geladen', e);
    }
  }

  WallViewOut? get _stand => switch (_facts) {
    null => null,
    final facts => wallPreview(facts: facts, nowMs: _now.millisecondsSinceEpoch, timeZone: _zone),
  };

  @override
  Widget build(BuildContext context) {
    final room = MediaQuery.of(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: barsFor(Brightness.dark),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: LayoutBuilder(
          builder: (context, box) {
            final scale = math.min(box.maxWidth / _tablet.width, box.maxHeight / _tablet.height);
            // über dem Text bleibt Platz für „Schließen“
            final close = math.max(72.0, room.textScaler.scale(22) + 40);
            return Stack(
              children: [
                FittedBox(
                  child: SizedBox.fromSize(
                    size: box.biggest / scale,
                    child: MediaQuery(
                      data: room.copyWith(padding: (room.padding + EdgeInsets.only(top: close)) / scale),
                      child: WallView(now: _now, stand: _stand, weather: widget.weather),
                    ),
                  ),
                ),
                SafeArea(
                  minimum: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: FilledButton.icon(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, size: iconSize(context)),
                    label: const Text('Schließen'),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
