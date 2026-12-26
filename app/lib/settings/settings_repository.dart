import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app/app_mode.dart';
import '../core/ui/locale.dart';
import '../afk/model/afk_settings.dart';
import '../sessions/model/pending_prompt.dart';
import '../notify/quiet_hours.dart';
import 'model/bridge_profile.dart';

/// Persisted app settings, backed by [SharedPreferences].
///
/// The scaffold persists: the last launch mode (so it is preselected at the
/// next desktop launch), the client-mode bridge profiles (issue #774: a
/// persisted list of named profiles plus a last-used marker, replacing the
/// single tunnel URL), the theme choice
/// (issue #49), the sessions sidebar's collapsed choice (issue #132), the
/// push-event toggles (which become live with the push ticket), and the
/// AFK agent's settings (spec #407, T1: the per-repo arming set, the
/// parallel-orbs cap, and the model).
class SettingsRepository {
  SettingsRepository._(this._prefs);

  /// Preference key for the last launch mode. Exposed so tests can seed it.
  static const String keyLastMode = 'app.lastMode';
  static const String keyThemeMode = 'app.themeMode';

  /// The persisted UI locale (issue #784), under `app.locale`. Exposed so
  /// tests can seed it.
  static const String keyLocale = 'app.locale';

  /// The persisted named bridge profiles (issue #774), as a JSON list of
  /// `{name, url}` entries under `client.bridgeProfiles`. Exposed so tests
  /// can seed it.
  static const String keyBridgeProfiles = 'client.bridgeProfiles';

  /// The last-used bridge profile's name (issue #774), under
  /// `client.lastUsedProfile`. Exposed so tests can seed it.
  static const String keyLastUsedProfile = 'client.lastUsedProfile';

  /// The persisted pending (undelivered) prompts (issue #778), as a JSON
  /// list under `sessions.pendingPrompts`. Exposed so tests can seed it.
  static const String keyPendingPrompts = 'sessions.pendingPrompts';

  static const String _keyTunnelUrl = 'host.tunnelUrl';
  static const String _keySidebarCollapsed = 'sessions.sidebarCollapsed';
  static const String _keyNotifyPermission = 'notify.permissionAsked';
  static const String _keyNotifyTurnEnded = 'notify.turnEnded';
  static const String _keyNotifyDocker = 'notify.dockerContainer';
  static const String _keyNotifyAfkRun = 'notify.afkRun';

  /// The persisted quiet-hours schedule (issue #783), as a JSON object
  /// under `notify.quietHours`. Exposed so tests can seed it.
  static const String keyQuietHours = 'notify.quietHours';
  static const String _keyFirebaseProject = 'notify.firebaseProject';
  static const String _keySoundEvents = 'sound.events';
  static const String _keyAfkArmedRepos = 'afk.armedRepos';
  static const String _keyAfkParallelOrbs = 'afk.parallelOrbs';
  static const String _keyAfkModel = 'afk.model';
  static const String _keyTailscaleExplainerDismissed =
      'client.tailscaleExplainerDismissed';

  final SharedPreferences _prefs;

  /// Loads settings from the platform [SharedPreferences] store.
  ///
  /// One-time migration (issue #774): a legacy single tunnel URL
  /// (`host.tunnelUrl`) becomes a single `Default` profile marked last-used,
  /// so an existing install keeps connecting to the same host.
  static Future<SettingsRepository> load() async {
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsRepository._(prefs);
    if (prefs.getString(keyBridgeProfiles) == null) {
      final legacy = prefs.getString(_keyTunnelUrl)?.trim() ?? '';
      if (legacy.isNotEmpty) {
        settings._writeProfiles([BridgeProfile(name: 'Default', url: legacy)]);
        settings._writeLastUsedProfile('Default');
        prefs.remove(_keyTunnelUrl);
      }
    }
    return settings;
  }

  /// The mode selected at the previous desktop launch, for preselection.
  AppMode? get lastMode {
    final value = _prefs.getString(keyLastMode);
    if (value == null) return null;
    return AppMode.values.byName(value);
  }

  set lastMode(AppMode? mode) {
    if (mode == null) {
      _prefs.remove(keyLastMode);
    } else {
      _prefs.setString(keyLastMode, mode.name);
    }
  }

  /// The app's theme (issue #49): Light, Dark, or System (follow the OS).
  /// Persisted like the other settings and restored at the next launch;
  /// until the user chooses, the app stays Light as it always has.
  ThemeMode get themeMode {
    final value = _prefs.getString(keyThemeMode) ?? 'light';
    return ThemeMode.values.byName(value);
  }

  set themeMode(ThemeMode mode) => _prefs.setString(keyThemeMode, mode.name);

  /// The UI locale (issue #784): English or French. Persisted like the
  /// theme and restored at the next launch; until the user chooses, the
  /// app stays English as it always has. An unknown stored value falls
  /// back to English (tolerant read, never a throw).
  AppLocale get locale => AppLocale.parse(_prefs.getString(keyLocale));

  set locale(AppLocale locale) => _prefs.setString(keyLocale, locale.code);

  /// The sessions sidebar's collapsed choice (issue #132): persisted like the
  /// other settings and restored at the next launch; until the user toggles
  /// it, the sidebar starts expanded as it always has.
  bool get sessionsSidebarCollapsed =>
      _prefs.getBool(_keySidebarCollapsed) ?? false;

  set sessionsSidebarCollapsed(bool collapsed) =>
      _prefs.setBool(_keySidebarCollapsed, collapsed);

  /// The tunnel URL the client mode connects to (spec: Settings): since
  /// issue #774, the last-used profile's url (`''` when none is marked).
  /// Kept as the single-URL view the app root reads at entry; a switch
  /// (issue #775) marks the tested profile last-used and re-enters
  /// client mode, so this view moves to the switched profile's base.
  String get tunnelUrl => lastUsedBridgeProfile?.url ?? '';

  set tunnelUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    final lastUsed = lastUsedBridgeProfile;
    if (lastUsed != null) {
      addBridgeProfile(lastUsed.copyWith(url: trimmed));
      return;
    }
    // No last-used profile yet: the legacy single URL becomes a `Default`
    // profile marked last-used.
    addBridgeProfile(BridgeProfile(name: 'Default', url: trimmed));
    markBridgeProfileAsLastUsed('Default');
  }

  // --- Bridge profiles (issue #774, client mode only) ---------------------
  //
  // The named profiles the client mode connects through, persisted as a
  // JSON list under `client.bridgeProfiles` (names are the identity,
  // trimmed, unique), plus the last-used marker under
  // `client.lastUsedProfile`. Server mode never reads them: it stays
  // loopback-only. Reads are tolerant — corrupt or malformed entries
  // degrade, never throw.

  /// The persisted named bridge profiles, in stored order. A corrupt or
  /// non-list value degrades to empty; malformed entries are skipped and
  /// duplicate names keep the first entry.
  List<BridgeProfile> get bridgeProfiles {
    final raw = _prefs.getString(keyBridgeProfiles);
    if (raw == null) return [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return [];
    }
    if (decoded is! List) return [];
    final seen = <String>{};
    final profiles = <BridgeProfile>[];
    for (final entry in decoded) {
      final profile = BridgeProfile.fromJson(entry);
      if (profile == null || !seen.add(profile.name)) continue;
      profiles.add(profile);
    }
    return profiles;
  }

  void _writeProfiles(List<BridgeProfile> profiles) {
    if (profiles.isEmpty) {
      _prefs.remove(keyBridgeProfiles);
    } else {
      _prefs.setString(
        keyBridgeProfiles,
        jsonEncode([for (final profile in profiles) profile.toJson()]),
      );
    }
  }

  void _writeLastUsedProfile(String? name) {
    if (name == null) {
      _prefs.remove(keyLastUsedProfile);
    } else {
      _prefs.setString(keyLastUsedProfile, name);
    }
  }

  /// The last-used profile, or `null` when no profile is marked or the
  /// marked one no longer exists.
  BridgeProfile? get lastUsedBridgeProfile {
    final name = _prefs.getString(keyLastUsedProfile);
    if (name == null) return null;
    for (final profile in bridgeProfiles) {
      if (profile.name == name) return profile;
    }
    return null;
  }

  /// Creates a profile, or updates the url of the existing profile with the
  /// same (trimmed) name. Blank names or urls are ignored. Creating a
  /// profile does not mark it last-used.
  void addBridgeProfile(BridgeProfile profile) {
    final trimmed = BridgeProfile(
      name: profile.name.trim(),
      url: profile.url.trim(),
    );
    if (trimmed.name.isEmpty || trimmed.url.isEmpty) return;
    final profiles = bridgeProfiles;
    final index = profiles.indexWhere((p) => p.name == trimmed.name);
    if (index >= 0) {
      profiles[index] = trimmed;
    } else {
      profiles.add(trimmed);
    }
    _writeProfiles(profiles);
  }

  /// Marks the named profile as last-used, so the next client entry
  /// remembers it. Unknown names are a no-op.
  void markBridgeProfileAsLastUsed(String name) {
    final trimmed = name.trim();
    if (!bridgeProfiles.any((p) => p.name == trimmed)) return;
    _writeLastUsedProfile(trimmed);
  }

  /// Renames a profile, keeping its url and moving the last-used marker
  /// when the renamed profile was last-used. Renaming a missing profile,
  /// to a blank name, or to a name another profile already has is a no-op.
  void renameBridgeProfile(String oldName, String newName) {
    final trimmedNew = newName.trim();
    final profiles = bridgeProfiles;
    final index = profiles.indexWhere((p) => p.name == oldName.trim());
    if (index < 0 || trimmedNew.isEmpty || trimmedNew == oldName.trim()) {
      return;
    }
    if (profiles.any((p) => p.name == trimmedNew)) return;
    profiles[index] = profiles[index].copyWith(name: trimmedNew);
    _writeProfiles(profiles);
    if (_prefs.getString(keyLastUsedProfile) == oldName.trim()) {
      _writeLastUsedProfile(trimmedNew);
    }
  }

  /// Deletes a profile. Deleting the last-used profile clears the marker.
  void deleteBridgeProfile(String name) {
    final trimmed = name.trim();
    final profiles = bridgeProfiles.where((p) => p.name != trimmed).toList();
    if (profiles.length == bridgeProfiles.length) return;
    _writeProfiles(profiles);
    if (_prefs.getString(keyLastUsedProfile) == trimmed) {
      _writeLastUsedProfile(null);
    }
  }

  // --- Pending (offline) prompts (issue #778) -----------------------------
  //
  // Prompts sent while the bridge is unreachable, persisted client-side as a
  // JSON list under `sessions.pendingPrompts` (per session, in queue order).
  // Reads are tolerant — corrupt or malformed entries degrade, never throw.
  // Replay on reconnection is #779; this store only persists, lists, and
  // cancels.

  /// Every persisted pending prompt, in stored (queue) order. A corrupt or
  /// non-list value degrades to empty; malformed entries are skipped.
  List<PendingPrompt> get pendingPrompts {
    final raw = _prefs.getString(keyPendingPrompts);
    if (raw == null) return [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return [];
    }
    if (decoded is! List) return [];
    final prompts = <PendingPrompt>[];
    for (final entry in decoded) {
      final prompt = PendingPrompt.fromJson(entry);
      if (prompt != null) prompts.add(prompt);
    }
    return prompts;
  }

  /// The persisted pending prompts for one session, in queue order.
  List<PendingPrompt> pendingPromptsFor(String sessionId) =>
      pendingPrompts.where((prompt) => prompt.sessionId == sessionId).toList();

  void _writePendingPrompts(List<PendingPrompt> prompts) {
    if (prompts.isEmpty) {
      _prefs.remove(keyPendingPrompts);
    } else {
      _prefs.setString(
        keyPendingPrompts,
        jsonEncode([for (final prompt in prompts) prompt.toJson()]),
      );
    }
  }

  /// Queues a prompt the bridge could not be reached for (issue #778).
  void enqueuePendingPrompt(PendingPrompt prompt) {
    _writePendingPrompts([...pendingPrompts, prompt]);
  }

  /// Cancels a pending prompt by id, before any replay. Returns whether a
  /// prompt was removed.
  bool cancelPendingPrompt(String id) {
    final prompts = pendingPrompts;
    final next = prompts.where((prompt) => prompt.id != id).toList();
    if (next.length == prompts.length) return false;
    _writePendingPrompts(next);
    return true;
  }

  /// Push toggle: permission requested.
  bool get notifyPermissionAsked =>
      _prefs.getBool(_keyNotifyPermission) ?? false;

  set notifyPermissionAsked(bool value) =>
      _prefs.setBool(_keyNotifyPermission, value);

  /// Push toggle: turn ended (success or error).
  bool get notifyTurnEnded => _prefs.getBool(_keyNotifyTurnEnded) ?? false;

  set notifyTurnEnded(bool value) => _prefs.setBool(_keyNotifyTurnEnded, value);

  /// Push toggle: docker container stopped or crashed.
  bool get notifyDockerContainer => _prefs.getBool(_keyNotifyDocker) ?? false;

  set notifyDockerContainer(bool value) =>
      _prefs.setBool(_keyNotifyDocker, value);

  /// Push toggle: an AFK run reached one of its two "look now" moments (its
  /// PR opened, or it failed terminally — spec #376, T5). Off by default,
  /// like the other push kinds, and **distinct from the AFK arming toggle**:
  /// an armed-but-silenced system is a legitimate state (you can arm the
  /// agent and still switch off its pings while you watch the Orbs tab).
  bool get notifyAfkRun => _prefs.getBool(_keyNotifyAfkRun) ?? false;

  set notifyAfkRun(bool value) => _prefs.setBool(_keyNotifyAfkRun, value);

  /// The quiet-hours schedule (issue #783): an explicit interval and
  /// timezone, sent to the bridge on device registration so its fan-out
  /// suppresses push per device. Disabled by default; a corrupt or
  /// malformed stored value degrades to [QuietHours.defaultQuietHours].
  QuietHours get quietHours {
    final raw = _prefs.getString(keyQuietHours);
    if (raw == null) return QuietHours.defaultQuietHours;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return QuietHours.defaultQuietHours;
    }
    return QuietHours.fromJson(decoded) ?? QuietHours.defaultQuietHours;
  }

  set quietHours(QuietHours value) =>
      _prefs.setString(keyQuietHours, jsonEncode(value.toJson()));

  /// The desktop session-sound toggle (issue #246): on by default, so a
  /// fresh install plays the sounds until the user turns them off. Desktop
  /// only — the app never plays the sounds on Android (FCM push covers
  /// those moments there), so the toggle is a no-op off desktop.
  bool get soundEvents => _prefs.getBool(_keySoundEvents) ?? true;

  set soundEvents(bool value) => _prefs.setBool(_keySoundEvents, value);

  // --- The AFK agent (spec #407, T1: per-repo arming) ----------------------
  //
  // The server-mode "AFK agent" section: the per-repo arming (the set of
  // armed `owner/repo` identities — arming itself arrives per-project in a
  // later ticket, the app persists the set here under `afk.armedRepos`), the
  // parallel-orbs cap (1–10, default 5), and the model (free text
  // `provider/model[#variant]`, empty = no pin = the service's default). All
  // persisted in this store under the `afk.` namespace and restored at
  // launch; the in-process bridge is handed them at startup and on change.
  // An empty armed set is the inert state.

  /// The AFK arming: the set of armed repo identities (`owner/repo`),
  /// persisted as a JSON list under `afk.armedRepos`. A fresh install is the
  /// empty set (inert — no polling, no feed, no admission); a corrupt or
  /// non-list value degrades to the empty set (tolerant read, never a throw).
  Set<String> get afkArmedRepos {
    final raw = _prefs.getString(_keyAfkArmedRepos);
    if (raw == null) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const {};
    }
    if (decoded is! List) return const {};
    return decoded.whereType<String>().toSet();
  }

  set afkArmedRepos(Set<String> value) {
    if (value.isEmpty) {
      _prefs.remove(_keyAfkArmedRepos);
    } else {
      _prefs.setString(_keyAfkArmedRepos, jsonEncode(value.toList()));
    }
  }

  /// The AFK parallel-orbs cap (1–10, default 5). Validated at the bounds; a
  /// stored value outside the range degrades to the default.
  int get afkParallelOrbs {
    final value =
        _prefs.getInt(_keyAfkParallelOrbs) ?? AfkSettings.defaultParallelOrbs;
    if (value < AfkSettings.minParallelOrbs ||
        value > AfkSettings.maxParallelOrbs) {
      return AfkSettings.defaultParallelOrbs;
    }
    return value;
  }

  set afkParallelOrbs(int value) => _prefs.setInt(_keyAfkParallelOrbs, value);

  /// The AFK model: free text `provider/model[#variant]`, empty = no pin =
  /// the service's default. A blank value is stored as empty.
  String get afkModel => _prefs.getString(_keyAfkModel) ?? '';

  set afkModel(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _prefs.remove(_keyAfkModel);
    } else {
      _prefs.setString(_keyAfkModel, trimmed);
    }
  }

  /// The AFK settings composed for the bridge (the value handed in-process at
  /// startup and on change): the per-repo arming, the cap, and the model.
  AfkSettings get afk => AfkSettings(
    armedRepos: afkArmedRepos,
    parallelOrbs: afkParallelOrbs,
    model: afkModel,
  );

  /// The mobile first-launch Tailscale explanation (issue #656, spec
  /// #652): dismissed once, in client mode, the explanation never shows
  /// again — the persistence is client-mode-scoped (a server entry does not
  /// consume it), so a first client entry on a host that previously ran in
  /// server mode still explains. Default `false` (the explanation shows
  /// until dismissed).
  bool get tailscaleExplainerDismissed =>
      _prefs.getBool(_keyTailscaleExplainerDismissed) ?? false;

  set tailscaleExplainerDismissed(bool value) =>
      _prefs.setBool(_keyTailscaleExplainerDismissed, value);

  /// The Firebase project's `google-services.json` (issue #24, pasted in
  /// Settings): the FCM token's setup step. `''` when not set yet.
  String get firebaseProjectJson => _prefs.getString(_keyFirebaseProject) ?? '';

  set firebaseProjectJson(String json) {
    if (json.trim().isEmpty) {
      _prefs.remove(_keyFirebaseProject);
    } else {
      _prefs.setString(_keyFirebaseProject, json);
    }
  }
}
