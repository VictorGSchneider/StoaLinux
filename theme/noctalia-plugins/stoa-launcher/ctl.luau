--  ╔══════════════════════════════════════════════════════════════╗
--  ║  STOA LINUX — Launcher control service                        ║
--  ║  The keybind's way in: opens the launcher at the chosen size.  ║
--  ╚══════════════════════════════════════════════════════════════╝
--
--  Each launcher size is its own panel entry, so a compositor bind cannot
--  name one fixed panel. Super+Space sends an IPC event here instead and
--  this service toggles whichever size the `size` setting picks:
--
--    noctalia msg plugin stoa/launcher:ctl all toggle        (home page)
--    noctalia msg plugin stoa/launcher:ctl all toggle-all    (A–Z page)
--
--  Lua 5.4-compatible subset of Luau (CI parses it with luac5.4).

local panels = require("./lib/panels.luau")

function onIpc(event, payload)
    if event == "toggle" then
        noctalia.togglePanel(panels.id())
    elseif event == "toggle-all" then
        noctalia.runAsync({ "noctalia", "msg", "panel-toggle", panels.id(), "all" })
    end
end

-- A changed `size` needs nothing here: panels.id() reads it on each event.
function onConfigChanged() end
