import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';
import 'labels.dart';

const _mostRules = 3;

// was ausgesucht ist, samt dem eigenen Satz, der noch im Feld steht
class RuleDraft extends ChangeNotifier {
  RuleDraft([List<String> rules = const []]) : picked = [...rules], shown = {...sleepRules, ...rules};

  final List<String> picked;
  // eigene bleiben nach dem Abwählen stehen
  final Set<String> shown;
  final own = TextEditingController();
  var full = false;

  void toggle(String rule) {
    full = false;
    if (!picked.remove(rule)) _add(rule);
    notifyListeners();
  }

  // false: drei sind schon ausgesucht, der Satz bleibt im Feld
  bool takeOwn() {
    final typed = own.text.trim();
    final rule = shown.firstWhere((r) => r.toLowerCase() == typed.toLowerCase(), orElse: () => typed);
    final taken = typed.isEmpty || picked.contains(rule) || _add(rule);
    if (taken) own.clear();
    notifyListeners();
    return taken;
  }

  bool _add(String rule) {
    full = picked.length == _mostRules;
    if (full) return false;
    picked.add(rule);
    shown.add(rule);
    return true;
  }

  @override
  void dispose() {
    own.dispose();
    super.dispose();
  }
}

class RulePicker extends StatelessWidget {
  const RulePicker(this.draft, {super.key});

  final RuleDraft draft;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([draft, draft.own]),
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final r in draft.shown)
              PickChip(r, selected: draft.picked.contains(r), onSelected: (_) => draft.toggle(r)),
          ],
        ),
        if (draft.full)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            // eigener Knoten, sonst schluckt ihn auf Android das Feld darunter
            child: Semantics(
              container: true,
              liveRegion: true,
              child: Text(rulesFull, style: Theme.of(context).textTheme.bodyLarge),
            ),
          ),
        const SizedBox(height: 12),
        Semantics(
          label: 'Eigene Regel',
          child: TextField(
            controller: draft.own,
            maxLength: 60,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hint: SilentHint('Eigene Regel'), counterText: ''),
            onSubmitted: (_) => draft.takeOwn(),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: draft.own.text.trim().isEmpty ? null : draft.takeOwn,
          icon: Icon(Icons.add_rounded, size: iconSize(context)),
          label: const Text('Dazunehmen'),
        ),
      ],
    ),
  );
}

// null: nichts geändert
Future<List<String>?> showRules(
  BuildContext context,
  List<String> rules, {
  required Future<void> Function(List<String> rules) onSave,
}) => showModalBottomSheet<List<String>>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _RuleSheet(rules, onSave: onSave),
);

class _RuleSheet extends StatefulWidget {
  const _RuleSheet(this.rules, {required this.onSave});

  final List<String> rules;
  final Future<void> Function(List<String> rules) onSave;

  @override
  State<_RuleSheet> createState() => _RuleSheetState();
}

class _RuleSheetState extends State<_RuleSheet> {
  late final _draft = RuleDraft(widget.rules);
  var _busy = false;
  var _failed = false;

  bool get _same => _draft.picked.length == widget.rules.length && _draft.picked.every(widget.rules.contains);

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_draft.takeOwn()) return;
    if (_same) return Navigator.pop(context);
    setState(() => _busy = true);
    try {
      await widget.onSave(_draft.picked);
    } catch (e) {
      logCause('Schlafregeln nicht gespeichert', e);
      _busy = false;
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (mounted) closeRoute(context, _draft.picked);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_draft, _draft.own]),
    builder: (context, _) => FormSheet(
      changed: !_same || _draft.own.text.trim().isNotEmpty,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text(rulesHeading, style: Theme.of(context).textTheme.headlineSmall)),
        const SizedBox(height: 4),
        Text(
          'Höchstens drei. Du musst nichts abhaken.',
          style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
        ),
        const SizedBox(height: 16),
        RulePicker(_draft),
      ],
    ),
  );
}
