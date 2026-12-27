import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/outing_pages.dart';
import '../../data/outings.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../trips/jam_lines.dart' show WordButton;
import 'outing.dart';
import 'outing_page_screen.dart';
import 'outing_parts.dart' show softText;
import 'outing_photos.dart';

// oben auf „Ausflug“, von der Rückkehr an bis zu 14 Tage
class OutingAskCard extends StatelessWidget {
  const OutingAskCard({super.key, required this.db, required this.outing, this.pick = pickOutingPhotos});

  final AppDb db;
  final OutingRow outing;
  final PickPhotos pick;

  Future<void> _away(BuildContext context, Future<void Function()> Function() change, String text) async {
    try {
      final undo = await change();
      if (context.mounted) snack(context, text, undo: undo);
    } catch (e) {
      logCause('Frage zum Ausflug nicht weggelegt', e);
      if (context.mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(outing.title, style: cardTitle(context))),
        const SizedBox(height: 4),
        Text('${shortDate(outing.day)} Magst du eine Seite daraus machen?', style: softText(context)),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => OutingPageScreen(db: db, id: outing.id, writing: true, pick: pick),
            ),
          ),
          icon: Icon(Icons.auto_stories_rounded, size: iconSize(context)),
          label: const Text('Seite machen'),
        ),
        Wrap(
          spacing: 4,
          children: [
            WordButton(
              Icons.event_busy_rounded,
              'Doch nicht dort gewesen',
              () => _away(
                context,
                () => db.cancelOuting(outing.id),
                outing.spot == null ? 'Alles klar.' : 'Alles klar. Das Ziel ist gemerkt.',
              ),
            ),
            WordButton(
              Icons.close_rounded,
              'Schließen',
              () =>
                  _away(context, () => db.closeOutingPage(outing), 'Eine Seite geht unter „Frühere Ausflüge“ weiter.'),
              spoken: 'Frage zu ${outing.title} schließen',
            ),
          ],
        ),
      ],
    ),
  );
}

// auf „Heute“ genau einmal, am Tag danach
class OutingPhotosRow extends StatefulWidget {
  const OutingPhotosRow({
    super.key,
    required this.db,
    required this.outing,
    required this.day,
    this.pick = pickOutingPhotos,
  });

  final AppDb db;
  final OutingRow outing;
  final String day;
  final PickPhotos pick;

  @override
  State<OutingPhotosRow> createState() => _OutingPhotosRowState();
}

class _OutingPhotosRowState extends State<OutingPhotosRow> {
  // eben stand hier noch eine andere Frage, ein Doppeltipp träfe „Nein“
  final _settling = Timer(const Duration(milliseconds: 400), () {});
  var _busy = false;

  AppDb get db => widget.db;

  @override
  void dispose() {
    _settling.cancel();
    super.dispose();
  }

  Future<void> _once(Future<void> Function() then) async {
    if (_settling.isActive || _busy) return;
    _busy = true;
    await then();
    _busy = false;
  }

  Future<void> _yes() async {
    final route = MaterialPageRoute<void>(
      builder: (_) => OutingPageScreen(db: db, id: widget.outing.id, writing: true, pick: widget.pick),
    );
    await Navigator.push(context, route);
    try {
      await db.outingAnswered(widget.day);
    } catch (e) {
      logCause('Frage nach den Fotos nicht weggelegt', e);
    }
  }

  Future<void> _no() async {
    try {
      final undo = await db.refusePhotos(widget.outing, widget.day);
      if (mounted) snack(context, 'In Ordnung.', undo: undo);
    } catch (e) {
      logCause('Frage nach den Fotos nicht weggelegt', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = 'Gestern: ${widget.outing.title}. Magst du Fotos dazulegen?';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft)),
        // wie die übrigen Vorschläge auf „Heute“ bündig mit dem Satz
        Transform.translate(
          offset: Offset(roomForSymbol(context) ? -12 : -8, 0),
          child: Wrap(
            children: [
              TextButton.icon(
                onPressed: () => _once(_yes),
                icon: Icon(Icons.add_photo_alternate_outlined, size: iconSize(context)),
                label: Text('Fotos dazu', semanticsLabel: 'Fotos dazu, $text'),
              ),
              TextButton.icon(
                onPressed: () => _once(_no),
                style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                icon: Icon(Icons.close_rounded, size: iconSize(context)),
                label: Text('Nein', semanticsLabel: 'Nein, $text'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
