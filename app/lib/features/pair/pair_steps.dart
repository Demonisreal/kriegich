import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart' show PairRow;
import '../../pair/ledger.dart';
import '../../pair/together.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import '../account/connect_parts.dart';
import '../account/secure.dart';
import '../food/in_shop.dart' show things;
import '../food/share_list.dart';
import '../shell/suggestions.dart';
import 'code_picture.dart';
import 'pair.dart';

const _names = ['Zuhause', 'Familie', 'Freunde', 'Nachbarn'];

enum _Step { name, home, pick, code, done }

// die Fragen beim Verbinden; inviting fragt vor dem Code, sonst steht die Verbindung schon
class PairSteps extends StatefulWidget {
  const PairSteps(this.together, {super.key, required this.inviting, this.pair});

  final Together together;
  final bool inviting;
  // eine Einladung, die noch offen ist, dann geht es gleich mit dem Code weiter
  final PairRow? pair;

  @override
  State<PairSteps> createState() => _PairStepsState();
}

class _PairStepsState extends State<PairSteps> {
  late var _step = widget.inviting && widget.pair != null ? _Step.code : _Step.name;
  final _name = TextEditingController();
  bool? _sameHome;
  List<ListRow> _open = const [];
  // geteilt wird nur, was hier angetippt wird
  var _on = <String>{};
  String? _code;
  String? _trouble;
  bool _busy = false;
  int _over = 0;

  Together get _together => widget.together;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = await _together.db.shoppingList();
      if (!mounted) return;
      setState(
        () => _open = [
          for (final (row, g) in list)
            if (row.doneAt == null) (row, g),
        ],
      );
    } catch (e) {
      logCause('Liste zum Teilen nicht geladen', e);
    }
  }

  void _to(_Step step) => setState(() {
    _step = step;
    _trouble = null;
  });

  Future<void> _finish() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _trouble = null;
    });
    try {
      final label = _name.text.trim();
      if (widget.inviting) {
        final made = await _together.invite(label: label, sameHome: _sameHome!, ids: _on);
        _code = made.code;
        _over = made.over;
      } else {
        _over = await _together.settleIn(label: label, sameHome: _sameHome!, ids: _on);
      }
      if (mounted) _to(widget.inviting ? _Step.code : _Step.done);
    } catch (e) {
      logCause('Verbinden gescheitert', e);
      if (!mounted) return;
      // die Einladung steht schon, nur der Code kam nicht an
      final pair = await _together.ledger.pair();
      if (!mounted) return;
      if (widget.inviting && pair?.state == PairState.waiting) return _to(_Step.code);
      setState(() => _trouble = pairRefusal(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _back() => _to(_Step.values[_step.index - 1]);

  @override
  Widget build(BuildContext context) {
    final asking = _step == _Step.home || _step == _Step.pick;
    return PopScope(
      canPop: !asking && !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy) _back();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text(pairHeading)),
        body: SafeArea(
          child: ListView(
            key: ValueKey(_step),
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24) + sideInset(context),
            children: switch (_step) {
              _Step.name => _askName(),
              _Step.home => _askHome(),
              _Step.pick => _askPicks(),
              _Step.code => [PairCode(_together, code: _code, onDone: () => _to(_Step.done))],
              _Step.done => _ready(),
            },
          ),
        ),
      ),
    );
  }

  Widget _title(String text) =>
      Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.headlineSmall));

  List<Widget> _askName() => [
    if (!widget.inviting) ...[const Say('Verbunden. Es fehlen noch drei Antworten.'), const SizedBox(height: 16)],
    _title('Wie heißt die Person bei dir?'),
    const SizedBox(height: 4),
    const Soft('Das steht nur auf deinem Handy.'),
    const SizedBox(height: 16),
    FillChips(names: _names, text: _name),
    Semantics(
      label: 'Name',
      child: TextField(
        controller: _name,
        maxLength: 30,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(hintText: 'Eigener Name', counterText: ''),
      ),
    ),
    const SizedBox(height: 16),
    Acts([
      blackPill(
        context,
        'Weiter',
        Icons.arrow_forward_rounded,
        _name.text.trim().isEmpty ? null : () => _to(_Step.home),
      ),
    ]),
  ];

  List<Widget> _askHome() {
    Widget answer(String word, IconData mark, bool same) => PickChip(
      word,
      mark: mark,
      selected: _sameHome == same,
      onSelected: (_) {
        _sameHome = same;
        _to(_Step.pick);
      },
    );
    return [
      _title('Kauft ihr für denselben Haushalt ein?'),
      const SizedBox(height: 4),
      const Soft('Bei Ja zählt auch als zu Hause, was die andere Person abhakt.'),
      const SizedBox(height: 16),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [answer('Ja', Icons.home_rounded, true), answer('Nein', Icons.call_split_rounded, false)],
      ),
    ];
  }

  List<Widget> _askPicks() => [
    _title('Was davon soll gemeinsam werden?'),
    const SizedBox(height: 4),
    Soft(
      _open.isEmpty
          ? 'Deine Liste ist gerade leer. Später wählst du bei jeder Sache, ob sie gemeinsam ist.'
          : 'Alles ohne Haken bleibt nur bei dir.',
    ),
    const SizedBox(height: 8),
    PickRows(picks: listPicks(_open), on: _on, onChanged: (on) => setState(() => _on = on)),
    const SizedBox(height: 16),
    if (_trouble case final trouble?) ...[Say(trouble), const SizedBox(height: 12)],
    Acts([
      blackPill(
        context,
        _open.isEmpty
            ? 'Weiter'
            : _on.isEmpty
            ? 'Nichts davon'
            : '${things(_on.length)} teilen',
        _on.isEmpty ? Icons.arrow_forward_rounded : Icons.group_rounded,
        _busy ? null : _finish,
      ),
      if (_on.length < _open.length)
        greyPill(
          context,
          'Alle anhaken',
          Icons.done_all_rounded,
          _busy ? null : () => setState(() => _on = {for (final (row, _) in _open) row.id}),
        ),
    ]),
  ];

  List<Widget> _ready() => [
    _title('Verbunden.'),
    const SizedBox(height: 4),
    const Soft('Neues kommt, wenn Kriegich offen ist.'),
    if (_over > 0) ...[const SizedBox(height: 12), Soft('$listFull ${things(_over)} bleiben nur bei dir.')],
    const SizedBox(height: 16),
    Acts([
      blackPill(context, 'Zur Einkaufsliste', Icons.shopping_cart_rounded, () => closeRoute<bool>(context, true)),
      greyPill(context, 'Fertig', Icons.check_rounded, () => closeRoute<bool>(context, false)),
    ]),
  ];
}

// der Code und danach die Frage, ob die richtige Person beigetreten ist
class PairCode extends StatefulWidget {
  const PairCode(this.together, {super.key, this.code, required this.onDone});

  final Together together;
  final String? code;
  final VoidCallback onDone;

  // so lange gilt er auf dem Server
  static const lasts = Duration(minutes: 10);
  static const often = Duration(seconds: 5);

  @override
  State<PairCode> createState() => _PairCodeState();
}

class _PairCodeState extends State<PairCode> with Secure {
  late String? _code = widget.code;
  String? _trouble;
  bool _old = false;
  bool _busy = false;
  Timer? _end;
  late final Timer _look;
  late final AppLifecycleListener _life;
  bool _front = true;

  Together get _together => widget.together;

  @override
  void initState() {
    super.initState();
    _together.addListener(_seen);
    _life = AppLifecycleListener(onHide: () => _front = false, onShow: () => _front = true);
    _look = Timer.periodic(PairCode.often, (_) {
      if (_front && !_together.joined) unawaited(_together.run());
    });
    if (_code == null) {
      unawaited(_fetch());
    } else {
      _count();
    }
  }

  @override
  void dispose() {
    _together.removeListener(_seen);
    _life.dispose();
    _look.cancel();
    _end?.cancel();
    super.dispose();
  }

  void _seen() => setState(() {});

  void _count() {
    _end?.cancel();
    _end = Timer(PairCode.lasts, () => setState(() => _old = true));
  }

  Future<void> _fetch() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _trouble = null;
    });
    try {
      final code = await _together.inviteAgain();
      if (!mounted) return;
      _count();
      setState(() {
        _code = code;
        _old = false;
      });
    } catch (e) {
      // inzwischen ist jemand beigetreten
      if (e case ApiError(code: 'pair_taken')) return await _together.run();
      logCause('Kein Code zum Einladen', e);
      if (mounted) setState(() => _trouble = pairRefusal(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _answer(Future<void> Function() act, VoidCallback after) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await act();
      if (mounted) after();
    } catch (e) {
      logCause('Verbindung nicht bestätigt', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    if (_together.joined) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            liveRegion: true,
            child: Text('Steht auf dem anderen Handy jetzt auch „Verbunden“?', style: type.headlineSmall),
          ),
          const SizedBox(height: 4),
          const Soft(
            'Erst nach deinem Ja geht etwas von deiner Liste hinaus. '
            'Steht dort „Dieser Code gilt nicht“, tippe auf „Nein, beenden“.',
          ),
          const SizedBox(height: 16),
          Acts([
            blackPill(
              context,
              'Ja',
              Icons.check_rounded,
              _busy ? null : () => _answer(_together.confirm, widget.onDone),
            ),
            greyPill(
              context,
              'Nein, beenden',
              Icons.link_off_rounded,
              _busy ? null : () => _answer(_together.leave, () => closeRoute<bool>(context, false)),
            ),
          ]),
        ],
      );
    }
    final code = _old ? null : _code;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text('Zeig diesen Code', style: type.headlineSmall)),
        const SizedBox(height: 4),
        if (code != null) ...[
          const SizedBox(height: 12),
          CodePicture(code),
          const SizedBox(height: 16),
          const Soft(
            'Lass ihn die andere Person in Kriegich scannen, unter „Zu zweit“ und „Einladung scannen“. '
            'Er gilt 10 Minuten und nur einmal. Schick ihn nicht weiter.',
          ),
        ] else ...[
          Say(_trouble ?? (_old ? 'Der Code ist abgelaufen.' : 'Der Code wird geholt.')),
          const SizedBox(height: 16),
          if (_trouble != null || _old)
            Acts([blackPill(context, 'Neuen Code zeigen', Icons.qr_code_rounded, _busy ? null : _fetch)]),
        ],
      ],
    );
  }
}
