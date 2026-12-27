import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/therapy.dart' show ApptKind;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../history/labels.dart';
import '../shell/suggestions.dart';

// ids der neuen Notizen; wie das Sheet auch zugeht, der Text im Feld wird notiert
Future<List<String>> showNoteSheet(BuildContext context, AppDb db, List<AppointmentNote> open) async {
  final have = [for (final n in open) n.body];
  final ids = <String>[];
  final ideas = <Future<void>>[];
  var typed = '';
  var failed = false;
  Future<bool> add(String body) async {
    try {
      ids.add(await db.addNote(body));
      have.add(body);
      return true;
    } catch (e) {
      logCause('Notiz nicht gespeichert', e);
      return false;
    }
  }

  while (true) {
    if (!context.mounted) break;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _NoteSheet(
        have: have,
        draft: typed,
        failed: failed,
        onTyped: (text) => typed = text.trim(),
        onIdea: (idea) => ideas.add(add(idea)),
      ),
    );
    await Future.wait(ideas);
    if (typed.isEmpty || have.any((n) => n.toLowerCase() == typed.toLowerCase())) break;
    // sonst wäre das Getippte weg
    failed = !await add(typed);
    if (!failed) break;
  }
  return ids;
}

class _NoteSheet extends StatefulWidget {
  const _NoteSheet({
    required this.have,
    required this.draft,
    required this.failed,
    required this.onTyped,
    required this.onIdea,
  });

  final List<String> have;
  final String draft;
  final bool failed;
  final ValueChanged<String> onTyped;
  final ValueChanged<String> onIdea;

  @override
  State<_NoteSheet> createState() => _NoteSheetState();
}

class _NoteSheetState extends State<_NoteSheet> {
  late final _note = TextEditingController(text: widget.draft);
  final _ideas = <String>[];

  @override
  void initState() {
    super.initState();
    _note.addListener(() {
      widget.onTyped(_note.text);
      setState(() {});
    });
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _addIdea(String idea) {
    setState(() => _ideas.add(idea));
    widget.onIdea(idea);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return FormSheet(
      foot: FilledButton.icon(
        onPressed: _note.text.trim().isEmpty && _ideas.isEmpty ? null : () => Navigator.pop(context),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text(nextSessionHeading, style: type.headlineSmall)),
        const SizedBox(height: 16),
        Semantics(
          label: 'Notiz',
          child: TextField(
            controller: _note,
            minLines: 2,
            maxLines: null,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'Notieren …'),
          ),
        ),
        if (widget.failed)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              liveRegion: true,
              child: Text('Das hat nicht geklappt. Versuch es noch mal.', style: type.bodyLarge),
            ),
          ),
        const SizedBox(height: 8),
        Text(
          'Steht bei jedem Termin unter „$notesHeading“.',
          style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
        ),
        AddChips(
          heading: const Heading('Oft gefragt', padding: EdgeInsets.only(top: 20, bottom: 8)),
          names: noteIdeas[ApptKind.therapy]!,
          have: [...widget.have, ..._ideas],
          onAdd: _addIdea,
        ),
      ],
    );
  }
}
