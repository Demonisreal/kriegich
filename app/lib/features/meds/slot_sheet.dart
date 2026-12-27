import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/med_plan.dart';
import '../../theme.dart';
import '../shell/section_page.dart' show Panel;
import '../tasks/labels.dart';
import 'med_editor_screen.dart' show pieceText;

const newDayTap = 'Inzwischen ist ein neuer Tag. Schau noch mal nach.';

// sind die Zahlen verschieden, darf eine vergessene Einnahme nicht still die spätere ersetzen
Future<int?> pickOpenSlot(
  BuildContext context, {
  required String name,
  required MedPlan open,
  required ValueListenable<bool> over,
}) => pickOne(
  context,
  title: 'Welche Einnahme?',
  about: name,
  rows: [for (final (slot, n) in open) (slot, slotTitle(slot), pieceText(n))],
  over: over,
);

// over schließt das Blatt, etwa wenn der Tag wechselt
Future<T?> pickOne<T>(
  BuildContext context, {
  required String title,
  required String about,
  required List<(T, String, String?)> rows,
  ValueListenable<bool>? over,
}) => showModalBottomSheet<T>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _PickSheet(title: title, about: about, rows: rows, over: over),
);

class _PickSheet<T> extends StatefulWidget {
  const _PickSheet({required this.title, required this.about, required this.rows, required this.over});

  final String title;
  final String about;
  final List<(T, String, String?)> rows;
  final ValueListenable<bool>? over;

  @override
  State<_PickSheet<T>> createState() => _PickSheetState<T>();
}

class _PickSheetState<T> extends State<_PickSheet<T>> {
  // das Blatt fährt unter den Finger, ein Doppeltipp träfe eine Zeile oder den Hintergrund
  var _settling = true;
  late final Timer _settled;
  var _done = false;

  @override
  void initState() {
    super.initState();
    _settled = Timer(const Duration(milliseconds: 400), () => setState(() => _settling = false));
    widget.over?.addListener(_close);
  }

  @override
  void dispose() {
    _settled.cancel();
    widget.over?.removeListener(_close);
    super.dispose();
  }

  void _close() {
    if (widget.over!.value) _leave();
  }

  void _leave([T? picked]) {
    if (_done) return;
    _done = true;
    Navigator.pop(context, picked);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return PopScope(
      canPop: !_settling,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text(widget.title, style: type.headlineSmall)),
            const SizedBox(height: 4),
            Text(widget.about, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
            const SizedBox(height: 12),
            for (final (choice, text, side) in widget.rows)
              MergeSemantics(
                child: Semantics(
                  button: true,
                  child: Panel(
                    onTap: () => _settling ? null : _leave(choice),
                    // bei großer Schrift rutscht die Zahl unter die Zeit
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 12,
                      children: [
                        Text(text, style: type.titleMedium),
                        if (side != null) Text(side, style: type.bodyLarge),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
