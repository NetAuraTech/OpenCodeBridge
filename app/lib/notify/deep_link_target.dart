import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'deep_link.dart';

part 'deep_link_target.g.dart';

/// The one-shot deep-link target (issue #287): who a tapped notification
/// should open, and the one-shot's lifecycle — when it is consumed and when
/// it is cleared. One provider owns it; before this extraction the same
/// one-shot was patched in five places (the notify layer's buffer and
/// re-listenable stream, two fields on the shell, a consume callback, and a
/// pending field on each tab), none of them a module.
///
/// The provider is a stable owner: it is kept alive across shell remounts
/// (a re-login, a reconnect), so a target that arrived while the shell was
/// away is still on the provider when the shell comes back — a remounted
/// shell re-reads it (and its tab opens it on its next load) instead of the
/// link being dropped or swallowed into a "quiet" stream.
///
/// The two target kinds — a session id and a container name — are exclusive:
/// a new link replaces whatever was pending, clearing the one of the other
/// kind, so the provider always holds at most one target.
///
/// No widget, no `setState`, no [BuildContext]: the provider is
/// unit-testable flat (set a target, consume it, assert the cleared state),
/// and the shell and the tabs read it exactly as before this extraction.
@Riverpod(keepAlive: true)
class DeepLinkTarget extends _$DeepLinkTarget {
  @override
  DeepLink? build() => null;

  /// A tapped notification (issue #24): sets the state to [link], replacing
  /// whatever was pending — a session link clears a pending container
  /// target and vice versa (the two kinds are exclusive). A link that is
  /// not a deep link is ignored (the caller parses with
  /// [DeepLink.tryParse] and passes the result through).
  void apply(DeepLink? link) {
    if (link == null) return;
    state = link;
  }

  /// The target was opened (its tab selected the row or pushed the detail):
  /// clears the state so a later identical link is a new event, and notifies
  /// the listeners (the shell's rebuild settles the tab's pending read the
  /// same way the old consume callback settled the shell's field).
  void consume() {
    if (state == null) return;
    state = null;
  }
}
