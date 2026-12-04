#!/usr/bin/env bash
# Build the MagicDDPlugin framework with Xcode and assemble a
# MagicDD directory (manifest.json + framework), then zip it as MagicDD.zip
# for installation into Gnoix (Documents/Plugins).
#
#   GNOIX_PATH=~/workspace/Gnoix bash scripts/package-plugin.sh
#
# Prerequisites (done by CI before this script; see .github/workflows/build.yml):
#   - `npm ci`                 (Capacitor packages in node_modules/)
#   - `pod install`            (MagicDDPlugin.xcworkspace + Pods/, wires the
#                              Pods xcconfigs into the project)
#   - `bash scripts/fetch-mori-web.sh` (MoriWeb/public + capacitor.config.json)
#   - `bash scripts/rebrand-mori-web.sh` (brands the web app MagicDD,
#                              removes contact/about pages, adds Duo CSS)
#   - a built GnoixPluginKit.framework (GNOIX_PATH points at the directory
#     containing it). The plugin links against the host's GnoixPluginKit;
#     it does NOT vendor a copy of the host code.
#
# The plugin folder is deliberately named just "MagicDD" (no version, no
# .gnoixplugin suffix): the host discovers ANY directory under
# Documents/Plugins that contains manifest.json, and its importer accepts
# .zip files, so the short name works for both manual copy and host import.
# (Verified against Gnoix ModulePluginLoader.discover/installPlugin,
# 2026-12-03.)
#
# The Capacitor pods link statically INTO MagicDDPlugin.framework
# (Podfile: use_frameworks! :linkage => :static) — except IONFilesystemLib,
# a dynamic dependency of CapacitorFilesystem, which is copied into
# <pluginDir>/Frameworks/ below (the host preloads it before dlopen).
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
  echo 'Clone the host repo first: git clone https://github.com/iSkyJIE/Gnoix "$GNOIX_PATH"' >&2
  exit 1
fi
if [[ ! -d "$GNOIX_PATH/GnoixPluginKit.framework" && ! -d "$GNOIX_PATH/build/GnoixPluginKit.framework" ]]; then
  echo "warning: no GnoixPluginKit.framework found under \$GNOIX_PATH." >&2
  echo "Build the PluginKit scheme in the Gnoix Xcode project first, or set" >&2
  echo "GNOIX_PATH to the directory containing GnoixPluginKit.framework." >&2
fi

# The workspace only exists after `pod install`; without it the Capacitor
# pods (and their xcconfigs) are missing and the build cannot work.
if [[ ! -d "MagicDDPlugin.xcworkspace" ]]; then
  echo "error: MagicDDPlugin.xcworkspace not found — run 'npm ci' then 'pod install' first" >&2
  exit 1
fi
if [[ ! -d "MoriWeb/public" ]]; then
  echo "error: MoriWeb/public not found — run 'bash scripts/fetch-mori-web.sh' first" >&2
  exit 1
fi

BUILD_DIR="$(pwd)/build"
PLUGIN_DIR="$BUILD_DIR/MagicDD"

rm -rf "$BUILD_DIR"
mkdir -p "$PLUGIN_DIR"

echo "==> Building MagicDDPlugin.framework (iOS, generic)..."
# The host Kit is built from SPM: Kingfisher is a STATIC SPM product, so
# there is no Kingfisher.framework in the Kit products dir — only
# libKingfisher.a + Kingfisher.swiftmodule. The plugin's Swift compiler
# must resolve that transitive module (GnoixPluginKit's interface imports
# Kingfisher), and Xcode 27's explicit-module scanning fails the build
# without it ("missing required module 'Kingfisher'", Build #94/#95).
# A framework search path (-F) cannot find a loose .swiftmodule, so pass
# the Kit products dir as a Swift import path (-I) as well.
echo "Kit products under GNOIX_PATH:"
ls "$GNOIX_PATH"
xcodebuild \
  -workspace MagicDDPlugin.xcworkspace \
  -scheme MagicDDPlugin \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  GNOIX_PATH="$GNOIX_PATH" SWIFT_INCLUDE_PATHS="$GNOIX_PATH" \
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

# IONFilesystemLib is a dynamic dependency of CapacitorFilesystem (its pod
# is a VENDORED XCFramework — IONFilesystemLib.xcframework, downloaded from
# the ion-ios-filesystem releases — so it is never built into DerivedData;
# the plugin links it via @rpath/IONFilesystemLib.framework). Without it
# the host's dlopen fails with "Library not loaded" (MagicDD v2 first
# device test, 2026-12-03: "加载失败：dlopen"). The host preloads
# <pluginDir>/Frameworks/*.framework before dlopen (Gnoix
# ModulePluginLoader.preloadBundledDependencies, which also covers
# <Plugin>.framework/Frameworks/), so ship the device slice there.
ION_LIB="$BUILD_DIR/DerivedData/Build/Products/Release-iphoneos/IONFilesystemLib.framework"
if [[ ! -d "$ION_LIB" ]]; then
  ION_LIB="Pods/IONFilesystemLib/IONFilesystemLib.xcframework/ios-arm64/IONFilesystemLib.framework"
fi
if [[ ! -d "$ION_LIB" ]]; then
  # Fall back to searching the Pods dir (xcframework layout varies).
  ION_LIB="$(find Pods -maxdepth 5 -type d -name "IONFilesystemLib.framework" -print -quit 2>/dev/null || true)"
fi
if [[ -z "${ION_LIB:-}" || ! -d "$ION_LIB" ]]; then
  echo "error: IONFilesystemLib.framework not found" >&2
  echo "The plugin links @rpath/IONFilesystemLib.framework (CapacitorFilesystem dependency);" >&2
  echo "without it the host dlopen fails. Looked in DerivedData products and" >&2
  echo "Pods/IONFilesystemLib/IONFilesystemLib.xcframework/ios-arm64/." >&2
  exit 1
fi
mkdir -p "$PLUGIN_DIR/Frameworks"
cp -R "$ION_LIB" "$PLUGIN_DIR/Frameworks/"
echo "Bundled private dependency: $PLUGIN_DIR/Frameworks/IONFilesystemLib.framework"

# The Mori web app (MoriWeb/) is copied into the framework by the Xcode
# Resources build phase (folder reference). iOS frameworks are flat
# bundles, so it lands at the framework root as MoriWeb/public (+ the
# Capacitor config). The plugin shows a blank page without it, so fail
# loudly if it is missing instead of shipping a broken plugin.
WEBROOT="$PLUGIN_DIR/MagicDDPlugin.framework/MoriWeb/public"
if [[ ! -f "$WEBROOT/index.html" ]]; then
  echo "error: MoriWeb/public/index.html not found in the built framework" >&2
  echo "Framework contents:" >&2
  find "$PLUGIN_DIR/MagicDDPlugin.framework" -maxdepth 2 | sort >&2
  exit 1
fi
if [[ ! -f "$PLUGIN_DIR/MagicDDPlugin.framework/MoriWeb/capacitor.config.json" ]]; then
  echo "error: MoriWeb/capacitor.config.json not found in the built framework" >&2
  exit 1
fi
BUNDLE="$WEBROOT/js/scrapers/bundle.js"
if [[ ! -s "$BUNDLE" ]] || ! grep -q "__MoriCoreScrapers" "$BUNDLE"; then
  echo "error: bundle.js missing or invalid in the built framework" >&2
  exit 1
fi
# Capacitor's native bridge JS must have been copied into the framework by
# the static pod resources step; without it window.Capacitor never exists.
if [[ ! -f "$PLUGIN_DIR/MagicDDPlugin.framework/native-bridge.js" ]]; then
  echo "error: native-bridge.js not found in the built framework (Capacitor pod resources missing)" >&2
  exit 1
fi
# The host preloads <pluginDir>/Frameworks/*.framework before dlopen; the
# IONFilesystemLib copy above must be there or the plugin fails to load.
if [[ ! -d "$PLUGIN_DIR/Frameworks/IONFilesystemLib.framework" ]]; then
  echo "error: Frameworks/IONFilesystemLib.framework missing in the plugin" >&2
  exit 1
fi
# The rebrand step (scripts/rebrand-mori-web.sh) must have run after the
# fetch: the shipped web app is branded MagicDD with no contact/about
# pages. Fail loudly here too, so a skipped rebrand can never ship.
if ! grep -q "<title>魔力</title>" "$WEBROOT/index.html"; then
  echo "error: MoriWeb/public/index.html is not branded (no <title>魔力</title>) — run 'bash scripts/rebrand-mori-web.sh' first" >&2
  exit 1
fi
if grep -q "settingsAbout" "$WEBROOT/index.html"; then
  echo "error: MoriWeb/public/index.html still contains the About page — run 'bash scripts/rebrand-mori-web.sh' first" >&2
  exit 1
fi
if [[ ! -f "$WEBROOT/css/duo.css" ]]; then
  echo "error: MoriWeb/public/css/duo.css missing — run 'bash scripts/rebrand-mori-web.sh' first" >&2
  exit 1
fi
echo "MoriWeb verified in framework: $(find "$WEBROOT" -type f | wc -l | tr -d ' ') files, bundle.js $(wc -c < "$BUNDLE" | tr -d ' ') bytes"

cd "$BUILD_DIR"
zip -qr "MagicDD.zip" "MagicDD"

echo
echo "Done:"
echo "  $PLUGIN_DIR"
echo "  $BUILD_DIR/MagicDD.zip"
echo
echo "Install: copy the MagicDD folder into Gnoix Documents/Plugins"
echo "(Files app -> Gnoix -> Plugins), or import MagicDD.zip with the"
echo "host's plugin import (it accepts .zip). Then restart Gnoix. The"
echo "host re-signs the plugin with its own certificate on first load;"
echo "a restart is required after install."
