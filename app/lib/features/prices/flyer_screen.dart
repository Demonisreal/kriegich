import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../data/ai_told.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/flyer_photos.dart';
import '../../data/flyers.dart';
import '../../data/money.dart' show Undo;
import '../../data/receipt_photos.dart' show ReceiptShot;
import '../../data/receipts.dart';
import '../../data/shops.dart';
import '../../lock/unlocker.dart' show hideForPhotos;
import '../../src/rust/api/flyer.dart' show FlyerDays, flyerParts;
import '../../src/rust/api/flyer.dart' as rust;
import '../../src/rust/api/receipt.dart' show shopKey;
import '../../sync/account.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import '../food/in_shop.dart' show shopChoices, things;
import '../history/form_sheet.dart' show SaveScope;
import '../money/amounts.dart' show nearDay;
import '../money/money.dart' show showDone;
import '../money/sheets.dart' show SheetFoot;
import '../month/photo_pick.dart' show photoChannel;
import '../purchases/shot_editor.dart';
import '../shell/ai_notice.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show dateLabel, daysBefore;
import 'flyer_ask.dart';
import 'flyer_reading.dart';
import 'offers.dart' show flyerHint, unreadText;

const flyerWord = 'Prospekt einlesen';

const _rest = 'Deine Liste geht trotzdem.';
const _tooLong = 'Dieses Bild ist zu lang. Mach einen kürzeren Ausschnitt daraus.';
// länger als das 6,4-Fache der Breite schneidet Rust nicht mehr, 6.900 reicht dafür bei 1.080 Pixeln
const _side = 6900;

const _sent = [
  flyerHint,
  'Die Bilder gehen über deinen Server an Claude. Claude liest die Angebote ab. Deine Einkaufsliste geht nicht mit.',
  'Vor dem Abschicken siehst du genau, was rausgeht, und kannst Stellen abdecken.',
  'Dein Server speichert die Bilder nicht, die App löscht ihre Kopien nach dem Lesen. In deiner Galerie bleiben sie. '
      'Anthropic kann sie laut eigener Angabe bis zu 30 Tage behalten.',
];

// je Bild sein Pfad, null statt eines unlesbaren; null heißt: nichts ausgewählt
Future<List<String?>?> _pick(AppDb db) async {
  final paths = [for (var i = 0; i < flyerImagesMost; i++) '${db.dir!.path}/$flyerFolder/${newId()}.jpg'];
  final read = await photoChannel.invokeListMethod<bool>('pickMany', {'paths': paths, 'side': _side});
  if (read == null || read.isEmpty) return null;
  return [for (final (i, ok) in read.indexed) ok ? paths[i] : null];
}

typedef _End = ({String text, Undo? undo});

const _notFetched = 'Die Bilder ließen sich nicht holen. Versuch es noch mal.';

Future<void> openFlyer(
  BuildContext context,
  AppDb db,
  Account account, {
  DateTime Function() now = DateTime.now,
}) async {
  if (!await db.told(AiTold.flyer)) {
    if (!context.mounted || await showSent(context, _sent) == null) return;
    await db.noteTold(AiTold.flyer);
  }
  await hideForPhotos(true);
  _End? end;
  try {
    final images = await _pick(db);
    if (images == null || !context.mounted) return;
    end = await _show(context, FlyerScreen(db: db, account: account, images: images, now: now));
  } catch (e) {
    logCause('Bilder vom Prospekt nicht geholt', e);
    end = (text: _notFetched, undo: null);
  } finally {
    await clearFlyer(db.dir!);
    unawaited(hideForPhotos(false));
  }
  if (context.mounted) _say(context, end);
}

// gelesen, aber noch ohne „Stimmt so“
Future<void> openWaitingFlyer(
  BuildContext context,
  AppDb db,
  Flyer waiting, {
  DateTime Function() now = DateTime.now,
}) async {
  final end = await _show(context, FlyerScreen(db: db, waiting: waiting, now: now));
  if (context.mounted) _say(context, end);
}

Future<_End?> _show(BuildContext context, FlyerScreen screen) =>
    Navigator.push(context, MaterialPageRoute<_End>(builder: (_) => screen));

void _say(BuildContext context, _End? end) => switch (end) {
  null => null,
  (:final text, undo: null) => snack(context, text),
  (:final text, :final undo?) => showDone(context, (text: text, undo: undo)),
};

class _Image {
  _Image(this.number, this.path);

  // zählt je Auswahl und bleibt, auch wenn ein anderes weggelassen wird
  final int number;
  // null: Android konnte es nicht öffnen
  final String? path;
  ReceiptShot? cut;
  // genau das geht raus; null, solange noch geschnitten wird
  List<({Uint8List jpeg, Size size})>? pieces;
  bool tooLong = false;
  bool out = false;

  String get name => 'Bild $number';
  bool get goes => !out && (pieces?.isNotEmpty ?? false);
}

enum _Turn { open, read, skipped }

class _Ask {
  _Ask(this.part, this.images);

  // ab 1, wie es auf der Seite steht
  final int part;
  final List<_Image> images;
  _Turn turn = _Turn.open;
  // gelesen, aber noch nicht gespeichert; ein zweites Mal fragen kostete noch einmal
  FlyerResp? seen;
}

enum _Step { send, check, nothing, asks }

class FlyerScreen extends StatefulWidget {
  const FlyerScreen({
    super.key,
    required this.db,
    this.account,
    this.images = const [],
    this.waiting,
    this.now = DateTime.now,
  });

  final AppDb db;
  // null, wenn nur bestätigt wird
  final Account? account;
  final List<String?> images;
  final Flyer? waiting;
  final DateTime Function() now;

  @override
  State<FlyerScreen> createState() => _FlyerScreenState();
}

class _FlyerScreenState extends State<FlyerScreen> {
  final _scroll = ScrollController();
  final _shop = TextEditingController();
  List<String> _shops = shopChoices(const []);
  late List<_Image> _images = _numbered(widget.images);
  // Android nennt sie in echten Pixeln
  late Size _screen;
  late ({double top, double bottom}) _bars;
  late _Step _step = widget.waiting == null ? _Step.send : _Step.check;
  List<_Ask> _asks = [];
  final _pages = <FlyerPage>[];
  late String? _id = widget.waiting?.id;
  // solange der Server gefragt ist; complete() bricht ab
  Completer<void>? _asking;
  int _part = 1;
  bool _open = false;
  bool _busy = false;
  _Ask? _failed;
  bool _final = false;
  String? _hint;
  bool _two = false;
  // von Hand gewählt oder gespeichert, sonst zählt das Gelesene
  FlyerDays? _days;
  bool _changing = false;
  bool _tried = false;
  bool _sure = false;
  FlyerOnList? _list;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  bool get _locked => _asking != null || _busy || _open;

  String get _today => flyerToday(widget.now());

  List<_Ask> get _left => [
    for (final ask in _asks)
      if (ask.turn == _Turn.open) ask,
  ];

  static List<_Image> _numbered(List<String?> paths) => [for (final (i, path) in paths.indexed) _Image(i + 1, path)];

  @override
  void initState() {
    super.initState();
    if (widget.waiting case final waiting?) {
      _shop.text = waiting.shop ?? '';
      if ((waiting.fromDay, waiting.untilDay) case (final from?, final until?)) {
        _days = FlyerDays(from: from, until: until);
      }
    }
    _shop.addListener(() => setState(() {}));
    _loadShops();
    // jede Antwort nimmt ihre Frage weg
    _changes = db.foodChanges.listen((_) => _step == _Step.asks ? _loadAsks() : null);
    WidgetsBinding.instance.addPostFrameCallback((_) => _cutAll(_images));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final view = View.of(context);
    _screen = view.physicalSize;
    _bars = (top: view.viewPadding.top, bottom: view.viewPadding.bottom);
  }

  @override
  void dispose() {
    _asking?.complete();
    _changes.cancel();
    _images.forEach(_forget);
    _scroll.dispose();
    _shop.dispose();
    super.dispose();
  }

  // sonst hielte Flutters Bildspeicher sie bis zum Ende der App
  void _forget(_Image image) {
    for (final piece in image.pieces ?? const <({Uint8List jpeg, Size size})>[]) {
      unawaited(MemoryImage(piece.jpeg).evict());
    }
  }

  Future<void> _loadShops() async {
    try {
      final own = await db.liveShops();
      final billed = [for (final r in await db.liveReceipts()) r.shop];
      if (!mounted) return;
      setState(() => _shops = shopChoices(own, billed: billed));
      if (_shop.text.isNotEmpty) _shop.text = _named(_shop.text);
    } catch (e) {
      // die üblichen Läden stehen auch so da
      logCause('Läden nicht geladen', e);
    }
  }

  // „EDEKA“ aus dem Prospekt ist der Chip „Edeka“
  String _named(String shop) {
    final key = shopKey(shop: shop);
    return _shops.where((name) => shopKey(shop: name) == key).firstOrNull ?? shop;
  }

  Future<void> _cutAll(List<_Image> images) async {
    for (final image in images) {
      if (!mounted || !identical(images, _images)) return;
      await _cut(image);
    }
  }

  Future<void> _cut(_Image image) async {
    _forget(image);
    if (mounted) setState(() => image.pieces = null);
    var pieces = <({Uint8List jpeg, Size size})>[];
    var tooLong = false;
    try {
      if (image.path case final path?) {
        final jpeg = await File(path).readAsBytes();
        final cut = image.cut ??= _withoutBars(image, await _sizeOf(jpeg));
        final parts = await flyerParts(jpeg: jpeg, top: cut.top, bottom: cut.bottom, bars: cut.bars);
        tooLong = parts.tooLong;
        pieces = [for (final piece in parts.jpegs) (jpeg: piece, size: await _sizeOf(piece))];
      }
    } catch (e) {
      logCause('Bild vom Prospekt nicht geschnitten', e);
    }
    if (!mounted) return;
    setState(() {
      image.pieces = pieces;
      image.tooLong = tooLong;
    });
  }

  static Future<Size> _sizeOf(Uint8List jpeg) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(jpeg);
    final head = await ui.ImageDescriptor.encoded(buffer);
    final size = Size(head.width.toDouble(), head.height.toDouble());
    head.dispose();
    buffer.dispose();
    return size;
  }

  // ein Ausschnitt ist niedriger als der Bildschirm, dort steht keine Statusleiste
  ReceiptShot _withoutBars(_Image image, Size size) {
    final whole = size.width == _screen.width && size.height >= _screen.height;
    return (
      id: '${image.number}',
      top: whole ? _bars.top / size.height : 0,
      bottom: whole ? _bars.bottom / size.height : 0,
      bars: const [],
      fits: false,
    );
  }

  void _toTop() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
  });

  // „Rückgängig“ holte sonst ein Bild zurück, während die anderen schon hinausgehen
  void _noUndo() => ScaffoldMessenger.of(context).removeCurrentSnackBar();

  void _drop(_Image image) {
    void put({required bool out}) => setState(() {
      image.out = out;
      _hint = null;
      _two = false;
    });
    put(out: true);
    snack(
      context,
      '${image.name} weggelassen.',
      undo: () {
        if (mounted && !_locked && _step == _Step.send) put(out: false);
      },
    );
  }

  Future<void> _cover(_Image image) async {
    if (_locked) return;
    _noUndo();
    setState(() => _open = true);
    final before = image.cut!;
    final drop = await Navigator.push(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => _CoverPage(image: image, onChanged: (cut) => image.cut = cut),
      ),
    );
    if (!mounted) return;
    setState(() => _open = false);
    if (image.cut != before) {
      setState(() => _hint = null);
      await _cut(image);
    }
    if (drop == true && mounted) _drop(image);
  }

  Future<void> _another() async {
    if (_locked) return;
    _noUndo();
    setState(() => _open = true);
    try {
      final paths = await _pick(db);
      if (paths == null || !mounted) return;
      final old = [for (final image in _images) ?image.path];
      _images.forEach(_forget);
      setState(() {
        _images = _numbered(paths);
        _shop.clear();
        _step = _Step.send;
        _asks = [];
        _pages.clear();
        _hint = null;
        _two = false;
        _failed = null;
        _open = false;
      });
      _toTop();
      for (final path in old) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
      await _cutAll(_images);
    } catch (e) {
      logCause('Bilder vom Prospekt nicht geholt', e);
      if (mounted) snack(context, _notFetched);
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  List<List<int>> get _planned => batched({
    for (final image in _images)
      if (image.goes) image.number: image.pieces!.length,
  });

  Future<void> _send() async {
    if (_locked) return;
    // nach einem Fehler gehen dieselben noch mal, sonst hat sich an den Bildern etwas geändert
    if (_hint == null) {
      _asks = [
        for (final (i, numbers) in _planned.indexed) _Ask(i + 1, [for (final n in numbers) _images[n - 1]]),
      ];
      _pages.clear();
    }
    await _read();
  }

  FlyerReq _request(_Ask ask) => FlyerReq(
    images: [
      for (final image in ask.images)
        for (final (i, piece) in image.pieces!.indexed)
          FlyerShot(image: image.number, part: i + 1, jpeg: base64Encode(piece.jpeg)),
    ],
  );

  Future<void> _read() async {
    if (_locked) return;
    _noUndo();
    final asking = Completer<void>();
    setState(() {
      _asking = asking;
      _failed = null;
      _hint = null;
      _two = false;
    });
    for (final ask in _left) {
      setState(() => _part = ask.part);
      try {
        final seen = ask.seen ??= await widget.account!.flyer(_request(ask), stop: asking.future);
        if (!mounted || !identical(asking, _asking)) return;
        setState(() => _busy = true);
        await _keep(ask, seen);
      } catch (e) {
        if (!mounted || !identical(asking, _asking)) return;
        logCause('Prospekt nicht gelesen', e);
        return _stuck(ask, e);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      if (!mounted) return;
      if (_two) _toTop();
      // zwei Prospekte, oder der erste ist inzwischen gelöscht
      if (!identical(asking, _asking)) return;
    }
    setState(() => _asking = null);
    await _settle();
  }

  Future<void> _keep(_Ask ask, FlyerResp seen) async {
    if (twoFlyers([..._pages, ...seen.pages])) {
      if (_id case final id?) await db.dropFlyer(id);
      if (!mounted) return;
      return setState(() {
        _id = null;
        _asking = null;
        _asks = [];
        _pages.clear();
        _shop.clear();
        _days = null;
        _changing = false;
        _sure = false;
        _step = _Step.send;
        _two = true;
      });
    }
    final pages = [..._pages, ...seen.pages];
    final days = readDays(pages, _today);
    final id = await db.saveFlyerRead(
      _id,
      shop: switch (pages.map((p) => p.shop).nonNulls.firstOrNull) {
        null => null,
        final shop => _named(shop),
      },
      fromDay: days?.from ?? firstDay(pages, _today),
      untilDay: days?.until,
      offers: [for (final read in seen.offers) rust.flyerTake(read: printedOffer(read))],
    );
    if (!mounted) return;
    if (id == null && _id != null) {
      setState(() => _asking = null);
      return _gone();
    }
    setState(() {
      _id = id;
      _pages.addAll(seen.pages);
      ask.turn = _Turn.read;
      if (_shop.text.isEmpty) _shop.text = _named(_pages.map((p) => p.shop).nonNulls.firstOrNull ?? '');
    });
  }

  void _gone() => closeRoute<_End>(context, (text: 'Der Prospekt ist nicht mehr da.', undo: null));

  void _stuck(_Ask ask, Object e) {
    final read = _asks.any((a) => a.turn == _Turn.read);
    // dieselben Bilder noch mal hülfen nicht und kosteten wieder
    _final = read && e is ApiError && const ['receipt_too_long', 'too_large'].contains(e.code);
    final why = switch (e) {
      ApiError(code: 'receipt_too_long') when read => 'Da steht zu viel auf einmal.',
      ApiError(code: 'too_large') when read => 'Die Bilder sind zu groß.',
      ApiError(code: 'receipt_too_long') =>
        'Da steht zu viel auf einmal. Nimm weniger Bilder oder einen kürzeren Ausschnitt.',
      ApiError(code: 'too_large') => 'Die Bilder sind zu groß. Lass eins weg.',
      _ => aiHint(e, unreadable: 'Die Bilder konnte ich nicht lesen.', rest: _rest),
    };
    final moved = read && _step == _Step.send;
    setState(() {
      _asking = null;
      _hint = why;
      if (read) {
        _failed = ask;
        _step = _Step.check;
      }
    });
    if (moved) _toTop();
  }

  void _stop() {
    final asking = _asking;
    if (asking == null) return;
    final read = _asks.any((a) => a.turn == _Turn.read);
    final moved = read && _step == _Step.send;
    setState(() {
      _asking = null;
      if (read) _step = _Step.check;
    });
    asking.complete();
    if (moved) _toTop();
  }

  Future<void> _skip() async {
    if (_locked) return;
    final gone = _failed == null ? _left : [_failed!];
    setState(() {
      for (final ask in gone) {
        ask.turn = _Turn.skipped;
      }
      _failed = null;
      _final = false;
      _hint = null;
    });
    _left.isEmpty ? await _settle() : await _read();
  }

  // kein Teil mehr offen
  Future<void> _settle() async {
    final moved = _step == _Step.send;
    setState(() => _step = _id == null ? _Step.nothing : _Step.check);
    if (moved) _toTop();
    await clearFlyer(db.dir!);
    if (_sure && mounted) await _leave();
  }

  Future<void> _leave() async {
    try {
      final list = await db.flyerOnList(_id!, now: widget.now());
      if (!mounted) return;
      if (list.asks.isEmpty) return closeRoute<_End>(context, (text: _kept(list), undo: null));
      setState(() {
        _list = list;
        _step = _Step.asks;
      });
      _toTop();
    } catch (e) {
      logCause('Prospekt nicht mit der Liste verglichen', e);
      if (mounted) closeRoute<_End>(context, (text: _kept(null), undo: null));
    }
  }

  Future<void> _loadAsks() async {
    try {
      final list = await db.flyerOnList(_id!, now: widget.now());
      if (mounted) setState(() => _list = list);
    } catch (e) {
      logCause('Fragen zum Prospekt nicht geladen', e);
    }
  }

  String _kept(FlyerOnList? list) {
    if (list != null && list.nothing) return 'Von deiner Liste ist hier nichts dabei.';
    final found = list?.found.length ?? 0;
    return [
      'Gemerkt: ${_shop.text.trim()} bis ${nearDay(_valid!.until, _today)}.',
      if (found > 0) '${things(found)} von deiner Liste ${found == 1 ? 'ist' : 'sind'} dabei.',
    ].join(' ');
  }

  FlyerDays? get _valid => _days ?? readDays(_pages, _today);

  String? get _missing => switch (_valid) {
    _ when _shop.text.trim().isEmpty => 'Tipp den Laden an oder schreib ihn auf.',
    null => 'Tipp an, bis wann der Prospekt gilt.',
    final days => wrongDays(days),
  };

  Future<void> _confirm() async {
    if (_busy) return;
    if (_missing != null) return setState(() => _tried = true);
    setState(() => _busy = true);
    try {
      final days = _valid!;
      final kept = await db.confirmFlyer(_id!, shop: _shop.text.trim(), fromDay: days.from, untilDay: days.until);
      if (!mounted) return;
      if (!kept) return _gone();
      setState(() {
        _days = days;
        _sure = true;
      });
      if (_left.isEmpty) await _leave();
    } catch (e) {
      logCause('Prospekt nicht bestätigt', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _away() async {
    if (_locked) return;
    setState(() => _busy = true);
    try {
      final undo = await db.dropFlyer(_id!);
      if (mounted) closeRoute<_End>(context, (text: 'Prospekt gelöscht.', undo: undo));
    } catch (e) {
      logCause('Prospekt nicht gelöscht', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  Future<void> _pickDay({required bool first}) async {
    final today = _today;
    final days = _valid;
    final from = days?.from ?? _first ?? today;
    final day = first ? from : days?.until ?? from;
    final picked = await pickDate(
      context,
      from: DateTime.parse(day),
      first: DateTime.parse(daysBefore(today, 365)),
      last: DateTime.parse(daysBefore(today, -365)),
      today: DateTime.parse(today),
      help: first ? 'Gilt ab' : 'Gilt bis',
    );
    if (picked == null || !mounted) return;
    final chosen = picked.toIso8601String().substring(0, 10);
    setState(() => _days = FlyerDays(from: first ? chosen : from, until: first ? days?.until ?? chosen : chosen));
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final foot = switch (_step) {
      _Step.check when _id != null && !_sure && !_over => SheetFoot(
        word: 'Stimmt so',
        missing: _tried ? _missing : null,
        onPressed: _confirm,
      ),
      _Step.asks => SheetFoot(word: 'Fertig', onPressed: () => closeRoute(context)),
      _ => null,
    };
    return SaveScope(
      busy: _busy,
      changed: false,
      child: Scaffold(
        appBar: AppBar(
          title: Text(switch (_step) {
            _Step.send => 'Das geht raus',
            _Step.check when _id != null && !_sure => 'Stimmt das?',
            _ => flyerWord,
          }),
        ),
        body: ListView(
          controller: _scroll,
          padding:
              EdgeInsets.fromLTRB(20, 4, 20, 24 + (foot != null ? 0 : MediaQuery.paddingOf(context).bottom)) + sides,
          children: switch (_step) {
            _Step.send => _outgoing(context),
            _Step.check => _check(context),
            _Step.nothing => _nothing(context),
            _Step.asks => _asked(context),
          },
        ),
        bottomNavigationBar: foot == null
            ? null
            : SafeArea(
                left: false,
                right: false,
                minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Padding(padding: sides, child: foot),
              ),
      ),
    );
  }

  TextTheme get _type => Theme.of(context).textTheme;

  Widget _button(IconData mark, String word, VoidCallback? onPressed, {String? spoken}) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: Icon(mark, size: iconSize(context)),
    label: Text(word, semanticsLabel: spoken),
  );

  Widget _row(List<Widget> buttons) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Wrap(spacing: 8, runSpacing: 8, children: buttons),
  );

  Widget _said(String text) => Semantics(liveRegion: true, child: Text(text, style: _type.titleMedium));

  List<Widget> _outgoing(BuildContext context) {
    final soft = _type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);
    final shown = [
      for (final image in _images)
        if (!image.out) image,
    ];
    return [
      if (_two) ...[_said('Das sind zwei Prospekte. Nimm sie nacheinander.'), const SizedBox(height: 8)],
      Text('Schau, ob oben eine Nachricht zu sehen ist. Was du hier siehst, geht an Claude.', style: _type.bodyLarge),
      if (shown.any((image) => (image.pieces?.length ?? 0) > 1))
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Lange Bilder gehen in Stücken raus, die sich etwas überlappen.', style: soft),
        ),
      for (final image in shown) ..._shotOf(image, soft),
      const SizedBox(height: 24),
      ..._sending(context),
    ];
  }

  List<Widget> _shotOf(_Image image, TextStyle soft) {
    final pieces = image.pieces;
    final spoken = '${image.name} von ${_images.length}, Prospekt';
    return [
      Heading(image.name, padding: const EdgeInsets.only(top: 24, bottom: 8)),
      if (pieces == null)
        AspectRatio(
          aspectRatio: 3 / 4,
          child: ColoredBox(
            color: Palette.of(context).chip,
            child: Center(child: Text('Bild lädt …', style: _type.bodyLarge)),
          ),
        )
      else if (pieces.isEmpty)
        Text(image.tooLong ? _tooLong : '${image.name} lässt sich nicht öffnen.', style: _type.bodyLarge)
      else
        for (final (i, piece) in pieces.indexed) ...[
          if (pieces.length > 1)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 16, bottom: 4),
              child: ExcludeSemantics(child: Text('Stück ${i + 1} von ${pieces.length}', style: soft)),
            ),
          AspectRatio(
            aspectRatio: piece.size.aspectRatio,
            child: Image.memory(
              piece.jpeg,
              key: ObjectKey(piece.jpeg),
              fit: BoxFit.fill,
              gaplessPlayback: true,
              semanticLabel: pieces.length == 1 ? spoken : '$spoken, Stück ${i + 1} von ${pieces.length}',
            ),
          ),
        ],
      _row([
        if (image.cut != null && (image.goes || image.tooLong))
          _button(
            Icons.rectangle_rounded,
            image.tooLong ? 'Kürzen' : 'Abdecken',
            _locked ? null : () => _cover(image),
            spoken: '${image.name} ${image.tooLong ? 'kürzen' : 'abdecken'}',
          ),
        _button(
          Icons.close_rounded,
          'Weglassen',
          _locked ? null : () => _drop(image),
          spoken: '${image.name} weglassen',
        ),
      ]),
    ];
  }

  List<Widget> _sending(BuildContext context) {
    if (_asking != null) return _waiting();
    final cutting = _images.any((image) => !image.out && image.pieces == null);
    final asks = _planned.length;
    if (!cutting && asks == 0) {
      return [_button(Icons.photo_library_rounded, 'Andere Bilder nehmen', _locked ? null : _another)];
    }
    final many = asks > flyerAsksMost;
    return [
      if (many) _said('Das sind zu viele auf einmal. Lass ein Bild weg.') else if (_hint case final hint?) _said(hint),
      if (many || _hint != null) const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: cutting || many || _locked ? null : _send,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(_hint == null ? Icons.arrow_forward_rounded : Icons.refresh_rounded, size: iconSize(context)),
        label: Text(_hint == null ? 'So abschicken' : 'Noch mal versuchen'),
      ),
    ];
  }

  List<Widget> _waiting() => [
    Semantics(liveRegion: true, child: Text(readingText(_part, _asks.length), style: _type.titleMedium)),
    const SizedBox(height: 4),
    Text('Das kann zwei Minuten dauern.', style: _type.bodyLarge),
    _row([_button(Icons.close_rounded, 'Abbrechen', _busy ? null : _stop)]),
  ];

  bool get _over => _valid != null && _valid!.until.compareTo(_today) < 0;

  List<Widget> _check(BuildContext context) => [
    if (_asking != null) ..._waiting() else if (_left case final left when left.isNotEmpty) ..._unread(left),
    ..._blind(),
    if (_id == null)
      const SizedBox.shrink()
    else if (_sure)
      Padding(
        padding: const EdgeInsets.only(top: 20),
        child: Text(_kept(null), style: _type.bodyLarge),
      )
    else ...[
      const Heading('Welcher Laden?'),
      FillChips(names: _shops, text: _shop),
      Semantics(
        label: 'Anderer Laden',
        child: TextField(
          controller: _shop,
          maxLength: 40,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hint: SilentHint('Anderer Laden'), counterText: ''),
        ),
      ),
      ..._period(),
    ],
  ];

  List<Widget> _unread(List<_Ask> left) {
    final failed = _failed;
    final others = [
      for (final ask in left)
        if (ask != failed) ask.part,
    ];
    final gone = failed == null ? others : [failed.part];
    return [
      _said([if (failed != null) failedText(failed.part), if (others.isNotEmpty) missingText(others)].join(' ')),
      if (_hint case final hint?)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(hint, style: _type.bodyLarge),
        ),
      _row([
        if (!_final) _button(Icons.refresh_rounded, 'Noch mal versuchen', _locked ? null : _read),
        _button(Icons.arrow_forward_rounded, 'Ohne ${partsText(gone)} weiter', _locked ? null : _skip),
      ]),
    ];
  }

  List<Widget> _blind() => [
    for (final image in unreadable(_pages))
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text('Bild $image konnte ich nicht lesen.', style: _type.bodyLarge),
      ),
  ];

  List<Widget> _period() {
    final days = _valid;
    final asked = readDays(_pages, _today) == null && widget.waiting?.untilDay == null;
    final today = _today, first = _first ?? today;
    final (soon, later) = saturdays(first.compareTo(today) < 0 ? today : first);
    PickChip until(String word, String day) => PickChip(
      word,
      selected: _days?.until == day,
      onSelected: (_) => setState(() => _days = FlyerDays(from: _days?.from ?? _first ?? _today, until: day)),
    );
    final other = _days != null && _days!.until != soon && _days!.until != later;
    return [
      Heading(asked ? 'Bis wann gilt das?' : 'Wie lange?'),
      if (asked)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              until('bis Samstag', soon),
              until('bis nächsten Samstag', later),
              PickChip('Anderer Tag', selected: other, onSelected: (_) => _pickDay(first: false)),
            ],
          ),
        ),
      if (days != null) ...[
        _over ? _said(overText(days, _today)) : Text(validText(days), style: _type.bodyLarge),
        _row([
          if (_changing) ...[
            _button(Icons.event_rounded, 'Von ${dateLabel(days.from)}', () => _pickDay(first: true)),
            _button(Icons.event_rounded, 'Bis ${dateLabel(days.until)}', () => _pickDay(first: false)),
          ] else
            _button(
              Icons.edit_calendar_rounded,
              _over ? 'Datum ändern' : 'Ändern',
              () => setState(() => _changing = true),
              spoken: _over ? null : 'Zeitraum ändern',
            ),
          if (_over) _button(Icons.delete_outline_rounded, 'Weg damit', _locked ? null : _away),
        ]),
      ],
    ];
  }

  // der erste Tag, auch wenn der letzte fehlt
  String? get _first => widget.waiting?.fromDay ?? firstDay(_pages, _today);

  List<Widget> _asked(BuildContext context) {
    final list = _list!;
    return [
      _said(_kept(list)),
      for (final g in list.unread)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(unreadText(_shop.text.trim(), g.name), style: _type.bodyLarge),
        ),
      if (list.asks.isNotEmpty) const Heading('Passt das zu deiner Liste?'),
      FlyerAsks(db: db, asks: list.asks),
    ];
  }

  List<Widget> _nothing(BuildContext context) => [
    _said('Auf den Bildern habe ich keine Angebote gefunden.'),
    ..._blind(),
    _row([_button(Icons.photo_library_rounded, 'Andere Bilder nehmen', _locked ? null : _another)]),
  ];
}

// true heißt weglassen, der Schnitt gilt auch mit „Zurück“
class _CoverPage extends StatefulWidget {
  const _CoverPage({required this.image, required this.onChanged});

  final _Image image;
  final ValueChanged<ReceiptShot> onChanged;

  @override
  State<_CoverPage> createState() => _CoverPageState();
}

class _CoverPageState extends State<_CoverPage> {
  late ReceiptShot _cut = widget.image.cut!;

  Future<List<Uint8List>> _pieces() async {
    final parts = await flyerParts(
      jpeg: await File(widget.image.path!).readAsBytes(),
      top: _cut.top,
      bottom: _cut.bottom,
      bars: _cut.bars,
    );
    return parts.jpegs;
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.image.name;
    final type = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text('$name abdecken')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24) + sideInset(context),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: Text(
              'Wisch quer über eine Zeile, dann wird sie schwarz. Mit den Griffen am Rand schneidest du oben und unten ab.',
              style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
            ),
          ),
          ShotEditor(
            file: File(widget.image.path!),
            name: name,
            shot: _cut,
            locked: false,
            onChanged: (cut) {
              setState(() => _cut = cut);
              widget.onChanged(cut);
            },
            onDrop: () => closeRoute(context, true),
            fitChip: false,
            leaveOut: true,
            onLarge: () => openShots(context, _pieces(), title: name),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        left: false,
        right: false,
        minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Padding(
          padding: sideInset(context),
          child: FilledButton.icon(
            onPressed: () => closeRoute(context),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.check_rounded, size: iconSize(context)),
            label: const Text('Fertig'),
          ),
        ),
      ),
    );
  }
}
