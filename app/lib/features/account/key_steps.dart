import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../sync/link.dart';
import '../../theme.dart';
import 'connect_parts.dart';
import 'link_labels.dart';

const keyNeeded =
    'Schreib dir diesen Schlüssel auf Papier. Ohne ihn und ohne dieses Handy kann niemand deine gesicherten Einträge '
    'lesen, auch du nicht.';

// zwei Gruppen abtippen, damit der Zettel stimmt
class KeyCheck extends StatefulWidget {
  const KeyCheck(this.next, {super.key, required this.onFit, required this.onShow});

  final SetUp next;
  final VoidCallback onFit;
  final VoidCallback onShow;

  @override
  State<KeyCheck> createState() => _KeyCheckState();
}

class _KeyCheckState extends State<KeyCheck> {
  // jedes Mal andere, sonst merkt man sich nur die eine
  late final _asked = ([
    for (var i = 0; i < widget.next.groups.length; i++) i,
  ]..shuffle(Random.secure())).take(2).toList()..sort();
  late final _typed = {for (final group in _asked) group: TextEditingController()};
  String? _hint;

  @override
  void dispose() {
    for (final one in _typed.values) {
      one.dispose();
    }
    super.dispose();
  }

  void _check() {
    final wrong = [
      for (final group in _asked)
        if (!widget.next.matches(group, _typed[group]!.text)) group + 1,
    ];
    if (wrong.isEmpty) return widget.onFit();
    setState(
      () => _hint = switch (wrong) {
        [final one] => 'Gruppe $one passt nicht. Vergleich sie mit deinem Zettel.',
        _ => 'Gruppen ${wrong.join(' und ')} passen nicht. Vergleich sie mit deinem Zettel.',
      },
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Soft('Tipp zwei Gruppen von deinem Zettel ab. Dann ist sicher, dass er stimmt.'),
      for (final group in _asked) ...[
        Heading('Gruppe ${group + 1}'),
        Semantics(
          label: 'Gruppe ${group + 1}',
          child: TextField(
            controller: _typed[group],
            keyboardType: TextInputType.visiblePassword,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: null,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp('[0-9A-Za-z]')),
              LengthLimitingTextInputFormatter(4),
            ],
            textInputAction: group == _asked.last ? TextInputAction.done : TextInputAction.next,
            onSubmitted: group == _asked.last ? (_) => _check() : null,
            onChanged: (_) {
              if (_hint != null) setState(() => _hint = null);
            },
            decoration: const InputDecoration(hintText: '4 Zeichen'),
          ),
        ),
      ],
      const SizedBox(height: 16),
      if (_hint case final hint?) ...[Say(hint), const SizedBox(height: 12)],
      Acts([
        blackPill(context, 'Prüfen und einschalten', Icons.check_rounded, _check),
        greyPill(context, 'Schlüssel noch mal zeigen', Icons.visibility_rounded, widget.onShow),
      ]),
    ],
  );
}

// der Schlüssel vom Zettel, auf einem Handy, das ihn noch nicht hat
class KeyEntry extends StatefulWidget {
  const KeyEntry(this.link, {super.key, required this.unreadable, required this.now, required this.onNext});

  final Link link;
  // auf diesem Handy liegt vielleicht schon der richtige
  final bool unreadable;
  final DateTime Function() now;
  final void Function(Next next) onNext;

  @override
  State<KeyEntry> createState() => _KeyEntryState();
}

class _KeyEntryState extends State<KeyEntry> {
  final _typed = TextEditingController();
  LinkRefused? _refused;
  var _busy = false;
  var _stopping = false;
  var _lost = false;

  @override
  void dispose() {
    if (_busy) widget.link.stop();
    _typed.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _stopping = false;
      _refused = null;
    });
    try {
      final next = await widget.link.recover(_typed.text);
      if (!mounted) return widget.link.cancel().ignore();
      _typed.clear();
      _busy = false;
      widget.onNext(next);
    } on LinkRefused catch (e) {
      // beim Verlassen lief es noch, abmelden ging da nicht
      if (!mounted) return widget.link.cancel().ignore();
      setState(() {
        _busy = false;
        _refused = _stopping ? null : e;
      });
    }
  }

  void _stop() {
    setState(() => _stopping = true);
    widget.link.stop();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Soft(
        'Auf deinem Server liegen schon Einträge, verschlüsselt. Zum Lesen braucht Kriegich den Schlüssel, den du dir '
        'beim Einschalten aufgeschrieben hast.',
      ),
      if (widget.unreadable) ...[
        const SizedBox(height: 12),
        const Soft(
          'Vielleicht liegt er schon auf diesem Handy und ist nur gerade nicht lesbar. Dann hilft es, das Handy neu '
          'zu starten.',
        ),
      ],
      const Heading('Schlüssel'),
      Semantics(
        label: 'Wiederherstellungsschlüssel',
        child: TextField(
          controller: _typed,
          enabled: !_busy,
          // sichtbar, 56 Zeichen tippt niemand blind
          keyboardType: TextInputType.visiblePassword,
          textCapitalization: TextCapitalization.characters,
          autocorrect: false,
          enableSuggestions: false,
          autofillHints: null,
          minLines: 2,
          maxLines: 6,
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            if (_refused != null) setState(() => _refused = null);
          },
          onSubmitted: (_) => _check(),
          decoration: const InputDecoration(hintText: '14 Gruppen mit je 4 Zeichen', hintMaxLines: 3),
        ),
      ),
      const SizedBox(height: 16),
      if (_busy)
        _stopping ? const Say('Wird abgebrochen …') : Under(widget.link)
      else if (_refused case final refused?)
        Say(faultLine(refused, widget.now())),
      if (_busy || _refused != null) const SizedBox(height: 12),
      Acts([
        if (_busy)
          greyPill(context, 'Abbrechen', Icons.close_rounded, _stopping ? null : _stop)
        else
          blackPill(context, 'Prüfen', Icons.check_rounded, _check),
      ]),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => setState(() => _lost = !_lost),
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          icon: Icon(_lost ? Icons.unfold_less_rounded : Icons.unfold_more_rounded, size: iconSize(context)),
          label: const Text('Ich habe ihn nicht'),
        ),
      ),
      if (_lost) ...[
        const Soft(
          'Schau in deinen Passwortmanager. Oder nimm das alte Handy: In den Einstellungen unter „Server“ steht dort '
          '„Schlüssel zeigen“.',
        ),
        const SizedBox(height: 12),
        const Soft(
          'Findest du ihn nirgends, kann niemand diese Einträge lesen, auch du nicht. Dann legt der Befehl '
          '„reset-keys“ auf deinem Server sie dort beiseite, und dieses Handy fängt mit einem neuen Schlüssel an.',
        ),
      ],
    ],
  );
}

// nach dem Entsperren noch einmal zeigen
class KeyAgain extends StatefulWidget {
  const KeyAgain(this.text, {super.key, this.now = DateTime.now});

  final String text;
  final DateTime Function() now;

  @override
  State<KeyAgain> createState() => _KeyAgainState();
}

class _KeyAgainState extends State<KeyAgain> {
  late final AppLifecycleListener _life;
  // nach der PIN kommt onShow manchmal ohne onHide davor
  late var _away = widget.now();

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onHide: () => _away = widget.now(), onShow: _back);
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  // kurz in den Passwortmanager und zurück geht, danach muss wieder entsperren, wer das Handy in der Hand hat
  void _back() {
    if (widget.now().difference(_away) <= const Duration(minutes: 1)) return;
    Navigator.removeRoute(context, ModalRoute.of(context)!);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Dein Schlüssel')),
    body: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          const Soft(keyNeeded),
          KeyCard(widget.text.split('-')),
          Acts([blackPill(context, 'Fertig', Icons.check_rounded, () => Navigator.pop(context))]),
        ],
      ),
    ),
  );
}
