-- ENTITY BSS v0.3.1 standalone diagnostics
-- Run this in the same Executor session, then share the console output or ENTITY_BSS_Diagnostics.txt.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local player = Players.LocalPlayer
local lines = {}
local function add(s) table.insert(lines, tostring(s)) end
local function has(path, parent)
    local item = parent
    for part in string.gmatch(path, "[^%.]+") do
        item = item and item:FindFirstChild(part)
    end
    return item
end
local function scan(name, parent)
    local item = parent:FindFirstChild(name)
    add((item and "[OK] " or "[MISSING] ") .. parent:GetFullName() .. "." .. name)
    return item
end
add("=== ENTITY BSS DIAGNOSTICS ===")
add("PlaceId=" .. tostring(game.PlaceId) .. " PlaceVersion=" .. tostring(game.PlaceVersion))
for _, name in ipairs({"FlowerZones", "Collectibles", "Toys", "Planters", "NPCs", "Monsters", "Particles", "Happenings"}) do scan(name, Workspace) end
local events = scan("Events", ReplicatedStorage)
if events then
    for _, name in ipairs({"ToyEvent", "PlanterModelCollect", "PlayerActivesCommand", "PlayerHiveCommand", "ItemPackageEvent"}) do
        local obj = scan(name, events)
        if obj then add("  class=" .. obj.ClassName) end
    end
end
local zones = Workspace:FindFirstChild("FlowerZones")
if zones then
    local names = {}
    for _, v in ipairs(zones:GetChildren()) do table.insert(names, v.Name) end
    table.sort(names)
    add("Fields: " .. table.concat(names, ", "))
end
local npcs = Workspace:FindFirstChild("NPCs")
if npcs then
    for _, npc in ipairs(npcs:GetChildren()) do
        local platform = npc:FindFirstChild("Platform")
        local alertPos = platform and platform:FindFirstChild("AlertPos")
        local gui = alertPos and alertPos:FindFirstChild("AlertGui")
        local img = gui and gui:FindFirstChild("ImageLabel")
        if img then add("NPC alert " .. npc.Name .. " transparency=" .. tostring(img.ImageTransparency)) end
    end
end
local pg = player and player:FindFirstChildOfClass("PlayerGui")
local quest = pg and has("ScreenGui.Menus.Children.Quests", pg)
add("Quest panel: " .. tostring(quest ~= nil))
if quest then
    local count = 0
    for _, obj in ipairs(quest:GetDescendants()) do
        if obj:IsA("TextLabel") and obj.Name == "Description" and obj.Text ~= "" then
            count = count + 1
            if count <= 12 then add("QUEST: " .. string.sub(obj.Text, 1, 160)) end
        end
    end
    add("Quest description labels=" .. count)
end
local meteor = {}
local scanned = 0
for _, obj in ipairs(Workspace:GetDescendants()) do
    scanned = scanned + 1
    if scanned > 6000 then break end
    if string.find(string.lower(obj.Name), "meteor", 1, true) then
        table.insert(meteor, obj:GetFullName() .. " [" .. obj.ClassName .. "]")
        if #meteor >= 20 then break end
    end
end
add("Meteor objects: " .. (#meteor > 0 and table.concat(meteor, " | ") or "none found by name"))
local report = table.concat(lines, "\n")
for _, line in ipairs(lines) do print("[ENTITY BSS] " .. line) end
if type(setclipboard) == "function" then pcall(setclipboard, report) end
if type(writefile) == "function" then pcall(writefile, "ENTITY_BSS_Diagnostics.txt", report) end
warn("ENTITY BSS diagnostics complete")
