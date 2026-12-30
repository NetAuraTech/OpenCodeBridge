import 'dart:async';
import 'dart:io';

import '../../orbs/model/orb_state_machine.dart';
import 'opencode_event_service.dart';
import 'opencode_http_event_service.dart';
import 'orb_upstream_source.dart';

/// The aggregate [OpencodeEventService] (issue #95, spec §7.3): one
/// self-healing upstream `GET /api/event` per live service — the host plus
/// every running orb — fanned into a single [events] stream.
///
/// The events pass through **raw** (no envelope): session ids are globally
/// unique, so the host's and the orbs' events are indistinguishable and
/// need no tagging. The EventHub, the SSE contract, and the push dispatcher
/// are unchanged: they subscribe to this one stream as before, and orb
/// events drive push notifications like host events.
///
/// The per-orb upstreams are reconciled on a periodic interval from the
/// module's live set — the same [OrbUpstreamSource] the sessions composite
/// and the task service take, wired once by the composition root (issue
/// #278: the descriptor derivation and the reachability gate are read from
/// the one module, not re-encoded here): a started orb that passes the gate
/// gets an upstream, a stopped orb's upstream is closed, and a respawn (a
/// new `(url, password)` key) replaces it. Each upstream is itself
/// self-healing (it re-subscribes across the orb service's own restarts),
/// so a transient orb-service drop does not wait for the next reconcile.
///
/// Every reconcile pass is **per-entry resilient** (issue #837 — the #833
/// audit's highest-risk escape, the #833 watcher posture): a failing
/// upstream's `subscription.cancel()` / `upstream.close()` /
/// `upstreamFactory(...)` call degrades only its own row — logged, and the
/// next pass retries it — and no per-entry failure reaches the process
/// boundary from the `unawaited` loop (the pass is scheduled unawaited from
/// boot, the periodic timer, and the boot retry).
class CompositeOpencodeEventService implements OpencodeEventService {
  CompositeOpencodeEventService({
    required this.host,
    required this.upstreams,
    this.upstreamFactory = _defaultUpstreamFactory,
    this.refreshInterval = const Duration(seconds: 15),
    this.bootRetryInterval = const Duration(seconds: 2),
  }) {
    _controller = StreamController<OpencodeEvent>.broadcast(
      onListen: () => _onFirstListen(),
    );
  }

  /// The per-orb upstream: the same self-healing HTTP event service as the
  /// host, pointed at the orb's ephemeral URL with the orb's derived
  /// password (Basic `opencode:<password>`, spec §7.1).
  static OpencodeEventService _defaultUpstreamFactory(
    Uri baseUrl,
    String password,
  ) => OpencodeHttpEventService(baseUrl: baseUrl, password: password);

  final OpencodeEventService host;

  /// The live upstream facts (issue #274, owned by the live-orb-upstreams
  /// module, issue #278: wired once by the composition root, read here —
  /// the descriptor derivation and the reachability gate are not re-encoded
  /// in the composite). The docker-down degradation is owned by the source:
  /// [OrbUpstreamSource.live] yields an empty set (host-only) and never
  /// throws; [OrbUpstreamSource.records] is `null` on a degraded read.
  final OrbUpstreamSource upstreams;

  /// Builds the per-orb upstream from its ephemeral URL + derived password
  /// (injectable for tests; the default is the same HTTP event client as the
  /// host).
  final OpencodeEventService Function(Uri baseUrl, String password)
  upstreamFactory;

  /// How often the per-orb upstream set is reconciled (a started/stopped or
  /// respawned orb is picked up on the next pass).
  final Duration refreshInterval;

  /// How soon to retry after a pass that left a running orb without an
  /// upstream (still booting: its `server password` line is not in the log
  /// yet). Without it, a session the agent spawns the instant the orb is ready
  /// would stream only once the next [refreshInterval] pass attaches the orb,
  /// and its `session.created` / first turn could be invisible to the app for
  /// that whole window.
  final Duration bootRetryInterval;

  late final StreamController<OpencodeEvent> _controller;
  final Map<String, _OrbUpstream> _upstreams = {};
  StreamSubscription<OpencodeEvent>? _hostSubscription;
  Timer? _timer;
  Timer? _bootRetry;
  bool _started = false;
  bool _closed = false;
  Future<void>? _reconciling;

  @override
  Stream<OpencodeEvent> get events => _controller.stream;

  void _onFirstListen() {
    if (_started) return;
    _started = true;
    _hostSubscription = host.events.listen(_reemit);
    unawaited(_reconcile());
    _timer = Timer.periodic(refreshInterval, (_) => unawaited(_reconcile()));
  }

  void _reemit(OpencodeEvent event) {
    if (_closed || _controller.isClosed) return;
    _controller.add(event);
  }

  /// Coalesced reconcile: re-derives every running orb's upstream from the
  /// labels + the container log, closes the ones that went away, and
  /// replaces the ones whose `(url, password)` key changed.
  Future<void> _reconcile() {
    if (_closed) return Future.value();
    final inFlight = _reconciling;
    if (inFlight != null) return inFlight;
    final future = _doReconcile();
    _reconciling = future;
    future.whenComplete(() {
      if (identical(_reconciling, future)) _reconciling = null;
    });
    return future;
  }

  Future<void> _doReconcile() async {
    // The live set and the gate are the module's ([OrbUpstreamSource.live]
    // → [OrbUpstream.reachable]) — read here, not re-encoded. A running
    // orb that is in the readable raw list yet absent from that live set
    // is still booting (its `server password` line has not landed):
    // schedule the short retry for it below.
    final liveUpstreams = await upstreams.live();
    final live = <String>{};
    for (final descriptor in liveUpstreams) {
      live.add(descriptor.id);
      final existing = _upstreams[descriptor.id];
      if (existing != null && existing.key == descriptor.key) continue;
      // Issue #837: per-entry guard — the #833 watcher posture. The pass
      // runs `unawaited` (boot, the periodic timer, the boot retry), so a
      // throwing `subscription.cancel()` / `upstream.close()` /
      // `upstreamFactory(...)` call — or a malformed descriptor URL, which
      // [Uri.parse] throws on — escaped the pass to the zone unhandled:
      // the #833 zone guard logged it and exited 1, taking the whole bridge
      // child (the lifecycle pass, the host boot, the tailscale serve with
      // it) over one orb's upstream. A failing entry degrades only its own
      // row — logged, and the next pass retries it whole (the entry stands
      // in the map with its old key, so the replacement re-runs; cancel
      // and close are idempotent, so a retried entry cleans up cleanly).
      // No per-entry failure may reach the process boundary from an
      // unawaited loop.
      try {
        if (existing != null) {
          await existing.subscription.cancel();
          await existing.upstream.close();
        }
        final upstream = upstreamFactory(
          Uri.parse(descriptor.url),
          descriptor.password,
        );
        _upstreams[descriptor.id] = _OrbUpstream(
          key: descriptor.key,
          upstream: upstream,
          subscription: upstream.events.listen(_reemit),
        );
      } catch (error, stackTrace) {
        _logDegradedEntry(descriptor.id, error, stackTrace);
      }
    }
    for (final gone
        in _upstreams.keys.where((id) => !live.contains(id)).toList()) {
      // Issue #837: per-entry guard, the same posture — and the removal
      // rides **after** the close, so a failure leaves the entry standing
      // and the next pass retries the cancel/close (both idempotent). The
      // old remove-first shape dropped the entry from the map before the
      // awaits: a throwing cancel/close lost the upstream with no retry —
      // a leaked upstream and a silently deaf orb.
      try {
        final entry = _upstreams[gone];
        if (entry == null) continue; // close() cleared the map mid-pass.
        await entry.subscription.cancel();
        await entry.upstream.close();
        _upstreams.remove(gone);
      } catch (error, stackTrace) {
        _logDegradedEntry(gone, error, stackTrace);
      }
    }
    if (await _bootingOrbPresent(live)) _scheduleBootRetry();
  }

  /// The degraded-entry diagnostic (issue #837): the entry's failure is
  /// logged to stderr — the bridge child's diagnostic channel (the app's
  /// stderr drain reads it; the #833 zone guard's shape) — so a degraded
  /// orb upstream stays observable while the next pass retries. Thin: the
  /// guard's answer is the log, not a behavior change beyond the degraded
  /// row.
  void _logDegradedEntry(String orbId, Object error, StackTrace stackTrace) {
    stderr.writeln(
      'the event composite degraded the upstream of orb $orbId '
      '(the next reconcile pass retries): $error',
    );
    stderr.writeln(stackTrace.toString());
  }

  /// Whether a **running** orb is present in the readable raw list but
  /// absent from [live] (the module's live set) — a running orb that
  /// failed the gate, i.e. still booting (its `server password` line is
  /// not in the log yet). Its sessions start streaming the instant that
  /// line lands, so the caller retries soon instead of waiting for the
  /// next full pass. A list that cannot be read (docker down — the
  /// module's [OrbUpstreamSource.records] is `null`) degrades to host-only:
  /// no running fact, no retry — exactly the old catch-and-continue
  /// behavior. The retry policy is the composite's; the raw list is the
  /// module's.
  Future<bool> _bootingOrbPresent(Set<String> live) async {
    final records = await upstreams.records();
    if (records == null) return false; // Docker down: host-only, no retry.
    return records.any(
      (record) =>
          OrbState.parse(record.state).isRunning && !live.contains(record.id),
    );
  }

  /// One short-timer retry for a pass that saw a running orb still booting
  /// (no password yet in its log). A retry that finds it still booting
  /// schedules the next one, so the attach happens within [bootRetryInterval]
  /// of the log line landing — long before the next [refreshInterval] pass.
  void _scheduleBootRetry() {
    if (_closed || _bootRetry?.isActive == true) return;
    _bootRetry = Timer(bootRetryInterval, () => unawaited(_reconcile()));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final timer = _timer;
    _timer = null;
    timer?.cancel();
    final bootRetry = _bootRetry;
    _bootRetry = null;
    bootRetry?.cancel();
    await _hostSubscription?.cancel();
    for (final entry in _upstreams.values) {
      await entry.subscription.cancel();
      await entry.upstream.close();
    }
    _upstreams.clear();
    await host.close();
    if (!_controller.isClosed) await _controller.close();
  }
}

/// One live per-orb event upstream and the `(url, password)` key it was
/// derived from (a key change — a respawn's new port/password — replaces it).
class _OrbUpstream {
  const _OrbUpstream({
    required this.key,
    required this.upstream,
    required this.subscription,
  });

  final String key;
  final OpencodeEventService upstream;
  final StreamSubscription<OpencodeEvent> subscription;
}
