import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../lock/unlocker.dart';
import '../../theme.dart';

class LockSettingsScreen extends StatefulWidget {
  const LockSettingsScreen(this.unlocker, {super.key});

  final Unlocker unlocker;

  @override
  State<LockSettingsScreen> createState() => _LockSettingsScreenState();
}

class _LockSettingsScreenState extends State<LockSettingsScreen> {
  late var _on = widget.unlocker.on;
  bool? _lockable;
  // wer aus den Android-Einstellungen zurückkommt, soll den neuen Stand sehen
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _check();
    _life = AppLifecycleListener(onResume: _check);
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final lockable = await widget.unlocker.supported();
    if (mounted) setState(() => _lockable = lockable);
  }

  Future<void> _switch(bool on) async {
    // einmal zur Probe entsperren: klappt das jetzt nicht, würde die Sperre Mika später aussperren
    if (on) {
      final probe = await widget.unlocker.unlock();
      if (!mounted) return;
      if (probe != Unlock.done) {
        if (probe != Unlock.cancelled) snack(context, 'Entsperren hat nicht geklappt, die Sperre bleibt aus.');
        return;
      }
    }
    setState(() => _on = on);
    try {
      await widget.unlocker.setOn(on);
    } on PlatformException {
      if (!mounted) return;
      setState(() => _on = !on);
      snack(context, 'Das hat nicht geklappt. Versuch es noch mal.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Sperre')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _on,
            // ausschalten geht immer, einschalten nur mit Displaysperre
            onChanged: _on || _lockable == true ? _switch : null,
            title: Text('Kriegich sperren', style: type.titleMedium),
            subtitle: Text(
              'Beim Öffnen und nach 5 Minuten im Hintergrund fragt Kriegich nach deinem Fingerabdruck '
              'oder der PIN deines Handys. Die Hilfe mit den Telefonnummern geht auch ohne.',
              style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
            ),
          ),
          if (_lockable == false)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _on
                    ? 'Dein Handy hat gerade keine Displaysperre. Bis wieder eine eingerichtet ist, geht „Entsperren“ ohne Abfrage.'
                    : 'Dafür braucht dein Handy eine Displaysperre. Die richtest du in den Android-Einstellungen ein.',
                style: type.bodyLarge,
              ),
            ),
        ],
      ),
    );
  }
}
