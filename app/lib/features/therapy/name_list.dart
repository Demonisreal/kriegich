import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';

// Namen in fester Reihenfolge, Griff links zum Ziehen, rechts ein Knopf; TalkBack verschiebt über die Aktionen der Zeile
class NameList extends StatelessWidget {
  const NameList({
    super.key,
    required this.names,
    required this.onOrder,
    required this.icon,
    required this.tip,
    required this.onButton,
    this.word,
  });

  final List<({String id, String name})> names;
  // alle IDs in der neuen Reihenfolge
  final ValueChanged<List<String>> onOrder;
  final IconData icon;
  final String Function(String name) tip;
  final ValueChanged<String> onButton;
  // steht neben dem Symbol, tip liest dann nur TalkBack
  final String? word;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // bei großer Schrift braucht „Selbstverletzung“ die ganze Breite
    final stacked = MediaQuery.textScalerOf(context).scale(10) >= 15;
    return ReorderableListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      proxyDecorator: (child, _, _) => Material(color: p.chip, borderRadius: cardRadius, child: child),
      onReorderItem: (from, to) {
        final ids = [for (final n in names) n.id];
        onOrder(ids..insert(to, ids.removeAt(from)));
      },
      children: [for (final (i, (:id, :name)) in names.indexed) _row(context, id, name, i, stacked: stacked)],
    );
  }

  Widget _row(BuildContext context, String id, String name, int i, {required bool stacked}) {
    final p = Palette.of(context);
    final handle = ReorderableDragStartListener(
      index: i,
      child: ExcludeSemantics(
        child: SizedBox.square(dimension: 48, child: Icon(Icons.drag_handle_rounded, color: p.inkSoft)),
      ),
    );
    final text = Text(name, style: Theme.of(context).textTheme.bodyLarge);
    final button = switch (word) {
      null => IconButton(
        onPressed: () => onButton(id),
        tooltip: tip(name),
        icon: Icon(icon, color: p.inkSoft, size: 20),
      ),
      final word => TextButton.icon(
        onPressed: () => onButton(id),
        icon: Icon(icon, size: iconSize(context)),
        label: Text(word, semanticsLabel: tip(name)),
      ),
    };
    return Padding(
      key: ValueKey(id),
      padding: EdgeInsets.only(top: 2, bottom: stacked ? 16 : 2),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                text,
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [handle, button]),
              ],
            )
          : Row(
              children: [
                handle,
                const SizedBox(width: 4),
                Expanded(child: text),
                button,
              ],
            ),
    );
  }
}

// Chip mit Plus, nach dem Tipp Vorschläge, Feld und „Anlegen“
class AddName extends StatefulWidget {
  const AddName({
    super.key,
    required this.what,
    required this.spoken,
    required this.hint,
    required this.ideas,
    required this.have,
    required this.onAdd,
    this.onOwn,
    this.extra,
    this.text,
    this.close = 'Fertig',
    this.maxLength = 40,
    this.showCursor = true,
  });

  final String what;
  final String spoken;
  final String hint;
  final List<String> ideas;
  final Iterable<String> have;
  final FutureOr<void> Function(String name) onAdd;
  // für selbst Getipptes, sonst auch onAdd
  final FutureOr<void> Function(String name)? onOwn;
  // gehört zum eigenen Namen und steht erst da, wenn etwas getippt ist
  final Widget? extra;
  // damit eine Seite mit eigenem Speicherknopf Getipptes mitnehmen kann
  final TextEditingController? text;
  final String close;
  // ganze Sätze brechen im Feld um, statt seitlich wegzulaufen
  final int maxLength;
  final bool showCursor;

  @override
  State<AddName> createState() => _AddNameState();
}

class _AddNameState extends State<AddName> with AutomaticKeepAliveClientMixin {
  late final _name = widget.text ?? TextEditingController();
  var _open = false;
  var _busy = false;

  bool get _typed => _name.text.trim().isNotEmpty;

  // die Listen bauen ab, was aus dem Bild scrollt, und der Name wäre weg
  @override
  bool get wantKeepAlive => _typed;

  @override
  void initState() {
    super.initState();
    _name.addListener(_onText);
  }

  @override
  void dispose() {
    _name.removeListener(_onText);
    if (widget.text == null) _name.dispose();
    super.dispose();
  }

  void _onText() {
    setState(() {});
    updateKeepAlive();
  }

  // erst leeren, wenn es wirklich gespeichert ist
  Future<void> _add() async {
    final name = _name.text.trim();
    if (name.isEmpty || _busy) return;
    _busy = true;
    try {
      await (widget.onOwn ?? widget.onAdd)(name);
    } catch (_) {
      if (mounted) snack(context, notSaved);
      return;
    } finally {
      _busy = false;
    }
    if (!mounted) return;
    _name.clear();
    setState(() => _open = false);
  }

  Future<void> _leave() async {
    // die Seite oder ein zweites Feld fragt schon
    if (!ModalRoute.of(context)!.isCurrent) return;
    if (await askDiscard(context) && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!_open) {
      return Align(
        alignment: Alignment.centerLeft,
        child: MarkedChip(
          Icons.add_rounded,
          widget.what,
          spoken: widget.spoken,
          onPressed: () => setState(() => _open = true),
        ),
      );
    }
    return PopScope(
      canPop: !_typed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) _leave();
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AddChips(names: widget.ideas, have: widget.have, onAdd: widget.onAdd),
          const SizedBox(height: 12),
          Semantics(
            container: true,
            label: widget.spoken,
            child: TextField(
              controller: _name,
              showCursor: widget.showCursor,
              enableIMEPersonalizedLearning: false,
              maxLength: widget.maxLength,
              maxLines: widget.maxLength > 40 ? null : 1,
              keyboardType: TextInputType.text,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(hintText: widget.hint, counterText: ''),
              onSubmitted: (_) => _add(),
            ),
          ),
          if (widget.extra case final extra? when _typed)
            Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: extra),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _typed ? _add : null,
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Anlegen'),
              ),
              TextButton.icon(
                onPressed: () => _typed ? _add() : setState(() => _open = false),
                icon: Icon(Icons.check_rounded, size: iconSize(context)),
                label: Text(widget.close),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
