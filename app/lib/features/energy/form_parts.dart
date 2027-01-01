import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/money.dart' show calendarDay;
import '../../src/rust/api/energy.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../money/sheets.dart' show DayButton;
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show daysBefore;
import 'energy.dart';

Future<Done?> showEnergySheet(BuildContext context, Widget sheet) => showModalBottomSheet<Done>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => sheet,
);

class SheetTitle extends StatelessWidget {
  const SheetTitle(this.text, {super.key, this.under});

  final String text;
  final String? under;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text(text, style: type.headlineSmall)),
          if (under case final under?) ...[
            const SizedBox(height: 4),
            Text(under, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
          ],
        ],
      ),
    );
  }
}

// Knopf mit Wort ohne Fläche, links bündig mit dem Text darüber
class QuietButton extends StatelessWidget {
  const QuietButton(this.word, this.icon, {super.key, required this.onPressed});

  final String word;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Transform.translate(
      offset: const Offset(-12, 0),
      child: TextButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: iconSize(context)),
        label: Text(word),
      ),
    ),
  );
}

class NumberField extends StatelessWidget {
  const NumberField({
    super.key,
    required this.label,
    required this.spoken,
    required this.unit,
    required this.text,
    this.focus,
    this.big = false,
  });

  // steht über dem Feld, wenn es mehrere gibt
  final String? label;
  final String spoken;
  final String unit;
  final TextEditingController text;
  final FocusNode? focus;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label case final label?)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: ExcludeSemantics(child: Text(label, style: type.titleMedium)),
          ),
        Semantics(
          label: spoken,
          child: TextField(
            controller: text,
            focusNode: focus,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp('[0-9.,]')),
              LengthLimitingTextInputFormatter(14),
            ],
            style: (big ? type.headlineSmall : type.bodyLarge)!.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
            // sonst steht die Einheit erst nach dem Antippen da
            decoration: InputDecoration(suffixText: unit, floatingLabelBehavior: FloatingLabelBehavior.always),
          ),
        ),
      ],
    );
  }
}

// sagt, wie eine Zahl gelesen wurde, und bietet die andere Lesart an
class Meant extends StatelessWidget {
  const Meant(this.question, {super.key, required this.choices});

  final String question;
  final List<(String, VoidCallback)> choices;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(question, semanticsLabel: aloud(question), style: Theme.of(context).textTheme.bodyLarge),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (word, onTap) in choices)
              MarkedChip(Icons.check_rounded, word, spoken: aloud(word), onPressed: onTap),
          ],
        ),
      ],
    ),
  );
}

// ein Feld, in dem noch getippt wird, fragt nicht nach
void leaveField(String? missing) {
  if (missing == meantMissing) FocusManager.instance.primaryFocus?.unfocus();
}

// die Felder eines Stands, bei zwei Zählwerken zwei
class StandInput {
  StandInput({int? high, int? low, this.unit})
    : high = TextEditingController(text: _typed(high, unit)),
      low = TextEditingController(text: _typed(low, unit));

  final TextEditingController high;
  final TextEditingController low;
  final highFocus = FocusNode();
  final lowFocus = FocusNode();
  // beim neuen Wärmezähler erst nach dem Antippen bekannt
  MeterUnit? unit;

  static String _typed(int? n, MeterUnit? unit) => switch (n) {
    null => '',
    _ when unit == MeterUnit.mwh => standText(n).replaceAll('.', ''),
    _ => standText(n),
  };

  bool empty({required bool two}) => high.text.trim().isEmpty && (!two || low.text.trim().isEmpty);

  bool _open({required bool two}) => dotUnclear(high.text, unit) || (two && dotUnclear(low.text, unit));

  ({int high, int? low})? read({required bool two}) {
    if (_open(two: two)) return null;
    final first = parseStand(high.text);
    final second = two ? parseStand(low.text) : null;
    return first == null || (two && second == null) ? null : (high: first, low: second);
  }

  String? missing({required bool two}) {
    if (empty(two: two)) return standMissing;
    if (two && high.text.trim().isEmpty) return 'HT fehlt noch.';
    if (two && low.text.trim().isEmpty) return 'NT fehlt noch.';
    return unclear(two: two);
  }

  String? unclear({required bool two}) {
    if (_open(two: two)) return meantMissing;
    return read(two: two) == null ? standUnclear(unit) : null;
  }

  String shape({required bool two}) => '${high.text.trim()}|${two ? low.text.trim() : '-'}';

  void listen(VoidCallback changed) {
    for (final notes in [high, low, highFocus, lowFocus]) {
      notes.addListener(changed);
    }
  }

  void dispose() {
    for (final notes in [high, low, highFocus, lowFocus]) {
      notes.dispose();
    }
  }
}

class StandFields extends StatelessWidget {
  const StandFields({super.key, required this.about, required this.input, required this.two, this.big = false});

  // „Stand am Ende“, für TalkBack
  final String about;
  final StandInput input;
  final bool two;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final unit = unitNames[input.unit]!;
    Widget field(String? label, TextEditingController text, FocusNode focus) {
      final typed = NumberField(
        label: label,
        spoken: '${[about, ?label].join(', ')} in ${aloud(unit)}',
        unit: unit,
        text: text,
        focus: focus,
        big: big,
      );
      if (focus.hasFocus || !dotUnclear(text.text, input.unit)) return typed;
      final (whole, small) = (text.text.trim().replaceAll('.', ''), text.text.trim().replaceAll('.', ','));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          typed,
          Meant(
            'Das lese ich als $whole\u00a0$unit. Oder meinst du $small\u00a0$unit?',
            choices: [
              for (final n in [small, whole]) ('$n\u00a0$unit', () => text.text = n),
            ],
          ),
        ],
      );
    }

    if (!two) return field(null, input.high, input.highFocus);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        field('HT (1.8.1)', input.high, input.highFocus),
        const SizedBox(height: 12),
        field('NT (1.8.2)', input.low, input.lowFocus),
      ],
    );
  }
}

// ein Zähler, der zwei Stände zeigt, lässt sich jederzeit umstellen
class TwoSwitch extends StatelessWidget {
  const TwoSwitch({super.key, required this.two, required this.onChanged});

  final bool two;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => QuietButton(
    two ? 'Der Zähler zeigt nur einen Stand' : 'Der Zähler zeigt zwei Stände',
    two ? Icons.remove_rounded : Icons.add_rounded,
    onPressed: () => onChanged(!two),
  );
}

class DayChips extends StatelessWidget {
  const DayChips({super.key, required this.day, required this.today, required this.help, required this.onChanged});

  final String day;
  final String today;
  final String help;
  final ValueChanged<String> onChanged;

  Future<void> _other(BuildContext context) async {
    final picked = await pickPast(context, day, today, help);
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final yesterday = daysBefore(today, 1);
    final near = day == today || day == yesterday;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (word, picked) in [('Heute', today), ('Gestern', yesterday)])
          PickChip(word, selected: day == picked, onSelected: (_) => onChanged(picked)),
        PickChip(
          near ? 'Anderer Tag' : nearDay(day, today),
          spoken: near ? null : '${nearDay(day, today)}, ändern',
          selected: !near,
          onSelected: (_) => _other(context),
        ),
      ],
    );
  }
}

Future<String?> pickPast(BuildContext context, String? day, String today, String help, {String? first}) async {
  final last = DateTime.parse(today);
  final start = first == null ? DateTime(last.year - 10) : DateTime.parse(first);
  final from = DateTime.parse(day ?? today);
  final picked = await pickDate(
    context,
    from: from.isBefore(start)
        ? start
        : from.isAfter(last)
        ? last
        : from,
    first: start,
    last: last,
    help: help,
  );
  return picked == null ? null : calendarDay(picked);
}

class DayField extends StatelessWidget {
  const DayField({super.key, required this.label, required this.day, required this.onTap});

  final String label;
  final String? day;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) =>
      DayButton(label: label, text: day == null ? 'Tag auswählen' : fullDay(day!), onTap: onTap);
}
