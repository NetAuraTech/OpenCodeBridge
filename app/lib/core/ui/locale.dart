/// The app's locale infrastructure (issue #784, spec #765): the EN/FR
/// choice persisted in Settings (like the theme), a localized string lookup,
/// and locale-aware date/time/number formatting. English is the fallback:
/// an unknown or missing stored value, and any key without a French entry,
/// answers in English — never blank.
///
/// Client-half only (ADR-0011): the bridge stays plain Dart and never
/// localizes. Presentation migration beyond the shell and main screens
/// belongs to #785–#787; this module is the seam they build on.
import '../../sessions/model/cost_aggregate.dart';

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
  afkAgent,
  tunnel,
  about,
  noBridgeConfigured,
  // Sessions domain (#785).
  costs,
  noSearchMatches,
  noArchivedSessions,
  noSessionsYet,
  creating,
  newProject,
  active,
  archived,
  all,
  waiting,
  idle,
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
  sessionCosts,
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
  sharedBaseImage,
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
  couldNotLoadOrbSessions,
  noSessionsOnOrb,
  // Cost aggregates (#785).
  csvCopied,
  noSessionsToAggregate,
  loadingCosts,
  couldNotLoadCosts,
  total,
  exportCsv,
  topExpensive,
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
  periodDay,
  periodWeek,
  periodMonth,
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
  AppStringKey.afkAgent: 'AFK agent',
  AppStringKey.tunnel: 'Tunnel',
  AppStringKey.about: 'About',
  AppStringKey.noBridgeConfigured:
      'No bridge configured. Set the tunnel URL in Settings.',
  AppStringKey.costs: 'Costs',
  AppStringKey.noSearchMatches: 'No sessions match your search.',
  AppStringKey.noArchivedSessions: 'No archived sessions yet.',
  AppStringKey.noSessionsYet: 'No sessions yet.',
  AppStringKey.creating: 'Creating…',
  AppStringKey.newProject: 'New project',
  AppStringKey.active: 'Active',
  AppStringKey.archived: 'Archived',
  AppStringKey.all: 'All',
  AppStringKey.waiting: 'Waiting',
  AppStringKey.idle: 'Idle',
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
  AppStringKey.sessionCosts: 'Session costs',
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
  AppStringKey.rebuildImage: 'Rebuild image',
  AppStringKey.sharedBaseImage: 'Shared base image',
  AppStringKey.noOrbsYet: 'No orbs yet.',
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
  AppStringKey.imageRebuildFinished: 'Image rebuild finished.',
  AppStringKey.imageRebuilt: 'Image rebuilt: {tag}',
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
  AppStringKey.couldNotRebuildImage: 'Could not rebuild the image.',
  AppStringKey.couldNotLoadOrbSessions:
      'Could not load the sessions (status {status}).',
  AppStringKey.noSessionsOnOrb: 'No sessions on this orb.',
  AppStringKey.csvCopied: 'Cost aggregates CSV copied to clipboard.',
  AppStringKey.noSessionsToAggregate: 'No sessions to aggregate.',
  AppStringKey.loadingCosts: 'Loading cost aggregates…',
  AppStringKey.couldNotLoadCosts: 'Could not load session costs.',
  AppStringKey.total: 'Total',
  AppStringKey.exportCsv: 'Export CSV',
  AppStringKey.topExpensive: 'Top expensive sessions',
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
  AppStringKey.periodDay: 'Day',
  AppStringKey.periodWeek: 'Week',
  AppStringKey.periodMonth: 'Month',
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
  AppStringKey.afkAgent: 'Agent AFK',
  AppStringKey.tunnel: 'Tunnel',
  AppStringKey.about: 'À propos',
  AppStringKey.noBridgeConfigured:
      'Aucun pont configuré. Définissez l’URL du tunnel dans Paramètres.',
  AppStringKey.costs: 'Coûts',
  AppStringKey.noSearchMatches:
      'Aucune session ne correspond à votre recherche.',
  AppStringKey.noArchivedSessions: 'Aucune session archivée pour le moment.',
  AppStringKey.noSessionsYet: 'Aucune session pour le moment.',
  AppStringKey.creating: 'Création…',
  AppStringKey.newProject: 'Nouveau projet',
  AppStringKey.active: 'Actives',
  AppStringKey.archived: 'Archivées',
  AppStringKey.all: 'Toutes',
  AppStringKey.waiting: 'En attente',
  AppStringKey.idle: 'Inactives',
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
  AppStringKey.sessionCosts: 'Coûts des sessions',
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
  AppStringKey.rebuildImage: 'Reconstruire l’image',
  AppStringKey.sharedBaseImage: 'Image de base partagée',
  AppStringKey.noOrbsYet: 'Aucun orb pour le moment.',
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
  AppStringKey.imageRebuildFinished: 'Reconstruction de l’image terminée.',
  AppStringKey.imageRebuilt: 'Image reconstruite : {tag}',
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
  AppStringKey.couldNotRebuildImage: 'Impossible de reconstruire l’image.',
  AppStringKey.couldNotLoadOrbSessions:
      'Impossible de charger les sessions (statut {status}).',
  AppStringKey.noSessionsOnOrb: 'Aucune session sur cet orb.',
  AppStringKey.csvCopied: 'CSV des coûts copié dans le presse-papiers.',
  AppStringKey.noSessionsToAggregate: 'Aucune session à agréger.',
  AppStringKey.loadingCosts: 'Chargement des coûts…',
  AppStringKey.couldNotLoadCosts:
      'Impossible de charger les coûts des sessions.',
  AppStringKey.total: 'Total',
  AppStringKey.exportCsv: 'Exporter CSV',
  AppStringKey.topExpensive: 'Sessions les plus coûteuses',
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
  AppStringKey.periodDay: 'Jour',
  AppStringKey.periodWeek: 'Semaine',
  AppStringKey.periodMonth: 'Mois',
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
};

/// Localized lookup and formatting for one [AppLocale].
class AppLocalizations {
  const AppLocalizations(this.locale);

  final AppLocale locale;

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

  String tokensLine(
    int input,
    int output,
    int reasoning,
    int cacheRead,
    int cacheWrite,
  ) => isFrench
      ? '${formatNumber(input)} entrées · ${formatNumber(output)} sorties · '
            '${formatNumber(reasoning)} raisonnement · '
            '${formatNumber(cacheRead)} cache lu · '
            '${formatNumber(cacheWrite)} cache écrit'
      : '${formatNumber(input)} in · ${formatNumber(output)} out · '
            '${formatNumber(reasoning)} reasoning · '
            '${formatNumber(cacheRead)} cache read · '
            '${formatNumber(cacheWrite)} cache write';

  String skippedCost(int skipped) => isFrench
      ? '${formatNumber(skipped)} coût${skipped == 1 ? '' : 's'} de session '
            'n’a pas pu être chargé et ${skipped == 1 ? 'est' : 'sont'} exclu${skipped == 1 ? '' : 's'}.'
      : '${formatNumber(skipped)} session cost${skipped == 1 ? '' : 's'} could not '
            'be loaded and ${skipped == 1 ? 'is' : 'are'} excluded.';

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

  String periodLabel(CostPeriod period) => switch (period) {
    CostPeriod.day => t(AppStringKey.periodDay),
    CostPeriod.week => t(AppStringKey.periodWeek),
    CostPeriod.month => t(AppStringKey.periodMonth),
  };

  String detailTokens(int input, int output, int reasoning) =>
      fmt(AppStringKey.tokensInOutReasoning, {
        'input': formatNumber(input),
        'output': formatNumber(output),
        'reasoning': formatNumber(reasoning),
      });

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
