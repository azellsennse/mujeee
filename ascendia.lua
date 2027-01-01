-- Xuan • Boss Stick (Ascendia Online)
-- Keeps the character glued to the boss you're fighting so idle knockback/stun
-- can't drag you across the arena. Movement is Humanoid:Move (the game's own
-- walk) re-asserted each frame -- no teleport/CFrame, so nothing for the server
-- to flag. It also auto-parries parryable boss telegraphs and dodges the
-- unparryable ones, both through the game's OWN player actions (Skills.Cast and
-- the Dodge request -- never a raw/exotic remote). It can ping a Discord webhook
-- on Divine+ loot -- carrying the item's realtime market value (the lowest live
-- Crowns/Marks listing, read from the Winter Merchant market) -- by wrapping the
-- game's own ChatController.Notify (a plain table swap, not a metatable/remote
-- hook). Between boss waves it wanders, hops
-- and throws whiff swings at random so the character does not read as an AFK
-- farmer. It can paint a see-through ESP outline + name/level/distance tag over
-- every boss once it is AWAKE -- a boss that spawns dormant (attribute Asleep,
-- the "(Dormant)" nametag) is skipped until it wakes -- all client-side overlay.
-- GUI is skinned from the live game (9-slice window chrome + cloned Settings
-- toggle rows) -- native Ascendia.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local HttpService = game:GetService("HttpService")
local LP = Players.LocalPlayer
local PG = LP:WaitForChild("PlayerGui")

-- hot-reload guard: a re-execute bumps the generation so the previous run's
-- picker loop exits and its RenderStepped mover is disconnected (no stacking).
local HUB = _G.XuanBossStick or {}
_G.XuanBossStick = HUB
HUB.gen = (HUB.gen or 0) + 1
local GEN = HUB.gen
if HUB.renderConn then pcall(function() HUB.renderConn:Disconnect() end) end
if HUB.idledConn then pcall(function() HUB.idledConn:Disconnect() end) end
if HUB.vfxConn then pcall(function() HUB.vfxConn:Disconnect() end) end
if HUB.wkConn then pcall(function() HUB.wkConn:Disconnect() end) end
if HUB.reviveConn then pcall(function() HUB.reviveConn:Disconnect() end) end
if HUB.sprintConn then pcall(function() HUB.sprintConn:Disconnect() end) end
if HUB.wbVfxConn then pcall(function() HUB.wbVfxConn:Disconnect() end) ; HUB.wbVfxConn = nil end
-- Misc engines: drop the old DescendantAdded (FPS boost) + clock loop/overlay so
-- a re-execute never stacks a second effect-stripper or a second black screen.
if HUB.boostAddConn then pcall(function() HUB.boostAddConn:Disconnect() end) end
if HUB.blackConn then pcall(function() HUB.blackConn:Disconnect() end) end
if HUB.blackKeyConn then pcall(function() HUB.blackKeyConn:Disconnect() end) end
if HUB.blackGui then pcall(function() HUB.blackGui:Destroy() end) ; HUB.blackGui = nil end
-- a previous run may have left the sprint key held down (hold-mode); let it up
if HUB.sprintHeld then
    pcall(function()
        game:GetService("VirtualInputManager"):SendKeyEvent(false, HUB.sprintHeldKey or Enum.KeyCode.LeftShift, false, game)
    end)
    HUB.sprintHeld = false
end
-- ESP instances live on across a reload (HUB is in _G); tear down the previous
-- run's highlights/tags so a re-execute never leaves a doubled outline behind.
if HUB.esp then
    for _, o in pairs(HUB.esp) do
        pcall(function() if o.hl then o.hl:Destroy() end if o.bb then o.bb:Destroy() end end)
    end
end
HUB.esp = {}
if HUB.espFolder then pcall(function() HUB.espFolder:Destroy() end) ; HUB.espFolder = nil end

-- ---------------------------------------------------------------- roster
-- Measured from ReplicatedStorage.Modules.Data.Mobs (def.boss == true).
-- id = MobType attribute on the world model; name = displayName; lv = level.
local ROSTER = {
    {id="Lazy",            name="Lazy, The Golem",            lv=11},
    {id="Kodo",            name="Mossback Elder",             lv=15},
    {id="Tyrant",          name="Tyrant",                     lv=19},
    {id="Butcher",         name="Seaside Butcher",            lv=22},
    {id="Moonfang",        name="Moonfang",                   lv=24},
    {id="Vorgath",         name="Vorgath, Tempest of Fire",   lv=36},
    {id="Bramwell",        name="Bramwell the Timber-Crusher",lv=38},
    {id="Vespera",         name="Vespera, the Gloomweaver",   lv=40},
    {id="CairnWarden",     name="The Cairn Warden",           lv=48},
    {id="FireKing",        name="Lord of Cinder",             lv=50},
    {id="RaiderCaptain",   name="The Raider Captain",         lv=52},
    {id="Glacius",         name="Glacius, the Chained Warden",lv=72},
    {id="Vaelrime",        name="Vaelrime",                   lv=80},
    {id="RimefangAlpha",   name="The Rimefang Alpha",         lv=82},
    {id="Yeti",            name="Ulgrim the Frostmane",       lv=90},
    {id="TripleT",         name="Triple T",                   lv=100},
    {id="Tusk",            name="Tusk, the High Orc Shaman",  lv=100},
    {id="Igris",           name="The Crimson Knight",         lv=100},
    {id="Skaldris",        name="Skaldris",                   lv=100},
    {id="Varkesh",         name="Varkesh, the Buried Crown",  lv=120},
    {id="Escanor",         name="Sin of Pride",               lv=125},
    {id="Centaur",         name="Centaur",                    lv=140},
    {id="SunSphinx",       name="Sun Sphinx",                 lv=146},
    {id="Duneworm",        name="Dune Worm",                  lv=150},
    {id="WinterKing",      name="Krampus",                    lv=150},
    {id="Anubis",          name="Anubis",                     lv=160},
    {id="AshenPatriarch",  name="Ashen Patriarch",            lv=165},
    {id="InfernalJailer",  name="Infernal Jailer",            lv=166},
    {id="MinotaurWarlord", name="Minotaur Warlord",           lv=168},
    {id="CinderTyrant",    name="Cinder Tyrant",              lv=170},
    {id="Cerberus",        name="Cerberus",                   lv=200},
    {id="Overlord",        name="Overlord",                   lv=200},
}
local IS_BOSS = {}           -- MobType -> true (fast membership test in the loop)
for _, b in ipairs(ROSTER) do IS_BOSS[b.id] = true end

-- capped (limited-stock) drops. Some bosses carry a drop with a per-server cap
-- (def.drops[*].capped == true, e.g. Escanor/"Sin of Pride" -> Rhitta). The live
-- remaining count is the ReplicatedStorage attribute <itemId>Left; 0 means that
-- item is tapped out on this server (the boss still spawns & drops other things,
-- but not that one). We surface it in the panel's boss rows so you can tell at a
-- glance whether a server still has stock -- WITHOUT waiting for the boss to spawn.
local CAPPED = {}            -- [MobType] = itemId
do
    local RS = game:GetService("ReplicatedStorage")
    -- Requiring the Mobs ModuleScript can fail two different ways right after you
    -- land on a server, and both leave CAPPED empty so the stock readout silently
    -- vanishes: (1) the Data modules may not have replicated yet, and (2) some
    -- executor identities intermittently refuse the require ("Cannot require a
    -- non-RobloxScript module"). A single pcall'd require loses to either. Retry a
    -- handful of times -- on the normal path it succeeds on the first try (no
    -- delay); it only ever waits when the data really isn't ready.
    local Mobs
    for _ = 1, 12 do
        local ok, m = pcall(function()
            return require(RS:WaitForChild("Modules", 5)
                             :WaitForChild("Data", 5)
                             :WaitForChild("Mobs", 5))
        end)
        if ok and type(m) == "table" then Mobs = m ; break end
        task.wait(0.4)
    end
    if Mobs then
        for _, b in ipairs(ROSTER) do
            -- GetByName matches the MobType id (b.id), not the display name.
            local okDef, def = pcall(Mobs.GetByName, b.id)
            if okDef and def and type(def.drops) == "table" then
                for _, drop in ipairs(def.drops) do
                    if type(drop) == "table" and drop.capped and drop.itemId then
                        CAPPED[b.id] = drop.itemId ; break
                    end
                end
            end
        end
    end
end

-- ---------------------------------------------------------------- config
local CFG_FILE = "XuanBossStick.json"
local S = {
    stickOn = false,         -- master; default OFF so nothing moves until asked
    stickDist = 7,           -- studs to hold from the boss (melee hug)
    range = 3000,            -- how far to chase a boss before giving up. Big on
                             -- purpose: a boss across the floor (e.g. 225 studs)
                             -- should be walked toward, not left standing idle.
    antiAfk = true,          -- keep the idle timer from triggering auto-rejoin
    autoParry = false,       -- parry parryable boss telegraphs; default OFF (risky, opt-in)
    autoDodge = false,       -- dodge the unparryable ones; default OFF (risky, opt-in)
    idleActs = false,        -- wander/jump/swing while waiting for a boss; default OFF (moves you, opt-in)
    enabled = {},            -- [MobType] = bool; unset = treated as ON
    webhookOn = false,       -- ping a Discord webhook on Divine+ loot; default OFF (sends data out, opt-in)
    webhookUrl = "",         -- the Discord webhook URL to POST to
    espOn = false,           -- outline bosses once awake; default OFF (client-only visual, opt-in)
    deepScan = false,        -- force-stream far bosses so ESP reaches past the stream radius; default OFF (perf cost, opt-in)
    autoRespawn = false,     -- pick the free Respawn the instant you die; default OFF (opt-in)
    autoSprint = false,      -- keep sprint running while moving; default OFF (opt-in)
    boostFps = false,        -- Misc: strip effects + drop render quality for FPS; default OFF (changes look, opt-in)
    blackScreen = false,     -- Misc: BDM-style black overlay with a live clock + stats; default OFF (opt-in)
    bossAlertOn = true,
    bossHookUrl = "https://discord.com/api/webhooks/1588163769375399998/dVweLBXLXipsvuEX5n06WoSMyW8jeF0-TAK4K1rLwcIVyv671KA3bq_VgSTAUQS5IpsR",
}
local function bossOn(id)
    local v = S.enabled[id]
    return v ~= false        -- default ON unless explicitly turned off
end
local function saveCfg()
    pcall(function()
        if writefile then writefile(CFG_FILE, HttpService:JSONEncode(S)) end
    end)
end
local function loadCfg()
    pcall(function()
        if isfile and isfile(CFG_FILE) and readfile then
            local data = HttpService:JSONDecode(readfile(CFG_FILE))
            if type(data) == "table" then
                if type(data.stickDist) == "number" then S.stickDist = data.stickDist end
                if type(data.range) == "number" then S.range = data.range end
                S.stickOn = data.stickOn and true or false
                if data.antiAfk ~= nil then S.antiAfk = data.antiAfk and true or false end
                if data.autoParry ~= nil then S.autoParry = data.autoParry and true or false end
                if data.autoDodge ~= nil then S.autoDodge = data.autoDodge and true or false end
                if data.idleActs ~= nil then S.idleActs = data.idleActs and true or false end
                if data.webhookOn ~= nil then S.webhookOn = data.webhookOn and true or false end
                if type(data.webhookUrl) == "string" then S.webhookUrl = data.webhookUrl end
                if data.espOn ~= nil then S.espOn = data.espOn and true or false end
                if data.deepScan ~= nil then S.deepScan = data.deepScan and true or false end
                if data.autoRespawn ~= nil then S.autoRespawn = data.autoRespawn and true or false end
                if data.autoSprint ~= nil then S.autoSprint = data.autoSprint and true or false end
                if data.boostFps ~= nil then S.boostFps = data.boostFps and true or false end
                if data.blackScreen ~= nil then S.blackScreen = data.blackScreen and true or false end
                if data.bossAlertOn ~= nil then S.bossAlertOn = data.bossAlertOn and true or false end
                if type(data.bossHookUrl) == "string" and data.bossHookUrl ~= "" then S.bossHookUrl = data.bossHookUrl end
                if type(data.enabled) == "table" then S.enabled = data.enabled end
            end
        end
    end)
end
loadCfg()
-- saveCfg serializes the whole S table, so an older save pins range to its old
-- 170 default -- and there was never a UI to change it, so that value was never
-- a real choice. Lift any such small range to the floor-wide default so a boss
-- across the arena (e.g. 225 studs) gets walked toward instead of left idle.
if (tonumber(S.range) or 0) < 500 then S.range = 3000 ; saveCfg() end

-- ---------------------------------------------------------------- stick loop
-- Movement = Humanoid:Move re-asserted every RenderStepped. That is the same
-- walk the game's own controller drives, so its Walk animation plays (proper
-- walking, not a slide) and the server sees ordinary humanoid locomotion --
-- no teleport/CFrame to flag. MoveTo was tried first but Ascendia's controller
-- zeroes MoveDirection each frame, leaving the body sliding with no animation.
-- While stunned/ragdolled the Humanoid ignores Move; the instant it recovers,
-- the next frame walks it back to the boss.
local function charParts()
    local c = LP.Character
    if not c then return nil end
    local hum = c:FindFirstChildOfClass("Humanoid")
    local hrp = c:FindFirstChild("HumanoidRootPart")
    if hum and hrp and hum.Health > 0 then return hum, hrp end
    return nil
end

local function bossRoot(m)
    return m.PrimaryPart or m:FindFirstChild("HumanoidRootPart") or m:FindFirstChild("Torso")
end

local function nearestBoss(hrp)
    local alive = workspace:FindFirstChild("Alive")
    local mobs = alive and alive:FindFirstChild("Mobs")
    if not mobs then return nil end
    local best, bestD
    for _, m in ipairs(mobs:GetChildren()) do
        if m:IsA("Model") then
            local mt = m:GetAttribute("MobType")
            if mt and IS_BOSS[mt] and bossOn(mt) then
                local h = m:FindFirstChildOfClass("Humanoid")
                local root = bossRoot(m)
                if h and root and h.Health > 0 then
                    local d = (root.Position - hrp.Position).Magnitude
                    if d <= S.range and (not bestD or d < bestD) then
                        best, bestD = root, d
                    end
                end
            end
        end
    end
    return best, bestD
end

local curTarget = "-"        -- for the status line
local curRoot = nil          -- boss part the mover is chasing (refreshed slowly)

-- target picker: cheap, every 0.15s (the mob folder is tiny)
task.spawn(function()
    while _G.XuanBossStick and _G.XuanBossStick.gen == GEN do
        task.wait(0.15)
        if not S.stickOn then curRoot = nil ; curTarget = "-" ; continue end
        local hum, hrp = charParts()
        if not hum then curRoot = nil ; curTarget = "-" ; continue end
        local root = nearestBoss(hrp)
        curRoot = root
        curTarget = (root and root.Parent and (root.Parent:GetAttribute("MobType") or "boss")) or "-"
    end
end)

-- mover: every frame, Move toward the boss so the game's Walk animation plays.
-- When no boss is up and Idle Moves is on, it instead walks toward the current
-- wander goal (set by the idle scheduler below) so the character ambles around.
HUB.renderConn = RunService.RenderStepped:Connect(function()
    if not _G.XuanBossStick or _G.XuanBossStick.gen ~= GEN then return end
    if os.clock() < (HUB.reactPauseUntil or 0) then return end   -- let a parry/dodge play out first
    local hum, hrp = charParts()
    if not hum then return end
    -- sticking to a boss takes priority over everything else
    if S.stickOn and curRoot and curRoot.Parent then
        local flat = Vector3.new(curRoot.Position.X - hrp.Position.X, 0, curRoot.Position.Z - hrp.Position.Z)
        if flat.Magnitude > S.stickDist and flat.Magnitude > 0.1 then
            hum:Move(flat.Unit, false)          -- world-space walk toward the boss
        else
            hum:Move(Vector3.zero, false)       -- close enough: stop and let it idle
        end
        return
    end
    -- idle wander: amble to the scheduler's goal when not fighting a boss
    if S.idleActs and HUB.wanderGoal then
        local g = HUB.wanderGoal
        local flat = Vector3.new(g.X - hrp.Position.X, 0, g.Z - hrp.Position.Z)
        if flat.Magnitude > 2.5 then
            hum:Move(flat.Unit, false)
        else
            hum:Move(Vector3.zero, false)
            HUB.wanderGoal = nil                -- arrived; scheduler picks the next act
        end
    end
end)

-- ---------------------------------------------------------------- anti-AFK
-- Ascendia auto-rejoins once the idle timer fires (Idled -> AutoFarm rejoin),
-- which also feeds the 20-min engine disconnect. We reset that timer with a
-- harmless KEY tap (F13 -- nothing in the game binds it) instead of a mouse
-- click: a synthetic click could land on the Black Screen overlay and wake it,
-- so anti-AFK must never click. Proactive every ~2 min so the timer never nears
-- the threshold, plus a reactive Idled fallback.
local VirtualUser = game:GetService("VirtualUser")
local function afkNudge()
    pcall(function()
        local vim = game:GetService("VirtualInputManager")
        vim:SendKeyEvent(true, Enum.KeyCode.F13, false, game)
        task.wait(0.03)
        vim:SendKeyEvent(false, Enum.KeyCode.F13, false, game)
    end)
end
HUB.idledConn = LP.Idled:Connect(function()
    if S.antiAfk then afkNudge() end
end)
task.spawn(function()
    while _G.XuanBossStick and _G.XuanBossStick.gen == GEN do
        task.wait(120)
        if S.antiAfk then afkNudge() end
    end
end)

-- ---------------------------------------------------------------- idle antics
-- A character frozen in one spot between boss waves reads as an AFK farmer. When
-- Idle Moves is on and no boss is up, it wanders a few studs, hops, and throws a
-- few whiff swings -- all ordinary player actions (Humanoid:Move, a jump, and the
-- SAME VirtualUser left-click a real M1 attack uses, verified to play the swing).
-- Bounded to a small radius of the last fight spot so it never drifts off the
-- boss spawn, and it yields instantly when a boss appears (the mover above wins).
local function idleSwing(rng)
    task.spawn(function()
        local n = 1 + math.floor(rng:NextNumber() * 4)          -- 1-4 swings; consecutive clicks make the game alternate its M1/M2 combo anims
        local cam = workspace.CurrentCamera
        for _ = 1, n do
            if not S.idleActs or (curRoot and curRoot.Parent) or not cam then return end
            pcall(function()
                local c = cam.ViewportSize / 2
                VirtualUser:CaptureController()
                VirtualUser:Button1Down(Vector2.new(c.X, c.Y), cam.CFrame)
                task.wait(0.06 + rng:NextNumber() * 0.06)
                VirtualUser:Button1Up(Vector2.new(c.X, c.Y), cam.CFrame)
            end)
            task.wait(0.2 + rng:NextNumber() * 0.45)            -- uneven combo spacing, not a metronome
        end
    end)
end
task.spawn(function()
    local rng = Random.new()
    local last                                                  -- last act, to avoid a visible rhythm
    while _G.XuanBossStick and _G.XuanBossStick.gen == GEN do
        -- uneven gaps: mostly 1.2-4.5s, with the odd longer "just standing" lull
        local gap = 1.2 + rng:NextNumber() * 3.3
        if rng:NextNumber() < 0.15 then gap = gap + 2 + rng:NextNumber() * 3 end
        task.wait(gap)
        if not S.idleActs then HUB.wanderGoal = nil ; continue end
        local hum, hrp = charParts()
        if not hum then HUB.wanderGoal = nil ; continue end
        if curRoot and curRoot.Parent then                      -- fighting: keep home fresh, don't interfere
            HUB.idleHome = hrp.Position ; HUB.wanderGoal = nil ; continue
        end
        HUB.idleHome = HUB.idleHome or hrp.Position
        -- weighted pick, re-rolled once if it repeats the previous act so two
        -- identical moves rarely land back-to-back (reads more like a person)
        local act
        for _ = 1, 2 do
            local r = rng:NextNumber()
            act = (r < 0.5 and "walk") or (r < 0.72 and "swing") or (r < 0.9 and "jump") or "pause"
            if act ~= last then break end
        end
        last = act
        if act == "walk" then                                   -- amble to a random nearby point
            local ang = rng:NextNumber() * math.pi * 2
            local rad = 5 + rng:NextNumber() * 13               -- 5-18 studs from home
            HUB.wanderGoal = HUB.idleHome + Vector3.new(math.cos(ang) * rad, 0, math.sin(ang) * rad)
            if rng:NextNumber() < 0.35 then pcall(function() hum.Jump = true end) end  -- sometimes hop mid-stroll
        elseif act == "swing" then                              -- a short whiff combo
            HUB.wanderGoal = nil ; idleSwing(rng)
        elseif act == "jump" then                               -- a standing hop
            HUB.wanderGoal = nil ; pcall(function() hum.Jump = true end)
        else                                                    -- stand a beat
            HUB.wanderGoal = nil
        end
    end
end)

-- ---------------------------------------------------------------- boss ESP
-- A see-through Highlight + a name/level/distance tag over every boss in play.
-- Bosses here can SPAWN dormant: the model carries the boolean attribute
-- Asleep=true (measured on the live Shatterstone Skaldris -- it is the exact
-- flag the game's MobIdleHold controller keys its sleep animation off, and the
-- nametag then reads "(Dormant)"). A dormant boss can't be damaged, so its ESP
-- is withheld; the gate is simply `not model:GetAttribute("Asleep")`, re-checked
-- every tick, so the frame the server clears Asleep (the boss wakes) the outline
-- appears. Distance is NOT a gate here (unlike the stick's range) -- the whole
-- point is to see a boss anywhere on the map. The Highlight/tag live under a
-- hidden GUI host, never in workspace, so nothing server-observable changes.
local ESP_FILL    = Color3.fromRGB(255, 196, 64)
local ESP_OUTLINE = Color3.fromRGB(255, 232, 150)
local espNameById, espLvById = {}, {}
for _, b in ipairs(ROSTER) do espNameById[b.id] = b.name ; espLvById[b.id] = b.lv end

-- hidden host for the ESP instances (same flaky-gethui dance as the GUI below)
local function espHost()
    if HUB.espFolder and HUB.espFolder.Parent then return HUB.espFolder end
    local host
    for _ = 1, 5 do
        local ok, h = pcall(function() return (gethui and gethui()) or game:GetService("CoreGui") end)
        if ok and typeof(h) == "Instance" then host = h ; break end
        task.wait(0.05)
    end
    host = host or PG
    local f = Instance.new("Folder") ; f.Name = "XuanBossESP" ; f.Parent = host
    HUB.espFolder = f
    return f
end

HUB.esp = HUB.esp or {}
local function espClear(m)
    local o = HUB.esp[m]
    if o then
        pcall(function() if o.hl then o.hl:Destroy() end end)
        pcall(function() if o.bb then o.bb:Destroy() end end)
        HUB.esp[m] = nil
    end
end
local function espClearAll()
    for m in pairs(HUB.esp) do espClear(m) end
end

-- earns ESP = a known boss, enabled in the panel, alive, and NOT dormant.
local function espEligible(m)
    local mt = m:GetAttribute("MobType")
    if not (mt and IS_BOSS[mt] and bossOn(mt)) then return false, mt end
    if m:GetAttribute("Asleep") then return false, mt end     -- dormant: wait for the wake
    local h = m:FindFirstChildOfClass("Humanoid")
    if not (h and h.Health > 0) then return false, mt end
    return true, mt
end

local function espBuild(m, mt)
    local host = espHost()
    local hl = Instance.new("Highlight")
    hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop        -- show through walls (the ESP point)
    hl.FillColor = ESP_FILL ; hl.FillTransparency = 0.65
    hl.OutlineColor = ESP_OUTLINE ; hl.OutlineTransparency = 0
    hl.Adornee = m ; hl.Parent = host
    local bb = Instance.new("BillboardGui")
    bb.Name = "Tag" ; bb.AlwaysOnTop = true
    bb.Size = UDim2.fromOffset(200, 42)
    bb.StudsOffsetWorldSpace = Vector3.new(0, 5.5, 0)
    bb.Adornee = bossRoot(m) ; bb.Parent = host
    local nameL = Instance.new("TextLabel")
    nameL.BackgroundTransparency = 1 ; nameL.Size = UDim2.new(1, 0, 0.56, 0)
    nameL.Font = Enum.Font.GothamBold ; nameL.TextSize = 15
    nameL.TextColor3 = ESP_OUTLINE ; nameL.TextStrokeTransparency = 0.35
    nameL.Text = espNameById[mt] or mt ; nameL.Parent = bb
    local infoL = Instance.new("TextLabel")
    infoL.BackgroundTransparency = 1 ; infoL.Position = UDim2.new(0, 0, 0.56, 0)
    infoL.Size = UDim2.new(1, 0, 0.44, 0)
    infoL.Font = Enum.Font.GothamSemibold ; infoL.TextSize = 13
    infoL.TextColor3 = Color3.fromRGB(235, 238, 245) ; infoL.TextStrokeTransparency = 0.5
    infoL.Parent = bb
    HUB.esp[m] = { hl = hl, bb = bb, infoL = infoL, mt = mt }
    return HUB.esp[m]
end

-- Deep scan: the map uses StreamingEnabled (target radius ~768). In practice the
-- Alive.Mobs container stays replicated well past that (measured present at ~950-
-- 2900 studs), but at extreme range a boss CAN still stream out and lose its ESP.
-- We force-stream around likely spots so far bosses stay loaded. Three position
-- sources, because roaming bosses and arena bosses behave very differently:
--   * workspace.BossTimerAnchors -- the world-boss arena anchor(s). Measured: ONE
--     Part, for the timed world boss (Escanor). It never streams out, so Escanor
--     shows from anywhere -- but it covers only that one arena.
--   * the last place we saw each boss (cached below). Roaming bosses (Cairn Warden,
--     Raider Captain, ...) have NO anchor and NO position registry, so this is the
--     only thing that keeps them loaded -- and only AFTER we have seen them once.
--   * a ring around the player (in deepStreamTargets) -- a best-effort attempt to
--     pull a roamer we have NOT seen yet into range before we walk onto it.
-- RequestStreamAroundAsync is fire-and-forget: in some executor contexts the call
-- never "returns", so awaiting it would hang the ESP loop.
HUB.bossPos = HUB.bossPos or {}      -- [MobType] = last-known Vector3
local function forceStream(pos)
    task.spawn(function() pcall(function() LP:RequestStreamAroundAsync(pos, 2) end) end)
end
local function deepStreamTargets()
    local pts = {}
    -- the single world-boss arena anchor (measured: BossTimerAnchors holds ONE Part):
    -- the one always-reliable far rescue, which is why Escanor shows from across the
    -- map but a roamer like the Cairn Warden does not.
    local anchors = workspace:FindFirstChild("BossTimerAnchors")
    if anchors then
        for _, a in ipairs(anchors:GetChildren()) do
            if a:IsA("BasePart") then pts[#pts + 1] = a.Position end
        end
    end
    -- every boss we have ever seen (roamers included): keep their last spot loaded
    for _, p in pairs(HUB.bossPos) do pts[#pts + 1] = p end
    -- a ring around us: roaming bosses have no anchor and no position registry (Spawns
    -- is just the player start), so to catch one we have NOT seen yet we ask the server
    -- to load the map out to ~2.2k studs in every direction. Best-effort -- the server
    -- can clamp how far it will replicate, so this widens range, it does not guarantee.
    local _, hrp = charParts()
    if hrp then
        local P = hrp.Position
        for i = 0, 7 do
            local a = i * (math.pi / 4)
            pts[#pts + 1] = P + Vector3.new(math.cos(a) * 2200, 0, math.sin(a) * 2200)
        end
    end
    return pts
end

task.spawn(function()
    while _G.XuanBossStick and _G.XuanBossStick.gen == GEN do
        task.wait(0.25)
        if not S.espOn then espClearAll() ; continue end
        -- force-stream far bosses (throttled; the request is a server round-trip)
        if S.deepScan and (os.clock() - (HUB.lastDeep or 0) > 1.5) then
            HUB.lastDeep = os.clock()
            for _, p in ipairs(deepStreamTargets()) do forceStream(p) end
        end
        local _, hrp = charParts()
        local alive = workspace:FindFirstChild("Alive")
        local mobs = alive and alive:FindFirstChild("Mobs")
        -- drop ESP for anything that left play (gone / dead / dormant again / disabled)
        for m in pairs(HUB.esp) do
            if not (m.Parent and espEligible(m)) then espClear(m) end
        end
        if not mobs then continue end
        for _, m in ipairs(mobs:GetChildren()) do
            if m:IsA("Model") then
                -- Cache the spot of EVERY roster boss we see -- even a dormant one or the
                -- server's lightweight placeholder -- not only the ones that currently earn
                -- an outline. This is what hands a roaming boss deep-scan persistence: once
                -- seen, its last position keeps getting force-streamed, so it stays loaded
                -- (and keeps its ESP) instead of vanishing the moment it drifts out of range.
                local mt0 = m:GetAttribute("MobType")
                if mt0 and IS_BOSS[mt0] then
                    local r0 = bossRoot(m)
                    if r0 then HUB.bossPos[mt0] = r0.Position end
                end
                local ok, mt = espEligible(m)
                if ok then
                    local o = HUB.esp[m] or espBuild(m, mt)
                    local root = bossRoot(m)
                    if o.infoL then
                        local lv = espLvById[mt]
                        local dist = (hrp and root) and math.floor((root.Position - hrp.Position).Magnitude) or nil
                        o.infoL.Text = (lv and ("Lv " .. lv) or "Boss")
                            .. (dist and ("  \xe2\x80\xa2  " .. dist .. "m") or "")
                    end
                end
            end
        end
    end
end)

-- ---------------------------------------------------------------- auto parry / dodge
-- Ascendia bosses telegraph an attack with a ground ring (the "AttackRing" VFX).
-- That payload carries Duration (the windup, in seconds), the hit area (a circle
-- Radius, or a BoxWidth x BoxLength box), Position, and Unparryable. We attach a
-- PASSIVE extra listener to the same NetRay "VFX" event the game's own FX
-- dispatcher reads -- NetRay keeps a list of handlers, so a second one doesn't
-- disturb the game. No metatable hook, no remote spy (both of those are what
-- Ascendia's anti-cheat watches for).
--   strike time = SentAt + Duration.
--   parryable  -> Skills.Cast("Parry")  (the exact call the skill bar makes; the
--                 window is 0.52s so the timing is forgiving)
--   unparryable -> the "Dodge" request  (the exact payload MovementController sends)
-- Both are the player's own normal actions; nothing exotic reaches the server.
-- Default OFF; only the hit area that actually covers us triggers a reaction.
local function setupCombat()
    local okRS, RS = pcall(game.GetService, game, "ReplicatedStorage")
    if not okRS or not RS then return end
    local okS, Skills = pcall(require, RS.Modules.Controllers.Skills)
    local okN, NetRay = pcall(require, RS.Modules.Packages.NetRay)
    if not (okS and Skills and okN and NetRay) then return end
    local vfx = NetRay:GetEvent("VFX")
    if not vfx then return end
    local dodgeReq = select(2, pcall(function()
        return NetRay:RegisterRequestEvent("Dodge", { timeout = 3 })
    end))

    local lastDodge = 0

    local function parryReady()
        local ok, cd = pcall(Skills.GetCooldown, "Parry")
        return ok and (type(cd) ~= "number" or cd <= 0.05)
    end
    local function doParry()
        if not parryReady() then return end
        pcall(Skills.Cast, "Parry")
        HUB.reactPauseUntil = os.clock() + 0.15
    end
    local function doDodge()
        if not dodgeReq then return end
        if os.clock() - lastDodge < 0.6 then return end   -- respect the dodge cooldown
        lastDodge = os.clock()
        pcall(function() dodgeReq:Request({ direction = "S" }) end)   -- back-dodge = clean i-frames
        HUB.reactPauseUntil = os.clock() + 0.4
    end

    -- does this telegraph's hit area actually cover me? (oriented box or circle)
    -- a small margin means we also react when standing just outside the ring,
    -- since the stick loop may still be pulling us into it.
    local function hitsMe(p, hrp)
        local me = hrp.Position
        local cf
        if typeof(p.Frame) == "CFrame" then
            cf = p.Frame
        elseif typeof(p.Position) == "Vector3" then
            cf = CFrame.new(p.Position)
        else
            local m = p.Model
            local r = typeof(m) == "Instance" and m:IsA("Model")
                and (m.PrimaryPart or m:FindFirstChild("HumanoidRootPart"))
            if not r then return false end
            cf = r.CFrame
            if typeof(p.Offset) == "CFrame" then cf = cf * p.Offset end
        end
        local margin = 5
        local bw, bl = tonumber(p.BoxWidth), tonumber(p.BoxLength)
        if bw and bl and bw > 0 and bl > 0 then
            local lp = cf:PointToObjectSpace(me)
            return math.abs(lp.X) <= bw * 0.5 + margin and math.abs(lp.Z) <= bl * 0.5 + margin
        end
        local rad = tonumber(p.Radius)
        if rad and rad > 0 then
            local dx, dz = me.X - cf.Position.X, me.Z - cf.Position.Z
            return (dx * dx + dz * dz) <= (rad + margin) * (rad + margin)
        end
        return false
    end

    HUB.vfxConn = vfx:OnEvent(function(p)
        if not (S.autoParry or S.autoDodge) then return end
        if not _G.XuanBossStick or _G.XuanBossStick.gen ~= GEN then return end
        if type(p) ~= "table" or p.Request ~= "AttackRing" then return end
        local dur = tonumber(p.Duration)
        if not dur or dur <= 0 then return end
        local hum, hrp = charParts()
        if not hum then return end
        if not hitsMe(p, hrp) then return end
        local unparry = p.Unparryable == true
        if unparry and not S.autoDodge then return end
        if (not unparry) and not S.autoParry then return end
        local sentAt = tonumber(p.SentAt) or workspace:GetServerTimeNow()
        local tStrike = sentAt + dur
        local lead = unparry and 0.16 or 0.26          -- fire just before the blow lands
        task.spawn(function()
            local waitFor = tStrike - workspace:GetServerTimeNow() - lead
            if waitFor > 0 then task.wait(waitFor) end
            if not _G.XuanBossStick or _G.XuanBossStick.gen ~= GEN then return end
            if not charParts() then return end
            if unparry then doDodge() else doParry() end
        end)
    end)

    -- WinterKing (Krampus) red-ground AoE -- the "stun + damage" rings/lanes.
    -- These do NOT arrive on the VFX/AttackRing path above: the boss draws them
    -- from ReplicatedStorage.WinterKingFX, which keeps the live danger list on a
    -- plain Lua table (its "Frost" fx object) under fx.red. Each entry is the SAME
    -- geometry the game hit-tests: [2]=center, [3]=circle radius, [4]=lane dir (nil
    -- for a circle), [5]=lane length, [6]/[7]=lane width near/far, [8]=the fx-clock
    -- time it goes live, [1]=the time it expires. We read that list passively (no
    -- hook -- one getgc scan to find the table per boss, then field reads) and
    -- back-dodge just before a zone that covers us goes live. Rides Auto Dodge so
    -- it is opt-in, and shares doDodge's cooldown + reactPause. Measured live: the
    -- telegraph leads the hit by ~0.6 fx-seconds, so 0.22 is a safe dodge lead.
    local WK_LEAD = 0.22
    -- the fx folder is "Winter King <bullet> live"; match on the prefix + its Anchor
    -- child so we never depend on the exact bullet byte.
    local function wkFolder()
        for _, c in ipairs(workspace:GetChildren()) do
            if c:IsA("Folder") and c.Name:sub(1, 11) == "Winter King" then
                local a = c:FindFirstChild("Anchor")
                if a then return a end
            end
        end
        return nil
    end
    local wkFx, wkGrabAt = nil, 0
    HUB.wkConn = RunService.RenderStepped:Connect(function()
        if not S.autoDodge then return end
        if not _G.XuanBossStick or _G.XuanBossStick.gen ~= GEN then return end
        if os.clock() < (HUB.reactPauseUntil or 0) then return end   -- a dodge is already playing out
        local hum, hrp = charParts()
        if not hum then return end
        local anchor = wkFolder()
        if not anchor then wkFx = nil ; return end                   -- no WinterKing fx present
        if type(wkFx) ~= "table" or rawget(wkFx, "closed") or rawget(wkFx, "anchor") ~= anchor then
            if os.clock() - wkGrabAt < 1 then return end             -- throttle the GC scan to 1/s
            wkGrabAt = os.clock()
            wkFx = nil
            local gc = getgc or (debug and debug.getgc)
            if not gc then return end
            local ok, all = pcall(gc, true)
            if not ok then return end
            for _, o in ipairs(all) do
                if type(o) == "table" and rawget(o, "anchor") == anchor and type(rawget(o, "red")) == "table" then
                    wkFx = o ; break
                end
            end
            if not wkFx then return end
        end
        local red = rawget(wkFx, "red") ; local t = rawget(wkFx, "t")
        if type(red) ~= "table" or type(t) ~= "number" then return end
        local px, pz = hrp.Position.X, hrp.Position.Z
        local probe = t + WK_LEAD
        for _, e in ipairs(red) do
            -- not expired, and live by the look-ahead instant (red can hold stale
            -- entries between notes, so the e[1] > t guard is what filters them)
            if type(e) == "table" and e[1] and e[1] > t and e[8] and e[8] <= probe and typeof(e[2]) == "Vector3" then
                local dx, dz = px - e[2].X, pz - e[2].Z
                local inside
                local dir = e[4]
                if dir then
                    local along = dx * dir.X + dz * dir.Z
                    local len = e[5] or 0
                    if along >= -1 and along <= len + 1 then
                        local perp = math.abs(dx * dir.Z - dz * dir.X)
                        local w0, w1 = e[6] or 0, e[7] or 0
                        local w = w0 + (w1 - w0) * math.clamp(len > 0 and along / len or 0, 0, 1)
                        inside = perp <= w + 1
                    end
                else
                    local r = e[3] or 0
                    inside = (dx * dx + dz * dz) <= (r + 1) * (r + 1)
                end
                if inside then doDodge() ; break end
            end
        end
    end)
end
pcall(setupCombat)

-- ------------------------------------------------ auto respawn
-- On death Ascendia shows a "RevivePrompt" ScreenGui with two buttons: Revive
-- (spends Resurrection Crystals) and Respawn (free). Both call the same NetRay
-- request -- Revive:Request({Use = <bool>}) -- where the free Respawn is Use=false
-- and the crystal Revive is Use=true. We watch PlayerGui for that prompt and fire
-- the free one ourselves, i.e. exactly what pressing Respawn does: no crystals
-- spent. The prompt self-closes after ~20s if ignored, so firing promptly matters.
-- Default OFF (opt-in): it is a one-way action, so the user asks for it first.
local function setupRespawn()
    local RS = game:GetService("ReplicatedStorage")
    local okN, NetRay = pcall(require, RS.Modules.Packages.NetRay)
    if not (okN and NetRay) then return end
    local reviveReq = select(2, pcall(function()
        return NetRay:RegisterRequestEvent("Revive", { timeout = 6 })
    end))
    if not reviveReq then return end
    local pg = LP:FindFirstChildOfClass("PlayerGui") or LP:WaitForChild("PlayerGui")
    local function onGui(gui)
        if not S.autoRespawn then return end
        if not (typeof(gui) == "Instance" and gui:IsA("ScreenGui") and gui.Name == "RevivePrompt") then return end
        task.spawn(function()
            task.wait(0.25)                       -- let the prompt settle; a small human-ish beat
            if not S.autoRespawn then return end
            if not gui.Parent then return end     -- already dismissed
            if not _G.XuanBossStick or _G.XuanBossStick.gen ~= GEN then return end
            pcall(function() reviveReq:Request({ Use = false }) end)   -- Use=false = free Respawn
        end)
    end
    HUB.reviveConn = pg.ChildAdded:Connect(onGui)
    for _, g in ipairs(pg:GetChildren()) do onGui(g) end              -- a prompt already open on reload
end
pcall(setupRespawn)

-- ------------------------------------------------ auto sprint
-- Sprint is bound to a key (SprintKey, default LeftShift) and is press-to-run
-- TOGGLE unless Toggle-sprint is off (then hold-to-run). We drive the REAL key
-- through VirtualInputManager -- the exact input a player gives -- so the game's
-- own movement controller flips sprintWanted and the server sees nothing unusual;
-- we never touch its internals (the controller isn't even reachable from here).
-- FreeSprint is on for this account, so a single toggle stays on with no stamina
-- drain. Default OFF (opt-in).
local function setupSprint()
    local okVIM, VIM = pcall(game.GetService, game, "VirtualInputManager")
    if not okVIM or not VIM then return end
    local function keycode()
        local n = LP:GetAttribute("SprintKey")
        local kc = (type(n) == "string") and Enum.KeyCode[n]
        return (typeof(kc) == "EnumItem") and kc or Enum.KeyCode.LeftShift
    end
    local lastTick, lastTap = 0, 0
    HUB.sprintConn = RunService.Heartbeat:Connect(function()
        if not _G.XuanBossStick or _G.XuanBossStick.gen ~= GEN then return end
        local kc = keycode()
        if not S.autoSprint then
            if HUB.sprintHeld then pcall(function() VIM:SendKeyEvent(false, kc, false, game) end) ; HUB.sprintHeld = false end
            return
        end
        if os.clock() - lastTick < 0.2 then return end     -- light throttle; input is not needed every frame
        lastTick = os.clock()
        local hum = charParts()
        if not hum then
            if HUB.sprintHeld then pcall(function() VIM:SendKeyEvent(false, kc, false, game) end) ; HUB.sprintHeld = false end
            return
        end
        local moving = hum.MoveDirection.Magnitude >= 0.1
        if LP:GetAttribute("ToggleSprint") == false then
            -- hold-to-run: key down while moving, up when idle
            if moving and not HUB.sprintHeld then
                pcall(function() VIM:SendKeyEvent(true, kc, false, game) end) ; HUB.sprintHeld = true ; HUB.sprintHeldKey = kc
            elseif (not moving) and HUB.sprintHeld then
                pcall(function() VIM:SendKeyEvent(false, kc, false, game) end) ; HUB.sprintHeld = false
            end
        else
            -- toggle: one tap starts the run; re-tap only if it dropped (death, mount)
            local ch = LP.Character
            local sprinting = ch and ch:GetAttribute("Sprinting") == true
            if moving and not sprinting and os.clock() - lastTap > 1.1 then
                lastTap = os.clock()
                task.spawn(function()
                    pcall(function() VIM:SendKeyEvent(true, kc, false, game) end)
                    task.wait(0.03)
                    pcall(function() VIM:SendKeyEvent(false, kc, false, game) end)
                end)
            end
        end
    end)
end
pcall(setupSprint)

-- ------------------------------------------------ Misc: FPS boost
-- Drop the render-quality setting to its floor and strip the expensive visuals
-- (particles/trails/beams/smoke/fire, post FX, shadows, water detail) so a long
-- boss grind stays smooth. Fully reversible: every value changed is remembered
-- and restored on OFF, and effects that stream in while ON are caught by a
-- DescendantAdded listener. Default OFF -- it changes how the game LOOKS, so the
-- user opts in. Nothing is destroyed; only effect .Enabled / quality is toggled.
local function setupBoost()
    local Lighting = game:GetService("Lighting")
    local saved = { lx = {} }    -- lx[effect] = its previous .Enabled
    local function stripEffect(d)
        pcall(function()
            if d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam")
                or d:IsA("Smoke") or d:IsA("Fire") or d:IsA("Sparkles") then
                d.Enabled = false
            end
        end)
    end
    local function applyOn()
        -- the "drop all graphics from the game settings" part: render-quality floor.
        pcall(function() settings().Rendering.QualityLevel = Enum.QualityLevel.Level01 end)
        pcall(function()
            if saved.shadows == nil then saved.shadows = Lighting.GlobalShadows end
            if saved.fogEnd == nil then saved.fogEnd = Lighting.FogEnd end
            Lighting.GlobalShadows = false
            Lighting.FogEnd = 1e9
            for _, e in ipairs(Lighting:GetDescendants()) do
                if e:IsA("PostEffect") or e:IsA("Atmosphere") or e:IsA("Clouds") then
                    if saved.lx[e] == nil then saved.lx[e] = e.Enabled end
                    e.Enabled = false
                end
            end
        end)
        pcall(function()
            local t = workspace.Terrain
            if not saved.water then
                saved.water = { t.WaterWaveSize, t.WaterWaveSpeed, t.WaterReflectance, t.WaterTransparency }
            end
            t.WaterWaveSize = 0 ; t.WaterWaveSpeed = 0 ; t.WaterReflectance = 0 ; t.WaterTransparency = 0.9
        end)
        pcall(function()
            for _, d in ipairs(workspace:GetDescendants()) do stripEffect(d) end
        end)
        if HUB.boostAddConn then pcall(function() HUB.boostAddConn:Disconnect() end) end
        HUB.boostAddConn = workspace.DescendantAdded:Connect(function(d)
            if _G.XuanBossStick and _G.XuanBossStick.gen == GEN and S.boostFps then stripEffect(d) end
        end)
    end
    local function applyOff()
        pcall(function() settings().Rendering.QualityLevel = Enum.QualityLevel.Automatic end)
        pcall(function()
            if saved.shadows ~= nil then Lighting.GlobalShadows = saved.shadows ; saved.shadows = nil end
            if saved.fogEnd ~= nil then Lighting.FogEnd = saved.fogEnd ; saved.fogEnd = nil end
            for e, prev in pairs(saved.lx) do
                if typeof(e) == "Instance" and e.Parent then pcall(function() e.Enabled = prev end) end
            end
            saved.lx = {}
        end)
        pcall(function()
            if saved.water then
                local t = workspace.Terrain
                t.WaterWaveSize, t.WaterWaveSpeed, t.WaterReflectance, t.WaterTransparency =
                    saved.water[1], saved.water[2], saved.water[3], saved.water[4]
                saved.water = nil
            end
        end)
        if HUB.boostAddConn then pcall(function() HUB.boostAddConn:Disconnect() end) ; HUB.boostAddConn = nil end
        -- emitters already disabled stay off until they respawn; blindly re-enabling
        -- every emitter would wrongly switch on ones the game had purposely kept off.
    end
    HUB.setBoost = function(on) if on then applyOn() else applyOff() end end
    if S.boostFps then HUB.setBoost(true) end    -- re-assert a saved ON after a reload
end
pcall(setupBoost)

-- ------------------------------------------------ Misc: black-screen sleep mode
-- A Black-Desert-Mobile-style "sleep" overlay: a full black screen with a big
-- LOCAL-timezone clock and a few live stats, so the account can grind unattended
-- with the screen dark (and nosy over-the-shoulder stats hidden behind a tap).
-- The bot keeps running underneath -- this only covers the view; movement is
-- VirtualInput/Humanoid, unaffected by a GUI on top. Default OFF, opt-in.
local function setupBlack()
    local function host()
        local h
        pcall(function() h = gethui and gethui() end)
        if typeof(h) ~= "Instance" then pcall(function() h = game:GetService("CoreGui") end) end
        return (typeof(h) == "Instance") and h or PG
    end
    -- read the game's OWN live currency wallet (kept in sync by the menu even when
    -- hidden). Order in the wallet is value-then-name, so the last number seen
    -- before a name label is that currency's amount.
    local function readWallet()
        local out, lastNum = {}, nil
        pcall(function()
            local w = PG.Menu.Holder.Stage.Window.Pages.Inventory.Equipment:FindFirstChild("Wallet")
            if not w then return end
            for _, l in ipairs(w:GetDescendants()) do
                if l:IsA("TextLabel") then
                    local t = l.Text
                    if t == "Marks" or t == "Crowns" or t == "Candys" then
                        out[t] = lastNum or "?"
                    elseif t:match("^[%d,]+$") then
                        lastNum = t
                    end
                end
            end
        end)
        return out
    end
    local function readLevel()
        local v = "?"
        pcall(function()
            local hud = PG:FindFirstChild("HUD")
            local l = hud and hud:FindFirstChild("LevelText", true)
            if l and l:IsA("TextLabel") then v = (l.Text:gsub("^Level%s*", "")) end
        end)
        return v
    end
    -- best-effort inventory rarity tally: count the cells the game has rendered in
    -- the Inventory > Items grid, grouped by a "Rarity" attribute if present.
    -- Returns nil when nothing readable is found (so the UI hides the line rather
    -- than show a fake zero).
    local function rarityTally()
        local counts, any = {}, false
        pcall(function()
            local items = PG.Menu.Holder.Stage.Window.Pages.Inventory:FindFirstChild("Items")
            if not items then return end
            for _, d in ipairs(items:GetDescendants()) do
                local r = d:GetAttribute("Rarity")
                if type(r) == "string" and r ~= "" then
                    counts[r] = (counts[r] or 0) + 1 ; any = true
                end
            end
        end)
        return any and counts or nil
    end

    local statLabels = {}        -- key -> value TextLabel
    local function mkRow(parent, order, key, name)
        local row = Instance.new("Frame")
        row.BackgroundTransparency = 1 ; row.Size = UDim2.new(1, 0, 0, 30)
        row.LayoutOrder = order ; row.Parent = parent
        local k = Instance.new("TextLabel")
        k.BackgroundTransparency = 1 ; k.Size = UDim2.new(0.5, -8, 1, 0)
        k.Position = UDim2.fromOffset(0, 0) ; k.TextXAlignment = Enum.TextXAlignment.Left
        k.Font = Enum.Font.GothamMedium ; k.TextSize = 16
        k.TextColor3 = Color3.fromRGB(150, 156, 168) ; k.Text = name ; k.Parent = row
        local v = Instance.new("TextLabel")
        v.BackgroundTransparency = 1 ; v.Size = UDim2.new(0.5, -8, 1, 0)
        v.Position = UDim2.new(0.5, 8, 0, 0) ; v.TextXAlignment = Enum.TextXAlignment.Right
        v.Font = Enum.Font.GothamBold ; v.TextSize = 17
        v.TextColor3 = Color3.fromRGB(240, 196, 92) ; v.Text = "--" ; v.Parent = row
        statLabels[key] = v
    end

    local clockL, dateL
    -- Images uploaded to Roblox win: an rbxassetid works on ANY executor and after
    -- a rejoin, and is CDN-cached. The workspace-file path only works while the
    -- current executor's workspace actually holds Xuan/<file> (it moved Real->
    -- Potassium once and went blank), so it's just a fallback.
    -- Use the IMAGE asset ids (a PNG upload makes both a Decal wrapper and the
    -- underlying Image; ImageLabel.Image needs the Image one -- the Decal ids
    -- 128604692549393 / 87611369647522 render blank here).
    local ASSET_IDS = {
        ["phoenix.png"] = "rbxassetid://110738126588245",
        ["glow.png"]    = "rbxassetid://107872974129416",
    }
    -- local workspace copy (works only while THIS executor's workspace holds the
    -- file). Used as a fallback until the uploaded rbxassetid clears moderation.
    local function customAssetFile(rel)
        local id
        local ok = pcall(function()
            if type(isfile) == "function" and not isfile("Xuan/" .. rel) then return end
            if type(getcustomasset) == "function" then id = getcustomasset("Xuan/" .. rel)
            elseif type(getsynasset) == "function" then id = getsynasset("Xuan/" .. rel) end
        end)
        return (ok and type(id) == "string") and id or nil
    end
    -- Prefer the uploaded IMAGE rbxassetid (portable + CDN-cached, confirmed to
    -- render in-experience); fall back to the local workspace file only when no id
    -- is mapped. NOTE: IsLoaded reads false in this executor thread even for art
    -- that actually renders, so it is NOT a reliable readiness signal -- trust the
    -- id, don't gate on IsLoaded.
    local function applyAsset(label, rel)
        label.Image = ASSET_IDS[rel] or customAssetFile(rel) or ""
    end

    -- boss roster lookup (id == MobType attribute) so the "farming at" panel can
    -- show a pretty name + level instead of the raw MobType key.
    local bossNameById, bossLvById = {}, {}
    for _, b in ipairs(ROSTER) do bossNameById[b.id] = b.name ; bossLvById[b.id] = b.lv end

    -- shared loot feed: every "You received X!" item is pushed here (see
    -- setupDropAlert.onNotify), independent of the Discord webhook, so the sleep
    -- screen's drop feed fills even with the webhook OFF. Kept on HUB so history
    -- survives a rebuild/reload; capped so it can't grow without bound.
    HUB.dropLog = HUB.dropLog or {}
    HUB.pushDrop = function(name, rarity, color, amount)
        local log = HUB.dropLog
        log[#log + 1] = {
            name   = tostring(name or "?"),
            rarity = rarity and tostring(rarity) or "Drop",
            color  = (typeof(color) == "Color3") and color or Color3.fromRGB(240, 196, 92),
            amount = tonumber(amount) or 1,
        }
        while #log > 14 do table.remove(log, 1) end
        if HUB.blackFeedRender then pcall(HUB.blackFeedRender) end
    end

    local function build()
        if HUB.blackGui and HUB.blackGui.Parent then return HUB.blackGui end
        local g = Instance.new("ScreenGui")
        g.Name = "XuanSleep" ; g.ResetOnSpawn = false ; g.IgnoreGuiInset = true
        g.DisplayOrder = 2000000 ; g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        g.Parent = host()
        -- plain Frame with Active=false: it COVERS the view but does NOT capture
        -- input, so the bot's own clicks (M1 attacks, parry) pass straight through
        -- to the game and keep farming -- and no synthetic click can wake the
        -- overlay by accident. Waking is a deliberate button/key only.
        local GOLD = Color3.fromRGB(240, 196, 92)
        local DIM  = Color3.fromRGB(150, 156, 168)

        -- plain Frame with Active=false: it COVERS the view but does NOT capture
        -- input, so the bot's own clicks (M1 attacks, parry) pass straight through
        -- to the game and keep farming -- and no synthetic click can wake the
        -- overlay by accident. Waking is a deliberate button/key only.
        -- ZIndexBehavior.Sibling: a top-level child and its whole subtree draw above
        -- any sibling with a lower ZIndex, so giving the text/emblem a higher ZIndex
        -- than the character backdrop keeps everything readable without per-label fuss.
        local bg = Instance.new("Frame")
        bg.Name = "BG" ; bg.Active = false
        bg.Size = UDim2.fromScale(1, 1) ; bg.BorderSizePixel = 0
        bg.BackgroundColor3 = Color3.fromRGB(4, 5, 7) ; bg.ZIndex = 1 ; bg.Parent = g
        -- faint top-to-bottom gradient so the void has depth instead of flat black
        local bgGrad = Instance.new("UIGradient")
        bgGrad.Rotation = 90
        bgGrad.Color = ColorSequence.new(Color3.fromRGB(12, 14, 20), Color3.fromRGB(3, 3, 5))
        bgGrad.Parent = bg

        local TS = game:GetService("TweenService")
        -- a tween that ping-pongs forever (RepeatCount -1, Reverses). It lives as
        -- long as the instance does, so it stops for free when the overlay is torn
        -- down -- no manual loop/token to leak.
        local function pulse(obj, props, dur)
            TS:Create(obj, TweenInfo.new(dur, Enum.EasingStyle.Sine,
                Enum.EasingDirection.InOut, -1, true), props):Play()
        end

        -- centered emblem: soft gold glow (radial PNG) behind the phoenix logo
        local emb = Instance.new("Frame")
        emb.Name = "Emblem" ; emb.BackgroundTransparency = 1
        emb.AnchorPoint = Vector2.new(0.5, 0.5)
        emb.Position = UDim2.fromScale(0.5, 0.40)
        emb.Size = UDim2.fromOffset(230, 230)
        emb.ZIndex = 3 ; emb.Parent = bg
        do
            local gl = Instance.new("ImageLabel")
            gl.Name = "Glow" ; gl.BackgroundTransparency = 1
            gl.AnchorPoint = Vector2.new(0.5, 0.5)
            gl.Position = UDim2.fromScale(0.5, 0.5)
            gl.Size = UDim2.fromScale(2.0, 2.0)      -- glow spills well past the logo
            gl.ImageTransparency = 0.30
            gl.ZIndex = 3 ; gl.Parent = emb
            applyAsset(gl, "glow.png")
            -- the phoenix stays still (user wants a loading-style spinner, not a
            -- floating logo); only a faint brightness flicker on the glow.
            pulse(gl, { ImageTransparency = 0.18 }, 2.2)
        end
        do
            local pe = Instance.new("ImageLabel")
            pe.Name = "Phoenix" ; pe.BackgroundTransparency = 1
            pe.AnchorPoint = Vector2.new(0.5, 0.5)
            pe.Position = UDim2.fromScale(0.5, 0.5)
            pe.Size = UDim2.fromScale(1, 1)
            pe.ScaleType = Enum.ScaleType.Fit
            pe.ZIndex = 4 ; pe.Parent = emb
            applyAsset(pe, "phoenix.png")
        end
        -- BDM-style sleep-mode loader: a glowing ember orbits the emblem on a faint
        -- ring (like the red dot circling the sword). One invisible frame holds the
        -- dots and spins forever; the dots ride around with it, and a short tail of
        -- smaller/fainter dots behind the lead ember fakes the comet trail.
        do
            local ring = Instance.new("Frame")
            ring.Name = "Ring" ; ring.BackgroundTransparency = 1
            ring.AnchorPoint = Vector2.new(0.5, 0.5)
            ring.Position = UDim2.fromScale(0.5, 0.5)
            ring.Size = UDim2.fromScale(1.2, 1.2)
            ring.ZIndex = 3 ; ring.Parent = emb
            Instance.new("UICorner", ring).CornerRadius = UDim.new(1, 0)
            local rs = Instance.new("UIStroke")
            rs.Color = Color3.fromRGB(255, 96, 60) ; rs.Thickness = 1.5
            rs.Transparency = 0.74 ; rs.Parent = ring

            local orbit = Instance.new("Frame")
            orbit.Name = "Orbit" ; orbit.BackgroundTransparency = 1
            orbit.AnchorPoint = Vector2.new(0.5, 0.5)
            orbit.Position = UDim2.fromScale(0.5, 0.5)
            orbit.Size = UDim2.fromScale(1.2, 1.2)
            orbit.ZIndex = 6 ; orbit.Parent = emb
            -- {angle behind lead (deg), size px, transparency}
            local comet = { {0, 30, 0.05}, {-12, 23, 0.36}, {-24, 16, 0.58}, {-36, 11, 0.76} }
            for _, c in ipairs(comet) do
                local a, sz, tr = math.rad(c[1]), c[2], c[3]
                local dot = Instance.new("ImageLabel")
                dot.BackgroundTransparency = 1
                dot.AnchorPoint = Vector2.new(0.5, 0.5)
                -- place on the ring: angle 0 = top, measured clockwise
                dot.Position = UDim2.fromScale(0.5 + 0.5 * math.sin(a), 0.5 - 0.5 * math.cos(a))
                dot.Size = UDim2.fromOffset(sz, sz)
                dot.ImageColor3 = Color3.fromRGB(255, 120, 64)
                dot.ImageTransparency = tr
                dot.ZIndex = 6 ; dot.Parent = orbit
                applyAsset(dot, "glow.png")      -- radial PNG = soft ember dot
            end
            -- continuous clockwise spin; no reverse so 360==0 loops seamlessly
            TS:Create(orbit, TweenInfo.new(2.6, Enum.EasingStyle.Linear,
                Enum.EasingDirection.InOut, -1, false), { Rotation = 360 }):Play()
        end

        -- clock + date (top, above the emblem)
        local clockFrame = Instance.new("Frame")
        clockFrame.BackgroundTransparency = 1
        clockFrame.AnchorPoint = Vector2.new(0.5, 0)
        clockFrame.Position = UDim2.fromScale(0.5, 0.065)
        clockFrame.Size = UDim2.fromScale(0.52, 0.12)
        clockFrame.ZIndex = 5 ; clockFrame.Parent = bg
        clockL = Instance.new("TextLabel")
        clockL.BackgroundTransparency = 1 ; clockL.Size = UDim2.fromScale(1, 1)
        clockL.Font = Enum.Font.GothamBlack ; clockL.TextScaled = true
        clockL.TextColor3 = Color3.fromRGB(244, 246, 234) ; clockL.Text = "--:--"
        clockL.ZIndex = 5 ; clockL.Parent = clockFrame
        dateL = Instance.new("TextLabel")
        dateL.BackgroundTransparency = 1
        dateL.AnchorPoint = Vector2.new(0.5, 0)
        dateL.Position = UDim2.fromScale(0.5, 0.185)
        dateL.Size = UDim2.fromScale(0.7, 0.028)
        dateL.Font = Enum.Font.GothamMedium ; dateL.TextScaled = true
        dateL.TextColor3 = DIM ; dateL.Text = "" ; dateL.ZIndex = 5 ; dateL.Parent = bg
        local subL = Instance.new("TextLabel")
        subL.BackgroundTransparency = 1
        subL.AnchorPoint = Vector2.new(0.5, 0)
        subL.Position = UDim2.fromScale(0.5, 0.555)
        subL.Size = UDim2.fromScale(0.8, 0.03)
        subL.Font = Enum.Font.GothamBold ; subL.TextSize = 16
        subL.TextColor3 = GOLD
        subL.Text = "Sleep Mode   \xE2\x80\xA2   Xuan is still grinding"
        subL.ZIndex = 5 ; subL.Parent = bg

        -- stat panel (centered column under the emblem)
        local panel = Instance.new("Frame")
        panel.Name = "Stats" ; panel.BackgroundTransparency = 1
        panel.AnchorPoint = Vector2.new(0.5, 0)
        panel.Position = UDim2.fromScale(0.5, 0.605)
        panel.Size = UDim2.fromOffset(330, 260)
        panel.ZIndex = 5 ; panel.Parent = bg
        local pl = Instance.new("UIListLayout")
        pl.Padding = UDim.new(0, 4) ; pl.SortOrder = Enum.SortOrder.LayoutOrder
        pl.HorizontalAlignment = Enum.HorizontalAlignment.Center ; pl.Parent = panel
        mkRow(panel, 1, "Level", "Level")
        mkRow(panel, 2, "Marks", "Marks")
        mkRow(panel, 3, "Crowns", "Crowns")
        mkRow(panel, 4, "Candys", "Candys")
        mkRow(panel, 5, "Race", "Race")
        mkRow(panel, 6, "Blessing", "Blessing")
        mkRow(panel, 7, "Guild", "Guild")
        -- rarity line is created lazily on first successful tally (see update)
        HUB.blackRarityParent = panel

        -- ---- red zone: which boss we're AFK-farming (bottom-left corner) ----
        local bossBox = Instance.new("Frame")
        bossBox.Name = "BossBox" ; bossBox.AnchorPoint = Vector2.new(0, 1)
        bossBox.Position = UDim2.fromScale(0.018, 0.955)
        bossBox.Size = UDim2.fromOffset(310, 92)
        bossBox.BackgroundColor3 = Color3.fromRGB(14, 13, 10)
        bossBox.BackgroundTransparency = 0.18 ; bossBox.BorderSizePixel = 0
        bossBox.ZIndex = 5 ; bossBox.Parent = bg
        Instance.new("UICorner", bossBox).CornerRadius = UDim.new(0, 12)
        local bbStroke = Instance.new("UIStroke")
        bbStroke.Color = GOLD ; bbStroke.Thickness = 1 ; bbStroke.Transparency = 0.5
        bbStroke.Parent = bossBox
        local bbPad = Instance.new("UIPadding")
        bbPad.PaddingLeft = UDim.new(0, 14) ; bbPad.PaddingRight = UDim.new(0, 12)
        bbPad.PaddingTop = UDim.new(0, 10) ; bbPad.Parent = bossBox
        local bbTitle = Instance.new("TextLabel")
        bbTitle.BackgroundTransparency = 1 ; bbTitle.Size = UDim2.new(1, 0, 0, 16)
        bbTitle.TextXAlignment = Enum.TextXAlignment.Left
        bbTitle.Font = Enum.Font.GothamBold ; bbTitle.TextSize = 12
        bbTitle.TextColor3 = DIM ; bbTitle.Text = "FARMING AT"
        bbTitle.ZIndex = 5 ; bbTitle.Parent = bossBox
        local bossNameL = Instance.new("TextLabel")
        bossNameL.BackgroundTransparency = 1 ; bossNameL.Position = UDim2.fromOffset(0, 20)
        bossNameL.Size = UDim2.new(1, 0, 0, 26)
        bossNameL.TextXAlignment = Enum.TextXAlignment.Left
        bossNameL.TextTruncate = Enum.TextTruncate.AtEnd
        bossNameL.Font = Enum.Font.GothamBlack ; bossNameL.TextSize = 20
        bossNameL.TextColor3 = GOLD ; bossNameL.Text = "Idle"
        bossNameL.ZIndex = 5 ; bossNameL.Parent = bossBox
        local bossSubL = Instance.new("TextLabel")
        bossSubL.BackgroundTransparency = 1 ; bossSubL.Position = UDim2.fromOffset(0, 48)
        bossSubL.Size = UDim2.new(1, 0, 0, 16)
        bossSubL.TextXAlignment = Enum.TextXAlignment.Left
        bossSubL.Font = Enum.Font.GothamMedium ; bossSubL.TextSize = 13
        bossSubL.TextColor3 = DIM ; bossSubL.Text = "Stick is off"
        bossSubL.ZIndex = 5 ; bossSubL.Parent = bossBox
        HUB.blackBossName, HUB.blackBossSub = bossNameL, bossSubL

        -- ---- green zone: live chest/loot drop feed (right edge) ----
        local feed = Instance.new("Frame")
        feed.Name = "DropFeed" ; feed.BackgroundTransparency = 1
        feed.AnchorPoint = Vector2.new(1, 0)
        feed.Position = UDim2.fromScale(0.982, 0.085)
        feed.Size = UDim2.fromScale(0.215, 0.82)
        feed.ZIndex = 5 ; feed.Parent = bg
        local feedTitle = Instance.new("TextLabel")
        feedTitle.BackgroundTransparency = 1 ; feedTitle.Size = UDim2.new(1, 0, 0, 20)
        feedTitle.TextXAlignment = Enum.TextXAlignment.Right
        feedTitle.Font = Enum.Font.GothamBold ; feedTitle.TextSize = 13
        feedTitle.TextColor3 = GOLD ; feedTitle.Text = "RECENT DROPS"
        feedTitle.ZIndex = 5 ; feedTitle.Parent = feed
        local feedList = Instance.new("Frame")
        feedList.Name = "List" ; feedList.BackgroundTransparency = 1
        feedList.Position = UDim2.fromOffset(0, 28)
        feedList.Size = UDim2.new(1, 0, 1, -28)
        feedList.ZIndex = 5 ; feedList.Parent = feed
        local fl = Instance.new("UIListLayout")
        fl.Padding = UDim.new(0, 7) ; fl.SortOrder = Enum.SortOrder.LayoutOrder
        fl.HorizontalAlignment = Enum.HorizontalAlignment.Right ; fl.Parent = feedList

        -- build one loot card (mirrors the game's "LEGENDARY / You received X!" banner)
        local function feedCard(entry, order)
            local card = Instance.new("Frame")
            card.Size = UDim2.new(1, 0, 0, 50)
            card.BackgroundColor3 = Color3.fromRGB(15, 15, 19)
            card.BackgroundTransparency = 0.12 ; card.BorderSizePixel = 0
            card.LayoutOrder = order ; card.ZIndex = 5 ; card.Parent = feedList
            Instance.new("UICorner", card).CornerRadius = UDim.new(0, 8)
            local stripe = Instance.new("Frame")        -- rarity-coloured left edge
            stripe.Size = UDim2.new(0, 4, 1, 0) ; stripe.BorderSizePixel = 0
            stripe.BackgroundColor3 = entry.color ; stripe.ZIndex = 6 ; stripe.Parent = card
            local rar = Instance.new("TextLabel")
            rar.BackgroundTransparency = 1 ; rar.Position = UDim2.fromOffset(14, 6)
            rar.Size = UDim2.new(1, -20, 0, 14)
            rar.TextXAlignment = Enum.TextXAlignment.Left
            rar.Font = Enum.Font.GothamBlack ; rar.TextSize = 11
            rar.TextColor3 = entry.color ; rar.Text = string.upper(entry.rarity)
            rar.ZIndex = 6 ; rar.Parent = card
            local nm = Instance.new("TextLabel")
            nm.BackgroundTransparency = 1 ; nm.Position = UDim2.fromOffset(14, 22)
            nm.Size = UDim2.new(1, -20, 0, 22)
            nm.TextXAlignment = Enum.TextXAlignment.Left ; nm.TextTruncate = Enum.TextTruncate.AtEnd
            nm.Font = Enum.Font.GothamBold ; nm.TextSize = 14
            nm.TextColor3 = Color3.fromRGB(236, 238, 244)
            nm.Text = entry.name .. (entry.amount > 1 and ("  x" .. entry.amount) or "")
            nm.ZIndex = 6 ; nm.Parent = card
        end
        -- redraw the feed from the shared log, newest at the top (~8 fit on screen)
        HUB.blackFeedRender = function()
            if not feedList or not feedList.Parent then return end
            for _, c in ipairs(feedList:GetChildren()) do
                if c:IsA("Frame") then c:Destroy() end
            end
            local log = HUB.dropLog or {}
            local shown = 0
            for i = #log, 1, -1 do
                shown = shown + 1
                feedCard(log[i], shown)
                if shown >= 8 then break end
            end
        end
        HUB.blackFeedRender()

        local function doWake()
            S.blackScreen = false ; saveCfg()
            if HUB.setBlack then HUB.setBlack(false) end
            if HUB.blackSync then pcall(HUB.blackSync, false) end   -- flip the Misc toggle
        end
        -- a DEDICATED wake button (only this captures clicks, so the bot's own
        -- attack/anti-AFK inputs never dismiss the overlay). It's wide and low so
        -- it's easy to hit on a phone, but nothing else on the screen wakes it.
        local wake = Instance.new("TextButton")
        wake.Name = "Wake" ; wake.AutoButtonColor = false
        wake.AnchorPoint = Vector2.new(0.5, 1)
        wake.Position = UDim2.fromScale(0.5, 0.95)
        wake.Size = UDim2.fromOffset(240, 46)
        wake.BackgroundColor3 = Color3.fromRGB(18, 20, 26)
        wake.BackgroundTransparency = 0.25 ; wake.BorderSizePixel = 0
        wake.Font = Enum.Font.GothamBold ; wake.TextSize = 16
        wake.TextColor3 = Color3.fromRGB(230, 234, 242)
        wake.Text = "Tap to wake"
        wake.ZIndex = 6 ; wake.Parent = bg
        Instance.new("UICorner", wake).CornerRadius = UDim.new(0, 10)
        local wStroke = Instance.new("UIStroke")
        wStroke.Color = Color3.fromRGB(90, 96, 110) ; wStroke.Thickness = 1.2
        wStroke.Transparency = 0.2 ; wStroke.Parent = wake
        wake.MouseButton1Click:Connect(doWake)
        -- also wake on Backspace (a key the game doesn't use for actions)
        if HUB.blackKeyConn then pcall(function() HUB.blackKeyConn:Disconnect() end) end
        HUB.blackKeyConn = game:GetService("UserInputService").InputBegan:Connect(function(io, gpe)
            if gpe then return end
            if io.KeyCode == Enum.KeyCode.Backspace and HUB.blackGui and HUB.blackGui.Enabled then doWake() end
        end)

        HUB.blackGui = g
        return g
    end

    local function update()
        if not HUB.blackGui then return end
        pcall(function()
            local now = os.date("*t")               -- LOCAL time (no "!" = local tz)
            clockL.Text = string.format("%02d:%02d", now.hour, now.min)
            dateL.Text = os.date("%A, %d %B %Y")     -- e.g. "Monday, 29 December 2025"
        end)
        pcall(function()
            local w = readWallet()
            if statLabels.Level then statLabels.Level.Text = readLevel() end
            if statLabels.Marks then statLabels.Marks.Text = w.Marks or "--" end
            if statLabels.Crowns then statLabels.Crowns.Text = w.Crowns or "--" end
            if statLabels.Candys then statLabels.Candys.Text = w.Candys or "--" end
            if statLabels.Race then statLabels.Race.Text = tostring(LP:GetAttribute("Race") or "--") end
            if statLabels.Blessing then statLabels.Blessing.Text = tostring(LP:GetAttribute("Blessing") or "--") end
            if statLabels.Guild then statLabels.Guild.Text = tostring(LP:GetAttribute("GuildName") or "--") end
        end)
        pcall(function()
            local t = rarityTally()
            if t and HUB.blackRarityParent and not statLabels.__rarity then
                local parts = {}
                for r, n in pairs(t) do parts[#parts + 1] = r .. " " .. n end
                mkRow(HUB.blackRarityParent, 8, "__rarity", "Items")
                statLabels.__rarity.Text = table.concat(parts, "  ")
            end
        end)
        pcall(function()
            -- red zone: current AFK boss. curTarget is the live MobType the stick is
            -- glued to ("-" when the stick is off / not on a boss).
            if not HUB.blackBossName then return end
            local id = curTarget
            if not S.stickOn or not id or id == "-" then
                HUB.blackBossName.Text = "Idle"
                HUB.blackBossSub.Text = "Stick is off"
            else
                HUB.blackBossName.Text = bossNameById[id] or id
                local lv = bossLvById[id]
                HUB.blackBossSub.Text = lv and ("Level " .. lv) or "Farming"
            end
        end)
    end

    HUB.setBlack = function(on)
        if on then
            local g = build() ; g.Enabled = true
            update()
            local tok = {} ; HUB.blackTok = tok
            task.spawn(function()
                while _G.XuanBossStick and _G.XuanBossStick.gen == GEN and HUB.blackTok == tok and S.blackScreen do
                    update() ; task.wait(1)
                end
            end)
        else
            HUB.blackTok = {}      -- invalidate the running loop
            if HUB.blackGui then HUB.blackGui.Enabled = false end
        end
    end
    if S.blackScreen then HUB.setBlack(true) end   -- re-assert a saved ON after a reload
end
pcall(setupBlack)

-- ------------------------------------------------ Divine+ loot webhook
-- When the LOCAL player picks up a Divine-tier-or-higher item, POST a Discord
-- embed. We wrap ChatController.Notify -- the game's own notice dispatcher that
-- renders "You received X!" -- which is a plain table-field swap, NOT a
-- metatable/remote hook, so nothing the server can observe changes. Measured:
-- a personal pickup arrives as Kind=="Item" with {ItemId,Category,Amount};
-- "Announcement" is OTHER players' drops (excluded). Divine+ = Rarities tier
-- >= Divine's (Divine 5, Mythic 6, Sacred Treasure 7, Secret 8 -- Mythic ranks
-- ABOVE Divine here, so a numeric tier gate, not a name list, is correct).
local function setupDropAlert()
    local RS = game:GetService("ReplicatedStorage")
    local Rarities = require(RS.Modules.Data.Rarities)
    local Data = RS.Modules.Data
    local DIVINE_TIER = (Rarities.Info.Divine and Rarities.Info.Divine.Tier) or 5
    local nameById = {}
    for _, b in ipairs(ROSTER) do nameById[b.id] = b.name end

    -- realtime market value. The Winter Merchant market is one NetRay request
    -- "Market"; Action="Listings" with an ItemId returns EVERY current listing
    -- for that item in a single reply (measured: 52 rows unpaged) plus Sold-today.
    -- We take the lowest Crowns and lowest Marks -- the "From X" the market shows.
    -- Same request the market tab fires, so nothing exotic reaches the server.
    local NetRay = require(RS.Modules.Packages.NetRay)
    local marketReq
    pcall(function() marketReq = NetRay:RegisterRequestEvent("Market", { timeout = 20 }) end)
    local function commas(n)
        local s = tostring(math.floor(tonumber(n) or 0))
        local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
        return (out:gsub("^,", ""))
    end
    -- cb(info) where info = {crowns,marks,sold,listed} when listings exist, or
    -- false when the item has none, or nil when the lookup could not run. Cached
    -- ~45s per item so a burst of the same drop never re-hits the remote.
    local marketCache = {}
    local function marketLookup(itemId, cb)
        if not (marketReq and itemId) then return cb(nil) end
        local c = marketCache[itemId]
        if c and os.clock() - c.at < 45 then return cb(c.info) end
        local done = false
        local function finish(info)
            if done then return end
            done = true
            marketCache[itemId] = { at = os.clock(), info = info }
            cb(info)
        end
        local ok, pr = pcall(function()
            return marketReq:Request({ Action = "Listings", ItemId = itemId })
        end)
        if not ok or not pr then return finish(nil) end
        pr:andThen(function(r)
            if type(r) ~= "table" or type(r.Listings) ~= "table" then return finish(nil) end
            if #r.Listings == 0 then return finish(false) end     -- item exists but nothing for sale
            local minC, minM
            for _, it in ipairs(r.Listings) do
                if it.Price then
                    if it.Currency == "Crowns" then minC = math.min(minC or math.huge, it.Price)
                    elseif it.Currency == "Marks" then minM = math.min(minM or math.huge, it.Price) end
                end
            end
            finish({ crowns = minC, marks = minM, sold = r.Sold, listed = #r.Listings })
        end):catch(function() finish(nil) end)
        task.delay(8, function() finish(nil) end)                 -- never let the alert hang on the remote
    end

    -- display name + raw item data (mirrors ChatController.getItemData: a
    -- category folder holds per-rarity submodules keyed by ItemId).
    local function itemData(cat, id)
        if not cat or not id then return nil end
        local folder = Data:FindFirstChild(cat)
        if not folder then return nil end
        for _, child in ipairs(folder:GetChildren()) do
            local ok, t = pcall(require, child)
            if ok and type(t) == "table" and type(t[id]) == "table" then return t[id] end
        end
        local ok, t = pcall(require, folder)   -- fallback: some categories are flat
        if ok and type(t) == "table" and type(t[id]) == "table" then return t[id] end
        return nil
    end

    -- Discord can't fetch rbxassetid; the thumbnail CDN rasterises an image asset
    -- to PNG. Weapons have no flat icon (rendered as 3D viewport models) -> no thumb.
    local function thumbUrl(d)
        if type(d) ~= "table" then return nil end
        for _, k in ipairs({ "Icon", "Image", "Thumbnail", "ImageId", "IconId" }) do
            local v = d[k]
            if type(v) == "string" then
                local num = v:match("rbxassetid://(%d+)") or v:match("^(%d+)$")
                if num then
                    return "https://www.roblox.com/asset-thumbnail/image?assetId=" .. num
                        .. "&width=150&height=150&format=png"
                end
            end
        end
        return nil
    end

    local function rgbInt(c)
        if typeof(c) ~= "Color3" then return 3447003 end
        return math.floor(c.R * 255) * 65536 + math.floor(c.G * 255) * 256 + math.floor(c.B * 255)
    end

    -- fire-and-forget POST; never blocks the game loop, every failure swallowed.
    -- market: table {crowns,marks,sold,listed} = listed; false = no listings;
    -- nil = market lookup off/unavailable (field omitted).
    local function post(url, itemName, rarityName, amount, info, d, source, market)
        local req = request or http_request
        if not req then return false, "no http function" end
        if type(url) ~= "string" or not url:match("^https://") then return false, "bad url" end
        local src = nameById[source] or (source and source ~= "-" and source) or "Ascendia"
        local embed = {
            title = "💎 " .. (rarityName or "Divine") .. " drop!",
            description = "**" .. itemName .. "**" .. (amount and amount > 1 and ("  x" .. amount) or ""),
            color = rgbInt(info and info.Color),
            fields = {
                { name = "Rarity",    value = rarityName or "?", inline = true },
                { name = "Account",   value = LP.Name,           inline = true },
                { name = "Boss/Area", value = src,               inline = true },
            },
            footer = { text = "Xuan \xe2\x80\xa2 Boss Stick" },
            timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
        }
        -- realtime market value (lowest live listing), when looked up
        if type(market) == "table" and (market.crowns or market.marks) then
            local parts = {}
            if market.crowns then parts[#parts + 1] = commas(market.crowns) .. " Crowns" end
            if market.marks  then parts[#parts + 1] = commas(market.marks)  .. " Marks"  end
            local extra = ""
            if market.listed then
                extra = "\n_" .. market.listed .. " listed"
                    .. (market.sold and (" \xe2\x80\xa2 " .. commas(market.sold) .. " sold today") or "") .. "_"
            end
            embed.fields[#embed.fields + 1] =
                { name = "Market value (from)", value = table.concat(parts, "  /  ") .. extra, inline = false }
        elseif market == false then
            embed.fields[#embed.fields + 1] =
                { name = "Market value", value = "No active listings", inline = false }
        end
        local turl = thumbUrl(d)
        if turl then embed.thumbnail = { url = turl } end
        HUB.lastEmbed = embed    -- keep the last payload for inspection/debug
        local body = HttpService:JSONEncode({ username = "Xuan Drop Alert", embeds = { embed } })
        task.spawn(function()
            pcall(function()
                req({ Url = url, Method = "POST",
                      Headers = { ["Content-Type"] = "application/json" }, Body = body })
            end)
        end)
        return true
    end

    -- live handler, re-bound every load so it reads the CURRENT S and GEN.
    HUB.onNotify = function(data)
        -- feed capture: every "You received X!" item is pushed to the sleep-screen
        -- loot feed, independent of (and BEFORE) the Discord webhook gate, so the
        -- feed fills even with the webhook off. Own short dedup: a stack can Notify
        -- twice. The inner `return` only skips the push, not the webhook below.
        if type(data) == "table" and data.Kind == "Item" and data.ItemId and HUB.pushDrop then
            pcall(function()
                local now = os.clock()
                HUB.lastFeed = HUB.lastFeed or {}
                if HUB.lastFeed[data.ItemId] and now - HUB.lastFeed[data.ItemId] < 4 then return end
                HUB.lastFeed[data.ItemId] = now
                local _, rn2 = Rarities.FindItem(data.ItemId)
                local info2 = rn2 and Rarities.Info[rn2]
                local d2 = itemData(data.Category, data.ItemId)
                HUB.pushDrop((d2 and d2.DisplayName) or data.ItemId, rn2, info2 and info2.Color, data.Amount or 1)
            end)
        end
        if not S.webhookOn then return end
        if type(data) ~= "table" or data.Kind ~= "Item" or not data.ItemId then return end
        local _, rn = Rarities.FindItem(data.ItemId)
        local info = rn and Rarities.Info[rn]
        if not info or not info.Tier or info.Tier < DIVINE_TIER then return end
        local now = os.clock()                       -- dedup one stack fired twice
        HUB.lastDrop = HUB.lastDrop or {}
        if HUB.lastDrop[data.ItemId] and now - HUB.lastDrop[data.ItemId] < 6 then return end
        HUB.lastDrop[data.ItemId] = now
        local d = itemData(data.Category, data.ItemId)
        local name, amount, src = (d and d.DisplayName) or data.ItemId, data.Amount or 1, curTarget
        -- market value is part of the alert now: look the price up first, then post
        -- with it (adds a beat of latency, fine for a loot ping). marketLookup always
        -- calls back -- table when listed, false when none, nil if it couldn't run.
        marketLookup(data.ItemId, function(mi)
            post(S.webhookUrl, name, rn, amount, info, d, src, mi)
        end)
    end

    -- the panel "Test" button calls this to prove the webhook URL works.
    HUB.sendTest = function()
        if type(S.webhookUrl) ~= "string" or not S.webhookUrl:match("^https://") then
            return false, "Paste a valid https webhook URL first"
        end
        return post(S.webhookUrl, "Test Item (Xuan)", "Divine", 1, Rarities.Info.Divine, nil, curTarget)
    end

    -- install the wrapper ONCE; it forwards to HUB.onNotify so re-running the
    -- script only swaps the handler above -- it never stacks wraps.
    local CC = require(RS.Modules.Controllers.ChatController)
    if not _G.__xbsNotifyWrapped then
        local orig = CC.Notify
        _G.__xbsNotifyOrig = orig
        CC.Notify = function(dataArg)
            local h = _G.XuanBossStick
            if h and h.onNotify then pcall(h.onNotify, dataArg) end
            return orig(dataArg)
        end
        _G.__xbsNotifyWrapped = true
    end
end
pcall(setupDropAlert)

local function setupWorldBossAlert()
    local RS = game:GetService("ReplicatedStorage")
    local worldBosses = {}
    local floorBoss, floorNum
    pcall(function()
        local data = RS:WaitForChild("Modules", 5):WaitForChild("Data", 5)
        local mobsData = data:WaitForChild("Mobs", 5)
        local defs = {}
        for _, mod in ipairs(mobsData:GetDescendants()) do
            if mod:IsA("ModuleScript") then
                local ok, def = pcall(require, mod)
                if ok and type(def) == "table" then
                    defs[mod.Name] = def
                    if def.worldBoss then
                        worldBosses[mod.Name] = { name = tostring(def.displayName or mod.Name), lv = tonumber(def.level) }
                    end
                end
            end
        end
        local okPacks, packs = pcall(require, data:FindFirstChild("StorePacks"))
        if okPacks and type(packs) == "table" and type(packs.SummonBosses) == "table" then
            for _, entry in pairs(packs.SummonBosses) do
                if type(entry) == "table" and type(entry.Boss) == "string" then
                    local def = defs[entry.Boss]
                    local info = worldBosses[entry.Boss] or {
                        name = tostring((def and def.displayName) or entry.Name or entry.Boss),
                        lv = def and tonumber(def.level),
                    }
                    if type(entry.Where) == "string" then info.where = entry.Where end
                    worldBosses[entry.Boss] = info
                end
            end
            if type(packs.SummonBoss) == "table" and type(packs.SummonBoss.Boss) == "string" then
                floorBoss = packs.SummonBoss.Boss
            end
        end
        local okProg, prog = pcall(require, data:FindFirstChild("Progression"))
        if okProg and type(prog) == "table" then floorNum = tonumber(prog.CurrentFloor) end
    end)
    local KNOWN = {
        FireKing = { "Lord of Cinder", 50, "the Ember Clearing" },
        Skaldris = { "Skaldris", 100, "Shatterstone Quarry" },
        Duneworm = { "Dune Worm", 150, "the Cliff Dunes" },
    }
    for id, k in pairs(KNOWN) do
        if not worldBosses[id] then worldBosses[id] = { name = k[1], lv = k[2], where = k[3] } end
    end
    HUB.worldBosses = worldBosses

    local MERGE_SECONDS = 120
    local NOTICE_REPEAT_SECONDS = 300
    local GATHER_SECONDS = 4
    HUB.wbSent = HUB.wbSent or {}
    HUB.wbSeenModels = HUB.wbSeenModels or setmetatable({}, { __mode = "k" })
    local pending = {}
    local placeName

    local function isCurrentRun()
        return _G.XuanBossStick ~= nil and _G.XuanBossStick.gen == GEN
    end

    local function floorName()
        if placeName then return placeName end
        local ok, info = pcall(function()
            return game:GetService("MarketplaceService"):GetProductInfo(game.PlaceId)
        end)
        placeName = (ok and type(info) == "table" and info.Name) or game.Name
        return placeName
    end

    local function postEmbed(embed)
        local req = request or http_request or (syn and syn.request)
        if not req then return false, "no http function" end
        local url = S.bossHookUrl
        if type(url) ~= "string" or not url:match("^https://") then return false, "bad url" end
        HUB.lastWorldBossEmbed = embed
        local body = HttpService:JSONEncode({ username = "Xuan World Boss", embeds = { embed } })
        task.spawn(function()
            pcall(function()
                req({ Url = url, Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = body })
            end)
        end)
        return true
    end

    local TITLES = {
        spawn = "World Boss Spawned",
        up = "World Boss Is Up",
        notice = "World Boss Notice",
        test = "World Boss Alert Test",
    }

    local function buildEmbed(rec)
        local info = rec.bossId and worldBosses[rec.bossId]
        local bossName = (info and info.name) or rec.bossId
        local fields = {}
        if bossName then
            fields[#fields + 1] = {
                name = "Boss",
                value = bossName .. ((info and info.lv) and ("  \xe2\x80\xa2  Lv " .. info.lv) or ""),
                inline = true,
            }
        end
        fields[#fields + 1] = { name = "Floor", value = tostring(floorName() or "?"), inline = true }
        if info and info.where then
            fields[#fields + 1] = { name = "Location", value = (string.gsub(info.where, "^%l", string.upper)), inline = true }
        end
        fields[#fields + 1] = { name = "Players", value = #Players:GetPlayers() .. " / " .. Players.MaxPlayers, inline = true }
        if rec.text then
            fields[#fields + 1] = { name = "Announcement", value = string.sub(rec.text, 1, 1000), inline = false }
        end
        local joinUrl = "https://www.roblox.com/games/start?placeId=" .. game.PlaceId .. "&gameInstanceId=" .. game.JobId
        local joinCode = floorNum and ("F" .. floorNum .. "_" .. game.JobId) or game.JobId
        fields[#fields + 1] = {
            name = "Join",
            value = "`" .. joinCode .. "`\nPaste it in the hub: Alerts > Join server\n[Roblox link](" .. joinUrl .. ")",
            inline = false,
        }
        return {
            title = TITLES[rec.kind] or "World Boss",
            description = bossName and ("**" .. bossName .. "**") or nil,
            color = 16743997,
            fields = fields,
            footer = { text = "Xuan \xe2\x80\xa2 Ascendia" },
            timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
        }
    end

    local function sentRecently(key, window)
        local at = HUB.wbSent[game.JobId .. ":" .. key]
        return at ~= nil and os.time() - at < window
    end

    local function scheduleFlush(key, rec)
        task.delay(GATHER_SECONDS, function()
            if pending[key] ~= rec then return end
            pending[key] = nil
            if not (S.bossAlertOn and isCurrentRun()) then return end
            HUB.wbSent[game.JobId .. ":" .. key] = os.time()
            if rec.kind ~= "notice" then HUB.wbLastSpawnAt = os.clock() end
            postEmbed(buildEmbed(rec))
        end)
    end

    local function reportSpawn(bossId, kind)
        if not (S.bossAlertOn and isCurrentRun()) or type(bossId) ~= "string" then return end
        if sentRecently(bossId, MERGE_SECONDS) then return end
        local rec = pending[bossId]
        if rec then
            if kind == "spawn" then rec.kind = "spawn" end
            return
        end
        rec = { bossId = bossId, kind = kind }
        pending[bossId] = rec
        scheduleFlush(bossId, rec)
    end

    local function bossFromText(text)
        local low = string.lower(text)
        for id, info in pairs(worldBosses) do
            if string.find(low, string.lower(info.name), 1, true) then return id end
        end
        return nil
    end

    local function reportNotice(text)
        if not (S.bossAlertOn and isCurrentRun()) then return end
        for key, rec in pairs(pending) do
            if rec.kind ~= "notice" and not rec.text then rec.text = text ; return end
        end
        if os.clock() - (HUB.wbLastSpawnAt or -1e9) < 60 then return end
        local key = "notice:" .. text
        if pending[key] or sentRecently(key, NOTICE_REPEAT_SECONDS) then return end
        local rec = { kind = "notice", text = text, bossId = bossFromText(text) }
        pending[key] = rec
        scheduleFlush(key, rec)
    end

    HUB.wbReportSpawn, HUB.wbReportNotice = reportSpawn, reportNotice

    pcall(function()
        local NetRay = require(RS.Modules.Packages.NetRay)
        local vfx = NetRay:GetEvent("VFX")
        if not vfx then return end
        HUB.wbVfxConn = vfx:OnEvent(function(p)
            if type(p) ~= "table" then return end
            if p.Request == "WorldBossPreload" and type(p.Boss) == "string" then
                reportSpawn(p.Boss, "spawn")
            elseif p.Request == "WorldBossNotice" and type(p.Text) == "string" then
                reportNotice(p.Text)
            elseif type(p.Request) == "string" then
                local id = string.match(p.Request, "^(.+)Rise$") or string.match(p.Request, "^(.+)Wake$")
                if id and worldBosses[id] then reportSpawn(id, "spawn") end
            end
        end)
    end)

    task.spawn(function()
        local wasOn = false
        while isCurrentRun() do
            if S.bossAlertOn then
                local firstPass = not wasOn
                local alive = workspace:FindFirstChild("Alive")
                local mobs = alive and alive:FindFirstChild("Mobs")
                if mobs then
                    for _, m in ipairs(mobs:GetChildren()) do
                        local mt = m:IsA("Model") and m:GetAttribute("MobType")
                        if mt and worldBosses[mt] and not HUB.wbSeenModels[m] and not m:GetAttribute("Asleep") then
                            local h = m:FindFirstChildOfClass("Humanoid")
                            if h and h.Health > 0 then
                                HUB.wbSeenModels[m] = true
                                reportSpawn(mt, firstPass and "up" or "spawn")
                            end
                        end
                    end
                end
            end
            wasOn = S.bossAlertOn
            task.wait(1)
        end
    end)

    HUB.sendWorldBossTest = function()
        if type(S.bossHookUrl) ~= "string" or not S.bossHookUrl:match("^https://") then
            return false, "Paste a valid https webhook URL first"
        end
        local testBoss = (floorBoss and worldBosses[floorBoss]) and floorBoss or next(worldBosses)
        return postEmbed(buildEmbed({ kind = "test", bossId = testBoss }))
    end
end
pcall(setupWorldBossAlert)

-- ---------------------------------------------------------------- server hop
-- Server hop. NOTE: the capped-drop stock (Rhitta/TuskPet "<item>Left") is GLOBAL,
-- shared across every server -- the admin "Remove copies" panel literally says the
-- count moves "across all servers". So hopping does NOT reset the stock; 0 left
-- means globally sold out. The button survives only as a plain server switch: jump
-- to a fresh (emptier) instance for less-crowded boss spawns / to escape lag.
--
-- We join the game's OWN way, not a raw TeleportToPlaceInstance. A raw teleport
-- drops you on the Select-Character screen; the game's server list fires a
-- server-authoritative join ({Action="Join", Server=<key>} on the "Servers" net
-- request) whose confirm text reads "your character comes with you" -- the SERVER
-- teleports us with the current character, so we land straight in the map. The
-- "Servers" list (read-only) gives each server a key K ("F2_<jobId>"), player
-- count N, cap M, a here flag H and its world W.
local RS_hop = game:GetService("ReplicatedStorage")
local function serversReq()
    if not HUB.serversReq then
        pcall(function()
            HUB.serversReq = require(RS_hop.Modules.Packages.NetRay):RegisterRequestEvent("Servers", { timeout = 20 })
        end)
    end
    return HUB.serversReq
end
-- read-only: fetch the server list and pick the emptiest OPEN one that isn't this
-- server. Safe to call without hopping (used for the dry-run check).
local function findHopTarget()
    local req = serversReq()
    if not req then return nil, "no net" end
    local done, res = false, nil
    local ok = pcall(function()
        req:Request({ Action = "List", World = nil })
            :andThen(function(r) res = r ; done = true end)
            :catch(function() done = true end)
    end)
    if not ok then return nil, "list failed" end
    local t0 = os.clock()
    while not done and os.clock() - t0 < 8 do task.wait(0.1) end
    if type(res) ~= "table" or type(res.Servers) ~= "table" then return nil, "no list" end
    local best
    for _, s in ipairs(res.Servers) do
        if not s.H and (s.N or 0) < (s.M or 20) then
            if not best or (s.N or 0) < best.N then
                best = { K = s.K, N = s.N or 0, W = s.W }
            end
        end
    end
    if best and best.K then return best.K, best.W end
    return nil, "no open server"
end
HUB.findHopTarget = findHopTarget
local hopping = false
local function serverHop()
    if hopping then return false, "busy" end
    hopping = true
    local targetK, world = findHopTarget()
    if not targetK then hopping = false ; return false, "no server" end
    local ok = pcall(function()
        -- show the game's native travel cover so the hop looks/behaves like the in-game
        -- Travel->JOIN, then fire the server-authoritative join (lands straight in map).
        pcall(function()
            require(RS_hop.Modules.Controllers.FloorTravelScreen).Cover(world or "Floor2")
        end)
        HUB.serversReq:Request({ Action = "Join", Server = targetK })
    end)
    if not ok then hopping = false end                       -- on success the server teleports us away
    return ok
end
HUB.serverHop = serverHop

do
    local UUID = "%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x"

    local function parseJoinInput(text)
        local s = string.lower(tostring(text or ""))
        local floor, job = string.match(s, "f(%d+)_(" .. UUID .. ")")
        if job then return job, tonumber(floor) end
        return string.match(s, UUID), nil, tonumber(string.match(s, "placeid=(%d+)"))
    end
    HUB.parseJoinInput = parseJoinInput

    local function floorOfPlace(placeId)
        if not placeId then return nil end
        local found
        pcall(function()
            local beacons = require(RS_hop.Modules.Data.Beacons)
            for worldId in pairs(beacons.Worlds) do
                if tonumber(beacons.WorldPlace(worldId)) == placeId then
                    found = tonumber(string.match(worldId, "^Floor(%d+)$"))
                end
            end
        end)
        return found
    end

    local function awaitRequest(payload, timeout)
        local req = serversReq()
        if not req then return nil end
        local done, res = false, nil
        local ok = pcall(function()
            req:Request(payload)
                :andThen(function(r) res = r ; done = true end)
                :catch(function() done = true end)
        end)
        if not ok then return nil end
        local t0 = os.clock()
        while not done and os.clock() - t0 < timeout do task.wait(0.1) end
        return res
    end

    local function findServer(list, job)
        if type(list) ~= "table" or type(list.Servers) ~= "table" then return nil end
        for _, s in ipairs(list.Servers) do
            if type(s.K) == "string" and string.sub(string.lower(s.K), -#job) == job then return s end
        end
        return nil
    end

    local function worldOf(list, id)
        for _, w in ipairs((type(list) == "table" and type(list.Worlds) == "table" and list.Worlds) or {}) do
            if w.I == id then return w end
        end
        return nil
    end

    local function atBeacon()
        local ok, here = pcall(function()
            return require(RS_hop.Modules.Controllers.Beacons).Here()
        end)
        return ok and here ~= nil
    end

    local joining = false
    HUB.joinByCode = function(text)
        if joining then return false, "Already joining..." end
        local job, floorHint, placeHint = parseJoinInput(text)
        if not job then return false, "Paste a Job ID or join code" end
        if job == string.lower(game.JobId) then return false, "You're already in that server" end
        floorHint = floorHint or floorOfPlace(placeHint)
        joining = true
        local list = awaitRequest({ Action = "List", World = nil }, 10)
        local entry = findServer(list, job)
        if not entry and floorHint then
            local scoped = awaitRequest({ Action = "List", World = "Floor" .. floorHint }, 10)
            entry = findServer(scoped, job)
            if type(list) ~= "table" then list = scoped end
        elseif not entry and type(list) == "table" and type(list.Worlds) == "table" then
            for _, w in ipairs(list.Worlds) do
                local wf = tonumber(w.F)
                if wf and wf < 100 and w.O and w.P then
                    task.wait(0.5)
                    local scoped = awaitRequest({ Action = "List", World = w.I }, 10)
                    entry = findServer(scoped, job)
                    if entry then break end
                end
            end
        end
        local function fail(msg) joining = false ; return false, msg end
        if type(list) ~= "table" then return fail("Couldn't reach the server list") end
        if not entry and floorHint then
            entry = { K = "F" .. floorHint .. "_" .. job, F = floorHint, W = "Floor" .. floorHint }
        end
        if not entry then return fail("Not listed: paste the join code (F2_...) instead") end
        if entry.H then return fail("You're already in that server") end
        local world = worldOf(list, entry.W)
        local floorLabel = (world and world.N) or ("Floor " .. tostring(entry.F))
        if not (world and world.P) then return fail(floorLabel .. " is closed right now") end
        if not world.O then return fail(floorLabel .. " isn't unlocked yet") end
        if entry.N and entry.M and entry.N >= entry.M then
            return fail("Server is full (" .. entry.N .. "/" .. entry.M .. ")")
        end
        if entry.F ~= list.Floor and not atBeacon() then
            return fail("Stand at a Beacon to travel to " .. floorLabel)
        end
        local screen
        pcall(function() screen = require(RS_hop.Modules.Controllers.FloorTravelScreen) end)
        if screen then pcall(screen.Cover, entry.W) end
        local res = awaitRequest({ Action = "Join", Server = entry.K }, 20)
        if type(res) == "table" and res.ok then
            task.delay(45, function()
                joining = false
                if screen then
                    local up = false
                    pcall(function() up = screen.IsUp() end)
                    if up then pcall(screen.Hide) end
                end
            end)
            return true, "Joining " .. floorLabel .. "..."
        end
        if screen then pcall(screen.Hide) end
        return fail((type(res) == "table" and type(res.message) == "string" and res.message) or "Couldn't join that server")
    end
end

-- ---------------------------------------------------------------- GUI (native skin)
local _guiOk, _guiErr = pcall(function()
    -- resolve a GUI host. gethui() is preferred (hidden from game scripts,
    -- survives respawn) but on this executor it is flaky -- it can THROW
    -- (cloneref nil) instead of returning nil (a thrown error slips past
    -- `x or y`), so one reload lands under gethui and the next under CoreGui.
    -- Guard every step, and SWEEP every candidate container for an old copy so
    -- a reload never leaves a stale panel behind in the host it didn't pick.
    -- gethui()/CoreGui can THROW (cloneref nil) on the first try right after a
    -- fresh execute -- transient, a couple of retries clears it. Retrying keeps
    -- the panel in the SAME hidden container every reload, so we never leave a
    -- stale duplicate in a host we didn't pick this time.
    local function tryHost(getter)
        for _ = 1, 5 do
            local ok, h = pcall(getter)
            if ok and typeof(h) == "Instance" then return h end
            task.wait(0.05)
        end
    end
    local candidates = {}
    local gh = tryHost(function() return gethui and gethui() end)
    local cg = tryHost(function() return game:GetService("CoreGui") end)
    if gh then candidates[#candidates + 1] = gh end
    if cg then candidates[#candidates + 1] = cg end
    candidates[#candidates + 1] = PG
    -- sweep every reachable container so no old copy survives a reload
    for _, h in ipairs(candidates) do
        for _, g in ipairs(h:GetChildren()) do
            if g.Name == "XuanBossStick" then pcall(function() g:Destroy() end) end
        end
    end
    local host = candidates[1]
    if not host then return end

    -- grab native templates from the game's menu
    local menu = PG:WaitForChild("Menu", 10)
    local win0 = menu and menu:FindFirstChild("Holder")
    win0 = win0 and win0:FindFirstChild("Stage")
    win0 = win0 and win0:FindFirstChild("Window")
    if not win0 then return end
    local fillTpl = win0:FindFirstChild("Fill")      -- 9-slice bg image
    local edgeTpl = win0:FindFirstChild("Edge")      -- 9-slice border image
    -- template toggle row: a Frame under Settings holding Switch>Toggle
    local rowTpl
    local sett = win0.Pages:FindFirstChild("Settings")
    if sett then
        for _, dsc in ipairs(sett:GetDescendants()) do
            local sw = dsc:FindFirstChild("Switch")
            if (dsc:IsA("Frame") or dsc:IsA("TextButton")) and sw and sw:FindFirstChild("Toggle") then
                rowTpl = dsc ; break
            end
        end
    end
    if not (fillTpl and edgeTpl and rowTpl) then return end

    local labelFont, titleColor, hintColor
    for _, c in ipairs(rowTpl:GetChildren()) do
        if c:IsA("TextLabel") then
            if not labelFont then labelFont = c.FontFace ; titleColor = c.TextColor3 else hintColor = c.TextColor3 end
        end
    end
    hintColor = hintColor or Color3.fromRGB(204, 200, 178)

    -- native button templates (so our controls match the game, not plain boxes)
    local navRef = win0.Pages:FindFirstChild("Settings")
    navRef = navRef and navRef:FindFirstChild("Content")
    navRef = navRef and navRef:FindFirstChild("Nav")
    local btnTpl = navRef and navRef:FindFirstChild("BackToMenu")   -- styled action button
    -- one native Settings sidebar entry (TextButton: Fill/Edge chrome + title +
    -- subtitle). Cloned per hub category so the left rail reads as the game's own.
    local entryTpl = navRef and navRef:FindFirstChild("Entries")
    entryTpl = entryTpl and entryTpl:FindFirstChild("Controls")
    local stageRef = win0.Parent and win0.Parent:FindFirstChild("Header")
    local closeTpl = stageRef and stageRef:FindFirstChild("Close")  -- styled close (X icon)
    local menuBtnTpl                                                -- game's own HUD "Menu" button, reused as our minimized tab
    pcall(function()
        local hud = PG:FindFirstChild("HUD")
        menuBtnTpl = hud and hud:FindFirstChild("MenuButton", true)
    end)

    local function stripScripts(o)
        for _, s in ipairs(o:GetDescendants()) do
            if s:IsA("LuaSourceContainer") then s:Destroy() end
        end
    end

    local ON_C  = Color3.fromRGB(110, 205, 95)
    local OFF_C = Color3.fromRGB(150, 156, 168)
    -- -------- native-gold theme (matches the game's own Settings chrome) --------
    -- The cloned 9-slice Fill/Edge already carry the game's warm gold gradient, so
    -- we DON'T retint them -- they stay exactly as the game draws them (tintGrad is
    -- a no-op kept so the call sites read as intentional). Only the toggle track and
    -- the selected-entry accents are set, to the game's own gold.
    local ACCENT     = Color3.fromRGB(240, 196, 92)    -- game gold: selected accent bar + subtitle
    -- native switch colors, measured off the game's toggles ("Hide others' auras"):
    -- gold gradient when ON, near-black when OFF.
    local TRACK_ON   = ColorSequence.new(Color3.fromRGB(255, 228, 146), Color3.fromRGB(196, 142, 50))
    local TRACK_OFF  = ColorSequence.new(Color3.fromRGB(10, 12, 12))
    local function tintGrad() end     -- no-op: keep the native chrome gradient as-is

    -- clone the game's action button; fall back to a plain box only if missing
    local function nativeBtn(parent, text, size, pos, anchor)
        local b
        if btnTpl then
            b = btnTpl:Clone() ; stripScripts(b)
            local us = b:FindFirstChildOfClass("UIScale") ; if us then us.Scale = 1 end
            local l = b:FindFirstChildOfClass("TextLabel")
            if l then l.Text = text ; l.TextTruncate = Enum.TextTruncate.AtEnd end
        else
            b = Instance.new("TextButton")
            b.BackgroundColor3 = OFF_C ; b.Text = text ; b.TextColor3 = Color3.new(1, 1, 1)
            if labelFont then b.FontFace = labelFont end
            Instance.new("UICorner", b).CornerRadius = UDim.new(0, 8)
        end
        b.Size = size ; b.Position = pos
        b.AnchorPoint = anchor or Vector2.zero   -- template anchors (0.5,1); force deterministic
        b.Parent = parent
        return b
    end

    -- clone the game's close button (keeps its native X icon)
    local function nativeClose(parent, size, pos, anchor)
        local b
        if closeTpl then
            b = closeTpl:Clone() ; stripScripts(b)
            local us = b:FindFirstChildOfClass("UIScale") ; if us then us.Scale = 1 end
        else
            b = Instance.new("TextButton")
            b.BackgroundColor3 = Color3.fromRGB(190, 55, 55) ; b.Text = "✕"
            b.TextColor3 = Color3.new(1, 1, 1)
            if labelFont then b.FontFace = labelFont end
            Instance.new("UICorner", b).CornerRadius = UDim.new(0, 8)
        end
        b.Size = size ; b.Position = pos
        b.AnchorPoint = anchor or Vector2.zero
        b.Parent = parent
        return b
    end

    local gui = Instance.new("ScreenGui")
    gui.Name = "XuanBossStick"
    gui.ResetOnSpawn = false
    gui.IgnoreGuiInset = true
    gui.DisplayOrder = 999
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.Parent = host

    -- hub layout: a left sidebar of category buttons (cloned Settings entries) +
    -- a right content panel that shows one category at a time -- i.e. the game's
    -- own Settings menu shape, just bigger.
    local WIN_W, WIN_H = 940, 666
    local HDR_H = 64                 -- header band height (title + close)
    local NAV_X, NAV_W = 16, 286     -- left sidebar x + width
    local CONT_X = NAV_X + NAV_W + 22               -- content panel x (wide gap from the rail)
    local CONT_W = WIN_W - CONT_X - 16              -- content panel width
    local PANE_Y = HDR_H                            -- top of sidebar + content
    local PANE_H = WIN_H - PANE_Y - 16              -- their shared height
    local win = Instance.new("Frame")
    win.Name = "Win"
    win.Size = UDim2.fromOffset(WIN_W, WIN_H)
    -- pinned to the TOP-LEFT, just under the game's Level/Menu HUD so it never
    -- covers it. Anchor (0,0) keeps the top-left corner fixed as the UIScale
    -- (set up below) grows the box downward. Real Y is set in fit()/hudTop().
    win.AnchorPoint = Vector2.new(0, 0)
    win.Position = UDim2.fromOffset(12, 140)
    win.BackgroundTransparency = 1
    win.Parent = gui
    do
        local f = fillTpl:Clone() ; f.Name = "Fill" ; f.Parent = win
        local e = edgeTpl:Clone() ; e.Name = "Edge" ; e.Parent = win
        for _, img in ipairs({f, e}) do
            -- templates were cloned while the game menu was faded out (Image-
            -- Transparency 1); force them opaque so the panel actually shows.
            img.ImageTransparency = 0
            img.Visible = true
            -- stretch the 9-slice chrome to fill the window at whatever size (so the
            -- wider two-column box still gets a full background, not the old 440 one).
            img.AnchorPoint = Vector2.zero
            img.Position = UDim2.fromScale(0, 0)
            img.Size = UDim2.fromScale(1, 1)
            for _, s in ipairs(img:GetChildren()) do
                if s:IsA("LuaSourceContainer") then s:Destroy() end
            end
        end
        tintGrad(f, PANEL_W_TOP, PANEL_W_BOT)   -- cool graphite backdrop
        tintGrad(e, BORDER_TOP, BORDER_BOT)      -- cool hairline border
    end

    -- window is intentionally NOT draggable: it stays pinned so it can't get
    -- knocked into a corner during play.

    -- header
    local header = Instance.new("Frame")
    header.Name = "Header"
    header.Size = UDim2.new(1, -24, 0, 44)
    header.Position = UDim2.fromOffset(12, 10)
    header.BackgroundTransparency = 1
    header.Parent = win

    local title = Instance.new("TextLabel")
    title.BackgroundTransparency = 1
    title.Size = UDim2.new(1, -44, 1, 0)
    title.Position = UDim2.fromOffset(4, 0)
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Text = "Xuan • Ascendia Hub"
    title.TextColor3 = titleColor or Color3.fromRGB(244, 246, 234)
    title.TextSize = 24
    if labelFont then title.FontFace = labelFont end
    title.Parent = header

    local closeBtn = nativeClose(header, UDim2.fromOffset(48, 34), UDim2.new(1, -48, 0.5, 0), Vector2.new(0, 0.5))

    -- a cloned native switch row; returns the row + a setState(on) driver
    local function newRow(parent, name, hintText)
        local r = rowTpl:Clone()
        for _, s in ipairs(r:GetDescendants()) do
            if s:IsA("LuaSourceContainer") then s:Destroy() end
        end
        r.Name = "Row_" .. name
        r.Visible = true
        r.Parent = parent
        -- give each row an increasing LayoutOrder in creation order: the cloned
        -- native row carries a nonzero LayoutOrder from its template, so under a
        -- UIListLayout a plain order-0 frame (the stepper) would otherwise sort
        -- ahead of the toggles. Callers that need a specific slot override after.
        local ord = (parent:GetAttribute("_rowOrd") or 0) + 1
        parent:SetAttribute("_rowOrd", ord)
        r.LayoutOrder = ord
        local titleL, hintL
        for _, c in ipairs(r:GetChildren()) do
            if c:IsA("TextLabel") then
                if not titleL then titleL = c else hintL = c end
            end
        end
        if titleL then titleL.Text = name end
        if hintL then
            if hintText and hintText ~= "" then hintL.Text = hintText ; hintL.Visible = true
            else hintL.Visible = false end
        end
        local sw = r:FindFirstChild("Switch")
        local tog = sw and sw:FindFirstChild("Toggle")
        local handle = tog and tog:FindFirstChild("Handle")
        -- the track gradient(s) live on the switch; the knob (Handle) has none, but
        -- exclude it anyway so a future knob gradient never gets repainted by accident.
        local trackGrads = {}
        if sw then
            for _, g in ipairs(sw:GetDescendants()) do
                if g:IsA("UIGradient") and not (handle and g:IsDescendantOf(handle)) then
                    trackGrads[#trackGrads + 1] = g
                end
            end
        end
        local function setState(on)
            for _, g in ipairs(trackGrads) do g.Color = on and TRACK_ON or TRACK_OFF end
            if handle then
                TweenService:Create(handle, TweenInfo.new(0.12), {
                    Position = on and UDim2.new(1, -19, 0.5, 0) or UDim2.new(0, 19, 0.5, 0),
                }):Play()
            end
        end
        return r, setState, (tog or r), hintL
    end

    -- a game-Settings-style section card: same 9-slice chrome as the window + a
    -- bold Title, a gray subtitle, a hairline rule, and a Rows box to hold controls.
    -- Fixed height (caller passes it) so layout is deterministic -- cloned native
    -- rows have their own quirks and AutomaticSize fights them.
    local SEC_PADX = 26          -- generous side padding so rows don't hug the edge
    -- listPad (optional): when set, the Rows box gets a UIListLayout with that gap
    -- so controls space themselves evenly (fixes the cramped manual stacking). The
    -- Bosses page passes nil and keeps manual positioning (side-by-side buttons +
    -- a bottom-pinned hop don't suit a vertical list).
    local function section(parent, order, titleTxt, subTxt, cardH, listPad)
        local card = Instance.new("Frame")
        card.Name = "Sec_" .. (titleTxt:gsub("%s", ""))
        card.BackgroundTransparency = 1
        card.LayoutOrder = order or 0
        card.Size = UDim2.new(1, 0, 0, cardH)
        card.Parent = parent
        local f = fillTpl:Clone() ; f.Name = "Fill" ; stripScripts(f)
        local e = edgeTpl:Clone() ; e.Name = "Edge" ; stripScripts(e)
        for _, img in ipairs({ f, e }) do
            img.ImageTransparency = 0 ; img.Visible = true
            img.AnchorPoint = Vector2.zero ; img.Position = UDim2.fromScale(0, 0)
            img.Size = UDim2.fromScale(1, 1) ; img.Parent = card
        end
        tintGrad(f, CARD_TOP, CARD_BOT)     -- cards sit slightly lifted off the backdrop
        tintGrad(e, BORDER_TOP, BORDER_BOT)
        local tl = Instance.new("TextLabel")
        tl.BackgroundTransparency = 1
        tl.Position = UDim2.fromOffset(SEC_PADX, 20) ; tl.Size = UDim2.new(1, -SEC_PADX * 2, 0, 28)
        tl.TextXAlignment = Enum.TextXAlignment.Left ; tl.Text = titleTxt
        tl.TextColor3 = titleColor or Color3.fromRGB(244, 246, 234) ; tl.TextSize = 22
        if labelFont then tl.FontFace = labelFont end
        tl.Parent = card
        local dl = Instance.new("TextLabel")
        dl.BackgroundTransparency = 1
        dl.Position = UDim2.fromOffset(SEC_PADX, 50) ; dl.Size = UDim2.new(1, -SEC_PADX * 2, 0, 18)
        dl.TextXAlignment = Enum.TextXAlignment.Left ; dl.Text = subTxt or ""
        dl.TextColor3 = hintColor ; dl.TextSize = 15
        if labelFont then dl.FontFace = labelFont end
        dl.Parent = card
        local rule = Instance.new("Frame")
        rule.Name = "Rule" ; rule.BorderSizePixel = 0
        rule.BackgroundColor3 = hintColor ; rule.BackgroundTransparency = 0.72
        rule.Position = UDim2.fromOffset(SEC_PADX, 78) ; rule.Size = UDim2.new(1, -SEC_PADX * 2, 0, 1)
        rule.Parent = card
        local rows = Instance.new("Frame")
        rows.Name = "Rows" ; rows.BackgroundTransparency = 1
        rows.Position = UDim2.fromOffset(SEC_PADX, 94) ; rows.Size = UDim2.new(1, -SEC_PADX * 2, 1, -108)
        rows.Parent = card
        if listPad then
            local ll = Instance.new("UIListLayout")
            ll.Padding = UDim.new(0, listPad) ; ll.SortOrder = Enum.SortOrder.LayoutOrder
            ll.HorizontalAlignment = Enum.HorizontalAlignment.Center ; ll.Parent = rows
        end
        return card, rows
    end

    -- ===================== HUB: sidebar rail + swappable content =====================
    -- Left: a column of category buttons cloned from the game's own Settings nav
    -- entries. Right: one content card per category, only the active one shown.
    -- Native selected-entry look (measured off the game): a warmer gold Fill top +
    -- a gold subtitle + a thin gold accent bar; unselected = dim top + muted subtitle.
    local NAV_SEL_TOP = Color3.fromRGB(60, 50, 26)
    local NAV_SEL_BOT = Color3.fromRGB(14, 12, 10)
    local NAV_DIM_TOP = Color3.fromRGB(33, 29, 19)
    local NAV_DIM_BOT = Color3.fromRGB(14, 12, 10)
    local SUB_SEL     = ACCENT
    local SUB_DIM     = Color3.fromRGB(204, 200, 178)

    local nav = Instance.new("Frame")
    nav.Name = "Nav" ; nav.BackgroundTransparency = 1
    nav.Position = UDim2.fromOffset(NAV_X, PANE_Y)
    nav.Size = UDim2.fromOffset(NAV_W, PANE_H)
    nav.Parent = win
    local navLay = Instance.new("UIListLayout")
    navLay.Padding = UDim.new(0, 12) ; navLay.SortOrder = Enum.SortOrder.LayoutOrder
    navLay.Parent = nav

    local content = Instance.new("Frame")
    content.Name = "Content" ; content.BackgroundTransparency = 1
    content.Position = UDim2.fromOffset(CONT_X, PANE_Y)
    content.Size = UDim2.fromOffset(CONT_W, PANE_H)
    content.Parent = win

    local pages = {}    -- { {page=Frame, select=fn}, ... }
    local function showPage(rec)
        for _, p in ipairs(pages) do
            local on = (p == rec)
            p.page.Visible = on ; p.select(on)
        end
    end
    -- clone one native Settings sidebar entry; returns the button + setSelected(on)
    local function navEntry(order, name, sub)
        local e
        if entryTpl then
            e = entryTpl:Clone() ; stripScripts(e)
            local us = e:FindFirstChildOfClass("UIScale") ; if us then us.Scale = 1 end
        else
            e = Instance.new("TextButton") ; e.AutoButtonColor = false ; e.Text = ""
            e.BackgroundColor3 = Color3.fromRGB(20, 22, 26)
            Instance.new("UICorner", e).CornerRadius = UDim.new(0, 8)
        end
        e.Name = "Nav_" .. name ; e.LayoutOrder = order
        e.Size = UDim2.new(1, 0, 0, 64) ; e.Visible = true ; e.Parent = nav
        local t1, t2
        for _, c in ipairs(e:GetChildren()) do
            if c:IsA("TextLabel") then if not t1 then t1 = c else t2 = c end end
        end
        if t1 then t1.Text = name ; t1.Visible = true ; if labelFont then t1.FontFace = labelFont end end
        if t2 then t2.Text = sub or "" ; t2.Visible = (sub ~= nil and sub ~= "") end
        -- force chrome visible (templates grabbed while the menu was faded can be transparent)
        local grads = {}
        local fill = e:FindFirstChild("Fill")
        local edge = e:FindFirstChild("Edge")
        for _, im in ipairs(e:GetDescendants()) do
            if im:IsA("ImageLabel") then im.ImageTransparency = 0 ; im.Visible = true end
            if im:IsA("UIGradient") and fill and im:IsDescendantOf(fill) then
                grads[#grads + 1] = im
            end
        end
        -- gold accent bar on the left, shown only when this entry is selected
        local bar = Instance.new("Frame")
        bar.Name = "AccentBar" ; bar.BorderSizePixel = 0
        bar.BackgroundColor3 = ACCENT ; bar.ZIndex = 6
        bar.AnchorPoint = Vector2.new(0, 0.5)
        bar.Position = UDim2.new(0, 7, 0.5, 0) ; bar.Size = UDim2.fromOffset(4, 30)
        bar.Visible = false ; bar.Parent = e
        Instance.new("UICorner", bar).CornerRadius = UDim.new(1, 0)
        local function setSel(on)
            for _, g in ipairs(grads) do
                g.Color = ColorSequence.new(on and NAV_SEL_TOP or NAV_DIM_TOP, on and NAV_SEL_BOT or NAV_DIM_BOT)
            end
            if t2 then t2.TextColor3 = on and SUB_SEL or SUB_DIM end
            bar.Visible = on
        end
        return e, setSel
    end
    -- a content page = one native section card filling the content panel; returns
    -- its Rows frame. Clicking the matching sidebar entry shows it.
    local function newPage(order, navName, navSub, titleTxt, subTxt, listPad)
        local pageFrame = Instance.new("Frame")
        pageFrame.Name = "Page_" .. navName ; pageFrame.BackgroundTransparency = 1
        pageFrame.Size = UDim2.fromScale(1, 1) ; pageFrame.Visible = false
        pageFrame.Parent = content
        local card, rows = section(pageFrame, 0, titleTxt or navName, subTxt or navSub or "", PANE_H, listPad)
        card.Size = UDim2.fromScale(1, 1)        -- fill the page (section sized by offset)
        card.Position = UDim2.fromScale(0, 0)
        local entry, setSel = navEntry(order, navName, navSub)
        local rec = { page = pageFrame, select = setSel }
        pages[#pages + 1] = rec
        entry.MouseButton1Click:Connect(function() showPage(rec) end)
        if #pages == 1 then showPage(rec) end    -- first category is the default view
        return rows
    end

    local combatRows = newPage(1, "Combat", "Stick, parry & dodge", "Combat", "Stick to the boss, parry & dodge", 14)

    -- master toggle
    local mRow, mSet, mBtn = newRow(combatRows, "Stick to Boss", "Glue to the boss; beat stun / knockback")  -- row h set below
    mRow.Size = UDim2.new(1, 0, 0, 56)
    mRow.Position = UDim2.fromOffset(0, 0)
    mSet(S.stickOn)
    mBtn.MouseButton1Click:Connect(function()
        S.stickOn = not S.stickOn ; mSet(S.stickOn) ; saveCfg()
    end)

    -- auto parry toggle
    local pRow, pSet, pBtn = newRow(combatRows, "Auto Parry", "Auto-parry parryable attacks (red)")
    pRow.Size = UDim2.new(1, 0, 0, 56)
    pRow.Position = UDim2.fromOffset(0, 52)
    pSet(S.autoParry)
    pBtn.MouseButton1Click:Connect(function()
        S.autoParry = not S.autoParry ; pSet(S.autoParry) ; saveCfg()
    end)

    -- auto dodge toggle
    local dRow, dSet, dBtn = newRow(combatRows, "Auto Dodge", "Dodge unparryable attacks + Krampus red AoE")
    dRow.Size = UDim2.new(1, 0, 0, 56)
    dRow.Position = UDim2.fromOffset(0, 104)
    dSet(S.autoDodge)
    dBtn.MouseButton1Click:Connect(function()
        S.autoDodge = not S.autoDodge ; dSet(S.autoDodge) ; saveCfg()
    end)

    -- Card: Session
    local sessRows = newPage(3, "Session", "Stay online", "Session", "Stay online between fights", 14)

    -- anti-AFK toggle
    local aRow, aSet, aBtn = newRow(sessRows, "Anti-AFK", "Prevent idle auto-rejoin")
    aRow.Size = UDim2.new(1, 0, 0, 56)
    aRow.Position = UDim2.fromOffset(0, 0)
    aSet(S.antiAfk)
    aBtn.MouseButton1Click:Connect(function()
        S.antiAfk = not S.antiAfk ; aSet(S.antiAfk) ; saveCfg()
    end)

    -- idle moves toggle (wander/jump/swing while waiting for a boss)
    local iRow, iSet, iBtn = newRow(sessRows, "Idle Moves", "Wander / jump / swing between bosses")
    iRow.Size = UDim2.new(1, 0, 0, 56)
    iRow.Position = UDim2.fromOffset(0, 52)
    iSet(S.idleActs)
    iBtn.MouseButton1Click:Connect(function()
        S.idleActs = not S.idleActs ; iSet(S.idleActs) ; saveCfg()
    end)

    -- auto respawn toggle (free Respawn on death)
    local rrRow, rrSet, rrBtn = newRow(sessRows, "Auto Respawn", "Instantly pick the free Respawn when you die")
    rrRow.Size = UDim2.new(1, 0, 0, 56)
    rrRow.Position = UDim2.fromOffset(0, 104)
    rrSet(S.autoRespawn)
    rrBtn.MouseButton1Click:Connect(function()
        S.autoRespawn = not S.autoRespawn ; rrSet(S.autoRespawn) ; saveCfg()
    end)

    -- auto sprint toggle (keep sprint running while moving)
    local spRow, spSet, spBtn = newRow(sessRows, "Auto Sprint", "Keep sprint on while moving")
    spRow.Size = UDim2.new(1, 0, 0, 56)
    spRow.Position = UDim2.fromOffset(0, 156)
    spSet(S.autoSprint)
    spBtn.MouseButton1Click:Connect(function()
        S.autoSprint = not S.autoSprint ; spSet(S.autoSprint) ; saveCfg()
    end)

    -- Card: Vision
    local visRows = newPage(4, "Vision", "Outline on map", "Vision", "Outline bosses on the map", 14)

    -- boss ESP toggle (outline each boss once it is awake)
    local eRow, eSet, eBtn = newRow(visRows, "Boss ESP", "Outline bosses on spawn (not while dormant)")
    eRow.Size = UDim2.new(1, 0, 0, 56)
    eRow.Position = UDim2.fromOffset(0, 0)
    eSet(S.espOn)
    eBtn.MouseButton1Click:Connect(function()
        S.espOn = not S.espOn ; eSet(S.espOn) ; saveCfg()
    end)

    -- deep scan toggle: force-stream far bosses so ESP reaches past the stream radius
    local dsRow, dsSet, dsBtn = newRow(visRows, "Deep Scan (far)", "Force-stream distant bosses so ESP shows past render range")
    dsRow.Size = UDim2.new(1, 0, 0, 56)
    dsRow.Position = UDim2.fromOffset(0, 52)
    dsSet(S.deepScan)
    dsBtn.MouseButton1Click:Connect(function()
        S.deepScan = not S.deepScan ; dsSet(S.deepScan) ; saveCfg()
    end)

    -- stick distance stepper (in the Combat card). LayoutOrder high so the list
    -- places it after the three toggles (cloned rows carry a nonzero order).
    local stepRow = Instance.new("Frame")
    stepRow.Size = UDim2.new(1, 0, 0, 44)
    stepRow.LayoutOrder = 50
    stepRow.BackgroundTransparency = 1
    stepRow.Parent = combatRows
    local stepLab = Instance.new("TextLabel")
    stepLab.BackgroundTransparency = 1
    stepLab.Size = UDim2.new(1, -150, 1, 0)
    stepLab.Position = UDim2.fromOffset(20, 0)
    stepLab.TextXAlignment = Enum.TextXAlignment.Left
    stepLab.Text = "Stick distance"
    stepLab.TextColor3 = titleColor or Color3.fromRGB(244, 246, 234)
    stepLab.TextSize = 18
    if labelFont then stepLab.FontFace = labelFont end
    stepLab.Parent = stepRow
    local function mkStepBtn(txt, xoff)
        return nativeBtn(stepRow, txt, UDim2.fromOffset(40, 34), UDim2.new(1, xoff, 0.5, 0), Vector2.new(0, 0.5))
    end
    local valLab = Instance.new("TextLabel")
    valLab.BackgroundTransparency = 1
    valLab.Size = UDim2.fromOffset(52, 34)
    valLab.Position = UDim2.new(1, -96, 0.5, 0)
    valLab.AnchorPoint = Vector2.new(0, 0.5)
    valLab.Text = tostring(S.stickDist)
    valLab.TextColor3 = titleColor or Color3.fromRGB(244, 246, 234)
    valLab.TextSize = 20
    if labelFont then valLab.FontFace = labelFont end
    valLab.Parent = stepRow
    local minusB = mkStepBtn("−", -140)
    local plusB  = mkStepBtn("+", -44)
    local function setDist(v)
        S.stickDist = math.clamp(v, 2, 30)
        valLab.Text = tostring(S.stickDist) ; saveCfg()
    end
    minusB.MouseButton1Click:Connect(function() setDist(S.stickDist - 1) end)
    plusB.MouseButton1Click:Connect(function() setDist(S.stickDist + 1) end)

    -- Card: Alerts
    local alertRows = newPage(5, "Alerts", "Loot & world boss ping", "Alerts", "Discord ping on Divine+ loot & world boss spawns", 14)

    -- divine+ loot webhook: toggle + URL box + test button. Default OFF: this sends
    -- data OUT to a Discord webhook, so it is strictly opt-in.
    local wRow, wSet, wBtn = newRow(alertRows, "Divine+ Alert", "Discord ping on Divine+ loot")
    wRow.Size = UDim2.new(1, 0, 0, 56)
    wRow.Position = UDim2.fromOffset(0, 0)
    wSet(S.webhookOn)
    wBtn.MouseButton1Click:Connect(function()
        S.webhookOn = not S.webhookOn ; wSet(S.webhookOn) ; saveCfg()
    end)

    -- webhook URL input (styled to match the dark panel)
    local urlFrame = Instance.new("Frame")
    urlFrame.Size = UDim2.new(1, 0, 0, 38)
    urlFrame.LayoutOrder = 50          -- after the Divine+ toggle in the list
    urlFrame.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
    urlFrame.BackgroundTransparency = 0.1
    urlFrame.BorderSizePixel = 0
    urlFrame.Parent = alertRows
    local urlCorner = Instance.new("UICorner") ; urlCorner.CornerRadius = UDim.new(0, 8) ; urlCorner.Parent = urlFrame
    local urlStroke = Instance.new("UIStroke") ; urlStroke.Color = Color3.fromRGB(64, 68, 78)
    urlStroke.Thickness = 1.2 ; urlStroke.Transparency = 0.15 ; urlStroke.Parent = urlFrame
    local urlBox = Instance.new("TextBox")
    urlBox.BackgroundTransparency = 1
    urlBox.Size = UDim2.new(1, -24, 1, 0)
    urlBox.Position = UDim2.fromOffset(12, 0)
    urlBox.TextXAlignment = Enum.TextXAlignment.Left
    urlBox.ClearTextOnFocus = false
    urlBox.ClipsDescendants = true
    urlBox.Text = S.webhookUrl or ""
    urlBox.PlaceholderText = "Paste Discord webhook URL..."
    urlBox.PlaceholderColor3 = Color3.fromRGB(120, 124, 134)
    urlBox.TextColor3 = Color3.fromRGB(235, 240, 248)
    urlBox.TextSize = 15
    urlBox.TextTruncate = Enum.TextTruncate.AtEnd
    if labelFont then urlBox.FontFace = labelFont end
    urlBox.Parent = urlFrame
    urlBox.FocusLost:Connect(function()
        S.webhookUrl = urlBox.Text ; saveCfg()
    end)

    -- test button: fire a sample embed so the user can confirm the URL works
    local testB = nativeBtn(alertRows, "Test webhook", UDim2.new(1, 0, 0, 34), UDim2.fromOffset(0, 96))
    testB.LayoutOrder = 51            -- after the URL box in the list
    local testLbl = testB:FindFirstChild("Text", true) or testB:FindFirstChildWhichIsA("TextLabel", true)
    local function flashTest(msg)
        if not testLbl then return end
        testLbl.Text = msg
        local tok = {} ; HUB.testTok = tok
        task.delay(1.8, function() if testLbl and HUB.testTok == tok then testLbl.Text = "Test webhook" end end)
    end
    testB.MouseButton1Click:Connect(function()
        local ok, err = false, nil
        if HUB.sendTest then ok, err = HUB.sendTest() end
        flashTest(ok and "Sent \xe2\x9c\x93" or (err == "Paste a valid https webhook URL first" and "Set URL first" or "Failed"))
    end)

    do
        local wbRow, wbSet, wbBtn = newRow(alertRows, "World Boss Alert", "Discord ping when a world boss spawns")
        wbRow.Size = UDim2.new(1, 0, 0, 56)
        wbRow.LayoutOrder = 60
        wbSet(S.bossAlertOn)
        wbBtn.MouseButton1Click:Connect(function()
            S.bossAlertOn = not S.bossAlertOn ; wbSet(S.bossAlertOn) ; saveCfg()
        end)
        local wbUrlFrame = urlFrame:Clone()
        wbUrlFrame.Name = "WorldBossUrl"
        wbUrlFrame.LayoutOrder = 61
        wbUrlFrame.Parent = alertRows
        local wbUrlBox = wbUrlFrame:FindFirstChildOfClass("TextBox")
        if wbUrlBox then
            wbUrlBox.Text = S.bossHookUrl or ""
            wbUrlBox.PlaceholderText = "Paste Discord webhook URL for world boss alerts..."
            wbUrlBox.FocusLost:Connect(function()
                S.bossHookUrl = wbUrlBox.Text ; saveCfg()
            end)
        end
        local WB_TEST_TEXT = "Test world boss alert"
        local wbTestB = nativeBtn(alertRows, WB_TEST_TEXT, UDim2.new(1, 0, 0, 34), UDim2.fromOffset(0, 0))
        wbTestB.LayoutOrder = 62
        local wbTestLbl = wbTestB:FindFirstChild("Text", true) or wbTestB:FindFirstChildWhichIsA("TextLabel", true)
        wbTestB.MouseButton1Click:Connect(function()
            local ok, err = false, nil
            if HUB.sendWorldBossTest then ok, err = HUB.sendWorldBossTest() end
            if not wbTestLbl then return end
            wbTestLbl.Text = ok and "Sent \xe2\x9c\x93" or (err == "Paste a valid https webhook URL first" and "Set URL first" or "Failed")
            local tok = {} ; HUB.wbTestTok = tok
            task.delay(1.8, function()
                if wbTestLbl and HUB.wbTestTok == tok then wbTestLbl.Text = WB_TEST_TEXT end
            end)
        end)

        local joinFrame = urlFrame:Clone()
        joinFrame.Name = "JoinCode"
        joinFrame.LayoutOrder = 63
        joinFrame.Parent = alertRows
        local joinBox = joinFrame:FindFirstChildOfClass("TextBox")
        if joinBox then
            joinBox.Text = ""
            joinBox.PlaceholderText = "Paste Job ID / join code from the alert..."
            joinBox.FocusLost:Connect(function()
                local cleaned = string.gsub(joinBox.Text, "%s+", " ")
                cleaned = string.gsub(cleaned, "^ ", "")
                cleaned = string.gsub(cleaned, " $", "")
                if cleaned ~= joinBox.Text then joinBox.Text = cleaned end
            end)
        end
        local JOIN_TEXT = "Join server"
        local joinB = nativeBtn(alertRows, JOIN_TEXT, UDim2.new(1, 0, 0, 34), UDim2.fromOffset(0, 0))
        joinB.LayoutOrder = 64
        local joinLbl = joinB:FindFirstChild("Text", true) or joinB:FindFirstChildWhichIsA("TextLabel", true)
        local function flashJoin(msg, holdSeconds)
            if not joinLbl then return end
            joinLbl.Text = string.sub(tostring(msg), 1, 60)
            local tok = {} ; HUB.joinTok = tok
            task.delay(holdSeconds, function()
                if joinLbl and HUB.joinTok == tok then joinLbl.Text = JOIN_TEXT end
            end)
        end
        joinB.MouseButton1Click:Connect(function()
            if not HUB.joinByCode then return end
            flashJoin("Finding server...", 30)
            local ok, msg = HUB.joinByCode(joinBox and joinBox.Text or "")
            flashJoin(msg or (ok and "Joining..." or "Couldn't join"), ok and 45 or 3)
        end)
    end

    -- Page: Bosses -- quick toggles, the pick list, the global-stock line + hop.
    local bossRows = newPage(2, "Bosses", "Pick & outline", "Bosses", "Stick & outline the ones you pick")

    -- enable-all / disable-all, at the top of the card
    local allOnB  = nativeBtn(bossRows, "Enable all",  UDim2.new(0.5, -4, 0, 32), UDim2.fromOffset(0, 0))
    local allOffB = nativeBtn(bossRows, "Disable all", UDim2.new(0.5, -4, 0, 32), UDim2.new(0.5, 4, 0, 0))

    -- scroll list of per-boss toggles. Height follows the page (scale 1 minus the
    -- top button row and the bottom summary+hop band), so it fits whatever the
    -- content panel ends up being instead of a hardcoded 444.
    local body = Instance.new("ScrollingFrame")
    body.Name = "Body"
    body.Size = UDim2.new(1, 0, 1, -42 - 72)
    body.Position = UDim2.fromOffset(0, 42)
    body.BackgroundTransparency = 1
    body.BorderSizePixel = 0
    body.ScrollBarThickness = 5
    body.CanvasSize = UDim2.new()
    body.AutomaticCanvasSize = Enum.AutomaticSize.Y
    body.Parent = bossRows
    local lay = Instance.new("UIListLayout")
    lay.Padding = UDim.new(0, 8)
    lay.SortOrder = Enum.SortOrder.LayoutOrder
    lay.Parent = body
    Instance.new("UIPadding", body).PaddingRight = UDim.new(0, 8)

    local setters = {}       -- id -> setState
    HUB.cappedHints = {}     -- {upd=fn} per capped boss row; polled live below
    local RS_cap = game:GetService("ReplicatedStorage")
    for i, b in ipairs(ROSTER) do
        local baseHint = "Lv " .. tostring(b.lv)
        local r, setState, btn, hintL = newRow(body, b.name, baseHint)
        r.Size = UDim2.new(1, -8, 0, 62)
        r.LayoutOrder = i
        setState(bossOn(b.id))
        setters[b.id] = setState
        btn.MouseButton1Click:Connect(function()
            S.enabled[b.id] = not bossOn(b.id)
            setState(bossOn(b.id)) ; saveCfg()
        end)
        -- capped-drop bosses: append live "<item>: N left" to the Lv hint so it is
        -- visible whenever the panel is open -- even at 0, and even if the boss is
        -- not currently spawned (that was the point: decide to hop before it spawns).
        local cid = CAPPED[b.id]
        if cid and hintL then
            local function upd()
                if not (hintL and hintL.Parent) then return end
                local n = RS_cap:GetAttribute(cid .. "Left")
                hintL.Text = baseHint .. "   \xe2\x80\xa2  " .. cid .. ": "
                    .. (typeof(n) == "number" and tostring(n) or "?") .. " left"
            end
            upd()
            HUB.cappedHints[#HUB.cappedHints + 1] = { upd = upd }
        end
    end
    -- keep the capped counts live. They change rarely (only when someone gets the
    -- drop), so a slow poll is plenty and avoids leaking attribute-signal connections.
    if #HUB.cappedHints > 0 then
        task.spawn(function()
            while _G.XuanBossStick and _G.XuanBossStick.gen == GEN do
                for _, e in ipairs(HUB.cappedHints) do pcall(e.upd) end
                task.wait(2)
            end
        end)
    end
    allOnB.MouseButton1Click:Connect(function()
        for _, b in ipairs(ROSTER) do S.enabled[b.id] = true ; if setters[b.id] then setters[b.id](true) end end
        saveCfg()
    end)
    allOffB.MouseButton1Click:Connect(function()
        for _, b in ipairs(ROSTER) do S.enabled[b.id] = false ; if setters[b.id] then setters[b.id](false) end end
        saveCfg()
    end)

    -- capped-stock summary, pinned right above the Hop button so you can read the
    -- "0 left" and hop in one glance (no scrolling the boss list). Number is RED
    -- when gone (= hop) and GREEN when stock remains. Updated by the poll loop.
    local capSummary = Instance.new("TextLabel")
    capSummary.Name = "CapSummary"
    capSummary.BackgroundTransparency = 1
    capSummary.RichText = true
    capSummary.Size = UDim2.new(1, 0, 0, 24)
    capSummary.Position = UDim2.new(0, 0, 1, -66)   -- pinned just above the hop button
    capSummary.TextXAlignment = Enum.TextXAlignment.Center
    capSummary.TextSize = 16
    capSummary.TextColor3 = titleColor or Color3.fromRGB(244, 246, 234)
    if labelFont then capSummary.FontFace = labelFont end
    capSummary.Text = ""
    capSummary.Parent = bossRows
    local function updCapSummary()
        if not (capSummary and capSummary.Parent) then return end
        local parts = {}
        for _, b in ipairs(ROSTER) do
            local cid = CAPPED[b.id]
            if cid then
                local n = RS_cap:GetAttribute(cid .. "Left")
                local num = (typeof(n) == "number") and n or nil
                if num == 0 then
                    parts[#parts + 1] = cid .. ': <font color="#ff7a7a">SOLD OUT</font>'
                else
                    parts[#parts + 1] = cid .. ': <font color="#8fe36b">'
                        .. (num and tostring(num) or "?") .. "</font> left"
                end
            end
        end
        -- the "<item>Left" stock is GLOBAL (shared across every server), so 0 = sold out
        -- everywhere, not a per-server thing the hop can reset. Label it so it isn't misread.
        capSummary.Text = (#parts > 0)
            and ('<font color="#c9c2b4">Global stock</font>    ' .. table.concat(parts, "    \xe2\x80\xa2    "))
            or ""
        capSummary.Visible = #parts > 0
    end
    updCapSummary()
    HUB.cappedHints[#HUB.cappedHints + 1] = { upd = updCapSummary }   -- picked up by the poll loop

    -- server hop button (bottom): switch to a fresh/emptier instance via the game's
    -- own join (lands in-map, not Select-Character). Does NOT reset stock (it's global).
    local hopB = nativeBtn(bossRows, "Hop to fresh server", UDim2.new(1, 0, 0, 40), UDim2.new(0, 0, 1, -40))
    local hopLbl = hopB:FindFirstChild("Text", true) or hopB:FindFirstChildWhichIsA("TextLabel", true)
    hopB.MouseButton1Click:Connect(function()
        if hopLbl then hopLbl.Text = "Finding a server..." end
        task.spawn(function()
            local ok = HUB.serverHop and HUB.serverHop()
            if not ok and hopLbl then                       -- on success the client teleports away
                hopLbl.Text = "Hop failed"
                task.delay(2, function() if hopLbl and hopLbl.Parent then hopLbl.Text = "Hop to fresh server" end end)
            end
        end)
    end)

    -- Page: Misc -- quality-of-life extras that aren't tied to a fight.
    local miscRows = newPage(6, "Misc", "FPS boost & sleep", "Misc", "Performance & screen extras", 14)

    -- Boost FPS: drop the render quality + strip effects (reversible). Default OFF
    -- because it changes how the game looks; the engine is wired via HUB.setBoost.
    local bfRow, bfSet, bfBtn = newRow(miscRows, "Boost FPS", "Drop graphics & strip effects for a smoother grind")
    bfRow.Size = UDim2.new(1, 0, 0, 56)
    bfRow.Position = UDim2.fromOffset(0, 0)
    bfSet(S.boostFps)
    bfBtn.MouseButton1Click:Connect(function()
        S.boostFps = not S.boostFps ; bfSet(S.boostFps) ; saveCfg()
        if HUB.setBoost then pcall(HUB.setBoost, S.boostFps) end
    end)

    -- Black Screen: a BDM-style sleep overlay (big local clock + live stats). The
    -- wake tap on the overlay flips this toggle back via HUB.blackSync.
    local bkRow, bkSet, bkBtn = newRow(miscRows, "Black Screen", "Sleep overlay: local clock + live stats")
    bkRow.Size = UDim2.new(1, 0, 0, 56)
    bkRow.Position = UDim2.fromOffset(0, 52)
    bkSet(S.blackScreen)
    bkBtn.MouseButton1Click:Connect(function()
        S.blackScreen = not S.blackScreen ; bkSet(S.blackScreen) ; saveCfg()
        if HUB.setBlack then pcall(HUB.setBlack, S.blackScreen) end
    end)
    HUB.blackSync = function(on) bkSet(on and true or false) end   -- overlay wake -> toggle

    -- minimized state: clone the game's OWN HUD "Menu" button and relabel it
    -- "Xuan", so the collapsed panel reads as a native menu button sitting just
    -- under the real one. (Fallback to our styled button if the HUD changed.)
    local fab
    if menuBtnTpl then
        fab = menuBtnTpl:Clone() ; stripScripts(fab)
        local us = fab:FindFirstChildOfClass("UIScale") ; if us then us.Scale = 1 end
        local lbl = fab:FindFirstChild("Label") or fab:FindFirstChildWhichIsA("TextLabel")
        if lbl then lbl.Text = "Xuan" ; lbl.AutoLocalize = false end
        fab.AnchorPoint = Vector2.new(0, 0)
        fab.Parent = gui
    else
        fab = nativeBtn(gui, "Xuan", UDim2.fromOffset(108, 42), UDim2.fromOffset(16, 120))
    end
    fab.Name = "Fab"
    fab.Visible = false

    closeBtn.MouseButton1Click:Connect(function()
        win.Visible = false ; fab.Visible = true
    end)
    fab.MouseButton1Click:Connect(function()
        win.Visible = true ; fab.Visible = false
    end)

    -- auto-size: follow the game's own UI scale (so it feels native on any
    -- device) but clamp so a small/phone screen never gets an overflowing box.
    local winScale = Instance.new("UIScale") ; winScale.Parent = win
    -- reuse the cloned button's OWN UIScale (a Menu-button clone already has one);
    -- a second UIScale would be ignored by Roblox, so the fab would never scale.
    local fabScale = fab:FindFirstChildOfClass("UIScale") or Instance.new("UIScale")
    fabScale.Parent = fab
    local function gameScale()
        local s = 1
        pcall(function()
            local holder = PG:FindFirstChild("Menu") and PG.Menu:FindFirstChild("Holder")
            local u = holder and holder:FindFirstChildOfClass("UIScale")
            if u then s = u.Scale end
        end)
        return s
    end
    -- top edge: sit just under the game's own Level/Menu HUD. That element
    -- already carries the game's own scale + inset, so anchoring to it keeps us
    -- clear of the menu on every device (phone included) without guessing.
    local function hudTop()
        -- the HUD's Level bar + Menu button sit top-left; their elements are
        -- named generically ("Label"/"LevelText") so we match by TEXT instead,
        -- and take the lower of the two bottoms. That tracks the game's own
        -- scale, so on a phone (where the HUD is bigger/lower) we still land
        -- just under it. Fallback 125 ~ the Menu button bottom on desktop.
        local y = 125
        pcall(function()
            local hud = PG:FindFirstChild("HUD")
            if not hud then return end
            local best
            for _, d in ipairs(hud:GetDescendants()) do
                if (d:IsA("TextLabel") or d:IsA("TextButton")) and d.Visible and d.AbsoluteSize.Y > 0 then
                    local t = tostring(d.Text)
                    local ap = d.AbsolutePosition
                    if (t == "Menu" or t:match("^Level")) and ap.X < 260 and ap.Y < 260 then
                        local b = ap.Y + d.AbsoluteSize.Y
                        if not best or b > best then best = b end
                    end
                end
            end
            if best then y = best end
        end)
        return math.clamp(y + 12, 44, 420)
    end
    local function fit()
        local cam = workspace.CurrentCamera
        if not cam then return end
        local vp = cam.ViewportSize
        local topY = hudTop()
        -- this ScreenGui ignores the gui inset, so a child's AbsolutePosition
        -- comes out as (offset - inset). Add the inset back so the window lands
        -- exactly at the screen Y we want (just under the HUD menu), not ~58px
        -- higher where it would clip the Level/Menu bar.
        local insetY = 0
        pcall(function() insetY = game:GetService("GuiService"):GetGuiInset().Y end)
        win.Position = UDim2.fromOffset(12, topY + insetY)
        fab.Position = UDim2.fromOffset(12, topY + insetY)
        -- never overflow: full width has a little slack, and from topY down we
        -- stop ~80px short of the bottom (room for the skill bar).
        local fitW = (vp.X * 0.94) / WIN_W
        local fitH = (vp.Y - topY - 80) / WIN_H
        local s = math.clamp(math.min(gameScale(), fitW, fitH), 0.4, 1.3)
        winScale.Scale = s
        -- the minimized tab is a clone of the game's own Menu button; scale it to
        -- match that button's LIVE rendered size (not the window's clamp) so the
        -- two read as identical and it tracks the game's scaling on phone/desktop.
        local fs = s
        pcall(function()
            if menuBtnTpl and fab.Size.Y.Offset > 0 then
                fs = menuBtnTpl.AbsoluteSize.Y / fab.Size.Y.Offset
            end
        end)
        fabScale.Scale = fs
    end
    fit()
    pcall(function()
        workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(fit)
    end)
    task.spawn(function()
        while _G.XuanBossStick and _G.XuanBossStick.gen == GEN do task.wait(2) ; pcall(fit) end
    end)

    HUB.gui = gui
    HUB.state = S
end)
if not _guiOk then warn("[XuanBossStick] GUI build error: " .. tostring(_guiErr)) end

print("[XuanBossStick] loaded | bosses=" .. tostring(#ROSTER) .. " | stickOn=" .. tostring(S.stickOn) .. " | worldBossAlert=" .. tostring(S.bossAlertOn) .. " | gui=" .. tostring(_guiOk))
