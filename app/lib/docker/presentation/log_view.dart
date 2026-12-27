import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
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
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final DockerRepository repository;
  final AppLocalizations l10n;

  /// The container whose logs are shown (the address on the logs endpoint).
  final String name;

  @override
  State<DockerLogView> createState() => _DockerLogViewState();
}

class _DockerLogViewState extends State<DockerLogView> {
  /// The cap on retained lines (oldest drop off).
  static const int _maxLines = 3000;

  final _filter = TextEditingController();
  final List<String> _lines = [];
  String? _error;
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

  @override
  Widget build(BuildContext context) {
    final lines = _visible;
    final error = _error;
    return Column(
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
        const SizedBox(height: 8),
        Container(
          key: const ValueKey('docker-logs'),
          height: 320,
          decoration: BoxDecoration(
            border: Border.all(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: error != null && lines.isEmpty
              ? Padding(padding: const EdgeInsets.all(12), child: Text(error))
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
                    children: [
                      for (final line in lines)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 1),
                          child: Text(
                            line,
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
      ],
    );
  }
}
