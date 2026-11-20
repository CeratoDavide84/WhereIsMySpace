String formatCount(int value) => value.toString().replaceAllMapped(
  RegExp(r'\B(?=(\d{3})+(?!\d))'),
  (_) => '.',
);

String formatBytes(int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB', 'EiB'];
  if (bytes < 1024) return '$bytes B';
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value < 10 ? 2 : 1).replaceAll('.', ',')} ${units[unit]}';
}

String formatPercent(double ratio) {
  if (ratio > 0 && ratio < 0.001) return '< 0,1%';
  return '${(ratio * 100).toStringAsFixed(1).replaceAll('.', ',')}%';
}

String formatDate(DateTime date, {bool seconds = false}) =>
    '${_two(date.day)}/${_two(date.month)}/${date.year} '
    '${_two(date.hour)}:${_two(date.minute)}'
    '${seconds ? ':${_two(date.second)}' : ''}';

String formatElapsed(Duration elapsed) =>
    '${_two(elapsed.inHours)}:${_two(elapsed.inMinutes % 60)}:${_two(elapsed.inSeconds % 60)}';

String _two(int value) => value.toString().padLeft(2, '0');
