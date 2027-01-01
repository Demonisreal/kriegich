import 'package:material_ui/material_ui.dart';

import '../../data/db.dart' show ClothRow;
import '../../theme.dart';
import '../shell/section_page.dart' show panelRadius;
import 'cut_outs.dart';
import 'outfit_picture.dart';
import 'wardrobe.dart';

enum ClothStep { wear, takeOff, washed, basket, change, combine, photo }

// meldet nur, was gewählt wurde, geschrieben wird auf der Seite
Future<ClothStep?> showCloth(
  BuildContext context, {
  required ClothRow cloth,
  required CutOuts cuts,
  required bool wornToday,
  required bool dirty,
  DateTime? lastWorn,
}) async {
  // vor vier Uhr früh zählt noch der Tag davor
  final worn = lastWorn == null ? null : wornText(lastWorn.toIso8601String().substring(0, 10), await cuts.db.today());
  if (!context.mounted) return null;
  return showModalBottomSheet<ClothStep>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _ClothSheet(cloth: cloth, cuts: cuts, wornToday: wornToday, dirty: dirty, worn: worn),
  );
}

class _ClothSheet extends StatelessWidget {
  const _ClothSheet({
    required this.cloth,
    required this.cuts,
    required this.wornToday,
    required this.dirty,
    required this.worn,
  });

  final ClothRow cloth;
  final CutOuts cuts;
  final bool wornToday;
  final bool dirty;
  final String? worn;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: p.inkSoft);
    final icon = iconSize(context);
    void choose(ClothStep step) => Navigator.pop(context, step);
    final (step, sym, word) = wornToday
        ? (ClothStep.takeOff, Icons.undo_rounded, 'Doch nicht an')
        : dirty
        ? (ClothStep.washed, Icons.check_rounded, 'Gewaschen')
        : (ClothStep.wear, Icons.check_rounded, 'Habe ich an');
    final about = [
      '${[partLabels[cloth.part]!, ?cloth.color, warmthLabels[cloth.warmth]!].join(', ')}.',
      if (dirty && !wornToday) 'Im Wäschekorb.',
      if (worn case final worn?) '${worn[0].toUpperCase()}${worn.substring(1)}.',
    ];
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 236,
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: p.chip, borderRadius: panelRadius),
              child: ClothPicture(cloth: cloth, cuts: cuts, big: true),
            ),
            const SizedBox(height: 14),
            Semantics(header: true, child: Text(cloth.name, style: type.headlineSmall)),
            const SizedBox(height: 2),
            Text(about.join(' '), style: soft),
            if (cloth.photo case final photo?)
              ListenableBuilder(
                listenable: cuts,
                builder: (_, _) => switch (cuts.line(photo)) {
                  final line? => Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(line, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                  ),
                  null => const SizedBox.shrink(),
                },
              ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => choose(step),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(sym, size: icon),
              label: Text(word),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!dirty)
                  OutlinedButton.icon(
                    onPressed: () => choose(ClothStep.basket),
                    icon: Icon(Icons.local_laundry_service_rounded, size: icon),
                    label: const Text('In die Wäsche'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => choose(ClothStep.change),
                  icon: Icon(Icons.edit_rounded, size: icon),
                  label: const Text('Ändern'),
                ),
                OutlinedButton.icon(
                  onPressed: () => choose(ClothStep.combine),
                  icon: Icon(Icons.swap_horiz_rounded, size: icon),
                  label: const Text('Kombinieren'),
                ),
                TextButton.icon(
                  onPressed: () => choose(ClothStep.photo),
                  icon: Icon(Icons.photo_camera_rounded, size: icon),
                  label: Text(cloth.photo == null ? 'Foto machen' : 'Neues Foto'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
