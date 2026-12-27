import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/fridge.dart' show neverFoods;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';
import 'fridge.dart';

// true, wenn sich etwas geändert hat
Future<bool> showNever(BuildContext context, AppDb db) async {
  final never = neverFoods(await db.prefs());
  if (!context.mounted) return false;
  final saved = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _NeverSheet(db, never),
  );
  return saved ?? false;
}

class _NeverSheet extends StatefulWidget {
  const _NeverSheet(this.db, this.never);

  final AppDb db;
  final List<String> never;

  @override
  State<_NeverSheet> createState() => _NeverSheetState();
}

class _NeverSheetState extends State<_NeverSheet> {
  late var _picked = widget.never;
  final _own = TextEditingController();
  var _busy = false;
  var _failed = false;

  List<String> get _all => withTyped(_picked, _own.text);

  bool get _changed => _all.join('\n') != widget.never.join('\n');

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
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.db.savePrefs(SettingsCompanion(foodNever: Value(jsonEncode(_all))));
      if (mounted) closeRoute(context, true);
    } catch (e) {
      logCause('Nie-Liste nicht gespeichert', e);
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
    final soft = Palette.of(context).inkSoft;
    return FormSheet(
      changed: _changed,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _busy ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text(neverHeading, style: type.headlineSmall)),
        const SizedBox(height: 6),
        WordPicks(
          label: 'Was du nie isst',
          names: neverIdeas,
          picked: _picked,
          text: _own,
          onPick: (word, on) => setState(() => _picked = toggled(_picked, word, on)),
        ),
        const SizedBox(height: 16),
        Text(neverNoCheck, style: type.bodyMedium!.copyWith(color: soft)),
      ],
    );
  }
}
