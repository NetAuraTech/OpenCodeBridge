// The standalone bridge child's executable entry (issue #512, ADR-0013): the
// packaged child binary the app's launcher resolves next to the app executable
// (`opencodebridge-bridge`, the contract's `kBridgeChildBinaryName`), and the
// development escape hatch (`OPENCODEBRIDGE_BRIDGE_COMMAND=dart run
// bin/bridge_main.dart`). Thin by design: the whole wiring lives in
// `runBridgeChild` (`lib/bridge/bridge_child_entry.dart`, the bridge half), so
// the entry point carries no logic — only the exit code.
//
// `bin/` is outside the two-halves guard's `lib/`-only scan; this file is the
// process's front door, not a composition (the composition is the bridge
// root's `bridge_child_entry.dart`).
import 'dart:io';

import 'package:opencodebridge/bridge/bridge_child_entry.dart';

Future<void> main(List<String> args) async {
  exit(await runBridgeChild(args));
}
