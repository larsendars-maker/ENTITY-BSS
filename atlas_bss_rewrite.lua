--[[
    Atlas BSS Rewrite (Standalone Luau)
    Target: Roblox - Bee Swarm Simulator
    Notes:
      - Zero external HTTP dependencies (self-contained UI + runtime resolver).
      - Re-executing cleanly tears down previous GUI, connections, tweens, and loops.
      - All game-specific instance names & remote arguments live in GameSchema below.
]]

--==============================================================================
-- 0. LIFECYCLE GUARD (CLEAN RE-EXECUTE)
--==============================================================================
local Env = (typeof(getgenv) == "function" and getgenv()) or _G
if typeof(Env.__AtlasBSSCleanup) == "function" then
    pcall(Env.__AtlasBSSCleanup)
end

--==============================================================================
-- 1. SERVICES
--==============================================================================
local Players          = game:GetService("Players")
local Workspace        = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService       = game:GetService("RunService")
local TweenService     = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local VirtualUser      = game:GetService("VirtualUser")
local CoreGui          = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer

--==============================================================================
-- 2. GAME SCHEMA (BUILD-DEPENDENT VALUES — SINGLE SOURCE OF TRUTH)
--==============================================================================
-- WARNING: Every path/name below is "from memory, unverified, place version unknown".
-- Use the "Dump BSS Paths" button in the Debug tab to verify live names on your build.
local GameSchema = {
    Meta = {
        PlaceName = "Bee Swarm Simulator",
        Source = "from memory, unverified, place version unknown",
    },
    WorkspaceFolders = {
        FlowerZones  = "FlowerZones",   -- Folder of BaseParts defining each field
        Collectibles = "Collectibles",  -- Folder of token parts dropped on fields
        Honeycombs   = "Honeycombs",    -- Folder of player hives (Hive1..Hive6)
        Monsters     = "Monsters",      -- Folder of active field mobs
    },
    PlayerChildren = {
        CoreStats = "CoreStats",        -- Folder/Configuration containing Pollen & Capacity
        Pollen    = "Pollen",           -- NumberValue / IntValue
        Capacity  = "Capacity",         -- NumberValue / IntValue
    },
    HiveChildren = {
        Owner    = "Owner",             -- ObjectValue -> Player
        SpawnPos = "SpawnPos",          -- CFrameValue / Vector3Value / BasePart
    },
    RemotesFolder = "Events",           -- Inside ReplicatedStorage
    Remotes = {
        ToolCollect          = "ToolCollect",          -- RemoteEvent: dig/swing collector
        PlayerHiveCommand    = "PlayerHiveCommand",    -- RemoteEvent: ("ToggleHoneyMaking")
        PlayerActivesCommand = "PlayerActivesCommand", -- RemoteEvent: ({ Name = "Sprinkler Builder" })
        ClaimHive            = "ClaimHive",            -- RemoteEvent: (hiveIndex)
        ToyEvent             = "ToyEvent",             -- RemoteEvent: (dispenserName)
    },
    Arguments = {
        ToggleHoneyMaking = "ToggleHoneyMaking",
        SprinklerPayload  = { Name = "Sprinkler Builder" },
        Dispensers = {
            "Honey Dispenser",
            "Treat Dispenser",
            "Blueberry Dispenser",
            "Strawberry Dispenser",
            "Coconut Dispenser",
            "Glue Dispenser",
            "Wealth Clock",
            "Free Ant Pass Dispenser",
            "Free Royal Jelly Dispenser",
        },
    },
    Limits = {
        MaxCoordAbs         = 1e5,
        MaxCollectibleScan  = 250,
        MaxMonsterScan      = 100,
        ExpiredTransparency = 0.7,
    },
}

--==============================================================================
-- 3. RUNTIME CONFIG & STATE
--==============================================================================
local Config = {
    Farm = {
        AutoFarm             = false,
        AutoDig              = false,
        AutoConvert          = true,
        CollectTokens        = true,
        AutoSprinkler        = false,
        AvoidMonsters        = true,
        SelectedField        = "",          -- Populated dynamically from FlowerZones
        MoveMode             = "Tween",     -- "Walk" | "Tween" | "Teleport"
        TweenSpeed           = 65,          -- Studs/sec (uncalibrated default)
        ConvertAtPercent     = 95,          -- % of Capacity
        ConvertStopThreshold = 0,           -- Resume farming when Pollen <= this
        TokenSearchRadius    = 75,          -- Studs
        MonsterAvoidRadius   = 22,          -- Studs
    },
    Player = {
        OverrideSpeed = false,
        WalkSpeed     = 48,
        OverrideJump  = false,
        JumpPower     = 65,
        Noclip        = false,
        AntiAFK       = true,
    },
    Misc = {
        AutoDispensers       = false,
        DispenserIntervalSec = 60,
        ToggleKey            = Enum.KeyCode.RightControl,
    },
}

local State = {
    Unloaded              = false,
    Connections           = {},
    ActiveTween           = nil,
    StatusText            = "Idle",
    Converting            = false,
    LastConvertToggle     = 0,
    LastPollenSeen        = 0,
    LastPollenDrop        = 0,
    SprinklerPlacedField  = "",
    PatrolIndex           = 1,
    LastPatrolTick        = 0,
    LastDispenserTick     = 0,
    SavedWalkSpeed        = nil,
    SavedJumpPower        = nil,
    SavedCanCollide       = {},
    GuiRoot               = nil,
    StatusLabel           = nil,
    StatsLabel            = nil,
}

local function TrackConnection(conn)
    if conn then
        table.insert(State.Connections, conn)
    end
    return conn
end

local function SetStatus(msg)
    State.StatusText = tostring(msg)
    if State.StatusLabel and State.StatusLabel.Parent then
        State.StatusLabel.Text = "Status: " .. State.StatusText
    end
end

--==============================================================================
-- 4. VALIDATION & RUNTIME RESOLVER
--==============================================================================
local function IsFiniteNumber(n)
    return typeof(n) == "number" and n == n and math.abs(n) < GameSchema.Limits.MaxCoordAbs
end

local function IsValidVector3(v)
    return typeof(v) == "Vector3"
        and IsFiniteNumber(v.X)
        and IsFiniteNumber(v.Y)
        and IsFiniteNumber(v.Z)
end

local Resolver = {}

function Resolver.GetCharacterParts()
    local char = LocalPlayer and LocalPlayer.Character
    if not char or not char.Parent then
        return nil, nil, nil
    end
    local hrp = char:FindFirstChild("HumanoidRootPart")
    local hum = char:FindFirstChildOfClass("Humanoid")
    if not hrp or not hrp:IsA("BasePart") or not hum or hum.Health <= 0 then
        return nil, nil, nil
    end
    return char, hrp, hum
end

function Resolver.GetRemote(key)
    local remoteName = GameSchema.Remotes[key]
    if not remoteName then
        return nil
    end
    local folder = ReplicatedStorage:FindFirstChild(GameSchema.RemotesFolder)
    local target = (folder and folder:FindFirstChild(remoteName))
        or ReplicatedStorage:FindFirstChild(remoteName, true)
    if target and (target:IsA("RemoteEvent") or target:IsA("RemoteFunction")) then
        return target
    end
    return nil
end

function Resolver.FireRemote(key, ...)
    local remote = Resolver.GetRemote(key)
    if not remote then
        return false, "remote_missing:" .. tostring(key)
    end
    if remote:IsA("RemoteEvent") then
        local ok, err = pcall(remote.FireServer, remote, ...)
        return ok, err
    elseif remote:IsA("RemoteFunction") then
        local ok, res = pcall(remote.InvokeServer, remote, ...)
        return ok, res
    end
    return false, "invalid_remote_type"
end

function Resolver.GetFlowerZonesFolder()
    return Workspace:FindFirstChild(GameSchema.WorkspaceFolders.FlowerZones)
end

function Resolver.GetFieldNames()
    local names = {}
    local folder = Resolver.GetFlowerZonesFolder()
    if not folder then
        return names
    end
    for _, child in ipairs(folder:GetChildren()) do
        if child:IsA("BasePart") then
            table.insert(names, child.Name)
        end
    end
    table.sort(names)
    return names
end

function Resolver.GetFieldPart(fieldName)
    if not fieldName or fieldName == "" then
        return nil
    end
    local folder = Resolver.GetFlowerZonesFolder()
    if not folder then
        return nil
    end
    local part = folder:FindFirstChild(fieldName)
    if part and part:IsA("BasePart") and IsValidVector3(part.Position) then
        return part
    end
    return nil
end

function Resolver.GetPollenStats()
    if not LocalPlayer then
        return nil, nil
    end
    local coreStats = LocalPlayer:FindFirstChild(GameSchema.PlayerChildren.CoreStats)
    if not coreStats then
        return nil, nil
    end
    local pollenVal = coreStats:FindFirstChild(GameSchema.PlayerChildren.Pollen)
    local capVal    = coreStats:FindFirstChild(GameSchema.PlayerChildren.Capacity)
    if pollenVal and capVal
        and (pollenVal:IsA("NumberValue") or pollenVal:IsA("IntValue"))
        and (capVal:IsA("NumberValue") or capVal:IsA("IntValue"))
    then
        return pollenVal.Value, capVal.Value
    end
    return nil, nil
end

function Resolver.GetHiveSpawnPosition(hiveModel)
    if not hiveModel then
        return nil
    end
    local spawnObj = hiveModel:FindFirstChild(GameSchema.HiveChildren.SpawnPos)
    if spawnObj then
        if spawnObj:IsA("CFrameValue") and IsValidVector3(spawnObj.Value.Position) then
            return spawnObj.Value.Position
        elseif spawnObj:IsA("Vector3Value") and IsValidVector3(spawnObj.Value) then
            return spawnObj.Value
        elseif spawnObj:IsA("BasePart") and IsValidVector3(spawnObj.Position) then
            return spawnObj.Position
        end
    end
    if hiveModel:IsA("Model") then
        local cf = hiveModel:GetPivot()
        if IsValidVector3(cf.Position) then
            return cf.Position + Vector3.new(0, 4, 0)
        end
    end
    return nil
end

function Resolver.GetOwnedHive()
    local folder = Workspace:FindFirstChild(GameSchema.WorkspaceFolders.Honeycombs)
    if not folder then
        return nil, nil
    end
    for _, hive in ipairs(folder:GetChildren()) do
        local ownerObj = hive:FindFirstChild(GameSchema.HiveChildren.Owner)
        if ownerObj and ownerObj:IsA("ObjectValue") and ownerObj.Value == LocalPlayer then
            return hive, Resolver.GetHiveSpawnPosition(hive)
        end
    end
    return nil, nil
end

function Resolver.ClaimAnyFreeHive()
    local folder = Workspace:FindFirstChild(GameSchema.WorkspaceFolders.Honeycombs)
    if not folder then
        return false, "Honeycombs folder not found"
    end
    for _, hive in ipairs(folder:GetChildren()) do
        local ownerObj = hive:FindFirstChild(GameSchema.HiveChildren.Owner)
        if ownerObj and ownerObj:IsA("ObjectValue") and ownerObj.Value == nil then
            local hiveIndex = tonumber(string.match(hive.Name, "%d+"))
            if hiveIndex then
                local ok, err = Resolver.FireRemote("ClaimHive", hiveIndex)
                return ok, ok and ("Claimed " .. hive.Name) or tostring(err)
            end
        end
    end
    return false, "No unclaimed hive found"
end

function Resolver.DumpLivePaths()
    local lines = {}
    local function push(s)
        table.insert(lines, s)
    end

    push("=== Atlas BSS Live Path Dump ===")
    push("PlaceId: " .. tostring(game.PlaceId) .. " | PlaceVersion: " .. tostring(game.PlaceVersion))

    push("\n[Workspace Checks]")
    for k, folderName in pairs(GameSchema.WorkspaceFolders) do
        local inst = Workspace:FindFirstChild(folderName)
        local count = inst and #inst:GetChildren() or -1
        push(string.format("  %s -> '%s' : %s (children=%d)", k, folderName, inst and inst.ClassName or "MISSING", count))
    end

    push("\n[CoreStats Check]")
    local pollen, cap = Resolver.GetPollenStats()
    push(string.format("  Pollen=%s | Capacity=%s", tostring(pollen), tostring(cap)))

    push("\n[Owned Hive]")
    local hive, hivePos = Resolver.GetOwnedHive()
    push(string.format("  Hive=%s | SpawnPos=%s", hive and hive.Name or "NONE", tostring(hivePos)))

    push("\n[Remotes Checks]")
    for k, remoteName in pairs(GameSchema.Remotes) do
        local r = Resolver.GetRemote(k)
        push(string.format("  %s -> '%s' : %s", k, remoteName, r and r:GetFullName() or "MISSING"))
    end

    local eventsFolder = ReplicatedStorage:FindFirstChild(GameSchema.RemotesFolder)
    if eventsFolder then
        push("\n[All ReplicatedStorage." .. GameSchema.RemotesFolder .. " Remotes]")
        local names = {}
        for _, child in ipairs(eventsFolder:GetChildren()) do
            if child:IsA("RemoteEvent") or child:IsA("RemoteFunction") then
                table.insert(names, child.Name .. " (" .. child.ClassName .. ")")
            end
        end
        table.sort(names)
        for _, n in ipairs(names) do
            push("  " .. n)
        end
    end

    local report = table.concat(lines, "\n")
    print(report)
    if typeof(setclipboard) == "function" then
        pcall(setclipboard, report)
        SetStatus("Dump printed & copied to clipboard")
    else
        SetStatus("Dump printed to console (F9)")
    end
end

--==============================================================================
-- 5. MOVEMENT & SPATIAL HELPERS
--==============================================================================
local function CancelActiveTween()
    if State.ActiveTween then
        pcall(function()
            State.ActiveTween:Cancel()
        end)
        State.ActiveTween = nil
    end
end

local function IsInsidePartXZ(part, worldPos, margin)
    if not part or not IsValidVector3(worldPos) then
        return false
    end
    local m = margin or 0
    local localPos = part.CFrame:PointToObjectSpace(worldPos)
    local halfX = (part.Size.X * 0.5) + m
    local halfZ = (part.Size.Z * 0.5) + m
    return math.abs(localPos.X) <= halfX and math.abs(localPos.Z) <= halfZ
end

local function GetFieldSurfaceY(fieldPart)
    return fieldPart.Position.Y + (fieldPart.Size.Y * 0.5) + 3.2
end

local function MoveToPosition(targetPos)
    if not IsValidVector3(targetPos) then
        return false
    end
    local char, hrp, hum = Resolver.GetCharacterParts()
    if not char then
        return false
    end

    local dist = (hrp.Position - targetPos).Magnitude
    if dist < 2.2 then
        CancelActiveTween()
        return true
    end

    local mode = Config.Farm.MoveMode
    if mode == "Walk" then
        CancelActiveTween()
        hum:MoveTo(targetPos)
        return true
    elseif mode == "Teleport" then
        CancelActiveTween()
        hrp.AssemblyLinearVelocity = Vector3.zero
        char:PivotTo(CFrame.new(targetPos))
        return true
    else
        -- Tween mode
        CancelActiveTween()
        local speed = math.clamp(Config.Farm.TweenSpeed, 15, 200)
        local duration = math.clamp(dist / speed, 0.05, 8.0)
        hrp.AssemblyLinearVelocity = Vector3.zero
        local tween = TweenService:Create(
            hrp,
            TweenInfo.new(duration, Enum.EasingStyle.Linear, Enum.EasingDirection.Out),
            { CFrame = CFrame.new(targetPos) }
        )
        State.ActiveTween = tween
        tween:Play()
        return true
    end
end

--==============================================================================
-- 6. FIELD COMBAT / TOKEN / PATROL LOGIC
--==============================================================================
local function FindNearestThreat(fieldPart, hrpPos)
    local folder = Workspace:FindFirstChild(GameSchema.WorkspaceFolders.Monsters)
    if not folder then
        return nil, math.huge
    end
    local closestPos = nil
    local closestDist = math.huge
    local scanned = 0

    for _, mob in ipairs(folder:GetChildren()) do
        scanned += 1
        if scanned > GameSchema.Limits.MaxMonsterScan then
            break
        end
        local mobPos = nil
        if mob:IsA("Model") then
            local root = mob.PrimaryPart or mob:FindFirstChild("HumanoidRootPart") or mob:FindFirstChildWhichIsA("BasePart")
            if root then
                mobPos = root.Position
            end
        elseif mob:IsA("BasePart") then
            mobPos = mob.Position
        end

        if mobPos and IsValidVector3(mobPos) and IsInsidePartXZ(fieldPart, mobPos, 15) then
            local d = (hrpPos - mobPos).Magnitude
            if d < closestDist then
                closestDist = d
                closestPos = mobPos
            end
        end
    end

    return closestPos, closestDist
end

local function ComputeSafeEscapePoint(fieldPart, hrpPos, threatPos)
    local away = Vector3.new(hrpPos.X - threatPos.X, 0, hrpPos.Z - threatPos.Z)
    if away.Magnitude < 0.01 then
        away = Vector3.new(1, 0, 0)
    else
        away = away.Unit
    end
    local desiredWorld = hrpPos + away * (Config.Farm.MonsterAvoidRadius + 8)
    local localPt = fieldPart.CFrame:PointToObjectSpace(desiredWorld)
    local limX = math.max((fieldPart.Size.X * 0.5) - 4, 2)
    local limZ = math.max((fieldPart.Size.Z * 0.5) - 4, 2)
    local clampedLocal = Vector3.new(
        math.clamp(localPt.X, -limX, limX),
        (fieldPart.Size.Y * 0.5) + 3.2,
        math.clamp(localPt.Z, -limZ, limZ)
    )
    return fieldPart.CFrame:PointToWorldSpace(clampedLocal)
end

local function FindBestTokenInField(fieldPart, hrpPos)
    local folder = Workspace:FindFirstChild(GameSchema.WorkspaceFolders.Collectibles)
    if not folder then
        return nil
    end

    local bestPos = nil
    local bestDist = Config.Farm.TokenSearchRadius
    local scanned = 0
    local surfaceY = GetFieldSurfaceY(fieldPart)

    for _, item in ipairs(folder:GetChildren()) do
        scanned += 1
        if scanned > GameSchema.Limits.MaxCollectibleScan then
            break
        end
        if item:IsA("BasePart")
            and item.Transparency < GameSchema.Limits.ExpiredTransparency
            and IsValidVector3(item.Position)
            and math.abs(item.Position.Y - fieldPart.Position.Y) < 25
            and IsInsidePartXZ(fieldPart, item.Position, 3)
        then
            local d = (hrpPos - item.Position).Magnitude
            if d < bestDist then
                bestDist = d
                bestPos = Vector3.new(item.Position.X, surfaceY, item.Position.Z)
            end
        end
    end

    return bestPos
end

local function GetNextPatrolPoint(fieldPart)
    local halfX = math.max((fieldPart.Size.X * 0.3), 4)
    local halfZ = math.max((fieldPart.Size.Z * 0.3), 4)
    local yOff  = (fieldPart.Size.Y * 0.5) + 3.2
    local offsets = {
        Vector3.new(-halfX, yOff, -halfZ),
        Vector3.new( halfX, yOff, -halfZ),
        Vector3.new( halfX, yOff,  halfZ),
        Vector3.new(-halfX, yOff,  halfZ),
    }
    local pt = offsets[State.PatrolIndex] or offsets[1]
    if os.clock() - State.LastPatrolTick > 2.2 then
        State.PatrolIndex = (State.PatrolIndex % #offsets) + 1
        State.LastPatrolTick = os.clock()
    end
    return fieldPart.CFrame:PointToWorldSpace(pt)
end

--==============================================================================
-- 7. BACKGROUND LOOPS
--==============================================================================
-- 7.1 Main AutoFarm + AutoConvert Loop
task.spawn(function()
    while not State.Unloaded do
        task.wait(0.15)
        if State.Unloaded then break end

        -- Live HUD stats update
        local pollen, cap = Resolver.GetPollenStats()
        if State.StatsLabel and State.StatsLabel.Parent then
            if pollen and cap then
                local pct = cap > 0 and math.floor((pollen / cap) * 100) or 0
                State.StatsLabel.Text = string.format("Pollen: %d / %d (%d%%)", math.floor(pollen), math.floor(cap), pct)
            else
                State.StatsLabel.Text = "Pollen: CoreStats unavailable (run Dump)"
            end
        end

        if not Config.Farm.AutoFarm then
            if State.Converting then
                State.Converting = false
            end
            if State.StatusText ~= "Idle" and not string.find(State.StatusText, "Dump") then
                SetStatus("Idle")
            end
            continue
        end

        local char, hrp = Resolver.GetCharacterParts()
        if not char then
            CancelActiveTween()
            SetStatus("Waiting for character...")
            task.wait(0.5)
            continue
        end

        -- Conversion state check
        if Config.Farm.AutoConvert and pollen and cap and cap > 0 then
            if State.Converting then
                if pollen <= Config.Farm.ConvertStopThreshold then
                    State.Converting = false
                    SetStatus("Converted, returning to field")
                else
                    if pollen < State.LastPollenSeen then
                        State.LastPollenSeen = pollen
                        State.LastPollenDrop = os.clock()
                    end
                    local hive, hivePos = Resolver.GetOwnedHive()
                    if not hive or not hivePos then
                        SetStatus("No claimed hive found — claim a hive first")
                        task.wait(0.5)
                        continue
                    end
                    local distToHive = (hrp.Position - hivePos).Magnitude
                    if distToHive > 9 then
                        SetStatus("Moving to hive (" .. hive.Name .. ")")
                        MoveToPosition(hivePos + Vector3.new(0, 3, 0))
                    else
                        CancelActiveTween()
                        SetStatus("Converting pollen at " .. hive.Name)
                        local now = os.clock()
                        -- Only trigger ToggleHoneyMaking if not already draining pollen
                        if (now - State.LastConvertToggle) > 4.0 and (now - State.LastPollenDrop) > 3.0 then
                            State.LastConvertToggle = now
                            Resolver.FireRemote("PlayerHiveCommand", GameSchema.Arguments.ToggleHoneyMaking)
                        end
                    end
                    continue
                end
            else
                local threshold = cap * (Config.Farm.ConvertAtPercent / 100)
                if pollen >= threshold then
                    State.Converting = true
                    State.LastConvertToggle = 0
                    State.LastPollenSeen = pollen
                    State.LastPollenDrop = os.clock()
                    State.SprinklerPlacedField = ""
                    SetStatus("Bag full -> heading to hive")
                    continue
                end
            end
        end

        -- Field farming
        local fieldPart = Resolver.GetFieldPart(Config.Farm.SelectedField)
        if not fieldPart then
            SetStatus("Select a valid field (FlowerZones)")
            task.wait(0.4)
            continue
        end

        if not IsInsidePartXZ(fieldPart, hrp.Position, 6) then
            State.SprinklerPlacedField = ""
            SetStatus("Traveling to " .. fieldPart.Name)
            MoveToPosition(Vector3.new(fieldPart.Position.X, GetFieldSurfaceY(fieldPart), fieldPart.Position.Z))
            continue
        end

        -- Inside field: optional sprinkler
        if Config.Farm.AutoSprinkler and State.SprinklerPlacedField ~= fieldPart.Name then
            Resolver.FireRemote("PlayerActivesCommand", GameSchema.Arguments.SprinklerPayload)
            State.SprinklerPlacedField = fieldPart.Name
        end

        -- Inside field: monster avoidance
        if Config.Farm.AvoidMonsters then
            local threatPos, threatDist = FindNearestThreat(fieldPart, hrp.Position)
            if threatPos and threatDist < Config.Farm.MonsterAvoidRadius then
                SetStatus("Avoiding mob in " .. fieldPart.Name)
                MoveToPosition(ComputeSafeEscapePoint(fieldPart, hrp.Position, threatPos))
                continue
            end
        end

        -- Inside field: token collection or patrol
        if Config.Farm.CollectTokens then
            local tokenPos = FindBestTokenInField(fieldPart, hrp.Position)
            if tokenPos then
                SetStatus("Collecting tokens (" .. fieldPart.Name .. ")")
                MoveToPosition(tokenPos)
                continue
            end
        end

        SetStatus("Farming " .. fieldPart.Name)
        MoveToPosition(GetNextPatrolPoint(fieldPart))
    end
end)

-- 7.2 Auto Dig Loop
task.spawn(function()
    while not State.Unloaded do
        task.wait(0.2)
        if State.Unloaded then break end
        if (Config.Farm.AutoDig or Config.Farm.AutoFarm) and not State.Converting then
            local char = LocalPlayer and LocalPlayer.Character
            if char then
                local ok = Resolver.FireRemote("ToolCollect")
                if not ok then
                    local tool = char:FindFirstChildOfClass("Tool")
                    if tool then
                        pcall(tool.Activate, tool)
                    end
                end
            end
        end
    end
end)

-- 7.3 Auto Dispensers Loop
task.spawn(function()
    while not State.Unloaded do
        task.wait(2.0)
        if State.Unloaded then break end
        if Config.Misc.AutoDispensers then
            local now = os.clock()
            if (now - State.LastDispenserTick) >= Config.Misc.DispenserIntervalSec then
                State.LastDispenserTick = now
                for _, dispName in ipairs(GameSchema.Arguments.Dispensers) do
                    if State.Unloaded or not Config.Misc.AutoDispensers then
                        break
                    end
                    Resolver.FireRemote("ToyEvent", dispName)
                    task.wait(0.25)
                end
            end
        end
    end
end)

-- 7.4 Character Stats & Noclip Handler
local function RestoreNoclip()
    for part, origCollide in pairs(State.SavedCanCollide) do
        if part and part.Parent and part:IsA("BasePart") then
            pcall(function()
                part.CanCollide = origCollide
            end)
        end
    end
    table.clear(State.SavedCanCollide)
end

TrackConnection(RunService.Stepped:Connect(function()
    if State.Unloaded then return end
    local char, _, hum = Resolver.GetCharacterParts()
    if not char then return end

    if Config.Player.OverrideSpeed then
        if State.SavedWalkSpeed == nil then
            State.SavedWalkSpeed = hum.WalkSpeed
        end
        hum.WalkSpeed = Config.Player.WalkSpeed
    elseif State.SavedWalkSpeed ~= nil then
        hum.WalkSpeed = State.SavedWalkSpeed
        State.SavedWalkSpeed = nil
    end

    if Config.Player.OverrideJump then
        if State.SavedJumpPower == nil then
            State.SavedJumpPower = hum.JumpPower
        end
        hum.UseJumpPower = true
        hum.JumpPower = Config.Player.JumpPower
    elseif State.SavedJumpPower ~= nil then
        hum.JumpPower = State.SavedJumpPower
        State.SavedJumpPower = nil
    end

    if Config.Player.Noclip or (Config.Farm.AutoFarm and Config.Farm.MoveMode == "Tween" and State.ActiveTween ~= nil) then
        for _, desc in ipairs(char:GetDescendants()) do
            if desc:IsA("BasePart") then
                if State.SavedCanCollide[desc] == nil then
                    State.SavedCanCollide[desc] = desc.CanCollide
                end
                desc.CanCollide = false
            end
        end
    elseif next(State.SavedCanCollide) ~= nil then
        RestoreNoclip()
    end
end))

-- 7.5 Anti-AFK
if LocalPlayer then
    TrackConnection(LocalPlayer.Idled:Connect(function()
        if State.Unloaded or not Config.Player.AntiAFK then return end
        pcall(function()
            VirtualUser:CaptureController()
            VirtualUser:ClickButton2(Vector2.new(0, 0))
        end)
    end))
end

--==============================================================================
-- 8. SELF-CONTAINED GUI (NO EXTERNAL LIBRARIES)
--==============================================================================
local function GetSafeGuiParent()
    if typeof(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and typeof(hui) == "Instance" then
            return hui
        end
    end
    local okCore = pcall(function()
        return CoreGui.Name
    end)
    if okCore then
        return CoreGui
    end
    return LocalPlayer:WaitForChild("PlayerGui")
end

local Theme = {
    Bg         = Color3.fromRGB(20, 22, 28),
    Panel      = Color3.fromRGB(28, 31, 40),
    Control    = Color3.fromRGB(38, 42, 54),
    Accent     = Color3.fromRGB(235, 178, 46),
    AccentDark = Color3.fromRGB(160, 118, 26),
    Text       = Color3.fromRGB(235, 238, 245),
    Muted      = Color3.fromRGB(150, 158, 175),
    Border     = Color3.fromRGB(54, 60, 76),
    Danger     = Color3.fromRGB(200, 68, 68),
}

local function AddCorner(inst, radius)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, radius or 6)
    c.Parent = inst
    return c
end

local function AddStroke(inst, color, thickness)
    local s = Instance.new("UIStroke")
    s.Color = color or Theme.Border
    s.Thickness = thickness or 1
    s.Parent = inst
    return s
end

local function BuildUI()
    local gui = Instance.new("ScreenGui")
    gui.Name = "AtlasBSS_Rewrite_UI"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.Parent = GetSafeGuiParent()
    State.GuiRoot = gui

    local main = Instance.new("Frame")
    main.Name = "MainWindow"
    main.Size = UDim2.fromOffset(490, 390)
    main.Position = UDim2.new(0.5, -245, 0.5, -195)
    main.BackgroundColor3 = Theme.Bg
    main.BorderSizePixel = 0
    main.Active = true
    main.Parent = gui
    AddCorner(main, 8)
    AddStroke(main, Theme.Border, 1)

    -- Header / Drag bar
    local header = Instance.new("Frame")
    header.Size = UDim2.new(1, 0, 0, 38)
    header.BackgroundColor3 = Theme.Panel
    header.BorderSizePixel = 0
    header.Parent = main
    AddCorner(header, 8)

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, -110, 1, 0)
    title.Position = UDim2.fromOffset(12, 0)
    title.BackgroundTransparency = 1
    title.Text = "ATLAS BSS // REWRITE"
    title.TextColor3 = Theme.Accent
    title.Font = Enum.Font.GothamBold
    title.TextSize = 14
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = header

    local closeBtn = Instance.new("TextButton")
    closeBtn.Size = UDim2.fromOffset(64, 24)
    closeBtn.Position = UDim2.new(1, -72, 0.5, -12)
    closeBtn.BackgroundColor3 = Theme.Danger
    closeBtn.Text = "Unload"
    closeBtn.TextColor3 = Color3.new(1, 1, 1)
    closeBtn.Font = Enum.Font.GothamBold
    closeBtn.TextSize = 11
    closeBtn.Parent = header
    AddCorner(closeBtn, 5)

    -- Dragging logic
    local dragging = false
    local dragStart, startPos
    TrackConnection(header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = main.Position
        end
    end))
    TrackConnection(UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            main.Position = UDim2.new(
                startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y
            )
        end
    end))
    TrackConnection(UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end))

    -- Status bar (bottom)
    local footer = Instance.new("Frame")
    footer.Size = UDim2.new(1, 0, 0, 34)
    footer.Position = UDim2.new(0, 0, 1, -34)
    footer.BackgroundColor3 = Theme.Panel
    footer.BorderSizePixel = 0
    footer.Parent = main
    AddCorner(footer, 8)

    local statusLbl = Instance.new("TextLabel")
    statusLbl.Size = UDim2.new(0.55, -10, 1, 0)
    statusLbl.Position = UDim2.fromOffset(10, 0)
    statusLbl.BackgroundTransparency = 1
    statusLbl.Text = "Status: Idle"
    statusLbl.TextColor3 = Theme.Muted
    statusLbl.Font = Enum.Font.Gotham
    statusLbl.TextSize = 11
    statusLbl.TextXAlignment = Enum.TextXAlignment.Left
    statusLbl.TextTruncate = Enum.TextTruncate.AtEnd
    statusLbl.Parent = footer
    State.StatusLabel = statusLbl

    local statsLbl = Instance.new("TextLabel")
    statsLbl.Size = UDim2.new(0.45, -10, 1, 0)
    statsLbl.Position = UDim2.new(0.55, 0, 0, 0)
    statsLbl.BackgroundTransparency = 1
    statsLbl.Text = "Pollen: --"
    statsLbl.TextColor3 = Theme.Accent
    statsLbl.Font = Enum.Font.GothamMedium
    statsLbl.TextSize = 11
    statsLbl.TextXAlignment = Enum.TextXAlignment.Right
    statsLbl.TextTruncate = Enum.TextTruncate.AtEnd
    statsLbl.Parent = footer
    State.StatsLabel = statsLbl

    -- Sidebar Tabs
    local sidebar = Instance.new("Frame")
    sidebar.Size = UDim2.new(0, 110, 1, -80)
    sidebar.Position = UDim2.fromOffset(8, 44)
    sidebar.BackgroundColor3 = Theme.Panel
    sidebar.BorderSizePixel = 0
    sidebar.Parent = main
    AddCorner(sidebar, 6)

    local sideLayout = Instance.new("UIListLayout")
    sideLayout.Padding = UDim.new(0, 6)
    sideLayout.Parent = sidebar

    local sidePad = Instance.new("UIPadding")
    sidePad.PaddingTop = UDim.new(0, 8)
    sidePad.PaddingLeft = UDim.new(0, 6)
    sidePad.PaddingRight = UDim.new(0, 6)
    sidePad.Parent = sidebar

    -- Content Container
    local contentWrap = Instance.new("Frame")
    contentWrap.Size = UDim2.new(1, -134, 1, -80)
    contentWrap.Position = UDim2.fromOffset(126, 44)
    contentWrap.BackgroundColor3 = Theme.Panel
    contentWrap.BorderSizePixel = 0
    contentWrap.Parent = main
    AddCorner(contentWrap, 6)

    local pages = {}
    local tabButtons = {}

    local function SelectTab(name)
        for tabName, page in pairs(pages) do
            page.Visible = (tabName == name)
        end
        for tabName, btn in pairs(tabButtons) do
            btn.BackgroundColor3 = (tabName == name) and Theme.Accent or Theme.Control
            btn.TextColor3 = (tabName == name) and Color3.fromRGB(18, 18, 22) or Theme.Text
        end
    end

    local function CreateTab(name)
        local btn = Instance.new("TextButton")
        btn.Size = UDim2.new(1, 0, 0, 30)
        btn.BackgroundColor3 = Theme.Control
        btn.Text = name
        btn.TextColor3 = Theme.Text
        btn.Font = Enum.Font.GothamSemibold
        btn.TextSize = 12
        btn.Parent = sidebar
        AddCorner(btn, 5)

        local page = Instance.new("ScrollingFrame")
        page.Name = name .. "_Page"
        page.Size = UDim2.new(1, 0, 1, 0)
        page.BackgroundTransparency = 1
        page.BorderSizePixel = 0
        page.ScrollBarThickness = 4
        page.ScrollBarImageColor3 = Theme.Accent
        page.CanvasSize = UDim2.new(0, 0, 0, 0)
        page.AutomaticCanvasSize = Enum.AutomaticSize.Y
        page.Visible = false
        page.Parent = contentWrap

        local list = Instance.new("UIListLayout")
        list.Padding = UDim.new(0, 8)
        list.SortOrder = Enum.SortOrder.LayoutOrder
        list.Parent = page

        local pad = Instance.new("UIPadding")
        pad.PaddingTop = UDim.new(0, 10)
        pad.PaddingBottom = UDim.new(0, 10)
        pad.PaddingLeft = UDim.new(0, 10)
        pad.PaddingRight = UDim.new(0, 12)
        pad.Parent = page

        pages[name] = page
        tabButtons[name] = btn

        TrackConnection(btn.MouseButton1Click:Connect(function()
            SelectTab(name)
        end))

        return page
    end

    -- Control Builders
    local function CreateToggle(parent, label, initial, callback)
        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, 0, 0, 32)
        row.BackgroundColor3 = Theme.Control
        row.BorderSizePixel = 0
        row.Parent = parent
        AddCorner(row, 6)

        local lbl = Instance.new("TextLabel")
        lbl.Size = UDim2.new(1, -56, 1, 0)
        lbl.Position = UDim2.fromOffset(10, 0)
        lbl.BackgroundTransparency = 1
        lbl.Text = label
        lbl.TextColor3 = Theme.Text
        lbl.Font = Enum.Font.Gotham
        lbl.TextSize = 12
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.Parent = row

        local pill = Instance.new("TextButton")
        pill.Size = UDim2.fromOffset(40, 20)
        pill.Position = UDim2.new(1, -48, 0.5, -10)
        pill.Text = ""
        pill.Parent = row
        AddCorner(pill, 10)

        local knob = Instance.new("Frame")
        knob.Size = UDim2.fromOffset(16, 16)
        knob.BackgroundColor3 = Color3.new(1, 1, 1)
        knob.Parent = pill
        AddCorner(knob, 8)

        local val = initial == true
        local function Render()
            pill.BackgroundColor3 = val and Theme.Accent or Color3.fromRGB(70, 76, 92)
            knob.Position = val and UDim2.fromOffset(22, 2) or UDim2.fromOffset(2, 2)
        end
        Render()

        TrackConnection(pill.MouseButton1Click:Connect(function()
            val = not val
            Render()
            if callback then callback(val) end
        end))
    end

    local function CreateSlider(parent, label, minVal, maxVal, initial, callback)
        local box = Instance.new("Frame")
        box.Size = UDim2.new(1, 0, 0, 48)
        box.BackgroundColor3 = Theme.Control
        box.BorderSizePixel = 0
        box.Parent = parent
        AddCorner(box, 6)

        local lbl = Instance.new("TextLabel")
        lbl.Size = UDim2.new(1, -20, 0, 20)
        lbl.Position = UDim2.fromOffset(10, 4)
        lbl.BackgroundTransparency = 1
        lbl.Text = string.format("%s: %d", label, initial)
        lbl.TextColor3 = Theme.Text
        lbl.Font = Enum.Font.Gotham
        lbl.TextSize = 12
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.Parent = box

        local bar = Instance.new("Frame")
        bar.Size = UDim2.new(1, -20, 0, 8)
        bar.Position = UDim2.fromOffset(10, 30)
        bar.BackgroundColor3 = Theme.Bg
        bar.BorderSizePixel = 0
        bar.Parent = box
        AddCorner(bar, 4)

        local fill = Instance.new("Frame")
        fill.Size = UDim2.fromScale(math.clamp((initial - minVal) / math.max(maxVal - minVal, 1), 0, 1), 1)
        fill.BackgroundColor3 = Theme.Accent
        fill.BorderSizePixel = 0
        fill.Parent = bar
        AddCorner(fill, 4)

        local sliding = false
        local function UpdateFromX(x)
            local alpha = math.clamp((x - bar.AbsolutePosition.X) / math.max(bar.AbsoluteSize.X, 1), 0, 1)
            local value = math.floor(minVal + (maxVal - minVal) * alpha + 0.5)
            fill.Size = UDim2.fromScale(alpha, 1)
            lbl.Text = string.format("%s: %d", label, value)
            if callback then callback(value) end
        end

        TrackConnection(bar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                sliding = true
                UpdateFromX(input.Position.X)
            end
        end))
        TrackConnection(UserInputService.InputChanged:Connect(function(input)
            if sliding and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                UpdateFromX(input.Position.X)
            end
        end))
        TrackConnection(UserInputService.InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                sliding = false
            end
        end))
    end

    local function CreateButton(parent, label, callback)
        local btn = Instance.new("TextButton")
        btn.Size = UDim2.new(1, 0, 0, 32)
        btn.BackgroundColor3 = Theme.AccentDark
        btn.Text = label
        btn.TextColor3 = Color3.new(1, 1, 1)
        btn.Font = Enum.Font.GothamSemibold
        btn.TextSize = 12
        btn.Parent = parent
        AddCorner(btn, 6)

        TrackConnection(btn.MouseButton1Click:Connect(function()
            if callback then callback() end
        end))
        return btn
    end

    local function CreateDropdown(parent, label, options, initial, callback)
        local wrap = Instance.new("Frame")
        wrap.Size = UDim2.new(1, 0, 0, 32)
        wrap.BackgroundColor3 = Theme.Control
        wrap.BorderSizePixel = 0
        wrap.ClipsDescendants = true
        wrap.Parent = parent
        AddCorner(wrap, 6)

        local selected = initial or (options[1] or "None")
        local expanded = false

        local topBtn = Instance.new("TextButton")
        topBtn.Size = UDim2.new(1, 0, 0, 32)
        topBtn.BackgroundTransparency = 1
        topBtn.Text = string.format("  %s: %s  [v]", label, selected)
        topBtn.TextColor3 = Theme.Text
        topBtn.Font = Enum.Font.Gotham
        topBtn.TextSize = 12
        topBtn.TextXAlignment = Enum.TextXAlignment.Left
        topBtn.Parent = wrap

        local listFrame = Instance.new("ScrollingFrame")
        listFrame.Size = UDim2.new(1, -8, 0, 120)
        listFrame.Position = UDim2.fromOffset(4, 34)
        listFrame.BackgroundColor3 = Theme.Bg
        listFrame.BorderSizePixel = 0
        listFrame.ScrollBarThickness = 4
        listFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
        listFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
        listFrame.Parent = wrap
        AddCorner(listFrame, 5)

        local listLayout = Instance.new("UIListLayout")
        listLayout.Padding = UDim.new(0, 3)
        listLayout.Parent = listFrame

        local function SetExpanded(state)
            expanded = state
            wrap.Size = UDim2.new(1, 0, 0, expanded and 158 or 32)
            topBtn.Text = string.format("  %s: %s  [%s]", label, selected, expanded and "^" or "v")
        end

        local function Populate(newOptions)
            for _, child in ipairs(listFrame:GetChildren()) do
                if child:IsA("TextButton") then
                    child:Destroy()
                end
            end
            for _, opt in ipairs(newOptions) do
                local optBtn = Instance.new("TextButton")
                optBtn.Size = UDim2.new(1, -6, 0, 24)
                optBtn.BackgroundColor3 = Theme.Panel
                optBtn.Text = tostring(opt)
                optBtn.TextColor3 = Theme.Text
                optBtn.Font = Enum.Font.Gotham
                optBtn.TextSize = 11
                optBtn.Parent = listFrame
                AddCorner(optBtn, 4)

                TrackConnection(optBtn.MouseButton1Click:Connect(function()
                    selected = tostring(opt)
                    SetExpanded(false)
                    if callback then callback(selected) end
                end))
            end
        end

        Populate(options)

        TrackConnection(topBtn.MouseButton1Click:Connect(function()
            SetExpanded(not expanded)
        end))

        return {
            Refresh = function(newOptions)
                Populate(newOptions)
                if #newOptions > 0 and (selected == "" or selected == "None") then
                    selected = newOptions[1]
                    topBtn.Text = string.format("  %s: %s  [%s]", label, selected, expanded and "^" or "v")
                    if callback then callback(selected) end
                end
            end,
        }
    end

    --==========================================================================
    -- BUILD TABS
    --==========================================================================
    local farmTab   = CreateTab("Farm")
    local playerTab = CreateTab("Player")
    local miscTab   = CreateTab("Misc")
    local debugTab  = CreateTab("Debug")

    -- Populate fields dynamically
    local fields = Resolver.GetFieldNames()
    if #fields > 0 then
        Config.Farm.SelectedField = fields[1]
    end

    local fieldDrop = CreateDropdown(farmTab, "Field", fields, Config.Farm.SelectedField, function(v)
        Config.Farm.SelectedField = v
        State.SprinklerPlacedField = ""
    end)

    CreateButton(farmTab, "Refresh Field List", function()
        local fresh = Resolver.GetFieldNames()
        fieldDrop.Refresh(fresh)
        SetStatus("Loaded " .. tostring(#fresh) .. " fields")
    end)

    CreateToggle(farmTab, "Auto Farm", Config.Farm.AutoFarm, function(v)
        Config.Farm.AutoFarm = v
        if not v then CancelActiveTween() end
    end)
    CreateToggle(farmTab, "Auto Dig", Config.Farm.AutoDig, function(v)
        Config.Farm.AutoDig = v
    end)
    CreateToggle(farmTab, "Collect Tokens", Config.Farm.CollectTokens, function(v)
        Config.Farm.CollectTokens = v
    end)
    CreateToggle(farmTab, "Auto Convert at Hive", Config.Farm.AutoConvert, function(v)
        Config.Farm.AutoConvert = v
        if not v then State.Converting = false end
    end)
    CreateToggle(farmTab, "Auto Sprinkler", Config.Farm.AutoSprinkler, function(v)
        Config.Farm.AutoSprinkler = v
    end)
    CreateToggle(farmTab, "Avoid Field Mobs", Config.Farm.AvoidMonsters, function(v)
        Config.Farm.AvoidMonsters = v
    end)

    CreateDropdown(farmTab, "Move Mode", { "Tween", "Walk", "Teleport" }, Config.Farm.MoveMode, function(v)
        Config.Farm.MoveMode = v
        CancelActiveTween()
    end)
    CreateSlider(farmTab, "Tween Speed", 20, 150, Config.Farm.TweenSpeed, function(v)
        Config.Farm.TweenSpeed = v
    end)
    CreateSlider(farmTab, "Convert At %", 20, 100, Config.Farm.ConvertAtPercent, function(v)
        Config.Farm.ConvertAtPercent = v
    end)

    -- Player Tab
    CreateToggle(playerTab, "Override WalkSpeed", Config.Player.OverrideSpeed, function(v)
        Config.Player.OverrideSpeed = v
    end)
    CreateSlider(playerTab, "WalkSpeed", 16, 120, Config.Player.WalkSpeed, function(v)
        Config.Player.WalkSpeed = v
    end)
    CreateToggle(playerTab, "Override JumpPower", Config.Player.OverrideJump, function(v)
        Config.Player.OverrideJump = v
    end)
    CreateSlider(playerTab, "JumpPower", 50, 150, Config.Player.JumpPower, function(v)
        Config.Player.JumpPower = v
    end)
    CreateToggle(playerTab, "Noclip", Config.Player.Noclip, function(v)
        Config.Player.Noclip = v
        if not v then RestoreNoclip() end
    end)
    CreateToggle(playerTab, "Anti-AFK", Config.Player.AntiAFK, function(v)
        Config.Player.AntiAFK = v
    end)

    -- Misc Tab
    CreateToggle(miscTab, "Auto Dispensers", Config.Misc.AutoDispensers, function(v)
        Config.Misc.AutoDispensers = v
    end)
    CreateSlider(miscTab, "Dispenser Cycle (s)", 15, 300, Config.Misc.DispenserIntervalSec, function(v)
        Config.Misc.DispenserIntervalSec = v
    end)
    CreateButton(miscTab, "Claim Free Hive", function()
        local ok, msg = Resolver.ClaimAnyFreeHive()
        SetStatus(ok and msg or ("Claim failed: " .. tostring(msg)))
    end)
    CreateButton(miscTab, "Teleport to My Hive", function()
        local _, hivePos = Resolver.GetOwnedHive()
        if hivePos then
            MoveToPosition(hivePos + Vector3.new(0, 3, 0))
            SetStatus("Moving to owned hive")
        else
            SetStatus("No claimed hive found")
        end
    end)

    -- Debug Tab
    CreateButton(debugTab, "Dump BSS Paths & Remotes (F9 / Clipboard)", function()
        Resolver.DumpLivePaths()
    end)
    CreateButton(debugTab, "Test Dig Remote (ToolCollect)", function()
        local ok, err = Resolver.FireRemote("ToolCollect")
        SetStatus(ok and "ToolCollect fired OK" or ("ToolCollect error: " .. tostring(err)))
    end)

    -- Keybind to hide/show UI
    TrackConnection(UserInputService.InputBegan:Connect(function(input, gp)
        if gp or State.Unloaded then return end
        if input.KeyCode == Config.Misc.ToggleKey then
            main.Visible = not main.Visible
        end
    end))

    -- Unload button wired to cleanup
    TrackConnection(closeBtn.MouseButton1Click:Connect(function()
        if typeof(Env.__AtlasBSSCleanup) == "function" then
            Env.__AtlasBSSCleanup()
        end
    end))

    SelectTab("Farm")
end

--==============================================================================
-- 9. CLEANUP & ENTRYPOINT
--==============================================================================
local function Cleanup()
    if State.Unloaded then return end
    State.Unloaded = true
    Config.Farm.AutoFarm = false
    Config.Farm.AutoDig = false
    Config.Misc.AutoDispensers = false

    CancelActiveTween()
    RestoreNoclip()

    local _, _, hum = Resolver.GetCharacterParts()
    if hum then
        if State.SavedWalkSpeed ~= nil then
            hum.WalkSpeed = State.SavedWalkSpeed
            State.SavedWalkSpeed = nil
        end
        if State.SavedJumpPower ~= nil then
            hum.JumpPower = State.SavedJumpPower
            State.SavedJumpPower = nil
        end
    end

    for _, conn in ipairs(State.Connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    table.clear(State.Connections)

    if State.GuiRoot and State.GuiRoot.Parent then
        pcall(function()
            State.GuiRoot:Destroy()
        end)
    end
    State.GuiRoot = nil
    Env.__AtlasBSSCleanup = nil
end

Env.__AtlasBSSCleanup = Cleanup
BuildUI()
SetStatus("Ready (RightCtrl = hide/show)")