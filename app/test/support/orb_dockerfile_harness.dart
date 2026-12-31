/// The generated-Dockerfile harness of the orb image-builder seam (spec
/// #846, issues #851/#852): the seam tests parse the Dockerfile the app
/// generates for a preset (the catalogue composition: pick layers, pin ARGs,
/// the build-time pin enforcement — [OrbPresetDockerfile]) and run one
/// instruction under `/bin/sh` against a fake toolchain — docker's own
/// build-time semantics without a build (`set -e`, the ARG defaults expanded
/// from the environment into the RUN).
///
/// The entrypoint harness's precedent (the fake `node`/`npm` answering given
/// versions): the enforcement's verdict is the exit code — the versions
/// matching the pins pass, a drift fails.
///
/// POSIX-only (the `/bin/sh` run, the `chmod` fixtures): the callers guard
/// with [skipOnNonPosixHost] (the named-skip family, issue #539).
library;

import 'dart:io';

/// The Dockerfile's RUN instructions, line continuations joined — the shell
/// docker runs per instruction.
List<String> dockerfileRunInstructions(String dockerfile) {
  final instructions = <String>[];
  final buffer = StringBuffer();
  var collecting = false;
  for (final raw in dockerfile.split('\n')) {
    var line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    var continues = false;
    if (line.endsWith('\\')) {
      continues = true;
      line = line.substring(0, line.length - 1).trimRight();
    }
    if (!collecting) {
      if (!line.startsWith('RUN ')) continue;
      collecting = true;
      buffer.clear();
      buffer.write(line.substring(4));
    } else {
      buffer.write(line);
    }
    if (continues) {
      buffer.write(' ');
    } else {
      instructions.add(buffer.toString());
      collecting = false;
    }
  }
  return instructions;
}

/// The Dockerfile's ARG defaults — the environment docker expands into the
/// build (the ARGs a RUN sees).
Map<String, String> dockerfileArgDefaults(String dockerfile) {
  final args = <String, String>{};
  for (final line in dockerfile.split('\n')) {
    final match = RegExp(r'^ARG (\w+)=(\S+)').firstMatch(line);
    if (match == null) continue;
    final name = match.group(1);
    final version = match.group(2);
    if (name == null || version == null) continue;
    args[name] = version;
  }
  return args;
}

/// Runs one Dockerfile instruction under `/bin/sh` with the Dockerfile's
/// ARG defaults exported and a fake `node`/`npm` on PATH answering the
/// given versions — the instruction's build-time semantics (the entrypoint
/// harness's precedent): docker runs the RUN under `set -e`, so the exit
/// code here is the build's verdict.
Future<int> runInstructionUnderSh({
  required String script,
  required Map<String, String> env,
  required String nodeVersion,
  required String npmVersion,
}) => runInstructionUnderShWithFakes(
  script: script,
  env: env,
  fakes: {'node': 'v$nodeVersion', 'npm': npmVersion},
);

/// Runs one Dockerfile instruction under `/bin/sh` with the Dockerfile's
/// ARG defaults exported and the [fakes] on PATH — each fake answering the
/// instruction's tool with the given `--version` output (the entrypoint
/// harness's precedent, the fake-toolchain pattern generalized): docker
/// runs the RUN under `set -e`, so the exit code here is the build's
/// verdict. [fakes] maps the tool name to the output its `--version`
/// answers — the recipe's enforcement greps that output against the pin,
/// so a version matching the pin passes and a drift fails.
Future<int> runInstructionUnderShWithFakes({
  required String script,
  required Map<String, String> env,
  required Map<String, String> fakes,
}) async {
  final root = await Directory.systemTemp.createTemp('oc-orb-pin-');
  try {
    final bin = Directory('${root.path}/bin')..createSync();
    fakes.forEach((name, version) => fakeToolchain(bin, name, version));
    final result = await Process.run(
      '/bin/sh',
      ['-c', script],
      environment: {
        ...env,
        // The `:` PATH separator (the POSIX list separator — the
        // entrypoint harness's convention), the fake toolchain first.
        'PATH': '${bin.path}:${Platform.environment['PATH']!}',
      },
    );
    return result.exitCode;
  } finally {
    await root.delete(recursive: true);
  }
}

/// A fake tool answering [version] to `--version` (the entrypoint harness's
/// fake-toolchain pattern).
void fakeToolchain(Directory bin, String name, String version) {
  final file = File('${bin.path}/$name')
    ..writeAsStringSync('#!/bin/sh\nprintf \'%s\\n\' \'$version\'\n');
  Process.runSync('chmod', ['+x', file.path]);
}
