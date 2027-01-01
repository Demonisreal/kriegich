import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../shell/ask_line.dart';
import '../shell/camera_screen.dart';
import '../shell/section_page.dart';
import 'cut_outs.dart';
import 'matches.dart';
import 'outfit_picture.dart';
import 'wardrobe.dart';

// geschrieben wird auf der Seite, erst wenn das Blatt zu ist
enum OutfitStep { wear, change, refuse, keep }

Future<OutfitStep?> showOutfit(
  BuildContext context, {
  required AppDb db,
  required PhotoKit kit,
  required CutOuts cuts,
  required AskAi? ai,
  required List<ClothRow> clothes,
  required List<String> hints,
  required int occasion,
  required MatchRow? match,
  required Told told,
  required Future<void> Function(Verdict verdict, MatchRow? match) onJudged,
}) => showModalBottomSheet<OutfitStep>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  // der eigene Griff lässt sich festhalten, solange Claude gefragt ist
  showDragHandle: false,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _OutfitSheet(
    db: db,
    kit: kit,
    cuts: cuts,
    ai: ai,
    clothes: clothes,
    hints: hints,
    occasion: occasion,
    match: match,
    told: told,
    onJudged: onJudged,
  ),
);

class _OutfitSheet extends StatefulWidget {
  const _OutfitSheet({
    required this.db,
    required this.kit,
    required this.cuts,
    required this.ai,
    required this.clothes,
    required this.hints,
    required this.occasion,
    required this.match,
    required this.told,
    required this.onJudged,
  });

  final AppDb db;
  final PhotoKit kit;
  final CutOuts cuts;
  final AskAi? ai;
  final List<ClothRow> clothes;
  // was fehlt, der Satz fürs Büro, der Schirm
  final List<String> hints;
  final int occasion;
  final MatchRow? match;
  final Told told;
  final Future<void> Function(Verdict verdict, MatchRow? match) onJudged;

  @override
  State<_OutfitSheet> createState() => _OutfitSheetState();
}

class _OutfitSheetState extends State<_OutfitSheet> {
  bool _asking = false;

  void _close([OutfitStep? step]) => closeRoute(context, step);

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final icon = iconSize(context);
    final clothes = widget.clothes;
    final judged = Judged(
      clothes,
      match: widget.match,
      told: widget.told.of(clothes.map((c) => c.id), widget.occasion),
    );
    final note = judged.note;
    final sheet = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Grip(onClose: _asking ? null : _close),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: p.chip, borderRadius: panelRadius),
                  child: OutfitFigure(clothes: clothes, cuts: widget.cuts, width: 168),
                ),
                const SizedBox(height: 14),
                if (note != null) ...[note, const SizedBox(height: 6)],
                Text(
                  listed([for (final c in clothes) c.name]),
                  style: type.bodyLarge!.copyWith(color: note == null ? null : p.inkSoft),
                ),
                for (final hint in widget.hints)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(hint, style: type.bodyLarge),
                  ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _asking ? null : () => _close(OutfitStep.wear),
                      icon: Icon(Icons.check_rounded, size: icon),
                      label: const Text('Habe ich an'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _asking ? null : () => _close(OutfitStep.change),
                      icon: Icon(Icons.swap_horiz_rounded, size: icon),
                      label: const Text('Tauschen'),
                    ),
                    if (judged.canKeep)
                      OutlinedButton.icon(
                        onPressed: () => _close(OutfitStep.keep),
                        icon: Icon(Icons.bookmark_add_outlined, size: icon),
                        label: const Text('Behalten', semanticsLabel: 'Dieses Outfit behalten'),
                      ),
                  ],
                ),
                if (widget.ai case final ai? when judged.canAsk)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: CheckLine(
                      db: widget.db,
                      kit: widget.kit,
                      ai: ai,
                      pieces: clothes,
                      occasion: widget.occasion,
                      onAsking: (on) {
                        if (mounted) setState(() => _asking = on);
                      },
                      onFound: (verdict) async {
                        await widget.onJudged(verdict, widget.match);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                if (judged.canRefuse)
                  Transform.translate(
                    offset: const Offset(-12, 4),
                    child: TextButton.icon(
                      onPressed: _asking ? null : () => _close(OutfitStep.refuse),
                      icon: Icon(Icons.block_rounded, size: icon),
                      label: const Text('Passt nicht', semanticsLabel: 'Dieses Outfit passt nicht'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
    return PopScope(
      canPop: !_asking,
      child: SafeArea(
        // das Wegwischen fragt PopScope nicht
        child: GestureDetector(onVerticalDragUpdate: _asking ? (_) {} : null, child: sheet),
      ),
    );
  }
}

class _Grip extends StatelessWidget {
  const _Grip({required this.onClose});

  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    enabled: onClose != null,
    label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    onTap: onClose,
    child: SizedBox(
      height: kMinInteractiveDimension,
      child: Center(
        child: Container(
          width: 32,
          height: 4,
          decoration: BoxDecoration(color: Palette.of(context).ring, borderRadius: BorderRadius.circular(2)),
        ),
      ),
    ),
  );
}
