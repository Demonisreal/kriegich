import '../features/meds/med_list.dart';
import '../features/tasks/task_sym.dart' show medical, plainTitle;
import 'db.dart';

typedef MedicalCheck = bool Function(String text);

// Kurzformen, die in keiner Packung stehen
const _short = [
  ...['ibu', 'ibus', 'pcm', 'mirta', 'quetia', 'sertra', 'escita', 'venla', 'dulox', 'fluox', 'prega', 'zopi', 'zolpi'],
  ...['olanza', 'panto', 'omep', 'mph', 'benzo', 'benzos'],
];

// stehen in Namen wie „Kleine weiße Tablette“ und sonst überall, umgeschrieben wie bei plainTitle
final _everyday = {
  ...'abend abends akut bedarf beutel creme direkt dosis dragee dragees forte frueh gel kapsel kapseln mittag'.split(
    ' ',
  ),
  ...'mittags morgen morgens nacht nachts pflaster pille pillen pulver retard saft salbe spray stueck tablette'.split(
    ' ',
  ),
  ...'tabletten tag tage taeglich tropfen woche woechentlich ampulle spritze inhalator'.split(' '),
  ...'klein kleine kleiner kleines gross grosse grosser grosses halbe halber ganze lang lange rund runde ovale'.split(
    ' ',
  ),
  ...'weiss weisse weisser rot rote roter blau blaue blauer gelb gelbe gelber gruen gruene gruener rosa braun'.split(
    ' ',
  ),
  ...'braune orange schwarz schwarze bunt bunte alte altes neue neuer neues erste zweite dritte eine meine andere'
      .split(' '),
  ...'schlaf schlafen ruhe angst kopf magen herz haut hals husten nase nasen augen ohren nerven stimmung'.split(' '),
};

// „gegen Kopfschmerzen“ sagt, wofür es ist, nicht wie es heißt
final _purpose = RegExp(r'\s(?:gegen|fuer|zum|zur|bei|vor|nach|am|im|mit)\s.*$');
final _word = RegExp(r'\p{L}+', unicode: true);

// medical() kennt keine Mittel: dazu die mitgelieferten Namen und die eigenen Wort für Wort
MedicalCheck medicalCheck(List<KnownMed> known, List<Med> own) {
  final names = {..._short};
  void add(String name) {
    final words = [for (final w in _word.allMatches(name)) w[0]!];
    if (words.join().length >= 3 && !words.every(_everyday.contains)) names.add(name);
  }

  for (final k in known) {
    for (final n in [k.name, ...k.brands].map(plainTitle)) {
      add(n);
      add(n.split(RegExp(r'[\d(]')).first.trim());
    }
  }
  for (final m in own) {
    final name = plainTitle(m.name).replaceFirst(_purpose, '');
    add(name);
    add(name.split(RegExp(r'[\d(]')).first.trim());
    for (final w in _word.allMatches(name)) {
      if (w[0]!.length >= 4) add(w[0]!);
    }
    // „B12“ und „D3“, aber nicht „20 mg“
    names.addAll([for (final w in RegExp(r'(?<![\p{L}\d])\p{L}{1,2}\d+', unicode: true).allMatches(name)) w[0]!]);
  }
  final drug = RegExp('(?<!\\p{L})(?:${names.map(_loose).join('|')})', unicode: true);
  final told = <String, bool>{};
  return (text) => told[text] ??= medical(text) || drug.hasMatch(plainTitle(text));
}

// „ben-u-ron“, „ben u ron“ und „Benuron“ sind dasselbe, „B12“ und „B 12“ auch
String _loose(String name) {
  final parts = [for (final w in RegExp(r'\p{L}+|\d+', unicode: true).allMatches(name)) w[0]!];
  // lange Namen auch als „Paracetamolpackung“, alle anderen nur als ganzes Wort
  final end = parts.length == 1 && name.length >= 8 ? '' : r'(?![\p{L}\d])';
  return '${parts.join(r'[\s\-\u2010-\u2013]*')}$end';
}

extension MedicalWords on AppDb {
  Future<MedicalCheck> medicalWords() async => medicalCheck(await loadKnownMeds(), await select(meds).get());
}
