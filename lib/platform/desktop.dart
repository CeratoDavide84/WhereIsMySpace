import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import '../core/windows_path.dart';
import 'windows_file_system.dart';

class DiskVolume {
  const DiskVolume({
    required this.root,
    required this.name,
    required this.removable,
    required this.fileSystem,
    required this.totalBytes,
    required this.freeBytes,
    required this.identity,
  });

  final String root;
  final String name;
  final bool removable;
  final String fileSystem;
  final int? totalBytes;
  final int? freeBytes;
  final String? identity;

  bool get available => totalBytes != null;
}

class DesktopServices {
  Future<List<DiskVolume>> listVolumes() =>
      Platform.isWindows ? Isolate.run(_readVolumes) : Future.value(const []);

  Future<void> openRecycleBin() => Isolate.run(() {
    using((arena) {
      final url = 'shell:RecycleBinFolder'.toPcwstr(allocator: arena);
      if (ShellExecute(null, null, url, null, null, SW_SHOWNORMAL).address <=
          32) {
        throw const FileSystemException('Cestino non disponibile');
      }
    });
  });

  Future<void> reveal(String path, {String? volumeIdentity}) async {
    if (!Platform.isWindows) {
      final isFolder = await Directory(path).exists();
      if (!isFolder && !await File(path).exists()) {
        throw FileSystemException('Posizione non disponibile', path);
      }
      final target = isFolder ? path : pathForScope(path).dirname(path);
      final result = Platform.isMacOS
          ? await Process.run('/usr/bin/open', ['-R', path])
          : await Process.run('xdg-open', [target]);
      if (result.exitCode != 0) {
        throw FileSystemException('File manager non disponibile', path);
      }
      return;
    }
    await Isolate.run(() {
      if (volumeIdentity != null &&
          windowsVolumeGuid(windowsPath.rootPrefix(path)) != volumeIdentity) {
        throw FileSystemException('Unità non disponibile', path);
      }
      _revealInWindows(path);
    });
  }
}

List<DiskVolume> _readVolumes() => using((arena) {
  final Win32Result(value: mask, :error) = GetLogicalDrives();
  if (mask == 0) throw WindowsFileError(error.code);
  final volumes = <DiskVolume>[];
  const bufferSize = 261;
  final label = PWSTR(arena<Uint16>(bufferSize).cast<Utf16>());
  final filesystem = PWSTR(arena<Uint16>(bufferSize).cast<Utf16>());
  for (var index = 0; index < 26; index++) {
    if (mask & (1 << index) == 0) continue;
    final root = String.fromCharCode(65 + index) + r':\';
    final native = root.toPcwstr(allocator: arena);
    final type = GetDriveType(native);
    if (type != DRIVE_FIXED &&
        type != DRIVE_REMOVABLE &&
        type != DRIVE_RAMDISK) {
      continue;
    }
    final hasInfo = GetVolumeInformation(
      native,
      label,
      bufferSize,
      null,
      null,
      null,
      filesystem,
      bufferSize,
    ).value;
    final space = windowsSpace(root);
    volumes.add(
      DiskVolume(
        root: root,
        name: hasInfo ? label.toDartString() : '',
        removable: type == DRIVE_REMOVABLE,
        fileSystem: hasInfo ? filesystem.toDartString() : '',
        totalBytes: space?.total,
        freeBytes: space?.free,
        identity: space == null ? null : windowsVolumeGuid(root),
      ),
    );
  }
  return volumes;
});

void _revealInWindows(String path) {
  final initialized = CoInitializeEx(COINIT_APARTMENTTHREADED);
  if (initialized < 0) throw StateError('Esplora file non disponibile');
  try {
    using((arena) {
      final name = path.toPcwstr(allocator: arena);
      if (windowsPath.rootPrefix(path) == path) {
        if (ShellExecute(null, null, name, null, null, SW_SHOWNORMAL).address <=
            32) {
          throw FileSystemException('Unità non disponibile', path);
        }
        return;
      }
      final shell = DynamicLibrary.open('shell32.dll');
      final parse = shell
          .lookupFunction<
            Int32 Function(
              Pointer<Utf16>,
              Pointer<Void>,
              Pointer<Pointer<Void>>,
              Uint32,
              Pointer<Uint32>,
            ),
            int Function(
              Pointer<Utf16>,
              Pointer<Void>,
              Pointer<Pointer<Void>>,
              int,
              Pointer<Uint32>,
            )
          >('SHParseDisplayName');
      final select = shell
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              Uint32,
              Pointer<Pointer<Void>>,
              Uint32,
            ),
            int Function(Pointer<Void>, int, Pointer<Pointer<Void>>, int)
          >('SHOpenFolderAndSelectItems');
      final item = arena<Pointer<Void>>();
      final result = parse(name, nullptr, item, 0, nullptr);
      if (result < 0 || item.value == nullptr) {
        throw FileSystemException('Posizione non disponibile', path);
      }
      try {
        if (select(item.value, 0, nullptr, 0) < 0) {
          throw FileSystemException(
            'Impossibile selezionare la posizione',
            path,
          );
        }
      } finally {
        CoTaskMemFree(item.value);
      }
    });
  } finally {
    CoUninitialize();
  }
}
