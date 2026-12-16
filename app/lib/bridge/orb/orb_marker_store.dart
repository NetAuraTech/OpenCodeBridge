// The orb domain's file-system marker store (spec #698 candidate 2, ticket
// #717): the host-filesystem implementation of the [OrbMarkerStore] seam the
// shared state machine declares — the per-orb marker files (`stopped`,
// `cleanup-pending`, `push-failed`, `no-shell`, `gh-auth-failed`) under the
// state dirs it is given. Extracted from the state machine module so that
// module stays pure state composition: the `dart:io` file I/O rides here, in
// the orb domain of the bridge half, next to the state dirs it reads.
//
// The seam itself stays in the model (`orbs/model/orb_state_machine.dart`):
// every consumer — the record composition, the gh staging, the service —
// reads and writes the markers through the abstract [OrbMarkerStore], never
// through this adapter. Pure move (issue #717): no behavior change.

import 'dart:io';

import '../../core/host/host_path_join.dart';
import '../../orbs/model/orb_state_machine.dart';

/// The marker store over the real host filesystem (the per-orb state dirs
/// under [stateRoot]).
class FileOrbMarkerStore implements OrbMarkerStore {
  const FileOrbMarkerStore(this._stateRoot);

  final Directory _stateRoot;

  /// The seam's string shape of the state root (the abstract seam carries
  /// strings, the adapter owns the filesystem type).
  @override
  String get stateRootPath => _stateRoot.path;

  @override
  String stateDir(String id) => joinUnderHome(_stateRoot.path, id);

  File _marker(String id, String name) =>
      File(joinUnderHome(_stateRoot.path, '$id/$name'));

  // -- The stop's gate.

  @override
  bool stopped(String id) => _marker(id, 'stopped').existsSync();

  @override
  Future<void> setStopped(String id) async {
    final marker = _marker(id, 'stopped');
    await marker.parent.create(recursive: true);
    await marker.writeAsString(DateTime.now().toUtc().toIso8601String());
  }

  @override
  Future<void> clearStopped(String id) async {
    final marker = _marker(id, 'stopped');
    if (marker.existsSync()) {
      await marker.delete();
    }
  }

  // -- The cleanup-pending badge.

  @override
  String? cleanupPendingReason(String id) {
    final marker = _marker(id, 'cleanup-pending');
    if (!marker.existsSync()) return null;
    try {
      final reason = marker.readAsStringSync().trim();
      return reason.isEmpty ? null : reason;
    } on FileSystemException {
      // Unreadable for a moment (the pass rewriting it): no verdict beats a
      // wrong one, and the next list reads it again.
      return null;
    }
  }

  @override
  Future<void> markCleanupPending(String id, String reason) async {
    final marker = _marker(id, 'cleanup-pending');
    await marker.parent.create(recursive: true);
    await marker.writeAsString(reason);
  }

  @override
  Future<void> clearCleanupPending(String id) async {
    final marker = _marker(id, 'cleanup-pending');
    if (marker.existsSync()) {
      await marker.delete();
    }
  }

  // -- The push-failed marker.

  @override
  bool pushFailed(String id) => _marker(id, 'push-failed').existsSync();

  @override
  DateTime? pushFailedGeneration(String id) {
    final marker = _marker(id, 'push-failed');
    if (!marker.existsSync()) return null;
    try {
      return marker.lastModifiedSync();
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> clearPushFailed(String id) async {
    final marker = _marker(id, 'push-failed');
    if (marker.existsSync()) {
      await marker.delete();
    }
  }

  // -- The no-shell marker.

  @override
  String? shellFailedReason(String id) {
    final file = _marker(id, 'no-shell');
    if (!file.existsSync()) return null;
    try {
      final reason = file.readAsStringSync().trim();
      return reason.isEmpty ? 'no usable shell' : reason;
    } on FileSystemException {
      // Unreadable for a moment (a boot rewriting it): no verdict beats a
      // wrong one, and the next list reads it again.
      return null;
    }
  }

  // -- The gh-auth marker.

  @override
  String? ghAuthFailedReason(String id) {
    final file = _marker(id, 'gh-auth-failed');
    if (!file.existsSync()) return null;
    try {
      final reason = file.readAsStringSync().trim();
      return reason.isEmpty ? 'gh could not authenticate' : reason;
    } on FileSystemException {
      // Unreadable for a moment (a boot rewriting it): no verdict beats a
      // wrong one, and the next list reads it again.
      return null;
    }
  }

  @override
  Future<void> markGhAuthFailed(String id, String reason) async {
    final marker = _marker(id, 'gh-auth-failed');
    try {
      await marker.parent.create(recursive: true);
      await marker.writeAsString(reason);
    } on FileSystemException {
      // No writable state dir: the create's own failures surface first.
    }
  }

  @override
  Future<void> clearGhAuthFailed(String id) async {
    final marker = _marker(id, 'gh-auth-failed');
    try {
      if (marker.existsSync()) {
        await marker.delete();
      }
    } on FileSystemException {
      // A lingering marker only over-surfaces, never hides.
    }
  }
}
