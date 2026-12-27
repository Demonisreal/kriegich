import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../notify/notifier.dart';
import '../../theme.dart';
import '../tasks/labels.dart';
import 'missing.dart';

class RemindersScreen extends StatefulWidget {
  const RemindersScreen({super.key, required this.db, required this.notifier});

  final AppDb db;
  final Notifier notifier;

  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends State<RemindersScreen> {
  Setting? _prefs;
  var _medsOn = false;
  // gleiche Zeiten hießen im Planer „keine Ruhezeit“, hartnäckige Pings kämen dann auch nachts
  var _same = false;
  bool? _permitted;
  bool? _battery;
  // wer aus den Android-Einstellungen zurückkommt, soll den neuen Stand sehen
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _load();
    _check();
    _life = AppLifecycleListener(onResume: _check);
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await widget.db.prefs();
    final medsOn = await widget.db.medsOn(await widget.db.today());
    if (!mounted) return;
    setState(() {
      _prefs = prefs;
      _medsOn = medsOn;
    });
  }

  Future<void> _check() async {
    final permitted = await widget.notifier.permitted();
    final battery = await widget.notifier.ignoresBattery();
    if (!mounted) return;
    setState(() {
      _permitted = permitted;
      _battery = battery;
    });
  }

  void _save(SettingsCompanion change) {
    setState(() => _prefs = _prefs!.copyWithCompanion(change));
    widget.db.savePrefs(change);
  }

  Future<void> _pickQuiet({required bool from}) async {
    final Setting(quietFromMin: start, quietToMin: end) = _prefs!;
    final min = from ? start : end;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: min ~/ 60, minute: min % 60),
      helpText: from ? 'Ruhezeit ab' : 'Ruhezeit bis',
    );
    if (picked == null || !mounted) return;
    final at = picked.hour * 60 + picked.minute;
    _same = at == (from ? end : start);
    if (_same) return setState(() {});
    _save(from ? SettingsCompanion(quietFromMin: Value(at)) : SettingsCompanion(quietToMin: Value(at)));
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return Scaffold(
      appBar: AppBar(title: const Text('Erinnerungen')),
      body: switch (_prefs) {
        null => null,
        final prefs => ListView(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: prefs.remindersOn,
              onChanged: (on) => _save(SettingsCompanion(remindersOn: Value(on))),
              title: Text('Erinnerungen schicken', style: type.titleMedium),
              subtitle: Text('Aus heißt: keine Erinnerungen an Aufgaben und kein Hinweis am Abend.', style: note),
            ),
            const SizedBox(height: 12),
            Text('Ruhezeit', style: type.titleMedium),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                Semantics(
                  label: 'Ruhezeit ab ${clock(prefs.quietFromMin)}, ändern',
                  button: true,
                  excludeSemantics: true,
                  onTap: () => _pickQuiet(from: true),
                  child: OutlinedButton.icon(
                    onPressed: () => _pickQuiet(from: true),
                    icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
                    label: Text('ab ${clock(prefs.quietFromMin)}'),
                  ),
                ),
                Semantics(
                  label: 'Ruhezeit bis ${clock(prefs.quietToMin)}, ändern',
                  button: true,
                  excludeSemantics: true,
                  onTap: () => _pickQuiet(from: false),
                  child: OutlinedButton.icon(
                    onPressed: () => _pickQuiet(from: false),
                    icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
                    label: Text('bis ${clock(prefs.quietToMin)}'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Semantics(
              liveRegion: _same,
              child: Text(
                _same
                    ? 'Anfang und Ende brauchen verschiedene Uhrzeiten. Die Ruhezeit bleibt, wie sie war.'
                    : _medsOn
                    ? 'In der Ruhezeit kommt nichts, außer leisen Erinnerungen an Einnahmen. '
                          'Erinnerungen ohne Uhrzeit kommen eine Stunde nach ihrem Ende.'
                    : 'In der Ruhezeit kommt nichts. Erinnerungen ohne Uhrzeit kommen eine Stunde nach ihrem Ende.',
                style: _same ? type.bodyLarge : note,
              ),
            ),
            if (prefs.remindersOn) ...[
              const SizedBox(height: 16),
              Text('Für neue Aufgaben', style: type.titleMedium),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final level in Reminder.values)
                    ChoiceChip(
                      label: Text(reminderLabels[level]!),
                      selected: level == prefs.reminderLevel,
                      onSelected: (_) => _save(SettingsCompanion(reminderLevel: Value(level))),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            if (_permitted case final ok?)
              ok
                  ? Text('Benachrichtigungen sind erlaubt.', style: note)
                  : Missing(
                      text: 'Benachrichtigungen sind aus. So kommt keine Erinnerung bei dir an.',
                      onOpen: widget.notifier.openSettings,
                    ),
            const SizedBox(height: 8),
            if (_battery case final ok?)
              ok
                  ? Text('Android lässt Kriegich im Hintergrund laufen.', style: note)
                  : Missing(
                      text: 'Android darf Kriegich zum Akkusparen anhalten. Dann kommen Erinnerungen zu spät oder gar nicht.',
                      onOpen: widget.notifier.requestBattery,
                    ),
            const SizedBox(height: 8),
            Text('Auf dem Samsung trag Kriegich außerdem unter Akku bei „Nie schlafende Apps“ ein.', style: note),
          ],
        ),
      },
    );
  }
}
