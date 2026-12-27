import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import 'labels.dart';
import 'target_row.dart';

String toneSize(int bytes) {
  if (bytes < 1000000) return '${(bytes / 1000).ceil()}\u00a0KB';
  return '${(bytes / 1000000).toStringAsFixed(1).replaceFirst('.', ',')}\u00a0MB';
}

// „Nr.5“ hat keine Endung, .3gp schon
String toneTitle(String file) =>
    file.replaceFirst(RegExp(r'(?<=.)\.(?=\d?[a-z])[a-z0-9]{2,4}$', caseSensitive: false), '');

// je Fehler ein Satz, kein Platz gilt für alle zugleich
List<String> toneMisses(List<ToneMiss> failed) => [
  for (final (:name, :why) in failed)
    if (why == ToneFault.unplayable)
      '${toneTitle(name)} lässt sich nicht abspielen.'
    else if (why == ToneFault.tooShort)
      '${toneTitle(name)} ist kürzer als 10 Sekunden.'
    else if (why == ToneFault.unreadable)
      '${toneTitle(name)} lässt sich nicht lesen.',
  if (failed.any((f) => f.why == ToneFault.noSpace)) 'Zu wenig Platz auf dem Handy.',
];

// überlebt die Seite: kopiert wird weiter, und die Snackbar steht auch auf dem Wecker-Bildschirm noch
class ToneShelf extends ChangeNotifier {
  ToneShelf(this._waker, this._db);

  final Waker _waker;
  final AppDb _db;
  bool _picking = false;
  bool _copying = false;
  List<String> _misses = const [];
  ValueNotifier<Set<String>>? _into;
  ValueNotifier<Set<String>>? _paused;

  bool get busy => _picking || _copying;
  bool get copying => _copying;
  List<String> get misses => _misses;

  // mit dem Namen, wie er überall dasteht
  Future<List<WakeTone>> tones() async => [
    for (final (:id, :name, :bytes) in await _waker.tones()) (id: id, name: toneTitle(name), bytes: bytes),
  ];

  Future<Map<String, Set<String>>> choices() => _waker.toneChoices();

  // into: Auswahl eines Weckers, dort sind die neuen Lieder danach angekreuzt
  Future<void> pick({ValueNotifier<Set<String>>? into}) async {
    if (busy) return;
    _picking = true;
    _into = into;
    _misses = const [];
    notifyListeners();
    try {
      if (await _waker.pickTones() > 0) {
        _copying = true;
        notifyListeners();
        final (:added, :failed) = await _waker.addTones();
        _misses = toneMisses(failed);
        if (added.isNotEmpty) {
          _into?.value = {
            ..._into!.value.difference({standardTone}),
            for (final t in added) t.id,
          };
        }
      }
    } on PlatformException {
      _misses = const ['Das hat nicht geklappt. Versuch es noch mal.'];
    } finally {
      _picking = false;
      _copying = false;
      _into = _paused = null;
      notifyListeners();
    }
  }

  // so lange stehen in dieser Auswahl noch Lieder aus
  bool copyingFor(ValueNotifier<Set<String>> chosen) => _copying && _into == chosen;

  // single: „Standardton“ oder alle im Wechsel angetippt, das gilt dann auch nach dem Kopieren
  void settle(ValueNotifier<Set<String>> chosen, {required bool single}) {
    if (single && _into == chosen) {
      _into = null;
      _paused = chosen;
    } else if (!single && _paused == chosen) {
      _into = chosen;
      _paused = null;
    } else {
      return;
    }
    notifyListeners();
  }

  // gelesen, beim nächsten Öffnen stehen sie nicht noch einmal da
  void forget() {
    if (!busy) _misses = const [];
  }

  // zurück kommen die Wecker, denen danach keins ihrer Lieder bleibt
  Future<List<AlarmRow>> remove(String id) async {
    final users = await _usersOf(id);
    await _waker.removeTone(id);
    notifyListeners();
    return users;
  }

  Future<List<AlarmRow>> _usersOf(String id) async {
    try {
      final choices = await _waker.toneChoices();
      final alarms = (await _db.liveAlarms()).where((a) => setEquals(choices[a.id], {id})).toList();
      return alarms..sort((a, b) => a.timeMin.compareTo(b.timeMin));
    } on PlatformException {
      return const [];
    }
  }

  Future<bool> restore(String id) async {
    try {
      return await _waker.restoreTone(id);
    } on PlatformException {
      return false;
    } finally {
      notifyListeners();
    }
  }
}

// höchstens eines ist zu hören, der letzte Tipp zählt
class TonePreview extends ChangeNotifier {
  TonePreview(this._waker);

  final Waker _waker;
  int _run = 0;
  String? _playing;
  ({String id, String line})? _miss;

  String? get playing => _playing;
  ({String id, String line})? get miss => _miss;

  Future<void> flip(String id) async {
    if (_playing == id) return hush();
    final run = ++_run;
    _playing = id;
    _miss = null;
    notifyListeners();
    Heard heard;
    try {
      heard = await _waker.hearTone(id);
    } on PlatformException {
      heard = Heard.failed;
    }
    if (run != _run) return;
    _playing = null;
    final line = switch (heard) {
      Heard.over => null,
      Heard.failed => 'Lässt sich nicht abspielen.',
      Heard.alarm => 'Gerade läuft ein Wecker.',
      Heard.busy => 'Geht gerade nicht, zum Beispiel während eines Anrufs.',
    };
    if (line != null) _miss = (id: id, line: line);
    notifyListeners();
  }

  void hush() {
    if (_playing == null) return;
    _run++;
    _playing = null;
    _waker.hushTone().ignore();
    notifyListeners();
  }

  @override
  void dispose() {
    _run++;
    _waker.hushTone().ignore();
    super.dispose();
  }
}

class TonesScreen extends StatefulWidget {
  const TonesScreen({super.key, required this.shelf, this.chosen});

  final ToneShelf shelf;
  // gesetzt: ein Wecker sucht sich etwas aus, wie in Waker.chooseTones; jeder Tipp gilt sofort
  final ValueNotifier<Set<String>>? chosen;

  @override
  State<TonesScreen> createState() => _TonesScreenState();
}

class _TonesScreenState extends State<TonesScreen> {
  late final _preview = TonePreview(widget.shelf._waker);
  List<WakeTone>? _tones;
  bool _unreadable = false;

  @override
  void initState() {
    super.initState();
    widget.shelf.addListener(_changed);
    widget.chosen?.addListener(_repaint);
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // verdeckt, etwa durch eine angetippte Benachrichtigung
    if (ModalRoute.isCurrentOf(context) == false) _preview.hush();
  }

  @override
  void dispose() {
    widget.shelf
      ..removeListener(_changed)
      ..forget();
    widget.chosen?.removeListener(_repaint);
    _preview.dispose();
    super.dispose();
  }

  void _repaint() => setState(() {});

  void _changed() {
    _repaint();
    _load();
  }

  Future<void> _load() async {
    List<WakeTone>? tones;
    try {
      tones = await widget.shelf.tones();
    } on PlatformException {
      tones = null;
    }
    if (!mounted) return;
    setState(() {
      _unreadable = tones == null;
      _tones = tones ?? const [];
    });
  }

  Future<void> _remove(WakeTone tone) async {
    if (_preview.playing == tone.id) _preview.hush();
    // die Meldung kommt auch, wenn die Seite schon zu ist
    final below = Navigator.of(context).context;
    final List<AlarmRow> users;
    try {
      users = await widget.shelf.remove(tone.id);
    } on PlatformException {
      if (below.mounted) snack(below, '${tone.name} ließ sich nicht entfernen.');
      return;
    }
    if (!below.mounted) return;
    final lost = lostLine(users, more: _tones!.any((t) => t.id != tone.id));
    void undo() => _restore(tone, below);
    if (lost == null) {
      snack(below, 'Entfernt: ${tone.name}', undo: undo);
    } else {
      // muss auch bei großer Schrift ganz dastehen
      snack(below, 'Entfernt. $lost', undo: undo, lines: 8);
    }
  }

  Future<void> _restore(WakeTone tone, BuildContext below) async {
    final back = await widget.shelf.restore(tone.id);
    if (!back && below.mounted) snack(below, '${tone.name} ist schon weg. Wähl das Lied noch mal aus.');
  }

  void _flip(String id) {
    final songs = widget.chosen!.value.difference({standardTone});
    widget.shelf.settle(widget.chosen!, single: false);
    widget.chosen!.value = songs.contains(id) ? songs.difference({id}) : {...songs, id};
  }

  void _single(Set<String> single) {
    final TonesScreen(:shelf, chosen: chosen!) = widget;
    final before = chosen.value;
    shelf.settle(chosen, single: true);
    chosen.value = single;
    if (before.length < 2) return;
    snack(
      context,
      '${before.length} Lieder abgewählt',
      undo: () {
        shelf.settle(chosen, single: false);
        chosen.value = {
          ...before,
          ...chosen.value.difference({standardTone}),
        };
      },
    );
  }

  String _intro(List<WakeTone> tones, {required bool picking}) {
    if (_unreadable) return 'Deine Lieder lassen sich gerade nicht lesen. Die Wecker klingeln trotzdem.';
    if (picking) {
      return 'Gilt nur für diesen Wecker. Kreuzt du Lieder an, klingeln nur diese, jedes Mal das nächste. '
          'Beim letzten Klingeln kommt nach 3 Minuten immer der Standardton.';
    }
    if (tones.isEmpty) return 'Ohne eigene Lieder klingelt der Standardton.';
    return 'Bei jedem Klingeln ist das nächste Lied dran. Lieder nur für einen Wecker wählst du dort aus. '
        'Beim letzten Klingeln kommt nach 3 Minuten der Standardton. Kriegich spielt eigene Kopien, '
        'deine Dateien bleiben, wie sie sind.';
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final tones = _tones;
    final chosen = widget.chosen?.value;
    final picking = chosen != null;
    final ToneShelf(:busy, :copying, :misses) = widget.shelf;
    return PopScope(
      onPopInvokedWithResult: (_, _) => _preview.hush(),
      child: Scaffold(
        appBar: AppBar(title: Text(picking ? 'Musik' : 'Weckmusik')),
        body: tones == null
            ? null
            : ListView(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
                children: [
                  Text(_intro(tones, picking: picking), style: soft),
                  const SizedBox(height: 12),
                  if (picking)
                    TargetRow(
                      name: mixName,
                      hint: mixHint(tones.length),
                      cover: null,
                      picked: chosen.isEmpty,
                      onTap: () => _single(const {}),
                    ),
                  for (final (id, name, hint) in [
                    (standardTone, standardName, 'Vom Handy'),
                    for (final t in tones) (t.id, t.name, toneSize(t.bytes)),
                  ])
                    _ToneRow(
                      key: ValueKey(id),
                      id: id,
                      name: name,
                      hint: hint,
                      preview: _preview,
                      picked: chosen?.contains(id),
                      onPick: () => id == standardTone ? _single(const {standardTone}) : _flip(id),
                      onRemove: copying ? null : () => _remove(tones.firstWhere((t) => t.id == id)),
                    ),
                  const SizedBox(height: 12),
                  if (copying || misses.isNotEmpty) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(copying ? 'Wird kopiert …' : misses.join('\n'), style: type.bodyLarge),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: busy ? null : () => widget.shelf.pick(into: widget.chosen),
                      icon: Icon(Icons.add_rounded, size: iconSize(context)),
                      label: Text(picking ? 'Lieder hinzufügen' : 'Lieder wählen'),
                    ),
                  ),
                ],
              ),
        bottomNavigationBar: picking
            ? SafeArea(
                left: false,
                right: false,
                minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Padding(
                  padding: sideInset(context),
                  child: FilledButton.icon(
                    onPressed: () => closeRoute<void>(context),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    icon: Icon(Icons.check_rounded, size: iconSize(context)),
                    label: const Text('Fertig'),
                  ),
                ),
              )
            : null,
      ),
    );
  }
}

class _ToneRow extends StatelessWidget {
  const _ToneRow({
    super.key,
    required this.id,
    required this.name,
    required this.hint,
    required this.preview,
    required this.picked,
    required this.onPick,
    required this.onRemove,
  });

  final String id;
  final String name;
  final String hint;
  final TonePreview preview;
  // null: nichts zum Auswählen, eigene Lieder haben dann das Kreuz
  final bool? picked;
  final VoidCallback onPick;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: ListenableBuilder(
              listenable: preview,
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    name,
                    semanticsLabel: '$name, $hint',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: picked == null ? type.bodyLarge : type.titleMedium,
                  ),
                  // bei großer Schrift rutscht der Knopf unter die Größe
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ExcludeSemantics(
                        child: Text(hint, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                      ),
                      _HearButton(name: name, on: preview.playing == id, onTap: () => preview.flip(id)),
                    ],
                  ),
                  if (preview.miss case (id: final missed, :final line) when missed == id)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Semantics(container: true, liveRegion: true, child: Text(line, style: type.bodySmall)),
                    ),
                ],
              ),
            ),
          ),
          if (picked case final picked?)
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Icon(
                switch ((id == standardTone, picked)) {
                  (true, true) => Icons.check_circle_rounded,
                  (true, false) => Icons.circle_outlined,
                  (false, true) => Icons.check_box_rounded,
                  (false, false) => Icons.check_box_outline_blank_rounded,
                },
                color: picked ? p.ink : p.inkSoft,
                size: 26,
              ),
            )
          else if (id != standardTone)
            IconButton(
              onPressed: onRemove,
              tooltip: '$name entfernen',
              color: p.inkSoft,
              icon: const Icon(Icons.close_rounded, size: 20),
            )
          else
            const SizedBox(width: 48),
        ],
      ),
    );
    if (picked == null) return row;
    return Semantics(
      container: true,
      // Lieder sind für TalkBack Kästchen
      inMutuallyExclusiveGroup: id == standardTone,
      checked: picked,
      child: InkWell(onTap: onPick, borderRadius: coverRadius, child: row),
    );
  }
}

class _HearButton extends StatelessWidget {
  const _HearButton({required this.name, required this.on, required this.onTap});

  final String name;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onTap,
    icon: Icon(on ? Icons.stop_rounded : Icons.play_arrow_rounded, size: iconSize(context)),
    label: Text(on ? 'Stopp' : 'Anhören', semanticsLabel: on ? '$name stoppen' : '$name anhören'),
  );
}
