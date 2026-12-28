-- BalatroSaveSync entry point (Steamodded).

local MOD_VERSION = "0.5.1"
local mod = SMODS and SMODS.current_mod
if not mod then return end

mod.version = MOD_VERSION
mod.ui_config = mod.ui_config or {}

local function require_mod_file(path, id)
    local chunk, err = SMODS.load_file(path, id)
    if not chunk then
        error("[BalatroSaveSync] " .. tostring(err))
    end
    local ok, result = pcall(chunk)
    if not ok then
        error("[BalatroSaveSync] " .. path .. ": " .. tostring(result))
    end
    return result
end

local json = require_mod_file("lib/json.lua")
local Core = require_mod_file("lib/core.lua")
local UI = require_mod_file("lib/ui.lua")

Core:init(mod, MOD_VERSION, json, function()
    return require_mod_file("lib/ios_https.lua", mod.id)
end)
UI.install(Core, mod)

mod.description = mod.description
    or "Sync the current Balatro save slot and comfort-run-history through a private GitHub repository."
