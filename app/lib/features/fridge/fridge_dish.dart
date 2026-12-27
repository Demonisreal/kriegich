import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../src/rust/api/fridge.dart';
import '../../theme.dart';
import '../food/food.dart';
import 'fridge.dart';

// eigenes Gericht, Vorlage oder Idee von Claude; dish und idea nie zugleich
class FridgeFit {
  const FridgeFit(this.fit, {this.dish, this.idea, this.claude = false, required this.thawing});

  final FridgeDish fit;
  final Dish? dish;
  final DishIdeaEntry? idea;
  final bool claude;
  // was im Gefrierfach liegt und roh ist, dafür gibt es statt der Zeile einen Satz
  final Set<String> thawing;

  String get id => fit.dishId;
  String get name => dish?.name ?? idea!.name;
  Effort get effort => dish?.effort ?? idea!.effort;
}

// schon für heute geplant; made ist das Gericht, das dafür aus der Vorlage entstand
typedef Picked = ({int at, FridgeFit fit, PlanDay row, String? made, bool asked});

class FridgeDishRow extends StatelessWidget {
  const FridgeDishRow({
    super.key,
    required this.fit,
    required this.day,
    this.kcal,
    this.picked,
    this.kept = false,
    required this.onOpen,
    required this.onPick,
    required this.onUndo,
    required this.onList,
    required this.onNoList,
    this.onKeep,
  });

  final FridgeFit fit;
  final String day;
  final String? kcal;
  final Picked? picked;
  // eine Idee, die schon unter „Alle Gerichte“ steht
  final bool kept;
  final VoidCallback onOpen;
  final VoidCallback onPick;
  final VoidCallback onUndo;
  final VoidCallback onList;
  final VoidCallback onNoList;
  final VoidCallback? onKeep;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final FridgeDish(:first, :missing, :thaw, :raw, :lastDay) = fit.fit;
    final cold = thaw.where((name) => !fit.thawing.contains(name));
    final used = first.isEmpty ? null : 'Damit wird weg: ${first.join(', ')}';
    final about = [
      effortLabels[fit.effort]!,
      ?lastEaten(lastDay, day),
      if (fit.idea != null) fit.claude ? fromClaude : fromTemplates,
      ?kcal,
    ];
    final thawing = cold.isEmpty ? null : 'Muss noch auftauen: ${cold.join(', ')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          label: [fit.name, ?used, missingText(missing), ?thawing, ...about].join('. '),
          excludeSemantics: true,
          onTap: onOpen,
          child: InkWell(
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(fit.name, style: type.titleMedium),
                        const SizedBox(height: 2),
                        Text(about.join(' · '), style: type.bodySmall!.copyWith(color: p.inkSoft)),
                        const SizedBox(height: 6),
                        for (final line in [?used, missingText(missing), ?thawing]) Text(line, style: type.bodyMedium),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: p.inkSoft),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final sentence in [
                for (final part in raw) rawText(part.name, part.raw),
                for (final name in thaw)
                  if (fit.thawing.contains(name)) thawText(name),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(sentence, style: type.bodyMedium),
                ),
              if (picked case final picked?)
                ..._after(context, picked, missing)
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: onPick,
                      icon: Icon(Icons.check_rounded, size: iconSize(context)),
                      label: Text('Das mache ich', semanticsLabel: '${fit.name}: Das mache ich'),
                    ),
                    if (onKeep case final keep? when !kept)
                      TextButton.icon(
                        onPressed: keep,
                        // bricht der Knopf um, fluchtet er mit dem Text darüber
                        style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                        icon: Icon(Icons.add_rounded, size: iconSize(context)),
                        label: Text('Zu meinen Gerichten', semanticsLabel: '${fit.name} zu meinen Gerichten'),
                      ),
                  ],
                ),
              if (kept)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text('Steht bei deinen Gerichten.', style: type.bodyMedium),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _after(BuildContext context, Picked picked, List<String> missing) {
    final type = Theme.of(context).textTheme;
    final soft = TextButton.styleFrom(foregroundColor: Palette.of(context).inkSoft);
    // Textknopf fluchtet mit dem Satz darüber
    Widget row(List<Widget> buttons) => Transform.translate(
      offset: const Offset(-12, 0),
      child: Wrap(children: buttons),
    );
    return [
      Semantics(liveRegion: true, child: Text('Steht heute auf dem Plan.', style: type.titleMedium)),
      row([
        TextButton.icon(
          onPressed: onUndo,
          icon: Icon(Icons.undo_rounded, size: iconSize(context)),
          label: Text('Rückgängig', semanticsLabel: '${fit.name} vom Plan nehmen'),
        ),
      ]),
      if (missing.isNotEmpty && !picked.asked) ...[
        Text(listAsk(missing), style: type.bodyMedium),
        row([
          TextButton.icon(
            onPressed: onList,
            icon: Icon(Icons.add_rounded, size: iconSize(context)),
            label: const Text('Auf die Liste'),
          ),
          TextButton.icon(
            onPressed: onNoList,
            style: soft,
            icon: Icon(Icons.close_rounded, size: iconSize(context)),
            label: const Text('Nein danke'),
          ),
        ]),
      ],
    ];
  }
}

Future<void> showTemplate(BuildContext context, DishIdeaEntry idea, {bool claude = false}) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _TemplateSheet(idea, claude: claude),
    );

class _TemplateSheet extends StatelessWidget {
  const _TemplateSheet(this.idea, {required this.claude});

  final DishIdeaEntry idea;
  final bool claude;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    final steps = cookSteps(steps: idea.steps);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text(idea.name, style: type.headlineSmall)),
            const SizedBox(height: 4),
            Text(
              '${claude ? fromClaude : fromTemplates}, ${portions(idea.servings.toDouble())}',
              style: type.bodyMedium!.copyWith(color: soft),
            ),
            const SizedBox(height: 16),
            Semantics(header: true, child: Text('Zutaten', style: type.titleMedium)),
            const SizedBox(height: 4),
            for (final line in idea.ingredients) Text(line, style: type.bodyLarge),
            if (steps.isNotEmpty) ...[
              const SizedBox(height: 16),
              Semantics(header: true, child: Text('Schritte', style: type.titleMedium)),
              const SizedBox(height: 4),
              for (final CookStep(:number, :text) in steps)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(number == null ? text : '$number. $text', style: type.bodyLarge),
                ),
            ],
            // sonst steht der Satz schon als letzter Schritt da
            if (claude && !idea.steps.endsWith(cookThrough)) ...[
              const SizedBox(height: 12),
              Text(cookThrough, style: type.titleMedium),
            ],
          ],
        ),
      ),
    );
  }
}
