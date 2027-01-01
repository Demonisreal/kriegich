const headPhotos = 48;
const coverPhotos = 4;

const headPages = [
  'aufgaben',
  'wecker',
  'medikamente',
  'boegen',
  'therapie',
  'verlauf',
  'termine',
  'aktivitaeten',
  'haushalt',
  'essen',
  'schlaf',
  'geld',
  'losgehen',
  'geschenke',
  'ideen',
  'kleiderschrank',
  'pflanzen',
  'gesundheitsakte',
  'vorrat',
  'wege',
  'woche',
  'besuch',
  'wegfahren',
  'bad',
  'neues',
  'monat',
  'abend',
  'filmregal',
  'sparen',
  'auto',
  'bergtour',
  'ausflug',
  'bewegung',
  'zimmer',
  'vorkochen',
  'fragen',
  'preise',
  'licht',
  'wand',
  'kuehlschrank',
  'zuzweit',
  'hausapotheke',
  'energie',
  'himmel',
];

// UTC, sonst fehlt am Tag der Zeitumstellung eine Stunde und damit ein Tag
int photoTurn(DateTime day) => DateTime.utc(day.year, day.month, day.day).difference(DateTime.utc(2026)).inDays;

// jede Seite wandert täglich ein Foto weiter, am selben Tag zeigen nie zwei dasselbe
String headPhoto(String page, DateTime day) {
  final n = (photoTurn(day) + headPages.indexOf(page) * (headPhotos ~/ headPages.length)) % headPhotos + 1;
  return 'assets/heads/${'$n'.padLeft(2, '0')}.webp';
}
