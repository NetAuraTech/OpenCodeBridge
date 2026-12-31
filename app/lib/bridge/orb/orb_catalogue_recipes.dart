/// The Catalogue's install recipes (spec #846, issue #851): one recipe per
/// Catalogue entry the app ships a mechanism for — the layer the generated
/// preset Dockerfile emits for a pick of the entry ([OrbPresetDockerfile]),
/// the build ARGs it pins, and the build-time pin enforcement.
///
/// A recipe is the catalogue entry's install mechanism, kept beside the
/// entry's pin (the Catalogue, [OrbCatalogue]): the descriptor picks the
/// entry by name, the recipe answers *how* it is installed and *which*
/// versions it pins. The first recipe is **node** (+npm) — the official
/// tarball install and the pin-check idiom mirrored from the shipped image
/// definition ([OrbEmbedded]'s node layer and its `RUN … grep -q` version
/// checks); **mysql** landed with issue #859 (the 8.4 LTS minimal generic
/// tarball — the first recipe that installs into a preset image rather than
/// the shipped one); **python** landed with issue #857 (the
/// python-build-standalone install_only tarball — the second); **go**
/// landed with issue #858 (the official dl.google.com/go tarball with its
/// pinned sha256 — the third); **flutter** landed with issue #912 (the SDK
/// pinned to a git tag — the first recipe after the base slimming,
/// ADR-0017's sequencing: flutter first, the repo is a Flutter app), and a
/// pick whose entry carries no recipe yet is a named refusal, never a
/// silently dropped layer.
///
/// The pins are **not** carried here: a recipe names the ARGs it pins
/// ([OrbCatalogueRecipe.args]), and the generated Dockerfile resolves each
/// to its pin from the Catalogue's Dart constants — the single source
/// (ADR-0017 / issue #910: the base Dockerfile carries no catalogue-entry
/// ARGs, so #354's embedded-Dockerfile parse is deprecated for catalogue
/// entries). The recipe answers *how* the entry installs and *which* ARGs
/// it pins; the Catalogue answers *which versions*.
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
  /// resolves to its pin from the Catalogue's Dart constants at generation
  /// time (ADR-0017's single source: the entry's [OrbCatalogueEntry.pin]
  /// or its companion pins).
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

  /// The recipes — the entries whose mechanism the app ships. The node
  /// recipe is the first (issue #851's tracer bullet); mysql landed with
  /// issue #859; python landed with issue #857; go landed with #858;
  /// flutter landed with #912 (the first recipe after the base slimming).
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
    // python — the python-build-standalone **install_only** tarball (issue
    // #857): the immutable-release mechanism research #830 settled (the
    // deadsnakes PPA pins only a minor series — the patch level rolls — and
    // a python.org source build is a slow in-image last resort). The pin is
    // the release's full identity: the version + the build date
    // (`3.13.18+20261215` — the immutable GitHub release tag IS the build
    // date), no rolling latest. The URL's release-tag segment is the pin's
    // date half (`${PYTHON_VERSION#*+}` strips the version up to the `+`),
    // the asset name the full pin. Provenance, verified against the pinned
    // release (2026-12-30): the GitHub API lists the asset on tag 20261215,
    // the download URL answers 200 with the literal `+` preserved (no
    // percent-encoding needed), the tarball (67 MB) carries a top-level
    // `python/` tree — so it lands under /usr/local stripped, the node
    // idiom (`bin/python3` on PATH, the stdlib beside it, the interpreter's
    // rpath resolving within the tree) — and its python3 answers
    // "Python 3.13.18": the version only, the build date never appearing in
    // a version output. So the §5.1 enforcement greps the pin's version half
    // (`${PYTHON_VERSION%+*}` strips the date), exactly as the mysql
    // recipe's pin meets the binaries' output. Both derivations are POSIX
    // shell parameter expansions: buildkit's Dockerfile frontend expands
    // them natively (its `${}` substitution carries the #/% pattern
    // modifiers), the classic builder hands the RUN to sh — and the harness
    // runs the enforcement under /bin/sh, exercising the same expansion.
    'python': OrbCatalogueRecipe(
      comment:
          'python (python-build-standalone install_only tarball, '
          'exact version + build date)',
      args: ['PYTHON_VERSION'],
      install: r'''RUN set -eux; \
    curl -fsSL -o /tmp/python.tar.gz \
        "https://github.com/astral-sh/python-build-standalone/releases/download/${PYTHON_VERSION#*+}/cpython-${PYTHON_VERSION}-x86_64-unknown-linux-gnu-install_only.tar.gz"; \
    tar -xzf /tmp/python.tar.gz -C /usr/local --strip-components=1; \
    rm /tmp/python.tar.gz; \
    python3 --version;''',
      // The pin-check idiom (spec §5.1): the produced version is grepped
      // against the pin — a drift fails the build. The grep carries the
      // pin's version half (`${PYTHON_VERSION%+*}` strips the build date):
      // the binary answers the version only — the build date is the
      // tarball's identity and never appears in `python3 --version`
      // (verified against the pinned tarball).
      enforce: [r'python3 --version | grep -q "Python ${PYTHON_VERSION%+*}"'],
    ),
    // mysql — the 8.4 LTS **minimal** generic tarball (issue #859): the
    // footprint choice the ticket names (~80 MB vs ~834 MB full) — the
    // minimal variant excludes the debug binaries and strips the debug
    // symbols, and one bin tree carries the server and the clients (the
    // client-only case rides along). The pin is the version the tarball and
    // its binaries both carry: the 8.4 LTS tarballs carry a fourth revision
    // component on the download page (the 8.4.13.1 entry) that no binary's
    // --version ever prints — verified against both tarballs (server and
    // every client alike answer "Ver 8.4.13") — so the pin is the
    // three-component version the §5.1 enforcement greps; a
    // four-component pin could never pass the check. The install mirrors
    // the refman's generic-binary procedure: libaio + libnuma for mysqld
    // (noble's libaio package is libaio1t64 — the t64 rename — and ships no
    // libaio.so.1, so the SONAME mysqld needs gets a same-directory
    // symlink), the tarball under /usr/local with the /usr/local/mysql
    // symlink, the bin tree into /usr/local/bin (the server and the clients
    // on PATH — the catalogue recipes' install idiom), and the mysql
    // service user the entrypoint's `runuser -u mysql` needs (issue #860).
    'mysql': OrbCatalogueRecipe(
      comment: 'mysql (8.4 LTS minimal generic tarball, exact version)',
      args: ['MYSQL_VERSION'],
      install: r'''RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends libaio1t64 libnuma1; \
    rm -rf /var/lib/apt/lists/*; \
    ln -sf libaio.so.1t64 /usr/lib/x86_64-linux-gnu/libaio.so.1; \
    curl -fsSL -o /tmp/mysql.tar.xz \
        "https://cdn.mysql.com/Downloads/MySQL-8.4/mysql-${MYSQL_VERSION}-linux-glibc2.28-x86_64-minimal.tar.xz"; \
    tar -xJf /tmp/mysql.tar.xz -C /usr/local; \
    rm /tmp/mysql.tar.xz; \
    ln -s "/usr/local/mysql-${MYSQL_VERSION}-linux-glibc2.28-x86_64-minimal" /usr/local/mysql; \
    ln -s /usr/local/mysql/bin/* /usr/local/bin/; \
    groupadd mysql; \
    useradd -r -g mysql -s /bin/false mysql; \
    mysqld --version; \
    mysql --version;''',
      // The pin-check idiom (spec §5.1): the produced version is grepped
      // against the pin — a drift fails the build. The server and the
      // client binaries both answer it.
      enforce: [
        r'mysqld --version | grep -q "Ver ${MYSQL_VERSION}"',
        r'mysql --version | grep -q "Ver ${MYSQL_VERSION}"',
      ],
    ),
    // go — the official dl.google.com/go tarball (issue #858): the exact
    // node-analogue the mechanism research #830 settled (noble apt pins
    // major.minor only — the patch level rolls — and a source build is a
    // slow in-image last resort). The pin is the bare version the tarball's
    // file name carries — no `v` prefix (go1.27.5.linux-amd64.tar.gz,
    // unlike node's v-prefixed dist path and gh's v-prefixed tag) — and its
    // published sha256 rides beside it as a pinned ARG (the typesense
    // checksum idiom): `sha256sum -c` verifies the download before install,
    // a mismatch fails the build. The tarball's go/ tree lands under
    // /usr/local (the go.dev procedure — never untar into an existing
    // /usr/local/go), the bin tree symlinks into /usr/local/bin (the
    // catalogue recipes' install idiom — go and gofmt on PATH, the tool's
    // GOROOT resolving through the symlink's target). Provenance, verified
    // against the pinned release (2026-12-30): go.dev/dl's JSON API lists
    // the linux-amd64 file's sha256, the dl.google.com URL answers 200 at
    // the published size, the downloaded tarball's sha256sum matches it,
    // and its `go version` answers "go version go1.27.5 linux/amd64" — the
    // bare version, no `v` prefix, exactly what the enforcement meets.
    'go': OrbCatalogueRecipe(
      comment: 'go (official tarball, exact version, sha256-verified)',
      args: ['GO_VERSION', 'GO_SHA256'],
      install: r'''RUN set -eux; \
    curl -fsSL -o /tmp/go.tar.gz \
        "https://dl.google.com/go/go${GO_VERSION}.linux-amd64.tar.gz"; \
    echo "${GO_SHA256}  /tmp/go.tar.gz" | sha256sum -c; \
    rm -rf /usr/local/go; \
    tar -C /usr/local -xzf /tmp/go.tar.gz; \
    ln -s /usr/local/go/bin/* /usr/local/bin/; \
    rm /tmp/go.tar.gz; \
    go version;''',
      // The pin-check idiom (spec §5.1): the produced version is grepped
      // against the pin — a drift fails the build. `go version` answers
      // "go version <bare version> <os/arch>" — no `v` prefix (verified
      // against the pinned tarball) — and the grep carries the full
      // answer.
      enforce: [
        r'go version | grep -q "go version go${GO_VERSION} linux/amd64"',
      ],
    ),
    // flutter — the SDK pinned to a git tag (issue #912, ADR-0017's first
    // recipe ticket — flutter first, the repo is a Flutter app): the base's
    // pre-slimming flutter layer, ported to the preset. The pin is the git
    // tag the SDK clone answers — no rolling latest (spec §5.1) — cloned
    // depth 1 under /opt/flutter. No ENV rides (the catalogue recipes'
    // idiom — none carries a custom ENV): the SDK's own scripts resolve
    // their location through the symlinks — bin/flutter and bin/dart
    // follow_links through BASH_SOURCE — so bin/flutter + bin/dart
    // symlinking into /usr/local/bin carries the SDK on PATH (the repo's
    // install idiom — the other recipes land their binaries under
    // /usr/local or symlink them in), and the first `flutter --version`
    // bootstraps the SDK's cache (the Dart SDK download), exactly as the
    // base's layer did. Provenance, verified against the pinned tag
    // (2026-12-31): the depth-1 clone at tag 3.50.1 answers, both tools
    // work through the /usr/local/bin symlinks with a clean PATH (no
    // FLUTTER_ROOT — the SDK's own scripts resolving their location),
    // `flutter --version` answers "Flutter 3.50.1 • channel …" — the
    // version on the first line, exactly what the enforcement meets — and
    // the grep passes on the match, misses on a drift.
    'flutter': OrbCatalogueRecipe(
      comment: 'flutter (SDK pinned to a git tag)',
      args: ['FLUTTER_VERSION'],
      install: r'''RUN set -eux; \
    git clone --depth 1 --branch "${FLUTTER_VERSION}" \
        https://github.com/flutter/flutter /opt/flutter; \
    ln -s /opt/flutter/bin/flutter /usr/local/bin/flutter; \
    ln -s /opt/flutter/bin/dart /usr/local/bin/dart; \
    flutter --version; \
    dart --version;''',
      // The pin-check idiom (spec §5.1): the produced version is grepped
      // against the pin — a drift fails the build. The first line of
      // `flutter --version` carries the version ("Flutter 3.50.1 •
      // channel …"), exactly what the base's layer's check met (verified
      // against the pinned tag).
      enforce: [r'flutter --version | grep -q "${FLUTTER_VERSION}"'],
    ),
  };
}
