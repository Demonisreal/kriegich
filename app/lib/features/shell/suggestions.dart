import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../src/rust/api/bath.dart' show BathPart;
import '../../src/rust/api/therapy.dart' show ApptKind;
import '../../theme.dart';

const skillsHigh = [
  'Kaltes Wasser über die Hände',
  'Kühlpack in den Nacken',
  'Eiswürfel lutschen',
  'Igelball kneten',
  'Scharfes Bonbon',
  'Treppen steigen',
  'Schnell gehen',
  'Länger ausatmen als einatmen',
  'Muskeln anspannen und lösen',
  'An etwas Starkem riechen',
];
const skillsLow = [
  'Spaziergang',
  'Musik hören',
  'Tee kochen',
  'Warm duschen',
  '5 Dinge sehen, 4 hören, 3 spüren',
  'Ruhig atmen',
  'Malen',
  'Jemandem schreiben',
  'Eine Ecke aufräumen',
  'Rätsel lösen',
  'Gedanken aufschreiben',
];
const activityIdeas = [
  'Spazieren',
  'Musik hören',
  'Duschen oder baden',
  'Etwas kochen',
  'Backen',
  'Lesen',
  'Jemanden anrufen',
  'Serie schauen',
  'Malen oder basteln',
  'Radfahren',
  'Sport',
  'In die Sonne setzen',
  'Ins Café gehen',
  'Etwas spielen',
];
const cardFeelings = [
  'Traurigkeit',
  'Angst',
  'Wut',
  'Scham',
  'Freude',
  'Einsamkeit',
  'Schuld',
  'Leere',
  'Enttäuschung',
  'Ruhe',
  'Stolz',
  'Dankbarkeit',
  'Hoffnung',
];
const cardUrges = ['Rückzug', 'Absagen', 'Grübeln', 'Streit anfangen', 'Kontakt abbrechen', 'Etwas kaufen'];
const anxietyTriggers = [
  'Bahn',
  'Supermarkt',
  'Viele Menschen',
  'Arbeit',
  'Telefonieren',
  'Arzttermin',
  'Streit',
  'Post vom Amt',
  'Alleine sein',
  'Körpergefühl',
  'Autofahren',
  'Ohne Anlass',
];
const anxietyHelp = [
  'Atmen',
  'Rausgehen',
  'Bewegung',
  'Mit jemandem reden',
  'Musik',
  'Kaltes Wasser',
  'Ablenkung',
  'Abwarten',
  'Hinsetzen',
];
const feelings = [
  'Angst',
  'Traurigkeit',
  'Wut',
  'Scham',
  'Schuld',
  'Enttäuschung',
  'Einsamkeit',
  'Hilflosigkeit',
  'Erleichterung',
  'Freude',
];
const dayWords = [
  'Ruhig',
  'Zufrieden',
  'Dankbar',
  'Stolz',
  'Hoffnungsvoll',
  'Müde',
  'Unruhig',
  'Gereizt',
  'Überfordert',
  'Leer',
  'Traurig',
];
const sleepRules = [
  'Kaffee, Schwarztee und Cola nur bis zum Mittag',
  'Alkohol nicht als Schlafhilfe',
  'Abends nicht schwer essen',
  'Tagsüber bewegen',
  'Vor dem Bett nichts Aufwühlendes',
  'Abends gedämpftes Licht',
  'Ein kleines Ritual vor dem Bett',
  'Zimmer kühl, ruhig, dunkel',
  'Nachts nicht auf die Uhr schauen',
  'Im Bett nicht am Handy',
  'Gedanken vor dem Abend aufschreiben',
];
const wakeTargets = [
  'Kaffeemaschine',
  'Waschbecken',
  'Zahnbürste',
  'Dusche',
  'Kühlschrank',
  'Wasserkocher',
  'Herd',
  'Küchentisch',
  'Haustür',
];
const apptTitles = ['Hausarztpraxis', 'Zahnarztpraxis', 'Therapie', 'Blutabnahme', 'Physiotherapie'];
const noteIdeas = {
  ApptKind.psychiatry: [
    'Wirkung und Nebenwirkungen',
    'Dosis',
    'Schlaf',
    'Neues Rezept',
    'Krankschreibung',
    'Wie lange soll ich das nehmen?',
  ],
  ApptKind.therapy: [
    'Was diese Woche schwer war',
    'Was gut lief',
    'Eine Situation von neulich',
    'Hausaufgabe',
    'Schlaf',
    'Ziel für die nächste Zeit',
  ],
  ApptKind.other: [
    'Beschwerden und seit wann',
    'Neues Rezept',
    'Überweisung',
    'Krankschreibung',
    'Blutwerte',
    'Impfungen',
  ],
};
const planSigns = ['Ich ziehe mich zurück', 'Ich schlafe kaum', 'Alles wirkt aussichtslos', 'Ich grüble ohne Pause'];
const planHelp = ['Rausgehen', 'Kalt duschen', 'Musik hören', 'Nicht allein bleiben'];
const planPeople = ['Jemand aus der Familie', 'Ein Freund', 'Meine Praxis', 'Meine Therapie'];
const journeyPlaces = ['Familie', 'Freunde', 'Meer', 'Berge', 'Stadt', 'Festival'];
const journeyKinds = ['Besuch', 'Urlaub', 'Arbeit', clinicKind, 'Sport'];
const clinicKind = 'Klinik oder Reha';
const leaveHome = [
  'Fenster zu',
  'Herd aus',
  'Heizung runter',
  'Müll raus',
  'Verderbliches aus dem Kühlschrank',
  'Pflanzen gießen',
  'Stecker ziehen',
  'Schlüssel einstecken',
  'Tür abschließen',
];

// stehen hinter „Wenn“
const cueIdeas = [
  'ich gefrühstückt habe',
  'ich nach Hause komme',
  'ich die Zähne geputzt habe',
  'der Kaffee fertig ist',
];
const stepIdeas = ['Alles bereitlegen', 'Fünf Minuten anfangen', 'Den Rest machen', 'Wegräumen'];
const rewardIdeas = {
  30: ['Kino', 'Lieblingsessen bestellen', 'Ein neues Buch'],
  100: ['Essen gehen', 'Konzert', 'Massage'],
  365: ['Ein Ausflug', 'Ein Wochenende weg', 'Ein großer Wunsch'],
};

const bathSteps = {
  BathPart.shower: ['Rasieren', 'Peeling', 'Haarkur'],
  BathPart.teeth: ['Zahnseide', 'Mundspülung', 'Zunge reinigen'],
  BathPart.skin: ['Sonnencreme', 'Lippenpflege', 'Nägel schneiden', 'Ohren trocknen', 'Füße eincremen'],
  BathPart.hair: ['Bart pflegen'],
};

String _plain(String s) => s.trim().toLowerCase();

// ein Tipp trägt sofort ein, Genommenes bleibt abgehakt stehen
class AddChips extends StatefulWidget {
  const AddChips({super.key, this.heading, required this.names, required this.have, required this.onAdd});

  // fehlt mit, wenn es nichts vorzuschlagen gibt
  final Widget? heading;
  final List<String> names;
  final Iterable<String> have;
  final FutureOr<void> Function(String name) onAdd;

  @override
  State<AddChips> createState() => _AddChipsState();
}

class _AddChipsState extends State<AddChips> {
  late List<String> _names;
  // angetippt, aber noch nicht in `have`
  final _tapped = <String>{};
  Timer? _pause;

  bool _has(String name) => widget.have.any((h) => _plain(h) == _plain(name));

  @override
  void initState() {
    super.initState();
    _names = [
      for (final n in widget.names)
        if (!_has(n)) n,
    ];
  }

  @override
  void didUpdateWidget(AddChips old) {
    super.didUpdateWidget(old);
    _tapped.removeWhere(_has);
    _names = [
      for (final n in widget.names)
        if (_names.contains(n) || !_has(n)) n,
    ];
  }

  @override
  void dispose() {
    _pause?.cancel();
    super.dispose();
  }

  Future<void> _take(String name) async {
    // die Liste darüber wächst und schiebt den Nachbarn unter den Finger, der zweite Tipp träfe ihn
    if (_pause?.isActive ?? false) return;
    _pause = Timer(const Duration(milliseconds: 400), () {});
    setState(() => _tapped.add(name));
    try {
      await widget.onAdd(name);
    } catch (e) {
      logCause('Vorschlag nicht eingetragen', e);
      if (!mounted) return;
      setState(() => _tapped.remove(name));
      snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_names.isEmpty) return const SizedBox.shrink();
    final chips = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final n in _names)
          if (_tapped.contains(n) || _has(n))
            MarkedChip(
              Icons.check_rounded,
              n,
              spoken: '$n, eingetragen',
              // gesperrt wäre er mit 38 % Deckkraft kaum zu lesen
              onPressed: () {},
            )
          else
            MarkedChip(Icons.add_rounded, n, spoken: '$n eintragen', onPressed: () => _take(n)),
      ],
    );
    return switch (widget.heading) {
      null => chips,
      final heading => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [heading, chips]),
    };
  }
}

// der Chip misst seine Höhe ohne avatar und Rand, sonst fehlt bei großer Schrift die zweite Zeile
const _chipPadding = EdgeInsets.symmetric(vertical: 8);

Widget _chipLabel(BuildContext context, String text, {IconData? mark, Color? tint, String? spoken, int maxLines = 3}) =>
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (mark != null) ...[Icon(mark, size: iconSize(context, 18), color: tint), const SizedBox(width: 8)],
          Flexible(
            child: Text(text, softWrap: true, maxLines: maxLines, semanticsLabel: spoken),
          ),
        ],
      ),
    );

class MarkedChip extends StatelessWidget {
  const MarkedChip(
    this.mark,
    this.text, {
    super.key,
    this.spoken,
    this.tooltip,
    this.maxLines = 3,
    required this.onPressed,
  });

  final IconData mark;
  final String text;
  final String? spoken;
  final String? tooltip;
  final int maxLines;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => ActionChip(
    padding: _chipPadding,
    labelPadding: EdgeInsets.zero,
    label: _chipLabel(context, text, mark: mark, spoken: spoken, maxLines: maxLines),
    tooltip: tooltip,
    onPressed: onPressed,
  );
}

class PickChip extends StatelessWidget {
  const PickChip(this.text, {super.key, this.mark, this.spoken, required this.selected, required this.onSelected});

  final String text;
  final IconData? mark;
  final String? spoken;
  final bool selected;
  final ValueChanged<bool> onSelected;

  @override
  Widget build(BuildContext context) => ChoiceChip(
    padding: _chipPadding,
    labelPadding: EdgeInsets.zero,
    label: _chipLabel(
      context,
      text,
      mark: mark,
      // das Symbol folgt der Schriftfarbe des Chips nicht von selbst
      tint: selected ? Palette.of(context).onPill : null,
      spoken: spoken,
    ),
    selected: selected,
    onSelected: onSelected,
  );
}

// ein Tipp füllt das Feld darunter, noch einer holt das selbst Getippte zurück
class FillChips extends StatefulWidget {
  const FillChips({super.key, required this.names, required this.text, this.onPicked});

  final List<String> names;
  final TextEditingController text;
  final VoidCallback? onPicked;

  @override
  State<FillChips> createState() => _FillChipsState();
}

class _FillChipsState extends State<FillChips> with AutomaticKeepAliveClientMixin {
  var _own = '';

  // weggescrollt ginge der eigene Text sonst verloren
  @override
  bool get wantKeepAlive => _own.isNotEmpty;

  bool _picked(String name) => _plain(widget.text.text) == _plain(name);

  void _pick(String name, bool on) {
    if (!widget.names.any(_picked)) _own = widget.text.text;
    updateKeepAlive();
    final text = on ? name : _own;
    widget.text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    FocusScope.of(context).unfocus();
    widget.onPicked?.call();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ListenableBuilder(
        listenable: widget.text,
        builder: (context, _) => Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final n in widget.names) PickChip(n, selected: _picked(n), onSelected: (on) => _pick(n, on))],
        ),
      ),
    );
  }
}

bool _among(Iterable<String> words, String word) => words.any((w) => _plain(w) == _plain(word));

// was angetippt ist, dazu der Text, der noch im Feld steht
List<String> withTyped(List<String> picked, String typed) => [
  ...picked,
  if (typed.trim() case final own when own.isNotEmpty && !_among(picked, own)) own,
];

// Groß und klein geschrieben ist dasselbe Wort
bool sameWord(String a, String b) => _plain(a) == _plain(b);

List<String> toggled(List<String> picked, String word, bool on) => [
  for (final w in picked)
    if (on || _plain(w) != _plain(word)) w,
  if (on && !_among(picked, word)) word,
];

// heißt das Feld wie sein Hinweis, läse TalkBack beides vor
class SilentHint extends StatelessWidget {
  const SilentHint(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) =>
      ExcludeSemantics(child: Text(text, style: Theme.of(context).inputDecorationTheme.hintStyle));
}

// wie FillChips, nur mehrere; „Fertig“ auf der Tastatur macht aus dem eigenen Text einen Chip
class WordPicks extends StatefulWidget {
  const WordPicks({
    super.key,
    required this.label,
    required this.names,
    required this.picked,
    required this.text,
    required this.onPick,
    this.hint = 'Etwas anderes',
    this.autofocus = false,
  });

  final String label;
  final List<String> names;
  final List<String> picked;
  final TextEditingController text;
  // ein Wort statt der ganzen Liste: zwei schnelle Tipps kommen vor dem nächsten Bild an
  final void Function(String word, bool on) onPick;
  final String hint;
  final bool autofocus;

  @override
  State<WordPicks> createState() => _WordPicksState();
}

class _WordPicksState extends State<WordPicks> {
  // bleibt nach dem Abwählen stehen, sonst wäre ein Fehltipp neu zu schreiben
  late final _own = [
    for (final w in widget.picked)
      if (!_among(widget.names, w)) w,
  ];

  void _pick(String name, bool on) {
    FocusScope.of(context).unfocus();
    widget.onPick(name, on);
    // sonst zählte das Abgewählte aus dem Feld weiter
    if (!on && sameWord(widget.text.text, name)) widget.text.clear();
  }

  void _take(String typed) {
    if (typed.trim().isEmpty) return;
    final word = [...widget.names, ..._own].firstWhere((w) => sameWord(w, typed), orElse: typed.trim);
    if (!_among([...widget.names, ..._own], word)) _own.add(word);
    // vor dem Leeren, dann weiß der Aufrufer schon, dass aus dem Text ein Chip geworden ist
    widget.onPick(word, true);
    widget.text.clear();
  }

  @override
  Widget build(BuildContext context) {
    final names = [...widget.names];
    for (final w in [..._own, ...widget.picked]) {
      if (!_among(names, w)) names.add(w);
    }
    final chosen = withTyped(widget.picked, widget.text.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (names.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final n in names) PickChip(n, selected: _among(chosen, n), onSelected: (on) => _pick(n, on)),
            ],
          ),
          const SizedBox(height: 12),
        ],
        Semantics(
          label: widget.label,
          child: TextField(
            controller: widget.text,
            autofocus: widget.autofocus,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: widget.hint == widget.label
                ? InputDecoration(hint: SilentHint(widget.hint))
                : InputDecoration(hintText: widget.hint),
            onSubmitted: _take,
          ),
        ),
      ],
    );
  }
}
