import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'model/orb.dart';
import 'orbs_repository.dart';

part 'orb_creation.g.dart';

/// The phase of the create-orb wizard (spec §9.3): the form, the live boot,
/// the ready card behind the sheet, the failed boot.
enum CreationPhase { form, boot, ready, failed }

/// The create-orb wizard's state (issue #96, spec §9.3), held at the tab
/// scope (ADR-0011): the bottom sheet renders it, and the create's POST
/// future is tracked against the tab-scoped controller, so closing the sheet
/// mid-boot keeps the creation alive. Immutable, with [copyWith], so the
/// notifier's updates are plain `state = state.copyWith(...)`.
class OrbCreationState {
  const OrbCreationState({
    this.phase = CreationPhase.form,
    this.projectId,
    this.projectLabel,
    this.name = '',
    this.logLines = const [],
    this.record,
    this.error,
    this.failure,
  });

  /// The phase of the wizard.
  final CreationPhase phase;

  /// The picked project (id + display label), `null` before the pick.
  final String? projectId;
  final String? projectLabel;

  /// The orb name being created.
  final String name;

  /// The staged boot log (the `orb.boot` lines of the new orb), most recent
  /// last, capped.
  final List<String> logLines;

  /// The created record, on the ready phase.
  final OrbRecord? record;

  /// The create's failure, on the failed phase.
  final OrbCreateError? error;

  /// A failure message when the create failed outside the wire contract.
  final String? failure;

  OrbCreationState copyWith({
    CreationPhase? phase,
    String? projectId,
    String? projectLabel,
    String? name,
    List<String>? logLines,
    OrbRecord? record,
    // `error` and `failure` use sentinels: a [OrbCreation.failed] can clear
    // either to `null`, and `??` would keep the previous value.
    Object? error = _clearSentinel,
    Object? failure = _clearSentinel,
  }) => OrbCreationState(
    phase: phase ?? this.phase,
    projectId: projectId ?? this.projectId,
    projectLabel: projectLabel ?? this.projectLabel,
    name: name ?? this.name,
    logLines: logLines ?? this.logLines,
    record: record ?? this.record,
    error: error == _clearSentinel ? this.error : error as OrbCreateError?,
    failure: failure == _clearSentinel ? this.failure : failure as String?,
  );
}

/// The [copyWith] sentinel marking an explicit clear of a nullable field to
/// `null` (the failed create's error / message), distinct from "leave it
/// unchanged".
const Object _clearSentinel = Object();

/// The create-orb wizard's tab-scoped state (issue #96, spec §9.3,
/// ADR-0011): the bottom sheet renders it through `ref.watch`, and the create
/// POST is tracked against the tab-scoped controller, so closing the sheet
/// mid-boot keeps the creation alive. The tab keeps this autoDispose provider
/// alive with a no-op listen (tab scope — it outlives the sheet), and the
/// sheet is its only watcher, so the staged boot log updates re-render the
/// sheet alone, not the card grid behind it.
@Riverpod()
class OrbCreation extends _$OrbCreation {
  /// Set once the provider disposes (the tab unmounts), so an in-flight
  /// create never writes to a disposed provider (which would throw).
  bool _disposed = false;

  @override
  OrbCreationState build() {
    // Structural disposal: flag the notifier when the tab's scope goes away,
    // so an in-flight create's completion is guarded out.
    ref.onDispose(() => _disposed = true);
    return const OrbCreationState();
  }

  bool get _alive => !_disposed;

  /// A fresh wizard (the FAB's tap): back to the form, nothing picked, no log.
  void reset() {
    if (!_alive) return;
    state = const OrbCreationState();
  }

  void selectProject(String id, String label) {
    if (!_alive) return;
    state = state.copyWith(projectId: id, projectLabel: label);
  }

  void setName(String value) {
    if (!_alive) return;
    state = state.copyWith(name: value);
  }

  /// The form was submitted: the POST went out, the boot log is streaming.
  void start() {
    if (!_alive) return;
    state = state.copyWith(phase: CreationPhase.boot);
  }

  /// An `orb.boot` line for the orb being created (the tab filters by the
  /// known-id set at POST time); the log is capped to the newest 400 lines.
  void appendLog(String line) {
    if (!_alive) return;
    final lines = state.logLines;
    final kept = lines.length >= 400 ? lines.skip(lines.length - 400) : lines;
    state = state.copyWith(logLines: [...kept, line]);
  }

  void ready(OrbRecord created) {
    if (!_alive) return;
    state = state.copyWith(record: created, phase: CreationPhase.ready);
  }

  void failed({OrbCreateError? createError, String? message}) {
    if (!_alive) return;
    state = state.copyWith(
      error: createError,
      failure: message,
      phase: CreationPhase.failed,
    );
  }
}
