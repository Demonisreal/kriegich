import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/ai_told.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/receipt_photos.dart';
import '../../data/receipts.dart';
import '../../sync/account.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import '../history/form_sheet.dart' show SaveScope;
import '../money/amounts.dart';
import '../money/money.dart' show Done;
import '../month/photo_pick.dart' show pickPlatePhoto;
import '../settings/area_row.dart';
import '../shell/ai_notice.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/section_card.dart';
import 'check_screen.dart';
import 'purchases.dart';
import 'shot_editor.dart';

typedef ReceiptAi = ({Account account, PhotoKit photos});

// read: die Antwort steht im Entwurf mit dieser ID
typedef _End = ({String? read, Done? done});

// größer als das, was verschickt wird: verkleinert wird erst nach dem Schneiden
const _gallerySide = 4000;

const _sent = [
  'Die Fotos gehen zugeschnitten, geschwärzt und ohne Ort und Zeit an deinen Server. Der fragt damit Claude, eine KI '
      'der Firma Anthropic. Sonst geht nichts mit.',
  'Vor jedem Senden siehst du genau, was rausgeht. Medikamente und Kartendaten schwärzt du dort selbst.',
  'Kriegich löscht die Fotos beim Eintragen, außer du hebst sie dort auf. Nicht eingetragen sind sie nach 14 Tagen weg. '
      'Dein Server behält sie nicht. Anthropic löscht sie nach eigenen Angaben nach spätestens 30 Tagen, in Ausnahmen später.',
];

String waitingText(String until, String today) => 'Bon wartet, bis ${nearDay(until, today)}';

// ohne draftId beginnt ein neuer Bon
Future<void> openSend(
  BuildContext context,
  AppDb db,
  ReceiptAi ai, {
  String? draftId,
  DateTime Function() now = DateTime.now,
}) async {
  final end = await Navigator.push(
    context,
    MaterialPageRoute<_End>(
      builder: (_) => SendScreen(db: db, ai: ai, draftId: draftId, now: now),
    ),
  );
  if (end == null || !context.mounted) return;
  if (end.done case final done?) return showUndo(context, done);
  await openCheck(context, db, end.read!, now: now);
}

class SendScreen extends StatefulWidget {
  const SendScreen({super.key, required this.db, required this.ai, this.draftId, this.now = DateTime.now});

  final AppDb db;
  final ReceiptAi ai;
  final String? draftId;
  final DateTime Function() now;

  @override
  State<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends State<SendScreen> {
  final _scroll = ScrollController();
  late String? _id = widget.draftId;
  WaitingDraft? _draft;
  bool _loaded = false;
  bool _failed = false;
  // „Kassenbons fotografieren“
  bool _on = true;
  // Hinweis, Kamera oder Galerie liegen darüber, oder das neue Foto wird noch gespeichert
  bool _open = false;
  bool _busy = false;
  // solange der Server gefragt ist; complete() bricht ab
  Completer<void>? _asking;
  // gelesen, aber noch nicht gespeichert; ein zweites Mal fragen kostete noch einmal
  ReceiptResp? _answer;
  String? _hint;
  // liegt eine andere Seite darüber, wartet das Ende, bis diese wieder oben ist
  _End? _end;

  AppDb get db => widget.db;

  bool get _locked => _asking != null || _busy || _open;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.of(context)!.isCurrent && _end != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _leave(_end!);
      });
    }
  }

  @override
  void dispose() {
    _asking?.complete();
    _scroll.dispose();
    super.dispose();
  }

  void _leave(_End end) {
    _end = end;
    if (ModalRoute.of(context)!.isCurrent) Navigator.pop(context, end);
  }

  Future<void> _load() async {
    try {
      final waiting = await db.waitingDrafts();
      final on = (await db.prefs()).receiptsOn;
      if (!mounted) return;
      setState(() {
        _draft = waiting.where((d) => d.id == _id).firstOrNull;
        // mit dem letzten Foto ist der Entwurf weg, das nächste beginnt einen neuen
        if (_draft == null) _id = null;
        _loaded = true;
        _on = on;
        _failed = false;
      });
    } catch (e) {
      logCause('Bon nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  void _say(String hint) {
    setState(() => _hint = hint);
    // unten stünde der Satz über dem Rand
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (MediaQuery.disableAnimationsOf(context)) return _scroll.jumpTo(0);
      _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: easeOutStrong);
    });
  }

  Future<bool> _agreed() async {
    if (await db.told(AiTold.receipt)) return mounted;
    if (!mounted || await showSent(context, _sent) == null) return false;
    await db.noteTold(AiTold.receipt);
    return mounted;
  }

  // „Rückgängig“ holte sonst ein Foto in einen Bon, der gerade hinausgeht oder schon voll ist
  void _noUndo() => ScaffoldMessenger.of(context).removeCurrentSnackBar();

  Future<void> _take(Future<Uint8List?> Function() fetch) async {
    if (_locked) return;
    _noUndo();
    setState(() => _open = true);
    try {
      if (!await _agreed()) return;
      final photo = await fetch();
      if (photo == null) return;
      final id = await db.addShot(_id, photo);
      _id = id;
      _answer = null;
      if (!mounted) return;
      setState(() => _hint = null);
      await _load();
    } catch (e) {
      logCause('Foto vom Bon nicht geholt', e);
      if (mounted) _say('Das Foto ließ sich nicht holen. Versuch es noch mal.');
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  Future<void> _change(ReceiptShot shot) async {
    final draft = _draft!;
    setState(() {
      _answer = null;
      _draft = (id: draft.id, until: draft.until, shots: [for (final s in draft.shots) s.id == shot.id ? shot : s]);
    });
    try {
      await db.setShot(draft.id, shot);
    } catch (e) {
      logCause('Schnitt nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _drop(ReceiptShot shot) async {
    if (_locked) return;
    _noUndo();
    setState(() => _busy = true);
    try {
      final undo = await db.dropShot(_draft!.id, shot.id);
      _answer = null;
      final draft = _draft!.id;
      await _load();
      if (!mounted) return;
      showUndo(context, (
        text: 'Foto gelöscht.',
        undo: () async {
          if (mounted) setState(() => _busy = true);
          try {
            await undo();
            _id ??= draft;
            if (mounted) await _load();
          } finally {
            if (mounted) setState(() => _busy = false);
          }
        },
      ));
    } catch (e) {
      logCause('Foto vom Bon nicht gelöscht', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _discard() async {
    if (_locked) return;
    setState(() => _busy = true);
    try {
      final undo = await db.deleteDraft(_draft!.id);
      if (mounted) _leave((read: null, done: (text: 'Bon verworfen.', undo: undo)));
    } catch (e) {
      logCause('Bon nicht verworfen', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  Future<void> _switchOn(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(receiptsOn: Value(on)));
      await _load();
    } catch (e) {
      logCause('Kassenbons nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  void _stop() {
    final asking = _asking;
    if (asking == null) return;
    setState(() => _asking = null);
    asking.complete();
  }

  Future<ReceiptResp> _read(List<ReceiptShot> shots, Completer<void> asking) async {
    final images = <String>[];
    for (final s in shots) {
      images.add(base64Encode(await sentPhoto(db.shotFile(s.id), s)));
    }
    // abgebrochen, bevor etwas hinausging
    if (asking.isCompleted) throw const Offline();
    return widget.ai.account.receipt(ReceiptReq(images: images), stop: asking.future);
  }

  Future<void> _send() async {
    if (_locked) return;
    _noUndo();
    final draft = _draft!;
    final asking = Completer<void>();
    setState(() {
      _asking = asking;
      _hint = null;
    });
    final ReceiptResp seen;
    try {
      seen = _answer ?? await _read(draft.shots, asking);
    } catch (e) {
      if (!mounted || !identical(asking, _asking)) return;
      logCause('Bon nicht gelesen', e);
      setState(() => _asking = null);
      final rest = 'Der Bon bleibt hier liegen, bis ${nearDay(draft.until, calendarDay(widget.now()))}.';
      return _say(switch (e) {
        ApiError(code: 'receipt_too_long') => 'Der Bon ist zu lang. Mach zwei daraus.',
        _ => aiHint(e, unreadable: _unreadable, rest: rest),
      });
    }
    if (!mounted || !identical(asking, _asking)) return;
    setState(() => _asking = null);
    if (!seen.readable || seen.lines.isEmpty) return _say(_unreadable);
    _answer = seen;
    setState(() => _busy = true);
    try {
      await db.answerDraft(draft.id, jsonEncode(seen.toJson()));
      if (mounted) _leave((read: draft.id, done: null));
    } catch (e) {
      logCause('Gelesener Bon nicht gespeichert', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    return SaveScope(
      busy: _busy,
      changed: false,
      onLeave: () {},
      child: Scaffold(
        appBar: AppBar(
          title: Text(switch (_draft) {
            null => 'Bon einlesen',
            _ when !_on => 'Bon wartet',
            _ => 'Das geht raus',
          }),
        ),
        body: _loaded
            ? ListView(
                controller: _scroll,
                padding:
                    EdgeInsets.only(bottom: 24 + (_draft == null || !_on ? MediaQuery.paddingOf(context).bottom : 0)) +
                    sides,
                children: _parts(context),
              )
            : _failed
            ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load)
            : null,
        bottomNavigationBar: _draft == null || !_on ? null : _foot(context, _draft!, sides),
      ),
    );
  }

  List<Widget> _parts(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final shots = _draft?.shots ?? const <ReceiptShot>[];
    Widget inset(Widget child, {double top = 8}) => Padding(padding: EdgeInsets.fromLTRB(20, top, 20, 0), child: child);
    return [
      if (_hint case final hint?)
        inset(Semantics(liveRegion: true, child: Text(hint, style: type.titleMedium)), top: 4),
      if (!_on) ...[
        inset(
          AreaRow(
            name: scanHeading,
            off: switch (_draft?.until) {
              null => scanOff,
              final until =>
                'Aus heißt: Der Bon geht nicht raus. Er wartet hier bis ${nearDay(until, calendarDay(widget.now()))}.',
            },
            on: false,
            onChanged: _switchOn,
          ),
        ),
        for (final (i, s) in shots.indexed)
          inset(
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => openShot(this.context, db.shotFile(s.id).readAsBytes()),
                icon: Icon(Icons.zoom_in_rounded, size: icon),
                label: Text(shots.length == 1 ? 'Foto ansehen' : 'Foto ${i + 1} ansehen'),
              ),
            ),
          ),
      ] else if (shots.isEmpty)
        inset(
          Text(
            'Nur Artikel und Summe sind wichtig. Keine Bons aus Apotheke oder Praxis. '
            'Medikamente auf anderen Bons schwärzt du gleich.',
            style: type.bodyLarge,
          ),
        )
      else ...[
        inset(
          Text('Medikamente und Kartendaten schwärzen. Was du hier siehst, geht an Claude.', style: type.bodyLarge),
        ),
        inset(
          Text(
            'Wisch quer über eine Zeile, dann wird sie schwarz. Mit den Griffen am Rand schneidest du oben und unten ab.',
            style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
          ),
        ),
      ],
      if (_on)
        for (final (i, s) in shots.indexed) ...[
          Heading('Foto ${i + 1}', padding: const EdgeInsets.fromLTRB(20, 24, 20, 8)),
          ShotEditor(
            key: ValueKey(s.id),
            file: db.shotFile(s.id),
            name: 'Foto ${i + 1}',
            shot: s,
            locked: _locked,
            onChanged: _change,
            onDrop: () => _drop(s),
          ),
        ],
      if (_on && shots.length < maxShots) ...[
        if (shots.isNotEmpty) ...[
          const Heading('Noch ein Stück?', padding: EdgeInsets.fromLTRB(20, 32, 20, 0)),
          inset(
            Text('Ein langer Bon passt auf bis zu drei Fotos, mit etwas Überlappung.', style: type.bodyLarge),
            top: 4,
          ),
        ],
        inset(
          top: 12,
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _locked
                    ? null
                    : () => _take(() => widget.ai.photos.shoot(this.context, title: 'Bon fotografieren', side: null)),
                icon: Icon(Icons.photo_camera_rounded, size: icon),
                label: const Text('Foto'),
              ),
              OutlinedButton.icon(
                onPressed: _locked ? null : () => _take(() => pickPlatePhoto(db, side: _gallerySide)),
                icon: Icon(Icons.photo_library_rounded, size: icon),
                label: const Text('Aus der Galerie'),
              ),
            ],
          ),
        ),
      ],
      if (shots.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 16, 20, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _locked ? null : _discard,
              icon: Icon(Icons.close_rounded, size: icon),
              label: const Text('Bon verwerfen'),
            ),
          ),
        ),
    ];
  }

  Widget _foot(BuildContext context, WaitingDraft draft, EdgeInsets sides) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final fits = draft.shots.every((s) => s.fits);
    return SafeArea(
      left: false,
      right: false,
      minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Padding(
        padding: sides,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_asking != null) ...[
              Semantics(
                liveRegion: true,
                child: Text('Kriegich liest den Bon … Das kann zwei Minuten dauern.', style: type.bodyLarge),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _stop,
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: Icon(Icons.close_rounded, size: icon),
                label: const Text('Abbrechen'),
              ),
            ] else ...[
              if (!fits) ...[
                Text(
                  draft.shots.length == 1 ? 'Tipp unter dem Foto auf „Passt“.' : 'Tipp unter jedem Foto auf „Passt“.',
                  style: type.bodyLarge,
                ),
                const SizedBox(height: 8),
              ],
              FilledButton.icon(
                onPressed: fits && !_locked ? _send : null,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: Icon(Icons.send_rounded, size: icon),
                label: const Text('Senden'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

const _unreadable =
    'Den Bon konnte ich nicht lesen. Glatt streichen und mehr Licht hilft. Lösch das Foto und mach ein neues.';
