import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/ideas.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import 'idea_sheets.dart';
import 'ideas.dart';

class AllIdeasScreen extends StatefulWidget {
  const AllIdeasScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<AllIdeasScreen> createState() => _AllIdeasScreenState();
}

class _AllIdeasScreenState extends State<AllIdeasScreen> {
  IdeaStand? _stand;
  bool _failed = false;
  int _loads = 0;
  bool _opening = false;
  late final StreamSubscription<void> _changes;

  @override
  void initState() {
    super.initState();
    _changes = widget.db.ideaChanges.listen((_) => _load());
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
      final stand = await loadIdeas(widget.db);
      if (!mounted || mine != _loads) return;
      setState(() {
        _stand = stand;
        _failed = false;
      });
    } catch (e) {
      logCause('Ideen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _open(Future<void> Function() sheet) async {
    if (_opening) return;
    _opening = true;
    await sheet();
    _opening = false;
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final sides = sideInset(context);
    final type = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Alle Ideen')),
      body: stand == null
          ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null)
          : ListView(
              padding: EdgeInsets.only(top: 4, bottom: 24 + MediaQuery.paddingOf(context).bottom) + sides,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: () => _open(() => showIdeaAdder(context, widget.db, stand)),
                      icon: Icon(Icons.add_rounded, size: iconSize(context)),
                      label: const Text('Idee', semanticsLabel: 'Idee eintragen'),
                    ),
                  ),
                ),
                if (stand.ideas.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 20, 16, 0),
                    child: SoftNote('Hier steht noch keine Idee.'),
                  ),
                for (final MapEntry(key: kind, value: label) in kindLabels.entries)
                  if (stand.ideas.any((i) => i.kind == kind)) ...[
                    Heading(label, padding: const EdgeInsets.fromLTRB(20, 20, 20, 4)),
                    for (final idea in stand.ideas)
                      if (idea.kind == kind)
                        ListTile(
                          key: ValueKey(idea.id),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                          title: Text(idea.title, style: type.bodyLarge),
                          subtitle: Text(
                            [ideaMeta(idea), ?lastDoneText(idea.id, stand.log, stand.day)].join('\n'),
                            style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
                          ),
                          trailing: Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft),
                          onTap: () => _open(() => showIdeaSheet(context, widget.db, idea)),
                        ),
                  ],
              ],
            ),
    );
  }
}
