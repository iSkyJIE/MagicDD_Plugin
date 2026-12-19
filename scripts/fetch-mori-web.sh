#!/usr/bin/env bash
# Fetch Mori's real web app (public/) + capacitor.config.json from upstream
# main and stage them under MoriWeb/ for the Xcode build.
#
# Mori's UI is HTML/CSS/JS modules with TypeScript locales; upstream
# bundles it into www/ with esbuild (index.html loads dist/app.js).
# This script stages the source; rebrand-mori-web.sh brands it and then
# bundles it the same way. The plugin hosts the result in a WKWebView
# via Capacitor iOS, so the interface and every feature are Mori itself
# — not a re-drawn imitation.
#
# The web files are NOT committed to this repo (3.9 MB across ~100 files;
# the repo is maintained through the GitHub web editor). CI runs this script
# before xcodebuild; the pbxproj references MoriWeb/ as a folder reference,
# so it only needs to exist by build time.
#
#   bash scripts/fetch-mori-web.sh
#
# Fails loudly if the download is bad or the expected files are missing.
set -euo pipefail

cd "$(dirname "$0")/.."

UPSTREAM_TARBALL="https://codeload.github.com/coflyn/Mori/tar.gz/refs/heads/main"
MORI_WEB="MoriWeb"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

echo "==> Downloading Mori main tarball..."
curl -sSL --retry 3 -o "$TMPDIR/mori.tar.gz" "$UPSTREAM_TARBALL"
if [[ ! -s "$TMPDIR/mori.tar.gz" ]]; then
  echo "error: downloaded tarball is empty" >&2
  exit 1
fi

echo "==> Extracting public/ + capacitor.config.json..."
tar xzf "$TMPDIR/mori.tar.gz" -C "$TMPDIR"
TOPDIR="$(echo "$TMPDIR"/Mori-*/)"
if [[ ! -d "${TOPDIR}public" ]]; then
  echo "error: public/ not found in upstream tarball" >&2
  exit 1
fi
if [[ ! -f "${TOPDIR}capacitor.config.json" ]]; then
  echo "error: capacitor.config.json not found in upstream tarball" >&2
  exit 1
fi

rm -rf "$MORI_WEB"
mkdir -p "$MORI_WEB"
cp -R "${TOPDIR}public" "$MORI_WEB/public"
cp "${TOPDIR}capacitor.config.json" "$MORI_WEB/capacitor.config.json"

# Validate the staged copy: the app entry, the scraper engine, and the
# Capacitor config the bridge reads.
if [[ ! -f "$MORI_WEB/public/index.html" ]]; then
  echo "error: MoriWeb/public/index.html missing after extract" >&2
  exit 1
fi
if ! grep -q "dist/app.js" "$MORI_WEB/public/index.html"; then
  echo "error: index.html does not load dist/app.js — upstream web layout changed again" >&2
  exit 1
fi
BUNDLE="$MORI_WEB/public/js/scrapers/bundle.js"
if [[ ! -s "$BUNDLE" ]]; then
  echo "error: MoriWeb/public/js/scrapers/bundle.js missing or empty" >&2
  exit 1
fi
if ! grep -q "__MoriCoreScrapers" "$BUNDLE"; then
  echo "error: bundle.js does not contain __MoriCoreScrapers" >&2
  exit 1
fi
if ! grep -q "webDir" "$MORI_WEB/capacitor.config.json"; then
  echo "error: capacitor.config.json does not look like Mori's config" >&2
  exit 1
fi

# Sync the plugin version from upstream's package.json, plus a build number.
# The plugin's version number is NOT part of Mori's web code — it lives in
# three plugin metadata files (manifest.json, GnoixPlugin-Info.plist,
# MagicDDModule.swift). Upstream bumps its version in package.json on
# release; this step reads that version and writes it into the three
# files in the runner checkout, so the BUILT plugin always reports the
# upstream version even when the repo's committed copies are stale.
# The repo files are kept in sync by the upstream watch (it commits the
# bump when upstream moves), but the build must not depend on that —
# the artifact is the source of truth for what the user installs.
#
# The build number is appended as a fourth version part (e.g. 4.8.0.163):
# the Gnoix host's built-in plugin updater compares versions numerically
# and only offers an update when the remote version is HIGHER than the
# installed one, so every build needs a version higher than the last.
# Upstream's version alone does not change on most upstream commits
# (it stayed 4.8.0 across 7 commits on 2026-12-06), so without the
# build number the host would never see those builds as updates.
# GITHUB_RUN_NUMBER is monotonic per workflow in CI; locally it falls
# back to a UTC timestamp (also monotonic). The first three parts still
# track upstream exactly, so the displayed version reads as
# "<upstream> build <n>".
UPSTREAM_VERSION="$(python3 -c "import json; print(json.load(open('${TOPDIR}package.json'))['version'])")"
if [[ -z "$UPSTREAM_VERSION" ]]; then
  echo "error: could not read version from upstream package.json" >&2
  exit 1
fi
BUILD_NUM="${GITHUB_RUN_NUMBER:-$(date -u +%Y%m%d%H%M)}"
BUILD_VERSION="${UPSTREAM_VERSION}.${BUILD_NUM}"
echo "==> Syncing plugin version to build $BUILD_VERSION (upstream $UPSTREAM_VERSION)..."
python3 - "$BUILD_VERSION" <<'PYEOF'
import json, re, sys
ver = sys.argv[1]
# manifest.json (compact single-line JSON; preserve key order + format)
with open('manifest.json') as f:
    m = json.load(f)
old = m.get('version')
m['version'] = ver
with open('manifest.json', 'w') as f:
    json.dump(m, f, ensure_ascii=False, separators=(',', ':'))
print(f"  manifest.json: {old} -> {ver}")
# GnoixPlugin-Info.plist
with open('GnoixPlugin-Info.plist') as f:
    plist = f.read()
plist2, n = re.subn(
    r'(<key>CFBundleShortVersionString</key>\s*<string>)[^<]*(</string>)',
    r'\g<1>' + ver + r'\g<2>', plist, count=1)
if n != 1:
    print("error: CFBundleShortVersionString not found in GnoixPlugin-Info.plist", file=sys.stderr)
    sys.exit(1)
with open('GnoixPlugin-Info.plist', 'w') as f:
    f.write(plist2)
print(f"  GnoixPlugin-Info.plist CFBundleShortVersionString -> {ver}")
# MagicDDModule.swift descriptor
path = 'Sources/MagicDDPlugin/MagicDDModule.swift'
with open(path) as f:
    swift = f.read()
swift2, n = re.subn(r'version: "[^"]*"', f'version: "{ver}"', swift, count=1)
if n != 1:
    print("error: version string not found in MagicDDModule.swift", file=sys.stderr)
    sys.exit(1)
with open(path, 'w') as f:
    f.write(swift2)
print(f"  MagicDDModule.swift version -> {ver}")
PYEOF

echo "MoriWeb staged:"
echo "  public/: $(find "$MORI_WEB/public" -type f | wc -l | tr -d ' ') files, $(du -sh "$MORI_WEB/public" | cut -f1)"
echo "  bundle.js: $(wc -c < "$BUNDLE" | tr -d ' ') bytes, sha256 $(shasum -a 256 "$BUNDLE" | cut -d' ' -f1)"
echo "  capacitor.config.json: $(cat "$MORI_WEB/capacitor.config.json" | tr -d '\n' | head -c 200)"
echo "  upstream version: $UPSTREAM_VERSION"
echo "  build version: $BUILD_VERSION"
