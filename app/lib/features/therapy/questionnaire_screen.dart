import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/questionnaire.dart';
import '../../theme.dart';
import '../help/hotlines.dart';
import 'questionnaires.dart';

const safetyLead = 'Danke für deine Antwort. Hier ist Hilfe, falls du sie jetzt brauchst.';

typedef SafetyCheck = bool Function(String json, String itemId, int value, int shownMax);

bool _askRust(String json, String itemId, int value, int shownMax) =>
    questionnaireSafety(json: json, itemId: itemId, value: value, shownMax: shownMax);

Future<void> openQuestionnaire(BuildContext context, AppDb db, Bogen bogen) async {
  final saved = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => QuestionnaireScreen(db: db, bogen: bogen),
    ),
  );
  if (saved == true && context.mounted) snack(context, 'Gespeichert.');
}

// eine Frage je Seite; bis „Fertig“ nur im Speicher, außer nach einem Treffer der Sicherheitsfrage
class QuestionnaireScreen extends StatefulWidget {
  const QuestionnaireScreen({super.key, required this.db, required this.bogen, this.safety = _askRust, this.save});

  final AppDb db;
  final Bogen bogen;
  final SafetyCheck safety;
  final Future<void> Function(QuestionnaireAnswersCompanion)? save;

  @override
  State<QuestionnaireScreen> createState() => _QuestionnaireScreenState();
}

class _QuestionnaireScreenState extends State<QuestionnaireScreen> {
  final _id = newId();
  final _answers = <String, int>{};
  // null ist die Seite mit der Einleitung
  int? _at;
  // höchster Wert, zu dem die Hilfe-Seite schon kam
  var _shownMax = 0;
  var _helping = false;
  var _busy = false;
  Timer? _next;
  // läuft nach jedem Seitenwechsel; ein Doppeltipp träfe sonst die neue Frage
  Timer? _lock;

  Bogen get bogen => widget.bogen;

  @override
  void dispose() {
    _next?.cancel();
    _lock?.cancel();
    super.dispose();
  }

  bool _hit(String item, int value) {
    try {
      return widget.safety(bogen.json, item, value, _shownMax);
    } catch (_) {
      // ein Fehler darf die Hilfe nie verhindern
      return bogen.safety.contains(item) && value > _shownMax;
    }
  }

  void _pick(String item, int value) {
    // sonst schriebe _keep nach „Fertig“ noch complete false
    if (_busy || (_lock?.isActive ?? false)) return;
    final hit = _hit(item, value);
    _next?.cancel();
    setState(() {
      _answers[item] = value;
      if (hit) _shownMax = value;
    });
    if (hit) {
      unawaited(_help());
    } else if (!_helping) {
      // kurz stehen lassen, damit die Wahl zu sehen ist
      _next = Timer(const Duration(milliseconds: 200), _forward);
    }
    if (_shownMax > 0) unawaited(_keep());
  }

  void _show(int at) {
    _next?.cancel();
    _lock?.cancel();
    _lock = Timer(const Duration(milliseconds: 300), () {});
    setState(() => _at = at);
  }

  void _forward() {
    if (mounted && _at! < bogen.items.length - 1) _show(_at! + 1);
  }

  Future<void> _help() async {
    if (_helping) return;
    _helping = true;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (page) => HotlinesPage(lead: safetyLead, onContinue: () => Navigator.pop(page), db: widget.db),
      ),
    );
    _helping = false;
    _forward();
  }

  Future<void> _save({required bool complete}) => (widget.save ?? widget.db.saveAnswers)(
    QuestionnaireAnswersCompanion(
      id: Value(_id),
      bogenId: Value(bogen.id),
      version: Value(bogen.version),
      answers: Value(jsonEncode({for (final i in bogen.items) i.id: _answers[i.id]})),
      complete: Value(complete),
      safetyMax: Value(_shownMax == 0 ? null : _shownMax),
    ),
  );

  // scheitert das, versucht es der nächste Tipp oder „Fertig“ noch mal
  Future<void> _keep() async {
    try {
      await _save(complete: false);
    } catch (e) {
      logCause('Fragebogen ${bogen.id} nicht gesichert', e);
    }
  }

  Future<void> _finish() async {
    _next?.cancel();
    setState(() => _busy = true);
    try {
      await _save(complete: true);
      if (mounted) closeRoute(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, 'Das hat nicht geklappt. Versuch es noch mal.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final at = _at;
    final wide = FilledButton.styleFrom(minimumSize: const Size.fromHeight(52));
    final last = at == bogen.items.length - 1;
    final ready = bogen.items.every((i) => !i.scored || _answers.containsKey(i.id));

    return Scaffold(
      appBar: AppBar(title: Text(bogen.name)),
      body: at == null
          ? _Intro(bogen: bogen)
          : _Question(
              // neue Frage, neue Liste: sonst bliebe sie nach einer langen Frage unten stehen
              key: ValueKey(at),
              bogen: bogen,
              at: at,
              picked: _answers[bogen.items[at].id],
              onPick: (value) => _pick(bogen.items[at].id, value),
            ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.only(bottom: 10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0) + sideInset(context),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (at == null)
                FilledButton.icon(
                  onPressed: () => _show(0),
                  style: wide,
                  icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
                  label: const Text('Anfangen'),
                ),
              if (last)
                FilledButton.icon(
                  onPressed: ready && !_busy ? _finish : null,
                  style: wide,
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: const Text('Fertig'),
                ),
              if (at != null && at > 0)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Transform.translate(
                    offset: const Offset(-12, 0),
                    child: TextButton.icon(
                      onPressed: () => _show(at - 1),
                      icon: Icon(Icons.arrow_back_rounded, size: iconSize(context)),
                      label: const Text('Zurück', semanticsLabel: 'Vorige Frage'),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Intro extends StatelessWidget {
  const _Intro({required this.bogen});

  final Bogen bogen;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24) + sideInset(context),
      children: [
        Text(bogen.about, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
        if (bogen.intro.isNotEmpty) ...[const SizedBox(height: 16), Text(bogen.intro, style: type.bodyLarge)],
        const SizedBox(height: 28),
        Text(bogen.source, style: type.bodySmall!.copyWith(color: p.inkSoft)),
      ],
    );
  }
}

class _Question extends StatelessWidget {
  const _Question({super.key, required this.bogen, required this.at, required this.picked, required this.onPick});

  final Bogen bogen;
  final int at;
  final int? picked;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24) + sideInset(context),
      children: [
        // TalkBack sagt die neue Frage an, der Fokus stand noch auf der alten Antwort
        Semantics(
          liveRegion: true,
          container: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  for (var i = 0; i < bogen.items.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    Expanded(
                      child: Container(
                        height: 6,
                        decoration: BoxDecoration(
                          color: i <= at ? Palette.of(context).ink : Palette.of(context).chip,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '${at + 1} von ${bogen.items.length}',
                semanticsLabel: 'Frage ${at + 1} von ${bogen.items.length}',
                style: type.labelMedium!.copyWith(color: soft),
              ),
              const SizedBox(height: 12),
              if (bogen.timeframe.isNotEmpty) ...[
                Text(bogen.timeframe, style: type.bodyLarge!.copyWith(color: soft)),
                const SizedBox(height: 4),
              ],
              Text(bogen.items[at].text, style: type.headlineSmall),
            ],
          ),
        ),
        const SizedBox(height: 24),
        for (final o in bogen.options)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _Option(text: o.text, picked: picked == o.value, onTap: () => onPick(o.value)),
          ),
      ],
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({required this.text, required this.picked, required this.onTap});

  final String text;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: picked,
      child: Material(
        color: picked ? p.pill : p.chip,
        shape: const RoundedRectangleBorder(borderRadius: cardRadius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Align(
                alignment: Alignment.centerLeft,
                heightFactor: 1,
                child: Text(
                  text,
                  style: Theme.of(context).textTheme.labelLarge!.copyWith(color: picked ? p.onPill : p.ink),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
