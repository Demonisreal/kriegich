import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';
import 'hut.dart';

const switchNote = 'Angefangenes bleibt, wie es ist, wenn du wechselst.';
const hutNames = ['Alma', 'Lärchenhütte', 'Seeblick', 'Bergruh', 'Auszeit'];

Future<HutPart?> showParts(BuildContext context, HutStand hut) => showModalBottomSheet<HutPart>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _PartsSheet(hut),
);

class _PartsSheet extends StatelessWidget {
  const _PartsSheet(this.hut);

  final HutStand hut;

  String? _line(HutPart part) => hut.parts.contains(part)
      ? 'Schon da'
      : part == hut.building
      ? switch (hut.begun[part]) {
          null => 'Ist gerade dran',
          final stage => 'Ist gerade dran, ${stage.words}',
        }
      : switch (hut.begun[part]) {
          null => null,
          final stage => '${stage.words[0].toUpperCase()}${stage.words.substring(1)}',
        };

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Semantics(header: true, child: Text('Alle Teile', style: type.headlineSmall)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(switchNote, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
            ),
            for (final part in HutPart.values)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                minTileHeight: 60,
                leading: Symbol(part.sym, size: iconSize(context, 28), ink: p.ink, spark: apricot),
                title: Text(
                  part.label,
                  semanticsLabel: hut.parts.contains(part) || part == hut.building ? null : part.buildNow,
                  style: type.titleMedium,
                ),
                subtitle: switch (_line(part)) {
                  null => null,
                  final line => Text(line, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                },
                trailing: hut.parts.contains(part) ? Icon(Icons.check_rounded, color: p.ink) : null,
                onTap: hut.parts.contains(part) ? null : () => Navigator.pop(context, part),
              ),
          ],
        ),
      ),
    );
  }
}

Future<void> showHutName(BuildContext context, String? name, Future<void> Function(String? name) onName) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _NameSheet(name, onName),
    );

class _NameSheet extends StatefulWidget {
  const _NameSheet(this.name, this.onName);

  final String? name;
  final Future<void> Function(String? name) onName;

  @override
  State<_NameSheet> createState() => _NameSheetState();
}

class _NameSheetState extends State<_NameSheet> {
  late final _text = TextEditingController(text: widget.name);
  var _busy = false;
  var _failed = false;

  String? get _typed => switch (_text.text.trim()) {
    '' => null,
    final name => name,
  };

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.onName(_typed);
      if (mounted) closeRoute(context);
    } catch (e) {
      logCause('Name der Hütte nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _typed != widget.name,
    busy: _busy,
    failed: _failed,
    foot: FilledButton.icon(
      onPressed: _busy ? null : _save,
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      icon: Icon(Icons.check_rounded, size: iconSize(context)),
      label: const Text('Speichern'),
    ),
    children: [
      Semantics(header: true, child: Text('Name der Hütte', style: Theme.of(context).textTheme.headlineSmall)),
      const SizedBox(height: 16),
      FillChips(names: hutNames, text: _text),
      Semantics(
        label: 'Name der Hütte',
        child: TextField(
          controller: _text,
          maxLength: 24,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hintText: 'Eigener Name', counterText: ''),
        ),
      ),
    ],
  );
}
