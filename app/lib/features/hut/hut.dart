import '../../src/rust/api/hut.dart';
import '../../symbols.dart';

enum HutPart {
  lantern('lantern', Sym.lantern, 'Laterne', 'Die', 'hängt'),
  bench('bench', Sym.bench, 'Bank', 'Die', 'steht'),
  woodpile('woodpile', Sym.logs, 'Holzstapel', 'Der', 'steht'),
  stove('stove', Sym.stove, 'Ofen', 'Der', 'steht'),
  shutters('shutters', Sym.window, 'Fensterläden', 'Die', 'hängen', many: true),
  flowerBox('flower_box', Sym.plant, 'Blumenkasten', 'Der', 'hängt');

  const HutPart(this.id, this.sym, this.label, this.article, this.verb, {this.many = false});

  final String id;
  final Sym sym;
  final String label;
  final String article;
  final String verb;
  final bool many;

  String get named => '$article $label';
  String get there => '$label $verb';
  String get buildNow => 'Jetzt ${article == 'Der' ? 'den' : 'die'} $label bauen';

  static HutPart? of(String id) => values.where((p) => p.id == id).firstOrNull;
}

extension StageWords on HutStage {
  String get words => switch (this) {
    HutStage.started => 'angefangen',
    HutStage.half => 'etwa zur Hälfte fertig',
    HutStage.almost => 'fast fertig',
  };
}

extension SeasonName on HutSeason {
  String get label => switch (this) {
    HutSeason.spring => 'Frühling',
    HutSeason.summer => 'Sommer',
    HutSeason.autumn => 'Herbst',
    HutSeason.winter => 'Winter',
  };
}

class HutStand {
  const HutStand({
    this.done = const [],
    this.building,
    this.whole = false,
    this.begun = const {},
    this.next = const [],
    this.name,
  });

  HutStand.of(Hut hut, {this.name})
    : done = [
        for (final d in hut.done)
          if (HutPart.of(d.goal) case final part?) (part, DateTime.parse(d.on_)),
      ],
      building = switch (hut.building) {
        null => null,
        final id => HutPart.of(id),
      },
      whole = hut.building == null,
      begun = {for (final b in hut.begun) ?HutPart.of(b.part_): b.stage},
      next = [for (final id in hut.next) ?HutPart.of(id)];

  final List<(HutPart, DateTime)> done;
  final HutPart? building;
  final bool whole;
  final Map<HutPart, HutStage> begun;
  final List<HutPart> next;
  final String? name;

  Set<HutPart> get parts => {for (final (part, _) in done) part};
}

const hutHeading = 'Hütte';
const hutOff = 'Aus heißt: Die Hütte ruht. Schaltest du sie wieder ein, zählt auch, was du inzwischen geschafft hast.';
const bareHut = 'Vier Wände und ein Dach';

String buildingLine(HutStand hut) => switch (hut.building) {
  null => 'Etwas Neues. Diese Fassung kann es noch nicht zeigen.',
  final part =>
    '${part.named} ${part.many ? 'sind' : 'ist'} ${switch (hut.begun[part]) {
      null => 'dran',
      final stage => stage.words,
    }}.',
};

String listed(List<String> words) => switch (words) {
  [final one] => one,
  [...final rest, final last] => '${rest.join(', ')} und $last',
  [] => '',
};

String hutSpoken(Set<HutPart> parts, HutSeason season, {required bool night}) {
  final when = 'Deine Hütte im ${season.label}${night ? ', es ist Nacht' : ''}.';
  if (parts.isEmpty) return '$when $bareHut.';
  final names = [
    for (final p in HutPart.values)
      if (parts.contains(p)) p,
  ];
  return switch (names) {
    [final one] => '$when Fertig ${one.many ? 'sind' : 'ist'} ${one.named.replaceFirst('D', 'd')}.',
    _ => '$when Fertig sind ${listed([for (final p in names) p.label])}.',
  };
}

const _sides = ['vorn', 'vorn rechts', 'rechts', 'hinten rechts', 'hinten', 'hinten links', 'links', 'vorn links'];

String hutSeen(int side) => 'Du siehst sie von ${_sides[side]}.';
