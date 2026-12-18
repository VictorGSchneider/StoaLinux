--  ╔══════════════════════════════════════════════════════════════╗
--  ║  STOA LINUX — Launcher panel (shared by every size)            ║
--  ║  Favourites and folders first, every app one click away.      ║
--  ╚══════════════════════════════════════════════════════════════╝
--
--  The Stoa replacement for Noctalia's built-in launcher, laid out like a
--  start menu:
--
--    ┌───────────────────────────────────────────────────────────┐
--    │ 🔍 search                                                  │
--    ├──────────────┬────────────────────────────────────────────┤
--    │ ★ Favourites │  home: favourites grid + folder tiles       │
--    │ ▣ folder …   │  all:  every app, A–Z                       │
--    │ + New folder │  folder / search results / profile / form   │
--    │ ▦ All apps   │                                             │
--    ├──────────────┴────────────────────────────────────────────┤
--    │ (photo) Name                      ⚙  🔒  ⇥  ☾  ↻  ⏻       │
--    └───────────────────────────────────────────────────────────┘
--
--  The folder bar sits on the left or along the bottom (setting
--  `folder_bar`). Big icons: a tile is only a little larger than its icon,
--  so the picture, not the empty frame around it, is what you aim at. No
--  "recent" section, on purpose.
--
--  Tiles: ui.button tints any image in its glyph slot to one colour, and
--  only ui.button has onRightClick (which panel.openContextMenu needs). So a
--  tile draws the real-colour icon + name in a column, and an invisible
--  (opacity 0) button of the same size is painted over it with translateY:
--  hit testing follows the painted position, so that button takes the left
--  click, the right click and the hover for the whole tile, and the tile
--  draws its own hover/selection fill underneath.
--
--  Sizes: Noctalia fixes a panel's size in the manifest (no runtime
--  resize), so each size is its own [[panel]] entry (panel-compact.luau,
--  panel.luau, panel-wide.luau). Those are tiny shims that call
--  M.setup{ width = … } and re-export the callbacks below as their own
--  globals: the host calls an entry's globals, and named callbacks
--  ("onDrop", "onAppMenu", …) resolve in the entry, not in this module.
--
--  Lua 5.4-compatible subset of Luau (CI parses it with luac5.4).

local apps = require("./apps.luau")
local store = require("./store.luau")

-- ── Geometry ──
-- PANEL_W comes from setup() and must match the entry's [[panel]] width
-- in plugin.toml (the host owns the size; scripts cannot read it back).
local PANEL_W = 980
local PAD = 16
local SIDEBAR_W = 200
local SCROLLBAR = 14

-- Glyphs offered for a folder (Tabler names).
local FOLDER_GLYPHS = {
    "folder", "star", "heart", "code", "terminal-2", "world", "briefcase", "palette",
    "player-play", "music", "camera", "device-gamepad-2", "book", "school", "flask",
    "tool", "settings", "brush",
}

local HOME = noctalia.expandPath("~")
local STOA_SETTINGS = HOME .. "/.local/bin/stoa-settings"

-- ── Settings ──

local function cfg(key, default)
    local v = noctalia.getConfig(key)
    if v == nil then return default end
    return v
end

local function iconSize()
    local v = tonumber(cfg("icon_size", 72)) or 72
    if v < 40 then v = 40 end
    if v > 128 then v = 128 end
    return math.floor(v)
end

local function barAtBottom() return cfg("folder_bar", "side") == "bottom" end
local function barHidden() return cfg("folder_bar", "side") == "hidden" end

local function panelHeight()
    local v = math.floor(tonumber(cfg("height", 720)) or 720)
    if v < 480 then v = 480 end
    if v > 1400 then v = 1400 end
    return v
end

-- Accent: a palette role (tracks the theme) or a custom #rrggbb.
-- accent() is the plain colour, accent(0.2) the same at 20% alpha.
local ROLES = { primary = true, secondary = true, tertiary = true }
local function accent(alpha)
    local a = cfg("accent", "primary")
    if ROLES[a] then
        if alpha then return a .. "/" .. alpha end
        return a
    end
    local hex = cfg("accent_color", "#c49a5c")
    if type(hex) ~= "string" or not string.match(hex, "^#%x%x%x%x%x%x") then hex = "#c49a5c" end
    hex = string.sub(hex, 1, 7)
    if alpha then return hex .. string.format("%02x", math.floor(alpha * 255 + 0.5)) end
    return hex
end

-- Text sits on these cards, not straight on the panel: with Noctalia's
-- "soft" transparency a bright wallpaper shows through the panel and
-- washes the labels out. Opacity is a setting; CARD_FILL is its default
-- (tests/check_visual_contrast.py measures the text contrast against it).
local CARD_FILL = "surface/0.8"
local function card()
    local default = tonumber(CARD_FILL:match("/([0-9.]+)$"))
    local o = tonumber(cfg("card_opacity", default)) or default
    if o < 0 then o = 0 end
    if o > 1 then o = 1 end
    return "surface/" .. (math.floor(o * 100 + 0.5) / 100)
end

-- ── State ──

local S = {
    page = "home",        -- home | all | folder | form | profile
    folderId = nil,       -- page == "folder"
    query = "",
    sel = nil,            -- keyboard selection index into S.nav
    nav = {},             -- activatable items of the last render, in order
    cols = 1,             -- columns of the grid the selection moves in
    hover = nil,          -- key of the hovered tile
    inputKey = 1,         -- bump to re-create (and so re-focus) the search field
    confirm = nil,        -- session action waiting for its second click
    confirmAt = 0,
    form = nil,           -- { mode = "new"|"rename"|"renameApp", fid, appId, name, glyph, typeIndex, withApp }
    menuApp = nil,        -- app id the open context menu is about
    menuFolder = nil,     -- folder id the open context menu is about
    user = nil,           -- { name, login, host, initials }
    avatar = nil,         -- cached copy of ~/.face, or nil
}

-- ── Helpers ──

local function tr(key, subst)
    if subst then return noctalia.tr(key, subst) end
    return noctalia.tr(key)
end

-- Space between tiles, from the settings (6 px each way by default).
local function spacing(key)
    local v = math.floor(tonumber(cfg(key, 6)) or 6)
    if v < 0 then v = 0 end
    if v > 60 then v = 60 end
    return v
end
local function gapH() return spacing("spacing_h") end
local function gapV() return spacing("spacing_v") end

local function tileW() return iconSize() + 44 end
local function tileH() return iconSize() + 58 end

local function gridWidth()
    local w = PANEL_W - 2 * PAD - 2 * 10 - SCROLLBAR
    if not barAtBottom() and not barHidden() then w = w - SIDEBAR_W - 10 end
    return w
end

local function columns()
    local n = math.floor((gridWidth() + gapH()) / (tileW() + gapH()))
    if n < 1 then n = 1 end
    return n
end

local function refocusSearch() S.inputKey = S.inputKey + 1 end

local function go(page, folderId)
    S.page = page
    S.folderId = folderId
    S.query = ""
    S.sel = nil
    S.hover = nil
    S.confirm = nil
    refocusSearch()
    render()
end

-- ── User / avatar ──

local function readUser()
    local login = noctalia.getenv("USER") or ""
    local name = login
    local passwd = noctalia.readFile("/etc/passwd") or ""
    for line in string.gmatch(passwd, "[^\n]+") do
        local user, gecos = string.match(line, "^([^:]*):[^:]*:[^:]*:[^:]*:([^:]*):")
        if user == login and gecos and gecos ~= "" then
            name = string.match(gecos, "^([^,]*)") or name
            if name == "" then name = login end
        end
    end
    local host = noctalia.string.trim(noctalia.readFile("/etc/hostname") or "")
    local initials = ""
    for word in string.gmatch(name, "%S+") do
        if #initials < 2 then initials = initials .. string.upper(string.sub(word, 1, 1)) end
    end
    if initials == "" then initials = "?" end
    S.user = { name = name, login = login, host = host, initials = initials }
end

-- ui.image may keep a decoded image per path, so a changed ~/.face would
-- not show until a restart. Copy it into the data dir under its mtime:
-- a new photo is a new path.
local function refreshAvatar()
    local face = HOME .. "/.face"
    local info = noctalia.fileInfo(face)
    if info == nil or info.isDir then
        S.avatar = nil
        return
    end
    local dir = noctalia.pluginDataDir()
    if dir == nil then
        S.avatar = face
        return
    end
    local copy = dir .. "/avatar-" .. tostring(info.mtime)
    if not noctalia.fileExists(copy) then
        local bytes = noctalia.readFile(face)
        if bytes == nil or not noctalia.writeFile(copy, bytes) then
            S.avatar = face
            return
        end
        for _, name in ipairs(noctalia.listDir(dir) or {}) do
            if string.sub(name, 1, 7) == "avatar-" and dir .. "/" .. name ~= copy then
                noctalia.removeFile(dir .. "/" .. name)
            end
        end
    end
    S.avatar = copy
end

-- ── Actions ──

local function launch(app)
    apps.launch(app)
    panel.close()
end

local function openFolder(fid) go("folder", fid) end

local SESSION = {
    { id = "lock",     glyph = "lock",    confirm = false },
    { id = "logout",   glyph = "logout",  confirm = true },
    { id = "suspend",  glyph = "zzz",     confirm = false },
    { id = "reboot",   glyph = "refresh", confirm = true },
    { id = "shutdown", glyph = "power",   confirm = true },
}

local function runSession(action)
    S.confirm = nil
    panel.setWantsSecondTicks(false)
    panel.close()
    noctalia.runAsync({ "noctalia", "msg", "session", action.id })
end

local function sessionClick(action)
    if action.confirm and cfg("confirm_power", true) and S.confirm ~= action.id then
        S.confirm = action.id
        S.confirmAt = os.time()
        panel.setWantsSecondTicks(true)
        render()
        return
    end
    runSession(action)
end

-- The pending confirmation lapses after a few seconds.
function update()
    if S.confirm and os.time() - S.confirmAt >= 4 then
        S.confirm = nil
        panel.setWantsSecondTicks(false)
        render()
    end
end

local function openProfile()
    local cmd = cfg("profile_command", "")
    if cmd ~= "" then
        panel.close()
        noctalia.runAsync(cmd)
        return
    end
    go("profile")
end

local function changePhoto()
    panel.close()
    -- detached (no callback), so the 5 s runAsync limit never kills the
    -- dialog while the user is still choosing
    noctalia.runAsync({ "sh", "-c",
        'f=$(yad --file --title="' .. tr("profile.choose_photo") .. '" --width=900 --height=600 '
        .. '--add-preview --large-preview --file-filter="' .. tr("profile.images")
        .. ' | *.png *.jpg *.jpeg *.webp *.svg") && [ -n "$f" ] && cp -f -- "$f" "$HOME/.face"' })
end

local function removePhoto()
    noctalia.removeFile(HOME .. "/.face")
    refreshAvatar()
    render()
end

-- ── Context menus ──

-- Reveal the program behind an app: resolve the Exec command on PATH,
-- then open its folder with the file selected.
local function revealProgram(app)
    if app.exec == "" then return end
    if string.sub(app.exec, 1, 1) == "/" then
        noctalia.revealPath(app.exec)
        return
    end
    noctalia.runAsync({ "sh", "-c", 'command -v -- "$1"', "sh", app.exec }, function(result)
        local path = noctalia.string.trim(result.stdout or "")
        if result.exitCode == 0 and string.sub(path, 1, 1) == "/" then
            noctalia.revealPath(path)
        else
            noctalia.notifyError(tr("menu.program_not_found"), app.exec)
        end
    end)
end

-- Run as administrator. A GUI app goes through pkexec, whose password
-- prompt is the session's polkit agent, with the Wayland/X variables it
-- needs to reach the display (pkexec clears the environment). A terminal
-- app runs under sudo inside a terminal, where sudo can ask. Never a bare
-- sudo without a terminal (repo-hygiene H9: nothing to ask the password
-- on, and pam_faillock counts the failure).
local function runAsAdmin(app)
    if app.execLine == "" then return end
    if app.terminal then
        noctalia.runInTerminal("sudo " .. app.execLine)
        return
    end
    local argv = { "pkexec", "env" }
    for _, var in ipairs({ "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR", "DISPLAY", "XAUTHORITY", "XDG_CURRENT_DESKTOP" }) do
        local v = noctalia.getenv(var)
        if v and v ~= "" then argv[#argv + 1] = var .. "=" .. v end
    end
    argv[#argv + 1] = "sh"
    argv[#argv + 1] = "-c"
    argv[#argv + 1] = app.execLine
    noctalia.runAsync(argv)
end

-- "Add to folder ›": the plugin menu has no submenus (only items, headers
-- and separators), so this is a second menu opened where the first one
-- closed, listing just the folders.
local function addToMenu(app)
    local items = { { kind = "header", label = tr("menu.add_to") } }
    for _, f in ipairs(store.orderedFolders()) do
        if #items < 64 and not store.folderHas(f, app.id) then
            items[#items + 1] = { id = "add:" .. f.id, label = store.folderName(f) }
        end
    end
    if #items == 1 then
        items[#items + 1] = { id = "newf", label = tr("menu.new_folder_with") }
    end
    return panel.openContextMenu({ items = items, onActivate = "onAppMenu", maxVisible = 22 })
end

function onAppMenu(actionId)
    local id = S.menuApp
    local app = id and apps.get(id)
    if app == nil then return end
    if actionId == "open" then
        launch(app)
        return
    elseif actionId == "fav" then
        store.toggleFavorite(id)
    elseif actionId == "addto" then
        local ok = addToMenu(app)
        noctalia.log("addto submenu opened: " .. tostring(ok))
        return
    elseif actionId == "newf" then
        S.form = { mode = "new", name = "", glyph = "folder", typeIndex = 0, withApp = id }
        S.page = "form"
        refocusSearch()
    elseif actionId == "rm" and S.page == "folder" and S.folderId then
        store.removeFromFolder(S.folderId, id)
    elseif actionId == "rename" then
        S.form = { mode = "renameApp", appId = id, name = store.displayName(app), back = S.page, backFolder = S.folderId }
        S.page = "form"
        S.query = ""
        refocusSearch()
    elseif actionId == "restore_name" then
        store.rename(id, nil)
    elseif actionId == "terminal" then
        panel.close()
        noctalia.runInTerminal(app.execLine)
        return
    elseif actionId == "admin" then
        panel.close()
        runAsAdmin(app)
        return
    elseif actionId == "reveal_desktop" then
        panel.close()
        noctalia.revealPath(app.path)
        return
    elseif actionId == "reveal_program" then
        panel.close()
        revealProgram(app)
        return
    elseif actionId == "hide" then
        store.setHidden(id, true)
    elseif actionId == "unhide" then
        store.setHidden(id, false)
    elseif actionId == "settings" then
        noctalia.openSettings()
        return
    else
        local fid = string.match(actionId, "^add:(.+)$")
        if fid then store.addToFolder(fid, id) end
    end
    render()
end

-- Windows-style order: what you do with the app first, then where it
-- lives; the folder list (as long as the user's folder count) goes last
-- so it never pushes the other actions out of view.
local function appMenu(app)
    S.menuApp = app.id
    local hidden = store.isHidden(app.id)
    local items = {
        { kind = "header", label = store.displayName(app) },
        { id = "open", label = tr("menu.open") },
        { id = "terminal", label = tr("menu.run_terminal"), enabled = app.execLine ~= "" },
        { id = "admin", label = tr("menu.run_admin"), enabled = app.execLine ~= "" },
        { kind = "separator" },
    }
    if hidden then
        items[#items + 1] = { id = "unhide", label = tr("menu.unhide") }
    else
        items[#items + 1] = { id = "fav", label = store.isFavorite(app.id) and tr("menu.unpin") or tr("menu.pin") }
    end
    items[#items + 1] = { id = "rename", label = tr("menu.rename") }
    if store.isRenamed(app.id) then
        items[#items + 1] = { id = "restore_name", label = tr("menu.restore_name", { name = app.name }) }
    end
    items[#items + 1] = { id = "reveal_desktop", label = tr("menu.reveal_desktop") }
    items[#items + 1] = { id = "reveal_program", label = tr("menu.reveal_program"), enabled = app.exec ~= "" }
    if not hidden then
        items[#items + 1] = { id = "hide", label = tr("menu.hide") }
    end
    items[#items + 1] = { id = "settings", label = tr("menu.settings") }
    if not hidden then
        items[#items + 1] = { kind = "separator" }
        if S.page == "folder" and S.folderId and S.query == "" then
            local f = store.folder(S.folderId)
            if f and store.folderHas(f, app.id) then
                items[#items + 1] = { id = "rm", label = tr("menu.remove_from", { folder = store.folderName(f) }) }
            end
        end
        items[#items + 1] = { id = "addto", label = tr("menu.add_to") .. "  ›" }
        items[#items + 1] = { id = "newf", label = tr("menu.new_folder_with") }
    end
    panel.openContextMenu({ items = items, onActivate = "onAppMenu", maxVisible = 22 })
end


function onFolderMenu(actionId)
    local fid = S.menuFolder
    local f = fid and store.folder(fid)
    if f == nil then return end
    if actionId == "open" then
        openFolder(fid)
        return
    elseif actionId == "rename" then
        S.form = { mode = "rename", fid = fid, name = store.folderName(f), glyph = f.glyph }
        S.page = "form"
        refocusSearch()
    elseif actionId == "up" then
        store.moveFolder(fid, -1)
    elseif actionId == "down" then
        store.moveFolder(fid, 1)
    elseif actionId == "settings" then
        noctalia.openSettings()
        return
    elseif actionId == "delete" then
        store.deleteFolder(fid)
        if S.page == "folder" and S.folderId == fid then
            S.page = "home"
            S.folderId = nil
        end
    end
    render()
end

local function folderMenu(f)
    S.menuFolder = f.id
    local order = store.orderedFolders()
    local index, count = nil, #order
    for i, g in ipairs(order) do
        if g.id == f.id then index = i end
    end
    panel.openContextMenu({
        items = {
            { kind = "header", label = store.folderName(f) },
            { id = "open", label = tr("menu.open") },
            { id = "rename", label = tr("menu.edit_folder") },
            { id = "up", label = tr("menu.move_up"), enabled = index ~= nil and index > 1 },
            { id = "down", label = tr("menu.move_down"), enabled = index ~= nil and index < count },
            { kind = "separator" },
            { id = "delete", label = tr("menu.delete_folder") },
            { kind = "separator" },
            { id = "settings", label = tr("menu.settings") },
        },
        onActivate = "onFolderMenu",
    })
end

-- ── Drag and drop ──
-- An app tile is a drag source ("app" + its id); on the home grid a folder
-- tile is one too ("folder" + "folder:<id>"). Drop targets: a folder in
-- the folder bar (add the app to it), Favourites in the folder bar (pin
-- it), and — on the home grid or in an open folder — another tile (move
-- before it) or the grid's trailing slot (move to the end). Home mixes
-- apps and folders, so its zones take both types.

function onDrop(appId, target)
    local fid = string.match(target, "^folder:(.+)$")
    if fid then
        store.addToFolder(fid, appId)
    elseif target == "fav" then
        if not store.isFavorite(appId) then store.toggleFavorite(appId) end
    else
        local scope, anchor = string.match(target, "^(%w+)|(.*)$")
        if anchor == "" then anchor = nil end
        if scope == "home" then
            -- payload is an app id or "folder:<id>"; anchor is a home key
            local key = appId
            if string.sub(key, 1, 7) ~= "folder:" then key = "app:" .. key end
            store.moveHome(key, anchor)
        elseif scope == "folder" and S.folderId then
            store.moveInFolder(S.folderId, appId, anchor)
        end
    end
    render()
end

-- ── Tiles ──

-- Height of the name strip at the bottom of an app tile: the drag handle.
local LABEL_H = 44

-- One clickable tile: `body` drawn underneath, the invisible button on top.
-- With `drag` = { payload = appId }, the button covers only the icon area
-- and the name strip below it becomes a drag source: a ui.dragSource takes
-- every pointer event over its whole area (so a button inside one never
-- gets a right click), and only ui.button has onRightClick — the tile is
-- split between the two. Clicking the name still opens the app.
local function tile(key, index, tooltip, body, onClick, onRightClick, drag)
    local w, h = tileW(), tileH()
    local selected = (S.sel == index)
    local fill = "#00000000"
    if selected then
        fill = accent(0.2)
    elseif S.hover == key then
        fill = "on_surface/0.08"
    end
    local hitH = h
    if drag then hitH = h - LABEL_H end
    local layers = {
        ui.column({
            width = w, height = h, radius = 14, fill = fill,
            border = selected and accent(0.7) or "#00000000", borderWidth = selected and 1.5 or 0,
            align = "center", justify = "center", gap = 6, padding = 4,
        }, body),
        ui.button({
            key = key .. "-hit", text = "", variant = "ghost", opacity = 0,
            width = w, height = hitH, translateY = -h, tooltip = tooltip,
            onClick = onClick, onRightClick = onRightClick,
            onHover = function(state)
                local was = S.hover
                if state == "true" then S.hover = key elseif S.hover == key then S.hover = nil end
                if was ~= S.hover then render() end
            end,
        }),
    }
    if drag then
        layers[#layers + 1] = ui.dragSource({
            key = key .. "-drag", dragType = drag.type or "app", payload = drag.payload, grabCursor = false,
            previewAncestor = 1, width = w, height = LABEL_H, translateY = -h,
            onClick = onClick,
        }, {})
    end
    return ui.column({ key = key, width = w, height = h }, layers)
end

local function nameLabel(text)
    return ui.label({
        text = text, fontSize = 13, fontWeight = "medium", maxLines = 2,
        textAlign = "center", maxWidth = tileW() - 10,
    })
end

local function appIcon(app, size)
    local path = apps.iconPath(app, size)
    if path then
        return ui.image({ path = path, width = size, height = size, fit = "contain" })
    end
    return ui.glyph({ name = "apps", size = math.floor(size * 0.8), color = "on_surface_variant" })
end

local function appTile(app, scope, index, dim)
    local key = "tile-" .. index
    S.nav[index] = { run = function() launch(app) end }
    -- no tooltip: it lingers over the right-click menu, and the comment
    -- is already searchable
    local t = tile(key, index, nil, {
        appIcon(app, iconSize()),
        nameLabel(store.displayName(app)),
    }, function() launch(app) end, function() appMenu(app) end, { payload = app.id })
    if dim then t = ui.column({ key = key .. "-dim", opacity = 0.45 }, { t }) end
    if scope then
        local anchor, accepts = app.id, { "app" }
        if scope == "home" then
            anchor, accepts = "app:" .. app.id, { "app", "folder" }
        end
        return ui.dropZone({
            key = "drop-" .. index, accepts = accepts, value = scope .. "|" .. anchor,
            onDrop = "onDrop", width = tileW(), height = tileH(),
        }, { t })
    end
    return t
end

-- Folder tile: the folder's apps as tiny icons in a 3×3 frame, Windows
-- start-menu style; an empty folder shows its glyph.
local function folderPreview(f)
    local size = iconSize()
    local members = store.folderApps(f)
    local cell = math.floor((size - 10) / 3)
    local mini = cell - 4
    local body
    if #members == 0 then
        body = { ui.glyph({ name = f.glyph, size = math.floor(size * 0.55), color = "on_surface_variant" }) }
    else
        body = {}
        local i = 1
        for _ = 1, 3 do
            if i > #members or i > 9 then break end
            local cells = {}
            for _ = 1, 3 do
                local app = members[i]
                if app and i <= 9 then
                    cells[#cells + 1] = ui.column({ width = cell, height = cell, align = "center", justify = "center" },
                        { appIcon(app, mini) })
                end
                i = i + 1
            end
            body[#body + 1] = ui.row({ gap = 0 }, cells)
        end
    end
    return ui.column({
        width = size, height = size, radius = 16, fill = "on_surface/0.07",
        align = "center", justify = "center", gap = 0, padding = 3,
    }, body)
end

local function folderTile(f, index)
    local key = "tile-" .. index
    S.nav[index] = { run = function() openFolder(f.id) end }
    local t = tile(key, index, nil, {
        folderPreview(f),
        nameLabel(store.folderName(f)),
    }, function() openFolder(f.id) end, function() folderMenu(f) end,
    { payload = "folder:" .. f.id, type = "folder" })
    return ui.dropZone({
        key = "drop-" .. index, accepts = { "app", "folder" }, value = "home|folder:" .. f.id,
        onDrop = "onDrop", width = tileW(), height = tileH(),
    }, { t })
end

-- Lay tiles out in rows of `columns()`.
local function grid(tiles, trailing)
    local cols = columns()
    local rows = {}
    local row = {}
    for _, t in ipairs(tiles) do
        row[#row + 1] = t
        if #row == cols then
            rows[#rows + 1] = ui.row({ gap = gapH() }, row)
            row = {}
        end
    end
    if trailing then row[#row + 1] = trailing end
    if #row > 0 then rows[#rows + 1] = ui.row({ gap = gapH() }, row) end
    return ui.column({ gap = gapV() }, rows)
end

-- The empty slot at the end of a sortable grid: drop here = move to end.
local function endSlot(scope)
    local accepts = { "app" }
    if scope == "home" then accepts = { "app", "folder" } end
    return ui.dropZone({
        key = "drop-end-" .. scope, accepts = accepts, value = scope .. "|",
        onDrop = "onDrop", width = tileW(), height = tileH(),
    }, {})
end

local function sectionTitle(text, right)
    local children = {
        ui.label({ text = text, fontSize = 15, fontWeight = "bold", color = accent(), flexGrow = 1 }),
    }
    if right then children[#children + 1] = right end
    return ui.row({ align = "center", paddingH = 4 }, children)
end

local function hint(text)
    return ui.label({ text = text, fontSize = 13, color = "on_surface_variant", paddingH = 4 })
end

-- ── Pages ──

local function appsGrid(list, scope, start, dim)
    local tiles = {}
    local index = start
    for _, app in ipairs(list) do
        tiles[#tiles + 1] = appTile(app, scope, index, dim)
        index = index + 1
    end
    local trailing = nil
    if scope then trailing = endSlot(scope) end
    return grid(tiles, trailing), index
end

-- One grid, Windows 11 "Pinned" style: pinned apps and folders mixed in
-- whatever order the user dragged them into.
local function homePage()
    local items = store.homeItems()
    local children = {
        sectionTitle(tr("home.favorites"), ui.row({ gap = 4, align = "center" }, {
            ui.button({
                text = tr("nav.new_folder"), glyph = "folder-plus", variant = "ghost", controlSize = "sm",
                onClick = function()
                    S.form = { mode = "new", name = "", glyph = "folder", typeIndex = 0 }
                    go("form")
                end,
            }),
            ui.button({
                text = tr("nav.all_apps"), glyph = "chevron-right", variant = "ghost", controlSize = "sm",
                onClick = function() go("all") end,
            }),
        })),
    }
    if #items == 0 then
        children[#children + 1] = ui.dropZone({
            key = "drop-home-empty", accepts = { "app" }, value = "fav", onDrop = "onDrop",
            radius = 12, padding = 14, fill = "on_surface/0.04",
        }, { hint(tr("home.no_favorites")) })
        return children
    end
    local tiles = {}
    for i, item in ipairs(items) do
        if item.kind == "app" then
            tiles[#tiles + 1] = appTile(item.app, "home", i)
        else
            tiles[#tiles + 1] = folderTile(item.folder, i)
        end
    end
    children[#children + 1] = grid(tiles, endSlot("home"))
    return children
end

local function allPage()
    local children = {
        sectionTitle(tr("nav.all_apps"), ui.button({
            text = tr("nav.back"), glyph = "chevron-left", variant = "ghost", controlSize = "sm",
            onClick = function() go("home") end,
        })),
    }
    -- A–Z sections; anything not starting with a letter goes under "#".
    local list = store.visibleApps()
    local names = {}
    for _, app in ipairs(list) do names[app.id] = string.lower(store.displayName(app)) end
    table.sort(list, function(a, b) return names[a.id] < names[b.id] end)
    local groups, order = {}, {}
    for _, app in ipairs(list) do
        local letter = string.upper(string.sub(names[app.id], 1, 1))
        if not string.match(letter, "%a") then letter = "#" end
        if groups[letter] == nil then
            groups[letter] = {}
            order[#order + 1] = letter
        end
        local g = groups[letter]
        g[#g + 1] = app
    end
    local index = 1
    for _, letter in ipairs(order) do
        children[#children + 1] = ui.label({
            text = letter, fontSize = 14, fontWeight = "bold", color = "on_surface_variant", paddingH = 6,
        })
        local g
        g, index = appsGrid(groups[letter], nil, index)
        children[#children + 1] = g
    end
    -- Hidden apps close the list, dimmed: out of the way, never lost.
    local hidden = store.hiddenApps()
    if #hidden > 0 then
        children[#children + 1] = ui.spacer({ height = 6 })
        children[#children + 1] = ui.separator({})
        children[#children + 1] = ui.row({ align = "center", gap = 8, paddingH = 6 }, {
            ui.glyph({ name = "eye-off", size = 16, color = "on_surface_variant" }),
            ui.label({ text = tr("all.hidden", { count = tostring(#hidden) }), fontSize = 14,
                fontWeight = "bold", color = "on_surface_variant" }),
        })
        children[#children + 1] = hint(tr("all.hidden_hint"))
        local g = appsGrid(hidden, nil, index, true)
        children[#children + 1] = g
    end
    return children
end

local function folderPage()
    local f = store.folder(S.folderId)
    if f == nil then
        S.page = "home"
        return homePage()
    end
    local header = ui.row({ align = "center", gap = 8, paddingH = 4 }, {
        ui.glyph({ name = f.glyph, size = 20, color = accent() }),
        ui.label({ text = store.folderName(f), fontSize = 15, fontWeight = "bold", color = accent(), flexGrow = 1 }),
        ui.button({ glyph = "pencil", variant = "ghost", controlSize = "sm", tooltip = tr("menu.edit_folder"),
            onClick = function()
                S.form = { mode = "rename", fid = f.id, name = store.folderName(f), glyph = f.glyph }
                go("form")
            end }),
        ui.button({ glyph = "trash", variant = "ghost", controlSize = "sm", tooltip = tr("menu.delete_folder"),
            onClick = function()
                store.deleteFolder(f.id)
                go("home")
            end }),
        ui.button({ text = tr("nav.back"), glyph = "chevron-left", variant = "ghost", controlSize = "sm",
            onClick = function() go("home") end }),
    })
    local members = store.folderApps(f)
    local children = { header }
    if f.category then
        children[#children + 1] = hint(tr("folder.category_hint", { category = tr("category." .. f.category) }))
    end
    if #members == 0 then
        children[#children + 1] = hint(tr("folder.empty"))
    end
    local g = appsGrid(members, "folder", 1)
    children[#children + 1] = g
    return children
end

local function searchPage()
    local results = apps.search(S.query, 60, store.displayName, function(app) return store.isHidden(app.id) end)
    if #results == 0 then
        return { hint(tr("search.none", { query = S.query })) }
    end
    if S.sel == nil or S.sel > #results then S.sel = 1 end
    local g = appsGrid(results, nil, 1)
    return {
        sectionTitle(tr("search.results", { count = tostring(#results) })),
        g,
    }
end

local function typeOptions()
    local opts = { tr("form.type_custom") }
    for _, c in ipairs(apps.CATEGORIES) do opts[#opts + 1] = tr("category." .. c.key) end
    return opts
end

local function leaveForm(form)
    S.form = nil
    if form.mode == "renameApp" then
        go(form.back == "folder" and "folder" or (form.back or "home"), form.backFolder)
    elseif form.fid then
        go("folder", form.fid)
    else
        go("home")
    end
end

local function saveForm()
    local form = S.form
    if form == nil then return end
    local name = noctalia.string.trim(form.name or "")
    if form.mode == "renameApp" then
        local app = apps.get(form.appId)
        -- typing the original name back is the same as restoring it
        if app and name == app.name then name = "" end
        store.rename(form.appId, name)
        leaveForm(form)
    elseif form.mode == "new" then
        local cat = nil
        if form.typeIndex and form.typeIndex > 0 then cat = apps.CATEGORIES[form.typeIndex].key end
        if name == "" and cat == nil then name = tr("folder.untitled") end
        local glyph = form.glyph
        if cat and glyph == "folder" then glyph = apps.category(cat).glyph end
        local f = store.createFolder(name, cat, glyph)
        if form.withApp then store.addToFolder(f.id, form.withApp) end
        S.form = nil
        go("folder", f.id)
    else
        store.updateFolder(form.fid, name, form.glyph)
        local fid = form.fid
        S.form = nil
        go("folder", fid)
    end
end

local function formPage()
    local form = S.form
    if form == nil then
        S.page = "home"
        return homePage()
    end
    local glyphOptions = {}
    local glyphIndex = 0
    for i, g in ipairs(FOLDER_GLYPHS) do
        glyphOptions[#glyphOptions + 1] = { value = g, glyph = g, tooltip = g }
        if g == form.glyph then glyphIndex = i - 1 end
    end
    local title = tr("form.edit_title")
    if form.mode == "new" then title = tr("form.new_title") end
    if form.mode == "renameApp" then
        local app = apps.get(form.appId)
        title = tr("form.rename_app_title", { name = app and app.name or "" })
    end
    local children = {
        sectionTitle(title),
        ui.label({ text = tr("form.name"), fontSize = 13, color = "on_surface_variant" }),
        ui.input({
            key = "form-name-" .. tostring(form.mode) .. tostring(form.fid) .. tostring(form.appId), value = form.name,
            placeholder = tr("form.name_placeholder"), focus = true, selectAll = true, controlSize = "lg",
            onChange = function(v) form.name = v end,
            onSubmit = function() saveForm() end,
        }),
    }
    if form.mode == "new" then
        children[#children + 1] = ui.label({ text = tr("form.type"), fontSize = 13, color = "on_surface_variant" })
        children[#children + 1] = ui.select({
            options = typeOptions(), selectedIndex = form.typeIndex or 0, controlSize = "md",
            onChange = function(v)
                form.typeIndex = tonumber(v) or 0
                render()
            end,
        })
        children[#children + 1] = hint(tr("form.type_hint"))
    end
    if form.mode == "renameApp" then
        children[#children + 1] = hint(tr("form.rename_app_hint"))
    else
    children[#children + 1] = ui.label({ text = tr("form.icon"), fontSize = 13, color = "on_surface_variant" })
    children[#children + 1] = ui.segmented({
        options = glyphOptions, selectedIndex = glyphIndex,
        onChange = function(_, value)
            form.glyph = value
            render()
        end,
    })
    end
    children[#children + 1] = ui.row({ gap = 8, justify = "end" }, {
        ui.spacer({ flexGrow = 1 }),
        ui.button({ text = tr("form.cancel"), variant = "ghost", onClick = function() leaveForm(form) end }),
        ui.button({ text = tr("form.save"), variant = "primary", onClick = function() saveForm() end }),
    })
    return { ui.column({ gap = 10, padding = 16, radius = 14, fill = "on_surface/0.04" }, children) }
end

local function avatarNode(size)
    if S.avatar then
        return ui.image({ path = S.avatar, width = size, height = size, radius = size / 2, fit = "cover" })
    end
    return ui.column({
        width = size, height = size, radius = size / 2, fill = accent(),
        align = "center", justify = "center",
    }, {
        ui.label({ text = S.user.initials, fontSize = math.floor(size * 0.38), fontWeight = "bold", color = "on_primary" }),
    })
end

local function profilePage()
    local u = S.user
    local actions = {
        ui.button({ text = tr("profile.change_photo"), glyph = "photo", variant = "outline",
            onClick = function() changePhoto() end }),
    }
    if S.avatar then
        actions[#actions + 1] = ui.button({ text = tr("profile.remove_photo"), glyph = "trash", variant = "ghost",
            onClick = function() removePhoto() end })
    end
    return {
        sectionTitle(tr("profile.title"), ui.button({
            text = tr("nav.back"), glyph = "chevron-left", variant = "ghost", controlSize = "sm",
            onClick = function() go("home") end,
        })),
        ui.column({ gap = 14, padding = 24, radius = 14, fill = "on_surface/0.04", align = "center" }, {
            avatarNode(128),
            ui.label({ text = u.name, fontSize = 22, fontWeight = "bold" }),
            ui.label({ text = u.login .. (u.host ~= "" and ("@" .. u.host) or ""), fontSize = 13, color = "on_surface_variant" }),
            ui.row({ gap = 8, justify = "center" }, actions),
            ui.spacer({ height = 4 }),
            ui.row({ gap = 8, justify = "center" }, {
                ui.button({ text = tr("profile.stoa_settings"), glyph = "settings", variant = "ghost",
                    onClick = function()
                        panel.close()
                        noctalia.runAsync({ STOA_SETTINGS })
                    end }),
                ui.button({ text = tr("profile.launcher_settings"), glyph = "adjustments-horizontal", variant = "ghost",
                    onClick = function() noctalia.openSettings() end }),
            }),
        }),
    }
end

-- ── Folder bar ──

local function barEntry(key, glyph, label, selected, onClick, onRightClick, dropValue, compact)
    -- (not `compact and nil or label`: that is always `label` in Lua)
    local text, tooltip = label, nil
    if compact then
        text, tooltip = nil, label
    end
    local btn = ui.button({
        key = key, glyph = glyph, text = text, tooltip = tooltip,
        variant = selected and "secondary" or "ghost", contentAlign = compact and "center" or "start",
        controlSize = "sm", glyphSize = 17, fontSize = 14,
        onClick = onClick, onRightClick = onRightClick,
    })
    if dropValue then
        return ui.dropZone({ key = key .. "-drop", accepts = { "app" }, value = dropValue, onDrop = "onDrop" }, { btn })
    end
    return btn
end

local function folderBarEntries(compact)
    local entries = {
        barEntry("bar-home", "star", tr("home.favorites"), S.page == "home" and S.query == "",
            function() go("home") end, nil, "fav", compact),
    }
    for _, f in ipairs(store.orderedFolders()) do
        local fid = f.id
        entries[#entries + 1] = barEntry("bar-" .. fid, f.glyph, store.folderName(f),
            S.page == "folder" and S.folderId == fid and S.query == "",
            function() openFolder(fid) end, function() folderMenu(f) end, "folder:" .. fid, compact)
    end
    return entries
end

local function sidebar()
    local list = folderBarEntries(false)
    return ui.column({ width = SIDEBAR_W, gap = 4, radius = 14, fill = card(), padding = 6 }, {
        ui.scroll({ flexGrow = 1, gap = 0 }, list),
        ui.separator({ spacing = 4 }),
        barEntry("bar-new", "folder-plus", tr("nav.new_folder"), S.page == "form" and S.form and S.form.mode == "new",
            function()
                S.form = { mode = "new", name = "", glyph = "folder", typeIndex = 0 }
                go("form")
            end, nil, nil, false),
        barEntry("bar-all", "layout-grid", tr("nav.all_apps"), S.page == "all" and S.query == "",
            function() go("all") end, nil, nil, false),
    })
end

-- Bottom placement: one row, like a taskbar. When the labels would not
-- fit the panel width they go and only glyphs (with tooltips) remain, so
-- the row never overflows. Width is estimated: glyph + padding ≈ 44 px,
-- ≈ 7.5 px per character at the bar's font size.
local function bottomBar()
    local need = 44 + #tr("home.favorites") * 7.5
    for _, f in ipairs(store.orderedFolders()) do
        need = need + 44 + #store.folderName(f) * 7.5
    end
    local room = PANEL_W - 2 * PAD - 8 - (44 + 44 + #tr("nav.all_apps") * 7.5)
    local compact = need > room
    local entries = folderBarEntries(compact)
    entries[#entries + 1] = ui.spacer({ flexGrow = 1 })
    entries[#entries + 1] = barEntry("bar-new", "folder-plus", tr("nav.new_folder"), false,
        function()
            S.form = { mode = "new", name = "", glyph = "folder", typeIndex = 0 }
            go("form")
        end, nil, nil, true)
    entries[#entries + 1] = barEntry("bar-all", "layout-grid", tr("nav.all_apps"), S.page == "all" and S.query == "",
        function() go("all") end, nil, nil, false)
    return ui.row({ gap = 4, align = "center", padding = 4, radius = 14, fill = card() }, entries)
end

-- ── Footer: profile + session ──

-- nil when both halves are switched off in the settings.
local function footer()
    local u = S.user
    local showProfile = cfg("show_profile", true) ~= false
    local showSession = cfg("show_session", true) ~= false
    if not showProfile and not showSession then return nil end
    local children = {}
    if showProfile then children[#children + 1] = ui.row({
            key = "profile-chip", gap = 10, align = "center", paddingH = 8, paddingV = 4, radius = 12,
            fill = S.hover == "profile" and "on_surface/0.08" or "#00000000",
            tooltip = tr("profile.open"),
            onClick = function() openProfile() end,
            onHover = function(state)
                local was = S.hover
                if state == "true" then S.hover = "profile" elseif S.hover == "profile" then S.hover = nil end
                if was ~= S.hover then render() end
            end,
        }, {
            avatarNode(40),
            ui.label({ text = u.name, fontSize = 15, fontWeight = "semibold" }),
        })
    end
    children[#children + 1] = ui.spacer({ flexGrow = 1 })
    if not showSession then return ui.row({ align = "center", gap = 4, radius = 14, fill = card(), paddingH = 8, paddingV = 6 }, children) end
    for _, action in ipairs(SESSION) do
        local pending = (S.confirm == action.id)
        children[#children + 1] = ui.button({
            key = "session-" .. action.id,
            glyph = action.glyph,
            text = pending and tr("session.confirm") or nil,
            tooltip = tr("session." .. action.id),
            variant = pending and "destructive" or "ghost",
            glyphSize = 20,
            onClick = function() sessionClick(action) end,
        })
    end
    return ui.row({ align = "center", gap = 4, radius = 14, fill = card(), paddingH = 8, paddingV = 6 }, children)
end

-- ── Search field ──

local function searchField()
    return ui.row({ align = "center", gap = 10, paddingH = 14, radius = 14, fill = card(), height = 48 }, {
        ui.glyph({ name = "search", size = 20, color = "on_surface_variant" }),
        ui.input({
            key = "search-" .. S.inputKey, value = S.query, placeholder = tr("search.placeholder"),
            focus = true, frameVisible = false, fontSize = 16, flexGrow = 1,
            onChange = function(v)
                S.query = v
                if v ~= "" then S.sel = 1 else S.sel = nil end
                S.confirm = nil
                render()
            end,
        }),
    })
end

-- ── Render ──

function render()
    -- First open: the app scan is still running and favourites/folders
    -- cannot be seeded before it knows what is installed.
    if not apps.ready() then
        panel.render(ui.column({ flexGrow = 1, padding = PAD, align = "center", justify = "center", gap = 10 }, {
            ui.glyph({ name = "layout-grid", size = 40, color = "on_surface_variant" }),
            ui.label({ text = "…", color = "on_surface_variant" }),
        }))
        return
    end
    S.nav = {}
    S.cols = columns()
    local body
    if S.query ~= "" then
        body = searchPage()
    elseif S.page == "all" then
        body = allPage()
    elseif S.page == "folder" then
        body = folderPage()
    elseif S.page == "form" then
        body = formPage()
    elseif S.page == "profile" then
        body = profilePage()
    else
        body = homePage()
    end
    if S.sel and S.sel > #S.nav then S.sel = #S.nav end
    if S.sel and S.sel < 1 then S.sel = nil end

    local content = ui.column({ flexGrow = 1, radius = 14, fill = card(), padding = 10 }, {
        ui.scroll({
            key = "content-" .. S.page .. (S.query ~= "" and "-q" or ""),
            flexGrow = 1, gap = 10, revealKey = S.sel and ("tile-" .. S.sel) or nil,
        }, body),
    })

    local middle
    if barHidden() then
        middle = content
    elseif barAtBottom() then
        middle = ui.column({ flexGrow = 1, gap = 10 }, { content, bottomBar() })
    else
        middle = ui.row({ flexGrow = 1, gap = 10 }, { sidebar(), content })
    end

    local rows = { searchField(), middle }
    local foot = footer()
    if foot then rows[#rows + 1] = foot end
    -- height = "content" panel: this column's height is the panel's.
    panel.render(ui.column({ height = panelHeight(), gap = 10, padding = PAD }, rows))
end

-- ── Keyboard ──
-- Arrows move the selection through the tiles on screen; Return opens it
-- (in the folder form, Return saves). Typing always goes to the search
-- field, which keeps focus.

function onKey(chord, pressed)
    if not pressed then return end
    if chord == "Return" or chord == "KP_Enter" then
        if S.page == "form" and S.query == "" then
            saveForm()
            return
        end
        local item = S.sel and S.nav[S.sel]
        if item == nil and S.query ~= "" then item = S.nav[1] end
        if item then item.run() end
        return
    end
    local n = #S.nav
    if n == 0 then return end
    local cols = S.cols
    local sel = S.sel
    if sel == nil then
        sel = 1
    elseif chord == "Right" then
        sel = sel + 1
    elseif chord == "Left" then
        sel = sel - 1
    elseif chord == "Down" then
        sel = sel + cols
    elseif chord == "Up" then
        sel = sel - cols
    end
    if sel < 1 then sel = 1 end
    if sel > n then sel = n end
    S.sel = sel
    render()
end

-- ── Lifecycle ──

function onOpen(context)
    store.reloadIfChanged()
    apps.refresh(function(changed)
        if changed then
            store.load()
            render()
        end
    end)
    if apps.ready() then store.load() end
    readUser()
    refreshAvatar()
    S.page = "home"
    S.folderId = nil
    S.query = ""
    S.sel = nil
    S.hover = nil
    S.confirm = nil
    S.form = nil
    -- `noctalia msg panel-open stoa/launcher:normal all` opens on the A–Z page
    if context == "all" then S.page = "all" end
    refocusSearch()
    render()
end

function onClose()
    S.confirm = nil
    S.hover = nil
    panel.setWantsSecondTicks(false)
end

-- ── Module interface ──

local M = {}

function M.setup(opts)
    if opts and opts.width then PANEL_W = opts.width end
end

M.onOpen = onOpen
M.onClose = onClose
M.onKey = onKey
M.update = update
M.onAppMenu = onAppMenu
M.onFolderMenu = onFolderMenu
M.onDrop = onDrop

return M
