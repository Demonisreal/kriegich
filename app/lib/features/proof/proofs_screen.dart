import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart' show Proof;
import '../../theme.dart';
import '../money/amounts.dart' show nearDay;
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import 'labels.dart';

typedef KeptProof = ({String day, Proof kind, String? note, String? photo, int? minutes});

// alles, was beim Abhaken einer Aufgabe dazugekommen ist, das Neueste oben
class ProofsScreen extends StatefulWidget {
  const ProofsScreen({
    super.key,
    required this.title,
    required this.today,
    required this.dir,
    required this.load,
    required this.changes,
    required this.dropPhoto,
  });

  final String title;
  final String today;
  final Directory? dir;
  final Future<List<KeptProof>> Function() load;
  final Stream<void> changes;
  // gibt den Weg zurück
  final Future<Future<void> Function()> Function(String day) dropPhoto;

  @override
  State<ProofsScreen> createState() => _ProofsScreenState();
}

class _ProofsScreenState extends State<ProofsScreen> {
  List<KeptProof>? _kept;
  bool _failed = false;
  final _going = <String>{};
  late final StreamSubscription<void> _changes;

  @override
  void initState() {
    super.initState();
    _changes = widget.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final kept = await widget.load();
      if (!mounted) return;
      setState(() {
        _kept = kept;
        _failed = false;
      });
    } catch (e) {
      logCause('Nachweise nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _drop(String day) async {
    if (!_going.add(day)) return;
    try {
      final back = await widget.dropPhoto(day);
      if (mounted) snack(context, 'Foto gelöscht.', undo: () => _back(back));
    } catch (e) {
      logCause('Foto nicht gelöscht', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _going.remove(day);
    }
  }

  Future<void> _back(Future<void> Function() back) async {
    try {
      await back();
    } catch (e) {
      logCause('Foto nicht zurückgeholt', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final kept = _kept;
    return Scaffold(
      appBar: AppBar(title: const Text('Nachweise')),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0) + sideInset(context),
            sliver: SliverList.list(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
                  child: Text(
                    widget.title,
                    style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
                  ),
                ),
                if (_failed) LoadFailed(padding: const EdgeInsets.only(bottom: 16), onRetry: _load),
                if (kept != null && kept.isEmpty) const SoftNote('Noch kein Nachweis.'),
              ],
            ),
          ),
          SliverPadding(
            padding:
                const EdgeInsets.symmetric(horizontal: 20) +
                sideInset(context) +
                EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom),
            sliver: SliverList.builder(itemCount: kept?.length ?? 0, itemBuilder: (_, i) => _day(kept![i])),
          ),
        ],
      ),
    );
  }

  Widget _day(KeptProof proof) {
    final type = Theme.of(context).textTheme;
    final day = nearDay(proof.day, widget.today);
    return Panel(
      key: ValueKey(proof.day),
      padding: EdgeInsets.fromLTRB(16, 14, 16, proof.photo == null ? 16 : 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text(day, style: type.titleMedium)),
          SizedBox(height: proof.photo == null ? 4 : 10),
          if (proof.photo case final path?) ...[
            WholePhoto(
              dir: widget.dir,
              path: path,
              label: 'Foto vom $day',
              gone: 'Das Foto ist nicht auf diesem Handy.',
            ),
            TextButton.icon(
              onPressed: () => _drop(proof.day),
              style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: Text('Foto löschen', semanticsLabel: 'Foto vom $day löschen'),
            ),
          ] else
            Text(switch (proof.kind) {
              Proof.note => proof.note!,
              Proof.photo => 'Foto gelöscht',
              Proof.timer => '${minutesWord(proof.minutes!)} mit Timer',
              Proof.place => 'Am gemerkten Ort',
              Proof.none => '',
            }, style: type.bodyLarge!.copyWith(color: proof.kind == Proof.photo ? Palette.of(context).inkSoft : null)),
        ],
      ),
    );
  }
}
