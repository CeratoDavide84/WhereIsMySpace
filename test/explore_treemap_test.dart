import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:where_is_my_space/core/scan_model.dart';
import 'package:where_is_my_space/features/explore/explore_page.dart';
import 'package:where_is_my_space/features/explore/recycle_dialog.dart';
import 'package:where_is_my_space/features/explore/treemap.dart';
import 'package:where_is_my_space/platform/desktop_recycle.dart';

void main() {
  test('protegge file di sistema e radici che contengono l’indice', () {
    const index = r'C:\AppData\WhereIsMySpace\index';
    expect(isProtectedRecyclePath(r'C:\PAGEFILE.SYS', [index]), isTrue);
    expect(isProtectedRecyclePath(r'C:\AppData', [index]), isTrue);
    expect(
      isProtectedRecyclePath(r'C:\AppData\WhereIsMySpace\index\scan.sqlite', [
        index,
      ]),
      isTrue,
    );
    expect(isProtectedRecyclePath(r'C:\Build\pagefile.sys', [index]), isFalse);
  });

  testWidgets('Esplora alterna la direzione e segue la voce nella treemap', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1330, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final large = _entry(1, 'Zebra grande', 1000000);
    final small = _entry(2, 'Ape piccola', 1);
    const byName = (column: ScanSortColumn.name, ascending: true);
    const reversed = (column: ScanSortColumn.name, ascending: false);
    var sort = defaultScanSort;
    final changes = <ScanSort>[];
    final reads = <(int, int)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ExplorePage(
              scope: r'C:\Radice',
              view: ScanView(
                scanId: 1,
                requestId: changes.length,
                status: ScanStatus.completed,
                breadcrumbs: [_entry(0, 'Radice', 1000001)],
                entries: sort == byName ? [small] : [large, small],
                mapEntries: [large, small],
                mapRanks: sort == byName ? {1: 104, 2: 0} : const {},
                sort: sort,
                offset: 0,
                childCount: 105,
                examined: 105,
                elapsed: Duration.zero,
                directoryCount: 2,
                issueCounts: const {},
                issueSamples: const [],
                allocationSupported: true,
                measuredFiles: 2,
                eligibleFiles: 2,
              ),
              startError: null,
              loadingFolder: false,
              cancelling: false,
              onCancel: () {},
              onRead: (id, offset) => reads.add((id, offset)),
              onReveal: (_) {},
              onMetric: (_) {},
              onSort: (value) => setState(() {
                sort = value;
                changes.add(value);
              }),
              onAliases: (_) async => const [],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Ordina per Nome'));
    await tester.pumpAndSettle();
    final tile = find.descendant(
      of: find.byType(Treemap),
      matching: find.text('Zebra grande'),
    );
    await tester.tap(tile);
    await tester.pump(const Duration(milliseconds: 320));
    expect(reads, [(0, 100)]);
    await tester.tap(find.byTooltip('Nome · ordine crescente'));
    await tester.pumpAndSettle();
    expect(changes, [byName, reversed]);
    expect(find.byTooltip('Nome · ordine decrescente'), findsOneWidget);
  });

  testWidgets('Cestino mostra l’elemento in corso e conta gli esiti', (
    tester,
  ) async {
    final current = _entry(3, 'Build 3', 300);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: RecycleActivity(progress: null))),
    );
    expect(find.text('Verifica degli elementi selezionati…'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      isNull,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecycleActivity(
            progress: (
              current: current,
              completed: 2,
              total: 4,
              moved: 1,
              failed: 1,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Spostamento nel Cestino · Build 3'), findsOneWidget);
    expect(
      find.text('2 di 4 elaborati · 1 nel Cestino · 1 saltati'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.5,
    );
  });

  testWidgets(
    'selezione condivisa su finestra larga e navigazione dal gruppo Altri',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 760);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final top = _entry(1, 'Progetto', 1000000);
      final tiny = _entry(2, 'Piccolo', 1);
      final data = ScanView(
        scanId: 1,
        requestId: 0,
        status: ScanStatus.completed,
        breadcrumbs: [_entry(0, 'Radice', 1000001)],
        entries: [top, tiny],
        mapEntries: [top, tiny],
        offset: 0,
        childCount: 2,
        examined: 2,
        elapsed: Duration.zero,
        directoryCount: 2,
        issueCounts: const {},
        issueSamples: const [],
        allocationSupported: true,
        measuredFiles: 2,
        eligibleFiles: 2,
      );
      final opened = <int>[];
      final recycled = <List<int>>[];
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExplorePage(
              scope: r'C:\Radice',
              view: data,
              startError: null,
              loadingFolder: false,
              cancelling: false,
              onCancel: () {},
              onRead: (id, offset) => opened.add(id),
              onReveal: (_) {},
              onMetric: (_) {},
              onAliases: (_) async => const [],
              onRecycle: (entries) async {
                recycled.add(entries.map((entry) => entry.id).toList());
                return {tiny.id};
              },
              recycleBlocked: (entry) => entry.id == top.id ? 'Protetto' : null,
            ),
          ),
        ),
      );
      final map = find.byType(Treemap);
      final recycleButton = find.ancestor(
        of: find.text('Sposta nel Cestino'),
        matching: find.byWidgetPredicate((widget) => widget is TextButton),
      );
      final tile = find.descendant(of: map, matching: find.text('Progetto'));
      final selection = find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.selected == true,
      );
      expect(find.text('Progetto'), findsNWidgets(2));
      await tester.tap(tile);
      await tester.pump(const Duration(milliseconds: 320));
      await tester.pumpAndSettle();
      expect(selection, findsNWidgets(2));
      expect(tester.widget<TextButton>(recycleButton).onPressed, isNull);
      await tester.tap(tile);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(opened, [1]);

      tester.view.physicalSize = const Size(765, 720);
      await tester.pumpAndSettle();
      expect(find.text('Elenco'), findsOneWidget);
      await tester.tap(find.text('Mappa'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Altri (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Piccolo'), findsWidgets);
      await tester.tap(find.byTooltip('Copia percorso'));
      await tester.pumpAndSettle();
      expect(copied, [tiny.path]);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('select-1')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Checkbox>(find.byKey(const ValueKey('select-2'))).value,
        isTrue,
      );
      expect(
        tester.widget<Checkbox>(find.byKey(const ValueKey('select-1'))).value,
        isTrue,
      );
      expect(find.text('2 selezionati'), findsOneWidget);
      await tester.tap(find.byTooltip('Sposta nel Cestino'));
      await tester.pumpAndSettle();
      expect(recycled, [
        [tiny.id, top.id],
      ]);
      expect(
        tester.widget<Checkbox>(find.byKey(const ValueKey('select-1'))).value,
        isTrue,
      );
      expect(find.text('Spostato nel Cestino'), findsOneWidget);
      expect(find.text('Ripeti scansione'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

ScanEntry _entry(int id, String name, int bytes) => ScanEntry(
  id: id,
  name: name,
  path: 'C:\\Radice\\$name',
  directory: true,
  logicalBytes: bytes,
  allocatedBytes: bytes,
  metric: ScanMetric.allocated,
  modifiedMillis: null,
  pending: false,
  hasGaps: false,
  issue: null,
);
