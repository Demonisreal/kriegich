import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../data/money.dart' show calendarDay;
import '../../src/rust/api/wall.dart';
import '../../weather/weather.dart';
import '../shell/photos.dart';
import '../today/today.dart' show dayAndMonth, weekdayOf;
import '../trips/trips.dart' show clockOf;
import '../wake/labels.dart' show ringClock;

// auch auf Schnee und Wolken bleibt Weiß darauf über 8:1
const wallGround = Color(0xB3000000);

const _row = TextStyle(
  fontFamily: 'Figtree',
  fontSize: 32,
  fontWeight: FontWeight.w600,
  height: 1.3,
  color: Colors.white,
  fontFeatures: [FontFeature.tabularFigures()],
);

// „etwa 3°, Regen möglich“, null ohne Ort oder ohne Stand
String? wallSky(Weather? weather, String day, {bool spoken = false}) {
  final sky = weather?.dayWeather(day);
  final words = [
    if (sky?.max case final max?) 'etwa ${max.round()}${spoken ? ' Grad' : '°'}',
    if (sky?.rain ?? false) 'Regen möglich',
  ];
  return words.isEmpty ? null : words.join(', ');
}

// so groß, wie es am Tablet hängt; das Handy zeigt es verkleinert
class WallView extends StatelessWidget {
  const WallView({super.key, required this.now, this.stand, this.weather});

  final DateTime now;
  // null, solange noch geladen wird
  final WallViewOut? stand;
  final Weather? weather;

  List<Widget> _times(List<int> times, int more) => [
    for (final ms in times) Text('Termin um ${ringClock(ms)}', style: _row),
    if (more > 0) Text(more == 1 ? 'und 1 weiterer' : 'und $more weitere', style: _row),
  ];

  @override
  Widget build(BuildContext context) {
    final day = calendarDay(now);
    final stand = this.stand;
    final columns = [
      if (stand != null) ...[
        [..._times(stand.timesMs.inner, stand.more), if (stand.free) const Text('Heute steht nichts an.', style: _row)],
        [
          if (stand.meal case final meal?)
            Text('Essen: $meal', style: _row, maxLines: 2, overflow: TextOverflow.ellipsis),
          if (stand.tomorrowMs.inner.isNotEmpty) ...[
            if (stand.meal != null) const SizedBox(height: 16),
            Text('Morgen', style: _row.copyWith(fontWeight: FontWeight.w800)),
            ..._times(stand.tomorrowMs.inner, stand.tomorrowMore),
          ],
        ],
      ],
    ].where((rows) => rows.isNotEmpty);
    // Datum, „Als Nächstes“ und ein umgebrochenes Gericht dazu
    final lines = 4 + columns.fold(0, (most, rows) => math.max(most, rows.length));
    final next = switch (stand) {
      WallViewOut(:final leaveMs?) => 'Los um ${ringClock(leaveMs)}',
      final s => s?.chore,
    };
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(
          headPhoto('wand', now),
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF3B4A52)),
        ),
        Padding(
          padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: ColoredBox(
              color: wallGround,
              child: LayoutBuilder(
                // große Schrift nur so weit, wie der Platz reicht; den Rest fängt FittedBox ab
                builder: (context, box) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox(
                    width: box.maxWidth,
                    child: MediaQuery.withClampedTextScaling(
                      maxScaleFactor: math.max(1, (box.maxHeight - 220) / (lines * _row.fontSize! * _row.height!)),
                      child: SafeArea(
                        top: false,
                        minimum: const EdgeInsets.fromLTRB(48, 24, 48, 32),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                Text(
                                  clockOf(now),
                                  textScaler: TextScaler.noScaling,
                                  style: _row.copyWith(
                                    fontSize: 96,
                                    fontWeight: FontWeight.w800,
                                    height: 1.1,
                                    letterSpacing: -1.5,
                                  ),
                                ),
                                const SizedBox(width: 48),
                                Expanded(
                                  child: Text(
                                    wallSky(weather, day) ?? '',
                                    semanticsLabel: wallSky(weather, day, spoken: true),
                                    textAlign: TextAlign.end,
                                    style: _row,
                                  ),
                                ),
                              ],
                            ),
                            Text('${weekdayOf(day)}, ${dayAndMonth(day)}', style: _row),
                            if (columns.isNotEmpty) ...[
                              const SizedBox(height: 20),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final (i, rows) in columns.indexed) ...[
                                    if (i > 0) const SizedBox(width: 48),
                                    Expanded(
                                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                            if (next != null) ...[
                              const SizedBox(height: 20),
                              Text('Als Nächstes: $next', style: _row, maxLines: 2, overflow: TextOverflow.ellipsis),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
