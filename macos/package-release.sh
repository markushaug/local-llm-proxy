#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$PROJECT_DIR/dist"
ARCH="$(uname -m)"
VERSION="$(node -p "JSON.parse(require('fs').readFileSync('$PROJECT_DIR/package.json', 'utf8')).version")"

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

# 1. Clean portable release build (no local user paths embedded in Info.plist)
RELEASE_BUILD=1 bash "$SCRIPT_DIR/build.sh"

# 2. Package macOS .app bundle preserving permissions & signature via `ditto`
ZIP_NAME="LocalLLMProxy-v${VERSION}-macos-${ARCH}.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$SCRIPT_DIR/LocalLLMProxy.app" "$DIST_DIR/$ZIP_NAME"

# 3. Package CLI npm tarball
(cd "$PROJECT_DIR" && npm pack --pack-destination "$DIST_DIR" >/dev/null)

# 4. Generate SHA-256 checksums
(cd "$DIST_DIR" && /usr/bin/shasum -a 256 ./*.zip ./*.tgz > SHA256SUMS.txt)

echo "Release artifacts ready in $DIST_DIR:"
ls -lh "$DIST_DIR"
