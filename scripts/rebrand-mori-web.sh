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
#   4. Follow-system theme (MagicDD addition, not upstream): mori_theme
#      gains a third value, "system", with a "Follow System" toggle in
#      Settings > Appearance next to Dark Mode. The page resolves it
#      through prefers-color-scheme and re-resolves live when the OS
#      appearance changes; the resolved light/dark (never "system") is
#      what goes to the native side. The label is added to all 11
#      locales. Classic Navigation Bar safe-area rule also lives in
#      duo.css (body.nav-classic .bottom-nav inset to the safe area).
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
        where = paths[0].parent if paths else "(no files)"
        fail(f"{where}: {old!r} found {total} times total, need >={minimum}")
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
    # end_sub None means delete through end of file (upstream removed the
    # trailing test-trigger block; the listeners now run to EOF).
    end = len(lines) if end_sub is None else next(
        (i for i, l in enumerate(lines) if end_sub in l), None)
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
replace(html, ">Mori</h1>", ">魔力</h1>")
replace(html, "Media saved in your Mori folders", "Media saved in your MagicDD folders")
replace(html, "No media found in your Mori folders yet.", "No media found in your MagicDD folders yet.")
replace(html, "/Download/Mori/Music", "/Download/MagicDD/Music")
replace(html, "/Download/Mori", "/Download/MagicDD")
# og:image / favicon point at assets/icon.png, which does not exist in
# public/ (dead 404s in the plugin) — drop the references.
delete_lines_containing(html, "assets/icon.png", 1, "dead icon references")

print("== index.html: delete About & Help + guide channel ==")
delete_div_block(html, 'data-target="settingsAbout"', "settings About menu item")
delete_div_block(html, 'id="settingsAbout"', "#settingsAbout sub-page")
delete_div_block(html, 'id="guideWaChannelBtn"', "guide WhatsApp channel item")
# The icon sprite keeps a WhatsApp symbol definition; with both channel
# items deleted nothing references it — contact residue, drop it too.
delete_lines_containing(html, 'id="i-whatsapp"', 1, "WhatsApp icon symbol")

# Follow-system theme toggle (MagicDD addition, not upstream): a
# "systemThemeToggle" next to the dark-mode toggle in Settings >
# Appearance, so the theme can follow the OS instead of being a manual
# light/dark only. Inserted right before the Compact Mode item (which
# follows Dark Mode), so it sits next to the theme controls. The icon
# is a half-filled circle (half dark, half light).
print("== index.html: follow-system theme toggle ==")
FOLLOW_SYSTEM_ITEM = """              <!-- Follow System -->
              <div class="settings-item">
                <div class="item-label">
                  <svg
                    viewBox="0 0 24 24"
                    width="18"
                    height="18"
                    fill="currentColor"
                  >
                    <path
                      d="M12 2a10 10 0 1 0 0 20V2z"
                    />
                  </svg>
                  <span data-i18n="label-follow-system">Follow System</span>
                </div>
                <div class="toggle-switch">
                  <input type="checkbox" id="systemThemeToggle" />
                  <label for="systemThemeToggle"></label>
                </div>
              </div>
"""
replace(html, '              </div>\n              <!-- Compact Mode -->',
        '              </div>\n' + FOLLOW_SYSTEM_ITEM + '              <!-- Compact Mode -->')

# ------------------------------------------------------- capacitor.config.json
cfg = root / "capacitor.config.json"
print("== capacitor.config.json ==")
replace(cfg, '"com.mori.downloader"', '"com.magicdd.app"')
replace(cfg, '"appName": "Mori"', '"appName": "魔力"')
# Upstream bundles the web app into www/ (webDir); we stage that bundle
# as MoriWeb/public, the layout the plugin ships, so repoint webDir.
replace(cfg, '"webDir": "www"', '"webDir": "public"', minimum=0)

# ------------------------------------------------------------------ share.html
share = pub / "share.html"
print("== share.html ==")
replace(share, "<title>Mori – Quick Save</title>", "<title>MagicDD – Quick Save</title>")
replace(share, "Mori Quick Save", "MagicDD Quick Save")

# ------------------------------------------------------------------------ CSS
css_files = sorted((pub / "css").glob("*.css"))
print("== css: watermarks + comments ==")
replace_many(css_files, 'content: "MORI"', 'content: "魔力"', minimum=4)
replace_many(css_files, "Mori", "MagicDD", minimum=0)

# ------------------------------------------------------------- i18n (11 locales)
locales = sorted((pub / "js" / "i18n" / "locales").glob("*.ts"))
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
# "Follow System" theme label (MagicDD addition, not upstream): the new
# systemThemeToggle in Settings > Appearance needs its label in every
# locale. Inserted right after label-darkmode, which every locale has.
FOLLOW_SYSTEM_LABELS = {
    "ar": "اتباع النظام",
    "ckb": "بەدوای سیستەم بکەوە",
    "en": "Follow System",
    "es": "Seguir el sistema",
    "hi": "सिस्टम का पालन करें",
    "id": "Ikuti Sistem",
    "ja": "システムに従う",
    "ko": "시스템 따르기",
    "ru": "Следовать системе",
    "tl": "Sundin ang System",
    "zh": "跟随系统",
}
for path in locales:
    stem = path.stem
    if stem not in FOLLOW_SYSTEM_LABELS:
        fail(f"{path}: no follow-system label for locale {stem}")
        continue
    s = read(path)
    idx = s.find('"label-darkmode"')
    if idx < 0:
        fail(f"{path}: label-darkmode not found")
        continue
    eol = s.find("\n", idx)
    if eol < 0:
        fail(f"{path}: label-darkmode line has no newline")
        continue
    label = FOLLOW_SYSTEM_LABELS[stem]
    s = s[:eol + 1] + f'  "label-follow-system": "{label}",\n' + s[eol + 1:]
    write(path, s)
print(f"  {len(locales)} files: added label-follow-system")

# ------------------------------------------------- JS: global brand patterns
# Folder defaults, filenames, user-agents and log tags use the same
# "Mori" strings in many files (storage.js, gallery.js, tools/index.js,
# nativeDownload.js, http.js, ...). One global pass over every JS file
# (except bundle.js) catches them all; the patterns are exact quoted or
# path-shaped strings, so bridge identifiers (MoriMainBridge etc.) can
# never match. Order matters: "Download/Mori" before "Mori/Music".
js_files = [p for p in (pub / "js").rglob("*.ts") if p.name != "global.d.ts"]
js_files += [p for p in (pub / "js").rglob("*.js") if p.name != "bundle.js"]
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
    ("Mori PIN", "MagicDD PIN", 0),
    ("// Mori Scraper Engine Runtime Loader", "// MagicDD Scraper Engine Runtime Loader", 0),
]
for old, new, minimum in GLOBAL_PATTERNS:
    replace_many(js_files, old, new, minimum=minimum)

print("== js: one-off brand strings ==")
replace(pub / "js" / "modules" / "authManager.ts", '"Mori Privacy Lock"', '"MagicDD Privacy Lock"')
# Dead update-check constants (checkUpdate has no caller after the listener
# deletion below) — repoint them at this repo so no upstream URL remains.
# UPDATE_CHECK_URL / REPO_URL are template literals built from GITHUB_REPO,
# so one replacement covers all three.
replace(pub / "js" / "modules" / "core.ts", "coflyn/Mori", "iSkyJIE/MagicDD_Plugin")
# New upstream comment naming Mori (history.ts, 4.10.0).
replace(pub / "js" / "modules" / "history.ts",
        "files Mori cannot check are left out",
        "files MagicDD cannot check are left out")

# ------------------------------------------------------- JS: delete about code
print("== js: delete about/contact code ==")
delete_brace_block(pub / "js" / "modules" / "update.ts",
                   "export async function autoCheckUpdate() {", "autoCheckUpdate()")
delete_line_range(pub / "js" / "modules" / "update.ts",
                  'checkUpdateBtn?.addEventListener("click", checkUpdate);',
                  None,
                  "update/about/share listeners")
delete_line_range(pub / "js" / "modules" / "settings" / "language.ts",
                  "// Report bug and request feature (WhatsApp or GitHub issue)",
                  "// Close dropdowns when clicking outside",
                  "openFeedbackDialog + reportBug/requestFeature/waChannel listeners")
delete_lines_containing(pub / "js" / "modules" / "settings" / "language.ts",
                        "reportBugBtn,", 1, "dead reportBugBtn import")
delete_brace_block(pub / "js" / "app.ts",
                   'getElementById("guideWaChannelBtn")', "guide channel listener")

# Swipe-to-switch pages OFF: Mori's app.js has a document-level
# touchend handler that switches pages on a horizontal swipe. The user
# asked for it to be off. Both switchPage calls are unique in app.js.
replace(pub / "js" / "app.ts",
        "switchPage(activePages[currentIndex + 1]);",
        "/* swipe-to-switch disabled */")
replace(pub / "js" / "app.ts",
        "switchPage(activePages[currentIndex - 1]);",
        "/* swipe-to-switch disabled */")

# Follow-system theme (MagicDD addition, not upstream): mori_theme gains
# a third value, "system". The page only ever uses "light"/"dark" via
# data-theme; "system" is resolved here through prefers-color-scheme
# and re-resolved live when the OS appearance changes. The resolved
# value (never "system") is what goes to the native side, so the native
# nav bar always gets a real light/dark. While "system" is on, the
# dark-mode toggle is disabled and mirrors the resolved theme.
print("== js: follow-system theme ==")
replace(pub / "js" / "modules" / "settings" / "appearance.ts", """export function initAppearance() {
  // Theme
  const savedTheme = localStorage.getItem("mori_theme") || "light";
  document.documentElement.setAttribute("data-theme", savedTheme);
  if (darkModeToggle) darkModeToggle.checked = savedTheme === "dark";

  darkModeToggle?.addEventListener("change", (e) => {
    const theme = (e as CheckboxEvent).target.checked ? "dark" : "light";
    switchInstant(() => {
      document.documentElement.setAttribute("data-theme", theme);
      localStorage.setItem("mori_theme", theme);
      syncSettingToNative("mori_theme", theme);
      applyColorAccent();
    });
    const lang = translations[currentLang] || translations.en;
    showToast(
      (e as CheckboxEvent).target.checked
        ? lang["toast-darkmode-on"] || "Dark mode enabled"
        : lang["toast-darkmode-off"] || "Light mode enabled",
    );
  });""", """export function initAppearance() {
  // 1. Theme initialization. mori_theme is "light", "dark", or "system"
  // (follow the OS). The page only ever uses "light"/"dark" via
  // data-theme; "system" is resolved here through prefers-color-scheme
  // and re-resolved live when the OS appearance changes. The resolved
  // value (never "system") is what goes to the native side, so the
  // native nav bar always gets a real light/dark.
  const systemThemeToggle = document.getElementById("systemThemeToggle");
  const mediaDark = window.matchMedia("(prefers-color-scheme: dark)");
  const resolveTheme = () => {
    const saved = localStorage.getItem("mori_theme") || "light";
    if (saved === "system") return mediaDark.matches ? "dark" : "light";
    return saved;
  };
  const applyTheme = (sync) => {
    const theme = resolveTheme();
    const following = localStorage.getItem("mori_theme") === "system";
    document.documentElement.setAttribute("data-theme", theme);
    if (darkModeToggle) {
      darkModeToggle.checked = theme === "dark";
      darkModeToggle.disabled = following;
    }
    if (systemThemeToggle) systemThemeToggle.checked = following;
    if (sync) syncSettingToNative("mori_theme", theme);
    applyColorAccent();
  };
  const setManualTheme = (theme) => {
    localStorage.setItem("mori_theme", theme);
    switchInstant(() => applyTheme(true));
  };
  applyTheme(false);
  systemThemeToggle?.addEventListener("change", (e) => {
    if ((e as CheckboxEvent).target.checked) {
      localStorage.setItem("mori_theme", "system");
      switchInstant(() => applyTheme(true));
    } else {
      setManualTheme(darkModeToggle?.checked ? "dark" : "light");
    }
  });
  mediaDark.addEventListener("change", () => {
    if (localStorage.getItem("mori_theme") === "system") {
      switchInstant(() => applyTheme(true));
    }
  });

  darkModeToggle?.addEventListener("change", (e) => {
    const theme = (e as CheckboxEvent).target.checked ? "dark" : "light";
    setManualTheme(theme);
    const lang = translations[currentLang] || translations.en;
    showToast(
      (e as CheckboxEvent).target.checked
        ? lang["toast-darkmode-on"] || "Dark mode enabled"
        : lang["toast-darkmode-off"] || "Light mode enabled",
    );
  });""")

# ------------------------------------------- Duo wide-screen CSS (css/duo.css)
print("== css/duo.css: iPhone Duo unfolded screen ==")
duo_css = """/* MagicDD — dynamic width. The web app uses the width it is given:
   the container is fluid (no fixed 500px cap) so a wide screen does
   not leave a big empty area on the sides. The grids gain columns as
   the viewport widens — 2 columns on a narrow phone screen, 3 on a
   medium width, 4 on the wide unfolded screen — so the extra width is
   filled with more items, not by stretching the items themselves.
   The floating buttons anchor to the viewport edge now that the
   container is full-width; the app's own column-edge formula would
   leave them floating inside the content on a wide screen.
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
/* Fluid container: no fixed 500px cap. The web view is full-bleed, so
   the container pads the CONTENT in from every safe-area edge (top,
   bottom, left, right): only the background extends under the bars
   and the Duo rail, the content itself stays clear of them. */
.app-container {
  max-width: 100%;
  padding-top: calc(12px + env(safe-area-inset-top, 0px));
  padding-bottom: calc(80px + env(safe-area-inset-bottom, 0px));
  padding-left: calc(20px + env(safe-area-inset-left, 0px));
  padding-right: calc(20px + env(safe-area-inset-right, 0px));
}
/* Platform grid: more columns as the viewport widens, items stay the
   same size. 2 columns narrow, 3 at medium width, 4 on the wide
   unfolded screen. */
@media (min-width: 550px) {
  .platform-chips {
    grid-template-columns: repeat(3, 1fr);
  }
}
@media (min-width: 750px) {
  .platform-chips {
    grid-template-columns: repeat(4, 1fr);
  }
}
/* Gallery grid: the app already goes to 3 columns at 480px; add a
   fourth column on the wide unfolded screen. */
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
/* Floating buttons: anchor to the viewport edge, plus the safe-area
   inset on that side — the web view is full-bleed now, so a flat 20px
   would put them under the Duo side rail / status bar. */
.mori-fab-actions {
  right: calc(20px + env(safe-area-inset-right, 0px));
}
.mori-left-nav {
  left: calc(20px + env(safe-area-inset-left, 0px));
}
.download-bubble-container {
  left: calc(16px + env(safe-area-inset-left, 0px)) !important;
}
/* Modals (first-run user guide, result dialogs): upstream pins the
   overlay to the full viewport (top/left/right/bottom 0), so the dimmed
   backdrop and the centered dialog slide under the native navigation
   bar / side rail and the status bar — on Duo the guide dialog runs
   under the rail and its buttons get cut off. Inset the overlay to the
   safe area so the dialog stays clear of the bars. */
.modal-overlay {
  top: env(safe-area-inset-top, 0px);
  left: env(safe-area-inset-left, 0px);
  right: env(safe-area-inset-right, 0px);
  bottom: env(safe-area-inset-bottom, 0px);
}
/* Classic Navigation Bar (Settings > Appearance > Classic Navigation
   Bar): upstream pins the bottom nav to the viewport edges (left: 0;
   right: 0; width: 100%), which puts its ends under the Duo native
   side rail — the outer buttons get covered and the bar sits off-center
   against the safe area. Inset it by the safe area on both sides so
   the bar and its buttons stay visible and tappable. width: auto is
   required: with left + right + width: 100% all set, the fixed element
   would ignore right and overflow past the right edge by the left
   inset. max-width: 500px (upstream) is removed: on Duo's wide forms
   a 500px cap leaves a narrow strip in the middle of the screen
   instead of a bar that spans the safe area. The bottom padding
   already accounts for the home indicator via
   env(safe-area-inset-bottom). */
body.nav-classic .bottom-nav {
  left: env(safe-area-inset-left, 0px);
  right: env(safe-area-inset-right, 0px);
  width: auto;
  max-width: none;
}
/* Liquid glass classic navbar: upstream turns the bar into a floating
   capsule pinned 12px from the viewport edges with a 476px cap
   (liquid.css, higher specificity than the classic rule above, so it
   wins). On Duo a flat 12px puts the capsule under the native side
   rail, outside the safe area. Keep the 12px float margin and the
   476px cap (uncapped, the capsule is too wide in landscape; the
   base margin: 0 auto keeps it centered), just add the safe-area
   inset on each side so it never goes under the rail. The bottom
   offset already includes env(safe-area-inset-bottom) upstream. */
html body.glass-liquid.nav-classic .bottom-nav {
  left: calc(12px + env(safe-area-inset-left, 0px));
  right: calc(12px + env(safe-area-inset-right, 0px));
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
if '"webDir": "public"' not in cfg_text:
    fail("capacitor.config.json: webDir is not public")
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

# Bundle the rebranded source the way upstream does (scripts/build-web.mjs
# in coflyn/Mori): index.html loads dist/app.js and the locales are
# TypeScript, so the source tree no longer runs as-is. Assemble the
# shipped root — public/ minus the JS source, keeping the runtime JS
# loaded by path (js/vendor/, js/scrapers/bundle.js) — esbuild the two
# entry points into dist/, then stage the result as MoriWeb/public, the
# layout the plugin has always shipped. esbuild is a pinned
# devDependency (package.json); CI's npm ci installs it.
echo
echo "== bundling web app (esbuild) =="
if [[ ! -x node_modules/.bin/esbuild ]]; then
  echo "error: node_modules/.bin/esbuild missing — run 'npm ci' first" >&2
  exit 1
fi
OUT="$MORI_WEB/www-out"
rm -rf "$OUT"
mkdir -p "$OUT"
python3 - "$MORI_WEB/public" "$OUT" <<'PYEOF'
import pathlib
import shutil
import sys

src = pathlib.Path(sys.argv[1])
out = pathlib.Path(sys.argv[2])
# JS loaded by path at runtime rather than imported, so it ships as is
# (same keep-list as upstream build-web.mjs).
RUNTIME_JS = ("js/vendor/", "js/scrapers/bundle.js")
for p in sorted(src.rglob("*")):
    if p.is_dir():
        continue
    rel = p.relative_to(src).as_posix()
    if rel.startswith("dist/") or rel.endswith(".DS_Store"):
        continue
    if rel.startswith("js/") and not rel.startswith(RUNTIME_JS):
        continue
    dest = out / rel
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(p, dest)
print(f"  assembled shipped root: {sum(1 for _ in out.rglob('*') if _.is_file())} files before bundling")
PYEOF
node_modules/.bin/esbuild "$MORI_WEB/public/js/app.ts" "$MORI_WEB/public/js/share.ts" \
  --bundle --splitting --format=esm --minify --target=es2020 \
  --outdir="$OUT/dist"
rm -rf "$MORI_WEB/public"
mv "$OUT" "$MORI_WEB/public"

# Post-bundle checks: the shipped root must be the bundled app, branded,
# with the runtime scraper bundle and Duo CSS, and no contact residue.
for f in index.html dist/app.js dist/share.js js/scrapers/bundle.js css/duo.css; do
  if [[ ! -s "$MORI_WEB/public/$f" ]]; then
    echo "error: bundled $MORI_WEB/public/$f missing or empty" >&2
    exit 1
  fi
done
grep -q "<title>魔力</title>" "$MORI_WEB/public/index.html" || {
  echo "error: bundled index.html lost the MagicDD title" >&2; exit 1; }
grep -q "dist/app.js" "$MORI_WEB/public/index.html" || {
  echo "error: bundled index.html does not load dist/app.js" >&2; exit 1; }
if [[ -d "$MORI_WEB/public/js/modules" ]]; then
  echo "error: JS source leaked into the shipped root" >&2
  exit 1
fi
if grep -rIlF --exclude=bundle.js -e coflyn -e "wa.me" -e whatsapp \
     -e 6285194858996 "$MORI_WEB/public" | grep -q .; then
  echo "error: contact residue in bundled output:" >&2
  grep -rIlF --exclude=bundle.js -e coflyn -e "wa.me" -e whatsapp \
    -e 6285194858996 "$MORI_WEB/public" >&2
  exit 1
fi
echo "  bundled: $(find "$MORI_WEB/public" -type f | wc -l | tr -d ' ') files shipped"

echo
echo "Done: $MORI_WEB is now branded MagicDD, contact/about pages removed,"
echo "iPhone Duo wide-screen CSS added (see css/duo.css), and the web app"
echo "bundled into $MORI_WEB/public (dist/app.js + runtime JS)."
