import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../history/labels.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import 'name_list.dart';

const dbtScreenName = 'Schwelle und Felder';

class DbtScreen extends StatefulWidget {
  const DbtScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<DbtScreen> createState() => _DbtScreenState();
}

class _DbtScreenState extends State<DbtScreen> {
  List<DiaryField>? _fields;
  var _threshold = 0;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final (prefs, fields) = await db.transaction(() async => (await db.prefs(), await db.liveDiaryFields()));
    if (!mounted) return;
    setState(() {
      _threshold = prefs.tensionAt;
      _fields = fields;
    });
  }

  void _setThreshold(int tens) {
    setState(() => _threshold = tens * 10);
    db.savePrefs(SettingsCompanion(tensionAt: Value(tens * 10)));
  }

  Future<void> _add(String label, DiaryKind kind) async {
    await db.addDiaryField(label, kind);
    await _load();
  }

  Future<void> _order(List<String> ids) async {
    setState(() {
      final moved = {for (final f in _fields!) f.id: f};
      _fields = [
        for (final f in _fields!)
          if (!ids.contains(f.id)) f,
        for (final id in ids) moved[id]!,
      ];
    });
    await db.orderDiaryFields(ids);
    await _load();
  }

  Future<void> _edit(String id) async {
    final field = _fields!.firstWhere((f) => f.id == id);
    final label = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _FieldSheet(field.label),
    );
    if (label == null || label == field.label) return;
    if (label.isNotEmpty) {
      await db.renameDiaryField(id, label);
      return _load();
    }
    await db.deleteDiaryField(id);
    await _load();
    if (!mounted) return;
    snack(
      context,
      'Entfernt: ${field.label}',
      undo: () => db.deleteDiaryField(id, deleted: false).then((_) => _load()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fields = _fields;
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    return Scaffold(
      appBar: AppBar(title: const Text(dbtScreenName)),
      body: fields == null
          ? null
          : ListView(
              padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
              children: [
                Semantics(header: true, child: Text('Schwelle', style: type.titleMedium)),
                const SizedBox(height: 4),
                Text(
                  'Ab diesem Wert zeigt Kriegich nach dem Eintragen die Skills „$highSkills“ und den Link „Hilfe“.',
                  style: soft,
                ),
                const SizedBox(height: 8),
                CountStepper(
                  label: 'Schwelle',
                  count: _threshold ~/ 10,
                  min: 1,
                  max: 10,
                  text: (tens) => '${tens * 10}',
                  lessTip: 'Zehn weniger',
                  moreTip: 'Zehn mehr',
                  onChanged: _setThreshold,
                ),
                const SizedBox(height: 28),
                Semantics(header: true, child: Text('Felder der Tagebuchkarte', style: type.titleMedium)),
                const SizedBox(height: 4),
                Text('So, wie es für deine Therapie passt.', style: soft),
                for (final (kind, what, spoken, hint, ideas) in const [
                  (DiaryKind.feeling, 'Gefühl', 'Neues Gefühl', 'Eigenes Gefühl', cardFeelings),
                  (DiaryKind.urge, 'Drang', 'Neues Drang-Feld', 'Eigenes Feld', cardUrges),
                ]) ...[
                  Heading(diaryKindNames[kind]!, padding: const EdgeInsets.only(top: 20, bottom: 4)),
                  if (!fields.any((f) => f.kind == kind)) Text('Noch keine.', style: soft),
                  NameList(
                    names: [
                      for (final f in fields)
                        if (f.kind == kind) (id: f.id, name: f.label),
                    ],
                    onOrder: _order,
                    icon: Icons.edit_rounded,
                    tip: (name) => '$name ändern',
                    onButton: _edit,
                  ),
                  const SizedBox(height: 8),
                  AddName(
                    key: ValueKey(kind),
                    what: what,
                    spoken: spoken,
                    hint: hint,
                    ideas: ideas,
                    have: [
                      for (final f in fields)
                        if (f.kind == kind) f.label,
                    ],
                    onAdd: (label) => _add(label, kind),
                  ),
                ],
              ],
            ),
    );
  }
}

// schließt mit dem neuen Namen, leer heißt entfernen
class _FieldSheet extends StatefulWidget {
  const _FieldSheet(this.label);

  final String label;

  @override
  State<_FieldSheet> createState() => _FieldSheetState();
}

class _FieldSheetState extends State<_FieldSheet> {
  late final _label = TextEditingController(text: widget.label);

  @override
  void initState() {
    super.initState();
    _label.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = _label.text.trim();
    return FormSheet(
      changed: label != widget.label,
      foot: FilledButton.icon(
        onPressed: label.isEmpty ? null : () => Navigator.pop(context, label),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text('Feld ändern', style: Theme.of(context).textTheme.headlineSmall)),
        const Heading('Name'),
        Semantics(
          label: 'Name',
          child: TextField(
            controller: _label,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Höchstens 40 Zeichen', counterText: ''),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Der Name gilt auch für alte Karten. Für etwas anderes lieber entfernen und neu anlegen.',
          style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.pop(context, ''),
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
            label: const Text('Feld entfernen'),
          ),
        ),
      ],
    );
  }
}
