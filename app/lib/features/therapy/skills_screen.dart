import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../history/labels.dart';
import '../shell/suggestions.dart';
import 'name_list.dart';

Future<void> openSkills(BuildContext context, AppDb db) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SkillsScreen(db: db)));

class SkillsScreen extends StatefulWidget {
  const SkillsScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<SkillsScreen> createState() => _SkillsScreenState();
}

class _SkillsScreenState extends State<SkillsScreen> {
  List<Skill>? _skills;
  var _threshold = 0;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final (prefs, skills) = await db.transaction(() async => (await db.prefs(), await db.liveSkills()));
    if (!mounted) return;
    setState(() {
      _threshold = prefs.tensionAt;
      _skills = skills;
    });
  }

  Future<void> _add(String name, bool high) async {
    await db.addSkill(name, high: high);
    await _load();
  }

  Future<void> _order(List<String> ids) async {
    // sofort umsortiert zeigen, sonst springt die Zeile beim Loslassen kurz zurück
    setState(() {
      final moved = {for (final s in _skills!) s.id: s};
      _skills = [
        for (final s in _skills!)
          if (!ids.contains(s.id)) s,
        for (final id in ids) moved[id]!,
      ];
    });
    await db.orderSkills(ids);
    await _load();
  }

  Future<void> _delete(String id) async {
    final name = _skills!.firstWhere((s) => s.id == id).name;
    await db.deleteSkill(id);
    await _load();
    if (!mounted) return;
    snack(context, 'Gelöscht: $name', undo: () => db.deleteSkill(id, deleted: false).then((_) => _load()));
  }

  @override
  Widget build(BuildContext context) {
    final skills = _skills;
    final soft = Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    return Scaffold(
      appBar: AppBar(title: const Text(skillsHeading)),
      body: skills == null
          ? null
          : ListView(
              padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
              children: [
                Text(
                  'Was dir hilft, wenn die Spannung steigt. Ab\u00a0$_threshold siehst du nach dem Eintragen die erste '
                  'Gruppe, sonst die zweite.',
                  style: soft,
                ),
                for (final (heading, high) in const [(highSkills, true), (lowSkills, false)]) ...[
                  Heading(heading, padding: const EdgeInsets.only(top: 28, bottom: 4)),
                  if (!skills.any((s) => s.high == high)) Text('Noch keine.', style: soft),
                  NameList(
                    names: [
                      for (final s in skills)
                        if (s.high == high) (id: s.id, name: s.name),
                    ],
                    onOrder: _order,
                    icon: Icons.close_rounded,
                    tip: (name) => '$name löschen',
                    onButton: _delete,
                  ),
                  const SizedBox(height: 8),
                  AddName(
                    // ohne Schlüssel klappt es zu, sobald „Noch keine.“ darüber wegfällt
                    key: ValueKey(high),
                    what: 'Skill',
                    spoken: 'Neuer Skill, ${high ? 'ab der Schwelle' : 'darunter'}',
                    hint: 'Eigener Skill',
                    ideas: high ? skillsHigh : skillsLow,
                    have: [for (final s in skills) s.name],
                    onAdd: (name) => _add(name, high),
                  ),
                ],
              ],
            ),
    );
  }
}
