import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:where_is_my_space/core/archive_freshness.dart';
import 'package:where_is_my_space/core/incremental_scan.dart';
import 'package:where_is_my_space/core/scan_model.dart';
import 'package:where_is_my_space/core/scanner.dart';
import 'package:where_is_my_space/core/windows_path.dart';
import 'package:where_is_my_space/features/growth/growth_reader.dart';
import 'package:where_is_my_space/features/review/review_reader.dart';
import 'package:where_is_my_space/platform/ntfs_journal.dart';
import 'package:where_is_my_space/platform/windows_file_system.dart';
import 'package:where_is_my_space/storage/index_catalog.dart';
import 'package:where_is_my_space/storage/scan_index.dart';
import 'package:where_is_my_space/storage/scan_preferences.dart';
import 'package:win32/win32.dart';

void main() {
  test('un identificatore del journal incompatibile rifiuta il delta', () {
    final root = windowsPath.rootPrefix(Directory.systemTemp.path);
    final journal = NtfsJournal(windowsVolumeGuid(root)!);
    addTearDown(journal.close);
    final latest = journal.latest();
    expect(journal.retains(latest), isTrue);
    expect(
      () =>
          journal.forEachSince((id: latest.id ^ 1, next: latest.next), (_) {}),
      throwsA(isA<JournalUnavailable>()),
    );
  }, skip: !Platform.isWindows);

  test('riproduce i record salvati e rileva un intervallo USN scaduto', () {
    final fixture = Directory.systemTemp.createTempSync('wims_usn_cache_');
    addTearDown(() => fixture.deleteSync(recursive: true));
    final root = windowsPath.rootPrefix(fixture.path);
    final journal = NtfsJournal(windowsVolumeGuid(root)!);
    addTearDown(journal.close);
    final latest = journal.latest();
    final archive = p.join(fixture.path, 'scan.sqlite');
    final cache = File('$archive-usn');
    final record = ByteData(24 + 40)
      ..setUint64(0, latest.id, Endian.little)
      ..setInt64(8, -2, Endian.little)
      ..setInt64(16, -1, Endian.little)
      ..setUint8(24, 12)
      ..setUint8(40, 31)
      ..setUint32(56, 0x10000, Endian.little)
      ..setUint32(60, 0x10, Endian.little);
    cache.writeAsBytesSync(record.buffer.asUint8List());
    final changes = <JournalChange>[];
    final replay = journal.forEachFromArchive(
      (id: latest.id, next: -2),
      archive,
      changes.add,
    );
    expect(replay.continuous, isFalse);
    expect(replay.end, (id: latest.id, next: -1));
    expect(changes.single.identity.first, 12);
    expect(changes.single.parent.first, 31);
    expect(changes.single.hardLinkChange, isTrue);
    expect(changes.single.directory, isTrue);
    expect(
      () => journal.forEachFromArchive(
        (id: latest.id ^ 1, next: -2),
        archive,
        (_) => fail('Un cache di un altro journal non deve essere riprodotto'),
      ),
      throwsA(isA<JournalUnavailable>()),
    );
  }, skip: !Platform.isWindows);

  test(
    'il journal NTFS aggiorna creazioni, cancellazioni, rinomine e hard link',
    () async {
      final fixture = Directory.systemTemp.createTempSync('wims_usn_');
      addTearDown(() => fixture.deleteSync(recursive: true));
      final scope = Directory(p.join(fixture.path, 'scope'))..createSync();
      final catalog = IndexCatalog(p.join(fixture.path, 'index'));
      File create(List<String> parts, [int size = 17]) {
        final file = File(p.joinAll([scope.path, ...parts]));
        file.parent.createSync(recursive: true);
        return file..writeAsBytesSync(Uint8List(size));
      }

      final original = create(['A', 'base.dat'], 8192);
      final alias = create(['B', 'keep.txt']);
      await _hardLink(
        p.join(alias.parent.path, 'alias.dat'),
        original.path,
        fixture.path,
      );
      final renamed = create(['A', 'old.txt']);
      final removed = create(['Remove', 'inner', 'obsolete.txt']).parent.parent;
      for (var i = 0; i < 30; i++) {
        create(['unchanged-$i', 'data.txt']);
      }

      Future<ScanView> scan(int id, String output) async {
        final session = ScanSession(
          id: id,
          path: scope.path,
          indexDirectory: output,
        );
        try {
          return await session.views.firstWhere(
            (value) => value.status != ScanStatus.running,
          );
        } finally {
          session.dispose();
          await session.done;
        }
      }

      final first = await scan(91, catalog.directory);
      expect(first.canUseAllocation, isTrue, reason: first.error);
      final baseline = catalog.latest()!;
      original.writeAsBytesSync(Uint8List(32768), flush: true);
      renamed.renameSync(p.join(scope.path, 'B', 'moved.txt'));
      removed.deleteSync(recursive: true);
      create(['New', 'nested', 'fresh.txt']);
      await _hardLink(
        p.join(scope.path, 'New', 'new-alias.dat'),
        original.path,
        fixture.path,
      );

      final result = await updateNtfsSnapshot(
        baseline,
        scope.path,
        catalog.directory,
      );
      expect(result.reason, isNull);
      final updated = result.snapshot!;
      expect(result.directoriesRead, lessThan(12));
      expect(catalog.history().map((s) => s.filename), [
        updated.filename,
        baseline.filename,
      ]);
      final reference = IndexCatalog(p.join(fixture.path, 'reference'));
      final full = await scan(92, reference.directory);
      expect(full.canUseAllocation, isTrue, reason: full.error);
      Map<String, List<int>> totals(IndexedSnapshot snapshot) {
        final index = ScanIndex.open(snapshot.filename);
        try {
          final values = <String, List<int>>{};
          void visit(ScanEntry folder) {
            final entries = index.page(folder, 0, 100);
            for (final entry in entries) {
              values[p.relative(entry.path, from: scope.path)] = [
                entry.logicalBytes,
                entry.allocatedBytes,
              ];
              if (entry.directory) visit(entry);
            }
          }

          visit(index.breadcrumbs(0, ScanMetric.allocated).last);
          return values;
        } finally {
          index.close();
        }
      }

      final expected = totals(reference.latest()!);
      // NTFS directory listings can retain an old size for an existing alias.
      // Use the open file as the independent size reference for that name.
      final oldAlias = File(p.join(scope.path, 'B', 'alias.dat')).openSync();
      try {
        final aliasInfo = expected[r'B\alias.dat']!;
        final size = oldAlias.lengthSync();
        expected['B']![0] += size - aliasInfo[0];
        aliasInfo[0] = size;
        expect(size, 32768);
      } finally {
        oldAlias.closeSync();
      }
      expect(totals(updated), expected);
      expect(
        totals(baseline).containsKey(r'Remove\inner\obsolete.txt'),
        isTrue,
      );
      final noChanges = await updateNtfsSnapshot(
        updated,
        scope.path,
        catalog.directory,
      );
      expect(noChanges.reason, isNull);
      expect(noChanges.snapshot, isNull);
    },
    skip: !Platform.isWindows,
  );

  test('riapre la cartella salvata e rileva una modifica in profondità senza riscrivere lo storico', () async {
    final fixture = Directory.systemTemp.createTempSync('wims_resume_');
    addTearDown(() => fixture.deleteSync(recursive: true));
    final catalog = IndexCatalog(p.join(fixture.path, 'index'));
    final scope = Directory(p.join(fixture.path, 'scope'));
    final nested = Directory(p.join(scope.path, 'Progetto', 'Bin'));
    nested.createSync(recursive: true);
    final artifact = File(p.join(nested.path, 'build.txt'))
      ..writeAsStringSync('prima');
    final scan = ScanSession(
      id: 1,
      path: scope.path,
      indexDirectory: catalog.directory,
    );
    final fresh = await scan.views.firstWhere(
      (view) => view.finishedAt != null,
    );
    scan.dispose();
    await scan.done;
    expect(fresh.archiveFilename, isNotNull);
    final saved = catalog.latest()!;
    final location = (
      filename: saved.filename,
      folderId: fresh.entries.single.id,
    );
    await saveArchivedLocation(catalog.directory, location);
    expect(await loadArchivedLocation(catalog.directory), location);
    final reopened = ScanSession.restore(id: 2, snapshot: saved)
      ..openFolder(location.folderId, 1, 0);
    addTearDown(() async {
      reopened.dispose();
      await reopened.done;
    });
    final view = await reopened.views.first;
    final folder = view.breadcrumbs.last;
    expect(folder.path, p.join(scope.path, 'Progetto'));
    final target = (
      filename: saved.filename,
      id: folder.id,
      path: folder.path,
      volume: saved.volumeIdentity,
    );
    expect(await checkArchive(target), ArchiveFreshness.unchanged);
    artifact.writeAsStringSync('dopo!');
    artifact.setLastModifiedSync(
      DateTime.now().subtract(const Duration(minutes: 5)),
    );
    expect(await checkArchive(target), ArchiveFreshness.changed);
    expect(
      await checkArchive((
        filename: saved.filename,
        id: folder.id,
        path: folder.path,
        volume: 'invalid',
      )),
      ArchiveFreshness.unavailable,
    );
    expect(catalog.history().single.filename, saved.filename);
  }, skip: !Platform.isWindows);

  test(
    'M3 conserva due scansioni e trova una nuova build da 2 GiB su NTFS',
    () async {
      final fixture = Directory.systemTemp.createTempSync('wims_m3_');
      addTearDown(() => fixture.deleteSync(recursive: true));
      final scope = Directory(p.join(fixture.path, 'Perimetro'))..createSync();
      final local = IndexCatalog(p.join(fixture.path, 'catalogo'));
      final index = p.join(fixture.path, "indice # d'archivio");
      final letter = windowsPath.rootPrefix(scope.path);
      expect(windowsFileSystem(letter), 'NTFS');
      String inScope(List<String> parts) => p.joinAll([scope.path, ...parts]);
      File write(List<String> parts, [String contents = 'metadata']) {
        final file = File(inScope(parts));
        file.parent.createSync(recursive: true);
        return file..writeAsStringSync(contents);
      }

      write(['App Desktop', 'App.csproj'], '<Project />');
      write(['Archivio', 'build', 'manuale.pdf']);
      write(['AI', 'Esperimento', 'run.log']);
      write(['AI', 'Esperimento', 'checkpoint-120', 'model.safetensors']);
      write(['Risorse', 'model.gguf']);
      write(['Flutter', 'pubspec.yaml']);
      write(['Flutter', 'build', 'app.bin']);
      write(['CMake', 'out', 'CMakeCache.txt']);
      write(['CMake', 'out', 'CMakeFiles', 'config.txt']);
      final excluded = write(['Esclusa', 'privato.gguf']).parent;

      Future<ScanView> scan(int id, {String? path, bool cancel = false}) async {
        final session = ScanSession(
          id: id,
          path: path ?? scope.path,
          indexDirectory: index,
          catalogDirectory: local.directory,
          exclusions: [excluded.path],
        );
        try {
          if (cancel) session.cancel();
          return await session.views.firstWhere(
            (v) => v.status != ScanStatus.running,
          );
        } finally {
          session.dispose();
          await session.done;
        }
      }

      final baseline = await scan(1);
      expect(baseline.canUseAllocation, isTrue, reason: baseline.error);
      final first = local.history().single;
      expect(first.filename, startsWith(index));
      expect(first.onDrive('Z:\\'), 'Z:\\${first.relativeRoot}');
      expect(
        snapshotKey(
          first.volumeIdentity.toUpperCase(),
          first.onDrive('Z:\\'),
          first.profile,
        ),
        first.key,
      );

      const twoGiB = 2 << 30;
      final payload = File(
        inScope(['App Desktop', 'bin', 'Release', 'NewBuild.dll']),
      );
      payload.parent.createSync(recursive: true);
      final sink = payload.openSync(mode: FileMode.write);
      try {
        sink.truncateSync(twoGiB);
      } finally {
        sink.closeSync();
      }
      expect(_compressedSize(payload.path), twoGiB);
      expect((await scan(2)).canUseAllocation, isTrue);
      final archived = await findScanHistory(local.directory);
      expect(archived, hasLength(2));
      final [newer, older] = archived;
      expect(older.filename, first.filename);
      for (final metric in ScanMetric.values) {
        final result = await loadGrowth(
          older,
          newer,
          GrowthBranch.root,
          metric,
          0,
        );
        expect(result.delta, twoGiB);
        final project = result.rows.first;
        expect(project.name, 'App Desktop');
        expect(project.kind, GrowthKind.increased);
        expect(
          result.rows.singleWhere((row) => row.name == 'Esclusa').delta,
          isNull,
        );
        final app = await loadGrowth(older, newer, project.branch, metric, 0);
        final bin = app.rows.first;
        expect(bin.name, 'bin');
        final folder = await loadGrowth(older, newer, bin.branch, metric, 0);
        expect(folder.rows.single.branch.relative, r'App Desktop\bin\Release');
        expect(folder.rows.single.kind, GrowthKind.added);
        expect(folder.rows.single.delta, twoGiB);
        final release = await loadGrowth(
          older,
          newer,
          folder.rows.single.branch,
          metric,
          0,
        );
        expect(release.rows.single.name, 'NewBuild.dll');
        expect(release.rows.single.delta, twoGiB);
      }

      final rules = [
        FolderRule(
          FolderRuleKind.experiment,
          newer.volumeIdentity,
          volumeRelativePath(inScope(['AI', 'Esperimento'])),
        ),
      ];
      final suggestions = await loadReview(
        newer,
        scope.path,
        rules,
        const ReviewFilters(),
        0,
      );
      final byPath = {for (final item in suggestions.items) item.path: item};
      expect(byPath[payload.parent.path]?.kind, ReviewKind.build);
      expect(byPath[payload.parent.path]?.bytes, twoGiB);
      expect(byPath[inScope(['Flutter', 'build'])]?.kind, ReviewKind.build);
      expect(byPath[inScope(['CMake', 'out'])]?.kind, ReviewKind.build);
      expect(byPath.containsKey(inScope(['Archivio', 'build'])), isFalse);
      expect(
        byPath[inScope(['AI', 'Esperimento', 'run.log'])]?.kind,
        ReviewKind.experiment,
      );
      expect(
        byPath[inScope(['AI', 'Esperimento', 'checkpoint-120'])]?.kind,
        ReviewKind.checkpoint,
      );
      expect(
        byPath[inScope(['Risorse', 'model.gguf'])]?.kind,
        ReviewKind.model,
      );
      expect(byPath.containsKey(inScope(['Esclusa', 'privato.gguf'])), isFalse);
      final filtered = await loadReview(
        newer,
        scope.path,
        rules,
        const ReviewFilters(
          kind: ReviewKind.build,
          project: 'app desktop',
          minBytes: twoGiB,
        ),
        0,
      );
      expect(filtered.items.single.path, payload.parent.path);

      final interrupted = await scan(
        3,
        path: p.join(scope.path, 'inesistente'),
      );
      expect(interrupted.status, ScanStatus.interrupted);
      expect((await scan(4, cancel: true)).status, ScanStatus.cancelled);
      expect(local.history().map((item) => item.filename), [
        newer.filename,
        older.filename,
      ]);
      await scan(5);
      expect(local.history().map((item) => item.filename).last, newer.filename);
      expect(local.history(), hasLength(2));
      expect(File(older.filename).existsSync(), isFalse);
    },
    skip: !Platform.isWindows,
  );

  test('il cursore nativo apre anche la radice del volume NTFS', () {
    final letter = windowsPath.rootPrefix(Directory.systemTemp.path);
    final volume = windowsVolumeGuid(letter);
    expect(volume, isNotNull);
    final cursor = openNtfsCursor(volume!);
    addTearDown(cursor.close);
    expect(cursor.next(), isNotNull);
  }, skip: !Platform.isWindows);

  test('NTFS misura file normali, sparsi e compressi, deduplica gli hard link e riapre l’indice', () async {
    final fixture = Directory.systemTemp.createTempSync('wims_ntfs_');
    final scope = Directory(p.join(fixture.path, 'scope'))..createSync();
    final catalog = IndexCatalog(p.join(fixture.path, 'index'));
    addTearDown(() => fixture.deleteSync(recursive: true));
    final letter = windowsPath.rootPrefix(fixture.path);
    expect(
      windowsFileSystem(letter),
      'NTFS',
      reason: 'La fixture richiede un volume NTFS.',
    );
    final a = Directory(p.join(scope.path, 'A', 'deep'))
      ..createSync(recursive: true);
    final z = Directory(p.join(scope.path, 'Z'))..createSync();
    final cluster = _clusterSize(letter);
    final normalLength = cluster * 10 + 133;
    final normal = File(p.join(z.path, 'Payload.bin'))
      ..writeAsBytesSync(Uint8List(normalLength));
    final aliasPath = p.join(a.path, 'alias.bin');
    await _hardLink(aliasPath, normal.path, fixture.path);
    await _hardLink(
      p.join(fixture.path, 'fuori.bin'),
      normal.path,
      fixture.path,
    );
    expect(_linkCount(normal.path), 3);

    const sparseLength = 5 * 1024 * 1024 * 1024;
    final sparse = p.join(scope.path, 'vuoto-sparso.bin');
    _makeSparse(sparse, sparseLength);
    final compressed = File(p.join(scope.path, 'compresso.bin'))
      ..writeAsBytesSync(Uint8List(cluster * 256));
    _compress(compressed.path);
    final actualCompressed = _compressedSize(compressed.path);
    expect(actualCompressed, lessThan(compressed.lengthSync()));
    expect(_compressedSize(sparse), 0);
    final normalAllocated = cluster * ((normalLength + cluster - 1) ~/ cluster);
    final logical = 2 * normalLength + sparseLength + compressed.lengthSync();

    final session = ScanSession(
      id: 1,
      path: scope.path,
      indexDirectory: catalog.directory,
    );
    addTearDown(() async {
      session.dispose();
      await session.done;
    });
    final stream = StreamIteratorForScan(session);
    final view = await stream.result(0);
    expect(view.status, ScanStatus.completed, reason: view.error);
    expect(view.canUseAllocation, isTrue);
    expect(view.measuredFiles, 4);
    expect(view.eligibleFiles, 4);
    expect(view.metric, ScanMetric.allocated);
    expect(view.breadcrumbs.single.logicalBytes, logical);
    expect(
      view.breadcrumbs.single.allocatedBytes,
      normalAllocated + actualCompressed,
    );
    ScanEntry named(ScanView data, String name) =>
        data.entries.singleWhere((row) => row.name == name);
    expect(named(view, 'A').allocatedBytes, normalAllocated);
    expect(named(view, 'Z').allocatedBytes, 0);
    expect(named(view, 'compresso.bin').allocatedBytes, actualCompressed);
    expect(named(view, 'vuoto-sparso.bin').logicalBytes, sparseLength);
    expect(named(view, 'vuoto-sparso.bin').allocatedBytes, 0);
    final zId = named(view, 'Z').id;
    session.openFolder(zId, 1, 0);
    final alias = named(await stream.result(1), 'Payload.bin');
    expect(alias.hardLink, isTrue);
    expect(alias.attributed, isFalse);
    expect(alias.allocatedBytes, 0);
    final seen = await session.aliases(alias.id);
    expect(seen.map((item) => item.path), [aliasPath, normal.path]);
    expect(seen.map((item) => item.attributed), [true, false]);

    session.openFolder(0, 2, 0, metric: ScanMetric.logical);
    final logicalView = await stream.result(2);
    expect(logicalView.breadcrumbs.single.bytes, logical);
    expect(logicalView.mapEntries.first.name, 'vuoto-sparso.bin');
    await stream.close();
    session.dispose();
    await session.done;

    final saved = (await findLatestIndex(catalog.directory))!;
    final interrupted = ScanSession(
      id: 3,
      path: p.join(scope.path, 'inesistente'),
      indexDirectory: catalog.directory,
    );
    final rejected = await interrupted.views.firstWhere(
      (value) => value.status != ScanStatus.running,
    );
    expect(rejected.status, ScanStatus.interrupted);
    interrupted.dispose();
    await interrupted.done;
    expect(catalog.latest()!.filename, saved.filename);

    final reopened = ScanSession.restore(id: 4, snapshot: saved);
    addTearDown(() async {
      reopened.dispose();
      await reopened.done;
    });
    final restored = await reopened.views.first;
    expect(restored.status, ScanStatus.completed);
    expect(restored.finishedAt, isNotNull);
    expect(
      restored.breadcrumbs.single.allocatedBytes,
      normalAllocated + actualCompressed,
    );
    expect(restored.indexBytes, greaterThan(0));
  }, skip: !Platform.isWindows);

  test(
    'il backend Find mantiene la metrica logica per l’intera vista',
    () async {
      final fixture = Directory.systemTemp.createTempSync('wims_logical_');
      addTearDown(() => fixture.deleteSync(recursive: true));
      File(p.join(fixture.path, 'x.txt')).writeAsStringSync('abc');
      final session = ScanSession(
        id: 1,
        path: fixture.path,
        backend: ScanBackend.find,
      );
      addTearDown(() async {
        session.dispose();
        await session.done;
      });
      final result = await session.views.firstWhere(
        (value) => value.status != ScanStatus.running,
      );
      expect(result.canUseAllocation, isFalse);
      expect(result.metric, ScanMetric.logical);
      expect(result.entries.single.bytes, 3);
      expect(result.mapEntries.single.bytes, 3);
    },
    skip: !Platform.isWindows,
  );
}

class StreamIteratorForScan {
  StreamIteratorForScan(ScanSession session)
    : _items = StreamIterator(session.views);

  final StreamIterator<ScanView> _items;

  Future<ScanView> result(int request) async {
    while (await _items.moveNext()) {
      final view = _items.current;
      if (view.requestId == request && view.status != ScanStatus.running) {
        return view;
      }
    }
    throw StateError('Risultato mancante');
  }

  Future<void> close() => _items.cancel();
}

Future<void> _hardLink(String link, String target, String directory) async {
  final result = await Process.run('cmd.exe', [
    '/d',
    '/c',
    'mklink',
    '/h',
    p.relative(link, from: directory),
    p.relative(target, from: directory),
  ], workingDirectory: directory);
  expect(result.exitCode, 0, reason: result.stderr.toString());
}

int _clusterSize(String root) => using((arena) {
  final sectors = arena<Uint32>();
  final bytes = arena<Uint32>();
  expect(
    GetDiskFreeSpace(
      root.toPcwstr(allocator: arena),
      sectors,
      bytes,
      null,
      null,
    ).value,
    isTrue,
  );
  return sectors.value * bytes.value;
});

int _linkCount(String file) => _withFile(file, OPEN_EXISTING, (handle, arena) {
  final info = arena<BY_HANDLE_FILE_INFORMATION>();
  expect(GetFileInformationByHandle(handle, info).value, isTrue);
  return info.ref.nNumberOfLinks;
});

int _compressedSize(String path) => using((arena) {
  final upper = arena<Uint32>();
  final value = GetCompressedFileSize(path.toPcwstr(allocator: arena), upper);
  expect(value.value == 0xffffffff && value.error != ERROR_SUCCESS, isFalse);
  return (upper.value << 32) | value.value;
});

void _makeSparse(String path, int length) =>
    _withFile(path, CREATE_NEW, (handle, arena) {
      final bytes = arena<Uint32>();
      expect(
        DeviceIoControl(
          handle,
          FSCTL_SET_SPARSE,
          null,
          0,
          null,
          0,
          bytes,
          null,
        ).value,
        isTrue,
      );
      expect(SetFilePointerEx(handle, length, null, FILE_BEGIN).value, isTrue);
      expect(SetEndOfFile(handle).value, isTrue);
    });

void _compress(String path) => _withFile(path, OPEN_EXISTING, (handle, arena) {
  final format = arena<Uint16>()..value = 1;
  final bytes = arena<Uint32>();
  final result = DeviceIoControl(
    handle,
    FSCTL_SET_COMPRESSION,
    format,
    2,
    null,
    0,
    bytes,
    null,
  );
  expect(
    result.value,
    isTrue,
    reason: 'Compressione NTFS, errore Windows ${result.error.code}',
  );
});

T _withFile<T>(
  String path,
  FILE_CREATION_DISPOSITION disposition,
  T Function(HANDLE, Arena) action,
) => using((arena) {
  final result = CreateFile(
    path.toPcwstr(allocator: arena),
    GENERIC_READ | GENERIC_WRITE,
    FILE_SHARE_READ,
    null,
    disposition,
    FILE_ATTRIBUTE_NORMAL,
    null,
  );
  expect(
    result.value.isValid,
    isTrue,
    reason: 'Errore Windows ${result.error.code}',
  );
  try {
    return action(result.value, arena);
  } finally {
    CloseHandle(result.value);
  }
});
