import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:where_is_my_space/core/scan_model.dart';
import 'package:where_is_my_space/features/growth/growth_reader.dart';
import 'package:where_is_my_space/features/review/review_reader.dart';
import 'package:where_is_my_space/storage/index_catalog.dart';
import 'package:where_is_my_space/storage/scan_index.dart';

void main() {
  late Directory fixture;
  late IndexCatalog catalog;

  setUp(() {
    fixture = Directory.systemTemp.createTempSync('wims_history_');
    catalog = IndexCatalog(fixture.path);
    addTearDown(() => fixture.deleteSync(recursive: true));
  });

  IndexedSnapshot archive(
    String scope,
    int day,
    void Function(ScanIndex index) populate, {
    ScanStatus status = ScanStatus.completed,
  }) {
    final filename = catalog.newFilename();
    final index = ScanIndex.create(filename, scope);
    try {
      index.begin();
      populate(index);
      index.saveMetadata(
        jsonEncode({
          'volume': 'volume-m3',
          'status': status.name,
          'supported': true,
          'measured': 1,
          'eligible': 1,
        }),
      );
    } finally {
      index.close();
    }
    return IndexedSnapshot(
      filename,
      scope,
      DateTime(2025, 1, day),
      volumeIdentity: 'volume-m3',
      profile: 'windows|[]',
      allocation: true,
      status: status,
      indexBytes: snapshotBytes(filename),
    );
  }

  test('mantiene la baseline M2 dopo la migrazione del catalogo', () async {
    final old = archive(r'C:\Progetto', 1, (index) {
      index.addFile(
        1,
        0,
        r'C:\Progetto',
        'prima.txt',
        10,
        null,
        null,
        null,
        null,
      );
      index.adjust(0, logical: 10);
    });
    final legacyArchive = sqlite3.open(old.filename);
    legacyArchive.execute('ALTER TABLE nodes DROP COLUMN missing_data');
    legacyArchive.close();

    final legacyCatalog = sqlite3.open(p.join(fixture.path, 'catalog.sqlite'));
    legacyCatalog.execute(
      'CREATE TABLE latest(id INTEGER PRIMARY KEY, filename TEXT, scope TEXT, finished INTEGER)',
    );
    legacyCatalog.execute('INSERT INTO latest VALUES (1,?,?,?)', [
      p.basename(old.filename),
      old.scope,
      old.finishedAt.millisecondsSinceEpoch,
    ]);
    legacyCatalog.close();
    expect(catalog.latest()?.filename, old.filename);

    final newer = archive(r'Z:\Progetto', 2, (index) {
      index.addFile(
        1,
        0,
        r'Z:\Progetto',
        'prima.txt',
        15,
        null,
        null,
        null,
        null,
      );
      index.adjust(0, logical: 15);
    });
    catalog.promote(newer);
    final [latest, legacy] = catalog.history();
    expect(legacy.key, latest.key);
    expect(legacy.onDrive(newer.scope.substring(0, 3)), newer.scope);
    final result = await loadGrowth(
      legacy,
      latest,
      GrowthBranch.root,
      ScanMetric.logical,
      0,
    );
    expect(result.rows.single.delta, 5);
  });

  test('una lacuna nel ramo non produce rimozioni', () async {
    const scope = r'C:\Progetto';
    final old = archive(scope, 1, (index) {
      index.addDirectory(1, 0, 'Dati', null, null);
      index.addFile(
        2,
        1,
        r'C:\Progetto\Dati',
        'originale.txt',
        10,
        null,
        null,
        null,
        null,
      );
      index.adjust(1, logical: 10);
    });
    final newer = archive(scope, 2, (index) {
      index.addDirectory(1, 0, 'Dati', null, null);
      index.markIssue(1, IssueKind.denied);
    }, status: ScanStatus.incomplete);
    final result = await loadGrowth(
      old,
      newer,
      GrowthBranch.root,
      ScanMetric.logical,
      0,
    );
    expect(result.delta, isNull);
    expect(result.rows.single.kind, GrowthKind.missing);
    final branch = await loadGrowth(
      old,
      newer,
      result.rows.single.branch,
      ScanMetric.logical,
      0,
    );
    expect(branch.rows.single.kind, GrowthKind.missing);
    expect(branch.rows.single.before, 10);
    expect(branch.rows.single.after, isNull);
  });

  test('riconosce una rinomina solo con identità univoca', () async {
    const scope = r'C:\Progetto';
    final identity = Uint8List(16)..[0] = 1;
    final linked = Uint8List(16)..[0] = 2;
    IndexedSnapshot scan(int day, String name, String alias) => archive(
      scope,
      day,
      (index) {
        index.addFile(1, 0, scope, name, 10, 4096, null, null, identity);
        index.addFile(2, 0, scope, alias, 10, 4096, null, null, linked);
        index.addFile(3, 0, scope, 'fixed.link', 10, 4096, null, null, linked);
        index.adjust(0, logical: 30);
      },
    );
    final result = await loadGrowth(
      scan(1, 'before.txt', 'old.link'),
      scan(2, 'after.txt', 'new.link'),
      GrowthBranch.root,
      ScanMetric.logical,
      0,
    );
    final rows = {for (final row in result.rows) row.name: row.kind};
    expect(rows, {
      'after.txt': GrowthKind.renamed,
      'old.link': GrowthKind.removed,
      'new.link': GrowthKind.added,
    });
  });

  test('presenta la cache gestita separatamente dai pesi AI', () async {
    const scope = r'C:\Users\Fixture';
    final snapshot = archive(scope, 1, (index) {
      index.addDirectory(1, 0, '.cache', null, null);
      index.addDirectory(2, 1, 'huggingface', null, null);
      index.addDirectory(3, 2, 'hub', null, null);
      index.addDirectory(4, 3, 'blobs', null, null);
      index.addFile(
        5,
        4,
        r'C:\Users\Fixture\.cache\huggingface\hub\blobs',
        'shared.safetensors',
        2000,
        null,
        null,
        null,
        null,
      );
      index.adjust(4, logical: 2000);
      index.addFile(6, 0, scope, 'proprio.gguf', 3000, null, null, null, null);
      index.adjust(0, logical: 3000);
    });
    final results = await loadReview(
      snapshot,
      scope,
      [],
      const ReviewFilters(),
      0,
    );
    expect(results.items.map((item) => item.kind), [
      ReviewKind.model,
      ReviewKind.cache,
    ]);
    expect(results.items.last.project, 'Hugging Face');
    expect(results.items.last.bytes, 2000);
    expect(results.items.last.relative, r'.cache\huggingface\hub');
  });
}
