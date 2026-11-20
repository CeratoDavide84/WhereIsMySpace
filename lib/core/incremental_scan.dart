import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:win32/win32.dart';

import '../platform/ntfs_journal.dart';
import '../platform/windows_file_system.dart';
import '../storage/index_catalog.dart';
import '../storage/scan_index.dart';
import 'scan_model.dart';
import 'windows_path.dart';

class IncrementalResult {
  const IncrementalResult({
    this.snapshot,
    this.reason,
    this.journalGap = false,
    this.records = 0,
    this.directoriesRead = 0,
    this.entriesRead = 0,
  });

  final IndexedSnapshot? snapshot;
  final String? reason;
  final bool journalGap;
  final int records;
  final int directoriesRead;
  final int entriesRead;
}

Future<IncrementalResult> updateNtfsSnapshot(
  IndexedSnapshot snapshot,
  String scope,
  String catalogDirectory,
) => Isolate.run(() {
  try {
    return _update(snapshot, scope, IndexCatalog(catalogDirectory));
  } on JournalUnavailable catch (problem) {
    return IncrementalResult(reason: problem.reason);
  } on WindowsFileError catch (problem) {
    return IncrementalResult(
      reason:
          'Una cartella modificata non è leggibile (Windows ${problem.code}).',
    );
  } on DirectoryExcluded {
    return const IncrementalResult(
      reason: 'Un percorso è diventato un collegamento o un elemento offline.',
    );
  } on FileSystemException {
    return const IncrementalResult(
      reason: 'Impossibile preparare la copia locale dell’indice.',
    );
  } on SqliteException {
    return const IncrementalResult(
      reason: 'Impossibile aggiornare l’indice SQLite locale.',
    );
  }
});

IncrementalResult _update(
  IndexedSnapshot snapshot,
  String scope,
  IndexCatalog catalog,
) {
  final timer = Stopwatch()..start();
  final root = windowsPath.rootPrefix(scope);
  final volume = windowsVolumeGuid(root);
  if (volume == null ||
      volume.toLowerCase() != snapshot.volumeIdentity.toLowerCase() ||
      windowsFileSystem(root) != 'NTFS') {
    return const IncrementalResult(
      reason: 'Il volume NTFS della scansione non è disponibile.',
    );
  }
  final relative = volumeRelativePath(scope);
  final nativeScope = '$volume$relative';
  final source = ScanIndex.open(snapshot.filename, displayScope: scope);
  late final Map<String, dynamic> metadata;
  late final JournalReplay replay;
  late final _AffectedDirectories plan;
  late final Uint8List rootIdentity;
  late final Map<String, IssueKind> exclusions;
  late final Set<String> oldUnverified;
  try {
    metadata = jsonDecode(source.readMetadata()) as Map<String, dynamic>;
    if (metadata['journalGap'] == true) {
      return const IncrementalResult(reason: journalGapMessage);
    }
    final saved = metadata['journal'];
    if (saved is! List || saved.length != 2) {
      return const IncrementalResult(
        reason: 'Serve una prima scansione completa con questa versione.',
      );
    }
    rootIdentity = source.node(0)?.identity ?? Uint8List(0);
    _verifyScope(root, volume, relative, rootIdentity);
    exclusions = {
      for (final item in metadata['exclusions'] as List)
        windowsPath.join(scope, (item as List)[0] as String).toLowerCase():
            IssueKind.values.byName(item[1] as String),
    };
    final journal = NtfsJournal(volume);
    try {
      final original = (id: saved[0] as int, next: saved[1] as int);
      final progress = catalog.journalProgress(snapshot.filename);
      final baseline =
          progress != null &&
              progress.id == original.id &&
              progress.next >= original.next
          ? progress
          : original;
      plan = _AffectedDirectories(source, scope, volume, journal);
      oldUnverified =
          (metadata['unverifiedHardLinks'] as List?)?.cast<String>().toSet() ??
          <String>{};
      for (final value in oldUnverified) {
        plan.retryLink(base64Url.decode(value));
      }
      replay = journal.forEachFromArchive(
        baseline,
        snapshot.filename,
        plan.add,
      );
      plan.resolveLinks();
    } finally {
      journal.close();
    }
  } finally {
    source.close();
  }

  void verifyScope() => _verifyScope(root, volume, relative, rootIdentity);
  bool linkCoverageChanged() =>
      oldUnverified.length != plan.unverified.length ||
      !oldUnverified.containsAll(plan.unverified);
  final end = replay.end;
  final journalGap = !replay.continuous;
  if (plan.parents.isEmpty && !linkCoverageChanged()) {
    if (journalGap) {
      return const IncrementalResult(reason: journalGapMessage);
    }
    verifyScope();
    catalog.rememberJournal(snapshot.filename, end);
    return IncrementalResult(records: plan.records);
  }
  final storage = windowsPath.dirname(snapshot.filename);
  final available = windowsSpace(storage)?.available;
  if (available != null &&
      available < snapshot.indexBytes * 5 ~/ 4 + (128 << 20)) {
    return const IncrementalResult(
      reason: 'Spazio insufficiente per la copia temporanea dell’indice.',
    );
  }
  final wal = File('${snapshot.filename}-wal');
  if (wal.existsSync() && wal.lengthSync() > 0) {
    return const IncrementalResult(
      reason: 'L’indice salvato non è ancora consolidato.',
    );
  }
  final target = catalog.newFilename(dataDirectory: storage);
  var published = false;
  try {
    File(snapshot.filename).copySync(target);
    final index = ScanIndex.editCopy(target, displayScope: scope);
    try {
      index.begin();
      final edit = _DeltaEditor(index, scope, nativeScope, exclusions, plan);
      // Keep the initial journal cutoff. Later events remain eligible for
      // replay even if an individual directory was read after that cutoff.
      final journal = NtfsJournal(volume);
      try {
        edit.apply(journal);
        verifyScope();
        if (journalGap
            ? journal.latest().id != end.id
            : !journal.retains(end)) {
          throw const JournalUnavailable(
            'Il journal è cambiato durante l’aggiornamento.',
          );
        }
      } finally {
        journal.close();
      }
      if (!edit.changed && !linkCoverageChanged()) {
        if (journalGap) {
          return const IncrementalResult(reason: journalGapMessage);
        }
        catalog.rememberJournal(snapshot.filename, end);
        return IncrementalResult(
          records: plan.records,
          directoriesRead: edit.directoriesRead,
          entriesRead: edit.entriesRead,
        );
      }
      final stats = index.updatedStats();
      final finished = DateTime.now();
      final counts = stats['counts'] as Map<String, int>;
      final issues = stats['issues'] as List<List<Object?>>;
      if (journalGap) {
        index.markJournalGap();
        counts[IssueKind.journalGap.name] = 1;
        issues.add([scope, IssueKind.journalGap.name, null]);
      }
      if (plan.unverified.isNotEmpty) {
        final issue = IssueKind.unverifiedHardLink.name;
        counts[issue] = plan.unverified.length;
        issues.add([scope, issue, null]);
      }
      final status = counts.isEmpty
          ? ScanStatus.completed
          : ScanStatus.incomplete;
      final allocation = stats['measured'] == stats['eligible'];
      final space = scope == root && allocation ? windowsSpace(root) : null;
      index.finishDelta(
        jsonEncode({
          ...metadata,
          ...stats,
          'status': status.name,
          'finished': finished.millisecondsSinceEpoch,
          'elapsed': timer.elapsedMilliseconds,
          'volumeUsed': space == null ? null : space.total - space.free,
          'journal': [end.id, end.next],
          'journalGap': journalGap,
          'unverifiedHardLinks': plan.unverified.toList()..sort(),
          'incremental': [edit.directoriesRead, edit.entriesRead],
        }),
      );
      final updated = IndexedSnapshot(
        target,
        scope,
        finished,
        volumeIdentity: volume,
        profile: snapshot.profile,
        allocation: allocation,
        status: status,
        indexBytes: snapshotBytes(target),
      );
      published = catalog.promote(updated, expectedBaseline: snapshot.filename);
      if (!published) {
        return const IncrementalResult(
          reason: 'È già disponibile una scansione più recente.',
        );
      }
      try {
        catalog.prune();
      } on SqliteException {
        // The newly published index remains valid if reclamation must wait.
      }
      return IncrementalResult(
        snapshot: updated,
        journalGap: journalGap,
        records: plan.records,
        directoriesRead: edit.directoriesRead,
        entriesRead: edit.entriesRead,
      );
    } finally {
      index.close();
    }
  } finally {
    if (!published) IndexCatalog.discard(target);
  }
}

const journalGapMessage =
    'Journal NTFS incompleto. Rianalizza il perimetro per aggiornare tutte le voci.';

void _verifyScope(
  String root,
  String volume,
  String relative,
  Uint8List expected,
) {
  var native = volume;
  for (final part in windowsPath.split(relative)) {
    if (part.isEmpty) continue;
    native = windowsPath.join(native, part);
    if (checkWindowsDirectory(native) != null) {
      throw const JournalUnavailable('Il percorso della scansione è cambiato.');
    }
  }
  if (windowsVolumeGuid(root)?.toLowerCase() != volume.toLowerCase() ||
      ntfsIdKey(readNtfsDirectoryId(native)) != ntfsIdKey(expected)) {
    throw const JournalUnavailable(
      'La radice o il volume della scansione è cambiato.',
    );
  }
}

class _AffectedDirectories {
  _AffectedDirectories(this.index, this.scope, this.volume, this.journal);

  final ScanIndex index;
  final String scope;
  final String volume;
  final NtfsJournal journal;
  final parents = SplayTreeSet<int>();
  final security = <int>{};
  final _seenParents = <String>{};
  final _seenFiles = <String>{};
  final _seenSecurity = <String>{};
  final _links = <String, Uint8List>{};
  final unverified = <String>{};
  int records = 0;

  void _directory(Uint8List id) {
    if (!_seenParents.add(ntfsIdKey(id))) return;
    parents.addAll(
      index
          .identities(id, directory: true)
          .where(
            (dir) =>
                dir.issue != IssueKind.indexExcluded &&
                dir.issue != IssueKind.userExcluded,
          )
          .map((dir) => dir.id),
    );
  }

  void add(JournalChange change) {
    records++;
    _directory(change.parent);
    final key = ntfsIdKey(change.identity);
    if (change.directory) {
      if (change.securityChange && _seenSecurity.add(key)) {
        for (final dir in index.identities(change.identity, directory: true)) {
          if (dir.issue == null || dir.issue!.meansMissingData) {
            parents.add(dir.parent ?? dir.id);
            parents.add(dir.id);
            security.add(dir.id);
          }
        }
      } else if (change.reparseChange) {
        _directory(change.identity);
      }
    } else {
      if (change.hardLinkChange) _links[key] = change.identity;
      if (_seenFiles.add(key)) {
        parents.addAll(
          index
              .identities(change.identity, directory: false)
              .map((file) => file.parent!),
        );
      }
    }
  }

  void resolveLinks() {
    final root = windowsPath.rootPrefix(scope);
    for (final identity in _links.values) {
      try {
        for (final relative in journal.currentHardLinks(identity)) {
          final directory = windowsPath.dirname(
            windowsPath.join(root, relative.substring(1)),
          );
          if (directory.toLowerCase() == scope.toLowerCase() ||
              windowsPath.isWithin(
                scope.toLowerCase(),
                directory.toLowerCase(),
              )) {
            _directory(
              readNtfsDirectoryId('$volume${directory.substring(root.length)}'),
            );
          }
        }
      } on JournalUnavailable catch (error) {
        switch (error.code) {
          case ERROR_ACCESS_DENIED:
          case ERROR_INVALID_PARAMETER:
          case ERROR_SHARING_VIOLATION:
          case ERROR_FILE_NOT_FOUND:
          case ERROR_PATH_NOT_FOUND:
            unverified.add(base64Url.encode(identity));
          default:
            rethrow;
        }
      }
    }
  }

  void retryLink(Uint8List identity) {
    if (identity.length != 16) return;
    final key = ntfsIdKey(identity);
    _links[key] = identity;
    if (_seenFiles.add(key)) {
      parents.addAll(
        index
            .identities(identity, directory: false)
            .map((file) => file.parent!),
      );
    }
  }
}

class _DeltaEditor {
  _DeltaEditor(
    this.index,
    this.scope,
    this.nativeScope,
    this.exclusions,
    this.plan,
  ) : _lastId = index.lastId;

  final ScanIndex index;
  final String scope;
  final String nativeScope;
  final Map<String, IssueKind> exclusions;
  final _AffectedDirectories plan;
  final _changedParents = <int>{};
  final _fileIds = <String, Uint8List>{};
  int _lastId;
  int _removed = 0;
  int directoriesRead = 0;
  int entriesRead = 0;
  bool changed = false;

  static const _limit = 500000;
  static const _directoryLimit = 25000;
  void _checkBudget() {
    if (entriesRead + _removed > _limit || directoriesRead > _directoryLimit) {
      throw JournalUnavailable(
        'Troppe modifiche per l’aggiornamento incrementale '
        '($directoriesRead cartelle, ${entriesRead + _removed} voci).',
      );
    }
  }

  void apply(NtfsJournal journal) {
    while (plan.parents.isNotEmpty) {
      final id = plan.parents.first;
      plan.parents.remove(id);
      final node = index.node(id);
      if (node == null || node.issue != null) continue;
      _readDirectory(node);
    }
    _fileIds.addAll(plan._links);
    for (final identity in _fileIds.values) {
      _checkBudget();
      final aliases = index
          .identities(identity, directory: false)
          .where((item) => item.raw != null && item.issue == null)
          .toList();
      if (aliases.isEmpty) continue;
      // NTFS can expose stale sizes in an alias's directory entry. All
      // names share the current metadata returned by the underlying file.
      final live = aliases.length > 1 ? journal.hardLinkInfo(identity) : null;
      if (aliases.length > 1 && live == null) {
        plan.unverified.add(base64Url.encode(identity));
      }
      final original = aliases.reduce(
        (a, b) => index.pathOf(a.id).compareTo(index.pathOf(b.id)) <= 0 ? a : b,
      );
      for (final file in aliases) {
        if (live != null &&
            (file.logical != live.logical ||
                file.raw != live.allocated ||
                file.modified != live.modified)) {
          changed = true;
        }
        index.updateFile(
          file.id,
          logical: live?.logical ?? file.logical,
          raw: live?.allocated ?? file.raw,
          modified: live == null ? file.modified : live.modified,
          primary: file.id == original.id,
        );
        _changedParents.add(file.parent!);
      }
    }
    if (changed) index.recount(_changedParents);
  }

  void _readDirectory(IndexedNode parent) {
    directoriesRead++;
    _checkBudget();
    final path = index.pathOf(parent.id);
    final native = parent.id == 0
        ? nativeScope
        : windowsPath.join(
            nativeScope,
            windowsPath.relative(path, from: scope),
          );
    final saved = {
      for (final child in index.indexedChildren(parent.id, _limit + 1))
        child.name: child,
    };
    if (saved.length > _limit) {
      throw const JournalUnavailable(
        'La cartella modificata contiene troppe voci per l’aggiornamento incrementale.',
      );
    }
    final DirectoryCursor cursor;
    try {
      final expected = parent.identity;
      if (expected == null ||
          ntfsIdKey(readNtfsDirectoryId(native)) != ntfsIdKey(expected)) {
        throw const JournalUnavailable(
          'Una cartella è cambiata durante l’aggiornamento.',
          code: ERROR_PATH_NOT_FOUND,
        );
      }
      cursor = openNtfsCursor(native);
    } on JournalUnavailable catch (error) {
      _unreadable(parent, saved.values, _folderIssue(error.code));
      return;
    } on DirectoryExcluded catch (error) {
      _unreadable(parent, saved.values, error.kind);
      return;
    } on WindowsFileError catch (error) {
      _unreadable(parent, saved.values, _folderIssue(error.code));
      return;
    }
    try {
      while (true) {
        final entry = cursor.next();
        if (entry == null) break;
        entriesRead++;
        _checkBudget();
        final childPath = windowsPath.join(path, entry.name);
        final issue = entry.directory
            ? exclusions[childPath.toLowerCase()] ?? entry.issue
            : entry.issue;
        final identity = issue == null ? entry.identity : null;
        if (issue == null && identity == null) {
          throw const JournalUnavailable(
            'Identità NTFS mancante per una voce modificata.',
          );
        }
        final prior = saved.remove(entry.name);
        if (prior != null &&
            entry.directory &&
            issue == null &&
            prior.issue?.meansMissingData == true &&
            !plan.security.contains(prior.id) &&
            !plan.security.contains(parent.id) &&
            _identityKey(prior.identity) == _identityKey(identity)) {
          // The parent's listing can name a directory whose contents remain
          // inaccessible. Keep the archived coverage until its ACL changes.
          continue;
        }
        final same =
            prior != null &&
            prior.directory == entry.directory &&
            prior.issue == issue &&
            _identityKey(prior.identity) == _identityKey(identity);
        if (same && prior.directory) {
          if (issue == null && prior.modified != entry.modifiedMillis) {
            index.updateModified(prior.id, entry.modifiedMillis);
            changed = true;
          }
          if (issue == null && plan.security.contains(parent.id)) {
            plan.parents.add(prior.id);
            plan.security.add(prior.id);
          }
          continue;
        }
        if (same &&
            prior.logical == entry.bytes &&
            prior.raw == entry.allocated &&
            prior.modified == entry.modifiedMillis) {
          continue;
        }
        if (prior != null) _remove(prior);
        final node = (
          id: ++_lastId,
          parent: parent.id,
          name: entry.name,
          directory: entry.directory,
          logical: issue == null ? entry.bytes : 0,
          raw: entry.allocated,
          modified: entry.modifiedMillis,
          issue: issue,
          identity: identity,
        );
        index.insertDelta(node);
        changed = true;
        _changedParents.add(parent.id);
        _recordFile(node);
        if (node.directory && issue == null) plan.parents.add(node.id);
      }
      for (final gone in saved.values) {
        _remove(gone);
      }
    } finally {
      cursor.close();
    }
  }

  IssueKind _folderIssue(int? code) => switch (code) {
    ERROR_ACCESS_DENIED => IssueKind.denied,
    ERROR_FILE_NOT_FOUND ||
    ERROR_PATH_NOT_FOUND ||
    ERROR_DIRECTORY => IssueKind.missing,
    _ => throw JournalUnavailable(
      'Una cartella modificata non è leggibile (Windows $code).',
    ),
  };

  void _unreadable(
    IndexedNode parent,
    Iterable<IndexedNode> children,
    IssueKind issue,
  ) {
    if (parent.id == 0) {
      throw const JournalUnavailable(
        'La radice della scansione non è più leggibile.',
      );
    }
    for (final child in children) {
      _remove(child);
    }
    index.markIssue(parent.id, issue);
    _changedParents.add(parent.id);
    changed = true;
  }

  void _remove(IndexedNode node) {
    if (node.directory) {
      final removed = index.branchNodes(
        node.id,
        _limit - entriesRead - _removed + 1,
      );
      _removed += removed.length;
      _checkBudget();
      for (final item in removed) {
        _recordFile(item);
      }
      index.dropBranch(node.id);
    } else {
      _removed++;
      _checkBudget();
      _recordFile(node);
      index.dropFile(node.id);
    }
    _changedParents.add(node.parent!);
    changed = true;
  }

  void _recordFile(IndexedNode node) {
    if (node.identity case final id? when !node.directory) {
      _fileIds[ntfsIdKey(id)] = id;
    }
  }
}

String? _identityKey(Uint8List? id) => id == null ? null : ntfsIdKey(id);
