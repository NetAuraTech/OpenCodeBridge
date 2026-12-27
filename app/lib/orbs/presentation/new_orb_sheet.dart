import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/locale.dart';
import '../../settings/settings_providers.dart';
import '../../sessions/sessions_repository.dart';
import '../../orbs/model/project.dart';
import '../orb_creation.dart';

/// The create-orb wizard's bottom sheet (spec §9.3): the project + the orb name
/// first, then the live staged boot log as the prep stages run — the sheet
/// stays open while the orb boots, the card appears in the grid behind it.
///
/// One piece of the Orbs tab's presentation (issue #466's decomposition): it
/// renders the tab-scoped [OrbCreationState] (the in-flight creation the tab
/// keeps alive, so closing the sheet mid-boot keeps it) through
/// `ref.watch(orbCreationProvider)` — the sheet is the provider's only
/// watcher, so the staged boot log re-renders the sheet alone, not the grid
/// behind it — and fires the create POST back at the tab (which tracks it)
/// through [onStart]. The project picker reads through the [sessions] client
/// the tab bound.
class NewOrbSheet extends ConsumerStatefulWidget {
  const NewOrbSheet({super.key, required this.sessions, required this.onStart});

  /// The sessions API (the wizard's project picker, the bridge's project list).
  final SessionsRepository? sessions;

  /// Fires the create POST at the tab (which tracks it); the sheet only
  /// renders the result.
  final void Function(String projectId, String name) onStart;

  @override
  ConsumerState<NewOrbSheet> createState() => _NewOrbSheetState();
}

class _NewOrbSheetState extends ConsumerState<NewOrbSheet> {
  AppLocalizations get _l10n => AppLocalizations(
    ref.watch(appSettingsProvider)?.locale ?? AppLocale.english,
  );
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _nameController = TextEditingController();

  List<Project>? _projects;
  String? _projectsError;

  @override
  void initState() {
    super.initState();
    unawaited(_loadProjects());
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  /// The wizard's project picker (the bridge's project list, cold fetch).
  Future<void> _loadProjects() async {
    final sessions = widget.sessions;
    if (sessions == null) {
      setState(() => _projects = const []);
      return;
    }
    try {
      final projects = await sessions.projects();
      if (!mounted) return;
      setState(() => _projects = projects);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _projects = const [];
        _projectsError = _l10n.t(AppStringKey.couldNotLoadProjects);
      });
    }
  }

  void _submit() {
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;
    final projectId = ref.read(orbCreationProvider).projectId;
    final name = _nameController.text.trim();
    if (projectId == null || name.isEmpty) return;
    ref.read(orbCreationProvider.notifier)
      ..setName(name)
      ..start();
    widget.onStart(projectId, name);
  }

  @override
  Widget build(BuildContext context) {
    // The tab-scoped wizard state (issue #96): the sheet is the provider's
    // only watcher, so the staged boot log re-renders this sheet alone.
    final creation = ref.watch(orbCreationProvider);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _l10n.t(AppStringKey.newOrb),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('orb-sheet-close'),
                      icon: const Icon(Icons.close),
                      tooltip: _l10n.t(AppStringKey.close),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                switch (creation.phase) {
                  CreationPhase.form => _form(),
                  CreationPhase.boot => _boot(creation),
                  CreationPhase.ready => _ready(creation),
                  CreationPhase.failed => _failed(creation),
                },
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The form phase: the project pick + the orb name, then "Create & boot".
  Widget _form() {
    final creation = ref.watch(orbCreationProvider);
    final notifier = ref.read(orbCreationProvider.notifier);
    return Form(
      key: _formKey,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _l10n.t(AppStringKey.project),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          const SizedBox(height: 8),
          if (_projects == null)
            const Padding(
              padding: EdgeInsets.all(8),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (_projects!.isEmpty)
            Text(
              _l10n.t(AppStringKey.noProjects),
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.outline,
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final project in _projects!)
                  ChoiceChip(
                    key: ValueKey('orb-project-${project.id}'),
                    label: Text(project.name),
                    selected: creation.projectId == project.id,
                    onSelected: (_) =>
                        notifier.selectProject(project.id, project.name),
                  ),
              ],
            ),
          if (_projectsError != null) ...[
            const SizedBox(height: 8),
            Text(
              _projectsError!,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 16),
          TextFormField(
            key: const ValueKey('orb-name'),
            controller: _nameController,
            textCapitalization: TextCapitalization.none,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: _l10n.t(AppStringKey.orbName),
            ),
            onChanged: notifier.setName,
            validator: (value) {
              final name = (value ?? '').trim();
              if (name.isEmpty) return _l10n.t(AppStringKey.orbNameRequired);
              if (name.length > 40) return _l10n.t(AppStringKey.orbNameTooLong);
              return null;
            },
          ),
          const SizedBox(height: 20),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const ValueKey('create-orb'),
              onPressed: creation.projectId == null || _projects == null
                  ? null
                  : _submit,
              child: Text(_l10n.t(AppStringKey.createAndBoot)),
            ),
          ),
        ],
      ),
    );
  }

  /// The boot phase: the live staged boot log in the sheet while the POST
  /// blocks for the whole boot — the sheet stays open, the card appears in the
  /// grid behind it.
  Widget _boot(OrbCreationState creation) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: const BoxDecoration(
                color: Colors.orange,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _l10n.t(AppStringKey.preparingBoot),
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        LogConsole(lines: creation.logLines, l10n: _l10n),
      ],
    );
  }

  /// The ready phase: the create's POST answered 201, the card is running
  /// behind the sheet.
  Widget _ready(OrbCreationState creation) {
    final record = creation.record;
    return Column(
      children: [
        const SizedBox(height: 12),
        const Icon(Icons.check_circle, size: 40, color: Colors.green),
        const SizedBox(height: 12),
        Text(
          _l10n.fmt(AppStringKey.orbUp, {
            'name': record?.name ?? creation.name,
          }),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        if (record != null) ...[
          const SizedBox(height: 4),
          Text(
            '${record.project} · ${record.branch}',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
        ],
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const ValueKey('orb-ready-close'),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(_l10n.t(AppStringKey.done)),
          ),
        ),
      ],
    );
  }

  /// The failed phase: the wire refusal (taken name, up-front refusal) or the
  /// failed boot with its log tail.
  Widget _failed(OrbCreationState creation) {
    final error = creation.error;
    final message = error?.details ?? creation.failure;
    final lines = creation.logLines.isEmpty
        ? error?.logTail ?? const <String>[]
        : creation.logLines;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.error, color: Colors.red, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _l10n.t(AppStringKey.creationFailed),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (message != null) ...[
          const SizedBox(height: 12),
          Text(message, style: const TextStyle(fontSize: 13)),
        ],
        if (lines.isNotEmpty) ...[
          const SizedBox(height: 12),
          LogConsole(lines: lines, l10n: _l10n),
        ],
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const ValueKey('orb-failed-close'),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(_l10n.t(AppStringKey.close)),
          ),
        ),
      ],
    );
  }
}

/// The boot log console: a dark, monospaced, auto-scrolling box of the
/// `orb.boot` lines (most recent last).
class LogConsole extends StatefulWidget {
  const LogConsole({
    super.key,
    required this.lines,
    this.l10n = const AppLocalizations(AppLocale.english),
  });

  final AppLocalizations l10n;

  final List<String> lines;

  @override
  State<LogConsole> createState() => _LogConsoleState();
}

class _LogConsoleState extends State<LogConsole> {
  final ScrollController _scroll = ScrollController();

  @override
  void didUpdateWidget(covariant LogConsole oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.lines.length != oldWidget.lines.length) {
      // Stay pinned to the newest line as the log grows.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.lines;
    return Container(
      key: const ValueKey('boot-log'),
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(8),
      ),
      child: lines.isEmpty
          ? Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                widget.l10n.t(AppStringKey.waitingBoot),
                style: TextStyle(fontSize: 12, color: Colors.white54),
              ),
            )
          : ListView.builder(
              controller: _scroll,
              itemExtent: 18,
              itemCount: lines.length,
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  lines[index],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: Colors.white70,
                  ),
                ),
              ),
            ),
    );
  }
}
