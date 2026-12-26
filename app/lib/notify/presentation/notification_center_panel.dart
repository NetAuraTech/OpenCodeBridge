import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../deep_link_target.dart';
import '../notification_center_providers.dart';

/// The notification center's panel (issue #782): the recent permission,
/// turn, Docker, and AFK entries, newest first. Tapping an entry with a
/// deep link applies it to the one-shot [deepLinkTargetProvider], so the
/// shell and tabs open it exactly as a tapped push does; an entry without
/// a link (an AFK failure) is informational only.
class NotificationCenterPanel extends ConsumerWidget {
  const NotificationCenterPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations(
      ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
    );
    final entries = ref.watch(notificationCenterProvider).entries;
    if (entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(l10n.t(AppStringKey.notificationCenterEmpty)),
      );
    }
    return ListView(
      shrinkWrap: true,
      children: [
        for (final entry in entries)
          ListTile(
            key: ValueKey('notification-${entry.id}'),
            title: Text(entry.title),
            subtitle: Text(
              entry.body.isEmpty
                  ? l10n.formatTime(
                      DateTime.fromMillisecondsSinceEpoch(entry.created),
                    )
                  : '${entry.body} · ${l10n.formatTime(DateTime.fromMillisecondsSinceEpoch(entry.created))}',
            ),
            trailing: entry.hasLink ? const Icon(Icons.chevron_right) : null,
            onTap: entry.hasLink
                ? () => ref
                      .read(deepLinkTargetProvider.notifier)
                      .apply(entry.deepLink)
                : null,
          ),
      ],
    );
  }
}
