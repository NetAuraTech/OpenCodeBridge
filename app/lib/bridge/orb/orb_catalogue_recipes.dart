/// The Catalogue's install recipes (spec #846, issue #851): one recipe per
/// Catalogue entry the app ships a mechanism for — the layer the generated
/// preset Dockerfile emits for a pick of the entry ([OrbPresetDockerfile]),
/// the build ARGs it pins, and the build-time pin enforcement.
///
/// A recipe is the catalogue entry's install mechanism, kept beside the
/// entry's pin (the Catalogue, [OrbCatalogue]): the descriptor picks the
/// entry by name, the recipe answers *how* it is installed and *which*
/// versions it pins. The v1 recipe is **node** (+npm) — the official
/// tarball install and the pin-check idiom mirrored from the shipped image
/// definition ([OrbEmbedded]'s node layer and its `RUN … grep -q` version
/// checks); the other catalogue entries' recipes land with their own
/// recipe tickets (python, go, mysql — #857/#858/#859), and a pick whose
/// entry carries no recipe yet is a named refusal, never a silently
/// dropped layer.
///
/// The pins are **not** carried here: a recipe names the ARGs it pins
/// ([OrbCatalogueRecipe.args]), and the generated Dockerfile resolves each
/// to its default from the embedded Dockerfile — the single source of
/// truth (issue #354), the same parse [OrbCatalogue.resolved] rides. A pin
/// that moves in the image definition moves the generated ARG with it:
/// there is no hand-maintained copy to drift.
library;

/// One Catalogue entry's install recipe: the layer the generated preset
/// Dockerfile emits for a pick of the entry, the ARGs it pins, and the
/// build-time pin enforcement.
class OrbCatalogueRecipe {
  const OrbCatalogueRecipe({
    required this.comment,
    required this.args,
    required this.install,
    required this.enforce,
  });

  /// The layer's header comment — the mechanism's description, the same
  /// wording the shipped image's layer carries (e.g. `node + npm (official
  /// tarball, exact version)`).
  final String comment;

  /// The build ARGs the recipe pins, in emission order: the entry's own
  /// pin ARG ([OrbCatalogueEntry.arg]) plus the companions its mechanism
  /// needs (the node recipe pins `NODE_VERSION` and `NPM_VERSION`). Each
  /// resolves to its default from the embedded Dockerfile at generation
  /// time (issue #354's single source).
  final List<String> args;

  /// The install instruction — the complete `RUN` block (comment-free; the
  /// generator adds the layer's header), verbatim into the generated
  /// Dockerfile. The `${ARG}` references are docker's own build-time
  /// expansion, never Dart interpolation.
  final String install;

  /// The build-time pin-enforcement checks, one per pinned ARG: the
  /// produced version is grepped against the pin, so a drift fails the
  /// build rather than shipping a drifted image (the shipped image's
  /// `RUN … grep -q` idiom, spec §5.1).
  final List<String> enforce;
}

/// The Catalogue's recipes, keyed by entry name: the recipe a preset's pick
/// of [entryName] generates its layer from, or `null` when the app carries
/// no recipe for the entry yet (the refusal [OrbPresetDockerfile] raises).
abstract class OrbCatalogueRecipes {
  /// The recipe for [entryName], or `null` when the entry carries none.
  static OrbCatalogueRecipe? recipeFor(String entryName) => _recipes[entryName];

  /// The v1 recipes — the entries whose mechanism the app ships. The node
  /// recipe is the first (issue #851's tracer bullet); the others land with
  /// their recipe tickets (#857 python, #858 go, #859 mysql).
  static const Map<String, OrbCatalogueRecipe> _recipes = {
    'node': OrbCatalogueRecipe(
      comment: 'node + npm (official tarball, exact version)',
      args: ['NODE_VERSION', 'NPM_VERSION'],
      // The shipped image's node layer, verbatim: the official tarball at
      // the pinned version, npm pinned beside it.
      install: r'''RUN set -eux; \
    curl -fsSL -o /tmp/node.tar.xz \
        "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz"; \
    tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1; \
    rm /tmp/node.tar.xz; \
    npm install -g --no-audit --no-fund "npm@${NPM_VERSION}"; \
    node --version; npm --version;''',
      // The shipped image's pin-check idiom (spec §5.1): the produced
      // version is grepped against the pin — a drift fails the build.
      enforce: [
        r'node --version | grep -q "v${NODE_VERSION}"',
        r'npm --version | grep -q "^${NPM_VERSION}$"',
      ],
    ),
  };
}
