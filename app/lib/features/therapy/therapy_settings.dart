import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../history/labels.dart' show dbtName, dbtOff;
import '../settings/area_row.dart';
import '../shell/suggestions.dart' show SilentHint;
import 'questionnaires.dart';

class TherapySettingsScreen extends StatelessWidget {
  const TherapySettingsScreen({super.key, required this.db, required this.boegen});

  final AppDb db;
  final LoadBoegen boegen;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Auswahl und Diagnosen')),
    body: ListView(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
      children: [TherapySettings(db: db, boegen: boegen)],
    ),
  );
}

class TherapySettings extends StatefulWidget {
  const TherapySettings({super.key, required this.db, required this.boegen});

  final AppDb db;
  final LoadBoegen boegen;

  @override
  State<TherapySettings> createState() => _TherapySettingsState();
}

class _TherapySettingsState extends State<TherapySettings> {
  var _on = false;
  var _dbtOn = false;
  final _picked = <String>{};
  // gewählt, aber ohne Datei; bleibt nach dem Abwählen stehen, damit ein Fehltipp zurückzunehmen ist
  List<String> _gone = const [];
  List<Diagnose>? _rows;
  List<DiagnosisDef> _defs = const [];
  List<Bogen> _boegen = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final defs = await loadDiagnoses();
    final boegen = await widget.boegen();
    final rows = await widget.db.liveDiagnoses();
    // aus der DB: die Liste baut den Abschnitt beim Zurückscrollen neu auf
    final prefs = await widget.db.prefs();
    if (!mounted) return;
    setState(() {
      _on = prefs.questionnairesOn;
      _dbtOn = prefs.dbtOn;
      _picked.addAll(pickedBoegen(prefs));
      _gone = _picked.where((id) => !boegen.any((b) => b.id == id)).toList();
      _defs = defs;
      _boegen = boegen;
      _rows = rows;
    });
  }

  Future<void> _reload() async {
    final rows = await widget.db.liveDiagnoses();
    if (mounted) setState(() => _rows = rows);
  }

  Future<void> _switch(bool on) async {
    setState(() => _on = on);
    final picked = await switchBoegen(widget.db, () async => _boegen, on);
    if (mounted) setState(() => _picked.addAll(picked));
  }

  void _switchDbt(bool on) {
    setState(() => _dbtOn = on);
    widget.db.setDbtOn(on);
  }

  void _pick(String id, bool on) {
    setState(() => on ? _picked.add(id) : _picked.remove(id));
    _save();
  }

  void _save() => widget.db.savePrefs(
    SettingsCompanion(questionnairesOn: Value(_on), questionnaires: Value(jsonEncode(_picked.toList()))),
  );

  Future<void> _add() async {
    final before = _rows!.length;
    final undo = await showModalBottomSheet<Future<void> Function()>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _PickSheet(
        db: widget.db,
        defs: [
          for (final d in _defs)
            if (!_rows!.any((row) => row.key == d.key)) d,
        ],
      ),
    );
    // auch ohne Rückgabe: wer mitten im Speichern wegwischt, hat trotzdem gespeichert
    await _reload();
    if (undo == null || !mounted) return;
    final count = _rows!.length - before;
    snack(
      context,
      count == 1 ? 'Diagnose eingetragen.' : '$count Diagnosen eingetragen.',
      undo: () => undo().then((_) => _reload()),
    );
  }

  Future<void> _edit(Diagnose row) async {
    final deleted = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _DiagnoseSheet(db: widget.db, row: row),
    );
    await _reload();
    if (deleted == true && mounted) {
      snack(
        context,
        'Gelöscht: ${row.label}',
        undo: () => widget.db.deleteDiagnose(row.id, deleted: false).then((_) => _reload()),
      );
    }
  }

  bool _wantsDbt(Diagnose row) => _defs.any((d) => d.key == row.key && d.dbt);

  // null bei eigenen Diagnosen, die schlagen nichts vor
  String? _suggested(Diagnose row) {
    if (row.key == null || !_on && !_wantsDbt(row)) return null;
    final titles = [
      if (_on)
        for (final b in _boegen)
          if (suggestionsFor([row], _defs, _boegen).containsKey(b.id)) b.name,
      if (_wantsDbt(row)) dbtName,
    ];
    return titles.isEmpty
        ? 'Für ${row.label} gibt es in Kriegich noch keinen Fragebogen.'
        : 'Vorgeschlagen: ${titles.join(', ')}';
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: p.inkSoft);
    final by = suggestionsFor(rows ?? const [], _defs, _boegen);

    // sonst verschmilzt TalkBack den Abschnitt mit einer einzelnen Diagnose zu einem Knopf
    return Semantics(
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (rows != null) ...[
            Semantics(header: true, child: Text('Diagnosen', style: type.titleMedium)),
            const SizedBox(height: 4),
            Text('Freiwillig. Kriegich schlägt dir danach passende Fragebögen vor.', style: note),
            for (final row in rows)
              ListTile(
                key: ValueKey(row.id),
                contentPadding: EdgeInsets.zero,
                title: Text(row.label, style: type.titleMedium),
                subtitle: switch ([
                  if ([if (row.suspected) 'Verdacht', if (row.icd.isNotEmpty) row.icd] case final about
                      when about.isNotEmpty)
                    about.join(' · '),
                  ?_suggested(row),
                ]) {
                  [] => null,
                  final lines => Text(lines.join('\n'), style: note),
                },
                trailing: Icon(Icons.chevron_right_rounded, color: p.inkSoft),
                onTap: () => _edit(row),
              ),
            // einmal, auch wenn zwei Diagnosen es vorschlagen
            if (rows.any(_wantsDbt)) AreaRow(name: dbtName, off: dbtOff, on: _dbtOn, onChanged: _switchDbt),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _add,
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Diagnosen auswählen'),
              ),
            ),
            const SizedBox(height: 8),
            AreaRow(name: 'Fragebögen', off: formsOff, on: _on, onChanged: _switch),
            if (_on) ...[
              // sort ist nicht stabil, darum zwei Durchgänge
              for (final b in [
                ..._boegen.where((b) => by.containsKey(b.id)),
                ..._boegen.where((b) => !by.containsKey(b.id)),
              ])
                SwitchListTile(
                  key: ValueKey(b.id),
                  contentPadding: EdgeInsets.zero,
                  value: _picked.contains(b.id),
                  onChanged: (on) => _pick(b.id, on),
                  title: Text(b.name == b.title ? b.title : '${b.name} (${b.title})', style: type.bodyLarge),
                  subtitle: Text(
                    [b.about, if (by[b.id] case final names?) 'vorgeschlagen bei ${names.join(', ')}'].join('\n'),
                    style: note,
                  ),
                ),
              for (final id in _gone)
                SwitchListTile(
                  key: ValueKey(id),
                  contentPadding: EdgeInsets.zero,
                  value: _picked.contains(id),
                  onChanged: (on) => _pick(id, on),
                  title: Text(id.toUpperCase(), style: type.bodyLarge),
                  subtitle: Text('Ist in dieser Version nicht dabei.', style: note),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

// schließt mit „Rückgängig“, wenn etwas eingetragen ist
class _PickSheet extends StatefulWidget {
  const _PickSheet({required this.db, required this.defs});

  final AppDb db;
  final List<DiagnosisDef> defs;

  @override
  State<_PickSheet> createState() => _PickSheetState();
}

class _PickSheetState extends State<_PickSheet> {
  final _own = TextEditingController();
  final _picked = <DiagnosisDef>{};
  var _busy = false;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _own.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final own = _own.text.trim();
    try {
      final undo = await widget.db.addDiagnoses([
        for (final d in widget.defs)
          if (_picked.contains(d))
            DiagnosesCompanion(key: Value(d.key), label: Value(d.label), suspected: const Value(false)),
        if (own.isNotEmpty) DiagnosesCompanion(label: Value(own), suspected: const Value(false)),
      ]);
      if (mounted) closeRoute(context, undo);
    } catch (e) {
      logCause('Diagnosen nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final any = _picked.isNotEmpty || _own.text.trim().isNotEmpty;
    return FormSheet(
      changed: any,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: any && !_busy ? _save : null,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text('Diagnosen', style: type.headlineSmall)),
        if (widget.defs.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text('Tipp alle an, die passen.', style: soft),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final d in widget.defs)
                FilterChip(
                  label: Text(d.label, softWrap: true, maxLines: 2),
                  selected: _picked.contains(d),
                  onSelected: (on) => setState(() => on ? _picked.add(d) : _picked.remove(d)),
                ),
            ],
          ),
        ],
        const Heading('Etwas anderes'),
        Semantics(
          label: 'Eigene Diagnose',
          child: TextField(
            controller: _own,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hint: SilentHint('Eigene Diagnose'), counterText: ''),
          ),
        ),
        const SizedBox(height: 12),
        Text('„Verdacht“ und ICD-Code trägst du ein, wenn du danach auf die Diagnose tippst.', style: soft),
      ],
    );
  }
}

// schließt mit true, wenn die Diagnose gelöscht ist
class _DiagnoseSheet extends StatefulWidget {
  const _DiagnoseSheet({required this.db, required this.row});

  final AppDb db;
  final Diagnose row;

  @override
  State<_DiagnoseSheet> createState() => _DiagnoseSheetState();
}

class _DiagnoseSheetState extends State<_DiagnoseSheet> {
  late final _label = TextEditingController(text: widget.row.label);
  late final _icd = TextEditingController(text: widget.row.icd);
  late var _suspected = widget.row.suspected;
  var _busy = false;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    for (final c in [_label, _icd]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _label.dispose();
    _icd.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.db.saveDiagnose(
        DiagnosesCompanion(
          id: Value(widget.row.id),
          label: Value(_label.text.trim()),
          icd: Value(_icd.text.trim()),
          suspected: Value(_suspected),
        ),
      );
      if (mounted) closeRoute(context);
    } catch (e) {
      logCause('Diagnose nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  Future<void> _delete() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.db.deleteDiagnose(widget.row.id);
      if (mounted) closeRoute(context, true);
    } catch (e) {
      logCause('Diagnose nicht gelöscht', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return FormSheet(
      changed: _label.text != widget.row.label || _icd.text != widget.row.icd || _suspected != widget.row.suspected,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _busy || _label.text.trim().isEmpty ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text('Diagnose', style: type.headlineSmall)),
        const Heading('Bezeichnung'),
        Semantics(
          label: 'Bezeichnung',
          child: TextField(
            controller: _label,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Höchstens 40 Zeichen', counterText: ''),
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _suspected,
          onChanged: (on) => setState(() => _suspected = on),
          title: Text('Verdacht', style: type.titleMedium),
        ),
        const Heading('ICD-Code', padding: EdgeInsets.only(top: 8, bottom: 8)),
        Semantics(
          label: 'ICD-Code',
          child: TextField(
            controller: _icd,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'z. B. F32.1, kann leer bleiben'),
          ),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : _delete,
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('Diagnose löschen'),
          ),
        ),
      ],
    );
  }
}
