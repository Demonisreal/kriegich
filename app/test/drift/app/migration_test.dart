import 'package:drift/drift.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';

import 'generated/schema.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SchemaVerifier verifier;

  setUpAll(() {
    verifier = SchemaVerifier(GeneratedHelper());
  });

  // von make-migrations angelegt; ob Einträge bleiben, prüft migrate_test.dart
  group('jede alte Fassung auf jede neuere', () {
    const versions = GeneratedHelper.versions;
    for (final (i, fromVersion) in versions.indexed) {
      group('von $fromVersion', () {
        for (final toVersion in versions.skip(i + 1)) {
          test('auf $toVersion', () async {
            final schema = await verifier.schemaAt(fromVersion);
            final db = AppDb(schema.newConnection());
            await verifier.migrateAndValidate(db, toVersion);
            await db.close();
          });
        }
      });
    }
  });
}
