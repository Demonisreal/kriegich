import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show TableUpdateQuery, Value;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../../data/ask.dart';
import '../../data/ask_texts.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/ask.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../account/secure.dart';
import '../money/amounts.dart' show nearDay;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import 'ask_answer.dart';
import 'ask_examples.dart';
import 'ask_labels.dart';

typedef _Stand = ({bool on, Set<AskTopic> topics, List<AskName> names, List<String> examples, String today});

class AskScreen extends StatefulWidget {
  const AskScreen({super.key, required this.db, required this.open, required this.onHelp, this.now = DateTime.now});

  final AppDb db;
  final ValueChanged<AskPlace> open;
  final VoidCallback onHelp;
  final DateTime Function() now;

  @override
  State<AskScreen> createState() => _AskScreenState();
}

class _AskScreenState extends State<AskScreen> with Secure {
  final _text = TextEditingController();
  final _below = GlobalKey();
  // hält Text und Tastatur, wenn das Feld beim Tippen umzieht
  final _field = GlobalKey();
  final _focus = FocusNode();
  _Stand? _stand;
  var _failed = false;
  var _round = 0;

  // die gestellte Frage, im Feld kann schon die nächste stehen
  String? _asked;
  var _care = false;
  AskReply? _reply;
  AskAnswer? _answer;
  List<AskFound>? _found;
  // die gewählte Bedeutung nach „Was meinst du?“
  Asked? _meant;
  var _deep = false;
  var _broken = false;
  var _asking = false;
  var _slow = false;
  Timer? _wait;
  // eine ältere Frage darf die neuere nicht überschreiben
  var _asks = 0;

  late final StreamSubscription<void> _switched;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
    _focus.addListener(_makeRoom);
    _switched = db.tableUpdates(TableUpdateQuery.onAllTables([db.settings, db.areaSwitches])).listen((_) => _anew());
  }

  @override
  void dispose() {
    _switched.cancel();
    _wait?.cancel();
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final on = (await db.prefs()).askOn;
      final topics = {...await db.askTopics()};
      final names = on ? await db.askNames() : const <AskName>[];
      final examples = on ? await askExamples(db, widget.now(), names) : const <String>[];
      final today = await db.today();
      if (!mounted) return;
      setState(() {
        _stand = (on: on, topics: topics, names: names, examples: examples, today: today);
        _failed = false;
      });
    } catch (e) {
      logCause('Fragen nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _switch(bool on) async {
    await db.savePrefs(SettingsCompanion(askOn: Value(on)));
    await _load();
  }

  // über der Tastatur läge eine Meldungsleiste auf Feld und „Fragen“, mit TalkBack dauerhaft
  void _makeRoom() {
    if (_focus.hasFocus) ScaffoldMessenger.of(context).clearSnackBars();
  }

  void _clear() {
    _asks++;
    _wait?.cancel();
    setState(() {
      _asked = null;
      _care = false;
      _reply = null;
      _answer = null;
      _found = null;
      _meant = null;
      _deep = _broken = _asking = _slow = false;
    });
  }

  void _example(String question) {
    _text.text = question;
    _ask();
  }

  Future<void> _ask([String? again]) async {
    final question = again ?? _text.text.trim();
    if (question.isEmpty) return;
    if (again == null) FocusScope.of(context).unfocus();
    _clear();
    _asked = question;
    await _look((fresh) async {
      // ohne Datenbank, die Hilfe-Karte wartet auf nichts; Tag und Zone sind dafür egal
      final first = await askRead(
        text: question,
        nowMs: widget.now().millisecondsSinceEpoch,
        timeZone: 'Europe/Berlin',
        dayStartMin: 240,
        names: _stand?.names ?? const [],
        on_: const [],
      );
      if (!fresh()) return;
      final help = first.read == AskRead.help;
      if (help || first.hint) setState(() => _care = true);
      if (help) {
        _reply = first;
        return;
      }
      final reply = await db.readQuestion(question, widget.now());
      if (!fresh()) return;
      _reply = reply;
      _care |= reply.hint || reply.read == AskRead.help;
      switch (reply.read) {
        case AskRead.sure:
          await _tell(reply.asks.single, fresh);
        case AskRead.noAdvice when reply.asks.isNotEmpty:
          await _tell(reply.asks.single, fresh);
        case AskRead.search:
          await _search(reply, fresh);
        default:
      }
    });
  }

  Future<void> _tell(Asked ask, bool Function() fresh) async {
    final answer = await (await Answerer.of(db, widget.now())).answer(ask);
    if (fresh()) _answer = answer;
  }

  Future<void> _search(AskReply reply, bool Function() fresh, {bool deep = false}) async {
    final found = await db.askSearch(reply.words, delicate: deep);
    if (!fresh()) return;
    _found = found;
    _deep = deep;
  }

  Future<void> _look(Future<void> Function(bool Function() fresh) work) async {
    final mine = ++_asks;
    bool fresh() => mounted && mine == _asks;
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 300), () {
      if (!fresh()) return;
      setState(() => _slow = true);
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    });
    setState(() {
      _asking = true;
      _broken = false;
    });
    var broken = false;
    try {
      await work(fresh);
    } catch (e) {
      logCause('Frage nicht beantwortet', e);
      broken = true;
    }
    if (!fresh()) return;
    _wait?.cancel();
    setState(() {
      _asking = _slow = false;
      _broken = broken;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  // bei großer Schrift läge die Antwort sonst unter dem Rand
  void _reveal() {
    final at = _below.currentContext;
    if (at == null || !at.mounted) return;
    final top = (at.findRenderObject()! as RenderBox).localToGlobal(Offset.zero).dy;
    if (top > MediaQuery.sizeOf(context).height * 0.55) Scrollable.ensureVisible(at, alignment: 0.18);
  }

  void _choose(Asked ask) {
    setState(() => _meant = ask);
    _look((fresh) => _tell(ask, fresh));
  }

  // ein Bereich ging an oder aus, die offene Antwort stimmt dann nicht mehr
  Future<void> _anew() async {
    final before = _stand?.topics;
    await _load();
    if (!mounted || _asked == null || _reply?.read == AskRead.help || setEquals(before, _stand?.topics)) return;
    await _ask(_asked);
  }

  Widget _input({int most = 4, EdgeInsets? padding}) => Semantics(
    key: _field,
    label: askHint,
    child: TextField(
      controller: _text,
      focusNode: _focus,
      minLines: 1,
      maxLines: most,
      keyboardType: TextInputType.text,
      textInputAction: TextInputAction.search,
      textCapitalization: TextCapitalization.sentences,
      // sonst lernt die Tastatur die Fragen mit
      enableIMEPersonalizedLearning: false,
      inputFormatters: [LengthLimitingTextInputFormatter(200)],
      // „Fragen“ soll über der Tastatur mit zu sehen sein
      scrollPadding: EdgeInsets.fromLTRB(20, 20, 20, 30 + MediaQuery.textScalerOf(context).scale(60)),
      decoration: InputDecoration(
        hint: const SilentHint(askHint),
        contentPadding: padding,
        constraints: const BoxConstraints(minHeight: 48),
      ),
      onChanged: (words) {
        if (words.isEmpty) _clear();
      },
      onSubmitted: (_) => _ask(),
    ),
  );

  Widget _askKnob() => FilledButton.icon(
    onPressed: _text.text.trim().isEmpty ? null : _ask,
    icon: Icon(Icons.search_rounded, size: iconSize(context)),
    label: const Text('Fragen'),
  );

  Widget _card() => Panel(
    padding: const EdgeInsets.all(16),
    child: ListenableBuilder(
      listenable: _text,
      builder: (context, _) {
        final knobs = [
          _askKnob(),
          if (_text.text.isNotEmpty)
            TextButton.icon(
              onPressed: () {
                _text.clear();
                _clear();
              },
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: const Text('Leeren'),
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _input(),
            const SizedBox(height: 12),
            if (roomForSymbol(context))
              Wrap(spacing: 8, runSpacing: 4, children: knobs)
            else
              for (final (i, knob) in knobs.indexed) ...[if (i > 0) const SizedBox(height: 8), knob],
          ],
        );
      },
    ),
  );

  // über der Tastatur ist kein Platz für Foto und Titel, quer nicht mal für zwei Zeilen
  Widget _tight(double width) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0) + sideInset(context),
        child: ListenableBuilder(
          listenable: _text,
          builder: (context, _) => width > 560
              ? Row(
                  spacing: 8,
                  children: [
                    Expanded(child: _input(most: 1, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4))),
                    _askKnob(),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [_input(most: 2), _askKnob()],
                ),
        ),
      ),
    ),
  );

  List<Widget> _shown(_Stand stand) {
    final reply = _reply;
    return [
      if (_care) _CareCard(onHelp: widget.onHelp),
      if (_asking)
        if (_slow) const SoftNote('Ich sehe nach …') else const SizedBox.shrink()
      else if (_broken) ...[
        const _Big('Das hat gerade nicht geklappt. Deine Einträge sind noch da.', plain: true),
        _Knob(
          icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
          label: 'Noch mal fragen',
          onPressed: _ask,
        ),
      ] else if (reply != null && reply.read != AskRead.help)
        _told(reply, stand.today)
      else if (reply == null)
        _Examples(all: stand.examples, round: _round, onPicked: _example, onMore: () => setState(() => _round++)),
    ];
  }

  Widget _told(AskReply reply, String today) {
    final ask = _meant ?? (reply.asks.length == 1 ? reply.asks.single : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: switch (reply.read) {
        AskRead.search => _hits(reply, today),
        AskRead.pick when _meant == null => [
          SectionCard(
            heading: 'Was meinst du?',
            children: [
              for (final a in reply.asks)
                _Row(
                  sym: areaSym(a.topic),
                  title: [if (a.names.isNotEmpty) a.names.first.text, wordFor(a)].join(', '),
                  onTap: () => _choose(a),
                ),
            ],
          ),
        ],
        AskRead.onlyLooks => [const _Big('Ich kann nur nachsehen.'), if (reply.topic case final topic?) _area(topic)],
        AskRead.off => [
          _Big(offText(reply.topic!)),
          // ihre Schalter stehen auf der eigenen Seite, nicht unter „Bereiche“
          if (reply.topic case final topic? when topic == AskTopic.calories || topic == AskTopic.alarms)
            _area(topic)
          else
            _Knob(
              icon: Icon(Icons.tune_rounded, size: iconSize(context)),
              label: 'Bereiche öffnen',
              onPressed: () => widget.open((page: AskPage.areas, id: null, day: null)),
            ),
        ],
        _ => _facts(_answer ?? const AskAnswer(noAdvice), ask),
      },
    );
  }

  List<Widget> _facts(AskAnswer a, Asked? ask) => [
    _Big(
      a.big,
      small: a.small,
      notes: [
        ...a.notes,
        for (final m in ask?.misread ?? const <Misread>[]) 'Ich habe „${m.said}“ als „${m.meant}“ gelesen.',
      ],
      plain: a.big == noAdvice || a.big == nothingFound,
    ),
    if (a.lines.isNotEmpty) _Lines(key: ObjectKey(a), lines: a.lines, onOpen: widget.open),
    if (a.button case final topic?) _area(topic),
  ];

  Widget _area(AskTopic topic) => _Knob(
    icon: Symbol(
      areaSym(topic),
      size: iconSize(context),
      ink: Palette.of(context).ink,
      spark: Palette.of(context).ground,
    ),
    label: topic == AskTopic.history ? 'Im Verlauf ansehen' : '${pageName(pageOf(topic))} öffnen',
    onPressed: () => widget.open((page: pageOf(topic), id: null, day: null)),
  );

  List<Widget> _hits(AskReply reply, String today) {
    final found = _found ?? const <AskFound>[];
    return [
      _Big(switch (reply.left) {
        final left? => 'Zu „$left“ weiß ich dabei nichts.',
        null when found.isEmpty => nothingAtAll,
        null => notUnderstood,
      }, plain: true),
      if (found.isNotEmpty)
        SectionCard(
          heading: 'Hier steht es',
          children: [
            for (final f in found)
              _Row(
                sym: areaSym(f.source.topic),
                title: f.text,
                bold: (f.start, f.end),
                meta: [sourceName(f.source), if (f.day case final day?) nearDay(day, today)].join(', '),
                onTap: f.source.page != AskPage.day || f.day != null
                    ? () => widget.open((page: f.source.page, id: f.open, day: f.day))
                    : null,
              ),
          ],
        ),
      if (!_deep) ...[
        const SoftNote(leftOut),
        _Knob(
          icon: Icon(Icons.search_rounded, size: iconSize(context)),
          label: 'Dort auch suchen',
          onPressed: () => _look((fresh) => _search(reply, fresh, deep: true)),
        ),
      ],
    ];
  }

  Widget _page() {
    final stand = _stand;
    return SectionPage(
      title: askHeading,
      photo: 'fragen',
      line: askLine,
      children: [
        if (stand == null && _failed) LoadFailed(onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: askHeading, off: askOff, on: false, onChanged: _switch),
        if (stand != null && stand.on) ...[
          _card(),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            // SectionPage übernimmt den Schlüssel seiner Kinder, darum steckt er eins tiefer
            children: [
              SizedBox(key: _below),
              ..._shown(stand),
            ],
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context);
    final keyboard = screen.viewInsets.bottom;
    // kein Scaffold außen herum, darin läge jede Meldungsleiste auf dem Hilfe-Knopf
    return Material(
      color: Palette.of(context).ground,
      child: Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: LayoutBuilder(
          builder: (context, room) {
            final tight = keyboard > 0 && (_stand?.on ?? false) && room.maxHeight < 500;
            return Column(
              children: [
                Expanded(
                  child: MediaQuery(
                    data: screen.removePadding(removeBottom: true).removeViewInsets(removeBottom: true),
                    child: tight ? _tight(room.maxWidth) : _page(),
                  ),
                ),
                _HelpBar(onHelp: widget.onHelp, gap: tight ? 4 : 8),
              ],
            );
          },
        ),
      ),
    );
  }
}

// hängt an keiner Worterkennung und steht in jedem Zustand da
class _HelpBar extends StatelessWidget {
  const _HelpBar({required this.onHelp, required this.gap});

  final VoidCallback onHelp;
  final double gap;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: EdgeInsets.fromLTRB(16, gap, 16, gap + 2) + sideInset(context),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: onHelp,
          icon: Icon(Icons.call_rounded, size: iconSize(context)),
          label: const Text(helpKnob),
        ),
      ),
    ),
  );
}

class _CareCard extends StatelessWidget {
  const _CareCard({required this.onHelp});

  final VoidCallback onHelp;

  @override
  Widget build(BuildContext context) => Panel(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          container: true,
          child: Text('Du musst damit nicht allein sein.', style: cardTitle(context)),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: onHelp,
          icon: Icon(Icons.call_rounded, size: iconSize(context)),
          label: const Text('Hilfe öffnen'),
        ),
      ],
    ),
  );
}

class _Examples extends StatelessWidget {
  const _Examples({required this.all, required this.round, required this.onPicked, required this.onMore});

  final List<String> all;
  final int round;
  final ValueChanged<String> onPicked;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    if (all.isEmpty) return const SoftNote('Sobald du etwas einträgst, kannst du hier danach fragen.');
    final from = round * examplesShown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Heading('Zum Beispiel', padding: groupHeading),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var i = 0; i < math.min(examplesShown, all.length); i++)
              if (all[(from + i) % all.length] case final question)
                MarkedChip(Icons.search_rounded, question, onPressed: () => onPicked(question)),
          ],
        ),
        if (all.length > examplesShown)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: TextButton.icon(
              onPressed: onMore,
              icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
              label: const Text('Andere zeigen'),
            ),
          ),
      ],
    );
  }
}

// für TalkBack ein einziger Satz, der von selbst vorgelesen wird
class _Big extends StatelessWidget {
  const _Big(this.text, {this.small = '', this.notes = const [], this.plain = false});

  final String text;
  final String small;
  final List<String> notes;
  // ganze Sätze ohne Ergebnis brauchen keine große Schrift
  final bool plain;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 14),
      child: Semantics(
        liveRegion: true,
        container: true,
        label: [text, if (small.isNotEmpty) '$small.', ...notes].join(' '),
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(text, style: plain ? type.bodyLarge : type.headlineSmall),
              if (small.isNotEmpty) ...[const SizedBox(height: 4), Text(small, style: soft)],
              for (final n in notes) ...[const SizedBox(height: 6), Text(n, style: soft)],
            ],
          ),
        ),
      ),
    );
  }
}

class _Lines extends StatefulWidget {
  const _Lines({super.key, required this.lines, required this.onOpen});

  final List<AskLine> lines;
  final ValueChanged<AskPlace> onOpen;

  @override
  State<_Lines> createState() => _LinesState();
}

class _LinesState extends State<_Lines> {
  static const _few = 5;
  var _all = false;

  @override
  Widget build(BuildContext context) {
    final lines = widget.lines;
    return SectionCard(
      heading: 'Hier steht es',
      children: [
        for (final l in _all ? lines : lines.take(_few))
          _Row(
            sym: l.sym,
            title: l.title,
            meta: l.meta,
            onTap: switch (l.place) {
              final place? => () => widget.onOpen(place),
              null => null,
            },
          ),
        if (!_all && lines.length > _few)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _all = true),
              icon: Icon(Icons.expand_more_rounded, size: iconSize(context)),
              label: Text('Alle ${lines.length} zeigen'),
            ),
          ),
      ],
    );
  }
}

// so viel steht vor dem gefundenen Wort, dann bleibt es in den zwei Zeilen
const _lead = 32;

(String, String, String) _around(String text, (int, int) bold) {
  final (start, end) = bold;
  final cut = start <= _lead ? 0 : text.lastIndexOf(RegExp(r'\s'), start - _lead ~/ 2) + 1;
  String flat(String part) => part.replaceAll(RegExp(r'\s+'), ' ');
  return (
    '${cut > 0 ? '… ' : ''}${flat(text.substring(math.min(cut, start), start))}',
    text.substring(start, end),
    flat(text.substring(end)),
  );
}

class _Row extends StatelessWidget {
  const _Row({required this.sym, required this.title, this.bold, this.meta = '', required this.onTap});

  final Sym sym;
  final String title;
  final (int, int)? bold;
  final String meta;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final (before, word, after) = _around(title, bold ?? (0, title.length));
    return MergeSemantics(
      child: Semantics(
        button: onTap != null,
        child: InkWell(
          onTap: onTap,
          borderRadius: panelRadius,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Row(
              children: [
                if (roomForSymbol(context)) ...[
                  Symbol(sym, size: 28, ink: p.ink, spark: apricot),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: before),
                              TextSpan(
                                text: word,
                                style: bold == null ? null : const TextStyle(fontWeight: FontWeight.w700),
                              ),
                              TextSpan(text: after),
                            ],
                          ),
                          maxLines: bold == null ? 3 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: bold == null ? type.titleMedium : type.bodyLarge,
                        ),
                        if (meta.isNotEmpty) Text(meta, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                      ],
                    ),
                  ),
                ),
                if (onTap != null) Icon(Icons.chevron_right_rounded, color: p.inkSoft),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Knob extends StatelessWidget {
  const _Knob({required this.icon, required this.label, required this.onPressed});

  final Widget icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      child: SizedBox(
        width: roomForSymbol(context) ? null : double.infinity,
        child: OutlinedButton.icon(onPressed: onPressed, icon: icon, label: Text(label)),
      ),
    ),
  );
}
