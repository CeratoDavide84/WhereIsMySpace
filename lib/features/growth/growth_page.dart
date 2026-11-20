import 'package:flutter/material.dart';

import '../../core/scan_model.dart';
import '../../storage/index_catalog.dart';
import '../../ui/format.dart';
import '../../ui/history_controls.dart';
import '../../ui/surfaces.dart';
import 'growth_reader.dart';

class GrowthPage extends StatefulWidget {
  const GrowthPage({
    super.key,
    required this.history,
    required this.enabled,
    required this.label,
    required this.canScan,
    required this.isConnected,
    required this.onScan,
    required this.onExplore,
    required this.onReveal,
  });

  final List<IndexedSnapshot> history;
  final bool enabled;
  final SnapshotLabel label;
  final bool canScan;
  final bool Function(IndexedSnapshot) isConnected;
  final ValueChanged<IndexedSnapshot> onScan;
  final void Function(IndexedSnapshot snapshot, int id) onExplore;
  final void Function(IndexedSnapshot snapshot, String relative) onReveal;

  @override
  GrowthPageState createState() => GrowthPageState();
}

class GrowthPageState extends State<GrowthPage> {
  String? _key;
  List<IndexedSnapshot> _snapshots = [];
  final _branches = <GrowthBranch>[GrowthBranch.root];
  ScanMetric _metric = ScanMetric.logical;
  bool _magnitude = false;
  int _offset = 0;
  Future<GrowthResult>? _comparison;
  bool get _allocation =>
      _snapshots.length > 1 &&
      _snapshots.take(2).every((snapshot) => snapshot.allocation);

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(GrowthPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.history != widget.history ||
        oldWidget.enabled != widget.enabled) {
      _sync();
    }
  }

  void _sync() {
    final groups = historyGroups(widget.history);
    final key = groups.containsKey(_key) ? _key : groups.keys.firstOrNull;
    final next = groups[key] ?? [];
    final changed =
        next.map((s) => s.filename).join('\n') !=
            _snapshots.map((s) => s.filename).join('\n') ||
        next.map((s) => s.available).join() !=
            _snapshots.map((s) => s.available).join();
    _key = key;
    _snapshots = next;
    if (!_allocation) _metric = ScanMetric.logical;
    if (changed) {
      _branches.replaceRange(0, _branches.length, [GrowthBranch.root]);
      _offset = 0;
      _comparison = null;
    }
    if (widget.enabled && _comparison == null) _query();
  }

  void _query() {
    _comparison =
        _snapshots.length < 2 || !_snapshots.take(2).every((s) => s.available)
        ? null
        : loadGrowth(
            _snapshots[1],
            _snapshots[0],
            _branches.last,
            _metric,
            _offset,
            magnitude: _magnitude,
          );
  }

  void _go(GrowthRow row) {
    if (!row.directory) return;
    setState(() {
      _branches.add(row.branch);
      _offset = 0;
      _query();
    });
  }

  void goUp() {
    if (_branches.length == 1) return;
    setState(() {
      _branches.removeLast();
      _offset = 0;
      _query();
    });
  }

  void _page(int offset) => setState(() {
    _offset = offset;
    _query();
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = _snapshots.firstOrNull;
    if (current == null) {
      return const Center(
        child: Text('Completa una scansione per iniziare lo storico.'),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Crescita', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 12),
          ScopePicker(
            historyGroups(widget.history),
            _key!,
            widget.label,
            (key) => setState(() {
              _key = key;
              _sync();
            }),
          ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final (index, snapshot) in _snapshots.indexed)
                TextButton.icon(
                  onPressed: snapshot.available && widget.canScan
                      ? () => widget.onExplore(snapshot, 0)
                      : null,
                  icon: const Icon(Icons.history, size: 18),
                  label: Text(
                    '${index == 0 ? 'Ultima' : 'Precedente'} · '
                    '${formatDate(snapshot.finishedAt, seconds: true)}'
                    '${snapshot.status == ScanStatus.incomplete ? ' · con lacune' : ''}',
                  ),
                ),
              OutlinedButton.icon(
                onPressed: widget.canScan && widget.isConnected(current)
                    ? () => widget.onScan(current)
                    : null,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Analizza di nuovo'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_snapshots.length < 2)
            const SpacePanel(
              padding: EdgeInsets.all(18),
              child: Text(
                'Il confronto sarà disponibile dopo una seconda scansione dello stesso perimetro, con le stesse esclusioni.',
              ),
            )
          else if (_comparison == null)
            const SpacePanel(
              padding: EdgeInsets.all(18),
              child: Text(
                'Ricollega il disco che contiene l’indice per aprire entrambe le scansioni.',
              ),
            )
          else
            Expanded(child: _results(current)),
        ],
      ),
    );
  }

  Widget _results(IndexedSnapshot current) => FutureBuilder<GrowthResult>(
    future: _comparison,
    builder: (context, snapshot) {
      final theme = Theme.of(context);
      final ready = snapshot.connectionState == ConnectionState.done;
      final result = ready ? snapshot.data : null;
      final branch = _branches.last;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SpacePanel(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                IconButton(
                  onPressed: _branches.length > 1 ? goUp : null,
                  tooltip: 'Cartella superiore',
                  icon: const Icon(Icons.arrow_upward),
                ),
                Expanded(
                  child: Tooltip(
                    message: branch.relative.isEmpty
                        ? widget.label(current)
                        : branch.relative,
                    child: Text(
                      branch.relative.isEmpty
                          ? widget.label(current)
                          : branch.relative,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                DropdownButton<ScanMetric>(
                  value: _metric,
                  onChanged: _allocation
                      ? (metric) => setState(() {
                          _metric = metric!;
                          _offset = 0;
                          _query();
                        })
                      : null,
                  items: [
                    const DropdownMenuItem(
                      value: ScanMetric.logical,
                      child: Text('Logica'),
                    ),
                    if (_allocation)
                      const DropdownMenuItem(
                        value: ScanMetric.allocated,
                        child: Text('Su disco'),
                      ),
                  ],
                ),
                IconButton(
                  tooltip: _magnitude
                      ? 'Ordina per aumento'
                      : 'Ordina per entità della variazione',
                  isSelected: _magnitude,
                  icon: const Icon(Icons.sort),
                  onPressed: () => setState(() {
                    _magnitude = !_magnitude;
                    _offset = 0;
                    _query();
                  }),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result == null
                      ? ''
                      : 'Variazione netta  ${_signed(result.delta)}',
                  style: theme.textTheme.titleMedium,
                ),
                if (result?.journalGap == true)
                  const Text(
                    'Una scansione ha un intervallo mancante nel journal NTFS. Le variazioni elencate possono essere parziali.',
                  ),
              ],
            ),
          ),
          Expanded(
            child: SpacePanel(
              child: !ready
                  ? const Center(child: CircularProgressIndicator())
                  : result == null
                  ? const Center(
                      child: Text('Impossibile leggere i due indici salvati.'),
                    )
                  : result.rows.isEmpty
                  ? const Center(
                      child: Text('Nessuna variazione in questa cartella.'),
                    )
                  : ListView.separated(
                      itemCount: result.rows.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final row = result.rows[index];
                        return ListTile(
                          leading: Icon(
                            row.directory
                                ? Icons.folder_outlined
                                : Icons.description_outlined,
                          ),
                          title: Text(
                            row.oldName != null && row.oldName != row.name
                                ? '${row.oldName} → ${row.name}'
                                : row.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(_description(row.kind)),
                          onTap: row.directory ? () => _go(row) : null,
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Tooltip(
                                message:
                                    '${_unsigned(row.before)} → ${_unsigned(row.after)}',
                                child: Text(
                                  _signed(row.delta),
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (row.directory)
                                const Padding(
                                  padding: EdgeInsets.only(left: 8),
                                  child: Icon(Icons.chevron_right),
                                )
                              else if (row.branch.newId != null &&
                                  widget.isConnected(current))
                                IconButton(
                                  tooltip: 'Apri posizione',
                                  icon: const Icon(Icons.folder_open_outlined),
                                  onPressed: () => widget.onReveal(
                                    current,
                                    row.branch.relative,
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
          PageControls(
            offset: _offset,
            count: result?.rows.length ?? 0,
            onBack: ready && _offset > 0
                ? () => _page(_offset - growthPageSize)
                : null,
            onNext: result?.hasNext == true
                ? () => _page(_offset + growthPageSize)
                : null,
          ),
        ],
      );
    },
  );
}

String _unsigned(int? bytes) =>
    bytes == null ? 'Dati mancanti' : formatBytes(bytes);

String _signed(int? bytes) => bytes == null
    ? 'Dati mancanti'
    : bytes == 0
    ? '0 B'
    : '${bytes > 0 ? '+' : '−'}${formatBytes(bytes.abs())}';

String _description(GrowthKind kind) => switch (kind) {
  GrowthKind.added => 'Nuovo',
  GrowthKind.removed => 'Scomparso',
  GrowthKind.increased => 'Aumentato',
  GrowthKind.decreased => 'Ridotto',
  GrowthKind.renamed => 'Rinominato',
  GrowthKind.unchanged => 'Variazione netta zero',
  GrowthKind.missing => 'Dati mancanti',
};
