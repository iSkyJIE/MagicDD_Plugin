#!/usr/bin/env bash
# Rebrand the staged Mori web app as MagicDD (魔力) + remove contact/about
# pages + add iPhone Duo wide-screen CSS. Runs AFTER fetch-mori-web.sh
# (which stages upstream main under MoriWeb/) and BEFORE package-plugin.sh.
#
#   bash scripts/rebrand-mori-web.sh
#
# Why patch at fetch time instead of committing a patched copy: the web app
# is fetched fresh from upstream main on every build (dynamic updates are
# a requirement), so the rebrand must be a deterministic script, not a
# one-off edit. Every edit below asserts its markers exist; if upstream
# drifts, this script FAILS LOUDLY instead of shipping a half-branded app.
#
# What changes (all in MoriWeb/, never in the upstream clone):
#   1. Visible brand: "Mori" -> "MagicDD" / "魔力" in index.html, all 11
#      i18n locales, CSS comments + the 5 "MORI" watermarks, default
#      download folder names (Download/Mori -> Download/MagicDD, and the
#      Music/Pictures/Documents/Movies/DCIM variants), capacitor.config.json
#      (appId/appName), share.html.
#   2. Contact/about deleted: the whole #settingsAbout sub-page + its
#      settings-menu entry (version check, How to Use, About Mori, Share
#      Mori App, Report a Bug / Request Feature with the developer's
#      WhatsApp number + GitHub issues URL, WhatsApp channel, Developer
#      links: GitHub / Buy Me a Coffee / Sociabuzz / Instagram), the
#      WhatsApp channel item in the first-run guide overlay, and the JS
#      listeners that drove them (update.js checkUpdate/autoCheckUpdate +
#      howToUse/about/share listeners; language.js openFeedbackDialog +
#      reportBug/requestFeature/waChannel listeners; app.js guide channel
#      listener). No more requests to api.github.com/repos/coflyn/Mori:
#      autoCheckUpdate() is deleted, checkUpdate() has no caller left.
#   3. iPhone Duo: css/duo.css makes the web app fluid — the container
#      has no fixed 500px cap (a fixed column leaves a big empty area
#      on the wide unfolded screen) and the grids gain columns as the
#      viewport widens (2 / 3 / 4), so the extra width is filled with
#      more items, not by stretching the items. The HTML bottom nav is
#      hidden at every width (the native toolbar is the menu; the HTML nav
#      sits behind the host tab bar).
#
# What is deliberately NOT touched (invisible, and renaming would break
# the bridge): bundle.js internals (__MoriCoreScrapers, MoriMainBridge,
# MoriShareBridge identifiers), CSS class names (mori-*), localStorage
# keys (mori_*), internal JS identifiers (saveBlobToMori,
# toggleMoriFavorite, hasMoriBridge, MoriSecurity, ... — see ALLOW_MORI
# below), the native MoriBridgeManager.swift (same names), and the GPL
# copyright header in js/scrapers/index.js (a legal notice, not branding).
# The dead update-check code (checkUpdate/showUpdateModal/fetchLatestRelease
# + GITHUB_REPO constant, repointed at this repo) stays but never runs.
set -euo pipefail

cd "$(dirname "$0")/.."

MORI_WEB="${MORI_WEB:-MoriWeb}"
if [[ ! -d "$MORI_WEB/public" ]]; then
  echo "error: $MORI_WEB/public not found — run 'bash scripts/fetch-mori-web.sh' first" >&2
  exit 1
fi

python3 - "$MORI_WEB" <<'PYEOF'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
pub = root / "public"
failures = []


def fail(msg):
    failures.append(msg)


def read(p):
    return pathlib.Path(p).read_text(encoding="utf-8")


def write(p, s):
    pathlib.Path(p).write_text(s, encoding="utf-8")


def replace(path, old, new, minimum=1):
    """Replace every occurrence in one file; fail if fewer than `minimum`."""
    p = pathlib.Path(path)
    s = read(p)
    n = s.count(old)
    if n < minimum:
        fail(f"{path}: {old!r} found {n} times, need >={minimum}")
        return
    write(p, s.replace(old, new))
    print(f"  {path}: {old!r} -> {new!r} x{n}")


def replace_many(paths, old, new, minimum=1):
    """Replace every occurrence across files; fail if total < `minimum`."""
    total = 0
    for path in paths:
        s = read(path)
        total += s.count(old)
        write(path, s.replace(old, new))
    if total < minimum:
        fail(f"{paths[0].parent}: {old!r} found {total} times total, need >={minimum}")
        return
    print(f"  {len(paths)} files: {old!r} -> {new!r} x{total}")


def delete_div_block(path, marker, label):
    """Delete the <div ...marker...>...</div> block (div-depth counting)."""
    p = pathlib.Path(path)
    lines = read(p).splitlines(keepends=True)
    start = next((i for i, l in enumerate(lines) if marker in l), None)
    if start is None:
        fail(f"{path}: div marker not found: {marker}")
        return
    depth = 0
    end = None
    for i in range(start, len(lines)):
        depth += len(re.findall(r"<div[\s>]", lines[i]))
        depth -= lines[i].count("</div>")
        if depth == 0:
            end = i
            break
    if end is None:
        fail(f"{path}: unmatched <div> for {label}")
        return
    del lines[start:end + 1]
    write(p, "".join(lines))
    print(f"  {path}: deleted {label} ({end - start + 1} lines)")


def delete_line_range(path, start_sub, end_sub, label):
    """Delete lines from the line containing start_sub up to (excluding)
    the line containing end_sub."""
    p = pathlib.Path(path)
    lines = read(p).splitlines(keepends=True)
    start = next((i for i, l in enumerate(lines) if start_sub in l), None)
    end = next((i for i, l in enumerate(lines) if end_sub in l), None)
    if start is None:
        fail(f"{path}: start marker not found: {start_sub}")
        return
    if end is None:
        fail(f"{path}: end marker not found: {end_sub}")
        return
    if end <= start:
        fail(f"{path}: end before start for {label}")
        return
    del lines[start:end]
    write(p, "".join(lines))
    print(f"  {path}: deleted {label} ({end - start} lines)")


def delete_brace_block(path, start_sub, label):
    """Delete from the line containing start_sub through the line where
    brace depth returns to 0."""
    p = pathlib.Path(path)
    lines = read(p).splitlines(keepends=True)
    start = next((i for i, l in enumerate(lines) if start_sub in l), None)
    if start is None:
        fail(f"{path}: brace marker not found: {start_sub}")
        return
    depth = 0
    end = None
    for i in range(start, len(lines)):
        depth += lines[i].count("{") - lines[i].count("}")
        if depth == 0:
            end = i
            break
    if end is None:
        fail(f"{path}: unmatched braces for {label}")
        return
    del lines[start:end + 1]
    write(p, "".join(lines))
    print(f"  {path}: deleted {label} ({end - start + 1} lines)")


def delete_lines_containing(path, sub, expected, label):
    p = pathlib.Path(path)
    lines = read(p).splitlines(keepends=True)
    kept = [l for l in lines if sub not in l]
    removed = len(lines) - len(kept)
    if removed != expected:
        fail(f"{path}: lines containing {sub!r}: removed {removed}, expected {expected}")
        return
    write(p, "".join(kept))
    print(f"  {path}: deleted {label} ({removed} lines)")


# ---------------------------------------------------------------- index.html
html = pub / "index.html"
print("== index.html: brand ==")
replace(html, "<title>Mori</title>", "<title>魔力</title>")
replace(html, 'content="Mori"', 'content="魔力"')
replace(html, ">Mori</h1>", ">魔力</h1>")
replace(html, "Media saved in your Mori folders", "Media saved in your MagicDD folders")
replace(html, "No media found in your Mori folders yet.", "No media found in your MagicDD folders yet.")
replace(html, "/Download/Mori/Music", "/Download/MagicDD/Music")
replace(html, "/Download/Mori", "/Download/MagicDD")
# og:image / favicon point at assets/icon.png, which does not exist in
# public/ (dead 404s in the plugin) — drop the references.
delete_lines_containing(html, "assets/icon.png", 2, "dead icon references")

print("== index.html: delete About & Help + guide channel ==")
delete_div_block(html, 'data-target="settingsAbout"', "settings About menu item")
delete_div_block(html, 'id="settingsAbout"', "#settingsAbout sub-page")
delete_div_block(html, 'id="guideWaChannelBtn"', "guide WhatsApp channel item")

# ------------------------------------------------------- capacitor.config.json
cfg = root / "capacitor.config.json"
print("== capacitor.config.json ==")
replace(cfg, '"com.mori.downloader"', '"com.magicdd.app"')
replace(cfg, '"appName": "Mori"', '"appName": "魔力"')

# ------------------------------------------------------------------ share.html
share = pub / "share.html"
print("== share.html ==")
replace(share, "<title>Mori – Quick Save</title>", "<title>MagicDD – Quick Save</title>")
replace(share, "Mori Quick Save", "MagicDD Quick Save")
replace(share, "using Mori design tokens", "using MagicDD design tokens")

# ------------------------------------------------------------------------ CSS
css_files = sorted((pub / "css").glob("*.css"))
print("== css: watermarks + comments ==")
replace_many(css_files, 'content: "MORI"', 'content: "魔力"', minimum=5)
replace_many(css_files, "Mori", "MagicDD", minimum=4)

# ------------------------------------------------------------- i18n (11 locales)
locales = sorted((pub / "js" / "i18n" / "locales").glob("*.js"))
print("== i18n locales ==")
replace_many(locales, "https://github.com/coflyn/Mori", "https://github.com/iSkyJIE/MagicDD_Plugin", minimum=11)
replace_many(locales, "Coflyn", "iSkyJIE", minimum=0)
replace_many(locales, "coflyn", "iSkyJIE", minimum=10)
replace_many(locales, "Mori", "MagicDD", minimum=60)
# The 4 WhatsApp keys belong to the deleted guide channel item + feedback
# dialog — dead strings, but they are contact residue, so delete the keys
# (a key line is one whole line; deleting it cannot break the object —
# trailing commas before } are legal JS). Per-file counts vary by locale
# (ar/ckb/hi carry 2 of the 4); the verifier below asserts zero "whatsapp"
# remains anywhere.
WA_KEYS = ("guide-wa-channel", "label-opening-wa", "label-whatsapp-channel", "btn-whatsapp")
wa_total = 0
for path in locales:
    lines = read(path).splitlines(keepends=True)
    kept = [l for l in lines
            if not re.match(r'\s*"(?:' + "|".join(WA_KEYS) + r')"\s*:', l)]
    dropped = len(lines) - len(kept)
    if dropped < 1:
        fail(f"{path}: no WhatsApp i18n key deleted")
    wa_total += dropped
    write(path, "".join(kept))
if wa_total < 30:
    fail(f"locales: only {wa_total} WhatsApp keys deleted, expected >=30")
print(f"  {len(locales)} files: deleted WhatsApp i18n keys x{wa_total}")

# ------------------------------------------------- JS: global brand patterns
# Folder defaults, filenames, user-agents and log tags use the same
# "Mori" strings in many files (storage.js, gallery.js, tools/index.js,
# nativeDownload.js, http.js, ...). One global pass over every JS file
# (except bundle.js) catches them all; the patterns are exact quoted or
# path-shaped strings, so bridge identifiers (MoriMainBridge etc.) can
# never match. Order matters: "Download/Mori" before "Mori/Music".
js_files = [p for p in (pub / "js").rglob("*.js") if p.name != "bundle.js"]
print("== js: global brand patterns ==")
GLOBAL_PATTERNS = [
    ("Download/Mori", "Download/MagicDD", 1),
    ("Music/Mori", "Music/MagicDD", 1),
    ("Pictures/Mori", "Pictures/MagicDD", 1),
    ("Documents/Mori", "Documents/MagicDD", 1),
    ("Movies/Mori", "Movies/MagicDD", 1),
    ("DCIM/Mori", "DCIM/MagicDD", 1),
    ("Mori/Music", "MagicDD/Music", 1),
    ('"Mori"', '"MagicDD"', 1),
    ("Mori_Media", "MagicDD_Media", 1),
    ("Mori Media", "MagicDD Media", 1),
    ("Mori_Batch_Album", "MagicDD_Batch_Album", 1),
    ("Mori folders", "MagicDD folders", 1),
    ("Mori-App", "MagicDD-App", 1),
    ("MoriApp", "MagicDDApp", 1),
    ("Mori-v", "MagicDD-v", 1),
    # Upstream repo URL inside dead test code (minimum 0: the test trigger
    # may go away upstream; the verifier below still forbids any "coflyn").
    ("https://github.com/coflyn/Mori", "https://github.com/iSkyJIE/MagicDD_Plugin", 0),
    ('"[Mori', '"[MagicDD', 1),
    # Comment-only phrases (minimum 0: invisible, upstream may reword).
    ("Mori download history cache", "MagicDD download history cache", 0),
    ("a single Mori setting", "a single MagicDD setting", 0),
    ("already included in Mori", "already included in MagicDD", 0),
    ("Mori knows how to keep", "MagicDD knows how to keep", 0),
    ("// Mori Scraper Engine Runtime Loader", "// MagicDD Scraper Engine Runtime Loader", 0),
]
for old, new, minimum in GLOBAL_PATTERNS:
    replace_many(js_files, old, new, minimum=minimum)

print("== js: one-off brand strings ==")
replace(pub / "js" / "modules" / "authManager.js", '"Mori Privacy Lock"', '"MagicDD Privacy Lock"')
# Dead update-check constants (checkUpdate has no caller after the listener
# deletion below) — repoint them at this repo so no upstream URL remains.
# UPDATE_CHECK_URL / REPO_URL are template literals built from GITHUB_REPO,
# so one replacement covers all three.
replace(pub / "js" / "modules" / "core.js", "coflyn/Mori", "iSkyJIE/MagicDD_Plugin")

# ------------------------------------------------------- JS: delete about code
print("== js: delete about/contact code ==")
delete_brace_block(pub / "js" / "modules" / "update.js",
                   "export async function autoCheckUpdate() {", "autoCheckUpdate()")
delete_line_range(pub / "js" / "modules" / "update.js",
                  'checkUpdateBtn?.addEventListener("click", checkUpdate);',
                  "// Test trigger for development/testing popup",
                  "update/about/share listeners")
delete_line_range(pub / "js" / "modules" / "settings" / "language.js",
                  "// 4. Report Bug & Request Feature",
                  "// 6. Close dropdowns when clicking outside",
                  "openFeedbackDialog + reportBug/requestFeature/waChannel listeners")
delete_lines_containing(pub / "js" / "modules" / "settings" / "language.js",
                        "reportBugBtn,", 1, "dead reportBugBtn import")
delete_brace_block(pub / "js" / "app.js",
                   'getElementById("guideWaChannelBtn")', "guide channel listener")

# Disable swipe-to-switch-pages (user asked 2026-12-04 13:43 HST):
# Mori's app.js has a document-level touchstart/touchend pair that
# switches pages on a horizontal swipe (>=100px). Both switchPage calls
# are unique strings in upstream app.js; replacing each with a comment
# keeps the if/else structure valid while killing the gesture.
replace(pub / "js" / "app.js",
        "switchPage(activePages[currentIndex + 1]);",
        "/* swipe-to-switch disabled */", 1)
replace(pub / "js" / "app.js",
        "switchPage(activePages[currentIndex - 1]);",
        "/* swipe-to-switch disabled */", 1)

# ------------------------------------------- Duo wide-screen CSS (css/duo.css)
print("== css/duo.css: iPhone Duo unfolded screen ==")
duo_css = """/* MagicDD — dynamic width. The web app uses the width it is given:
   the container is fluid (no fixed 500px cap) so a wide screen does
   not leave a big empty area on the sides. The grids gain columns as
   the viewport widens — 2 columns on a narrow phone screen, 4 on the
   wide unfolded screen — so the extra width is filled with more items,
   not by stretching the items themselves. Columns are always EVEN
   (2 or 4, never 3): an odd column count puts the middle column
   across the fold hinge on the inner display. The floating buttons
   anchor to the viewport edge now that the container is full-width;
   the app's own column-edge formula would leave them floating inside
   the content on a wide screen.
   The HTML bottom nav is hidden at every width: the native toolbar is
   the menu now, the HTML nav sits behind the host tab bar, and its
   middle button is what a swipe near the bottom can hit by accident. */

/* The native navigation bar already provides the top structure, and the
   page is short, so the web app's roomy container padding reads as blank
   bands top and bottom (a native page like Novel has none). Shrink the
   fixed part of the padding at every width; the safe-area part stays so
   the content still clears the status bar, the home indicator and the
   host's floating tab bar at the bottom. The HTML bottom nav is hidden
   (see above), so there is no HTML nav left to clear. */
.bottom-nav {
  display: none !important;
}
/* Fluid container: no fixed 500px cap. The web view is inset by the
   safe area, so filling its width stays clear of the Duo rail. */
.app-container {
  max-width: 100%;
  padding-top: calc(12px + env(safe-area-inset-top, 0px));
  padding-bottom: calc(80px + env(safe-area-inset-bottom, 0px));
}
/* Platform grid: more columns as the viewport widens, items stay the
   same size. 2 columns narrow, 4 at 550px and up — straight from 2
   to 4, never 3: a 3-column middle column would cross the fold hinge
   on the inner display. The breakpoint is 550px so the unfolded
   portrait screen (626px) also gets four columns. */
@media (min-width: 550px) {
  .platform-chips {
    grid-template-columns: repeat(4, 1fr);
  }
}
/* Gallery grid: the app already goes to 3 columns at 480px, which
   puts a middle column across the fold hinge — force 2 columns for
   the 480-559px window, then 4 columns on the wide unfolded screen. */
@media (min-width: 480px) and (max-width: 559px) {
  .gallery-grid {
    grid-template-columns: repeat(2, 1fr);
  }
}
@media (min-width: 750px) {
  .gallery-grid {
    grid-template-columns: repeat(4, 1fr);
  }
}
/* Tools list: two columns on a wide screen so the list does not run
   as one long narrow column with a big empty area beside it. The
   breakpoint is 550px so the unfolded portrait screen (626px) also
   gets two columns, not just the wide landscape screen. */
@media (min-width: 550px) {
  .tools-grid {
    display: grid;
    grid-template-columns: repeat(2, 1fr);
    gap: 12px;
  }
}
/* History and settings are lists: on a wide screen they go two
   columns instead of one long stretched column, so the width is used
   by more items — no width cap anywhere (a cap would leave empty
   areas on the sides) and no stretched rows. The breakpoint is 550px
   so the unfolded portrait screen (626px) also gets two columns. */
@media (min-width: 550px) {
  .history-list {
    display: grid;
    grid-template-columns: repeat(2, 1fr);
  }
  .settings-menu-list {
    display: grid;
    grid-template-columns: repeat(2, 1fr);
  }
}
/* Floating buttons: anchor to the viewport edge. The container is
   full-width now, so the column-edge formula would put them inside
   the content on a wide screen. */
.mori-fab-actions {
  right: 20px;
}
.mori-left-nav {
  left: 20px;
}
.download-bubble-container {
  left: 16px;
}
/* Card glass, strengthened: the glass setting is a card effect, and
   on a uniform solid page background the upstream blur has nothing
   to blur, so subtle and deep look identical. Make the difference
   visible — lower the card background opacity and raise the blur so
   the two levels actually read apart. Same selectors as the glass
   rules in the theme stylesheet, and this file loads after it, so
   these win. */
body.glass-subtle .settings-list,
body.glass-subtle .settings-menu-item,
body.glass-subtle .custom-toast,
body.glass-subtle .media-card,
body.glass-subtle .result-card,
body.glass-subtle .history-item,
body.glass-subtle .bg-anim-card,
body.glass-subtle .back-btn-settings {
  background: rgba(var(--surface-rgb), 0.72) !important;
  backdrop-filter: blur(12px) saturate(130%) !important;
  -webkit-backdrop-filter: blur(12px) saturate(130%) !important;
}
body.glass-deep .settings-list,
body.glass-deep .settings-menu-item,
body.glass-deep .custom-toast,
body.glass-deep .media-card,
body.glass-deep .result-card,
body.glass-deep .history-item,
body.glass-deep .bg-anim-card,
body.glass-deep .back-btn-settings {
  background: rgba(var(--surface-rgb), 0.55) !important;
  backdrop-filter: blur(20px) saturate(150%) !important;
  -webkit-backdrop-filter: blur(20px) saturate(150%) !important;
  border: 1px solid rgba(var(--primary-rgb), 0.28) !important;
}
"""
(pub / "css" / "duo.css").write_text(duo_css, encoding="utf-8")
style = pub / "css" / "style.css"
s = read(style)
if '@import "./duo.css";' in s:
    fail("css/style.css: duo.css import already present (rebrand ran twice?)")
elif '@import "./layout.css";' not in s:
    fail("css/style.css: layout.css import not found")
else:
    write(style, s.rstrip("\n") + '\n@import "./duo.css";\n')
    print("  css/style.css: appended @import \"./duo.css\"")

# ------------------------------------------------------------- final verification
print("== verifying rebrand ==")
FORBIDDEN = ["coflyn", "buymeacoffee", "sociabuzz", "wa.me", "whatsapp",
             "6285194858996", "instagram.com/_coflyn",
             "settingsAbout", "guideWaChannelBtn", "About Mori", "Share Mori"]
# Internal identifiers that are invisible and must keep their names because
# the native bridge and the web app call each other by them.
ALLOW_MORI = ["MoriMainBridge", "MoriShareBridge", "MoriPlayer", "MoriSecurity",
              "MoriCoreScrapers", "hasMoriBridge", "saveBlobToMori",
              "toggleMoriFavorite", "safeSetMoriHistory", "onMoriConfigReady"]
for path in sorted(pub.rglob("*")):
    if not path.is_file() or path.name == "bundle.js":
        continue
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        continue
    rel = path.relative_to(pub)
    # GPL copyright headers are legal notices, not branding — exempt them.
    lines = [l for l in text.splitlines() if "General Public License" not in l]
    scrubbed = "\n".join(lines)
    low = scrubbed.lower()
    for bad in FORBIDDEN:
        if bad.lower() in low:
            fail(f"{rel}: forbidden string still present: {bad}")
    for ok in ALLOW_MORI:
        scrubbed = scrubbed.replace(ok, "")
    if "Mori" in scrubbed:
        m = re.search(r".{0,40}Mori.{0,40}", scrubbed)
        fail(f"{rel}: unexpected 'Mori' remains: ...{m.group(0) if m else ''}...")

html_text = read(pub / "index.html")
if "<title>魔力</title>" not in html_text:
    fail("index.html: <title>魔力</title> missing")
if ">魔力</h1>" not in html_text:
    fail("index.html: <h1>魔力</h1> missing")
cfg_text = read(root / "capacitor.config.json")
if '"appName": "魔力"' not in cfg_text:
    fail("capacitor.config.json: appName not rebranded")
if '"com.magicdd.app"' not in cfg_text:
    fail("capacitor.config.json: appId not rebranded")
if not (pub / "css" / "duo.css").exists():
    fail("css/duo.css missing")
if '@import "./duo.css";' not in read(pub / "css" / "style.css"):
    fail("css/style.css: duo.css import missing")

if failures:
    print("\nREBRAND FAILED:")
    for f in failures:
        print(f"  - {f}")
    sys.exit(1)
print("\nRebrand OK: MagicDD branding, no contact/about pages, Duo CSS added.")
PYEOF

echo
echo "Done: $MORI_WEB is now branded MagicDD, contact/about pages removed,"
echo "and iPhone Duo wide-screen CSS added (see css/duo.css)."
