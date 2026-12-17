--  ╔══════════════════════════════════════════════════════════════╗
--  ║  STOA LINUX — Launcher bar button                             ║
--  ║  One glyph in the bar; click opens the launcher next to it.   ║
--  ╚══════════════════════════════════════════════════════════════╝
--
--  Takes the place of the built-in "launcher" widget in the bar. Opened
--  from here, the panel follows the open-near-click setting, so it drops
--  out of the bar right under this button.
--
--  Lua 5.4-compatible subset of Luau (CI parses it with luac5.4).

local panels = require("./lib/panels.luau")

local function glyph()
    local g = noctalia.getConfig("icon")
    if g == nil or g == "" then g = "layout-grid" end
    return g
end

-- A custom image (file setting) wins over the glyph, like the built-in
-- launcher's launcher_custom_image.
local function image()
    local p = noctalia.getConfig("custom_image")
    if type(p) ~= "string" or p == "" then return nil end
    p = noctalia.expandPath(p)
    if noctalia.fileInfo(p) == nil then return nil end
    return p
end

function update()
    local img = image()
    if img then
        barWidget.setImage(img, true)
    else
        barWidget.setGlyph(glyph())
    end
    barWidget.setTooltip(noctalia.tr("widget.tooltip"))
end

update()

function onClick()
    noctalia.togglePanel(panels.id())
end

-- Right click: straight to the A–Z page.
function onRightClick()
    noctalia.runAsync({ "noctalia", "msg", "panel-toggle", panels.id(), "all" })
end
