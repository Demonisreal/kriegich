import '../features/meds/med_list.dart';
import '../features/tasks/task_sym.dart' show medical, plainTitle;
import 'cabinet.dart';
import 'db.dart';

typedef MedicalCheck = bool Function(String text);

// Kurzformen, die in keiner Packung stehen
const _short = [
  ...['ibu', 'ibus', 'pcm', 'mirta', 'quetia', 'sertra', 'escita', 'venla', 'dulox', 'fluox', 'prega', 'zopi', 'zolpi'],
  ...['olanza', 'panto', 'omep', 'mph', 'benzo', 'benzos'],
];

// oft im Haus und nicht in de.json, umgeschrieben wie bei plainTitle
final _common =
    'acetylsalicyl actrapid adalimumab amoxicillin antibiotikum apidra aspirin ass baldrian beloc '
            'bepanthen buscopan clexane colecalciferol cortison diclofenac dolormin doxycyclin dulaglutid enbrel '
            'fenistil fiasp grippostad heparin humalog humira iberogast ibuhexal imodium insulin kortison lantus '
            'levemir liprolog liraglutid loperamid lorano metamizol mounjaro naproxen nasivin novalgin '
            'novaminsulfon novorapid ozempic penicillin prednisolon saxenda semaglutid thomapyrin thyroxin '
            'tilidin tirzepatid toujeo tramadol tresiba trulicity victoza voltaren wegovy xylometazolin'
        .split(' ');

// ein Lebensmittel heißt so nie
final _form = RegExp(r'(?<!spuel|maschinen|suessstoff|lab)tablette|medikament|arznei|(?<!multi)vitamin(?!saft)');

// stehen so auch in Nährwerten, im Rezepttext sagen sie nichts über Mika
final _mineral = RegExp(r'^(?:eisen|magnesium|vitamin)(?:[^\p{L}]|(?<!\p{L})\p{L}{1,2}(?!\p{L}))*$', unicode: true);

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

// die mitgelieferten Namen und die eigenen Wort für Wort
Set<String> _drugNames(List<KnownMed> known, Iterable<String> own) {
  final names = {..._short, ..._common};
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
  for (final med in own) {
    final name = plainTitle(med).replaceFirst(_purpose, '');
    add(name);
    add(name.split(RegExp(r'[\d(]')).first.trim());
    for (final w in _word.allMatches(name)) {
      if (w[0]!.length >= 4) add(w[0]!);
    }
    // „B12“ und „D3“, aber nicht „20 mg“
    names.addAll([for (final w in RegExp(r'(?<![\p{L}\d])\p{L}{1,2}\d+', unicode: true).allMatches(name)) w[0]!]);
  }
  return names;
}

RegExp _anyOf(Iterable<String> names) => RegExp('(?<!\\p{L})(?:${names.map(_loose).join('|')})', unicode: true);

// medical() kennt keine Mittel, darum beides
MedicalCheck medicalCheck(List<KnownMed> known, Iterable<String> own) {
  final drug = _anyOf(_drugNames(known, own));
  final told = <String, bool>{};
  return (text) => told[text] ??= medical(text) || drug.hasMatch(plainTitle(text));
}

// fürs Essen: „Chili nach Mamas Rezept“ und „Pizza Dr. Oetker“ sind keine Medizin
class DrugWords {
  DrugWords(List<KnownMed> known, Iterable<String> own) : this._(_drugNames(known, own));

  DrugWords._(Set<String> names) : _any = _anyOf(names), _text = _anyOf(names.where((n) => !_mineral.hasMatch(n)));

  final RegExp _any;
  final RegExp _text;

  bool inName(String name) {
    final plain = plainTitle(name);
    return _form.hasMatch(plain) || _any.hasMatch(plain);
  }

  // das erste Mittel, so wie es im Text steht; harmless hat Mika schon durchgewinkt
  String? inText(String text, {Set<String> harmless = const {}}) {
    final passed = harmless.map(plainTitle).toSet();
    final plain = plainTitle(text);
    for (final m in _text.allMatches(plain)) {
      final whole =
          '${_before.stringMatch(plain.substring(0, m.start))}${m[0]}${_after.matchAsPrefix(plain, m.end)![0]}';
      if (passed.contains(whole)) continue;
      final words = [for (final w in RegExp(r'\p{L}[\p{L}\d]*', unicode: true).allMatches(text)) w[0]!];
      return words.where((w) => plainTitle(w) == whole).firstOrNull ?? whole;
    }
    return null;
  }
}

// was am Treffer noch hängt, „Baldrian“ ist nicht „Baldriantee“
final _before = RegExp(r'[\p{L}\d]*$', unicode: true);
final _after = RegExp(r'[\p{L}\d]*', unicode: true);

// „ben-u-ron“, „ben u ron“ und „Benuron“ sind dasselbe, „B12“ und „B 12“ auch
String _loose(String name) {
  final parts = [for (final w in RegExp(r'\p{L}+|\d+', unicode: true).allMatches(name)) w[0]!];
  final body = parts.join(r'[\s\-\u2010-\u2013]*');
  // lange Namen auch als „Paracetamolpackung“ und „Kinderibuprofen“
  if (parts.length == 1 && name.length >= 8) return '\\p{L}*$body';
  return RegExp(r'\d$').hasMatch(name) ? '$body(?![\\p{L}\\d])' : '$body$_tail(?![\\p{L}\\d])';
}

// „Ibu600“, „Aspirins“ und „Insulinspritze“
const _tail =
    r'(?:s?(?:ampulle|creme|dosis|gel|kapsel|packung|pen|pflaster|pille|saft|salbe|schachtel|spray|spritze|tablette|'
    r'tropfen|zaepfchen)\p{L}*|s|\d[\p{L}\d]*)?';

extension MedicalWords on AppDb {
  Future<MedicalCheck> medicalWords() async => medicalCheck(await loadKnownMeds(), await ownMedNames());

  Future<DrugWords> drugWords() async => DrugWords(await loadKnownMeds(), await ownMedNames());

  Future<List<String>> ownMedNames() async => [
    for (final m in await select(meds).get()) m.name,
    ...await hiddenCabinet(),
  ];
}
