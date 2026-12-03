#!/usr/bin/env bash
# Package the built MagicDDPlugin.framework into a .gnoixplugin bundle
# and zip it as build/MagicDDPlugin-4.7.0.gnoixplugin.zip.
#
# Environment:
#   GNOIX_PATH  Directory that contains the built GnoixPluginKit.framework
#               (set by CI; passed as an env var). Defaults to ../Gnoix
#               relative to the repo root if unset.
#
# The plugin is NOT signed here (CODE_SIGNING_ALLOWED=NO); the Gnoix host
# re-signs external plugins with its own certificate on load.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GNOIX_PATH="${GNOIX_PATH:-$REPO_ROOT/../Gnoix}"
KIT_FRAMEWORK="$GNOIX_PATH/GnoixPluginKit.framework"

if [ ! -d "$KIT_FRAMEWORK" ]; then
  echo "error: GnoixPluginKit.framework not found at $KIT_FRAMEWORK" >&2
  echo "Set GNOIX_PATH to the directory containing GnoixPluginKit.framework." >&2
  exit 1
fi

# Read the plugin identity from manifest.json (single source of truth).
PLUGIN_ID="$(python3 -c "import json; print(json.load(open('$REPO_ROOT/manifest.json'))['id'])")"
PLUGIN_VERSION="$(python3 -c "import json; print(json.load(open('$REPO_ROOT/manifest.json'))['version'])")"
echo "Packaging $PLUGIN_ID v$PLUGIN_VERSION"

# --- Build the framework -----------------------------------------------
# -workspace is required (the project is CocoaPods-based, so the workspace
# provides the Pods xcconfig); -target with -workspace is illegal, so the
# scheme is used instead. The shared scheme lives in the repo.
cd "$REPO_ROOT"
xcodebuild -project MagicDDPlugin.xcodeproj \
  -scheme MagicDDPlugin \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  GNOIX_PATH="$GNOIX_PATH" \
  build

FRAMEWORK="build/DerivedData/Build/Products/Release-iphoneos/MagicDDPlugin.framework"
if [ ! -d "$FRAMEWORK" ]; then
  echo "error: built framework not found at $FRAMEWORK" >&2
  ls -R build/DerivedData/Build/Products/Release-iphoneos || true
  exit 1
fi

# --- Assemble the .gnoixplugin bundle -----------------------------------
PLUGIN_DIR="build/MagicDDPlugin.gnoixplugin"
rm -rf "$PLUGIN_DIR"
mkdir -p "$PLUGIN_DIR"
cp -R "$FRAMEWORK" "$PLUGIN_DIR/MagicDDPlugin.framework"
cp "$REPO_ROOT/manifest.json" "$PLUGIN_DIR/manifest.json"

# The framework's Info.plist must carry the Gnoix plugin keys
# (GnoixPluginID / EntryClass / APIVersion / ...). The Xcode project
# generates a plain framework Info.plist, so overwrite it with the
# plugin's own plist (which also carries the bundle id and version).
cp "$REPO_ROOT/GnoixPlugin-Info.plist" "$PLUGIN_DIR/MagicDDPlugin.framework/Info.plist"

# The Mori scraper engine (Resources/bundle.js) is copied into the framework
# by the Xcode Resources phase. If the phase did not include it (e.g. the
# bundle was fetched after the build), copy it in now so the packaged plugin
# never ships without its engine.
if [[ -f "$PLUGIN_DIR/MagicDDPlugin.framework/bundle.js" ]]; then
  echo "bundle.js present in framework (Resources phase)"
elif [[ -f "$REPO_ROOT/Resources/bundle.js" ]]; then
  echo "bundle.js missing from framework; copying from Resources/"
  cp "$REPO_ROOT/Resources/bundle.js" "$PLUGIN_DIR/MagicDDPlugin.framework/bundle.js"
else
  echo "error: bundle.js not found — run scripts/fetch-bundle.sh first" >&2
  exit 1
fi

# Verify the engine inside the packaged framework.
BUNDLE_IN_FRAMEWORK="$PLUGIN_DIR/MagicDDPlugin.framework/bundle.js"
if ! grep -q "__MoriCoreScrapers" "$BUNDLE_IN_FRAMEWORK"; then
  echo "error: packaged bundle.js does not contain __MoriCoreScrapers" >&2
  exit 1
fi
echo "bundle.js OK: $(wc -c < "$BUNDLE_IN_FRAMEWORK" | tr -d ' ') bytes, contains __MoriCoreScrapers"

# --- Zip -----------------------------------------------------------------
ZIP_NAME="MagicDDPlugin-${PLUGIN_VERSION}.gnoixplugin.zip"
cd build
rm -f "$ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent MagicDDPlugin.gnoixplugin "$ZIP_NAME"
echo "Built: build/$ZIP_NAME ($(wc -c < "$ZIP_NAME" | tr -d ' ') bytes)"
unzip -l "$ZIP_NAME" | head -20
