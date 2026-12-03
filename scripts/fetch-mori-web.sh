#!/usr/bin/env bash
# Fetch Mori's real web app (public/) + capacitor.config.json from upstream
# main and stage them under MoriWeb/ for the Xcode build.
#
# Mori's UI is plain HTML/CSS/JS (no build step): index.html loads a single
# module script (js/app.js) and Capacitor injects capacitor.js at runtime.
# The plugin hosts these exact files in a WKWebView via Capacitor iOS, so
# the interface and every feature are Mori itself — not a re-drawn imitation.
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

echo "MoriWeb staged:"
echo "  public/: $(find "$MORI_WEB/public" -type f | wc -l | tr -d ' ') files, $(du -sh "$MORI_WEB/public" | cut -f1)"
echo "  bundle.js: $(wc -c < "$BUNDLE" | tr -d ' ') bytes, sha256 $(shasum -a 256 "$BUNDLE" | cut -d' ' -f1)"
echo "  capacitor.config.json: $(cat "$MORI_WEB/capacitor.config.json" | tr -d '\n' | head -c 200)"
