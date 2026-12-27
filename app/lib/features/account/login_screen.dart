import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/passwords.dart';
import '../../sync/link.dart';
import '../../theme.dart';
import '../history/form_sheet.dart' show AskLine, leadTo;
import 'link_labels.dart';
import 'secure.dart';

const _passkeyFailed = 'Mit dem Passkey hat es nicht geklappt. Melde dich mit E-Mail, Passwort und Code an.';

enum _Field { email, password, code }

String _hintFor(LinkRefused refused, {required bool spare, required DateTime now}) => switch (refused.fault) {
  LinkFault.badLogin when spare => 'E-Mail, Passwort oder Ersatzcode stimmen nicht. Jeder Ersatzcode geht nur einmal.',
  // was davon nicht stimmt, sagt der Server mit Absicht nicht
  LinkFault.badLogin => _clockHint(refused.at, now) ?? faultLine(refused, now),
  _ => faultLine(refused, now),
};

// bis 30 Sekunden daneben nimmt der Server jeden Code noch an
String? _clockHint(DateTime? server, DateTime phone) {
  if (server == null) return null;
  final late = server.difference(phone);
  final off = late.abs();
  if (off <= const Duration(seconds: 30)) return null;
  final minutes = (off.inSeconds / 60).round();
  final wrong = minutes >= 60
      ? 'falsch'
      : 'etwa ${minutes <= 1 ? '1 Minute' : '$minutes Minuten'} ${late.isNegative ? 'vor' : 'nach'}';
  return 'Die Uhr deines Handys geht $wrong, darum passt der Code wahrscheinlich nicht. '
      'Stell in Android die automatische Uhrzeit ein und nimm dann einen neuen Code.';
}

class LoginScreen extends StatefulWidget {
  const LoginScreen(
    this.link, {
    super.key,
    this.email,
    required this.onDone,
    this.now = DateTime.now,
    this.passwords = const Passwords(),
  });

  final Link link;
  final String? email;
  final void Function(Next next, String email, {required bool passkey}) onDone;
  final DateTime Function() now;
  final Passwords passwords;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with Secure {
  late final _email = TextEditingController(text: widget.email);
  final _password = TextEditingController();
  // aus der App oder ein Ersatzcode, je nach _spare
  final _code = TextEditingController();
  final _codeFocus = FocusNode();
  final _ask = GlobalKey();
  final _foot = GlobalKey();
  bool _shown = false;
  bool _spare = false;
  bool _busy = false;
  // ab dann ist der Code verbraucht
  bool _signedIn = false;
  _Field? _missing;
  String? _hint;
  var _passkeys = false;
  // Warten und Fehler stehen dann oben beim Passkey statt über „Anmelden“
  var _byPasskey = false;

  @override
  void initState() {
    super.initState();
    widget.link.progress.addListener(_follow);
    unawaited(_lookUp());
  }

  Future<void> _lookUp() async {
    final able = await widget.passwords.passkeys();
    if (mounted && able) setState(() => _passkeys = true);
  }

  void _follow() {
    if (_busy && widget.link.progress.value?.step == LinkStep.reading) setState(() => _signedIn = true);
  }

  @override
  void dispose() {
    widget.link.progress.removeListener(_follow);
    if (_busy) widget.link.stop();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  // Leerzeichen und Striche aus dem Ausdruck zählen nicht
  String get _plainCode => _code.text.replaceAll(RegExp('[^0-9A-Za-z]'), '');

  _Field? _lack() {
    if (_email.text.trim().isEmpty) return _Field.email;
    if (_password.text.isEmpty) return _Field.password;
    return _plainCode.length == (_spare ? 16 : 6) ? null : _Field.code;
  }

  Future<void> _signIn() async {
    if (_busy) return;
    final lack = _lack();
    setState(() {
      _missing = lack;
      _hint = null;
      _byPasskey = false;
      _busy = lack == null;
    });
    if (lack != null) return leadTo(_ask);
    FocusManager.instance.primaryFocus?.unfocus();
    final email = _email.text.trim();
    final Next next;
    try {
      next = await widget.link.login(
        email,
        _password.text,
        code: _spare ? null : _plainCode,
        recoveryCode: _spare ? _plainCode : null,
      );
    } on LinkRefused catch (e) {
      if (!mounted) return;
      setState(() {
        _hint = _hintFor(e, spare: _spare, now: widget.now());
        if (_signedIn || e.fault == LinkFault.badLogin && !_spare) _code.clear();
        _busy = _signedIn = false;
      });
      return _lead();
    }
    // wer inzwischen zurück ist, wollte nicht mehr
    if (!mounted || !ModalRoute.of(context)!.isActive) return widget.link.cancel().ignore();
    TextInput.finishAutofillContext();
    _password.clear();
    _code.clear();
    _busy = false;
    widget.onDone(next, email, passkey: false);
  }

  Future<void> _usePasskey() async {
    if (_busy) return;
    setState(() {
      _missing = null;
      _hint = null;
      _busy = _byPasskey = true;
    });
    FocusManager.instance.primaryFocus?.unfocus();
    final ({Next next, String email})? came;
    var signed = false;
    try {
      came = await widget.link.loginWithPasskey((options) async {
        if (!mounted || !ModalRoute.of(context)!.isActive) return null;
        signed = true;
        return widget.passwords.passkeyGet(options);
      });
    } on LinkRefused catch (e) {
      if (!mounted) return;
      return setState(() {
        _hint = switch (e.fault) {
          // zu oft nach einer Aufgabe gefragt, das sperrt nur den Passkey
          LinkFault.tooMany when !signed => _passkeyFailed,
          LinkFault.offline || LinkFault.untrusted || LinkFault.tooMany || LinkFault.busy => faultLine(e, widget.now()),
          _ => _signedIn ? faultLine(e, widget.now()) : _passkeyFailed,
        };
        _busy = _signedIn = false;
      });
    }
    if (came == null) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    if (!mounted || !ModalRoute.of(context)!.isActive) return widget.link.cancel().ignore();
    _password.clear();
    _code.clear();
    _busy = false;
    widget.onDone(came.next, came.email, passkey: true);
  }

  // Satz und Knopf stehen ganz unten, bei großer Schrift sonst außerhalb
  Future<void> _lead() async {
    await WidgetsBinding.instance.endOfFrame;
    final foot = _foot.currentContext;
    if (foot == null || !foot.mounted) return;
    await Scrollable.ensureVisible(
      foot,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      duration: MediaQuery.disableAnimationsOf(foot) ? Duration.zero : const Duration(milliseconds: 250),
      curve: easeOutStrong,
    );
  }

  void _swap() => setState(() {
    _spare = !_spare;
    _code.clear();
    _missing = null;
    _hint = null;
  });

  List<Widget> _part(_Field which, String name, String question, Widget field) => [
    Heading(name),
    if (_missing == which) AskLine(question, key: _ask),
    Semantics(label: name, child: field),
  ];

  Widget _more(String word, IconData icon, VoidCallback onPressed) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: _busy ? null : onPressed,
      style: TextButton.styleFrom(padding: EdgeInsets.zero),
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final line = switch (_busy) {
      true => _signedIn ? stepLine(widget.link.progress.value) : 'Wird angemeldet …',
      false => _hint,
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Anmelden')),
      // keine ListView: der Passwortmanager füllt nur Felder, die schon gebaut sind
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        child: AutofillGroup(
          // sonst böte Android beim Zurückgehen an, ein ungeprüftes Passwort zu speichern
          onDisposeAction: AutofillContextAction.cancel,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_passkeys) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _usePasskey,
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  icon: Icon(Icons.fingerprint_rounded, size: iconSize(context)),
                  label: const Text('Mit Passkey anmelden'),
                ),
                if (line != null && _byPasskey) ...[
                  const SizedBox(height: 12),
                  Semantics(liveRegion: true, container: true, child: Text(line, style: type.bodyLarge)),
                ],
              ],
              ..._part(
                _Field.email,
                'E-Mail',
                'Trag deine E-Mail ein.',
                TextField(
                  controller: _email,
                  enabled: !_busy,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  autofillHints: const [AutofillHints.username, AutofillHints.email],
                  textInputAction: TextInputAction.next,
                ),
              ),
              ..._part(
                _Field.password,
                'Passwort',
                'Trag dein Passwort ein.',
                TextField(
                  controller: _password,
                  enabled: !_busy,
                  obscureText: !_shown,
                  // sichtbar getippt soll es die Tastatur auch nicht lernen
                  keyboardType: _shown ? TextInputType.visiblePassword : TextInputType.text,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: const [AutofillHints.password],
                  textInputAction: TextInputAction.next,
                  // sonst landet „Weiter“ auf „Passwort zeigen“
                  onEditingComplete: _codeFocus.requestFocus,
                ),
              ),
              _more(
                _shown ? 'Passwort verbergen' : 'Passwort zeigen',
                _shown ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                () => setState(() => _shown = !_shown),
              ),
              if (_spare)
                ..._part(
                  _Field.code,
                  'Ersatzcode',
                  'Ein Ersatzcode hat 16 Zeichen.',
                  TextField(
                    key: const ValueKey(_Field.code),
                    controller: _code,
                    focusNode: _codeFocus,
                    enabled: !_busy,
                    keyboardType: TextInputType.visiblePassword,
                    textCapitalization: TextCapitalization.characters,
                    autocorrect: false,
                    enableSuggestions: false,
                    // gilt nur einmal, darum nichts für den Passwortmanager
                    autofillHints: null,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _signIn(),
                  ),
                )
              else
                ..._part(
                  _Field.code,
                  'Code aus der Authenticator-App',
                  'Der Code hat 6 Ziffern.',
                  TextField(
                    controller: _code,
                    focusNode: _codeFocus,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                    autofillHints: const [AutofillHints.oneTimeCode],
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _signIn(),
                  ),
                ),
              _more(
                _spare ? 'Code aus der App verwenden' : 'Ersatzcode verwenden',
                _spare ? Icons.smartphone_rounded : Icons.key_rounded,
                _swap,
              ),
              Column(
                key: _foot,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 12),
                  if (line != null && !_byPasskey) ...[
                    Semantics(liveRegion: true, child: Text(line, style: type.bodyLarge)),
                    const SizedBox(height: 12),
                  ],
                  FilledButton.icon(
                    onPressed: _busy ? null : _signIn,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    icon: Icon(Icons.login_rounded, size: iconSize(context)),
                    label: const Text('Anmelden'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
