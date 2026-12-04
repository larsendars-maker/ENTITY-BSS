--[[
    ENTITY BSS v0.3.4 ATLAS LAYOUT • LOW SPEC
    Standalone client-side helper for Bee Swarm Simulator.

    Implemented in this build:
      * Atlas-style GUI with sidebar / Home / Farming / Combat / Quests / Planters / Toys / RBC / Webhook / Stats / Config / Debug
      * Walking field patrol with field-size-aware route density and token prioritisation
      * Quest UI reader for supported field-pollen objectives and guarded NPC alert interaction
      * Meteor Shower announcement/world-marker monitor (marker paths are client-build dependent)
      * ToyEvent scheduler with Busy checks and conservative per-device retry guards
      * Adaptive Auto Convert at 95% of the detected pollen capacity
      * Defensive mature-planter reader/collector/replant attempt using LocalPlanters data
      * Game diagnostics for folders, remotes, NPC alerts, quest labels, and event markers

    Notes:
      * No CFrame teleporting, flight, or WalkSpeed modification is used.
      * Complex quest objectives are not all automated yet; unsupported tasks are reported.
      * Server-side eligibility and cooldowns remain authoritative.
      * This is an adaptive beta and must be tested in the live Roblox client.
]]

local ENV = (getgenv and getgenv()) or _G
if ENV.__ENTITY_BSS_RUNNING then
    pcall(function()
        if ENV.__ENTITY_BSS_STOP then ENV.__ENTITY_BSS_STOP() end
    end)
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local PathfindingService = game:GetService("PathfindingService")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local CoreGui = game:GetService("CoreGui")
local Lighting = game:GetService("Lighting")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local State = {
    alive = true,
    farmEnabled = false,
    autoFarmRunning = false,
    goalSelection = {
        autoConvert = false,
        quests = false,
        events = false,
        planters = false,
        toys = {},
    },
    toysEnabled = {},
    plantersEnabled = false,
    moving = false,
    movementOwner = nil,
    priorityMoveRequests = 0,
    priorityMoveOwners = {},
    stopMovement = false,
    autoConvertEnabled = false,
    converting = false,
    selectedField = nil,
    status = "Ready",
    lastToyAttempt = {},
    connections = {},
    ui = nil,
    statusLabel = nil,
    fieldLabel = nil,
    fieldInfoLabel = nil,
    statusPageLabel = nil,
    smartEnabled = false,
    questsEnabled = false,
    eventsEnabled = false,
    questTargetField = nil,
    questTargetText = nil,
    meteorUntil = 0,
    meteorField = nil,
    lastMeteorText = nil,
    lastNpcAccept = {},
    questLoopRunning = false,
    meteorLoopRunning = false,
    farmLoopRunning = false,
    planterLoopRunning = false,
    currentTask = "Idle",
    diagnosticLabel = nil,
    toggleControllers = {},
    lowSpecMode = true,
    farmPathfinding = false,
    hideEffectsEnabled = false,
    hideTokensEnabled = false,
    visualOriginals = {},
    tokenOriginals = {},
    visualRootConnections = {},
    visualHookRoots = {},
    lightingVisualHookInstalled = false,
    tokenVisibilityHookFolder = nil,
    tokenCache = {},
    tokenCacheReady = false,
    tokenFolder = nil,
    tokenCursor = 1,
    tokenRemovalTimes = {},
    lastTokenSearch = 0,
    cachedNearestToken = nil,
    routeCache = {},
    webhookUrl = "",
    lastWebhookAt = 0,
    statsHistory = {},
    statsLabel = nil,
    statsBars = {},
    statsLastPollen = nil,
    statsLastHoney = nil,
    statsLastUpdate = 0,
}

local PERFORMANCE = {
    LOW = {
        tokenSearchInterval = 0.75,
        tokenChecksPerPass = 180,
        movementPoll = 0.28,
        clickInterval = 0.35,
        meteorInterval = 10,
        diagnosticsLimit = 1800,
        statsInterval = 10,
        visualBatchSize = 160,
    },
    NORMAL = {
        tokenSearchInterval = 0.3,
        tokenChecksPerPass = 450,
        movementPoll = 0.16,
        clickInterval = 0.22,
        meteorInterval = 5,
        diagnosticsLimit = 4000,
        statsInterval = 5,
        visualBatchSize = 260,
    },
}

local function activePerformance()
    return State.lowSpecMode and PERFORMANCE.LOW or PERFORMANCE.NORMAL
end

local function notify(text)
    State.status = tostring(text)
    if State.statusLabel then
        State.statusLabel.Text = "●  " .. string.upper(State.status)
    end
    if State.statusPageLabel then
        State.statusPageLabel.Text = "Current status: " .. State.status .. "\nTask: " .. tostring(State.currentTask)
    end
    if State.statusDot then
        State.statusDot.BackgroundColor3 = State.autoFarmRunning and Color3.fromRGB(72, 179, 132) or Color3.fromRGB(244, 185, 66)
    end
    if State.headerStatusLabel then
        State.headerStatusLabel.Text = State.autoFarmRunning and "ACTIVE" or "READY"
        State.headerStatusLabel.TextColor3 = State.autoFarmRunning and Color3.fromRGB(72, 179, 132) or Color3.fromRGB(151, 166, 188)
    end
    if State.masterStatusLabel then
        State.masterStatusLabel.Text = State.autoFarmRunning and "RUNNING" or "STOPPED"
        State.masterStatusLabel.TextColor3 = State.autoFarmRunning and Color3.fromRGB(72, 179, 132) or Color3.fromRGB(151, 166, 188)
    end
    if State.masterButton then
        State.masterButton.Text = State.autoFarmRunning and "AUTO FARM IS RUNNING" or "START AUTO FARM"
        State.masterButton.BackgroundColor3 = State.autoFarmRunning and Color3.fromRGB(55, 145, 112) or Color3.fromRGB(244, 185, 66)
        State.masterButton.TextColor3 = State.autoFarmRunning and Color3.fromRGB(245, 248, 252) or Color3.fromRGB(20, 27, 38)
    end
    if State.statusLabel then
        State.statusLabel.TextColor3 = (State.farmEnabled or State.plantersEnabled) and Color3.fromRGB(72, 179, 132) or Color3.fromRGB(151, 166, 188)
    end
end

local function syncPriorityMovement()
    local count = 0
    for _, amount in pairs(State.priorityMoveOwners) do count = count + amount end
    State.priorityMoveRequests = count
    State._toyWalking = count > 0
end

local function requestPriorityMovement(owner)
    owner = tostring(owner or "Other")
    State.priorityMoveOwners[owner] = (State.priorityMoveOwners[owner] or 0) + 1
    syncPriorityMovement()
end

local function releasePriorityMovement(owner)
    owner = tostring(owner or "Other")
    local amount = State.priorityMoveOwners[owner] or 0
    if amount <= 1 then
        State.priorityMoveOwners[owner] = nil
    else
        State.priorityMoveOwners[owner] = amount - 1
    end
    syncPriorityMovement()
end

local function safeConnect(signal, callback)
    local ok, connection = pcall(function()
        return signal:Connect(callback)
    end)
    if ok and connection then
        table.insert(State.connections, connection)
        return connection
    end
    return nil
end

local EFFECT_CLASSES = {
    ParticleEmitter = true,
    Trail = true,
    Beam = true,
    Smoke = true,
    Fire = true,
    Sparkles = true,
}

local function saveAndDisableEnabled(object, store)
    if not object then return end
    local ok, current = pcall(function() return object.Enabled end)
    if not ok or type(current) ~= "boolean" then return end
    if store[object] == nil then store[object] = current end
    pcall(function() object.Enabled = false end)
end

local function disableEffectObject(object)
    if not State.hideEffectsEnabled or not object then return end
    if EFFECT_CLASSES[object.ClassName] then
        saveAndDisableEnabled(object, State.visualOriginals)
    elseif object:IsA("PostEffect") then
        saveAndDisableEnabled(object, State.visualOriginals)
    end
end

local function enableLowGraphics(enabled)
    State.hideEffectsEnabled = enabled == true
    if not State.hideEffectsEnabled then
        for object, wasEnabled in pairs(State.visualOriginals) do
            if object and object.Parent then pcall(function() object.Enabled = wasEnabled end) end
        end
        table.clear(State.visualOriginals)
        notify("Visual effects restored")
        return
    end

    task.spawn(function()
        local roots = {}
        for _, name in ipairs({"Particles", "Happenings", "Effects"}) do
            local root = Workspace:FindFirstChild(name)
            if root then table.insert(roots, root) end
        end
        for _, root in ipairs(roots) do
            disableEffectObject(root)
            local descendants = root:GetDescendants()
            local batch = activePerformance().visualBatchSize
            for index, object in ipairs(descendants) do
                if not State.hideEffectsEnabled or not State.alive then break end
                disableEffectObject(object)
                if index % batch == 0 then task.wait() end
            end
            if not State.visualHookRoots[root] then
                safeConnect(root.DescendantAdded, disableEffectObject)
                State.visualHookRoots[root] = true
            end
        end
        for _, object in ipairs(Lighting:GetChildren()) do disableEffectObject(object) end
        if not State.lightingVisualHookInstalled then
            safeConnect(Lighting.DescendantAdded, disableEffectObject)
            State.lightingVisualHookInstalled = true
        end
        notify("Low graphics: local effects disabled")
    end)
end

local function setTokenVisual(token, hidden)
    if not token then return end
    local function process(object)
        if object:IsA("BasePart") then
            if State.tokenOriginals[object] == nil then
                local ok, value = pcall(function() return object.LocalTransparencyModifier end)
                if ok then State.tokenOriginals[object] = value end
            end
            pcall(function() object.LocalTransparencyModifier = hidden and 1 or (State.tokenOriginals[object] or 0) end)
        elseif object:IsA("BillboardGui") or object:IsA("ParticleEmitter") then
            saveAndDisableEnabled(object, State.tokenOriginals)
        end
    end
    process(token)
    for _, object in ipairs(token:GetDescendants()) do process(object) end
end

local function setTokensHidden(hidden)
    State.hideTokensEnabled = hidden == true
    local folder = Workspace:FindFirstChild("Collectibles")
    if not folder then
        notify("Collectibles folder not found")
        return
    end
    task.spawn(function()
        if State.hideTokensEnabled then
            local children = folder:GetChildren()
            for index, token in ipairs(children) do
                if not State.hideTokensEnabled or not State.alive then break end
                setTokenVisual(token, true)
                if index % activePerformance().visualBatchSize == 0 then task.wait() end
            end
            if State.tokenVisibilityHookFolder ~= folder then
                safeConnect(folder.ChildAdded, function(token)
                    if State.tokenVisibilityHookFolder ~= folder then return end
                    if State.hideTokensEnabled then task.defer(function() setTokenVisual(token, true) end) end
                end)
                State.tokenVisibilityHookFolder = folder
            end
            notify("Token visuals hidden locally; collection remains enabled")
        else
            for object, originalValue in pairs(State.tokenOriginals) do
                if object and object.Parent then
                    pcall(function()
                        if object:IsA("BasePart") then
                            object.LocalTransparencyModifier = originalValue
                        else
                            object.Enabled = originalValue
                        end
                    end)
                end
            end
            table.clear(State.tokenOriginals)
            notify("Token visuals restored")
        end
    end)
end

local function sendWebhook(title, description)
    local url = tostring(State.webhookUrl or "")
    if url == "" then return false, "Webhook URL is empty" end
    if not string.match(url, "^https://discord%.com/api/webhooks/")
        and not string.match(url, "^https://discordapp%.com/api/webhooks/") then
        return false, "Only Discord webhook URLs are accepted"
    end
    if os.clock() - (State.lastWebhookAt or 0) < 8 then
        return false, "Webhook rate limited locally"
    end

    local httpRequest = request or http_request or (syn and syn.request)
    if type(httpRequest) ~= "function" then
        return false, "Executor HTTP request function unavailable"
    end

    local payload = {
        embeds = {{
            title = tostring(title or "ENTITY BSS"),
            description = tostring(description or ""),
            color = 16044632,
            footer = { text = "ENTITY BSS • low-load telemetry" },
        }}
    }
    local okEncode, body = pcall(function() return HttpService:JSONEncode(payload) end)
    if not okEncode then return false, "Could not encode webhook payload" end

    local okRequest, response = pcall(httpRequest, {
        Url = url,
        Method = "POST",
        Headers = { ["Content-Type"] = "application/json" },
        Body = body,
    })
    if not okRequest then return false, tostring(response) end
    local statusCode = type(response) == "table" and tonumber(response.StatusCode or response.Status) or nil
    if statusCode and (statusCode < 200 or statusCode >= 300) then
        return false, "Discord HTTP status " .. tostring(statusCode)
    end
    State.lastWebhookAt = os.clock()
    return true, "Webhook sent"
end

local function refreshTokenCache(force)
    local folder = Workspace:FindFirstChild("Collectibles")
    if not folder then
        State.tokenCacheReady = false
        State.tokenFolder = nil
        table.clear(State.tokenCache)
        return
    end
    local folderChanged = State.tokenFolder ~= folder
    if State.tokenCacheReady and not folderChanged and not force then return end

    table.clear(State.tokenCache)
    State.tokenFolder = folder
    for _, token in ipairs(folder:GetChildren()) do
        if token:IsA("BasePart") then table.insert(State.tokenCache, token) end
    end
    if not State.tokenCacheReady or folderChanged then
        safeConnect(folder.ChildAdded, function(token)
            if State.tokenFolder ~= folder then return end
            if token:IsA("BasePart") then table.insert(State.tokenCache, token) end
        end)
        safeConnect(folder.ChildRemoved, function(token)
            if State.tokenFolder ~= folder then return end
            for index = #State.tokenCache, 1, -1 do
                if State.tokenCache[index] == token then
                    table.remove(State.tokenCache, index)
                    break
                end
            end
            local now = os.clock()
            table.insert(State.tokenRemovalTimes, now)
        end)
    end
    State.tokenCacheReady = true
end

local function getCharacter()
    local character = LocalPlayer.Character
    if not character then return nil, nil, nil end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    local root = character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root then return character, nil, nil end
    return character, humanoid, root
end

local function getRemote(folderName, remoteName)
    local folder = ReplicatedStorage:FindFirstChild(folderName)
    if not folder then return nil end
    return folder:FindFirstChild(remoteName)
end

local function valueOf(container, name)
    if not container then return nil end
    local item = container:FindFirstChild(name, true)
    if item and item:IsA("ValueBase") then return item.Value end
    local ok, attribute = pcall(function() return container:GetAttribute(name) end)
    if ok and attribute ~= nil then return attribute end
    return nil
end

local function getFieldNames()
    local result = {}
    local folder = Workspace:FindFirstChild("FlowerZones")
    if not folder then return result end
    for _, child in ipairs(folder:GetChildren()) do
        if child:IsA("BasePart") then
            table.insert(result, child.Name)
        else
            local part = child:FindFirstChildWhichIsA("BasePart", true)
            if part then table.insert(result, child.Name) end
        end
    end
    table.sort(result)
    return result
end

local function getFieldPart(name)
    local folder = Workspace:FindFirstChild("FlowerZones")
    if not folder or not name then return nil end
    local field = folder:FindFirstChild(name)
    if not field then return nil end
    if field:IsA("BasePart") then return field end
    return field:FindFirstChildWhichIsA("BasePart", true)
end

local function setField(name)
    State.selectedField = name
    if State.fieldLabel then
        State.fieldLabel.Text = "FIELD  •  " .. tostring(name or "not found")
    end
    if State.fieldInfoLabel then
        State.fieldInfoLabel.Text = "Selected field: " .. tostring(name or "not found")
    end
    if State.homeSessionLabel then
        State.homeSessionLabel.Text = "Selected field: " .. tostring(name or "not found") .. "\nCurrent task: " .. tostring(State.currentTask)
    end
    notify("Selected field: " .. tostring(name or "none"))
end

local function refreshFieldSelection()
    local names = getFieldNames()
    if #names == 0 then
        setField(nil)
        return
    end
    if State.selectedField then
        for _, name in ipairs(names) do
            if name == State.selectedField then return end
        end
    end
    setField(names[1])
end

local function worldGroundPosition(position)
    local character = LocalPlayer.Character
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = character and {character} or {}
    local origin = position + Vector3.new(0, 60, 0)
    local result = Workspace:Raycast(origin, Vector3.new(0, -180, 0), params)
    if result then
        return result.Position + Vector3.new(0, 3, 0)
    end
    return position + Vector3.new(0, 3, 0)
end

local function moveToPosition(destination, timeoutSeconds, clickWhileMoving, owner)
    if not State.alive then return false end
    owner = owner or "Unspecified"

    -- One movement lease prevents Farm, Toys, Quests and Planters from issuing
    -- overlapping MoveTo commands. A waiting task yields rather than fighting
    -- the current route.
    local waitStarted = os.clock()
    while State.alive and (State.movementOwner ~= nil or State.moving) do
        if os.clock() - waitStarted > 30 then return false end
        task.wait(0.1)
    end
    if not State.alive then return false end
    State.movementOwner = owner

    local function release()
        State.moving = false
        if State.movementOwner == owner then State.movementOwner = nil end
    end

    local _, humanoid, root = getCharacter()
    if not humanoid or not root then
        release()
        notify("Character not ready")
        return false
    end

    State.moving = true
    local function ownerEnabled()
        if owner == "Farm" then return State.farmEnabled end
        if owner == "Planter" then return State.plantersEnabled end
        if owner == "QuestNPC" then return State.questsEnabled end
        if owner == "Convert" then return State.autoConvertEnabled and State.converting end
        if string.sub(owner, 1, 4) == "Toy:" then
            return State.toysEnabled[string.sub(owner, 5)] == true
        end
        return true
    end
    local function shouldStop()
        return not State.alive or State.stopMovement or not ownerEnabled()
    end

    local waypoints = nil
    local usePath = owner ~= "Farm" or State.farmPathfinding or not State.lowSpecMode
    if usePath then
        local okPath, path = pcall(function()
            local p = PathfindingService:CreatePath({
                AgentRadius = 2,
                AgentHeight = 5,
                AgentCanJump = true,
                WaypointSpacing = 5,
            })
            p:ComputeAsync(root.Position, destination)
            return p
        end)
        if okPath and path and path.Status == Enum.PathStatus.Success then
            waypoints = path:GetWaypoints()
        end
    end
    if not waypoints then
        waypoints = {{Position = destination, Action = Enum.PathWaypointAction.Walk}}
    end

    local reached = true
    for _, waypoint in ipairs(waypoints) do
        if shouldStop() then reached = false break end
        if waypoint.Action == Enum.PathWaypointAction.Jump then
            humanoid.Jump = true
        end
        humanoid:MoveTo(waypoint.Position)
        local started = os.clock()
        local lastClick = 0
        local limit = timeoutSeconds or 7
        while State.alive and not shouldStop() do
            local _, currentHumanoid, currentRoot = getCharacter()
            if not currentHumanoid or not currentRoot then reached = false break end
            if (currentRoot.Position - waypoint.Position).Magnitude <= 4 then break end
            if os.clock() - started > limit then
                reached = false
                break
            end
            if clickWhileMoving and os.clock() - lastClick >= activePerformance().clickInterval then
                lastClick = os.clock()
                local character = LocalPlayer.Character
                local tool = character and character:FindFirstChildOfClass("Tool")
                local clickEvent = tool and tool:FindFirstChild("ClickEvent", true)
                if clickEvent and clickEvent:IsA("RemoteEvent") then
                    pcall(function() clickEvent:FireServer() end)
                end
            end
            task.wait(activePerformance().movementPoll)
        end
        if not reached then break end
    end
    release()
    return reached
end

local function clickCollector()
    local character = LocalPlayer.Character
    local tool = character and character:FindFirstChildOfClass("Tool")
    if not tool then return false end
    local clickEvent = tool:FindFirstChild("ClickEvent", true)
    if clickEvent and clickEvent:IsA("RemoteEvent") then
        return pcall(function() clickEvent:FireServer() end)
    end
    return false
end

local function isTokenInsideField(token, field)
    if not token or not token:IsA("BasePart") or not field then return false end
    local localPos = field.CFrame:PointToObjectSpace(token.Position)
    return math.abs(localPos.X) <= field.Size.X / 2 + 8
        and math.abs(localPos.Z) <= field.Size.Z / 2 + 8
        and math.abs(localPos.Y) <= 35
end

local function findNearestToken(field, fromPosition, maxDistance)
    refreshTokenCache(false)
    if not State.tokenCacheReady then return nil end

    local now = os.clock()
    local scanInterval = activePerformance().tokenSearchInterval
    local cached = State.cachedNearestToken
    if now - State.lastTokenSearch < scanInterval and cached and cached.Parent then
        local distance = (cached.Position - fromPosition).Magnitude
        if distance <= (maxDistance or 28) and isTokenInsideField(cached, field) then
            return cached
        end
    end

    State.lastTokenSearch = now
    local nearest, nearestDistanceSquared = nil, (maxDistance or 28) ^ 2
    local total = #State.tokenCache
    if total == 0 then State.cachedNearestToken = nil return nil end

    local checks = math.min(total, activePerformance().tokenChecksPerPass)
    local startIndex = math.clamp(State.tokenCursor or 1, 1, total)
    for offset = 0, checks - 1 do
        local index = ((startIndex + offset - 1) % total) + 1
        local token = State.tokenCache[index]
        if token and token.Parent and token:IsA("BasePart") and isTokenInsideField(token, field) then
            local delta = token.Position - fromPosition
            local distanceSquared = delta.X * delta.X + delta.Y * delta.Y + delta.Z * delta.Z
            if distanceSquared < nearestDistanceSquared then
                nearest = token
                nearestDistanceSquared = distanceSquared
            end
        end
    end
    State.tokenCursor = ((startIndex + checks - 1) % total) + 1
    State.cachedNearestToken = nearest
    return nearest
end

local function makeFarmRoute(field)
    local points = {}
    local halfX = math.max(4, field.Size.X * 0.34)
    local halfZ = math.max(4, field.Size.Z * 0.34)
    -- Adapt route density to the actual field dimensions; no WalkSpeed override.
    local columns = math.clamp(math.floor(field.Size.X / 18), 3, 7)
    local rows = math.clamp(math.floor(field.Size.Z / 18), 3, 7)
    for row = 1, rows do
        local z = -halfZ + (2 * halfZ) * ((row - 1) / (rows - 1))
        if row % 2 == 1 then
            for col = 1, columns do
                local x = -halfX + (2 * halfX) * ((col - 1) / (columns - 1))
                local world = field.CFrame:PointToWorldSpace(Vector3.new(x, 0, z))
                table.insert(points, worldGroundPosition(world))
            end
        else
            for col = columns, 1, -1 do
                local x = -halfX + (2 * halfX) * ((col - 1) / (columns - 1))
                local world = field.CFrame:PointToWorldSpace(Vector3.new(x, 0, z))
                table.insert(points, worldGroundPosition(world))
            end
        end
    end
    return points
end

local function readPollenState()
    local coreStats = LocalPlayer:FindFirstChild("CoreStats")
    local pollenValue = coreStats and coreStats:FindFirstChild("Pollen")
    if not pollenValue or not pollenValue:IsA("ValueBase") then
        return nil, nil, "CoreStats.Pollen unavailable"
    end

    local character = LocalPlayer.Character
    local progressLabel = character and character:FindFirstChild("ProgressLabel", true)
    if not progressLabel or not progressLabel:IsA("TextLabel") then
        return tonumber(pollenValue.Value), nil, "Pollen capacity label unavailable"
    end
    local rawMax = tostring(progressLabel.Text or ""):match("([%d,]+)%s*$")
    if not rawMax then
        return tonumber(pollenValue.Value), nil, "Could not parse pollen capacity"
    end
    local capacity = tonumber((rawMax:gsub(",", "")))
    if not capacity or capacity <= 0 then
        return tonumber(pollenValue.Value), nil, "Invalid pollen capacity"
    end
    return tonumber(pollenValue.Value), capacity, nil
end

local function getHivePosition()
    local spawnPos = LocalPlayer:FindFirstChild("SpawnPos")
    if not spawnPos or not spawnPos:IsA("ValueBase") then return nil end
    local value = spawnPos.Value
    if typeof(value) == "CFrame" then return value.Position end
    if typeof(value) == "Vector3" then return value end
    return nil
end

local function honeyMakingActive()
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    local screen = playerGui and playerGui:FindFirstChild("ScreenGui")
    local button = screen and screen:FindFirstChild("ActivateButton")
    local textBox = button and button:FindFirstChild("TextBox")
    return textBox and tostring(textBox.Text) == "Stop Making Honey"
end

local function autoConvertOnce()
    if not State.autoConvertEnabled or State.converting or not State.farmEnabled then return end
    local pollen, capacity, reason = readPollenState()
    if not pollen or not capacity then
        if State.lastConvertWarning ~= reason then
            State.lastConvertWarning = reason
            notify("Auto Convert waiting: " .. tostring(reason))
        end
        return
    end
    State.lastConvertWarning = nil
    if pollen / capacity < 0.95 then return end

    local hivePosition = getHivePosition()
    if not hivePosition then
        notify("Auto Convert: hive SpawnPos unavailable")
        return
    end
    local remote = getRemote("Events", "PlayerHiveCommand")
    if not remote or not remote:IsA("RemoteEvent") then
        notify("Auto Convert: PlayerHiveCommand unavailable")
        return
    end

    State.converting = true
    requestPriorityMovement("Convert")
    State.currentTask = "Converting full pollen bag"
    State.stopMovement = false
    notify("Pollen bag near full; walking to hive")

    local destination = worldGroundPosition(hivePosition + Vector3.new(0, 0, 9))
    local reached = moveToPosition(destination, 24, false, "Convert")
    if reached and State.alive and State.autoConvertEnabled then
        local _, _, root = getCharacter()
        if root and (root.Position - hivePosition).Magnitude <= 22 then
            if not honeyMakingActive() then
                local ok = pcall(function() remote:FireServer("ToggleHoneyMaking") end)
                if not ok then notify("Auto Convert: start request failed") end
            end
            local started = os.clock()
            while State.alive and State.autoConvertEnabled and os.clock() - started < 120 do
                local currentPollen = readPollenState()
                if currentPollen and currentPollen <= 0 then break end
                task.wait(0.4)
            end
            local currentPollen = readPollenState()
            if currentPollen and currentPollen > 0 and honeyMakingActive() then
                pcall(function() remote:FireServer("ToggleHoneyMaking") end)
                notify("Auto Convert timed out; stopped honey making safely")
            else
                notify("Pollen converted; resuming adaptive farm")
                task.defer(function() sendWebhook("Pollen converted", "Honey conversion finished; farming can resume.") end)
            end
        else
            notify("Auto Convert: reached an unexpected hive position")
        end
    else
        notify("Auto Convert: could not reach hive on foot")
    end
    State.converting = false
    releasePriorityMovement("Convert")
end

local function autoConvertLoop()
    task.spawn(function()
        while State.alive do
            if State.autoConvertEnabled and State.farmEnabled and not State.converting then
                local ok, err = pcall(autoConvertOnce)
                if not ok then
                    if State.converting then
                        State.converting = false
                        releasePriorityMovement("Convert")
                    end
                    notify("Auto Convert error: " .. tostring(err))
                end
            end
            task.wait(State.lowSpecMode and 1.5 or 1)
        end
    end)
end

local function farmLoop()
    if State.farmLoopRunning then return end
    State.farmLoopRunning = true
    task.spawn(function()
        while State.alive and State.farmEnabled do
            if State._toyWalking or State.moving or State.converting then
                task.wait(0.25)
            else
                local targetFieldName = State.selectedField
                if State.smartEnabled and State.eventsEnabled and State.meteorUntil > os.clock() and State.meteorField then
                    targetFieldName = State.meteorField
                    State.currentTask = "Meteor Shower"
                elseif State.smartEnabled and State.questsEnabled and State.questTargetField then
                    targetFieldName = State.questTargetField
                    State.currentTask = "Quest: " .. tostring(State.questTargetText or targetFieldName)
                else
                    State.currentTask = "Adaptive field farming"
                end
                local field = getFieldPart(targetFieldName)
                local _, _, root = getCharacter()
                if not field or not root then
                    notify("Field or character not found")
                    task.wait(1)
                else
                    local token = findNearestToken(field, root.Position, 26)
                    if token then
                        moveToPosition(worldGroundPosition(token.Position), 5, true, "Farm")
                    else
                        local route = State.routeCache[targetFieldName]
                        if not route then
                            route = makeFarmRoute(field)
                            State.routeCache[targetFieldName] = route
                        end
                        for _, point in ipairs(route) do
                            if not State.farmEnabled or not State.alive then break end
                            if State._toyWalking then break end
                            moveToPosition(point, 6, true, "Farm")
                            task.wait(State.lowSpecMode and 0.2 or 0.08)
                        end
                    end
                end
            end
        end
        State.moving = false
        State.farmLoopRunning = false
    end)
end

-- The values below are conservative retry guards. The server remains authoritative
-- for eligibility, quest unlocks, and real cooldowns.
local TOYS = {
    {name = "Wealth Clock", cooldown = 3600},
    {name = "Honeystorm", cooldown = 14400},
    {name = "Gingerbread House", cooldown = 7200},
    {name = "Samovar", cooldown = 21600},
    {name = "Snow Machine", cooldown = 7200},
    {name = "Stockings", cooldown = 3600},
    {name = "Honeyday Candles", cooldown = 1800},
    {name = "Beesmas Feast", cooldown = 3600},
    {name = "Onett's Lid Art", cooldown = 28800},
    {name = "Free Royal Jelly Dispenser", cooldown = 3600},
    {name = "Blueberry Dispenser", cooldown = 3600},
    {name = "Strawberry Dispenser", cooldown = 3600},
    {name = "Treat Dispenser", cooldown = 3600},
    {name = "Coconut Dispenser", cooldown = 3600},
    {name = "Glue Dispenser", cooldown = 3600},
    {name = "Free Ant Pass Dispenser", cooldown = 86400},
    {name = "Free Robo Pass Dispenser", cooldown = 86400},
    {name = "Field Booster", cooldown = 3600},
    {name = "Red Field Booster", cooldown = 3600},
    {name = "Blue Field Booster", cooldown = 3600},
}

local function findToyModel(name)
    local toysFolder = Workspace:FindFirstChild("Toys")
    if toysFolder then
        local model = toysFolder:FindFirstChild(name)
        if model then return model end
    end
    return nil
end

local function getToyPlatform(model)
    if not model then return nil end
    local platform = model:FindFirstChild("Platform", true)
    if platform and platform:IsA("BasePart") then return platform end
    if model:IsA("BasePart") then return model end
    return model:FindFirstChildWhichIsA("BasePart", true)
end

local function toyIsBusy(model)
    local busy = model and model:FindFirstChild("Busy", true)
    if busy and busy:IsA("BoolValue") then return busy.Value end
    return false
end

local function attemptToy(toy)
    if not State.alive or not State.toysEnabled[toy.name] then return end
    local now = os.clock()
    local last = State.lastToyAttempt[toy.name] or -math.huge
    if now - last < toy.cooldown then return end

    local model = findToyModel(toy.name)
    if not model then return end
    if toyIsBusy(model) then return end

    local remote = getRemote("Events", "ToyEvent")
    if not remote or not remote:IsA("RemoteEvent") then
        notify("ToyEvent remote not found")
        return
    end

    local platform = getToyPlatform(model)
    local movementRequestKey = "Toy:" .. toy.name
    local requestedMovement = false
    if platform then
        requestPriorityMovement(movementRequestKey)
        requestedMovement = true
        State.stopMovement = false
        while State.alive and State.moving do task.wait(0.1) end
        notify("Walking to " .. toy.name)
        local destination = worldGroundPosition(platform.Position + Vector3.new(0, 0, 3))
        local arrived = moveToPosition(destination, 10, false, "Toy:" .. toy.name)
        if not arrived then
            releasePriorityMovement(movementRequestKey)
            notify("Could not reach " .. toy.name)
            return
        end
        local _, _, root = getCharacter()
        if not root or (root.Position - platform.Position).Magnitude > 18 then
            releasePriorityMovement(movementRequestKey)
            notify("Too far from " .. toy.name)
            return
        end
    end

    local ok = pcall(function() remote:FireServer(toy.name) end)
    if ok then
        State.lastToyAttempt[toy.name] = os.clock()
        notify("Sent request: " .. toy.name)
    else
        notify("Failed to request " .. toy.name)
    end
    if requestedMovement then releasePriorityMovement(movementRequestKey) end
end

local function toysLoop()
    task.spawn(function()
        while State.alive do
            local hasEnabled = false
            for _, toy in ipairs(TOYS) do
                if State.toysEnabled[toy.name] then
                    hasEnabled = true
                    if not State.moving then
                        attemptToy(toy)
                    end
                    task.wait(0.35)
                end
            end
            task.wait(hasEnabled and 2 or 1)
        end
    end)
end

local function readLocalPlanterRecords()
    local moduleScript = ReplicatedStorage:FindFirstChild("LocalPlanters")
    if not moduleScript then return nil, "LocalPlanters module missing" end
    local okRequire, module = pcall(require, moduleScript)
    if not okRequire or type(module) ~= "table" or type(module.LoadPlanter) ~= "function" then
        return nil, "LocalPlanters.LoadPlanter unavailable"
    end

    local getter = nil
    if debug and type(debug.getupvalues) == "function" then
        getter = debug.getupvalues
    elseif type(getupvalues) == "function" then
        getter = getupvalues
    end
    if not getter then return nil, "Executor does not expose getupvalues" end

    local okUps, upvalues = pcall(getter, module.LoadPlanter)
    if not okUps or type(upvalues) ~= "table" then
        return nil, "Could not inspect planter state"
    end

    -- Older BSS client builds keep the planter state table in upvalue #4.
    -- Validate its shape rather than trusting that index blindly.
    local records = upvalues[4]
    if type(records) ~= "table" then
        for _, candidate in pairs(upvalues) do
            if type(candidate) == "table" then
                for _, record in pairs(candidate) do
                    if type(record) == "table" and record.ActorID ~= nil and record.Type ~= nil then
                        records = candidate
                        break
                    end
                end
            end
            if type(records) == "table" then break end
        end
    end
    if type(records) ~= "table" then return nil, "Planter state table not found" end

    local ready = {}
    for _, record in pairs(records) do
        if type(record) == "table" and record.IsMine == true and tonumber(record.GrowthPercent) and tonumber(record.GrowthPercent) >= 1 and record.ActorID ~= nil and type(record.Type) == "string" then
            table.insert(ready, record)
        end
    end
    return ready
end

local REUSABLE_PLANTERS = {
    ["Plastic"] = true,
    ["Candy"] = true,
    ["Red Clay"] = true,
    ["Blue Clay"] = true,
    ["Tacky"] = true,
    ["Pesticide"] = true,
    ["Heat-Treated"] = true,
    ["Hydroponic"] = true,
    ["Petal"] = true,
    ["Planter Of Plenty"] = true,
    ["The Planter Of Plenty"] = true,
}

local function findPlanterModel(planterType)
    local folder = Workspace:FindFirstChild("Planters")
    if not folder then return nil end
    for _, model in ipairs(folder:GetChildren()) do
        if string.find(string.lower(model.Name), string.lower(planterType), 1, true) then
            local soil = model:FindFirstChild("Soil", true)
            if soil and soil:IsA("BasePart") then return model, soil end
        end
    end
    return nil
end

local function collectReadyPlantersOnce()
    local records, reason = readLocalPlanterRecords()
    if not records then
        notify("Planter scan: " .. tostring(reason))
        return
    end
    if #records == 0 then
        notify("No mature planters detected")
        return
    end

    local collectRemote = getRemote("Events", "PlanterModelCollect")
    local activeRemote = getRemote("Events", "PlayerActivesCommand")
    if not collectRemote or not collectRemote:IsA("RemoteEvent") then
        notify("PlanterModelCollect remote missing")
        return
    end
    if not activeRemote or not activeRemote:IsA("RemoteEvent") then
        notify("PlayerActivesCommand remote missing")
        return
    end

    for _, record in ipairs(records) do
        if not State.alive or not State.plantersEnabled then break end
        local planterType = record.Type
        local model, soil = findPlanterModel(planterType)
        if model and soil then
            requestPriorityMovement("Planter")
            State.stopMovement = false
            while State.alive and State.moving do task.wait(0.1) end
            notify("Walking to mature " .. planterType .. " Planter")
            local arrived = moveToPosition(worldGroundPosition(soil.Position), 12, false, "Planter")
            if arrived and State.plantersEnabled then
                local _, _, root = getCharacter()
                if root and (root.Position - soil.Position).Magnitude <= 16 then
                    local okCollect = pcall(function() collectRemote:FireServer(record.ActorID) end)
                    if okCollect then
                        task.wait(0.8)
                        if REUSABLE_PLANTERS[planterType] then
                            pcall(function()
                                activeRemote:FireServer({Name = planterType .. " Planter"})
                            end)
                            notify("Harvested; requested replant: " .. planterType)
                        else
                            notify("Harvested one-time planter: " .. planterType)
                        end
                    else
                        notify("Planter collect request failed")
                    end
                end
            end
            releasePriorityMovement("Planter")
            task.wait(1)
        else
            notify("Could not locate planter model: " .. tostring(planterType))
        end
    end
end

local function planterLoop()
    if State.planterLoopRunning then return end
    State.planterLoopRunning = true
    task.spawn(function()
        while State.alive and State.plantersEnabled do
            collectReadyPlantersOnce()
            for _ = 1, 60 do
                if not State.alive or not State.plantersEnabled then break end
                task.wait(1)
            end
        end
        State.planterLoopRunning = false
    end)
end

-- Adaptive quest/event intelligence.
-- These readers only act when the expected live UI/world objects are present.
local function safeFindPath(root, path)
    local current = root
    for _, name in ipairs(path) do
        if not current then return nil end
        current = current:FindFirstChild(name)
    end
    return current
end

local function getQuestPanel()
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    return safeFindPath(playerGui, {"ScreenGui", "Menus", "Children", "Quests"})
end

local function containsText(haystack, needle)
    return string.find(string.lower(tostring(haystack or "")), string.lower(tostring(needle or "")), 1, true) ~= nil
end

local function getBestFieldForColor(colorName)
    local names = getFieldNames()
    local lists = {
        blue = {"Blue Flower Field", "Bamboo Field", "Pine Tree Forest", "Stump Field"},
        red = {"Mushroom Field", "Strawberry Field", "Rose Field", "Pepper Patch"},
        white = {"Sunflower Field", "Dandelion Field", "Clover Field", "Spider Field", "Pineapple Patch", "Pumpkin Patch", "Cactus Field", "Mountain Top Field", "Coconut Field"},
    }
    local allowed = lists[colorName]
    if not allowed then return nil end
    local bestName, bestArea = nil, -1
    for _, candidate in ipairs(allowed) do
        local part = getFieldPart(candidate)
        if part then
            local area = part.Size.X * part.Size.Z
            if area > bestArea then bestArea, bestName = area, candidate end
        end
    end
    if bestName then return bestName end
    for _, name in ipairs(names) do
        if containsText(name, colorName) then return name end
    end
    return nil
end

local function readQuestTarget()
    local panel = getQuestPanel()
    if not panel then return nil, nil, "Quest panel not available" end
    local fieldNames = getFieldNames()
    for _, item in ipairs(panel:GetDescendants()) do
        if item:IsA("TextLabel") and item.Name == "Description" then
            local description = tostring(item.Text or "")
            if description ~= "" and not containsText(description, "Complete!") then
                for _, fieldName in ipairs(fieldNames) do
                    if containsText(description, fieldName) then
                        return fieldName, description, nil
                    end
                end
                if containsText(description, "Blue Pollen") or containsText(description, "Blue Flowers") then
                    return getBestFieldForColor("blue"), description, nil
                elseif containsText(description, "Red Pollen") or containsText(description, "Red Flowers") then
                    return getBestFieldForColor("red"), description, nil
                elseif containsText(description, "White Pollen") or containsText(description, "White Flowers") then
                    return getBestFieldForColor("white"), description, nil
                end
            end
        end
    end
    return nil, nil, "No supported field-pollen objective detected"
end

local function clickQuestNpcButton()
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    local button = safeFindPath(playerGui, {"ScreenGui", "ActivateButton"})
    if not button or not button:IsA("GuiButton") then
        return false, "NPC action button missing"
    end
    local getConnections = getconnections
    if type(getConnections) ~= "function" then
        return false, "Executor does not expose getconnections"
    end
    local ok, connections = pcall(getConnections, button.MouseButton1Click)
    if not ok or type(connections) ~= "table" then
        return false, "Cannot read NPC button connections"
    end
    for _, connection in ipairs(connections) do
        local callback = connection.Function or connection["function"]
        if type(callback) == "function" then
            local fired = pcall(callback)
            if fired then return true end
        end
    end
    return false, "No callable NPC button connection"
end

local function findQuestNpcWithAlert()
    local npcs = Workspace:FindFirstChild("NPCs")
    if not npcs then return nil end
    for _, npc in ipairs(npcs:GetChildren()) do
        if npc.Name ~= "Ant Challenge Info" and npc.Name ~= "Bubble Bee Man 2" and npc.Name ~= "Wind Shrine" and npc.Name ~= "Gummy Bear" then
            local platform = npc:FindFirstChild("Platform")
            local alertPos = platform and platform:FindFirstChild("AlertPos")
            local alertGui = alertPos and alertPos:FindFirstChild("AlertGui")
            local image = alertGui and alertGui:FindFirstChild("ImageLabel")
            if image and image:IsA("ImageLabel") and image.ImageTransparency < 0.1 then
                return npc, platform
            end
        end
    end
    return nil
end

local function questLoop()
    if State.questLoopRunning then return end
    State.questLoopRunning = true
    task.spawn(function()
        while State.alive and State.questsEnabled do
            local target, description, reason = readQuestTarget()
            if target then
                State.questTargetField = target
                State.questTargetText = description
            elseif reason and reason ~= "No supported field-pollen objective detected" then
                State.questTargetField = nil
            end

            local npc, platform = findQuestNpcWithAlert()
            if npc and platform then
                local last = State.lastNpcAccept[npc.Name] or 0
                if os.clock() - last >= 25 then
                    local movementRequestKey = "QuestNPC:" .. npc.Name
                    requestPriorityMovement(movementRequestKey)
                    while State.alive and State.moving do task.wait(0.1) end
                    State.currentTask = "Quest NPC: " .. npc.Name
                    local part = platform:IsA("BasePart") and platform or platform:FindFirstChildWhichIsA("BasePart", true)
                    if part then
                        local reached = moveToPosition(worldGroundPosition(part.Position + Vector3.new(0, 0, 3)), 12, false, "QuestNPC")
                        if reached then
                            task.wait(0.4)
                            local clicked, clickReason = clickQuestNpcButton()
                            if clicked then
                                State.lastNpcAccept[npc.Name] = os.clock()
                                notify("Interacted with quest giver: " .. npc.Name)
                                task.defer(function() sendWebhook("Quest NPC interaction", "Interacted with " .. npc.Name) end)
                                task.wait(2)
                                local newTarget, newDescription = readQuestTarget()
                                if newTarget then
                                    State.questTargetField = newTarget
                                    State.questTargetText = newDescription
                                end
                            else
                                notify("Quest interaction unavailable: " .. tostring(clickReason))
                            end
                        end
                    end
                    releasePriorityMovement(movementRequestKey)
                end
            end
            for _ = 1, 8 do
                if not State.alive or not State.questsEnabled then break end
                task.wait(1)
            end
        end
        State.questLoopRunning = false
    end)
end

local function positionToField(position)
    local folder = Workspace:FindFirstChild("FlowerZones")
    if not folder or not position then return nil end
    for _, field in ipairs(folder:GetChildren()) do
        local part = field:IsA("BasePart") and field or field:FindFirstChildWhichIsA("BasePart", true)
        if part then
            local localPosition = part.CFrame:PointToObjectSpace(position)
            if math.abs(localPosition.X) <= part.Size.X / 2 + 12
                and math.abs(localPosition.Z) <= part.Size.Z / 2 + 12
                and math.abs(localPosition.Y) <= 80 then
                return field.Name
            end
        end
    end
    return nil
end

local function scanMeteorWorld()
    local distances = {}
    local _, _, root = getCharacter()
    local scanned = 0
    local roots = {}

    -- Keep event scans shallow on low-end PCs. We inspect only the likely event
    -- folders and direct Workspace children instead of materializing every
    -- descendant in the entire world.
    for _, name in ipairs({"Happenings", "Particles", "Effects"}) do
        local folder = Workspace:FindFirstChild(name)
        if folder then table.insert(roots, folder) end
    end
    for _, item in ipairs(Workspace:GetChildren()) do
        if containsText(item.Name, "meteor") then table.insert(roots, item) end
    end

    local function inspect(item)
        scanned = scanned + 1
        if scanned > activePerformance().diagnosticsLimit then return end
        if containsText(item.Name, "meteor") then
            local part = item:IsA("BasePart") and item or item:FindFirstChildWhichIsA("BasePart", true)
            if part then
                local fieldName = positionToField(part.Position)
                if fieldName then
                    local distance = root and (root.Position - part.Position).Magnitude or math.huge
                    if distances[fieldName] == nil or distance < distances[fieldName] then
                        distances[fieldName] = distance
                    end
                end
            end
        end
    end

    for _, folder in ipairs(roots) do
        if folder.Parent == Workspace then inspect(folder) end
        for _, item in ipairs(folder:GetChildren()) do
            if scanned > activePerformance().diagnosticsLimit then break end
            inspect(item)
            if containsText(item.Name, "meteor") then
                for _, nested in ipairs(item:GetChildren()) do
                    if scanned > activePerformance().diagnosticsLimit then break end
                    inspect(nested)
                end
            end
        end
    end

    local found = {}
    for fieldName in pairs(distances) do table.insert(found, fieldName) end
    table.sort(found, function(a, b) return distances[a] < distances[b] end)
    return found
end

local function scanMeteorAnnouncement()
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not playerGui then return end
    for _, item in ipairs(playerGui:GetDescendants()) do
        if item:IsA("TextLabel") or item:IsA("TextButton") then
            local text = tostring(item.Text or "")
            if containsText(text, "Meteor Shower") and text ~= State.lastMeteorText then
                State.lastMeteorText = text
                State.meteorUntil = os.clock() + 180
                notify("Meteor Shower detected; scanning active fields")
                task.defer(function() sendWebhook("Meteor Shower detected", text) end)
            end
        end
    end
end

local function meteorLoop()
    if State.meteorLoopRunning then return end
    State.meteorLoopRunning = true
    task.spawn(function()
        while State.alive and State.eventsEnabled do
            scanMeteorAnnouncement()
            local fields = scanMeteorWorld()
            if #fields > 0 then
                State.meteorField = fields[1]
                State.meteorUntil = math.max(State.meteorUntil, os.clock() + 15)
            elseif State.meteorUntil <= os.clock() then
                State.meteorField = nil
            end
            if State.meteorUntil > os.clock() and not State.meteorField then
                State.currentTask = "Meteor Shower: field marker not identified"
            end
            local remaining = activePerformance().meteorInterval
            while remaining > 0 and State.alive and State.eventsEnabled do
                local slice = math.min(1, remaining)
                task.wait(slice)
                remaining = remaining - slice
            end
        end
        State.meteorLoopRunning = false
    end)
end

local function runDiagnostics()
    local lines = {}
    local function add(label, ok, detail)
        table.insert(lines, string.format("[%s] %s%s", ok and "OK" or "MISSING", label, detail and (" — " .. tostring(detail)) or ""))
    end
    add("Workspace.FlowerZones", Workspace:FindFirstChild("FlowerZones") ~= nil)
    add("Workspace.Collectibles", Workspace:FindFirstChild("Collectibles") ~= nil)
    add("Workspace.Toys", Workspace:FindFirstChild("Toys") ~= nil)
    add("Workspace.Planters", Workspace:FindFirstChild("Planters") ~= nil)
    add("Workspace.NPCs", Workspace:FindFirstChild("NPCs") ~= nil)
    add("Workspace.Monsters", Workspace:FindFirstChild("Monsters") ~= nil)
    add("Workspace.Particles", Workspace:FindFirstChild("Particles") ~= nil)
    local events = ReplicatedStorage:FindFirstChild("Events")
    for _, remoteName in ipairs({"ToyEvent", "PlanterModelCollect", "PlayerActivesCommand", "PlayerHiveCommand"}) do
        local remote = events and events:FindFirstChild(remoteName)
        add("ReplicatedStorage.Events." .. remoteName, remote ~= nil, remote and remote.ClassName or nil)
    end
    local fields = getFieldNames()
    add("Flower field count", #fields > 0, #fields)
    local questPanel = getQuestPanel()
    add("Quest panel UI", questPanel ~= nil)
    if questPanel then
        local count = 0
        for _, item in ipairs(questPanel:GetDescendants()) do
            if item:IsA("TextLabel") and item.Name == "Description" and tostring(item.Text or "") ~= "" then
                count = count + 1
                if count <= 8 then table.insert(lines, "[QUEST] " .. string.sub(item.Text, 1, 140)) end
            end
        end
        add("Visible quest descriptions", count > 0, count)
    end
    local meteorFields = scanMeteorWorld()
    add("Meteor field markers", #meteorFields > 0, table.concat(meteorFields, ", "))
    local report = table.concat(lines, "\n")
    if type(setclipboard) == "function" then pcall(setclipboard, report) end
    if type(writefile) == "function" then pcall(writefile, "ENTITY_BSS_Diagnostics.txt", report) end
    for _, line in ipairs(lines) do print("[ENTITY BSS] " .. line) end
    notify("Diagnostics complete; report printed" .. (type(setclipboard) == "function" and " and copied" or ""))
    if State.diagnosticLabel then State.diagnosticLabel.Text = report end
    return report
end

-- GUI helpers
local function create(className, properties, parent)
    local object = Instance.new(className)
    for key, value in pairs(properties or {}) do
        pcall(function() object[key] = value end)
    end
    object.Parent = parent
    return object
end

local THEME = {
    background = Color3.fromRGB(13, 17, 25),
    panel = Color3.fromRGB(20, 27, 38),
    panel2 = Color3.fromRGB(27, 36, 50),
    panel3 = Color3.fromRGB(34, 45, 62),
    stroke = Color3.fromRGB(57, 74, 96),
    accent = Color3.fromRGB(244, 185, 66),
    accentDark = Color3.fromRGB(117, 82, 31),
    green = Color3.fromRGB(72, 179, 132),
    red = Color3.fromRGB(208, 83, 91),
    text = Color3.fromRGB(239, 243, 250),
    muted = Color3.fromRGB(151, 166, 188),
}

local function round(object, radius)
    create("UICorner", {CornerRadius = UDim.new(0, radius or 10)}, object)
end

local function stroke(object, color, transparency, thickness)
    create("UIStroke", {
        Color = color or THEME.stroke,
        Transparency = transparency or 0,
        Thickness = thickness or 1,
    }, object)
end

local function makeLabel(parent, text, size, position, color, fontSize, font)
    return create("TextLabel", {
        BackgroundTransparency = 1,
        Text = text,
        Size = size,
        Position = position,
        TextColor3 = color or THEME.text,
        Font = font or Enum.Font.Gotham,
        TextSize = fontSize or 13,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center,
    }, parent)
end

local parentGui
local function getGuiParent()
    if type(gethui) == "function" then
        local ok, guiParent = pcall(gethui)
        if ok and guiParent then return guiParent end
    end
    return CoreGui
end

local gui = create("ScreenGui", {
    Name = "ENTITY_BSS_GUI",
    ResetOnSpawn = false,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    DisplayOrder = 9999,
}, getGuiParent())
State.ui = gui

local VIEWPORT = Vector2.new(1280, 720)
pcall(function()
    if Workspace.CurrentCamera then VIEWPORT = Workspace.CurrentCamera.ViewportSize end
end)
local WINDOW_WIDTH = math.floor(math.clamp(VIEWPORT.X - 48, 760, 1040))
local WINDOW_HEIGHT = math.floor(math.clamp(VIEWPORT.Y - 48, 540, 740))
local main = create("Frame", {
    Name = "Main",
    Size = UDim2.fromOffset(WINDOW_WIDTH, WINDOW_HEIGHT),
    Position = UDim2.new(0.5, -WINDOW_WIDTH / 2, 0.5, -WINDOW_HEIGHT / 2),
    BackgroundColor3 = THEME.background,
    BorderSizePixel = 0,
    ClipsDescendants = true,
}, gui)
local uiScale = create("UIScale", {Scale = 1}, main)
local scaleFactor = math.min((VIEWPORT.X - 24) / WINDOW_WIDTH, (VIEWPORT.Y - 24) / WINDOW_HEIGHT, 1)
uiScale.Scale = math.clamp(scaleFactor, 0.72, 1)
round(main, 16)
stroke(main, THEME.stroke, 0.08, 1.3)

local top = create("Frame", {
    Name = "TopBar",
    Size = UDim2.new(1, 0, 0, 68),
    BackgroundColor3 = THEME.panel,
    BorderSizePixel = 0,
}, main)
round(top, 15)
create("Frame", {
    Position = UDim2.new(0, 0, 1, -14),
    Size = UDim2.new(1, 0, 0, 14),
    BackgroundColor3 = THEME.panel,
    BorderSizePixel = 0,
}, top)

local logo = create("Frame", {
    Size = UDim2.fromOffset(42, 42),
    Position = UDim2.fromOffset(18, 12),
    BackgroundColor3 = THEME.accent,
    BorderSizePixel = 0,
}, top)
round(logo, 11)
makeLabel(logo, "E", UDim2.fromScale(1, 1), UDim2.fromOffset(0, -1), THEME.background, 23, Enum.Font.GothamBlack).TextXAlignment = Enum.TextXAlignment.Center

makeLabel(top, "ENTITY BSS", UDim2.new(0, 250, 0, 27), UDim2.fromOffset(70, 9), THEME.text, 20, Enum.Font.GothamBold)
makeLabel(top, "ADAPTIVE BEE AUTOMATION  •  v0.3.4 ATLAS LAYOUT", UDim2.new(0, 360, 0, 18), UDim2.fromOffset(71, 37), THEME.muted, 10, Enum.Font.GothamMedium)

local headerStatus = create("Frame", {
    Size = UDim2.fromOffset(96, 28),
    Position = UDim2.new(1, -180, 0, 19),
    BackgroundColor3 = THEME.panel2,
    BorderSizePixel = 0,
}, top)
round(headerStatus, 13)
local statusDot = create("Frame", {
    Size = UDim2.fromOffset(7, 7),
    Position = UDim2.fromOffset(10, 9),
    BackgroundColor3 = THEME.green,
    BorderSizePixel = 0,
}, headerStatus)
round(statusDot, 4)
State.statusDot = statusDot
State.headerStatusLabel = makeLabel(headerStatus, "READY", UDim2.new(1, -29, 1, 0), UDim2.fromOffset(24, 0), THEME.muted, 9, Enum.Font.GothamBold)

local closeButton = create("TextButton", {
    Size = UDim2.fromOffset(32, 32),
    Position = UDim2.new(1, -44, 0, 17),
    BackgroundColor3 = Color3.fromRGB(111, 47, 57),
    Text = "×",
    TextColor3 = THEME.text,
    Font = Enum.Font.GothamBold,
    TextSize = 21,
    BorderSizePixel = 0,
    AutoButtonColor = true,
}, top)
round(closeButton, 8)

local hideButton = create("TextButton", {
    Size = UDim2.fromOffset(32, 32),
    Position = UDim2.new(1, -82, 0, 17),
    BackgroundColor3 = THEME.panel3,
    Text = "—",
    TextColor3 = THEME.text,
    Font = Enum.Font.GothamBold,
    TextSize = 18,
    BorderSizePixel = 0,
    AutoButtonColor = true,
}, top)
round(hideButton, 8)

-- Atlas-style vertical sidebar with a separate content workspace.
local SIDEBAR_WIDTH = WINDOW_WIDTH < 850 and 148 or 166
local nav = create("ScrollingFrame", {
    Name = "Navigation",
    Position = UDim2.fromOffset(14, 78),
    Size = UDim2.new(0, SIDEBAR_WIDTH, 1, -132),
    BackgroundColor3 = THEME.panel,
    BorderSizePixel = 0,
    ScrollBarThickness = 3,
    ScrollBarImageColor3 = THEME.accent,
    CanvasSize = UDim2.new(0, 0, 0, 0),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, main)
round(nav, 10)
create("UIPadding", {
    PaddingTop = UDim.new(0, 10),
    PaddingBottom = UDim.new(0, 10),
    PaddingLeft = UDim.new(0, 8),
    PaddingRight = UDim.new(0, 8),
}, nav)
create("UIListLayout", {
    Padding = UDim.new(0, 6),
    SortOrder = Enum.SortOrder.LayoutOrder,
}, nav)
local navHeading = makeLabel(nav, "NAVIGATION", UDim2.new(1, -4, 0, 22), UDim2.fromOffset(3, 0), THEME.muted, 9, Enum.Font.GothamBold)
navHeading.LayoutOrder = 0

local content = create("Frame", {
    Name = "Content",
    Position = UDim2.fromOffset(14 + SIDEBAR_WIDTH + 10, 78),
    Size = UDim2.new(1, -(SIDEBAR_WIDTH + 38), 1, -132),
    BackgroundColor3 = THEME.panel,
    BorderSizePixel = 0,
    ClipsDescendants = true,
}, main)
round(content, 10)

local footer = create("Frame", {
    Name = "Footer",
    Position = UDim2.new(0, 14, 1, -44),
    Size = UDim2.new(1, -28, 0, 30),
    BackgroundColor3 = THEME.panel,
    BorderSizePixel = 0,
}, main)
round(footer, 9)

State.statusLabel = makeLabel(footer, "●  READY  •  Loaded", UDim2.new(0.67, -10, 1, 0), UDim2.fromOffset(12, 0), THEME.muted, 10, Enum.Font.GothamMedium)
State.fieldLabel = makeLabel(footer, "FIELD  •  detecting...", UDim2.new(0.33, -12, 1, 0), UDim2.new(0.67, 0, 0, 0), THEME.accent, 10, Enum.Font.GothamBold)
State.fieldLabel.TextXAlignment = Enum.TextXAlignment.Right

local tabs = {}
local tabButtons = {}
local activeTab = nil

local function createTab(name)
    local frame = create("ScrollingFrame", {
        Name = name,
        Size = UDim2.new(1, -16, 1, -16),
        Position = UDim2.fromOffset(8, 8),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        ScrollBarImageColor3 = THEME.accent,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
        Visible = false,
    }, content)
    create("UIListLayout", {
        Padding = UDim.new(0, 10),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, frame)
    tabs[name] = frame
    return frame
end

local function showTab(name)
    activeTab = name
    for tabName, frame in pairs(tabs) do
        frame.Visible = (tabName == name)
    end
    for tabName, button in pairs(tabButtons) do
        local selected = tabName == name
        button.BackgroundColor3 = selected and THEME.accent or THEME.panel2
        button.TextColor3 = selected and THEME.background or THEME.muted
    end
end

local TAB_NAMES = {"HOME", "FARMING", "COMBAT", "QUESTS", "EVENTS", "PLANTERS", "TOYS", "RBC", "WEBHOOK", "STATS", "CONFIG", "DEBUG", "INFO"}
for index, name in ipairs(TAB_NAMES) do
    local button = create("TextButton", {
        Name = name .. "Button",
        Size = UDim2.new(1, -4, 0, 34),
        BackgroundColor3 = THEME.panel2,
        Text = "   " .. name,
        TextColor3 = THEME.muted,
        TextXAlignment = Enum.TextXAlignment.Left,
        Font = Enum.Font.GothamBold,
        TextSize = WINDOW_WIDTH < 850 and 10 or 11,
        BorderSizePixel = 0,
        AutoButtonColor = true,
        LayoutOrder = index,
    }, nav)
    create("UIPadding", {PaddingLeft = UDim.new(0, 5)}, button)
    round(button, 8)
    tabButtons[name] = button
    safeConnect(button.MouseButton1Click, function() showTab(name) end)
end

local function addSection(parent, text, hint)
    local frame = create("Frame", {
        Size = UDim2.new(1, -4, 0, hint and 48 or 30),
        BackgroundTransparency = 1,
    }, parent)
    makeLabel(frame, string.upper(text), UDim2.new(1, 0, 0, 20), UDim2.fromOffset(2, 0), THEME.accent, 12, Enum.Font.GothamBold)
    if hint then
        makeLabel(frame, hint, UDim2.new(1, -4, 0, 19), UDim2.fromOffset(2, 23), THEME.muted, 10, Enum.Font.Gotham)
    end
end

local function addInfo(parent, text, height)
    local box = create("Frame", {
        Size = UDim2.new(1, -4, 0, height or 48),
        BackgroundColor3 = THEME.panel2,
        BorderSizePixel = 0,
    }, parent)
    round(box, 9)
    stroke(box, THEME.stroke, 0.45)
    local label = makeLabel(box, text, UDim2.new(1, -24, 1, -12), UDim2.fromOffset(12, 6), THEME.muted, 11, Enum.Font.Gotham)
    label.TextWrapped = true
    label.TextYAlignment = Enum.TextYAlignment.Center
    return label
end

local function addAction(parent, text, callback, accent)
    local button = create("TextButton", {
        Size = UDim2.new(1, -4, 0, 44),
        BackgroundColor3 = accent and THEME.accent or THEME.panel3,
        Text = text,
        TextColor3 = accent and THEME.background or THEME.text,
        Font = Enum.Font.GothamBold,
        TextSize = 11,
        BorderSizePixel = 0,
        AutoButtonColor = true,
    }, parent)
    round(button, 8)
    safeConnect(button.MouseButton1Click, function()
        if callback then callback() end
    end)
    return button
end

local function addToggle(parent, text, initial, callback)
    local row = create("Frame", {
        Size = UDim2.new(1, -4, 0, 50),
        BackgroundColor3 = THEME.panel2,
        BorderSizePixel = 0,
    }, parent)
    round(row, 9)
    stroke(row, THEME.stroke, 0.55)
    makeLabel(row, text, UDim2.new(1, -112, 1, 0), UDim2.fromOffset(14, 0), THEME.text, 12, Enum.Font.GothamMedium)
    local on = initial == true
    local toggle = create("TextButton", {
        Size = UDim2.fromOffset(66, 28),
        Position = UDim2.new(1, -80, 0.5, -14),
        BackgroundColor3 = on and THEME.green or THEME.panel3,
        Text = on and "ON" or "OFF",
        TextColor3 = THEME.text,
        Font = Enum.Font.GothamBold,
        TextSize = 9,
        BorderSizePixel = 0,
        AutoButtonColor = true,
    }, row)
    round(toggle, 8)
    local function applyToggle(value, suppressCallback)
        on = value == true
        toggle.Text = on and "ON" or "OFF"
        toggle.BackgroundColor3 = on and THEME.green or THEME.panel3
        if callback and not suppressCallback then callback(on) end
    end
    State.toggleControllers[text] = applyToggle
    safeConnect(toggle.MouseButton1Click, function()
        applyToggle(not on, false)
    end)
    return row
end

local smartTab = createTab("HOME")
local farmTab = createTab("FARMING")
local combatTab = createTab("COMBAT")
local questsTab = createTab("QUESTS")
local eventsTab = createTab("EVENTS")
local toysTab = createTab("TOYS")
local plantersTab = createTab("PLANTERS")
local rbcTab = createTab("RBC")
local webhookTab = createTab("WEBHOOK")
local statusTab = createTab("STATS")
local settingsTab = createTab("CONFIG")
local debugTab = createTab("DEBUG")
local infoTab = createTab("INFO")

local AUTO_PILOT_LABEL = "ENTITY AUTO PILOT  •  enable supported automation"

local function stopAutoFarm()
    State.autoFarmRunning = false
    State.smartEnabled = false
    State.farmEnabled = false
    State.autoConvertEnabled = false
    State.converting = false
    State.plantersEnabled = false
    State.questsEnabled = false
    State.eventsEnabled = false
    State.meteorField = nil
    State.priorityMoveOwners = {}
    State.priorityMoveRequests = 0
    State._toyWalking = false
    State.stopMovement = true
    for _, toy in ipairs(TOYS) do State.toysEnabled[toy.name] = false end
    local _, humanoid = getCharacter()
    if humanoid then pcall(function() humanoid:Move(Vector3.zero, false) end) end
    notify("AUTO FARM stopped — saved goal selections kept")
end

local function startAutoFarm()
    if State.autoFarmRunning then return end
    State.autoFarmRunning = true
    State.smartEnabled = true
    State.farmEnabled = true
    State.stopMovement = false
    State.autoConvertEnabled = State.goalSelection.autoConvert == true
    State.questsEnabled = State.goalSelection.quests == true
    State.eventsEnabled = State.goalSelection.events == true
    State.plantersEnabled = State.goalSelection.planters == true
    for _, toy in ipairs(TOYS) do
        State.toysEnabled[toy.name] = State.goalSelection.toys[toy.name] == true
    end
    refreshFieldSelection()
    farmLoop()
    if State.questsEnabled then questLoop() end
    if State.eventsEnabled then meteorLoop() end
    if State.plantersEnabled then planterLoop() end
    -- toysLoop is a single lightweight worker started once during initialization.
    task.defer(function()
        sendWebhook("AUTO FARM started", "Field: " .. tostring(State.selectedField or "unknown"))
    end)
    notify("AUTO FARM running — enabled goals are active")
end

-- HOME / command center
addSection(smartTab, "COMMAND CENTER", "Main controller starts the farm and every enabled goal in its own page")
addInfo(smartTab, "Choose optional goals in FARM, QUESTS, EVENTS, TOYS and PLANTERS. Then use START AUTO FARM here. The selected goals are remembered when you stop the macro.", 58)

-- Hidden compatibility toggle: the visible master buttons below drive the same controller.
local masterToggle = addToggle(smartTab, AUTO_PILOT_LABEL, false, function(enabled)
    if enabled then startAutoFarm() else stopAutoFarm() end
end)
masterToggle.Visible = false
masterToggle.Size = UDim2.new(1, -4, 0, 0)

local masterCard = create("Frame", {
    Name = "MasterAutoFarmCard",
    Size = UDim2.new(1, -4, 0, 124),
    BackgroundColor3 = THEME.panel2,
    BorderSizePixel = 0,
}, smartTab)
round(masterCard, 12)
stroke(masterCard, THEME.stroke, 0.35, 1)
local masterButtonWidth = WINDOW_WIDTH < 850 and 164 or 214
local stopButtonWidth = WINDOW_WIDTH < 850 and 136 or 180
local masterTextWidth = -(masterButtonWidth + stopButtonWidth + 72)
makeLabel(masterCard, "AUTO FARM", UDim2.new(1, masterTextWidth, 0, 26), UDim2.fromOffset(18, 16), THEME.text, 18, Enum.Font.GothamBold)
makeLabel(masterCard, "Master controller  •  field route + selected goals", UDim2.new(1, masterTextWidth, 0, 20), UDim2.fromOffset(19, 44), THEME.muted, 11, Enum.Font.Gotham)
State.masterStatusLabel = makeLabel(masterCard, "STOPPED", UDim2.new(0.18, 0, 0, 20), UDim2.new(0, 19, 1, -30), THEME.muted, 10, Enum.Font.GothamBold)
local masterButton = create("TextButton", {
    Name = "StartAutoFarm",
    Size = UDim2.fromOffset(masterButtonWidth, 44),
    Position = UDim2.new(1, -(masterButtonWidth + stopButtonWidth + 30), 0.5, -22),
    BackgroundColor3 = THEME.accent,
    Text = "START AUTO FARM",
    TextColor3 = THEME.background,
    Font = Enum.Font.GothamBold,
    TextSize = 13,
    BorderSizePixel = 0,
    AutoButtonColor = true,
}, masterCard)
round(masterButton, 9)
State.masterButton = masterButton
safeConnect(masterButton.MouseButton1Click, function()
    local controller = State.toggleControllers[AUTO_PILOT_LABEL]
    if controller then controller(not State.autoFarmRunning, false) end
end)

local stopButton = create("TextButton", {
    Name = "StopAutoFarm",
    Size = UDim2.fromOffset(stopButtonWidth, 44),
    Position = UDim2.new(1, -(stopButtonWidth + 14), 0.5, -22),
    BackgroundColor3 = THEME.panel3,
    Text = "STOP ALL",
    TextColor3 = THEME.text,
    Font = Enum.Font.GothamBold,
    TextSize = 13,
    BorderSizePixel = 0,
    AutoButtonColor = true,
}, masterCard)
round(stopButton, 9)
safeConnect(stopButton.MouseButton1Click, function()
    local controller = State.toggleControllers[AUTO_PILOT_LABEL]
    if controller then controller(false, false) else stopAutoFarm() end
end)

addSection(smartTab, "CURRENT SESSION", "Live status from the current client")
State.homeSessionLabel = addInfo(smartTab, "Selected field: " .. tostring(State.selectedField or "detecting...") .. "\nCurrent task: " .. tostring(State.currentTask), 54)
addSection(smartTab, "HOW GOALS WORK", "The main button is the only master start/stop control")
addInfo(smartTab, "The farm route is the core goal. Auto Convert, quest NPCs, Meteor Shower, mature planters and toys are optional goals. Combat and RBC pages are visible but not implemented yet.", 58)

-- QUESTS
addSection(questsTab, "QUEST AUTOMATION", "Reads supported objectives from the live quest panel and visits NPCs on foot")
addToggle(questsTab, "IN AUTO FARM  •  accept / claim quest NPCs", false, function(enabled)
    State.goalSelection.quests = enabled
    State.questsEnabled = State.autoFarmRunning and enabled
    if State.questsEnabled then questLoop() end
    notify(enabled and "Quest NPC goal selected" or "Quest NPC goal removed")
end)
addAction(questsTab, "SCAN ACTIVE QUEST OBJECTIVE", function()
    local fieldName, description, reason = readQuestTarget()
    State.questTargetField = fieldName
    State.questTargetText = description
    if fieldName then
        notify("Quest target field: " .. fieldName)
    else
        notify("Quest scan: " .. tostring(reason))
    end
end, true)
addInfo(questsTab, "This build supports readable field-pollen objectives and quest NPC alerts. Complex mob, crafting, feeding, goo, memory-match and multi-step inventory objectives are not fully automated yet.", 66)
addInfo(questsTab, "NPC interaction uses the game's visible ActivateButton connection when the Executor exposes getconnections. Otherwise the script reports the missing capability and does not fake completion.", 60)

-- EVENTS
addSection(eventsTab, "LIVE EVENTS", "Meteor Shower is time-limited; event markers must be visible to the client")
addToggle(eventsTab, "IN AUTO FARM  •  monitor Meteor Shower", false, function(enabled)
    State.goalSelection.events = enabled
    State.eventsEnabled = State.autoFarmRunning and enabled
    if State.eventsEnabled then meteorLoop() elseif not enabled then State.meteorField = nil end
    notify(enabled and "Meteor Shower goal selected" or "Meteor Shower goal removed")
end)
addAction(eventsTab, "SCAN METEOR FIELDS NOW", function()
    scanMeteorAnnouncement()
    local fields = scanMeteorWorld()
    if #fields > 0 then
        State.meteorField = fields[1]
        State.meteorUntil = math.max(State.meteorUntil, os.clock() + 15)
        notify("Meteor field detected: " .. table.concat(fields, ", "))
    else
        notify("No named meteor markers visible; event scan cannot pick a field yet")
    end
end, true)
addInfo(eventsTab, "A Mythic Meteor Shower lasts about 3 minutes and shifts between several fields. ENTITY listens for the announcement and searches visible world objects for meteor markers. If this client build does not expose marker names, it will report that instead of guessing.", 66)

-- FARM
addSection(farmTab, "FARM CONTROL", "Walking routes • field scanning • nearby token priority")
State.fieldLabel.Text = "FIELD  •  detecting..."
State.fieldInfoLabel = addInfo(farmTab, "Selected field: detecting...", 38)
State.fieldInfoLabel.Name = "SelectedFieldInfo"
addAction(farmTab, "CHANGE FIELD  /  NEXT FIELD", function()
    local names = getFieldNames()
    if #names == 0 then notify("No FlowerZones found") return end
    local index = 1
    for i, name in ipairs(names) do if name == State.selectedField then index = i break end end
    index = index + 1
    if index > #names then index = 1 end
    setField(names[index])
end, false)
addToggle(farmTab, "IN AUTO FARM  •  return to hive at 95% pouch", false, function(enabled)
    State.goalSelection.autoConvert = enabled
    State.autoConvertEnabled = State.autoFarmRunning and enabled
    notify(enabled and "Auto Convert goal selected" or "Auto Convert goal removed")
end)
addInfo(farmTab, "The field route is controlled from HOME → AUTO FARM. This page configures the field and optional conversion goal.", 48)
addAction(farmTab, "STOP MOVEMENT / STOP ALL", function()
    local controller = State.toggleControllers[AUTO_PILOT_LABEL]
    if controller then controller(false, false) else stopAutoFarm() end
end, false)
addInfo(farmTab, "Movement uses normal Humanoid walking. Low PC mode uses a cached route and direct walking by default; optional pathfinding can be enabled in SETTINGS. No speed slider or flight mode is used.", 54)

-- TOYS
addSection(toysTab, "TOYS & DISPENSERS", "Enable only devices you have unlocked; server cooldowns still apply")
addInfo(toysTab, "The script checks the toy model and Busy state before requesting use. Retry timers are local safeguards, not a bypass of the game's cooldown.", 48)
for _, toy in ipairs(TOYS) do
    State.toysEnabled[toy.name] = false
    State.goalSelection.toys[toy.name] = false
    addToggle(toysTab, "IN AUTO FARM  •  " .. toy.name, false, function(enabled)
        State.goalSelection.toys[toy.name] = enabled
        State.toysEnabled[toy.name] = State.autoFarmRunning and enabled
        notify((enabled and "Selected " or "Removed ") .. toy.name)
    end)
end
addInfo(toysTab, "Gingerbread House collects stored Gingerbread Bears. It does not feed bears to bees or spend them in the Catalog.", 44)

-- PLANTERS
addSection(plantersTab, "PLANTER MANAGER", "Checks your own planters and harvests those reported as mature")
addInfo(plantersTab, "Planter data is read from the local client state. If this state is hidden or changed by an update, the manager will report an error and stop safely.", 52)
addToggle(plantersTab, "IN AUTO FARM  •  harvest mature planters", false, function(enabled)
    State.goalSelection.planters = enabled
    State.plantersEnabled = State.autoFarmRunning and enabled
    if State.plantersEnabled then planterLoop() end
    notify(enabled and "Planter goal selected" or "Planter goal removed")
end)
addAction(plantersTab, "SCAN PLANTERS NOW", function()
    local records, reason = readLocalPlanterRecords()
    if not records then
        notify("Planter scan: " .. tostring(reason))
    else
        notify("Planter scan: " .. tostring(#records) .. " mature planter(s)")
    end
end, false)
addInfo(plantersTab, "Auto-planting new planters from inventory is not included in this build. Replanting is attempted only for reusable planter types after a successful harvest.", 52)

-- STATUS
addSection(statusTab, "LIVE STATUS", "Current state of the automation modules")
local statusInfo = addInfo(statusTab, "Status: Loaded and waiting for input.", 46)
State.statusPageLabel = statusInfo
addInfo(statusTab, "Current task: shown in the footer. Event and quest routing only activates when client-visible objectives or markers can be read. The movement lock serializes competing walks.", 54)
addSection(statusTab, "LIVE STATS GRAPH", "Lightweight 5–10 second samples • pollen percentage")
local graphBox = create("Frame", {
    Size = UDim2.new(1, -4, 0, 112),
    BackgroundColor3 = THEME.panel2,
    BorderSizePixel = 0,
}, statusTab)
round(graphBox, 9)
stroke(graphBox, THEME.stroke, 0.55)
State.statsLabel = makeLabel(graphBox, "Waiting for stats...", UDim2.new(1, -18, 0, 22), UDim2.fromOffset(9, 3), THEME.muted, 9, Enum.Font.Gotham)
local chartArea = create("Frame", {
    BackgroundTransparency = 1,
    Position = UDim2.fromOffset(9, 28),
    Size = UDim2.new(1, -18, 1, -36),
    ClipsDescendants = true,
}, graphBox)
for index = 1, 30 do
    local bar = create("Frame", {
        Name = "Sample" .. index,
        AnchorPoint = Vector2.new(0, 1),
        Position = UDim2.new((index - 1) / 30, 0, 1, 0),
        Size = UDim2.new(1 / 30 - 0.006, 0, 0, 1),
        BackgroundColor3 = THEME.accent,
        BorderSizePixel = 0,
    }, chartArea)
    round(bar, 2)
    State.statsBars[index] = bar
end

addSection(webhookTab, "DISCORD WEBHOOK", "Paste a Discord webhook URL; it stays in memory and is not written to disk")
local webhookBox = create("TextBox", {
    Size = UDim2.new(1, -4, 0, 36),
    BackgroundColor3 = THEME.panel2,
    TextColor3 = THEME.text,
    PlaceholderColor3 = THEME.muted,
    PlaceholderText = "https://discord.com/api/webhooks/...",
    Text = "",
    ClearTextOnFocus = false,
    TextSize = 10,
    Font = Enum.Font.Gotham,
    BorderSizePixel = 0,
}, webhookTab)
round(webhookBox, 8)
stroke(webhookBox, THEME.stroke, 0.5)
safeConnect(webhookBox.FocusLost, function()
    State.webhookUrl = tostring(webhookBox.Text or "")
    notify(State.webhookUrl ~= "" and "Webhook URL saved for this session" or "Webhook URL cleared")
end)
addAction(webhookTab, "SEND WEBHOOK TEST", function()
    State.webhookUrl = tostring(webhookBox.Text or "")
    local ok, reason = sendWebhook("ENTITY BSS test", "Webhook connection test from ENTITY BSS.")
    notify(reason)
end, false)
addInfo(webhookTab, "Webhook is kept only in the current client session. Do not paste it into public GitHub files or share it in screenshots. Some Executors block HTTP requests; a failed test does not mean the URL is wrong.", 58)
addInfo(statusTab, "The graph shows sampled pollen percentage. Honey is shown in the label when CoreStats exposes it. Token rate is an estimate based on collectible objects removed from the client, not a server-confirmed pickup count.", 48)
addAction(statusTab, "STOP ALL MODULES", function()
    local controller = State.toggleControllers[AUTO_PILOT_LABEL]
    if controller then controller(false, false) else stopAutoFarm() end
end, false)

-- ATLAS-LIKE MODULE PAGES THAT ARE NOT IMPLEMENTED YET IN THIS BUILD.
addSection(combatTab, "COMBAT AUTOMATION", "Boss controls will be connected as a separate tested stage")
addInfo(combatTab, "NOT IMPLEMENTED IN v0.3.4. No boss is attacked from this page yet. Planned targets: Vicious Bee, Mondo Chick, Coconut Crab, Tunnel Bear, King Beetle and Stump Snail.", 72)
addInfo(combatTab, "The final design will use individual enable switches and cooldown/status cards. This page deliberately has no fake ON switches.", 56)

addSection(rbcTab, "ROBO BEAR CHALLENGE", "Dedicated RBC controller — planned stage")
addInfo(rbcTab, "NOT IMPLEMENTED IN v0.3.4. Round selection, quest priorities, drive choices and Robo Pass handling are not active yet.", 72)
addInfo(rbcTab, "RBC will remain separate from normal AUTO FARM so it cannot unexpectedly interrupt a farming session.", 52)

addSection(debugTab, "DIAGNOSTICS", "Read-only checks of client-visible folders and supported game state")
addAction(debugTab, "RUN GAME DIAGNOSTICS", runDiagnostics, true)
State.diagnosticLabel = addInfo(debugTab, "Diagnostics have not been run yet.", 142)
addInfo(debugTab, "Diagnostics can only report what this client exposes. They do not prove that the server accepted an action.", 48)

-- SETTINGS
addSection(settingsTab, "LOW PC OPTIMIZER", "Conservative defaults for older laptops and integrated graphics")
addToggle(settingsTab, "LOW PC MODE  •  slower scans / cached tokens", true, function(enabled)
    State.lowSpecMode = enabled
    State.cachedNearestToken = nil
    notify(enabled and "Low PC profile enabled" or "Normal profile enabled")
end)
addToggle(settingsTab, "HIDE VISUAL EFFECTS  •  local client only", false, function(enabled)
    enableLowGraphics(enabled)
end)
addToggle(settingsTab, "HIDE TOKEN VISUALS  •  keep collection logic", false, function(enabled)
    setTokensHidden(enabled)
end)
addToggle(settingsTab, "FARM PATHFINDING  •  uses more CPU", false, function(enabled)
    State.farmPathfinding = enabled
    table.clear(State.routeCache)
    notify(enabled and "Farm pathfinding enabled" or "Farm uses direct low-load walking")
end)
addInfo(settingsTab, "LOW PC mode reduces the frequency and amount of work done per scan. Hiding effects/tokens changes only local visuals and may not increase FPS in every scene.", 58)
addSection(settingsTab, "INTERFACE", "Window controls")
addInfo(settingsTab, "Drag the title bar to move the window. The top-right dash minimizes the interface. Use the red X to unload and restore visuals.", 48)

-- Lightweight telemetry sampler. It reads a few Value objects and redraws only the small graph.
local function collectStatsSample()
    local pollen, capacity = readPollenState()
    local coreStats = LocalPlayer:FindFirstChild("CoreStats")
    local honey = valueOf(coreStats, "Honey")

    local now = os.clock()
    for index = #State.tokenRemovalTimes, 1, -1 do
        if now - State.tokenRemovalTimes[index] > 60 then
            table.remove(State.tokenRemovalTimes, index)
        end
    end

    local percentage = nil
    if pollen and capacity and capacity > 0 then percentage = math.clamp((pollen / capacity) * 100, 0, 100) end
    table.insert(State.statsHistory, {
        time = now,
        pollenPercent = percentage,
        pollen = pollen,
        capacity = capacity,
        honey = honey,
        tokenEventsPerMinute = #State.tokenRemovalTimes,
    })
    while #State.statsHistory > #State.statsBars do table.remove(State.statsHistory, 1) end

    if State.homeSessionLabel then
        State.homeSessionLabel.Text = "Selected field: " .. tostring(State.selectedField or "detecting...") .. "\nCurrent task: " .. tostring(State.currentTask)
    end

    if State.statsLabel then
        local current = State.statsHistory[#State.statsHistory]
        local pollenText = current.pollen and tostring(math.floor(current.pollen)) or "—"
        local capacityText = current.capacity and tostring(math.floor(current.capacity)) or "—"
        local honeyText = current.honey and tostring(math.floor(tonumber(current.honey) or 0)) or "—"
        State.statsLabel.Text = string.format("Pollen %s / %s  •  Honey %s  •  token events/min %d", pollenText, capacityText, honeyText, current.tokenEventsPerMinute)
    end

    if activeTab == "STATS" then
        for index, bar in ipairs(State.statsBars) do
            local sample = State.statsHistory[index]
            local value = sample and sample.pollenPercent or nil
            local height = value and math.max(2, (value / 100) * 68) or 1
            bar.Size = UDim2.new(1 / 30 - 0.006, 0, 0, height)
            bar.BackgroundColor3 = value and (value >= 90 and THEME.red or THEME.accent) or THEME.panel3
        end
    end
end

task.spawn(function()
    while State.alive do
        pcall(collectStatsSample)
        task.wait(activePerformance().statsInterval)
    end
end)

-- INFO
addSection(infoTab, "ENTITY BSS", "Atlas-inspired sidebar interface for the Low PC build")
addInfo(infoTab, "Version 0.3.4 Atlas Layout • vertical sidebar • HOME master controller • goal selection by page • LOW PC settings • statistics graph • Discord webhook.", 48)
addInfo(infoTab, "Supported automation is deliberately guarded. Quests beyond readable field-pollen objectives, unrecognized event markers and unavailable remotes are reported as unsupported rather than being presented as complete.", 64)
addInfo(infoTab, "GitHub: larsendars-maker / ENTITY-BSS. Upload Main.lua to the repository root, then use the Raw URL shown in Loader.lua.", 48)
addAction(infoTab, "UNLOAD ENTITY BSS", function()
    if ENV.__ENTITY_BSS_STOP then ENV.__ENTITY_BSS_STOP() end
end, false)

showTab("HOME")
refreshFieldSelection()

-- Refresh the status bar after the interface is built.
notify(State.status)

-- Drag window from the title bar (mouse and touch).
do
    local dragging = false
    local dragInput = nil
    local dragStart = nil
    local startPosition = nil
    safeConnect(top.InputBegan, function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPosition = main.Position
            safeConnect(input.Changed, function()
                if input.UserInputState == Enum.UserInputState.End then dragging = false end
            end)
        end
    end)
    safeConnect(top.InputChanged, function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
        end
    end)
    safeConnect(UserInputService.InputChanged, function(input)
        if dragging and dragInput and input == dragInput then
            local delta = input.Position - dragStart
            main.Position = UDim2.new(startPosition.X.Scale, startPosition.X.Offset + delta.X, startPosition.Y.Scale, startPosition.Y.Offset + delta.Y)
        end
    end)
end

local minimized = false
safeConnect(hideButton.MouseButton1Click, function()
    minimized = not minimized
    nav.Visible = not minimized
    content.Visible = not minimized
    footer.Visible = not minimized
    main.Size = minimized and UDim2.fromOffset(WINDOW_WIDTH, 68) or UDim2.fromOffset(WINDOW_WIDTH, WINDOW_HEIGHT)
end)

local function shutdown()
    if not State.alive then return end
    State.alive = false
    State.autoFarmRunning = false
    State.farmEnabled = false
    State.autoConvertEnabled = false
    State.converting = false
    State.plantersEnabled = false
    State.questsEnabled = false
    State.eventsEnabled = false
    State.smartEnabled = false
    State.priorityMoveOwners = {}
    State.priorityMoveRequests = 0
    State._toyWalking = false
    State.stopMovement = true
    for _, toy in ipairs(TOYS) do State.toysEnabled[toy.name] = false end
    for _, connection in ipairs(State.connections) do
        pcall(function() connection:Disconnect() end)
    end
    for object, wasEnabled in pairs(State.visualOriginals) do
        if object and object.Parent then pcall(function() object.Enabled = wasEnabled end) end
    end
    for object, originalValue in pairs(State.tokenOriginals) do
        if object and object.Parent then
            pcall(function()
                if object:IsA("BasePart") then object.LocalTransparencyModifier = originalValue
                else object.Enabled = originalValue end
            end)
        end
    end
    local _, humanoid = getCharacter()
    if humanoid then pcall(function() humanoid:Move(Vector3.zero, false) end) end
    pcall(function() gui:Destroy() end)
    ENV.__ENTITY_BSS_RUNNING = false
    ENV.__ENTITY_BSS_STOP = nil
end

safeConnect(closeButton.MouseButton1Click, shutdown)
ENV.__ENTITY_BSS_RUNNING = true
ENV.__ENTITY_BSS_STOP = shutdown

toysLoop()
autoConvertLoop()
notify("Loaded — choose a field and enable features")
