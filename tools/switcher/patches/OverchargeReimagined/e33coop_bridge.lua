-- e33coop_bridge.lua: link between "Overcharge Reimagined" (Gustave Reimagined) and the E33Coop C++ mod.
-- Added to OverchargeReimagined\Scripts\ by tools/switcher/build.ps1, together with the edits to main.lua listed in
-- tools/switcher/patches/OverchargeReimagined.ps1. Why: docs/MOD-COMPAT.md.
--
-- E33Coop puts a global table "E33Coop" into every Lua mod when it starts (on_lua_start, after main.lua has run), so
-- this module looks it up at call time, never at load time. Without E33Coop (solo, or an older coop build) every
-- function falls back to what the mod did before: nothing changes for solo play.
--
-- E33Coop API (native/hooks/lua_bridge.cpp):
--   E33Coop.version                      1
--   E33Coop.role()                       "solo" | "host" | "client"
--   E33Coop.roll(stream)                 uniform number in [0,1) seeded by the coop battle (same on every PC), or nil
--                                        outside a coop battle
--   E33Coop.register_state(cls, get, set) get() returns { name = integer|boolean }, set(t) applies such a table.
--                                        cls = class name of the hero that owns the state ("BP_Noah_Battle_C").
--                                        The values travel with the coop turn-start state sync: hashed, compared, and
--                                        the host's values are pushed into set() on the clients.

local M = {}

local function api()
    local a = rawget(_G, "E33Coop")
    if type(a) == "table" and a.version then return a end
    return nil
end

function M.role()
    local a = api()
    if not a then return "solo" end
    local ok, r = pcall(a.role)
    return ok and r or "solo"
end

function M.is_client() return M.role() == "client" end

-- Gameplay roll in 1..100. In a coop battle: derived from the battle seed, the turn and the stream name, identical on
-- every PC (E33Coop logs it like the game's own draws). Otherwise: math.random, as before.
function M.roll100(stream)
    local a = api()
    if a then
        local ok, u = pcall(a.roll, stream)
        if ok and type(u) == "number" then return math.floor(u * 100) + 1 end
    end
    return math.random(1, 100)
end

-- Registers (or replaces) the getter/setter of the state owned by a hero class. Cheap: call it every battle.
function M.register(ownerClass, getter, setter)
    local a = api()
    if not a or type(ownerClass) ~= "string" then return false end
    local ok = pcall(a.register_state, ownerClass, getter, setter)
    return ok
end

return M
