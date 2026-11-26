import 'dart:io';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../../core/scan_model.dart';
import '../../core/windows_path.dart';
import '../../storage/index_catalog.dart';

enum GrowthKind {
  added,
  removed,
  increased,
  decreased,
  renamed,
  unchanged,
  missing,
}

class GrowthBranch {
  const GrowthBranch(
    this.oldId,
    this.newId,
    this.relative, {
    this.oldBlocked = false,
    this.newBlocked = false,
  });

  static const root = GrowthBranch(0, 0, '');
  final int? oldId;
  final int? newId;
  final String relative;
  final bool oldBlocked;
  final bool newBlocked;
}

class GrowthRow {
  const GrowthRow({
    required this.name,
    required this.oldName,
    required this.directory,
    required this.before,
    required this.after,
    required this.kind,
    required this.branch,
  });

  final String name;
  final String? oldName;
  final bool directory;
  final int? before;
  final int? after;
  final GrowthKind kind;
  final GrowthBranch branch;

  int? get delta => before == null || after == null ? null : after! - before!;
}

class GrowthResult {
  const GrowthResult(
    this.before,
    this.after,
    this.rows,
    this.hasNext, {
    required this.journalGap,
  });

  final int? before;
  final int? after;
  final List<GrowthRow> rows;
  final bool hasNext;
  final bool journalGap;

  int? get delta => before == null || after == null ? null : after! - before!;
}

const growthPageSize = 100;

Future<GrowthResult> loadGrowth(
  IndexedSnapshot older,
  IndexedSnapshot newer,
  GrowthBranch branch,
  ScanMetric metric,
  int offset, {
  bool magnitude = false,
}) => Isolate.run(() => _read(older, newer, branch, metric, offset, magnitude));

GrowthResult _read(
  IndexedSnapshot older,
  IndexedSnapshot newer,
  GrowthBranch branch,
  ScanMetric metric,
  int offset,
  bool magnitude,
) {
  if (older.key != newer.key ||
      older.filename == newer.filename ||
      metric == ScanMetric.allocated &&
          (!older.allocation || !newer.allocation)) {
    throw StateError('Le scansioni selezionate non sono confrontabili.');
  }
  final db = sqlite3.open(newer.filename, mode: OpenMode.readOnly, uri: true);
  try {
    final oldUri = Uri.file(
      older.filename,
      windows: Platform.isWindows,
    ).replace(queryParameters: {'mode': 'ro'});
    db.execute('ATTACH DATABASE ? AS older', [oldUri.toString()]);
    final column = metric == ScanMetric.logical ? 'logical' : 'allocated';
    String coverageColumn(String namespace) =>
        db
            .select('PRAGMA $namespace.table_info(nodes)')
            .any((row) => row['name'] == 'missing_data')
        ? 'missing_data'
        : 'gaps';
    final oldCoverage = coverageColumn('older');
    final newCoverage = coverageColumn('main');
    bool hasJournalGap(String database) =>
        db
            .select(
              "SELECT json_extract(json,'\$.journalGap') AS gap FROM $database.metadata",
            )
            .firstOrNull?['gap'] ==
        1;
    final oldGap = hasJournalGap('older');
    final newGap = hasJournalGap('main');
    Row? folder(String namespace, String coverage, int? id) => id == null
        ? null
        : db.select(
            'SELECT issue,$coverage AS gaps,$column AS bytes FROM $namespace.nodes WHERE id=? AND dir=1',
            [id],
          ).firstOrNull;
    final prior = folder('older', oldCoverage, branch.oldId);
    final current = folder('main', newCoverage, branch.newId);
    final oldBlocked = branch.oldBlocked || prior?['issue'] != null;
    final newBlocked = branch.newBlocked || current?['issue'] != null;
    int? total(Row? row, bool blocked) =>
        blocked || row?['gaps'] == 1 ? null : row?['bytes'] as int? ?? 0;
    final order = magnitude ? 'abs(delta)' : 'delta';
    final rows = db.select(
      '''
      WITH
      a AS MATERIALIZED (SELECT id,name,dir,file_id,issue,$oldCoverage AS gaps,$column AS bytes FROM older.nodes WHERE parent=?),
      b AS MATERIALIZED (SELECT id,name,dir,file_id,issue,$newCoverage AS gaps,$column AS bytes FROM main.nodes WHERE parent=?),
      named AS MATERIALIZED (SELECT a.id AS aid,b.id AS bid FROM a JOIN b USING(name,dir)),
      gone AS MATERIALIZED (SELECT * FROM a WHERE id NOT IN (SELECT aid FROM named)),
      added AS MATERIALIZED (SELECT * FROM b WHERE id NOT IN (SELECT bid FROM named)),
      renamed AS MATERIALIZED (
        SELECT gone.id AS aid,added.id AS bid FROM gone JOIN added USING(file_id)
        WHERE gone.dir=0 AND added.dir=0 AND gone.issue IS NULL AND added.issue IS NULL
          AND (SELECT $oldCoverage FROM older.nodes WHERE id=0)=0
          AND (SELECT $newCoverage FROM main.nodes WHERE id=0)=0
          AND NOT EXISTS (SELECT 1 FROM older.nodes n WHERE n.file_id=gone.file_id AND n.id<>gone.id)
          AND NOT EXISTS (SELECT 1 FROM main.nodes n WHERE n.file_id=added.file_id AND n.id<>added.id)
      ),
      pair AS (
        SELECT aid,bid FROM named UNION ALL SELECT aid,bid FROM renamed
        UNION ALL SELECT id,NULL FROM gone WHERE id NOT IN (SELECT aid FROM renamed)
        UNION ALL SELECT NULL,id FROM added WHERE id NOT IN (SELECT bid FROM renamed)
      ),
      changes AS (
        SELECT
          a.id AS aid,b.id AS bid,a.name AS old_name,b.name AS new_name,
          coalesce(b.name,a.name) AS name,coalesce(b.dir,a.dir) AS dir,
          a.issue AS old_issue,b.issue AS new_issue,
          CASE WHEN a.issue IS NOT NULL OR a.gaps=1 OR (a.id IS NULL AND ?) THEN NULL ELSE coalesce(a.bytes,0) END AS before,
          CASE WHEN b.issue IS NOT NULL OR b.gaps=1 OR (b.id IS NULL AND ?) THEN NULL ELSE coalesce(b.bytes,0) END AS after
        FROM pair LEFT JOIN a ON a.id=aid LEFT JOIN b ON b.id=bid
      )
      SELECT *, after-before AS delta FROM changes
      WHERE dir=1 OR delta IS NULL OR delta<>0 OR aid IS NULL OR bid IS NULL OR old_name<>new_name
      ORDER BY delta IS NULL,$order DESC,name,aid,bid LIMIT ? OFFSET ?
    ''',
      [
        branch.oldId,
        branch.newId,
        oldBlocked ? 1 : 0,
        newBlocked ? 1 : 0,
        growthPageSize + 1,
        offset,
      ],
    );
    return GrowthResult(
      total(prior, oldBlocked || oldGap),
      total(current, newBlocked || newGap),
      rows.take(growthPageSize).map((row) {
        final name = row['name'] as String;
        final before = row['before'] as int?;
        final after = row['after'] as int?;
        final oldId = row['aid'] as int?;
        final newId = row['bid'] as int?;
        final oldName = row['old_name'] as String?;
        final kind = before == null || after == null
            ? GrowthKind.missing
            : oldId == null
            ? GrowthKind.added
            : newId == null
            ? GrowthKind.removed
            : oldName != name
            ? GrowthKind.renamed
            : after > before
            ? GrowthKind.increased
            : after < before
            ? GrowthKind.decreased
            : GrowthKind.unchanged;
        return GrowthRow(
          name: name,
          oldName: oldName,
          directory: row['dir'] == 1,
          before: before,
          after: after,
          kind: kind,
          branch: GrowthBranch(
            oldId,
            newId,
            pathForScope(newer.scope).join(branch.relative, name),
            oldBlocked: row['old_issue'] != null || oldId == null && oldBlocked,
            newBlocked: row['new_issue'] != null || newId == null && newBlocked,
          ),
        );
      }).toList(),
      rows.length > growthPageSize,
      journalGap: oldGap || newGap,
    );
  } finally {
    db.close();
  }
}
