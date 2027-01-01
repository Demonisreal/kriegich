import '../../sync/copy.dart' show Gaps;
import '../../sync/link.dart';
import '../../sync/store.dart';
import '../../sync/tables.dart';
import '../food/kcal.dart' show thousands;
import '../tasks/labels.dart' show clock, daysFrom;
import '../today/today.dart' show dayAndMonth;

const unreachable = 'Gerade kein Netz, oder dein Server ist nicht zu erreichen.';
const notIncluded = 'Nicht dabei sind Fotos, Gesundheitsakte, Hausapotheke, Wege und Wecker.';
const elsewhere = 'Kriegich läuft jetzt auf einem anderen Handy.';
const updateFirst = 'Bitte aktualisiere Kriegich zuerst.';
const keyNow = 'Der Schlüssel ist gerade nicht lesbar.';

const partNames = {
  SyncPart.settings: 'Einstellungen',
  SyncPart.everyday: 'Aufgaben und Alltag',
  SyncPart.health: 'Medikamente und Therapie',
  SyncPart.food: 'Essen und Einkauf',
  SyncPart.belongings: 'Geld, Dinge und Unterwegs',
};

String entries(int n) => n == 1 ? '1 Eintrag' : '${thousands(n)} Einträge';

String unsaved(int n) => switch (n) {
  1 => '1 Änderung ist noch nicht gesichert.',
  _ => '${thousands(n)} Änderungen sind noch nicht gesichert.',
};

String _dayOf(DateTime at) => at.toIso8601String().substring(0, 10);

// „heute, 14:32“ oder „3. März, 14:32“
String moment(DateTime at, DateTime now) {
  final time = clock(at.hour * 60 + at.minute);
  final day = _dayOf(at);
  return switch (daysFrom(day, _dayOf(now))) {
    0 => 'heute, $time',
    1 => 'gestern, $time',
    _ => '${dayAndMonth(day)}${at.year == now.year ? '' : ' ${at.year}'}, $time',
  };
}

// aufgerundet, sonst käme er ein paar Sekunden zu früh
String minuteFrom(DateTime at) {
  final next = at.add(const Duration(seconds: 59));
  return clock(next.hour * 60 + next.minute);
}

String faultLine(LinkRefused refused, DateTime now) => switch (refused.fault) {
  LinkFault.offline => '$unreachable Versuch es gleich noch mal.',
  LinkFault.untrusted =>
    'Keine sichere Verbindung zu deinem Server. Prüf, ob Datum und Uhrzeit auf deinem Handy stimmen.',
  LinkFault.server => 'Dein Server antwortet gerade nicht richtig. Versuch es später noch mal.',
  LinkFault.badLogin => 'E-Mail, Passwort oder Code stimmen nicht. Jeder Code geht nur einmal, nimm den nächsten.',
  LinkFault.tooMany => switch (refused.retryAfter) {
    null => 'Zu viele Versuche. Warte eine Viertelstunde und versuch es dann noch mal.',
    final wait => 'Zu viele Versuche. Ab ${minuteFrom(now.add(wait))} Uhr geht es wieder.',
  },
  LinkFault.signInAgain => 'Auf deinem Server hat sich inzwischen etwas geändert. Melde dich noch mal an.',
  LinkFault.typo => 'Da stimmt etwas nicht. Prüf die Gruppen noch mal.',
  LinkFault.wrongKey =>
    'Der Schlüssel ist richtig getippt, gehört aber nicht zu diesen Einträgen. Hast du noch einen anderen?',
  LinkFault.passkeysFull => 'Zu deinem Konto gibt es schon fünf Passkeys. Mehr gehen nicht.',
  LinkFault.keyUnreadable => '$keyNow Starte dein Handy neu und versuch es dann noch mal.',
  LinkFault.newer => '$updateFirst Auf deinem Server liegen Einträge aus einer neueren Version.',
  LinkFault.broken =>
    refused.count == 1
        ? 'Ein Datensatz auf dem Server lässt sich nicht öffnen: ${_perPart(refused.broken)}. '
              'Ohne ihn geht es weiter, er bleibt dort liegen.'
        : '${thousands(refused.count)} Datensätze auf dem Server lassen sich nicht öffnen: '
              '${_perPart(refused.broken)}. Ohne sie geht es weiter, sie bleiben dort liegen.',
  LinkFault.allBroken =>
    'Auf dem Server lässt sich kein einziger Datensatz öffnen. Hast du noch ein Handy mit '
        'deinen Einträgen, melde dich dort neu an und nimm den Stand von dort.',
  LinkFault.noSpace => 'Zu wenig Platz auf dem Handy. Mach etwas frei und versuch es noch mal.',
  LinkFault.wakeSoon => 'In der nächsten Stunde klingelt dein Wecker. Danach geht es.',
  LinkFault.paused => 'Kriegich war zwischendurch im Hintergrund. Versuch es noch mal und lass es dabei offen.',
  LinkFault.busy => 'Der letzte Versuch läuft noch. Warte kurz und versuch es noch mal.',
  LinkFault.failed => 'Das hat nicht geklappt. Versuch es noch mal.',
};

String withoutThem(int n) => n == 1 ? 'Ohne diesen Datensatz holen' : 'Ohne diese ${thousands(n)} Datensätze holen';

String stepLine(LinkProgress? now) => switch (now) {
  (step: LinkStep.reading, :final rows) when rows > 0 =>
    'Dein Server wird gelesen … ${rows == 1 ? '1 Datensatz' : '${thousands(rows)} Datensätze'} bisher.',
  (step: LinkStep.reading, rows: _) => 'Dein Server wird gelesen …',
  (step: LinkStep.copying, rows: _) => 'Die Einträge werden geprüft …',
  (step: LinkStep.sending, rows: _) => 'Deine Einträge werden gesichert …',
  (step: LinkStep.switching, rows: _) => 'Die Einträge werden übernommen …',
  (step: LinkStep.claiming, rows: _) => 'Dieses Handy wird angemeldet …',
  (step: LinkStep.signingIn, rows: _) || null => 'Einen Moment …',
};

String brokenThere(int n) =>
    n == 1 ? '1 Datensatz dort lässt sich nicht öffnen.' : '${thousands(n)} Datensätze dort lassen sich nicht öffnen.';

// was das andere Handy noch nicht geschickt hatte; null: es fehlt nichts
String? missingLine(int? unsent) => switch (unsent) {
  0 => null,
  null => 'Vielleicht ist dort nicht alles angekommen. Das andere Handy hat nicht gemeldet, ob es fertig war.',
  1 => 'Eine Änderung vom anderen Handy fehlt dort noch.',
  final n => '${thousands(n)} Änderungen vom anderen Handy fehlen dort noch.',
};

List<String> gapLines(Gaps gaps) => [
  if (_sum(gaps.left) case final n when n > 0)
    n == 1
        ? 'Ein Eintrag passt nicht hinein oder lässt sich nicht lesen: ${_perPart(gaps.left)}.'
        : '${entries(n)} passen nicht hinein oder lassen sich nicht lesen: ${_perPart(gaps.left)}.',
  if (_sum(gaps.cleared) case final n when n > 0)
    n == 1
        ? 'Bei einem Eintrag fehlt eine Verknüpfung, er selbst kommt mit: ${_perPart(gaps.cleared)}.'
        : 'Bei ${thousands(n)} Einträgen fehlt eine Verknüpfung, sie selbst kommen mit: ${_perPart(gaps.cleared)}.',
  if (_sum(gaps.broken) case final n when n > 0)
    n == 1
        ? 'Ein Datensatz lässt sich nicht öffnen: ${_perPart(gaps.broken)}.'
        : '${thousands(n)} Datensätze lassen sich nicht öffnen: ${_perPart(gaps.broken)}.',
  ?missingLine(gaps.unsent),
];

int _sum(Map<String, int> perTable) => perTable.values.fold(0, (sum, n) => sum + n);

final _partOf = {for (final t in syncTables) t.name: t.part};

// Mika kennt die Bereiche, nicht die Tabellen
String _perPart(Map<String, int> perTable) {
  final counts = <SyncPart, int>{};
  for (final MapEntry(key: table, value: n) in perTable.entries) {
    final part = _partOf[table]!;
    counts[part] = (counts[part] ?? 0) + n;
  }
  if (counts.length == 1) return partNames[counts.keys.single]!;
  return [
    for (final part in SyncPart.values)
      if (counts[part] case final n?) '${partNames[part]}\u00a0(${thousands(n)})',
  ].join(', ');
}

// „heute: 3 · 7. Dezember: 1“
String perDay(Iterable<Waiting> open, String today) {
  final counts = <String?, int>{};
  for (final (part: _, :day, stuck: _, :count) in open) {
    counts[day] = (counts[day] ?? 0) + count;
  }
  return [
    for (final MapEntry(key: day, value: n) in counts.entries)
      '${switch (day) {
        null => 'ohne Tag',
        final day when day == today => 'heute',
        final day when daysFrom(day, today) == 1 => 'gestern',
        final day => dayAndMonth(day),
      }}: ${thousands(n)}',
  ].join(' · ');
}
