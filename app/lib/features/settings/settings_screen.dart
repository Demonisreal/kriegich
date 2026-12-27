import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/db.dart';
import '../../debug/sample_data.dart';
import '../../lock/unlocker.dart';
import '../../notify/notifier.dart';
import '../../symbols.dart';
import '../../sync/account.dart';
import '../../theme.dart';
import '../../update/update_run.dart';
import '../../update/update_screen.dart';
import '../../watch/watch.dart';
import '../../weather/weather.dart';
import '../account/server_scope.dart';
import '../account/server_screen.dart';
import '../account/server_stand.dart';
import '../restore/restorer.dart';
import '../food/food.dart' show foodHeading;
import '../signs/signs.dart' show signCount, signsHeading;
import '../signs/signs_screen.dart';
import '../tasks/labels.dart';
import '../therapy/questionnaires.dart';
import 'areas_screen.dart';
import 'backup_screen.dart';
import 'calendar_screen.dart';
import 'export_screen.dart';
import 'food_settings_screen.dart';
import 'lock_settings_screen.dart';
import 'look_screen.dart';
import 'missing.dart';
import 'reminders_screen.dart';
import 'settings_group.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.db,
    required this.notifier,
    required this.calendars,
    required this.unlocker,
    this.updates,
    this.restorer,
    this.weather,
    this.watch,
    this.account,
    this.boegen = loadQuestionnaires,
  });

  final AppDb db;
  final Notifier notifier;
  final Calendars calendars;
  final Unlocker unlocker;
  // ohne updates fehlt die Zeile „Updates“
  final UpdateRun? updates;
  final Restorer? restorer;
  final Weather? weather;
  final Watch? watch;
  // null: ohne SCHRITT_SERVER gebaut, dann fehlt die Zeile „Server“
  final Account? account;
  final LoadBoegen boegen;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String? _reminders;
  String? _areas;
  String? _calendar;
  // null, solange „Essen“ aus ist, dann fehlt auch die Zeile
  String? _food;
  // null, solange „Mein Plan“ aus ist
  String? _signs;
  String? _look;
  String? _server;
  var _filling = false;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    widget.updates?.readVersion();
    _load();
    _life = AppLifecycleListener(onResume: _load);
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  // die Unterseiten lesen selbst: mit einem weitergereichten Stand überschriebe der nächste Tipp dort den neuen
  Future<void> _load() async {
    final account = widget.account;
    final link = ServerScope.maybeOf(context)?.link;
    final prefs = await widget.db.prefs();
    final (on, all) = await areasOn(widget.db, prefs, widget.boegen);
    final pings = await remindersMissing(widget.notifier);
    final cals = await calendarMissing(widget.calendars, prefs);
    final signs = prefs.signsOn ? await signCount(widget.db) : null;
    final server = account == null ? null : serverLine(await standOf(link!, account), DateTime.now());
    if (!mounted) return;
    setState(() {
      _reminders =
          pings ??
          '${prefs.remindersOn ? 'An' : 'Aus'} · Ruhe von ${clock(prefs.quietFromMin)} bis ${clock(prefs.quietToMin)}';
      _areas = watchMissing(widget.watch) ?? '$on von $all an';
      _calendar =
          cals ??
          (!prefs.calendarOn
              ? 'Aus'
              : switch (readIds(prefs).length) {
                  0 => 'Noch keiner gewählt',
                  final n => '$n Kalender verbunden',
                });
      _food = prefs.foodOn ? 'Kalorien ${prefs.kcalOn ? 'an' : 'aus'}' : null;
      _signs = switch (signs) {
        null => null,
        0 => 'Noch keine Zeichen',
        1 => '1 Zeichen',
        final n => '$n Zeichen',
      };
      _look = [
        lookNames[prefs.themeMode]!,
        if (widget.weather case final weather?) 'Wetterfoto ${weather.on ? 'an' : 'aus'}',
      ].join(' · ');
      _server = server;
    });
  }

  Future<void> _open(Widget page) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) await _load();
  }

  String? _version(UpdateRun run) {
    final code = run.code;
    return switch (run.stage) {
      Offer(:final release) => 'Version ${release.name} ist da',
      _ when code == null => null,
      UpToDate() => 'Version 1.0.$code ist aktuell',
      _ => 'Version 1.0.$code',
    };
  }

  Future<void> _fill(int days) async {
    setState(() => _filling = true);
    try {
      await fillSample(widget.db, today: await widget.db.today(), days: days, split: true);
      if (mounted) snack(context, 'Angelegt: Testdaten für $days Tage');
    } on StateError {
      if (mounted) snack(context, 'Nur mit leerer Datenbank.');
    } finally {
      if (mounted) setState(() => _filling = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = widget.db;
    return Scaffold(
      appBar: AppBar(title: const Text('Einstellungen')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          SettingsGroup(
            'Meldungen',
            rows: [
              SettingsRow(
                sym: Sym.bell,
                name: 'Erinnerungen',
                status: _reminders,
                onTap: () => _open(RemindersScreen(db: db, notifier: widget.notifier)),
              ),
            ],
          ),
          SettingsGroup(
            'Was du nutzt',
            rows: [
              SettingsRow(
                sym: Sym.more,
                name: 'Bereiche',
                status: _areas,
                onTap: () => _open(AreasScreen(db: db, boegen: widget.boegen, watch: widget.watch)),
              ),
              SettingsRow(
                sym: Sym.appt,
                name: 'Kalender',
                status: _calendar,
                onTap: () => _open(CalendarScreen(db: db, calendars: widget.calendars)),
              ),
              if (_signs != null)
                SettingsRow(
                  sym: Sym.plan,
                  name: signsHeading,
                  status: _signs,
                  onTap: () => _open(SignsScreen(db: db)),
                ),
              if (_food != null)
                SettingsRow(
                  sym: Sym.cutlery,
                  name: foodHeading,
                  status: _food,
                  onTap: () => _open(FoodSettingsScreen(db: db)),
                ),
            ],
          ),
          SettingsGroup(
            'App',
            rows: [
              SettingsRow(
                sym: Sym.look,
                name: 'Aussehen',
                status: _look,
                onTap: () => _open(LookScreen(db: db, weather: widget.weather)),
              ),
              SettingsRow(
                sym: Sym.lock,
                name: 'Sperre',
                status: widget.unlocker.on ? 'Mit Fingerabdruck oder PIN' : 'Aus',
                onTap: () => _open(LockSettingsScreen(widget.unlocker)),
              ),
              if (widget.account case final account?)
                SettingsRow(
                  sym: Sym.server,
                  name: 'Server',
                  status: _server,
                  onTap: () => _open(ServerScreen(account, foodOn: _food != null)),
                ),
            ],
          ),
          SettingsGroup(
            'Daten',
            rows: [
              SettingsRow(
                sym: Sym.backup,
                name: 'Sicherung',
                status: 'Verschlüsselte Datei, mit Gesundheitsakte',
                onTap: () => _open(BackupScreen(db, restorer: widget.restorer, updates: widget.updates)),
              ),
              SettingsRow(
                sym: Sym.export,
                name: 'Daten exportieren',
                status: 'Lesbare Dateien, nicht verschlüsselt',
                onTap: () => _open(ExportScreen(db)),
              ),
              if (widget.updates case final updates?)
                ListenableBuilder(
                  listenable: updates,
                  builder: (context, _) => SettingsRow(
                    sym: Sym.update,
                    name: 'Updates',
                    status: _version(updates),
                    onTap: () => _open(UpdateScreen(updates)),
                  ),
                ),
            ],
          ),
          // im Release-Build fällt der Zweig samt Generator weg
          if (kDebugMode) ...[
            const Heading('Testdaten', padding: EdgeInsets.fromLTRB(4, 14, 4, 7)),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final days in const [90, 365])
                  OutlinedButton(
                    onPressed: _filling ? null : () => _fill(days),
                    child: Text('Testdaten für $days Tage'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
