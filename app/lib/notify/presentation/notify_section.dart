/// The Settings tab's notifications section (issue #24, the push toggles;
/// the desktop session-sound toggle — issue #246; the Firebase project /
/// service-account setup — issue #24), now the notify domain's presentation
/// (issue #710, spec #698): the per-event push toggles, the session-sound
/// toggle, and the push setup steps. The section owns every seam it touches
/// — all inside this domain: the persisted settings through the app-level
/// kept-alive [appSettingsProvider] (ADR-0011), the root's push
/// re-registration / project commit / service-account commit hooks through
/// [appActionsProvider], and the client/server branch on [appModeProvider].
/// A change to the notify concern stays inside one domain (the demo this
/// ticket exists for): the settings tab renders the section, and nothing
/// about its behavior lives in the settings domain.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app/app_mode.dart';
import '../../core/ui/locale.dart';
import '../../core/ui/theme.dart';
// Hide the `AppMode` notifier class: this file only wants the enum.
import '../../core/app/app_providers.dart' hide AppMode;
import '../../settings/presentation/settings_card.dart';
import '../../settings/settings_providers.dart';
import '../../settings/settings_repository.dart';
import '../firebase_project.dart';
import '../model/firebase_service_account.dart';
import '../quiet_hours.dart';

/// The Settings tab's notifications section (issue #24, the push toggles;
/// the desktop session-sound toggle — issue #246; the Firebase project /
/// service-account setup — issue #24), now the notify domain's presentation:
/// the per-event push toggles ("Permission requested", "Turn ended",
/// "Docker container stopped or crashed"), the desktop session-sound toggle,
/// and the push setup steps — the Firebase project pasted once (client mode)
/// or the service account pasted once (server mode).
///
/// The section reads its seams from the app-level kept-alive providers
/// (ADR-0011, issue #469) instead of receiving them down the shell's
/// callback chain: the persisted settings from [appSettingsProvider] (the
/// per-event toggles persist on change; `null` until the app root seeds
/// it), the mode entry from [appModeProvider] (the client/server branch
/// of the setup step), and the root's imperative actions from
/// [appActionsProvider] (the push re-registration on every toggle change,
/// the project / service-account commit on save). The constructor-
/// injection fakes the tests used map one-to-one onto overrides of those
/// providers.
class NotifySection extends ConsumerStatefulWidget {
  const NotifySection({super.key, this.serviceAccountPath});

  /// Where the service account file lives
  /// ([FirebaseServiceAccount.defaultPath] by default; tests point it at a
  /// temp dir).
  final String? serviceAccountPath;

  @override
  ConsumerState<NotifySection> createState() => _NotifySectionState();
}

class _NotifySectionState extends ConsumerState<NotifySection> {
  @override
  Widget build(BuildContext context) {
    // The tab's persisted settings, read live from the app-level kept-alive
    // provider (ADR-0011) — not threaded down the shell's callback chain.
    // `null` only while the app root is still loading them (the tab gates
    // on that before rendering, so this is not reached in practice).
    final settings = ref.watch(appSettingsProvider);
    if (settings == null) return const SizedBox.shrink();
    // The mode entry and the root's imperative actions, from the
    // app-level kept-alive providers (issue #469): the section's
    // push-re-registration and setup-step hooks. `null` mode is the
    // not-chosen state, which the setup-step comparison treats as the
    // server side (the settings tab never renders while the mode is
    // unchosen — the mode choice screen is up).
    final mode = ref.watch(appModeProvider).mode;
    final actions = ref.watch(appActionsProvider);
    final l10n = AppLocalizations(settings.locale);
    // The mockup's card stack: the toggles, the quiet-hours schedule and the
    // push setup each stand in their own settings card, separated by the
    // page's uniform gap. The toggles are checkboxes (the mockup's control).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsCard(
          title: l10n.t(AppStringKey.notifications),
          child: Column(
            children: [
              CheckboxListTile(
                key: const ValueKey('notify-permission-asked'),
                title: Text(l10n.t(AppStringKey.notifyPermissionAsked)),
                value: settings.notifyPermissionAsked,
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => settings.notifyPermissionAsked = value);
                  actions.onNotifyToggled?.call();
                },
              ),
              CheckboxListTile(
                key: const ValueKey('notify-turn-ended'),
                title: Text(l10n.t(AppStringKey.notifyTurnEnded)),
                value: settings.notifyTurnEnded,
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => settings.notifyTurnEnded = value);
                  actions.onNotifyToggled?.call();
                },
              ),
              CheckboxListTile(
                key: const ValueKey('notify-docker-container'),
                title: Text(l10n.t(AppStringKey.notifyDockerContainer)),
                value: settings.notifyDockerContainer,
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => settings.notifyDockerContainer = value);
                  actions.onNotifyToggled?.call();
                },
              ),
              // The desktop session-sound toggle (issue #246): on by default.
              // It is in the Notifications family like the push toggles above,
              // but it drives the local sounds only — the change needs no push
              // re-registration (the sound service reads the setting live).
              CheckboxListTile(
                key: const ValueKey('sound-events'),
                title: Text(l10n.t(AppStringKey.soundEvents)),
                value: settings.soundEvents,
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => settings.soundEvents = value);
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: mockupSpacing),
        // Quiet hours (issue #783): an explicit interval and timezone,
        // persisted and re-registered like the push toggles — the bridge's
        // fan-out then suppresses this device's push during the interval.
        SettingsCard(
          title: l10n.t(AppStringKey.quietHoursTitle),
          child: _QuietHoursSection(
            settings: settings,
            l10n: l10n,
            onChanged: actions.onNotifyToggled,
          ),
        ),
        const SizedBox(height: mockupSpacing),
        SettingsCard(
          title: l10n.t(AppStringKey.pushSetupTitle),
          child: mode == AppMode.client
              ? _FirebaseProjectSection(
                  settings: settings,
                  l10n: l10n,
                  onCommitted: actions.onPushProjectCommitted,
                )
              : _ServiceAccountSection(
                  l10n: l10n,
                  onCommitted: actions.onServiceAccountCommitted,
                  path: widget.serviceAccountPath,
                ),
        ),
      ],
    );
  }
}

/// The quiet-hours editor (issue #783): an enable switch plus the
/// explicit interval (`HH:mm` start/end) and IANA timezone. Every change
/// persists through [SettingsRepository] and re-registers the device
/// ([onChanged]), so the bridge's fan-out applies the new schedule
/// immediately. Invalid times are ignored, keeping the last good value.
class _QuietHoursSection extends StatefulWidget {
  const _QuietHoursSection({
    required this.settings,
    required this.l10n,
    this.onChanged,
  });

  final SettingsRepository settings;
  final AppLocalizations l10n;
  final VoidCallback? onChanged;

  @override
  State<_QuietHoursSection> createState() => _QuietHoursSectionState();
}

class _QuietHoursSectionState extends State<_QuietHoursSection> {
  late final TextEditingController _startController;
  late final TextEditingController _endController;

  @override
  void initState() {
    super.initState();
    final quiet = widget.settings.quietHours;
    _startController = TextEditingController(
      text: QuietHours.formatTimeOfDay(quiet.startMinutes),
    );
    _endController = TextEditingController(
      text: QuietHours.formatTimeOfDay(quiet.endMinutes),
    );
  }

  @override
  void dispose() {
    _startController.dispose();
    _endController.dispose();
    super.dispose();
  }

  void _commit(QuietHours quiet) {
    widget.settings.quietHours = quiet;
    setState(() {});
    widget.onChanged?.call();
  }

  void _submitStart(String value) {
    final minutes = QuietHours.parseTimeOfDay(value);
    if (minutes == null) return;
    _commit(widget.settings.quietHours.copyWith(startMinutes: minutes));
  }

  void _submitEnd(String value) {
    final minutes = QuietHours.parseTimeOfDay(value);
    if (minutes == null) return;
    _commit(widget.settings.quietHours.copyWith(endMinutes: minutes));
  }

  @override
  Widget build(BuildContext context) {
    final quiet = widget.settings.quietHours;
    final scheme = Theme.of(context).colorScheme;
    // The card carries the padding; the schedule fields share one row (the
    // mockup): start, end and timezone side by side, each with its label
    // above and an outlined box (the settings field idiom).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CheckboxListTile(
          key: const ValueKey('quiet-hours-enabled'),
          title: Text(widget.l10n.t(AppStringKey.quietHoursEnabled)),
          value: quiet.enabled,
          onChanged: (value) => _commit(quiet.copyWith(enabled: value)),
        ),
        const SizedBox(height: mockupSpacing),
        // The three fields share one height: an intrinsic-height row with
        // stretched columns, each field expanded to the row's height (the
        // text fields' natural dense height), so the dropdown's box matches
        // the text fields instead of sitting at its own height.
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SettingsField(
                  fill: true,
                  label: widget.l10n.t(AppStringKey.quietHoursFrom),
                  child: TextField(
                    controller: _startController,
                    key: const ValueKey('quiet-hours-start'),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: settingsFieldFill(context),
                      border: settingsFieldBorder(context),
                      enabledBorder: settingsFieldBorder(context),
                      focusedBorder: settingsFieldBorder(context),
                    ),
                    onSubmitted: _submitStart,
                  ),
                ),
              ),
              const SizedBox(width: mockupSpacing),
              Expanded(
                child: SettingsField(
                  fill: true,
                  label: widget.l10n.t(AppStringKey.quietHoursTo),
                  child: TextField(
                    controller: _endController,
                    key: const ValueKey('quiet-hours-end'),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: settingsFieldFill(context),
                      border: settingsFieldBorder(context),
                      enabledBorder: settingsFieldBorder(context),
                      focusedBorder: settingsFieldBorder(context),
                    ),
                    onSubmitted: _submitEnd,
                  ),
                ),
              ),
              const SizedBox(width: mockupSpacing),
              Expanded(
                child: SettingsField(
                  fill: true,
                  label: widget.l10n.t(AppStringKey.quietHoursTimezone),
                  // The dropdown stands in the same outlined box as the text
                  // fields: a bordered container around the button (its own
                  // underline removed), filled with the page color, the
                  // button centered in the stretched box.
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: mockupPadding,
                    ),
                    decoration: BoxDecoration(
                      color: settingsFieldFill(context),
                      borderRadius: BorderRadius.circular(mockupButtonRadius),
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: DropdownButton<String>(
                      key: const ValueKey('quiet-hours-timezone'),
                      isExpanded: true,
                      isDense: true,
                      underline: const SizedBox.shrink(),
                      value: quiet.timezone,
                      items: [
                        for (final zone in QuietHours.knownTimezones)
                          DropdownMenuItem<String>(
                            value: zone,
                            child: Text(zone),
                          ),
                      ],
                      onChanged: (zone) {
                        if (zone == null) return;
                        _commit(quiet.copyWith(timezone: zone));
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The push setup step (issue #24): the user pastes the `google-services.json`
/// of their Firebase project (the Firebase Console downloads it for this
/// app's Android package). It is parsed at runtime, so one build works with
/// any project and switching projects is a Settings edit, not a rebuild;
/// saving calls [onCommitted] so the app re-initializes the push flow with
/// it.
class _FirebaseProjectSection extends StatefulWidget {
  const _FirebaseProjectSection({
    required this.settings,
    required this.l10n,
    required this.onCommitted,
  });

  final SettingsRepository settings;
  final AppLocalizations l10n;
  final VoidCallback? onCommitted;

  @override
  State<_FirebaseProjectSection> createState() =>
      _FirebaseProjectSectionState();
}

class _FirebaseProjectSectionState extends State<_FirebaseProjectSection> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.settings.firebaseProjectJson,
  );

  /// The last save's validation problem, when it had one.
  String? _problem;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _commit() {
    final raw = _controller.text.trim();
    if (raw.isNotEmpty && FirebaseProject.parse(raw) == null) {
      setState(
        () => _problem = widget.l10n.t(AppStringKey.firebaseInvalidProblem),
      );
      return;
    }
    widget.settings.firebaseProjectJson = raw;
    setState(() => _problem = null);
    widget.onCommitted?.call();
  }

  @override
  Widget build(BuildContext context) {
    final stored = widget.settings.firebaseProjectJson;
    final storedProject = stored.isEmpty ? null : FirebaseProject.parse(stored);
    // The card carries the padding; the save sits left (the mockup).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          storedProject == null
              ? (stored.isEmpty
                    ? widget.l10n.t(AppStringKey.firebaseNotConfigured)
                    : widget.l10n.t(AppStringKey.firebaseInvalid))
              : widget.l10n.fmt(AppStringKey.firebaseConfigured, {
                  'projectId': storedProject.options.projectId,
                }),
          key: const ValueKey('push-project-status'),
          style: const TextStyle(fontSize: 12),
        ),
        const SizedBox(height: mockupSpacing),
        // The field idiom: label above, outlined box (the mockup).
        SettingsField(
          label: 'google-services.json',
          child: TextField(
            controller: _controller,
            key: const ValueKey('push-project-field'),
            maxLines: 4,
            decoration: InputDecoration(
              filled: true,
              fillColor: settingsFieldFill(context),
              border: settingsFieldBorder(context),
              enabledBorder: settingsFieldBorder(context),
              focusedBorder: settingsFieldBorder(context),
              // Without helperMaxLines the SDK truncates a helperText wider
              // than the field with an ellipsis (one line, cropped on a
              // phone); 4 lines keeps the whole sentence with text-scale
              // headroom.
              helperMaxLines: 4,
              helperText: widget.l10n.t(AppStringKey.firebaseHelper),
            ),
          ),
        ),
        if (_problem != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _problem!,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        const SizedBox(height: mockupSpacing),
        FilledButton(
          key: const ValueKey('push-project-save'),
          onPressed: _commit,
          child: Text(widget.l10n.t(AppStringKey.save)),
        ),
      ],
    );
  }
}

/// The host's push setup step (issue #24, server mode): the user pastes the
/// Firebase service account JSON (the Firebase Console's
/// Project settings → Service accounts download), which the app writes to
/// the file the bridge reads at
/// `~/.config/opencodebridge/firebase/service-account.json`. Saving calls
/// [onCommitted] so the app reloads the running bridge's push dispatch
/// with it (the bridge stays up; no restart).
class _ServiceAccountSection extends StatefulWidget {
  const _ServiceAccountSection({
    required this.l10n,
    required this.onCommitted,
    this.path,
  });

  final AppLocalizations l10n;
  final VoidCallback? onCommitted;

  /// Where the service account file lives
  /// ([FirebaseServiceAccount.defaultPath] by default; tests point it at a
  /// temp dir).
  final String? path;

  @override
  State<_ServiceAccountSection> createState() => _ServiceAccountSectionState();
}

class _ServiceAccountSectionState extends State<_ServiceAccountSection> {
  late final TextEditingController _controller = TextEditingController();

  /// The installed account, read from the file on init and after each save.
  late FirebaseServiceAccount? _account;

  /// The last save's validation problem, when it had one.
  String? _problem;

  @override
  void initState() {
    super.initState();
    _account = FirebaseServiceAccount.tryLoad(path: widget.path);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _commit() {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(
        () => _problem = widget.l10n.t(AppStringKey.serviceAccountEmptyProblem),
      );
      return;
    }
    try {
      final account = FirebaseServiceAccount.install(raw, path: widget.path);
      _controller.clear();
      setState(() {
        _account = account;
        _problem = null;
      });
      widget.onCommitted?.call();
    } on ArgumentError {
      setState(
        () =>
            _problem = widget.l10n.t(AppStringKey.serviceAccountInvalidProblem),
      );
    } catch (_) {
      setState(
        () => _problem = widget.l10n.t(AppStringKey.serviceAccountWriteProblem),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = _account;
    // The card carries the padding; the save sits left (the mockup).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          account == null
              ? widget.l10n.t(AppStringKey.serviceAccountNotConfigured)
              : widget.l10n.fmt(AppStringKey.serviceAccountConfigured, {
                  'email': account.email,
                }),
          key: const ValueKey('service-account-status'),
          style: const TextStyle(fontSize: 12),
        ),
        const SizedBox(height: mockupSpacing),
        // The field idiom: label above, outlined box (the mockup).
        SettingsField(
          label: 'service-account.json',
          child: TextField(
            controller: _controller,
            key: const ValueKey('service-account-field'),
            maxLines: 4,
            decoration: InputDecoration(
              filled: true,
              fillColor: settingsFieldFill(context),
              border: settingsFieldBorder(context),
              enabledBorder: settingsFieldBorder(context),
              focusedBorder: settingsFieldBorder(context),
              // Without helperMaxLines the SDK truncates a helperText wider
              // than the field with an ellipsis (one line, cropped on a
              // phone); 4 lines keeps the whole sentence with text-scale
              // headroom.
              helperMaxLines: 4,
              helperText: widget.l10n.t(AppStringKey.serviceAccountHelper),
            ),
          ),
        ),
        if (_problem != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _problem!,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        const SizedBox(height: mockupSpacing),
        FilledButton(
          key: const ValueKey('service-account-save'),
          onPressed: _commit,
          child: Text(widget.l10n.t(AppStringKey.save)),
        ),
      ],
    );
  }
}
