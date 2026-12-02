import 'notify_service.dart';
import 'push_dispatcher.dart';

/// The push-dispatch rebuild after the service-account file changed (issue
/// #24, the Settings save): the close-old/rebuild orchestration the composition
/// root delegates to the notify domain.
///
/// Closes the live [service] and its event-hub [dispatcher] (removing it from
/// the hub through [detach] first — the hub is the events domain's, so the
/// root, the only injection site, supplies the detach closure; it is `null`
/// when there is no hub), then re-runs [build] and returns the fresh pair for
/// the root to swap into its live fields. [build] is the composition root's
/// default construction handed in as a factory — ADR-0010 keeps the
/// production construction order and environment defaults in one place (the
/// root), so the rebuild itself lives there and the domain only orchestrates
/// the close + swap. With a valid service account, push goes live on the
/// running bridge (no restart); without one, the device-token endpoint
/// reports `notify_unconfigured` again.
Future<(NotifyService?, PushDispatcher?)> notifyReload({
  required NotifyService? service,
  required PushDispatcher? dispatcher,
  required void Function(PushDispatcher)? detach,
  required Future<(NotifyService?, PushDispatcher?)> Function() build,
}) async {
  final old = dispatcher;
  if (old != null) {
    detach?.call(old);
    await old.close();
  }
  await service?.close();
  return build();
}
