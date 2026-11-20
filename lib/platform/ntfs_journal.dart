import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

@Native<Uint32 Function(Pointer<Utf16>, Pointer<Pointer<Void>>)>(
  assetId: 'package:where_is_my_space/windows_scan.dart',
  symbol: 'wims_open_journal',
)
external int _openJournal(Pointer<Utf16> volume, Pointer<Pointer<Void>> handle);

@Native<Void Function(Pointer<Void>)>(
  assetId: 'package:where_is_my_space/windows_scan.dart',
  symbol: 'wims_close_journal',
)
external void _closeJournal(Pointer<Void> handle);

@Native<Uint32 Function(Pointer<Void>, Pointer<Uint8>, Uint32)>(
  assetId: 'package:where_is_my_space/windows_scan.dart',
  symbol: 'wims_query_journal',
)
external int _queryJournal(
  Pointer<Void> handle,
  Pointer<Uint8> buffer,
  int size,
);

@Native<
  Uint32 Function(
    Pointer<Void>,
    Int64,
    Uint64,
    Int32,
    Pointer<Uint8>,
    Uint32,
    Pointer<Uint32>,
  )
>(
  assetId: 'package:where_is_my_space/windows_scan.dart',
  symbol: 'wims_read_journal',
)
external int _readJournal(
  Pointer<Void> handle,
  int start,
  int journal,
  int unprivileged,
  Pointer<Uint8> buffer,
  int size,
  Pointer<Uint32> received,
);

@Native<Uint32 Function(Pointer<Utf16>, Pointer<Uint8>)>(
  assetId: 'package:where_is_my_space/windows_scan.dart',
  symbol: 'wims_directory_identity',
)
external int _directoryIdentity(Pointer<Utf16> path, Pointer<Uint8> id);

@Native<Uint32 Function(Pointer<Void>, Pointer<Uint8>, Pointer<Utf16>, Uint32)>(
  assetId: 'package:where_is_my_space/windows_scan.dart',
  symbol: 'wims_path_by_id',
)
external int _pathById(
  Pointer<Void> handle,
  Pointer<Uint8> id,
  Pointer<Utf16> path,
  int capacity,
);

@Native<Uint32 Function(Pointer<Void>, Pointer<Uint8>, Pointer<Int64>)>(
  assetId: 'package:where_is_my_space/windows_scan.dart',
  symbol: 'wims_hard_link_info',
)
external int _hardLinkInfo(
  Pointer<Void> handle,
  Pointer<Uint8> id,
  Pointer<Int64> values,
);

typedef HardLinkInfo = ({int logical, int allocated, int? modified});

typedef JournalMark = ({int id, int next});
typedef JournalReplay = ({JournalMark end, bool continuous});

class JournalUnavailable implements Exception {
  const JournalUnavailable(this.reason, {this.code});

  final String reason;
  final int? code;
}

class JournalChange {
  const JournalChange(this.identity, this.parent, this.reason, this.directory);

  final Uint8List identity;
  final Uint8List parent;
  final int reason;
  final bool directory;

  bool get hardLinkChange => reason & 0x10000 != 0;
  bool get securityChange => reason & 0x800 != 0;
  bool get reparseChange => reason & 0x100000 != 0;
}

class NtfsJournal {
  NtfsJournal(String volume)
    : _handle = using((arena) {
        final name = volume.endsWith(r'\')
            ? volume.substring(0, volume.length - 1)
            : volume;
        final out = arena<Pointer<Void>>();
        final code = _openJournal(name.toNativeUtf16(allocator: arena), out);
        if (code != 0) {
          throw JournalUnavailable(
            'Journal NTFS inaccessibile (Windows $code).',
          );
        }
        return out.value;
      });

  final Pointer<Void> _handle;
  var _unprivileged = false;

  void close() => _closeJournal(_handle);

  ({JournalMark mark, int start}) _state() => using((arena) {
    const size = 128;
    final buffer = arena<Uint8>(size);
    final code = _queryJournal(_handle, buffer, size);
    if (code != 0) {
      throw JournalUnavailable('Journal NTFS non disponibile (Windows $code).');
    }
    final data = ByteData.sublistView(buffer.asTypedList(size));
    final first = data.getInt64(8, Endian.little);
    final valid = data.getInt64(24, Endian.little);
    return (
      mark: (
        id: data.getUint64(0, Endian.little),
        next: data.getInt64(16, Endian.little),
      ),
      start: first > valid ? first : valid,
    );
  });

  JournalMark latest() => _state().mark;

  bool retains(JournalMark mark) {
    final current = _state();
    return current.mark.id == mark.id &&
        mark.next >= current.start &&
        mark.next <= current.mark.next;
  }

  HardLinkInfo? hardLinkInfo(Uint8List identity) => using((arena) {
    final id = arena<Uint8>(16)..asTypedList(16).setAll(0, identity);
    final values = arena<Int64>(3);
    if (_hardLinkInfo(_handle, id, values) != 0) return null;
    return (
      logical: values[0],
      allocated: values[1],
      modified: values[2] <= 0 ? null : values[2] ~/ 10000 - 11644473600000,
    );
  });

  List<String> currentHardLinks(Uint8List identity) => using((arena) {
    const capacity = 32768;
    final id = arena<Uint8>(16)..asTypedList(16).setAll(0, identity);
    final path = arena<Uint16>(capacity).cast<Utf16>();
    final code = _pathById(_handle, id, path, capacity);
    if (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND) {
      return const [];
    }
    if (code != 0) {
      throw JournalUnavailable(
        'Percorsi dell’hard link non verificabili (Windows $code).',
        code: code,
      );
    }
    final name = arena<Uint16>(capacity).cast<Utf16>();
    final length = arena<Uint32>()..value = capacity;
    final first = FindFirstFileName(PCWSTR(path), 0, length, PWSTR(name));
    if (!first.value.isValid) {
      throw JournalUnavailable(
        'Percorsi dell’hard link non leggibili (Windows ${first.error.code}).',
        code: first.error.code,
      );
    }
    try {
      final paths = <String>[name.toDartString()];
      while (true) {
        length.value = capacity;
        final next = FindNextFileName(first.value, length, PWSTR(name));
        if (next.value) {
          paths.add(name.toDartString());
        } else if (next.error == ERROR_HANDLE_EOF ||
            next.error == ERROR_NO_MORE_FILES) {
          return paths;
        } else {
          throw JournalUnavailable(
            'Elenco hard link incompleto (Windows ${next.error.code}).',
            code: next.error.code,
          );
        }
      }
    } finally {
      FindClose(first.value);
    }
  });

  // Retain an exact prefix so a retry on the same snapshot can continue even
  // when NTFS has trimmed records since the first attempt.
  JournalReplay forEachFromArchive(
    JournalMark saved,
    String archive,
    void Function(JournalChange) visit,
  ) {
    final cache = File('$archive-usn');
    const headerSize = 24;
    const recordSize = 40;
    const maxSize = 64 * 1024 * 1024;
    final payload = BytesBuilder(copy: false);
    var cursor = saved;
    final bytes = _loadJournalCache(cache, maxSize);
    if (bytes != null &&
        bytes.length >= headerSize &&
        (bytes.length - headerSize) % recordSize == 0) {
      final data = ByteData.sublistView(bytes);
      final end = (
        id: data.getUint64(0, Endian.little),
        next: data.getInt64(16, Endian.little),
      );
      final live = _state();
      if (end.id == saved.id &&
          end.id == live.mark.id &&
          data.getInt64(8, Endian.little) == saved.next &&
          end.next > saved.next &&
          end.next <= live.mark.next) {
        final continuous = end.next >= live.start;
        for (
          var offset = headerSize;
          offset < bytes.length;
          offset += recordSize
        ) {
          visit(
            JournalChange(
              Uint8List.sublistView(bytes, offset, offset + 16),
              Uint8List.sublistView(bytes, offset + 16, offset + 32),
              data.getUint32(offset + 32, Endian.little),
              data.getUint32(offset + 36, Endian.little) & 0x10 != 0,
            ),
          );
        }
        if (!continuous) return (end: end, continuous: false);
        cursor = end;
        payload.add(Uint8List.sublistView(bytes, headerSize));
      }
    }
    final end = forEachSince(cursor, (change) {
      visit(change);
      if (payload.length >= maxSize - headerSize) return;
      final record = Uint8List(recordSize)
        ..setAll(0, change.identity)
        ..setAll(16, change.parent);
      ByteData.sublistView(record)
        ..setUint32(32, change.reason, Endian.little)
        ..setUint32(36, change.directory ? 0x10 : 0, Endian.little);
      payload.add(record);
    });
    if (end.next > cursor.next &&
        payload.isNotEmpty &&
        payload.length < maxSize - headerSize) {
      final header = ByteData(headerSize)
        ..setUint64(0, end.id, Endian.little)
        ..setInt64(8, saved.next, Endian.little)
        ..setInt64(16, end.next, Endian.little);
      _saveJournalCache(
        cache,
        header.buffer.asUint8List(),
        payload.takeBytes(),
      );
    }
    return (end: end, continuous: true);
  }

  JournalMark forEachSince(
    JournalMark saved,
    void Function(JournalChange) visit,
  ) => using((arena) {
    final current = _state();
    if (current.mark.id != saved.id ||
        saved.next < current.start ||
        saved.next > current.mark.next) {
      throw const JournalUnavailable(
        'Il journal non copre più tutte le modifiche dalla scansione.',
      );
    }
    var cursor = saved.next;
    const size = 256 * 1024;
    final buffer = arena<Uint8>(size);
    final received = arena<Uint32>();
    var total = 0;
    while (cursor < current.mark.next) {
      int read() => _readJournal(
        _handle,
        cursor,
        saved.id,
        _unprivileged ? 1 : 0,
        buffer,
        size,
        received,
      );
      var code = read();
      if (code == 5 && !_unprivileged) {
        _unprivileged = true;
        code = read();
      }
      if (code != 0 || received.value < 8 || received.value > size) {
        throw JournalUnavailable(
          'Impossibile completare la lettura del journal (Windows $code).',
        );
      }
      total += received.value;
      // NTFS can retain more than its configured journal size between trims.
      if (total > 64 * 1024 * 1024) {
        throw const JournalUnavailable(
          'Troppe modifiche nel journal per un aggiornamento incrementale.',
        );
      }
      final data = ByteData.sublistView(buffer.asTypedList(received.value));
      final next = data.getInt64(0, Endian.little);
      if (next <= cursor) {
        throw const JournalUnavailable(
          'La lettura del journal non ha proseguito.',
        );
      }
      _decodeChanges(data, current.mark.next, visit);
      cursor = next;
    }
    final end = _state();
    if (end.mark.id != saved.id ||
        end.mark.next < current.mark.next ||
        end.start > current.mark.next) {
      throw const JournalUnavailable(
        'Il journal è cambiato durante la lettura.',
      );
    }
    return current.mark;
  });
}

Uint8List? _loadJournalCache(File file, int maxSize) {
  try {
    if (file.lengthSync() <= maxSize) {
      final bytes = file.readAsBytesSync();
      if (bytes.length <= maxSize) return bytes;
    }
  } on FileSystemException {
    // An unavailable cache need not prevent reading the live journal.
  }
  return null;
}

void _saveJournalCache(File file, Uint8List header, Uint8List payload) {
  final temp = File('${file.path}.${Random.secure().nextInt(1 << 32)}.tmp');
  try {
    final out = temp.openSync(mode: FileMode.write);
    try {
      out.writeFromSync(header);
      out.writeFromSync(payload);
      out.flushSync();
    } finally {
      out.closeSync();
    }
    temp.renameSync(file.path);
  } on FileSystemException {
    // The current update can still continue from the live journal.
  } finally {
    try {
      if (temp.existsSync()) temp.deleteSync();
    } on FileSystemException {
      // A transient handle can defer cleanup.
    }
  }
}

void _decodeChanges(
  ByteData buffer,
  int until,
  void Function(JournalChange) visit,
) {
  const badRecord = JournalUnavailable(
    'Il journal contiene un formato di record non riconosciuto.',
  );
  var offset = 8;
  while (offset < buffer.lengthInBytes) {
    if (offset + 8 > buffer.lengthInBytes) throw badRecord;
    final length = buffer.getUint32(offset, Endian.little);
    final version = buffer.getUint16(offset + 4, Endian.little);
    if (length < 8 ||
        length % 8 != 0 ||
        offset + length > buffer.lengthInBytes) {
      throw badRecord;
    }
    final layout = switch (version) {
      2 => (idLength: 8, position: 24, reason: 40, attributes: 52, minimum: 60),
      3 => (
        idLength: 16,
        position: 40,
        reason: 56,
        attributes: 68,
        minimum: 76,
      ),
      _ => throw badRecord,
    };
    if (length < layout.minimum) throw badRecord;
    if (buffer.getInt64(offset + layout.position, Endian.little) >= until) {
      return;
    }
    Uint8List fileId(int start) {
      final id = Uint8List(16);
      for (var i = 0; i < layout.idLength; i++) {
        id[i] = buffer.getUint8(offset + start + i);
      }
      return id;
    }

    visit(
      JournalChange(
        fileId(8),
        fileId(8 + layout.idLength),
        buffer.getUint32(offset + layout.reason, Endian.little),
        buffer.getUint32(offset + layout.attributes, Endian.little) & 0x10 != 0,
      ),
    );
    offset += length;
  }
}

Uint8List readNtfsDirectoryId(String nativePath) => using((arena) {
  final id = arena<Uint8>(16);
  final code = _directoryIdentity(
    nativePath.toNativeUtf16(allocator: arena),
    id,
  );
  if (code != 0) {
    throw JournalUnavailable(
      'Identità della cartella non verificabile (Windows $code).',
      code: code,
    );
  }
  return Uint8List.fromList(id.asTypedList(16));
});

String ntfsIdKey(Uint8List id) => String.fromCharCodes(id);
