import '../../work/work.dart';
import '../proof/labels.dart' show minutesWord, untilText;
import '../tasks/labels.dart' show clock;

const roundHeading = 'Aufräumen';
const roundWord = 'Runde starten';
const roundRuns = 'Gerade läuft schon eine Aufräum-Runde.';
const roundOver = 'Deine Runde ist vorbei.';

String _at(DateTime at) => clock(at.hour * 60 + at.minute);

String leadText(int min) => min == 0 ? 'gleich' : 'in ${minutesWord(min)}';

String ringsAt(DateTime at) => 'Um ${_at(at)} klingelt es.';

bool roundClosing(LiveRound round) => round.ringing && round.endAt != null && !round.dueAt.isBefore(round.endAt!);

// unter der Aufgabe, für die sie läuft
String roundMeta(LiveRound round) => switch (round.endAt) {
  null => '$roundHeading ab ${_at(round.startAt)}',
  final end => '$roundHeading ${untilText(end)}',
};

String roundText(LiveRound round, DateTime now) {
  if (roundClosing(round)) return 'Die Zeit ist um.';
  if (round.endAt case final end?) {
    if (round.ringing) return 'Zeit für ein Foto.';
    // im letzten Stück klingelt es erst wieder zum Schluss
    return round.dueAt.isBefore(end)
        ? '${roundMeta(round)}, nächstes Foto um\u00a0${_at(round.dueAt)}.'
        : '${roundMeta(round)}.';
  }
  if (round.ringing) return 'Zeit zum Aufräumen.';
  return round.startAt.isAfter(now) ? '${roundMeta(round)}.' : 'Mach ein Foto, wie es jetzt aussieht.';
}

String donePraise(DoneRound done) =>
    done.full ? '${minutesWord(done.minutes)} geschafft.' : 'Du hast angefangen. Das zählt.';
