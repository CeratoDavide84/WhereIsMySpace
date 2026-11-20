import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import '../platform/windows_file_system.dart';
import '../storage/scan_index.dart';
import 'scan_model.dart';
import 'windows_path.dart';

enum ArchiveFreshness { unchanged, changed, partial, unavailable }

typedef ArchiveFolder = ({String filename, int id, String path, String volume});

Future<ArchiveFreshness> checkArchive(ArchiveFolder folder) =>
    Isolate.run(() => _check(folder)).timeout(
      const Duration(seconds: 2),
      onTimeout: () => ArchiveFreshness.partial,
    );

ArchiveFreshness _check(ArchiveFolder folder) {
  if (!Platform.isWindows) return ArchiveFreshness.unavailable;
  final root = windowsPath.rootPrefix(folder.path);
  bool sameVolume() =>
      windowsVolumeGuid(root)?.toLowerCase() == folder.volume.toLowerCase();
  ArchiveFreshness detectedChange() =>
      sameVolume() ? ArchiveFreshness.changed : ArchiveFreshness.unavailable;
  if (!sameVolume()) return ArchiveFreshness.unavailable;
  final useNtfs = windowsFileSystem(root) == 'NTFS';
  final watch = Stopwatch()..start();
  const entryLimit = 600;
  const directoryLimit = 16;
  const timeLimit = Duration(milliseconds: 400);
  var path = folder.volume;
  try {
    for (final part in windowsPath.split(folder.path.substring(root.length))) {
      path = windowsPath.join(path, part);
      if (checkWindowsDirectory(path) != null) return detectedChange();
    }
  } on WindowsFileError catch (error) {
    return error.kind == IssueKind.missing
        ? detectedChange()
        : ArchiveFreshness.unavailable;
  }
  final index = ScanIndex.open(folder.filename);
  try {
    final pending = Queue<({int id, String path})>()
      ..add((id: folder.id, path: path));
    var remaining = entryLimit;
    var directories = 0;
    var complete = true;
    while (pending.isNotEmpty &&
        remaining > 0 &&
        directories < directoryLimit &&
        watch.elapsed < timeLimit) {
      final current = pending.removeFirst();
      directories++;
      try {
        if (current.path != folder.volume &&
            checkWindowsDirectory(current.path) != null) {
          return detectedChange();
        }
        final cursor = useNtfs
            ? openNtfsCursor(current.path)
            : WindowsDirectoryCursor(current.path);
        try {
          var entries = 0;
          var end = false;
          while (remaining > 0 && watch.elapsed < timeLimit) {
            final actual = cursor.next();
            if (actual == null) {
              end = true;
              break;
            }
            entries++;
            remaining--;
            final saved = index.childMetadata(current.id, actual.name);
            if (saved == null || saved.directory != actual.directory) {
              return detectedChange();
            }
            final issue = saved.issue;
            if (issue == IssueKind.indexExcluded ||
                issue == IssueKind.userExcluded) {
              continue;
            }
            if (issue?.meansMissingData == true ||
                actual.issue?.meansMissingData == true) {
              complete = false;
              continue;
            }
            if (issue != actual.issue ||
                issue == null &&
                    (!saved.directory &&
                            (saved.modified != actual.modifiedMillis ||
                                saved.logical != actual.bytes) ||
                        _differentIdentity(saved, actual))) {
              return detectedChange();
            }
            if (saved.directory && issue == null) {
              pending.add((
                id: saved.id,
                path: windowsPath.join(current.path, actual.name),
              ));
            }
          }
          if (end && !index.hasChildCount(current.id, entries)) {
            return detectedChange();
          }
          complete = complete && end;
        } finally {
          cursor.close();
        }
      } on WindowsFileError catch (error) {
        if (error.kind == IssueKind.missing) {
          return detectedChange();
        }
        complete = false;
      }
    }
    if (!sameVolume()) return ArchiveFreshness.unavailable;
    return complete && pending.isEmpty
        ? ArchiveFreshness.unchanged
        : ArchiveFreshness.partial;
  } finally {
    index.close();
  }
}

bool _differentIdentity(ArchivedChild saved, WindowsDirectoryEntry actual) {
  final before = saved.identity;
  final after = actual.identity;
  return before != null &&
      after != null &&
      (before.length != after.length ||
          before.indexed.any((byte) => byte.$2 != after[byte.$1]));
}
