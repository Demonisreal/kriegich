import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/frb_generated.dart';

void main() {
  // Workspace-Target, vorher `cargo build -p app_bridge` im Repo-Root
  setUpAll(() async {
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  test('todayLocal liefert ein Datum', () {
    expect(todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240), matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
  });

  test('nächste Tagesgrenze liegt höchstens einen Tag entfernt', () {
    final ms = millisUntilNextDay(timeZone: 'Europe/Berlin', dayStartMin: 240).toInt();
    expect(ms, inInclusiveRange(1, 25 * 3600 * 1000));
  });

  test('unbekannte Zeitzone wird gemeldet', () {
    expect(() => todayLocal(timeZone: 'Mars/Olymp', dayStartMin: 240), throwsA(contains('unbekannte Zeitzone')));
  });

  test('Tagesgrenze über 23:59 wird abgelehnt', () {
    expect(() => todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 1440), throwsA(contains('Tagesgrenze')));
  });
}
