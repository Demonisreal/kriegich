import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart' show CipherMissing, CopyFailed, NewerData, WrongKey;
import '../../data/key.dart' show KeyMissing, KeyUnreadable;
import '../../data/restore.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../../update/update_run.dart';
import '../../update/update_screen.dart';
import '../help/hotlines.dart';
import '../restore/restore_screen.dart';
import '../restore/restorer.dart';
import '../today/track.dart';

const slowAfter = Duration(seconds: 10);

Widget stuckOn(
  Object cause, {
  UpdateRun? updates,
  required Future<void> Function() onStartOver,
  Restorer Function({required bool newKey})? restorer,
}) => switch (cause) {
  CipherMissing() => NoCipherScreen(updates: updates),
  WrongKey() || KeyMissing() || KeyUnreadable() => LockedOutScreen(
    updates: updates,
    onStartOver: onStartOver,
    cause: cause,
    unreadable: cause is KeyUnreadable,
    restorer: restorer?.call(newKey: true),
  ),
  // kein Neu anfangen: die Daten sind heil, nur gerade nicht zu öffnen
  NewerData() => CantOpenScreen(
    updates: updates,
    cause: cause,
    text:
        'Deine Daten hat schon eine neuere Version von Kriegich geschrieben. Hol dir das Update, dann geht es weiter.',
  ),
  CopyFailed() => CantOpenScreen(
    updates: updates,
    cause: cause,
    text:
        'Vor dem Umstellen auf die neue Version wollte Kriegich deine Daten kopieren, das hat nicht geklappt. '
        'Meist fehlt Platz auf dem Handy. Mach etwas frei und öffne Kriegich noch mal. Deine Daten sind unverändert.',
  ),
  _ => CantOpenScreen(updates: updates, cause: cause, restorer: restorer?.call(newKey: false)),
};

class LockedOutScreen extends StatefulWidget {
  const LockedOutScreen({
    super.key,
    required this.onStartOver,
    this.updates,
    this.cause,
    this.unreadable = false,
    this.restorer,
  });

  final Future<void> Function() onStartOver;
  final UpdateRun? updates;
  final Object? cause;
  // der Schlüssel ist da, nur der Keystore liest ihn gerade nicht
  final bool unreadable;
  final Restorer? restorer;

  @override
  State<LockedOutScreen> createState() => _LockedOutScreenState();
}

class _LockedOutScreenState extends State<LockedOutScreen> {
  bool _busy = false;
  // woran Neu anfangen gescheitert ist
  Object? _failure;

  Future<void> _startOver() async {
    final sure = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Neu anfangen?'),
        content: const Text(
          'Kriegich startet leer. Die alte Datei bleibt umbenannt auf dem Handy liegen. '
          'Deine Wecker und Erinnerungen sind danach aus, stell sie neu.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Abbrechen')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Neu anfangen')),
        ],
      ),
    );
    if (sure != true) return;
    setState(() => _busy = true);
    try {
      await widget.onStartOver();
    } catch (e) {
      logCause('Neu anfangen gescheitert', e);
      // ist der Schlüssel im Keystore selbst weg, scheitert das jedes Mal
      if (mounted) setState(() => _failure = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _Stuck(
      title: 'Deine Daten lassen sich gerade nicht öffnen.',
      text: _failure != null
          ? 'Neu anfangen hat nicht geklappt. Deine Daten sind noch da. Starte das Handy neu und versuch es noch mal, '
                'oder such nach einem Update. Nur wenn beides auf Dauer nicht hilft: In den Android-Einstellungen '
                'unter Apps, Kriegich, Speicher lassen sich die Daten löschen. Das löscht alle Einträge auf diesem '
                'Handy endgültig. Danach kannst du eine gespeicherte Sicherung einspielen. Gesundheitsakte und '
                'Hausapotheke kommen nur zurück, wenn sie darin stehen.'
          : widget.unreadable
          ? 'Dein Handy kann den Schlüssel dazu im Moment nicht lesen. Deine Daten sind noch da. Starte das Handy neu '
                'oder hol ein Update. Neu anfangen ist der letzte Ausweg, auch dabei wird nichts gelöscht.'
          : 'Der Schlüssel dazu ist auf diesem Handy nicht mehr lesbar. Das kann nach einem Systemfehler passieren, '
                'du hast nichts falsch gemacht. Wenn du neu anfängst, wird nichts gelöscht.',
      updates: widget.updates,
      cause: _failure ?? widget.cause,
      restorer: _busy ? null : widget.restorer,
      unreadable: widget.unreadable,
      startOver: OutlinedButton.icon(
        onPressed: _busy ? null : _startOver,
        style: _wideGrey,
        icon: Icon(Icons.add_rounded, size: iconSize(context)),
        label: const Text('Neu anfangen'),
      ),
    );
  }
}

class NoCipherScreen extends StatelessWidget {
  const NoCipherScreen({super.key, this.updates});

  final UpdateRun? updates;

  @override
  Widget build(BuildContext context) {
    return _Stuck(
      updates: updates,
      title: 'Verschlüsselung fehlt, Kriegich schreibt nichts.',
      text: 'Diese Version kann deine Daten nicht verschlüsseln. Darum öffnet sie nichts und speichert nichts.',
      cause: const CipherMissing(),
    );
  }
}

class CantOpenScreen extends StatelessWidget {
  const CantOpenScreen({
    super.key,
    this.updates,
    this.cause,
    this.text = 'Deine Daten sind noch da. Schließ die App und versuch es gleich noch mal.',
    this.restorer,
  }) : title = 'Kriegich lässt sich gerade nicht öffnen.';

  // es kann noch werden, der Start läuft dahinter weiter
  const CantOpenScreen.slow({super.key, this.updates})
    : cause = null,
      restorer = null,
      title = 'Das Öffnen dauert gerade länger.',
      text = 'Lass Kriegich noch einen Moment offen. Geht es nicht weiter, such nach einem Update.';

  final UpdateRun? updates;
  final Object? cause;
  final String title;
  final String text;
  final Restorer? restorer;

  @override
  Widget build(BuildContext context) {
    final broken = restorer != null && needsBackup(cause);
    return _Stuck(
      title: title,
      text: !broken
          ? text
          : refusal(cause!).fault == BackupFault.damaged
          ? 'Die Datei mit deinen Einträgen ist beschädigt. Mit einer Sicherung bekommst du sie zurück. Die alte Datei '
                'bleibt auf dem Handy.'
          : '$text Hilft das auf Dauer nicht, spiel eine Sicherung ein.',
      updates: updates,
      cause: cause,
      restorer: broken ? restorer : null,
    );
  }
}

final _widePill = FilledButton.styleFrom(minimumSize: const Size.fromHeight(52));
final _wideGrey = OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52));

class _Stuck extends StatelessWidget {
  const _Stuck({
    required this.title,
    required this.text,
    this.updates,
    this.cause,
    this.startOver,
    this.restorer,
    this.unreadable = false,
  });

  final String title;
  final String text;
  final UpdateRun? updates;
  final Object? cause;
  final Widget? startOver;
  final Restorer? restorer;
  final bool unreadable;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final sides = sideInset(context);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        left: false,
        right: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16) + sides,
          children: [
            const Align(
              alignment: Alignment.centerLeft,
              child: ExcludeSemantics(
                child: Cover(
                  apricot,
                  size: 72,
                  child: Padding(
                    padding: EdgeInsets.all(9),
                    child: Text(
                      'Kriegich',
                      textScaler: TextScaler.noScaling,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: onCover),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Semantics(header: true, child: Text(title, style: type.headlineSmall)),
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: Text(text, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
            ),
            if (cause case final cause?) ...[
              const SizedBox(height: 16),
              Text('Fehler: ${causeOf(cause)}', style: type.bodySmall!.copyWith(color: p.inkSoft)),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        left: false,
        right: false,
        minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Padding(
          padding: sides,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const HotlinesPage())),
                style: _wideGrey,
                icon: Symbol(Sym.help, size: iconSize(context), ink: p.ink, spark: p.chip),
                label: const Text('Hilfe'),
              ),
              if (updates case final updates?) ...[
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: () => openUpdates(context, updates),
                  style: _widePill,
                  icon: Symbol(Sym.update, size: iconSize(context), ink: p.onPill, spark: p.pill),
                  label: const Text('Nach Update suchen'),
                ),
              ],
              if (restorer case final restorer?) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => openRestore(context, restorer, updates: updates, unreadable: unreadable),
                  style: _wideGrey,
                  icon: Icon(Icons.settings_backup_restore_rounded, size: iconSize(context)),
                  label: const Text('Sicherung einspielen'),
                ),
              ],
              if (startOver != null) ...[const SizedBox(height: 8), startOver!],
            ],
          ),
        ),
      ),
    );
  }
}
