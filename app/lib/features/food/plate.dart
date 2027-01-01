import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/medical_words.dart';
import '../../data/plate.dart';
import '../../sync/account.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import '../month/photo_pick.dart' show pickPlatePhoto;
import '../shell/ai_notice.dart';
import '../shell/camera_screen.dart' show PhotoKit;

typedef Plates = ({Account account, PhotoKit photos});

// mehr nimmt der Server nicht an
const maxSentPots = 20;
// 20 Töpfe müssen zusammen in 20.000 Zeichen passen
const _maxParts = 40;

const _sent = [
  'Das Foto geht verkleinert und ohne Ort und Zeit an deinen Server. Der fragt damit Claude, eine KI der Firma '
      'Anthropic.',
  'Dazu kommen deine Töpfe der letzten 4 Tage mit Name, Portionen und Zutaten, höchstens 20, aber keine Medikamente. '
      'Sonst nichts.',
  'Kriegich und dein Server heben das Foto nicht auf. Anthropic löscht es nach eigenen Angaben nach spätestens '
      '30 Tagen, in Ausnahmen später.',
  'Am besten ist nur das Essen im Bild.',
];

// die beiden Knöpfe über dem Formular; was sie erkennen, trägt onFound dort ein
class PlateLine extends StatefulWidget {
  const PlateLine({
    super.key,
    required this.db,
    required this.plates,
    required this.pots,
    required this.name,
    required this.locked,
    required this.said,
    this.under = const [],
    required this.onFound,
  });

  final AppDb db;
  final Plates plates;
  // höchstens maxSentPots
  final List<Pot> Function() pots;
  // tippt Mika hier selbst, ist das Foto überflüssig
  final TextEditingController name;
  final bool Function() locked;
  // der Vorschlag als Satz
  final String? said;
  // steht zwischen dem Satz und den Knöpfen
  final List<Widget> under;
  final void Function(MealResp seen, Pot? pot) onFound;

  @override
  State<PlateLine> createState() => _PlateLineState();
}

class _PlateLineState extends State<PlateLine> {
  // solange der Server gefragt ist; complete() bricht ab
  Completer<void>? _asking;
  // Hinweis, Kamera oder Galerie liegen darüber
  bool _open = false;
  bool _out = false;
  String? _hint;
  String _before = '';

  @override
  void initState() {
    super.initState();
    widget.name.addListener(_typed);
  }

  @override
  void dispose() {
    widget.name.removeListener(_typed);
    _asking?.complete();
    super.dispose();
  }

  // der Controller meldet auch, wenn nur der Cursor wandert
  void _typed() {
    if (_asking != null && widget.name.text != _before) _stop();
  }

  void _stop() {
    final asking = _asking;
    if (asking == null) return;
    setState(() => _asking = null);
    asking.complete();
  }

  Future<void> _take(Future<Uint8List?> Function() fetch) async {
    if (_open || widget.locked()) return;
    _open = true;
    Uint8List? photo;
    try {
      if (await _agreed()) photo = await fetch();
    } catch (e) {
      logCause('Foto vom Essen nicht geholt', e);
      if (!mounted) return;
      setState(() => _hint = 'Das Foto ließ sich nicht holen. Versuch es mit einem anderen.');
      unawaited(_lead());
    } finally {
      _open = false;
    }
    if (photo != null && mounted) await _ask(photo);
  }

  // war das Blatt gescrollt, stünde der Satz über dem Rand
  Future<void> _lead() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await Scrollable.ensureVisible(
      context,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 250),
      curve: easeOutStrong,
    );
  }

  Future<bool> _agreed() async {
    if (await widget.db.plateTold()) return mounted;
    if (!mounted) return false;
    final go = await showSent(context, _sent);
    if (go == null) return false;
    await widget.db.notePlateTold();
    return mounted;
  }

  Future<Uint8List?> _pick() async {
    final photo = await pickPlatePhoto(widget.db);
    // Android hat es schon verkleinert, hier geht es um den sicheren Rest an Metadaten
    return photo == null ? null : widget.plates.photos.shrink(photo, 1024);
  }

  Future<void> _ask(Uint8List photo) async {
    final asking = Completer<void>();
    final pots = widget.pots();
    _before = widget.name.text;
    setState(() {
      _asking = asking;
      _hint = null;
    });
    unawaited(_lead());
    final MealResp seen;
    try {
      final drugs = await widget.db.drugWords();
      if (!mounted || !identical(asking, _asking)) return;
      seen = await widget.plates.account.meal(
        MealReq(
          image: base64Encode(photo),
          pots: [
            for (final (i, pot) in pots.indexed)
              if (!drugs.inName(pot.name))
                SentPot(
                  ref: i + 1,
                  name: pot.name,
                  servings: pot.servings,
                  ingredients: [
                    for (final part in potParts(pot).take(_maxParts))
                      if (!drugs.inName(part.name)) part.name,
                  ],
                ),
          ],
        ),
        stop: asking.future,
      );
    } catch (e) {
      if (!mounted || !identical(asking, _asking)) return;
      logCause('Foto vom Essen nicht erkannt', e);
      setState(() {
        _asking = null;
        _hint = aiHint(e, unreadable: 'Auf dem Foto war kein Essen zu erkennen. Versuch es mit einem anderen.');
        _out = signedOut(e);
      });
      return _lead();
    }
    if (!mounted || !identical(asking, _asking)) return;
    setState(() => _asking = null);
    widget.onFound(seen, seen.ref == null ? null : pots.elementAtOrNull(seen.ref! - 1));
    await _lead();
  }

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final line = _asking != null ? 'Kriegich schaut sich das Foto an …' : _hint ?? widget.said;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (line != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(liveRegion: true, child: Text(line, style: Theme.of(context).textTheme.bodyLarge)),
          ),
        if (_asking != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _stop,
                icon: Icon(Icons.close_rounded, size: icon),
                label: const Text('Abbrechen'),
              ),
            ),
          ),
        ...widget.under,
        if (_asking == null && !_out)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _take(() => widget.plates.photos.shoot(this.context, title: 'Essen fotografieren')),
                  icon: Icon(Icons.photo_camera_rounded, size: icon),
                  label: const Text('Foto'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _take(_pick),
                  icon: Icon(Icons.photo_library_rounded, size: icon),
                  label: const Text('Aus der Galerie'),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
