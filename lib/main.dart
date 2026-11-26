import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/archive_freshness.dart';
import 'core/incremental_scan.dart';
import 'core/scan_model.dart';
import 'core/scanner.dart';
import 'core/windows_path.dart';
import 'features/explore/explore_page.dart';
import 'features/explore/recycle_dialog.dart';
import 'features/growth/growth_page.dart';
import 'features/review/review_page.dart';
import 'features/volumes/scan_preferences_dialog.dart';
import 'features/volumes/volumes_page.dart';
import 'platform/desktop.dart';
import 'platform/desktop_recycle.dart';
import 'storage/index_catalog.dart';
import 'storage/scan_preferences.dart';

enum _Tab { volumes, explore, growth, review }

void main() => runApp(const WhereIsMySpaceApp());

class WhereIsMySpaceApp extends StatelessWidget {
  const WhereIsMySpaceApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Where Is My Space?',
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    debugShowCheckedModeBanner: false,
    home: const _Workspace(),
  );

  static ThemeData _theme(Brightness brightness) {
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xFF00766A),
      brightness: brightness,
    );
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      fontFamily: 'Segoe UI',
    );
    return base.copyWith(
      scaffoldBackgroundColor: colors.surfaceContainerLowest,
      textTheme: base.textTheme
          .apply(fontFamily: 'Segoe UI')
          .copyWith(
            bodyMedium: base.textTheme.bodyMedium?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
            bodySmall: base.textTheme.bodySmall?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 40),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 38),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
      ),
    );
  }
}

class _Workspace extends StatefulWidget {
  const _Workspace();

  @override
  State<_Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<_Workspace> {
  static const _navigationChannel = MethodChannel('wims/navigation');
  final _desktop = DesktopServices();
  final _growthPage = GlobalKey<GrowthPageState>();
  final _indexDirectory = defaultIndexDirectory();
  final _lastScans = <String, DateTime>{};
  List<DiskVolume> _volumes = [];
  Timer? _refreshTimer;
  ScanSession? _session;
  StreamSubscription<ScanView>? _subscription;
  ScanView? _view;
  List<IndexedSnapshot> _history = [];
  IndexedSnapshot? get _latest =>
      _history.where((snapshot) => snapshot.available).firstOrNull;
  ScanPreferences _preferences = const ScanPreferences();
  bool _preferencesReady = false;
  String? _scope;
  String? _startError;
  var _scanId = 0;
  var _requestId = 0;
  ScanSort _sort = defaultScanSort;
  var _historyRequest = 0;
  var _loadingVolumes = false;
  var _volumeError = false;
  var _choosingFolder = false;
  var _tab = _Tab.volumes;
  var _cancelling = false;
  var _recycling = false;
  var _checkingRecycle = false;
  RecycleProgress? _recycleProgress;
  var _restored = false;
  ArchiveFolder? _checkedFolder;
  ArchiveFreshness? _freshness;
  var _freshnessRequest = 0;
  ArchivedLocation? _lastLocation;
  Future<void> _locationWrites = Future.value();
  IndexedSnapshot? _openArchive;
  bool _updatingNtfs = false;
  bool _needsFullScan = false;
  String? _incrementalStatus;

  bool get _scanning =>
      _session != null &&
      _startError == null &&
      (_view?.status ?? ScanStatus.running) == ScanStatus.running;
  bool get _canScan =>
      !_scanning && !_recycling && !_choosingFolder && _preferencesReady;

  @override
  void initState() {
    super.initState();
    _navigationChannel.setMethodCallHandler(_onNavigation);
    unawaited(_resumeAtStartup());
    _refreshTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_tab != _Tab.explore) unawaited(_refreshVolumes());
    });
  }

  @override
  void dispose() {
    _navigationChannel.setMethodCallHandler(null);
    _refreshTimer?.cancel();
    unawaited(_subscription?.cancel());
    _session?.dispose();
    super.dispose();
  }

  Future<void> _refreshVolumes({bool refreshHistory = true}) async {
    if (_loadingVolumes) return;
    setState(() => _loadingVolumes = true);
    try {
      final volumes = await _desktop.listVolumes();
      if (!mounted) return;
      setState(() {
        _volumes = volumes;
        _volumeError = false;
      });
      if (refreshHistory && _tab != _Tab.explore) unawaited(_refreshLatest());
    } catch (_) {
      if (mounted) setState(() => _volumeError = true);
    } finally {
      if (mounted) setState(() => _loadingVolumes = false);
    }
  }

  Future<void> _resumeAtStartup() async {
    final locationFuture = loadArchivedLocation(_indexDirectory);
    final location = locationFuture.catchError((Object _) => null);
    await Future.wait([
      _refreshVolumes(refreshHistory: false),
      _refreshLatest(),
      _loadPreferences(),
    ]);
    final saved = await location;
    if (!mounted || _session != null || _tab != _Tab.volumes || !_canScan) {
      return;
    }
    _lastLocation = saved;
    final match = _history
        .where((item) => item.available && item.filename == saved?.filename)
        .firstOrNull;
    final snapshot = match ?? _latest;
    if (snapshot != null) {
      await _openSnapshot(
        snapshot,
        match == null ? 0 : saved!.folderId,
        interactive: false,
      );
      if (mounted && _openArchive?.filename == snapshot.filename) {
        unawaited(_updateArchive());
      }
    }
  }

  Future<void> _chooseFolder() async {
    if (_choosingFolder || _scanning) return;
    setState(() => _choosingFolder = true);
    try {
      final path = await getDirectoryPath(
        confirmButtonText: 'Analizza cartella',
      );
      if (mounted && path != null) await _startScan(path);
    } catch (_) {
      if (mounted) _notify('Impossibile aprire la finestra di scelta.');
    } finally {
      if (mounted) setState(() => _choosingFolder = false);
    }
  }

  Future<void> _refreshLatest() async {
    final request = ++_historyRequest;
    try {
      final history = await findScanHistory(_indexDirectory);
      if (!mounted || request != _historyRequest) return;
      final unchanged =
          history.length == _history.length &&
          Iterable<int>.generate(history.length).every(
            (i) =>
                history[i].filename == _history[i].filename &&
                history[i].available == _history[i].available,
          );
      if (unchanged) return;
      setState(() {
        _history = history;
        _lastScans.clear();
        for (final snapshot in history.where((item) => item.entireVolume)) {
          _lastScans.putIfAbsent(
            snapshot.volumeIdentity,
            () => snapshot.finishedAt,
          );
        }
      });
    } catch (_) {
      // A new scan can still report errors or create a fresh index.
    }
  }

  void _openLatest() {
    final snapshot = _latest;
    if (snapshot != null) unawaited(_openSnapshot(snapshot, 0));
  }

  List<DiskVolume> _matching(String identity) => _volumes
      .where(
        (volume) =>
            volume.available &&
            volume.identity?.toLowerCase() == identity.toLowerCase(),
      )
      .toList();

  DiskVolume? _knownDrive(IndexedSnapshot snapshot) {
    final matches = _matching(snapshot.volumeIdentity);
    final original = windowsPath.rootPrefix(snapshot.scope).toLowerCase();
    return matches
            .where((drive) => drive.root.toLowerCase() == original)
            .firstOrNull ??
        (matches.length == 1 ? matches.single : null);
  }

  bool _connected(IndexedSnapshot snapshot) => Platform.isWindows
      ? _matching(snapshot.volumeIdentity).isNotEmpty
      : Directory(snapshot.scope).existsSync();

  String _displayScope(IndexedSnapshot snapshot) {
    final drive = _knownDrive(snapshot);
    return drive == null ? snapshot.scope : snapshot.onDrive(drive.root);
  }

  String _label(IndexedSnapshot snapshot) => _connected(snapshot)
      ? _displayScope(snapshot)
      : '${snapshot.scope} · unità assente';

  Future<DiskVolume?> _chooseDrive(IndexedSnapshot snapshot) async {
    final known = _knownDrive(snapshot);
    if (known != null) return known;
    final matches = _matching(snapshot.volumeIdentity);
    if (matches.isEmpty) return null;
    return showDialog<DiskVolume>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Scegli la lettera dell’unità'),
        children: [
          for (final drive in matches)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, drive),
              child: Text('${drive.root} · ${drive.name}'),
            ),
        ],
      ),
    );
  }

  Future<void> _openSnapshot(
    IndexedSnapshot snapshot,
    int node, {
    bool interactive = true,
  }) async {
    if (!_canScan || !snapshot.available) return;
    final drive = interactive
        ? await _chooseDrive(snapshot)
        : _knownDrive(snapshot);
    if (!mounted ||
        !_canScan ||
        interactive && drive == null && _connected(snapshot)) {
      return;
    }
    final scope = drive == null ? snapshot.scope : snapshot.onDrive(drive.root);
    _showSession(
      scope,
      ScanSession.restore(
        id: ++_scanId,
        snapshot: snapshot,
        displayScope: scope,
      ),
      restore: true,
      archive: snapshot,
    );
    if (node != 0 || _sort != defaultScanSort) _readFolder(node, 0);
  }

  Future<void> _rescan(IndexedSnapshot snapshot) async {
    if (!Platform.isWindows) {
      await _startScan(snapshot.scope);
      return;
    }
    final drive = await _chooseDrive(snapshot);
    if (mounted && drive != null) {
      await _startScan(
        snapshot.onDrive(drive.root),
        volumeIdentity: snapshot.volumeIdentity,
      );
    }
  }

  Future<void> _loadPreferences() async {
    try {
      final preferences = await loadScanPreferences(_indexDirectory);
      if (mounted) setState(() => _preferences = preferences);
    } catch (_) {
      if (mounted) _notify('Impossibile leggere le cartelle configurate.');
    } finally {
      if (mounted) setState(() => _preferencesReady = true);
    }
  }

  Future<void> _startScan(String scope, {String? volumeIdentity}) async {
    if (_scanning || _recycling) return;
    final root = windowsPath.rootPrefix(scope);
    final identity =
        volumeIdentity ??
        _volumes
            .where((volume) => volume.root.toLowerCase() == root.toLowerCase())
            .firstOrNull
            ?.identity;
    var storage = _indexDirectory;
    if (_preferences.storage case final folder?) {
      final drives = _matching(folder.volume);
      if (drives.length != 1) {
        _notify('Ricollega il disco dell’indice o scegli un’altra posizione.');
        await _editPreferences();
        return;
      }
      storage = folder.onDrive(drives.single.root);
    }
    final exclusions = [
      for (final rule in _preferences.rules)
        if (rule.kind == FolderRuleKind.exclusion &&
            rule.volume.toLowerCase() == identity?.toLowerCase())
          rule.onDrive(root),
    ];
    _showSession(
      scope,
      ScanSession(
        id: ++_scanId,
        path: scope,
        volumeIdentity: identity,
        indexDirectory: storage,
        catalogDirectory: _indexDirectory,
        exclusions: exclusions,
      ),
    );
    if (_sort != defaultScanSort) _readFolder(0, 0);
  }

  void _showSession(
    String scope,
    ScanSession session, {
    bool restore = false,
    IndexedSnapshot? archive,
  }) {
    unawaited(_subscription?.cancel());
    _session?.dispose();
    final id = _scanId;
    setState(() {
      _session = session;
      _scope = scope;
      _view = null;
      _startError = null;
      _requestId = 0;
      _cancelling = false;
      _tab = _Tab.explore;
      _restored = restore;
      _openArchive = archive;
      _incrementalStatus = null;
      _needsFullScan = false;
      _checkedFolder = null;
      _freshness = null;
      _freshnessRequest++;
    });
    _subscription = session.views.listen(
      (view) {
        if (!mounted ||
            view.scanId != _scanId ||
            view.requestId != _requestId) {
          return;
        }
        final finished = _scanning && view.status != ScanStatus.running;
        setState(() {
          _view = view;
          if (finished) _cancelling = false;
          if (finished &&
              view.volumeIdentity != null &&
              view.finishedAt != null &&
              RegExp(r'^[a-zA-Z]:\\$').hasMatch(view.breadcrumbs.first.path)) {
            _lastScans[view.volumeIdentity!] = view.finishedAt!;
          }
        });
        _rememberFolder(view);
        if (restore) _checkFolder(view);
        if (finished && !restore) {
          unawaited(_refreshVolumes());
          if (view.finishedAt != null) unawaited(_refreshLatest());
        }
      },
      onError: (Object error) {
        if (!mounted || _scanId != id) return;
        setState(() {
          _startError = 'Il processo di scansione si è interrotto.';
          _cancelling = false;
        });
      },
    );
  }

  Future<void> _updateArchive() async {
    if (!Platform.isWindows || _updatingNtfs || _recycling) return;
    final snapshot = _openArchive;
    final scope = _scope;
    final mountedDrive = snapshot == null ? null : _knownDrive(snapshot);
    if (snapshot == null ||
        scope == null ||
        mountedDrive?.fileSystem != 'NTFS' ||
        _history
                .where((item) => item.key == snapshot.key)
                .firstOrNull
                ?.filename !=
            snapshot.filename) {
      if (_view case final view?) _checkFolder(view, force: true);
      return;
    }
    final session = _scanId;
    setState(() {
      _updatingNtfs = true;
      _incrementalStatus = 'Aggiornamento incrementale NTFS in corso';
    });
    try {
      final result = await updateNtfsSnapshot(snapshot, scope, _indexDirectory);
      if (!mounted) return;
      if (result.snapshot != null) await _refreshLatest();
      if (!mounted || session != _scanId) return;
      if (result.reason case final reason?) {
        setState(() {
          _incrementalStatus = reason;
          _needsFullScan = true;
        });
      } else if (result.snapshot case final updated?) {
        if (_tab == _Tab.explore && _canScan && !_recycling) {
          await _openSnapshot(
            updated,
            _view?.breadcrumbs.last.id ?? 0,
            interactive: false,
          );
        }
        if (mounted &&
            (_openArchive?.filename == updated.filename ||
                _openArchive?.filename == snapshot.filename)) {
          setState(() {
            _incrementalStatus = result.journalGap
                ? journalGapMessage
                : _openArchive?.filename == updated.filename
                ? 'Indice aggiornato dal journal NTFS · ${result.directoriesRead} cartelle ricontrollate'
                : 'Aggiornamento salvato · apri l’ultimo risultato per visualizzarlo';
            _needsFullScan = result.journalGap;
          });
        }
      } else {
        setState(() {
          _incrementalStatus = 'Journal NTFS verificato · indice invariato';
          _needsFullScan = false;
        });
      }
    } catch (_) {
      if (mounted && session == _scanId) {
        setState(
          () => _incrementalStatus =
              'Aggiornamento incrementale non disponibile.',
        );
      }
    } finally {
      if (mounted) setState(() => _updatingNtfs = false);
    }
  }

  void _rememberFolder(ScanView view) {
    final filename = view.archiveFilename;
    if (filename == null || view.finishedAt == null) return;
    final location = (filename: filename, folderId: view.breadcrumbs.last.id);
    if (location == _lastLocation) return;
    _lastLocation = location;
    _locationWrites = _locationWrites.then((_) async {
      try {
        await saveArchivedLocation(_indexDirectory, location);
      } catch (_) {
        if (_lastLocation == location) _lastLocation = null;
      }
    });
  }

  void _checkFolder(ScanView view, {bool force = false}) {
    if (!Platform.isWindows) return;
    final filename = view.archiveFilename;
    final volume = view.volumeIdentity;
    if (filename == null || volume == null || view.finishedAt == null) return;
    final folder = view.breadcrumbs.last;
    final request = (
      filename: filename,
      id: folder.id,
      path: folder.path,
      volume: volume,
    );
    if (!force && request == _checkedFolder) return;
    final generation = ++_freshnessRequest;
    setState(() {
      _checkedFolder = request;
      _freshness = null;
    });
    unawaited(
      checkArchive(request).then(
        (result) => _showFreshness(generation, result),
        onError: (Object _) =>
            _showFreshness(generation, ArchiveFreshness.unavailable),
      ),
    );
  }

  void _showFreshness(int generation, ArchiveFreshness result) {
    if (mounted && generation == _freshnessRequest) {
      setState(() => _freshness = result);
    }
  }

  void _cancel() {
    if (!_scanning || _cancelling) return;
    setState(() => _cancelling = true);
    _session?.cancel();
  }

  void _readFolder(int id, int offset, {ScanMetric? metric, ScanSort? sort}) {
    if (_startError != null) return;
    setState(() {
      _requestId++;
      _sort = sort ?? _sort;
    });
    _session?.openFolder(id, _requestId, offset, metric: metric, sort: _sort);
  }

  Future<void> _onNavigation(MethodCall call) async {
    if (call.method != 'up' || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (_tab == _Tab.growth) {
      _growthPage.currentState?.goUp();
      return;
    }
    final view = _view;
    if (_tab != _Tab.explore ||
        view == null ||
        view.requestId != _requestId ||
        view.breadcrumbs.length < 2) {
      return;
    }
    _readFolder(view.breadcrumbs[view.breadcrumbs.length - 2].id, 0);
  }

  Future<void> _reveal(String path) async {
    try {
      await _desktop.reveal(path, volumeIdentity: _view?.volumeIdentity);
    } catch (_) {
      if (mounted) _notify('Impossibile aprire la posizione nel file manager.');
    }
  }

  String? _recycleBlocked(ScanEntry entry) {
    final volume = _view?.volumeIdentity;
    if (_view?.finishedAt == null || volume == null || _scanning) {
      return 'Attendi il completamento della scansione.';
    }
    final indexLocations = [
      _indexDirectory,
      ..._history.map((snapshot) => windowsPath.dirname(snapshot.filename)),
      if (_preferences.storage case final rule?)
        for (final drive in _matching(rule.volume)) rule.onDrive(drive.root),
    ];
    if (isProtectedRecyclePath(entry.path, indexLocations)) {
      return 'Percorso protetto da Windows o dall’app.';
    }
    if (entry.issue != null || entry.pending || entry.hasGaps) {
      return 'La scansione non dispone di tutti i dati di questo elemento.';
    }
    return null;
  }

  Future<Set<int>> _recycle(List<ScanEntry> entries) async {
    final volume = _view?.volumeIdentity;
    if (volume == null || _scanning || _recycling || entries.isEmpty) {
      return {};
    }
    final scan = _scanId;
    setState(() {
      _recycling = true;
      _checkingRecycle = true;
    });
    try {
      final candidates = <ScanEntry>[];
      final failures = <RecycleFailure>[];
      for (final entry in entries) {
        final reason = _recycleBlocked(entry);
        if (reason == null) {
          candidates.add(entry);
        } else {
          failures.add((entry: entry, reason: reason));
        }
      }
      final preview = await prepareForRecycle(candidates, volume);
      if (!mounted || scan != _scanId || _tab != _Tab.explore) return {};
      setState(() => _checkingRecycle = false);
      failures.addAll(preview.failures);
      if (preview.ready.isEmpty) {
        await showRecycleReport(context, 0, failures);
        return {};
      }
      final confirmed = await confirmRecycle(context, preview.ready, failures);
      if (confirmed != true || !mounted || _scanId != scan) return {};
      final ready = <RecyclePreview>[];
      for (final target in preview.ready) {
        final reason = _recycleBlocked(target.entry);
        if (reason == null) {
          ready.add(target);
        } else {
          failures.add((entry: target.entry, reason: reason));
        }
      }
      final result = await moveToRecycleBin(
        ready,
        onProgress: (progress) {
          if (mounted) setState(() => _recycleProgress = progress);
        },
      );
      if (mounted) {
        setState(() => _recycleProgress = null);
        if (result.moved.isNotEmpty) {
          unawaited(_refreshVolumes());
          if (_view case final view? when _restored) {
            setState(() => _incrementalStatus = null);
            _checkFolder(view, force: true);
          }
        }
        failures.addAll(result.failures);
        if (failures.isEmpty) {
          _notify('${result.moved.length} nel Cestino.');
        } else {
          await showRecycleReport(context, result.moved.length, failures);
        }
      }
      return result.moved;
    } on RecycleException catch (error) {
      if (mounted) _notify(error.message);
      return {};
    } catch (_) {
      if (mounted) _notify('Impossibile accedere al Cestino di Windows.');
      return {};
    } finally {
      if (mounted) {
        setState(() {
          _recycling = false;
          _checkingRecycle = false;
          _recycleProgress = null;
        });
      }
    }
  }

  Future<void> _openRecycleBin() async {
    try {
      await _desktop.openRecycleBin();
    } catch (_) {
      if (mounted) _notify('Impossibile aprire il Cestino.');
    }
  }

  Future<void> _revealFrom(IndexedSnapshot snapshot, String relative) async {
    if (!Platform.isWindows) {
      await _reveal(
        pathForScope(snapshot.scope).join(snapshot.scope, relative),
      );
      return;
    }
    final drive = await _chooseDrive(snapshot);
    if (!mounted || drive == null) return;
    try {
      await _desktop.reveal(
        windowsPath.join(snapshot.onDrive(drive.root), relative),
        volumeIdentity: snapshot.volumeIdentity,
      );
    } catch (_) {
      if (mounted) _notify('Impossibile aprire la posizione in Esplora file.');
    }
  }

  Future<void> _editPreferences() => showDialog<void>(
    context: context,
    builder: (context) => ScanPreferencesDialog(
      initial: _preferences,
      indexDirectory: _indexDirectory,
      desktop: _desktop,
      onSaved: (value) {
        if (mounted) setState(() => _preferences = value);
      },
    ),
  );

  void _notify(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: colors.surface,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: colors.primary,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      Icons.space_dashboard_outlined,
                      size: 21,
                      color: colors.onPrimary,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      'Where Is My Space?',
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  SegmentedButton<_Tab>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: _Tab.volumes,
                        icon: const Icon(Icons.storage_outlined, size: 17),
                        label: Text(Platform.isWindows ? 'Unità' : 'Cartelle'),
                      ),
                      ButtonSegment(
                        value: _Tab.explore,
                        enabled: _session != null,
                        icon: const Icon(Icons.folder_outlined, size: 17),
                        label: const Text('Esplora'),
                      ),
                      const ButtonSegment(
                        value: _Tab.growth,
                        icon: Icon(Icons.timeline, size: 17),
                        label: Text('Crescita'),
                      ),
                      const ButtonSegment(
                        value: _Tab.review,
                        icon: Icon(Icons.fact_check_outlined, size: 17),
                        label: Text('Da esaminare'),
                      ),
                    ],
                    selected: {_tab},
                    onSelectionChanged: (choice) {
                      setState(() => _tab = choice.single);
                      if (_tab != _Tab.explore) unawaited(_refreshVolumes());
                    },
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
          if (_checkingRecycle || _recycleProgress != null)
            RecycleActivity(progress: _recycleProgress),
          Expanded(
            child: IndexedStack(
              index: _tab.index,
              sizing: StackFit.expand,
              children: [
                ExcludeFocus(
                  excluding: _tab != _Tab.volumes,
                  child: VolumesPage(
                    volumes: _volumes,
                    lastScans: _lastScans,
                    loading: _loadingVolumes,
                    failed: _volumeError,
                    canScan: _canScan,
                    onRefresh: _refreshVolumes,
                    onChoose: _chooseFolder,
                    latest: _latest,
                    onOpenLatest: _openLatest,
                    showVolumes: Platform.isWindows,
                    onSettings: Platform.isWindows ? _editPreferences : null,
                    onScan: (volume) => _startScan(
                      volume.root,
                      volumeIdentity: volume.identity,
                    ),
                  ),
                ),
                if (_scope case final scope?)
                  ExcludeFocus(
                    excluding: _tab != _Tab.explore,
                    child: ExplorePage(
                      key: ValueKey(_scanId),
                      scope: scope,
                      view: _view,
                      startError: _startError,
                      loadingFolder:
                          _startError == null &&
                          (_view?.requestId ?? 0) != _requestId,
                      cancelling: _cancelling,
                      onCancel: _cancel,
                      onRead: _readFolder,
                      onSort: (sort) {
                        final folder = _view?.breadcrumbs.last;
                        if (folder != null) {
                          _readFolder(folder.id, 0, sort: sort);
                        }
                      },
                      onReveal: _reveal,
                      onRecycle: Platform.isWindows ? _recycle : null,
                      recycleBlocked: _recycleBlocked,
                      recycling: _recycling,
                      archived: _restored && Platform.isWindows,
                      freshness: _freshness,
                      incrementalStatus: _incrementalStatus,
                      updatingNtfs: _updatingNtfs,
                      needsFullScan: _needsFullScan,
                      onCheckArchive: _view == null ? null : _updateArchive,
                      onScanFolder: !_canScan || _view == null
                          ? null
                          : () => _startScan(
                              _needsFullScan
                                  ? scope
                                  : _view!.breadcrumbs.last.path,
                              volumeIdentity: _view?.volumeIdentity,
                            ),
                      onOpenRecycleBin: Platform.isWindows
                          ? _openRecycleBin
                          : null,
                      onRescan: () => _startScan(
                        scope,
                        volumeIdentity: _view?.volumeIdentity,
                      ),
                      onMetric: (metric) {
                        final view = _view;
                        if (view != null) {
                          _readFolder(
                            view.breadcrumbs.last.id,
                            0,
                            metric: metric,
                          );
                        }
                      },
                      onAliases: (id) => _session!.aliases(id),
                      onIndexSettings: Platform.isWindows
                          ? _editPreferences
                          : null,
                    ),
                  )
                else
                  const SizedBox.shrink(),
                ExcludeFocus(
                  excluding: _tab != _Tab.growth,
                  child: GrowthPage(
                    key: _growthPage,
                    history: _history,
                    enabled: _tab == _Tab.growth,
                    label: _label,
                    canScan: _canScan,
                    isConnected: _connected,
                    onScan: _rescan,
                    onExplore: _openSnapshot,
                    onReveal: _revealFrom,
                  ),
                ),
                ExcludeFocus(
                  excluding: _tab != _Tab.review,
                  child: ReviewPage(
                    history: _history,
                    enabled: _tab == _Tab.review,
                    label: _label,
                    displayScope: _displayScope,
                    isConnected: _connected,
                    rules: _preferences.rules,
                    onReveal: _revealFrom,
                    onSettings: Platform.isWindows ? _editPreferences : null,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
