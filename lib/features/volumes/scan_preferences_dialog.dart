import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/windows_path.dart';
import '../../platform/desktop.dart';
import '../../storage/scan_preferences.dart';

class ScanPreferencesDialog extends StatefulWidget {
  const ScanPreferencesDialog({
    super.key,
    required this.initial,
    required this.indexDirectory,
    required this.desktop,
    required this.onSaved,
  });

  final ScanPreferences initial;
  final String indexDirectory;
  final DesktopServices desktop;
  final ValueChanged<ScanPreferences> onSaved;

  @override
  State<ScanPreferencesDialog> createState() => _ScanPreferencesDialogState();
}

class _ScanPreferencesDialogState extends State<ScanPreferencesDialog> {
  late FolderRule? _storage = widget.initial.storage;
  late final _rules = [...widget.initial.rules];
  List<DiskVolume> _volumes = [];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refreshVolumes();
  }

  Future<void> _refreshVolumes() async {
    try {
      final volumes = await widget.desktop.listVolumes();
      if (mounted) setState(() => _volumes = volumes);
    } catch (_) {
      if (mounted) setState(() => _error = 'Impossibile leggere le unità.');
    }
  }

  String _path(FolderRule entry) {
    final drive = _volumes
        .where(
          (volume) =>
              volume.identity?.toLowerCase() == entry.volume.toLowerCase(),
        )
        .firstOrNull;
    return drive == null
        ? 'Unità assente · ${entry.relative.isEmpty ? 'radice' : entry.relative}'
        : entry.onDrive(drive.root);
  }

  Future<void> _choose(FolderRuleKind kind, {bool storage = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final picked = await getDirectoryPath(confirmButtonText: 'Usa cartella');
      if (picked == null) return;
      final volumes = await widget.desktop.listVolumes();
      if (!mounted) return;
      final root = windowsPath.rootPrefix(picked).toLowerCase();
      final volume = volumes
          .where((drive) => drive.root.toLowerCase() == root && drive.available)
          .firstOrNull;
      final identity = volume?.identity;
      if (identity == null) {
        setState(
          () => _error = 'Scegli una cartella su un’unità locale disponibile.',
        );
        return;
      }
      if (!storage && windowsPath.normalize(picked).toLowerCase() == root) {
        setState(() => _error = 'Scegli una sottocartella dell’unità.');
        return;
      }
      final path = storage
          ? windowsPath.join(picked, 'WhereIsMySpace-index')
          : picked;
      final rule = makeFolderRule(kind, identity, path);
      setState(() {
        _volumes = volumes;
        if (storage) {
          _storage = rule;
        } else if (!_rules.any((item) => item.id == rule.id)) {
          _rules.add(rule);
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Impossibile selezionare la cartella.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final next = ScanPreferences(
      storage: _storage,
      rules: List.unmodifiable(_rules),
    );
    try {
      await saveScanPreferences(widget.indexDirectory, next);
      if (!mounted) return;
      widget.onSaved(next);
      Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Impossibile salvare le impostazioni.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Cartelle e indice'),
    content: SizedBox(
      width: 620,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Posizione delle nuove scansioni',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(_storage == null ? widget.indexDirectory : _path(_storage!)),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _choose(FolderRuleKind.exclusion, storage: true),
                  child: const Text('Scegli un altro disco'),
                ),
                if (_storage != null)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _storage = null),
                    child: const Text('Usa posizione predefinita'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'Cartelle escluse e di esperimenti',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (_rules.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Text('Nessuna cartella configurata.'),
              ),
            for (final rule in _rules)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _path(rule),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  rule.kind == FolderRuleKind.exclusion
                      ? 'Esclusione'
                      : 'Esperimenti AI',
                ),
                trailing: IconButton(
                  tooltip: 'Rimuovi regola',
                  onPressed: _busy
                      ? null
                      : () => setState(() => _rules.remove(rule)),
                  icon: const Icon(Icons.close),
                ),
              ),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _choose(FolderRuleKind.exclusion),
                  child: const Text('Escludi cartella'),
                ),
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _choose(FolderRuleKind.experiment),
                  child: const Text('Aggiungi esperimenti AI'),
                ),
              ],
            ),
            if (_error case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  message,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Annulla'),
      ),
      FilledButton(onPressed: _busy ? null : _save, child: const Text('Salva')),
    ],
  );
}
