/// The notify domain's service contract (v1.0.0 domain-based rearchitecture,
/// ticket #459, ADR-0010): the narrow type sibling domains depend on instead
/// of the [NotifyService] implementation, so the inter-domain dependency
/// graph is acyclic and each domain is testable in isolation. The
/// composition root wires the concrete — today's only implementation,
/// [NotifyService] (the FCM push fan-out) — and any future push backend is a
/// new implementation of this type, invisible to the consumers.
///
/// The contract is exactly the surface the orb domain will use (its phase,
/// #460, switches its `notifyProvider` seam onto this type): the fan-out
/// [send] the task-service's out-of-band push fallback dispatches through
/// (issue #212 — "Orb X done — work on branch …", deep-linked to the calling
/// session), and [close], the bridge's `stop` releases the sender through.
/// Nothing more: the orb's usage today is precisely those two calls on the
/// service its live-notify closure answers, and the contract is sized to
/// that usage.
///
/// The notify-service surface that is **not** part of this contract:
///
/// - [NotifyService.registerDevice] is the device-token HTTP route's surface
///   (issue #24), driven by the notify domain's
///   [http module](http/notify_http.dart), not by a sibling domain. No
///   sibling registers a device; the app does, through the endpoint.
/// - [NotifyService.deviceCount] and [NotifyService.enabledKinds] are
///   observability reads of the in-process registry (tests, and the
///   device-token endpoint's own behavior surface) — not data a sibling
///   domain acts on.
/// - The [NotifyService.sender] field is the domain's own transport seam
///   (the [FcmSender] the service was built with, the delivery-policy module
///   drives through it): internal to the notify domain, never a sibling's
///   business — the same reason the docker phase (#455) kept its run/spawn
///   CLI seams off the [DockerRepositoryContract].
///
/// The event-hub downstream that maps the hub's push events onto [send]
/// ([PushDispatcher]) is likewise not on this contract: the composition
/// root builds it over the concrete (it needs the concrete's lifecycle, and
/// the hub attaches it) — it is the notify domain's own wiring, not a
/// sibling's data access.
library;

import '../../notify/notify_kind.dart';
import 'notify_service.dart';

/// The notify domain's service contract (v1.0.0, ticket #459, ADR-0010):
/// the type sibling domains (today, none — the orb domain's phase #460 is
/// the first to depend on it) depend on, not the [NotifyService]
/// implementation. Implemented by [NotifyService]; the composition root
/// injects the concrete.
abstract interface class NotifyServiceContract {
  /// The fan-out: sends the push to every device that has [kind] enabled,
  /// one device's delivery going through its own non-durable single-primary
  /// plan (a delivery failure on one device does not stop the rest),
  /// returning how many devices' sends **landed**. [highPriority] marks a
  /// "look now" push — the sender raises the platform's delivery priority
  /// so the notification is not deferred.
  ///
  /// The orb domain's task-service push fallback (issue #212) dispatches its
  /// "Orb X done" push through this seam, deep-linked to the calling
  /// session — the only notify surface a sibling reaches.
  Future<int> send(
    NotifyKind kind, {
    required String title,
    required String body,
    required String link,
    bool highPriority = false,
  });

  /// Releases the sender (the bridge's `stop` — and the Settings-save
  /// reload's close of the outgoing service).
  Future<void> close();
}
