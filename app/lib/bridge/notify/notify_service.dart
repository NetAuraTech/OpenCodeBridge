import 'delivery_policy.dart';
import 'fcm_sender.dart';
import 'notify_service_contract.dart';
import '../../notify/notify_kind.dart';
import '../../notify/quiet_hours.dart';

/// The bridge's push dispatch (issue #24): the device registry and the
/// fan-out of the three push events — the sender's **contract** (issue
/// #262, the D4 step of the push-delivery series).
///
/// The interface is exactly two verbs: [registerDevice] and [send]. The
/// registry is in-process and volatile on purpose: push is outbound from
/// the running bridge only — independent of tunnel state, and only while
/// the app (server mode) runs — so a device that stops re-registering
/// simply stops receiving.
///
/// [send] is the fan-out: one delivery per eligible device, each through
/// its own [DeliveryPlan] from the delivery-policy module (issue #259; the
/// settle path, #260, is the module's other producer, for the durable
/// posture). The per-device plan is the fan-out's unit:
///
/// - The per-kind toggle filtering stays here — the policy knows a delivery
///   to one device, not a fan-out. [send] loops the registry and builds one
///   plan per eligible device. A device inside its registered quiet hours
///   (issue #783) is skipped before any plan is built — for every kind,
///   including highPriority — so suppression changes no plan state and
///   creates no backlog.
/// - Each device's plan is a **single non-durable primary** channel:
///   [ChannelRole.primary] (the push — the fan-out has no fallback, so no
///   **primary-vs-fallback** split) and `durable: false`. A non-durable
///   primary is attempted exactly once and then drops off the books whether
///   it landed or not — nothing is **owed** across attempts *or* events, and
///   a failed device is never re-attempted (a later [send] re-delivers to it
///   with a fresh plan; fire-and-forget, the policy's named decision).
/// - The service never decides retry/once itself: it names the plan and
///   drives `plan.attempt()`. The one device's-failure-does-not-stop-the-rest
///   guarantee is the plan's — one device's plan is a delivery independent of
///   every other device's, so a failed attempt on one leaves the rest (and
///   the returned count of landed sends) untouched.
///
/// That keeps the policy, the producers, and the sender each testable in
/// isolation (issue #262's acceptance #2): the producers drive the policy
/// through their [ChannelSender] closures, and this service is the sender's
/// seam — its [sender] is an [FcmSender] (the Admin SDK by default, the raw
/// HTTP v1 fallback when `OPENCODEBRIDGE_FCM_TRANSPORT=http`, a fake in
/// tests). [close] releases that sender; [deviceCount] and [enabledKinds]
/// are observability reads of the registry.
class NotifyService implements NotifyServiceContract {
  NotifyService({required this.sender, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  /// The FCM transport (the Admin SDK by default; the raw HTTP v1 fallback
  /// when `OPENCODEBRIDGE_FCM_TRANSPORT=http`).
  final FcmSender sender;

  /// The wall clock quiet hours are evaluated against (tests inject it).
  final DateTime Function() _now;

  /// token → the kinds its Settings toggles have enabled.
  final Map<String, Set<NotifyKind>> _devices = {};

  /// token → its registered [QuietHours] (issue #783). Absent when the
  /// device registered without a schedule, or with one disabled state
  /// replaced by a bare re-registration.
  final Map<String, QuietHours> _quietHours = {};

  /// The number of registered device tokens (tests/observability).
  int get deviceCount => _devices.length;

  /// The kinds [token] currently has enabled, or `null` when it is not
  /// registered (tests/observability).
  Set<NotifyKind>? enabledKinds(String token) => _devices[token]?.toSet();

  /// Registers (or re-registers) [token] with exactly the enabled
  /// [events]. The app calls this on connect and on every Settings toggle
  /// change; the latest call wins.
  ///
  /// [quietHours] (issue #783) is the device's quiet-hours schedule: when
  /// present it replaces any previous one, when absent it clears it.
  void registerDevice(
    String token,
    Set<NotifyKind> events, {
    QuietHours? quietHours,
  }) {
    _devices[token] = Set.of(events);
    if (quietHours == null) {
      _quietHours.remove(token);
    } else {
      _quietHours[token] = quietHours;
    }
  }

  /// The quiet-hours schedule [token] currently has registered, or `null`
  /// when it registered none (tests/observability).
  QuietHours? quietHours(String token) => _quietHours[token];

  /// Releases the sender (the bridge's `stop`).
  @override
  Future<void> close() => sender.close();

  /// The delivery channels of one device's push: a single
  /// non-durable **primary** (the push — the fan-out has no fallback, so no
  /// **primary-vs-fallback** split), in the policy's order.
  List<DeliveryChannel> _deliveryChannels() => [
    const DeliveryChannel(ChannelRole.primary, name: 'push'),
  ];

  /// The one-shot (fire-and-forget) plan a device's push goes out through: a
  /// [DeliveryPlan] on the single non-durable primary, driven once per event
  /// by [send] — the **durable** decision flipped off, so the delivery is not
  /// **owed** after its single attempt and a failure is never retried.
  DeliveryPlan _newPlan(
    String token, {
    required String title,
    required String body,
    required String link,
    required bool highPriority,
  }) {
    return DeliveryPlan(
      channels: _deliveryChannels(),
      send: (channel) => _sendOn(
        channel,
        token,
        title: title,
        body: body,
        link: link,
        highPriority: highPriority,
      ),
      durable: false,
    );
  }

  /// The [DeliveryPlan.send] this service hands its per-device plans: the
  /// sender, mapping the real send to the policy's
  /// [SendOutcome]. A [FcmSender.send] that completes is a landed delivery;
  /// one that throws (a dead token, a refusing service, a transient failure)
  /// is a [SendOutcome.failed]. The policy never sees a throw (a throwing
  /// send is a [SendOutcome.failed] to it) — the sender throws, and the
  /// mapping here is the only place that becomes an outcome.
  Future<SendOutcome> _sendOn(
    DeliveryChannel channel,
    String token, {
    required String title,
    required String body,
    required String link,
    required bool highPriority,
  }) async {
    try {
      await sender.send(
        token: token,
        title: title,
        body: body,
        link: link,
        highPriority: highPriority,
      );
      return SendOutcome.landed;
    } catch (_) {
      return SendOutcome.failed;
    }
  }

  /// Sends the push to every device that has [kind] enabled, one device's
  /// delivery going through its own non-durable single-primary [DeliveryPlan];
  /// a delivery failure on one device does not stop the rest. Returns how
  /// many devices' sends **landed**. [highPriority] marks a "look now" push
  /// — the sender raises the platform's delivery priority so the
  /// notification is not deferred.
  @override
  Future<int> send(
    NotifyKind kind, {
    required String title,
    required String body,
    required String link,
    bool highPriority = false,
  }) async {
    var landed = 0;
    for (final entry in _devices.entries) {
      if (!entry.value.contains(kind)) continue;
      // Quiet hours (issue #783), per device, before any DeliveryPlan is
      // built: a device inside its interval is skipped for every kind,
      // including highPriority. No plan is attempted, so no DeliveryPlan
      // state (owed, fallbackSent) changes and nothing is owed or replayed
      // later — the suppression is exactly one skipped push. The event
      // still reaches the client-side notification center, which reads
      // the event stream independently of this fan-out.
      final quiet = _quietHours[entry.key];
      if (quiet != null && quiet.isQuietAt(_now())) continue;
      // One plan per device: a fresh non-durable single-primary plan per
      // event (nothing is owed across events — a later send re-delivers
      // to the same device), attempted once (fire-and-forget, the policy's
      // named decision). One device's failed attempt is isolated to its own
      // plan — the rest of the fan-out is independent of it.
      final plan = _newPlan(
        entry.key,
        title: title,
        body: body,
        link: link,
        highPriority: highPriority,
      );
      final attempt = await plan.attempt();
      // The plan's own sends: exactly one (the non-durable primary), landed or
      // failed. A landing is counted; a failure is not (it is not re-attempted
      // — the next [send] builds a fresh plan for this device again).
      for (final send in attempt.sends) {
        if (send.outcome == SendOutcome.landed) landed++;
      }
    }
    return landed;
  }
}
