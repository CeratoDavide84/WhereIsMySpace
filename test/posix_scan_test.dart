import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:where_is_my_space/core/scan_model.dart';
import 'package:where_is_my_space/core/scanner.dart';
import 'package:where_is_my_space/features/growth/growth_reader.dart';
import 'package:where_is_my_space/storage/index_catalog.dart';
import 'package:where_is_my_space/storage/scan_index.dart';

void main() {
  test(
    'scansiona una cartella POSIX, conserva lo storico e salta i link',
    () async {
      final fixture = Directory.systemTemp.createTempSync('wims_posix_');
      addTearDown(() => fixture.deleteSync(recursive: true));
      final scope = Directory(p.join(fixture.path, 'Progetto #1'))
        ..createSync();
      final folder = Directory(p.join(scope.path, 'Dati'))..createSync();
      final file = File(p.join(folder.path, r'file\locale.bin'))
        ..writeAsStringSync('123');
      Link(p.join(scope.path, 'ciclo')).createSync(scope.path);
      final catalog = IndexCatalog(p.join(scope.path, 'indice'));

      Future<ScanView> scan(int id) async {
        final session = ScanSession(
          id: id,
          path: scope.path,
          indexDirectory: catalog.directory,
        );
        try {
          return await session.views.firstWhere(
            (view) => view.status != ScanStatus.running,
          );
        } finally {
          session.dispose();
          await session.done;
        }
      }

      final before = await scan(1);
      expect(before.status, ScanStatus.incomplete, reason: before.error);
      expect(before.canUseAllocation, isFalse);
      expect(before.breadcrumbs.last.logicalBytes, 3);
      expect(before.issueCounts, {
        IssueKind.link: 1,
        IssueKind.indexExcluded: 1,
      });
      expect(
        before.entries.singleWhere((entry) => entry.name == 'Dati').path,
        folder.path,
      );
      file.writeAsStringSync('12345678');
      final after = await scan(2);
      expect(after.breadcrumbs.last.logicalBytes, 8);
      final [newer, older] = catalog.history();
      final index = ScanIndex.open(newer.filename);
      try {
        final children = index.page(
          after.entries.singleWhere((e) => e.name == 'Dati'),
          0,
          10,
        );
        expect(children.single.path, file.path);
      } finally {
        index.close();
      }
      final growth = await loadGrowth(
        older,
        newer,
        GrowthBranch.root,
        ScanMetric.logical,
        0,
      );
      expect(growth.delta, 5);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );
}
