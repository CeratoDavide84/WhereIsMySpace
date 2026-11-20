import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/windows_path.dart';
import 'index_catalog.dart';

enum FolderRuleKind { exclusion, experiment }

class FolderRule {
  const FolderRule(this.kind, this.volume, this.relative);

  final FolderRuleKind kind;
  final String volume;
  final String relative;

  String onDrive(String root) =>
      relative.isEmpty ? root : windowsPath.join(root, relative);
  String get id => jsonEncode([kind.name, volume.toLowerCase(), relative]);
}

class ScanPreferences {
  const ScanPreferences({this.storage, this.rules = const []});

  final FolderRule? storage;
  final List<FolderRule> rules;
}

Future<ScanPreferences> loadScanPreferences(String directory) =>
    Isolate.run(() => _load(directory));

Future<void> saveScanPreferences(String directory, ScanPreferences options) =>
    Isolate.run(() => _save(directory, options));

ScanPreferences _load(String directory) {
  final path = p.join(directory, 'preferences.sqlite');
  if (!File(path).existsSync()) return const ScanPreferences();
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    final rows = db.select('SELECT * FROM rules');
    final storage = rows.where((row) => row['kind'] == 'storage').firstOrNull;
    FolderRule decode(Row row, FolderRuleKind kind) =>
        FolderRule(kind, row['volume'] as String, row['path'] as String);
    return ScanPreferences(
      storage: storage == null
          ? null
          : decode(storage, FolderRuleKind.exclusion),
      rules: [
        for (final row in rows)
          if (row['kind'] != 'storage')
            decode(row, FolderRuleKind.values.byName(row['kind'] as String)),
      ],
    );
  } finally {
    db.close();
  }
}

void _save(String directory, ScanPreferences options) {
  Directory(directory).createSync(recursive: true);
  final db = sqlite3.open(p.join(directory, 'preferences.sqlite'));
  try {
    db.execute('PRAGMA busy_timeout=1500');
    db.execute('BEGIN IMMEDIATE');
    db.execute(
      'CREATE TABLE IF NOT EXISTS rules(kind TEXT, volume TEXT, path TEXT)',
    );
    db.execute('DELETE FROM rules');
    if (options.storage case final storage?) {
      db.execute('INSERT INTO rules VALUES (?,?,?)', [
        'storage',
        storage.volume,
        storage.relative,
      ]);
    }
    for (final rule in options.rules) {
      db.execute('INSERT INTO rules VALUES (?,?,?)', [
        rule.kind.name,
        rule.volume,
        rule.relative,
      ]);
    }
    db.execute('COMMIT');
  } finally {
    if (!db.autocommit) db.execute('ROLLBACK');
    db.close();
  }
}

FolderRule makeFolderRule(FolderRuleKind kind, String volume, String path) =>
    FolderRule(kind, volume, volumeRelativePath(path));
