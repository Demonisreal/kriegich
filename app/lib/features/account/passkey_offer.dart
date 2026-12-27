import 'package:material_ui/material_ui.dart';

import '../../data/passwords.dart';
import '../../sync/link.dart';
import '../../theme.dart';
import 'connect_parts.dart';
import 'link_labels.dart';

const _tooLate =
    'Zu deinem Konto ist kein Passkey angelegt. Das geht nur kurz nach dem Anmelden: '
    'Melde dich ab und dann mit Passwort neu an.';
const _leftover = 'Im Passwortmanager liegt jetzt ein Passkey, der vielleicht nicht geht. Du kannst ihn dort löschen.';

// kommt nur nach einer Anmeldung mit Passwort, danach fragt Kriegich nicht mehr
class PasskeyOffer extends StatefulWidget {
  const PasskeyOffer(
    this.link, {
    super.key,
    required this.onDone,
    required this.now,
    this.passwords = const Passwords(),
  });

  final Link link;
  final VoidCallback onDone;
  final DateTime Function() now;
  final Passwords passwords;

  @override
  State<PasskeyOffer> createState() => _PasskeyOfferState();
}

class _PasskeyOfferState extends State<PasskeyOffer> {
  LinkRefused? _refused;
  var _busy = false;

  // bei langsamem Netz ist Mika vielleicht schon weg, dann entstünde einer, ohne dass er es merkt
  Future<String?> _make(String options) async =>
      mounted && ModalRoute.of(context)!.isActive ? widget.passwords.passkeyNew(options) : null;

  Future<void> _create() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _refused = null;
    });
    LinkRefused? refused;
    try {
      final end = await widget.link.addPasskey(_make);
      if (!mounted || !ModalRoute.of(context)!.isActive) return;
      if (end == PasskeyEnd.made) snack(context, 'Passkey angelegt.');
      if (end != PasskeyEnd.stopped) return widget.onDone();
    } on LinkRefused catch (e) {
      if (!mounted) return;
      refused = e;
    }
    setState(() {
      _busy = false;
      _refused = refused;
    });
  }

  @override
  Widget build(BuildContext context) {
    final late = _refused?.fault == LinkFault.signInAgain;
    final over = late || _refused?.fault == LinkFault.passkeysFull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (!over) ...[
          Text('Nächstes Mal mit Passkey anmelden?', style: Theme.of(context).textTheme.titleMedium),
          const Say(
            'Dann brauchst du weder Passwort noch Code. Dein Passwortmanager hebt den Passkey auf und fragt vor dem '
            'Anmelden nach Fingerabdruck, Gesicht oder PIN.',
          ),
          const Soft(
            'Ein Passkey öffnet nur dein Konto, nicht deine Einträge. Auf einem neuen Handy brauchst du für sie '
            'weiter deinen Schlüssel.',
          ),
        ],
        if (_refused case final refused?) ...[
          Say(late ? _tooLate : faultLine(refused, widget.now())),
          if (refused.leftover) const Say(_leftover),
        ],
        Acts(
          over
              ? [blackPill(context, 'Weiter', Icons.arrow_forward_rounded, widget.onDone)]
              : [
                  blackPill(context, 'Passkey anlegen', Icons.fingerprint_rounded, _busy ? null : _create),
                  greyPill(context, 'Nein danke', Icons.close_rounded, _busy ? null : widget.onDone),
                ],
        ),
      ],
    );
  }
}
