import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
import '../docker_repository.dart';

/// The live log stream of one container (issue #21): the bridge's SSE log
/// stream rendered newest-at-the-bottom (the reverse scroll keeps the view
/// pinned to the newest output), above a keyword filter that the client
/// applies to the received lines (the bridge never filters).
///
/// One piece of the Docker tab's presentation (issue #465's decomposition):
/// it reads its [DockerRepository] from the caller (the container detail) and
/// owns only its own view state (the retained lines, the filter, the last
/// error, and the log stream subscription).
class DockerLogView extends StatefulWidget {
  const DockerLogView({
    super.key,
    required this.repository,
    required this.name,
    this.logHeight = 320,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final DockerRepository repository;
  final AppLocalizations l10n;

  /// The container whose logs are shown (the address on the logs endpoint).
  final String name;

  /// The log area's height — the container detail asks for a taller one (the
  /// #918 follow-up's tall Journaux card); the default keeps the compact
  /// surface other callers expect.
  final double logHeight;

  @override
  State<DockerLogView> createState() => _DockerLogViewState();
}

class _DockerLogViewState extends State<DockerLogView> {
  /// The cap on retained lines (oldest drop off).
  static const int _maxLines = 3000;

  /// The `server password <value>` line pattern (spec §7.1): an orb's
  /// derived password rides in its container log. The value is masked
  /// (`••••`) until the user reveals it — the #918 follow-up's show/hide
  /// control.
  static final RegExp _passwordLine = RegExp(r'(server password )\S+');

  final _filter = TextEditingController();
  final List<String> _lines = [];
  String? _error;

  /// Whether the password value is shown (false: masked as `••••`).
  bool _revealed = false;

  /// Whether any received line carried a `server password` line — the
  /// reveal control shows only when there is something to reveal.
  bool _hasPassword = false;

  late StreamSubscription<String> _sub;

  @override
  void initState() {
    super.initState();
    _filter.addListener(() {
      if (mounted) setState(() {});
    });
    _sub = widget.repository
        .logs(widget.name, follow: true)
        .listen(
          (line) {
            setState(() {
              _error = null;
              _lines.add(line);
              if (_passwordLine.hasMatch(line)) _hasPassword = true;
              if (_lines.length > _maxLines) {
                _lines.removeRange(0, _lines.length - _maxLines);
              }
            });
          },
          onError: (Object error) {
            setState(() {
              _error = error is DockerRepositoryError
                  ? widget.l10n.fmt(AppStringKey.dockerLogsUnavailableStatus, {
                      'status': widget.l10n.unreachableOrStatus(
                        error.statusCode,
                      ),
                    })
                  : widget.l10n.t(AppStringKey.dockerLogsUnavailable);
            });
          },
          cancelOnError: true,
        );
  }

  @override
  void dispose() {
    _filter.dispose();
    _sub.cancel();
    super.dispose();
  }

  /// The received lines after the keyword filter (case-insensitive; the
  /// bridge streams verbatim and never filters).
  List<String> get _visible {
    final filter = _filter.text.trim().toLowerCase();
    if (filter.isEmpty) return _lines;
    return [
      for (final line in _lines)
        if (line.toLowerCase().contains(filter)) line,
    ];
  }

  /// The line as displayed: the `server password` value masked (`••••`)
  /// while hidden, verbatim once revealed. A line without a password rides
  /// through unchanged — masking is a no-op on it.
  String _display(String line) => _revealed
      ? line
      : line.replaceAllMapped(_passwordLine, (m) => '${m[1]}••••');

  @override
  Widget build(BuildContext context) {
    final lines = _visible;
    final error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 40,
          child: TextField(
            key: const ValueKey('docker-log-filter'),
            controller: _filter,
            decoration: InputDecoration(
              hintText: widget.l10n.t(AppStringKey.dockerFilterLogs),
              prefixIcon: const Icon(Icons.filter_alt_outlined),
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(height: mockupSpacing),
        Container(
          key: const ValueKey('docker-logs'),
          height: widget.logHeight,
          decoration: BoxDecoration(
            border: Border.all(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: error != null && lines.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(1.5 * mockupPadding),
                  child: Text(error),
                )
              : lines.isEmpty
              ? Center(
                  child: Text(widget.l10n.t(AppStringKey.dockerNoLogOutput)),
                )
              : SingleChildScrollView(
                  key: const ValueKey('docker-logs-scroll'),
                  reverse: true,
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final line in lines)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 1),
                          child: Text(
                            _display(line),
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
        ),
        // The show/hide password control (the #918 follow-up): it appears
        // only once a `server password` line has arrived — there is nothing
        // to reveal before that.
        if (_hasPassword) ...[
          const SizedBox(height: mockupSpacing),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const ValueKey('docker-password-toggle'),
              onPressed: () => setState(() => _revealed = !_revealed),
              style: OutlinedButton.styleFrom(
                textStyle: const TextStyle(fontSize: 12),
              ),
              child: Text(
                _revealed
                    ? widget.l10n.t(AppStringKey.dockerHidePassword)
                    : widget.l10n.t(AppStringKey.dockerShowPassword),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
