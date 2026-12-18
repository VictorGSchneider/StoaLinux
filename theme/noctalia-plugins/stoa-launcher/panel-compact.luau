--  STOA LINUX — Launcher, compact size (820 px wide; plugin.toml has the same).
--  Everything lives in lib/launcher.luau; this entry only fixes the width
--  and hands the module's callbacks to the host as this entry's globals.
local L = require("./lib/launcher.luau")
L.setup({ width = 820 })
onOpen, onClose, onKey, update = L.onOpen, L.onClose, L.onKey, L.update
onAppMenu, onFolderMenu, onDrop = L.onAppMenu, L.onFolderMenu, L.onDrop
