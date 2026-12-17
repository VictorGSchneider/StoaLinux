--  STOA LINUX — Launcher: which panel entry is the chosen size.
--  Shared by the bar button and the ctl service.
local M = {}

local IDS = { compact = "compact", normal = "launcher", large = "large" }

function M.id()
    local size = noctalia.getConfig("size")
    return "stoa/launcher:" .. (IDS[size] or IDS.normal)
end

return M
