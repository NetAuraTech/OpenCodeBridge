/// The app's locale infrastructure (issue #784, spec #765): the EN/FR
/// choice persisted in Settings (like the theme), a localized string lookup,
/// and locale-aware date/time/number formatting. English is the fallback:
/// an unknown or missing stored value, and any key without a French entry,
/// answers in English — never blank.
///
/// Client-half only (ADR-0011): the bridge stays plain Dart and never
/// localizes. Presentation migration beyond the shell and main screens
/// belongs to #785–#787; this module is the seam they build on.
library;

import '../../docker/model/compose_project.dart';
import '../../docker/model/container.dart';
import '../../tunnel/model/tunnel_report.dart';

enum AppLocale {
  english('en', 'English'),
  french('fr', 'Français');

  const AppLocale(this.code, this.label);

  /// The stored code (`app.locale`).
  final String code;

  /// The choice's own name, shown in Settings in either locale.
  final String label;

  /// Parses a stored code; `null`, blank, or unknown values fall back to
  /// English (tolerant read, never a throw).
  static AppLocale parse(String? value) {
    for (final locale in AppLocale.values) {
      if (locale.code == value) return locale;
    }
    return AppLocale.english;
  }
}

/// The strings the shell and main screens render (issue #784). Later
/// tickets add their domains' keys here; a key with no French entry falls
/// back to English through [AppLocalizations.t].
enum AppStringKey {
  sessions,
  orbs,
  docker,
  settings,
  notifications,
  close,
  theme,
  light,
  dark,
  system,
  followOs,
  language,
  english,
  french,
  hostConnection,
  localBridge,
  tunnel,
  about,
  noBridgeConfigured,
  // Sessions domain (#785).
  noSearchMatches,
  noArchivedSessions,
  noSessionsYet,
  creating,
  newProject,
  active,
  archived,
  searchSessions,
  clearSearch,
  newSession,
  host,
  stopTurn,
  pinSession,
  unpinSession,
  moreActions,
  unarchive,
  archive,
  archiveHint,
  exportWorkspace,
  moveToOrb,
  deleteSession,
  delete,
  move,
  moveToOrbTitle,
  moveToOrbBody,
  orbName,
  orbNameExample,
  selectMode,
  selectedCount,
  batchPin,
  batchArchive,
  batchArchiveActiveTitle,
  batchArchiveActiveBody,
  batchDelete,
  batchDeleteTitle,
  batchDeleteBody,
  selectSession,
  deleteSessionTitle,
  deleteSessionBody,
  expandSidebar,
  collapseSidebar,
  couldNotLoadSessionList,
  couldNotLoadSessions,
  cannotReachBridge,
  couldNotListSessions,
  couldNotListDirectories,
  couldNotCreateSession,
  couldNotCreateSessionStatus,
  couldNotDeleteSession,
  couldNotDeleteSessionStatus,
  sessionMoved,
  couldNotMoveSession,
  couldNotMoveSessionDetail,
  workspaceExported,
  couldNotExportWorkspace,
  couldNotExportWorkspaceDetail,
  couldNotStopTurn,
  couldNotStopTurnStatus,
  couldNotStopTurnDetail,
  couldNotArchiveSession,
  couldNotArchiveSessionStatus,
  couldNotPinSession,
  couldNotPinSessionStatus,
  unreachable,
  // Orbs domain (#785).
  newOrb,
  rebuilding,
  rebuildImage,
  cleanOrphanImages,
  cleaningOrphanImages,
  noOrbsYet,
  couldNotLoadOrbList,
  couldNotListOrbs,
  update,
  deleting,
  forceDelete,
  freshState,
  starting,
  waking,
  wake,
  stopping,
  stop,
  cleanup,
  couldNotOpenPr,
  stopOrbTitle,
  stopOrbBody,
  freshStateTitle,
  freshStateBody,
  forceDeleteTitle,
  forceDeleteBody,
  cleanUpTitle,
  cleanUpBody,
  orbUp,
  preparingBoot,
  project,
  noProjects,
  orbNameRequired,
  orbNameTooLong,
  createAndBoot,
  couldNotLoadProjects,
  orbStateRunning,
  orbStateStopped,
  orbStatePreparing,
  orbStateCleanupPending,
  orbStateBroken,
  orbStateOrphaned,
  stagePrefix,
  workspaceVolumeMissing,
  stateDirectoryMissing,
  agentCannotRun,
  volumesWithoutContainer,
  ghAuthFailed,
  pushFailing,
  orbStopped,
  orbWoken,
  orbStartedFresh,
  orbUpdated,
  orbDeleted,
  orphanCleanedUp,
  imageRebuildFinished,
  imageRebuilt,
  couldNotStopOrb,
  couldNotStopOrbDetail,
  couldNotWakeOrb,
  couldNotWakeOrbDetail,
  couldNotFreshState,
  couldNotFreshStateDetail,
  couldNotCreateOrbSession,
  couldNotCreateOrbSessionDetail,
  couldNotUpdateOrb,
  couldNotUpdateOrbDetail,
  couldNotDeleteOrb,
  couldNotDeleteOrbDetail,
  couldNotCleanUpOrphan,
  couldNotRebuildImage,
  orphanImageCleanupTitle,
  orphanImageCleanupBody,
  noOrphanImages,
  orphanImagesDeleted,
  orphanCleanupNothing,
  couldNotListOrphanImages,
  couldNotListOrphanImagesDetail,
  couldNotCleanOrphanImages,
  couldNotCleanOrphanImagesDetail,
  couldNotLoadOrbSessions,
  noSessionsOnOrb,
  // Image presets section (spec #846, issue #865).
  imagePresets,
  noImagePresets,
  couldNotLoadImagePresets,
  presetToolchains,
  presetServices,
  presetPackages,
  presetSources,
  // The apt lists' repeated rows (issue #902): the Add button below the
  // rows, and the remove button's tooltip.
  presetRowsAdd,
  presetRowsRemove,
  presetNoPicks,
  // The catalogue chip an entry the app cannot install yet carries
  // (issue #907, narrowed by #910): no install recipe carries it.
  presetChipUnsatisfiable,
  // Image preset CRUD (spec #846, issue #866).
  newImagePreset,
  editPreset,
  deletePreset,
  editPresetTitle,
  presetDeleteTitle,
  presetDeleteBody,
  presetDeleteReferencedBody,
  presetCreated,
  presetEdited,
  presetDeleted,
  couldNotCreatePreset,
  couldNotEditPreset,
  couldNotDeletePreset,
  presetUsedBy,
  presetName,
  presetNameRequired,
  presetSaving,
  // The eager build's status (issue #935): the per-preset loader / the
  // failure badge (the reason on tap).
  presetImageBuilding,
  presetImageBuildFailed,
  presetImageBuildFailedReason,
  // Project image defaults section (spec #846, issues #872 and #931): the
  // section's identity — every project with its image default.
  projectImageDefaults,
  couldNotLoadImageDefaults,
  // The invitation's action opening the preset wizard (spec #846, issue #892).
  invitationOpenWizard,
  // The configured card's current-default label (issue #931): the preset
  // name the project's image default references (GLOSSARY: Image default).
  currentImageDefault,
  // Image preset tutorial carried by the invitation (spec #846, issue #873).
  imageDefaultInvitationParagraph,
  whatIsImagePreset,
  tutorialCatalogueTitle,
  tutorialCatalogueBody,
  tutorialBaseTitle,
  tutorialBaseBody,
  tutorialPresetImageTitle,
  tutorialPresetImageBody,
  tutorialImageDefaultTitle,
  tutorialImageDefaultBody,
  tutorialLegacyTitle,
  tutorialLegacyBody,
  // Image provenance on the orb card (spec #846, issue #875).
  legacyImage,
  // Preset wizard (spec #846, issue #868).
  presetWizard,
  presetWizardSource,
  presetWizardComposition,
  presetWizardPreview,
  presetSourceCreateNew,
  // Preset wizard COMPOSITION (spec #846, issue #869).
  presetNameInvalidSlug,
  presetNameReservedPrefix,
  presetNameTooLong,
  // Preset wizard PREVIEW (spec #846, issue #870).
  presetCoherenceAlert,
  // Preset wizard CONFIRM + bind-as-default (spec #846, issue #871).
  presetWizardConfirmCreate,
  presetWizardConfirmBind,
  presetWizardChange,
  presetBound,
  couldNotSetImageDefault,
  // Create-orb gate (spec #846, issue #874).
  createOrbGateHint,
  // New project dialog (#785).
  back,
  newFolder,
  folderName,
  create,
  retry,
  noDrives,
  noSubdirectories,
  createHere,
  couldNotCreateFolder,
  couldNotCreateFolderStatus,
  folderExists,
  couldNotCreateProject,
  couldNotCreateProjectStatus,
  // Structured view (#785).
  findInLoaded,
  previousMatch,
  nextMatch,
  closeFind,
  noMatches,
  promptHint,
  copyMessage,
  assistant,
  assistantWorking,
  you,
  pendingNotDelivered,
  permissionRequested,
  once,
  always,
  reject,
  question,
  dismiss,
  submit,
  next,
  recap,
  orTypeAnswer,
  turnFailed,
  turnStopped,
  retryDue,
  noMessagesYet,
  goToEnd,
  pickSearch,
  noMatch,
  prefill,
  decode,
  couldNotLoadSession,
  couldNotLoadSessionStatus,
  couldNotSendMessage,
  couldNotSendMessageStatus,
  promptQueued,
  imageOverLimit,
  modeSet,
  couldNotSwitchMode,
  couldNotSwitchModeDetail,
  noModelSet,
  noVariants,
  variantSetNone,
  variantSet,
  couldNotCycleVariant,
  couldNotCycleVariantDetail,
  couldNotReplyPermission,
  couldNotReplyPermissionStatus,
  couldNotSubmitAnswer,
  couldNotSubmitAnswerStatus,
  couldNotDismissQuestion,
  couldNotDismissQuestionStatus,
  turns,
  turn,
  contextLabel,
  tokenIn,
  tokenOut,
  tokenReasoning,
  tokenCacheRead,
  tokenCacheWrite,
  prefillSpeed,
  decodeEstimated,
  cancel,
  done,
  updating,
  start,
  creationFailed,
  waitingBoot,
  orbSessionsTitle,
  couldNotListDirectoriesGeneric,
  copiedMessage,
  compacting,
  compactedContext,
  copySummary,
  costLabel,
  hostLabel,
  orbLabel,
  noMatchingCommand,
  noMatchingMention,
  sentCommand,
  couldNotRunCommand,
  couldNotRunCommandDetail,
  modelSet,
  agentSet,
  switchModel,
  switchAgent,
  switchVariant,
  activateSkill,
  skillActivated,
  sideAnswer,
  reloadedConfig,
  notAvailable,
  noConnectable,
  connectIntegration,
  connectTitle,
  noAssistantToCopy,
  copiedLastAssistant,
  commandsTitle,
  themeNotAvailable,
  themeSet,
  debugTitle,
  serviceLabel,
  nothingRunning,
  stopRequested,
  couldNotLoad,
  couldNotLoadDetail,
  unavailable,
  currentSuffix,
  customBadge,
  questionNumber,
  settled,
  dead,
  tokensInOutReasoning,
  attempt,
  attemptsPlural,
  forkedSession,
  renamedSession,
  workingDirectory,
  switchTheme,
  statusLabel,
  // Docker domain (#786).
  dockerNoContainers,
  dockerCouldNotLoadList,
  dockerCouldNotListContainers,
  dockerCouldNotListCompose,
  dockerCouldNotLoadCompose,
  dockerLoadingCompose,
  dockerNoComposeProjects,
  dockerSectionContainers,
  dockerSectionCompose,
  dockerStateCreated,
  dockerStateRunning,
  dockerStatePaused,
  dockerStateRestarting,
  dockerStateExited,
  dockerStateRemoving,
  dockerStateDead,
  dockerActionStart,
  dockerActionStop,
  dockerActionRestart,
  dockerActionVerbStart,
  dockerActionVerbStop,
  dockerActionVerbRestart,
  dockerNotRunning,
  dockerMetrics,
  dockerLoadMetrics,
  dockerRefreshMetrics,
  dockerCpu,
  dockerMemory,
  dockerNetwork,
  dockerInspect,
  dockerLoadInspect,
  dockerRefreshInspect,
  dockerPorts,
  dockerVolumes,
  dockerNetworks,
  dockerEnvironment,
  dockerCommand,
  dockerLogs,
  dockerShowPassword,
  dockerHidePassword,
  dockerUnknown,
  dockerNone,
  dockerCouldNotLoadMetrics,
  dockerCouldNotLoadMetricsStatus,
  dockerCouldNotLoadInspect,
  dockerCouldNotLoadInspectStatus,
  dockerCouldNotAction,
  dockerCouldNotActionStatus,
  composeStartAll,
  composeStopAll,
  composeDownAll,
  composePullAll,
  composeVolumesNetworks,
  composeRefreshVolumesNetworks,
  composeMore,
  composeUpCount,
  composeDownTitleProject,
  composeDownTitleService,
  composeDownBodyProject,
  composeDownBodyService,
  composePruneTitle,
  composePruneBody,
  composeCouldNotLoadResources,
  composeCouldNotLoadResourcesStatus,
  composeCouldNotAction,
  composeCouldNotActionStatus,
  composeActionVerbUp,
  composeActionVerbStop,
  composeActionVerbDown,
  composeActionVerbRecreate,
  composeActionVerbPull,
  composeActionVerbPrune,
  dockerFilterLogs,
  dockerNoLogOutput,
  dockerLogsUnavailable,
  dockerLogsUnavailableStatus,
  // Tunnel domain (#786).
  tunnelNoBridge,
  tunnelLoading,
  tunnelCouldNotLoad,
  tunnelCouldNotReport,
  tunnelCouldNotRecheck,
  tunnelCouldNotRecheckStatus,
  tunnelCouldNotDaemon,
  tunnelCouldNotDaemonStatus,
  tunnelNotConfigured,
  tunnelStatusUp,
  tunnelStatusNotInstalled,
  tunnelStatusInstalledNotRunning,
  tunnelStatusRunningNotConnected,
  tunnelStatusDown,
  tunnelHintConnected,
  tunnelStatusLine,
  tunnelHintNotInstalled,
  tunnelHintInstalledNotRunning,
  tunnelHintRunningNotConnected,
  tunnelMagicDns,
  tunnelTailnetIp,
  tunnelServe,
  tunnelBridgeVersion,
  tunnelRemoteAccess,
  tunnelServeInactive,
  tunnelCheckNow,
  tunnelStart,
  tunnelStop,
  tunnelReconfigure,
  tunnelStopTitle,
  tunnelStopBody,
  tunnelDiagnosticCliMissing,
  tunnelDiagnosticMalformed,
  tunnelDiagnosticNonzero,
  tunnelDiagnosticTimedOut,
  setupCannotReachBridge,
  setupInstallFailed,
  setupSignInFailed,
  setupGenericFailure,
  setupDidNotSettle,
  setupRemoteAccessLive,
  setupOpenOnPhone,
  setupTailnetConfigured,
  setupInstallTitle,
  setupInstallBody,
  setupLater,
  setupInstall,
  setupSettingUpTitle,
  setupSettingUpBody,
  // Settings domain (#787).
  save,
  tailscaleExplainerTitle,
  tailscaleExplainerBody,
  tailscaleExplainerGotIt,
  profileRenameTitle,
  profileNameLabel,
  profileDeleteTitle,
  profileDeleteBody,
  profileSwitchFailed,
  profileNameFieldLabel,
  profileUrlFieldLabel,
  profileUrlHelper,
  profileAdd,
  profileNone,
  profileLastUsed,
  profileSwitchTooltip,
  profileMarkLastUsed,
  profileRename,
  profileDelete,
  profileSwitchAction,
  profileHistoryAction,
  profileEditAction,
  // Notify domain (#787).
  notifyPermissionAsked,
  notifyTurnEnded,
  notifyDockerContainer,
  quietHoursEnabled,
  quietHoursTitle,
  pushSetupTitle,
  quietHoursFrom,
  quietHoursTo,
  quietHoursTimezone,
  soundEvents,
  firebaseNotConfigured,
  firebaseInvalid,
  firebaseConfigured,
  firebaseInvalidProblem,
  firebaseHelper,
  serviceAccountNotConfigured,
  serviceAccountConfigured,
  serviceAccountEmptyProblem,
  serviceAccountInvalidProblem,
  serviceAccountWriteProblem,
  serviceAccountHelper,
  // Shell / root surfaces (#788).
  modeChoiceHeading,
  modeChoiceSubtitle,
  modeServer,
  modeClient,
  modeServerSubtitle,
  modeClientSubtitle,
  modeStart,
  bridgeDownStopped,
  bridgeDownRelaunchFailed,
  bridgeDownRestartExhausted,
  bridgeRespawning,
  bridgeRestarted,
  relaunchBridge,
  connectionConnected,
  connectionDisconnected,
  connectionConnecting,
  clipboardWindowsUnsupported,
  clipboardNeedsWlPaste,
  clipboardNeedsXclip,
  helpAlso,
  tailscaleInstallReason,
  // Settings tabs and language-switch prompt (issue #804).
  settingsGeneral,
  settingsConnection,
  settingsNotifications,
  languageSwitchTitle,
  languageSwitchBody,
  languageSwitchRelaunch,
  languageSwitchContinue,
}

const Map<AppStringKey, String> _english = {
  AppStringKey.sessions: 'Sessions',
  AppStringKey.orbs: 'Orbs',
  AppStringKey.docker: 'Docker',
  AppStringKey.settings: 'Settings',
  AppStringKey.notifications: 'Notifications',
  AppStringKey.close: 'Close',
  AppStringKey.theme: 'Theme',
  AppStringKey.light: 'Light',
  AppStringKey.dark: 'Dark',
  AppStringKey.system: 'System',
  AppStringKey.followOs: 'Follow the OS',
  AppStringKey.language: 'Language',
  AppStringKey.english: 'English',
  AppStringKey.french: 'French',
  AppStringKey.hostConnection: 'Host connection',
  AppStringKey.localBridge: 'Local bridge',
  AppStringKey.tunnel: 'Tunnel',
  AppStringKey.about: 'About',
  AppStringKey.noBridgeConfigured:
      'No bridge configured. Set the tunnel URL in Settings.',
  AppStringKey.noSearchMatches: 'No sessions match your search.',
  AppStringKey.noArchivedSessions: 'No archived sessions yet.',
  AppStringKey.noSessionsYet: 'No sessions yet.',
  AppStringKey.creating: 'Creating…',
  AppStringKey.newProject: 'New project',
  AppStringKey.active: 'Active',
  AppStringKey.archived: 'Archived',
  AppStringKey.searchSessions: 'Search sessions',
  AppStringKey.clearSearch: 'Clear search',
  AppStringKey.newSession: 'New session',
  AppStringKey.host: 'host',
  AppStringKey.stopTurn: 'Stop the turn',
  AppStringKey.pinSession: 'Pin session',
  AppStringKey.unpinSession: 'Unpin session',
  AppStringKey.moreActions: 'More actions',
  AppStringKey.unarchive: 'Unarchive',
  AppStringKey.archive: 'Archive',
  AppStringKey.archiveHint:
      'Hides it from the list; you can unarchive it later.',
  AppStringKey.exportWorkspace: 'Export workspace…',
  AppStringKey.moveToOrb: 'Move to orb…',
  AppStringKey.deleteSession: 'Delete session…',
  AppStringKey.delete: 'Delete',
  AppStringKey.move: 'Move',
  AppStringKey.moveToOrbTitle: 'Move to an orb?',
  AppStringKey.moveToOrbBody: '"{title}" will be moved onto the orb named below. The orb is created with a full boot when absent, and the move runs to completion before the list refreshes.',
  AppStringKey.orbName: 'Orb name',
  AppStringKey.orbNameExample: 'e.g. dev',
  AppStringKey.selectMode: 'Select',
  AppStringKey.selectedCount: '{count} selected',
  AppStringKey.batchPin: 'Pin selected',
  AppStringKey.batchArchive: 'Archive selected',
  AppStringKey.batchArchiveActiveTitle: 'Archive active sessions?',
  AppStringKey.batchArchiveActiveBody: '{count} active session(s) among the selected {total}. Archiving hides them from the list while their turns keep running.',
  AppStringKey.batchDelete: 'Delete selected',
  AppStringKey.batchDeleteTitle: 'Delete {count} sessions?',
  AppStringKey.batchDeleteBody: '{count} selected session(s) will be deleted from the opencode service. This cannot be undone.',
  AppStringKey.selectSession: 'Select a session to view its details.',
  AppStringKey.deleteSessionTitle: 'Delete this session?',
  AppStringKey.deleteSessionBody: '"{title}" will be deleted from the opencode service. This cannot be undone.',
  AppStringKey.expandSidebar: 'Expand sidebar',
  AppStringKey.collapseSidebar: 'Collapse sidebar',
  AppStringKey.couldNotLoadSessionList: 'Could not load the session list.',
  AppStringKey.couldNotLoadSessions: 'Could not load the sessions.',
  AppStringKey.cannotReachBridge: 'Cannot reach the bridge.',
  AppStringKey.couldNotListSessions:
      'The bridge could not list sessions (status {status}).',
  AppStringKey.couldNotListDirectories:
      'The bridge could not list directories (status {status}).',
  AppStringKey.couldNotCreateSession: 'Could not create the session.',
  AppStringKey.couldNotCreateSessionStatus:
      'Could not create the session (status {status}).',
  AppStringKey.couldNotDeleteSession: 'Could not delete the session.',
  AppStringKey.couldNotDeleteSessionStatus:
      'Could not delete the session (status {status}).',
  AppStringKey.sessionMoved: 'Session moved to the orb "{name}".',
  AppStringKey.couldNotMoveSession: 'Could not move the session.',
  AppStringKey.couldNotMoveSessionDetail:
      'Could not move the session: {detail}',
  AppStringKey.workspaceExported: 'Workspace exported to {path}.',
  AppStringKey.couldNotExportWorkspace: 'Could not export the workspace.',
  AppStringKey.couldNotExportWorkspaceDetail:
      'Could not export the workspace: {detail}',
  AppStringKey.couldNotStopTurn: 'Could not stop the turn.',
  AppStringKey.couldNotStopTurnStatus:
      'Could not stop the turn (status {status}).',
  AppStringKey.couldNotStopTurnDetail: 'Could not stop the turn ({detail}).',
  AppStringKey.couldNotArchiveSession: 'Could not {action} the session.',
  AppStringKey.couldNotArchiveSessionStatus:
      'Could not {action} the session (status {status}).',
  AppStringKey.couldNotPinSession: 'Could not {action} the session.',
  AppStringKey.couldNotPinSessionStatus:
      'Could not {action} the session (status {status}).',
  AppStringKey.unreachable: 'unreachable',
  AppStringKey.newOrb: 'New orb',
  AppStringKey.rebuilding: 'Rebuilding…',
  AppStringKey.rebuildImage: 'Rebuild images',
  AppStringKey.cleanOrphanImages: 'Clean orphan images',
  AppStringKey.cleaningOrphanImages: 'Cleaning…',
  AppStringKey.noOrbsYet: 'No orbs yet.',
  AppStringKey.imagePresets: 'Image presets',
  AppStringKey.noImagePresets: 'No image presets yet.',
  AppStringKey.couldNotLoadImagePresets: 'Could not load the image presets.',
  AppStringKey.presetToolchains: 'Toolchains',
  AppStringKey.presetServices: 'Services',
  AppStringKey.presetPackages: 'Packages',
  AppStringKey.presetSources: 'Sources',
  AppStringKey.presetRowsAdd: '+ Add',
  AppStringKey.presetRowsRemove: 'Remove',
  AppStringKey.presetNoPicks: '(no picks)',
  AppStringKey.presetChipUnsatisfiable:
      'The app cannot install this entry yet — no install recipe carries it.',
  AppStringKey.newImagePreset: 'New image preset',
  AppStringKey.editPreset: 'Edit',
  AppStringKey.deletePreset: 'Delete',
  AppStringKey.editPresetTitle: 'Edit image preset',
  AppStringKey.presetDeleteTitle: 'Delete this preset?',
  AppStringKey.presetDeleteBody:
      'This removes the image preset "{name}". This cannot be undone.',
  AppStringKey.presetDeleteReferencedBody:
      'This removes the image preset "{name}", still referenced as the '
      'image default by: {refs}. This cannot be undone.',
  AppStringKey.presetCreated: 'Image preset "{name}" created.',
  AppStringKey.presetEdited: 'Image preset "{name}" edited.',
  AppStringKey.presetDeleted: 'Image preset "{name}" deleted.',
  AppStringKey.couldNotCreatePreset:
      'Could not create the image preset: {detail}',
  AppStringKey.couldNotEditPreset: 'Could not edit the image preset: {detail}',
  AppStringKey.couldNotDeletePreset:
      'Could not delete the image preset: {detail}',
  AppStringKey.presetUsedBy: 'Used by',
  AppStringKey.presetName: 'Preset name',
  AppStringKey.presetNameRequired: 'Give the preset a name.',
  AppStringKey.presetSaving: 'Saving…',
  AppStringKey.presetImageBuilding: 'Image build in progress…',
  AppStringKey.presetImageBuildFailed: 'Image build failed',
  AppStringKey.presetImageBuildFailedReason: 'Image build failed: {reason}',
  AppStringKey.projectImageDefaults: 'Project image defaults',
  AppStringKey.couldNotLoadImageDefaults: 'Could not load the image defaults.',
  AppStringKey.invitationOpenWizard: 'Open the preset wizard',
  AppStringKey.currentImageDefault: 'Image default: {preset}',
  AppStringKey.imageDefaultInvitationParagraph:
      'These projects have no image default — the image preset a project '
      'uses when a spawn names none. The invitation stays until a default '
      'is set; configuring one completes the migration. The tutorial '
      'explains the model before you configure one.',
  AppStringKey.whatIsImagePreset: 'What is an image preset?',
  AppStringKey.tutorialCatalogueTitle: 'Catalogue picks',
  AppStringKey.tutorialCatalogueBody:
      'The Catalogue is the app\'s list of installable image entries: '
      'toolchains and services, each pinned to an explicit version by the '
      'app. An image preset is a named, reusable definition of what an '
      'orb\'s image installs — it picks Catalogue entries (toolchains and '
      'services) plus extra apt packages and sources of your own.',
  AppStringKey.tutorialBaseTitle: 'The mechanism base',
  AppStringKey.tutorialBaseBody:
      'Every orb image builds on one shared mechanism base — '
      'orb:base-<hash> — the mandatory set every orb carries: git, gh, '
      'the opencode CLI, ssh, the boot entrypoint. It builds once, and '
      'every preset image builds on it.',
  AppStringKey.tutorialPresetImageTitle: 'The preset image',
  AppStringKey.tutorialPresetImageBody:
      'A preset\'s image — orb:<slug>-<hash> — builds FROM the mechanism '
      'base plus the preset\'s Catalogue layers. Every orb image is built '
      'from exactly one preset; no implicit all-in-one image exists.',
  AppStringKey.tutorialImageDefaultTitle: 'The image default',
  AppStringKey.tutorialImageDefaultBody:
      'A project references one preset as its image default: the image its '
      'spawns use when they name none. A project without one shows this '
      'invitation; an agent spawn that names none is refused with the list '
      'of available presets.',
  AppStringKey.tutorialLegacyTitle: 'Legacy or preset',
  AppStringKey.tutorialLegacyBody:
      'Existing orbs keep their legacy all-in-one image — the app never '
      'builds it again. Updating one migrates it onto the project\'s '
      'default preset image (built if missing, the container recreated, '
      'the image stamped on the orb); without a default, the update '
      'recreates it unchanged. The orb card names the provenance — legacy '
      'image or the preset\'s name — which is why legacy orbs update '
      'differently.',
  AppStringKey.legacyImage: 'legacy image',
  AppStringKey.presetWizard: 'Image preset wizard',
  AppStringKey.presetWizardSource: 'Source',
  AppStringKey.presetWizardComposition: 'Composition',
  AppStringKey.presetWizardPreview: 'Preview',
  AppStringKey.presetSourceCreateNew: 'Create a new one',
  AppStringKey.presetNameInvalidSlug:
      'The preset name must be a lowercase slug: a letter or digit first, '
      'then letters, digits or hyphens.',
  AppStringKey.presetNameReservedPrefix:
      'The "base" prefix is reserved for the base tag.',
  AppStringKey.presetNameTooLong: 'The preset name is too long.',
  AppStringKey.presetCoherenceAlert:
      'The project’s .env declares {services}, but this composition does '
      'not carry them — the orb would fail at boot. Pick them in the '
      'composition, or drop the declarations from the .env.',
  AppStringKey.presetWizardConfirmCreate:
      'Create the preset and set as default',
  AppStringKey.presetWizardConfirmBind: 'Set as default',
  AppStringKey.presetWizardChange: 'Change',
  AppStringKey.presetBound:
      'Image preset "{name}" is now the project\'s image default.',
  AppStringKey.couldNotSetImageDefault:
      'Could not set the image default: {detail}',
  AppStringKey.createOrbGateHint:
      'This project has no image default — creating its orb opens the '
      'image preset wizard first; you come right back here to finish '
      'creating.',
  AppStringKey.couldNotLoadOrbList: 'Could not load the orb list.',
  AppStringKey.couldNotListOrbs:
      'The bridge could not list orbs (status {status}).',
  AppStringKey.update: 'Update',
  AppStringKey.deleting: 'Deleting…',
  AppStringKey.forceDelete: 'Force delete',
  AppStringKey.freshState: 'Fresh state',
  AppStringKey.starting: 'Starting…',
  AppStringKey.waking: 'Waking…',
  AppStringKey.wake: 'Wake',
  AppStringKey.stopping: 'Stopping…',
  AppStringKey.stop: 'Stop',
  AppStringKey.cleanup: 'Clean up',
  AppStringKey.couldNotOpenPr: 'Could not open the pull request.',
  AppStringKey.stopOrbTitle: 'Stop this orb?',
  AppStringKey.stopOrbBody: '"{name}" will be stopped: its sessions are moved to the host as plain sessions first, and the container is stopped last. The workspace and branch are untouched.',
  AppStringKey.freshStateTitle: 'Start with fresh state?',
  AppStringKey.freshStateBody: '"{name}" starts over with a fresh opencode state. Its workspace is kept — uncommitted work included — but its in-orb sessions are lost.',
  AppStringKey.forceDeleteTitle: 'Force delete this orb?',
  AppStringKey.forceDeleteBody: '"{name}" carries work that the guard will not delete on its own — uncommitted changes, unpushed commits, or a workspace that cannot be verified. Force delete removes the container, the workspace and data volumes, and the state directory: everything in the orb is discarded. This cannot be undone.',
  AppStringKey.cleanUpTitle: 'Clean up the orphan?',
  AppStringKey.cleanUpBody: 'This removes the orphaned volumes and state directory of "{name}". The orb has no container; this cannot be undone.',
  AppStringKey.orbUp: '{name} is up',
  AppStringKey.preparingBoot:
      'Preparing — you can close this sheet, the boot continues.',
  AppStringKey.project: 'Project',
  AppStringKey.noProjects: 'No projects available on the bridge.',
  AppStringKey.orbNameRequired: 'Give the orb a name.',
  AppStringKey.orbNameTooLong: 'Keep the name under 40 characters.',
  AppStringKey.createAndBoot: 'Create & boot',
  AppStringKey.couldNotLoadProjects: 'Could not load the projects.',
  AppStringKey.orbStateRunning: 'running',
  AppStringKey.orbStateStopped: 'stopped',
  AppStringKey.orbStatePreparing: 'preparing',
  AppStringKey.orbStateCleanupPending: 'cleanup pending',
  AppStringKey.orbStateBroken: 'broken',
  AppStringKey.orbStateOrphaned: 'orphaned',
  AppStringKey.stagePrefix: 'stage: {detail}',
  AppStringKey.workspaceVolumeMissing: 'workspace volume missing',
  AppStringKey.stateDirectoryMissing: 'state directory missing',
  AppStringKey.agentCannotRun: 'the agent cannot run a command',
  AppStringKey.volumesWithoutContainer: 'volumes without a container',
  AppStringKey.ghAuthFailed: 'gh authentication failed: {detail}',
  AppStringKey.pushFailing: 'push to the remote is failing',
  AppStringKey.orbStopped: 'Orb stopped.',
  AppStringKey.orbWoken: 'Orb woken.',
  AppStringKey.orbStartedFresh: 'Orb started with fresh state.',
  AppStringKey.orbUpdated: 'Orb updated.',
  AppStringKey.orbDeleted: 'Orb deleted.',
  AppStringKey.orphanCleanedUp: 'Orphan cleaned up.',
  AppStringKey.imageRebuildFinished: 'Image rebuilds finished.',
  AppStringKey.imageRebuilt: 'Images rebuilt: {tag}',
  AppStringKey.couldNotStopOrb: 'Could not stop the orb.',
  AppStringKey.couldNotStopOrbDetail: 'Could not stop the orb: {detail}',
  AppStringKey.couldNotWakeOrb: 'Could not wake the orb.',
  AppStringKey.couldNotWakeOrbDetail: 'Could not wake the orb: {detail}',
  AppStringKey.couldNotFreshState: 'Could not start with fresh state.',
  AppStringKey.couldNotFreshStateDetail:
      'Could not start with fresh state: {detail}',
  AppStringKey.couldNotCreateOrbSession: 'Could not create the session.',
  AppStringKey.couldNotCreateOrbSessionDetail:
      'Could not create the session: {detail}',
  AppStringKey.couldNotUpdateOrb: 'Could not update the orb.',
  AppStringKey.couldNotUpdateOrbDetail: 'Could not update the orb: {detail}',
  AppStringKey.couldNotDeleteOrb: 'Could not delete the orb.',
  AppStringKey.couldNotDeleteOrbDetail: 'Could not delete the orb: {detail}',
  AppStringKey.couldNotCleanUpOrphan: 'Could not clean up the orphan.',
  AppStringKey.couldNotRebuildImage: 'Could not rebuild the images.',
  AppStringKey.orphanImageCleanupTitle: 'Delete orphaned images?',
  AppStringKey.orphanImageCleanupBody:
      'Delete {count} orphaned images ({size})? The listed images match no '
      'orb record, no preset, and no current base tag — this cannot be '
      'undone.',
  AppStringKey.noOrphanImages: 'No orphaned images.',
  AppStringKey.orphanImagesDeleted: 'Orphaned images deleted: {tags}',
  AppStringKey.orphanCleanupNothing:
      'Nothing deleted — no orphaned images remain.',
  AppStringKey.couldNotListOrphanImages: 'Could not list the orphaned images.',
  AppStringKey.couldNotListOrphanImagesDetail:
      'Could not list the orphaned images: {detail}',
  AppStringKey.couldNotCleanOrphanImages:
      'Could not delete the orphaned images.',
  AppStringKey.couldNotCleanOrphanImagesDetail:
      'Could not delete the orphaned images: {detail}',
  AppStringKey.couldNotLoadOrbSessions:
      'Could not load the sessions (status {status}).',
  AppStringKey.noSessionsOnOrb: 'No sessions on this orb.',
  AppStringKey.back: 'Back',
  AppStringKey.newFolder: 'New folder',
  AppStringKey.folderName: 'Folder name',
  AppStringKey.create: 'Create',
  AppStringKey.retry: 'Retry',
  AppStringKey.noDrives: 'No drives found.',
  AppStringKey.noSubdirectories: 'No subdirectories.',
  AppStringKey.createHere: 'Create here',
  AppStringKey.couldNotCreateFolder: 'Could not create the folder.',
  AppStringKey.couldNotCreateFolderStatus:
      'Could not create the folder (status {status}).',
  AppStringKey.folderExists: 'A folder named "{name}" already exists there.',
  AppStringKey.couldNotCreateProject: 'Could not create the project.',
  AppStringKey.couldNotCreateProjectStatus:
      'Could not create the project (status {status}).',
  AppStringKey.findInLoaded: 'Find in loaded messages',
  AppStringKey.previousMatch: 'Previous match',
  AppStringKey.nextMatch: 'Next match',
  AppStringKey.closeFind: 'Close find',
  AppStringKey.noMatches: 'No matches',
  AppStringKey.promptHint: 'Send a message… ( / for commands )',
  AppStringKey.copyMessage: 'Copy the message',
  AppStringKey.assistant: 'Assistant',
  AppStringKey.assistantWorking: 'Assistant · working…',
  AppStringKey.you: 'You',
  AppStringKey.pendingNotDelivered: 'Pending — not delivered yet',
  AppStringKey.permissionRequested: 'Permission requested: {action}',
  AppStringKey.once: 'Once',
  AppStringKey.always: 'Always',
  AppStringKey.reject: 'Reject',
  AppStringKey.question: 'Question',
  AppStringKey.dismiss: 'Dismiss',
  AppStringKey.submit: 'Submit',
  AppStringKey.next: 'Next',
  AppStringKey.recap: 'Recap',
  AppStringKey.orTypeAnswer: 'Or type an answer…',
  AppStringKey.turnFailed: 'Turn failed',
  AppStringKey.turnStopped: 'Turn stopped',
  AppStringKey.retryDue: 'Retry due · attempt {attempt}',
  AppStringKey.noMessagesYet: 'No messages yet.',
  AppStringKey.goToEnd: 'Go to the end',
  AppStringKey.pickSearch: 'Search...',
  AppStringKey.noMatch: 'No match.',
  AppStringKey.prefill: 'prefill…',
  AppStringKey.decode: 'decode {value} tok/s',
  AppStringKey.couldNotLoadSession: 'Could not load the session.',
  AppStringKey.couldNotLoadSessionStatus:
      'The bridge could not load the session (status {status}).',
  AppStringKey.couldNotSendMessage: 'Could not send the message.',
  AppStringKey.couldNotSendMessageStatus:
      'Could not send the message (status {status}).',
  AppStringKey.promptQueued: 'Bridge unreachable — prompt queued.',
  AppStringKey.imageOverLimit: 'The clipboard image is over the 20 MiB limit.',
  AppStringKey.modeSet: 'Mode: {mode}.',
  AppStringKey.couldNotSwitchMode: 'Could not switch the mode.',
  AppStringKey.couldNotSwitchModeDetail:
      'Could not switch the mode ({detail}).',
  AppStringKey.noModelSet: 'No model set for the session.',
  AppStringKey.noVariants: 'No variants available.',
  AppStringKey.variantSetNone: 'Variant set to none.',
  AppStringKey.variantSet: 'Variant set to {variant}.',
  AppStringKey.couldNotCycleVariant: 'Could not cycle the variant.',
  AppStringKey.couldNotCycleVariantDetail:
      'Could not cycle the variant ({detail}).',
  AppStringKey.couldNotReplyPermission:
      'Could not reply to the permission request.',
  AppStringKey.couldNotReplyPermissionStatus:
      'Could not reply to the permission request (status {status}).',
  AppStringKey.couldNotSubmitAnswer: 'Could not submit the answer.',
  AppStringKey.couldNotSubmitAnswerStatus:
      'Could not submit the answer (status {status}).',
  AppStringKey.couldNotDismissQuestion: 'Could not dismiss the question.',
  AppStringKey.couldNotDismissQuestionStatus:
      'Could not dismiss the question (status {status}).',
  AppStringKey.turns: 'turns',
  AppStringKey.turn: 'turn',
  AppStringKey.contextLabel: 'context',
  AppStringKey.tokenIn: 'in',
  AppStringKey.tokenOut: 'out',
  AppStringKey.tokenReasoning: 'reasoning',
  AppStringKey.tokenCacheRead: 'cache read',
  AppStringKey.tokenCacheWrite: 'cache write',
  AppStringKey.prefillSpeed: 'prefill {value} tok/s',
  AppStringKey.decodeEstimated: 'decode ~{value} tok/s',
  AppStringKey.cancel: 'Cancel',
  AppStringKey.done: 'Done',
  AppStringKey.updating: 'Updating…',
  AppStringKey.start: 'Start',
  AppStringKey.creationFailed: 'The orb could not be created.',
  AppStringKey.waitingBoot: 'Waiting for the boot to start…',
  AppStringKey.orbSessionsTitle: '{name} — sessions',
  AppStringKey.couldNotListDirectoriesGeneric:
      'Could not list the directories.',
  AppStringKey.copiedMessage: 'Copied the message.',
  AppStringKey.compacting: 'Compacting…',
  AppStringKey.compactedContext: 'Compacted context',
  AppStringKey.copySummary: 'Copy the summary',
  AppStringKey.costLabel: 'Cost {value}',
  AppStringKey.hostLabel: 'Host',
  AppStringKey.orbLabel: 'Orb {name}',
  AppStringKey.noMatchingCommand: 'No matching command',
  AppStringKey.noMatchingMention: 'No matching mention',
  AppStringKey.sentCommand: 'Sent /{name} to the session.',
  AppStringKey.couldNotRunCommand: 'Could not run /{name}.',
  AppStringKey.couldNotRunCommandDetail: 'Could not run /{name} ({detail}).',
  AppStringKey.modelSet: 'Model set to {name}.',
  AppStringKey.agentSet: 'Agent set to {name}.',
  AppStringKey.switchModel: 'Switch model',
  AppStringKey.switchAgent: 'Switch agent',
  AppStringKey.switchVariant: 'Switch variant',
  AppStringKey.activateSkill: 'Activate a skill',
  AppStringKey.skillActivated: 'Skill activated: {name}.',
  AppStringKey.sideAnswer: 'Side answer',
  AppStringKey.reloadedConfig: 'Reloaded the configuration.',
  AppStringKey.notAvailable: 'Not available from this screen.',
  AppStringKey.noConnectable: 'No connectable integration.',
  AppStringKey.connectIntegration: 'Connect an integration',
  AppStringKey.connectTitle: 'Connect',
  AppStringKey.noAssistantToCopy: 'No assistant message to copy.',
  AppStringKey.copiedLastAssistant: 'Copied the last assistant message.',
  AppStringKey.commandsTitle: 'Commands',
  AppStringKey.themeNotAvailable: 'Theme is not available from this screen.',
  AppStringKey.themeSet: 'Theme set to {name}.',
  AppStringKey.debugTitle: 'Debug',
  AppStringKey.serviceLabel: 'Service:',
  AppStringKey.nothingRunning: 'Nothing is running.',
  AppStringKey.stopRequested: 'Stop requested.',
  AppStringKey.couldNotLoad: 'Could not load.',
  AppStringKey.couldNotLoadDetail: 'Could not load ({detail}).',
  AppStringKey.unavailable: 'unavailable',
  AppStringKey.currentSuffix: ' (current)',
  AppStringKey.customBadge: 'custom',
  AppStringKey.questionNumber: 'Question {number}',
  AppStringKey.settled: 'settled',
  AppStringKey.dead: 'dead',
  AppStringKey.tokensInOutReasoning:
      'tokens in {input} · out {output} · reasoning {reasoning}',
  AppStringKey.attempt: 'attempt',
  AppStringKey.attemptsPlural: 'attempts',
  AppStringKey.forkedSession: 'Forked the session as {name}.',
  AppStringKey.renamedSession: 'Renamed the session.',
  AppStringKey.workingDirectory: 'Working directory: {dir}.',
  AppStringKey.switchTheme: 'Switch theme',
  AppStringKey.statusLabel: 'status {status}',
  AppStringKey.dockerNoContainers: 'No containers.',
  AppStringKey.dockerCouldNotLoadList: 'Could not load the container list.',
  AppStringKey.dockerCouldNotListContainers:
      'The bridge could not list containers (status {status}).',
  AppStringKey.dockerCouldNotListCompose:
      'The bridge could not list compose projects (status {status}).',
  AppStringKey.dockerCouldNotLoadCompose:
      'Could not load the compose projects.',
  AppStringKey.dockerLoadingCompose: 'Loading compose projects…',
  AppStringKey.dockerNoComposeProjects: 'No compose projects detected.',
  AppStringKey.dockerSectionContainers: 'Containers',
  AppStringKey.dockerSectionCompose: 'Compose projects',
  AppStringKey.dockerStateCreated: 'created',
  AppStringKey.dockerStateRunning: 'running',
  AppStringKey.dockerStatePaused: 'paused',
  AppStringKey.dockerStateRestarting: 'restarting',
  AppStringKey.dockerStateExited: 'exited',
  AppStringKey.dockerStateRemoving: 'removing',
  AppStringKey.dockerStateDead: 'dead',
  AppStringKey.dockerActionStart: 'Start',
  AppStringKey.dockerActionStop: 'Stop',
  AppStringKey.dockerActionRestart: 'Restart',
  AppStringKey.dockerActionVerbStart: 'start',
  AppStringKey.dockerActionVerbStop: 'stop',
  AppStringKey.dockerActionVerbRestart: 'restart',
  AppStringKey.dockerNotRunning: 'Not running',
  AppStringKey.dockerMetrics: 'Metrics',
  AppStringKey.dockerLoadMetrics: 'Load metrics',
  AppStringKey.dockerRefreshMetrics: 'Refresh metrics',
  AppStringKey.dockerCpu: 'CPU',
  AppStringKey.dockerMemory: 'Memory',
  AppStringKey.dockerNetwork: 'Network',
  AppStringKey.dockerInspect: 'Inspect',
  AppStringKey.dockerLoadInspect: 'Load inspect',
  AppStringKey.dockerRefreshInspect: 'Refresh inspect',
  AppStringKey.dockerPorts: 'Ports',
  AppStringKey.dockerVolumes: 'Volumes',
  AppStringKey.dockerNetworks: 'Networks',
  AppStringKey.dockerEnvironment: 'Environment',
  AppStringKey.dockerCommand: 'Command',
  AppStringKey.dockerLogs: 'Logs',
  AppStringKey.dockerShowPassword: 'Show password',
  AppStringKey.dockerHidePassword: 'Hide password',
  AppStringKey.dockerUnknown: 'Unknown',
  AppStringKey.dockerNone: 'None',
  AppStringKey.dockerCouldNotLoadMetrics: 'Could not load metrics.',
  AppStringKey.dockerCouldNotLoadMetricsStatus:
      'Could not load metrics (status {status}).',
  AppStringKey.dockerCouldNotLoadInspect: 'Could not load inspect.',
  AppStringKey.dockerCouldNotLoadInspectStatus:
      'Could not load inspect (status {status}).',
  AppStringKey.dockerCouldNotAction: 'Could not {verb} the container.',
  AppStringKey.dockerCouldNotActionStatus:
      'Could not {verb} the container (status {status})',
  AppStringKey.composeStartAll: 'Start all',
  AppStringKey.composeStopAll: 'Stop all',
  AppStringKey.composeDownAll: 'Down all',
  AppStringKey.composePullAll: 'Pull all',
  AppStringKey.composeVolumesNetworks: 'Volumes & networks',
  AppStringKey.composeRefreshVolumesNetworks: 'Refresh volumes & networks',
  AppStringKey.composeMore: 'More…',
  AppStringKey.composeUpCount: '{running}/{total} up',
  AppStringKey.composeDownTitleProject: 'Down this compose project?',
  AppStringKey.composeDownTitleService: 'Down service "{service}"?',
  AppStringKey.composeDownBodyProject:
      '"{project}" will be stopped and its containers and networks removed. '
      'Volumes are kept.',
  AppStringKey.composeDownBodyService:
      'Service "{service}" will be stopped and its containers and networks '
      'removed. Volumes are kept.',
  AppStringKey.composePruneTitle: 'Prune this compose project?',
  AppStringKey.composePruneBody:
      '"{project}"\'s unused volumes and networks will be removed. Only this '
      'project\'s unused volumes and networks are removed.',
  AppStringKey.composeCouldNotLoadResources:
      'Could not load volumes and networks.',
  AppStringKey.composeCouldNotLoadResourcesStatus:
      'Could not load volumes and networks (status {status}).',
  AppStringKey.composeCouldNotAction: 'Could not {verb}{service}.',
  AppStringKey.composeCouldNotActionStatus:
      'Could not {verb}{service} (status {status})',
  AppStringKey.composeActionVerbUp: 'start',
  AppStringKey.composeActionVerbStop: 'stop',
  AppStringKey.composeActionVerbDown: 'down',
  AppStringKey.composeActionVerbRecreate: 'recreate',
  AppStringKey.composeActionVerbPull: 'pull',
  AppStringKey.composeActionVerbPrune: 'prune',
  AppStringKey.dockerFilterLogs: 'Filter logs…',
  AppStringKey.dockerNoLogOutput: 'No log output.',
  AppStringKey.dockerLogsUnavailable: 'Logs unavailable',
  AppStringKey.dockerLogsUnavailableStatus:
      'Logs unavailable (status {status})',
  AppStringKey.tunnelNoBridge: 'No bridge configured.',
  AppStringKey.tunnelLoading: 'Loading the tunnel status…',
  AppStringKey.tunnelCouldNotLoad: 'Could not load the tunnel status.',
  AppStringKey.tunnelCouldNotReport:
      'The bridge could not report the tunnel (status {status}).',
  AppStringKey.tunnelCouldNotRecheck: 'Could not recheck the tunnel.',
  AppStringKey.tunnelCouldNotRecheckStatus:
      'Could not recheck the tunnel (status {status}).',
  AppStringKey.tunnelCouldNotDaemon: 'Could not {verb} Tailscale.',
  AppStringKey.tunnelCouldNotDaemonStatus:
      'Could not {verb} Tailscale (status {status}).',
  AppStringKey.tunnelNotConfigured: 'This host does not run a tunnel.',
  AppStringKey.tunnelStatusUp: 'Tunnel up',
  AppStringKey.tunnelStatusNotInstalled: 'Tailscale not installed',
  AppStringKey.tunnelStatusInstalledNotRunning:
      'Tailscale installed, daemon not running',
  AppStringKey.tunnelStatusRunningNotConnected:
      'Tailscale running, not connected',
  AppStringKey.tunnelStatusDown: 'Tunnel down',
  AppStringKey.tunnelHintConnected: 'connected to the tailnet',
  AppStringKey.tunnelStatusLine: '{status} · {hint}',
  AppStringKey.tunnelHintNotInstalled:
      'install Tailscale to enable remote access',
  AppStringKey.tunnelHintInstalledNotRunning:
      'start the Tailscale daemon to enable remote access',
  AppStringKey.tunnelHintRunningNotConnected:
      'sign in to the tailnet to enable remote access',
  AppStringKey.tunnelMagicDns: 'MagicDNS: {value}',
  AppStringKey.tunnelTailnetIp: 'Tailnet IP: {value}',
  AppStringKey.tunnelServe: 'Serve: {state}',
  AppStringKey.tunnelBridgeVersion: 'Bridge version: {version}',
  AppStringKey.tunnelRemoteAccess: 'Remote access: {url} (serve active)',
  AppStringKey.tunnelServeInactive:
      'Remote access is not fronted yet — configure the serve edge '
      'with Re-configure.',
  AppStringKey.tunnelCheckNow: 'Check now',
  AppStringKey.tunnelStart: 'Start Tailscale',
  AppStringKey.tunnelStop: 'Stop Tailscale',
  AppStringKey.tunnelReconfigure: 'Re-configure',
  AppStringKey.tunnelStopTitle: 'Stop Tailscale?',
  AppStringKey.tunnelStopBody:
      'This stops only the Tailscale daemon — the bridge and the app '
      'keep running, and local mode is unaffected. The tailnet goes '
      'down with the daemon: remote access stops until Tailscale is '
      'started again. Stopping may ask for elevation.',
  AppStringKey.tunnelDiagnosticCliMissing:
      'Tailscale CLI not found. Install Tailscale, then check again.',
  AppStringKey.tunnelDiagnosticMalformed:
      'The Tailscale probe returned output that could not be understood. '
      'Check the Tailscale installation, then check again.',
  AppStringKey.tunnelDiagnosticNonzero:
      'The Tailscale probe failed. Start Tailscale, then check again.',
  AppStringKey.tunnelDiagnosticTimedOut:
      'The Tailscale probe timed out. Check that Tailscale is running, '
      'then check again.',
  AppStringKey.setupCannotReachBridge:
      'Cannot reach the bridge — start the server first, then run the '
      'Tailscale setup again.',
  AppStringKey.setupInstallFailed:
      'The Tailscale installation did not complete. Install Tailscale '
      'from tailscale.com/download (or your distribution\'s package '
      'manager), then run the setup again.',
  AppStringKey.setupSignInFailed:
      'The Tailscale sign-in did not complete. Finish it in the browser '
      '(or run `tailscale up` in a terminal), then run the setup again. '
      'If the tailscale CLI denies access, run the one-time fix: '
      '{command}',
  AppStringKey.setupGenericFailure: 'The Tailscale setup could not complete.',
  AppStringKey.setupDidNotSettle: 'The setup did not settle.',
  AppStringKey.setupRemoteAccessLive: 'Remote access is live',
  AppStringKey.setupOpenOnPhone: 'Open this on your phone:',
  AppStringKey.setupTailnetConfigured:
      'The tailnet is configured; open the bridge from your phone '
      'through its tailnet URL.',
  AppStringKey.setupInstallTitle: 'Install Tailscale?',
  AppStringKey.setupInstallBody:
      'Tailscale was not detected on this machine. Remote access '
      'runs on your private tailnet: the app can install it, '
      'open the sign-in in your browser, and configure the rest '
      'automatically. You can also skip — the app stays fully '
      'usable in local mode, and you can set this up later from '
      'Settings.',
  AppStringKey.setupLater: 'Later',
  AppStringKey.setupInstall: 'Install',
  AppStringKey.setupSettingUpTitle: 'Setting up Tailscale',
  AppStringKey.setupSettingUpBody:
      'Installing, then the sign-in opens in your browser — '
      'sign in there and the app configures the rest.',
  AppStringKey.save: 'Save',
  AppStringKey.tailscaleExplainerTitle:
      'Tailscale is required for remote access',
  AppStringKey.tailscaleExplainerBody:
      'This app connects to your host computer over your private '
      'tailnet. Tailscale must be installed and signed in on that '
      'computer — the app cannot install it on the host for you. '
      'It must also be installed and signed in on this device to '
      'reach the tailnet. Install Tailscale on both the host and '
      'this device, sign them in to your tailnet, then add its '
      'tailnet URL as a bridge profile below.',
  AppStringKey.tailscaleExplainerGotIt: 'Got it',
  AppStringKey.profileRenameTitle: 'Rename profile',
  AppStringKey.profileNameLabel: 'Name',
  AppStringKey.profileDeleteTitle: 'Delete profile?',
  AppStringKey.profileDeleteBody:
      'This deletes the "{name}" bridge profile. '
      'It cannot be undone.',
  AppStringKey.profileSwitchFailed:
      'Could not reach "{name}" — staying on the '
      'current profile.',
  AppStringKey.profileNameFieldLabel: 'Profile name',
  AppStringKey.profileUrlFieldLabel: 'Tailnet URL',
  AppStringKey.profileUrlHelper:
      'The serve URL of the host on your tailnet '
      '(https://<host>.<tailnet>.ts.net). Add an existing '
      'name to update its URL.',
  AppStringKey.profileAdd: 'Add profile',
  AppStringKey.profileNone: 'No bridge profiles yet.',
  AppStringKey.profileLastUsed: 'Last used',
  AppStringKey.profileSwitchTooltip: 'Switch to this profile',
  AppStringKey.profileMarkLastUsed: 'Mark as last used',
  AppStringKey.profileRename: 'Rename',
  AppStringKey.profileDelete: 'Delete',
  AppStringKey.profileSwitchAction: 'Switch',
  AppStringKey.profileHistoryAction: 'History',
  AppStringKey.profileEditAction: 'Edit',
  AppStringKey.notifyPermissionAsked: 'Permission requested',
  AppStringKey.notifyTurnEnded: 'Turn ended',
  AppStringKey.notifyDockerContainer: 'Docker container stopped or crashed',
  AppStringKey.quietHoursEnabled: 'Suppress push',
  AppStringKey.quietHoursTitle: 'Quiet hours',
  AppStringKey.pushSetupTitle: 'Push on this device',
  AppStringKey.quietHoursFrom: 'From (HH:mm)',
  AppStringKey.quietHoursTo: 'To (HH:mm)',
  AppStringKey.quietHoursTimezone: 'Timezone',
  AppStringKey.soundEvents: 'Sound on session events (desktop)',
  AppStringKey.firebaseNotConfigured: 'Firebase project: not configured.',
  AppStringKey.firebaseInvalid: 'Firebase project: saved value is not valid.',
  AppStringKey.firebaseConfigured: 'Firebase project: {projectId}.',
  AppStringKey.firebaseInvalidProblem:
      'That is not a valid google-services.json.',
  AppStringKey.firebaseHelper:
      'Paste the JSON from the Firebase Console (Android app); '
      'it configures push on this device only.',
  AppStringKey.serviceAccountNotConfigured: 'Service account: not configured.',
  AppStringKey.serviceAccountConfigured: 'Service account: {email}.',
  AppStringKey.serviceAccountEmptyProblem:
      'Paste the service account JSON first.',
  AppStringKey.serviceAccountInvalidProblem:
      'That is not a valid service account JSON.',
  AppStringKey.serviceAccountWriteProblem:
      'Could not write the service account file.',
  AppStringKey.serviceAccountHelper:
      'Paste the JSON from the Firebase Console (Project settings → '
      'Service accounts); it is saved on this host and lets the '
      'bridge send push.',
  AppStringKey.modeChoiceHeading: 'How do you want to run?',
  AppStringKey.modeChoiceSubtitle:
      'Your choice is preselected at the next launch.',
  AppStringKey.modeServer: 'Server',
  AppStringKey.modeClient: 'Client',
  AppStringKey.modeServerSubtitle:
      'Host the bridge on this machine (localhost only, remote through the '
      'tunnel).',
  AppStringKey.modeClientSubtitle:
      'Connect to a bridge at the tunnel URL from Settings.',
  AppStringKey.modeStart: 'Start',
  AppStringKey.bridgeDownStopped:
      'The bridge stopped answering. Relaunch it to continue.',
  AppStringKey.bridgeDownRelaunchFailed:
      'The bridge could not be relaunched: {error}',
  AppStringKey.bridgeDownRestartExhausted:
      'The bridge could not be restarted after {attempts} attempts: {error}',
  AppStringKey.bridgeRespawning:
      'The bridge stopped. Restarting (attempt {attempt}/{max})…',
  AppStringKey.bridgeRestarted: 'Bridge restarted (attempt {attempt}/{max})',
  AppStringKey.relaunchBridge: 'Relaunch bridge',
  AppStringKey.connectionConnected: 'Bridge connected',
  AppStringKey.connectionDisconnected: 'Bridge disconnected',
  AppStringKey.connectionConnecting: 'Connecting to bridge',
  AppStringKey.clipboardWindowsUnsupported:
      'Image paste is not supported on Windows yet — attach the image '
      'as a file instead.',
  AppStringKey.clipboardNeedsWlPaste:
      'Clipboard image paste needs wl-paste (sudo apt install wl-clipboard).',
  AppStringKey.clipboardNeedsXclip:
      'Clipboard image paste needs xclip (sudo apt install xclip).',
  AppStringKey.helpAlso: ' (also {aliases})',
  AppStringKey.tailscaleInstallReason:
      'install Tailscale (the tailscale system service)',
  AppStringKey.settingsGeneral: 'General',
  AppStringKey.settingsConnection: 'Connection',
  AppStringKey.settingsNotifications: 'Notifications',
  AppStringKey.languageSwitchTitle: 'Language changed',
  AppStringKey.languageSwitchBody:
      'The app is partially translated until the next launch. '
      'Relaunch the app now to apply the new language everywhere.',
  AppStringKey.languageSwitchRelaunch: 'Relaunch the app',
  AppStringKey.languageSwitchContinue: 'Continue with the partial language',
};

const Map<AppStringKey, String> _french = {
  AppStringKey.sessions: 'Sessions',
  AppStringKey.orbs: 'Orbs',
  AppStringKey.docker: 'Docker',
  AppStringKey.settings: 'Paramètres',
  AppStringKey.notifications: 'Notifications',
  AppStringKey.close: 'Fermer',
  AppStringKey.theme: 'Thème',
  AppStringKey.light: 'Clair',
  AppStringKey.dark: 'Sombre',
  AppStringKey.system: 'Système',
  AppStringKey.followOs: 'Suivre le système',
  AppStringKey.language: 'Langue',
  AppStringKey.english: 'Anglais',
  AppStringKey.french: 'Français',
  AppStringKey.hostConnection: 'Connexion à l’hôte',
  AppStringKey.localBridge: 'Pont local',
  AppStringKey.tunnel: 'Tunnel',
  AppStringKey.about: 'À propos',
  AppStringKey.noBridgeConfigured:
      'Aucun pont configuré. Définissez l’URL du tunnel dans Paramètres.',
  AppStringKey.noSearchMatches:
      'Aucune session ne correspond à votre recherche.',
  AppStringKey.noArchivedSessions: 'Aucune session archivée pour le moment.',
  AppStringKey.noSessionsYet: 'Aucune session pour le moment.',
  AppStringKey.creating: 'Création…',
  AppStringKey.newProject: 'Nouveau projet',
  AppStringKey.active: 'Actives',
  AppStringKey.archived: 'Archivées',
  AppStringKey.searchSessions: 'Rechercher des sessions',
  AppStringKey.clearSearch: 'Effacer la recherche',
  AppStringKey.newSession: 'Nouvelle session',
  AppStringKey.host: 'hôte',
  AppStringKey.stopTurn: 'Arrêter le tour',
  AppStringKey.pinSession: 'Épingler la session',
  AppStringKey.unpinSession: 'Détacher la session',
  AppStringKey.moreActions: 'Plus d’actions',
  AppStringKey.unarchive: 'Désarchiver',
  AppStringKey.archive: 'Archiver',
  AppStringKey.archiveHint:
      'Masque la session de la liste ; vous pourrez la désarchiver plus tard.',
  AppStringKey.exportWorkspace: 'Exporter le workspace…',
  AppStringKey.moveToOrb: 'Déplacer vers un orb…',
  AppStringKey.deleteSession: 'Supprimer la session…',
  AppStringKey.delete: 'Supprimer',
  AppStringKey.move: 'Déplacer',
  AppStringKey.moveToOrbTitle: 'Déplacer vers un orb ?',
  AppStringKey.moveToOrbBody: '« {title} » sera déplacée sur l’orb nommé ci-dessous. L’orb est créé avec un démarrage complet s’il est absent, et le déplacement se termine avant le rafraîchissement de la liste.',
  AppStringKey.orbName: 'Nom de l’orb',
  AppStringKey.orbNameExample: 'ex. dev',
  AppStringKey.selectMode: 'Sélectionner',
  AppStringKey.selectedCount: '{count} sélectionnée(s)',
  AppStringKey.batchPin: 'Épingler la sélection',
  AppStringKey.batchArchive: 'Archiver la sélection',
  AppStringKey.batchArchiveActiveTitle: 'Archiver des sessions actives ?',
  AppStringKey.batchArchiveActiveBody: '{count} session(s) active(s) parmi les {total} sélectionnées. L’archivage les masque de la liste pendant que leurs tours continuent.',
  AppStringKey.batchDelete: 'Supprimer la sélection',
  AppStringKey.batchDeleteTitle: 'Supprimer {count} sessions ?',
  AppStringKey.batchDeleteBody: '{count} session(s) sélectionnée(s) seront supprimées du service opencode. Cette action est irréversible.',
  AppStringKey.selectSession: 'Sélectionnez une session pour voir ses détails.',
  AppStringKey.deleteSessionTitle: 'Supprimer cette session ?',
  AppStringKey.deleteSessionBody: '« {title} » sera supprimée du service opencode. Cette action est irréversible.',
  AppStringKey.expandSidebar: 'Déplier la barre latérale',
  AppStringKey.collapseSidebar: 'Replier la barre latérale',
  AppStringKey.couldNotLoadSessionList:
      'Impossible de charger la liste des sessions.',
  AppStringKey.couldNotLoadSessions: 'Impossible de charger les sessions.',
  AppStringKey.cannotReachBridge: 'Impossible de joindre le pont.',
  AppStringKey.couldNotListSessions:
      'Le pont n’a pas pu lister les sessions (statut {status}).',
  AppStringKey.couldNotListDirectories:
      'Le pont n’a pas pu lister les répertoires (statut {status}).',
  AppStringKey.couldNotCreateSession: 'Impossible de créer la session.',
  AppStringKey.couldNotCreateSessionStatus:
      'Impossible de créer la session (statut {status}).',
  AppStringKey.couldNotDeleteSession: 'Impossible de supprimer la session.',
  AppStringKey.couldNotDeleteSessionStatus:
      'Impossible de supprimer la session (statut {status}).',
  AppStringKey.sessionMoved: 'Session déplacée vers l’orb « {name} ».',
  AppStringKey.couldNotMoveSession: 'Impossible de déplacer la session.',
  AppStringKey.couldNotMoveSessionDetail:
      'Impossible de déplacer la session : {detail}',
  AppStringKey.workspaceExported: 'Workspace exporté vers {path}.',
  AppStringKey.couldNotExportWorkspace: 'Impossible d’exporter le workspace.',
  AppStringKey.couldNotExportWorkspaceDetail:
      'Impossible d’exporter le workspace : {detail}',
  AppStringKey.couldNotStopTurn: 'Impossible d’arrêter le tour.',
  AppStringKey.couldNotStopTurnStatus:
      'Impossible d’arrêter le tour (statut {status}).',
  AppStringKey.couldNotStopTurnDetail:
      'Impossible d’arrêter le tour ({detail}).',
  AppStringKey.couldNotArchiveSession: 'Impossible de {action} la session.',
  AppStringKey.couldNotArchiveSessionStatus:
      'Impossible de {action} la session (statut {status}).',
  AppStringKey.couldNotPinSession: 'Impossible de {action} la session.',
  AppStringKey.couldNotPinSessionStatus:
      'Impossible de {action} la session (statut {status}).',
  AppStringKey.unreachable: 'injoignable',
  AppStringKey.newOrb: 'Nouvel orb',
  AppStringKey.rebuilding: 'Reconstruction…',
  AppStringKey.rebuildImage: 'Reconstruire les images',
  AppStringKey.cleanOrphanImages: 'Nettoyer les images orphelines',
  AppStringKey.cleaningOrphanImages: 'Nettoyage…',
  AppStringKey.noOrbsYet: 'Aucun orb pour le moment.',
  AppStringKey.imagePresets: 'Préréglages d’images',
  AppStringKey.noImagePresets: 'Aucun préréglage d’image pour le moment.',
  AppStringKey.couldNotLoadImagePresets:
      'Impossible de charger les préréglages d’images.',
  AppStringKey.presetToolchains: 'Toolchains',
  AppStringKey.presetServices: 'Services',
  AppStringKey.presetPackages: 'Paquets',
  AppStringKey.presetSources: 'Sources',
  AppStringKey.presetRowsAdd: '+ Ajouter',
  AppStringKey.presetRowsRemove: 'Retirer',
  AppStringKey.presetNoPicks: '(aucun choix)',
  AppStringKey.presetChipUnsatisfiable:
      'L’app ne peut pas encore installer cette entrée — aucune recette '
      'd’installation ne la porte.',
  AppStringKey.newImagePreset: 'Nouveau préréglage',
  AppStringKey.editPreset: 'Modifier',
  AppStringKey.deletePreset: 'Supprimer',
  AppStringKey.editPresetTitle: 'Modifier le préréglage',
  AppStringKey.presetDeleteTitle: 'Supprimer ce préréglage ?',
  AppStringKey.presetDeleteBody:
      'Cela retire le préréglage d’image « {name} ». Irréversible.',
  AppStringKey.presetDeleteReferencedBody:
      'Cela retire le préréglage d’image « {name} », encore référencé '
      'comme défaut d’image par : {refs}. Irréversible.',
  AppStringKey.presetCreated: 'Préréglage d’image « {name} » créé.',
  AppStringKey.presetEdited: 'Préréglage d’image « {name} » modifié.',
  AppStringKey.presetDeleted: 'Préréglage d’image « {name} » supprimé.',
  AppStringKey.couldNotCreatePreset:
      'Impossible de créer le préréglage d’image : {detail}',
  AppStringKey.couldNotEditPreset:
      'Impossible de modifier le préréglage d’image : {detail}',
  AppStringKey.couldNotDeletePreset:
      'Impossible de supprimer le préréglage d’image : {detail}',
  AppStringKey.presetUsedBy: 'Utilisé par',
  AppStringKey.presetName: 'Nom du préréglage',
  AppStringKey.presetNameRequired: 'Donnez un nom au préréglage.',
  AppStringKey.presetSaving: 'Enregistrement…',
  AppStringKey.presetImageBuilding: 'Construction de l’image en cours…',
  AppStringKey.presetImageBuildFailed: 'La construction de l’image a échoué',
  AppStringKey.presetImageBuildFailedReason:
      'La construction de l’image a échoué : {reason}',
  AppStringKey.projectImageDefaults: 'Défauts d’image des projets',
  AppStringKey.couldNotLoadImageDefaults:
      'Impossible de charger les défauts d’image.',
  AppStringKey.invitationOpenWizard: 'Ouvrir l’assistant de préréglage d’image',
  AppStringKey.currentImageDefault: 'Défaut d’image : {preset}',
  AppStringKey.imageDefaultInvitationParagraph:
      'Ces projets n’ont pas de défaut d’image — le préréglage d’image '
      'qu’un projet utilise lorsqu’un spawn n’en nomme aucun. '
      'L’invitation reste jusqu’à ce qu’un défaut soit défini ; le '
      'configurer achève la migration. Le tutoriel explique le modèle '
      'avant que vous en configuriez un.',
  AppStringKey.whatIsImagePreset: 'Qu’est-ce qu’un préréglage d’image ?',
  AppStringKey.tutorialCatalogueTitle: 'Choix du Catalogue',
  AppStringKey.tutorialCatalogueBody:
      'Le Catalogue est la liste des entrées d’image installables de '
      'l’app : toolchains et services, chacun épinglé à une version '
      'explicite par l’app. Un préréglage d’image est une définition '
      'nommée et réutilisable de ce que l’image d’un orb installe — il '
      'choisit des entrées du Catalogue (toolchains et services) plus '
      'des paquets et sources apt supplémentaires.',
  AppStringKey.tutorialBaseTitle: 'La base du mécanisme',
  AppStringKey.tutorialBaseBody:
      'Toute image d’orb repose sur une base commune du mécanisme — '
      'orb:base-<hash> — l’ensemble obligatoire que tout orb porte : '
      'git, gh, la CLI opencode, ssh, l’entrypoint de boot. Elle se '
      'construit une fois, et toute image de préréglage se construit '
      'dessus.',
  AppStringKey.tutorialPresetImageTitle: 'L’image de préréglage',
  AppStringKey.tutorialPresetImageBody:
      'L’image d’un préréglage — orb:<slug>-<hash> — part de la base du '
      'mécanisme, plus les couches Catalogue du préréglage. Chaque image '
      'd’orb est construite à partir d’exactement un préréglage ; aucune '
      'image tout-en-un implicite n’existe.',
  AppStringKey.tutorialImageDefaultTitle: 'Le défaut d’image',
  AppStringKey.tutorialImageDefaultBody:
      'Un projet référence un préréglage comme défaut d’image : '
      'l’image que ses spawns utilisent lorsqu’ils n’en nomment aucun. '
      'Un projet sans défaut affiche cette invitation ; un spawn d’agent '
      'qui n’en nomme aucun est refusé avec la liste des préréglages '
      'disponibles.',
  AppStringKey.tutorialLegacyTitle: 'Image héritée ou préréglage',
  AppStringKey.tutorialLegacyBody:
      'Les orbs existants gardent leur image tout-en-un héritée — l’app '
      'ne la reconstruit plus. Les mettre à jour migre l’orb sur '
      'l’image de préréglage par défaut du projet (construite si '
      'absente, conteneur recréé, image estampillée sur l’orb) ; sans '
      'défaut, la mise à jour recrée l’orb inchangé. La carte de l’orb '
      'nomme la provenance — image héritée ou le nom du préréglage — '
      'c’est pourquoi les orbs hérités se mettent à jour différemment.',
  AppStringKey.legacyImage: 'image héritée',
  AppStringKey.presetWizard: 'Assistant de préréglage d’image',
  AppStringKey.presetWizardSource: 'Source',
  AppStringKey.presetWizardComposition: 'Composition',
  AppStringKey.presetWizardPreview: 'Aperçu',
  AppStringKey.presetSourceCreateNew: 'En créer un nouveau',
  AppStringKey.presetNameInvalidSlug:
      'Le nom du préréglage doit être un slug minuscule : une lettre ou un '
      'chiffre d’abord, puis des lettres, des chiffres ou des tirets.',
  AppStringKey.presetNameReservedPrefix:
      'Le préfixe « base » est réservé au tag de base.',
  AppStringKey.presetNameTooLong: 'Le nom du préréglage est trop long.',
  AppStringKey.presetCoherenceAlert:
      'Le .env du projet déclare {services}, mais cette composition ne les '
      'porte pas — l’orb échouerait au démarrage. Sélectionnez-les dans la '
      'composition, ou retirez les déclarations du .env.',
  AppStringKey.presetWizardConfirmCreate:
      'Créer le préréglage et le définir par défaut',
  AppStringKey.presetWizardConfirmBind: 'Définir par défaut',
  AppStringKey.presetWizardChange: 'Changer',
  AppStringKey.presetBound:
      'Le préréglage d’image « {name} » est désormais le défaut d’image du '
      'projet.',
  AppStringKey.couldNotSetImageDefault:
      'Impossible de définir le défaut d’image : {detail}',
  AppStringKey.createOrbGateHint:
      'Ce projet n’a pas de défaut d’image — créer son orb ouvre '
      'd’abord l’assistant de préréglage d’image ; vous revenez ici '
      'même pour terminer la création.',
  AppStringKey.couldNotLoadOrbList: 'Impossible de charger la liste des orbs.',
  AppStringKey.couldNotListOrbs:
      'Le pont n’a pas pu lister les orbs (statut {status}).',
  AppStringKey.update: 'Mettre à jour',
  AppStringKey.deleting: 'Suppression…',
  AppStringKey.forceDelete: 'Suppression forcée',
  AppStringKey.freshState: 'État frais',
  AppStringKey.starting: 'Démarrage…',
  AppStringKey.waking: 'Réveil…',
  AppStringKey.wake: 'Réveiller',
  AppStringKey.stopping: 'Arrêt…',
  AppStringKey.stop: 'Arrêter',
  AppStringKey.cleanup: 'Nettoyer',
  AppStringKey.couldNotOpenPr: 'Impossible d’ouvrir la pull request.',
  AppStringKey.stopOrbTitle: 'Arrêter cet orb ?',
  AppStringKey.stopOrbBody: '« {name} » sera arrêté : ses sessions sont d’abord déplacées vers l’hôte en sessions simples, puis le conteneur est arrêté. Le workspace et la branche sont intacts.',
  AppStringKey.freshStateTitle: 'Démarrer avec un état frais ?',
  AppStringKey.freshStateBody: '« {name} » repart avec un état opencode frais. Son workspace est conservé — travail non commité inclus — mais ses sessions internes sont perdues.',
  AppStringKey.forceDeleteTitle: 'Suppression forcée de cet orb ?',
  AppStringKey.forceDeleteBody: '« {name} » contient du travail que la garde ne supprime pas seule — modifications non commitées, commits non poussés, ou workspace invérifiable. La suppression forcée retire le conteneur, les volumes workspace et données, et le répertoire d’état : tout est jeté. Irréversible.',
  AppStringKey.cleanUpTitle: 'Nettoyer l’orphelin ?',
  AppStringKey.cleanUpBody: 'Cela retire les volumes orphelins et le répertoire d’état de « {name} ». L’orb n’a pas de conteneur ; irréversible.',
  AppStringKey.orbUp: '{name} est prêt',
  AppStringKey.preparingBoot:
      'Préparation — vous pouvez fermer cette feuille, le démarrage continue.',
  AppStringKey.project: 'Projet',
  AppStringKey.noProjects: 'Aucun projet disponible sur le pont.',
  AppStringKey.orbNameRequired: 'Donnez un nom à l’orb.',
  AppStringKey.orbNameTooLong: 'Gardez le nom sous 40 caractères.',
  AppStringKey.createAndBoot: 'Créer et démarrer',
  AppStringKey.couldNotLoadProjects: 'Impossible de charger les projets.',
  AppStringKey.orbStateRunning: 'en cours',
  AppStringKey.orbStateStopped: 'arrêté',
  AppStringKey.orbStatePreparing: 'préparation',
  AppStringKey.orbStateCleanupPending: 'nettoyage en attente',
  AppStringKey.orbStateBroken: 'cassé',
  AppStringKey.orbStateOrphaned: 'orphelin',
  AppStringKey.stagePrefix: 'étape : {detail}',
  AppStringKey.workspaceVolumeMissing: 'volume workspace manquant',
  AppStringKey.stateDirectoryMissing: 'répertoire d’état manquant',
  AppStringKey.agentCannotRun: 'l’agent ne peut pas exécuter de commande',
  AppStringKey.volumesWithoutContainer: 'volumes sans conteneur',
  AppStringKey.ghAuthFailed: 'authentification gh en échec : {detail}',
  AppStringKey.pushFailing: 'push vers le distant en échec',
  AppStringKey.orbStopped: 'Orb arrêté.',
  AppStringKey.orbWoken: 'Orb réveillé.',
  AppStringKey.orbStartedFresh: 'Orb démarré avec un état frais.',
  AppStringKey.orbUpdated: 'Orb mis à jour.',
  AppStringKey.orbDeleted: 'Orb supprimé.',
  AppStringKey.orphanCleanedUp: 'Orphelin nettoyé.',
  AppStringKey.imageRebuildFinished: 'Reconstruction des images terminée.',
  AppStringKey.imageRebuilt: 'Images reconstruites : {tag}',
  AppStringKey.couldNotStopOrb: 'Impossible d’arrêter l’orb.',
  AppStringKey.couldNotStopOrbDetail: 'Impossible d’arrêter l’orb : {detail}',
  AppStringKey.couldNotWakeOrb: 'Impossible de réveiller l’orb.',
  AppStringKey.couldNotWakeOrbDetail:
      'Impossible de réveiller l’orb : {detail}',
  AppStringKey.couldNotFreshState: 'Impossible de démarrer avec un état frais.',
  AppStringKey.couldNotFreshStateDetail:
      'Impossible de démarrer avec un état frais : {detail}',
  AppStringKey.couldNotCreateOrbSession: 'Impossible de créer la session.',
  AppStringKey.couldNotCreateOrbSessionDetail:
      'Impossible de créer la session : {detail}',
  AppStringKey.couldNotUpdateOrb: 'Impossible de mettre à jour l’orb.',
  AppStringKey.couldNotUpdateOrbDetail:
      'Impossible de mettre à jour l’orb : {detail}',
  AppStringKey.couldNotDeleteOrb: 'Impossible de supprimer l’orb.',
  AppStringKey.couldNotDeleteOrbDetail:
      'Impossible de supprimer l’orb : {detail}',
  AppStringKey.couldNotCleanUpOrphan: 'Impossible de nettoyer l’orphelin.',
  AppStringKey.couldNotRebuildImage: 'Impossible de reconstruire les images.',
  AppStringKey.orphanImageCleanupTitle: 'Supprimer les images orphelines ?',
  AppStringKey.orphanImageCleanupBody:
      'Supprimer {count} images orphelines ({size}) ? Les images listées ne '
      'correspondent à aucun orb, aucun preset ni aucun tag de base actuel — '
      'irréversible.',
  AppStringKey.noOrphanImages: 'Aucune image orpheline.',
  AppStringKey.orphanImagesDeleted: 'Images orphelines supprimées : {tags}',
  AppStringKey.orphanCleanupNothing:
      'Rien supprimé — aucune image orpheline ne reste.',
  AppStringKey.couldNotListOrphanImages:
      'Impossible de lister les images orphelines.',
  AppStringKey.couldNotListOrphanImagesDetail:
      'Impossible de lister les images orphelines : {detail}',
  AppStringKey.couldNotCleanOrphanImages:
      'Impossible de supprimer les images orphelines.',
  AppStringKey.couldNotCleanOrphanImagesDetail:
      'Impossible de supprimer les images orphelines : {detail}',
  AppStringKey.couldNotLoadOrbSessions:
      'Impossible de charger les sessions (statut {status}).',
  AppStringKey.noSessionsOnOrb: 'Aucune session sur cet orb.',
  AppStringKey.back: 'Retour',
  AppStringKey.newFolder: 'Nouveau dossier',
  AppStringKey.folderName: 'Nom du dossier',
  AppStringKey.create: 'Créer',
  AppStringKey.retry: 'Réessayer',
  AppStringKey.noDrives: 'Aucun disque trouvé.',
  AppStringKey.noSubdirectories: 'Aucun sous-répertoire.',
  AppStringKey.createHere: 'Créer ici',
  AppStringKey.couldNotCreateFolder: 'Impossible de créer le dossier.',
  AppStringKey.couldNotCreateFolderStatus:
      'Impossible de créer le dossier (statut {status}).',
  AppStringKey.folderExists: 'Un dossier « {name} » existe déjà ici.',
  AppStringKey.couldNotCreateProject: 'Impossible de créer le projet.',
  AppStringKey.couldNotCreateProjectStatus:
      'Impossible de créer le projet (statut {status}).',
  AppStringKey.findInLoaded: 'Rechercher dans les messages chargés',
  AppStringKey.previousMatch: 'Match précédent',
  AppStringKey.nextMatch: 'Match suivant',
  AppStringKey.closeFind: 'Fermer la recherche',
  AppStringKey.noMatches: 'Aucun résultat',
  AppStringKey.promptHint: 'Envoyer un message… ( / pour les commandes )',
  AppStringKey.copyMessage: 'Copier le message',
  AppStringKey.assistant: 'Assistant',
  AppStringKey.assistantWorking: 'Assistant · en cours…',
  AppStringKey.you: 'Vous',
  AppStringKey.pendingNotDelivered: 'En attente — pas encore livré',
  AppStringKey.permissionRequested: 'Permission demandée : {action}',
  AppStringKey.once: 'Une fois',
  AppStringKey.always: 'Toujours',
  AppStringKey.reject: 'Refuser',
  AppStringKey.question: 'Question',
  AppStringKey.dismiss: 'Ignorer',
  AppStringKey.submit: 'Envoyer',
  AppStringKey.next: 'Suivant',
  AppStringKey.recap: 'Récapitulatif',
  AppStringKey.orTypeAnswer: 'Ou tapez une réponse…',
  AppStringKey.turnFailed: 'Tour en échec',
  AppStringKey.turnStopped: 'Tour arrêté',
  AppStringKey.retryDue: 'Nouvelle tentative due · essai {attempt}',
  AppStringKey.noMessagesYet: 'Aucun message pour le moment.',
  AppStringKey.goToEnd: 'Aller à la fin',
  AppStringKey.pickSearch: 'Rechercher…',
  AppStringKey.noMatch: 'Aucun résultat.',
  AppStringKey.prefill: 'préremplissage…',
  AppStringKey.decode: 'décodage {value} tok/s',
  AppStringKey.couldNotLoadSession: 'Impossible de charger la session.',
  AppStringKey.couldNotLoadSessionStatus:
      'Le pont n’a pas pu charger la session (statut {status}).',
  AppStringKey.couldNotSendMessage: 'Impossible d’envoyer le message.',
  AppStringKey.couldNotSendMessageStatus:
      'Impossible d’envoyer le message (statut {status}).',
  AppStringKey.promptQueued: 'Pont injoignable — invite mise en file.',
  AppStringKey.imageOverLimit: 'L’image du presse-papiers dépasse 20 Mio.',
  AppStringKey.modeSet: 'Mode : {mode}.',
  AppStringKey.couldNotSwitchMode: 'Impossible de changer de mode.',
  AppStringKey.couldNotSwitchModeDetail:
      'Impossible de changer de mode ({detail}).',
  AppStringKey.noModelSet: 'Aucun modèle défini pour la session.',
  AppStringKey.noVariants: 'Aucune variante disponible.',
  AppStringKey.variantSetNone: 'Variante définie à aucune.',
  AppStringKey.variantSet: 'Variante définie à {variant}.',
  AppStringKey.couldNotCycleVariant: 'Impossible de changer de variante.',
  AppStringKey.couldNotCycleVariantDetail:
      'Impossible de changer de variante ({detail}).',
  AppStringKey.couldNotReplyPermission:
      'Impossible de répondre à la demande de permission.',
  AppStringKey.couldNotReplyPermissionStatus:
      'Impossible de répondre à la demande de permission (statut {status}).',
  AppStringKey.couldNotSubmitAnswer: 'Impossible d’envoyer la réponse.',
  AppStringKey.couldNotSubmitAnswerStatus:
      'Impossible d’envoyer la réponse (statut {status}).',
  AppStringKey.couldNotDismissQuestion: 'Impossible d’ignorer la question.',
  AppStringKey.couldNotDismissQuestionStatus:
      'Impossible d’ignorer la question (statut {status}).',
  AppStringKey.turns: 'tours',
  AppStringKey.turn: 'tour',
  AppStringKey.contextLabel: 'contexte',
  AppStringKey.tokenIn: 'entrées',
  AppStringKey.tokenOut: 'sorties',
  AppStringKey.tokenReasoning: 'raisonnement',
  AppStringKey.tokenCacheRead: 'cache lu',
  AppStringKey.tokenCacheWrite: 'cache écrit',
  AppStringKey.prefillSpeed: 'préremplissage {value} tok/s',
  AppStringKey.decodeEstimated: 'décodage ~{value} tok/s',
  AppStringKey.cancel: 'Annuler',
  AppStringKey.done: 'Terminé',
  AppStringKey.updating: 'Mise à jour…',
  AppStringKey.start: 'Démarrer',
  AppStringKey.creationFailed: 'L’orb n’a pas pu être créé.',
  AppStringKey.waitingBoot: 'En attente du démarrage du boot…',
  AppStringKey.orbSessionsTitle: '{name} — sessions',
  AppStringKey.couldNotListDirectoriesGeneric:
      'Impossible de lister les répertoires.',
  AppStringKey.copiedMessage: 'Message copié.',
  AppStringKey.compacting: 'Compactage…',
  AppStringKey.compactedContext: 'Contexte compacté',
  AppStringKey.copySummary: 'Copier le résumé',
  AppStringKey.costLabel: 'Coût {value}',
  AppStringKey.hostLabel: 'Hôte',
  AppStringKey.orbLabel: 'Orb {name}',
  AppStringKey.noMatchingCommand: 'Aucune commande correspondante',
  AppStringKey.noMatchingMention: 'Aucune mention correspondante',
  AppStringKey.sentCommand: '« /{name} » envoyé à la session.',
  AppStringKey.couldNotRunCommand: 'Impossible d’exécuter /{name}.',
  AppStringKey.couldNotRunCommandDetail:
      'Impossible d’exécuter /{name} ({detail}).',
  AppStringKey.modelSet: 'Modèle défini à {name}.',
  AppStringKey.agentSet: 'Agent défini à {name}.',
  AppStringKey.switchModel: 'Changer de modèle',
  AppStringKey.switchAgent: 'Changer d’agent',
  AppStringKey.switchVariant: 'Changer de variante',
  AppStringKey.activateSkill: 'Activer une compétence',
  AppStringKey.skillActivated: 'Compétence activée : {name}.',
  AppStringKey.sideAnswer: 'Réponse secondaire',
  AppStringKey.reloadedConfig: 'Configuration rechargée.',
  AppStringKey.notAvailable: 'Non disponible depuis cet écran.',
  AppStringKey.noConnectable: 'Aucune intégration connectable.',
  AppStringKey.connectIntegration: 'Connecter une intégration',
  AppStringKey.connectTitle: 'Connexion',
  AppStringKey.noAssistantToCopy: 'Aucun message assistant à copier.',
  AppStringKey.copiedLastAssistant: 'Dernier message assistant copié.',
  AppStringKey.commandsTitle: 'Commandes',
  AppStringKey.themeNotAvailable:
      'Le thème n’est pas disponible depuis cet écran.',
  AppStringKey.themeSet: 'Thème défini à {name}.',
  AppStringKey.debugTitle: 'Débogage',
  AppStringKey.serviceLabel: 'Service :',
  AppStringKey.nothingRunning: 'Rien ne fonctionne.',
  AppStringKey.stopRequested: 'Arrêt demandé.',
  AppStringKey.couldNotLoad: 'Impossible de charger.',
  AppStringKey.couldNotLoadDetail: 'Impossible de charger ({detail}).',
  AppStringKey.unavailable: 'indisponible',
  AppStringKey.currentSuffix: ' (actuel)',
  AppStringKey.customBadge: 'perso',
  AppStringKey.questionNumber: 'Question {number}',
  AppStringKey.settled: 'terminé',
  AppStringKey.dead: 'mort',
  AppStringKey.tokensInOutReasoning:
      'tokens entrées {input} · sorties {output} · raisonnement {reasoning}',
  AppStringKey.attempt: 'essai',
  AppStringKey.attemptsPlural: 'essais',
  AppStringKey.forkedSession: 'Session forkée en {name}.',
  AppStringKey.renamedSession: 'Session renommée.',
  AppStringKey.workingDirectory: 'Répertoire de travail : {dir}.',
  AppStringKey.switchTheme: 'Changer de thème',
  AppStringKey.statusLabel: 'statut {status}',
  AppStringKey.dockerNoContainers: 'Aucun conteneur.',
  AppStringKey.dockerCouldNotLoadList:
      'Impossible de charger la liste des conteneurs.',
  AppStringKey.dockerCouldNotListContainers:
      'Le pont n’a pas pu lister les conteneurs (statut {status}).',
  AppStringKey.dockerCouldNotListCompose:
      'Le pont n’a pas pu lister les projets compose (statut {status}).',
  AppStringKey.dockerCouldNotLoadCompose:
      'Impossible de charger les projets compose.',
  AppStringKey.dockerLoadingCompose: 'Chargement des projets compose…',
  AppStringKey.dockerNoComposeProjects: 'Aucun projet compose détecté.',
  AppStringKey.dockerSectionContainers: 'Conteneurs',
  AppStringKey.dockerSectionCompose: 'Projets Compose',
  AppStringKey.dockerStateCreated: 'créé',
  AppStringKey.dockerStateRunning: 'en cours',
  AppStringKey.dockerStatePaused: 'en pause',
  AppStringKey.dockerStateRestarting: 'redémarrage',
  AppStringKey.dockerStateExited: 'arrêté',
  AppStringKey.dockerStateRemoving: 'suppression',
  AppStringKey.dockerStateDead: 'mort',
  AppStringKey.dockerActionStart: 'Démarrer',
  AppStringKey.dockerActionStop: 'Arrêter',
  AppStringKey.dockerActionRestart: 'Redémarrer',
  AppStringKey.dockerActionVerbStart: 'démarrer',
  AppStringKey.dockerActionVerbStop: 'arrêter',
  AppStringKey.dockerActionVerbRestart: 'redémarrer',
  AppStringKey.dockerNotRunning: 'Non démarré',
  AppStringKey.dockerMetrics: 'Métriques',
  AppStringKey.dockerLoadMetrics: 'Charger les métriques',
  AppStringKey.dockerRefreshMetrics: 'Actualiser les métriques',
  AppStringKey.dockerCpu: 'CPU',
  AppStringKey.dockerMemory: 'Mémoire',
  AppStringKey.dockerNetwork: 'Réseau',
  AppStringKey.dockerInspect: 'Inspect',
  AppStringKey.dockerLoadInspect: 'Charger l’inspect',
  AppStringKey.dockerRefreshInspect: 'Actualiser l’inspect',
  AppStringKey.dockerPorts: 'Ports',
  AppStringKey.dockerVolumes: 'Volumes',
  AppStringKey.dockerNetworks: 'Réseaux',
  AppStringKey.dockerEnvironment: 'Environnement',
  AppStringKey.dockerCommand: 'Commande',
  AppStringKey.dockerLogs: 'Journaux',
  AppStringKey.dockerShowPassword: 'Afficher le mot de passe',
  AppStringKey.dockerHidePassword: 'Masquer le mot de passe',
  AppStringKey.dockerUnknown: 'Inconnu',
  AppStringKey.dockerNone: 'Aucun',
  AppStringKey.dockerCouldNotLoadMetrics:
      'Impossible de charger les métriques.',
  AppStringKey.dockerCouldNotLoadMetricsStatus:
      'Impossible de charger les métriques (statut {status}).',
  AppStringKey.dockerCouldNotLoadInspect: 'Impossible de charger l’inspect.',
  AppStringKey.dockerCouldNotLoadInspectStatus:
      'Impossible de charger l’inspect (statut {status}).',
  AppStringKey.dockerCouldNotAction: 'Impossible de {verb} le conteneur.',
  AppStringKey.dockerCouldNotActionStatus:
      'Impossible de {verb} le conteneur (statut {status})',
  AppStringKey.composeStartAll: 'Tout démarrer',
  AppStringKey.composeStopAll: 'Tout arrêter',
  AppStringKey.composeDownAll: 'Tout down',
  AppStringKey.composePullAll: 'Tout récupérer',
  AppStringKey.composeVolumesNetworks: 'Volumes et réseaux',
  AppStringKey.composeRefreshVolumesNetworks: 'Actualiser volumes et réseaux',
  AppStringKey.composeMore: 'Plus…',
  AppStringKey.composeUpCount: '{running}/{total} démarrés',
  AppStringKey.composeDownTitleProject: 'Down de ce projet compose ?',
  AppStringKey.composeDownTitleService: 'Down du service « {service} » ?',
  AppStringKey.composeDownBodyProject:
      '« {project} » sera arrêté et ses conteneurs et réseaux retirés. '
      'Les volumes sont conservés.',
  AppStringKey.composeDownBodyService:
      'Le service « {service} » sera arrêté et ses conteneurs et réseaux '
      'retirés. Les volumes sont conservés.',
  AppStringKey.composePruneTitle: 'Nettoyer ce projet compose ?',
  AppStringKey.composePruneBody:
      'Les volumes et réseaux inutilisés de « {project} » seront retirés. '
      'Seuls les volumes et réseaux inutilisés de ce projet sont retirés.',
  AppStringKey.composeCouldNotLoadResources:
      'Impossible de charger les volumes et réseaux.',
  AppStringKey.composeCouldNotLoadResourcesStatus:
      'Impossible de charger les volumes et réseaux (statut {status}).',
  AppStringKey.composeCouldNotAction: 'Impossible de {verb}{service}.',
  AppStringKey.composeCouldNotActionStatus:
      'Impossible de {verb}{service} (statut {status})',
  AppStringKey.composeActionVerbUp: 'démarrer',
  AppStringKey.composeActionVerbStop: 'arrêter',
  AppStringKey.composeActionVerbDown: 'down',
  AppStringKey.composeActionVerbRecreate: 'recréer',
  AppStringKey.composeActionVerbPull: 'récupérer',
  AppStringKey.composeActionVerbPrune: 'nettoyer',
  AppStringKey.dockerFilterLogs: 'Filtrer les journaux…',
  AppStringKey.dockerNoLogOutput: 'Aucune sortie de journal.',
  AppStringKey.dockerLogsUnavailable: 'Journaux indisponibles',
  AppStringKey.dockerLogsUnavailableStatus:
      'Journaux indisponibles (statut {status})',
  AppStringKey.tunnelNoBridge: 'Aucun pont configuré.',
  AppStringKey.tunnelLoading: 'Chargement du statut du tunnel…',
  AppStringKey.tunnelCouldNotLoad: 'Impossible de charger le statut du tunnel.',
  AppStringKey.tunnelCouldNotReport:
      'Le pont n’a pas pu signaler le tunnel (statut {status}).',
  AppStringKey.tunnelCouldNotRecheck: 'Impossible de revérifier le tunnel.',
  AppStringKey.tunnelCouldNotRecheckStatus:
      'Impossible de revérifier le tunnel (statut {status}).',
  AppStringKey.tunnelCouldNotDaemon: 'Impossible de {verb} Tailscale.',
  AppStringKey.tunnelCouldNotDaemonStatus:
      'Impossible de {verb} Tailscale (statut {status}).',
  AppStringKey.tunnelNotConfigured: 'Cet hôte n’exécute pas de tunnel.',
  AppStringKey.tunnelStatusUp: 'Tunnel actif',
  AppStringKey.tunnelStatusNotInstalled: 'Tailscale non installé',
  AppStringKey.tunnelStatusInstalledNotRunning:
      'Tailscale installé, daemon non démarré',
  AppStringKey.tunnelStatusRunningNotConnected:
      'Tailscale démarré, non connecté',
  AppStringKey.tunnelStatusDown: 'Tunnel arrêté',
  AppStringKey.tunnelHintConnected: 'connecté au tailnet',
  AppStringKey.tunnelStatusLine: '{status} · {hint}',
  AppStringKey.tunnelHintNotInstalled:
      'installez Tailscale pour activer l’accès distant',
  AppStringKey.tunnelHintInstalledNotRunning:
      'démarrez le daemon Tailscale pour activer l’accès distant',
  AppStringKey.tunnelHintRunningNotConnected:
      'connectez-vous au tailnet pour activer l’accès distant',
  AppStringKey.tunnelMagicDns: 'MagicDNS : {value}',
  AppStringKey.tunnelTailnetIp: 'IP du tailnet : {value}',
  AppStringKey.tunnelServe: 'Serve : {state}',
  AppStringKey.tunnelBridgeVersion: 'Version du pont : {version}',
  AppStringKey.tunnelRemoteAccess: 'Accès distant : {url} (serve actif)',
  AppStringKey.tunnelServeInactive:
      'L’accès distant n’est pas encore fronté — configurez la bordure '
      'serve avec Reconfigurer.',
  AppStringKey.tunnelCheckNow: 'Vérifier maintenant',
  AppStringKey.tunnelStart: 'Démarrer Tailscale',
  AppStringKey.tunnelStop: 'Arrêter Tailscale',
  AppStringKey.tunnelReconfigure: 'Reconfigurer',
  AppStringKey.tunnelStopTitle: 'Arrêter Tailscale ?',
  AppStringKey.tunnelStopBody:
      'Cela n’arrête que le daemon Tailscale — le pont et l’application '
      'continuent de fonctionner, et le mode local n’est pas affecté. Le '
      'tailnet tombe avec le daemon : l’accès distant s’arrête jusqu’à ce '
      'que Tailscale redémarre. L’arrêt peut demander une élévation.',
  AppStringKey.tunnelDiagnosticCliMissing: 'CLI Tailscale introuvable. Installez Tailscale, puis vérifiez de nouveau.',
  AppStringKey.tunnelDiagnosticMalformed:
      'La sonde Tailscale a renvoyé une sortie incompréhensible. Vérifiez '
      'l’installation de Tailscale, puis vérifiez de nouveau.',
  AppStringKey.tunnelDiagnosticNonzero: 'La sonde Tailscale a échoué. Démarrez Tailscale, puis vérifiez de nouveau.',
  AppStringKey.tunnelDiagnosticTimedOut:
      'La sonde Tailscale a expiré. Vérifiez que Tailscale fonctionne, '
      'puis vérifiez de nouveau.',
  AppStringKey.setupCannotReachBridge:
      'Impossible de joindre le pont — démarrez le serveur d’abord, puis '
      'relancez la configuration Tailscale.',
  AppStringKey.setupInstallFailed:
      'L’installation de Tailscale n’a pas été achevée. Installez '
      'Tailscale depuis tailscale.com/download (ou le gestionnaire de '
      'paquets de votre distribution), puis relancez la configuration.',
  AppStringKey.setupSignInFailed:
      'La connexion Tailscale n’a pas été achevée. Terminez-la dans le '
      'navigateur (ou exécutez `tailscale up` dans un terminal), puis '
      'relancez la configuration. Si le CLI Tailscale refuse l’accès, '
      'exécutez la correction unique : {command}',
  AppStringKey.setupGenericFailure:
      'La configuration de Tailscale n’a pas pu être achevée.',
  AppStringKey.setupDidNotSettle: 'La configuration n’a pas abouti.',
  AppStringKey.setupRemoteAccessLive: 'Accès distant actif',
  AppStringKey.setupOpenOnPhone: 'Ouvrez ceci sur votre téléphone :',
  AppStringKey.setupTailnetConfigured:
      'Le tailnet est configuré ; ouvrez le pont depuis votre téléphone '
      'via son URL de tailnet.',
  AppStringKey.setupInstallTitle: 'Installer Tailscale ?',
  AppStringKey.setupInstallBody:
      'Tailscale n’a pas été détecté sur cette machine. L’accès distant '
      'fonctionne sur votre tailnet privé : l’application peut '
      'l’installer, ouvrir la connexion dans votre navigateur et '
      'configurer le reste automatiquement. Vous pouvez aussi passer — '
      'l’application reste entièrement utilisable en mode local, et vous '
      'pourrez configurer cela plus tard depuis Paramètres.',
  AppStringKey.setupLater: 'Plus tard',
  AppStringKey.setupInstall: 'Installer',
  AppStringKey.setupSettingUpTitle: 'Configuration de Tailscale',
  AppStringKey.setupSettingUpBody:
      'Installation, puis la connexion s’ouvre dans votre navigateur — '
      'connectez-vous et l’application configure le reste.',
  AppStringKey.save: 'Enregistrer',
  AppStringKey.tailscaleExplainerTitle:
      'Tailscale est requis pour l’accès distant',
  AppStringKey.tailscaleExplainerBody:
      'Cette application se connecte à votre ordinateur hôte via votre '
      'tailnet privé. Tailscale doit être installé et connecté sur cet '
      'ordinateur — l’application ne peut pas l’installer à votre place. '
      'Il doit aussi être installé et connecté sur cet appareil pour '
      'atteindre le tailnet. Installez Tailscale sur l’hôte et sur cet '
      'appareil, connectez-les à votre tailnet, puis ajoutez l’URL de '
      'tailnet comme profil de pont ci-dessous.',
  AppStringKey.tailscaleExplainerGotIt: 'Compris',
  AppStringKey.profileRenameTitle: 'Renommer le profil',
  AppStringKey.profileNameLabel: 'Nom',
  AppStringKey.profileDeleteTitle: 'Supprimer le profil ?',
  AppStringKey.profileDeleteBody:
      'Ceci supprime le profil de pont « {name} ». Irréversible.',
  AppStringKey.profileSwitchFailed:
      'Impossible de joindre « {name} » — on reste sur le profil actuel.',
  AppStringKey.profileNameFieldLabel: 'Nom du profil',
  AppStringKey.profileUrlFieldLabel: 'URL du tailnet',
  AppStringKey.profileUrlHelper:
      'L’URL de serve de l’hôte sur votre tailnet '
      '(https://<hôte>.<tailnet>.ts.net). Ajoutez un nom existant pour '
      'mettre à jour son URL.',
  AppStringKey.profileAdd: 'Ajouter un profil',
  AppStringKey.profileNone: 'Aucun profil de pont pour le moment.',
  AppStringKey.profileLastUsed: 'Dernier utilisé',
  AppStringKey.profileSwitchTooltip: 'Basculer vers ce profil',
  AppStringKey.profileMarkLastUsed: 'Marquer comme dernier utilisé',
  AppStringKey.profileRename: 'Renommer',
  AppStringKey.profileDelete: 'Supprimer',
  AppStringKey.profileSwitchAction: 'Basculer',
  AppStringKey.profileHistoryAction: 'Historique',
  AppStringKey.profileEditAction: 'Modifier',
  AppStringKey.notifyPermissionAsked: 'Permission demandée',
  AppStringKey.notifyTurnEnded: 'Tour terminé',
  AppStringKey.notifyDockerContainer: 'Conteneur Docker arrêté ou en échec',
  AppStringKey.quietHoursEnabled: 'Supprimer les push',
  AppStringKey.quietHoursTitle: 'Heures de silence',
  AppStringKey.pushSetupTitle: 'Push sur cet appareil',
  AppStringKey.quietHoursFrom: 'De (HH:mm)',
  AppStringKey.quietHoursTo: 'À (HH:mm)',
  AppStringKey.quietHoursTimezone: 'Fuseau',
  AppStringKey.soundEvents: 'Son sur les événements de session (bureau)',
  AppStringKey.firebaseNotConfigured: 'Projet Firebase : non configuré.',
  AppStringKey.firebaseInvalid:
      'Projet Firebase : la valeur enregistrée n’est pas valide.',
  AppStringKey.firebaseConfigured: 'Projet Firebase : {projectId}.',
  AppStringKey.firebaseInvalidProblem:
      'Ce n’est pas un google-services.json valide.',
  AppStringKey.firebaseHelper:
      'Collez le JSON depuis la console Firebase (application Android) ; '
      'il configure les push sur cet appareil uniquement.',
  AppStringKey.serviceAccountNotConfigured:
      'Compte de service : non configuré.',
  AppStringKey.serviceAccountConfigured: 'Compte de service : {email}.',
  AppStringKey.serviceAccountEmptyProblem:
      'Collez d’abord le JSON du compte de service.',
  AppStringKey.serviceAccountInvalidProblem:
      'Ce n’est pas un JSON de compte de service valide.',
  AppStringKey.serviceAccountWriteProblem:
      'Impossible d’écrire le fichier du compte de service.',
  AppStringKey.serviceAccountHelper:
      'Collez le JSON depuis la console Firebase (Paramètres du projet → '
      'Comptes de service) ; il est enregistré sur cet hôte et permet au '
      'pont d’envoyer les push.',
  AppStringKey.modeChoiceHeading: 'Comment voulez-vous démarrer ?',
  AppStringKey.modeChoiceSubtitle:
      'Votre choix sera présélectionné au prochain lancement.',
  AppStringKey.modeServer: 'Serveur',
  AppStringKey.modeClient: 'Client',
  AppStringKey.modeServerSubtitle:
      'Héberger le pont sur cette machine (localhost uniquement, accès '
      'distant via le tunnel).',
  AppStringKey.modeClientSubtitle:
      'Se connecter à un pont à l’URL du tunnel depuis Paramètres.',
  AppStringKey.modeStart: 'Démarrer',
  AppStringKey.bridgeDownStopped:
      'Le pont a cessé de répondre. Relancez-le pour continuer.',
  AppStringKey.bridgeDownRelaunchFailed:
      'Le pont n’a pas pu être relancé : {error}',
  AppStringKey.bridgeDownRestartExhausted:
      'Le pont n’a pas pu être redémarré après {attempts} tentatives : {error}',
  AppStringKey.bridgeRespawning:
      'Le pont s’est arrêté. Redémarrage (tentative {attempt}/{max})…',
  AppStringKey.bridgeRestarted: 'Pont redémarré (tentative {attempt}/{max})',
  AppStringKey.relaunchBridge: 'Relancer le pont',
  AppStringKey.connectionConnected: 'Pont connecté',
  AppStringKey.connectionDisconnected: 'Pont déconnecté',
  AppStringKey.connectionConnecting: 'Connexion au pont…',
  AppStringKey.clipboardWindowsUnsupported:
      'Le collage d’image n’est pas encore pris en charge sous Windows — '
      'joignez l’image comme fichier.',
  AppStringKey.clipboardNeedsWlPaste:
      'Le collage d’image du presse-papiers nécessite wl-paste '
      '(sudo apt install wl-clipboard).',
  AppStringKey.clipboardNeedsXclip:
      'Le collage d’image du presse-papiers nécessite xclip '
      '(sudo apt install xclip).',
  AppStringKey.helpAlso: ' (aussi {aliases})',
  AppStringKey.tailscaleInstallReason:
      'installer Tailscale (le service système tailscale)',
  AppStringKey.settingsGeneral: 'Général',
  AppStringKey.settingsConnection: 'Connexion',
  AppStringKey.settingsNotifications: 'Notifications',
  AppStringKey.languageSwitchTitle: 'Langue modifiée',
  AppStringKey.languageSwitchBody:
      'L’application est partiellement traduite jusqu’au prochain lancement. '
      'Relancez l’application maintenant pour appliquer la nouvelle langue '
      'partout.',
  AppStringKey.languageSwitchRelaunch: 'Relancer l’application',
  AppStringKey.languageSwitchContinue: 'Continuer avec la langue partielle',
};

/// Localized lookup and formatting for one [AppLocale].
class AppLocalizations {
  const AppLocalizations(this.locale);

  final AppLocale locale;

  /// The key set covered by the English table (issue #788 parity audit).
  static Set<AppStringKey> get englishKeys => _english.keys.toSet();

  /// The key set covered by the French table (issue #788 parity audit).
  static Set<AppStringKey> get frenchKeys => _french.keys.toSet();

  /// The string for [key] in [locale], falling back to English when the
  /// locale has no entry (English itself is the complete table).
  String t(AppStringKey key) => locale == AppLocale.french
      ? (_french[key] ?? _english[key]!)
      : _english[key]!;

  bool get isFrench => locale == AppLocale.french;

  /// [t] with `{name}` placeholders replaced from [values].
  String fmt(AppStringKey key, Map<String, Object?> values) {
    var out = t(key);
    for (final entry in values.entries) {
      out = out.replaceAll('{${entry.key}}', '${entry.value}');
    }
    return out;
  }

  String sessionCount(int count) =>
      count == 1 ? '1 session' : '${formatNumber(count)} sessions';

  String sessionCountActive(int count, int active) {
    final word = isFrench ? (active == 1 ? 'actif' : 'actifs') : 'active';
    return count == 1
        ? '1 session (${formatNumber(active)} $word)'
        : '${formatNumber(count)} sessions (${formatNumber(active)} $word)';
  }

  String attempts(int attempts) =>
      '${formatNumber(attempts)} ${attempts == 1 ? t(AppStringKey.attempt) : t(AppStringKey.attemptsPlural)}';

  String turnCount(int count) =>
      '${formatNumber(count)} ${count == 1 ? t(AppStringKey.turn) : t(AppStringKey.turns)}';

  String findCount(int current, int total) => isFrench
      ? '${formatNumber(current)} sur ${formatNumber(total)}'
      : '${formatNumber(current)} of ${formatNumber(total)}';

  String unreachableOrStatus(int statusCode) =>
      statusCode == 0 ? t(AppStringKey.unreachable) : '$statusCode';

  String actionWord(bool positive) => positive
      ? (isFrench ? 'archiver' : 'archive')
      : (isFrench ? 'désarchiver' : 'unarchive');

  String pinActionWord(bool pinning) => pinning
      ? (isFrench ? 'épingler' : 'pin')
      : (isFrench ? 'détacher' : 'unpin');

  /// Money with exactly four fractional digits, locale decimal separator.
  String money(double value) {
    final decimal = locale == AppLocale.french ? ',' : '.';
    final fixed = value.toStringAsFixed(4);
    final parts = fixed.split('.');
    return '${formatNumber(int.parse(parts[0]))}$decimal${parts[1]}';
  }

  String detailTokens(int input, int output, int reasoning) =>
      fmt(AppStringKey.tokensInOutReasoning, {
        'input': formatNumber(input),
        'output': formatNumber(output),
        'reasoning': formatNumber(reasoning),
      });

  String dockerState(DockerState state) => switch (state) {
    DockerState.created => t(AppStringKey.dockerStateCreated),
    DockerState.running => t(AppStringKey.dockerStateRunning),
    DockerState.paused => t(AppStringKey.dockerStatePaused),
    DockerState.restarting => t(AppStringKey.dockerStateRestarting),
    DockerState.exited => t(AppStringKey.dockerStateExited),
    DockerState.removing => t(AppStringKey.dockerStateRemoving),
    DockerState.dead => t(AppStringKey.dockerStateDead),
  };

  String dockerActionLabel(DockerAction action) => switch (action) {
    DockerAction.start => t(AppStringKey.dockerActionStart),
    DockerAction.stop => t(AppStringKey.dockerActionStop),
    DockerAction.restart => t(AppStringKey.dockerActionRestart),
  };

  String dockerActionVerb(DockerAction action) => switch (action) {
    DockerAction.start => t(AppStringKey.dockerActionVerbStart),
    DockerAction.stop => t(AppStringKey.dockerActionVerbStop),
    DockerAction.restart => t(AppStringKey.dockerActionVerbRestart),
  };

  String composeActionVerb(ComposeAction action) => switch (action) {
    ComposeAction.up => t(AppStringKey.composeActionVerbUp),
    ComposeAction.stop => t(AppStringKey.composeActionVerbStop),
    ComposeAction.down => t(AppStringKey.composeActionVerbDown),
    ComposeAction.recreate => t(AppStringKey.composeActionVerbRecreate),
    ComposeAction.pull => t(AppStringKey.composeActionVerbPull),
    ComposeAction.prune => t(AppStringKey.composeActionVerbPrune),
  };

  String composeActionLabel(ComposeAction action) => switch (action) {
    ComposeAction.up => isFrench ? 'Démarrer' : 'Start',
    ComposeAction.stop => isFrench ? 'Arrêter' : 'Stop',
    ComposeAction.down => 'Down',
    ComposeAction.recreate => isFrench ? 'Recréer' : 'Recreate',
    ComposeAction.pull => isFrench ? 'Récupérer' : 'Pull',
    ComposeAction.prune => isFrench ? 'Nettoyer' : 'Prune',
  };

  String composeUpCount(int running, int total) => fmt(
    AppStringKey.composeUpCount,
    {'running': formatNumber(running), 'total': formatNumber(total)},
  );

  /// A percentage metric, or `Unknown` when absent (never a fabricated zero).
  String formatPercent(double? value) {
    if (value == null) return t(AppStringKey.dockerUnknown);
    final fixed = value.toStringAsFixed(2);
    final trimmed = fixed.contains('.')
        ? fixed.replaceFirst(RegExp(r'\.?0+$'), '')
        : fixed;
    return '${formatNumber(double.parse(trimmed))}${isFrench ? ' %' : '%'}';
  }

  String formatBytes(int? bytes) {
    if (bytes == null) return t(AppStringKey.dockerUnknown);
    if (bytes < 1024) return '${formatNumber(bytes)} B';
    const units = ['KiB', 'MiB', 'GiB', 'TiB'];
    var value = bytes.toDouble();
    var unit = -1;
    do {
      value /= 1024;
      unit++;
    } while (value >= 1024 && unit < units.length - 1);
    final fixed = value.toStringAsFixed(value >= 100 ? 0 : 2);
    final trimmed = fixed.contains('.')
        ? fixed.replaceFirst(RegExp(r'\.?0+$'), '')
        : fixed;
    return '${formatNumber(double.parse(trimmed))} ${units[unit]}';
  }

  String formatInspectList(List<String> values, [String separator = '; ']) =>
      values.isEmpty ? t(AppStringKey.dockerNone) : values.join(separator);

  String tunnelStatusLabel(TunnelStatus status) => switch (status) {
    TunnelStatus.connected => t(AppStringKey.tunnelStatusUp),
    TunnelStatus.notInstalled => t(AppStringKey.tunnelStatusNotInstalled),
    TunnelStatus.installedNotRunning => t(
      AppStringKey.tunnelStatusInstalledNotRunning,
    ),
    TunnelStatus.runningNotConnected => t(
      AppStringKey.tunnelStatusRunningNotConnected,
    ),
    TunnelStatus.notConfigured => t(AppStringKey.tunnelStatusDown),
  };

  String tunnelHint(TunnelStatus status, String? tailnetIp) => switch (status) {
    TunnelStatus.connected => fmt(
      AppStringKey.tunnelHintConnected,
      {},
    ).replaceFirst(RegExp(r'\s*$'), tailnetIp == null ? '' : ' ($tailnetIp)'),
    TunnelStatus.notInstalled => t(AppStringKey.tunnelHintNotInstalled),
    TunnelStatus.installedNotRunning => t(
      AppStringKey.tunnelHintInstalledNotRunning,
    ),
    TunnelStatus.runningNotConnected => t(
      AppStringKey.tunnelHintRunningNotConnected,
    ),
    TunnelStatus.notConfigured => '',
  };

  String daemonVerb(bool start) => start
      ? t(AppStringKey.dockerActionVerbStart)
      : t(AppStringKey.dockerActionVerbStop);

  String diagnosticGuidance(TunnelDiagnosticCategory category) =>
      switch (category) {
        TunnelDiagnosticCategory.cliMissing => t(
          AppStringKey.tunnelDiagnosticCliMissing,
        ),
        TunnelDiagnosticCategory.malformedOutput => t(
          AppStringKey.tunnelDiagnosticMalformed,
        ),
        TunnelDiagnosticCategory.nonzeroExit => t(
          AppStringKey.tunnelDiagnosticNonzero,
        ),
        TunnelDiagnosticCategory.timedOut => t(
          AppStringKey.tunnelDiagnosticTimedOut,
        ),
      };

  String _pad(int value) => value.toString().padLeft(2, '0');

  /// `2026-12-26` in English, `26/12/2026` in French.
  String formatDate(DateTime when) => locale == AppLocale.french
      ? '${_pad(when.day)}/${_pad(when.month)}/${when.year}'
      : '${when.year}-${_pad(when.month)}-${_pad(when.day)}';

  /// 24-hour `14:05` in both locales (no AM/PM in either).
  String formatTime(DateTime when) => '${_pad(when.hour)}:${_pad(when.minute)}';

  String formatDateTime(DateTime when) =>
      '${formatDate(when)} ${formatTime(when)}';

  /// Groups thousands with `,` / decimal `.` in English and with a narrow
  /// no-break space / decimal `,` in French. Integers stay integers.
  String formatNumber(num value) {
    final separator = locale == AppLocale.french ? '\u202f' : ',';
    final decimal = locale == AppLocale.french ? ',' : '.';
    final sign = value < 0 ? '-' : '';
    final absolute = value.abs();
    final integerPart = absolute.truncate().toString();
    final buffer = StringBuffer();
    for (var i = 0; i < integerPart.length; i++) {
      if (i > 0 && (integerPart.length - i) % 3 == 0) buffer.write(separator);
      buffer.write(integerPart[i]);
    }
    if (absolute != absolute.truncate()) {
      buffer.write(decimal);
      // Keep the fractional digits the caller supplied (no rounding beyond
      // the printed representation).
      final fraction = absolute.toString().split('.').last;
      buffer.write(fraction);
    }
    return '$sign$buffer';
  }
}
