import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart' show Calendars;
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/ideas.dart';
import '../../src/rust/api/ideas.dart';
import '../../src/rust/api/outing.dart' show SpotWish;
import '../../symbols.dart';
import '../../theme.dart';
import '../../weather/weather.dart';
import '../outing/outing_screen.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../today/today.dart';
import '../today/track.dart';
import 'all_ideas_screen.dart';
import 'idea_sheets.dart';
import 'ideas.dart';

const _atOnce = 3;
const _faces = {
  3: Icons.sentiment_satisfied_rounded,
  2: Icons.sentiment_neutral_rounded,
  1: Icons.sentiment_dissatisfied_rounded,
};

class IdeasScreen extends StatefulWidget {
  const IdeasScreen({super.key, required this.db, required this.live, this.weather, this.calendars});

  final AppDb db;
  final ValueListenable<Today?> live;
  final Weather? weather;
  // ohne ihn führt nichts zum Ausflug
  final Calendars? calendars;

  @override
  State<IdeasScreen> createState() => _IdeasScreenState();
}

class _IdeasScreenState extends State<IdeasScreen> {
  IdeaStand? _stand;
  bool _failed = false;
  int _loads = 0;
  // Vorschläge bleiben nach dem ersten Tipp stehen, bis man die Seite verlässt
  bool _starting = false;
  // null, bis man selbst wählt; dann gilt, was der Tagescheck sagt
  int? _energy;
  int _span = 1;
  int _cost = 2;
  Company _company = Company.any;
  bool _despiteRain = false;
  int _page = 0;
  // hier eben eingetragen, danach wird erst beim nächsten Öffnen gefragt
  final _made = <String>{};
  String? _day;
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.ideaChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _day = widget.live.value?.day;
    widget.live.addListener(_newDay);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    widget.live.removeListener(_newDay);
    super.dispose();
  }

  void _newDay() {
    if (widget.live.value?.day == _day) return;
    _day = widget.live.value?.day;
    _load();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final stand = await loadIdeas(db);
      if (!mounted || mine != _loads) return;
      setState(() {
        _stand = stand;
        _failed = false;
        _starting = _starting || stand.ideas.isEmpty;
      });
    } catch (e) {
      logCause('Ideen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(ideasOn: Value(on)));
    } catch (e) {
      logCause('Ideen nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _add(Draft draft) async {
    final id = await db.saveIdea(ideaRow(draft));
    if (mounted) snack(context, 'Eingetragen: ${draft.title}', undo: () => db.deleteIdeas([id]));
  }

  Future<void> _do(Idea idea) async {
    // die Liste rückt nach, der zweite Tipp träfe die nächste Idee
    if (_taps.blocks(idea.id)) return;
    try {
      final id = await db.doIdea(idea.id);
      if (id == null) return;
      _made.add(id);
      if (mounted) snack(context, 'Eingetragen: ${idea.title}', undo: () => db.undoIdea(id));
    } catch (e) {
      logCause('Idee nicht eingetragen', e);
      _taps.free(idea.id);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _rate(IdeaDone done, int? liked) async {
    if (_taps.blocks(done.id)) return;
    try {
      await db.rateIdea(done.id, liked);
      if (!mounted) return;
      snack(
        context,
        liked == null ? 'Übersprungen' : 'Gemerkt: ${ideaLiked[liked]}',
        undo: () => db.rateIdea(done.id, null, asked: false),
      );
    } catch (e) {
      logCause('Bewertung nicht gespeichert', e);
      _taps.free(done.id);
      if (mounted) snack(context, notSaved);
    }
  }

  void _planDay(Calendars calendars, SpotWish wish) {
    if (_taps.blocks('ausflug')) return;
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => OutingScreen(db: db, calendars: calendars, weather: widget.weather, wish: wish),
      ),
    );
  }

  void _adder(IdeaStand stand) {
    if (_taps.blocks('sheet')) return;
    showIdeaAdder(context, db, stand);
  }

  void _pick(VoidCallback set) => setState(() {
    _despiteRain = false;
    set();
    _page = 0;
  });

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: ideasTitle,
      photo: 'ideen',
      line: stand == null
          ? null
          : stand.on && stand.ideas.isEmpty
          ? 'Noch keine Ideen'
          : ideasState(stand),
      children: [
        if (stand == null && _failed) LoadFailed(onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: ideasHeading, off: ideasOff, on: false, onChanged: _switch),
        if (stand != null && stand.on) ...[
          if (openQuestion(stand, _made) case final q?) _question(q.done, q.idea),
          if (_starting)
            SectionCard(
              heading: 'Zum Anfangen',
              children: [
                Text(
                  'Tipp ein paar Sachen an, die du magst. Fünf reichen.',
                  style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
                ),
                IdeaAdder(have: [for (final i in stand.ideas) i.title], activities: stand.activities, onAdd: _add),
              ],
            ),
          if (stand.ideas.isNotEmpty) ...[
            ListenableBuilder(
              listenable: widget.weather ?? const AlwaysStoppedAnimation(0),
              builder: (_, _) => _picks(stand),
            ),
            _foot(stand),
          ],
        ],
      ],
    );
  }

  Widget _question(IdeaDone done, Idea idea) => SectionCard(
    key: ValueKey(done.id),
    heading: 'Wie war „${idea.title}“?',
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: liked, value: label) in ideaLiked.entries)
            MarkedChip(_faces[liked]!, label, onPressed: () => _rate(done, liked)),
        ],
      ),
      _Left(icon: Icons.close_rounded, label: 'Überspringen', onPressed: () => _rate(done, null)),
    ],
  );

  Widget _picks(IdeaStand stand) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final energy = _energy ?? stand.energy;
    final rain = _despiteRain ? null : widget.weather?.dayWeather(stand.day)?.rain;
    List<String> pick(IdeaAsk ask) => pickIdeas(
      ideas: [for (final i in stand.ideas) ideaFact(i)],
      log: [for (final d in stand.log) ideaPast(d)],
      ask: ask,
      today: stand.day,
    );
    IdeaAsk chosen({bool? rain}) => IdeaAsk(energy: energy, span: _span, cost: _cost, company: _company, rain: rain);
    final fits = pick(chosen(rain: rain));
    final wet = rain == true && pick(chosen()).length > fits.length;
    // sonst führte „Alles zeigen“ ins Leere, weil alles gerade erst war
    final more = pick(const IdeaAsk(energy: 3, span: 2, cost: 2, company: Company.any)).isNotEmpty;
    final byId = {for (final i in stand.ideas) i.id: i};
    final pages = (fits.length / _atOnce).ceil();
    final shown = pages == 0 ? fits : fits.skip(_page % pages * _atOnce).take(_atOnce);
    final today = {
      for (final d in stand.log)
        if (d.day == stand.day) ?byId[d.ideaId]?.title,
    };
    final soft = type.bodyMedium!.copyWith(color: p.inkSoft);
    return Panel(
      key: const ValueKey('vorschlaege'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Choice(
            label: 'Kraft',
            words: {for (final (i, l) in energyLabels.indexed) i + 1: l},
            at: energy,
            onPicked: (n) => _pick(() => _energy = n),
          ),
          _Choice(label: 'Zeit', words: spanLabels.asMap(), at: _span, onPicked: (n) => _pick(() => _span = n)),
          _Choice(
            label: 'Geld',
            words: const {0: 'nichts', 1: 'wenig', 2: 'egal'},
            at: _cost,
            onPicked: (n) => _pick(() => _cost = n),
          ),
          _Choice(label: 'Mit wem', words: companyLabels, at: _company, onPicked: (c) => _pick(() => _company = c)),
          const SizedBox(height: 4),
          for (final id in shown) _suggestion(byId[id]!, stand),
          if (fits.isEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                wet
                    ? 'Heute kann es regnen, und was sonst passt, geht nur im Trockenen.'
                    : more
                    ? 'Dafür passt gerade keine Idee.'
                    : 'Gerade ist nichts Neues dabei. Unter „Alle Ideen“ steht alles.',
                style: type.bodyLarge,
              ),
            ),
            if (more)
              _Left(
                icon: Icons.visibility_outlined,
                label: 'Alles zeigen',
                onPressed: () => _pick(() {
                  _energy = 3;
                  _span = 2;
                  _cost = 2;
                  _company = Company.any;
                  _despiteRain = true;
                }),
              ),
          ],
          if (pages > 1)
            _Left(icon: Icons.refresh_rounded, label: 'Andere Ideen', onPressed: () => setState(() => _page++)),
          if (wet && fits.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Text('Heute kann es regnen. Was nur im Trockenen geht, fehlt darum.', style: soft),
            ),
          if (today.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Text('Heute eingetragen: ${today.join(', ')}', style: soft),
            ),
        ],
      ),
    );
  }

  Widget _suggestion(Idea idea, IdeaStand stand) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(idea.title, style: type.titleMedium),
        Text(ideaMeta(idea), style: soft),
        if (lastDoneText(idea.id, stand.log, stand.day) case final last?) Text(last, style: soft),
        if ((widget.calendars, stand.outings ? dayWish(idea) : null) case (final calendars?, final wish?))
          _Left(icon: Icons.backpack_outlined, label: 'Ganzen Tag planen', onPressed: () => _planDay(calendars, wish)),
      ],
    );
    final button = OutlinedButton.icon(
      onPressed: () => _do(idea),
      icon: Icon(Icons.check_rounded, size: iconSize(context)),
      label: Text('Mache ich', semanticsLabel: 'Mache ich, ${idea.title}'),
    );
    return Padding(
      key: ValueKey(idea.id),
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: roomForSymbol(context)
          ? Row(
              children: [
                Expanded(child: text),
                const SizedBox(width: 12),
                button,
              ],
            )
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [text, const SizedBox(height: 8), button]),
    );
  }

  Widget _foot(IdeaStand stand) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (!_starting)
          FilledButton.icon(
            onPressed: () => _adder(stand),
            icon: Icon(Icons.add_rounded, size: iconSize(context)),
            label: const Text('Idee', semanticsLabel: 'Idee eintragen'),
          ),
        OutlinedButton.icon(
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => AllIdeasScreen(db: db))),
          icon: Symbol(
            Sym.bulb,
            size: iconSize(context),
            ink: Palette.of(context).ink,
            spark: Palette.of(context).chip,
          ),
          label: const Text('Alle Ideen'),
        ),
      ],
    ),
  );
}

class _Left extends StatelessWidget {
  const _Left({required this.icon, required this.label, required this.onPressed});

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
      icon: Icon(icon, size: iconSize(context)),
      label: Text(label),
    ),
  );
}

// Name links, bei großer Schrift darüber
class _Choice<T> extends StatelessWidget {
  const _Choice({required this.label, required this.words, required this.at, required this.onPicked});

  final String label;
  final Map<T, String> words;
  final T at;
  final ValueChanged<T> onPicked;

  @override
  Widget build(BuildContext context) {
    final name = Text(
      label,
      style: Theme.of(context).textTheme.labelMedium!.copyWith(color: Palette.of(context).inkSoft),
    );
    final chips = Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final MapEntry(key: value, value: word) in words.entries)
          PickChip(word, selected: value == at, onSelected: (_) => onPicked(value)),
      ],
    );
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: label,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: roomForSymbol(context)
            ? Row(
                children: [
                  SizedBox(width: 60, child: ExcludeSemantics(child: name)),
                  Expanded(child: chips),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(child: name),
                  const SizedBox(height: 6),
                  chips,
                ],
              ),
      ),
    );
  }
}
