import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../../core/windows_path.dart';
import '../../storage/index_catalog.dart';
import '../../storage/scan_index.dart';
import '../../storage/scan_preferences.dart';

enum ReviewKind { build, cache, model, checkpoint, experiment, largeOrOld }

class ReviewFilters {
  const ReviewFilters({
    this.kind,
    this.project = '',
    this.minBytes = 0,
    this.minDays = 0,
  });

  final ReviewKind? kind;
  final String project;
  final int minBytes;
  final int minDays;
}

class ReviewCandidate {
  const ReviewCandidate({
    required this.path,
    required this.relative,
    required this.project,
    required this.kind,
    required this.reason,
    required this.bytes,
    required this.modified,
    required this.directory,
  });

  final String path;
  final String relative;
  final String project;
  final ReviewKind kind;
  final String reason;
  final int bytes;
  final DateTime? modified;
  final bool directory;
}

const reviewPageSize = 60;

class ReviewResults {
  const ReviewResults(this.items, this.hasNext);

  final List<ReviewCandidate> items;
  final bool hasNext;
}

Future<ReviewResults> loadReview(
  IndexedSnapshot snapshot,
  String displayScope,
  List<FolderRule> rules,
  ReviewFilters filters,
  int offset,
) => Isolate.run(() => _read(snapshot, displayScope, rules, filters, offset));

ReviewResults _read(
  IndexedSnapshot snapshot,
  String displayScope,
  List<FolderRule> rules,
  ReviewFilters filters,
  int offset,
) {
  final db = sqlite3.open(snapshot.filename, mode: OpenMode.readOnly);
  final paths = ScanIndex.open(snapshot.filename, displayScope: displayScope);
  final pathStyle = pathForScope(displayScope);
  try {
    db.execute('''
      CREATE TEMP TABLE roots(id INTEGER, kind TEXT, project TEXT, PRIMARY KEY(id,kind));
      CREATE TEMP TABLE managed(id INTEGER PRIMARY KEY, owner TEXT, reason TEXT);
    ''');
    for (final rule in rules.where(
      (rule) =>
          rule.volume.toLowerCase() == snapshot.volumeIdentity.toLowerCase(),
    )) {
      final id = _resolve(
        db,
        rule.onDrive(windowsPath.rootPrefix(displayScope)),
        displayScope,
      );
      if (id != null) {
        db.execute('INSERT OR IGNORE INTO roots VALUES (?,?,?)', [
          id,
          rule.kind.name,
          windowsPath.basename(rule.relative),
        ]);
      }
    }
    final drive = pathStyle.rootPrefix(displayScope);
    for (
      var parent = pathStyle.dirname(displayScope);
      pathStyle.isWithin(drive.toLowerCase(), parent.toLowerCase());
      parent = pathStyle.dirname(parent)
    ) {
      final match = _managedOwner(
        pathStyle.relative(parent, from: drive).toLowerCase(),
      );
      if (match != null) {
        db.execute('INSERT INTO managed VALUES (?,?,?)', [
          0,
          match.$1,
          match.$2,
        ]);
        break;
      }
    }
    for (final row in db.select('''
      SELECT id FROM nodes WHERE issue IS NULL AND (
        id=0 OR lower(name) IN ('hub','models','packages','cache','npm-cache','wsl','ext4.vhdx','docker_data.vhdx')
      )
    ''')) {
      final id = row['id'] as int;
      final path = paths.pathOf(id);
      final match = _managedOwner(
        pathStyle.relative(path, from: drive).toLowerCase(),
      );
      if (match != null) {
        db.execute('INSERT OR IGNORE INTO managed VALUES (?,?,?)', [
          id,
          match.$1,
          match.$2,
        ]);
      }
    }
    final cutoff = DateTime.now()
        .subtract(Duration(days: filters.minDays == 0 ? 90 : filters.minDays))
        .millisecondsSinceEpoch;
    final threshold = filters.minBytes == 0 ? 1 << 30 : filters.minBytes;
    final page = db.select(_candidates, [
      threshold,
      cutoff,
      filters.kind?.name,
      filters.kind?.name,
      filters.project.toLowerCase(),
      filters.minBytes,
      filters.minDays,
      cutoff,
      reviewPageSize + 1,
      offset,
    ]);
    return ReviewResults(
      page.take(reviewPageSize).map((row) {
        final modified = row['modified'] as int?;
        final path = paths.pathOf(row['id'] as int);
        return ReviewCandidate(
          path: path,
          relative: path == displayScope
              ? ''
              : pathStyle.relative(path, from: displayScope),
          project: row['project'] as String,
          kind: ReviewKind.values.byName(row['kind'] as String),
          reason: row['reason'] as String,
          bytes: row['bytes'] as int,
          modified: modified == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(modified),
          directory: row['dir'] == 1,
        );
      }).toList(),
      page.length > reviewPageSize,
    );
  } finally {
    paths.close();
    db.close();
  }
}

int? _resolve(Database db, String path, String root) {
  if (path.toLowerCase() == root.toLowerCase() ||
      windowsPath.isWithin(path.toLowerCase(), root.toLowerCase())) {
    return 0;
  }
  if (!windowsPath.isWithin(root.toLowerCase(), path.toLowerCase())) {
    return null;
  }
  var id = 0;
  for (final part in windowsPath.split(
    windowsPath.relative(path, from: root),
  )) {
    final rows = db.select(
      'SELECT id FROM nodes WHERE parent=? AND dir=1 AND lower(name)=lower(?) LIMIT 2',
      [id, part],
    );
    if (rows.length != 1) return null;
    id = rows.single['id'] as int;
  }
  return id;
}

(String, String)? _managedOwner(String relative) {
  for (final (pattern, owner, reason) in _managedRules) {
    if (pattern.hasMatch(relative)) return (owner, reason);
  }
  return null;
}

final _managedRules = [
  (
    RegExp(r'^users\\[^\\]+\\\.cache\\huggingface\\hub$'),
    'Hugging Face',
    'Cache Hub con blob condivisi. Gestiscila con gli strumenti di Hugging Face.',
  ),
  (
    RegExp(r'^users\\[^\\]+\\\.ollama\\models$'),
    'Ollama',
    'Archivio modelli gestito da Ollama. Usa Ollama per gestire i modelli.',
  ),
  (
    RegExp(r'^users\\[^\\]+\\\.nuget\\packages$'),
    'NuGet',
    'Cache globale dei pacchetti NuGet.',
  ),
  (
    RegExp(r'^users\\[^\\]+\\appdata\\local\\pub\\cache$'),
    'Dart Pub',
    'Cache globale dei pacchetti Dart Pub.',
  ),
  (
    RegExp(r'^users\\[^\\]+\\appdata\\local\\npm-cache$'),
    'npm',
    'Cache dei pacchetti npm.',
  ),
  (
    RegExp(r'^users\\[^\\]+\\appdata\\local\\pip\\cache$'),
    'pip',
    'Cache dei pacchetti pip.',
  ),
  (
    RegExp(r'^users\\[^\\]+\\appdata\\local\\docker\\wsl$'),
    'Docker Desktop',
    'Dati e dischi virtuali gestiti da Docker Desktop. Usa gli strumenti di Docker.',
  ),
  (
    RegExp(
      r'^users\\[^\\]+\\appdata\\local\\docker\\wsl\\.+\\(?:docker_data|ext4)\.vhdx$',
    ),
    'Docker Desktop',
    'Disco virtuale gestito da Docker Desktop.',
  ),
  (
    RegExp(
      r'^users\\[^\\]+\\appdata\\local\\packages\\(?:[^\\]*(?:ubuntu|debian|kali|suse|wsl)[^\\]*)\\localstate\\ext4\.vhdx$',
    ),
    'WSL',
    'Disco virtuale di una distribuzione WSL. Gestiscilo con gli strumenti di WSL.',
  ),
];

const _candidates = '''
  WITH RECURSIVE
  excluded(id) AS (
    SELECT id FROM roots WHERE kind='exclusion'
    UNION SELECT n.id FROM nodes n JOIN excluded e ON n.parent=e.id
  ),
  managed_children(id) AS (
    SELECT n.id FROM nodes n JOIN managed m ON n.parent=m.id
    UNION SELECT n.id FROM nodes n JOIN managed_children m ON n.parent=m.id
  ),
  experiment_children(root,id) AS (
    SELECT id,id FROM roots WHERE kind='experiment'
    UNION ALL SELECT e.root,n.id FROM nodes n JOIN experiment_children e ON n.parent=e.id
  ),
  experiments AS MATERIALIZED (
    SELECT e.id,min(r.project) AS project FROM experiment_children e JOIN roots r ON r.id=e.root
    WHERE r.kind='experiment' GROUP BY e.id
  ),
  seeds AS MATERIALIZED (
    SELECT n.id,
      CASE WHEN lower(n.name) IN ('debug','release') THEN p.parent ELSE n.parent END AS project_id,
      'dotnet' AS rule
    FROM nodes n JOIN nodes p ON p.id=n.parent
    WHERE n.dir=1 AND n.gaps=0
      AND (lower(n.name)='obj' OR (lower(p.name)='bin' AND lower(n.name) IN ('debug','release')))
      AND EXISTS (SELECT 1 FROM nodes marker
          WHERE marker.parent=CASE WHEN lower(n.name) IN ('debug','release') THEN p.parent ELSE n.parent END
            AND marker.dir=0 AND marker.issue IS NULL AND lower(marker.name) GLOB '*.csproj')
    UNION ALL
    SELECT n.id,n.parent,'flutter' FROM nodes n
      WHERE n.dir=1 AND n.gaps=0 AND lower(n.name)='build'
        AND EXISTS (SELECT 1 FROM nodes marker WHERE marker.parent=n.parent AND marker.dir=0
          AND marker.issue IS NULL AND lower(marker.name)='pubspec.yaml')
    UNION ALL
    SELECT cache.parent,coalesce(folder.parent,folder.id),'cmake'
      FROM nodes cache JOIN nodes folder ON folder.id=cache.parent
      WHERE cache.dir=0 AND cache.issue IS NULL AND lower(cache.name)='cmakecache.txt' AND folder.gaps=0
        AND EXISTS (SELECT 1 FROM nodes marker WHERE marker.parent=folder.id
          AND marker.dir=1 AND marker.issue IS NULL AND lower(marker.name)='cmakefiles')
  ),
  output(root,id) AS (
    SELECT DISTINCT id,id FROM seeds
    UNION ALL SELECT o.root,n.id FROM output o JOIN nodes n ON n.parent=o.id WHERE n.issue IS NULL
  ),
  evidence AS (
    SELECT o.root,max(CASE WHEN o.id<>o.root THEN n.modified END) AS newest,
      max(n.dir=0 AND (
        lower(n.name) GLOB '*.dll' OR lower(n.name) GLOB '*.exe' OR lower(n.name) GLOB '*.pdb'
        OR lower(n.name) GLOB '*.deps.json' OR lower(n.name) GLOB '*.runtimeconfig.json'
        OR lower(n.name)='project.assets.json' OR lower(n.name) GLOB '*.nuget.g.*'
      )) AS dotnet_files
    FROM output o JOIN nodes n ON n.id=o.id GROUP BY o.root
  ),
  builds AS (
    SELECT n.id,n.dir,n.logical AS bytes,coalesce(e.newest,n.modified) AS modified,
      'build' AS kind,coalesce(project.name,n.name) AS project,
      CASE s.rule WHEN 'dotnet' THEN 'Output .NET. Progetto .csproj e artefatti di compilazione presenti.'
        WHEN 'flutter' THEN 'Output Flutter. Cartella build accanto a pubspec.yaml.'
        ELSE 'Output CMake. CMakeCache.txt e CMakeFiles/ presenti.' END AS reason,
      row_number() OVER (PARTITION BY n.id ORDER BY
        CASE s.rule WHEN 'dotnet' THEN 0 WHEN 'flutter' THEN 1 ELSE 2 END) AS priority
    FROM seeds s JOIN evidence e ON e.root=s.id JOIN nodes n ON n.id=s.id
      LEFT JOIN nodes project ON project.id=s.project_id
    WHERE n.logical>0 AND (s.rule<>'dotnet' OR e.dotnet_files=1)
  ),
  file_kinds AS (
    SELECT n.id,n.dir,n.logical AS bytes,n.modified,coalesce(e.project,p.name,'') AS project,
      CASE
        WHEN lower(n.name) GLOB 'checkpoint-[0-9]*' OR lower(n.name) GLOB 'checkpoint_[0-9]*'
          OR (n.dir=0 AND lower(n.name) GLOB '*.ckpt') THEN 'checkpoint'
        WHEN n.dir=0 AND (lower(n.name) GLOB '*.gguf' OR lower(n.name) GLOB '*.safetensors'
          OR lower(n.name) GLOB '*.onnx') THEN 'model'
        WHEN e.id IS NOT NULL AND n.dir=0 AND lower(n.name) GLOB '*.log' THEN 'experiment'
        WHEN n.dir=0 AND (n.logical>=? OR n.modified<=?) THEN 'largeOrOld'
      END AS kind
    FROM nodes n LEFT JOIN nodes p ON p.id=n.parent LEFT JOIN experiments e ON e.id=n.id
    WHERE n.issue IS NULL AND n.gaps=0 AND n.id<>0 AND (n.dir=0 OR lower(n.name) GLOB 'checkpoint*')
  ),
  candidates AS (
    SELECT id,dir,bytes,modified,kind,project,reason FROM builds
      WHERE priority=1 AND id NOT IN (SELECT id FROM managed)
    UNION ALL
    SELECT n.id,n.dir,n.logical,n.modified,'cache',m.owner,m.reason FROM managed m JOIN nodes n ON n.id=m.id
    UNION ALL
    SELECT id,dir,bytes,modified,kind,project,
      CASE kind WHEN 'checkpoint' THEN 'Checkpoint potenzialmente unico. Verifica la riproducibilità.'
        WHEN 'model' THEN 'Formato di pesi o export AI. Verifica origine e disponibilità di una copia.'
        WHEN 'experiment' THEN 'File di log in una cartella di esperimenti configurata.'
        ELSE 'Dimensione o data di modifica oltre la soglia esplorativa.' END
    FROM file_kinds WHERE kind IS NOT NULL AND id NOT IN (SELECT id FROM managed)
  )
  SELECT * FROM candidates
  WHERE id NOT IN (SELECT id FROM excluded) AND id NOT IN (SELECT id FROM managed_children)
    AND (? IS NULL OR kind=?) AND instr(lower(project),?)>0
    AND bytes>=? AND (?=0 OR modified<=?)
  ORDER BY bytes DESC, id, kind LIMIT ? OFFSET ?
''';
