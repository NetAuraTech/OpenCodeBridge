// The shared centered placeholder widgets of the client half (issue #714,
// spec #698's candidate 11): the centered message a list's empty state shows,
// and the load-failure state (message + retry). They were duplicated verbatim
// across four presentation files — the Docker tab's container list, the Orbs
// tab's card, the Sessions tab's session list, and the structured view's
// empty-chat placeholder — while the core UI module held only the clipboard,
// the connection indicator, and the theme. This module is their one home:
// ADR-0010's home for domain-agnostic UI.
//
// The copies differed only in the [Key] each site pinned on its widget (the
// tabs' tests find the retry buttons by key), so the shared widgets take an
// optional [key] and the [ErrorState] an optional [retryKey]; each site names
// its own. The deletion test
// (`test/core/ui/centered_message_deletion_test.dart`) pins that no file
// re-declares these classes: delete this module → the callers' imports dangle.

import 'package:material_ui/material_ui.dart';

import 'locale.dart';

/// A centered, padded message — a list's empty state, or a "no bridge
/// configured" notice.
///
/// [key] is the optional [Key] the site pins on the widget.
class CenteredMessage extends StatelessWidget {
  const CenteredMessage({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );
}

/// A load-failure state: the message and a retry button.
///
/// [key] is the optional [Key] the site pins on the widget; [retryKey] the
/// optional [Key] pinned on the retry button (the tabs' tests tap it by key).
class ErrorState extends StatelessWidget {
  const ErrorState({
    super.key,
    required this.message,
    required this.onRetry,
    this.retryKey,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final String message;
  final VoidCallback onRetry;
  final Key? retryKey;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(
            key: retryKey,
            onPressed: onRetry,
            child: Text(l10n.t(AppStringKey.retry)),
          ),
        ],
      ),
    ),
  );
}
