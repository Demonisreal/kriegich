import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/passwords.dart';
import '../../sync/link.dart';
import '../../sync/store.dart';
import '../../theme.dart';
import '../food/in_shop_screen.dart' show screenChannel;
import '../food/kcal.dart' show thousands;
import '../shell/section_page.dart' show Panel;
import 'link_labels.dart';

// was sich gerade geändert hat, TalkBack sagt es an
class Say extends StatelessWidget {
  const Say(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) =>
      Semantics(liveRegion: true, child: Text(text, style: Theme.of(context).textTheme.bodyLarge));
}

class Soft extends StatelessWidget {
  const Soft(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft));
}

class Acts extends StatelessWidget {
  const Acts(this.buttons, {super.key});

  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Wrap(spacing: 8, runSpacing: 8, children: buttons),
  );
}

Widget blackPill(BuildContext context, String word, IconData icon, VoidCallback? onPressed) => FilledButton.icon(
  onPressed: onPressed,
  icon: Icon(icon, size: iconSize(context)),
  label: Text(word),
);

Widget greyPill(BuildContext context, String word, IconData icon, VoidCallback? onPressed) => OutlinedButton.icon(
  onPressed: onPressed,
  icon: Icon(icon, size: iconSize(context)),
  label: Text(word),
);

// die Nummern braucht das Abtippen; kopieren geht mit Absicht nicht
class KeyCard extends StatefulWidget {
  const KeyCard(this.groups, {super.key, this.passwords = const Passwords()});

  final List<String> groups;
  final Passwords passwords;

  @override
  State<KeyCard> createState() => _KeyCardState();
}

class _KeyCardState extends State<KeyCard> {
  String? _kept;
  var _keeping = false;

  Future<void> _keep() async {
    setState(() => _keeping = true);
    var kept = _kept;
    try {
      // eigener Name, sonst ersetzte er das Passwort einer Sicherung
      if (await widget.passwords.save('Kriegich Wiederherstellungsschlüssel', widget.groups.join('-'))) {
        kept = 'Der Schlüssel liegt im Passwortmanager.';
      }
    } on PlatformException catch (e) {
      logCause('Schlüssel nicht im Passwortmanager', e);
      kept = 'Dein Passwortmanager hat den Schlüssel nicht angenommen. Schreib ihn auf Papier.';
    }
    if (!mounted) return;
    setState(() {
      _kept = kept;
      _keeping = false;
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Panel(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, box) {
            final across = (box.maxWidth / withText(context, 72)).floor().clamp(1, 4);
            return Wrap(
              runSpacing: 14,
              children: [
                for (final (i, group) in widget.groups.indexed)
                  SizedBox(
                    // Rundung, sonst rutscht der letzte in die nächste Zeile
                    width: (box.maxWidth / across).floorToDouble(),
                    child: _Group(i + 1, group),
                  ),
              ],
            );
          },
        ),
      ),
      TextButton.icon(
        onPressed: _keeping ? null : _keep,
        style: TextButton.styleFrom(padding: EdgeInsets.zero),
        icon: Icon(Icons.key_rounded, size: iconSize(context)),
        label: const Text('Im Passwortmanager speichern'),
      ),
      if (_kept case final kept?) Say(kept),
    ],
  );
}

class _Group extends StatelessWidget {
  const _Group(this.number, this.group);

  final int number;
  final String group;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Semantics(
      // sonst läse TalkBack die Zeichen als Wort
      label: 'Gruppe $number: ${group.split('').join(' ')}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$number', style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              group,
              softWrap: false,
              style: type.titleMedium!.copyWith(
                fontSize: 18,
                letterSpacing: 1,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// eine von zwei Möglichkeiten; gewählt sagen Punkt und TalkBack, nicht nur die Farbe
class PickCard extends StatelessWidget {
  const PickCard({super.key, required this.name, required this.on, required this.onTap, required this.lines});

  final String name;
  final bool on;
  final VoidCallback onTap;
  final List<Widget> lines;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return MergeSemantics(
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        checked: on,
        child: Panel(
          onTap: onTap,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                on ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                size: withText(context, 24),
                color: on ? p.ink : p.ring,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: Theme.of(context).textTheme.titleMedium),
                    ...lines,
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class StandCard extends StatelessWidget {
  const StandCard({
    super.key,
    required this.name,
    required this.stand,
    this.broken = 0,
    required this.open,
    required this.on,
    required this.now,
    required this.onTap,
  });

  final String name;
  final Stand stand;
  // Datensätze, die sich nicht öffnen lassen, in stand zählen sie nicht mit
  final int broken;
  // was in diesem Stand noch fehlt oder nur in ihm steht
  final String? open;
  final bool on;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return PickCard(
      name: name,
      on: on,
      onTap: onTap,
      lines: [
        Text(switch (stand.last) {
          null => broken > 0 ? 'Kein Eintrag lässt sich öffnen' : 'Noch kein Eintrag',
          final last => 'Zuletzt: ${moment(last, now)}',
        }, style: type.bodyLarge),
        if (stand.count > 0 || broken == 0)
          Text(entries(stand.count), style: type.bodySmall!.copyWith(color: p.inkSoft)),
        for (final line in [if (broken > 0) brokenThere(broken), ?open]) ...[
          const SizedBox(height: 4),
          Text(line, style: type.bodySmall!.copyWith(color: p.ink)),
        ],
      ],
    );
  }
}

// Schritt und Stand; solange er dasteht, bleibt der Bildschirm an, sonst bräche es im Hintergrund ab
class Under extends StatefulWidget {
  const Under(this.link, {super.key});

  final Link link;

  @override
  State<Under> createState() => _UnderState();
}

class _UnderState extends State<Under> {
  late final Timer _look;
  int? _first;
  int? _left;

  SyncStore get _store => widget.link.syncer.store;

  @override
  void initState() {
    super.initState();
    _look = Timer.periodic(const Duration(seconds: 1), (_) => _count());
    unawaited(_keepOn(true));
  }

  @override
  void dispose() {
    _look.cancel();
    unawaited(_keepOn(false));
    super.dispose();
  }

  Future<void> _keepOn(bool on) async {
    try {
      await screenChannel.invokeMethod<void>('keepOn', on);
    } on Exception catch (e) {
      logCause('Bildschirm nicht angelassen', e);
    }
  }

  Future<void> _count() async {
    if (widget.link.progress.value?.step != LinkStep.sending) return;
    final left = (await _store.open()).waiting;
    if (!mounted || left == _left) return;
    setState(() {
      _left = left;
      _first ??= left;
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.link.progress,
    builder: (context, now, _) {
      final sending = now?.step == LinkStep.sending;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          // mitlaufende Zahlen sagt TalkBack nicht an, es käme sonst nicht mehr zur Ruhe
          Semantics(
            liveRegion: now?.step != LinkStep.reading || now!.rows == 0,
            child: Text(stepLine(now), style: Theme.of(context).textTheme.bodyLarge),
          ),
          if ((_first, _left) case (final first?, final left?) when sending && first > 0)
            Text(
              '${thousands(first - left)} von ${thousands(first)} sind schon dort.',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          Soft(sending ? 'Du kannst Kriegich dabei schon benutzen.' : 'Lass Kriegich so lange offen.'),
        ],
      );
    },
  );
}
