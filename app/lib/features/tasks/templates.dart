import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';

import '../../data/db.dart';
import '../../src/rust/api/tasks.dart';

const dayKeys = ['mo', 'di', 'mi', 'do', 'fr', 'sa', 'so'];

class Template {
  Template({
    required this.title,
    required this.area,
    required this.rule,
    required this.proof,
    required this.reminder,
    required this.steps,
  });

  factory Template.fromJson(Map<String, dynamic> j, Area area) {
    var mask = 0;
    for (final d in (j['days'] as List? ?? const [])) {
      mask |= 1 << dayKeys.indexOf(d as String);
    }
    return Template(
      title: j['title'] as String,
      area: area,
      rule: RepeatRule(
        kind: RepeatKind.values.byName(j['repeat'] as String),
        weekdays: mask,
        perWeek: j['perWeek'] as int? ?? 0,
        everyN: j['everyN'] as int? ?? 0,
      ),
      proof: Proof.values.byName(j['proof'] as String),
      reminder: Reminder.values.byName(j['reminder'] as String),
      steps: [for (final s in j['steps'] as List) s as String],
    );
  }

  final String title;
  final Area area;
  final RepeatRule rule;
  final Proof proof;
  final Reminder reminder;
  final List<String> steps;

  TasksCompanion toTask(String startDay) => TasksCompanion(
    title: Value(title),
    area: Value(area),
    repeatKind: Value(rule.kind),
    weekdays: Value(rule.weekdays),
    perWeek: Value(rule.perWeek),
    everyN: Value(rule.everyN),
    startDay: Value(startDay),
    proofMode: Value(proof),
    reminderLevel: Value(reminder),
  );

  Future<String> addTo(AppDb db, String startDay) =>
      db.saveTask(toTask(startDay), [for (final s in steps) StepDraft(s)]);
}

class TemplateGroup {
  TemplateGroup(this.name, this.area, this.templates);

  factory TemplateGroup.fromJson(Map<String, dynamic> j) {
    final area = Area.values.byName(j['area'] as String);
    return TemplateGroup(j['name'] as String, area, [
      for (final t in (j['templates'] as List).cast<Map<String, dynamic>>()) Template.fromJson(t, area),
    ]);
  }

  final String name;
  final Area area;
  final List<Template> templates;
}

List<TemplateGroup> parseTemplates(String json) {
  final groups = (jsonDecode(json) as Map<String, dynamic>)['groups'] as List;
  return [for (final g in groups.cast<Map<String, dynamic>>()) TemplateGroup.fromJson(g)];
}

// mit db fällt weg, was ein Bereich schon übernimmt: „Medikamente nehmen“ und die Gruppe „Räume“
Future<List<TemplateGroup>> loadTemplates({AppDb? db}) async {
  final groups = parseTemplates(await rootBundle.loadString('assets/templates/de.json'));
  if (db == null) return groups;
  final meds = await db.medsOn(await db.today());
  final rooms = (await db.prefs()).householdOn && (await db.liveRooms()).isNotEmpty;
  return [
    for (final g in groups)
      if (!rooms || g.name != 'Räume')
        TemplateGroup(g.name, g.area, [
          for (final t in g.templates)
            if (!meds || t.title != 'Medikamente nehmen') t,
        ]),
  ];
}
