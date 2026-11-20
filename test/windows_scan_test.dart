import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:where_is_my_space/core/scan_model.dart';
import 'package:where_is_my_space/core/scanner.dart';

void main() {
  test(
    'enumera, ordina, pagina e apre i figli di una cartella reale',
    () async {
      final fixture = Directory.systemTemp.createTempSync('wims_scan_');
      addTearDown(() => fixture.deleteSync(recursive: true));

      Directory(p.join(fixture.path, 'Output')).createSync();
      File(p.join(fixture.path, 'Output', 'résultat.bin'))
          .writeAsBytesSync(List.filled(512, 0));
      for (var i = 0; i < 115; i++) {
        File(p.join(fixture.path, 'file_$i.txt')).writeAsStringSync('a');
      }

      final session = ScanSession(
        id: 42,
        path: fixture.path,
        metric: ScanMetric.logical,
      );
      addTearDown(session.dispose);
      await for (final view in session.views) {
        if (view.status == ScanStatus.running) continue;
        expect(view.status, ScanStatus.completed, reason: view.error);
        expect(view.scanId, 42);
        expect(view.examined, 117);
        expect(view.breadcrumbs.first.bytes, 627);
        if (view.requestId == 0) {
          expect(view.entries.length, 100);
          expect(view.entries.first.name, 'Output');
          expect(view.entries.first.bytes, 512);
          session.openFolder(0, 1, scanPageSize);
        } else if (view.requestId == 1) {
          expect(view.offset, scanPageSize);
          expect(view.entries.length, 16);
          expect(view.entries.every((item) => item.bytes == 1), isTrue);
          session.openFolder(0, 2, 0);
        } else if (view.requestId == 2) {
          session.openFolder(view.entries.first.id, 3, 0);
        } else {
          expect(view.breadcrumbs.length, 2);
          expect(view.entries.single.name, 'résultat.bin');
          expect(view.entries.single.modifiedMillis, isNotNull);
          break;
        }
      }
    },
    skip: !Platform.isWindows,
  );

  test('un percorso scomparso genera una scansione interrotta', () async {
    final fixture = Directory.systemTemp.createTempSync('wims_missing_');
    final missing = p.join(fixture.path, 'manca');
    addTearDown(fixture.deleteSync);
    final session = ScanSession(id: 42, path: missing);
    addTearDown(session.dispose);
    final result = await session.views.firstWhere(
      (view) => view.status != ScanStatus.running,
    );
    expect(result.status, ScanStatus.interrupted);
    expect(result.issueSamples.single.kind, IssueKind.missing);
  }, skip: !Platform.isWindows);

  test('accetta Annulla anche mentre il worker si avvia', () async {
    final fixture = Directory.systemTemp.createTempSync('wims_cancel_');
    addTearDown(fixture.deleteSync);
    final session = ScanSession(id: 42, path: fixture.path)..cancel();
    addTearDown(session.dispose);
    final result = await session.views.firstWhere(
      (view) => view.status != ScanStatus.running,
    );
    expect(result.status, ScanStatus.cancelled);
    expect(result.examined, 0);
  }, skip: !Platform.isWindows);

  test('esclude una junction ciclica e una radice sotto la junction', () async {
    final fixture = Directory.systemTemp.createTempSync('wims_junction_');
    final loop = Directory(p.join(fixture.path, 'ciclo'));
    addTearDown(() {
      if (loop.existsSync()) loop.deleteSync();
      fixture.deleteSync(recursive: true);
    });
    Directory(p.join(fixture.path, 'figli')).createSync();
    File(p.join(fixture.path, 'figli', 'file.txt')).writeAsStringSync('abc');
    final junction = await Process.run('cmd.exe', [
      '/d',
      '/c',
      'mklink',
      '/j',
      'ciclo',
      '.',
    ], workingDirectory: fixture.path);
    expect(junction.exitCode, 0, reason: junction.stderr.toString());

    final session = ScanSession(
      id: 42,
      path: fixture.path,
      metric: ScanMetric.logical,
    );
    addTearDown(session.dispose);
    final scanned = await session.views.firstWhere(
      (view) => view.status != ScanStatus.running,
    );
    expect(scanned.status, ScanStatus.incomplete);
    expect(scanned.breadcrumbs.first.bytes, 3);
    expect(scanned.examined, 3);
    expect(scanned.entries.last.issue, IssueKind.link);
    expect(scanned.entries.last.canEnter, isFalse);

    final nested = ScanSession(id: 43, path: p.join(loop.path, 'figli'));
    addTearDown(nested.dispose);
    final rejected = await nested.views.firstWhere(
      (view) => view.status != ScanStatus.running,
    );
    expect(rejected.status, ScanStatus.interrupted);
    expect(rejected.issueSamples.single.kind, IssueKind.link);
    expect(rejected.examined, 0);
  }, skip: !Platform.isWindows);
}
