import 'package:material_ui/material_ui.dart';

import '../features/help/hotlines.dart';
import '../features/today/track.dart';
import '../theme.dart';
import '../update/update_run.dart';
import '../update/update_screen.dart';
import 'unlocker.dart';

class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.unlocker, required this.onUnlocked, this.updates});

  final Unlocker unlocker;
  // plan: gleich den Sicherheitsplan öffnen
  final void Function({bool plan}) onUnlocked;
  final UpdateRun? updates;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  bool _busy = false;
  String? _why;

  // null: entsperrt oder abgebrochen
  Future<String?> _unlock({bool plan = false}) async {
    if (_busy) return null;
    setState(() {
      _busy = true;
      _why = null;
    });
    final outcome = await widget.unlocker.unlock();
    if (!mounted) return null;
    // ohne Displaysperre kommt ohnehin jeder ins Handy, darum hier nicht aussperren
    if (outcome == Unlock.done || outcome == Unlock.noLock) {
      widget.onUnlocked(plan: plan);
      return null;
    }
    final why = switch (outcome) {
      Unlock.wait => 'Zu viele Versuche. Warte kurz, dann geht es wieder.',
      Unlock.pin => 'Nimm die PIN deines Handys.',
      Unlock.failed => 'Das hat nicht geklappt. Versuch es noch mal.',
      _ => null,
    };
    setState(() {
      _busy = false;
      // den Satz zum Plan zeigt die Seite mit den Nummern
      _why = plan ? null : why;
    });
    return why;
  }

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
            Semantics(header: true, child: Text('Kriegich ist gesperrt.', style: type.headlineSmall)),
            const SizedBox(height: 8),
            Text(
              'Mit deinem Fingerabdruck oder der PIN deines Handys geht es weiter. Die Hilfe unten geht auch ohne Entsperren.',
              style: type.bodyLarge!.copyWith(color: p.inkSoft),
            ),
            if (_why case final why?) ...[
              const SizedBox(height: 16),
              Semantics(liveRegion: true, child: Text(why, style: type.bodyLarge)),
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
              FilledButton(
                onPressed: _busy ? null : _unlock,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                child: const Text('Entsperren'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => HotlinesPage(onPlan: () => _unlock(plan: true))),
                ),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                child: const Text('Hilfe'),
              ),
              if (widget.updates case final updates?)
                TextButton(onPressed: () => openUpdates(context, updates), child: const Text('Nach Update suchen')),
            ],
          ),
        ),
      ),
    );
  }
}
