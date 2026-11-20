import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:where_is_my_space/core/scan_model.dart';
import 'package:where_is_my_space/storage/scan_index.dart';

void main() {
  test(
    'ordina l’intera cartella e trova la pagina della voce nella treemap',
    () {
      final index = ScanIndex.create(null, r'C:\Fixture');
      addTearDown(index.close);
      for (var i = 0; i <= 104; i++) {
        index.addFile(
          i + 1,
          0,
          r'C:\Fixture',
          'file-${i.toString().padLeft(3, '0')}',
          i,
          104 - i,
          i == 0 ? null : i,
          null,
          Uint8List(16)..[0] = i + 1,
        );
      }
      final folder = index.breadcrumbs(0, ScanMetric.logical).single;
      const byName = (column: ScanSortColumn.name, ascending: true);
      final second = index.page(
        folder,
        scanPageSize,
        scanPageSize,
        sort: byName,
      );
      expect(second.map((entry) => entry.id), [101, 102, 103, 104, 105]);
      final largest = index.page(folder, 0, 1).single;
      expect(largest.id, 105);
      expect(index.ranks(folder, byName, [largest]), {105: 104});

      for (final ascending in [true, false]) {
        final byDate = (column: ScanSortColumn.modified, ascending: ascending);
        final dated = index.page(folder, 0, 105, sort: byDate);
        expect(dated.first.id, ascending ? 2 : 105);
        expect(dated.last.modifiedMillis, isNull);
      }
      final allocated = index.breadcrumbs(0, ScanMetric.allocated).single;
      const byRatio = (column: ScanSortColumn.ratio, ascending: false);
      expect(index.page(allocated, 0, 1, sort: byRatio).single.id, 1);
    },
  );

  test('indicizza e somma due sottocartelle con un file oltre 4 GiB', () {
    final index = ScanIndex.create(null, r'C:\Fixture');
    addTearDown(index.close);
    const large = 5 * 1024 * 1024 * 1024;
    index.begin();
    index.addDirectory(1, 0, 'Build', null, null);
    index.addDirectory(2, 0, 'Asset', null, null);
    index.addFile(
      3,
      1,
      r'C:\Fixture\Build',
      'test.bin',
      large,
      null,
      null,
      null,
      null,
    );
    index.addFile(
      4,
      2,
      r'C:\Fixture\Asset',
      'readme.txt',
      171,
      null,
      null,
      null,
      null,
    );
    index.adjust(1, logical: large);
    index.adjust(2, logical: 171);
    index.commit();
    final root = index.breadcrumbs(0, ScanMetric.logical).single;
    expect(root.bytes, large + 171);
    expect(index.page(root, 0, 100).map((node) => node.bytes), [large, 171]);
  });
}
