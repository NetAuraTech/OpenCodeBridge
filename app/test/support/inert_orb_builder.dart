/// The inert image builder for the endpoint tests (issue #935): creating or
/// editing a preset kicks its eager background image build on the bridge
/// ([OrbImageBuilder.kickPresetBuild]), and a test server started without
/// an injected builder builds the bridge's default over the host docker CLI
/// on a host that has one — the kicks would run real `docker build`s
/// (minutes each, the daemon's side effects included) from a test. This
/// helper builds the inert seam instead: `docker image inspect` always
/// answers "present" (the ensure chain reuses, never builds) and the
/// spawner refuses any build — the kicks settle without reaching docker,
/// on every host, hermetically.
///
/// The builder's context roots at [dir]: a kick materializes the preset's
/// generated Dockerfile under it — keep [dir] a throwaway the test owns
/// (a temp dir disposed in tearDown).
library;

import 'dart:io';

import 'package:opencodebridge/bridge/docker/docker_repository.dart';
import 'package:opencodebridge/bridge/orb/orb_build_context.dart';
import 'package:opencodebridge/bridge/orb/orb_image_builder.dart';

/// The inert [OrbImageBuilder] over [dir] — the create/edit kicks settle
/// through it without touching docker (the reuse verdict, the refused
/// build).
OrbImageBuilder inertOrbBuilder(Directory dir) => OrbImageBuilder(
  context: OrbBuildContext(dir: dir),
  run: inertImagePresent,
  spawn: inertNeverBuilds,
);

/// `docker image inspect` always answers "present" — the reuse verdict:
/// the ensure chain's head and the preset tier alike are "there".
Future<DockerCliResult> inertImagePresent(
  List<String> argv, {
  String? workingDirectory,
}) async => const DockerCliResult(exitCode: 0, stdout: '[]', stderr: '');

/// The spawner refuses any build — a build path reaching it is a wiring
/// bug, and the test says so loudly (the kick's fire-and-forget contract
/// carries the throw as its recorded failure, never a real build).
Future<DockerProcess> inertNeverBuilds(
  List<String> argv, {
  String? workingDirectory,
}) => throw StateError('no image build must run in this test');

/// Wait for [builder]'s eager kicks to settle (issue #935): the create/edit
/// kicks are fire-and-forget — their materialize of the preset's generated
/// Dockerfile under the builder's context root can land **after** the HTTP
/// answer, and a throwaway dir's recursive delete races that late write
/// (`ENOTEMPTY` under load). A kick is registered synchronously before the
/// answer goes out, so by the time the answer has arrived every kick is
/// tracked: [OrbImageBuilder.presetsBuilding] empty means every kick has
/// settled and the dir is quiet. The deadline is generous — an inert kick
/// settles in microseconds (the materialize and the reuse verdicts, no
/// spawn); a kick outliving it is a wiring bug, and the throw names the
/// stuck presets instead of letting the delete fail with a racy errno.
Future<void> settleEagerKicks(
  OrbImageBuilder builder, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (builder.presetsBuilding.isNotEmpty) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError(
        'the eager kicks did not settle within $timeout (still building: '
        '${builder.presetsBuilding})',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}
