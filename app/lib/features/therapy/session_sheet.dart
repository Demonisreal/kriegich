import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../history/appointments_screen.dart' show apptWhen;
import '../history/evening_check.dart' show MoodPills;
import '../history/form_sheet.dart';
import '../history/labels.dart';
import 'dictation.dart';

// answers in der Reihenfolge von sessionStatements
typedef _Review = ({List<int?> answers, String takeaway});

// für Heute, Termine und Therapie
Future<void> showSessionSheet(
  BuildContext context,
  AppDb db,
  Appointment appt, {
  VoidCallback? onUndo,
  Dictation dictation = const PhoneDictation(),
}) async {
  final before = await db.sessionReview(appt.id);
  if (!context.mounted) return;
  final start = _reviewOf(before);
  Future<void> save(_Review review) => db.saveSessionReview(
    appt.id,
    understood: review.answers[0],
    topics: review.answers[1],
    approach: review.answers[2],
    overall: review.answers[3],
    takeaway: review.takeaway,
  );
  final picked = await showModalBottomSheet<({_Review? review})>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _SessionSheet(
      appt: appt,
      start: start,
      dictation: dictation,
      onSave: (review) => review == null ? db.deleteSessionReview(appt.id) : save(review),
    ),
  );
  if (picked == null || !context.mounted) return;
  snack(
    context,
    picked.review == null ? 'Gelöscht.' : 'Eingetragen.',
    undo: () async {
      await (start == null ? db.deleteSessionReview(appt.id) : save(start));
      onUndo?.call();
    },
  );
}

_Review? _reviewOf(SessionReview? r) =>
    r == null ? null : (answers: [r.understood, r.topics, r.approach, r.overall], takeaway: r.takeaway);

enum _Talk {
  still,
  hears,
  denied,
  unloaded,
  loads,
  loaded,
  later,
  loadFailed,
  nothing,
  silent,
  busy,
  alarm,
  away,
  failed,
}

// schließt mit review null, wenn der Eintrag weg ist
class _SessionSheet extends StatefulWidget {
  const _SessionSheet({required this.appt, required this.start, required this.dictation, required this.onSave});

  final Appointment appt;
  final _Review? start;
  final Dictation dictation;
  final Future<void> Function(_Review? review) onSave;

  @override
  State<_SessionSheet> createState() => _SessionSheetState();
}

class _SessionSheetState extends State<_SessionSheet> {
  late final _answers = [...?widget.start?.answers];
  late final _takeaway = TextEditingController(text: widget.start?.takeaway);
  final _fieldEnd = GlobalKey();
  late final AppLifecycleListener _life;
  var _speech = SpeechState.none;
  var _talk = _Talk.still;
  var _starting = false;
  var _ending = false;
  StreamSubscription<String>? _mic;
  var _busy = false;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    if (_answers.isEmpty) _answers.addAll([for (final _ in sessionStatements) null]);
    _takeaway.addListener(() => setState(() {}));
    _life = AppLifecycleListener(onResume: _recheckLoad);
    _checkSpeech();
  }

  @override
  void dispose() {
    _life.dispose();
    _mic?.cancel();
    _takeaway.dispose();
    super.dispose();
  }

  Future<void> _checkSpeech() async {
    try {
      final speech = await widget.dictation.state();
      if (mounted) setState(() => _speech = speech);
    } catch (e) {
      logCause('Diktieren geht hier nicht', e);
    }
  }

  Future<void> _dictate() async {
    if (_starting || _mic != null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _starting = true);
    var talk = _Talk.failed;
    try {
      if (_speech != SpeechState.ready) await _checkSpeech();
      talk = switch (_speech) {
        SpeechState.ready => await widget.dictation.ask() ? _Talk.still : _Talk.denied,
        SpeechState.unloaded => _Talk.unloaded,
        SpeechState.loading => _Talk.later,
        SpeechState.none => _Talk.failed,
      };
    } catch (e) {
      logCause('Diktieren nicht gestartet', e);
    }
    if (!mounted) return;
    setState(() {
      _starting = false;
      _talk = talk;
      if (talk == _Talk.still) _listen();
    });
  }

  void _listen() {
    final text = _takeaway.text;
    final at = _takeaway.selection.isValid ? _takeaway.selection.end : text.length;
    var heard = false;
    _ending = false;
    _mic = widget.dictation.listen().listen(
      (said) {
        heard = said.isNotEmpty;
        _takeaway.value = withSaid(text.substring(0, at), said, text.substring(at));
        if (_ending) return;
        setState(() => _talk = _Talk.hears);
        WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
      },
      onError: (Object off) => _micOff(switch (off) {
        MicOff.busy => _Talk.busy,
        MicOff.silent => _Talk.silent,
        MicOff.away => _Talk.away,
        MicOff.alarm => _Talk.alarm,
        _ => _Talk.failed,
      }),
      onDone: () => _micOff(heard ? _Talk.still : _Talk.nothing),
    );
  }

  void _follow() {
    final end = _fieldEnd.currentContext;
    if (end != null) Scrollable.ensureVisible(end, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
  }

  void _enough() {
    setState(() {
      _ending = true;
      _talk = _Talk.still;
    });
    widget.dictation.finish();
  }

  void _micOff(_Talk talk) {
    _mic?.cancel();
    setState(() {
      _mic = null;
      _talk = talk;
    });
  }

  Future<void> _load() async {
    setState(() => _talk = _Talk.loads);
    var load = SpeechLoad.failed;
    try {
      load = await widget.dictation.load();
    } catch (e) {
      logCause('Deutsch nicht geladen', e);
    }
    if (!mounted || _speech == SpeechState.ready) return;
    setState(() {
      if (load == SpeechLoad.ready) _speech = SpeechState.ready;
      _talk = switch (load) {
        SpeechLoad.ready => _Talk.loaded,
        SpeechLoad.later => _Talk.later,
        SpeechLoad.failed => _Talk.loadFailed,
      };
    });
  }

  Future<void> _recheckLoad() async {
    if (_talk != _Talk.loads) return;
    await _checkSpeech();
    if (!mounted || _talk != _Talk.loads) return;
    setState(
      () => _talk = switch (_speech) {
        SpeechState.ready => _Talk.loaded,
        SpeechState.loading => _Talk.later,
        SpeechState.unloaded => _Talk.unloaded,
        SpeechState.none => _Talk.failed,
      },
    );
  }

  String? get _line => switch (_talk) {
    _Talk.still || _Talk.hears => null,
    _Talk.denied => 'Kriegich darf das Mikrofon nicht nutzen.',
    _Talk.unloaded =>
      'Zum Diktieren braucht dein Handy noch Deutsch. Android lädt es einmal aus dem Internet. '
          'Was du sprichst, bleibt auf dem Handy.',
    _Talk.loads => 'Deutsch wird geladen. Das kann ein paar Minuten dauern.',
    _Talk.loaded => 'Deutsch ist da. Du kannst jetzt diktieren.',
    _Talk.later => 'Android lädt Deutsch, sobald es passt. Versuch es später noch mal.',
    _Talk.loadFailed => 'Das Laden hat nicht geklappt. Bist du mit dem Internet verbunden?',
    _Talk.nothing => 'Es war nichts zu hören.',
    _Talk.silent => 'Eine Weile war nichts zu hören, darum ist das Mikrofon aus.',
    _Talk.busy => 'Das Mikrofon wird gerade woanders gebraucht.',
    _Talk.alarm => 'Der Wecker klingelt gerade. Danach kannst du diktieren.',
    _Talk.away => 'Das Mikrofon ist aus. Tipp auf „Diktieren“, wenn du weitersprechen magst.',
    _Talk.failed => 'Das Diktieren klappt gerade nicht.',
  };

  Widget _dictation(TextTheme type) {
    Widget pill(IconData mark, String word, VoidCallback onTap) => OutlinedButton.icon(
      onPressed: _busy || _starting || _mic != null || _talk == _Talk.loads ? null : onTap,
      icon: Icon(mark, size: iconSize(context)),
      label: Text(word),
    );
    final line = _line;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        if (line != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(liveRegion: true, child: Text(line, style: type.bodyLarge)),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (_talk == _Talk.denied)
              pill(Icons.open_in_new_rounded, 'In Android öffnen', widget.dictation.openAppSettings),
            if (_talk case _Talk.unloaded || _Talk.loads || _Talk.loadFailed)
              pill(Icons.download_rounded, 'Deutsch laden', _load)
            else
              pill(Icons.mic_rounded, 'Diktieren', _dictate),
          ],
        ),
      ],
    );
  }

  Widget _micFoot(TextTheme type) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Icon(Icons.mic_rounded, size: iconSize(context, 24)),
          const SizedBox(width: 12),
          Expanded(child: Text('Das Mikrofon ist an. Sprich einfach los.', style: type.titleMedium)),
        ],
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _enough,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Fertig'),
      ),
    ],
  );

  Future<void> _finish(_Review? review) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.onSave(review);
      if (mounted) closeRoute(context, (review: review));
    } catch (e) {
      logCause('Rückblick nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final empty = _takeaway.text.trim().isEmpty && _answers.every((a) => a == null);
    final start = widget.start;
    final hears = _talk == _Talk.hears;

    final sheet = FormSheet(
      changed: _takeaway.text != (start?.takeaway ?? '') || _answers.indexed.any((a) => a.$2 != start?.answers[a.$1]),
      busy: _busy,
      failed: _failed,
      foot: hears
          ? _micFoot(type)
          : FilledButton.icon(
              onPressed: empty || _busy || _starting || _mic != null
                  ? null
                  : () => _finish((answers: _answers, takeaway: _takeaway.text.trim())),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(Icons.check_rounded, size: iconSize(context)),
              label: const Text('Speichern'),
            ),
      children: [
        Semantics(header: true, child: Text(sessionQuestion, style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text('${widget.appt.title}\n${apptWhen(widget.appt.at)}', style: soft),
        const SizedBox(height: 4),
        Text('Alles ist freiwillig.', style: soft),
        for (final (i, statement) in sessionStatements.indexed) ...[
          Padding(
            padding: const EdgeInsets.only(top: 20, bottom: 8),
            child: Semantics(header: true, child: Text(statement, style: type.titleMedium)),
          ),
          MoodPills(
            about: statement,
            words: sessionWords,
            picked: _answers[i],
            onPick: (v) => setState(() => _answers[i] = v),
          ),
        ],
        const Heading(takeawayQuestion),
        Semantics(
          label: takeawayQuestion,
          child: TextField(
            controller: _takeaway,
            readOnly: _mic != null,
            minLines: 2,
            maxLines: null,
            textCapitalization: TextCapitalization.sentences,
          ),
        ),
        if (hears)
          SizedBox(key: _fieldEnd, height: 24)
        else if (_speech != SpeechState.none || _talk != _Talk.still)
          _dictation(type),
        if (widget.start != null) ...[
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy || _starting || _mic != null ? null : () => _finish(null),
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('Eintrag löschen'),
            ),
          ),
        ],
      ],
    );
    return PopScope(
      onPopInvokedWithResult: (_, _) {
        if (_mic != null) _micOff(_Talk.away);
      },
      child: sheet,
    );
  }
}
