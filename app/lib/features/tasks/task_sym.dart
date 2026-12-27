import '../../symbols.dart';

// der erste Treffer gewinnt: Sache vor Tätigkeit, nur Kaufen, Bezahlen und Anrufen stehen weit vorn
const _words = [
  (Sym.cart, 'kaufen|(wochen|gross|ein)?einkauf(en|sliste|szettel)?|einkaeufe|supermarkt|besorg(en|ung|ungen)'),
  (
    Sym.bill,
    '(arzt|zahnarzt|strom|gas|wasser|handy|telefon|internet)?rechnung(en)?|bezahlen|zahlen(?! (ueben|lernen))|ueberweisen|miete',
  ),
  (Sym.parcel, 'pakete?|paeckchen|packstation|retouren?'),
  (Sym.therapy, '(psycho|verhaltens|gruppen|trauma)?therapie(stunde|sitzung|gruppe|termin)?'),
  (
    Sym.doctor,
    '((haus|zahn|haut|augen|frauen|fach|tier)?(arzt|aerztin)|psychiater(in)?|psychologe|psychologin|'
        '(psycho|physio|ergo)?(therapie|therapeut(in)?))'
        '(termin|besuch|praxis)?|aerzte|praxis|impfung|impftermin|zahnreinigung|blutabnahme|krankenhaus|'
        'rezepte? (abholen|holen|bestellen|einloesen)',
  ),
  (Sym.phone, 'anruf(en?)?|telefonieren|telefonat|zurueckrufen|rueckruf'),
  (Sym.pill, 'medikament(e|en|enbox)?|medis|tabletten?|tablettenbox|pillen?|vitamine?|apotheke'),
  (Sym.toothbrush, 'zahn|zaehne|zaehneputzen|zahnbuerste|zahnseide|zahnpflege'),
  (Sym.razor, 'rasier(en|t|er)|bart'),
  (Sym.comb, 'haare?|haarewaschen|haarwaesche|kaemmen|friseur(termin)?|frisoer(termin)?'),
  (
    Sym.bin,
    '((bio|rest|papier|plastik|sperr)?muell|abfall|kompost)(eimer|beutel|tueten?|tonnen?|abfuhr|trennung)?|'
        '(bio|papier)?tonnen?|altpapier|altglas|gelbe[rn]? sack',
  ),
  (Sym.plant, '(zimmer|balkon|topf)?pflanzen?|blumen?|giessen|umtopfen|garten|unkraut'),
  (Sym.cat, 'katzen?|katzen(klo|toilette|streu|futter)'),
  (
    Sym.shoe,
    '^((kurz|mal|einmal|[0-9]+ min(uten)?) )*raus\$|raus (gehen|an die|in (die|den))|rausgehen|nach draussen|frische luft|(abend|morgen)?spaziergang|spazieren(gehen)?|'
        'gassi|schuhe?|joggen|(?<!zum )laufen(?! lassen)|wandern',
  ),
  (Sym.bowl, '(wasser|futter|fress|hunde|katzen)?napf|(?<!teig )fuettern|tierfutter|hundefutter|(haus)?tiere?|hunde?'),
  (Sym.letter, 'post|briefe?|briefkasten|postkarten?|mails?|emails?'),
  (Sym.book, 'lesen|vorlesen|lernen|buch|buecher|buecherei|hausaufgaben|vokabeln'),
  (Sym.fridge, '(kuehl|gefrier)schrank|gefrierfach|gefriertruhe'),
  (Sym.window, '(durch|stoss)?lueften|fenster(putzen)?'),
  (Sym.vacuum, '(staub|durch)?saugen|staubsauger|saugroboter'),
  (Sym.dishes, '(ab)?spuelen|abwasch(en)?|geschirr(spueler)?|spuelmaschine'),
  (Sym.toilet, '(?<!(nach|in|heisses|warmes) )bad(?! (nehmen|einlassen))|badezimmer|badputz|klo|toiletten?|wc'),
  (
    Sym.shower,
    'duschen?|baden|badewanne|bad (nehmen|einlassen)|(heisses|warmes) bad|(haende|gesicht|fuesse|mich|sich) waschen',
  ),
  (Sym.bed, 'bett(en)?|bett(waesche|zeug|laken|decken?|bezug|bezuege)|schlafen(gehen)?'),
  (
    Sym.washer,
    '(bunt|koch|fein)?waesche|waesche(korb|staender)|waschmaschine|waschsalon|trockner|buegeln|'
        '((hand|bade|geschirr)tuecher|vorhaenge|gardinen|kleidung|klamotten|sachen|jacken?|hosen?|pullover|socken|'
        'decken?|kissen|teppich)( .*)? waschen',
  ),
  (Sym.pot, '(vor)?kochen|backen|kuchen'),
  (Sym.cutlery, 'essen|(mittag|abend)essen|abendbrot|fruehstueck(en)?|mahlzeit|snack'),
  (Sym.glass, 'trinken|wasser|wasserflasche'),
  (
    Sym.dumbbell,
    'sport|^(training|trainieren)\$|(zum|ins) training|(kraft|lauf)training|fitness(studio)?|workout|gym|liegestuetze?|schwimmen',
  ),
  (Sym.broom, '(auf|weg)raeumen|ausmisten|fegen|kehren|ordnung'),
  (
    Sym.spray,
    '(auto|fahrrad|rad)( .*)? waschen|(staub|feucht)?wischen|(?<!(nase|obst|gemuese|salat|pilze) )putzen|(haus)?putz|backofen|herd|saubermachen|sauber machen|reinigen|schrubben',
  ),
  (Sym.form, 'antrag|antraege|formulare?|steuer(erklaerung)?|unterlagen|papierkram'),
  (Sym.appt, 'termine?'),
];

final _rules = [
  // nur ganze Wörter, \b kennt bloß ASCII
  for (final (sym, words) in _words) (sym, RegExp('(?<!\\p{L})(?:$words)(?!\\p{L})', unicode: true)),
];

// „nicht vergessen“ gehört zur Aufgabe
final _avoid = RegExp(r'(?<!\p{L})(kein\p{L}*|weniger|ohne|nicht(?! vergessen))(?!\p{L})', unicode: true);

String plainTitle(String title) => title
    .trim()
    .toLowerCase()
    .replaceAll(RegExp('ä|a\u0308'), 'ae')
    .replaceAll(RegExp('ö|o\u0308'), 'oe')
    .replaceAll(RegExp('ü|u\u0308'), 'ue')
    .replaceAll('ß', 'ss');

// ohne eigenes Symbol oder von Einkauf, Rechnung und „kein“ verdeckt; auch mitten im Wort, lieber zu viel als zu wenig
final _medicalStems = RegExp(
  r'(?<!schw)arzt|aerzt|praxis|klinik|therap|psychiat|psycholog|apothek|(?<!spuel|maschinen)tablette|'
  r'medikament|rezept(?!ion)|'
  r'(?<!sch)impf|krank(meld|schreib|enkasse|enhaus|enversicher)|'
  r'(?<!\p{L})(ueberweisung|attest|blutbild|blutwerte|roentgen|mrt|dr)(?!\p{L})',
  unicode: true,
);

const _medicalSyms = {Sym.pill, Sym.doctor, Sym.therapy};

// Medikamente, Arzt und Therapie, die nichts im Monatsheft verloren haben
bool medical(String title) {
  final plain = plainTitle(title);
  return _medicalStems.hasMatch(plain) || _rules.any((r) => _medicalSyms.contains(r.$1) && r.$2.hasMatch(plain));
}

// null heißt: das Symbol des Bereichs bleibt
Sym? taskSym(String title) {
  final plain = plainTitle(title);
  if (_avoid.hasMatch(plain)) return null;
  for (final (sym, words) in _rules) {
    if (words.hasMatch(plain)) return sym;
  }
  return null;
}
