import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../access_providers.dart';
import '../access_service.dart';

/// The Cloudflare Access login state (issue #23): the tunnel's Managed
/// OAuth — connect (the browser IdP login), logged-in, logged-out, and the
/// actions to move between them.
///
/// The presentation of the app-level kept-alive [accessSessionProvider]
/// (ADR-0011): it reads the session from the provider (the login is no longer
/// threaded down the shell's callback chain as a hand-rolled field) and hands
/// it to the stateful view, which listens to it for the live state.
class AccessSection extends ConsumerWidget {
  const AccessSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      _AccessSectionView(session: ref.watch(accessSessionProvider));
}

/// The Cloudflare Access login's state and actions, bound to the session the
/// [AccessSection] read from the provider. The listener wiring (attach on the
/// session, re-attach when it changes, detach on dispose) is the
/// presentation's own: the provider owns the session's app-level lifetime,
/// while the view owns how the login state is shown and acted on.
class _AccessSectionView extends StatefulWidget {
  const _AccessSectionView({this.session});

  /// The tunnel's Access login; `null` when there is no tunnel URL yet.
  final AccessService? session;

  @override
  State<_AccessSectionView> createState() => _AccessSectionViewState();
}

class _AccessSectionViewState extends State<_AccessSectionView> {
  AccessLoginState? _state;

  /// True while connect or logout is in flight (its button shows progress).
  bool _acting = false;

  /// The last connect failure, if any.
  String? _error;

  @override
  void initState() {
    super.initState();
    _state = widget.session?.state;
    widget.session?.addListener(_onChange);
  }

  @override
  void didUpdateWidget(covariant _AccessSectionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session != oldWidget.session) {
      oldWidget.session?.removeListener(_onChange);
      _state = widget.session?.state;
      _error = null;
      widget.session?.addListener(_onChange);
    }
  }

  @override
  void dispose() {
    widget.session?.removeListener(_onChange);
    super.dispose();
  }

  void _onChange(AccessLoginState state) {
    if (mounted) setState(() => _state = state);
  }

  Future<void> _connect() async {
    final session = widget.session;
    if (session == null || _acting) return;
    setState(() {
      _acting = true;
      _error = null;
    });
    try {
      await session.connect();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _logout() async {
    final session = widget.session;
    if (session == null || _acting) return;
    setState(() => _acting = true);
    try {
      await session.logout();
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    if (session == null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          'Set a tunnel URL to log in to the tunnel\'s Access.',
          style: TextStyle(color: Theme.of(context).colorScheme.outline),
        ),
      );
    }
    final state = _state;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  state == AccessLoginState.connecting
                      ? 'Waiting for the browser login…'
                      : state == AccessLoginState.loggedIn
                      ? 'Logged in.'
                      : 'Not logged in.',
                  key: const ValueKey('access-state'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (state == AccessLoginState.loggedIn)
                OutlinedButton(
                  key: const ValueKey('access-logout'),
                  onPressed: _acting ? null : _logout,
                  child: const Text('Log out'),
                )
              else
                OutlinedButton(
                  key: const ValueKey('access-connect'),
                  onPressed: _acting || state == AccessLoginState.connecting
                      ? null
                      : _connect,
                  child: _acting
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Connect'),
                ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
