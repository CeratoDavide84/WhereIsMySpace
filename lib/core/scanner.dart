import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../platform/ntfs_journal.dart';
import '../platform/posix_file_system.dart';
import '../platform/windows_file_system.dart';
import '../storage/index_catalog.dart';
import '../storage/scan_index.dart';
import 'scan_model.dart';
import 'windows_path.dart';

class ScanSession {
  ScanSession({
    required int id,
    required String path,
    String? volumeIdentity,
    String? indexDirectory,
    String? catalogDirectory,
    List<String> exclusions = const [],
    ScanBackend backend = ScanBackend.windows,
    ScanMetric? metric,
  }) : _metric = metric {
    _inbox.listen(_receive);
    unawaited(
      _start(
        _ScanJob(
          id,
          path,
          volumeIdentity,
          indexDirectory,
          null,
          backend,
          metric,
          _inbox.sendPort,
          catalogDirectory,
          exclusions,
        ),
      ),
    );
  }

  ScanSession.restore({
    required int id,
    required IndexedSnapshot snapshot,
    String? displayScope,
  }) {
    _inbox.listen(_receive);
    unawaited(
      _start(
        _ScanJob(
          id,
          displayScope ?? snapshot.scope,
          null,
          null,
          snapshot.filename,
          ScanBackend.windows,
          null,
          _inbox.sendPort,
        ),
      ),
    );
  }

  final _inbox = ReceivePort();
  final _views = StreamController<ScanView>();
  final _closed = Completer<void>();
  SendPort? _worker;
  bool _disposed = false;
  bool _cancelled = false;
  _ReadFolder? _request;
  ScanMetric? _metric;
  ScanSort _sort = defaultScanSort;

  Stream<ScanView> get views => _views.stream;
  Future<void> get done => _closed.future;

  Future<void> _start(_ScanJob job) async {
    try {
      await Isolate.spawn(
        _scanMain,
        job,
        onError: _inbox.sendPort,
        onExit: _inbox.sendPort,
      );
    } catch (error, stack) {
      if (!_disposed) _views.addError(error, stack);
      _inbox.close();
      _closed.complete();
    }
  }

  void _receive(Object? message) {
    if (message is SendPort) {
      _worker = message;
      if (_disposed) {
        message.send(_Command.close);
        return;
      }
      if (_cancelled) message.send(_Command.cancel);
      if (_request case final request?) message.send(request);
      message.send(_Command.start);
    } else if (!_disposed && message is ScanView) {
      _views.add(message);
    } else if (message == null || message is List) {
      if (!_disposed) {
        _views.addError(
          StateError('Il processo di scansione si è interrotto.'),
        );
      }
      _inbox.close();
      _closed.complete();
    }
  }

  void openFolder(
    int id,
    int requestId,
    int offset, {
    ScanMetric? metric,
    ScanSort? sort,
  }) {
    _metric = metric ?? _metric;
    _sort = sort ?? _sort;
    final request = _ReadFolder(id, requestId, offset, _metric, _sort);
    _request = request;
    _worker?.send(request);
  }

  Future<List<ScanAlias>> aliases(int nodeId) async {
    final worker = _worker;
    if (_disposed || worker == null) return const [];
    final answer = ReceivePort();
    try {
      worker.send(_ReadAliases(nodeId, answer.sendPort));
      final result = await answer.first.timeout(const Duration(seconds: 8));
      return result as List<ScanAlias>;
    } finally {
      answer.close();
    }
  }

  void cancel() {
    _cancelled = true;
    _worker?.send(_Command.cancel);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_worker case final worker?) {
      worker.send(_Command.close);
    }
    unawaited(_views.close());
  }
}

enum _Command { start, cancel, close }

class _ReadFolder {
  const _ReadFolder(
    this.folderId,
    this.requestId,
    this.offset,
    this.metric, [
    this.sort = defaultScanSort,
  ]);

  final int folderId;
  final int requestId;
  final int offset;
  final ScanMetric? metric;
  final ScanSort sort;
}

class _ReadAliases {
  const _ReadAliases(this.nodeId, this.out);

  final int nodeId;
  final SendPort out;
}

class _ScanJob {
  const _ScanJob(
    this.id,
    this.path,
    this.expectedVolume,
    this.indexDirectory,
    this.restoreFilename,
    this.backend,
    this.metric,
    this.out, [
    this.catalogDirectory,
    this.exclusions = const [],
  ]);

  final int id;
  final String path;
  final String? expectedVolume;
  final String? indexDirectory;
  final String? restoreFilename;
  final ScanBackend backend;
  final ScanMetric? metric;
  final SendPort out;
  final String? catalogDirectory;
  final List<String> exclusions;
}

void _scanMain(_ScanJob job) {
  final worker = _ScanWorker(job);
  final commands = ReceivePort();
  commands.listen((message) {
    switch (message) {
      case _Command.start:
        unawaited(worker.run());
      case _Command.close:
        worker.requestClose();
        commands.close();
      case _Command.cancel:
        worker.cancelled = true;
      case _ReadFolder request:
        worker.readFolder(request);
      case _ReadAliases request:
        worker.readAliases(request);
    }
  });
  job.out.send(commands.sendPort);
}

class _ScanWorker {
  _ScanWorker(this.job)
    : scope = Platform.isWindows
          ? windowsPath.normalize(displayWindowsPath(job.path))
          : pathForScope(job.path).normalize(job.path),
      request = _ReadFolder(0, 0, 0, job.metric);

  final _ScanJob job;
  final String scope;
  late final _path = pathForScope(scope);
  final clock = Stopwatch()..start();
  final issues = <ScanIssue>[];
  final issueCounts = <IssueKind, int>{};
  _ReadFolder request;
  ScanIndex? _index;
  IndexCatalog? _catalog;
  String? _filename;
  final _excludedPaths = <String, IssueKind>{};
  var _profile = '';
  JournalMark? _journalMark;
  var lowSpace = false;
  String? _volume;
  String? _letterRoot;
  DateTime? finishedAt;
  int? volumeUsedBytes;
  var _promoted = false;
  var _busy = false;
  var _brokenIndex = false;
  var status = ScanStatus.running;
  var examined = 0;
  var directoryCount = 0;
  var eligibleFiles = 0;
  var measuredFiles = 0;
  var allocationSupported = false;
  var lastUpdateMs = -250;
  var lastVolumeCheckMs = 0;
  var lastYieldMs = 0;
  var lastCommitMs = 0;
  var lastCommitEntries = 0;
  var closed = false;
  var cancelled = false;
  String? error;

  ScanIndex get index => _index!;

  void readFolder(_ReadFolder next) {
    request = next;
    if (_index == null && (_busy || status == ScanStatus.running)) return;
    try {
      publish();
    } on SqliteException catch (problem) {
      _indexError(problem);
      if (_busy) cancelled = true;
      publish();
    }
  }

  void readAliases(_ReadAliases query) {
    try {
      query.out.send(
        _brokenIndex
            ? <ScanAlias>[]
            : _index?.aliases(query.nodeId) ?? <ScanAlias>[],
      );
    } on SqliteException {
      query.out.send(<ScanAlias>[]);
    }
  }

  void requestClose() {
    closed = true;
    if (!_busy) _close();
  }

  void _close() {
    try {
      _index?.close();
    } finally {
      _index = null;
      final filename = _filename;
      if (!_promoted && job.restoreFilename == null && filename != null) {
        IndexCatalog.discard(filename);
      }
    }
  }

  Future<void> run() async {
    _busy = true;
    try {
      if (cancelled || closed) {
        status = ScanStatus.cancelled;
      } else if (job.restoreFilename case final filename?) {
        _filename = filename;
        _index = ScanIndex.open(filename, displayScope: scope);
        _restore();
      } else {
        await _scan();
      }
    } on _Stopped catch (problem) {
      error = problem.message;
      status = ScanStatus.interrupted;
    } on WindowsFileError catch (problem) {
      _record(0, scope, problem.kind, code: problem.code);
      error = 'Impossibile accedere alla cartella selezionata.';
      status = ScanStatus.interrupted;
    } on SqliteException catch (problem) {
      _indexError(problem);
    } on FileSystemException {
      _brokenIndex = true;
      error = 'Impossibile accedere ai file dell’indice locale.';
      status = ScanStatus.interrupted;
    } on FormatException {
      _brokenIndex = true;
      error = 'L’ultimo risultato salvato è illeggibile.';
      status = ScanStatus.interrupted;
    } finally {
      clock.stop();
      _busy = false;
      if (closed) {
        _close();
      } else {
        try {
          if (!_brokenIndex) _index?.commit();
          publish();
        } on SqliteException catch (problem) {
          _indexError(problem);
          publish();
        }
      }
    }
  }

  void _indexError(SqliteException problem) {
    _brokenIndex = true;
    if (!_promoted) finishedAt = null;
    lowSpace = problem.resultCode == 13;
    error = lowSpace
        ? 'Spazio insufficiente per l’indice locale.'
        : 'Impossibile utilizzare l’indice SQLite locale.';
    status = ScanStatus.interrupted;
  }

  Future<void> _scan() async {
    final letter = Platform.isWindows ? _path.rootPrefix(scope) : null;
    final volume = letter == null
        ? localFolderIdentity
        : _prepareWindows(letter);
    _volume = volume;
    if (letter == null &&
        (!_path.isAbsolute(scope) || !Directory(scope).existsSync())) {
      throw const _Stopped('Scegli una cartella accessibile.');
    }
    _prepareIndex();
    if (letter != null) _validateScope(letter, volume);
    if (letter != null && allocationSupported && _filename != null) {
      try {
        final journal = NtfsJournal(volume);
        try {
          final mark = journal.latest();
          index.setRootIdentity(
            readNtfsDirectoryId('$volume${scope.substring(letter.length)}'),
          );
          _journalMark = mark;
        } finally {
          journal.close();
        }
      } on JournalUnavailable {
        // A normal scan is still useful when Windows does not expose the journal.
      }
    }
    index.begin();
    while (!cancelled && !closed) {
      final id = index.takeDirectory();
      if (id == null) break;
      final path = index.pathOf(id);
      final nativePath = letter == null
          ? path
          : '$volume${path.substring(letter.length)}';
      try {
        final exclusion = letter != null
            ? checkWindowsDirectory(nativePath)
            : id != 0 && FileSystemEntity.isLinkSync(path)
            ? IssueKind.link
            : null;
        if (exclusion != null) throw DirectoryExcluded(exclusion);
        await _scanDirectory(id, path, nativePath);
      } on DirectoryExcluded catch (problem) {
        _record(id, path, problem.kind);
        if (id == 0) {
          throw const _Stopped('La cartella scelta non è analizzabile.');
        }
      } on WindowsFileError catch (problem) {
        _record(id, path, problem.kind, code: problem.code);
        _verifyVolume();
        if (id == 0) {
          throw const _Stopped('Impossibile leggere la radice selezionata.');
        }
      } on FileSystemException catch (problem) {
        // The Dart reference enumerator can raise a platform I/O exception.
        if (Platform.isWindows && job.backend != ScanBackend.dart) rethrow;
        final code = problem.osError?.errorCode;
        _record(
          id,
          path,
          Platform.isWindows && code != null
              ? WindowsFileError(code).kind
              : switch (code) {
                  1 || 13 => IssueKind.denied,
                  2 || 20 => IssueKind.missing,
                  _ => IssueKind.io,
                },
          code: code,
        );
        _verifyVolume();
        if (id == 0) {
          throw const _Stopped('Impossibile leggere la radice selezionata.');
        }
      }
      if (!cancelled && !closed) index.adjust(id, pending: -1);
      if (clock.elapsedMilliseconds - lastYieldMs >= 12) await _yield();
    }
    if (cancelled || closed) {
      if (!_brokenIndex) status = ScanStatus.cancelled;
      return;
    }
    _verifyVolume();
    index.commit();
    status = issueCounts.isEmpty ? ScanStatus.completed : ScanStatus.incomplete;
    finishedAt = DateTime.now();
    if (letter != null &&
        scope == letter &&
        allocationSupported &&
        measuredFiles == eligibleFiles) {
      final space = windowsSpace(letter);
      if (space != null) volumeUsedBytes = space.total - space.free;
    }
    if (_filename case final filename?) {
      index.saveMetadata(_metadata());
      _catalog!.promote(
        IndexedSnapshot(
          filename,
          scope,
          finishedAt!,
          volumeIdentity: volume,
          profile: _profile,
          allocation: allocationSupported && measuredFiles == eligibleFiles,
          status: status,
          indexBytes: snapshotBytes(filename),
        ),
      );
      _promoted = true;
      try {
        _catalog!.prune();
      } on SqliteException {
        // Reclamation is retried after a later successful scan.
      }
    }
  }

  String _prepareWindows(String letter) {
    if (!RegExp(r'^[a-zA-Z]:\\').hasMatch(scope) || !isLocalDrive(letter)) {
      throw const _Stopped('Scegli una cartella su un’unità locale Windows.');
    }
    final volume = windowsVolumeGuid(letter);
    if (volume == null ||
        (job.expectedVolume != null && job.expectedVolume != volume)) {
      throw const _Stopped('L’unità è cambiata o non è disponibile.');
    }
    _letterRoot = letter;
    allocationSupported =
        job.backend == ScanBackend.windows &&
        windowsFileSystem(letter) == 'NTFS';
    return volume;
  }

  String _pathKey(String path) {
    final normalized = _path.normalize(path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  void _prepareIndex() {
    final selected = _pathKey(scope);
    final catalogDirectory = job.catalogDirectory ?? job.indexDirectory;
    final standard = catalogDirectory == null
        ? null
        : _pathKey(catalogDirectory);
    final active = job.indexDirectory == null
        ? null
        : _pathKey(job.indexDirectory!);
    if (standard != null) _excludedPaths[standard] = IssueKind.indexExcluded;
    if (active != null) _excludedPaths[active] = IssueKind.indexExcluded;
    for (final path in job.exclusions) {
      _excludedPaths.putIfAbsent(_pathKey(path), () => IssueKind.userExcluded);
    }
    for (final item in _excludedPaths.entries) {
      if (selected == item.key || _path.isWithin(item.key, selected)) {
        throw _Stopped(
          item.value == IssueKind.userExcluded
              ? 'La cartella rientra nelle esclusioni di scansione.'
              : 'Scegli una cartella fuori dall’indice di Where Is My Space?.',
        );
      }
    }
    final differences =
        _excludedPaths.keys
            .where((path) => path != standard && _path.isWithin(selected, path))
            .map((path) => _path.relative(path, from: selected))
            .toList()
          ..sort();
    final backend = Platform.isWindows ? job.backend.name : 'posix';
    _profile = '$backend|${jsonEncode(differences)}';
    if (job.indexDirectory case final directory?) {
      final catalog = _catalog = IndexCatalog(catalogDirectory!);
      final filename = _filename = catalog.newFilename(
        dataDirectory: directory,
      );
      final available = Platform.isWindows
          ? windowsSpace(directory)?.available
          : null;
      final key = snapshotKey(_volume!, scope, _profile);
      final last = catalog
          .history()
          .where((item) => item.key == key)
          .firstOrNull;
      final estimate = (last?.indexBytes ?? 0) * 5 ~/ 4;
      const minimum = 128 * 1024 * 1024;
      final required = estimate > minimum ? estimate : minimum;
      if (available != null && available < required) {
        lowSpace = true;
        throw _Stopped(
          'Servono almeno ${(required + 1048575) ~/ 1048576} MiB liberi sul disco dell’indice per questa scansione.',
        );
      }
      _index = ScanIndex.create(filename, scope);
    } else {
      _index = ScanIndex.create(null, scope);
    }
  }

  void _validateScope(String letter, String volume) {
    var current = volume;
    for (final part in windowsPath.split(scope.substring(letter.length))) {
      current = windowsPath.join(current, part);
      final exclusion = checkWindowsDirectory(current);
      if (exclusion != null) {
        _record(0, scope, exclusion);
        throw const _Stopped(
          'Il percorso scelto contiene un collegamento, un mount point o un elemento cloud.',
        );
      }
    }
  }

  Future<void> _scanDirectory(int id, String path, String nativePath) async {
    final cursor = !Platform.isWindows
        ? PosixDirectoryCursor(path)
        : switch (job.backend) {
            ScanBackend.dart => DartDirectoryCursor(path),
            ScanBackend.windows when allocationSupported => openNtfsCursor(
              nativePath,
            ),
            _ => WindowsDirectoryCursor(nativePath),
          };
    try {
      var reachedEnd = false;
      while (!reachedEnd && !cancelled && !closed) {
        var logical = 0;
        var allocated = 0;
        var folders = 0;
        var gaps = false;
        var missing = false;
        try {
          for (var i = 0; i < 512; i++) {
            final entry = cursor.next();
            if (entry == null) {
              reachedEnd = true;
              break;
            }
            final childId = ++examined;
            var issue = entry.issue;
            if (entry.directory) {
              directoryCount++;
              if (_excludedPaths.isNotEmpty) {
                issue =
                    _excludedPaths[_pathKey(_path.join(path, entry.name))] ??
                    issue;
              }
              index.addDirectory(
                childId,
                id,
                entry.name,
                entry.modifiedMillis,
                issue,
                fileId: issue == null ? entry.identity : null,
              );
              if (issue == null) folders++;
            } else {
              if (issue == null) {
                eligibleFiles++;
                if (entry.allocated != null) measuredFiles++;
              }
              final bytes = issue == null ? entry.bytes : 0;
              logical += bytes;
              allocated += index.addFile(
                childId,
                id,
                path,
                entry.name,
                bytes,
                entry.allocated,
                entry.modifiedMillis,
                issue,
                entry.identity,
              );
            }
            if (issue != null) {
              gaps = true;
              missing = missing || issue.meansMissingData;
              _rememberIssue(_path.join(path, entry.name), issue);
            }
            if (clock.elapsedMilliseconds - lastYieldMs >= 12) break;
          }
        } finally {
          index.adjust(
            id,
            logical: logical,
            allocated: allocated,
            pending: folders,
            gaps: gaps,
            missing: missing,
          );
        }
        if (clock.elapsedMilliseconds - lastYieldMs >= 12) await _yield();
      }
    } finally {
      cursor.close();
    }
  }

  Future<void> _yield() async {
    final elapsed = clock.elapsedMilliseconds;
    if (elapsed - lastVolumeCheckMs >= 1000) _verifyVolume();
    if (examined - lastCommitEntries >= 8192 || elapsed - lastCommitMs >= 300) {
      index.commit();
      index.begin();
      lastCommitMs = elapsed;
      lastCommitEntries = examined;
    }
    if (elapsed - lastUpdateMs >= 250) publish();
    await Future<void>.delayed(Duration.zero);
    lastYieldMs = clock.elapsedMilliseconds;
  }

  void _verifyVolume() {
    lastVolumeCheckMs = clock.elapsedMilliseconds;
    if (_letterRoot case final root? when windowsVolumeGuid(root) != _volume) {
      throw const _Stopped('L’unità è stata scollegata o sostituita.');
    }
  }

  void _record(int id, String path, IssueKind kind, {int? code}) {
    _index?.markIssue(id, kind);
    _rememberIssue(path, kind, code: code);
  }

  void _rememberIssue(String path, IssueKind kind, {int? code}) {
    final count = issueCounts.update(
      kind,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
    if (count <= 20) issues.add(ScanIssue(path, kind, code: code));
  }

  String _metadata() => jsonEncode({
    'status': status.name,
    'volume': _volume,
    'finished': finishedAt!.millisecondsSinceEpoch,
    'examined': examined,
    'directories': directoryCount,
    'eligible': eligibleFiles,
    'measured': measuredFiles,
    'supported': allocationSupported,
    'volumeUsed': volumeUsedBytes,
    'elapsed': clock.elapsedMilliseconds,
    if (_journalMark case final mark?) ...{
      'journal': [mark.id, mark.next],
      'exclusions': [
        for (final entry in _excludedPaths.entries)
          if (windowsPath.isWithin(scope.toLowerCase(), entry.key))
            [
              windowsPath.relative(entry.key, from: scope.toLowerCase()),
              entry.value.name,
            ],
      ],
    },
    'counts': {for (final e in issueCounts.entries) e.key.name: e.value},
    'issues': [
      for (final issue in issues) [issue.path, issue.kind.name, issue.code],
    ],
  });

  Duration? _archivedElapsed;

  void _restore() {
    final data = jsonDecode(index.readMetadata()) as Map<String, dynamic>;
    status = ScanStatus.values.byName(data['status'] as String);
    _volume = data['volume'] as String?;
    finishedAt = DateTime.fromMillisecondsSinceEpoch(data['finished'] as int);
    examined = data['examined'] as int;
    directoryCount = data['directories'] as int;
    eligibleFiles = data['eligible'] as int;
    measuredFiles = data['measured'] as int;
    allocationSupported = data['supported'] as bool;
    volumeUsedBytes = data['volumeUsed'] as int?;
    _archivedElapsed = Duration(milliseconds: data['elapsed'] as int);
    for (final entry in (data['counts'] as Map<String, dynamic>).entries) {
      issueCounts[IssueKind.values.byName(entry.key)] = entry.value as int;
    }
    for (final entry in data['issues'] as List<dynamic>) {
      final fields = entry as List<dynamic>;
      issues.add(
        ScanIssue(
          fields[0] as String,
          IssueKind.values.byName(fields[1] as String),
          code: fields[2] as int?,
        ),
      );
    }
  }

  void publish() {
    if (closed) return;
    lastUpdateMs = clock.elapsedMilliseconds;
    final canUseAllocation =
        !_brokenIndex && allocationSupported && eligibleFiles == measuredFiles;
    final metric = canUseAllocation && request.metric != ScanMetric.logical
        ? ScanMetric.allocated
        : ScanMetric.logical;
    final store = _brokenIndex ? null : _index;
    final breadcrumbs = store?.breadcrumbs(request.folderId, metric) ?? [];
    if (breadcrumbs.isEmpty) {
      breadcrumbs.addAll(
        store?.breadcrumbs(0, metric) ??
            [
              ScanEntry(
                id: 0,
                name: scope,
                path: scope,
                directory: true,
                logicalBytes: 0,
                allocatedBytes: 0,
                metric: metric,
                modifiedMillis: null,
                pending: false,
                hasGaps: true,
                issue: null,
              ),
            ],
      );
    }
    final folder = breadcrumbs.last;
    final count = store?.childCount(folder.id) ?? 0;
    final offset = count == 0
        ? 0
        : request.offset.clamp(0, (count - 1) ~/ scanPageSize * scanPageSize);
    final sort = request.sort;
    final entries =
        store?.page(folder, offset, scanPageSize, sort: sort) ??
        const <ScanEntry>[];
    const mapLimit = scanMapSize + 1;
    final mapEntries = offset == 0 && sort == defaultScanSort
        ? entries.take(mapLimit).toList()
        : store?.page(folder, 0, mapLimit) ?? const <ScanEntry>[];
    job.out.send(
      ScanView(
        scanId: job.id,
        requestId: request.requestId,
        status: status,
        breadcrumbs: breadcrumbs,
        entries: entries,
        offset: offset,
        childCount: count,
        examined: store == null ? 0 : examined,
        elapsed: _archivedElapsed ?? clock.elapsed,
        directoryCount: store == null ? 0 : directoryCount,
        issueCounts: Map.of(issueCounts),
        issueSamples: List.of(issues),
        mapEntries: mapEntries,
        sort: sort,
        mapRanks: store?.ranks(folder, sort, mapEntries) ?? const {},
        allocationSupported: !_brokenIndex && allocationSupported,
        measuredFiles: measuredFiles,
        eligibleFiles: eligibleFiles,
        indexBytes: store?.sizeOnDisk(_filename) ?? 0,
        lowSpace: lowSpace,
        volumeUsedBytes: volumeUsedBytes,
        finishedAt: finishedAt,
        archiveFilename:
            store != null && (_promoted || job.restoreFilename != null)
            ? _filename
            : null,
        volumeIdentity: _volume,
        error: error,
      ),
    );
  }
}

class _Stopped implements Exception {
  const _Stopped(this.message);

  final String message;
}
