#!/usr/bin/env bash
# Build the MagicDDPlugin framework with Xcode and assemble a
# MagicDDPlugin.gnoixplugin directory (manifest.json + framework), then zip it
# for installation into Gnoix (Documents/Plugins).
#
#   GNOIX_PATH=~/workspace/Gnoix bash scripts/package-plugin.sh
#
# GNOIX_PATH must point at a checkout of https://github.com/iSkyJIE/Gnoix
# containing a built GnoixPluginKit.framework (build the GnoixPluginKit
# target in the Gnoix Xcode project first:
#   xcodebuild -project Gnoix/Gnoix.xcodeproj -target GnoixPluginKit \
#     -destination "generic/platform=iOS" CODE_SIGNING_ALLOWED=NO build
# then point GNOIX_PATH at the directory containing the built framework).
# The plugin links against the host's GnoixPluginKit; it does NOT vendor a
# copy of the host code.
#
# Requires macOS + Xcode. Fails loudly on Linux / without xcodebuild.
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "error: 'xcodebuild' not found. This script needs macOS + Xcode." >&2
  echo "On Linux/macOS without Xcode you can still verify the pure-Swift core:" >&2
  echo "  bash scripts/build-core-linux.sh" >&2
  exit 1
fi

GNOIX_PATH="${GNOIX_PATH:-$HOME/workspace/Gnoix}"
if [[ ! -d "$GNOIX_PATH" ]]; then
  echo "error: GNOIX_PATH does not exist: $GNOIX_PATH" >&2
  echo "Clone the host repo first: git clone https://github.com/iSkyJIE/Gnoix \"\$GNOIX_PATH\"" >&2
  exit 1
fi
if [[ ! -d "$GNOIX_PATH/GnoixPluginKit.framework" && ! -d "$GNOIX_PATH/build/GnoixPluginKit.framework" ]]; then
  echo "warning: no GnoixPluginKit.framework found under \$GNOIX_PATH." >&2
  echo "Build the PluginKit scheme in the Gnoix Xcode project first, or set" >&2
  echo "GNOIX_PATH to the directory containing GnoixPluginKit.framework." >&2
fi

VERSION="$(python3 -c "import json; print(json.load(open('manifest.json'))['version'])")"
BUILD_DIR="$(pwd)/build"
PLUGIN_DIR="$BUILD_DIR/MagicDDPlugin.gnoixplugin"

rm -rf "$BUILD_DIR"
mkdir -p "$PLUGIN_DIR"

echo "==> Building MagicDDPlugin.framework (iOS, generic)..."
xcodebuild \
  -project MagicDDPlugin.xcodeproj \
  -scheme MagicDDPlugin \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  GNOIX_PATH="$GNOIX_PATH" \
  build

FRAMEWORK="$BUILD_DIR/DerivedData/Build/Products/Release-iphoneos/MagicDDPlugin.framework"
if [[ ! -d "$FRAMEWORK" ]]; then
  echo "error: framework not produced at $FRAMEWORK" >&2
  exit 1
fi

echo "==> Assembling $PLUGIN_DIR ..."
cp -R "$FRAMEWORK" "$PLUGIN_DIR/"
cp manifest.json "$PLUGIN_DIR/"
# The framework's own Info.plist is the embedded-manifest source; make sure
# the GnoixPlugin* keys from GnoixPlugin-Info.plist are the ones shipped.
cp GnoixPlugin-Info.plist "$PLUGIN_DIR/MagicDDPlugin.framework/Info.plist"

# The Mori scraper engine (Resources/bundle.js) is copied into the framework
# by the Xcode Resources build phase. iOS frameworks are flat bundles, so it
# lands at the framework root; accept a Resources/ subpath as well in case
# the toolchain lays it out differently. The plugin cannot resolve anything
# without it, so fail loudly if it is missing instead of shipping a broken
# plugin. As a last resort, copy the repo's bundled copy in.
BUNDLE_DEST=""
if [[ -f "$PLUGIN_DIR/MagicDDPlugin.framework/bundle.js" ]]; then
  BUNDLE_DEST="$PLUGIN_DIR/MagicDDPlugin.framework/bundle.js"
elif [[ -f "$PLUGIN_DIR/MagicDDPlugin.framework/Resources/bundle.js" ]]; then
  BUNDLE_DEST="$PLUGIN_DIR/MagicDDPlugin.framework/Resources/bundle.js"
else
  echo "warning: bundle.js not found in the built framework; copying from Resources/bundle.js" >&2
  cp Resources/bundle.js "$PLUGIN_DIR/MagicDDPlugin.framework/bundle.js"
  BUNDLE_DEST="$PLUGIN_DIR/MagicDDPlugin.framework/bundle.js"
fi
if [[ ! -s "$BUNDLE_DEST" ]]; then
  echo "error: bundle.js missing or empty at $BUNDLE_DEST" >&2
  exit 1
fi
if ! grep -q "__MoriCoreScrapers" "$BUNDLE_DEST"; then
  echo "error: bundle.js at $BUNDLE_DEST does not contain __MoriCoreScrapers" >&2
  exit 1
fi
echo "bundle.js verified at: $BUNDLE_DEST ($(wc -c < "$BUNDLE_DEST" | tr -d ' ') bytes)"

cd "$BUILD_DIR"
zip -qr "MagicDDPlugin-${VERSION}.gnoixplugin.zip" "MagicDDPlugin.gnoixplugin"

echo
echo "Done:"
echo "  $PLUGIN_DIR"
echo "  $BUILD_DIR/MagicDDPlugin-${VERSION}.gnoixplugin.zip"
echo
echo "Install: copy MagicDDPlugin.gnoixplugin into Gnoix Documents/Plugins"
echo "(Files app -> Gnoix -> Plugins, or via the host's plugin import),"
echo "then restart Gnoix. The host re-signs the plugin with its own"
echo "certificate on first load; a restart is required after install."
