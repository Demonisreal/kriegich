import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart' show BarcodeFormat;

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../pair/ledger.dart';
import '../../pair/together.dart';
import '../../pair/vault.dart' show readInvite;
import '../../theme.dart';
import '../account/connect_parts.dart';
import '../account/server_scope.dart';
import '../account/server_screen.dart';
import '../food/in_shop.dart' show things;
import '../food/scan_screen.dart';
import '../food/scanner.dart';
import '../food/shopping_screen.dart';
import '../history/form_sheet.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import 'pair.dart';
import 'pair_note.dart';
import 'pair_scope.dart';
import 'pair_steps.dart';

Future<void> openPair(BuildContext context) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PairScreen()));

class PairScreen extends StatefulWidget {
  const PairScreen({super.key, this.scanner = _camera});

  final Scanner Function() scanner;

  static Scanner _camera() => CameraScanner(const [BarcodeFormat.qrCode]);

  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  late final _scope = PairScope.maybeOf(context)!;
  late final StreamSubscription<void> _changes;
  PairRow? _pair;
  int _shared = 0;
  // ob das Konto am Server zum Einladen da ist
  bool _signedIn = false;
  bool _foodOn = true;
  bool _on = true;
  bool _loaded = false;
  bool _failed = false;
  bool _busy = false;
  String? _trouble;
  int _loads = 0;

  Together get _together => _scope.together;
  AppDb get _db => _together.db;

  @override
  void initState() {
    super.initState();
    _changes = _together.ledger.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final account = ServerScope.maybeOf(context)?.link.syncer.account;
      final signedIn = await account?.signedIn() ?? false;
      final (pair, rows, list, prefs) = await _db.transaction(
        () async =>
            (await _together.ledger.pair(), await _together.ledger.rows(), await _db.shoppingList(), await _db.prefs()),
      );
      final linked = {for (final row in rows) ?row.localId};
      if (!mounted || mine != _loads) return;
      setState(() {
        _pair = pair;
        _shared = list.where((own) => own.$1.doneAt == null && linked.contains(own.$1.id)).length;
        _signedIn = signedIn;
        _foodOn = prefs.foodOn;
        _on = prefs.togetherOn;
        _loaded = true;
        _failed = false;
      });
    } catch (e) {
      logCause('Zu zweit nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // ein zweiter Tipp öffnete alles doppelt
  Future<void> _once(Future<void> Function() act) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _trouble = null;
    });
    try {
      await act();
    } catch (e) {
      logCause('Zu zweit', e);
      if (mounted) setState(() => _trouble = pairRefusal(e));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _load();
      }
    }
  }

  Future<void> _steps({required bool inviting}) async {
    final toList = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            PairSteps(_together, inviting: inviting, pair: _pair?.state == PairState.waiting ? _pair : null),
      ),
    );
    if (toList == true && mounted) await _toList();
  }

  Future<void> _scan() async {
    final code = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => ScanScreen(
          check: (text) => readInvite(text) == null ? (ean: null, store: true) : (ean: text, store: false),
          waker: _scope.waker,
          scanner: widget.scanner,
          hint: 'Halte die Kamera auf den Code von der anderen Person.',
          foreign: badCode,
          typing: false,
        ),
      ),
    );
    if (code == null) return;
    await _together.join(code);
    if (mounted) await _steps(inviting: false);
  }

  Future<void> _signIn() => Navigator.push<void>(
    context,
    MaterialPageRoute(builder: (_) => ServerScreen(ServerScope.of(context).link.syncer.account, foodOn: _foodOn)),
  );

  Future<void> _toList() => Navigator.push<void>(context, MaterialPageRoute(builder: (_) => ShoppingScreen(db: _db)));

  Future<void> _rename() async {
    final name = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _NameSheet(_pair!.label),
    );
    if (name != null) await _together.change(label: name);
  }

  Future<void> _turnOn() async {
    await _db.savePrefs(const SettingsCompanion(togetherOn: Value(true)));
    unawaited(_together.run());
  }

  Future<void> _leave() async {
    final sure = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Verbindung beenden?'),
        content: const Text('Was gemeinsam war, bleibt auf beiden Listen stehen. Danach ändert jeder nur noch seine.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Verbunden bleiben')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Beenden')),
        ],
      ),
    );
    if (sure != true) return;
    final told = await _together.leave();
    if (!mounted) return;
    snack(context, switch (told) {
      Goodbye.told => 'Die Verbindung ist beendet.',
      Goodbye.later =>
        'Bei dir ist die Verbindung beendet. Das andere Handy erfährt es, sobald der Server erreichbar ist.',
      Goodbye.lost =>
        'Bei dir ist die Verbindung beendet. Der Server erfährt es nicht, der Schlüssel war hier nicht lesbar. '
            'Beendet sie auch auf dem anderen Handy.',
    });
  }

  @override
  Widget build(BuildContext context) => SectionPage(
    title: pairHeading,
    photo: 'zuzweit',
    line: !_loaded
        ? null
        : _on
        ? pairLine(_pair)
        : 'Aus',
    children: !_loaded
        ? [if (_failed) LoadFailed(onRetry: _load)]
        : !_on
        ? [AreaRow(name: pairHeading, off: pairOff, on: false, onChanged: (_) => _once(_turnOn))]
        : switch (_pair) {
            PairRow(state: PairState.open) && final pair => _connected(pair),
            PairRow(state: PairState.waiting) && final pair => _halfway(pair),
            _ => _alone(),
          },
  );

  List<Widget> _alone() => [
    if (_pair case final ended?) ...[
      PairNote(_together, ended),
      if (ended.keyless) const SoftNote('Auf einem neuen Handy verbindet ihr euch einmal neu.'),
    ],
    const SoftNote('Teilt euch die Einkaufsliste. Gemeinsam wird nur, was ihr dafür auswählt.'),
    if (_trouble case final trouble?) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 12), child: Say(trouble)),
    Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Acts([
        if (_signedIn)
          blackPill(
            context,
            'Jemanden einladen',
            Icons.person_add_rounded,
            _busy ? null : () => _once(() => _steps(inviting: true)),
          ),
        (_signedIn ? greyPill : blackPill)(
          context,
          'Einladung scannen',
          Icons.qr_code_scanner_rounded,
          _busy ? null : () => _once(_scan),
        ),
      ]),
    ),
    if (!_signedIn && ServerScope.maybeOf(context) != null)
      SectionCard(
        heading: 'Jemanden einladen',
        children: [
          const Soft('Zum Einladen brauchst du dein Konto am Server.'),
          Acts([greyPill(context, 'Anmelden', Icons.login_rounded, _busy ? null : () => _once(_signIn))]),
        ],
      ),
    const _Private(),
  ];

  List<Widget> _halfway(PairRow pair) => [
    SoftNote(
      pair.place == 1
          ? 'Noch ist nichts von deiner Liste hinausgegangen.'
          : 'Ihr seid verbunden. Es fehlen noch drei Antworten von dir.',
    ),
    if (_trouble case final trouble?) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 12), child: Say(trouble)),
    Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Acts([
        blackPill(
          context,
          pair.place == 1 ? 'Code zeigen' : 'Weiter',
          pair.place == 1 ? Icons.qr_code_rounded : Icons.arrow_forward_rounded,
          _busy ? null : () => _once(() => _steps(inviting: pair.place == 1)),
        ),
        greyPill(context, 'Verbindung beenden', Icons.link_off_rounded, _busy ? null : () => _once(_leave)),
      ]),
    ),
    const _Private(),
  ];

  List<Widget> _connected(PairRow pair) => [
    PairNote(_together, pair),
    SectionCard(
      heading: 'Einkaufsliste',
      children: [
        Soft(_shared == 0 ? 'Gerade ist nichts gemeinsam.' : '${things(_shared)} gemeinsam'),
        Acts([greyPill(context, 'Zur Einkaufsliste', Icons.shopping_cart_rounded, () => _once(_toList))]),
      ],
    ),
    SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      value: pair.sameHome,
      onChanged: (on) => _once(() => _together.change(sameHome: on)),
      title: Text('Derselbe Haushalt', style: Theme.of(context).textTheme.titleMedium),
      subtitle: Text(
        'Dann zählt auch als zu Hause, was die andere Person abhakt.',
        style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
      ),
    ),
    const SizedBox(height: 8),
    const SoftNote('Neues kommt, wenn Kriegich offen ist.'),
    if (_trouble case final trouble?) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 12), child: Say(trouble)),
    Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Acts([
        greyPill(context, 'Name ändern', Icons.edit_rounded, _busy ? null : () => _once(_rename)),
        greyPill(context, 'Verbindung beenden', Icons.link_off_rounded, _busy ? null : () => _once(_leave)),
      ]),
    ),
    const _Private(),
  ];
}

class _Private extends StatelessWidget {
  const _Private();

  @override
  Widget build(BuildContext context) => const SectionCard(
    heading: 'Bleibt immer bei dir',
    children: [
      Soft(
        'Stimmung, Medikamente, Therapie, Gewicht, Gesundheitsakte, Hausapotheke, Schlaf, Geld, deine Wege '
        'und wie dein Tag läuft. Die andere Person sieht davon nichts. Du siehst es bei ihr auch nicht.',
      ),
    ],
  );
}

class _NameSheet extends StatefulWidget {
  const _NameSheet(this.name);

  final String name;

  @override
  State<_NameSheet> createState() => _NameSheetState();
}

class _NameSheetState extends State<_NameSheet> {
  late final _name = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isNotEmpty) closeRoute<String>(context, name);
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    foot: ListenableBuilder(
      listenable: _name,
      builder: (context, _) => FilledButton.icon(
        onPressed: _name.text.trim().isEmpty ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
    ),
    children: [
      Semantics(
        header: true,
        child: Text('Wie heißt die Person bei dir?', style: Theme.of(context).textTheme.headlineSmall),
      ),
      const SizedBox(height: 4),
      const Soft('Das steht nur auf deinem Handy.'),
      const SizedBox(height: 16),
      Semantics(
        label: 'Name',
        child: TextField(
          controller: _name,
          maxLength: 30,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(counterText: ''),
          onSubmitted: (_) => _save(),
        ),
      ),
    ],
  );
}
