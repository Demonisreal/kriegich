import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

import '../../data/db.dart';
import '../../src/rust/api/questionnaire.dart';
import '../../symbols.dart';
import '../history/labels.dart' show decimal;

const coreBoegen = ['who5', 'phq9', 'gad7'];

enum Scoring { sum, sumTimes, mean }

// Texte eines Bogens; gerechnet wird in Rust aus json, dem ganzen Text der Datei
class Bogen {
  Bogen({
    required this.id,
    required this.version,
    required this.title,
    required this.about,
    required this.intro,
    required this.timeframe,
    required this.source,
    required this.rhythmDays,
    required this.options,
    required this.items,
    required this.scoring,
    required this.range,
    required this.safety,
    required this.json,
  });

  factory Bogen.parse(String json) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    List<Map<String, dynamic>> list(String key) => (j[key] as List).cast<Map<String, dynamic>>();
    final range = (j['range'] as List).cast<num>();
    return Bogen(
      id: j['id'] as String,
      version: j['version'] as int,
      title: j['title'] as String,
      about: j['about'] as String,
      intro: j['intro'] as String,
      timeframe: j['timeframe'] as String,
      source: (j['source'] as Map<String, dynamic>)['text'] as String,
      rhythmDays: j['rhythm_days'] as int,
      options: [for (final o in list('options')) (value: o['value'] as int, text: o['label'] as String)],
      items: [
        for (final i in list('items'))
          (id: i['id'] as String, text: i['text'] as String, scored: i['scored'] as bool? ?? true),
      ],
      scoring: switch ((j['scoring'] as Map<String, dynamic>)['kind']) {
        'sum' => Scoring.sum,
        'sum_times' => Scoring.sumTimes,
        'mean' => Scoring.mean,
        final kind => throw FormatException('Wertung $kind'),
      },
      range: (range[0].toInt(), range[1].toInt()),
      safety: {for (final s in list('safety')) s['item'] as String},
      json: json,
    );
  }

  final String id;
  final int version;
  final String title;
  final String about;
  final String intro;
  final String timeframe;
  final String source;
  final int rhythmDays;
  final List<({int value, String text})> options;
  final List<({String id, String text, bool scored})> items;
  final Scoring scoring;
  final (int, int) range;
  final Set<String> safety;
  final String json;

  // was der Bogen misst; ein neuer ohne Eintrag heißt wie sein Titel
  String get name => _named[id]?.$1 ?? title;
  Sym get sym => _named[id]?.$2 ?? Sym.form;
}

const _named = {
  'who5': ('Wohlbefinden', Sym.sun),
  'phq9': ('Depression', Sym.cloud),
  'gad7': ('Angst', Sym.heart),
  'pss10': ('Stress', Sym.bolt),
  'wsas': ('Alltag', Sym.house),
};

typedef LoadBoegen = Future<List<Bogen>> Function();

// Kern zuerst, dann nach Dateiname; eine kaputte Datei fehlt, statt die anderen mitzureißen
Future<List<Bogen>> loadQuestionnaires({Directory? dir}) async {
  final files = <String, Future<String> Function()>{};
  if (dir != null) {
    for (final f in dir.listSync().whereType<File>()) {
      files[f.path] = f.readAsString;
    }
  } else {
    for (final path in (await AssetManifest.loadFromAssetBundle(rootBundle)).listAssets()) {
      if (path.startsWith('assets/questionnaires/')) files[path] = () => rootBundle.loadString(path);
    }
  }

  final boegen = <Bogen>[];
  for (final MapEntry(key: path, value: read) in files.entries) {
    if (!path.endsWith('.json')) continue;
    final name = path.split('/').last.replaceFirst('.json', '');
    try {
      final json = await read();
      await questionnaireCheck(json: json);
      final bogen = Bogen.parse(json);
      // an der ID phq9 hängt in Rust die Pflicht zur Sicherheitsfrage
      if (bogen.id != name) throw FormatException('id ist ${bogen.id}');
      boegen.add(bogen);
    } catch (e) {
      debugPrint('Fragebogen $name übersprungen: $e');
    }
  }
  int rank(Bogen b) => coreBoegen.contains(b.id) ? coreBoegen.indexOf(b.id) : coreBoegen.length;
  return boegen..sort((a, b) {
    final by = rank(a).compareTo(rank(b));
    return by != 0 ? by : a.id.compareTo(b.id);
  });
}

List<String> pickedBoegen(Setting p) => (jsonDecode(p.questionnaires) as List).cast<String>();

// wer noch nichts gewählt hat, bekommt den Kern, egal an welchem Schalter
Future<List<String>> switchBoegen(AppDb db, LoadBoegen boegen, bool on) async {
  var picked = pickedBoegen(await db.prefs());
  if (on && picked.isEmpty) {
    picked = [
      for (final b in await boegen())
        if (coreBoegen.contains(b.id)) b.id,
    ];
  }
  await db.savePrefs(SettingsCompanion(questionnairesOn: Value(on), questionnaires: Value(jsonEncode(picked))));
  return picked;
}

QAnswer answerOf(QuestionnaireAnswer row) => QAnswer(
  day: row.day,
  version: row.version,
  values: [
    for (final MapEntry(key: item, :value) in (jsonDecode(row.answers) as Map<String, dynamic>).entries)
      QValue(item: item, value: value as int?),
  ],
  complete: row.complete,
  safetyMax: row.safetyMax,
);

// nur Punkte und Spanne, Stufen stehen allein im PDF
String pointsText(Bogen b, double total) =>
    '${b.scoring == Scoring.mean ? decimal(total) : total.round()}\u00a0von\u00a0${b.range.$2}';

class DiagnosisDef {
  const DiagnosisDef({
    required this.key,
    required this.label,
    required this.suggest,
    required this.elevated,
    required this.dbt,
  });

  final String key;
  final String label;
  final List<String> suggest;
  // bringt die Frage „Ungewöhnlich aufgedreht?“ in den Abend-Check
  final bool elevated;
  final bool dbt;
}

Future<List<DiagnosisDef>> loadDiagnoses() async {
  final j = jsonDecode(await rootBundle.loadString('assets/diagnoses.json')) as Map<String, dynamic>;
  return [
    for (final d in (j['diagnoses'] as List).cast<Map<String, dynamic>>())
      DiagnosisDef(
        key: d['key'] as String,
        label: d['label'] as String,
        suggest: (d['suggest'] as List).cast<String>(),
        elevated: d['elevated'] as bool? ?? false,
        dbt: d['dbt'] as bool? ?? false,
      ),
  ];
}

Future<bool> asksElevated(AppDb db) async {
  final keys = {for (final row in await db.liveDiagnoses()) row.key};
  return keys.isNotEmpty && (await loadDiagnoses()).any((d) => d.elevated && keys.contains(d.key));
}

// je Bogen-ID die Diagnosen, die ihn vorschlagen; nur Bögen, deren Datei in der App liegt
Map<String, List<String>> suggestionsFor(List<Diagnose> rows, List<DiagnosisDef> defs, List<Bogen> boegen) {
  final by = {for (final d in defs) d.key: d.suggest};
  return {
    for (final b in boegen)
      if ([
            for (final row in rows)
              if (by[row.key]?.contains(b.id) ?? false) row.label,
          ]
          case final labels when labels.isNotEmpty)
        b.id: labels,
  };
}
