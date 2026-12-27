import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/cause.dart';
import '../../data/money.dart' show calendarDay;
import '../../theme.dart';
import '../../src/rust/api/outing.dart' show OutingPick;
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../today/today.dart' show dateLabel, dayAndMonth, weekdayOf;
import '../trips/jam_lines.dart' show WordButton;
import '../trips/trips.dart' show clockOf;
import 'outing.dart';
import 'outing_desk.dart';

const noSky = 'Wetter weiß ich gerade nicht.';

TextStyle softText(BuildContext context) =>
    Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);

// Uhrzeit und Schritt bleiben auch bei großer Schrift in einer Zeile
class StepRow extends StatelessWidget {
  const StepRow(this.at, this.what, {super.key});

  final DateTime at;
  final String what;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            SizedBox(
              width: withText(context, 56),
              child: Text(
                clockOf(at),
                style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ),
            Expanded(child: Text(what, style: type.bodyLarge)),
          ],
        ),
      ),
    );
  }
}

// Name links, Dauer rechts, bei großer Schrift untereinander
class SpanRow extends StatelessWidget {
  const SpanRow(
    this.name,
    this.minutes, {
    super.key,
    this.step = 5,
    this.from = 0,
    required this.to,
    this.zero = 'keins',
    required this.onChanged,
  });

  final String name;
  final int minutes;
  final int step;
  final int from;
  final int to;
  // steht statt „0 min“
  final String zero;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final stepper = CountStepper(
      label: name,
      count: (minutes ~/ step).clamp(from ~/ step, to ~/ step),
      min: from ~/ step,
      max: to ~/ step,
      text: (n) => n == 0 ? zero : '${n * step}\u00a0min',
      lessTip: '$name kürzer',
      moreTip: '$name länger',
      onChanged: (n) => onChanged(n * step),
    );
    final word = ExcludeSemantics(child: Text(name, style: Theme.of(context).textTheme.titleMedium));
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: roomForSymbol(context)
          ? Row(
              children: [
                Expanded(child: word),
                SizedBox(width: 48 * 2 + 32 + withText(context, 64), child: stepper),
              ],
            )
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [word, const SizedBox(height: 4), stepper]),
    );
  }
}

typedef OutLink = ({IconData icon, String word, Uri url});

// öffnen den Browser oder die Karten-App
class OutLinks extends StatefulWidget {
  const OutLinks(this.links, {super.key, required this.about});

  final List<OutLink> links;
  // das Ziel, für TalkBack
  final String about;

  @override
  State<OutLinks> createState() => _OutLinksState();
}

class _OutLinksState extends State<OutLinks> {
  var _stuck = false;

  Future<void> _open(Uri url) async {
    var opened = false;
    try {
      opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (e) {
      logCause('Link nicht geöffnet', e);
    }
    if (mounted) setState(() => _stuck = !opened);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 4,
        children: [
          for (final link in widget.links)
            WordButton(link.icon, link.word, () => _open(link.url), spoken: '${link.word}: ${widget.about}'),
        ],
      ),
      if (_stuck) Semantics(liveRegion: true, child: Text('Das geht gerade nicht auf.', style: softText(context))),
    ],
  );
}

// Chip, der sich zu einem Feld für eine eigene Zahl öffnet
class OwnNumber extends StatefulWidget {
  const OwnNumber({super.key, required this.word, required this.hint, required this.read, required this.onTake});

  final String word;
  final String hint;
  // null: keine brauchbare Zahl
  final int? Function(String typed) read;
  final ValueChanged<int> onTake;

  @override
  State<OwnNumber> createState() => _OwnNumberState();
}

class _OwnNumberState extends State<OwnNumber> {
  final _typed = TextEditingController();
  var _open = false;
  var _odd = false;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  void _take() {
    final number = widget.read(_typed.text.trim());
    setState(() {
      _odd = number == null;
      _open = _odd;
    });
    if (number == null) return;
    _typed.clear();
    widget.onTake(number);
  }

  @override
  Widget build(BuildContext context) {
    if (!_open) {
      return MarkedChip(Icons.edit_rounded, widget.word, onPressed: () => setState(() => _open = true));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          label: widget.word,
          child: TextField(
            controller: _typed,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(hintText: widget.hint),
            onSubmitted: (_) => _take(),
          ),
        ),
        if (_odd)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Semantics(
              liveRegion: true,
              child: Text('Das lese ich nicht als Zahl. So geht es: ${widget.hint}', style: softText(context)),
            ),
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _take,
          icon: Icon(Icons.check_rounded, size: iconSize(context)),
          label: const Text('Übernehmen'),
        ),
      ],
    );
  }
}

// sieben Tage ab heute, das Wetter steht in der zweiten Zeile
class DayChips extends StatelessWidget {
  const DayChips({super.key, required this.desk, required this.at, required this.onPicked});

  final OutingDesk desk;
  final String? at;
  final ValueChanged<String> onPicked;

  @override
  Widget build(BuildContext context) {
    final days = weekFrom(desk.now);
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final day in days)
          PickChip(
            [shortDate(day), ?skyLine(desk.ahead(day))].join('\n'),
            key: ValueKey(day),
            spoken: [dateLabel(day), ?skyLine(desk.ahead(day), spoken: true)].join(', '),
            selected: day == at,
            onSelected: (_) => onPicked(day),
          ),
      ],
    );
  }
}

// nichts in der Nähe: eine Runde vor der Tür, außer bei Sturm, Gewitter und Glätte
class SmallVersion extends StatelessWidget {
  const SmallVersion({
    super.key,
    required this.pick,
    required this.first,
    required this.rough,
    required this.today,
    required this.onTake,
  });

  final OutingPick? pick;
  // heute ist wenig Kraft da
  final bool first;
  final bool rough;
  final bool today;
  final VoidCallback onTake;

  @override
  Widget build(BuildContext context) => pick == null && rough
      ? SoftNote(betterHome(today: today))
      : Panel(
          due: first,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(header: true, child: Text('Kleine Fassung', style: cardTitle(context))),
              const SizedBox(height: 6),
              Text(
                [
                  if (first) 'Heute reicht auch die kleine Fassung.' else 'Wenn es weniger sein soll:',
                  switch (pick) {
                    final p? => '${p.spot.name}, etwa ${spanText(2 * p.drive + p.stay)} mit Fahrt.',
                    null => 'Eine Runde ab der Haustür, etwa 30\u00a0Minuten.',
                  },
                ].join(' '),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: onTake,
                icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
                label: const Text('Kleine Fassung nehmen'),
              ),
            ],
          ),
        );
}

Future<String?> pickOutingDay(BuildContext context, OutingDesk desk, String at) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text('Welcher Tag passt besser?', style: Theme.of(sheet).textTheme.headlineSmall),
          ),
          const SizedBox(height: 16),
          DayChips(desk: desk, at: at, onPicked: (day) => closeRoute(sheet, day)),
        ],
      ),
    ),
  ),
);

// passt der Tag nicht, bietet sie den nächsten passenden an; null heißt zurück
Future<DayDraft?> settleDay(
  BuildContext context,
  OutingDesk desk,
  String day,
  Future<DayDraft> Function(String day) on,
) async {
  final draft = await on(day);
  final trouble = await desk.trouble(draft);
  if (trouble == null) return draft;
  final next = await desk.nextFit(draft, on);
  if (!context.mounted) return null;
  final (:outing, :trip, to: _) = draft;
  final today = day == calendarDay(desk.now), weekday = weekdayOf(day);
  return showDialog<DayDraft>(
    context: context,
    animationStyle: modalMotion(context),
    builder: (dialog) => AlertDialog(
      title: Text(switch (trouble) {
        DayTrouble.storm => '${today ? 'Heute' : 'Am $weekday'} besser drinnen',
        DayTrouble.shut => 'An dem Tag zu',
        DayTrouble.late => '${today ? 'Heute' : 'Am $weekday'} reicht die Zeit nicht',
      }),
      content: Text(
        [
          switch (trouble) {
            DayTrouble.storm => 'Da ist ${skyWord(desk.ahead(day)!)} angesagt.',
            DayTrouble.shut => 'Laut OpenStreetMap ist „${outing.title}“ an dem Tag zu.',
            DayTrouble.late when today => 'Für „${outing.title}“ ist es heute zu spät.',
            DayTrouble.late => 'Für „${outing.title}“ reicht der Tag nicht.',
          },
          next == null
              ? 'In den nächsten zwei Wochen finde ich keinen passenden Tag.'
              : 'Der nächste passende Tag ist ${weekdayOf(next.outing.day)}, ${dayAndMonth(next.outing.day)}.',
        ].join(' '),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Zurück')),
        // bei Sturm nie, und nie mit einer Ankunft erst am nächsten Tag
        if (trouble != DayTrouble.storm && (trip == null || calendarDay(trip.at) == day))
          TextButton(onPressed: () => Navigator.pop(dialog, draft), child: const Text('Trotzdem planen')),
        if (next != null)
          TextButton(onPressed: () => Navigator.pop(dialog, next), child: Text('${weekdayOf(next.outing.day)} nehmen')),
      ],
    ),
  );
}
