import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/passwords.dart';
import '../../sync/copy.dart' show Gaps;
import '../../sync/link.dart';
import '../../sync/sync.dart' show SyncEnd;
import '../../symbols.dart';
import '../../theme.dart';
import '../../update/update_screen.dart';
import '../settings/backup_sheet.dart';
import 'connect_parts.dart';
import 'key_steps.dart';
import 'link_labels.dart';
import 'login_screen.dart';
import 'passkey_offer.dart';
import 'secure.dart';
import 'server_scope.dart';

enum _Page { login, empty, offer, key, check, enter, ready, again, working, restarting, passkey }

const _nothingYet = 'Auf deinem Server liegt noch nichts zum Holen.';
const _unchanged = 'An deinen Einträgen hier hat sich nichts geändert.';
const _reserve =
    'Deine jetzigen Einträge bleiben mindestens 30 Tage als Reserve auf dem Handy. Selbst zurückholen kannst du sie '
    'nur mit einer eigenen Sicherung.';

// Anmelden und der Weg danach, bis der Abgleich läuft oder das Handy den Stand vom Server hat
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    this.email,
    this.fetching = false,
    this.now = DateTime.now,
    this.passwords = const Passwords(),
  });

  final String? email;
  // beim ersten Start sucht Mika seine Einträge und keine neue Sicherung
  final bool fetching;
  final DateTime Function() now;
  final Passwords passwords;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> with Secure {
  late final _scope = ServerScope.of(context);
  late var _email = widget.email;
  var _page = _Page.login;
  late Next _next;
  LinkRefused? _refused;
  var _stopping = false;
  // true: der Stand von diesem Handy soll gelten, null: noch nicht gewählt
  bool? _mine;
  var _passkey = false;
  Gaps? _gaps;
  Completer<bool>? _answer;
  late Future<void> Function() _retry;

  Link get _link => _scope.link;

  @override
  void initState() {
    super.initState();
    _link.progress.addListener(_follow);
  }

  @override
  void dispose() {
    _link.progress.removeListener(_follow);
    // sonst wartete Link für immer auf eine Antwort
    _answer?.complete(false);
    super.dispose();
  }

  // ob es noch ein Zurück gibt, hängt am Schritt
  void _follow() => setState(() {});

  void _to(_Page page, [LinkRefused? refused]) => setState(() {
    _page = page;
    _refused = refused;
    _gaps = null;
  });

  void _onNext(Next next) {
    _next = next;
    switch (next) {
      case SetUp():
        _to(_Page.offer);
      case NeedsKey():
        _to(_Page.enter);
      case Fetch():
        _to(_Page.ready);
      case Choose(:final phoneNewer, :final broken):
        // das Neueste kann gerade in einem defekten stehen
        _mine = broken > 0 ? null : phoneNewer;
        _to(_Page.ready);
      case NothingYet():
        _to(_Page.empty);
      case Continue():
        unawaited(_go(_link.resume, back: _Page.again));
    }
  }

  // läuft neben der Anmeldung her; ist die Antwort am Ende nicht da, gibt es kein Angebot
  Future<void> _askPasskey() async {
    _passkey = await widget.passwords.passkeys() && await _link.offersPasskey();
  }

  void _done() => _passkey ? _to(_Page.passkey) : _close();

  Future<void> _go(Future<SyncEnd?> Function() way, {required _Page back}) async {
    _retry = () => _go(way, back: back);
    _stopping = false;
    _to(_Page.working);
    try {
      final end = await way();
      // mit „Nebenbei weiter“ ist Mika schon beim Passkey
      if (!mounted || _page == _Page.passkey) return;
      end == null ? _to(back) : _finish(end);
    } on LinkRefused catch (e) {
      if (mounted && _page != _Page.passkey) _to(back, e);
    }
  }

  void _finish(SyncEnd end) {
    snack(context, switch (end) {
      SyncEnd.done => 'Deine Einträge sind gesichert.',
      _ => 'Der Abgleich ist an.',
    });
    _done();
  }

  void _close() => closeRoute(context, true);

  Future<void> _signInOnly() async {
    _to(_Page.working);
    try {
      await _link.signInOnly();
    } on LinkRefused catch (e) {
      if (!mounted) return;
      if (e.fault != LinkFault.keyUnreadable) return _to(_Page.offer, e);
      snack(context, 'Dein Handy konnte die Anmeldung nicht speichern. Versuch es mit einem neuen Code noch mal.');
      return _to(_Page.login);
    }
    if (!mounted) return;
    snack(context, 'Angemeldet.');
    _done();
  }

  Future<void> _take({bool withoutBroken = false}) async {
    _stopping = false;
    _to(_Page.working);
    try {
      final went = await _link.takeServer(
        ask: _askTake,
        onSwitched: () {
          if (mounted) _to(_Page.restarting);
        },
        withoutBroken: withoutBroken,
      );
      if (!went && mounted) _to(_Page.ready);
    } on LinkRefused catch (e) {
      if (mounted) _to(_Page.ready, e);
    }
  }

  // was auf der Seite davor schon stand, braucht keine zweite Frage
  Future<bool> _askTake(Gaps gaps) async {
    final told = gaps.unsent == 0 || gaps.unsent == _server.waiting;
    return gaps.left.isEmpty && gaps.cleared.isEmpty && told || await _ask(gaps);
  }

  Future<bool> _ask(Gaps gaps) {
    if (!mounted) return Future.value(false);
    setState(() => _gaps = gaps);
    return (_answer = Completer<bool>()).future;
  }

  void _say(bool yes) {
    setState(() => _gaps = null);
    _answer?.complete(yes);
    _answer = null;
  }

  Future<void> _send() => _go(() => _link.sendPhone(ask: _ask), back: _Page.ready);

  void _stop() {
    setState(() => _stopping = true);
    _link.stop();
  }

  Stand get _server => switch (_next) {
    Fetch(:final server) || Choose(:final server) => server,
    _ => throw StateError('kein Stand'),
  };

  int get _broken => switch (_next) {
    Fetch(:final broken) || Choose(:final broken) => broken,
    _ => 0,
  };

  LinkStep? get _step => _page == _Page.working ? _link.progress.value?.step : null;

  // vor der Übernahme lässt sich alles abbrechen
  bool get _stoppable => _step == LinkStep.reading || _step == LinkStep.copying;

  bool get _leavable => switch (_page) {
    _Page.login || _Page.empty || _Page.offer || _Page.enter || _Page.again => true,
    _Page.ready => _refused?.fault != LinkFault.broken,
    _Page.working => _step == LinkStep.sending,
    _Page.key || _Page.check || _Page.restarting || _Page.passkey => false,
  };

  void _back() {
    if (_gaps != null) return _say(false);
    switch (_page) {
      case _Page.key:
        _to(_Page.offer);
      case _Page.check:
        _to(_Page.key);
      case _Page.ready:
        _to(_Page.ready);
      case _Page.working when _stoppable:
        _stop();
      case _Page.passkey:
        _close();
      default:
    }
  }

  void _left() {
    // beim Senden gilt dieses Handy schon, und auf der ersten Seite ist noch niemand angemeldet
    if (_page != _Page.login && _page != _Page.working) _link.cancel().ignore();
  }

  @override
  Widget build(BuildContext context) {
    final fixed = _page == _Page.restarting || _page == _Page.working && !_stoppable && !_leavable;
    return PopScope<Object?>(
      canPop: _leavable && _gaps == null,
      onPopInvokedWithResult: (popped, done) {
        if (!popped) return _back();
        if (done != true) _left();
      },
      child: _page == _Page.login
          ? LoginScreen(
              _link,
              email: _email,
              now: widget.now,
              passwords: widget.passwords,
              onDone: (next, email, {required passkey}) {
                _email = email;
                _passkey = false;
                if (!passkey) unawaited(_askPasskey());
                _onNext(next);
              },
            )
          : Scaffold(
              appBar: AppBar(title: Text(_title), automaticallyImplyLeading: !fixed, titleSpacing: fixed ? 20 : null),
              body: SingleChildScrollView(
                // jede Seite fängt oben an
                key: ValueKey((_page, _gaps != null)),
                padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
                child: _body(),
              ),
            ),
    );
  }

  String get _title => switch (_page) {
    _Page.empty when widget.fetching => 'Vom Server holen',
    _Page.offer => 'Einträge sichern',
    _Page.key || _Page.enter => 'Dein Schlüssel',
    _Page.check => 'Schlüssel prüfen',
    _Page.restarting => 'Gleich fertig',
    _Page.passkey => 'Passkey',
    _ => switch (_next) {
      SetUp() || Continue() || NothingYet() => 'Einträge sichern',
      Choose() => 'Welcher Stand?',
      Fetch() || NeedsKey() => 'Vom Server holen',
    },
  };

  Widget _body() => switch ((_page, _gaps, _next)) {
    (_, final gaps?, _) => _gapsPage(gaps),
    _ when _dead(_refused?.fault) => _deadEnd(_refused!),
    (_Page.offer, _, _) => _offer(),
    (_Page.empty, _, _) => _empty(),
    (_Page.key, _, SetUp(:final groups)) => _key(groups),
    (_Page.check, _, final SetUp next) => KeyCheck(
      next,
      onFit: () => _go(_link.setUp, back: _Page.again),
      onShow: () => _to(_Page.key),
    ),
    (_Page.enter, _, NeedsKey(:final unreadable)) => KeyEntry(
      _link,
      unreadable: unreadable,
      now: widget.now,
      onNext: _onNext,
    ),
    (_Page.restarting, _, _) => const Say(
      'Kriegich schließt sich kurz und öffnet sich wieder. Wenn nicht, tipp auf das Symbol. '
      'Erst dann sind deine Erinnerungen wieder gestellt.',
    ),
    (_Page.passkey, _, _) => PasskeyOffer(_link, onDone: _close, now: widget.now, passwords: widget.passwords),
    (_Page.working, _, _) => _working(),
    (_Page.again, _, _) => _column([
      ..._fault(),
      Acts([blackPill(context, 'Noch mal versuchen', Icons.refresh_rounded, _retry)]),
    ]),
    (_, _, Choose(:final phone, :final server)) => _choice(phone, server),
    _ => _fetch(),
  };

  Widget _column(List<Widget> parts) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: parts);

  Widget _strong(String text) => Text(text, style: Theme.of(context).textTheme.titleMedium);

  List<Widget> _fault() => switch (_refused) {
    null => const [],
    LinkRefused(fault: LinkFault.paused) when _stopping => const [Say('Abgebrochen. $_unchanged')],
    final refused => [
      Say(faultLine(refused, widget.now())),
      if (refused.fault == LinkFault.failed && refused.cause != null)
        Text(
          'Fehler: ${refused.cause}',
          style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
        ),
      const Soft(_unchanged),
    ],
  };

  // ein anderes Handy hat hier angefangen, aber noch nichts hochgeladen
  Widget _empty() => _column([
    _strong(widget.fetching ? _nothingYet : 'Ein anderes Handy hat auf deinem Server schon angefangen.'),
    const Say(
      'Vielleicht sichert das andere Handy gerade zum ersten Mal. Öffne Kriegich dort mit Netz und warte einen '
      'Moment. Dann melde dich hier noch mal an.',
    ),
    const Soft('Fängst du mit diesem Handy an, sichert das andere nichts mehr.'),
    Acts([
      blackPill(context, 'Neu anmelden', Icons.login_rounded, _again),
      greyPill(
        context,
        'Mit diesem Handy anfangen',
        Icons.smartphone_rounded,
        () => _go(_link.resume, back: _Page.again),
      ),
    ]),
  ]);

  void _again() {
    _link.cancel().ignore();
    _to(_Page.login);
  }

  Widget _offer() => _column([
    ..._fault(),
    if (widget.fetching) _strong(_nothingYet),
    const Say(
      'Kriegich kann deine Einträge laufend auf deinem Server sichern. Ist das Handy einmal weg, holst du sie dir auf '
      'einem neuen zurück.',
    ),
    const Soft('Verschlüsselt wird schon hier. Dein Server kann nichts davon lesen.'),
    const Soft(notIncluded),
    const Soft('Willst du nur dein Essen fotografieren, reicht „Nur anmelden“.'),
    Acts([
      blackPill(context, 'Abgleich einschalten', Icons.sync_rounded, () => _to(_Page.key)),
      greyPill(context, 'Nur anmelden', Icons.login_rounded, _signInOnly),
    ]),
  ]);

  Widget _key(List<String> groups) => _column([
    const Say(keyNeeded),
    KeyCard(groups),
    const Soft('Liegt auch dein Passwort im Passwortmanager, ist der Zettel der sicherere Ort.'),
    Acts([blackPill(context, 'Aufgeschrieben', Icons.edit_rounded, () => _to(_Page.check))]),
  ]);

  Widget _working() => _column([
    if (_stopping) const Say('Wird abgebrochen …') else Under(_link),
    if (_stoppable) Acts([greyPill(context, 'Abbrechen', Icons.close_rounded, _stopping ? null : _stop)]),
    if (_step == LinkStep.sending) Acts([greyPill(context, 'Nebenbei weiter', Icons.arrow_forward_rounded, _done)]),
  ]);

  static bool _dead(LinkFault? fault) => switch (fault) {
    LinkFault.newer || LinkFault.signInAgain || LinkFault.broken || LinkFault.allBroken => true,
    _ => false,
  };

  // hier hilft kein zweiter Versuch auf demselben Weg
  Widget _deadEnd(LinkRefused refused) {
    final p = Palette.of(context);
    return _column([
      ..._fault(),
      Acts(switch (refused.fault) {
        LinkFault.newer => [
          if (_scope.updates case final updates?)
            FilledButton.icon(
              onPressed: () => openUpdates(context, updates),
              icon: Symbol(Sym.update, size: iconSize(context), ink: p.onPill, spark: p.pill),
              label: const Text('Nach Update suchen'),
            ),
        ],
        LinkFault.signInAgain => [blackPill(context, 'Neu anmelden', Icons.login_rounded, _again)],
        LinkFault.broken => [
          blackPill(
            context,
            withoutThem(refused.count),
            Icons.cloud_download_rounded,
            () => _take(withoutBroken: true),
          ),
          greyPill(context, 'Zurück', Icons.arrow_back_rounded, _back),
        ],
        _ => [greyPill(context, 'Zurück', Icons.arrow_back_rounded, _back)],
      }),
    ]);
  }

  Widget _fetch() {
    final server = _server;
    final missing = missingLine(server.waiting);
    final unopened = server.count == 0 && _broken > 0;
    return _column([
      ..._fault(),
      _strong(
        [
          unopened
              ? 'Auf deinem Server lässt sich kein Eintrag öffnen.'
              : 'Auf deinem Server: ${entries(server.count)}.',
          if (server.last case final last?) 'Letzter Eintrag: ${moment(last, widget.now())}.',
        ].join(' '),
      ),
      if (_broken > 0) Say(brokenThere(_broken)),
      if (!unopened) Say([?missing, 'Was du danach auf dem alten Handy eingetragen hast, fehlt hier.'].join(' ')),
      if (missing != null && !unopened) const Soft(_openOther),
      const Soft('Ab dann sichert dieses Handy deine Einträge, das alte nicht mehr.'),
      const Soft(
        '$notIncluded Brauchst du die Fotos, die Gesundheitsakte oder die Hausapotheke, spiel zuerst die '
        'Sicherungsdatei ein. Kalender und Wecker stellst du auf einem neuen Handy neu ein.',
      ),
      Acts([blackPill(context, 'Vom Server holen', Icons.cloud_download_rounded, _take)]),
    ]);
  }

  Widget _choice(Stand phone, Stand server) {
    final lost = switch (phone.waiting) {
      0 => 'Was nur auf diesem Handy steht, fehlt danach.',
      null => 'Was nur auf diesem Handy steht, fehlt danach. Vielleicht ist etwas dabei, das noch nicht gesichert ist.',
      _ => 'Was nur auf diesem Handy steht, fehlt danach. Dazu gehört, was noch nicht gesichert ist.',
    };
    return _column([
      ..._fault(),
      const Say('Auf deinem Server und auf diesem Handy steht nicht dasselbe. Welcher Stand soll gelten?'),
      Column(
        children: [
          StandCard(
            name: 'Vom Server',
            stand: server,
            broken: _broken,
            open: missingLine(server.waiting),
            on: _mine == false,
            now: widget.now(),
            onTap: () => setState(() => _mine = false),
          ),
          StandCard(
            name: 'Von diesem Handy',
            stand: phone,
            open: switch (phone.waiting) {
              0 => null,
              null => 'Ob davon etwas noch nicht gesichert ist, weiß Kriegich nicht.',
              final n => unsaved(n),
            },
            on: _mine == true,
            now: widget.now(),
            onTap: () => setState(() => _mine = true),
          ),
        ],
      ),
      if (_mine == null)
        const Say('Tipp auf einen der beiden Stände.')
      else if (_mine!) ...[
        _strong('Was nur auf dem Server steht, gilt danach nicht mehr.'),
        const Soft('Der Stand vom Server bleibt mindestens 30 Tage als Reserve auf diesem Handy.'),
      ] else ...[
        _strong(lost),
        const Soft('$_reserve Gesundheitsakte, Hausapotheke, Wege und Wecker auf diesem Handy bleiben, wie sie sind.'),
      ],
      const Soft('Läuft Kriegich noch auf einem anderen Handy, sichert es danach nichts mehr.'),
      Acts([
        blackPill(context, 'Diesen Stand nehmen', Icons.check_rounded, switch (_mine) {
          null => null,
          true => _send,
          false => _take,
        }),
        if (_mine == false)
          OutlinedButton.icon(
            onPressed: () => showBackupSheet(context, _link.syncer.db),
            icon: Symbol(
              Sym.backup,
              size: iconSize(context),
              ink: Palette.of(context).ink,
              spark: Palette.of(context).chip,
            ),
            label: const Text('Erst Sicherung speichern'),
          ),
      ]),
    ]);
  }

  static const _openOther =
      'Hast du das andere Handy noch, öffne Kriegich dort mit Netz und warte einen Moment. Dann fehlt nichts.';

  Widget _gapsPage(Gaps gaps) {
    final sending = _next is Choose && _mine!;
    return _column([
      _strong(sending ? 'Nicht alles vom Server passt in die Reserve.' : 'Nicht alles kommt mit.'),
      for (final line in gapLines(gaps)) Say(line),
      if (gaps.unsent != 0) const Soft(_openOther),
      const Soft('Bisher ist nichts geändert.'),
      Acts([
        blackPill(
          context,
          sending ? 'Trotzdem hochladen' : 'Trotzdem holen',
          sending ? Icons.cloud_upload_rounded : Icons.cloud_download_rounded,
          () => _say(true),
        ),
        greyPill(context, 'Noch nicht', Icons.close_rounded, () => _say(false)),
      ]),
    ]);
  }
}
