-- ENTITY BSS v0.3.3 GUI Rebuild loader
-- Upload Main.lua to the root of larsendars-maker/ENTITY-BSS (branch: main).
local url = "https://raw.githubusercontent.com/larsendars-maker/ENTITY-BSS/main/Main.lua"
local ok, source = pcall(function() return game:HttpGet(url) end)
assert(ok and type(source) == "string" and #source > 1000, "ENTITY BSS: failed to download Main.lua")
local chunk, loadError = loadstring(source)
assert(chunk, "ENTITY BSS: Main.lua has a syntax/load error: " .. tostring(loadError))
return chunk()
