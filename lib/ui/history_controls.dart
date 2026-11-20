import 'package:flutter/material.dart';

import '../storage/index_catalog.dart';
import 'format.dart';

typedef SnapshotLabel = String Function(IndexedSnapshot snapshot);

Map<String, List<IndexedSnapshot>> historyGroups(
  List<IndexedSnapshot> history,
) {
  final groups = <String, List<IndexedSnapshot>>{};
  for (final snapshot in history) {
    (groups[snapshot.key] ??= []).add(snapshot);
  }
  return groups;
}

class ScopePicker extends StatelessWidget {
  const ScopePicker(
    this.groups,
    this.value,
    this.label,
    this.onChange, {
    super.key,
  });

  final Map<String, List<IndexedSnapshot>> groups;
  final String value;
  final SnapshotLabel label;
  final ValueChanged<String> onChange;

  @override
  Widget build(BuildContext context) {
    final duplicates = <String, int>{};
    for (final items in groups.values) {
      duplicates.update(
        label(items.first),
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    return DropdownButtonFormField<String>(
      initialValue: value,
      key: ValueKey(value),
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Perimetro',
        border: OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        for (final entry in groups.entries)
          DropdownMenuItem(
            value: entry.key,
            child: Text(
              (duplicates[label(entry.value.first)] ?? 0) > 1
                  ? '${label(entry.value.first)} · ${formatDate(entry.value.first.finishedAt)}'
                  : label(entry.value.first),
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (value) {
        if (value != null) onChange(value);
      },
    );
  }
}

class PageControls extends StatelessWidget {
  const PageControls({
    super.key,
    required this.offset,
    required this.count,
    this.onBack,
    this.onNext,
  });

  final int offset;
  final int count;
  final VoidCallback? onBack;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.end,
    children: [
      if (count > 0) Text('${offset + 1}–${offset + count}'),
      IconButton(
        onPressed: onBack,
        tooltip: 'Pagina precedente',
        icon: const Icon(Icons.chevron_left),
      ),
      IconButton(
        onPressed: onNext,
        tooltip: 'Pagina successiva',
        icon: const Icon(Icons.chevron_right),
      ),
    ],
  );
}
