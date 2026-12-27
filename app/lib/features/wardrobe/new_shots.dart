import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/wardrobe.dart';
import '../../sync/api.dart' show GarmentResp, ImageReq;
import '../../theme.dart';
import '../shell/ai_notice.dart';
import '../shell/ask_line.dart';
import '../shell/camera_screen.dart';
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import 'wardrobe.dart';

// fragt für jede Sache einzeln, abgebrochen bleibt der Rest mit seinem Foto stehen
class ShotFiller extends ChangeNotifier {
  ShotFiller(this.db, this.kit);

  final AppDb db;
  final PhotoKit kit;

  // bleiben auch ausgefüllt in der Liste, bis die Seite zugeht
  final seen = <String>{};
  final _open = <String>[];
  String? _reading;
  String? _said;
  var _at = 0;
  Completer<void>? _stop;

  bool get running => _stop != null;
  String? get line => running ? 'Kriegich schaut sich Foto $_at von ${_at + _open.length} an …' : _said;
  bool reads(String id) => id == _reading;
  bool waits(String id) => _open.contains(id);

  Future<void> fill(AskAi ai, Iterable<String> ids) async {
    seen.addAll(ids);
    _open.addAll([
      for (final id in ids)
        if (id != _reading && !_open.contains(id)) id,
    ]);
    if (running) return notifyListeners();
    final stop = _stop = Completer<void>();
    bool mine() => identical(stop, _stop);
    var filled = 0, unknown = 0;
    String said;
    try {
      while (_open.isNotEmpty) {
        final id = _reading = _open.removeAt(0);
        _at++;
        notifyListeners();
        final known = await _read(ai, id, stop);
        if (!mine()) return;
        if (known ?? false) filled++;
        if (known == false) unknown++;
      }
      said = _sum(filled, unknown);
    } catch (e) {
      if (!mine()) return;
      logCause('Neue Fotos nicht ausgefüllt', e);
      said = aiHint(e, unreadable: '', rest: 'Die Fotos bleiben hier stehen.');
    }
    _end();
    _said = said;
    notifyListeners();
  }

  // null: inzwischen von Hand ausgefüllt oder weg
  Future<bool?> _read(AskAi ai, String id, Completer<void> stop) async {
    final cloth = (await db.liveClothes()).where((c) => c.id == id).firstOrNull;
    if (cloth == null || !isShot(cloth)) return null;
    final GarmentResp told;
    try {
      final jpeg = await kit.shrink(await File('${db.dir!.path}/${cloth.photo}').readAsBytes(), 1024);
      final image = ImageReq(image: base64Encode(jpeg));
      told = await ai.account.authed((access) => ai.api.garment(access, image, stop: stop.future));
    } catch (e) {
      if (!photoSpent(e)) rethrow;
      logCause('Neues Foto nicht erkannt', e);
      return false;
    }
    final fields = fromGarment(told);
    if (fields == null) return false;
    if (!stop.isCompleted) await db.fillCloth(cloth, fields);
    return true;
  }

  String _sum(int filled, int unknown) => [
    if (filled > 0) filled == 1 ? '1 Sache ist eingetragen.' : '$filled Sachen sind eingetragen.',
    if (unknown == 1) 'Ein Foto war nicht zu erkennen, die Sache kannst du selbst ausfüllen.',
    if (unknown > 1) '$unknown Fotos waren nicht zu erkennen, die Sachen kannst du selbst ausfüllen.',
  ].join(' ');

  // füllt Mika die Sache gerade selbst aus, braucht sie keine Frage mehr
  void skip(String id) {
    if (_open.remove(id)) notifyListeners();
  }

  void _end() {
    _stop = null;
    _reading = null;
    _open.clear();
    _at = 0;
  }

  void stop() {
    final stop = _stop;
    _end();
    _said = null;
    stop?.complete();
    notifyListeners();
  }

  @override
  void dispose() {
    final stop = _stop;
    _end();
    stop?.complete();
    super.dispose();
  }
}

class NewShots extends StatelessWidget {
  const NewShots({
    super.key,
    required this.db,
    required this.clothes,
    required this.filler,
    required this.onFill,
    required this.onEdit,
  });

  final AppDb db;
  final List<ClothRow> clothes;
  final ShotFiller filler;
  // null: ohne Anmeldung
  final void Function(List<String> ids)? onFill;
  final ValueChanged<ClothRow> onEdit;

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final empty = [
      for (final c in clothes)
        if (isShot(c)) c.id,
    ];
    final line = filler.line ?? '';
    return SectionCard(
      heading: 'Neu fotografiert',
      children: [
        if (line.isNotEmpty)
          Semantics(container: true, liveRegion: true, child: Text(line, style: Theme.of(context).textTheme.bodyLarge)),
        if (filler.running)
          _pill(filler.stop, Icon(Icons.close_rounded, size: icon), 'Abbrechen')
        else if (onFill case final onFill? when empty.length > 1)
          _pill(() => onFill(empty), Icon(Icons.document_scanner_rounded, size: icon), 'Alle vom Foto ausfüllen'),
        for (final c in clothes)
          _ShotRow(
            key: ValueKey(c.id),
            db: db,
            cloth: c,
            spoken: isShot(c) ? '$shotName, Foto ${empty.indexOf(c.id) + 1}' : c.name,
            line: switch (c) {
              _ when filler.reads(c.id) => 'wird gerade angesehen',
              _ when filler.waits(c.id) => 'kommt gleich dran',
              _ when isShot(c) => 'noch nicht ausgefüllt',
              _ => [partLabels[c.part]!, ?c.color, warmthLabels[c.warmth]!].join(', '),
            },
            onEdit: filler.reads(c.id) ? null : () => onEdit(c),
            // sonst steht oben ein Knopf für alle, einzeln geht es über „Ändern“
            onFill: onFill == null || filler.running || empty.length != 1 || !isShot(c) ? null : () => onFill!([c.id]),
          ),
      ],
    );
  }

  Widget _pill(VoidCallback onPressed, Widget icon, String word) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton.icon(onPressed: onPressed, icon: icon, label: Text(word)),
  );
}

class _ShotRow extends StatelessWidget {
  const _ShotRow({
    super.key,
    required this.db,
    required this.cloth,
    required this.spoken,
    required this.line,
    required this.onEdit,
    required this.onFill,
  });

  final AppDb db;
  final ClothRow cloth;
  final String spoken;
  final String line;
  final VoidCallback? onEdit;
  final VoidCallback? onFill;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            OwnPhoto(dir: db.dir, path: cloth.photo, sym: partSyms[cloth.part]!),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(cloth.name, style: type.titleMedium, semanticsLabel: spoken),
                  Text(line, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
                ],
              ),
            ),
          ],
        ),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Wrap(
            children: [
              TextButton.icon(
                onPressed: onEdit,
                icon: Icon(Icons.edit_rounded, size: icon),
                label: Text('Ändern', semanticsLabel: '$spoken ändern'),
              ),
              if (onFill != null)
                TextButton.icon(
                  onPressed: onFill,
                  icon: Icon(Icons.document_scanner_rounded, size: icon),
                  label: Text('Vom Foto ausfüllen', semanticsLabel: '$spoken vom Foto ausfüllen'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
