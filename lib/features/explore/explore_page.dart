import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/archive_freshness.dart';
import '../../core/scan_model.dart';
import '../../ui/format.dart';
import '../../ui/surfaces.dart';
import 'treemap.dart';

class ExplorePage extends StatefulWidget {
  const ExplorePage({
    required this.scope,
    required this.view,
    required this.startError,
    required this.loadingFolder,
    required this.cancelling,
    required this.onCancel,
    required this.onRead,
    required this.onReveal,
    required this.onMetric,
    required this.onAliases,
    this.onIndexSettings,
    this.onRecycle,
    this.onSort,
    this.recycleBlocked,
    this.recycling = false,
    this.onOpenRecycleBin,
    this.onRescan,
    this.archived = false,
    this.freshness,
    this.incrementalStatus,
    this.updatingNtfs = false,
    this.needsFullScan = false,
    this.onCheckArchive,
    this.onScanFolder,
    super.key,
  });

  final String scope;
  final ScanView? view;
  final String? startError;
  final bool loadingFolder;
  final bool cancelling;
  final VoidCallback onCancel;
  final void Function(int id, int offset) onRead;
  final ValueChanged<String> onReveal;
  final ValueChanged<ScanMetric> onMetric;
  final ValueChanged<ScanSort>? onSort;
  final Future<List<ScanAlias>> Function(int) onAliases;
  final VoidCallback? onIndexSettings;
  final Future<Set<int>> Function(List<ScanEntry> entries)? onRecycle;
  final String? Function(ScanEntry entry)? recycleBlocked;
  final bool recycling;
  final VoidCallback? onOpenRecycleBin;
  final VoidCallback? onRescan;
  final bool archived;
  final ArchiveFreshness? freshness;
  final String? incrementalStatus;
  final bool updatingNtfs;
  final bool needsFullScan;
  final VoidCallback? onCheckArchive;
  final VoidCallback? onScanFolder;

  @override
  State<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends State<ExplorePage> {
  static const _rowHeight = 54.0;
  final _listFocus = FocusNode(debugLabel: 'Risultati scansione');
  final _scroll = ScrollController();
  final _recycled = <int>{};
  final _selection = <int, ScanEntry>{};
  ScanEntry? get _single =>
      _selection.length == 1 ? _selection.values.single : null;
  int? _cursorId;
  int? _anchorId;
  var _pointerModifiers = (extend: false, toggle: false);
  bool _focused = false;
  bool _showMap = false;
  bool _pickRank = false;
  int? _targetRank;

  @override
  void dispose() {
    _listFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ExplorePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final view = widget.view;
    if (view != null &&
        view.breadcrumbs.last.id != oldWidget.view?.breadcrumbs.last.id) {
      _clear();
      _targetRank = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    }
    if (view != null && _selection.isNotEmpty) {
      for (final row in [...view.entries, ...view.mapEntries]) {
        if (_selection.containsKey(row.id)) _selection[row.id] = row;
      }
    }
    final rank = _targetRank;
    if (_pickRank &&
        view != null &&
        !widget.loadingFolder &&
        rank != null &&
        rank >= view.offset &&
        rank < view.offset + view.entries.length) {
      _select(view.entries[rank - view.offset]);
      _pickRank = false;
    }
    if (view != null && !widget.loadingFolder && _targetRank != null) {
      _scrollAfterPage(view);
    }
  }

  void _read(int id, [int offset = 0]) {
    setState(() {
      if (id != widget.view?.breadcrumbs.last.id) _clear();
      _anchorId = null;
      _targetRank = null;
      _pickRank = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    widget.onRead(id, offset);
  }

  void _clear() {
    _selection.clear();
    _cursorId = null;
    _anchorId = null;
  }

  void _select(ScanEntry entry, {bool extend = false, bool toggle = false}) {
    if (widget.recycling) return;
    final rows = widget.view?.entries ?? const <ScanEntry>[];
    final anchor = rows.indexWhere((row) => row.id == _anchorId);
    final end = rows.indexWhere((row) => row.id == entry.id);
    _cursorId = entry.id;
    if (extend && anchor >= 0 && end >= 0) {
      if (!toggle) _selection.clear();
      final first = anchor < end ? anchor : end;
      final last = anchor > end ? anchor : end;
      for (final row in rows.getRange(first, last + 1)) {
        _selection[row.id] = row;
      }
    } else {
      _anchorId = entry.id;
      if (!toggle) _selection.clear();
      if (toggle && _selection.containsKey(entry.id)) {
        _selection.remove(entry.id);
      } else {
        _selection[entry.id] = entry;
      }
    }
  }

  void _selectWithPointer(ScanEntry entry) => _select(
    entry,
    extend: _pointerModifiers.extend,
    toggle: _pointerModifiers.toggle,
  );

  void _activatePointer(ScanEntry entry) {
    if (!_pointerModifiers.extend && !_pointerModifiers.toggle) {
      _activate(entry);
    }
  }

  void _selectOnMap(ScanEntry entry) {
    final view = widget.view;
    if (view == null || widget.loadingFolder) return;
    final rank =
        view.mapRanks[entry.id] ??
        view.mapEntries.indexWhere((row) => row.id == entry.id);
    if (rank < 0) return;
    setState(() {
      _selectWithPointer(entry);
      _targetRank = rank;
      _pickRank = false;
    });
    _showRank(view, rank);
  }

  void _showOthers(int sizeRank) {
    final view = widget.view;
    if (view == null ||
        widget.loadingFolder ||
        sizeRank >= view.mapEntries.length) {
      return;
    }
    final firstOther = view.mapEntries[sizeRank];
    final rank = view.mapRanks[firstOther.id] ?? sizeRank;
    setState(() {
      _showMap = false;
      _pickRank =
          !(rank >= view.offset && rank < view.offset + view.entries.length);
      if (!_pickRank) _select(view.entries[rank - view.offset]);
      _targetRank = rank;
    });
    _showRank(view, rank);
  }

  void _changeSort(ScanSortColumn column) {
    final sort = widget.view?.sort;
    if (sort == null || widget.loadingFolder) return;
    _anchorId = null;
    _targetRank = null;
    _pickRank = false;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    widget.onSort?.call((
      column: column,
      ascending: sort.column == column
          ? !sort.ascending
          : column == ScanSortColumn.name,
    ));
  }

  void _showRank(ScanView view, int rank) {
    if (rank < view.offset || rank >= view.offset + scanPageSize) {
      widget.onRead(
        view.breadcrumbs.last.id,
        rank ~/ scanPageSize * scanPageSize,
      );
    } else {
      _scrollAfterPage(view);
    }
  }

  void _scrollAfterPage(ScanView view) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final rank = _targetRank;
      if (!mounted ||
          !_scroll.hasClients ||
          rank == null ||
          widget.view?.requestId != view.requestId ||
          rank < view.offset ||
          rank >= view.offset + view.entries.length) {
        return;
      }
      final index = view.entries.indexWhere((row) => row.id == _cursorId);
      _ensureVisible(index >= 0 ? index : rank - view.offset);
      _targetRank = null;
    });
  }

  Future<void> _showAliases(ScanEntry entry) async {
    List<ScanAlias> aliases;
    try {
      aliases = await widget.onAliases(entry.id);
    } catch (_) {
      aliases = const [];
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Hard link rilevati'),
        content: SizedBox(
          width: 660,
          height: aliases.isEmpty ? 100 : 280,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                aliases.isEmpty
                    ? 'I percorsi condivisi sono momentaneamente indisponibili.'
                    : 'I percorsi elencati puntano allo stesso file. Possono esistere altri hard link fuori dalla scansione.',
              ),
              if (aliases.isNotEmpty)
                Expanded(
                  child: ListView.builder(
                    itemCount: aliases.length,
                    itemBuilder: (context, index) {
                      final alias = aliases[index];
                      return ListTile(
                        title: SelectableText(alias.path),
                        subtitle: Text(
                          alias.attributed ? 'Spazio attribuito qui' : 'Alias',
                        ),
                        trailing: IconButton(
                          tooltip: 'Apri posizione',
                          onPressed: () => widget.onReveal(alias.path),
                          icon: const Icon(Icons.folder_open_outlined),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Chiudi'),
          ),
        ],
      ),
    );
  }

  void _goUp() {
    final chain = widget.view?.breadcrumbs;
    if (widget.loadingFolder || chain == null || chain.length < 2) return;
    _read(chain[chain.length - 2].id);
  }

  void _activate(ScanEntry row) {
    if (widget.loadingFolder || _recycled.contains(row.id)) return;
    if (row.canEnter) {
      _read(row.id);
    } else {
      widget.onReveal(row.path);
    }
  }

  Future<void> _copyPath(String path, {bool multiple = false}) async {
    String message;
    try {
      await Clipboard.setData(ClipboardData(text: path));
      message = multiple
          ? 'Percorsi copiati negli appunti.'
          : 'Percorso copiato negli appunti.';
    } catch (_) {
      message = 'Impossibile copiare il percorso.';
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 2),
          ),
        );
    }
  }

  String? _recycleReason() {
    if (widget.loadingFolder || widget.recycling) return 'Operazione in corso.';
    if (_selection.isEmpty) return 'Seleziona file o cartelle.';
    if (_selection.values.any(
      (entry) =>
          !_recycled.contains(entry.id) &&
          widget.recycleBlocked?.call(entry) == null,
    )) {
      return null;
    }
    final single = _single;
    return single == null
        ? 'Nessun elemento selezionato può essere spostato.'
        : _recycled.contains(single.id)
        ? 'Elemento già spostato nel Cestino.'
        : widget.recycleBlocked?.call(single);
  }

  Future<void> _moveSelection() async {
    final recycle = widget.onRecycle;
    if (recycle == null || _recycleReason() != null) return;
    final moved = await recycle(
      _selection.values.where((row) => !_recycled.contains(row.id)).toList(),
    );
    if (moved.isNotEmpty && mounted) {
      setState(() {
        _recycled.addAll(moved);
        moved.forEach(_selection.remove);
      });
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    final rows = widget.view?.entries ?? const <ScanEntry>[];
    if (event is KeyUpEvent || widget.loadingFolder) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyDownEvent &&
        key == LogicalKeyboardKey.keyC &&
        keyboard.isControlPressed &&
        !keyboard.isAltPressed) {
      final folder = widget.view?.breadcrumbs.last;
      if (folder != null) _copySelection(folder);
      return KeyEventResult.handled;
    }
    if (rows.isEmpty) return KeyEventResult.ignored;
    if (event is KeyDownEvent && !widget.recycling) {
      if (key == LogicalKeyboardKey.escape && _selection.isNotEmpty) {
        setState(_clear);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyA &&
          keyboard.isControlPressed &&
          !keyboard.isAltPressed) {
        setState(
          () => _selection.addEntries(
            rows
                .where((row) => !_recycled.contains(row.id))
                .map((row) => MapEntry(row.id, row)),
          ),
        );
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.space && keyboard.isControlPressed) {
        final row =
            rows.where((row) => row.id == _cursorId).firstOrNull ?? rows.first;
        setState(() => _select(row, toggle: true));
        return KeyEventResult.handled;
      }
    }
    if (event is KeyDownEvent &&
        key == LogicalKeyboardKey.delete &&
        !keyboard.isShiftPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        widget.onRecycle != null) {
      _moveSelection();
      return KeyEventResult.handled;
    }
    final selectedIndex = rows.indexWhere((row) => row.id == _cursorId);
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.arrowRight) {
      final row = rows[selectedIndex < 0 ? 0 : selectedIndex];
      if (key == LogicalKeyboardKey.enter || row.canEnter) _activate(row);
      return KeyEventResult.handled;
    }
    final int next;
    if (key == LogicalKeyboardKey.arrowDown) {
      next = (selectedIndex + 1).clamp(0, rows.length - 1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      next = (selectedIndex - 1).clamp(0, rows.length - 1);
    } else if (key == LogicalKeyboardKey.home) {
      next = 0;
    } else if (key == LogicalKeyboardKey.end) {
      next = rows.length - 1;
    } else {
      return KeyEventResult.ignored;
    }
    setState(() {
      if (keyboard.isControlPressed && !keyboard.isShiftPressed) {
        _cursorId = rows[next].id;
      } else {
        _select(
          rows[next],
          extend: keyboard.isShiftPressed,
          toggle: keyboard.isControlPressed,
        );
      }
    });
    _ensureVisible(next);
    return KeyEventResult.handled;
  }

  void _copySelection(ScanEntry folder) => _copyPath(
    _selection.isEmpty
        ? folder.path
        : _selection.values.map((row) => row.path).join('\r\n'),
    multiple: _selection.length > 1,
  );

  void _ensureVisible(int row) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final top = row * _rowHeight;
    final bottom = top + _rowHeight;
    if (top < position.pixels) _scroll.jumpTo(top);
    if (bottom > position.pixels + position.viewportDimension) {
      _scroll.jumpTo(
        (bottom - position.viewportDimension).clamp(
          0,
          position.maxScrollExtent,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final current = view?.breadcrumbs.last;
    final recycleReason = _recycleReason();
    final active =
        widget.startError == null &&
        (view?.status ?? ScanStatus.running) == ScanStatus.running;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): _goUp,
      },
      child: Listener(
        onPointerDown: (_) {
          final keyboard = HardwareKeyboard.instance;
          _pointerModifiers = (
            extend: keyboard.isShiftPressed,
            toggle: keyboard.isControlPressed,
          );
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final split = constraints.maxWidth >= 990;
              final list = _list(view, active);
              final map = Treemap(
                view: view,
                selectedIds: _selection.keys.toSet(),
                onSelect: _selectOnMap,
                onOpen: _activatePointer,
                onOthers: _showOthers,
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _ScanSummary(
                    scope: widget.scope,
                    view: view,
                    startError: widget.startError,
                    running: active,
                    cancelling: widget.cancelling,
                    onCancel: widget.onCancel,
                  ),
                  if (widget.archived && view?.finishedAt != null)
                    _ArchiveCheck(
                      freshness: widget.freshness,
                      incrementalStatus: widget.incrementalStatus,
                      updatingNtfs: widget.updatingNtfs,
                      needsFullScan: widget.needsFullScan,
                      onCheck: widget.loadingFolder
                          ? null
                          : widget.onCheckArchive,
                      onScan: widget.loadingFolder ? null : widget.onScanFolder,
                    ),
                  if (view?.lowSpace == true && widget.onIndexSettings != null)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: widget.onIndexSettings,
                        icon: const Icon(Icons.storage_outlined),
                        label: const Text('Scegli un altro disco per l’indice'),
                      ),
                    ),
                  const SizedBox(height: 12),
                  SpacePanel(
                    child: Row(
                      children: [
                        Expanded(
                          child: _PathBar(
                            breadcrumbs: view?.breadcrumbs ?? const [],
                            loading: widget.loadingFolder,
                            onUp: _goUp,
                            onRead: _read,
                          ),
                        ),
                        if (view != null) ...[
                          Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: _MetricSelector(
                              view: view,
                              loading: widget.loadingFolder,
                              onChange: (metric) {
                                _targetRank = null;
                                _anchorId = null;
                                if (_scroll.hasClients) _scroll.jumpTo(0);
                                widget.onMetric(metric);
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (widget.loadingFolder)
                    const LinearProgressIndicator(minHeight: 2),
                  if (current != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 5,
                        horizontal: 2,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${formatBytes(current.bytes)} ${_bytesLabel(current.metric)} in questa cartella'
                              '${current.pending
                                  ? ' · parziale'
                                  : current.hasGaps
                                  ? ' · con lacune'
                                  : ''}',
                              style: Theme.of(context).textTheme.labelMedium,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (!split)
                            SegmentedButton<bool>(
                              showSelectedIcon: false,
                              segments: const [
                                ButtonSegment(
                                  value: false,
                                  label: Text('Elenco'),
                                ),
                                ButtonSegment(
                                  value: true,
                                  label: Text('Mappa'),
                                ),
                              ],
                              selected: {_showMap},
                              onSelectionChanged: (selection) {
                                setState(() => _showMap = selection.single);
                                if (!_showMap && _targetRank != null) {
                                  _scrollAfterPage(view!);
                                }
                              },
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: split
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(flex: 6, child: list),
                              const SizedBox(width: 12),
                              Expanded(flex: 4, child: map),
                            ],
                          )
                        : IndexedStack(
                            index: _showMap ? 1 : 0,
                            sizing: StackFit.expand,
                            children: [
                              ExcludeFocus(excluding: _showMap, child: list),
                              ExcludeFocus(excluding: !_showMap, child: map),
                            ],
                          ),
                  ),
                  if (view != null && current != null) ...[
                    const SizedBox(height: 8),
                    if (_recycled.isNotEmpty)
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Text(
                            'Per aggiornare dimensioni e mappa, ripeti la scansione.',
                          ),
                          TextButton(
                            onPressed: widget.onOpenRecycleBin,
                            child: const Text('Apri Cestino'),
                          ),
                          TextButton(
                            onPressed: widget.recycling
                                ? null
                                : widget.onRescan,
                            child: const Text('Ripeti scansione'),
                          ),
                        ],
                      ),
                    SpacePanel(
                      child: _TableFooter(
                        view: view,
                        selected: _single,
                        selectionCount: _selection.length,
                        onClear: () => setState(_clear),
                        onReveal:
                            _selection.length > 1 ||
                                _recycled.contains(_single?.id)
                            ? null
                            : () => widget.onReveal(
                                _single?.path ?? current.path,
                              ),
                        onCopy: () => _copySelection(current),
                        showRecycle: widget.onRecycle != null,
                        recycleReason: recycleReason,
                        onRecycle: recycleReason == null
                            ? _moveSelection
                            : null,
                        onAliases: _single?.hardLink == true
                            ? () => _showAliases(_single!)
                            : null,
                        onPrevious: view.offset > 0 && !widget.loadingFolder
                            ? () =>
                                  _read(current.id, view.offset - scanPageSize)
                            : null,
                        onNext:
                            view.offset + scanPageSize < view.childCount &&
                                !widget.loadingFolder
                            ? () =>
                                  _read(current.id, view.offset + scanPageSize)
                            : null,
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _list(ScanView? view, bool active) => SpacePanel(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 575;
        final showRatio = constraints.maxWidth >= 445;
        final colors = Theme.of(context).colorScheme;
        final canSort =
            view != null && widget.onSort != null && !widget.loadingFolder;
        final labels = {
          ScanSortColumn.name: 'Nome',
          ScanSortColumn.size: view?.metric == ScanMetric.allocated
              ? 'Su disco'
              : 'Logica',
          ScanSortColumn.ratio: '% del padre',
          ScanSortColumn.modified: 'Ultima modifica',
        };
        Widget header(ScanSortColumn column) {
          final sort = view?.sort;
          return _SortHeader(
            label: labels[column]!,
            ascending: sort?.column == column ? sort?.ascending : null,
            onPressed: canSort ? () => _changeSort(column) : null,
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ColoredBox(
              color: colors.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 2,
                ),
                child: _TableColumns(
                  wide: wide,
                  showRatio: showRatio,
                  name: Row(
                    children: [
                      Flexible(child: header(ScanSortColumn.name)),
                      if (!wide && widget.onSort != null)
                        PopupMenuButton<ScanSortColumn>(
                          enabled: canSort,
                          tooltip: 'Ordina elenco',
                          icon: const Icon(Icons.sort, size: 18),
                          initialValue: view?.sort.column,
                          onSelected: _changeSort,
                          itemBuilder: (_) => [
                            for (final item in labels.entries)
                              PopupMenuItem(
                                value: item.key,
                                child: Text(item.value),
                              ),
                          ],
                        ),
                    ],
                  ),
                  size: header(ScanSortColumn.size),
                  ratio: header(ScanSortColumn.ratio),
                  modified: header(ScanSortColumn.modified),
                ),
              ),
            ),
            Expanded(
              child: Focus(
                focusNode: _listFocus,
                onFocusChange: (value) => setState(() => _focused = value),
                onKeyEvent: _handleKey,
                child: _rows(
                  view,
                  wide: wide,
                  showRatio: showRatio,
                  running: active,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  Widget _rows(
    ScanView? view, {
    required bool wide,
    required bool showRatio,
    required bool running,
  }) {
    if (view == null || view.entries.isEmpty) {
      return Center(
        child: Text(
          running
              ? 'In attesa dei primi elementi…'
              : (widget.startError != null || view?.error != null)
              ? 'Nessun risultato disponibile.'
              : 'Nessun elemento da mostrare.',
        ),
      );
    }
    return Scrollbar(
      controller: _scroll,
      child: ListView.builder(
        controller: _scroll,
        itemExtent: _rowHeight,
        itemCount: view.entries.length,
        itemBuilder: (context, index) {
          final row = view.entries[index];
          return _EntryRow(
            key: ValueKey(row.id),
            row: row,
            parentBytes: view.breadcrumbs.last.bytes,
            selected: _selection.containsKey(row.id),
            recycled: _recycled.contains(row.id),
            focused: _focused && row.id == _cursorId,
            wide: wide,
            showRatio: showRatio,
            onSelect: () {
              _listFocus.requestFocus();
              setState(() => _selectWithPointer(row));
            },
            onToggle:
                _recycled.contains(row.id) ||
                    widget.loadingFolder ||
                    widget.recycling
                ? null
                : () {
                    _listFocus.requestFocus();
                    setState(() => _select(row, toggle: true));
                  },
            onActivate: () {
              _listFocus.requestFocus();
              _activatePointer(row);
            },
          );
        },
      ),
    );
  }
}

class _ArchiveCheck extends StatelessWidget {
  const _ArchiveCheck({
    required this.freshness,
    required this.incrementalStatus,
    required this.updatingNtfs,
    required this.needsFullScan,
    required this.onCheck,
    required this.onScan,
  });

  final ArchiveFreshness? freshness;
  final String? incrementalStatus;
  final bool updatingNtfs;
  final bool needsFullScan;
  final VoidCallback? onCheck;
  final VoidCallback? onScan;

  @override
  Widget build(BuildContext context) {
    final label =
        incrementalStatus ??
        switch (freshness) {
          null => 'Risultato salvato · controllo rapido in corso',
          ArchiveFreshness.unchanged =>
            'Risultato salvato · metadati invariati nel ramo controllato',
          ArchiveFreshness.changed =>
            'Risultato salvato · rilevate modifiche nel ramo',
          ArchiveFreshness.partial =>
            'Risultato salvato · controllo rapido parziale',
          ArchiveFreshness.unavailable =>
            'Risultato salvato · controllo rapido non disponibile',
        };
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 3, 2, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: Theme.of(context).textTheme.labelMedium),
          ),
          IconButton(
            tooltip: 'Controlla e aggiorna l’indice',
            onPressed: updatingNtfs ? null : onCheck,
            icon: const Icon(Icons.refresh, size: 18),
          ),
          TextButton(
            onPressed: onScan,
            child: Text(
              needsFullScan
                  ? 'Rianalizza perimetro'
                  : 'Analizza questa cartella',
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricSelector extends StatelessWidget {
  const _MetricSelector({
    required this.view,
    required this.loading,
    required this.onChange,
  });

  final ScanView view;
  final bool loading;
  final ValueChanged<ScanMetric> onChange;

  @override
  Widget build(BuildContext context) {
    final measured = formatCount(view.measuredFiles);
    final total = formatCount(view.eligibleFiles);
    final reason = !view.allocationSupported
        ? 'Allocazione non disponibile su questa scansione'
        : 'Allocazione rilevata per $measured di $total file censiti';
    return Tooltip(
      message: reason,
      child: DropdownButton<ScanMetric>(
        value: view.metric,
        onChanged: loading || !view.canUseAllocation
            ? null
            : (value) => onChange(value!),
        items: [
          const DropdownMenuItem(
            value: ScanMetric.logical,
            child: Text('Dimensione logica'),
          ),
          if (view.canUseAllocation)
            const DropdownMenuItem(
              value: ScanMetric.allocated,
              child: Text('Dimensione su disco'),
            ),
        ],
      ),
    );
  }
}

class _ScanSummary extends StatelessWidget {
  const _ScanSummary({
    required this.scope,
    required this.view,
    required this.startError,
    required this.running,
    required this.cancelling,
    required this.onCancel,
  });

  final String scope;
  final ScanView? view;
  final String? startError;
  final bool running;
  final bool cancelling;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final data = view;
    final used = data?.volumeUsedBytes;
    final unattributed = used == null || data?.metric != ScanMetric.allocated
        ? 0
        : used - data!.breadcrumbs.first.allocatedBytes;
    final status = switch (startError == null
        ? data?.status
        : ScanStatus.interrupted) {
      ScanStatus.running => cancelling ? 'Annullamento…' : 'Scansione in corso',
      ScanStatus.completed => 'Scansione completata',
      ScanStatus.incomplete => 'Completata con lacune',
      ScanStatus.cancelled => 'Scansione annullata',
      ScanStatus.interrupted => 'Scansione interrotta',
      null => startError == null ? 'Avvio scansione…' : 'Scansione interrotta',
    };
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SpacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Row(
              children: [
                Icon(
                  running ? Icons.radar_rounded : Icons.analytics_outlined,
                  color: colors.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(status, style: theme.textTheme.titleMedium),
                      Tooltip(
                        message: scope,
                        child: Text(
                          scope,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
                if (running)
                  OutlinedButton(
                    onPressed: cancelling ? null : onCancel,
                    child: const Text('Annulla'),
                  ),
                if (data != null && data.issueCount > 0)
                  TextButton.icon(
                    onPressed: () => _showCoverage(context, data),
                    icon: const Icon(Icons.info_outline, size: 17),
                    label: const Text('Copertura'),
                  ),
              ],
            ),
          ),
          if (running) const LinearProgressIndicator(minHeight: 2),
          ColoredBox(
            color: colors.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 9, 16, 9),
              child: Wrap(
                spacing: 24,
                runSpacing: 4,
                children: [
                  Text(
                    '${formatCount(data?.examined ?? 0)} elementi esaminati',
                  ),
                  Text(
                    '${formatBytes(data?.breadcrumbs.first.bytes ?? 0)} ${_bytesLabel(data?.metric ?? ScanMetric.logical)} censiti',
                  ),
                  Text(formatElapsed(data?.elapsed ?? Duration.zero)),
                  if (data != null && !data.canUseAllocation)
                    Text(
                      data.allocationSupported
                          ? 'Allocazione ${formatCount(data.measuredFiles)}/${formatCount(data.eligibleFiles)} file'
                          : 'Allocazione indisponibile',
                    ),
                  if (data?.finishedAt case final date?) Text(formatDate(date)),
                  if (unattributed > 0)
                    Tooltip(
                      message: 'Differenza rispetto all’uso del volume indicato da Windows. Può includere metadati del filesystem, aree inaccessibili e allocazioni escluse.',
                      child: Text('${formatBytes(unattributed)} non spiegati'),
                    ),
                  if (data != null && data.issueCount > 0)
                    Text(_issueCaption(data.issueCount)),
                ],
              ),
            ),
          ),
          if (startError ?? data?.error case final message?)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: Text(message, style: TextStyle(color: colors.error)),
            ),
        ],
      ),
    );
  }

  void _showCoverage(BuildContext context, ScanView data) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Copertura della scansione'),
        content: SizedBox(
          width: 760,
          height: 340,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                data.issueCount == data.issueSamples.length
                    ? _issueCaption(data.issueCount)
                    : '${data.issueSamples.length} esempi su ${formatCount(data.issueCount)} segnalazioni',
              ),
              for (final item in data.issueCounts.entries)
                Text('${_reason(item.key)} (${formatCount(item.value)})'),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.separated(
                  itemCount: data.issueSamples.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final issue = data.issueSamples[index];
                    final code = issue.code;
                    return ListTile(
                      dense: true,
                      title: Text(
                        '${_reason(issue.kind)}${code == null ? '' : ' (Windows $code)'}',
                      ),
                      subtitle: SelectableText(issue.path),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Chiudi'),
          ),
        ],
      ),
    );
  }
}

class _PathBar extends StatelessWidget {
  const _PathBar({
    required this.breadcrumbs,
    required this.loading,
    required this.onUp,
    required this.onRead,
  });

  final List<ScanEntry> breadcrumbs;
  final bool loading;
  final VoidCallback onUp;
  final ValueChanged<int> onRead;

  @override
  Widget build(BuildContext context) {
    final current = breadcrumbs.lastOrNull;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Cartella superiore (Alt+Sinistra)',
            onPressed: loading || breadcrumbs.length < 2 ? null : onUp,
            icon: const Icon(Icons.arrow_upward, size: 20),
          ),
          if (current != null)
            Expanded(
              child: Tooltip(
                message: current.path,
                child: Text(
                  current.path,
                  maxLines: 1,
                  textDirection: TextDirection.ltr,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          if (breadcrumbs.length > 1)
            PopupMenuButton<int>(
              tooltip: 'Vai a una cartella superiore',
              icon: const Icon(Icons.account_tree_outlined, size: 20),
              enabled: !loading,
              onSelected: onRead,
              itemBuilder: (context) => [
                for (final ancestor in breadcrumbs.take(breadcrumbs.length - 1))
                  PopupMenuItem(
                    value: ancestor.id,
                    child: Text(ancestor.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    required this.row,
    required this.parentBytes,
    required this.selected,
    required this.recycled,
    required this.focused,
    required this.wide,
    required this.showRatio,
    required this.onSelect,
    required this.onActivate,
    required this.onToggle,
    super.key,
  });

  final ScanEntry row;
  final int parentBytes;
  final bool selected;
  final bool recycled;
  final bool focused;
  final bool wide;
  final bool showRatio;
  final VoidCallback onSelect;
  final VoidCallback onActivate;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ratio = parentBytes == 0 ? 0.0 : row.bytes / parentBytes;
    final issue = row.issue;
    final excluded =
        issue == IssueKind.link ||
        issue == IssueKind.cloud ||
        issue == IssueKind.indexExcluded ||
        issue == IssueKind.userExcluded;
    final state = [
      if (recycled) 'Spostato nel Cestino',
      if (issue != null) _reason(issue) else if (row.hasGaps) 'Con lacune',
      if (row.pending && !excluded) 'Parziale',
      if (row.hardLink)
        row.attributed
            ? 'Hard link · spazio attribuito qui'
            : 'Hard link · alias',
    ].join(' · ');
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? colors.secondaryContainer : colors.surface,
        child: Container(
          padding: const EdgeInsets.only(left: 4, right: 16),
          decoration: BoxDecoration(
            border: selected && focused
                ? Border.all(color: colors.primary)
                : Border(bottom: BorderSide(color: colors.outlineVariant)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 48,
                child: Center(
                  child: Checkbox(
                    key: ValueKey('select-${row.id}'),
                    semanticLabel: 'Seleziona ${row.name}',
                    value: selected,
                    onChanged: onToggle == null ? null : (_) => onToggle!(),
                  ),
                ),
              ),
              Expanded(
                child: InkWell(
                  canRequestFocus: false,
                  onTap: onSelect,
                  onDoubleTap: recycled ? null : onActivate,
                  child: _TableColumns(
                    wide: wide,
                    showRatio: showRatio,
                    name: Row(
                      children: [
                        Icon(
                          excluded
                              ? (issue == IssueKind.cloud
                                    ? Icons.cloud_off
                                    : Icons.link)
                              : row.directory
                              ? Icons.folder_outlined
                              : Icons.description_outlined,
                          size: 20,
                          color: row.directory
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(row.name, overflow: TextOverflow.ellipsis),
                              if (state.isNotEmpty)
                                Text(
                                  state,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                        if (row.canEnter && !recycled)
                          Icon(
                            Icons.chevron_right,
                            size: 17,
                            color: colors.onSurfaceVariant,
                          ),
                      ],
                    ),
                    size: Text(
                      excluded || (issue != null && row.bytes == 0)
                          ? '—'
                          : formatBytes(row.bytes),
                    ),
                    ratio: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (wide)
                          SizedBox(
                            width: 40,
                            child: SpaceBar(value: ratio, height: 5),
                          ),
                        if (wide) const SizedBox(width: 8),
                        SizedBox(
                          width: 60,
                          child: Text(
                            excluded || parentBytes == 0
                                ? '—'
                                : formatPercent(ratio),
                            textAlign: TextAlign.right,
                          ),
                        ),
                      ],
                    ),
                    modified: Text(
                      row.modifiedMillis == null
                          ? '—'
                          : formatDate(
                              DateTime.fromMillisecondsSinceEpoch(
                                row.modifiedMillis!,
                              ),
                            ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SortHeader extends StatelessWidget {
  const _SortHeader({
    required this.label,
    required this.ascending,
    required this.onPressed,
  });

  final String label;
  final bool? ascending;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final direction = switch (ascending) {
      true => 'crescente',
      false => 'decrescente',
      null => null,
    };
    return Tooltip(
      message: direction == null
          ? 'Ordina per $label'
          : '$label · ordine $direction',
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: direction == null
              ? theme.colorScheme.onSurface
              : theme.colorScheme.primary,
          textStyle: theme.textTheme.bodyMedium,
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 2),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
            if (ascending case final value?) ...[
              const SizedBox(width: 3),
              Icon(value ? Icons.arrow_upward : Icons.arrow_downward, size: 13),
            ],
          ],
        ),
      ),
    );
  }
}

class _TableColumns extends StatelessWidget {
  const _TableColumns({
    required this.wide,
    required this.showRatio,
    required this.name,
    required this.size,
    required this.ratio,
    required this.modified,
  });

  final bool wide;
  final bool showRatio;
  final Widget name;
  final Widget size;
  final Widget ratio;
  final Widget modified;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: name),
      SizedBox(
        width: 93,
        child: Align(alignment: Alignment.centerRight, child: size),
      ),
      if (showRatio)
        SizedBox(
          width: wide ? 118 : 96,
          child: Align(alignment: Alignment.centerRight, child: ratio),
        ),
      if (wide)
        SizedBox(
          width: 134,
          child: Align(alignment: Alignment.centerRight, child: modified),
        ),
    ],
  );
}

class _TableFooter extends StatelessWidget {
  const _TableFooter({
    required this.view,
    required this.selected,
    required this.selectionCount,
    required this.onClear,
    required this.onReveal,
    required this.onCopy,
    required this.showRecycle,
    required this.onRecycle,
    required this.recycleReason,
    required this.onAliases,
    required this.onPrevious,
    required this.onNext,
  });

  final ScanView view;
  final ScanEntry? selected;
  final int selectionCount;
  final VoidCallback onClear;
  final VoidCallback? onReveal;
  final VoidCallback onCopy;
  final bool showRecycle;
  final VoidCallback? onRecycle;
  final String? recycleReason;
  final VoidCallback? onAliases;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final count = view.childCount;
    final a = formatCount(view.offset + 1);
    final b = formatCount(view.offset + view.entries.length);
    final caption = count == 0
        ? '0 elementi'
        : '$a–$b di ${formatCount(count)}';
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final compact = constraints.maxWidth / scale < 1040;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          child: Row(
            children: [
              _ActionButton(
                compact,
                'Apri posizione',
                Icons.folder_open_outlined,
                onReveal,
              ),
              _ActionButton(
                compact,
                selectionCount > 1 ? 'Copia percorsi' : 'Copia percorso',
                Icons.content_copy,
                onCopy,
              ),
              if (showRecycle)
                _ActionButton(
                  compact,
                  'Sposta nel Cestino',
                  Icons.delete_outline,
                  onRecycle,
                  reason: recycleReason,
                ),
              if (onAliases != null)
                IconButton(
                  tooltip: 'Mostra hard link',
                  onPressed: onAliases,
                  icon: const Icon(Icons.link),
                ),
              if (selectionCount > 1)
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$selectionCount selezionati',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Deseleziona tutto',
                        onPressed: onClear,
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  ),
                )
              else if (selected case final row?)
                Expanded(
                  child: Tooltip(
                    message:
                        '${row.path}\n'
                        '${formatCount(row.logicalBytes)} byte logici'
                        '${view.canUseAllocation ? '\n${formatCount(row.allocatedBytes)} byte su disco attribuiti' : ''}'
                        '${row.modifiedMillis == null ? '' : '\nModificato il ${formatDate(DateTime.fromMillisecondsSinceEpoch(row.modifiedMillis!))}'}',
                    child: Text(row.name, overflow: TextOverflow.ellipsis),
                  ),
                )
              else
                const Spacer(),
              Text(caption, style: Theme.of(context).textTheme.bodySmall),
              IconButton(
                tooltip: 'Pagina precedente',
                onPressed: onPrevious,
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: 'Pagina successiva',
                onPressed: onNext,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton(
    this.compact,
    this.label,
    this.icon,
    this.onPressed, {
    this.reason,
  });

  final bool compact;
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final String? reason;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: reason ?? label,
    child: compact
        ? IconButton(
            onPressed: onPressed,
            icon: Icon(icon, size: 18, semanticLabel: label),
          )
        : TextButton.icon(
            onPressed: onPressed,
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
  );
}

String _reason(IssueKind kind) => switch (kind) {
  IssueKind.denied => 'Accesso negato',
  IssueKind.missing => 'Elemento scomparso',
  IssueKind.link => 'Punto di reparse escluso',
  IssueKind.cloud => 'Elemento cloud/offline escluso',
  IssueKind.io => 'Lettura non riuscita',
  IssueKind.indexExcluded => 'Indice locale escluso',
  IssueKind.userExcluded => 'Cartella esclusa',
  IssueKind.unverifiedHardLink => 'Hard link con percorsi non verificabili',
  IssueKind.journalGap => 'Modifiche non più disponibili nel journal NTFS',
};

String _bytesLabel(ScanMetric metric) =>
    metric == ScanMetric.logical ? 'logici' : 'su disco';

String _issueCaption(int count) =>
    count == 1 ? '1 segnalazione' : '${formatCount(count)} segnalazioni';
