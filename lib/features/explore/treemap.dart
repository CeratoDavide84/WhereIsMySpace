import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/scan_model.dart';
import '../../ui/format.dart';
import '../../ui/surfaces.dart';

class Treemap extends StatelessWidget {
  const Treemap({
    super.key,
    required this.view,
    required this.selectedIds,
    required this.onSelect,
    required this.onOpen,
    required this.onOthers,
  });

  final ScanView? view;
  final Set<int> selectedIds;
  final ValueChanged<ScanEntry> onSelect;
  final ValueChanged<ScanEntry> onOpen;
  final ValueChanged<int> onOthers;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final total = view?.breadcrumbs.last.bytes ?? 0;
    final entries = view?.mapEntries ?? const <ScanEntry>[];
    final count = view?.childCount ?? 0;
    return SpacePanel(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 9),
            child: Text(
              'Mappa della cartella',
              style: theme.textTheme.titleSmall,
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = constraints.biggest;
                final area = size.width * size.height;
                final mapped = total > 0 && area > 0
                    ? entries
                          .take(scanMapSize)
                          .takeWhile(
                            (entry) => entry.bytes / total * area >= 720,
                          )
                          .toList()
                    : <ScanEntry>[];
                final represented = mapped.fold(
                  0,
                  (sum, entry) => sum + entry.bytes,
                );
                final otherBytes = total - represented;
                final otherCount = count - mapped.length;
                final otherLabel = 'Altri (${formatCount(otherCount)})';
                final squares = [
                  for (final entry in mapped) _Tile(entry, entry.bytes),
                  if (otherBytes > 0) _Tile(null, otherBytes),
                ]..sort((a, b) => b.bytes.compareTo(a.bytes));
                // Keep tiny groups reachable even when the rectangle has no label.
                final linkGroup =
                    otherCount > 0 &&
                    (total == 0 || otherBytes / total * area < 900);
                final mapSize = Size(
                  size.width,
                  math.max(0, size.height - (linkGroup ? 36 : 0)),
                );
                final cells = _layout(mapSize, squares);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: cells.isEmpty
                          ? Center(
                              child: Text(
                                count == 0
                                    ? 'Nessun elemento da mostrare'
                                    : 'Nessun byte nella metrica selezionata',
                                textAlign: TextAlign.center,
                              ),
                            )
                          : ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Stack(
                                children: [
                                  for (final (tile, bounds) in cells)
                                    Positioned.fromRect(
                                      key: ValueKey(tile.entry?.id ?? -1),
                                      rect: bounds,
                                      child: _TreemapTile(
                                        tile: tile,
                                        bounds: bounds,
                                        otherLabel: otherLabel,
                                        selected: selectedIds.contains(
                                          tile.entry?.id,
                                        ),
                                        onTap: tile.entry == null
                                            ? () => onOthers(mapped.length)
                                            : () => onSelect(tile.entry!),
                                        onDoubleTap: tile.entry == null
                                            ? null
                                            : () => onOpen(tile.entry!),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                    ),
                    if (linkGroup)
                      Align(
                        alignment: Alignment.centerRight,
                        child: SizedBox(
                          height: 36,
                          child: TextButton(
                            onPressed: () => onOthers(mapped.length),
                            child: Text(otherLabel),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              _Legend(colors.primaryContainer, 'Cartelle'),
              _Legend(colors.tertiaryContainer, 'File'),
              _Legend(colors.surfaceContainerHighest, 'Altri'),
            ],
          ),
        ],
      ),
    );
  }
}

class _Tile {
  const _Tile(this.entry, this.bytes);

  final ScanEntry? entry;
  final int bytes;
}

class _TreemapTile extends StatelessWidget {
  const _TreemapTile({
    required this.tile,
    required this.bounds,
    required this.otherLabel,
    required this.selected,
    required this.onTap,
    required this.onDoubleTap,
  });

  final _Tile tile;
  final Rect bounds;
  final String otherLabel;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final entry = tile.entry;
    final name = entry?.name ?? otherLabel;
    final size = formatBytes(tile.bytes);
    final bg = entry == null
        ? colors.surfaceContainerHighest
        : entry.directory
        ? colors.primaryContainer
        : colors.tertiaryContainer;
    final fg = entry == null
        ? colors.onSurface
        : entry.directory
        ? colors.onPrimaryContainer
        : colors.onTertiaryContainer;
    final status = entry?.pending == true
        ? ' · parziale'
        : entry?.hasGaps == true
        ? ' · con lacune'
        : '';
    return Semantics(
      selected: selected,
      button: true,
      label: '$name · $size$status',
      child: Tooltip(
        excludeFromSemantics: true,
        message: '${entry?.path ?? name}\n$size$status',
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: Material(
            color: bg,
            clipBehavior: Clip.hardEdge,
            child: InkWell(
              onTap: onTap,
              onDoubleTap: onDoubleTap,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: selected
                      ? Border.all(width: 3, color: colors.onSurface)
                      : null,
                ),
                child: bounds.width < 49 || bounds.height < 24
                    ? const SizedBox.expand()
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: fg,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (bounds.height >= 48)
                              Text(
                                '$size$status',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: fg,
                                ),
                              ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend(this.color, this.label);

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 11,
        height: 11,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
      ),
      const SizedBox(width: 5),
      Text(label, style: Theme.of(context).textTheme.labelSmall),
    ],
  );
}

/// Squarify rows along the shorter side, keeping area proportional to bytes.
List<(_Tile, Rect)> _layout(Size size, List<_Tile> tiles) {
  if (tiles.isEmpty || size.isEmpty) return const [];
  var remaining = Offset.zero & size;
  final factor =
      size.width * size.height / tiles.fold(0, (sum, tile) => sum + tile.bytes);
  final cells = <(_Tile, Rect)>[];
  var start = 0;
  while (start < tiles.length && !remaining.isEmpty) {
    final vertical = remaining.width >= remaining.height;
    final side = math.min(remaining.width, remaining.height);
    var end = start + 1;
    final largest = tiles[start].bytes * factor;
    var rowArea = largest;
    var quality = _aspect(rowArea, side, largest, largest);
    while (end < tiles.length) {
      final next = tiles[end].bytes * factor;
      final score = _aspect(rowArea + next, side, largest, next);
      if (score > quality) break;
      rowArea += next;
      quality = score;
      end++;
    }
    final thickness = end == tiles.length
        ? (vertical ? remaining.width : remaining.height)
        : rowArea / side;
    var offset = 0.0;
    for (var i = start; i < end; i++) {
      final length = i == end - 1
          ? side - offset
          : tiles[i].bytes * factor / thickness;
      final rect = vertical
          ? Rect.fromLTWH(
              remaining.left,
              remaining.top + offset,
              thickness,
              length,
            )
          : Rect.fromLTWH(
              remaining.left + offset,
              remaining.top,
              length,
              thickness,
            );
      cells.add((tiles[i], rect));
      offset += length;
    }
    remaining = vertical
        ? Rect.fromLTRB(
            remaining.left + thickness,
            remaining.top,
            remaining.right,
            remaining.bottom,
          )
        : Rect.fromLTRB(
            remaining.left,
            remaining.top + thickness,
            remaining.right,
            remaining.bottom,
          );
    start = end;
  }
  return cells;
}

double _aspect(double area, double side, double largest, double smallest) {
  final edge = side * side;
  final sum = area * area;
  return math.max(edge * largest / sum, sum / (edge * smallest));
}
