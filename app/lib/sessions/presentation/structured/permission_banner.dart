import 'package:material_ui/material_ui.dart';

import '../../../core/ui/locale.dart';
import '../../../core/ui/theme.dart';

import '../../model/permission.dart';

/// The approve/deny banner for pending permission requests (spec §6:
/// "Permissions"). One row per pending request, each with the
/// three decisions of `POST /api/sessions/{id}/permissions/{requestID}/reply`
/// (spec §5, endpoint 9): `once` / `always` / `reject`.
///
/// Rendered by the structured view; the pending
/// list is the initial state (endpoint 8), kept live by
/// `permission.asked` / `permission.replied` events (§8).
class PermissionBanner extends StatelessWidget {
  const PermissionBanner({
    super.key,
    required this.pending,
    required this.onReply,
    this.replyBusyId,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  /// The requests awaiting a decision (endpoint 8); empty renders nothing.
  final List<PermissionRequest> pending;

  /// Applies the decision to a request (endpoint 9).
  final Future<void> Function(PermissionRequest request, PermissionReply reply)
  onReply;

  /// The request with the reply in flight: its row shows progress instead of
  /// the decision buttons.
  final String? replyBusyId;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    if (pending.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('permission-banner'),
      margin: const EdgeInsets.fromLTRB(
        2 * mockupPadding,
        mockupSpacing,
        2 * mockupPadding,
        mockupSpacing,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final request in pending)
            _PermissionRow(
              request: request,
              busy: replyBusyId == request.id,
              onReply: (reply) => onReply(request, reply),
              l10n: l10n,
            ),
        ],
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.request,
    required this.busy,
    required this.onReply,
    required this.l10n,
  });

  final PermissionRequest request;
  final bool busy;
  final ValueChanged<PermissionReply> onReply;
  final AppLocalizations l10n;

  String get _resources => request.resources.join(' ');

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      key: ValueKey('permission-row-${request.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.lock_outline, size: 18, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.fmt(AppStringKey.permissionRequested, {
                    'action': request.action,
                  }),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: scheme.error,
                  ),
                ),
              ),
            ],
          ),
          if (request.resources.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 4),
              child: Text(
                _resources,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontFamily: 'monospace',
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: 26, top: 6),
            child: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Wrap(
                    spacing: mockupSpacing,
                    children: [
                      for (final (reply, label) in [
                        (PermissionReply.once, l10n.t(AppStringKey.once)),
                        (PermissionReply.always, l10n.t(AppStringKey.always)),
                        (PermissionReply.reject, l10n.t(AppStringKey.reject)),
                      ])
                        TextButton(
                          key: ValueKey(
                            'permission-${reply.wire}-${request.id}',
                          ),
                          onPressed: () => onReply(reply),
                          child: Text(label),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
