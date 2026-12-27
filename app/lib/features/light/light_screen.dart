import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/home.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../wake/labels.dart' show nextRing, ringClock;

const lightHeading = 'Licht';

String _words(HomeFrame frame) => switch (frame) {
  HomeFrame.start => 'Das Licht fängt an, ganz schwach.',
  HomeFrame.half => 'Etwa halb hell.',
  HomeFrame.wake => 'Hell. Jetzt klingelt dein Wecker.',
  HomeFrame.leave => 'Ein Tipp, und Lampen und Steckdose sind aus.',
  HomeFrame.dim => 'Wenn Licht an ist, wird es dunkler.',
};

class LightScreen extends StatefulWidget {
  const LightScreen({super.key, required this.db, required this.waker, this.now = DateTime.now});

  final AppDb db;
  final Waker waker;
  final DateTime Function() now;

  @override
  State<LightScreen> createState() => _LightScreenState();
}

class _LightScreenState extends State<LightScreen> {
  HomeTrial? _day;
  var _failed = false;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final prefs = await widget.db.prefs();
      final now = widget.now();
      final ring = prefs.wakeOn
          ? await nextRing(widget.waker, await widget.db.liveAlarms(), prefs.timeZone, now)
          : null;
      final day = homeTrial(wakeMs: ring, nowMs: now.millisecondsSinceEpoch, timeZone: prefs.timeZone);
      if (!mounted) return;
      setState(() {
        _day = day;
        _failed = false;
      });
    } catch (e) {
      logCause('Licht nicht geladen', e);
      if (mounted) setState(() => _failed = _day == null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final day = _day;
    return SectionPage(
      title: lightHeading,
      photo: 'licht',
      line: 'So sähe dein Morgen aus',
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (day != null) ...[
          if (day.example) const SoftNote('Ein Beispiel, du hast keinen Wecker an.'),
          Panel(
            child: Column(
              children: [
                for (final (i, row) in day.rows.indexed) ...[if (i > 0) const SizedBox(height: 14), _Step(row)],
              ],
            ),
          ),
          const SoftNote('Geschaltet wird hier nichts.'),
        ],
      ],
    );
  }
}

class _Step extends StatelessWidget {
  const _Step(this.row);

  final HomeRow row;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: Color.lerp(const Color(0xFF121214), const Color(0xFFFFE3D2), row.brightness / 100),
              borderRadius: coverRadius,
              border: Border.all(color: Palette.of(context).ring),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(switch (row.atMs) {
                  null => 'Losgehen',
                  final ms => ringClock(ms),
                }, style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                Text(_words(row.frame), style: type.bodyMedium),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
