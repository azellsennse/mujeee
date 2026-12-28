local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VirtualUser = game:GetService("VirtualUser")
local Workspace = workspace

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
    local t0 = os.clock()
    repeat task.wait() until Players.LocalPlayer or os.clock() - t0 > 10
    LocalPlayer = Players.LocalPlayer
end
if not LocalPlayer then return end

local alive = true
local GEN
if getgenv then
    GEN = (getgenv().__ChopReporterGen or 0) + 1
    getgenv().__ChopReporterGen = GEN
else
    GEN = 1
end
local function running()
    if not alive then return false end
    if getgenv and getgenv().__ChopReporterGen ~= GEN then alive = false return false end
    return true
end

local RELAY = "https://frame.tail7bc394.ts.net/mping?tok=e13579b8db9b405533b0a5a4232f0d75"
local SCAN_X = { 50, 150, 250, 350, 450, 550, 650, 750, 850, 950, 1050, 1150, 1250, 1350, 1450, 1550 }
local SCAN_INTERVAL = 4
local TARGET_MUT = { Astral = true, Divine = true, Glitched = true, Nebula = true }
local TARGET_LIST = { "Astral", "Divine", "Glitched", "Nebula" }
local GIANT_MIN = 1000

local Trees, TreesInst, travelRemote
do
    local ok, t = pcall(function() return require(ReplicatedStorage.EggGame.Trees) end)
    Trees = ok and t or nil
    local egg = ReplicatedStorage:FindFirstChild("EggGame")
    TreesInst = egg and egg:FindFirstChild("Trees")
    local rem = egg and egg:FindFirstChild("Remotes")
    travelRemote = rem and rem:FindFirstChild("Travel")
end

local function char() return LocalPlayer.Character end
local function hrp() local c = char() return c and c:FindFirstChild("HumanoidRootPart") end
local function charPos() local p = hrp() return p and p.Position end
local function homeX()
    local lb = Workspace:FindFirstChild("Lobby")
    local fc = lb and lb:FindFirstChild("ForestCurtain")
    if fc then return fc:GetPivot().Position.X end
    return 91
end

local function post(url, payload)
    local req = (syn and syn.request) or (http and http.request) or http_request or request
        or (fluxus and fluxus.request)
    if not req then return false end
    local ok, res = pcall(req, {
        Url = url,
        Method = "POST",
        Headers = { ["Content-Type"] = "application/json" },
        Body = HttpService:JSONEncode(payload),
    })
    local code = ok and res and (res.StatusCode or res.status_code)
    return code == 200 or code == 204
end

local function hasTargetMut(mut)
    local s = tostring(mut or "")
    if TARGET_MUT[s] then return true end
    for _, name in ipairs(TARGET_LIST) do
        if string.find(s, name, 1, true) then return true end
    end
    return false
end

local function isTarget(mut, giant)
    return hasTargetMut(mut) or (giant or 0) >= GIANT_MIN
end

local function stageText(zone)
    local z = tonumber(zone) or 0
    if z <= 0 then return "Stage ?" end
    local zInfo = Trees and Trees.Zones and Trees.Zones[z]
    local zName = zInfo and zInfo.Name
    return zName and ("Stage " .. z .. " - " .. zName) or ("Stage " .. z)
end

local function labelOf(t)
    local main
    if hasTargetMut(t.mut) then
        main = t.mut .. " " .. t.fruit
        if (t.giant or 0) >= GIANT_MIN then main = main .. (" +%d%%"):format(t.giant) end
    else
        main = ("+%d%% %s"):format(t.giant or 0, t.fruit)
    end
    return main .. " (" .. stageText(t.zone) .. ")"
end

local function fmtClock(sec)
    sec = math.max(0, math.ceil(sec))
    return ("%d:%02d"):format(math.floor(sec / 60), sec % 60)
end

local function resetStatus()
    local ti = TreesInst
    if not ti then return "?" end
    local now = Workspace:GetServerTimeNow()
    if ti:GetAttribute("CurtainClosed") == true then
        local o = ti:GetAttribute("CurtainOpenAt")
        return type(o) == "number" and ("reset (open " .. fmtClock(o - now) .. ")") or "reset"
    end
    local nc = ti:GetAttribute("CurtainNextClose")
    return type(nc) == "number" and fmtClock(nc - now) or "?"
end

local function ping(found)
    local labels, n = {}, 0
    for _, d in pairs(found) do n = n + 1 labels[#labels + 1] = labelOf(d) end
    if n == 0 then return end
    pcall(function()
        post(RELAY, {
            p = game.PlaceId, j = game.JobId, n = table.concat(labels, ", "),
            c = #Players:GetPlayers(), m = Players.MaxPlayers, r = resetStatus(),
        })
    end)
end

local function readTrees(found)
    for _, t in ipairs(CollectionService:GetTagged("FruitTree")) do
        if t:GetAttribute("State") == "Standing" and t:FindFirstChild("HangingFruit") then
            local mut = tostring(t:GetAttribute("Mutation"))
            local giant = tonumber(t:GetAttribute("Giant")) or 0
            if isTarget(mut, giant) then
                local id = tostring(t:GetAttribute("TreeId") or t:GetDebugId())
                found[id] = {
                    fruit = tostring(t:GetAttribute("Fruit")),
                    mut = mut,
                    giant = giant,
                    zone = tonumber(t:GetAttribute("Zone")) or 0,
                }
            end
        end
    end
end

local function forceStream(x)
    task.spawn(function()
        pcall(function() LocalPlayer:RequestStreamAroundAsync(Vector3.new(x, 5, 0), 2) end)
    end)
    task.wait(0.35)
end

local function hideStreamedTrees()
    for _, t in ipairs(CollectionService:GetTagged("FruitTree")) do
        for _, p in ipairs(t:GetDescendants()) do
            if p:IsA("BasePart") and p.Transparency < 1 then
                p.Transparency = 1
                p.CanCollide = false
                p.CastShadow = false
            end
        end
    end
    pcall(function()
        local tr = Workspace:FindFirstChildOfClass("Terrain")
        if tr then tr:Clear() end
    end)
end

local function sweep()
    local found = {}
    readTrees(found)
    for _, x in ipairs(SCAN_X) do
        if not running() then return end
        forceStream(x)
        readTrees(found)
    end
    hideStreamedTrees()
    ping(found)
end

local VIM_OK, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
local function pulseInput()
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton2(Vector2.new())
    end)
    if VIM_OK and VIM then
        pcall(function()
            VIM:SendKeyEvent(true, Enum.KeyCode.Unknown, false, game)
            task.wait(0.05)
            VIM:SendKeyEvent(false, Enum.KeyCode.Unknown, false, game)
        end)
    end
end

local idledConn
idledConn = LocalPlayer.Idled:Connect(function()
    if not running() then if idledConn then idledConn:Disconnect() end return end
    pulseInput()
end)

task.spawn(function()
    while running() do
        task.wait(math.random(65, 110))
        if not running() then break end
        pulseInput()
    end
end)

local function guiFarm()
    if not travelRemote then return false end
    local hx = homeX()
    local function atFarm(p) return p ~= nil and p.X >= hx - 35 and p.X <= hx + 20 end
    for attempt = 1, 3 do
        local before = charPos()
        pcall(function() travelRemote:FireServer("Trees") end)
        local t0 = os.clock()
        repeat
            task.wait(0.08)
            local p = charPos()
            if atFarm(p) or (p and before and (p - before).Magnitude > 20) then break end
        until os.clock() - t0 > 2.5
        task.wait(0.15)
        if atFarm(charPos()) then return true end
        task.wait(1.2)
    end
    return false
end

local function startNoclip()
    local conn
    conn = RunService.Stepped:Connect(function()
        if not running() then if conn then conn:Disconnect() end return end
        local c = char()
        if not c then return end
        for _, part in ipairs(c:GetDescendants()) do
            if part:IsA("BasePart") and part.CanCollide then
                part.CanCollide = false
            end
        end
    end)
end

local platform
local function makePlatform()
    local existing = Workspace:FindFirstChild("ReporterPad")
    if existing then existing:Destroy() end
    local p = charPos() or Vector3.new(homeX(), 5, 0)
    local plat = Instance.new("Part")
    plat.Name = "ReporterPad"
    plat.Anchored = true
    plat.CanCollide = true
    plat.CanTouch = false
    plat.CanQuery = false
    plat.CastShadow = false
    plat.Size = Vector3.new(400, 2, 400)
    plat.CFrame = CFrame.new(p.X, p.Y - 3.5, p.Z)
    plat.Transparency = 1
    plat.Material = Enum.Material.SmoothPlastic
    plat.Parent = Workspace
    return plat
end

local function isTreePart(inst)
    local a = inst
    while a and a ~= Workspace do
        if CollectionService:HasTag(a, "FruitTree") then return true end
        if a.Name == "Trees" then return true end
        a = a.Parent
    end
    return false
end

local function brutalize(desc)
    if not desc or desc == platform then return end
    if isTreePart(desc) then
        if desc:IsA("BasePart") then
            pcall(function()
                desc.Transparency = 1
                desc.CanCollide = false
                desc.CastShadow = false
            end)
        end
        return
    end
    if desc:IsA("Animator") or desc:IsA("AnimationController") then
        pcall(function() desc:Destroy() end)
        return
    end
    local c = char()
    if c and desc:IsDescendantOf(c) then return end
    if desc:IsA("ParticleEmitter") or desc:IsA("Beam") or desc:IsA("Trail")
        or desc:IsA("Fire") or desc:IsA("Smoke") or desc:IsA("Sparkles")
        or desc:IsA("Light") or desc:IsA("PostEffect") or desc:IsA("Texture")
        or desc:IsA("Decal") or desc:IsA("SurfaceAppearance") or desc:IsA("Sound")
        or desc:IsA("Atmosphere") or desc:IsA("Sky")
        or desc:IsA("BillboardGui") or desc:IsA("SurfaceGui") then
        pcall(function() desc:Destroy() end)
        return
    end
    if desc:IsA("BasePart") then
        pcall(function() desc:Destroy() end)
    end
end

local function nukeGui()
    pcall(function()
        local StarterGui = game:GetService("StarterGui")
        StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.All, false)
        pcall(function() StarterGui:SetCore("TopbarEnabled", false) end)
    end)
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not pg then return end
    local function kill(g)
        if g:IsA("ScreenGui") or g:IsA("BillboardGui") or g:IsA("SurfaceGui") then
            pcall(function() g.Enabled = false end)
        end
    end
    for _, g in ipairs(pg:GetChildren()) do kill(g) end
    pg.ChildAdded:Connect(function(g)
        if running() then task.defer(kill, g) end
    end)
end

local function nukeMap()
    platform = makePlatform()
    pcall(function()
        Lighting.GlobalShadows = false
        Lighting.FogEnd = 9e9
        Lighting.Brightness = 0
        for _, ch in ipairs(Lighting:GetChildren()) do
            if ch:IsA("PostEffect") or ch:IsA("Atmosphere") or ch:IsA("Sky") then
                pcall(function() ch:Destroy() end)
            end
        end
    end)
    pcall(function()
        local terrain = Workspace:FindFirstChildOfClass("Terrain")
        if terrain then
            terrain.WaterWaveSize = 0
            terrain.WaterWaveSpeed = 0
            terrain.WaterReflectance = 0
            terrain.WaterTransparency = 1
            terrain.Decoration = false
            terrain:Clear()
        end
    end)
    pcall(function() settings().Rendering.QualityLevel = Enum.QualityLevel.Level01 end)
    for _, d in ipairs(Workspace:GetDescendants()) do brutalize(d) end
    Workspace.DescendantAdded:Connect(function(d)
        if running() then task.defer(brutalize, d) end
    end)
end

LocalPlayer.CharacterAdded:Connect(function()
    if not running() then return end
    task.wait(1.5)
    guiFarm()
    if platform then
        local p = charPos()
        if p then platform.CFrame = CFrame.new(p.X, p.Y - 3.5, p.Z) end
    end
end)

task.spawn(function()
    print("[ChopReporter] execute")
    print("[ChopReporter] step 1: GUI Farm")
    guiFarm()
    print("[ChopReporter] step 2: Deep Scan reporting loop")
    task.spawn(function()
        while running() do
            pcall(sweep)
            task.wait(SCAN_INTERVAL)
        end
    end)
    task.wait(0.5)
    print("[ChopReporter] step 3: Player Collision (noclip)")
    startNoclip()
    task.wait(0.3)
    print("[ChopReporter] step 4: Nuke Map + GUI")
    nukeMap()
    nukeGui()
    print("[ChopReporter] ready: stationary snipe reporter")
end)
-- @MOZEFRAME-EOF@
