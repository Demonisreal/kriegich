import 'package:material_ui/material_ui.dart';

import '../../data/backup.dart' show minPassword;
import '../../data/cause.dart';
import '../../data/db.dart' show AlarmRow;
import '../../data/restore.dart';
import '../../symbols.dart';
import '../../sync/store.dart';
import '../../theme.dart';
import '../../update/update_run.dart';
import '../../update/update_screen.dart';
import '../../wake/wake.dart' show extraDay;
import '../account/connect_parts.dart' show PickCard;
import '../account/link_labels.dart' show moment;
import '../help/hotlines.dart';
import '../settings/backup_sheet.dart';
import '../tasks/labels.dart' show clock;
import '../wake/labels.dart' show alarmSpan, daysOf, months;
import 'restorer.dart';

const _faults = {
  BackupFault.password:
      'Das Passwort passt nicht. Achte auf die Striche zwischen den Wörtern. Stimmt es sicher, ist die Datei '
      'beschädigt.',
  BackupFault.short: 'Das Passwort hat mindestens $minPassword Zeichen.',
  BackupFault.notBackup: 'Das ist keine Sicherung von Kriegich.',
  BackupFault.empty: 'Die Datei ist leer. Vielleicht war das Hochladen damals nicht fertig.',
  BackupFault.damaged:
      'Die Sicherung ist beschädigt und lässt sich nicht einspielen. Hast du sie noch woanders, nimm die.',
  BackupFault.newer: 'Die Sicherung kommt aus einer neueren Version von Kriegich. Hol erst das Update.',
  BackupFault.unreadable: 'Die Datei lässt sich nicht lesen. Liegt sie in der Cloud, lade sie erst auf das Handy.',
  BackupFault.noSpace:
      'Zu wenig Platz auf dem Handy. Mach etwas frei und versuch es noch mal. Deine Einträge sind unverändert.',
  BackupFault.wakeSoon: _wakeSoon,
  BackupFault.health: 'Noch ist nichts passiert. Wähl erst, welche Gesundheitsakte gelten soll.',
  BackupFault.failed: 'Das Einspielen hat nicht geklappt. Deine Einträge sind unverändert.',
};
const _notReopened = 'Das hat nicht geklappt. Schließ Kriegich ganz und öffne es noch mal.';
const _wakeSoon = 'In der nächsten Stunde klingelt dein Wecker. Danach geht das Einspielen.';

enum _Step { start, fetching, password, checking, summary, running, restarting }

// was auf dem Handy gerade steht
typedef _Own = ({bool used, DateTime? last, bool alarms, bool synced});

class RestoreScreen extends StatefulWidget {
  const RestoreScreen(this.restorer, {super.key, this.updates, this.unreadable = false, this.now = DateTime.now});

  final Restorer restorer;
  final UpdateRun? updates;
  // der Keystore liest den Schlüssel gerade nicht, ein Neustart des Handys hilft oft schon
  final bool unreadable;
  final DateTime Function() now;

  @override
  State<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends State<RestoreScreen> {
  final _typed = TextEditingController();
  var _step = _Step.start;
  BackupRefused? _refused;
  String? _name;
  BackupLook? _backup;
  _Own? _own;
  // null: lässt sich gerade nicht lesen
  HealthLook? _akte;
  // nur gesetzt, wenn die Seite danach fragt
  HealthSide? _side;
  bool _near = false;
  bool _asking = false;

  bool get _locked => _step == _Step.running || _step == _Step.restarting;

  @override
  void dispose() {
    if (!_locked) widget.restorer.cancel().ignore();
    _typed.dispose();
    super.dispose();
  }

  void _to(_Step step, [BackupRefused? refused]) {
    if (!mounted) return;
    setState(() {
      _step = step;
      _refused = refused;
    });
  }

  Future<void> _pick() async {
    _to(_Step.fetching);
    try {
      final name = await widget.restorer.pick();
      _name = name;
      _typed.clear();
      _to(name == null ? _Step.start : _Step.password);
    } catch (e) {
      _to(_Step.start, refusal(e));
    }
  }

  Future<void> _check([BackupRefused? before]) async {
    FocusScope.of(context).unfocus();
    _to(_Step.checking);
    try {
      final backup = await widget.restorer.look(_typed.text);
      final wakes = await widget.restorer.host.wakes();
      final akte = await widget.restorer.akte();
      _own = await _readOwn(wakes.planned);
      _backup = backup;
      _akte = akte;
      _side = akte != null && sureSide(phone: akte, backup: backup.health) == null
          ? newerSide(phone: akte, backup: backup.health)
          : null;
      _near = wakes.soon;
      _to(_Step.summary, before);
    } catch (e) {
      final refused = refusal(e);
      final again = refused.fault == BackupFault.password || refused.fault == BackupFault.short;
      _to(again ? _Step.password : _Step.start, refused);
    }
  }

  Future<_Own> _readOwn(bool alarms) async {
    final db = widget.restorer.live?.db;
    if (db == null) return (used: false, last: null, alarms: alarms, synced: false);
    try {
      final synced = (await SyncStore(db).state()).phase == SyncPhase.active;
      return (used: (await db.prefs()).onboarded, last: await lastEntry(db), alarms: alarms, synced: synced);
    } catch (e) {
      logCause('Eigene Einträge nicht gelesen', e);
      return (used: true, last: null, alarms: alarms, synced: false);
    }
  }

  Future<void> _run() async {
    _to(_Step.running);
    try {
      final went = await widget.restorer.run(_backup!, health: _side, onSwitched: () => _to(_Step.restarting));
      if (went) return;
      _near = true;
      _to(_Step.summary);
    } catch (e) {
      final refused = refusal(e);
      // beim Ansehen war noch keine Frage nötig oder die Akte nicht lesbar
      if (refused.fault == BackupFault.health && mounted) return _check(refused);
      _to(_Step.start, refused);
    }
  }

  Future<void> _askAgain() async {
    setState(() => _asking = true);
    final near = (await widget.restorer.host.wakes()).soon;
    if (!mounted) return;
    setState(() {
      _asking = false;
      _near = near;
    });
  }

  Widget _main(String word, IconData icon, VoidCallback? go) => FilledButton.icon(
    onPressed: go,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  Widget _grey(String word, IconData icon, VoidCallback? go) => OutlinedButton.icon(
    onPressed: go,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  Widget _symbolGrey(String word, Sym sym, VoidCallback? go) {
    final p = Palette.of(context);
    return OutlinedButton.icon(
      onPressed: go,
      icon: Symbol(sym, size: iconSize(context), ink: p.ink, spark: p.chip),
      label: Text(word),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_locked,
    child: Scaffold(
      appBar: AppBar(title: const Text('Sicherung einspielen'), automaticallyImplyLeading: !_locked),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: switch (_step) {
          _Step.start || _Step.fetching => _start(),
          _Step.password || _Step.checking => _password(),
          _Step.summary => _summary(_backup!, _own!),
          _Step.running => [_say('Deine Einträge werden eingespielt … Lass Kriegich offen.')],
          _Step.restarting => [
            _say(
              'Gleich fertig. Kriegich schließt sich kurz und öffnet sich wieder. Wenn nicht, tipp auf das Symbol. '
              'Erst dann sind deine Wecker gestellt.',
            ),
          ],
        },
      ),
    ),
  );

  Widget _say(String text) =>
      Semantics(liveRegion: true, child: Text(text, style: Theme.of(context).textTheme.bodyLarge));

  Widget _soft(String text) =>
      Text(text, style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft));

  Widget _strong(String text) =>
      Semantics(liveRegion: true, child: Text(text, style: Theme.of(context).textTheme.titleMedium));

  Widget _buttons(List<Widget> all) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Wrap(spacing: 8, runSpacing: 8, children: all),
  );

  List<Widget> _start() {
    if (_step == _Step.fetching) {
      return [
        _say('Die Datei wird geholt … Dauert es zu lange, geh zurück und lade sie erst auf das Handy.'),
        _buttons([_main('Datei wählen', Icons.folder_open_rounded, null)]),
      ];
    }
    final refused = _refused;
    if (refused == null) {
      return [
        if (widget.unreadable) ...[
          _strong('Starte vorher das Handy neu. Vielleicht gehen deine Einträge dann wieder auf.'),
          const SizedBox(height: 12),
        ],
        _soft(
          'Wähl die Datei, die du mit „Sicherung speichern“ abgelegt hast. Sie heißt „Kriegich-sicherung“ mit Datum.',
        ),
        const SizedBox(height: 12),
        _soft('Im Passwortmanager heißt das Passwort „Sicherung“ mit Datum.'),
        _buttons([_main('Datei wählen', Icons.folder_open_rounded, _pick)]),
      ];
    }

    final updates = widget.updates;
    final type = Theme.of(context).textTheme;
    return [
      _say(_faults[refused.fault]!),
      if (refused.cause case final cause?) ...[
        const SizedBox(height: 8),
        Text('Fehler: $cause', style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
      ],
      _buttons(switch (refused.fault) {
        BackupFault.newer when updates != null => [
          FilledButton.icon(
            onPressed: () => openUpdates(context, updates),
            icon: Symbol(
              Sym.update,
              size: iconSize(context),
              ink: Palette.of(context).onPill,
              spark: Palette.of(context).pill,
            ),
            label: const Text('Nach Update suchen'),
          ),
          _grey('Andere Datei', Icons.folder_open_rounded, _pick),
        ],
        // der Arbeitsordner ist weg, es geht wieder bei der Datei los
        BackupFault.noSpace ||
        BackupFault.failed ||
        BackupFault.wakeSoon => [_main('Noch mal versuchen', Icons.refresh_rounded, () => _to(_Step.start))],
        _ => [_main('Andere Datei', Icons.folder_open_rounded, _pick)],
      }),
    ];
  }

  List<Widget> _password() {
    final checking = _step == _Step.checking;
    final type = Theme.of(context).textTheme;
    final hint = checking ? 'Die Sicherung wird geprüft …' : _faults[_refused?.fault];
    return [
      Text(_name!, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
      const Heading('Passwort'),
      Semantics(
        label: 'Passwort der Sicherung',
        child: TextField(
          controller: _typed,
          enabled: !checking,
          // sichtbar wie beim Speichern, sechs Wörter tippt niemand blind
          keyboardType: TextInputType.visiblePassword,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          minLines: 1,
          maxLines: 3,
          onChanged: (_) {
            if (_refused != null) setState(() => _refused = null);
          },
          onSubmitted: (_) => _check(),
          decoration: const InputDecoration(hintText: 'sechs Wörter mit Strichen oder dein eigenes', hintMaxLines: 3),
        ),
      ),
      if (hint != null) ...[const SizedBox(height: 12), _say(hint)],
      _buttons([
        _main('Prüfen', Icons.check_rounded, checking ? null : _check),
        _grey('Andere Datei', Icons.folder_open_rounded, checking ? null : _pick),
      ]),
    ];
  }

  String _day(DateTime t) => '${t.day}. ${months[t.month - 1]} ${t.year}';

  String _time(DateTime t) => clock(t.hour * 60 + t.minute);

  List<Widget> _summary(BackupLook backup, _Own own) {
    final today = widget.now();
    final tasks = backup.tasks == 1 ? '1 Aufgabe' : '${backup.tasks} Aufgaben';
    final last = backup.last;
    final mine = own.last;
    // ein Extra-Wecker, dessen Tag vorbei ist, klingelt danach nicht mehr
    bool rings(AlarmRow a) => extraDay(a)?.add(Duration(minutes: a.timeMin)).isAfter(today) ?? true;
    final alarms = [for (final a in backup.alarms.where(rings)) '${daysOf(a)} ${alarmSpan(a)}'];
    final more = alarms.length - 3;
    final live = widget.restorer.live;

    final isToday = mine != null && DateUtils.isSameDay(mine, today);
    return [
      _say(
        [
          'In der Sicherung: $tasks.',
          if (last != null) 'Letzter Eintrag am ${_day(last)} um ${_time(last)}.',
        ].join(' '),
      ),
      const SizedBox(height: 12),
      if (alarms.isEmpty)
        _strong('Danach klingelt kein Wecker.')
      else
        _say('Danach klingelt: ${alarms.take(3).join(', ')}${more > 0 ? ' und $more weitere' : ''}.'),
      if (alarms.isNotEmpty) ...[
        const SizedBox(height: 4),
        _soft(
          'Gestellt sind sie, sobald Kriegich danach wieder offen ist. Läge einer davon in der nächsten Stunde, '
          'klingelt er erst beim nächsten Mal.',
        ),
      ],
      if (own.alarms) ...[const SizedBox(height: 12), _say('Deine jetzigen Wecker sind danach weg.')],
      if (own.used) ...[
        const SizedBox(height: 12),
        _say(
          [
            switch (_side) {
              null when _stays(backup) => 'Das ersetzt alles, was jetzt in Kriegich steht, außer der Gesundheitsakte.',
              null => 'Das ersetzt alles, was jetzt in Kriegich steht.',
              _ => 'Das ersetzt alles, was jetzt in Kriegich steht. Für die Gesundheitsakte wählst du unten.',
            },
            'Die Hausapotheke wird zusammengeführt.',
            if (mine != null)
              isToday
                  ? 'Dein letzter Eintrag hier ist von heute, ${_time(mine)}.'
                  : 'Dein letzter Eintrag hier ist vom ${_day(mine)}, ${_time(mine)}.',
          ].join(' '),
        ),
        if (last != null && mine != null && last.isBefore(mine)) ...[
          const SizedBox(height: 4),
          _strong('Was nach der Sicherung dazukam, fehlt dann.'),
        ],
        if (own.synced) ...[
          const SizedBox(height: 12),
          _say(
            'Der Abgleich mit deinem Server ist danach aus. Willst du ihn wieder, meldest du dich in den Einstellungen '
            'unter „Server“ neu an und wählst, welcher Stand gilt.',
          ),
        ],
        const SizedBox(height: 12),
        _soft(
          'Deine jetzigen Einträge bleiben mindestens 30 Tage als Reserve auf dem Handy. '
          'Selbst zurückholen kannst du sie nur mit einer eigenen Sicherung.',
        ),
      ] else if (live == null) ...[
        const SizedBox(height: 12),
        _soft('Die Datei, die sich nicht öffnen lässt, bleibt auf dem Handy.'),
      ],
      if (_side == null) ...[const SizedBox(height: 12), _soft(_akteLine(backup))],
      const SizedBox(height: 12),
      _soft(
        [
          'Danach stellst du neu ein: Kalender. Auf einem neuen Handy auch App-Sperre, Weckmusik und den Ort fürs '
              'Wetterfoto.',
          if (backup.calendar) 'Alte Einträge von Kriegich im Kalender können dabei doppelt werden.',
        ].join(' '),
      ),
      if (_side case final side?) ..._question(backup, side),
      if (_near) ...[const SizedBox(height: 12), _say(_wakeSoon)],
      _buttons([
        if (own.used && live != null)
          _symbolGrey('Erst Sicherung speichern', Sym.backup, () => showBackupSheet(context, live.db)),
        if (_near)
          _main('Noch mal versuchen', Icons.refresh_rounded, _asking ? null : _askAgain)
        else
          _main('Jetzt einspielen', Icons.settings_backup_restore_rounded, _run),
      ]),
    ];
  }

  // die vom Handy hat eigene Einträge und gilt ohne Frage weiter
  bool _stays(BackupLook backup) => switch (_akte) {
    final phone? => phone.own && sureSide(phone: phone, backup: backup.health) == HealthSide.phone,
    null => false,
  };

  String _akteLine(BackupLook backup) {
    const none = 'In der Sicherung steht keine Gesundheitsakte.';
    const comes = 'Die Gesundheitsakte kommt aus der Sicherung.';
    final there = backup.health.own;
    if (widget.restorer.newKey) {
      return there ? comes : '$none Sie steckt nur noch in der alten Datei, die auf dem Handy bleibt.';
    }
    if (_akte == null) {
      return 'Die Gesundheitsakte auf diesem Handy lässt sich gerade nicht lesen. '
          '${there ? 'Bleibt das so, gilt die aus der Sicherung.' : none} Die alte Datei bleibt auf dem Handy.';
    }
    if (_stays(backup)) return 'Die Gesundheitsakte auf diesem Handy bleibt.';
    return there ? comes : none;
  }

  List<Widget> _question(BackupLook backup, HealthSide side) {
    final type = Theme.of(context).textTheme;
    PickCard card(String name, HealthSide own, DateTime? last) => PickCard(
      name: name,
      on: side == own,
      onTap: () => setState(() => _side = own),
      lines: [
        Text(
          last == null ? 'Letzte Änderung unbekannt' : 'Zuletzt geändert: ${moment(last, widget.now())}',
          style: type.bodyLarge,
        ),
      ],
    );
    return [
      const SizedBox(height: 24),
      if (_faults[_refused?.fault] case final why?) ...[_say(why), const SizedBox(height: 12)],
      Semantics(header: true, child: Text('Welche Gesundheitsakte soll gelten?', style: type.titleMedium)),
      const SizedBox(height: 4),
      _soft('Auf diesem Handy und in der Sicherung steht nicht dasselbe. Es gilt immer eine ganz.'),
      const SizedBox(height: 12),
      card('Von diesem Handy', HealthSide.phone, _akte!.last),
      card('Aus der Sicherung', HealthSide.backup, backup.health.last),
      const SizedBox(height: 2),
      _say(switch (side) {
        HealthSide.phone =>
          'Was nur in der Akte aus der Sicherung steht, fehlt danach. In der Sicherungsdatei bleibt es.',
        HealthSide.backup =>
          'Was nur in der Akte auf diesem Handy steht, fehlt danach. Die alte Datei bleibt mindestens 30 Tage '
              'auf dem Handy.',
      }),
    ];
  }
}

// alles ist umgestellt, nur klingelt gleich ein Wecker oder Kriegich lag im Hintergrund; der nächste Start macht den Rest
class RestoreReadyScreen extends StatefulWidget {
  const RestoreReadyScreen(this.host, {super.key});

  final RestoreHost host;

  @override
  State<RestoreReadyScreen> createState() => _RestoreReadyScreenState();
}

class _RestoreReadyScreenState extends State<RestoreReadyScreen> {
  late final AppLifecycleListener _life;
  bool _busy = false;
  String? _why;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _reopen);
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _reopen() async {
    if (_busy) return;
    setState(() => _busy = true);
    String? why;
    try {
      if (!await widget.host.relaunch()) {
        why = (await widget.host.wakes()).soon
            ? 'In der nächsten Stunde klingelt noch ein Wecker. Danach geht es.'
            : _notReopened;
      }
    } catch (e) {
      logCause('Neu öffnen gescheitert', e);
      why = _notReopened;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _why = why;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopScope(
      canPop: false,
      child: Scaffold(
        // auch nach dem Holen vom Server
        appBar: AppBar(title: const Text('Gleich fertig')),
        body: ListView(
          padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                'Alles ist vorbereitet. Tipp auf „Neu öffnen“. Dann sind deine Einträge da und deine Wecker gestellt.',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
            if (_why case final why?) ...[
              const SizedBox(height: 12),
              Semantics(liveRegion: true, child: Text(why, style: Theme.of(context).textTheme.bodyLarge)),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _reopen,
                  icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
                  label: const Text('Neu öffnen'),
                ),
                OutlinedButton.icon(
                  onPressed: () =>
                      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const HotlinesPage())),
                  icon: Symbol(Sym.help, size: iconSize(context), ink: p.ink, spark: p.chip),
                  label: const Text('Hilfe'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

void openRestore(BuildContext context, Restorer restorer, {UpdateRun? updates, bool unreadable = false}) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => RestoreScreen(restorer, updates: updates, unreadable: unreadable),
      ),
    );
