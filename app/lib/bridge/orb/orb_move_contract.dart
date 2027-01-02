/// The orb domain's contract surface for the move-to-orb seam (v1.0.0, ticket
/// #463, ADR-0010 "Inter-domain dependencies are sanitized into contracts"):
/// the narrow type the **sessions** domain depends on to serve its
/// move-to-orb route, instead of the [OrbService] implementation. The
/// composition root injects the concrete ([OrbService] implements this type),
/// and the orb domain's cross-domain exception taxonomy (thrown by the orb
/// surface, caught by the sessions move-to-orb route and by the orb's own
/// HTTP surface) lives here — so a sibling domain imports the contract, never
/// the implementation.
///
/// **Why this seam breaks the orb↔sessions cycle (ticket #463).** The orb
/// domain already depends on the sessions domain's shared row composer
/// ([SessionRowComposer], `sessions/session_row.dart`) to build the session
/// rows it creates — the design-intended one-way `orb/ → sessions/` edge (that
/// module's own doc says so). Before this seam the sessions domain depended
/// back on the orb **implementation** (its move-to-orb route called
/// [OrbService.moveSessionToOrb] and caught the orb's error types), closing an
/// `sessions → orb → sessions` cycle. Depending on this contract instead — and
/// on the shared [SessionRowComposer] in the other direction — leaves the
/// inter-domain graph acyclic: `sessions → orb` is a contract (this module),
/// `orb → sessions` is the shared composer (a leaf both domains import).
library;

/// The host→orb move (issue #97, spec §2.5) — the one cross-domain seam the
/// sessions domain needs from the orb domain. [OrbService] implements it; the
/// composition root wires the concrete into the sessions move-to-orb route.
abstract interface class OrbMoveContract {
  /// Moves [session] (which must live on the host service) to the orb
  /// [orbName] within the session's project. Throws the orb domain's error
  /// types below (declared in this module) on refusal / not-found / boot /
  /// build / move / unavailability — the sessions route maps each to its
  /// status code.
  Future<void> moveSessionToOrb({
    required String session,
    required String orbName,
  });
}

/// The orb name is already taken in the project (spec §2.3, up-front
/// refusal).
class OrbNameTakenError implements Exception {
  const OrbNameTakenError(this.project, this.name);

  final String project;
  final String name;

  @override
  String toString() => 'OrbNameTakenError($project, $name)';
}

/// An up-front creation refusal (spec §2.3): a named refusal the bridge
/// answers 400 with `details`, so the app can show the clear message.
class OrbRefusalError implements Exception {
  const OrbRefusalError(this.code, this.message);

  /// The project checkout has no `origin` remote.
  static const String noRemote = 'no_remote';

  /// The project's `origin` remote is not a GitHub remote (the push channel
  /// is gh-backed, spec §3).
  static const String nonGithubRemote = 'non_github_remote';

  /// The project checkout's git identity (repo-local first, global fallback)
  /// lacks `user.name`/`user.email` (spec §3.1: the orb commits as the
  /// checkout identity).
  static const String missingGitIdentity = 'missing_git_identity';

  /// The orb is not wakeable: its state is not `stopped` (issue #97, spec
  /// §2.4).
  static const String notWakeable = 'not_wakeable';

  /// The project checkout cannot be resolved on the host (the move-to-orb's
  /// create, issue #97).
  static const String missingCheckout = 'missing_checkout';

  /// The orb is not running (the per-orb session create, issue #97).
  static const String notRunning = 'not_running';

  /// The orb is not updatable: its state is neither `running` nor `stopped`
  /// (the per-orb image update, issue #98, spec §2.8).
  static const String notUpdatable = 'not_updatable';

  /// The running orb is busy (an active session or a pending permission) —
  /// the update is never forced (issue #98, spec §2.8/§2.10.1).
  static const String updateBusy = 'update_busy';

  /// The orb's workspace volume is missing (the export, issue #98, spec
  /// §3.4): there is nothing to export.
  static const String missingWorkspace = 'missing_workspace';

  /// No orb with the `seed` name exists in the project (issue #100, spec
  /// §3.3).
  static const String seedNotFound = 'seed_not_found';

  /// The seed orb's branch was never pushed, so there is no remote state to
  /// clone from — its state is the default branch anyway (issue #100, spec
  /// §3.3).
  static const String seedNotPushed = 'seed_not_pushed';

  /// A `seed` was given but the targeting resolves to an existing orb —
  /// the seed only parameterizes a new orb's clone (issue #100, spec §3.3).
  static const String seedConflict = 'seed_conflict';

  /// The target orb cannot run a command — its boot died at the shell probe
  /// (`broken:shell`, issue #149, spec §6.8). [message] is the boot's own
  /// reason. The caller says "spawned, works nowhere": the orb exists, but no
  /// code task can land on it.
  static const String noShell = 'no_shell';

  /// The target orb already runs a task (issue #351): a second dispatch onto
  /// the same orb is refused up front instead of silently queued behind the
  /// running task (which would serialize "parallel" work onto one branch).
  /// [message] names the busy orb and the running task, and states the
  /// positive path (a distinct `orb` name, or wait for completion).
  static const String orbBusy = 'orb_busy';

  /// The bridge has no preset image pipeline wired (issue #853, spec
  /// #846): the spawn named an `image` (issue #853), a legacy orb's
  /// update migrates onto the project's image default with no preset
  /// store wired (issue #877), or a spawn names no image and the project
  /// carries no image default (issue #880, contract A — the refusal's
  /// preset list needs the tier readable), and the task service carries no
  /// preset store / image builder to resolve the descriptor and ensure the
  /// image. The composition root always wires both; a consumer that does
  /// not cannot serve the parameter.
  static const String imageUnavailable = 'image_unavailable';

  /// No image is present on the host for the throwaway container the
  /// state-dir clean (or the orphan workspace export) runs on (issue
  /// #881, contract B of spec #846): the all-in-one build path is retired,
  /// so the substrate is resolve-only — the orb's own image when readable,
  /// the mechanism base's tag when present — and a named refusal when
  /// neither resolves. The retirement builds no fallback image: the
  /// cleanup waits for a human (the refusal settles nothing — the volumes
  /// and the record stay until the substrate is readable again).
  static const String throwawayImageMissing = 'throwaway_image_missing';

  /// The legacy orb's own image reference (`Config.Image`) cannot be read
  /// (issue #881, contract B of spec #846): a legacy update with no image
  /// default recreates on the container's OWN image — the retired
  /// all-in-one image is never rebuilt and never replaced (spec story 29)
  /// — and an unreadable reference leaves nothing to recreate on. The
  /// refusal settles nothing: the orb keeps its image until the fact is
  /// readable again.
  static const String orbImageUnreadable = 'orb_image_unreadable';

  /// The refusal code (`no_remote`, `non_github_remote`,
  /// `missing_git_identity`, `not_wakeable`, `missing_checkout`,
  /// `not_running`, `not_updatable`, `update_busy`, `missing_workspace`,
  /// `seed_not_found`, `seed_not_pushed`, `seed_conflict`, `no_shell`,
  /// `orb_busy`, `image_unavailable`, `throwaway_image_missing`,
  /// `orb_image_unreadable`).
  final String code;

  /// The clear message for the app.
  final String message;

  @override
  String toString() => 'OrbRefusalError($code: $message)';
}

/// The orb's boot did not complete (issue #93): the container exited during
/// boot, the boot timed out, or the descriptor could not be read back.
/// [logTail] carries the last container-log lines for the failure UI.
class OrbBootError implements Exception {
  const OrbBootError(this.id, this.detail, this.logTail);

  /// The orb id the failed boot was for.
  final String id;

  /// What went wrong (the boot reason).
  final String detail;

  /// The last container-log lines (most recent last).
  final List<String> logTail;

  @override
  String toString() => 'OrbBootError($id: $detail)';
}

/// The orb id has no record — no labeled container (issue #97): the
/// lifecycle endpoints answer 404.
class OrbNotFoundError implements Exception {
  const OrbNotFoundError(this.id);

  final String id;

  @override
  String toString() => 'OrbNotFoundError($id)';
}

/// A single session could not be moved (its export or its import failed,
/// issue #97): [detail] is the CLI's error output — and for a failed
/// import, the staged export file's shape too (size and first/last bytes,
/// issue #137), since the CLI's bare schema errors describe only what the
/// file is not.
class OrbSessionMoveError implements Exception {
  const OrbSessionMoveError(this.session, this.detail);

  /// The session id the move failed on.
  final String session;

  /// The failure's detail: the CLI's error output (both channels for an
  /// import, the stderr for an export), with the staged file's shape
  /// appended when an import rejected it (issue #137).
  final String detail;

  @override
  String toString() => 'OrbSessionMoveError($session: $detail)';
}

/// The stop or a move cannot run: the host opencode CLI, the host sessions
/// service, the project checkout lookup, or the orb's password (issue #97)
/// is not available.
class OrbSessionsUnavailableError implements Exception {
  const OrbSessionsUnavailableError(this.detail);

  final String detail;

  @override
  String toString() => 'OrbSessionsUnavailableError($detail)';
}

/// The `docker build` for an orb image exited non-zero (spec §5.3): the
/// streamed build logs carry the reason.
class OrbImageBuildError implements Exception {
  const OrbImageBuildError(this.tag, this.exitCode);

  /// The tag the failed build was for.
  final String tag;

  /// The docker CLI's exit code.
  final int exitCode;

  @override
  String toString() => 'OrbImageBuildError($tag, exit $exitCode)';
}

/// The daemon refused to remove an orb image (issue #934's cleanup): the
/// image is in use (a container — running or stopped — references it), has
/// dependent child images, or the removal failed some other way. The
/// refusal carries the CLI's real error output so the cleanup surfaces it
/// instead of swallowing it (the ticket's own example: docker refusing
/// because an image is in use). Lives in the contract so the HTTP surface
/// maps it through the orb family's one adapter — 409
/// `image_delete_refused` naming the tag and the reason.
class OrbImageDeleteRefusedError implements Exception {
  const OrbImageDeleteRefusedError(this.tag, this.detail);

  /// The image tag the removal was refused on.
  final String tag;

  /// The docker CLI's error output (the real reason, verbatim).
  final String detail;

  @override
  String toString() => 'OrbImageDeleteRefusedError($tag: $detail)';
}

/// No image was resolved for the orb's create (spec #846 contract B, issue
/// #881; the spawn's twin, issue #880 contract A): the all-in-one build
/// path is retired, so the refusal is the caller's typed answer (issue
/// #841's window rule: it settles no record), carrying the preset tier's
/// available names so the caller answers it: name one (the spawn's `image`
/// parameter, the create's project image default), or bind one as the
/// project's image default (the app's Orbs tab wizard). There is no
/// implicit fallback image, and the retired all-in-one image is never
/// rebuilt. Lives in the contract so the orb service (create) and the task
/// service (spawn) throw the same type without a cycle — both resolve it
/// through the [OrbImageBuilder] re-export, and the HTTP surface maps it
/// to the named 400 (`image_required`) with the preset list.
class OrbImageRequiredError implements Exception {
  const OrbImageRequiredError(this.presets);

  /// The available preset names — the store's list order (sorted by name);
  /// empty when the tier holds none, and the refusal then names the create
  /// path instead of the list.
  final List<String> presets;

  @override
  String toString() => 'OrbImageRequiredError($presets)';
}
