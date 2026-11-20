import 'package:flutter/material.dart';

import '../../core/scan_model.dart';
import '../../platform/desktop_recycle.dart';
import '../../ui/format.dart';

class RecycleActivity extends StatelessWidget {
  const RecycleActivity({super.key, required this.progress});

  final RecycleProgress? progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final moving = progress;
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (moving == null)
              const Text('Verifica degli elementi selezionati…')
            else
              Row(
                children: [
                  const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Tooltip(
                      message: moving.current.path,
                      child: Text(
                        'Spostamento nel Cestino · ${moving.current.name}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${formatCount(moving.completed)} di ${formatCount(moving.total)} elaborati'
                    ' · ${formatCount(moving.moved)} nel Cestino'
                    '${moving.failed == 0 ? '' : ' · ${formatCount(moving.failed)} saltati'}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              minHeight: 3,
              value: moving == null ? null : moving.completed / moving.total,
              semanticsLabel: moving == null
                  ? 'Verifica della selezione'
                  : 'Avanzamento dello spostamento nel Cestino',
            ),
          ],
        ),
      ),
    );
  }
}

Future<bool?> confirmRecycle(
  BuildContext context,
  List<RecyclePreview> ready,
  List<RecycleFailure> failures,
) {
  final entries = ready.map((preview) => preview.entry).toList();
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(
        entries.length == 1
            ? 'Spostare l’elemento nel Cestino?'
            : 'Spostare ${entries.length} elementi nel Cestino?',
      ),
      content: _RecycleDetails(
        entries: entries,
        failures: failures,
        message:
            'Le cartelle verranno spostate con il loro contenuto. '
            'Gli elementi nel Cestino continuano a occupare spazio.',
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Annulla'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Sposta nel Cestino'),
        ),
      ],
    ),
  );
}

Future<void> showRecycleReport(
  BuildContext context,
  int moved,
  List<RecycleFailure> failures,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(moved == 0 ? 'Nessun elemento spostato' : '$moved nel Cestino'),
    content: _RecycleDetails(entries: const [], failures: failures),
    actions: [
      TextButton(
        autofocus: true,
        onPressed: () => Navigator.pop(context),
        child: const Text('Chiudi'),
      ),
    ],
  ),
);

class _RecycleDetails extends StatelessWidget {
  const _RecycleDetails({
    required this.entries,
    required this.failures,
    this.message,
  });

  final List<ScanEntry> entries;
  final List<RecycleFailure> failures;
  final String? message;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 600,
    height: 310,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (message case final text?) ...[
          Text(text),
          if (entries.any((entry) => entry.hardLink))
            const Text(
              'Gli altri hard link continueranno a puntare allo stesso file.',
            ),
          const SizedBox(height: 8),
        ],
        Expanded(
          child: ListView.builder(
            itemCount: entries.length + failures.length,
            itemBuilder: (context, index) {
              final failure = index < failures.length ? failures[index] : null;
              final entry = failure?.entry ?? entries[index - failures.length];
              return ListTile(
                dense: true,
                leading: Icon(
                  failure != null
                      ? Icons.info_outline
                      : entry.directory
                      ? Icons.folder_outlined
                      : Icons.description_outlined,
                ),
                title: SelectableText(entry.path),
                subtitle: Text(
                  failure == null
                      ? '${formatBytes(entry.bytes)} rilevati'
                      : 'Saltato · ${failure.reason}',
                ),
              );
            },
          ),
        ),
      ],
    ),
  );
}
