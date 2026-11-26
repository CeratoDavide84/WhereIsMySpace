import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/scan_model.dart';
import 'windows_file_system.dart';

/// Enumerates metadata without traversing symbolic links or reading file data.
class PosixDirectoryCursor implements DirectoryCursor {
  PosixDirectoryCursor(String path)
    : _entries = Directory(path).listSync(followLinks: false).iterator;

  final Iterator<FileSystemEntity> _entries;

  @override
  DirectoryEntry? next() {
    if (!_entries.moveNext()) return null;
    final entry = _entries.current;
    final path = entry.path;
    final name = p.posix.basename(path);
    if (entry is Link || FileSystemEntity.isLinkSync(path)) {
      return DirectoryEntry(name, false, 0, null, IssueKind.link);
    }
    final stat = FileStat.statSync(path);
    if (stat.type == FileSystemEntityType.notFound) {
      return DirectoryEntry(
        name,
        entry is Directory,
        0,
        null,
        IssueKind.missing,
      );
    }
    return DirectoryEntry(
      name,
      stat.type == FileSystemEntityType.directory,
      stat.type == FileSystemEntityType.file ? stat.size : 0,
      stat.modified.millisecondsSinceEpoch,
      null,
    );
  }

  @override
  void close() {}
}
