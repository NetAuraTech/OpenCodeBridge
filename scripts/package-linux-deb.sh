#!/usr/bin/env bash
# Package the Flutter Linux release bundle into a .deb: an installable app
# that lands in /opt/opencodebridge with a .desktop entry and a hicolor icon,
# so it shows up in the applications panel (the tarball stays the portable
# artifact; the .deb is the installed one).
#
#   scripts/package-linux-deb.sh --version <X.Y.Z> --bundle-dir <dir> --out <dir>
#                                [--arch amd64] [--icon <png>] [--desktop <file>]
#                                [--maintainer <text>]
#
# Inputs:
#   --bundle-dir  the Flutter Linux release bundle (app/build/linux/x64/release/
#                 bundle after 'flutter build linux --release' plus
#                 scripts/build-bridge.sh --release-bundle); must hold the
#                 `opencodebridge` executable.
#   --icon        the app icon PNG, installed as
#                 /usr/share/icons/hicolor/512x512/apps/opencodebridge.png
#                 (default: packaging/linux/opencodebridge.png — the converted
#                 logo from branding/).
#   --desktop     the .desktop entry installed as
#                 /usr/share/applications/opencodebridge.desktop
#                 (default: packaging/linux/opencodebridge.desktop).
#
# Output: <out>/opencodebridge_<version>_<arch>.deb (built with dpkg-deb, no
# extra tooling). The bundle is copied verbatim into /opt/opencodebridge: the
# app resolves everything relative to its own executable ($ORIGIN/lib, the
# bridge child next to it), so any install root works.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/package-linux-deb.sh --version <X.Y.Z> --bundle-dir <dir> --out <dir>
         [--arch <arch>] [--icon <png>] [--desktop <file>] [--maintainer <text>]

  --version <v>    the package version (the release tag without the `v`).
  --bundle-dir <d> the Flutter Linux release bundle (holds `opencodebridge`).
  --out <d>        where to write the .deb.
  --arch <a>       the package architecture (default: amd64).
  --icon <p>       the 512x512 app icon PNG (default: packaging/linux/opencodebridge.png).
  --desktop <p>    the .desktop entry (default: packaging/linux/opencodebridge.desktop).
  --maintainer <t> the control-file Maintainer field.
EOF
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

VERSION=""
BUNDLE_DIR=""
OUT_DIR=""
ARCH="amd64"
ICON="$REPO_ROOT/packaging/linux/opencodebridge.png"
DESKTOP="$REPO_ROOT/packaging/linux/opencodebridge.desktop"
MAINTAINER="Aymeric Lhomme <HeinTouchableFR@users.noreply.github.com>"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "package-linux-deb: --version needs a value" >&2; exit 1; }
      VERSION="$2"; shift 2 ;;
    --bundle-dir)
      [[ $# -ge 2 ]] || { echo "package-linux-deb: --bundle-dir needs a value" >&2; exit 1; }
      BUNDLE_DIR="$2"; shift 2 ;;
    --out)
      [[ $# -ge 2 ]] || { echo "package-linux-deb: --out needs a value" >&2; exit 1; }
      OUT_DIR="$2"; shift 2 ;;
    --arch)
      [[ $# -ge 2 ]] || { echo "package-linux-deb: --arch needs a value" >&2; exit 1; }
      ARCH="$2"; shift 2 ;;
    --icon)
      [[ $# -ge 2 ]] || { echo "package-linux-deb: --icon needs a value" >&2; exit 1; }
      ICON="$2"; shift 2 ;;
    --desktop)
      [[ $# -ge 2 ]] || { echo "package-linux-deb: --desktop needs a value" >&2; exit 1; }
      DESKTOP="$2"; shift 2 ;;
    --maintainer)
      [[ $# -ge 2 ]] || { echo "package-linux-deb: --maintainer needs a value" >&2; exit 1; }
      MAINTAINER="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "package-linux-deb: unknown argument: $1" >&2; usage; exit 1 ;;
  esac
done

[[ -n "$VERSION" ]] || { echo "package-linux-deb: --version is required" >&2; usage; exit 1; }
[[ -n "$BUNDLE_DIR" ]] || { echo "package-linux-deb: --bundle-dir is required" >&2; usage; exit 1; }
[[ -n "$OUT_DIR" ]] || { echo "package-linux-deb: --out is required" >&2; usage; exit 1; }
[[ -x "$BUNDLE_DIR/opencodebridge" ]] || {
  echo "package-linux-deb: no app executable at $BUNDLE_DIR/opencodebridge — run 'flutter build linux --release' first" >&2
  exit 1
}
[[ -f "$ICON" ]] || {
  echo "package-linux-deb: icon not found at $ICON — convert the chosen branding/logo-*.svg to a 512x512 PNG there" >&2
  exit 1
}
[[ -f "$DESKTOP" ]] || {
  echo "package-linux-deb: desktop entry not found at $DESKTOP" >&2
  exit 1
}

# The app's resolution looks for the compiled bridge child next to the app
# executable; without it the app still starts but server mode shows the
# visible relaunch error (ADR-0013), so warn instead of failing — the tarball
# has the same property.
if [[ ! -x "$BUNDLE_DIR/opencodebridge-bridge" ]]; then
  echo "package-linux-deb: warning: no bridge child at $BUNDLE_DIR/opencodebridge-bridge — run scripts/build-bridge.sh --release-bundle first" >&2
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/opt/opencodebridge" "$STAGE/DEBIAN" \
  "$STAGE/usr/share/applications" "$STAGE/usr/share/icons/hicolor/512x512/apps"

# The bundle verbatim: executable bit and lib/ + data/ layout preserved.
cp -a "$BUNDLE_DIR/." "$STAGE/opt/opencodebridge/"
cp "$DESKTOP" "$STAGE/usr/share/applications/opencodebridge.desktop"
cp "$ICON" "$STAGE/usr/share/icons/hicolor/512x512/apps/opencodebridge.png"
chmod 644 "$STAGE/usr/share/applications/opencodebridge.desktop" "$STAGE/usr/share/icons/hicolor/512x512/apps/opencodebridge.png"

SIZE_KB="$(du -sk --exclude=DEBIAN "$STAGE" | cut -f1)"

cat > "$STAGE/DEBIAN/control" <<EOF
Package: opencodebridge
Version: $VERSION
Section: devel
Priority: optional
Architecture: $ARCH
Maintainer: $MAINTAINER
Installed-Size: $SIZE_KB
Depends: libgtk-3-0 | libgtk-3-0t64, libc6
Homepage: https://github.com/NetAuraTech/OpenCodeBridge
Description: view and control opencode sessions and Docker containers
 OpenCodeBridge hosts an embedded HTTP bridge (loopback-only) over opencode
 sessions, Docker containers and events, plus a client that connects to it
 locally or through a Cloudflare tunnel. This package installs the app to
 /opt/opencodebridge with a desktop entry and icon.
EOF

# Refresh the desktop database and the icon cache so the entry shows up in
# the applications panel right after install (guarded: both tools ship with
# the desktop stack, not with a minimal system).
cat > "$STAGE/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi
exit 0
EOF

cat > "$STAGE/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
case "$1" in
  remove|failed-upgrade)
    if command -v update-desktop-database >/dev/null 2>&1; then
      update-desktop-database -q /usr/share/applications || true
    fi
    if command -v gtk-update-icon-cache >/dev/null 2>&1; then
      gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
    fi
    ;;
esac
exit 0
EOF

chmod 755 "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/prerm"

mkdir -p "$OUT_DIR"
DEB="$OUT_DIR/opencodebridge_${VERSION}_${ARCH}.deb"
dpkg-deb --build --root-owner-group "$STAGE" "$DEB"
echo "package-linux-deb: wrote $DEB"