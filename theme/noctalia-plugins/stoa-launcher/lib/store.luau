--  ╔══════════════════════════════════════════════════════════════╗
--  ║  STOA LINUX — Launcher: favourites and folders               ║
--  ║  The user's own arrangement, kept on disk.                   ║
--  ╚══════════════════════════════════════════════════════════════╝
--
--  Saved as JSON in noctalia.pluginDataDir() (survives plugin updates,
--  unlike the plugin directory itself):
--
--    {
--      "version": 1,
--      "home": ["app:kitty.desktop", "folder:f2", …], -- the home grid, in order:
--                                                    -- pinned apps and folders mixed
--      "folders": [
--        { "id": "f1", "name": "Dev", "glyph": "code",
--          "category": "Development",               -- optional: auto-filled
--          "apps": ["…"],                            -- manual members, ordered
--          "exclude": ["…"] },                       -- hidden from a category folder
--        …
--      ],
--      "names": { "kitty.desktop": "Terminal" },    -- user renames
--      "hidden": ["…"]                              -- left out everywhere
--    }
--
--  Folders are defined in `folders`; where (and whether) one shows on the
--  home grid is its "folder:<id>" entry in `home`, and the folder bar
--  follows that same order. Older files had a separate `favorites` list
--  shown above the folders; normalize() folds it into `home`.
--
--  A folder with a `category` lists every app of that freedesktop main
--  category plus its manual `apps`, minus `exclude`; one without is a plain
--  hand-made folder. Ids of uninstalled apps are kept (the app may come
--  back) but never rendered.
--
--  Lua 5.4-compatible subset of Luau (CI parses it with luac5.4).

local apps = require("./apps.luau")

local M = {}

local FILE = "launcher.json"

local data = nil
local loadedMtime = nil -- mtime of the file `data` came from / was saved as

local function path()
    local dir = noctalia.pluginDataDir()
    if dir == nil then return nil end
    return dir .. "/" .. FILE
end

local function indexOf(list, value)
    for i, v in ipairs(list) do
        if v == value then return i end
    end
    return nil
end
M.indexOf = indexOf

-- First run: a few favourites that exist on this machine (the apps Stoa
-- gives a key bind of its own) and one folder per category that has apps, so the
-- home page is useful before the user arranges anything.
local SEED_FAVORITES = {
    "kitty.desktop", "thunar.desktop", "brave-browser.desktop", "obsidian.desktop",
    "enpass.desktop", "qalculate-gtk.desktop", "btop.desktop", "org.gnome.Nautilus.desktop",
    "firefox.desktop", "code.desktop",
}

local function seed()
    local d = { version = 2, home = {}, folders = {}, nextId = 1, names = {}, hidden = {} }
    local pinned = 0
    for _, id in ipairs(SEED_FAVORITES) do
        if apps.get(id) and pinned < 8 then
            d.home[#d.home + 1] = "app:" .. id
            pinned = pinned + 1
        end
    end
    for _, c in ipairs(apps.CATEGORIES) do
        if #apps.inCategory(c.key) > 0 then
            local fid = "f" .. d.nextId
            d.folders[#d.folders + 1] = {
                id = fid, name = "", glyph = c.glyph,
                category = c.key, apps = {}, exclude = {},
            }
            d.home[#d.home + 1] = "folder:" .. fid
            d.nextId = d.nextId + 1
        end
    end
    return d
end

local function normalize(d)
    if type(d) ~= "table" then return nil end
    if type(d.folders) ~= "table" then d.folders = {} end
    -- v1 → v2: favourites then folders, as the old home page showed them
    if type(d.home) ~= "table" or (d.version or 1) < 2 then
        local home = {}
        if type(d.favorites) == "table" then
            for _, id in ipairs(d.favorites) do home[#home + 1] = "app:" .. id end
        end
        for _, f in ipairs(d.folders) do
            if type(f) == "table" and f.id then home[#home + 1] = "folder:" .. f.id end
        end
        d.home = home
    end
    d.favorites = nil
    d.version = 2
    if type(d.nextId) ~= "number" then d.nextId = #d.folders + 1 end
    -- an empty JSON object decodes as an empty table either way
    if type(d.names) ~= "table" then d.names = {} end
    if type(d.hidden) ~= "table" then d.hidden = {} end
    for _, f in ipairs(d.folders) do
        if type(f.apps) ~= "table" then f.apps = {} end
        if type(f.exclude) ~= "table" then f.exclude = {} end
        if type(f.name) ~= "string" then f.name = "" end
        if type(f.glyph) ~= "string" or f.glyph == "" then f.glyph = "folder" end
        if f.category == "" then f.category = nil end
    end
    return d
end

function M.save()
    local p = path()
    if p == nil or data == nil then return end
    local text = noctalia.json.encode(data, true)
    if text then
        -- write-then-rename: a crash mid-write never leaves half a file
        local tmp = p .. ".tmp"
        if noctalia.writeFile(tmp, text) and noctalia.renameFile(tmp, p) then
            local info = noctalia.fileInfo(p)
            loadedMtime = info and info.mtime
        end
    end
end

-- Loads (or seeds) once per runtime; apps.refresh() must have run first so
-- the seed can tell which apps exist.
function M.load()
    if data ~= nil then return data end
    local p = path()
    local raw = p and noctalia.readFile(p)
    if raw then
        data = normalize(noctalia.json.decode(raw))
        local info = noctalia.fileInfo(p)
        loadedMtime = info and info.mtime
    end
    if data == nil then
        data = seed()
        M.save()
    end
    return data
end

function M.data() return M.load() end

-- Each launcher size is its own panel runtime with its own copy of
-- `data`; re-read the file when another one saved since we loaded it.
-- mtime is whole seconds, so `>=` errs on the side of re-reading.
function M.reloadIfChanged()
    if data == nil then return end
    local p = path()
    local info = p and noctalia.fileInfo(p)
    if info and (loadedMtime == nil or info.mtime > loadedMtime) then
        data = nil
        M.load()
    end
end

-- ── Names and hiding ──

-- The name shown for an app: the user's rename, else the .desktop Name.
function M.displayName(app)
    local custom = M.load().names[app.id]
    if type(custom) == "string" and custom ~= "" then return custom end
    return app.name
end

function M.isRenamed(id)
    local custom = M.load().names[id]
    return type(custom) == "string" and custom ~= ""
end

-- nil or "" restores the original name.
function M.rename(id, name)
    local d = M.load()
    if name == nil or name == "" then d.names[id] = nil else d.names[id] = name end
    M.save()
end

function M.isHidden(id) return indexOf(M.load().hidden, id) ~= nil end

function M.setHidden(id, hidden)
    local list = M.load().hidden
    local i = indexOf(list, id)
    if hidden and i == nil then list[#list + 1] = id end
    if not hidden and i then table.remove(list, i) end
    M.save()
end

-- Installed apps the user hid, sorted by name.
function M.hiddenApps()
    local out = {}
    for _, id in ipairs(M.load().hidden) do
        local app = apps.get(id)
        if app then out[#out + 1] = app end
    end
    table.sort(out, function(a, b) return a.sortKey < b.sortKey end)
    return out
end

-- Every visible app (installed and not hidden), A–Z.
function M.visibleApps()
    local out = {}
    for _, app in ipairs(apps.all()) do
        if not M.isHidden(app.id) then out[#out + 1] = app end
    end
    return out
end

-- ── Home grid ──
-- Keys: "app:<desktop id>" and "folder:<folder id>".

function M.isFavorite(id) return indexOf(M.load().home, "app:" .. id) ~= nil end

function M.toggleFavorite(id)
    local home = M.load().home
    local i = indexOf(home, "app:" .. id)
    if i then table.remove(home, i) else home[#home + 1] = "app:" .. id end
    M.save()
end

-- The home grid as { kind = "app", app } / { kind = "folder", folder }
-- items, skipping uninstalled, hidden and dangling entries.
function M.homeItems()
    local out = {}
    for _, key in ipairs(M.load().home) do
        local kind, ref = string.match(key, "^(%a+):(.+)$")
        if kind == "app" then
            local app = apps.get(ref)
            if app and not M.isHidden(ref) then out[#out + 1] = { kind = "app", key = key, app = app } end
        elseif kind == "folder" then
            local f = M.folder(ref)
            if f then out[#out + 1] = { kind = "folder", key = key, folder = f } end
        end
    end
    return out
end

-- Folders in home-grid order (the folder bar's order); any folder with no
-- home entry goes last.
function M.orderedFolders()
    local d = M.load()
    local out, seen = {}, {}
    for _, key in ipairs(d.home) do
        local fid = string.match(key, "^folder:(.+)$")
        local f = fid and M.folder(fid)
        if f and not seen[fid] then
            out[#out + 1] = f
            seen[fid] = true
        end
    end
    for _, f in ipairs(d.folders) do
        if not seen[f.id] then out[#out + 1] = f end
    end
    return out
end

-- ── Folders ──

function M.folder(fid)
    for i, f in ipairs(M.load().folders) do
        if f.id == fid then return f, i end
    end
    return nil, nil
end

-- Display name: a category folder left unnamed shows its category's
-- translated label.
function M.folderName(f)
    if f.name ~= "" then return f.name end
    if f.category then return noctalia.tr("category." .. f.category) end
    return noctalia.tr("folder.untitled")
end

-- Ordered member apps (installed only).
function M.folderApps(f)
    local out, seen = {}, {}
    for _, id in ipairs(f.apps) do
        local app = apps.get(id)
        if app and not seen[id] and not M.isHidden(id) then
            out[#out + 1] = app
            seen[id] = true
        end
    end
    if f.category then
        for _, app in ipairs(apps.inCategory(f.category)) do
            if not seen[app.id] and indexOf(f.exclude, app.id) == nil and not M.isHidden(app.id) then
                out[#out + 1] = app
                seen[app.id] = true
            end
        end
    end
    return out
end

function M.folderHas(f, id)
    for _, app in ipairs(M.folderApps(f)) do
        if app.id == id then return true end
    end
    return false
end

function M.createFolder(name, category, glyph)
    local d = M.load()
    local f = {
        id = "f" .. d.nextId,
        name = name or "",
        glyph = glyph or (category and apps.category(category) and apps.category(category).glyph) or "folder",
        category = category,
        apps = {},
        exclude = {},
    }
    d.nextId = d.nextId + 1
    d.folders[#d.folders + 1] = f
    d.home[#d.home + 1] = "folder:" .. f.id
    M.save()
    return f
end

function M.updateFolder(fid, name, glyph)
    local f = M.folder(fid)
    if f == nil then return end
    if name ~= nil then f.name = name end
    if glyph ~= nil and glyph ~= "" then f.glyph = glyph end
    M.save()
end

function M.deleteFolder(fid)
    local _, i = M.folder(fid)
    if i then
        table.remove(M.load().folders, i)
        local home = M.load().home
        local h = indexOf(home, "folder:" .. fid)
        if h then table.remove(home, h) end
        M.save()
    end
end

-- Move a folder one place up/down among the folders (folder bar order),
-- by swapping it with the neighbouring folder's slot in `home`; the apps
-- between them stay where they are.
function M.moveFolder(fid, delta)
    local home = M.load().home
    local slots = {}
    for i, key in ipairs(home) do
        if string.sub(key, 1, 7) == "folder:" then slots[#slots + 1] = i end
    end
    local me = indexOf(home, "folder:" .. fid)
    if me == nil then return end
    local pos = indexOf(slots, me)
    local other = slots[pos + delta]
    if other == nil then return end
    home[me], home[other] = home[other], home[me]
    M.save()
end

function M.addToFolder(fid, id)
    local f = M.folder(fid)
    if f == nil then return end
    local x = indexOf(f.exclude, id)
    if x then table.remove(f.exclude, x) end
    if not M.folderHas(f, id) then f.apps[#f.apps + 1] = id end
    M.save()
end

function M.removeFromFolder(fid, id)
    local f = M.folder(fid)
    if f == nil then return end
    local i = indexOf(f.apps, id)
    if i then table.remove(f.apps, i) end
    local app = apps.get(id)
    if f.category and app and app.main == f.category and indexOf(f.exclude, id) == nil then
        f.exclude[#f.exclude + 1] = id
    end
    M.save()
end

-- ── Reordering (drag and drop) ──
-- `list` is favourites or a folder's manual `apps`. Moving an id "before"
-- another one; anchor nil = to the end. An id that is only in a category
-- folder implicitly gets pinned into `apps` at that point.
local function moveIn(list, id, anchor)
    local from = indexOf(list, id)
    if from then table.remove(list, from) end
    local to = anchor and indexOf(list, anchor) or nil
    if to then table.insert(list, to, id) else list[#list + 1] = id end
end

-- Reorder the home grid: `key` ("app:…"/"folder:…") goes before `anchor`
-- (also a key), or to the end when anchor is nil.
function M.moveHome(key, anchor)
    if key == anchor then return end
    moveIn(M.load().home, key, anchor)
    M.save()
end

function M.moveInFolder(fid, id, anchor)
    local f = M.folder(fid)
    if f == nil then return end
    -- materialise the current visible order so "before X" means what the
    -- user sees, even for category members not yet in `apps`
    local order = {}
    for _, app in ipairs(M.folderApps(f)) do order[#order + 1] = app.id end
    moveIn(order, id, anchor)
    f.apps = order
    local x = indexOf(f.exclude, id)
    if x then table.remove(f.exclude, x) end
    M.save()
end

return M
