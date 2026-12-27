import 'dart:async';

import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart' show newId;
import '../../data/key.dart' show KeyUnreadable;
import '../../theme.dart';
import '../../tv/jellyfin.dart';
import '../../tv/seerr.dart';
import '../../tv/tv_net.dart';
import '../../tv/tv_store.dart';
import '../account/secure.dart';
import '../shell/section_page.dart' show Panel;
import '../shell/suggestions.dart' show MarkedChip;
import 'tv.dart';

typedef TvDial = JellyfinClient Function(Uri base, String deviceId);
typedef SeerrDial = SeerrClient Function(Uri base);

// leer, wenn build.json nichts vorgibt
const _jellyfinUrl = String.fromEnvironment('JELLYFIN_URL');
const _seerrUrl = String.fromEnvironment('SEERR_URL');

const _notKept = 'Dein Handy konnte die Anmeldung nicht speichern. Versuch es noch mal.';

class TvConnectScreen extends StatelessWidget {
  const TvConnectScreen({super.key, this.old, this.offered = _jellyfinUrl, this.dial = JellyfinClient.new});

  // der abgelaufene Zugang, seine Adresse gilt meist noch
  final TvAccess? old;
  final String offered;
  final TvDial dial;

  @override
  Widget build(BuildContext context) => ConnectScreen(
    service: 'Jellyfin',
    address: old?.base,
    offered: offered,
    dial: (base) => dial(base, old?.deviceId ?? newId()),
    keep: writeTvAccess,
    fault: tvFault,
  );
}

class SeerrConnectScreen extends StatelessWidget {
  const SeerrConnectScreen({super.key, this.old, this.offered = _seerrUrl, this.dial = SeerrClient.new});

  final SeerrAccess? old;
  final String offered;
  final SeerrDial dial;

  @override
  Widget build(BuildContext context) => ConnectScreen(
    service: 'Seerr',
    address: old?.base,
    offered: offered,
    dial: dial,
    keep: writeSeerrAccess,
    fault: seerrFault,
  );
}

// schließt mit true, sobald verbunden ist; auch bei Seerr gelten Zahl, Name und Passwort aus Jellyfin
class ConnectScreen<A> extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.service,
    this.address,
    this.offered = '',
    required this.dial,
    required this.keep,
    required this.fault,
  });

  final String service;
  final Uri? address;
  // leer heißt: keine mitgegeben
  final String offered;
  final TvSignIn<A> Function(Uri base) dial;
  final Future<void> Function(A access) keep;
  final String Function(TvHitch hitch) fault;

  @override
  State<ConnectScreen<A>> createState() => _ConnectScreenState<A>();
}

class _ConnectScreenState<A> extends State<ConnectScreen<A>> with Secure {
  late final _address = TextEditingController(text: widget.address?.toString() ?? widget.offered);
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  late final AppLifecycleListener _life;

  TvSignIn<A>? _client;
  QuickCode? _quick;
  // hört auf, nach der Zahl zu fragen
  Completer<void>? _stop;
  var _byPassword = false;
  var _quickOff = false;
  var _shown = false;
  var _busy = false;
  String? _fault;
  TvHitch? _hitch;

  @override
  void initState() {
    super.initState();
    // die Zahl tippt Mika in einer anderen App ein, solange bricht Android die Verbindung vielleicht ab
    _life = AppLifecycleListener(
      onResume: () {
        if (_quick case final quick? when !_byPassword) {
          if (_hitch == TvHitch.unreachable || _hitch == TvHitch.homeOnly) unawaited(_wait(quick));
        }
      },
    );
  }

  @override
  void dispose() {
    _halt();
    _life.dispose();
    _address.dispose();
    _name.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _halt() {
    _stop?.complete();
    _stop = null;
  }

  static String _bare(String address) => address.trim().replaceAll(RegExp(r'^https://|/$'), '');

  bool get _offers => widget.offered.isNotEmpty && _bare(_address.text) != _bare(widget.offered);

  void _say(TvHitch? hitch) {
    _hitch = hitch;
    _fault = hitch == null
        ? null
        : [widget.fault(hitch), if (hitch == TvHitch.unencrypted && _offers) 'Nimm die unter dem Feld.'].join(' ');
    if (hitch == TvHitch.quickOff) _byPassword = _quickOff = true;
  }

  // eine andere Adresse, dort gilt die Zahl nicht
  void _retyped(String _) {
    if (_client == null && _fault == null) return;
    _halt();
    setState(() {
      _client = null;
      _quick = null;
      _byPassword = _quickOff = false;
      _say(null);
    });
  }

  void _takeOffered() {
    // die Tastatur verdeckte sonst „Verbinden“
    FocusManager.instance.primaryFocus?.unfocus();
    _address.text = widget.offered;
    _retyped(widget.offered);
    unawaited(SemanticsService.sendAnnouncement(View.of(context), 'Adresse eingesetzt.', TextDirection.ltr));
  }

  Future<void> _start() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    if (_address.text.trim().isEmpty) return setState(() => _fault = 'Trag die Adresse von ${widget.service} ein.');
    setState(() {
      _busy = true;
      _quick = null;
      _say(null);
    });
    try {
      final client = widget.dial(tvBase(_address.text));
      final quick = await client.quickStart();
      if (!mounted) return;
      _client = client;
      setState(() {
        _quick = quick;
        _byPassword = _quickOff = false;
      });
      unawaited(_wait(quick));
    } on TvError catch (e) {
      if (!mounted) return;
      setState(() {
        _say(e.hitch);
        if (_quickOff) _client = widget.dial(tvBase(_address.text));
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _wait(QuickCode quick) async {
    _halt();
    final stop = _stop = Completer<void>();
    setState(() => _say(null));
    final client = _client!;
    try {
      final access = await client.quickWait(quick, stop: stop.future);
      if (access != null) await _keep(client, access);
    } on TvError catch (e) {
      if (mounted && _stop == stop) setState(() => _say(e.hitch));
    }
  }

  Future<void> _login() async {
    if (_busy) return;
    if (_name.text.trim().isEmpty) return setState(() => _fault = 'Trag deinen Namen in Jellyfin ein.');
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _say(null);
    });
    final client = _client!;
    try {
      await _keep(client, await client.login(_name.text.trim(), _password.text));
    } on TvError catch (e) {
      if (mounted) setState(() => _say(e.hitch));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _keep(TvSignIn<A> client, A access) async {
    // wer inzwischen zurück ist, wollte nicht mehr
    if (mounted && ModalRoute.of(context)!.isActive) {
      try {
        await widget.keep(access);
        if (mounted) closeRoute(context, true);
        return;
      } on KeyUnreadable catch (e) {
        logCause('Zugang zu ${widget.service} nicht gespeichert', e);
        if (mounted) {
          setState(() {
            _quick = null;
            _fault = _notKept;
          });
        }
      }
    }
    // sonst bliebe dort eine Anmeldung, von der hier niemand weiß
    try {
      await client.logout(access);
    } on TvError catch (e) {
      logCause('Von ${widget.service} nicht abgemeldet', e);
    }
  }

  void _swap() {
    _halt();
    setState(() {
      _byPassword = !_byPassword;
      _say(null);
    });
    if (!_byPassword) unawaited(_quick == null ? _start() : _wait(_quick!));
  }

  Widget _wide(String word, IconData icon, VoidCallback onPressed) => FilledButton.icon(
    onPressed: _busy ? null : onPressed,
    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  Widget _more(String word, IconData icon, VoidCallback onPressed) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: _busy ? null : onPressed,
      style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final line = _busy ? (_byPassword ? 'Wird angemeldet …' : 'Ich verbinde mich …') : _fault;
    final said = line == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Semantics(liveRegion: true, child: Text(line, style: Theme.of(context).textTheme.bodyLarge)),
          );
    return Scaffold(
      appBar: AppBar(title: Text('${widget.service} verbinden')),
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Heading('Adresse von ${widget.service}'),
            Semantics(
              label: 'Adresse von ${widget.service}',
              child: TextField(
                controller: _address,
                enabled: !_busy,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                autofillHints: null,
                textInputAction: TextInputAction.go,
                onChanged: _retyped,
                onSubmitted: (_) => _start(),
              ),
            ),
            ListenableBuilder(
              listenable: _address,
              builder: (_, _) => _offers && !_busy
                  ? Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: MarkedChip(
                          Icons.home_outlined,
                          widget.offered,
                          spoken: '${widget.offered} einsetzen',
                          onPressed: _takeOffered,
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            if (_byPassword)
              ..._passwordPart(said)
            else if (_quick case final quick?)
              ..._codePart(quick, said)
            else ...[
              ?said,
              const SizedBox(height: 16),
              _wide('Verbinden', Icons.link_rounded, _start),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _codePart(QuickCode quick, Widget? said) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final expired = _hitch == TvHitch.codeExpired;
    return [
      const SizedBox(height: 20),
      if (!expired)
        Panel(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Gib diese Zahl in Jellyfin unter Quick Connect ein.', style: type.bodyLarge),
              const SizedBox(height: 10),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  quick.code,
                  // sonst läse TalkBack eine sechsstellige Zahl vor
                  semanticsLabel: quick.code.split('').join(' '),
                  style: type.displaySmall!.copyWith(
                    fontSize: 40,
                    letterSpacing: 4,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              if (said == null) ...[
                const SizedBox(height: 10),
                Text('Ich warte, bis du sie eingegeben hast.', style: type.bodyMedium!.copyWith(color: p.inkSoft)),
              ],
            ],
          ),
        ),
      ?said,
      if (expired) ...[
        const SizedBox(height: 16),
        _wide('Neue holen', Icons.refresh_rounded, _start),
      ] else if (_hitch != null) ...[
        const SizedBox(height: 16),
        _wide('Noch mal versuchen', Icons.refresh_rounded, () => _wait(quick)),
      ],
      const SizedBox(height: 4),
      _more('Lieber mit Passwort', Icons.password_rounded, _swap),
    ];
  }

  List<Widget> _passwordPart(Widget? said) => [
    if (_quickOff && _hitch == TvHitch.quickOff) ?said,
    const Heading('Name in Jellyfin'),
    Semantics(
      label: 'Name in Jellyfin',
      child: TextField(
        controller: _name,
        enabled: !_busy,
        autocorrect: false,
        enableSuggestions: false,
        // sonst ersetzte er im Passwortmanager den Zugang zum eigenen Server
        autofillHints: null,
        textInputAction: TextInputAction.next,
        onEditingComplete: _passwordFocus.requestFocus,
      ),
    ),
    const Heading('Passwort'),
    Semantics(
      label: 'Passwort',
      child: TextField(
        controller: _password,
        focusNode: _passwordFocus,
        enabled: !_busy,
        obscureText: !_shown,
        // sichtbar getippt soll es die Tastatur auch nicht lernen
        keyboardType: _shown ? TextInputType.visiblePassword : TextInputType.text,
        autocorrect: false,
        enableSuggestions: false,
        autofillHints: null,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _login(),
      ),
    ),
    _more(
      _shown ? 'Passwort verbergen' : 'Passwort zeigen',
      _shown ? Icons.visibility_off_rounded : Icons.visibility_rounded,
      () => setState(() => _shown = !_shown),
    ),
    if (_hitch != TvHitch.quickOff) ?said,
    const SizedBox(height: 16),
    _wide('Anmelden', Icons.login_rounded, _login),
    if (!_quickOff) _more('Lieber mit der Zahl', Icons.pin_outlined, _swap),
  ];
}
