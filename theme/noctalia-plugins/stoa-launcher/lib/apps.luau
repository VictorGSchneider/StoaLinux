--  ╔══════════════════════════════════════════════════════════════╗
--  ║  STOA LINUX — Launcher: application catalogue                ║
--  ║  Every visible .desktop entry, parsed once, searched often.  ║
--  ╚══════════════════════════════════════════════════════════════╝
--
--  The plugin API resolves icons (noctalia.appIconPath) but does not hand
--  out the list of installed applications, so this module walks the XDG
--  application directories itself, the way the built-in launcher does:
--
--    $XDG_DATA_HOME/applications  (default ~/.local/share/applications)
--    each $XDG_DATA_DIRS entry + /applications
--
--  The first directory that provides a desktop-file id wins, so a copy in
--  ~/.local/share/applications overrides the system one. Entries with
--  NoDisplay/Hidden, a failing TryExec, or an OnlyShowIn/NotShowIn that
--  excludes the current desktop are left out.
--
--  The scan runs asynchronously (one awk process, see SCAN), is cached for
--  the life of the panel runtime and is redone only when one of the
--  directories' mtime changes (a package was installed or removed), so
--  opening the launcher does not re-read ~200 files.
--
--  Lua 5.4-compatible subset of Luau (CI parses it with luac5.4).

local M = {}

-- ── Categories ──
-- Freedesktop main categories, in the order an app's "main" one is picked
-- (a game that is also a utility belongs in Games). `key` is what a
-- category folder stores; `glyph` is a Tabler icon.
M.CATEGORIES = {
    { key = "Game",        glyph = "device-gamepad-2", match = { "Game" } },
    { key = "Development", glyph = "code",             match = { "Development" } },
    { key = "Graphics",    glyph = "palette",          match = { "Graphics" } },
    { key = "AudioVideo",  glyph = "player-play",      match = { "AudioVideo", "Audio", "Video" } },
    { key = "Network",     glyph = "world",            match = { "Network" } },
    { key = "Office",      glyph = "briefcase",        match = { "Office" } },
    { key = "Education",   glyph = "school",           match = { "Education" } },
    { key = "Science",     glyph = "flask",            match = { "Science" } },
    { key = "Settings",    glyph = "settings",         match = { "Settings" } },
    { key = "System",      glyph = "device-desktop",   match = { "System" } },
    { key = "Utility",     glyph = "tool",             match = { "Utility" } },
}

local CATEGORY_BY_KEY = {}
for _, c in ipairs(M.CATEGORIES) do CATEGORY_BY_KEY[c.key] = c end
function M.category(key) return CATEGORY_BY_KEY[key] end

-- ── Small helpers ──

local function trim(s)
    return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function split(s, sep)
    local out = {}
    if s == nil or s == "" then return out end
    for part in string.gmatch(s, "[^" .. sep .. "]+") do
        local t = trim(part)
        if t ~= "" then out[#out + 1] = t end
    end
    return out
end

local function contains(list, value)
    for _, v in ipairs(list) do
        if v == value then return true end
    end
    return false
end

local function currentDesktops()
    return split(noctalia.getenv("XDG_CURRENT_DESKTOP") or "", ":")
end

-- Locale suffixes to try for Name[..], best first: pt_BR.UTF-8 → pt_BR, pt.
local function localeKeys()
    local lang = noctalia.getenv("LC_ALL") or noctalia.getenv("LC_MESSAGES") or noctalia.getenv("LANG") or ""
    lang = string.match(lang, "^([^.@]+)") or ""
    local keys = {}
    if lang ~= "" and lang ~= "C" and lang ~= "POSIX" then
        keys[#keys + 1] = lang
        local short = string.match(lang, "^(%a+)_")
        if short then keys[#keys + 1] = short end
    end
    return keys
end

local LOCALES = localeKeys()

-- ── Directories ──

function M.directories()
    local dirs = {}
    local home = noctalia.getenv("XDG_DATA_HOME")
    if home == nil or home == "" then home = noctalia.expandPath("~/.local/share") end
    dirs[#dirs + 1] = home .. "/applications"
    local data = noctalia.getenv("XDG_DATA_DIRS")
    if data == nil or data == "" then data = "/usr/local/share:/usr/share" end
    for _, d in ipairs(split(data, ":")) do
        local path = string.gsub(d, "/+$", "") .. "/applications"
        if not contains(dirs, path) then dirs[#dirs + 1] = path end
    end
    return dirs
end

-- mtimes of every directory (and its first-level subdirectories, where
-- some packages put their entries) joined into one string: when it stops
-- matching, the cache is stale.
local function signature(dirs)
    local parts = {}
    for _, d in ipairs(dirs) do
        local info = noctalia.fileInfo(d)
        if info then
            parts[#parts + 1] = d .. "=" .. tostring(info.mtime)
        end
    end
    return table.concat(parts, ";")
end

-- ── Parsing ──

-- ── Scan ──
-- One awk process does the whole job and prints one line per visible app:
--
--   id \t path \t Name \t GenericName \t Comment \t Keywords \t Icon \t
--   program \t command \t Terminal \t main category
--
-- sorted by lower-cased Name. `program` is the Exec binary's basename
-- (for "kitty"/"terminal" style matches), `command` the Exec line minus
-- its field codes (%f %U …; %% → %), and the main category the first of
-- CATEGORIES (same order, passed in as $3) the app lists.
--
-- It reads the files in directory-precedence order (the first copy of an
-- id wins, even a hidden one), keeps only [Desktop Entry], picks the
-- localized value (Name[pt_BR] → Name[pt] → Name), and drops entries
-- with NoDisplay/Hidden, a non-Application Type, an OnlyShowIn/NotShowIn
-- that excludes this desktop, or a TryExec that is not installed.
--
-- Why not in Luau: each plugin callback gets ~25 ms, and the plugin VM
-- is instrumented — measured on Noctalia 5.8, ~30 000 iterations of a
-- trivial loop fill that budget. Parsing ~200 files (some with hundreds
-- of translated lines) in Luau failed; splitting ~100 finished lines
-- does not. Keep per-app work in here, not in Luau. Vendor subfolders one level down (applications/kde/foo.desktop →
-- id "kde-foo.desktop") are included, per the Desktop Entry spec.
local SCAN = [[
locs="$1"; desk="$2"; cats="$3"; shift 3
for d in "$@"; do
  [ -d "$d" ] || continue
  find -L "$d" -maxdepth 2 -name '*.desktop' -type f 2>/dev/null | LC_ALL=C sort | sed "s|^|$d	|"
done | awk -F'\t' -v locs="$locs" -v desk="$desk" -v cats="$cats" '
function clean(s) { gsub(/\t/, " ", s); return s }
function pick(key,   n, i, l) {
  n = split(locs, L, "|")
  for (i = 1; i <= n; i++) { l = L[i]; if (l != "" && ((key "[" l "]") in F)) return F[key "[" l "]"] }
  return (key in F) ? F[key] : ""
}
function listHas(list, want,   n, i, x) {
  n = split(list, X, ";")
  for (i = 1; i <= n; i++) { x = X[i]; if (x != "" && index(":" want ":", ":" x ":")) return 1 }
  return 0
}
function maincat(list,   n, i, j, m, c) {
  n = split(cats, C, " ")
  for (i = 1; i <= n; i++) {
    m = split(C[i], M, ",")
    for (j = 2; j <= m; j++) if (index(";" list ";", ";" M[j] ";")) return M[1]
  }
  return ""
}
function program(e,   w) {
  if (e ~ /^"/) { w = substr(e, 2); w = substr(w, 1, index(w, "\"") - 1) }
  else { split(e, W, " "); w = W[1] }
  if (w == "env") { n = split(e, W, " "); for (i = 2; i <= n; i++) if (W[i] !~ /=/) { w = W[i]; break } }
  sub(/.*\//, "", w); return w
}
function command(e) {
  gsub(/%%/, "\001", e); gsub(/[ ]*%[a-zA-Z]/, "", e); gsub(/\001/, "%", e)
  sub(/^[ ]+/, "", e); sub(/[ ]+$/, "", e); return e
}
function tryexec(t,   q) {
  if (t == "") return 1
  q = t; gsub(/'\''/, "'\''\\'\'''\''", q)
  return system("command -v -- '\''" q "'\'' >/dev/null 2>&1") == 0
}
{
  dir = $1; path = $2
  id = substr(path, length(dir) + 2); gsub(/\//, "-", id)
  if (id in seen) next
  seen[id] = 1
  split("", F); sec = 0
  while ((getline line < path) > 0) {
    if (line ~ /^\[/) { if (sec) break; sec = (line == "[Desktop Entry]"); continue }
    if (!sec || line ~ /^#/) continue
    eq = index(line, "="); if (eq < 2) continue
    k = substr(line, 1, eq - 1); sub(/[ \t]+$/, "", k)
    v = substr(line, eq + 1); sub(/^[ \t]+/, "", v); sub(/\r$/, "", v)
    if (!(k in F)) F[k] = v
  }
  close(path)
  if (("Type" in F) && F["Type"] != "Application") next
  if (F["NoDisplay"] == "true" || F["Hidden"] == "true") next
  if (("OnlyShowIn" in F) && !listHas(F["OnlyShowIn"], desk)) next
  if (("NotShowIn" in F) && listHas(F["NotShowIn"], desk)) next
  name = pick("Name"); if (name == "") next
  if (!tryexec(F["TryExec"])) next
  kw = clean(pick("Keywords")); gsub(/;/, " ", kw)
  print tolower(clean(name)) "\t" id "\t" path "\t" clean(name) "\t" clean(pick("GenericName")) "\t" clean(pick("Comment")) "\t" \
        kw "\t" clean(F["Icon"]) "\t" program(clean(F["Exec"])) "\t" command(clean(F["Exec"])) "\t" \
        F["Terminal"] "\t" maincat(F["Categories"])
}' | LC_ALL=C sort -t'	' -k1,1 | cut -f2-
]]

local cache = { sig = nil, list = {}, byId = {}, byCat = {}, pending = false, waiters = {} }

local FIELDS = "^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)$"

-- "Game,Game Development,Development …" for the awk side: key followed by
-- the freedesktop categories that map to it, in precedence order.
local function catsArg()
    local parts = {}
    for _, c in ipairs(M.CATEGORIES) do
        parts[#parts + 1] = c.key .. "," .. table.concat(c.match, ",")
    end
    return table.concat(parts, " ")
end

local function parseScan(text)
    local list, byId, byCat = {}, {}, {}
    for line in string.gmatch(text, "[^\n]+") do
        local id, path, name, generic, comment, keywords, icon, program, command, terminal, main = string.match(line, FIELDS)
        if id then
            local app = {
                id = id, path = path, name = name, generic = generic, comment = comment,
                keywords = keywords, icon = icon, exec = program, execLine = command,
                terminal = terminal == "true", main = main ~= "" and main or nil,
                sortKey = string.lower(name),
            }
            list[#list + 1] = app
            byId[id] = app
            if app.main then
                local bucket = byCat[app.main]
                if bucket == nil then
                    bucket = {}
                    byCat[app.main] = bucket
                end
                bucket[#bucket + 1] = app
            end
        end
    end
    cache.list, cache.byId, cache.byCat = list, byId, byCat
end

-- Calls done(changed) once the catalogue is current: at once when the
-- directories are unchanged since the last scan, otherwise after an async
-- rescan. Concurrent callers share one scan.
function M.refresh(done)
    local dirs = M.directories()
    local sig = signature(dirs)
    if sig == cache.sig then
        if done then done(false) end
        return
    end
    if done then cache.waiters[#cache.waiters + 1] = done end
    if cache.pending then return end
    cache.pending = true
    local locs = {}
    for _, l in ipairs(LOCALES) do locs[#locs + 1] = string.gsub(l, "[^%w_@]", "") end
    local argv = { "sh", "-c", SCAN, "sh", table.concat(locs, "|"),
                   table.concat(currentDesktops(), ":"), catsArg() }
    for _, d in ipairs(dirs) do argv[#argv + 1] = d end
    noctalia.runAsync(argv, function(result)
        cache.pending = false
        if result.exitCode == 0 or (result.stdout or "") ~= "" then
            parseScan(result.stdout or "")
            cache.sig = sig
        else
            noctalia.log("stoa/launcher: app scan failed: " .. tostring(result.stderr))
        end
        local waiters = cache.waiters
        cache.waiters = {}
        for _, w in ipairs(waiters) do w(true) end
    end, 20000)
end

function M.ready() return cache.sig ~= nil end

function M.all() return cache.list end
function M.get(id) return cache.byId[id] end

-- Apps whose main category is `key` (index built by the scan).
function M.inCategory(key) return cache.byCat[key] or {} end

-- ── Icons ──

local iconCache = {}

-- Absolute path for the app's icon at `size` px, or nil (caller falls back
-- to a glyph). Cached per icon+size: resolution scans the icon theme.
function M.iconPath(app, size)
    local key = (app.icon ~= "" and app.icon or app.id) .. "@" .. tostring(size)
    local hit = iconCache[key]
    if hit == nil then
        local path = nil
        if app.icon ~= "" then path = noctalia.appIconPath(app.icon, size) end
        if path == nil then path = noctalia.appIconPath(app.id, size) end
        hit = path or false
        iconCache[key] = hit
    end
    if hit == false then return nil end
    return hit
end

-- ── Search ──
-- Name matches outrank everything else; a prefix of the name or of one of
-- its words outranks a fuzzy hit. Generic name, keywords, the command and
-- the comment add weaker matches, so "browser" finds Brave and "terminal"
-- finds kitty.

local function wordPrefix(text, q)
    if string.sub(text, 1, #q) == q then return true end
    return string.find(text, "[%s%-_.]" .. string.gsub(q, "%p", "%%%0")) ~= nil
end

-- `nameOf(app)` gives the displayed name (a user rename) and `skip(app)`
-- drops hidden apps; both optional. A renamed app is still found by its
-- original name, as a weaker match.
function M.search(query, limit, nameOf, skip)
    local q = string.lower(trim(query or ""))
    if q == "" then return {} end
    local scored = {}
    for _, app in ipairs(cache.list) do
      if not (skip and skip(app)) then
        local name = app.sortKey
        if nameOf then name = string.lower(nameOf(app)) end
        local score = nil
        if name == q then
            score = 10000
        elseif string.sub(name, 1, #q) == q then
            score = 8000
        elseif wordPrefix(name, q) then
            score = 6000
        else
            local f = noctalia.fuzzyScore(q, name)
            if f then score = 3000 + f end
        end
        local other = 0
        local fields = { string.lower(app.generic), string.lower(app.keywords), string.lower(app.exec) }
        if name ~= app.sortKey then fields[#fields + 1] = app.sortKey end
        for _, text in ipairs(fields) do
            if text ~= "" and wordPrefix(text, q) then other = 2000 end
        end
        if other == 0 and #q >= 3 and string.find(string.lower(app.comment), q, 1, true) then other = 1000 end
        if score == nil and other > 0 then score = other
        elseif score ~= nil then score = score + other / 10 end
        if score then scored[#scored + 1] = { app = app, score = score, name = name } end
      end
    end
    table.sort(scored, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.name < b.name
    end)
    local out = {}
    for i = 1, math.min(#scored, limit or 60) do out[i] = scored[i].app end
    return out
end

-- ── Launch ──
-- `gio launch` honours the whole Desktop Entry spec (field codes,
-- Terminal=true, DBusActivatable, Path=) and is part of glib2, which
-- Noctalia already depends on. Detached: no callback, so the 5 s runAsync
-- timeout never kills a long-running app.
function M.launch(app)
    return noctalia.runAsync({ "gio", "launch", app.path })
end

return M
