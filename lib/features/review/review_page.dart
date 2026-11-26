import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/windows_path.dart';
import '../../storage/index_catalog.dart';
import '../../storage/scan_preferences.dart';
import '../../ui/format.dart';
import '../../ui/history_controls.dart';
import '../../ui/surfaces.dart';
import 'review_reader.dart';

class ReviewPage extends StatefulWidget {
  const ReviewPage({
    super.key,
    required this.history,
    required this.enabled,
    required this.label,
    required this.displayScope,
    required this.isConnected,
    required this.rules,
    required this.onReveal,
    required this.onSettings,
  });

  final List<IndexedSnapshot> history;
  final bool enabled;
  final SnapshotLabel label;
  final SnapshotLabel displayScope;
  final bool Function(IndexedSnapshot) isConnected;
  final List<FolderRule> rules;
  final void Function(IndexedSnapshot snapshot, String relative) onReveal;
  final VoidCallback? onSettings;

  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  final _project = TextEditingController();
  final _size = TextEditingController();
  final _age = TextEditingController();
  String? _key;
  IndexedSnapshot? _snapshot;
  String? _displayScope;
  ReviewKind? _kind;
  Future<ReviewResults>? _query;
  int _offset = 0;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(ReviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.history != widget.history ||
        oldWidget.enabled != widget.enabled ||
        oldWidget.rules != widget.rules ||
        (_snapshot != null &&
            widget.displayScope(_snapshot!) != _displayScope)) {
      _sync(
        force:
            oldWidget.rules != widget.rules ||
            !oldWidget.enabled && widget.enabled,
      );
    }
  }

  @override
  void dispose() {
    _project.dispose();
    _size.dispose();
    _age.dispose();
    super.dispose();
  }

  void _sync({bool force = false}) {
    final groups = historyGroups(widget.history);
    _key = groups.containsKey(_key) ? _key : groups.keys.firstOrNull;
    final next = groups[_key]?.firstOrNull;
    final nextScope = next == null ? null : widget.displayScope(next);
    final changed =
        _snapshot?.filename != next?.filename ||
        _snapshot?.available != next?.available ||
        _displayScope != nextScope;
    _snapshot = next;
    _displayScope = nextScope;
    if (changed || force) {
      _offset = 0;
      _query = null;
    }
    if (widget.enabled && _query == null) _load();
  }

  void _load() {
    final snapshot = _snapshot;
    if (snapshot == null || !snapshot.available) return;
    int bounded(TextEditingController field, int max) =>
        (int.tryParse(field.text) ?? 0).clamp(0, max);
    _query = loadReview(
      snapshot,
      _displayScope!,
      widget.rules,
      ReviewFilters(
        kind: _kind,
        project: _project.text.trim(),
        minBytes: bounded(_size, 8 * 1024 * 1024) << 20,
        minDays: bounded(_age, 36500),
      ),
      _offset,
    );
  }

  void _page(int offset) => setState(() {
    _offset = offset;
    _load();
  });

  Future<void> _details(IndexedSnapshot snapshot, ReviewCandidate item) =>
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(pathForScope(item.path).basename(item.path)),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(item.path),
                const SizedBox(height: 12),
                Text(
                  '${item.project} · ${formatBytes(item.bytes)} logici',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (item.modified case final date?)
                  Text('Ultima modifica ${formatDate(date)}'),
                const SizedBox(height: 12),
                Text(item.reason),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Chiudi'),
            ),
            if (widget.isConnected(snapshot))
              FilledButton.icon(
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('Apri posizione'),
                onPressed: () => widget.onReveal(snapshot, item.relative),
              ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final snapshot = _snapshot;
    if (snapshot == null) {
      return const Center(
        child: Text('Completa una scansione per vedere i suggerimenti.'),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Da esaminare',
                  style: theme.textTheme.headlineSmall,
                ),
              ),
              if (widget.onSettings != null)
                TextButton.icon(
                  onPressed: widget.onSettings,
                  icon: const Icon(Icons.tune, size: 18),
                  label: const Text('Cartelle e indice'),
                ),
            ],
          ),
          const SizedBox(height: 10),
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
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 180,
                child: DropdownButtonFormField<String>(
                  initialValue: _kind?.name ?? '',
                  decoration: _field('Categoria'),
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem(value: '', child: Text('Tutte')),
                    for (final kind in ReviewKind.values)
                      DropdownMenuItem(
                        value: kind.name,
                        child: Text(reviewLabel(kind)),
                      ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() {
                      _kind = value.isEmpty
                          ? null
                          : ReviewKind.values.byName(value);
                      _offset = 0;
                      _load();
                    });
                  },
                ),
              ),
              SizedBox(
                width: 145,
                child: TextField(
                  controller: _project,
                  decoration: _field('Progetto'),
                  onSubmitted: (_) => _page(0),
                ),
              ),
              _number(_size, 'Minimo MiB'),
              _number(_age, 'Modifica (giorni)'),
              FilledButton(
                onPressed: () => _page(0),
                child: const Text('Applica filtri'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (!snapshot.available)
            const SpacePanel(
              padding: EdgeInsets.all(18),
              child: Text('Ricollega il disco che contiene l’indice.'),
            )
          else
            Expanded(
              child: FutureBuilder<ReviewResults>(
                future: _query,
                builder: (context, outcome) {
                  final ready = outcome.connectionState == ConnectionState.done;
                  final results = ready ? outcome.data : null;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Scansione del ${formatDate(snapshot.finishedAt)} · dimensioni logiche',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 6),
                      Expanded(
                        child: SpacePanel(
                          child: !ready
                              ? const Center(child: CircularProgressIndicator())
                              : results == null
                              ? const Center(
                                  child: Text(
                                    'Impossibile leggere i suggerimenti salvati.',
                                  ),
                                )
                              : results.items.isEmpty
                              ? const Center(
                                  child: Text(
                                    'Nessun elemento corrisponde ai filtri.',
                                  ),
                                )
                              : ListView.separated(
                                  itemCount: results.items.length,
                                  separatorBuilder: (_, _) =>
                                      const Divider(height: 1),
                                  itemBuilder: (context, index) {
                                    final item = results.items[index];
                                    return ListTile(
                                      leading: Icon(_icon(item.kind)),
                                      title: Text(
                                        item.path,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      subtitle: Text(
                                        '${reviewLabel(item.kind)} · ${item.project}\n${item.reason}',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      onTap: () => _details(snapshot, item),
                                      trailing: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            formatBytes(item.bytes),
                                            style: theme.textTheme.labelLarge,
                                          ),
                                          if (item.modified case final date?)
                                            Text(
                                              formatDate(date),
                                              style: theme.textTheme.labelSmall,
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
                        count: results?.items.length ?? 0,
                        onBack: ready && _offset > 0
                            ? () => _page(_offset - reviewPageSize)
                            : null,
                        onNext: results?.hasNext == true
                            ? () => _page(_offset + reviewPageSize)
                            : null,
                      ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  InputDecoration _field(String label) => InputDecoration(
    labelText: label,
    border: const OutlineInputBorder(),
    isDense: true,
  );

  Widget _number(TextEditingController controller, String label) => SizedBox(
    width: 145,
    child: TextField(
      controller: controller,
      decoration: _field(label),
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      keyboardType: TextInputType.number,
      onSubmitted: (_) => _page(0),
    ),
  );
}

String reviewLabel(ReviewKind kind) => switch (kind) {
  ReviewKind.build => 'Build',
  ReviewKind.cache => 'Cache gestite',
  ReviewKind.model => 'Modelli ed export AI',
  ReviewKind.checkpoint => 'Checkpoint',
  ReviewKind.experiment => 'Esperimenti AI',
  ReviewKind.largeOrOld => 'File grandi o vecchi',
};

IconData _icon(ReviewKind kind) => switch (kind) {
  ReviewKind.build => Icons.construction_outlined,
  ReviewKind.cache => Icons.inventory_2_outlined,
  ReviewKind.model => Icons.memory_rounded,
  ReviewKind.checkpoint => Icons.bookmark_border,
  ReviewKind.experiment => Icons.science_outlined,
  ReviewKind.largeOrOld => Icons.description_outlined,
};
