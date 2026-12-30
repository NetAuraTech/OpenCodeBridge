// The per-orb model-availability verdict (ticket #495): whether an orb's
// opencode service can run a given model, read from the orb's own service
// through its live-upstream descriptor — never the host's registry (the
// composite's host-only `listModels` would silently report the host's models
// for an orb).
//
// This module owns the pure verdict: the [ModelAvailability] value and the
// [modelAvailabilityFor] derivation. It needs no task-service state — only
// the live-upstream source (the per-orb descriptor + reachability gate,
// contract from the events domain) and the per-orb client builder (the
// [OpencodeService] the composition root wires, from the orb's url + derived
// password). The task service (`orb_task_service.dart`) delegates to it, so
// the derivation is testable without a task service and the spawn service
// keeps its size bound (ticket #502's ADR-0010 consequence: no monolith).

import '../../sessions/model/command.dart';
import '../core/opencode/opencode_service.dart';
import '../events/orb_upstream_source.dart';

/// The per-orb model-availability verdict (ticket #495): whether an orb's
/// opencode service can run a given [ModelRef], read from the orb's own
/// service through its live-upstream descriptor (never the host's registry).
///
/// [available] is the machine-distinguishable signal the orchestrator keys on.
/// When it is `false`, [cause] names **why** (a human-readable diagnosis) and
/// [recovery] names **what to do** (the positive path) — together they make a
/// `model_unavailable` settle (and the probe's answer) actionable, not a bare
/// failure. When [available] is `true`, both are `null` (there is nothing to
/// recover from).
class ModelAvailability {
  const ModelAvailability({required this.available, this.cause, this.recovery});

  /// Whether the orb's service can run the requested model.
  final bool available;

  /// Why the model is unavailable (a human-readable cause), or `null` when
  /// [available] is `true`.
  final String? cause;

  /// The positive path out of the unavailability (what to do to recover), or
  /// `null` when [available] is `true`.
  final String? recovery;
}

/// The per-orb model-availability verdict (ticket #495): can [orbId]'s own
/// opencode service run [model]?
///
/// The availability is read from the **orb's own** service — its live
/// upstream descriptor (the ephemeral url + derived password, spec §7.1)
/// resolved through [upstreams] and the per-orb client built by [modelService]
/// — never from the composite's host-only `listModels`. [upstreams.live]
/// degrades to an empty set when the list cannot be read (docker down), so a
/// degraded read answers "no live service" (a value), never a throw; a
/// registry the orb's service will not hand over (unreachable, or the client
/// its descriptor cannot build) degrades the same way. Only a verdict comes
/// back — the probe settles nothing and throws nothing.
///
/// The variant half of the ref is intentionally ignored: availability is a
/// provider/model fact (the registry's route), and the reason an effort level
/// the model does not carry is rejected is still "the model is not served" —
/// the recovery names the positive path either way.
Future<ModelAvailability> modelAvailabilityFor(
  OrbUpstreamSource upstreams,
  OpencodeService Function(Uri, String) modelService,
  String orbId,
  ModelRef model,
) async {
  // Resolve the orb's live descriptor: its ephemeral url and derived password
  // (spec §7.1), the single reachability gate's answer — a running,
  // url-carrying, password-line-carrying orb has one, everything else none.
  final live = await upstreams.live();
  OrbUpstream? upstream;
  for (final row in live) {
    if (row.id == orbId) {
      upstream = row;
      break;
    }
  }
  if (upstream == null) {
    // The orb has no live service: it is not running (or routable) right now
    // — its registry is not readable, whatever its state (booting, stopped,
    // broken, url-less, or no password line yet).
    return const ModelAvailability(
      available: false,
      cause: 'the orb has no live service (it is not running or routable)',
      recovery:
          'wake the orb (orb_spawn targeting its name) and re-dispatch the '
          'task',
    );
  }
  List<ModelOption> registry;
  OpencodeService? service;
  try {
    // Build the per-orb client from the descriptor (the factory can itself
    // reject the descriptor, e.g. a non-http url) and read the registry — the
    // try covers both the build and the read.
    service = modelService(Uri.parse(upstream.url), upstream.password);
    registry = await service.listModels();
  } catch (_) {
    return const ModelAvailability(
      available: false,
      cause:
          "the orb's model registry could not be read (its service is "
          'unreachable)',
      recovery:
          'check that the orb\'s opencode service is up and re-dispatch the '
          'task',
    );
  } finally {
    // The per-call client is disposed here (issue #841): the probe builds one
    // service per call and never keeps it — its pooled client would
    // otherwise leak a file descriptor per probe, under the bridge child's
    // inherited fd ceiling.
    service?.dispose();
  }
  for (final option in registry) {
    if (option.providerId == model.providerId && option.id == model.id) {
      return const ModelAvailability(available: true);
    }
  }
  return ModelAvailability(
    available: false,
    cause:
        "provider '${model.providerId}' has no route for model "
        "'${model.id}'",
    recovery:
        'check the provider configuration, or re-dispatch with a model the '
        'orb serves (GET /api/model)',
  );
}
