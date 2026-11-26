import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/scan_model.dart';
import '../core/windows_path.dart';

String defaultIndexDirectory() {
  final env = Platform.environment;
  final home = env['HOME'] ?? Directory.systemTemp.path;
  final data = Platform.isWindows
      ? env['LOCALAPPDATA'] ?? Directory.systemTemp.path
      : Platform.isMacOS
      ? p.join(home, 'Library', 'Application Support')
      : env['XDG_DATA_HOME'] ?? p.join(home, '.local', 'share');
  return p.join(data, 'WhereIsMySpace', 'index');
}

String get localFolderIdentity => 'local-folder:${Platform.operatingSystem}';

Future<List<IndexedSnapshot>> findScanHistory(String directory) =>
    Isolate.run(() => IndexCatalog(directory).history());

Future<IndexedSnapshot?> findLatestIndex(String directory) =>
    Isolate.run(() => IndexCatalog(directory).latest());

typedef ArchivedLocation = ({String filename, int folderId});

Future<ArchivedLocation?> loadArchivedLocation(String directory) =>
    Isolate.run(() => IndexCatalog(directory).readLocation());

Future<void> saveArchivedLocation(
  String directory,
  ArchivedLocation location,
) => Isolate.run(() => IndexCatalog(directory).rememberLocation(location));

String volumeRelativePath(String path) {
  final style = pathForScope(path);
  final normalized = style.normalize(path);
  return normalized.substring(style.rootPrefix(normalized).length);
}

String snapshotKey(String volume, String scope, String profile) =>
    jsonEncode([volume.toLowerCase(), volumeRelativePath(scope), profile]);

class IndexedSnapshot {
  const IndexedSnapshot(
    this.filename,
    this.scope,
    this.finishedAt, {
    required this.volumeIdentity,
    required this.profile,
    required this.allocation,
    required this.status,
    required this.indexBytes,
    this.available = true,
  });

  final String filename;
  final String scope;
  final DateTime finishedAt;
  final String volumeIdentity;
  final String profile;
  final bool allocation;
  final ScanStatus status;
  final int indexBytes;
  final bool available;

  String get key => snapshotKey(volumeIdentity, scope, profile);
  String get relativeRoot => volumeRelativePath(scope);
  bool get entireVolume => relativeRoot.isEmpty;
  String onDrive(String root) => relativeRoot.isEmpty
      ? root
      : pathForScope(scope).join(root, relativeRoot);
}

class IndexCatalog {
  const IndexCatalog(this.directory);

  final String directory;
  String get _catalogFile => p.join(directory, 'catalog.sqlite');
  static final _scanFile = RegExp(r'^scan-[0-9]+-[0-9]+\.sqlite$');

  String newFilename({String? dataDirectory}) {
    final target = dataDirectory ?? directory;
    Directory(target).createSync(recursive: true);
    final time = DateTime.now().microsecondsSinceEpoch;
    final nonce = Random.secure().nextInt(1 << 32);
    return p.join(target, 'scan-$time-$nonce.sqlite');
  }

  IndexedSnapshot? latest() =>
      history().where((item) => item.available).firstOrNull;

  ArchivedLocation? readLocation() {
    if (!File(_catalogFile).existsSync()) return null;
    final db = sqlite3.open(_catalogFile, mode: OpenMode.readOnly);
    try {
      db.execute('PRAGMA busy_timeout=1500');
      if (!_hasTable(db, 'last_location')) return null;
      final row = db
          .select('SELECT path,folder FROM last_location WHERE id=1')
          .firstOrNull;
      if (row == null) return null;
      return (filename: row['path'] as String, folderId: row['folder'] as int);
    } finally {
      db.close();
    }
  }

  void rememberLocation(ArchivedLocation location) {
    if (!File(_catalogFile).existsSync()) return;
    final db = sqlite3.open(_catalogFile);
    try {
      db.execute('PRAGMA busy_timeout=1500');
      db.execute('''
        CREATE TABLE IF NOT EXISTS last_location(
          id INTEGER PRIMARY KEY, path TEXT NOT NULL, folder INTEGER NOT NULL
        )
      ''');
      db.execute('INSERT OR REPLACE INTO last_location VALUES (1,?,?)', [
        location.filename,
        location.folderId,
      ]);
    } finally {
      db.close();
    }
  }

  List<IndexedSnapshot> history() {
    if (!File(_catalogFile).existsSync()) return [];
    final db = sqlite3.open(_catalogFile, mode: OpenMode.readOnly);
    try {
      db.execute('PRAGMA busy_timeout=1500');
      if (!_hasTable(db, 'snapshots')) return [?_legacy(db)];
      return db
          .select('SELECT * FROM snapshots ORDER BY finished DESC, path DESC')
          .map(_read)
          .toList();
    } finally {
      db.close();
    }
  }

  ({int id, int next})? journalProgress(String filename) {
    final db = sqlite3.open(_catalogFile, mode: OpenMode.readOnly);
    try {
      db.execute('PRAGMA busy_timeout=1500');
      if (!_hasTable(db, 'journal_progress')) return null;
      final row = db.select(
        'SELECT journal,position FROM journal_progress WHERE path=?',
        [filename],
      ).firstOrNull;
      return row == null
          ? null
          : (id: row['journal'] as int, next: row['position'] as int);
    } finally {
      db.close();
    }
  }

  void rememberJournal(String filename, ({int id, int next}) mark) {
    final db = sqlite3.open(_catalogFile);
    try {
      db.execute('PRAGMA busy_timeout=1500');
      db.execute('''
        CREATE TABLE IF NOT EXISTS journal_progress(
          path TEXT PRIMARY KEY, journal INTEGER NOT NULL, position INTEGER NOT NULL
        )
      ''');
      db.execute(
        '''
        INSERT INTO journal_progress SELECT ?,?,? WHERE EXISTS(SELECT 1 FROM snapshots WHERE path=?)
        ON CONFLICT(path) DO UPDATE SET position=max(journal_progress.position,excluded.position)
        WHERE journal_progress.journal=excluded.journal
      ''',
        [filename, mark.id, mark.next, filename],
      );
    } finally {
      db.close();
    }
  }

  bool promote(IndexedSnapshot snapshot, {String? expectedBaseline}) {
    Directory(directory).createSync(recursive: true);
    final db = sqlite3.open(_catalogFile);
    try {
      db.execute('PRAGMA busy_timeout=1500');
      db.execute('BEGIN IMMEDIATE');
      try {
        if (!_hasTable(db, 'snapshots')) {
          final legacy = _legacy(db);
          db.execute('''
            CREATE TABLE snapshots(
              path TEXT PRIMARY KEY, scope TEXT NOT NULL, finished INTEGER NOT NULL,
              scope_key TEXT NOT NULL, volume TEXT NOT NULL, profile TEXT NOT NULL,
              allocation INTEGER NOT NULL, status TEXT NOT NULL, bytes INTEGER NOT NULL
            );
            CREATE INDEX snapshots_scope ON snapshots(scope_key,finished DESC,path DESC);
            CREATE TABLE retired_paths(path TEXT PRIMARY KEY);
          ''');
          if (legacy != null) _insert(db, legacy);
          if (_hasTable(db, 'retired')) {
            for (final row in db.select('SELECT filename FROM retired')) {
              final name = row['filename'] as String;
              if (_scanFile.hasMatch(name)) {
                db.execute('INSERT OR IGNORE INTO retired_paths VALUES (?)', [
                  p.join(directory, name),
                ]);
              }
            }
          }
        }
        if (expectedBaseline != null &&
            db.select(
                  'SELECT path FROM snapshots WHERE scope_key=? ORDER BY finished DESC,path DESC LIMIT 1',
                  [snapshot.key],
                ).firstOrNull?['path'] !=
                expectedBaseline) {
          db.execute('ROLLBACK');
          return false;
        }
        _insert(db, snapshot);
        db.execute(
          '''
          INSERT OR IGNORE INTO retired_paths
          SELECT path FROM snapshots WHERE scope_key=?
          ORDER BY finished DESC,path DESC LIMIT -1 OFFSET 2
        ''',
          [snapshot.key],
        );
        db.execute(
          '''
          DELETE FROM snapshots WHERE scope_key=? AND path NOT IN (
            SELECT path FROM snapshots WHERE scope_key=?
            ORDER BY finished DESC,path DESC LIMIT 2
          )
        ''',
          [snapshot.key, snapshot.key],
        );
        if (_hasTable(db, 'journal_progress')) {
          db.execute(
            'DELETE FROM journal_progress WHERE path NOT IN (SELECT path FROM snapshots)',
          );
        }
        db.execute('COMMIT');
        return true;
      } catch (_) {
        if (!db.autocommit) db.execute('ROLLBACK');
        rethrow;
      }
    } finally {
      db.close();
    }
  }

  static bool _hasTable(Database db, String name) => db.select(
    'SELECT 1 FROM sqlite_master WHERE type=? AND name=?',
    ['table', name],
  ).isNotEmpty;

  IndexedSnapshot? _legacy(Database db) {
    if (!_hasTable(db, 'latest')) return null;
    final row = db
        .select('SELECT filename,scope,finished FROM latest WHERE id=1')
        .firstOrNull;
    if (row == null) return null;
    final name = row['filename'] as String;
    if (!_scanFile.hasMatch(name)) return null;
    final path = p.join(directory, name);
    if (!File(path).existsSync()) return null;
    final archive = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      final info = jsonDecode(
        archive.select('SELECT json FROM metadata').single['json'] as String,
      ) as Map<String, dynamic>;
      if (info['volume'] is! String) return null;
      return IndexedSnapshot(
        path,
        row['scope'] as String,
        DateTime.fromMillisecondsSinceEpoch(row['finished'] as int),
        volumeIdentity: info['volume'] as String,
        profile: 'windows|[]',
        allocation:
            info['supported'] == true && info['measured'] == info['eligible'],
        status: ScanStatus.values.byName(info['status'] as String),
        indexBytes: snapshotBytes(path),
      );
    } finally {
      archive.close();
    }
  }

  static IndexedSnapshot _read(Row row) {
    final path = row['path'] as String;
    return IndexedSnapshot(
      path,
      row['scope'] as String,
      DateTime.fromMillisecondsSinceEpoch(row['finished'] as int),
      volumeIdentity: row['volume'] as String,
      profile: row['profile'] as String,
      allocation: row['allocation'] == 1,
      status: ScanStatus.values.byName(row['status'] as String),
      indexBytes: row['bytes'] as int,
      available:
          _scanFile.hasMatch(p.basename(path)) && File(path).existsSync(),
    );
  }

  static void _insert(Database db, IndexedSnapshot item) =>
      db.execute('INSERT INTO snapshots VALUES (?,?,?,?,?,?,?,?,?)', [
        item.filename,
        item.scope,
        item.finishedAt.millisecondsSinceEpoch,
        item.key,
        item.volumeIdentity,
        item.profile,
        item.allocation ? 1 : 0,
        item.status.name,
        item.indexBytes,
      ]);

  void prune() {
    if (!File(_catalogFile).existsSync()) return;
    final db = sqlite3.open(_catalogFile);
    try {
      db.execute('PRAGMA busy_timeout=1500');
      if (!_hasTable(db, 'retired_paths')) return;
      for (final row in db.select(
        'SELECT path FROM retired_paths WHERE path NOT IN (SELECT path FROM snapshots)',
      )) {
        final target = row['path'] as String;
        if (discard(target)) {
          db.execute('DELETE FROM retired_paths WHERE path=?', [target]);
        }
      }
    } finally {
      db.close();
    }
  }

  static bool discard(String filename) {
    if (!_scanFile.hasMatch(p.basename(filename)) ||
        !Directory(p.dirname(filename)).existsSync()) {
      return false;
    }
    for (final suffix in const ['', '-wal', '-shm', '-usn']) {
      final file = File('$filename$suffix');
      try {
        if (file.existsSync()) file.deleteSync();
      } on FileSystemException {
        return false;
      }
    }
    return true;
  }
}

int snapshotBytes(String? filename) {
  if (filename == null) return 0;
  var bytes = 0;
  for (final suffix in const ['', '-wal', '-shm']) {
    final stat = File('$filename$suffix').statSync();
    if (stat.type == FileSystemEntityType.file) bytes += stat.size;
  }
  return bytes;
}
