import 'package:path/path.dart' as p;

final windowsPath = p.Context(style: p.Style.windows);

const extendedPathPrefix = r'\\?\';

String displayWindowsPath(String path) =>
    path.startsWith(extendedPathPrefix) ? path.substring(4) : path;

String nativeWindowsPath(String path) =>
    path.startsWith(extendedPathPrefix) ? path : '$extendedPathPrefix$path';
