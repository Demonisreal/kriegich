import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/key.dart';
import '../../lock/unlocker.dart';
import '../../symbols.dart';
import '../../sync/account.dart';
import '../../sync/api.dart';
import '../../sync/link.dart';
import '../../sync/store.dart';
import '../../sync/tables.dart';
import '../../theme.dart';
import '../../update/update_screen.dart';
import '../shell/section_card.dart';
import 'connect_parts.dart';
import 'connect_screen.dart';
import 'key_steps.dart';
import 'link_labels.dart';
import 'secure.dart';
import 'server_scope.dart';
import 'server_stand.dart';

const _needsFood = 'Für Fotos vom Essen muss in den Einstellungen unter „Bereiche“ auch „Essen“ an sein.';
const _onPhone = 'Deine Einträge sind auf dem Handy gespeichert.';

class ServerScreen extends StatefulWidget {
  const ServerScreen(this.account, {super.key, required this.foodOn, this.now = DateTime.now});

  final Account account;
  // ohne den Bereich „Essen“ gibt es keine Fotos
  final bool foodOn;
  final DateTime Function() now;

  @override
  State<ServerScreen> createState() => _ServerScreenState();
}

class _ServerScreenState extends State<ServerScreen> with Secure {
  late final _scope = ServerScope.of(context);
  ServerStand? _stand;
  bool _leaving = false;
  bool _saving = false;
  String? _hint;

  Link get _link => _scope.link;

  @override
  void initState() {
    super.initState();
    _link.syncer.addListener(_read);
    _load();
  }

  @override
  void dispose() {
    _link.syncer.removeListener(_read);
    super.dispose();
  }

  Future<void> _load() async {
    await _read();
    // wo der Abgleich läuft, fragt der schon
    if (_stand case final stand? when !stand.signedIn || stand.link.phase == SyncPhase.active) return;
    String? hint;
    try {
      // ob die Anmeldung noch gilt, weiß nur der Server
      await widget.account.access();
    } catch (e) {
      logCause('Server nicht gefragt', e);
      hint = switch (e) {
        Offline() => unreachable,
        ApiError(code: 'internal' || ApiError.garbled) => 'Dein Server antwortet gerade nicht richtig.',
        _ => null,
      };
    }
    if (mounted) setState(() => _hint = hint);
    await _read();
  }

  Future<void> _read() async {
    final stand = await standOf(_link, widget.account);
    if (mounted) setState(() => _stand = stand);
  }

  Future<void> _connect() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ConnectScreen(email: _stand?.email, now: widget.now),
      ),
    );
    if (!mounted) return;
    setState(() => _hint = null);
    await _read();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    // wie es ausging, steht danach in der Karte
    await _link.syncer.run();
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _showKey() async {
    final outcome = await _scope.unlocker.unlock();
    if (!mounted) return;
    final refusal = switch (outcome) {
      Unlock.done => null,
      Unlock.cancelled => '',
      Unlock.noLock => 'Dafür braucht dein Handy eine Displaysperre.',
      Unlock.wait => 'Zu viele Versuche. Warte kurz, dann geht es wieder.',
      Unlock.pin => 'Nimm die PIN deines Handys.',
      Unlock.failed => 'Das hat nicht geklappt. Versuch es noch mal.',
    };
    if (refusal == '') return;
    if (refusal != null) return snack(context, refusal);
    try {
      final text = await _link.showKey();
      if (!mounted) return;
      final page = KeyAgain(text, now: widget.now);
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    } on LinkRefused catch (e) {
      if (mounted) snack(context, faultLine(e, widget.now()));
    }
  }

  Future<void> _signOut() async {
    final synced = _stand!.link.phase == SyncPhase.active;
    final sure = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Abmelden?'),
        content: Text(
          synced
              ? 'Danach wird nichts mehr gesichert, bis du dich neu anmeldest. Deine Einträge bleiben auf dem Handy. '
                    'Fotos vom Essen gehen so lange auch nicht.'
              : 'Fotos vom Essen gehen dann erst wieder, wenn du dich neu anmeldest. An deinen Einträgen ändert sich '
                    'nichts.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Angemeldet bleiben')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Abmelden')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _leaving = true);
    var word = 'Abgemeldet.';
    try {
      await _link.signOut();
      await dropSyncEmail();
    } on LinkRefused catch (e) {
      word = e.fault == LinkFault.busy ? 'Gerade wird noch gesichert. Melde dich danach ab.' : notSaved;
    } on KeyUnreadable {
      word = notSaved;
    }
    if (!mounted) return;
    setState(() {
      _leaving = false;
      _hint = null;
    });
    snack(context, word);
    await _read();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Server')),
    body: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: switch (_stand) {
          null => const [],
          final stand => [
            ...switch (stand.link.phase) {
              SyncPhase.none when stand.before => _before(stand),
              SyncPhase.none when stand.signedIn => _photosOnly(stand),
              SyncPhase.none => stand.email == null ? _never() : _over(),
              SyncPhase.active => _active(stand),
              SyncPhase.signedOut => _signedOut(stand),
              SyncPhase.moved => _moved(stand),
            },
            if (_leaving || _hint != null) Say(_leaving ? 'Wird abgemeldet …' : _hint!),
            if (_keyed(stand) || _signedIn(stand))
              Acts([
                if (_keyed(stand)) greyPill(context, 'Schlüssel zeigen', Icons.key_rounded, _showKey),
                if (_signedIn(stand)) greyPill(context, 'Abmelden', Icons.logout_rounded, _leaving ? null : _signOut),
              ]),
          ],
        },
      ),
    ),
  );

  static bool _signedIn(ServerStand stand) => stand.signedIn || stand.link.phase == SyncPhase.active;

  // auch abgemeldet, ein neues Handy braucht ihn vielleicht noch
  static bool _keyed(ServerStand stand) => stand.link.phase != SyncPhase.none && stand.link.slot != null;

  Widget _in(String word) => Acts([blackPill(context, word, Icons.login_rounded, _connect)]);

  Widget _mail(String? email) {
    final type = Theme.of(context).textTheme;
    if (email == null) return Text('Du bist angemeldet.', style: type.titleMedium);
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Angemeldet als', style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
          Text(email, style: type.titleMedium),
        ],
      ),
    );
  }

  Widget get _photos => widget.foodOn
      ? const Say(
          'Unter „Essen“ stehen beim Eintragen „Foto“ und „Aus der Galerie“. Kriegich schlägt dir daraus den Eintrag '
          'vor.',
        )
      : const Soft(_needsFood);

  List<Widget> _never() => [
    const Say(
      'Dein Server kann deine Einträge laufend sichern, verschlüsselt. Und du kannst dein Essen fotografieren, dann '
      'schlägt dir Kriegich den Eintrag vor. Alles andere geht auch ohne.',
    ),
    const Soft(notIncluded),
    if (!widget.foodOn) const Soft(_needsFood),
    _in('Anmelden'),
  ];

  List<Widget> _over() => [
    const Say(
      'Du bist nicht mehr angemeldet. Das ist normal, ohne Abgleich gilt eine Anmeldung höchstens 30 Tage. '
      'An deinen Einträgen hat sich nichts geändert.',
    ),
    Soft(widget.foodOn ? 'Fotos vom Essen gehen wieder, sobald du dich neu anmeldest.' : _needsFood),
    _in('Neu anmelden'),
  ];

  List<Widget> _before(ServerStand stand) => [
    const Say('Der Abgleich ist aus. Melde dich wieder an, dann wird weiter gesichert.'),
    const Soft('Vorher fragt Kriegich, welcher Stand gelten soll: der vom Server oder der von diesem Handy.'),
    _in('Neu anmelden'),
  ];

  List<Widget> _photosOnly(ServerStand stand) => [
    _mail(stand.email),
    _photos,
    SectionCard(
      heading: 'Einträge sichern',
      children: [
        const Say('Noch sichert dein Server deine Einträge nicht. Zum Einschalten meldest du dich noch einmal an.'),
        const Soft(notIncluded),
        Acts([blackPill(context, 'Abgleich einschalten', Icons.sync_rounded, _connect)]),
      ],
    ),
    const Soft('Ohne Abgleich meldest du dich nach höchstens 30 Tagen neu an.'),
  ];

  List<Widget> _active(ServerStand stand) => [
    _mail(stand.email),
    SectionCard(
      heading: 'Sicherung',
      children: [
        _last(stand),
        Say(_saving ? 'Wird gesichert …' : _now(stand)),
        ..._trouble(stand),
        Acts([
          if (stand.link.lastError case 'newer' when _scope.updates != null)
            FilledButton.icon(
              onPressed: () => openUpdates(context, _scope.updates!),
              icon: Symbol(
                Sym.update,
                size: iconSize(context),
                ink: Palette.of(context).onPill,
                spark: Palette.of(context).pill,
              ),
              label: const Text('Nach Update suchen'),
            )
          else
            blackPill(context, 'Jetzt sichern', Icons.cloud_upload_rounded, _saving || _leaving ? null : _save),
        ]),
      ],
    ),
    if (stand.waiting > 0) _list(stand),
    const Soft('$notIncluded In der Sicherungsdatei stehen sie, nur Fotos zu Aufgaben und von Kassenbons nicht.'),
    _photos,
    const Soft('Öffnest du Kriegich 90 Tage lang nicht, meldest du dich danach neu an.'),
  ];

  List<Widget> _signedOut(ServerStand stand) => [
    const Say('Bitte melde dich neu an. Dann wird weiter gesichert.'),
    _last(stand),
    Say([?_missing(stand), _onPhone].join(' ')),
    _in('Neu anmelden'),
    if (stand.waiting + stand.stuck > 0) _list(stand),
  ];

  List<Widget> _moved(ServerStand stand) => [
    Text(elsewhere, style: Theme.of(context).textTheme.titleMedium),
    Say('Was du hier einträgst, wird nicht mehr gesichert. ${_missing(stand) ?? 'Bisher fehlt dort nichts von hier.'}'),
    const Soft(
      'Du kannst Kriegich hierher zurückholen. Nach dem Anmelden wählst du: den Stand vom anderen Handy oder den von '
      'diesem.',
    ),
    const Soft(
      'Warst du das nicht? Setz zuerst auf deinem Server Passwort und Code neu, das meldet alle ab. Hol Kriegich '
      'danach zurück.',
    ),
    Acts([blackPill(context, 'Hierher zurückholen', Icons.smartphone_rounded, _connect)]),
    if (stand.waiting + stand.stuck > 0) _list(stand),
  ];

  static String? _missing(ServerStand stand) => switch ((stand.waiting + stand.stuck, notCompared(stand.link))) {
    (0, false) => null,
    (0, true) => 'Ob auf dem Server etwas von hier fehlt, weiß Kriegich nicht.',
    (final n, false) => unsaved(n),
    (final n, true) => '${unsaved(n)} Vielleicht fehlt auf dem Server noch mehr.',
  };

  Widget _last(ServerStand stand) => Text(switch (stand.link.lastOkAt) {
    final last? when !stand.link.clearing => 'Zuletzt gesichert: ${moment(last, widget.now())}',
    _ => 'Noch nicht ganz gesichert',
  }, style: Theme.of(context).textTheme.titleMedium);

  String _now(ServerStand stand) => switch (stand.link.lastError) {
    'offline' => 'Gerade keine Verbindung. $_onPhone',
    'refused' => 'Der Server antwortet nicht wie erwartet. $_onPhone',
    'key' => '$keyNow Starte dein Handy neu, dann geht es meist wieder. $_onPhone',
    'newer' => '$updateFirst Dann wird weiter gesichert. $_onPhone',
    'failed' => 'Das Sichern hat gerade nicht geklappt. Kriegich versucht es wieder. $_onPhone',
    _ when comparing(stand.link, widget.now()) =>
      stand.waiting > 0
          ? '${unsaved(stand.waiting)} Der Rest wird noch verglichen.'
          : 'Wird noch verglichen. Danach steht hier, ob alles gesichert ist.',
    _ when stand.waiting > 0 => unsaved(stand.waiting),
    _ when stand.stuck > 0 => 'Alles andere ist gesichert.',
    _ => 'Alles ist gesichert.',
  };

  List<Widget> _trouble(ServerStand stand) {
    final stuck = stand.open.where((w) => w.stuck);
    final (broken, surplus) = (stand.link.broken, stand.link.surplus);
    return [
      if (stand.stuck > 0)
        Say(
          '${stand.stuck == 1 ? '1 Eintrag lässt sich' : '${entries(stand.stuck)} lassen sich'} nicht sichern: '
          '${[for (final part in SyncPart.values)
            if (stuck.any((w) => w.part == part)) partNames[part]].join(', ')}. '
          'Änderst du ${stand.stuck == 1 ? 'ihn' : 'sie'} und speicherst neu, versucht Kriegich es noch mal.',
        ),
      if (broken > 0)
        Say(
          broken == 1
              ? '1 Datensatz auf dem Server lässt sich nicht öffnen. Er bleibt dort liegen und stört nicht. Fehlt dir '
                    'hier etwas, trag es neu ein.'
              : '$broken Datensätze auf dem Server lassen sich nicht öffnen. Sie bleiben dort liegen und stören '
                    'nicht. Fehlt dir hier etwas, trag es neu ein.',
        ),
      if (surplus > 0)
        Say(
          '${entries(surplus)} ${surplus == 1 ? 'steht' : 'stehen'} nur auf dem Server. '
          'Du musst nichts tun, Kriegich ändert dort nichts.',
        ),
    ];
  }

  Widget _list(ServerStand stand) => Folded(
    'Noch nicht gesichert',
    children: [
      for (final part in SyncPart.values)
        if (stand.open.where((w) => w.part == part).toList() case final own when own.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(partNames[part]!, style: Theme.of(context).textTheme.bodyLarge),
                  Text(
                    perDay(own, stand.today),
                    style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                  ),
                ],
              ),
            ),
          ),
    ],
  );
}
