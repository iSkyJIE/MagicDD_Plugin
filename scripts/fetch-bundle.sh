#!/usr/bin/env bash
# Fetch the Mori scraper engine (bundle.js) from upstream main and place it
# at Resources/bundle.js.
#
# Why not commit bundle.js? It is a 91 KB minified single file; the repo is
# created through the GitHub web editor, which cannot upload a file of that
# size reliably. The CI workflow runs this script before packaging, so the
# built plugin always embeds a fresh copy. Locally, run this script once
# after cloning to get the same file.
#
#   bash scripts/fetch-bundle.sh
#
# Source (GPL-3.0-or-later, coflyn/Mori, main branch — same source the
# plugin's runtime updater pulls from, so the bundled copy and later
# updates never diverge):
#   https://raw.githubusercontent.com/coflyn/Mori/main/public/js/scrapers/bundle.js
#
# NOTE: main moves (upstream commits almost daily), so no sha256 pin here.
# The script validates the download instead: non-empty AND contains
# `__MoriCoreScrapers`. The sha256 of the fetched copy is printed in the
# build log. (For reference, main at 2026-12-03 was
# bc8d1ce25f19bc94baad9fb2cab9d1687af558344d2322e3e7ec3b0a31169b89.
# The v4.7.0 release tag, published 2026-11-28, is older than main and is
# deliberately NOT used.)
set -euo pipefail

cd "$(dirname "$0")/.."

BUNDLE_URL="https://raw.githubusercontent.com/coflyn/Mori/main/public/js/scrapers/bundle.js"

mkdir -p Resources
echo "==> Fetching Mori bundle.js (main) ..."
curl -fsSL "$BUNDLE_URL" -o Resources/bundle.js

if [[ ! -s Resources/bundle.js ]]; then
  echo "error: bundle.js downloaded but empty" >&2
  exit 1
fi
if ! grep -q "__MoriCoreScrapers" Resources/bundle.js; then
  echo "error: bundle.js does not contain __MoriCoreScrapers" >&2
  exit 1
fi
SHA256="$(python3 -c "import hashlib; print(hashlib.sha256(open('Resources/bundle.js','rb').read()).hexdigest())")"
echo "bundle.js OK: $(wc -c < Resources/bundle.js | tr -d ' ') bytes, sha256 $SHA256"
