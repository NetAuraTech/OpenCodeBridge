#!/usr/bin/env bash
# The bridge child's build step (issue #514, ADR-0013's packaging constraint):
# compiles the standalone bridge entry (app/bin/bridge_main.dart) into the
# `opencodebridge-bridge` executable the app's launcher resolves (the
# contract's `kBridgeChildBinaryName`, next to the app executable).
#
# Two modes:
#
#   --dev            Compile to app/build/bridge/opencodebridge-bridge (a
#                    stable location inside the repo's build dir) and print
#                    the OPENCODEBRIDGE_BRIDGE_COMMAND export that points the
#                    app's resolution at it — the dev workflow (app run from
#                    source) then starts the bridge child automatically.
#
#   --release-bundle
#                    Compile INTO the Linux release bundle, next to the app
#                    executable, stamped with the release version
#                    (--define=opencodebridge.version=...): the packaged
#                    child the resolution finds with no override, and the
#                    freshness marker a bridge source change flows into the
#                    packaged behavior (GET /api/health answers with it).
#                    Requires --version and --bundle-dir.
#
# The compiled executable is a self-contained AOT snapshot: the bundle needs
# no Dart/Flutter toolchain at runtime (single artifact — launch, bridge +
# UI up).
#
# Prerequisite: the app's packages are resolved (app/.dart_tool exists —
# `flutter pub get` in app/); the script runs `dart pub get` itself when they
# are not.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/build-bridge.sh --dev
       scripts/build-bridge.sh --release-bundle --version <X.Y.Z> --bundle-dir <dir>

  --dev            compile to app/build/bridge/opencodebridge-bridge and
                   print the OPENCODEBRIDGE_BRIDGE_COMMAND export for the
                   dev workflow (app run from source).
  --release-bundle compile into the Linux release bundle next to the app
                   executable, stamped with the release version.
  --version <v>    the release version stamped into the health marker
                   (required with --release-bundle).
  --bundle-dir <d> the release bundle directory (required with
                   --release-bundle; must hold the `opencodebridge` app
                   executable).
EOF
}

MODE=""
VERSION=""
BUNDLE_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dev) MODE="dev"; shift ;;
    --release-bundle) MODE="release"; shift ;;
    --version)
      [[ $# -ge 2 ]] || { echo "build-bridge: --version needs a value" >&2; exit 1; }
      VERSION="$2"; shift 2 ;;
    --bundle-dir)
      [[ $# -ge 2 ]] || { echo "build-bridge: --bundle-dir needs a value" >&2; exit 1; }
      BUNDLE_DIR="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "build-bridge: unknown argument: $1" >&2; usage; exit 1 ;;
  esac
done

if [[ -z "$MODE" ]]; then
  echo "build-bridge: pick a mode (--dev or --release-bundle)" >&2
  usage
  exit 1
fi

# The repo root, from the script's own location (scripts/ sits beside app/).
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$REPO_ROOT/app"
ENTRY="$APP_DIR/bin/bridge_main.dart"
BINARY_NAME="opencodebridge-bridge"

[[ -f "$ENTRY" ]] || { echo "build-bridge: entry not found: $ENTRY" >&2; exit 1; }

# The Dart SDK: the one on PATH (CI's flutter-action puts it there; a dev
# machine with Flutter installed has it via <flutter>/bin).
DART="${DART:-dart}"
command -v "$DART" >/dev/null 2>&1 || {
  echo "build-bridge: no dart on PATH (set DART=/path/to/dart)" >&2
  exit 1
}

# The app's packages must be resolved for the compile to link them.
if [[ ! -f "$APP_DIR/.dart_tool/package_config.json" ]]; then
  echo "build-bridge: resolving the app's packages (dart pub get in app/)..."
  (cd "$APP_DIR" && "$DART" pub get)
fi

# The compile flags shared by both modes: the release bundle stamps the
# version marker the health endpoint serves (the freshness check — a stale
# bundle would answer with the old version); the dev build stamps nothing.
DEFINE_ARGS=()
if [[ "$MODE" == "release" ]]; then
  [[ -n "$VERSION" ]] || { echo "build-bridge: --release-bundle needs --version" >&2; exit 1; }
  [[ -n "$BUNDLE_DIR" ]] || { echo "build-bridge: --release-bundle needs --bundle-dir" >&2; exit 1; }
  [[ -x "$BUNDLE_DIR/opencodebridge" ]] || {
    echo "build-bridge: no app executable at $BUNDLE_DIR/opencodebridge — run 'flutter build linux --release' first" >&2
    exit 1
  }
  DEFINE_ARGS=("--define=opencodebridge.version=$VERSION")
fi

OUT=""
case "$MODE" in
  dev)
    OUT="$APP_DIR/build/bridge/$BINARY_NAME"
    mkdir -p "$(dirname "$OUT")"
    ;;
  release)
    # Next to the app executable — exactly where the app's resolution
    # (resolveBridgeChildCommand) looks for it.
    OUT="$BUNDLE_DIR/$BINARY_NAME"
    ;;
esac

# The compile runs with app/ as cwd (its packages must resolve there), so the
# output path must be absolute — a relative --bundle-dir would resolve against
# app/ and write to app/<relative> instead.
case "$OUT" in
  /*) ;;
  *) OUT="$(pwd)/$OUT" ;;
esac

echo "build-bridge: compiling $ENTRY -> $OUT"
(cd "$APP_DIR" && "$DART" compile exe "${DEFINE_ARGS[@]+"${DEFINE_ARGS[@]}"}" -o "$OUT" "$ENTRY")
chmod +x "$OUT"

if [[ "$MODE" == "dev" ]]; then
  echo
  echo "build-bridge: done. Start the app from source with the override:"
  echo
  echo "  export OPENCODEBRIDGE_BRIDGE_COMMAND=\"$OUT\""
  echo "  cd app && flutter run -d linux"
  echo
  echo "(the app's launcher spawns the child from there automatically;"
  echo " re-run this script after a bridge source change — the compiled"
  echo " executable is a snapshot of the working tree at compile time.)"
else
  echo "build-bridge: done. The bundle carries the bridge child stamped"
  echo "version $VERSION (GET /api/health serves it as the freshness marker)."
fi