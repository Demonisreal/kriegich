import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/cause.dart';
import '../../jam/jam.dart';
import '../../theme.dart';
import '../../weather/weather.dart' show Place;
import 'trips.dart';

const jamLooking = 'Ich schaue nach …';
const jamNoPlace = 'Damit Kriegich Stau einrechnet, fehlt noch, wo du startest oder wohin es geht. Tipp auf „Ändern“.';
const jamSource = 'Daten: Autobahn GmbH';

// früher sagt ein Stau nichts über den Weg
const _near = Duration(hours: 1);
// so lange vor dem Losgehen sieht JamPlan.kt zum ersten Mal nach
const _first = Duration(hours: 1);
const _pause = Duration(minutes: 10);
// wie HOLDS_MS in Jam.kt
const _holds = Duration(minutes: 45);

bool jamNear(TripTimes own, DateTime now) => !now.isBefore(own.start.subtract(_near));

bool jamStale(JamStand stand, DateTime now) => switch (stand.tried) {
  null => true,
  final tried => now.difference(tried).abs() >= _pause,
};

String _and(List<String> roads) =>
    roads.length < 2 ? roads.join() : '${roads.sublist(0, roads.length - 1).join(', ')} und ${roads.last}';

// own sind die Zeiten ohne Stau, placed: Start und Ziel sind bekannt
List<String> jamLines(
  List<String> roads,
  JamStand? stand,
  TripTimes own,
  DateTime now, {
  required bool placed,
  bool looking = false,
}) {
  if (looking) return const [jamLooking];
  final missing = [if (!placed) jamNoPlace];
  if (!jamNear(own, now)) {
    final first = own.leave.subtract(_first);
    return [
      'Kriegich schaut ${onDay(first, now)} ab ${clockOf(first)}, ob auf der ${_and(roads)} Stau ist.',
      ...missing,
    ];
  }
  if (stand == null) return missing;
  final seen = stand.seen;
  // nicht until: nach der Meldung zum Losgehen bleibt die Zeit, auch wenn der Stand alt ist
  final fresh = seen != null && now.difference(seen) < _holds;
  final clear = fresh && stand.shut.isEmpty && stand.minutes == 0 && stand.vague.isEmpty && stand.unsure.isEmpty;
  final small = stand.roads.isNotEmpty;
  final lost = stand.tried != null && stand.tried != seen;
  return [
    if (fresh)
      if (stand.shut.isNotEmpty) '${_and(stand.shut)} ${stand.shut.length == 1 ? 'ist' : 'sind'} gesperrt.',
    if (fresh)
      if (stand.minutes > 90)
        'Auf der ${_and(stand.roads)} ist sehr langer Stau.'
      else if (stand.minutes > 0)
        'Stau auf der ${_and(stand.roads)}: etwa ${stand.minutes} Minuten mehr.',
    if (fresh && (stand.shut.isNotEmpty || stand.minutes > 90)) 'Schau in Google Maps nach.',
    if (clear) 'Kein ${small ? 'größerer ' : ''}Stau gemeldet, nachgesehen um ${clockOf(seen)}.',
    if (clear && stand.shift > 0) '${small ? '' : 'Der Stau ist weg. '}Die frühere Zeit bleibt stehen.',
    if (fresh && stand.vague.isNotEmpty)
      'Auf der ${_and(stand.vague)} ist etwas gemeldet, aber nicht, wie lange es dauert.',
    if (fresh && stand.unsure.isNotEmpty)
      'Auf der ${_and(stand.unsure)} ist etwas gemeldet. Ob es auf deinem Weg liegt, ist nicht klar.',
    if (lost) 'Gerade kein Netz.',
    if (seen != null && !clear && (lost || !fresh)) 'Zuletzt nachgesehen um ${clockOf(seen)}.',
    ...missing,
  ];
}

// nur der ungefähre Ort, nie der Titel des Wegs; spot ist ein öffentliches Ziel und darum genau
Uri mapsRoute(Place? to, {({double lat, double lon})? spot}) => Uri.https('www.google.com', '/maps/dir/', {
  'api': '1',
  if (spot != null)
    'destination': '${spot.lat},${spot.lon}'
  else if (to != null)
    'destination': [to.name, to.region].where((s) => s.isNotEmpty).join(', '),
  'travelmode': 'driving',
});

// unter den Zeiten auf der Karte des Wegs
class JamBlock extends StatefulWidget {
  const JamBlock({
    super.key,
    required this.lines,
    required this.near,
    required this.title,
    required this.to,
    required this.soft,
    required this.onLook,
  });

  final List<String> lines;
  final bool near;
  // wohin es geht, für TalkBack
  final String title;
  final Place? to;
  final Color soft;
  // null, solange nachgesehen wird
  final VoidCallback? onLook;

  @override
  State<JamBlock> createState() => _JamBlockState();
}

class _JamBlockState extends State<JamBlock> {
  var _noMaps = false;

  Future<void> _maps() async {
    var opened = false;
    try {
      opened = await launchUrl(mapsRoute(widget.to), mode: LaunchMode.externalApplication);
    } catch (e) {
      logCause('Google Maps nicht geöffnet', e);
    }
    if (mounted) setState(() => _noMaps = !opened);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: widget.near,
          child: Text(
            [...widget.lines, if (_noMaps) 'Google Maps geht gerade nicht auf.'].join(' '),
            style: widget.near ? type.bodyLarge : type.bodyMedium!.copyWith(color: widget.soft),
          ),
        ),
        if (widget.near) ...[
          const SizedBox(height: 2),
          Text(jamSource, style: type.bodySmall!.copyWith(color: widget.soft)),
          Wrap(
            spacing: 4,
            children: [
              WordButton(
                Icons.refresh_rounded,
                'Jetzt nachsehen',
                widget.onLook,
                spoken: 'Jetzt nach Stau sehen: ${widget.title}',
              ),
              WordButton(
                Icons.map_outlined,
                'In Google Maps ansehen',
                _maps,
                spoken: 'In Google Maps ansehen: ${widget.title}',
              ),
            ],
          ),
        ],
      ],
    );
  }
}

// bündig mit dem Text darüber
class WordButton extends StatelessWidget {
  const WordButton(this.icon, this.word, this.onTap, {super.key, this.spoken});

  final IconData icon;
  final String word;
  final VoidCallback? onTap;
  final String? spoken;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onTap,
    style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word, semanticsLabel: spoken),
  );
}
