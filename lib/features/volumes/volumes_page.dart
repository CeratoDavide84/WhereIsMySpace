import 'package:flutter/material.dart';

import '../../platform/desktop.dart';
import '../../storage/index_catalog.dart';
import '../../ui/format.dart';
import '../../ui/surfaces.dart';

class VolumesPage extends StatelessWidget {
  const VolumesPage({
    required this.volumes,
    required this.lastScans,
    required this.loading,
    required this.failed,
    required this.canScan,
    required this.onRefresh,
    required this.onChoose,
    required this.onScan,
    required this.latest,
    required this.onOpenLatest,
    required this.onSettings,
    this.showVolumes = true,
    super.key,
  });

  final List<DiskVolume> volumes;
  final Map<String, DateTime> lastScans;
  final bool loading;
  final bool failed;
  final bool canScan;
  final VoidCallback onRefresh;
  final VoidCallback onChoose;
  final ValueChanged<DiskVolume> onScan;
  final IndexedSnapshot? latest;
  final VoidCallback onOpenLatest;
  final VoidCallback? onSettings;
  final bool showVolumes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 34, 28, 28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 20,
                runSpacing: 12,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        showVolumes ? 'Unità' : 'Cartelle',
                        style: theme.textTheme.headlineLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        showVolumes
                            ? 'Scegli un’unità o una cartella da analizzare.'
                            : 'Scegli una cartella da analizzare.',
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  if (onSettings != null)
                    OutlinedButton.icon(
                      onPressed: onSettings,
                      icon: const Icon(Icons.tune, size: 18),
                      label: const Text('Cartelle e indice'),
                    ),
                  FilledButton.icon(
                    onPressed: canScan ? onChoose : null,
                    icon: const Icon(
                      Icons.create_new_folder_outlined,
                      size: 19,
                    ),
                    label: const Text('Scegli cartella'),
                  ),
                ],
              ),
              const SizedBox(height: 28),
              if (latest case final snapshot?) ...[
                SpacePanel(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.history_rounded,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Ultimo risultato salvato',
                              style: theme.textTheme.titleSmall,
                            ),
                            Text(
                              '${snapshot.scope} · ${formatDate(snapshot.finishedAt)}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: canScan ? onOpenLatest : null,
                        child: const Text('Apri risultato'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              if (showVolumes) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Unità locali',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Aggiorna unità',
                      onPressed: loading ? null : onRefresh,
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (loading && volumes.isEmpty)
                  const LinearProgressIndicator(minHeight: 2)
                else if (failed)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Impossibile aggiornare l’elenco delle unità.'),
                  )
                else if (volumes.isEmpty)
                  const SpacePanel(
                    padding: EdgeInsets.all(24),
                    child: Text('Nessuna unità locale disponibile.'),
                  ),
                for (final volume in volumes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _VolumeCard(
                      volume: volume,
                      lastScan: lastScans[volume.identity],
                      onScan: volume.available && canScan
                          ? () => onScan(volume)
                          : null,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _VolumeCard extends StatelessWidget {
  const _VolumeCard({
    required this.volume,
    required this.lastScan,
    required this.onScan,
  });

  final DiskVolume volume;
  final DateTime? lastScan;
  final VoidCallback? onScan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = volume.name.isEmpty
        ? (volume.removable ? 'Unità rimovibile' : 'Disco locale')
        : volume.name;
    final drive = volume.root.substring(0, 2);
    final metadata = [
      if (volume.fileSystem.isNotEmpty) volume.fileSystem,
      volume.available ? 'Connessa' : 'Non disponibile',
      if (lastScan case final date?) 'Ultima scansione ${formatDate(date)}',
    ].join('  ·  ');
    final identity = Row(
      children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: colors.secondaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            volume.removable ? Icons.usb : Icons.storage_rounded,
            color: colors.onSecondaryContainer,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$name ($drive)',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                metadata,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
    final action = OutlinedButton.icon(
      onPressed: onScan,
      icon: const Icon(Icons.arrow_forward, size: 17),
      iconAlignment: IconAlignment.end,
      label: const Text('Analizza'),
    );
    final total = volume.totalBytes ?? 0;
    final free = volume.freeBytes ?? 0;
    final capacity = volume.available
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${formatBytes(free)} liberi di ${formatBytes(total)}',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 8),
              SpaceBar(value: total == 0 ? 0 : (total - free) / total),
            ],
          )
        : const SizedBox.shrink();
    return SpacePanel(
      padding: const EdgeInsets.all(18),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 680) {
            return Row(
              children: [
                Expanded(flex: 5, child: identity),
                const SizedBox(width: 18),
                Expanded(flex: 4, child: capacity),
                const SizedBox(width: 28),
                action,
              ],
            );
          }
          return Column(
            children: [
              Row(
                children: [
                  Expanded(child: identity),
                  action,
                ],
              ),
              if (volume.available) ...[const SizedBox(height: 14), capacity],
            ],
          );
        },
      ),
    );
  }
}
