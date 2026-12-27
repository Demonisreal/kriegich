import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import 'target_screen.dart' show RefThumb;

typedef Thing = (WakeTarget, List<WakeRef>);

Widget? targetThumb(AppDb db, List<WakeRef> refs) =>
    refs.isEmpty ? null : RefThumb(File('${db.dir!.path}/${refs.first.thumbPath}'), size: 52);

Future<Thing?> chooseTarget(BuildContext context, AppDb db, List<Thing> targets) => showModalBottomSheet<Thing>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (sheet) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.paddingOf(sheet).bottom) + sideInset(sheet),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text('Welchen bearbeiten?', style: Theme.of(sheet).textTheme.headlineSmall)),
        const SizedBox(height: 12),
        for (final t in targets)
          TargetRow(name: t.$1.name, cover: targetThumb(db, t.$2), onTap: () => Navigator.pop(sheet, t)),
      ],
    ),
  ),
);

// steht dort, wo bei einem festen Gegenstand das Foto ist
class ShuffleCover extends StatelessWidget {
  const ShuffleCover({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: p.ground, borderRadius: coverRadius),
      child: Icon(Icons.shuffle_rounded, color: p.ink, size: size / 2),
    );
  }
}

class TargetRow extends StatelessWidget {
  const TargetRow({
    super.key,
    required this.name,
    this.hint,
    this.lines,
    required this.cover,
    this.picked,
    required this.onTap,
  });

  final String name;
  final String? hint;
  // so viele höchstens für den Namen, null: alle
  final int? lines;
  final Widget? cover;
  // null: nichts zum Auswählen, der Tipp öffnet den Gegenstand
  final bool? picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      button: picked == null ? true : null,
      inMutuallyExclusiveGroup: picked == null ? null : true,
      checked: picked,
      child: InkWell(
        onTap: onTap,
        borderRadius: coverRadius,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Row(
            children: [
              // bei großer Schrift geht der Platz an den Namen
              if (cover case final cover? when roomForSymbol(context)) ...[cover, const SizedBox(width: 14)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: lines,
                      overflow: lines == null ? null : TextOverflow.ellipsis,
                      style: type.titleMedium,
                    ),
                    if (hint case final hint?) Text(hint, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(
                switch (picked) {
                  null => Icons.edit_rounded,
                  true => Icons.check_circle_rounded,
                  false => Icons.circle_outlined,
                },
                color: picked == true ? p.ink : p.inkSoft,
                size: picked == null ? 20 : 26,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
