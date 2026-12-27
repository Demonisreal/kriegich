import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../shell/editor_page.dart' show Change;
import 'day_sheet.dart';
import 'health.dart';

mixin HealthSaving<T extends StatefulWidget> on State<T> {
  bool busy = false;

  // null: es bleibt offen
  Future<void> finish(Future<Change?> Function() write) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final change = await write();
      if (!mounted) return;
      if (change != null) return closeRoute<Change>(context, change);
    } catch (e) {
      logCause('Gesundheitsakte nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
    if (mounted) setState(() => busy = false);
  }
}

// kept: es bleibt dabei, „Rückgängig“ ist nicht mehr zu haben
Future<void> tellChange(BuildContext context, Future<Change?> Function() open, {VoidCallback? kept}) async {
  // „Rückgängig“ nähme sonst den Eintrag weg, der gerade offen ist
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  final change = await open();
  if (change == null || !context.mounted) return;
  snack(context, change.text, undo: () => _undo(context, change), kept: kept, lines: 9);
}

Future<void> _undo(BuildContext context, Change change) async {
  try {
    await change.undo();
  } catch (e) {
    logCause('Rückgängig ging nicht', e);
    if (context.mounted) snack(context, notSaved);
  }
}

// bei großer Schrift bräche „Medikamentenspiegel“ sonst mitten im Wort
class WholeWord extends StatelessWidget {
  const WholeWord(this.text, {super.key, required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final word = Text(text, style: style);
    return text.contains(' ') ? word : FittedBox(fit: BoxFit.scaleDown, child: word);
  }
}

class HealthField extends StatelessWidget {
  const HealthField({
    super.key,
    required this.label,
    required this.text,
    this.captioned = true,
    this.hint,
    this.focus,
    this.maxLength = 40,
    this.lines = 1,
    this.capital = true,
  });

  final String label;
  final TextEditingController text;
  // false, wenn die Überschrift der Karte schon alles sagt
  final bool captioned;
  final String? hint;
  final FocusNode? focus;
  final int maxLength;
  final int lines;
  final bool capital;

  @override
  Widget build(BuildContext context) {
    final field = Semantics(
      container: true,
      label: label,
      child: TextField(
        controller: text,
        focusNode: focus,
        maxLength: maxLength,
        minLines: 1,
        maxLines: lines,
        textCapitalization: capital ? TextCapitalization.sentences : TextCapitalization.none,
        textInputAction: lines == 1 ? TextInputAction.done : TextInputAction.newline,
        // sonst merkt sich die Tastatur, was hier steht
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        decoration: InputDecoration(hintText: hint, counterText: ''),
      ),
    );
    if (!captioned) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
            ),
          ),
        ),
        field,
      ],
    );
  }
}

class DayChoice extends StatefulWidget {
  const DayChoice({super.key, required this.db, required this.day, required this.help, required this.onDay});

  final AppDb db;
  final String? day;
  final String help;
  final ValueChanged<String> onDay;

  @override
  State<DayChoice> createState() => _DayChoiceState();
}

class _DayChoiceState extends State<DayChoice> {
  bool _future = false;

  Future<void> _take(Future<String?> Function(String today) pick) async {
    final String today;
    try {
      today = await widget.db.today();
    } catch (e) {
      logCause('Tag nicht gelesen', e);
      if (mounted) snack(context, notSaved);
      return;
    }
    if (!mounted) return;
    final day = await pick(today);
    if (day == null || !mounted) return;
    setState(() => _future = day.compareTo(today) > 0);
    if (!_future) widget.onDay(day);
  }

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final day = widget.day;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => _take((today) => pickDay(context, day: day ?? today, today: today, help: widget.help)),
              icon: Icon(Icons.event_rounded, size: icon),
              label: Text(
                day == null ? 'Tag wählen' : fullDate(day),
                semanticsLabel: '${widget.help} ${day == null ? 'Tag wählen' : fullDate(day)}',
              ),
            ),
            if (day == null)
              OutlinedButton.icon(
                onPressed: () => _take((today) async => today),
                icon: Icon(Icons.today_rounded, size: icon),
                label: const Text('Heute'),
              ),
          ],
        ),
        if (_future)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              container: true,
              liveRegion: true,
              child: Text(futureDay, style: Theme.of(context).textTheme.bodyLarge),
            ),
          ),
      ],
    );
  }
}
