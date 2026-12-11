import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/host_paths.dart';

/// The named-skip guard of the host-descriptor test family (issue #596):
/// the bridge tests that start a bare [BridgeServer] assert its
/// backend-less answers (the `503 opencode_unavailable` sessions path),
/// which a host publishing a shared opencode service descriptor does not
/// have — the default builds a real sessions repository there. Those tests
/// self-skip by NAMED reason, following the repo's named-skip convention
/// (`markTestSkipped('<reason>')` + early return).
///
/// The guard reads the same resolution the bridge's default reads through
/// (issue #596): the host adapter's home, not the raw `$HOME` env read.
///
/// [note] extends the skip reason with a file-specific parenthetical (the
/// no-watcher 503 gate of `orb_completion_resume_test`); the default
/// message is the one the family has always carried.
bool hostHasServiceDescriptor({String? note}) {
  if (File(opencodeDescriptorPath()).existsSync()) {
    markTestSkipped(
      'the host publishes a shared opencode service descriptor, so the '
      'bridge default builds a real sessions repository'
      '${note == null ? '' : ' ($note)'}',
    );
    return true;
  }
  return false;
}
