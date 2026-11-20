import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import '../core/scan_model.dart';
import '../core/windows_path.dart';

class WindowsDirectoryEntry {
  const WindowsDirectoryEntry(
    this.name,
    this.directory,
    this.bytes,
    this.modifiedMillis,
    this.issue, {
    this.allocated,
    this.identity,
  });

  final String name;
  final bool directory;
  final int bytes;
  final int? modifiedMillis;
  final IssueKind? issue;
  final int? allocated;
  final Uint8List? identity;
}

class WindowsFileError implements Exception {
  const WindowsFileError(this.code);

  final int code;

  IssueKind get kind => switch (code) {
    ERROR_ACCESS_DENIED => IssueKind.denied,
    ERROR_FILE_NOT_FOUND || ERROR_PATH_NOT_FOUND => IssueKind.missing,
    _ => IssueKind.io,
  };
}

bool isLocalDrive(String root) => using((arena) {
  final type = GetDriveType(root.toPcwstr(allocator: arena));
  return type == DRIVE_FIXED ||
      type == DRIVE_REMOVABLE ||
      type == DRIVE_RAMDISK;
});

String? windowsVolumeGuid(String root) => using((arena) {
  const length = 64;
  final output = PWSTR(arena<Uint16>(length).cast<Utf16>());
  final input = root.toPcwstr(allocator: arena);
  if (!GetVolumeNameForVolumeMountPoint(input, output, length).value) {
    return null;
  }
  return output.toDartString();
});

String? windowsFileSystem(String root) => using((arena) {
  final name = PWSTR(arena<Uint16>(261).cast<Utf16>());
  final result = GetVolumeInformation(
    root.toPcwstr(allocator: arena),
    null,
    0,
    null,
    null,
    null,
    name,
    261,
  );
  return result.value ? name.toDartString() : null;
});

({int available, int total, int free})? windowsSpace(String directory) =>
    using((arena) {
      final available = arena<Uint64>();
      final total = arena<Uint64>();
      final free = arena<Uint64>();
      final result = GetDiskFreeSpaceEx(
        directory.toPcwstr(allocator: arena),
        available,
        total,
        free,
      );
      return result.value
          ? (available: available.value, total: total.value, free: free.value)
          : null;
    });

IssueKind? _excludedByAttributes(int attributes) {
  final cloud =
      FILE_ATTRIBUTE_OFFLINE |
      FILE_ATTRIBUTE_RECALL_ON_OPEN |
      FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS;
  if (attributes & cloud != 0) return IssueKind.cloud;
  if (attributes & FILE_ATTRIBUTE_REPARSE_POINT != 0) return IssueKind.link;
  return null;
}

IssueKind? checkWindowsDirectory(String path) => using((arena) {
  final name = nativeWindowsPath(path).toPcwstr(allocator: arena);
  final Win32Result(value: attributes, :error) = GetFileAttributes(name);
  if (attributes == 0xFFFFFFFF) {
    throw WindowsFileError(error.code);
  }
  if (attributes & FILE_ATTRIBUTE_DIRECTORY == 0) {
    throw const WindowsFileError(ERROR_PATH_NOT_FOUND);
  }
  return _excludedByAttributes(attributes);
});

abstract interface class DirectoryCursor {
  WindowsDirectoryEntry? next();
  void close();
}

/// One open directory cursor, with a bounded batch consumed by the worker.
/// Find data supplies the sizes and timestamps without opening each file.
class WindowsDirectoryCursor implements DirectoryCursor {
  WindowsDirectoryCursor(String path) : _data = calloc<WIN32_FIND_DATA>() {
    try {
      using((arena) {
        final query = nativeWindowsPath(windowsPath.join(path, '*'))
            .toPcwstr(allocator: arena);
        var result = _find(query, FindExInfoBasic, FIND_FIRST_EX_LARGE_FETCH);
        if (!result.value.isValid &&
            (result.error == ERROR_INVALID_PARAMETER ||
                result.error == ERROR_NOT_SUPPORTED ||
                result.error == ERROR_INVALID_FUNCTION)) {
          result = _find(
            query,
            FindExInfoStandard,
            const FIND_FIRST_EX_FLAGS(0),
          );
        }
        _handle = result.value;
        if (!_handle.isValid && result.error != ERROR_FILE_NOT_FOUND) {
          throw WindowsFileError(result.error.code);
        }
      });
    } catch (_) {
      calloc.free(_data);
      rethrow;
    }
  }

  final Pointer<WIN32_FIND_DATA> _data;
  HANDLE _handle = INVALID_HANDLE_VALUE;
  bool _first = true;

  Win32Result<HANDLE> _find(
    PCWSTR query,
    FINDEX_INFO_LEVELS level,
    FIND_FIRST_EX_FLAGS flags,
  ) => FindFirstFileEx(query, level, _data, FindExSearchNameMatch, flags);

  @override
  WindowsDirectoryEntry? next() {
    if (!_handle.isValid) return null;
    while (true) {
      if (!_first) {
        final result = FindNextFile(_handle, _data);
        if (!result.value) {
          if (result.error == ERROR_NO_MORE_FILES) return null;
          throw WindowsFileError(result.error.code);
        }
      }
      _first = false;
      final data = _data.ref;
      final name = data.cFileName;
      if (name == '.' || name == '..') continue;

      final attributes = data.dwFileAttributes;
      final directory = attributes & FILE_ATTRIBUTE_DIRECTORY != 0;
      final issue = _excludedByAttributes(attributes);
      final size = directory || issue != null
          ? 0
          : (data.nFileSizeHigh << 32) | data.nFileSizeLow;
      final time = data.ftLastWriteTime;
      final ticks = (time.dwHighDateTime << 32) | time.dwLowDateTime;
      return WindowsDirectoryEntry(
        name,
        directory,
        size,
        _modified(ticks),
        issue,
      );
    }
  }

  @override
  void close() {
    if (_handle.isValid) FindClose(_handle);
    calloc.free(_data);
  }
}

@Native<Uint32 Function(Pointer, Int32, Pointer<Uint8>, Uint32)>(
  assetId: 'package:where_is_my_space/windows_scan.dart',
  symbol: 'wims_read_directory',
)
external int _readDirectory(
  Pointer handle,
  int restart,
  Pointer<Uint8> buffer,
  int length,
);

int? _modified(int ticks) =>
    ticks <= 0 ? null : ticks ~/ 10000 - 11644473600000;

/// FILE_ID_EXTD_DIR_INFO through the last fixed-width field. The filename
/// starts at byte 88, contains FileNameLength UTF-16 bytes, and has no NUL.
final class _DirectoryHeader extends Struct {
  @Uint32()
  external int nextOffset;
  @Uint32()
  external int fileIndex;
  @Int64()
  external int creationTime;
  @Int64()
  external int accessTime;
  @Int64()
  external int writeTime;
  @Int64()
  external int changeTime;
  @Int64()
  external int logical;
  @Int64()
  external int allocated;
  @Uint32()
  external int attributes;
  @Uint32()
  external int nameBytes;
  @Uint32()
  external int eaSize;
  @Uint32()
  external int tag;
  @Array(16)
  external Array<Uint8> identity;
}

/// On NTFS, enumerate metadata groups with one directory handle and no
/// per-file open for ordinary files. Drivers without this class use Find.
DirectoryCursor openNtfsCursor(String path) {
  try {
    return _NtfsDirectoryCursor(path);
  } on WindowsFileError catch (error) {
    if (error.code != ERROR_INVALID_PARAMETER &&
        error.code != ERROR_NOT_SUPPORTED &&
        error.code != ERROR_INVALID_LEVEL &&
        error.code != ERROR_INVALID_FUNCTION) {
      rethrow;
    }
    return WindowsDirectoryCursor(path);
  }
}

class _NtfsDirectoryCursor implements DirectoryCursor {
  _NtfsDirectoryCursor(this.path) : _handle = _openDirectory(path) {
    try {
      _buffer = malloc<Uint8>(_capacity);
      _fill(restart: true);
    } catch (_) {
      close();
      rethrow;
    }
  }

  static const _capacity = 64 * 1024;
  static final _headerSize = sizeOf<_DirectoryHeader>();
  final String path;
  final HANDLE _handle;
  Pointer<Uint8> _buffer = nullptr;
  int _offset = -1;
  bool _end = false;

  static HANDLE _openDirectory(String path) => using((arena) {
    final expected = nativeWindowsPath(path);
    final result = CreateFile(
      expected.toPcwstr(allocator: arena),
      FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
      null,
      OPEN_EXISTING,
      FILE_FLAG_BACKUP_SEMANTICS |
          FILE_FLAG_OPEN_REPARSE_POINT |
          FILE_FLAG_OPEN_NO_RECALL,
      null,
    );
    if (!result.value.isValid) throw WindowsFileError(result.error.code);
    final handle = result.value;
    try {
      final info = arena<BY_HANDLE_FILE_INFORMATION>();
      final query = GetFileInformationByHandle(handle, info);
      if (!query.value) throw WindowsFileError(query.error.code);
      final exclusion = _excludedByAttributes(info.ref.dwFileAttributes);
      if (exclusion != null) throw DirectoryExcluded(exclusion);
      final capacity = expected.length + 2;
      final buffer = PWSTR(arena<Uint16>(capacity).cast<Utf16>());
      final resolved = GetFinalPathNameByHandle(
        handle,
        buffer,
        capacity,
        VOLUME_NAME_GUID,
      );
      if (resolved.value == 0) throw WindowsFileError(resolved.error.code);
      if (resolved.value >= capacity ||
          _withoutTrailingSlash(buffer.toDartString()).toLowerCase() !=
              _withoutTrailingSlash(expected).toLowerCase()) {
        throw const DirectoryExcluded(IssueKind.link);
      }
      return handle;
    } catch (_) {
      CloseHandle(handle);
      rethrow;
    }
  });

  static String _withoutTrailingSlash(String path) =>
      path.endsWith(r'\') ? path.substring(0, path.length - 1) : path;

  void _fill({bool restart = false}) {
    final code = _readDirectory(_handle, restart ? 1 : 0, _buffer, _capacity);
    if (code == ERROR_NO_MORE_FILES ||
        code == ERROR_FILE_NOT_FOUND && restart) {
      _end = true;
    } else if (code != ERROR_SUCCESS) {
      throw WindowsFileError(code);
    } else {
      _offset = 0;
    }
  }

  @override
  WindowsDirectoryEntry? next() {
    while (!_end) {
      if (_offset < 0) {
        _fill();
        if (_end) return null;
      }
      final current = _offset;
      if (current > _capacity - _headerSize) {
        throw const WindowsFileError(ERROR_INVALID_DATA);
      }
      final pointer = _buffer + current;
      final header = pointer.cast<_DirectoryHeader>().ref;
      final nameBytes = header.nameBytes;
      final next = header.nextOffset;
      if (nameBytes.isOdd ||
          nameBytes > _capacity - current - _headerSize ||
          next != 0 &&
              (next < _headerSize + nameBytes ||
                  next.isOdd ||
                  next > _capacity - current - _headerSize)) {
        throw const WindowsFileError(ERROR_INVALID_DATA);
      }
      _offset = next == 0 ? -1 : current + next;
      final name = String.fromCharCodes(
        (pointer + _headerSize).cast<Uint16>().asTypedList(nameBytes ~/ 2),
      );
      if (name == '.' || name == '..') continue;
      final attributes = header.attributes;
      final directory = attributes & FILE_ATTRIBUTE_DIRECTORY != 0;
      final issue = _excludedByAttributes(attributes);
      if (issue != null) {
        return WindowsDirectoryEntry(
          name,
          directory,
          0,
          _modified(header.writeTime),
          issue,
        );
      }
      final identity = Uint8List(16);
      var hasIdentity = false;
      for (var i = 0; i < identity.length; i++) {
        final byte = header.identity[i];
        identity[i] = byte;
        hasIdentity |= byte != 0;
      }
      if (directory) {
        return WindowsDirectoryEntry(
          name,
          true,
          0,
          _modified(header.writeTime),
          null,
          identity: hasIdentity ? identity : null,
        );
      }
      var allocation = header.allocated;
      if (attributes &
              (FILE_ATTRIBUTE_COMPRESSED | FILE_ATTRIBUTE_SPARSE_FILE) !=
          0) {
        allocation = _specialAllocation(windowsPath.join(path, name)) ?? -1;
      }
      return WindowsDirectoryEntry(
        name,
        false,
        header.logical,
        _modified(header.writeTime),
        null,
        allocated: hasIdentity && allocation >= 0 ? allocation : null,
        identity: hasIdentity ? identity : null,
      );
    }
    return null;
  }

  @override
  void close() {
    if (_buffer != nullptr) malloc.free(_buffer);
    CloseHandle(_handle);
  }
}

int? _specialAllocation(String path) => using((arena) {
  final upper = arena<Uint32>();
  final result = GetCompressedFileSize(
    nativeWindowsPath(path).toPcwstr(allocator: arena),
    upper,
  );
  if (result.value == 0xffffffff && result.error != ERROR_SUCCESS) return null;
  return (upper.value << 32) | result.value;
});

class DirectoryExcluded implements Exception {
  const DirectoryExcluded(this.kind);

  final IssueKind kind;
}

/// Reference enumerator for the benchmark. Win32 attributes are used to
/// exclude reparse points and offline files before Dart reads file metadata.
class DartDirectoryCursor implements DirectoryCursor {
  DartDirectoryCursor(this.path)
    : _entries = Directory(path).listSync(followLinks: false).iterator;

  final String path;
  final Iterator<FileSystemEntity> _entries;

  @override
  WindowsDirectoryEntry? next() {
    if (!_entries.moveNext()) return null;
    final entry = _entries.current;
    final name = windowsPath.basename(entry.path);
    return using((arena) {
      final result = GetFileAttributes(entry.path.toPcwstr(allocator: arena));
      if (result.value == 0xffffffff) {
        return WindowsDirectoryEntry(
          name,
          false,
          0,
          null,
          WindowsFileError(result.error.code).kind,
        );
      }
      final attrs = result.value;
      final dir = attrs & FILE_ATTRIBUTE_DIRECTORY != 0;
      final excluded = _excludedByAttributes(attrs);
      if (excluded != null) {
        return WindowsDirectoryEntry(name, dir, 0, null, excluded);
      }
      final stat = entry.statSync();
      return WindowsDirectoryEntry(
        name,
        dir,
        dir ? 0 : stat.size,
        stat.modified.millisecondsSinceEpoch,
        stat.type == FileSystemEntityType.notFound ? IssueKind.missing : null,
      );
    });
  }

  @override
  void close() {}
}
