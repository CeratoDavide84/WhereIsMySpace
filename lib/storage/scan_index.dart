import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../core/scan_model.dart';
import '../core/windows_path.dart';

typedef ArchivedChild = ({
  int id,
  bool directory,
  int logical,
  int? modified,
  IssueKind? issue,
  Uint8List? identity,
});

typedef IndexedNode = ({
  int id,
  int? parent,
  String name,
  bool directory,
  int logical,
  int? raw,
  int? modified,
  IssueKind? issue,
  Uint8List? identity,
});

class ScanIndex {
  ScanIndex.create(String? filename, String scope)
    : displayScope = null,
      _db = filename == null ? sqlite3.openInMemory() : sqlite3.open(filename) {
    try {
      _db.execute('PRAGMA cache_size = -12288');
      if (filename != null) {
        _db.execute('PRAGMA journal_mode = WAL');
        _db.execute('PRAGMA synchronous = NORMAL');
      }
      _db.execute(_schema);
      _db.execute(
        'INSERT INTO nodes(id,name,dir,pending,queued) VALUES(0,?,1,1,1)',
        [scope],
      );
    } catch (_) {
      _db.close();
      rethrow;
    }
  }

  ScanIndex.open(String filename, {this.displayScope})
    : _db = sqlite3.open(filename, mode: OpenMode.readOnly);

  ScanIndex.editCopy(String filename, {required this.displayScope})
    : _db = sqlite3.open(filename) {
    _db.execute('PRAGMA synchronous = FULL');
  }

  final String? displayScope;
  final Database _db;
  final _statements = <String, PreparedStatement>{};
  var _writing = false;

  static const _schema = '''
    CREATE TABLE nodes(
      id INTEGER PRIMARY KEY,
      parent INTEGER,
      name TEXT NOT NULL,
      dir INTEGER NOT NULL,
      logical INTEGER NOT NULL DEFAULT 0,
      allocated INTEGER NOT NULL DEFAULT 0,
      raw_allocated INTEGER,
      modified INTEGER,
      pending INTEGER NOT NULL DEFAULT 0,
      queued INTEGER NOT NULL DEFAULT 0,
      gaps INTEGER NOT NULL DEFAULT 0,
      missing_data INTEGER NOT NULL DEFAULT 0,
      issue INTEGER,
      file_id BLOB,
      attributed INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX children_logical ON nodes(parent, logical DESC, name, id);
    CREATE INDEX children_allocated ON nodes(parent, allocated DESC, name, id);
    CREATE INDEX children_by_name ON nodes(parent,name,dir);
    CREATE INDEX pending_directories ON nodes(id) WHERE queued=1;
    CREATE INDEX identities ON nodes(file_id, attributed DESC, id) WHERE file_id IS NOT NULL;
    CREATE INDEX node_issues ON nodes(issue) WHERE issue IS NOT NULL;
    CREATE TABLE metadata(json TEXT NOT NULL);
  ''';

  PreparedStatement _query(String sql) =>
      _statements.putIfAbsent(sql, () => _db.prepare(sql));

  void begin() {
    if (_writing) return;
    _db.execute('BEGIN IMMEDIATE');
    _writing = true;
  }

  void commit() {
    if (!_writing) return;
    _db.execute('COMMIT');
    _writing = false;
  }

  void rollback() {
    if (!_writing) return;
    if (!_db.autocommit) _db.execute('ROLLBACK');
    _writing = false;
  }

  int? takeDirectory() {
    final next = _query(
      'SELECT id FROM nodes WHERE queued=1 ORDER BY id LIMIT 1',
    ).select();
    if (next.isEmpty) return null;
    final id = next.single['id'] as int;
    _query('UPDATE nodes SET queued=0 WHERE id=?').execute([id]);
    return id;
  }

  void addDirectory(
    int id,
    int parent,
    String name,
    int? modified,
    IssueKind? issue, {
    Uint8List? fileId,
  }) {
    final pending = issue == null ? 1 : 0;
    _insert(
      id,
      parent,
      name,
      true,
      0,
      0,
      modified,
      issue,
      fileId,
      false,
      pending,
    );
  }

  /// Returns the contribution added to this parent. If a lexicographically
  /// earlier pathname is encountered, transfer the old contribution first.
  int addFile(
    int id,
    int parent,
    String parentPath,
    String name,
    int bytes,
    int? allocation,
    int? modified,
    IssueKind? issue,
    Uint8List? fileId,
  ) {
    var attributed = fileId != null && allocation != null;
    if (attributed) {
      final previous = _query(
        'SELECT id,parent,allocated FROM nodes WHERE file_id=? AND attributed=1 LIMIT 1',
      ).select([fileId]);
      if (previous.isNotEmpty) {
        final old = previous.single;
        final oldId = old['id'] as int;
        attributed =
            pathForScope(parentPath)
                .join(parentPath, name)
                .compareTo(pathOf(oldId)) <
            0;
        if (attributed) {
          _query('UPDATE nodes SET allocated=0, attributed=0 WHERE id=?')
              .execute([oldId]);
          adjust(old['parent'] as int, allocated: -(old['allocated'] as int));
        }
      }
    }
    final contribution = attributed ? allocation! : 0;
    _insert(
      id,
      parent,
      name,
      false,
      bytes,
      contribution,
      modified,
      issue,
      fileId,
      attributed,
      0,
      raw: allocation,
    );
    return contribution;
  }

  void _insert(
    int id,
    int parent,
    String name,
    bool dir,
    int logical,
    int allocated,
    int? modified,
    IssueKind? issue,
    Uint8List? fileId,
    bool attributed,
    int pending, {
    int? raw,
  }) {
    _query('''
      INSERT INTO nodes(id,parent,name,dir,logical,allocated,modified,pending,queued,gaps,missing_data,issue,file_id,attributed,raw_allocated)
      VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
    ''').execute([
      id,
      parent,
      name,
      dir ? 1 : 0,
      logical,
      allocated,
      modified,
      pending,
      pending,
      issue == null ? 0 : 1,
      issue?.meansMissingData == true ? 1 : 0,
      issue?.index,
      fileId,
      attributed ? 1 : 0,
      raw,
    ]);
  }

  void setRootIdentity(Uint8List identity) =>
      _query('UPDATE nodes SET file_id=? WHERE id=0').execute([identity]);

  IndexedNode _node(Row row) {
    final issue = row['issue'] as int?;
    return (
      id: row['id'] as int,
      parent: row['parent'] as int?,
      name: row['name'] as String,
      directory: row['dir'] == 1,
      logical: row['logical'] as int,
      raw: row['raw_allocated'] as int?,
      modified: row['modified'] as int?,
      issue: issue == null ? null : IssueKind.values[issue],
      identity: row['file_id'] as Uint8List?,
    );
  }

  IndexedNode? node(int id) =>
      _query('SELECT * FROM nodes WHERE id=?')
          .select([id])
          .map(_node)
          .firstOrNull;

  List<IndexedNode> identities(Uint8List identity, {required bool directory}) =>
      _query('SELECT * FROM nodes WHERE file_id=? AND dir=?')
          .select([identity, directory ? 1 : 0])
          .map(_node)
          .toList();

  List<IndexedNode> indexedChildren(int parent, int limit) =>
      _query('SELECT * FROM nodes WHERE parent=? LIMIT ?')
          .select([parent, limit])
          .map(_node)
          .toList();

  int get lastId =>
      _query('SELECT max(id) AS id FROM nodes').select().single['id'] as int;

  void insertDelta(IndexedNode node) => _insert(
    node.id,
    node.parent!,
    node.name,
    node.directory,
    node.logical,
    0,
    node.modified,
    node.issue,
    node.identity,
    false,
    0,
    raw: node.raw,
  );

  void updateModified(int id, int? modified) =>
      _query('UPDATE nodes SET modified=? WHERE id=?').execute([modified, id]);

  static const _descendants = '''
    WITH RECURSIVE branch(id) AS (
      SELECT id FROM nodes WHERE id=?
      UNION ALL
      SELECT n.id FROM nodes n JOIN branch b ON n.parent=b.id
    )
  ''';

  // Keep the branch as the outer loop so SQLite looks up only its row IDs.
  List<IndexedNode> branchNodes(int id, int limit) => _query(
    '$_descendants SELECT n.* FROM branch b CROSS JOIN nodes n ON n.id=b.id LIMIT ?',
  ).select([id, limit]).map(_node).toList();

  void dropFile(int id) =>
      _query('DELETE FROM nodes WHERE id=? AND dir=0').execute([id]);

  void dropBranch(int id) => _query(
    '$_descendants DELETE FROM nodes WHERE id IN (SELECT id FROM branch)',
  ).execute([id]);

  void updateFile(
    int id, {
    required int logical,
    required int? raw,
    required int? modified,
    required bool primary,
  }) => _query(
    '''
    UPDATE nodes SET logical=?,raw_allocated=?,modified=?,allocated=?,attributed=? WHERE id=?
  ''',
  ).execute([logical, raw, modified, primary ? raw : 0, primary ? 1 : 0, id]);

  void recount(Set<int> parents) {
    _db.execute(
      'CREATE TEMP TABLE IF NOT EXISTS changed_parents(id INTEGER PRIMARY KEY)',
    );
    _db.execute('DELETE FROM changed_parents');
    for (final id in parents) {
      _query('INSERT INTO changed_parents VALUES (?)').execute([id]);
    }
    final ids = _db.select('''
      WITH RECURSIVE affected(id,parent) AS (
        SELECT n.id,n.parent FROM changed_parents d CROSS JOIN nodes n ON n.id=d.id
        UNION
        SELECT n.id,n.parent FROM nodes n JOIN affected a ON a.parent=n.id
      )
      SELECT id FROM affected ORDER BY id DESC
    ''');
    // Every parent keeps its original ID, and newly inserted children have
    // higher IDs. Visit the changed directories before their ancestors.
    for (final row in ids) {
      final id = row['id'] as int;
      _query('''
        WITH totals AS (
          SELECT coalesce(sum(logical),0) AS logical,coalesce(sum(allocated),0) AS allocated,
            coalesce(max(gaps),0) AS gaps,coalesce(max(missing_data),0) AS missing
          FROM nodes WHERE parent=?
        )
        UPDATE nodes SET (logical,allocated,gaps,missing_data) =
          (SELECT totals.logical,totals.allocated,max(totals.gaps,nodes.issue IS NOT NULL),
            max(totals.missing,coalesce(nodes.issue IN (0,1,4),0)) FROM totals)
        WHERE id=?
      ''').execute([id, id]);
    }
  }

  Map<String, Object?> updatedStats() {
    final totals = _db.select('''
      SELECT count(*)-1 AS examined, sum(dir)-1 AS directories,
        sum(dir=0 AND issue IS NULL) AS eligible,
        sum(dir=0 AND issue IS NULL AND raw_allocated IS NOT NULL) AS measured
      FROM nodes
    ''').single;
    final counts = <String, int>{};
    final issues = <List<Object?>>[];
    for (final row in _db.select(
      'SELECT issue,count(*) AS count FROM nodes WHERE issue IS NOT NULL GROUP BY issue',
    )) {
      final issue = IssueKind.values[row['issue'] as int];
      counts[issue.name] = row['count'] as int;
      for (final sample in _query(
        'SELECT id FROM nodes WHERE issue=? LIMIT 20',
      ).select([issue.index])) {
        issues.add([pathOf(sample['id'] as int), issue.name, null]);
      }
    }
    return {...totals, 'counts': counts, 'issues': issues};
  }

  static const _ancestors = '''
    WITH RECURSIVE ancestors(id,parent) AS (
      SELECT id,parent FROM nodes WHERE id=?
      UNION ALL
      SELECT n.id,n.parent FROM nodes n JOIN ancestors a ON n.id=a.parent
    )
  ''';

  void adjust(
    int id, {
    int logical = 0,
    int allocated = 0,
    int pending = 0,
    bool gaps = false,
    bool missing = false,
  }) {
    if (logical == 0 && allocated == 0 && pending == 0 && !gaps && !missing) {
      return;
    }
    _query(
      '''
      $_ancestors UPDATE nodes
      SET logical=logical+?, allocated=allocated+?, pending=pending+?,
        gaps=max(gaps,?), missing_data=max(missing_data,?)
      WHERE id IN (SELECT id FROM ancestors)
    ''',
    ).execute([id, logical, allocated, pending, gaps ? 1 : 0, missing ? 1 : 0]);
  }

  void markIssue(int id, IssueKind issue) {
    _query('UPDATE nodes SET issue=? WHERE id=?').execute([issue.index, id]);
    adjust(id, gaps: true, missing: issue.meansMissingData);
  }

  void markJournalGap() =>
      _db.execute('UPDATE nodes SET missing_data=1,gaps=1 WHERE id=0');

  List<Row> _chain(int id) => _query('''
    WITH RECURSIVE chain AS (
      SELECT *, 0 AS depth FROM nodes WHERE id=?
      UNION ALL
      SELECT n.*, c.depth+1 FROM nodes n JOIN chain c ON n.id=c.parent
    )
    SELECT * FROM chain ORDER BY depth DESC
  ''').select([id]);

  String pathOf(int id) {
    final parts = _chain(id)
        .map(
          (row) => row['id'] == 0 && displayScope != null
              ? displayScope!
              : row['name'] as String,
        )
        .toList();
    return parts.isEmpty ? '' : pathForScope(parts.first).joinAll(parts);
  }

  List<ScanEntry> breadcrumbs(int id, ScanMetric metric) {
    final result = <ScanEntry>[];
    for (final row in _chain(id)) {
      final name = result.isEmpty && displayScope != null
          ? displayScope!
          : row['name'] as String;
      final path = result.isEmpty
          ? name
          : pathForScope(result.first.path).join(result.last.path, name);
      result.add(_entry(row, path, metric));
    }
    return result;
  }

  int childCount(int id) =>
      _query('SELECT count(*) AS count FROM nodes WHERE parent=?')
              .select([id])
              .single['count']
          as int;

  ArchivedChild? childMetadata(int parent, String name) {
    final row = _query('''
      SELECT id,dir,logical,modified,issue,file_id
      FROM nodes WHERE parent=? AND name=? LIMIT 1
    ''').select([parent, name]).firstOrNull;
    if (row == null) return null;
    final issue = row['issue'] as int?;
    return (
      id: row['id'] as int,
      directory: row['dir'] == 1,
      logical: row['logical'] as int,
      modified: row['modified'] as int?,
      issue: issue == null ? null : IssueKind.values[issue],
      identity: row['file_id'] as Uint8List?,
    );
  }

  bool hasChildCount(int parent, int expected) =>
      _query(
        'SELECT count(*) AS count FROM (SELECT id FROM nodes WHERE parent=? LIMIT ?)',
      ).select([parent, expected + 1]).single['count'] ==
      expected;

  String _childOrder(ScanMetric metric, ScanSort sort) {
    final size = metric == ScanMetric.allocated ? 'allocated' : 'logical';
    final direction = sort.ascending ? 'ASC' : 'DESC';
    return switch (sort.column) {
      ScanSortColumn.name => 'name COLLATE NOCASE $direction, name, id',
      ScanSortColumn.modified => 'modified $direction NULLS LAST, name, id',
      ScanSortColumn.size ||
      ScanSortColumn.ratio => '$size $direction, name, id',
    };
  }

  List<ScanEntry> page(
    ScanEntry folder,
    int offset,
    int limit, {
    ScanSort sort = defaultScanSort,
  }) {
    final rows = _query('''
      SELECT n.*, n.dir=0 AND n.file_id IS NOT NULL AND EXISTS (
        SELECT 1 FROM nodes a WHERE a.file_id=n.file_id AND a.id<>n.id
      ) AS shared
      FROM nodes n WHERE n.parent=?
      ORDER BY ${_childOrder(folder.metric, sort)} LIMIT ? OFFSET ?
    ''').select([folder.id, limit, offset]);
    return rows
        .map(
          (row) => _entry(
            row,
            pathForScope(folder.path).join(folder.path, row['name'] as String),
            folder.metric,
          ),
        )
        .toList();
  }

  Map<int, int> ranks(
    ScanEntry folder,
    ScanSort sort,
    List<ScanEntry> entries,
  ) {
    if (entries.isEmpty) return const {};
    final order = _childOrder(folder.metric, sort);
    if (order == _childOrder(folder.metric, defaultScanSort)) return const {};
    final ids = List.filled(entries.length, '?').join(',');
    final rows = _query('''
      SELECT id, rank FROM (
        SELECT id, row_number() OVER (ORDER BY $order) - 1 AS rank
        FROM nodes WHERE parent=?
      ) WHERE id IN ($ids)
    ''').select([folder.id, ...entries.map((entry) => entry.id)]);
    return {for (final row in rows) row['id'] as int: row['rank'] as int};
  }

  ScanEntry _entry(Row row, String path, ScanMetric metric) => ScanEntry(
    id: row['id'] as int,
    name: row['id'] == 0 && displayScope != null
        ? displayScope!
        : row['name'] as String,
    path: path,
    directory: row['dir'] == 1,
    logicalBytes: row['logical'] as int,
    allocatedBytes: row['allocated'] as int,
    metric: metric,
    modifiedMillis: row['modified'] as int?,
    pending: (row['pending'] as int) > 0,
    hasGaps: row['gaps'] == 1,
    issue: row['issue'] == null ? null : IssueKind.values[row['issue'] as int],
    hardLink: row.keys.contains('shared') && row['shared'] == 1,
    attributed: row['attributed'] == 1,
    fileIdentity: row['file_id'] as Uint8List?,
  );

  List<ScanAlias> aliases(int id) {
    final rows = _query('''
      SELECT id,attributed FROM nodes
      WHERE dir=0 AND file_id=(SELECT file_id FROM nodes WHERE id=? AND dir=0)
      ORDER BY attributed DESC,id
    ''').select([id]);
    return rows
        .map(
          (row) => ScanAlias(pathOf(row['id'] as int), row['attributed'] == 1),
        )
        .toList()
      ..sort((a, b) {
        if (a.attributed != b.attributed) return a.attributed ? -1 : 1;
        return a.path.compareTo(b.path);
      });
  }

  void saveMetadata(String json) {
    commit();
    _db.execute('PRAGMA synchronous = FULL');
    _db.execute('INSERT INTO metadata(json) VALUES (?)', [json]);
    _db.select('PRAGMA wal_checkpoint(TRUNCATE)');
  }

  void finishDelta(String json) {
    _db.execute('DELETE FROM metadata');
    _db.execute('INSERT INTO metadata(json) VALUES (?)', [json]);
    commit();
    _db.select('PRAGMA wal_checkpoint(TRUNCATE)');
  }

  String readMetadata() =>
      _db.select('SELECT json FROM metadata').single['json'] as String;

  int sizeOnDisk(String? filename) {
    if (filename == null) return 0;
    var bytes = 0;
    for (final suffix in const ['', '-wal', '-shm']) {
      final stat = File('$filename$suffix').statSync();
      if (stat.type == FileSystemEntityType.file) bytes += stat.size;
    }
    return bytes;
  }

  void close() {
    rollback();
    for (final statement in _statements.values) {
      statement.close();
    }
    _db.close();
  }
}
