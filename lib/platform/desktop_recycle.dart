import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../core/scan_model.dart';
import '../core/windows_path.dart';

class RecycleException implements Exception {
  const RecycleException(this.message);

  final String message;
}

class RecyclePreview {
  const RecyclePreview._(this.entry, this.volume, this._token);

  final ScanEntry entry;
  final String volume;
  final Uint8List _token;
}

typedef RecycleFailure = ({ScanEntry entry, String reason});
typedef RecycleResult = ({Set<int> moved, List<RecycleFailure> failures});
typedef RecycleProgress = ({
  ScanEntry current,
  int completed,
  int total,
  int moved,
  int failed,
});

Future<({List<RecyclePreview> ready, List<RecycleFailure> failures})>
prepareForRecycle(List<ScanEntry> entries, String volume) => Isolate.run(() {
  final ready = <RecyclePreview>[];
  final failures = <RecycleFailure>[];
  for (final entry in entries) {
    try {
      ready.add(RecyclePreview._(entry, volume, _call(entry, volume)));
    } on RecycleException catch (error) {
      failures.add((entry: entry, reason: error.message));
    }
  }
  return (ready: ready, failures: failures);
});

Future<RecycleResult> moveToRecycleBin(
  List<RecyclePreview> previews, {
  required void Function(RecycleProgress) onProgress,
}) async {
  final updates = ReceivePort();
  final observed = updates
      .take(previews.length)
      .forEach((message) => onProgress(message as RecycleProgress));
  try {
    final result = await _moveInWorker(previews, updates.sendPort);
    await observed;
    return result;
  } finally {
    updates.close();
  }
}

Future<RecycleResult> _moveInWorker(
  List<RecyclePreview> previews,
  SendPort updates,
) => Isolate.run(() {
  final moved = <int>{};
  final failures = <RecycleFailure>[];
  for (var i = 0; i < previews.length; i++) {
    final preview = previews[i];
    updates.send((
      current: preview.entry,
      completed: i,
      total: previews.length,
      moved: moved.length,
      failed: failures.length,
    ));
    try {
      _call(preview.entry, preview.volume, preview._token);
      moved.add(preview.entry.id);
    } on RecycleException catch (error) {
      failures.add((entry: preview.entry, reason: error.message));
    }
  }
  return (moved: moved, failures: failures);
});

bool isProtectedRecyclePath(String path, Iterable<String> indexLocations) {
  final root = windowsPath.rootPrefix(path);
  if (root.isEmpty || root == path) return true;
  final normalized = windowsPath.normalize(path).toLowerCase();
  final first = windowsPath.split(path.substring(root.length)).firstOrNull;
  if (const {
    'pagefile.sys',
    'swapfile.sys',
    'hiberfil.sys',
    'system volume information',
    r'$recycle.bin',
  }.contains(first?.toLowerCase())) {
    return true;
  }
  return indexLocations.any((index) {
    final protected = windowsPath.normalize(index).toLowerCase();
    return normalized == protected ||
        windowsPath.isWithin(protected, normalized) ||
        windowsPath.isWithin(normalized, protected);
  });
}

typedef _RecycleNative = Int32 Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  Int32,
  Int32,
  Int64,
  Int64,
  Pointer<Uint8>,
  Pointer<Uint8>,
  Pointer<Int32>,
);
typedef _RecycleDart = int Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  int,
  int,
  int,
  int,
  Pointer<Uint8>,
  Pointer<Uint8>,
  Pointer<Int32>,
);

final _recycle = _loadRecycle();

_RecycleDart _loadRecycle() {
  if (!Platform.isWindows) {
    throw const RecycleException('Cestino di Windows non disponibile.');
  }
  return DynamicLibrary.open(
    windowsPath.join(
      windowsPath.dirname(Platform.resolvedExecutable),
      'wims_recycle.dll',
    ),
  ).lookupFunction<_RecycleNative, _RecycleDart>('wims_recycle');
}

Uint8List _call(ScanEntry entry, String volume, [Uint8List? preview]) {
  return using((arena) {
    const ticketSize = 56;
    final ticket = arena<Uint8>(ticketSize);
    if (preview != null) ticket.asTypedList(ticketSize).setAll(0, preview);
    var identity = nullptr.cast<Uint8>();
    if (entry.fileIdentity case final id? when id.length == 16) {
      identity = arena<Uint8>(16);
      identity.asTypedList(16).setAll(0, id);
    }
    final hresult = arena<Int32>();
    final status = _recycle(
      entry.path.toNativeUtf16(allocator: arena),
      volume.toNativeUtf16(allocator: arena),
      preview == null ? 0 : 1,
      entry.directory ? 1 : 0,
      entry.modifiedMillis ?? -0x8000000000000000,
      entry.logicalBytes,
      identity,
      ticket,
      hresult,
    );
    if (status == 0) return Uint8List.fromList(ticket.asTypedList(ticketSize));
    final message = switch (status) {
      1 => 'Percorso protetto o non idoneo allo spostamento.',
      2 => 'Elemento o unità non disponibile. Controlla che il file esista e che non sia in uso.',
      3 =>
        'L’elemento è cambiato. Esegui una nuova scansione prima di riprovare.',
      4 =>
        'Il Cestino non è disponibile per questo elemento o per questa unità.',
      _ => 'Windows non ha confermato lo spostamento nel Cestino.',
    };
    throw RecycleException(message);
  });
}
