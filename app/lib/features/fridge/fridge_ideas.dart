import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/ai_told.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/food.dart' show Effort, ingredientLine, nameKey;
import '../../src/rust/api/fridge.dart' show FoodOnly, FridgeIdea, rawMeat;
import '../../src/rust/api/shop.dart' show Aisle;
import '../../sync/account.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import '../food/food.dart';
import '../history/form_sheet.dart';
import '../shell/ai_notice.dart';
import '../shell/suggestions.dart';
import 'fridge.dart' show cookThrough;

const _rest = 'Deine Gerichte gehen trotzdem.';
const noIdea = 'Daraus ist nichts Brauchbares geworden. Deine Gerichte bleiben stehen.';

const _sent = [
  'An Claude gehen nur die Namen der Sachen, die da sind, was davon zuerst weg soll, was du nie essen willst und '
      'wie viel Aufwand es sein darf. Kein Foto, kein Kaufdatum, nichts über dich.',
  'Dein Server speichert davon nichts. Anthropic kann es laut eigener Angabe bis zu 30 Tage behalten.',
];

// foods und never sind schon sortiert in das, was rausgeht, und das, was hierbleibt; over passte nicht mehr dazu
typedef IdeasAsk = ({FoodOnly foods, List<String> over, Set<String> first, FoodOnly never, Effort effort});

// das Handy zählt nach, was fehlt; was Claude nur unter missing nennt, gehört auch dazu
DishIdeaEntry ideaEntry(FridgeIdea idea, FoodIdeas ideas) => (
  name: idea.name,
  effort: idea.effort,
  servings: 1,
  ingredients: [
    ...idea.ingredients,
    for (final name in idea.missing)
      // auch „1 Bund Schnittlauch“ nennt Schnittlauch
      if (!idea.ingredients.any((line) => ' ${nameKey(name: line)} '.contains(' ${nameKey(name: name)} '))) name,
  ],
  steps: [...idea.steps, if (_heats(idea, ideas)) cookThrough].join('\n'),
);

final _egg = RegExp(r'^(eier.*|.*eier|eigelb|eiwei(ß|ss)|eidotter|eischnee|.*ei)$');

// im Zweifel ja; „Brei“ bekommt den Satz dann auch
bool _heats(FridgeIdea idea, FoodIdeas ideas) =>
    [
      idea.name,
      ...idea.uses,
      ...idea.missing,
      for (final line in idea.ingredients) ingredientLine(line: line).name,
    ].any((name) {
      final aisle = ideas.aisleNamed(name);
      return aisle == Aisle.meat ||
          rawMeat(name: name, aisle: aisle) != null ||
          name.toLowerCase().split(RegExp('[^a-zäöüß]+')).any(_egg.hasMatch);
    });

// null heißt: zugemacht, nichts gefragt oder nichts bekommen; fits prüft jede Idee noch einmal
Future<List<FridgeIdea>?> askIdeas(
  BuildContext context,
  AppDb db,
  Account account,
  IdeasAsk ask, {
  required bool Function(FridgeIdea idea) fits,
}) async {
  if (!await db.told(AiTold.dishes)) {
    if (!context.mounted || await showSent(context, _sent) == null) return null;
    await db.noteTold(AiTold.dishes);
  }
  if (!context.mounted) return null;
  return showModalBottomSheet<List<FridgeIdea>>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => IdeasSheet(account: account, ask: ask, fits: fits),
  );
}

class IdeasSheet extends StatefulWidget {
  const IdeasSheet({super.key, required this.account, required this.ask, required this.fits});

  final Account account;
  final IdeasAsk ask;
  final bool Function(FridgeIdea idea) fits;

  @override
  State<IdeasSheet> createState() => _IdeasSheetState();
}

class _IdeasSheetState extends State<IdeasSheet> {
  late final _foods = {...widget.ask.foods.send};
  late final _never = {...widget.ask.never.send};
  final _top = GlobalKey();
  // solange der Server gefragt ist; complete() bricht ab
  Completer<void>? _asking;
  String? _hint;

  @override
  void dispose() {
    _asking?.complete();
    super.dispose();
  }

  void _say(String hint) {
    setState(() {
      _asking = null;
      _hint = hint;
    });
    unawaited(leadTo(_top));
  }

  Future<void> _send() async {
    if (_asking != null) return;
    final asking = Completer<void>();
    setState(() {
      _asking = asking;
      _hint = null;
    });
    final DishesResp got;
    try {
      got = await widget.account.dishes(
        DishesReq(
          foods: [..._foods],
          first: [
            for (final name in _foods)
              if (widget.ask.first.contains(name)) name,
          ],
          never: [..._never],
          effort: widget.ask.effort,
        ),
        stop: asking.future,
      );
    } catch (e) {
      if (!mounted || !identical(asking, _asking)) return;
      logCause('Keine Ideen bekommen', e);
      return _say(switch (e) {
        ApiError(code: 'ai_unreadable') => noIdea,
        ApiError(code: 'ai_off') => 'Die KI ist auf deinem Server aus. $_rest',
        ApiError(code: 'bad_request') => 'Mit diesen Angaben kommt dein Server nicht zurecht. $_rest',
        _ => aiHint(e, unreadable: noIdea, rest: _rest),
      });
    }
    if (!mounted || !identical(asking, _asking)) return;
    final fitting = got.dishes.where(widget.fits).toList();
    if (fitting.isEmpty) return _say(noIdea);
    closeRoute(context, fitting);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final (:foods, :over, :first, :never, :effort) = widget.ask;
    final urgent = [
      for (final name in foods.send)
        if (_foods.contains(name) && first.contains(name)) name,
    ];
    final none = foods.send.isEmpty;
    final kept = [...foods.kept, ...never.kept];
    final soft = type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);
    return FormSheet(
      foot: none ? const SizedBox.shrink() : _foot(type),
      children: [
        Semantics(
          key: _top,
          header: true,
          child: Text('Das geht raus', style: type.headlineSmall),
        ),
        const SizedBox(height: 6),
        if (_hint case final hint?)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(liveRegion: true, child: Text(hint, style: type.titleMedium)),
          ),
        if (none)
          Text('Hier ist nichts dabei, was ich sicher als Lebensmittel kenne.', style: type.bodyLarge)
        else ...[
          Text('Nur das geht an Claude. Tipp an, was hierbleiben soll.', style: type.bodyLarge),
          _part('Das ist da'),
          _chips(foods.send, _foods),
          if (urgent.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Zuerst weg: ${urgent.join(', ')}', style: type.bodyMedium),
          ],
          if (never.send.isNotEmpty) ...[_part('Das willst du nie essen'), _chips(never.send, _never)],
          _part('Aufwand'),
          Text(
            effort == Effort.none ? effortLabels[effort]! : 'Höchstens: ${effortLabels[effort]}',
            style: type.bodyLarge,
          ),
        ],
        if (kept.isNotEmpty || over.isNotEmpty) _part('Das bleibt hier'),
        if (over.isNotEmpty) ...[
          Text(over.join(', '), style: type.bodyLarge),
          const SizedBox(height: 4),
          Text(overText(over.length, most: foods.send.length), style: soft),
        ],
        if (kept.isNotEmpty) ...[
          if (over.isNotEmpty) const SizedBox(height: 12),
          Text(kept.join(', '), style: type.bodyLarge),
          const SizedBox(height: 4),
          Text(keptText(kept.length), style: soft),
        ],
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _part(String heading) =>
      Semantics(container: true, child: Heading(heading, padding: const EdgeInsets.only(top: 16, bottom: 6)));

  Widget _chips(List<String> names, Set<String> going) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final name in names)
        PickChip(
          name,
          mark: going.contains(name) ? Icons.check_rounded : null,
          spoken: '$name, ${going.contains(name) ? 'geht raus' : 'bleibt hier'}',
          selected: going.contains(name),
          // während der Frage ist es schon unterwegs
          onSelected: (on) {
            if (_asking == null) setState(() => on ? going.add(name) : going.remove(name));
          },
        ),
    ],
  );

  Widget _foot(TextTheme type) {
    const wide = Size.fromHeight(52);
    final icon = iconSize(context);
    if (_asking == null) {
      return FilledButton.icon(
        onPressed: _foods.isEmpty ? null : _send,
        style: FilledButton.styleFrom(minimumSize: wide),
        icon: Icon(_hint == null ? Icons.arrow_forward_rounded : Icons.refresh_rounded, size: icon),
        label: Text(_hint == null ? 'So abschicken' : 'Noch mal versuchen'),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: Text('Ich suche etwas Passendes. Das dauert etwa 10 Sekunden.', style: type.bodyLarge),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          // dispose bricht die Anfrage ab
          onPressed: () => closeRoute(context),
          style: OutlinedButton.styleFrom(minimumSize: wide),
          icon: Icon(Icons.close_rounded, size: icon),
          label: const Text('Abbrechen'),
        ),
      ],
    );
  }
}

String keptText(int count) => count == 1
    ? 'Eine Sache bleibt hier, weil ich sie nicht sicher als Lebensmittel kenne.'
    : '$count Sachen bleiben hier, weil ich sie nicht sicher als Lebensmittel kenne.';

String overText(int count, {required int most}) =>
    '${count == 1 ? 'Eine Sache bleibt' : '$count Sachen bleiben'} hier, mehr als $most gehen nicht auf einmal.';
