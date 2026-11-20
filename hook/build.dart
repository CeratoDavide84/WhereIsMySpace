import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets ||
      input.config.code.targetOS != OS.windows) {
    return;
  }
  if (input.config.code.cCompiler == null) {
    // dart build cli may lack the compiler configuration supplied by Flutter.
    // The benchmark can reuse the adapter from the Release bundle.
    final architecture = input.config.code.targetArchitecture.name;
    final release = input.packageRoot.resolve(
      'build/windows/$architecture/runner/Release/wims_scan.dll',
    );
    if (File.fromUri(release).existsSync()) {
      output.dependencies.add(release);
      output.assets.code.add(
        CodeAsset(
          package: input.packageName,
          name: 'windows_scan.dart',
          linkMode: DynamicLoadingBundled(),
          file: release,
        ),
      );
      return;
    }
  }
  await CBuilder.library(
    name: 'wims_scan',
    assetName: 'windows_scan.dart',
    sources: ['native/windows_scan.c'],
    libraries: ['Kernel32'],
  ).run(input: input, output: output);
});
