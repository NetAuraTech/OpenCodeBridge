import 'package:material_ui/material_ui.dart';

import '../net/connection_monitor.dart';
import 'locale.dart';

/// A discreet, non-screen connection indicator driven by the bridge health
/// endpoint. A small colored dot: green = connected, red = disconnected,
/// grey = connecting.
class ConnectionIndicator extends StatelessWidget {
  const ConnectionIndicator({
    super.key,
    required this.state,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final LinkState state;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final color = switch (state) {
      LinkState.connected => Colors.green,
      LinkState.disconnected => Colors.red,
      LinkState.connecting => Colors.grey,
    };
    final label = switch (state) {
      LinkState.connected => l10n.t(AppStringKey.connectionConnected),
      LinkState.disconnected => l10n.t(AppStringKey.connectionDisconnected),
      LinkState.connecting => l10n.t(AppStringKey.connectionConnecting),
    };
    return Semantics(
      label: label,
      child: Tooltip(
        message: label,
        child: Container(
          key: const Key('connection-indicator-dot'),
          width: 12,
          height: 12,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      ),
    );
  }
}
