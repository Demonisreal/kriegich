import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/wardrobe.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import 'cut_outs.dart';
import 'outfit_picture.dart';
import 'wardrobe.dart';

const _order = [everyday, atOffice, atHome, 4, 8];

// Wetter und Anlass in einer Zeile, die bis an den Rand rollt
class DayBar extends StatelessWidget {
  const DayBar({super.key, required this.feel, required this.occasion, this.onWeather, required this.onOccasion});

  // null: unbekannt, dann steht die Frage in der Seite
  final ClothFeel? feel;
  final int occasion;
  final VoidCallback? onWeather;
  final ValueChanged<int> onOccasion;

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context, 18);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        spacing: 8,
        children: [
          if (feel case final feel?)
            ActionChip(
              padding: const EdgeInsets.symmetric(vertical: 8),
              labelPadding: const EdgeInsets.symmetric(horizontal: 14),
              onPressed: onWeather,
              label: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  Icon(Icons.device_thermostat_rounded, size: icon),
                  Text(feelLabels[feel]!, semanticsLabel: 'Wetter: ${feelLabels[feel]}, ändern'),
                  Icon(Icons.expand_more_rounded, size: icon),
                ],
              ),
            ),
          for (final bit in _order)
            PickChip(occasionLabels[bit]!, selected: occasion == bit, onSelected: (_) => onOccasion(bit)),
        ],
      ),
    );
  }
}

class _Question extends StatelessWidget {
  const _Question(this.text, {required this.chips});

  final String text;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.titleMedium)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: chips),
    ],
  );
}

class WeatherAsk extends StatelessWidget {
  const WeatherAsk({super.key, this.feel, required this.onFeel, this.onPlace, required this.onNoPlace});

  final ClothFeel? feel;
  final ValueChanged<ClothFeel> onFeel;
  // null: der Hinweis zum Ort ist zu
  final VoidCallback? onPlace;
  final VoidCallback onNoPlace;

  @override
  Widget build(BuildContext context) {
    final soft = Palette.of(context).inkSoft;
    final icon = iconSize(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Question(
          'Wie ist es draußen?',
          chips: [
            for (final MapEntry(key: at, value: word) in feelLabels.entries)
              PickChip(word, selected: feel == at, onSelected: (_) => onFeel(at)),
          ],
        ),
        if (onPlace case final onPlace?) ...[
          const SizedBox(height: 10),
          Text(
            'Mit Ort wählt Kriegich das Wetter selbst.',
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: soft),
          ),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Wrap(
              children: [
                TextButton.icon(
                  onPressed: onPlace,
                  icon: Icon(Icons.place_rounded, size: icon),
                  label: const Text('Ort eintragen'),
                ),
                TextButton.icon(
                  onPressed: onNoPlace,
                  style: TextButton.styleFrom(foregroundColor: soft),
                  icon: Icon(Icons.close_rounded, size: icon),
                  label: const Text('Nein danke'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class OfficeAsk extends StatelessWidget {
  const OfficeAsk({super.key, this.office, required this.onOffice});

  // null: noch nicht beantwortet
  final Office? office;
  final ValueChanged<Office> onOffice;

  @override
  Widget build(BuildContext context) => _Question(
    'Wie ist es bei dir im Büro?',
    chips: [
      for (final MapEntry(key: at, value: word) in officeLabels.entries)
        PickChip(word, spoken: 'im Büro: $word', selected: office == at, onSelected: (_) => onOffice(at)),
    ],
  );
}

Future<void> showDayAsk(BuildContext context, List<Widget> Function(BuildContext sheet) questions) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 20, children: questions(sheet)),
        ),
      ),
    );

typedef OutfitLook = ({List<ClothRow> clothes, String? origin, List<ClothPart> missing, VoidCallback onOpen});

// zwei nebeneinander, mit großer Schrift oder allein eins über die ganze Breite
List<Widget> outfitRows(BuildContext context, List<OutfitLook> looks, CutOuts cuts) {
  final beside = looks.length > 1 && roomForSymbol(context);
  final wide = MediaQuery.widthOf(context) - sideInset(context).horizontal - 32;
  final figure = !roomForSymbol(context)
      ? 108.0
      : beside
      ? min((wide - 10) / 2 - 16, 134.0)
      : 168.0;
  Widget tile(OutfitLook look) => _OutfitTile(look, cuts: cuts, figure: figure);
  final across = beside ? 2 : 1;
  return [
    for (var i = 0; i < looks.length; i += across)
      Padding(
        key: ValueKey('outfits $i'),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: beside
            ? IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: [
                    Expanded(child: tile(looks[i])),
                    Expanded(child: i + 1 < looks.length ? tile(looks[i + 1]) : const SizedBox()),
                  ],
                ),
              )
            : tile(looks[i]),
      ),
  ];
}

// der Tipp öffnet nur das Blatt, er trägt nichts ein
class _OutfitTile extends StatelessWidget {
  const _OutfitTile(this.look, {required this.cuts, required this.figure});

  final OutfitLook look;
  final CutOuts cuts;
  final double figure;

  String get _spoken {
    final main = titlePieces(look.clothes);
    final rest = [
      for (final c in look.clothes)
        if (!main.contains(c)) c,
    ];
    return [
      'Outfit: ${namesOf([...main, ...rest])}.',
      if (look.origin case final origin?) '$origin.',
      if (look.missing.isNotEmpty) lacking(look.missing),
    ].join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final drawn = OutfitFigure(clothes: look.clothes, cuts: cuts, width: figure);
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          namesOf(titlePieces(look.clothes)),
          maxLines: roomForSymbol(context) ? 3 : 5,
          overflow: TextOverflow.ellipsis,
          style: type.labelMedium!.copyWith(letterSpacing: 0),
        ),
        if (look.origin case final origin?) Text(origin, style: type.bodySmall!.copyWith(color: p.inkSoft)),
      ],
    );
    return Semantics(
      container: true,
      button: true,
      label: _spoken,
      onTap: look.onOpen,
      excludeSemantics: true,
      child: Material(
        color: p.chip,
        borderRadius: panelRadius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: look.onOpen,
          child: roomForSymbol(context)
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
                  child: Column(
                    children: [
                      drawn,
                      const SizedBox(height: 8),
                      Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: words),
                    ],
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      drawn,
                      const SizedBox(width: 14),
                      Expanded(child: words),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

class WearingCard extends StatelessWidget {
  const WearingCard({
    super.key,
    required this.clothes,
    required this.cuts,
    required this.onChange,
    required this.onOther,
  });

  final List<ClothRow> clothes;
  final CutOuts cuts;
  final VoidCallback onChange;
  final VoidCallback onOther;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: OutfitFigure(clothes: clothes, cuts: cuts, width: 168),
          ),
          const SizedBox(height: 14),
          Text('Das hast du heute an.', style: cardTitle(context)),
          const SizedBox(height: 4),
          Text(
            listed([for (final c in clothes) c.name]),
            style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: onChange,
                icon: Icon(Icons.swap_horiz_rounded, size: icon),
                label: const Text('Etwas ändern'),
              ),
              OutlinedButton.icon(
                onPressed: onOther,
                icon: Icon(Icons.refresh_rounded, size: icon),
                label: const Text('Doch etwas anderes'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ein Satz, bei dem es weitergeht, etwa zur Wäsche
class LeadOn extends StatelessWidget {
  const LeadOn(this.text, {super.key, this.word, this.icon, this.onTap});

  final String text;
  final String? word;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(4, 0, 4, onTap == null ? 12 : 0),
        child: Text(text, style: Theme.of(context).textTheme.bodyLarge),
      ),
      if (onTap != null)
        Transform.translate(
          offset: const Offset(-8, 0),
          child: TextButton.icon(
            onPressed: onTap,
            icon: Icon(icon, size: iconSize(context)),
            label: Text(word!),
          ),
        ),
    ],
  );
}

// kommt erst nach 400 ms, sonst blitzte der Satz bei jedem Öffnen auf
class LateNote extends StatefulWidget {
  const LateNote(this.text, {super.key});

  final String text;

  @override
  State<LateNote> createState() => _LateNoteState();
}

class _LateNoteState extends State<LateNote> {
  var _due = false;
  late final Timer _wait = Timer(const Duration(milliseconds: 400), () => setState(() => _due = true));

  @override
  void initState() {
    super.initState();
    _wait;
  }

  @override
  void dispose() {
    _wait.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _due ? Semantics(container: true, liveRegion: true, child: SoftNote(widget.text)) : const SizedBox.shrink();
}
