import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/wardrobe.dart';
import '../../theme.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import 'wardrobe.dart';

class AddCloth extends StatefulWidget {
  const AddCloth({
    super.key,
    required this.clothes,
    required this.onAdd,
    required this.onPhoto,
    required this.onMore,
    required this.onDone,
    this.onShoot,
    this.onShootMany,
  });

  final List<ClothRow> clothes;
  // gibt die ID zurück
  final Future<String> Function(ClothIdea idea) onAdd;
  final ValueChanged<ClothRow> onPhoto;
  final ValueChanged<ClothRow> onMore;
  final VoidCallback onDone;
  // legt mit einem Foto an, true heißt gespeichert; part ist null, solange keine Art angetippt ist
  final Future<bool> Function(String name, ClothPart? part)? onShoot;
  final Future<void> Function()? onShootMany;

  @override
  State<AddCloth> createState() => _AddClothState();
}

class _AddClothState extends State<AddCloth> {
  final _name = TextEditingController();
  var _part = ClothPart.top;
  var _picked = false;
  String? _last;
  var _busy = false;

  bool get _typed => _name.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _pick(ClothPart part) => setState(() {
    _part = part;
    _picked = true;
  });

  Future<void> _add(ClothIdea idea) async {
    final id = await widget.onAdd(idea);
    if (mounted) setState(() => _last = id);
  }

  Future<void> _own() async {
    final name = _name.text.trim();
    if (name.isEmpty || _busy) return;
    _busy = true;
    try {
      await _add(ownCloth(name, _part));
      _name.clear();
    } catch (e) {
      logCause('Kleidung nicht angelegt', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _shoot(Future<bool> Function(String name, ClothPart? part) onShoot) async {
    if (_busy) return;
    _busy = true;
    try {
      if (await onShoot(_name.text.trim(), _picked ? _part : null) && mounted) _name.clear();
    } finally {
      _busy = false;
    }
  }

  Future<void> _shootMany(Future<void> Function() onShootMany) async {
    if (_busy) return;
    _busy = true;
    try {
      await onShootMany();
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final fresh = widget.clothes.where((c) => c.id == _last).firstOrNull;
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.onShoot case final onShoot?) ...[
            Text('Mach ein Foto, dann trägt Kriegich Name, Art, Farbe und Wärme ein.', style: type.bodyLarge),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _shoot(onShoot),
                  icon: Icon(Icons.photo_camera_rounded, size: icon),
                  label: const Text('Mit Foto anlegen'),
                ),
                if (widget.onShootMany case final onShootMany?)
                  OutlinedButton.icon(
                    onPressed: () => _shootMany(onShootMany),
                    icon: Icon(Icons.burst_mode_rounded, size: icon),
                    label: const Text('Mehrere fotografieren'),
                  ),
              ],
            ),
            const Divider(height: 32),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final MapEntry(key: part, value: word) in partLabels.entries)
                PickChip(word, selected: _part == part, onSelected: (_) => _pick(part)),
            ],
          ),
          const Divider(height: 32),
          AddChips(
            key: ValueKey(_part),
            names: [
              for (final i in clothesIdeas)
                if (i.part == _part) i.name,
            ],
            have: [for (final c in widget.clothes) c.name],
            onAdd: (name) => _add(clothIdea(name)!),
          ),
          const SizedBox(height: 12),
          Semantics(
            label: 'Neue Sache',
            child: TextField(
              controller: _name,
              maxLength: 40,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(hintText: 'Eigene Sache', counterText: ''),
              onSubmitted: (_) => _own(),
            ),
          ),
          if (fresh != null) ...[
            const SizedBox(height: 14),
            // eigener Knoten, sonst schluckt ihn auf Android das Namensfeld
            Semantics(
              container: true,
              liveRegion: true,
              child: Text('Eingetragen: ${fresh.name}', style: type.titleMedium),
            ),
            Transform.translate(
              offset: const Offset(-12, 0),
              child: Wrap(
                children: [
                  TextButton.icon(
                    onPressed: () => widget.onPhoto(fresh),
                    icon: Icon(Icons.photo_camera_rounded, size: icon),
                    label: Text(fresh.photo == null ? 'Foto machen' : 'Neues Foto'),
                  ),
                  TextButton.icon(
                    onPressed: () => widget.onMore(fresh),
                    icon: Icon(Icons.tune_rounded, size: icon),
                    label: const Text('Mehr angeben'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _typed ? _own : null,
                icon: Icon(Icons.add_rounded, size: icon),
                label: const Text('Anlegen'),
              ),
              TextButton.icon(
                onPressed: () async {
                  if (_typed) await _own();
                  // blieb der Name stehen, ist das Speichern gescheitert
                  if (mounted && !_typed) widget.onDone();
                },
                icon: Icon(Icons.check_rounded, size: icon),
                label: const Text('Fertig'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
