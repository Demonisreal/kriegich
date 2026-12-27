import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../data/ai_told.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../lock/unlocker.dart' show hideForPhotos;
import '../../src/rust/api/photo.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import '../food/plate.dart' show Plates;
import '../shell/ai_notice.dart';
import '../shell/cover_screen.dart';

const nothingSeen = 'Auf den Fotos habe ich nichts zu essen erkannt.';
const tapAnyway = 'Antippen geht trotzdem.';

const _most = 3;
const _side = 1568;
const _title = 'Kühlschrank';
const _turnAway = 'Dreh vorher weg, was niemand sehen soll, zum Beispiel Medikamente oder Briefe an der Tür.';

const _putAside =
    'Zettel, Briefe und Medikamente vorher abdecken oder zur Seite legen. Namen auf Zetteln erkenne ich nicht sicher.';

const _sent = [
  'Die Fotos gehen über deinen Server an Claude. Claude nennt die Lebensmittel, die zu sehen sind.',
  'Ort, Uhrzeit und Gerät stecken nicht mehr in den Fotos.',
  _turnAway,
  'Dein Server speichert die Fotos nicht, dein Handy löscht sie nach dem Lesen. '
      'Anthropic kann sie laut eigener Angabe bis zu 30 Tage behalten.',
];

// bare ist ohne Ort und Zeit, sent ist Byte für Byte, was hinausgeht
typedef _Shot = ({Uint8List bare, Uint8List sent, Boxes black});

// die Fotos stehen nur im Arbeitsspeicher, mit dieser Funktion sind sie weg; null heißt: nichts gelesen
Future<FridgeResp?> photoFridge(BuildContext context, AppDb db, Plates ai) async {
  if (!await db.told(AiTold.fridge)) {
    if (!context.mounted || await showSent(context, _sent) == null) return null;
    await db.noteTold(AiTold.fridge);
  }
  if (!context.mounted) return null;
  await hideForPhotos(true);
  try {
    if (!context.mounted) return null;
    final photos = <Uint8List>[];
    await ai.photos.takeMany(
      context,
      title: _title,
      note: 'Tür auf, ein Foto von vorn. Für Fächer und Tür noch eins.\n$_turnAway',
      side: _side,
      most: _most,
      saves: false,
      keep: (jpeg) async {
        photos.add(jpeg);
        return '';
      },
    );
    if (photos.isEmpty || !context.mounted) return null;
    return await Navigator.push(
      context,
      MaterialPageRoute<FridgeResp>(
        builder: (_) => FridgePhotosScreen(ai: ai, photos: photos),
      ),
    );
  } finally {
    unawaited(hideForPhotos(false));
  }
}

class FridgePhotosScreen extends StatefulWidget {
  const FridgePhotosScreen({super.key, required this.ai, required this.photos});

  final Plates ai;
  final List<Uint8List> photos;

  @override
  State<FridgePhotosScreen> createState() => _FridgePhotosScreenState();
}

class _FridgePhotosScreenState extends State<FridgePhotosScreen> {
  final _scroll = ScrollController();
  late List<_Shot> _shots = [for (final jpeg in widget.photos) (bare: jpeg, sent: jpeg, black: const {})];
  // „So abschicken“ geht erst, wenn jedes Foto zu sehen ist
  final _shown = <Uint8List>{};
  bool _open = false;
  // solange der Server gefragt ist; complete() bricht ab
  Completer<void>? _asking;
  String? _hint;
  // mit diesen Fotos hilft auch noch mal fragen nicht
  bool _spent = false;

  bool get _locked => _open || _asking != null;

  @override
  void dispose() {
    _asking?.complete();
    _shots.forEach(_forget);
    _scroll.dispose();
    super.dispose();
  }

  void _put(List<_Shot> shots) {
    _shots.where((old) => !shots.contains(old)).forEach(_forget);
    setState(() {
      _shots = shots;
      _hint = null;
      _spent = false;
    });
  }

  // sonst hielte Flutters Bildspeicher es bis zum Ende der App
  void _forget(_Shot shot) => unawaited(MemoryImage(shot.sent).evict());

  void _say(String hint, {bool spent = false}) {
    setState(() {
      _asking = null;
      _hint = hint;
      _spent = spent;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (MediaQuery.disableAnimationsOf(context)) return _scroll.jumpTo(0);
      _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: easeOutStrong);
    });
  }

  Future<void> _away(Future<void> Function() work) async {
    if (_locked) return;
    setState(() => _open = true);
    try {
      await work();
    } catch (e) {
      logCause('Foto vom Kühlschrank nicht geändert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  Future<void> _another() => _away(() async {
    final jpeg = await widget.ai.photos.shoot(context, title: _title, note: _turnAway, side: _side);
    if (jpeg != null && mounted) _put([..._shots, (bare: jpeg, sent: jpeg, black: const {})]);
  });

  Future<void> _cover(int at) => _away(() async {
    final shot = _shots[at];
    final black = await openCover(context, shot.bare, name: 'Foto ${at + 1}', black: shot.black);
    if (black == null) return;
    final sent = black.isEmpty ? shot.bare : await photoCover(jpeg: shot.bare, black: [...black], maxSide: _side);
    if (mounted) _put([..._shots]..[at] = (bare: shot.bare, sent: sent, black: black));
  });

  void _drop(int at) {
    if (_shots.length == 1) return closeRoute(context);
    _put([..._shots]..removeAt(at));
  }

  Future<void> _send() async {
    if (_locked) return;
    final asking = Completer<void>();
    setState(() {
      _asking = asking;
      _hint = null;
    });
    final FridgeResp seen;
    try {
      seen = await widget.ai.account.fridge(
        ReceiptReq(images: [for (final s in _shots) base64Encode(s.sent)]),
        stop: asking.future,
      );
    } catch (e) {
      if (!mounted || !identical(asking, _asking)) return;
      logCause('Kühlschrank nicht gelesen', e);
      return _say(switch (e) {
        ApiError(code: 'too_large') => 'Die Fotos sind zu groß. Lass eins weg.',
        ApiError(code: 'bad_request') => 'Mit diesen Fotos kommt dein Server nicht zurecht. $tapAnyway',
        _ => aiHint(e, unreadable: nothingSeen, rest: tapAnyway),
      }, spent: photoSpent(e));
    }
    if (!mounted || !identical(asking, _asking)) return;
    if (seen.foods.isEmpty) return _say('$nothingSeen $tapAnyway', spent: true);
    closeRoute(context, seen);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final sides = sideInset(context);
    Widget inset(Widget child, {double top = 8}) => Padding(padding: EdgeInsets.fromLTRB(20, top, 20, 0), child: child);
    return Scaffold(
      appBar: AppBar(title: const Text('Das geht raus')),
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.only(bottom: 24) + sides,
        children: [
          if (_hint case final hint?)
            inset(Semantics(liveRegion: true, child: Text(hint, style: type.titleMedium)), top: 4),
          inset(Text('Genau diese Fotos gehen an Claude, sonst nichts.', style: type.bodyLarge)),
          inset(Text(_putAside, style: type.bodyMedium)),
          for (final (i, s) in _shots.indexed) ...[
            Heading('Foto ${i + 1}', padding: const EdgeInsets.fromLTRB(20, 24, 20, 8)),
            _picture(s, 'Foto ${i + 1}'),
            inset(
              top: 12,
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _locked ? null : () => _cover(i),
                    icon: Icon(Icons.rectangle_rounded, size: icon),
                    label: Text('Abdecken', semanticsLabel: 'Foto ${i + 1} abdecken'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _locked ? null : () => _drop(i),
                    icon: Icon(Icons.close_rounded, size: icon),
                    label: Text('Weglassen', semanticsLabel: 'Foto ${i + 1} weglassen'),
                  ),
                ],
              ),
            ),
          ],
          if (_shots.length < _most)
            inset(
              top: 24,
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _locked ? null : _another,
                  icon: Icon(Icons.photo_camera_rounded, size: icon),
                  label: const Text('Noch eins', semanticsLabel: 'Noch ein Foto'),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: _spent ? null : _foot(type, icon, sides),
    );
  }

  Widget _picture(_Shot shot, String name) => Image.memory(
    shot.sent,
    key: ObjectKey(shot.sent),
    fit: BoxFit.fitWidth,
    semanticLabel: name,
    frameBuilder: (context, photo, frame, _) {
      if (frame == null) {
        return const AspectRatio(
          aspectRatio: 3 / 4,
          child: Center(child: Text('Foto lädt …')),
        );
      }
      if (!_shown.contains(shot.sent)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _shown.add(shot.sent));
        });
      }
      return photo;
    },
    errorBuilder: (_, _, _) => const Padding(
      padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Text('Dieses Foto lässt sich nicht anzeigen. Lass es weg und mach ein neues.'),
    ),
  );

  Widget _foot(TextTheme type, double icon, EdgeInsets sides) {
    const wide = Size.fromHeight(52);
    return SafeArea(
      left: false,
      right: false,
      minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Padding(
        padding: sides,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: _asking != null
              ? [
                  Semantics(
                    liveRegion: true,
                    child: Text('Ich schaue, was da ist. Das dauert etwa 10 Sekunden.', style: type.bodyLarge),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    // dispose bricht die Anfrage ab
                    onPressed: () => closeRoute(context),
                    style: OutlinedButton.styleFrom(minimumSize: wide),
                    icon: Icon(Icons.close_rounded, size: icon),
                    label: const Text('Abbrechen'),
                  ),
                ]
              : [
                  FilledButton.icon(
                    onPressed: _locked || !_shots.every((s) => _shown.contains(s.sent)) ? null : _send,
                    style: FilledButton.styleFrom(minimumSize: wide),
                    icon: Icon(_hint == null ? Icons.arrow_forward_rounded : Icons.refresh_rounded, size: icon),
                    label: Text(_hint == null ? 'So abschicken' : 'Noch mal versuchen'),
                  ),
                ],
        ),
      ),
    );
  }
}
