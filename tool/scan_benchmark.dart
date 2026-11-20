import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:where_is_my_space/core/scan_model.dart';
import 'package:where_is_my_space/core/scanner.dart';
import 'package:where_is_my_space/core/windows_path.dart';
import 'package:where_is_my_space/platform/windows_file_system.dart';

Future<void> main(List<String> args) async {
  final option = args.firstOrNull;
  final backend = switch (option) {
    '--dart' => ScanBackend.dart,
    '--find' => ScanBackend.find,
    '--windows' => ScanBackend.windows,
    _ => null,
  };
  final sources = backend == null ? args : args.skip(1);
  if (sources.isEmpty ||
      option!.startsWith('--') && backend == null ||
      !Platform.isWindows) {
    stderr.writeln(
      r'Uso (Windows): scan_benchmark.exe [--windows|--find|--dart] C:\cartella',
    );
    exitCode = 64;
    return;
  }
  for (final path in sources) {
    await _measure(path, backend ?? ScanBackend.windows);
  }
}

Future<void> _measure(String path, ScanBackend backend) async {
  final scratch = Directory.systemTemp.createTempSync('wims-bench-');
  final clock = Stopwatch()..start();
  final session = ScanSession(
    id: 1,
    path: path,
    backend: backend,
    indexDirectory: scratch.path,
  );
  final events = StreamIterator(session.views);
  try {
    int? firstMs;
    int? firstNavigation;
    int? sampledFolder;
    Stopwatch? navigation;
    ScanView? finalView;
    var request = 0;
    var peakIndexBytes = 0;
    while (await events.moveNext()) {
      final view = events.current;
      if (view.indexBytes > peakIndexBytes) peakIndexBytes = view.indexBytes;
      if (view.entries.isNotEmpty) firstMs ??= clock.elapsedMilliseconds;
      if (view.requestId == 1 && view.status == ScanStatus.running) {
        firstNavigation ??= navigation?.elapsedMilliseconds;
      }
      if (view.status != ScanStatus.running) {
        finalView = view;
        break;
      }
      if (request == 0 && view.entries.any((entry) => entry.canEnter)) {
        sampledFolder = view.entries.firstWhere((entry) => entry.canEnter).id;
        navigation = Stopwatch()..start();
        session.openFolder(sampledFolder, ++request, 0);
      }
    }
    final view = finalView;
    if (view == null) throw StateError('Risultato mancante');
    final root = view.breadcrumbs.first;
    final latencies = <int>[];
    if (view.status == ScanStatus.completed ||
        view.status == ScanStatus.incomplete) {
      for (var i = 0; i < 40; i++) {
        final query = Stopwatch()..start();
        session.openFolder(i.isOdd ? sampledFolder ?? 0 : 0, ++request, 0);
        while (await events.moveNext()) {
          if (events.current.requestId == request) {
            latencies.add(query.elapsedMicroseconds);
            break;
          }
        }
      }
      latencies.sort();
    }
    stdout.writeln(
      jsonEncode({
        'scope': path,
        'backend': backend.name,
        'fileSystem': windowsFileSystem(windowsPath.rootPrefix(root.path)),
        'status': view.status.name,
        'firstRowsMs': firstMs,
        'liveNavigationMs': firstNavigation,
        'childrenP95Ms': latencies.isEmpty
            ? null
            : latencies[(latencies.length * 0.95).ceil() - 1] / 1000,
        'scanMs': view.elapsed.inMilliseconds,
        'examined': view.examined,
        'filesExamined': view.examined - view.directoryCount,
        'directoriesExamined': view.directoryCount,
        'logicalBytes': root.logicalBytes,
        'allocatedBytes': view.canUseAllocation ? root.allocatedBytes : null,
        'allocationCoverage': [view.measuredFiles, view.eligibleFiles],
        'indexBytes': view.indexBytes,
        'sampledPeakIndexBytes': peakIndexBytes,
        'issues': {
          for (final issue in view.issueCounts.entries)
            issue.key.name: issue.value,
        },
        'processPeakRssBytes': ProcessInfo.maxRss,
        'error': view.error,
      }),
    );
    if (view.status == ScanStatus.interrupted) exitCode = 1;
  } finally {
    await events.cancel();
    session.dispose();
    await session.done;
    scratch.deleteSync(recursive: true);
  }
}
