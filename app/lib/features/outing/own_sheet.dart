import 'package:material_ui/material_ui.dart';

import '../../data/trips.dart' show sameWay;
import '../../theme.dart';
import '../../weather/weather.dart';
import '../history/form_sheet.dart';
import '../settings/place_sheet.dart';
import '../shell/suggestions.dart';
import '../trips/jam_lines.dart' show WordButton;
import 'outing_desk.dart';

const _usual = ['Altstadt', 'Therme', 'Schwimmbad', 'Flohmarkt', 'Familie besuchen'];

// ein Ziel, das nicht in der Datei steht; ideas sind bekannte Wege und Orte
Future<OwnGoal?> showOwnSheet(BuildContext context, {required List<String> ideas, WeatherService? search}) =>
    showModalBottomSheet<OwnGoal>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _OwnSheet(ideas: ideas, search: search),
    );

class _OwnSheet extends StatefulWidget {
  const _OwnSheet({required this.ideas, required this.search});

  final List<String> ideas;
  final WeatherService? search;

  @override
  State<_OwnSheet> createState() => _OwnSheetState();
}

class _OwnSheetState extends State<_OwnSheet> {
  final _title = TextEditingController();
  late final _names = [
    for (final (i, name) in [...widget.ideas, ..._usual].indexed)
      if (![...widget.ideas, ..._usual].take(i).any((n) => sameWay(n, name))) name,
  ].take(8).toList();
  Place? _place;
  var _indoors = false;

  @override
  void initState() {
    super.initState();
    _title.addListener(_redraw);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _redraw() => setState(() {});

  Future<void> _find(WeatherService search) => pickPlace(
    context,
    search,
    title: 'Wo ist das ungefähr?',
    about:
        'Die nächste größere Stadt reicht, daraus schätzt Kriegich die Fahrt. Open-Meteo bekommt den Ortsnamen zum '
        'Suchen und sieht deine IP-Adresse. Gemerkt wird die Lage auf rund 10 km genau.',
    chosen: _place != null,
    onPick: (at) => setState(() => _place = at),
  );

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final title = _title.text.trim();
    return FormSheet(
      changed: title.isNotEmpty || _place != null,
      foot: FilledButton.icon(
        onPressed: title.isEmpty
            ? null
            : () => closeRoute<OwnGoal>(context, (title: title, place: _place, indoors: _indoors)),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.event_available_rounded, size: iconSize(context)),
        label: const Text('Diesen Tag planen'),
      ),
      children: [
        Semantics(header: true, child: Text('Eigenes Ziel', style: type.headlineSmall)),
        const Heading('Wohin?'),
        FillChips(names: _names, text: _title),
        Semantics(
          label: 'Wohin?',
          child: TextField(
            controller: _title,
            maxLength: 60,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Ein Wort reicht', counterText: ''),
          ),
        ),
        const Heading('Wo ist das?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            PickChip('Draußen', selected: !_indoors, onSelected: (_) => setState(() => _indoors = false)),
            PickChip('Drinnen', selected: _indoors, onSelected: (_) => setState(() => _indoors = true)),
          ],
        ),
        if (widget.search case final search?) ...[
          const SizedBox(height: 12),
          Text(
            _place == null
                ? 'Mit dem Ort schätzt Kriegich die Fahrt. Es geht auch ohne.'
                : [_place!.name, if (_place!.region.isNotEmpty) _place!.region].join(', '),
            style: type.bodyLarge,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: WordButton(Icons.place_outlined, _place == null ? 'Ort suchen' : 'Anderer Ort', () => _find(search)),
          ),
        ],
      ],
    );
  }
}
