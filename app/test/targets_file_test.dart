import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/wake/ring_main.dart';

// targets.json aus Fassung 1: nach einem Update klingelt der Wecker mit dieser Datei, bevor die App einmal offen war
void main() {
  final file = File('test/assets/wake/targets-v1.json');
  const machine = '0197a1c0-0000-7000-8000-000000000001';
  const brush = '0197a1c0-0000-7000-8000-000000000002';
  const lockedMs = 1798005600000;

  test('Name, Schwelle und Embeddings kommen an', () async {
    final target = (await readTarget(file, machine, 'mnv2-1', lockedMs + 86400000))!;
    expect(target.name, 'Kaffeemaschine');
    expect(target.threshold, 0.71);
    expect(target.refs, [
      [0.5, -0.25, 1],
      [0, 0.125, -1],
      [1, 1, 0.75],
    ]);
  });

  test('ohne Vorschaubilder in der Datei klingelt es ohne Foto, sonst wie immer', () async {
    expect((await readTarget(file, machine, 'mnv2-1', lockedMs))!.photos, isEmpty);
  });

  test('eine Schwelle ohne Nachkommastellen ist auch eine', () async {
    expect((await readTarget(file, brush, 'mnv2-1', lockedMs))!.threshold, 1.0);
  });

  test('der gesperrte Termin nimmt die Fassung mit until, auch ein paar Sekunden später', () async {
    final target = (await readTarget(file, machine, 'mnv2-1', lockedMs + 4000))!;
    expect(target.name, 'Kaffeemaschine alt');
    expect(target.refs.single, [-0.5, 0.25, 1]);
  });

  test('fehlt der Gegenstand, klingelt es mit einem, den es gibt', () async {
    expect((await readTarget(file, 'weg', 'mnv2-1', lockedMs))!.name, 'Kaffeemaschine');
  });

  test('fremdes Modell oder keine Datei: kein Foto', () async {
    expect(await readTarget(file, machine, 'mnv3-1', lockedMs), isNull);
    expect(await readTarget(File('gibt-es-nicht.json'), machine, 'mnv2-1', lockedMs), isNull);
  });
}
