import 'packs/animals.dart';
import 'packs/oceans.dart';
import 'packs/space.dart';

typedef PackSource = ({String title, String url});

typedef PackMorsel = ({String title, String short, String body, List<PackSource> sources});

typedef LearnPack = ({String id, String name, String line, List<PackMorsel> morsels});

// woher jede Aussage stammt, steht in assets/learn/HERKUNFT.md
const learnPacks = [
  (id: 'weltraum', name: 'Weltraum', line: 'Sterne, Planeten und alles dazwischen', morsels: space),
  (id: 'tiere', name: 'Tiere', line: 'Was manche Tiere können', morsels: animals),
  (id: 'ozeane', name: 'Ozeane', line: 'Tiefe, Salz, Ebbe und Flut', morsels: oceans),
];
