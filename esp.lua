-- chop_tree_esp.lua
-- ESP for "Chop a Tree and Grow an Egg".
-- Targets: rare mutation (Divine/Astral/Glitched/Nebula/Candy Cane, any fruit) and
-- Giant size >= threshold% (any fruit), PLUS fallen GroundFruits carrying
-- Divine/Astral/Nebula/Glitched or Giant >= 1000%. (ESP Quantum Berry sudah dibuang.)
--
-- The map uses StreamingEnabled: far zones (their trees + fruit) are NOT sent to
-- the client, so a plain scan misses far fruit. We force-stream each zone region
-- with Player:RequestStreamAroundAsync (verified working here), read the fruit
-- attributes while loaded, then cache the world position so the ESP marker stays
-- even after the fruit streams out again.
--
-- Fruit data lives on the tree (tagged "FruitTree"): Fruit, Mutation, Giant,
-- State, TreeId. Giant = size % bonus (giantLabel(1000) -> "Giant +1000%").

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local UIS = game:GetService("UserInputService")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")
local TextService = game:GetService("TextService")
-- Some executor/inject contexts (seen on Potassium) hand us a NIL LocalPlayer for a
-- moment at load time. If we captured that nil, the marker loop (LP.Character) and the
-- Risk loop (AC.hrp -> LP.Character) would index a nil LP every frame and flood the
-- console with thousands of "index nil with 'Character'" errors. Wait (bounded) until
-- it resolves so LP is never nil for the rest of the script.
local LP = Players.LocalPlayer
if not LP then
    local t0 = os.clock()
    repeat task.wait() until Players.LocalPlayer or os.clock() - t0 > 10
    LP = Players.LocalPlayer
end

-- Server hop: jump to a RANDOM instance of the SAME place via TeleportService. This
-- changes SERVER (new game session), NOT the character's position inside the game,
-- so it is not the bannable kind. Only runs on button press (opt-in, default idle).
local HOP_MAX = 7       -- look for servers BELOW this (fewer players = more free fruit)
local HOP_TRY_LIMIT = 6 -- how many instances to try before falling back to normal matchmaking
local HOP_LABEL = "Server Hop (<" .. HOP_MAX .. ")"
local hopping = false

-- Hop state kept across TeleportInitFailed events so we can try another candidate
-- if the target server turns out to be closed (1-player servers are transient -> 279).
local hopList, hopIdx, hopSetText = nil, 0, nil
local function hopSet(t) if hopSetText then hopSetText(t) end end

local function hopAttempt()
    if not hopping then return end
    hopIdx = hopIdx + 1
    if not hopList or hopIdx > #hopList or hopIdx > HOP_TRY_LIMIT then
        -- Candidate instances exhausted / too many failures -> normal matchmaking. In
        -- this game almost ALL servers are 1-player, so matchmaking too will almost
        -- surely land a quiet server, and it is immune to error 279 (does not point at
        -- a specific transient instance).
        hopping = false -- whatever the result, do not retry (avoid an endless loop)
        hopSet("Fallback matchmaking...")
        local ok = pcall(function() TeleportService:Teleport(game.PlaceId, LP) end)
        if not ok then
            hopSet("All failed, try again")
            task.wait(3); hopSet(HOP_LABEL)
        end
        return
    end
    hopSet(("Switching... (try %d)"):format(hopIdx))
    local ok = pcall(function()
        TeleportService:TeleportToPlaceInstance(game.PlaceId, hopList[hopIdx], LP)
    end)
    if not ok then task.wait(0.4); hopAttempt() end
end

-- One listener: every teleport that FAILS at the init stage (server closed/not
-- found/full) -> try the next candidate. (Error 279 "no response" happens AFTER a
-- successful init, at which point the old session is already dead -> cannot
-- auto-retry, just press the button again.)
TeleportService.TeleportInitFailed:Connect(function(plr, _result, _msg)
    if plr ~= LP or not hopping then return end
    task.wait(0.6)
    hopAttempt()
end)

local function serverHop(setText)
    if hopping then return end
    hopping = true
    setText("Finding server...")
    task.spawn(function()
        local placeId, jobId = game.PlaceId, game.JobId
        -- request() instead of HttpGet so status 429 is readable (fallback to HttpGet if absent)
        local reqFn = (syn and syn.request) or (http and http.request) or http_request or request
        local candidates, cursor, pages = {}, "", 0
        local gotData = false
        repeat
            local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100"):format(placeId)
            if cursor ~= "" then url = url .. "&cursor=" .. cursor end
            local body, httpStatus
            if reqFn then
                local ok, res = pcall(reqFn, { Url = url, Method = "GET" })
                if ok and type(res) == "table" then
                    httpStatus = res.StatusCode
                    body = res.Body
                end
            end
            if not body then
                local ok, r = pcall(function() return game:HttpGet(url) end)
                if ok then body = r end
            end
            if httpStatus == 429 then task.wait(3) end -- rate limited, give it a breather
            if type(body) == "string" then
                local ok, data = pcall(function() return HttpService:JSONDecode(body) end)
                if ok and type(data) == "table" then
                    gotData = true
                    -- sortOrder=Asc: the QUIETEST servers come first. Take those below
                    -- HOP_MAX and not full; once we hit a server >= HOP_MAX, the rest
                    -- are >= too -> stop paging.
                    local reachedHigh = false
                    for _, s in ipairs(data.data or {}) do
                        if type(s.playing) == "number" and type(s.maxPlayers) == "number"
                            and s.id ~= jobId then
                            if s.playing < HOP_MAX and s.playing < s.maxPlayers then
                                candidates[#candidates + 1] = s.id
                            elseif s.playing >= HOP_MAX then
                                reachedHigh = true
                            end
                        end
                    end
                    cursor = reachedHigh and "" or (data.nextPageCursor or "")
                else
                    cursor = ""
                end
            else
                cursor = ""
            end
            pages = pages + 1
        until cursor == "" or pages >= 6 or #candidates >= 60

        if #candidates == 0 then
            -- No candidate <7. A successful fetch = game is busy; a failed fetch =
            -- just try normal matchmaking as a last resort.
            if gotData then
                setText("No server <" .. HOP_MAX .. " :(")
                task.wait(3); setText(HOP_LABEL); hopping = false
            else
                hopping = false
                setText("HTTP failed, matchmaking...")
                local ok = pcall(function() TeleportService:Teleport(placeId, LP) end)
                if not ok then setText("Total failure, try again"); task.wait(3); setText(HOP_LABEL) end
            end
            return
        end

        -- Shuffle candidates (Fisher-Yates) so each retry touches a different server.
        for i = #candidates, 2, -1 do
            local j = math.random(1, i)
            candidates[i], candidates[j] = candidates[j], candidates[i]
        end
        hopList, hopIdx, hopSetText = candidates, 0, setText
        hopAttempt()
    end)
end

-- Top-tier "jackpot" mutation targets. Nama PERSIS server (verif dari Config.Mutations).
-- Urut rarity index: Astral(16) < Nebula(17) < Divine(18) < Glitched(19). Candy Cane(9) =
-- mutasi event Natal (Chance natural 0). "Candy Cane" ADA SPASI -> wajib bracket key.
-- Dipakai ESP (wantCache) DAN auto-chop (rareHit/jackpot) sekaligus -- 1 edit kena semua.
local MUT = { Divine = true, Astral = true, Glitched = true, Nebula = true, ["Candy Cane"] = true }

-- Per-mutation color (from EggGame.Config, measured) -> label tinted by mutation.
local MUT_COLOR = {
    Normal = Color3.fromRGB(235, 235, 235), Shiny = Color3.fromRGB(235, 235, 245),
    Wet = Color3.fromRGB(60, 160, 255), Electric = Color3.fromRGB(255, 230, 60),
    Toxic = Color3.fromRGB(110, 230, 60), Gold = Color3.fromRGB(255, 205, 45),
    Volcanic = Color3.fromRGB(255, 90, 40), Diamond = Color3.fromRGB(120, 225, 255),
    Frozen = Color3.fromRGB(165, 210, 255), Rainbow = Color3.fromRGB(255, 120, 200),
    ["Dark Matter"] = Color3.fromRGB(170, 90, 255), Void = Color3.fromRGB(120, 100, 180),
    Astral = Color3.fromRGB(78, 84, 214), Divine = Color3.fromRGB(236, 206, 140),
    Glitched = Color3.fromRGB(214, 72, 196), Nebula = Color3.fromRGB(255, 112, 186),
    ["Candy Cane"] = Color3.fromRGB(235, 22, 53),
}
local SIZE_COLOR = Color3.fromRGB(255, 180, 60)

-- Force-stream points along the tree corridor (measured live: all trees in
-- Z[-46..46], X 120..1491). IMPORTANT: one RequestStreamAroundAsync only streams
-- ~80-100 studs (NOT the StreamingTargetRadius of 384) -> points MUST be tight,
-- spacing 100; spread them out and ~14% of trees fall through the gaps between
-- points. Spacing 100 MEASURED 125/125. Written as a literal (not a loop) so it does
-- not add locals to a chunk already near the 200 limit.
local SCAN_X = { 50, 150, 250, 350, 450, 550, 650, 750, 850, 950, 1050, 1150, 1250, 1350, 1450, 1550 }
local SCAN_INTERVAL = 4

local S = {
    espOn = true,
    glow = true,      -- chams: Highlight tembus dinding di pohon + buahnya (ikut filter ESP yang sama)
    deepScan = true,
    iron = true,
    mut = true,
    giant = true,
    -- Giant fruit is rolled in the 100..1000% range (MinPercent=100), and most sit
    -- in the low hundreds -- a default of 1000 almost never matches. Default 100 =
    -- show ALL giant fruit; raise it if you only want the very biggest.
    giantMin = 100,
    -- ===== Auto Chop (all DEFAULT OFF -- risky features, opt-in) =====
    autoRare = false, -- auto-chop MUTATED Quantum Berry + rare (Divine/Astral/Nebula/Glitched/1000%); hop if empty
    autoFarm = false, -- auto-chop ALL Quantum Berry (volume) + rare; sapuan satu-arah spt choco, train when empty (stay, no hop)
    antiHit = false,  -- swerve to avoid other players so you do not get hit
    risk = false,     -- RED: phase through obstacles (trees/walls) by noclipping the OBSTACLE
                      -- + instant interact: auto-pickup RARE ground fruit (main manual)
    warn2x = false,   -- RED: 2x move speed (blatant exploit, DWYOR-gated confirm before enabling)
    autoChoco = false,-- auto-chop trees carrying the Chocolate (event) mutation
    autoSnowy = false,-- auto-chop ALL trees with a SnowLayers child (snowy trees); sweep spt farm, STAY only
    chocoHop = false, -- Choco mode: false = Stay (go Base/train when empty), true = Hop to a new server
    autoSpin = false, -- auto-spin Holiday lucky wheel while you have FREE spins (never auto-buy)
    antiAfk = true,   -- default ON: Anti-AFK multi-lapis (Idled + VirtualInputManager) spt choco.
                      -- ESP murni pasif -> tanpa ini game meng-AFK-kick & AfkHopClient rejoin terus,
                      -- pola itu yang (dugaan user, gausah ukur) bikin akun ESP kena ban. Choco aman.
    -- UI: tab panel aktif ("hop" = ESP/scan/hop, "auto" = auto chop, "snipe" = list
    -- server dari monitor). Disimpan supaya buka lagi di mode terakhir. Bukan boolean
    -- -> tidak ikut dikoersi di loadCfg.
    tab = "hop",
    -- Key SNIPE mode: diketik user DI GUI (BUKAN di source -> buyer tak pernah lihat),
    -- disimpan ke device biar tak ketik ulang. Divalidasi SERVER-SIDE oleh frame; overlay
    -- hitam cuma UX. String -> tidak ikut koersi boolean di loadCfg.
    snipeKey = "",
    -- ===== Auto Hunt (SNIPE) -- DEFAULT OFF (risiko: teleport beruntun antar server, DWYOR) =====
    -- Hop ke server sniped yg ada rare (mutasi terpilih) lalu chop di sana, berulang. huntMut =
    -- mutasi mana yg diburu, dipilih lewat chip di window Snipe (multi on/off). Default semua ON.
    autoHunt = false,
    huntMut = { Divine = true, Astral = true, Glitched = true, Nebula = true, ["Candy Cane"] = true },
    -- Size >= 1000% (giant) juga target buru. "+1000%" di label monitor itu SIZE, bukan
    -- mutasi, jadi butuh saklar sendiri (chip "Big (1000%+)"). Default ON (ikut "Semua").
    huntBig = true,
}

-- === Auto-save config ===
-- ESP settings are saved to an executor file so they do NOT reset to default on
-- every re-run/rejoin (e.g. Size >= 700 must stay 700, not fall back to 100). pcall
-- everywhere: some executors lack writefile/readfile/isfile.
local CFG_FILE = "flb_esp_config.json"
local PERSIST = { "espOn", "glow", "deepScan", "iron", "mut", "giant", "giantMin",
    "autoRare", "autoFarm", "antiHit", "risk", "warn2x", "autoChoco", "autoSnowy", "chocoHop", "autoSpin", "antiAfk", "tab", "snipeKey",
    "autoHunt", "huntMut", "huntBig" }

local function saveCfg()
    local t = {}
    for _, k in ipairs(PERSIST) do t[k] = S[k] end
    local ok, enc = pcall(function() return HttpService:JSONEncode(t) end)
    if ok and type(writefile) == "function" then pcall(writefile, CFG_FILE, enc) end
end

local function loadCfg()
    if type(isfile) ~= "function" or type(readfile) ~= "function" or not isfile(CFG_FILE) then return end
    local ok, data = pcall(function() return HttpService:JSONDecode(readfile(CFG_FILE)) end)
    if not ok or type(data) ~= "table" then return end
    for _, k in ipairs(PERSIST) do
        if data[k] ~= nil then S[k] = data[k] end
    end
    -- Guard against a corrupt file / manual edit: giantMin must be a multiple of 100
    -- in 100..1000, toggles must be boolean (JSONDecode can return unexpected types).
    if type(S.giantMin) ~= "number" then S.giantMin = 100 end
    S.giantMin = math.clamp(math.floor(S.giantMin / 100 + 0.5) * 100, 100, 1000)
    for _, k in ipairs({ "espOn", "glow", "deepScan", "iron", "mut", "giant",
        "autoRare", "autoFarm", "antiHit", "risk", "warn2x", "autoChoco", "autoSnowy", "chocoHop", "autoSpin", "antiAfk", "autoHunt", "huntBig" }) do
        S[k] = S[k] and true or false
    end
    -- tab hanya boleh "hop" / "auto" / "snipe" (file bisa rusak atau nilai versi lama)
    if S.tab ~= "auto" and S.tab ~= "snipe" then S.tab = "hop" end
    if type(S.snipeKey) ~= "string" then S.snipeKey = "" end
    -- huntMut harus tabel 5 mutasi berisi boolean (file bisa rusak / versi lama). Normalisasi.
    do
        local hm = (type(S.huntMut) == "table") and S.huntMut or {}
        S.huntMut = {}
        for _, m in ipairs({ "Divine", "Astral", "Glitched", "Nebula", "Candy Cane" }) do
            S.huntMut[m] = (hm[m] ~= false) -- default ON kecuali eksplisit false
        end
    end
end

loadCfg()

-- ===== Anti-AFK multi-lapis (port dari choco; S.antiAfk default ON) =====
-- ESP ini pasif total -> tanpa ini game meng-AFK-kick lalu AfkHopClient rejoin terus,
-- dan pola rejoin-AFK itulah (dugaan user) yang bikin akun ESP kena ban sedangkan choco
-- aman. "gausah ukur" -> tiru persis mekanisme choco yang terbukti selamat.
-- Dibungkus do-block supaya ke-4 local-nya LEPAS lagi -> tak makan jatah 200-local chunk
-- utama (lihat catatan AC di bawah). Connection & thread tetap hidup via closure.
do
    local VirtualUser = game:GetService("VirtualUser")
    local VIM_OK, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
    local function pulseInput()
        pcall(function()
            VirtualUser:CaptureController()
            VirtualUser:ClickButton2(Vector2.new())
        end)
        -- VirtualUser saja TIDAK memicu UserInputService.InputBegan, jadi AfkHopClient tetap
        -- menuju batasnya & force-rejoin. Kirim key Unknown yang tak berefek untuk mereset
        -- jam input AfkHopClient juga.
        local sentVim = false
        if VIM_OK and VIM then
            sentVim = pcall(function()
                VIM:SendKeyEvent(true, Enum.KeyCode.Unknown, false, game)
                task.wait(0.05)
                VIM:SendKeyEvent(false, Enum.KeyCode.Unknown, false, game)
            end)
        end
        if not sentVim and type(firesignal) == "function" then
            pcall(firesignal, UIS.InputBegan, {
                UserInputType = Enum.UserInputType.Keyboard,
                KeyCode = Enum.KeyCode.Unknown,
            }, false)
        end
    end
    LP.Idled:Connect(function()
        if S.antiAfk then pulseInput() end
    end)
    task.spawn(function()
        while true do
            task.wait(math.random(65, 110))
            if S.antiAfk then
                pulseInput()
                pcall(function()
                    local cam = workspace.CurrentCamera
                    if cam and cam.CameraType == Enum.CameraType.Custom then
                        local ang = (math.random(0, 1) == 0 and 1 or -1) * math.rad(0.4)
                        cam.CFrame = cam.CFrame * CFrame.Angles(0, ang, 0)
                    end
                end)
            end
        end
    end)
end

-- All Auto Chop state/functions/buttons live in ONE table AC so we only add 1 local
-- to this chunk (the chunk is already near Luau's 200-local limit -- see the UI note).
local AC = {
    msg = "",
    REACH = 12,
    GROUND_MUT = { Divine = true, Astral = true, Nebula = true, Glitched = true },
    GROUND_MUT_ORDER = { "Glitched", "Divine", "Nebula", "Astral" },
    GROUND_GIANT_MIN = 1000,
}
-- ===== PENGAMAN "loop jangan mati" (liveness + watchdog) =====
-- Dulu SEMUA loop pakai `while gui.Parent do`. Saat game menghapus CoreGui/gethui (teleport/
-- reset lobi), gui.Parent jadi nil -> loop BERHENTI PERMANEN diam-diam: panel beku, auto chop
-- mati walau toggle masih kelihatan ON (bug nyata, terukur 2026-12-26: char ngambang, snowyCycle
-- tak pernah jalan, 29 pohon salju siap). Sekarang liveness dipindah ke token generasi di getgenv,
-- LEPAS dari GUI:
--   * reload aman: run baru menaikkan token -> loop lama matikan diri (AC.alive false) -> tak dobel.
--   * GUI dihapus game: loop TETAP hidup (cek AC.alive, bukan gui.Parent) -> auto chop lanjut.
-- Container (gui/markerGui) & panel dibangun lagi oleh watchdog (lihat akhir berkas).
AC._genv = (type(getgenv) == "function" and getgenv()) or _G
AC._genv.__fesp_gen = (AC._genv.__fesp_gen or 0) + 1
AC._gen = AC._genv.__fesp_gen
function AC.alive()
    return (not AC._dead) and AC._genv.__fesp_gen == AC._gen
end
-- Kembalikan ScreenGui yg ter-orphan (Parent nil) ke container terproteksi. Instance SAMA dipakai
-- lagi -> semua upvalue loop tetap valid (markers/panel langsung pulih tanpa rebuild). Kalau sudah
-- Destroy sejati, re-parent gagal diam (pcall) & Parent tetap nil -> caller tahu dari hasilnya.
function AC.rehome(g)
    if not g then return false end
    if g.Parent then return true end
    pcall(function()
        pcall(function() if typeof(syn) == "table" and syn.protect_gui then syn.protect_gui(g) end end)
        g.Parent = (gethui and gethui()) or game:GetService("CoreGui")
    end)
    if not g.Parent then pcall(function() g.Parent = game:GetService("CoreGui") end) end
    return g.Parent ~= nil
end
do
    local rs = game:GetService("ReplicatedStorage")
    local ok, t = pcall(function() return require(rs.EggGame.Trees) end)
    AC.Trees = ok and t or nil -- zone + recommendedForce module; nil = Auto Chop safely disabled
    -- Travel remote: FireServer("Base") -> training/base, FireServer("Trees") -> the tree
    -- farm. This is the game's OWN travel button remote (server-authorized teleport, not an
    -- exploit CFrame jump), used by Auto Chop Choco to skip the long base<->farm walk.
    local rem = rs:FindFirstChild("EggGame")
    rem = rem and rem:FindFirstChild("Remotes")
    AC.travelRemote = rem and rem:FindFirstChild("Travel")
    -- Instance Trees (BUKAN modul) memegang atribut tirai reset: CurtainClosed (farm tutup
    -- saat pergantian hari), CurtainOpenAt (kapan buka), CurtainNextClose (kapan reset
    -- berikut). Dipakai Auto Chop Choco: jangan maksa masuk saat tutup, jangan hop pas mau
    -- reset. Siklus 300 dtk (Curtain.CycleSeconds).
    local egg = rs:FindFirstChild("EggGame")
    AC.TreesInst = egg and egg:FindFirstChild("Trees")
end

-- Status tirai farm: closed(bool), detik sampai buka, detik sampai reset berikutnya.
function AC.curtain()
    local ti = AC.TreesInst
    if not ti then return false, 0, 999 end
    local now = workspace:GetServerTimeNow()
    local closed = ti:GetAttribute("CurtainClosed") == true
    local openAt = ti:GetAttribute("CurtainOpenAt")
    local nextClose = ti:GetAttribute("CurtainNextClose")
    local untilOpen = (typeof(openAt) == "number") and math.max(0, openAt - now) or 0
    local untilClose = (typeof(nextClose) == "number") and math.max(0, nextClose - now) or 999
    return closed, untilOpen, untilClose
end

-- cache[TreeId] = {pos=Vector3, fruit, mutation, giant, zone, t=os.clock()}
local cache = {}

function AC.hasGroundMut(mutStr)
    local s = tostring(mutStr or "")
    if AC.GROUND_MUT[s] then return s end
    for _, name in ipairs(AC.GROUND_MUT_ORDER) do
        if string.find(s, name, 1, true) then return name end
    end
    return nil
end

function AC.wantGroundCache(mutation, giant)
    return AC.hasGroundMut(mutation) ~= nil or (tonumber(giant) or 0) >= AC.GROUND_GIANT_MIN
end

function AC.readGroundFruits()
    local gf = workspace:FindFirstChild("GroundFruits")
    local char = LP and LP.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local origin = hrp and hrp.Position
    local seen = {}
    if gf then
        for _, m in ipairs(gf:GetChildren()) do
            if m:IsA("Model") or m:IsA("BasePart") then
                local gid = "gf:" .. tostring(m:GetAttribute("FruitUid") or m:GetDebugId())
                local fruit = tostring(m:GetAttribute("Fruit") or m.Name)
                local mutation = tostring(m:GetAttribute("Mutation") or "Normal")
                local giant = tonumber(m:GetAttribute("Giant")) or 0
                if AC.wantGroundCache(mutation, giant) then
                    local ok, piv = pcall(function() return m:GetPivot().Position end)
                    if ok and piv then
                        seen[gid] = true
                        cache[gid] = {
                            pos = piv,
                            fruit = fruit,
                            mutation = mutation,
                            giant = giant,
                            zone = 0,
                            isGround = true,
                            ref = m,
                            t = os.clock(),
                        }
                    end
                else
                    cache[gid] = nil
                end
            end
        end
    end
    -- Drop ground entries that disappeared while within normal streaming distance
    for id, e in pairs(cache) do
        if e.isGround and not seen[id] then
            if (not e.ref) or (not e.ref.Parent and origin and (e.pos - origin).Magnitude < 120) then
                cache[id] = nil
            end
        end
    end
end

local function wantCache(fruit, mutation, giant)
    -- Hanya buah SPESIAL: mutasi Divine/Astral/Glitched/Nebula/Candy Cane (buah apa pun)
    -- atau ukuran >= ambang. ESP Quantum Berry sudah dibuang (tidak berguna) -- QB kini
    -- diperlakukan seperti buah biasa: cuma dicache kalau punya mutasi/size rare.
    return MUT[mutation] == true
        or AC.hasGroundMut(mutation) ~= nil
        or giant >= S.giantMin
end

-- Read every tree currently STREAMED in: cache the targets, DROP the invalid ones.
-- Also reads fallen fruits in workspace.GroundFruits (Divine/Astral/Nebula/Glitched/1000%).
local function readStreamed()
    for _, tree in ipairs(CollectionService:GetTagged("FruitTree")) do
        local id = tostring(tree:GetAttribute("TreeId") or tree:GetDebugId())
        local hf = tree:FindFirstChild("HangingFruit")
        if tree:GetAttribute("State") == "Standing" and hf then
            local fruit = tostring(tree:GetAttribute("Fruit"))
            local mutation = tostring(tree:GetAttribute("Mutation"))
            local giant = tonumber(tree:GetAttribute("Giant")) or 0
            if wantCache(fruit, mutation, giant) then
                local ok, piv = pcall(function() return hf:GetPivot().Position end)
                if not ok then ok, piv = pcall(function() return tree:GetPivot().Position end) end
                if ok and piv then
                    cache[id] = { pos = piv, fruit = fruit, mutation = mutation, giant = giant,
                        zone = tonumber(tree:GetAttribute("Zone")) or 0, t = os.clock(), ref = tree }
                end
            else
                cache[id] = nil -- still standing but no longer a match (mutation/size changed) -> drop
            end
        else
            cache[id] = nil -- chopped (Felled) or fruit gone -> drop the marker NOW
        end
    end
    AC.readGroundFruits()
end

-- Hop is locked until this server's "initial scan" finishes (so we do not jump before
-- seeing what is here), signalled by firstScanDone + a loading bar. Opened by an
-- independent TIMER so it does not depend on RequestStreamAroundAsync behavior (see forceStream).
local firstScanDone = false
local scanStartClock = os.clock()
-- The tight sweep is now 16 points x 0.35 = ~5.6s; the Hop lock + loading bar are set
-- to 6s so they only lift AFTER the first scan has genuinely finished (not mid-way).
local INITIAL_SCAN_SECS = 6
task.delay(INITIAL_SCAN_SECS, function() firstScanDone = true end)

-- Force-stream far zones. RequestStreamAroundAsync SUCCEEDS at streaming content
-- (measured: 0 -> 19 far trees in 0.3s), but the call sometimes does not "return" in
-- some executor contexts -- if awaited, the scan loop can hang. So: fire it on a
-- separate thread (fire-and-forget), give the content `settle` seconds to arrive,
-- then the caller runs readStreamed. We never wait for the return -> every zone gets
-- its turn and the loop never freezes.
local function forceStream(pos, settle)
    task.spawn(function() pcall(function() LP:RequestStreamAroundAsync(pos, 2) end) end)
    task.wait(settle)
end

-- One scan pass. Read the streamed area; deep scan also tries to force-stream far
-- zones (without freezing the loop -- see forceStream).
local function scanOnce()
    -- Read the player's ALREADY-streamed area first: nearby fruit cannot be missed and
    -- goes straight into cache, independent of the force-stream churn below (force-
    -- streaming far zones can evict the nearby area before it is read).
    readStreamed()
    if S.deepScan then
        for _, x in ipairs(SCAN_X) do
            if not S.espOn then return end
            forceStream(Vector3.new(x, 5, 0), 0.35)
            readStreamed()
        end
    end
    -- Backup TTL for trees that STREAM OUT (can no longer be inspected): 20s. Nearby
    -- trees are re-read every cycle, so a VALID marker never hits the TTL; this is just
    -- a net for fruit that vanishes while far away (e.g. a day-reset).
    local now = os.clock()
    for id, e in pairs(cache) do
        if now - e.t > 20 then cache[id] = nil end
    end
end

-- ===== ESP markers: screen-space labels, anti-overlap =====
-- Previously each marker was a 3D BillboardGui; as soon as a few fruit were close
-- together their labels overlapped on screen and were unreadable. Now each fruit is
-- projected to screen coordinates, and colliding labels are PUSHED DOWN so none
-- overlap -- the NEAREST fruit keeps its true position, the rest stack below it.
-- Clean up any previous instance on re-execution so panels & loops never stack
do
    local cg = game:GetService("CoreGui")
    local roots = { cg }
    if gethui then table.insert(roots, gethui()) end
    for _, r in ipairs(roots) do
        for _, ch in ipairs(r:GetChildren()) do
            if ch.Name == "MozeTreeESPMarkers" or ch.Name == "MozeTreeESPUI" then
                ch:Destroy()
            end
        end
    end
end

local markerGui = Instance.new("ScreenGui")
markerGui.Name = "MozeTreeESPMarkers"
markerGui.ResetOnSpawn = false
markerGui.IgnoreGuiInset = true -- paired with WorldToViewportPoint (abs. top-left of screen)
markerGui.DisplayOrder = 10
markerGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
pcall(function()
    if typeof(syn) == "table" and syn.protect_gui then syn.protect_gui(markerGui) end
    markerGui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
end)
if not markerGui.Parent then markerGui.Parent = game:GetService("CoreGui") end

-- Scan loop lives AFTER markerGui so its `while markerGui.Parent` guard is valid: the
-- loop runs immediately on spawn, so markerGui must already exist (it did NOT when the
-- loop sat above -> ":336 index nil with 'Parent'", scan thread died, cache stayed empty).
-- Stops when the panel is destroyed (reload/close) -> no orphaned loop.
task.spawn(function()
    while AC.alive() do
        -- markerGui.Parent dicek DI SINI (bukan di `while`) biar loop tak mati saat GUI dihapus
        -- game: watchdog akan rehome markerGui, lalu scan lanjut sendiri.
        if markerGui.Parent and S.espOn then pcall(scanOnce) end
        task.wait((markerGui.Parent and S.espOn) and SCAN_INTERVAL or 1)
    end
end)

-- Instant updates when rare fruits drop or are picked up in workspace.GroundFruits
do
    local gfConns = {}
    local function hookGround(gf)
        for _, c in ipairs(gfConns) do c:Disconnect() end
        table.clear(gfConns)
        if not gf then return end
        table.insert(gfConns, gf.ChildAdded:Connect(function()
            if markerGui.Parent and S.espOn then task.defer(AC.readGroundFruits) end
        end))
        table.insert(gfConns, gf.ChildRemoved:Connect(function()
            if markerGui.Parent and S.espOn then task.defer(AC.readGroundFruits) end
        end))
        if markerGui.Parent and S.espOn then pcall(AC.readGroundFruits) end
    end
    hookGround(workspace:FindFirstChild("GroundFruits"))
    workspace.ChildAdded:Connect(function(ch)
        if markerGui.Parent and ch.Name == "GroundFruits" then hookGround(ch) end
    end)
    markerGui.Destroying:Connect(function()
        for _, c in ipairs(gfConns) do c:Disconnect() end
        table.clear(gfConns)
    end)
end

local LABEL_H = 22   -- height of each on-screen label (px)
local LABEL_GAP = 3  -- vertical gap when a label is pushed down
local markers = {}   -- markers[id] = { frame, lbl, w, lastLabel }

local function colorText(e)
    local minReq = e.isGround and AC.GROUND_GIANT_MIN or S.giantMin
    local big = e.giant >= minReq
    local prefix = e.isGround and "DROP " or ""
    if e.mutation ~= "Normal" then
        -- Mutated: show the mutation NAME + mutation color (+ size if big).
        local txt = prefix .. e.mutation .. " " .. e.fruit
        if big then txt = txt .. (" +%d%%"):format(e.giant) end
        local gmut = AC.hasGroundMut(e.mutation)
        return (MUT_COLOR[e.mutation] or (gmut and MUT_COLOR[gmut]) or Color3.fromRGB(255, 255, 255)), "[" .. txt .. "]"
    else
        -- Big but not mutated.
        return SIZE_COLOR, ("[%s+%d%% %s]"):format(prefix, e.giant, e.fruit)
    end
end

local function shown(e)
    if e.isGround then
        return (S.mut and AC.hasGroundMut(e.mutation) ~= nil)
            or (S.giant and e.giant >= AC.GROUND_GIANT_MIN)
    end
    local md = S.mut and (MUT[e.mutation] == true or AC.hasGroundMut(e.mutation) ~= nil)
    local gi = S.giant and e.giant >= S.giantMin
    -- ESP khusus mutasi rare + ukuran rare. Jalur Quantum Berry sudah dihapus.
    return md or gi
end

local function makeMarker()
    local frame = Instance.new("Frame")
    frame.AnchorPoint = Vector2.new(0.5, 0.5)
    frame.Size = UDim2.fromOffset(140, LABEL_H)
    frame.BackgroundColor3 = Color3.fromRGB(10, 13, 10)
    frame.BackgroundTransparency = 0.3 -- faint dark backdrop so text is readable in a busy scene
    frame.BorderSizePixel = 0
    frame.Visible = false
    frame.Parent = markerGui
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 5)
    corner.Parent = frame
    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromRGB(0, 0, 0)
    stroke.Thickness = 1
    stroke.Transparency = 0.5
    stroke.Parent = frame
    local lbl = Instance.new("TextLabel")
    lbl.BackgroundTransparency = 1
    lbl.Size = UDim2.new(1, -8, 1, 0)
    lbl.Position = UDim2.fromOffset(4, 0)
    lbl.Font = Enum.Font.GothamBold
    lbl.TextSize = 14
    lbl.TextStrokeTransparency = 0.4
    lbl.TextXAlignment = Enum.TextXAlignment.Center
    lbl.Parent = frame
    return { frame = frame, lbl = lbl, w = 140, lastLabel = nil }
end

-- Label width = text width + padding (GetTextSize can fail -> safe fallback). Measure
-- with the longest distance suffix ("00000m") so the width does not jump every meter.
local function fitWidth(m, labelText)
    if labelText == m.lastLabel then return end
    m.lastLabel = labelText
    local ok, sz = pcall(function()
        return TextService:GetTextSize(labelText .. "   00000m", 14, Enum.Font.GothamBold, Vector2.new(6000, LABEL_H))
    end)
    m.w = math.clamp((ok and sz and sz.X or 300) + 16, 120, 540)
    m.frame.Size = UDim2.fromOffset(m.w, LABEL_H)
end

local function rectsOverlap(ax, ay, aw, ah, bx, by, bw, bh)
    return ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah
end

-- RenderStepped (not Heartbeat): label positions must sync with the camera frame,
-- otherwise labels "swim" when the camera turns quickly.
local markerConn
markerConn = RunService.RenderStepped:Connect(function()
    if not markerGui.Parent then markerConn:Disconnect(); return end -- reload/close: stop, do not orphan
    if not LP then return end -- LocalPlayer not resolved -> bail (never flood on nil LP)
    if not S.espOn then
        for id, m in pairs(markers) do m.frame:Destroy(); markers[id] = nil end
        return
    end
    for id, m in pairs(markers) do
        if not cache[id] then m.frame:Destroy(); markers[id] = nil end
    end
    local char = LP.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local origin = hrp and hrp.Position or workspace.CurrentCamera.CFrame.Position
    local cam = workspace.CurrentCamera

    -- Collect what is shown, in FRONT of the camera (vp.Z>0), and inside the screen.
    local cand = {}
    for id, e in pairs(cache) do
        if e.isGround and e.ref then
            if e.ref.Parent then
                local okp, piv = pcall(function() return e.ref:GetPivot().Position end)
                if okp and piv then e.pos = piv end
            elseif (e.pos - origin).Magnitude < 120 then
                cache[id] = nil
                continue
            end
        end
        local vis = false
        if shown(e) then
            local vp, onScreen = cam:WorldToViewportPoint(e.pos)
            if vp.Z > 0 and onScreen then
                cand[#cand + 1] = { id = id, e = e, x = vp.X, y = vp.Y, dist = (e.pos - origin).Magnitude }
                vis = true
            end
        end
        if not vis and markers[id] then markers[id].frame.Visible = false end
    end

    -- Nearest wins: it keeps its true position, the rest are pushed down until they do
    -- not collide with an already-placed label -> nothing overlaps.
    table.sort(cand, function(a, b) return a.dist < b.dist end)

    local placed = {}
    for _, c in ipairs(cand) do
        local m = markers[c.id]
        if not m then m = makeMarker(); markers[c.id] = m end
        local color, text = colorText(c.e)
        m.lbl.TextColor3 = color
        fitWidth(m, text)
        m.lbl.Text = text .. "   " .. math.floor(c.dist) .. "m"

        local left, top = c.x - m.w / 2, c.y - LABEL_H / 2
        local guard = 0
        while guard < 60 do
            local hit = false
            for _, p in ipairs(placed) do
                if rectsOverlap(left, top, m.w, LABEL_H, p.x, p.y, p.w, p.h) then hit = true; break end
            end
            if not hit then break end
            top = top + (LABEL_H + LABEL_GAP)
            guard = guard + 1
        end
        placed[#placed + 1] = { x = left, y = top, w = m.w, h = LABEL_H }
        m.frame.Position = UDim2.fromOffset(left + m.w / 2, top + LABEL_H / 2)
        m.frame.Visible = true
    end
end)

-- ===== Glow / chams: Highlight TEMBUS DINDING pada target ESP =====
-- Marker teks di atas cuma kasih arah; user minta pohon + buahnya "glow biar keliatan
-- dimananya" tembus tembok (lihat contoh: pohon Quantum Berry +1000% nyala di balik
-- bangunan). Highlight DepthMode=AlwaysOnTop nempel ke INSTANCE aslinya: pohon
-- (Highlight pada Model ikut menyala-kan buah gantungnya) & buah jatuh. Warna = warna
-- mutasi, atau SIZE_COLOR utk giant Normal -> sekilas tahu jenisnya tanpa baca label.
-- Ikut filter yang SAMA dgn marker (shown()), jadi cuma target rare yang glow -> tak
-- pernah ada ratusan Highlight (mahal). Teks ESP TIDAK diubah (permintaan user: "esp
-- text biarin aja kek lama"). Semua digantung di tabel AC supaya tak nambah local di
-- chunk yang sudah mepet 200. Kontrol S.glow (default ON); OFF -> semua Highlight dibuang.
AC.glowHi = {}   -- AC.glowHi[id] = Highlight (satu per entri cache)

function AC.glowColorOf(e)
    if e.mutation ~= "Normal" then
        local gmut = AC.hasGroundMut(e.mutation)
        return MUT_COLOR[e.mutation] or (gmut and MUT_COLOR[gmut]) or Color3.fromRGB(255, 255, 255)
    end
    return SIZE_COLOR
end

function AC.clearGlow(id)
    local h = AC.glowHi[id]
    if h then pcall(function() h:Destroy() end); AC.glowHi[id] = nil end
end

function AC.clearAllGlow()
    for id in pairs(AC.glowHi) do AC.clearGlow(id) end
end

function AC.updateGlow()
    -- Buang yang basi: entri hilang dari cache, tak lagi lolos filter, atau instance-nya
    -- stream-out / kena tebang (Adornee hilang parent -> Highlight ikut mati).
    for id, h in pairs(AC.glowHi) do
        local e = cache[id]
        local ad = h.Adornee
        if (not e) or (not shown(e)) or (not ad) or (not ad.Parent) then AC.clearGlow(id) end
    end
    -- Pasang/segarkan untuk tiap target yang PUNYA instance (pohon/buah jatuh) & lolos filter.
    for id, e in pairs(cache) do
        local inst = e.ref
        if inst and inst.Parent and shown(e) then
            local h = AC.glowHi[id]
            if (not h) or (not h.Parent) then
                h = Instance.new("Highlight")
                h.Name = "MozeGlow"
                h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop  -- tembus dinding
                h.FillTransparency = 0.5
                h.OutlineTransparency = 0
                h.Adornee = inst
                h.Parent = inst   -- ikut hancur saat instance stream-out/ditebang -> auto-bersih
                AC.glowHi[id] = h
            end
            local col = AC.glowColorOf(e)
            h.FillColor = col
            h.OutlineColor = col
        end
    end
end

-- Loop lepas (0.3s): Highlight otomatis mengikuti adornee tiap frame, jadi tak perlu
-- per-RenderStepped. Bekukan (tanpa clear) saat markerGui sesaat ter-orphan supaya tak
-- kedip; clear HANYA saat user matikan ESP/Glow, atau saat panel ditutup (AC.alive=false).
task.spawn(function()
    while AC.alive() do
        if S.espOn and S.glow and markerGui.Parent then
            pcall(AC.updateGlow)
        elseif (not S.espOn or not S.glow) and next(AC.glowHi) then
            AC.clearAllGlow()
        end
        task.wait(0.3)
    end
    AC.clearAllGlow()
end)

-- ===== GUI =====
local function mk(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do o[k] = v end
    o.Parent = parent
    return o
end

local gui = Instance.new("ScreenGui")
gui.Name = "MozeTreeESPUI"
gui.ResetOnSpawn = false
-- Top-left overlaps the game's own HUD; render above it (and above the ESP markers at 10)
-- so the panel is never hidden behind the shop/stat buttons there.
gui.DisplayOrder = 25
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
pcall(function()
    if typeof(syn) == "table" and syn.protect_gui then syn.protect_gui(gui) end
    gui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
end)
if not gui.Parent then gui.Parent = game:GetService("CoreGui") end

local main = mk("Frame", {
    Size = UDim2.fromOffset(240, 416),
    Position = UDim2.new(0, 20, 0, 20),
    BackgroundColor3 = Color3.fromRGB(22, 26, 22),
    BorderSizePixel = 0,
    Active = true,
}, gui)
mk("UICorner", { CornerRadius = UDim.new(0, 10) }, main)
mk("UIStroke", { Color = Color3.fromRGB(70, 120, 70), Thickness = 1.5 }, main)

-- ====== Auto-resize (mobile) + Minimize ======
-- The panel is tall (240x614, many toggles). On a short phone screen it used to run off
-- the top/bottom ("tembus layar"): it was centred with a fixed -291 offset while a UIScale
-- shrank only the visuals, so the unscaled offset pushed the top off-screen. Fix: PIN it
-- top-left (Position y=20, grows downward only) and scale so the SCALED height always fits
-- the viewport (<= vpY-40 => 20px top + 20px bottom margin), width <= 45% vpX, never
-- upscaled (cap 1), floor 0.4 so text stays legible. Top-pinned + a fitting height = always
-- fully on-screen. All refs live in ONE table UI so we add no locals to a chunk near 200.
main.ClipsDescendants = true -- so minimize can clip the body
local UI = { full = UDim2.fromOffset(240, 416), collapsed = false }
UI.scale = mk("UIScale", { Scale = 1 }, main)
-- Jepit posisi panel supaya SELALU utuh di layar (tak bisa ditarik/terlempar ke luar).
-- Pakai ukuran & batas yang SUDAH ter-skala (AbsoluteSize) relatif ke ScreenGui `gui`,
-- jadi ikut benar walau UIScale mengecilkan panel di HP.
UI.clampPos = function()
    local b = gui.AbsoluteSize
    local sz = main.AbsoluteSize
    if b.X <= 0 or b.Y <= 0 then return end
    local x = math.clamp(main.Position.X.Offset, 0, math.max(0, b.X - sz.X))
    local y = math.clamp(main.Position.Y.Offset, 0, math.max(0, b.Y - sz.Y))
    main.Position = UDim2.fromOffset(x, y)
end
UI.applyScale = function()
    local cam = workspace.CurrentCamera
    local vp = (cam and cam.ViewportSize) or Vector2.new(1280, 720)
    -- IKUT SKALA GAME (user: "ui ga ngikut game size, beda2 tiap HP/PC jadi ga nyatu"): basis =
    -- UIScale window setelan ASLI game -- SUMBER SAMA dgn XuanHub -> panel ESP skalanya seragam
    -- dgn hub & UI game di SEMUA device, bukan heuristik sendiri. Terukur di PC gameScale=1 (jadi
    -- PC TIDAK berubah). Lalu di-fit biar tak tembus layar HP (maks ~62% tinggi, ~34% lebar).
    -- Floor 0.4 biar teks tetap terbaca; atap 1.3 biar bisa ikut membesar kalau game upscale.
    local g = 1
    pcall(function()
        local grp = LP.PlayerGui:FindFirstChild("SettingsMenu")
        grp = grp and grp:FindFirstChild("Group")
        local u = grp and grp:FindFirstChildWhichIsA("UIScale")
        if u and u.Scale > 0 then g = u.Scale end
    end)
    local s = math.min(g, (vp.Y * 0.62) / 416, (vp.X * 0.34) / 240)
    UI.scale.Scale = math.clamp(s, 0.4, 1.3)
    UI.clampPos()   -- setelah resize/rotasi layar, tarik balik kalau jadi keluar layar
end
-- Minimize: collapse to just the bar height (body clipped). Does not touch ESP/scan.
UI.toggleMin = function()
    UI.collapsed = not UI.collapsed
    main.Size = UI.collapsed and UDim2.fromOffset(240, 30) or UI.full
    if UI.minBtn then UI.minBtn.Text = UI.collapsed and "+" or "\xE2\x80\x93" end
    if UI.clampPos then task.defer(UI.clampPos) end   -- re-jepit setelah ukuran berubah (AbsoluteSize update frame berikut)
end
-- Follow rotation / screen resize: viewport changes -> recompute the scale.
UI.hook = function()
    local c = workspace.CurrentCamera
    if c then c:GetPropertyChangedSignal("ViewportSize"):Connect(UI.applyScale) end
end
UI.hook()
workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function() UI.hook(); UI.applyScale() end)
UI.applyScale()
-- SettingsMenu bisa load SESUDAH panel dibuat -> gameScale awal masih 1. Re-apply beberapa detik
-- pertama biar begitu skala game tersedia, panel langsung ikut (tak perlu nunggu rotasi layar).
task.spawn(function() for _ = 1, 8 do task.wait(1); if not AC.alive() then return end; UI.applyScale() end end)

local bar = mk("Frame", {
    Size = UDim2.new(1, 0, 0, 30),
    BackgroundColor3 = Color3.fromRGB(36, 50, 36),
    BorderSizePixel = 0,
}, main)
mk("UICorner", { CornerRadius = UDim.new(0, 10) }, bar)
mk("TextLabel", {
    Size = UDim2.new(1, -64, 1, 0),
    Position = UDim2.fromOffset(10, 0),
    BackgroundTransparency = 1,
    Text = "Fruit ESP",
    TextColor3 = Color3.fromRGB(235, 245, 235),
    Font = Enum.Font.GothamBold,
    TextSize = 14,
    TextXAlignment = Enum.TextXAlignment.Left,
}, bar)
local btnClose = mk("TextButton", {
    Size = UDim2.fromOffset(26, 26),
    Position = UDim2.new(1, -28, 0, 2),
    BackgroundColor3 = Color3.fromRGB(170, 60, 70),
    Text = "X",
    TextColor3 = Color3.fromRGB(255, 255, 255),
    Font = Enum.Font.GothamBold,
    TextSize = 13,
}, bar)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, btnClose)
-- Minimize: left of the X button. "–" = collapse, becomes "+" when collapsed.
UI.minBtn = mk("TextButton", {
    Size = UDim2.fromOffset(26, 26),
    Position = UDim2.new(1, -56, 0, 2),
    BackgroundColor3 = Color3.fromRGB(70, 90, 70),
    Text = "\xE2\x80\x93",
    TextColor3 = Color3.fromRGB(255, 255, 255),
    Font = Enum.Font.GothamBold,
    TextSize = 16,
}, bar)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, UI.minBtn)
UI.minBtn.MouseButton1Click:Connect(UI.toggleMin)

-- Tiga tab mode di bawah judul: "HOP" (ESP/scan/hop/join), "AUTO" (auto chop) &
-- "SNIPE" (list server dari monitor). Panel dulu 614px -> kepanjangan di HP; dipecah
-- jadi halaman pendek (lihat setTab). Tombol dikecilin jadi 72px biar 3 muat di 240.
local function tabBtn(x, label)
    local b = mk("TextButton", {
        Size = UDim2.fromOffset(72, 24),
        Position = UDim2.fromOffset(x, 34),
        BackgroundColor3 = Color3.fromRGB(40, 48, 40),
        Text = label,
        TextColor3 = Color3.fromRGB(235, 245, 235),
        Font = Enum.Font.GothamBold,
        TextSize = 12,
    }, main)
    mk("UICorner", { CornerRadius = UDim.new(0, 6) }, b)
    return b
end
UI.tabHop = tabBtn(10, "HOP")
UI.tabAuto = tabBtn(86, "AUTO")
UI.tabSnipe = tabBtn(162, "SNIPE")

local function rowBtn(y)
    local b = mk("TextButton", {
        Size = UDim2.new(1, -20, 0, 26),
        Position = UDim2.fromOffset(10, y),
        BackgroundColor3 = Color3.fromRGB(48, 60, 48),
        Text = "",
        TextColor3 = Color3.fromRGB(240, 245, 240),
        Font = Enum.Font.GothamMedium,
        TextSize = 13,
    }, main)
    mk("UICorner", { CornerRadius = UDim.new(0, 6) }, b)
    return b
end

local bESP = rowBtn(38)
local bDeep = rowBtn(70)
local bIron = rowBtn(102)
local bMut = rowBtn(134)
local bGiant = rowBtn(166)

-- giant threshold -/+ on the giant row's right side
local bMinus = mk("TextButton", {
    Size = UDim2.fromOffset(24, 26), Position = UDim2.fromOffset(150, 166),
    BackgroundColor3 = Color3.fromRGB(60, 74, 60), Text = "-",
    TextColor3 = Color3.fromRGB(255, 255, 255), Font = Enum.Font.GothamBold, TextSize = 16,
}, main)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, bMinus)
local bPlus = mk("TextButton", {
    Size = UDim2.fromOffset(24, 26), Position = UDim2.fromOffset(196, 166),
    BackgroundColor3 = Color3.fromRGB(60, 74, 60), Text = "+",
    TextColor3 = Color3.fromRGB(255, 255, 255), Font = Enum.Font.GothamBold, TextSize = 16,
}, main)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, bPlus)

-- Glow (chams tembus dinding) toggle. AC.bGlow (bukan local) biar tak nambah local di
-- chunk yang sudah mepet 200. Posisi Y diatur ulang oleh setTab() -> 230 cuma sementara.
AC.bGlow = rowBtn(230)

-- Server hop action button (not a toggle: one press -> find a server & switch)
local bHop = rowBtn(198)
bHop.Text = HOP_LABEL
bHop.BackgroundColor3 = Color3.fromRGB(56, 92, 140)
bHop.MouseButton1Click:Connect(function()
    -- Hop is locked until this server's initial sweep finishes -> do not jump before
    -- knowing what is here (no point hopping if there is a Divine on this server).
    if not firstScanDone or hopping then return end
    serverHop(function(t) bHop.Text = t end)
end)

-- INITIAL sweep loading bar: shown until this server's first scan finishes, then gone.
-- While shown, the Hop button above is locked (greyed out).
local loadTrack = mk("Frame", {
    Position = UDim2.fromOffset(10, 228),
    Size = UDim2.new(1, -20, 0, 18),
    BackgroundColor3 = Color3.fromRGB(16, 20, 16),
    BorderSizePixel = 0,
}, main)
mk("UICorner", { CornerRadius = UDim.new(0, 5) }, loadTrack)
local loadFill = mk("Frame", {
    Size = UDim2.new(0, 0, 1, 0),
    BackgroundColor3 = Color3.fromRGB(56, 110, 180),
    BorderSizePixel = 0,
}, loadTrack)
mk("UICorner", { CornerRadius = UDim.new(0, 5) }, loadFill)
local loadLbl = mk("TextLabel", {
    Size = UDim2.fromScale(1, 1),
    BackgroundTransparency = 1,
    Text = "",
    TextColor3 = Color3.fromRGB(225, 235, 245),
    Font = Enum.Font.GothamBold,
    TextSize = 10,
    TextStrokeTransparency = 0.5,
}, loadTrack)

local status = mk("TextLabel", {
    Size = UDim2.new(1, -20, 0, 42),
    Position = UDim2.fromOffset(10, 250),
    BackgroundColor3 = Color3.fromRGB(14, 18, 14),
    BorderSizePixel = 0,
    Text = "",
    TextColor3 = Color3.fromRGB(190, 215, 190),
    Font = Enum.Font.Code,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextYAlignment = Enum.TextYAlignment.Top,
    TextWrapped = true,
}, main)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, status)
mk("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingTop = UDim.new(0, 3) }, status)

-- ====== Join Job ID (compatible with the server sniper) ======
-- The sniper reports a JobId in its webhook; paste it here -> go straight into THAT
-- server (TeleportToPlaceInstance), not a random one like the Hop button. Feedback
-- goes through the button text, NOT the status label, because refresh() overwrites
-- status.Text every 1s.
local jobBox = mk("TextBox", {
    Position = UDim2.fromOffset(10, 300),
    -- Diperbesar (feedback buyer: kotak Job ID kekecilan di HP). Tinggi 26->38 &
    -- TextSize 11->14 supaya UUID gampang dibaca/di-tap. Tombol Join ikut 38.
    Size = UDim2.new(1, -86, 0, 38),
    BackgroundColor3 = Color3.fromRGB(16, 20, 16),
    Text = "",
    PlaceholderText = "Job ID from sniper...",
    PlaceholderColor3 = Color3.fromRGB(120, 135, 120),
    TextColor3 = Color3.fromRGB(225, 235, 225),
    Font = Enum.Font.Code,
    TextSize = 14,
    TextXAlignment = Enum.TextXAlignment.Left,
    ClearTextOnFocus = false,   -- so pasted text is not lost on focus
    ClipsDescendants = true,
}, main)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, jobBox)
mk("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) }, jobBox)
local bJoin = mk("TextButton", {
    Position = UDim2.new(1, -74, 0, 300),
    Size = UDim2.fromOffset(64, 38),   -- samakan tinggi dgn jobBox (38)
    BackgroundColor3 = Color3.fromRGB(56, 92, 140),
    Text = "Join",
    TextColor3 = Color3.fromRGB(240, 245, 240),
    Font = Enum.Font.GothamBold,
    TextSize = 13,
}, main)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, bJoin)

-- ===== Auto Chop toggles (default OFF). Dulu ada label "— Auto Chop —"; sekarang
-- tab "AUTO MODE" yang menandai section ini, jadi header-nya dibuang. Refs di tabel AC.
-- Posisi Y di sini hanya sementara -- setTab() yang menata ulang semua baris. =====
AC.bRare = rowBtn(350)   -- mutated Quantum Berry + rare (Divine/Astral/Glitched/1000%); hop if empty
AC.bFarm = rowBtn(382)   -- all Quantum Berry (volume) + rare; train when empty (stay)
AC.bAnti = rowBtn(414)   -- swerve to avoid players
AC.bRisk = rowBtn(446)   -- RED: phase through obstacles
AC.bWarn2x = rowBtn(478) -- RED: 2x speed (DWYOR-gated)
AC.bChoco = rowBtn(510)  -- auto-chop Chocolate-mutation trees (event)
AC.bChocoMode = rowBtn(542) -- Stay / Hop when chocolate runs out
AC.bSpin = rowBtn(574)   -- auto-spin Holiday lucky wheel (spends free HolidaySpins, never buys)

-- Ambil JobId dari tempelan apa pun bentuknya. Di HP, menyalin field JobId ikut
-- membawa backtick markdown (`id` atau ``id``), dan menyalin seluruh alert ikut
-- membawa baris teleport + field JobId. Jadi cari UUID 8-4-4-4-12 pertama (pola
-- JobId Roblox), bukan percaya isi kotak mentah-mentah.
local function extractJobId(raw)
    local txt = tostring(raw or "")
    local uuid = txt:match("%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x")
    if uuid then return string.lower(uuid), true end
    -- Tidak ada UUID (mis. user tempel JobId yang terpotong): buang spasi &
    -- markdown saja supaya perilaku lama tetap jalan.
    local cleaned = txt:gsub("%s+", ""):gsub("[`'\"]", "")
    return cleaned, false
end

local joining = false
local function flashJoin(txt)
    bJoin.Text = txt
    task.delay(2.5, function() if not joining then bJoin.Text = "Join" end end)
end
local function doJoin()
    if hopping or joining then return end
    local jid, extracted = extractJobId(jobBox.Text)
    if jid == "" then flashJoin("empty"); return end
    if extracted then jobBox.Text = jid end -- tampilkan UUID bersih hasil ekstrak
    if jid == game.JobId then flashJoin("this srvr"); return end -- already here
    joining = true
    bJoin.Text = "Join..."
    local ok = pcall(function()
        TeleportService:TeleportToPlaceInstance(game.PlaceId, jid, LP)
    end)
    if not ok then joining = false; flashJoin("failed") end
end
bJoin.MouseButton1Click:Connect(doJoin)
jobBox.FocusLost:Connect(function(enter) if enter then doJoin() end end) -- Enter = join

-- Listener separate from hop: a join that FAILS at init (server closed/full/
-- Unauthorized) -> do NOT fall back to a random server (pointless, target is specific),
-- just report it.
TeleportService.TeleportInitFailed:Connect(function(plr, _result, _msg)
    if plr ~= LP or not joining then return end
    joining = false
    flashJoin("closed/full")
end)

-- Center-screen DWYOR confirmation modal. onYes() is called ONLY if the user confirms.
-- Used by WARN2x (2x speed) because it is a blatant exploit: we force an explicit
-- "do with your own risk" acknowledgement before turning it on. Built under `gui`
-- with a high ZIndex so it floats over the panel; Cancel just closes it.
function AC.confirmDWYOR(onYes, msg)
    if AC.dlg then return end -- already open
    -- Dialog WAJIB di ScreenGui sendiri yang aktif: `gui` (MozeTreeESPUI) di-set
    -- Enabled=false begitu XuanHub dibangun, jadi dialog yang nempel ke `gui` tak
    -- pernah kelihatan dan tombol Yes/Cancel-nya mustahil diklik.
    local dlgGui = Instance.new("ScreenGui")
    dlgGui.Name = "MozeDWYOR"; dlgGui.ResetOnSpawn = false; dlgGui.IgnoreGuiInset = true
    dlgGui.DisplayOrder = 10000
    dlgGui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
    if not dlgGui.Parent then dlgGui.Parent = game:GetService("CoreGui") end
    AC.dlg = dlgGui
    local dim = mk("Frame", {
        Size = UDim2.fromScale(1, 1), Position = UDim2.fromScale(0, 0),
        BackgroundColor3 = Color3.fromRGB(0, 0, 0), BackgroundTransparency = 0.45,
        BorderSizePixel = 0, ZIndex = 50, Active = true,
    }, dlgGui)
    local box = mk("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.fromOffset(310, 190),
        BackgroundColor3 = Color3.fromRGB(28, 22, 22), BorderSizePixel = 0, ZIndex = 51,
    }, dim)
    mk("UICorner", { CornerRadius = UDim.new(0, 10) }, box)
    mk("UIStroke", { Color = Color3.fromRGB(190, 70, 70), Thickness = 2 }, box)
    mk("TextLabel", {
        Size = UDim2.new(1, -24, 0, 28), Position = UDim2.fromOffset(12, 12),
        BackgroundTransparency = 1, Text = "WARNING — DWYOR",
        TextColor3 = Color3.fromRGB(255, 120, 120), Font = Enum.Font.GothamBold,
        TextSize = 16, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 52,
    }, box)
    mk("TextLabel", {
        Size = UDim2.new(1, -24, 0, 86), Position = UDim2.fromOffset(12, 44),
        BackgroundTransparency = 1,
        Text = msg or "2x speed is a BLATANT exploit and may trip anti-cheat / get you banned.\nDo With Your Own Risk.\n\nEnable it?",
        TextColor3 = Color3.fromRGB(230, 220, 220), Font = Enum.Font.Gotham, TextSize = 12,
        TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top, ZIndex = 52,
    }, box)
    local function close() dlgGui:Destroy(); AC.dlg = nil end
    local bCancel = mk("TextButton", {
        AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 12, 1, -12),
        Size = UDim2.fromOffset(135, 34), BackgroundColor3 = Color3.fromRGB(60, 66, 60),
        Text = "Cancel", TextColor3 = Color3.fromRGB(240, 245, 240),
        Font = Enum.Font.GothamBold, TextSize = 13, ZIndex = 52,
    }, box)
    mk("UICorner", { CornerRadius = UDim.new(0, 6) }, bCancel)
    local bYes = mk("TextButton", {
        AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -12, 1, -12),
        Size = UDim2.fromOffset(135, 34), BackgroundColor3 = Color3.fromRGB(175, 55, 55),
        Text = "Enable (risk)", TextColor3 = Color3.fromRGB(255, 255, 255),
        Font = Enum.Font.GothamBold, TextSize = 13, ZIndex = 52,
    }, box)
    mk("UICorner", { CornerRadius = UDim.new(0, 6) }, bYes)
    bCancel.MouseButton1Click:Connect(close)
    bYes.MouseButton1Click:Connect(function() close(); onYes() end)
end

local function tcolor(on) return on and Color3.fromRGB(56, 120, 70) or Color3.fromRGB(48, 60, 48) end

local function refresh()
    bESP.Text = "ESP: " .. (S.espOn and "ON" or "OFF")
    bESP.BackgroundColor3 = S.espOn and Color3.fromRGB(56, 120, 70) or Color3.fromRGB(120, 56, 56)
    bDeep.Text = "Deep Scan (far): " .. (S.deepScan and "ON" or "OFF")
    bDeep.BackgroundColor3 = tcolor(S.deepScan)
    bIron.Text = "Quantum Berry: " .. (S.iron and "ON" or "OFF")
    bIron.BackgroundColor3 = tcolor(S.iron)
    bMut.Text = "Div/Ast/Neb/Glitch: " .. (S.mut and "ON" or "OFF")
    bMut.BackgroundColor3 = tcolor(S.mut)
    bGiant.Text = "Size >= " .. S.giantMin .. "%: " .. (S.giant and "ON" or "OFF")
    bGiant.BackgroundColor3 = tcolor(S.giant)
    AC.bGlow.Text = "Glow: " .. (S.glow and "ON" or "OFF")
    AC.bGlow.BackgroundColor3 = tcolor(S.glow)

    -- Auto Chop toggles. Risk & WARN2x use RED (not green) to flag danger.
    AC.bRare.Text = "Auto Chop Rare: " .. (S.autoRare and "ON" or "OFF")
    AC.bRare.BackgroundColor3 = tcolor(S.autoRare)
    AC.bFarm.Text = "Auto Chop Farm: " .. (S.autoFarm and "ON" or "OFF")
    AC.bFarm.BackgroundColor3 = tcolor(S.autoFarm)
    AC.bAnti.Text = "Anti-hit (swerve): " .. (S.antiHit and "ON" or "OFF")
    AC.bAnti.BackgroundColor3 = tcolor(S.antiHit)
    AC.bRisk.Text = "Risk (phase+instant): " .. (S.risk and "ON" or "OFF")
    AC.bRisk.BackgroundColor3 = S.risk and Color3.fromRGB(175, 55, 55) or Color3.fromRGB(72, 44, 44)
    AC.bWarn2x.Text = "WARN 2x speed: " .. (S.warn2x and "ON" or "OFF")
    AC.bWarn2x.BackgroundColor3 = S.warn2x and Color3.fromRGB(175, 55, 55) or Color3.fromRGB(72, 44, 44)
    AC.bChoco.Text = "Auto Chop Choco: " .. (S.autoChoco and "ON" or "OFF")
    AC.bChoco.BackgroundColor3 = tcolor(S.autoChoco)
    AC.bChocoMode.Text = "Choco Mode: " .. (S.chocoHop and "Hop server" or "Stay (train)")
    AC.bChocoMode.BackgroundColor3 = Color3.fromRGB(48, 60, 48)
    local sp = LP:GetAttribute("HolidaySpins"); sp = (typeof(sp) == "number") and sp or 0
    AC.bSpin.Text = "Auto Spin Wheel (" .. sp .. "): " .. (S.autoSpin and "ON" or "OFF")
    AC.bSpin.BackgroundColor3 = tcolor(S.autoSpin)

    local nm, ng = 0, 0
    for _, e in pairs(cache) do
        if not e.isGround then
            if MUT[e.mutation] or AC.hasGroundMut(e.mutation) then nm = nm + 1 end
            if e.giant >= S.giantMin then ng = ng + 1 end
        elseif shown(e) then
            nm = nm + 1
        end
    end
    status.Text = ("Mut: %d   Big: %d"):format(nm, ng)
        .. (S.autoChoco and ("   Choco: " .. tostring(LP:GetAttribute("Chocolate") or 0)) or "")
        .. "\n" .. (AC.msg ~= "" and ("Auto: " .. AC.msg) or "Deep scan streams far zones.")
end

bESP.MouseButton1Click:Connect(function() S.espOn = not S.espOn; saveCfg(); refresh() end)
bDeep.MouseButton1Click:Connect(function() S.deepScan = not S.deepScan; saveCfg(); refresh() end)
bIron.MouseButton1Click:Connect(function() S.iron = not S.iron; saveCfg(); refresh() end)
bMut.MouseButton1Click:Connect(function() S.mut = not S.mut; saveCfg(); refresh() end)
bGiant.MouseButton1Click:Connect(function() S.giant = not S.giant; saveCfg(); refresh() end)
AC.bGlow.MouseButton1Click:Connect(function() S.glow = not S.glow; saveCfg(); refresh(); if not S.glow then pcall(AC.clearAllGlow) end end)
AC.bRare.MouseButton1Click:Connect(function() S.autoRare = not S.autoRare; saveCfg(); refresh() end)
AC.bFarm.MouseButton1Click:Connect(function() S.autoFarm = not S.autoFarm; AC.farmList = nil; saveCfg(); refresh() end)
AC.bAnti.MouseButton1Click:Connect(function() S.antiHit = not S.antiHit; saveCfg(); refresh() end)
AC.bRisk.MouseButton1Click:Connect(function() S.risk = not S.risk; saveCfg(); refresh() end)
-- WARN2x: turning OFF is free; turning ON must pass the DWYOR confirm first.
AC.bWarn2x.MouseButton1Click:Connect(function()
    if S.warn2x then
        S.warn2x = false; saveCfg(); refresh()
    else
        AC.confirmDWYOR(function() S.warn2x = true; saveCfg(); refresh() end)
    end
end)
AC.bChoco.MouseButton1Click:Connect(function() S.autoChoco = not S.autoChoco; AC.chocoList = nil; saveCfg(); refresh() end)
AC.bChocoMode.MouseButton1Click:Connect(function() S.chocoHop = not S.chocoHop; saveCfg(); refresh() end)
AC.bSpin.MouseButton1Click:Connect(function() S.autoSpin = not S.autoSpin; saveCfg(); refresh() end)
-- Changing the threshold -> re-read the nearby area NOW so the effect is immediate,
-- no need to wait for the next scan cycle (which can be ~14s because of deep scan).
bMinus.MouseButton1Click:Connect(function() S.giantMin = math.max(100, S.giantMin - 100); saveCfg(); pcall(readStreamed); refresh() end)
bPlus.MouseButton1Click:Connect(function() S.giantMin = math.min(1000, S.giantMin + 100); saveCfg(); pcall(readStreamed); refresh() end)
-- Close = stop TOTAL: set AC._dead supaya semua loop (yg kini lepas dari gui.Parent) berhenti &
-- watchdog tak membangun ulang panel. Tanpa ini, loop token tetap jalan walau GUI dihapus.
btnClose.MouseButton1Click:Connect(function() AC._dead = true; S.espOn = false; pcall(function() markerGui:Destroy() end); pcall(function() gui:Destroy() end) end)

-- drag
local dragging, dragStart, startPos
bar.InputBegan:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
        dragging, dragStart, startPos = true, i.Position, main.Position
        i.Changed:Connect(function()
            if i.UserInputState == Enum.UserInputState.End then dragging = false end
        end)
    end
end)
UIS.InputChanged:Connect(function(i)
    if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
        local d = i.Position - dragStart
        -- Jepit ke dalam layar: offset dibatasi [0, ukuranLayar - ukuranPanel] (pakai
        -- AbsoluteSize yang sudah ter-skala) supaya panel tak bisa ditarik keluar layar.
        local b = gui.AbsoluteSize
        local sz = main.AbsoluteSize
        local nx = startPos.X.Offset + d.X
        local ny = startPos.Y.Offset + d.Y
        if b.X > 0 then nx = math.clamp(nx, 0, math.max(0, b.X - sz.X)) end
        if b.Y > 0 then ny = math.clamp(ny, 0, math.max(0, b.Y - sz.Y)) end
        main.Position = UDim2.fromOffset(nx, ny)
    end
end)

-- Hop lock + loading bar. Separate from refresh() (which runs every 1s) because scan
-- progress must feel smooth -> a fast 0.1s loop. While hopping, serverHop manages the
-- button color/text itself, so do not touch it here.
local HOP_ON = Color3.fromRGB(56, 92, 140)
local HOP_OFF = Color3.fromRGB(40, 48, 58)
local function updateHopLoad()
    -- ESP off = no scan to wait for -> do not lock Hop.
    local ready = firstScanDone or not S.espOn
    loadTrack.Visible = (not ready) and S.tab == "hop"   -- sembunyikan juga saat di tab Auto
    if not ready then
        local frac = math.clamp((os.clock() - scanStartClock) / INITIAL_SCAN_SECS, 0, 1)
        loadFill.Size = UDim2.new(frac, 0, 1, 0)
        loadLbl.Text = "Scanning server..."
    end
    if not hopping then
        bHop.AutoButtonColor = ready
        bHop.BackgroundColor3 = ready and HOP_ON or HOP_OFF
        bHop.TextColor3 = ready and Color3.fromRGB(240, 245, 240) or Color3.fromRGB(150, 160, 170)
    end
end

task.spawn(function()
    while AC.alive() do if gui.Parent then refresh() end; task.wait(1) end
end)
task.spawn(function()
    while AC.alive() do if gui.Parent then updateHopLoad() end; task.wait(0.1) end
end)

refresh()
updateHopLoad()

-- ====== SNIPE MODE: daftar server yang dilapor monitor ke webhook, langsung join ======
-- Tujuan: tak perlu copy JobId dari Discord lagi. Data TIDAK masuk client sampai key
-- benar: GUI minta ke frame /snipelist?key=..., dan FRAME cuma balas kalau key cocok
-- (gate SERVER-SIDE -- overlay hitam di bawah murni UX, bukan pengaman). Key disimpan ke
-- device (S.snipeKey) biar tak ketik ulang; TIDAK pernah ada di source ini. Semua elemen
-- & state dibungkus SATU tabel SNP supaya chunk utama tak nambah banyak local (batas 200).
local SNP = {
    LISTURL = "https://frame.tail7bc394.ts.net/snipelist",
    unlocked = false,
    busy = false,
    joining = false,
    rows = {},
}
-- URL-encode (key bisa ada karakter non-alnum; HttpService tak punya UrlEncode).
function SNP.enc(s)
    return (tostring(s):gsub("[^%w%-_%.]", function(c) return ("%%%02X"):format(c:byte()) end))
end
-- List area (ScrollingFrame) di bawah tab bar; diisi SNP.render, disusun UIListLayout.
SNP.list = mk("ScrollingFrame", {
    Position = UDim2.fromOffset(10, 66), Size = UDim2.fromOffset(220, 300),
    BackgroundColor3 = Color3.fromRGB(14, 18, 14), BorderSizePixel = 0,
    ScrollBarThickness = 4, CanvasSize = UDim2.new(0, 0, 0, 0),
    AutomaticCanvasSize = Enum.AutomaticSize.Y, Visible = false,
}, main)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, SNP.list)
mk("UIPadding", { PaddingTop = UDim.new(0, 4), PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4) }, SNP.list)
mk("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, SNP.list)
SNP.info = mk("TextLabel", {
    Position = UDim2.fromOffset(10, 368), Size = UDim2.fromOffset(220, 12),
    BackgroundTransparency = 1, Text = "", TextColor3 = Color3.fromRGB(150, 175, 150),
    Font = Enum.Font.Code, TextSize = 10, TextXAlignment = Enum.TextXAlignment.Left, Visible = false,
}, main)
-- Overlay hitam: nutupin list + minta key. ZIndex tinggi supaya di atas semua baris.
SNP.overlay = mk("Frame", {
    Position = UDim2.fromOffset(0, 60), Size = UDim2.new(1, 0, 1, -60),
    BackgroundColor3 = Color3.fromRGB(0, 0, 0), BorderSizePixel = 0,
    ZIndex = 30, Visible = false, Active = true,
}, main)
mk("TextLabel", {
    Position = UDim2.fromOffset(16, 64), Size = UDim2.new(1, -32, 0, 44),
    BackgroundTransparency = 1, Text = "\xF0\x9F\x94\x92 SNIPE terkunci\nMasukkan key:",
    TextColor3 = Color3.fromRGB(220, 225, 220), Font = Enum.Font.GothamBold, TextSize = 13, ZIndex = 31,
}, SNP.overlay)
SNP.keyBox = mk("TextBox", {
    Position = UDim2.fromOffset(16, 116), Size = UDim2.new(1, -32, 0, 30),
    BackgroundColor3 = Color3.fromRGB(24, 28, 24), Text = "",
    PlaceholderText = "key...", PlaceholderColor3 = Color3.fromRGB(110, 120, 110),
    TextColor3 = Color3.fromRGB(235, 240, 235), Font = Enum.Font.Code, TextSize = 13,
    ClearTextOnFocus = false, ClipsDescendants = true, ZIndex = 31,
}, SNP.overlay)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, SNP.keyBox)
mk("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, SNP.keyBox)
SNP.unlockBtn = mk("TextButton", {
    Position = UDim2.fromOffset(16, 154), Size = UDim2.new(1, -32, 0, 30),
    BackgroundColor3 = Color3.fromRGB(56, 92, 140), Text = "Unlock",
    TextColor3 = Color3.fromRGB(240, 245, 240), Font = Enum.Font.GothamBold, TextSize = 13, ZIndex = 31,
}, SNP.overlay)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, SNP.unlockBtn)
SNP.errLbl = mk("TextLabel", {
    Position = UDim2.fromOffset(16, 190), Size = UDim2.new(1, -32, 0, 34),
    BackgroundTransparency = 1, Text = "", TextColor3 = Color3.fromRGB(230, 120, 120),
    Font = Enum.Font.Gotham, TextSize = 11, TextWrapped = true, ZIndex = 31,
}, SNP.overlay)
-- Join satu server (TeleportToPlaceInstance seperti tombol Join di HOP). Gagal async
-- (server penuh/tutup) dipulihkan lewat safety 6 dtk karena TeleportInitFailed di atas
-- cuma reset `joining` milik HOP.
function SNP.join(btn, placeId, jobId)
    if SNP.joining then return end
    if tostring(jobId) == game.JobId then btn.Text = "here"; task.delay(2, function() btn.Text = "Join" end); return end
    SNP.joining = true; btn.Text = "..."
    local ok = pcall(function()
        TeleportService:TeleportToPlaceInstance(tonumber(placeId) or game.PlaceId, jobId, LP)
    end)
    if not ok then
        SNP.joining = false; btn.Text = "fail"; task.delay(2, function() btn.Text = "Join" end)
    else
        task.delay(6, function() if SNP.joining then SNP.joining = false; btn.Text = "Join" end end)
    end
end
-- Render daftar entri -> baris (label + umur + Join). Buang baris lama dulu.
function SNP.render(servers)
    for _, r in ipairs(SNP.rows) do r:Destroy() end
    SNP.rows = {}
    if type(servers) ~= "table" or #servers == 0 then
        SNP.info.Text = "Belum ada server (lagi menganukan anunya anu)..."; return
    end
    SNP.info.Text = #servers .. " server"
    for i, s in ipairs(servers) do
        local row = mk("Frame", {
            Size = UDim2.new(1, -8, 0, 40), BackgroundColor3 = Color3.fromRGB(26, 34, 26),
            BorderSizePixel = 0, LayoutOrder = i,
        }, SNP.list)
        mk("UICorner", { CornerRadius = UDim.new(0, 5) }, row)
        mk("TextLabel", {
            Position = UDim2.fromOffset(6, 2), Size = UDim2.new(1, -64, 0, 36), BackgroundTransparency = 1,
            Text = tostring(s.label or "?") .. "\n" ..
                ("%d/%d \xC2\xB7 %ss"):format(tonumber(s.players) or 0, tonumber(s.max) or 0, tostring(s.age or "?")),
            TextColor3 = Color3.fromRGB(230, 235, 230), Font = Enum.Font.Code, TextSize = 10,
            TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, TextWrapped = true,
        }, row)
        local jb = mk("TextButton", {
            Position = UDim2.new(1, -56, 0, 7), Size = UDim2.fromOffset(50, 26),
            BackgroundColor3 = Color3.fromRGB(56, 92, 140), Text = "Join",
            TextColor3 = Color3.fromRGB(240, 245, 240), Font = Enum.Font.GothamBold, TextSize = 12,
        }, row)
        mk("UICorner", { CornerRadius = UDim.new(0, 5) }, jb)
        jb.MouseButton1Click:Connect(function() SNP.join(jb, s.placeId, s.jobId) end)
        SNP.rows[#SNP.rows + 1] = row
    end
end
-- Ambil list dari frame. Return: "ok" | "badkey" | "neterr". Dipanggil hanya kalau ada key.
function SNP.fetch(key)
    if key == nil or key == "" then return "badkey" end
    local url = SNP.LISTURL .. "?key=" .. SNP.enc(key) .. "&t=" .. os.time()
    local reqFn = (syn and syn.request) or (http and http.request) or http_request or request
    local body, httpStatus
    if reqFn then
        local ok, res = pcall(reqFn, { Url = url, Method = "GET" })
        if ok and type(res) == "table" then httpStatus = res.StatusCode; body = res.Body end
    end
    if body == nil then
        local ok, r = pcall(function() return game:HttpGet(url) end)
        if ok then body = r; httpStatus = 200 end
    end
    if httpStatus == 403 then return "badkey" end
    if type(body) ~= "string" then return "neterr" end
    local ok, data = pcall(function() return HttpService:JSONDecode(body) end)
    if not ok or type(data) ~= "table" then return "neterr" end
    if data.ok ~= true then return "badkey" end
    SNP.data = data.servers or {}
    SNP.render(SNP.data)
    if SNP.onData then pcall(SNP.onData, SNP.data) end -- umpan window Snipe baru (SNW)
    return "ok"
end
-- Coba unlock dgn key (dari input / dari device). Sukses -> buka overlay, simpan key.
function SNP.tryUnlock(key, silent)
    if SNP.busy then return end
    SNP.busy = true
    if not silent then SNP.errLbl.Text = "cek key..."; SNP.errLbl.TextColor3 = Color3.fromRGB(190, 200, 190) end
    task.spawn(function()
        local res = SNP.fetch(key)
        SNP.busy = false
        if res == "ok" then
            SNP.unlocked = true; S.snipeKey = key; saveCfg()   -- simpan ke device, tak ketik ulang
            SNP.overlay.Visible = false
            if S.tab == "snipe" then SNP.list.Visible = true; SNP.info.Visible = true end
            SNP.errLbl.Text = ""
        elseif res == "badkey" then
            SNP.errLbl.Text = "key salah"; SNP.errLbl.TextColor3 = Color3.fromRGB(230, 120, 120)
        else
            SNP.errLbl.Text = "gagal nyambung, coba lagi"; SNP.errLbl.TextColor3 = Color3.fromRGB(235, 180, 90)
        end
    end)
end
SNP.unlockBtn.MouseButton1Click:Connect(function() SNP.tryUnlock(SNP.keyBox.Text, false) end)
SNP.keyBox.FocusLost:Connect(function(enter) if enter then SNP.tryUnlock(SNP.keyBox.Text, false) end end)
-- Auto-refresh list tiap ~4 dtk saat di tab snipe & sudah unlock -> cepat keliatan mana
-- server yang targetnya SUDAH diambil (entri labelnya menciut / hilang) vs yang belum.
task.spawn(function()
    while AC.alive() do
        if gui.Parent and S.tab == "snipe" and SNP.unlocked and not SNP.busy then
            SNP.busy = true
            task.spawn(function() SNP.fetch(S.snipeKey); SNP.busy = false end)
        end
        task.wait(4)
    end
end)
-- Device sudah simpan key -> coba unlock diam-diam saat start (tak perlu ketik ulang).
if S.snipeKey ~= "" then SNP.keyBox.Text = S.snipeKey; SNP.tryUnlock(S.snipeKey, true) end

-- ====== Mode tabs: tata letak dua halaman (hop vs auto) biar panel tidak kepanjangan ======
-- "hop"  = Fruit ESP + Deep Scan + Quantum Berry + filter + Server Hop + Join
-- "auto" = semua Auto Chop. `status` dipakai BERSAMA (selalu di baris bawah).
-- Semua posisi baris di-set DI SINI (bukan di tempat pembuatan) supaya cuma satu tempat
-- yang memegang layout; y mulai 66 (di bawah tab bar), pitch 32.
local function setTab(which)
    if which ~= "hop" and which ~= "auto" and which ~= "snipe" then which = "hop" end
    S.tab = which
    local hop, auto, snp = which == "hop", which == "auto", which == "snipe"
    UI.tabHop.BackgroundColor3   = hop  and Color3.fromRGB(56, 92, 140) or Color3.fromRGB(40, 48, 40)
    UI.tabHop.TextColor3         = hop  and Color3.fromRGB(240, 245, 245) or Color3.fromRGB(150, 165, 150)
    UI.tabAuto.BackgroundColor3  = auto and Color3.fromRGB(150, 95, 56) or Color3.fromRGB(40, 48, 40)
    UI.tabAuto.TextColor3        = auto and Color3.fromRGB(245, 240, 235) or Color3.fromRGB(150, 165, 150)
    UI.tabSnipe.BackgroundColor3 = snp  and Color3.fromRGB(150, 60, 90) or Color3.fromRGB(40, 48, 40)
    UI.tabSnipe.TextColor3       = snp  and Color3.fromRGB(245, 235, 240) or Color3.fromRGB(150, 165, 150)
    -- HOP group (bGlow disisipkan sebelum bHop -> 7 baris: y 66..258)
    local hopRows = { bESP, bDeep, bIron, bMut, bGiant, AC.bGlow, bHop }
    for i, b in ipairs(hopRows) do b.Position = UDim2.fromOffset(10, 66 + (i - 1) * 32); b.Visible = hop end
    bMinus.Position = UDim2.fromOffset(150, 194); bMinus.Visible = hop   -- sejajar baris bGiant (y=194)
    bPlus.Position  = UDim2.fromOffset(196, 194); bPlus.Visible  = hop
    loadTrack.Position = UDim2.fromOffset(10, 290)
    loadTrack.Visible  = hop and not (firstScanDone or not S.espOn)       -- updateHopLoad tetap pemegang utama
    jobBox.Position = UDim2.fromOffset(10, 314); jobBox.Visible = hop
    bJoin.Position  = UDim2.new(1, -74, 0, 314); bJoin.Visible = hop
    -- AUTO group (8 toggle)
    local autoRows = { AC.bRare, AC.bFarm, AC.bAnti, AC.bRisk, AC.bWarn2x, AC.bChoco, AC.bChocoMode, AC.bSpin }
    for i, b in ipairs(autoRows) do b.Position = UDim2.fromOffset(10, 66 + (i - 1) * 32); b.Visible = auto end
    -- SNIPE group: list (kalau sudah unlock) atau overlay hitam minta key (kalau belum).
    SNP.list.Visible    = snp and SNP.unlocked
    SNP.info.Visible    = snp and SNP.unlocked
    SNP.overlay.Visible = snp and not SNP.unlocked
    -- status dipakai hop/auto (y=372, turun 32 karena baris Glow baru); snipe disembunyikan
    status.Position = UDim2.fromOffset(10, 372)
    status.Visible = not snp
    saveCfg()
    refresh()
    -- Buka tab snipe & sudah unlock -> segarkan list sekarang (jangan nunggu 10 dtk).
    if snp and SNP.unlocked then task.spawn(function() SNP.fetch(S.snipeKey) end) end
end
UI.tabHop.MouseButton1Click:Connect(function() setTab("hop") end)
UI.tabAuto.MouseButton1Click:Connect(function() setTab("auto") end)
UI.tabSnipe.MouseButton1Click:Connect(function() setTab("snipe") end)
setTab(S.tab)
print("[FruitESP] ready. Deep scan ON -> far zones streamed for detection.")

-- ===================== AUTO CHOP (driver) =====================
-- All primitives PROVEN live before integration: chop (approach the Hitbox then
-- Activate until felled), pickup (fireproximityprompt BuyPrompt), deposit (walk the
-- central road Z=0 to the lobby line). Anti-hit = swerve around players. Risk = phase
-- through obstacles by noclipping the OBSTACLE (not the character). WARN2x = 2x move
-- speed (DWYOR). Everything hangs off the AC table.

function AC.char() return LP.Character end
function AC.hrp() local c = AC.char() return c and c:FindFirstChild("HumanoidRootPart") end
function AC.hum() local c = AC.char() return c and c:FindFirstChildOfClass("Humanoid") end
function AC.pos() local p = AC.hrp() return p and p.Position end
function AC.active() return S.autoRare or S.autoFarm end
function AC.anyAuto() return S.autoRare or S.autoFarm or S.autoChoco or S.autoSnowy or S.autoHunt end

-- ===== Target filter: dua mode Auto Chop kini QUANTUM-BERRY-centric (spec customer) =====
-- Farm = SEMUA Quantum Berry (volume) + fruit apa pun ber-mutasi rare / size 1000% (jangan
--        sampai kelewat). QB cuma ~5/server & letaknya JAUH (X~1631-1659); habis -> TRAIN di
--        pad sendiri, bukan diem.
-- Rare = Quantum Berry yang BER-MUTASI + fruit apa pun ber-mutasi rare / size 1000%, lalu HOP.
-- "rare" = mutasi di tabel MUT (Divine/Astral/Glitched/Nebula/Candy Cane) ATAU size >= 1000%.
-- Angka 1000 DIKUNCI (slider Size ESP cuma buat marker, bukan auto-chop).
function AC.rareHit(mut, giant) return MUT[mut] == true or (giant or 0) >= 1000 end
function AC.farmWant(fruit, mut, giant) return fruit == "Quantum Berry" or AC.rareHit(mut, giant) end
function AC.rareWant(fruit, mut, giant)
    return (fruit == "Quantum Berry" and mut ~= "Normal") or AC.rareHit(mut, giant)
end

-- ===== Auto Hunt target + hop (SNIPE) =====
-- Target yg DIBURU = mutasi yg dicentang di chip Snipe (S.huntMut) + opsi size 1000%+ (S.huntBig,
-- chip "Big"). Dipisah dari rareWant biar hunt fokus ke pilihan user, bukan semua rare.
AC.HUNT_BIG_MIN = 1000 -- "+1000%" = size yg di-relay monitor; kunci di 1000 (monitor tak kirim <1000)
function AC.huntWant(mut) return (S.autoHunt and S.huntMut and S.huntMut[mut] == true) or false end
-- Size 1000%+ sbg target buru terpisah (chip "Big"): giant TANPA mutasi pun tetap di-chop.
function AC.huntBigHit(giant) return (S.autoHunt and S.huntBig and (tonumber(giant) or 0) >= AC.HUNT_BIG_MIN) or false end
function AC.huntHit(mut, giant) return AC.huntWant(mut) or AC.huntBigHit(giant) end
-- Predikat target mode aktif: hunt -> mutasi terpilih ATAU giant 1000%+; selain itu -> rareWant.
function AC.wantTarget(fruit, mut, giant)
    if S.autoHunt then return AC.huntHit(mut, giant) end
    return AC.rareWant(fruit, mut, giant)
end
AC.snipeServers = AC.snipeServers or {} -- diisi SNW.ingest; dibaca AC.huntHop (lintas-scope via tabel AC)
-- Hop ke server sniped yg: bukan server ini, masih segar (age<=45 = relay masih nyegerin -> buah
-- kemungkinan masih ada), dan punya mutasi yg diburu. Paling SEGAR duluan (paling mungkin masih ada).
function AC.huntHop()
    local best, bestAge
    for _, s in ipairs(AC.snipeServers or {}) do
        if s.jobId and s.jobId ~= game.JobId and (not s.age or s.age <= 45) then
            local match = false
            for _, f in ipairs(s.fruits or {}) do if S.huntMut and S.huntMut[f] then match = true break end end
            if (not match) and S.huntBig and s.big then match = true end
            if match and ((not bestAge) or (s.age or 0) < bestAge) then best, bestAge = s, (s.age or 0) end
        end
    end
    if not best then return false end
    hopping = true
    local ok = pcall(function() TeleportService:TeleportToPlaceInstance(best.placeId or game.PlaceId, best.jobId, LP) end)
    if not ok then hopping = false end
    return ok
end

-- Sapuan PENUH semua kolom (SCAN_X) utk mode RARE, meniru AC.scanChoco. Bug yg dilaporin:
-- autoRare dulu cuma stream 1 anchor + wait 0.45s lalu scan SEKALI -> sering "scan tapi
-- belum render semua udah pindah" (zona lain belum ter-stream saat milih). Sapuan ini
-- nge-stream tiap kolom lalu numpuk SEMUA target rare dulu, baru pemanggil memilih.
-- Simpan POSISI (bukan ref pohon): pohon kolom awal bisa ter-stream-out sebelum sapuan
-- kelar; findTreeNear nanti nge-stream ulang di titik itu (persis pola choco).
function AC.scanRare(mz)
    local found, seen = {}, {}
    for i, x in ipairs(SCAN_X) do
        if not (S.autoRare or S.autoHunt) then break end
        AC.msg = ("rare: scan %d/%d"):format(i, #SCAN_X)
        forceStream(Vector3.new(x, 5, 0), 0.35)
        for _, tr in ipairs(CollectionService:GetTagged("FruitTree")) do
            if tr:GetAttribute("State") == "Standing" then
                local z = tonumber(tr:GetAttribute("Zone")) or 0
                if z <= mz then
                    local fruit = tostring(tr:GetAttribute("Fruit"))
                    local mut = tostring(tr:GetAttribute("Mutation"))
                    local giant = tonumber(tr:GetAttribute("Giant")) or 0
                    if AC.wantTarget(fruit, mut, giant) then
                        local hb = tr:FindFirstChild("Hitbox")
                        local id = tostring(tr:GetAttribute("TreeId") or tr:GetDebugId())
                        if hb and hb:IsA("BasePart") and not seen[id] then
                            seen[id] = true
                            found[#found + 1] = { x = hb.Position.X, z = hb.Position.Z,
                                zone = z, jack = AC.rareHit(mut, giant) }
                        end
                    end
                end
            end
        end
    end
    return found
end

-- Sapuan PENUH utk mode FARM (QB + rare), meniru AC.scanChoco: stream tiap kolom, numpuk SEMUA
-- target, lalu URUT X kecil->besar supaya menyapu SATU ARAH pintu->ujung tanpa mondar-mandir
-- (dulu autoFarm pilih "terdekat per-cycle" -> bolak-balik). Jangkau sampai X~1650 karena
-- Quantum Berry ada di band JAUH (~1631-1659), DI LUAR SCAN_X (mentok 1550) -> kalau pakai
-- SCAN_X, QB jauh luput. Spasi 100 (ukuran terbukti 125/125; lihat catatan SCAN_X).
function AC.scanFarmSweep(mz)
    local found, seen = {}, {}
    local n = math.floor((1650 - 50) / 100) + 1
    local i = 0
    for x = 50, 1650, 100 do
        if not S.autoFarm then break end
        i = i + 1
        AC.msg = ("farm: scan %d/%d"):format(i, n)
        forceStream(Vector3.new(x, 5, 0), 0.35)
        for _, tr in ipairs(CollectionService:GetTagged("FruitTree")) do
            if tr:GetAttribute("State") == "Standing" then
                local z = tonumber(tr:GetAttribute("Zone")) or 0
                if z <= mz then
                    local fruit = tostring(tr:GetAttribute("Fruit"))
                    local mut = tostring(tr:GetAttribute("Mutation"))
                    local giant = tonumber(tr:GetAttribute("Giant")) or 0
                    if AC.farmWant(fruit, mut, giant) then
                        local hb = tr:FindFirstChild("Hitbox")
                        local id = tostring(tr:GetAttribute("TreeId") or tr:GetDebugId())
                        if hb and hb:IsA("BasePart") and not seen[id] then
                            seen[id] = true
                            found[#found + 1] = { x = hb.Position.X, z = hb.Position.Z, zone = z }
                        end
                    end
                end
            end
        end
    end
    table.sort(found, function(a, b) return a.x < b.x end)
    return found
end

function AC.maxZone()
    if not AC.Trees then return 1 end
    local f = LP:GetAttribute("Force") or 0
    local mz = 1
    for i = 1, #AC.Trees.Zones do
        local rf = AC.Trees.recommendedForce(i)
        if type(rf) == "number" and f >= rf then mz = i end
    end
    return mz
end

function AC.homeX()
    local lb = workspace:FindFirstChild("Lobby")
    local fc = lb and lb:FindFirstChild("ForestCurtain")
    return fc and fc:GetPivot().Position.X or 91
end

-- Equip the axe (tag EggGameAxe). Sometimes the character holds another tool -> we
-- must re-equip.
function AC.equipAxe()
    local c = AC.char() local h = AC.hum() if not (c and h) then return nil end
    local held = c:FindFirstChildOfClass("Tool")
    if held and CollectionService:HasTag(held, "EggGameAxe") then return held end
    local bp = LP:FindFirstChild("Backpack")
    local axe
    if bp then for _, t in ipairs(bp:GetChildren()) do
        if t:IsA("Tool") and CollectionService:HasTag(t, "EggGameAxe") then axe = t break end
    end end
    if axe then pcall(function() h:EquipTool(axe) end) task.wait(0.15) return axe end
    return nil
end

-- Anti-hit: a threat = another player within 26 studs. If it is in FRONT, nudge the
-- destination sideways.
function AC.nearestThreat()
    local p = AC.hrp() if not p then return nil end
    local me = p.Position local best, bd
    for _, pl in ipairs(Players:GetPlayers()) do
        if pl ~= LP and pl.Character then
            local oh = pl.Character:FindFirstChild("HumanoidRootPart")
            if oh then
                local d = (oh.Position - me).Magnitude
                if d < 26 and (not bd or d < bd) then best, bd = oh, d end
            end
        end
    end
    return best
end
-- Smooth sidestep around a threat. The old version was "kaku" (jerky): it rebuilt the aim
-- as a short 8-stud forward hop + a FIXED 14-stud sidestep, and flipped sides the instant
-- the threat crossed our centre -> stutter. Now we KEEP the caller's full-reach aim and add
-- only a perpendicular OFFSET that (a) scales with how close the threat is (gentle far, firm
-- near) and (b) holds its chosen side for 0.6s (hysteresis) so it doesn't oscillate.
function AC.dodge(aim)
    if not S.antiHit then return aim end
    local p = AC.hrp() if not p then return aim end
    local me = p.Position
    local th = AC.nearestThreat() if not th then return aim end
    local fwd = Vector3.new(aim.X - me.X, 0, aim.Z - me.Z)
    if fwd.Magnitude < 0.1 then return aim end
    fwd = fwd.Unit
    local toT = Vector3.new(th.Position.X - me.X, 0, th.Position.Z - me.Z)
    local td = toT.Magnitude
    if td < 0.1 or toT:Dot(fwd) <= 0 then return aim end -- threat behind/beside -> ignore
    local perp = Vector3.new(-fwd.Z, 0, fwd.X)
    -- Pick a side, then hold it briefly so a threat drifting across our path can't make us
    -- jitter left-right every frame.
    if os.clock() > (AC.dodgeSideT or 0) then
        AC.dodgeSide = (toT:Dot(perp) > 0) and -1 or 1 -- swerve to the side AWAY from the threat
        AC.dodgeSideT = os.clock() + 0.6
    end
    local prox = math.clamp((26 - td) / 26, 0, 1) -- near threat = 1, far = 0
    local off = 12 * prox * (AC.dodgeSide or 1)
    -- Keep the caller's aim (full forward reach), just nudge it sideways -> smooth curve.
    return Vector3.new(aim.X + perp.X * off, aim.Y, aim.Z + perp.Z * off)
end

-- Walk the central road (Z=0) to targetX. If stuck + Risk -> the obstacle loop
-- phases the tree; stuck without Risk -> give up this cycle.
function AC.walkRoadTo(targetX, budget)
    local h = AC.hum() if not h then return false end
    local t0 = os.clock() local last = AC.pos() local stuck = 0
    while math.abs(AC.pos().Z) > 8 and os.clock() - t0 < 4 do
        h:MoveTo(Vector3.new(AC.pos().X, AC.pos().Y, 0)) task.wait(0.22)
        if (AC.pos() - last).Magnitude < 1 then stuck = stuck + 1 else stuck = 0 end last = AC.pos()
        if stuck >= 3 then break end
    end
    t0 = os.clock() last = AC.pos() stuck = 0
    while math.abs(AC.pos().X - targetX) > 10 and os.clock() - t0 < budget do
        if not AC.anyAuto() then return false end
        local dir = targetX > AC.pos().X and 45 or -45
        local aim = Vector3.new(AC.pos().X + dir, AC.pos().Y, 0)
        h:MoveTo(AC.dodge(aim)) task.wait(0.22)
        if (AC.pos() - last).Magnitude < 1 then stuck = stuck + 1 else stuck = 0 end last = AC.pos()
        if stuck >= 4 then return false end -- stuck -> give up this cycle (pure MoveTo, animation stays normal)
    end
    return math.abs(AC.pos().X - targetX) <= 12
end

-- Force-stream (fire-and-forget! if awaited, the thread can freeze) around p, find the
-- nearest standing tree in a zone <= mz.
function AC.findTreeNear(p, mz)
    task.spawn(function() pcall(function() LP:RequestStreamAroundAsync(p, 2) end) end)
    task.wait(0.45)
    local best, bd
    for _, tr in ipairs(CollectionService:GetTagged("FruitTree")) do
        if tr:GetAttribute("State") == "Standing" then
            local z = tonumber(tr:GetAttribute("Zone")) or 0
            local hb = tr:FindFirstChild("Hitbox")
            if z <= mz and hb and hb:IsA("BasePart") then
                local d = (hb.Position - p).Magnitude
                if not bd or d < bd then best, bd = tr, d end
            end
        end
    end
    return best
end

function AC.distXZ(a, part)
    local dx = a.X - part.Position.X local dz = a.Z - part.Position.Z
    return math.sqrt(dx * dx + dz * dz)
end
-- Satu loop: dekati pohon, dan HANYA ayun (Activate) kalau sudah dalam Reach(12). User:
-- "jangan active() sebelum nyampe pohon" -- supaya tidak menebang pohon yang cuma dilewati
-- dan tidak mengayun ke udara. Kalau benar-benar mentok tak bisa mendekat (Risk mestinya
-- menembuskan), nyerah -> cycle berikut (tidak mengayun dari jauh). Edge-of-Force tree butuh
-- banyak pukulan -> tunggu sampai State != Standing.
function AC.chopTree(tree, budget)
    local h = AC.hum() if not (h and tree) then return false end
    local hb = tree:FindFirstChild("Hitbox") if not hb then return false end
    local axe = AC.equipAxe() if not axe then return false end
    local t0 = os.clock() local last = AC.pos() local stuck = 0
    while os.clock() - t0 < budget do
        if tree:GetAttribute("State") ~= "Standing" then return true end
        if AC.distXZ(AC.pos(), hb) <= AC.REACH then
            -- SUDAH nyampe: ayun di tempat.
            h:MoveTo(Vector3.new(hb.Position.X, AC.pos().Y, hb.Position.Z))
            local c = AC.char()
            if not (c and c:FindFirstChildOfClass("Tool")) then AC.equipAxe() end
            pcall(function() axe:Activate() end)
            stuck = 0
            task.wait(0.22)
        else
            -- BELUM nyampe: dekati saja (anti-hit dodge), JANGAN Activate.
            h:MoveTo(AC.dodge(Vector3.new(hb.Position.X, AC.pos().Y, hb.Position.Z)))
            if (AC.pos() - last).Magnitude < 1 then stuck = stuck + 1 else stuck = 0 end
            last = AC.pos()
            if stuck >= 8 then return false end -- mentok ~0,8 dtk -> nyerah tanpa ayun dari jauh
            task.wait(0.1)
        end
    end
    return tree:GetAttribute("State") ~= "Standing"
end

-- Pick up the fruit from the tree we just chopped, via its GroundFruits "BuyPrompt"
-- (ActionText "Pick up"). We are already standing at the tree (within Reach), and the
-- fruit drops right there -> the point is to STAND STILL and grab it the instant it
-- lands, NOT to wander off. The old bug: it grabbed the globally-nearest ground fruit,
-- which before our fresh drop appeared was a leftover a few studs back, so it walked
-- there and then back -- wasted time. Two guards fix it:
--   * preFruit = the GroundFruits that existed BEFORE the chop; we ignore those and
--     only target OUR fresh drop (so a leftover never lures us away). While the fresh
--     fruit has not dropped yet, best==nil -> we just wait in place.
--   * we only MoveTo if the fruit fell genuinely far (>14 studs); within reach we just
--     fire the prompt where we stand (grab mid-fall, no shuffle).
function AC.pickupNear(anchor, preFruit, budget)
    local h = AC.hum()
    local t0 = os.clock()
    while os.clock() - t0 < budget do
        if LP:GetAttribute("CarriedFruit") ~= nil then return true end
        local gf = workspace:FindFirstChild("GroundFruits")
        local best, bp, bd
        if gf then for _, m in ipairs(gf:GetChildren()) do
            if not (preFruit and preFruit[m]) then -- OUR fresh drop, not a pre-existing leftover
                local okp, mp = pcall(function() return m:GetPivot().Position end)
                if okp then
                    local d = (mp - anchor).Magnitude
                    if d <= 35 and (not bd or d < bd) then best, bp, bd = m, mp, d end
                end
            end
        end end
        if best then
            local pr = best:FindFirstChildWhichIsA("ProximityPrompt", true)
            -- Tunggu tepat di dalam jangkauan prompt (MaxActivationDistance ~10):
            -- threshold lama 14 bikin karakter diem di 11-14 stud lalu prompt gagal
            -- terus karena di luar jangkauan. HoldDuration 0.5 wajib dikirim ke
            -- fireproximityprompt (executor Potassium), kalau tidak prompt tak selesai.
            local p = AC.pos()
            if p then
                local dx, dz = p.X - bp.X, p.Z - bp.Z
                local dist = math.sqrt(dx * dx + dz * dz)
                if h and dist > 6 then
                    h:MoveTo(Vector3.new(bp.X, AC.pos().Y, bp.Z))
                end
                local reach = math.max(8, (pr and pr.MaxActivationDistance or 10) - 1)
                if pr and pr.Enabled and dist <= reach and os.clock() >= (AC.nextPickupPromptAt or 0) then
                    AC.nextPickupPromptAt = os.clock() + 0.55
                    local hold = math.max(0.1, pr.HoldDuration or 0)
                    pcall(function() fireproximityprompt(pr, hold) end)
                end
            end
        end
        -- best == nil -> our fruit has not dropped yet: stay put and keep polling.
        task.wait(0.1)
    end
    return LP:GetAttribute("CarriedFruit") ~= nil
end

-- Deposit: return to the central road (Z=0), then walk -X to the lobby line until CarriedFruit is nil.
function AC.deposit(budget)
    local h = AC.hum() local hx = AC.homeX()
    local t0 = os.clock() local last = AC.pos() local stuck = 0
    while math.abs(AC.pos().Z) > 8 and os.clock() - t0 < 5 do
        h:MoveTo(Vector3.new(AC.pos().X, AC.pos().Y, 0)) task.wait(0.22)
        if (AC.pos() - last).Magnitude < 1 then stuck = stuck + 1 else stuck = 0 end last = AC.pos()
        if stuck >= 3 then break end
    end
    t0 = os.clock() last = AC.pos() stuck = 0
    while os.clock() - t0 < budget do
        if LP:GetAttribute("CarriedFruit") == nil then return true end
        local aim = AC.pos().X <= hx + 6 and Vector3.new(hx - 8, AC.pos().Y, 0) or Vector3.new(AC.pos().X - 45, AC.pos().Y, 0)
        h:MoveTo(AC.dodge(aim)) task.wait(0.22)
        if (AC.pos() - last).Magnitude < 1 then stuck = stuck + 1 else stuck = 0 end last = AC.pos()
        if stuck >= 6 then return LP:GetAttribute("CarriedFruit") == nil end -- stuck -> give up (pure MoveTo)
    end
    return LP:GetAttribute("CarriedFruit") == nil
end

-- Pick a target: Rare (cache, mutated Quantum Berry + Divine/Astral/Glitched/1000%) is prioritized;
-- Farm (nearest Quantum Berry + rare) is the filler. Returns tree, zone, fromRare.
function AC.pickTarget(mz)
    if S.autoRare or S.autoHunt then
        local me = AC.pos() or Vector3.new()
        -- Sapu SELURUH kolom dulu (AC.scanRare) biar semua zona ter-render sebelum milih --
        -- ini perbaikan "scan tapi belum render semua udah pindah". Dari hasil sapuan:
        -- UTAMAKAN JACKPOT (Divine/Astral/Glitched/1000%, fruit apa pun) DI ATAS mutated-QB,
        -- baru jarak terdekat (biar rare tak nyangkut nebang QB mutasi yg kebetulan lebih dekat).
        local list = AC.scanRare(mz)
        local best, bd, bJack
        for _, e in ipairs(list) do
            local d = (Vector3.new(e.x, 5, e.z) - me).Magnitude
            if (not bd) or (e.jack and not bJack) or (e.jack == bJack and d < bd) then
                best, bd, bJack = e, d, e.jack
            end
        end
        if best then
            -- Posisi -> pohon hidup. findTreeNear nge-stream ulang di titik itu kalau pohonnya
            -- sempat ter-stream-out selama sapuan (pola choco). Tak pernah jatuh ke pohon acak.
            local tr = AC.findTreeNear(Vector3.new(best.x, 5, best.z), mz)
            if tr then return tr, best.zone, true, best.jack end
        end
    end
    if S.autoFarm then
        -- "kayak choco versi QB": daftar ter-sortir X (AC.farmList) diisi via sapuan PENUH
        -- (scanFarmSweep), lalu pop dari X terkecil = sapuan satu arah tanpa bolak-balik. QB
        -- (any-mut) + rare masuk lewat farmWant. Buah TETAP dipungut+deposit di AC.cycle (beda
        -- dari choco yg cuma tebang -- QB berharga, mesti dipanen). List habis -> cycle train.
        if not AC.farmList or #AC.farmList == 0 then
            AC.farmList = AC.scanFarmSweep(mz)
        end
        while AC.farmList and #AC.farmList > 0 do
            local e = table.remove(AC.farmList, 1)
            local tr = AC.findTreeNear(Vector3.new(e.x, 5, e.z), mz)
            -- Validasi SEBELUM jalan: pohon di titik itu bisa sudah ditebang orang / mutasi
            -- berubah. Kalau bukan target lagi, skip entri (tak buang jalan kaki ke sana).
            if tr and AC.farmWant(tostring(tr:GetAttribute("Fruit")),
                tostring(tr:GetAttribute("Mutation")), tonumber(tr:GetAttribute("Giant")) or 0) then
                return tr, e.zone, false
            end
        end
    end
    return nil
end

-- One full cycle: (deposit leftover) -> pick target -> walk -> chop -> pickup -> deposit.
function AC.cycle()
    local mz = AC.maxZone()
    -- Tirai tutup (pergantian hari): jangan maksa masuk farm, tunggu buka.
    local closed, untilOpen = AC.curtain()
    if closed then AC.msg = ("tirai tutup, buka %ds"):format(math.floor(untilOpen)); task.wait(0.5); return end
    if LP:GetAttribute("CarriedFruit") ~= nil then AC.msg = "deposit leftover"; AC.deposit(35) end
    local tree, zone, rare, jack = AC.pickTarget(mz)
    if not tree then
        if S.autoHunt then
            -- Auto Hunt: masih ada mutasi yg diburu di cache (lagi streaming)? tunggu & scan ulang
            -- (jangan hop ngelewatin target). Benar-benar kosong -> hop ke server sniped yg cocok.
            local havePending = false
            for _, e in pairs(cache) do
                if (not e.isGround) and (e.zone or 0) <= mz and AC.huntHit(e.mutation, e.giant) then havePending = true break end
            end
            if havePending then
                AC.msg = "hunt: target pending (streaming) -> retry"; task.wait(1)
            elseif firstScanDone and not hopping then
                if AC.huntHop() then AC.msg = "hunt: hop ke server sniped..."
                else AC.msg = "hunt: belum ada server cocok, nunggu..."; task.wait(2) end
            else
                task.wait(1)
            end
        elseif S.autoRare and not S.autoFarm then
            -- SAFEGUARD before hopping: only hop if the cache genuinely has NO reachable
            -- rare left. Before, a transient stream miss made pickTarget return nil and we
            -- hopped PAST a Divine still sitting in the cache. Now, if a reachable rare is
            -- still cached, wait & retry (it will stream in) instead of leaving the server.
            local haveRare = false
            for _, e in pairs(cache) do
                if (not e.isGround) and (e.zone or 0) <= mz and AC.rareWant(e.fruit, e.mutation, e.giant) then haveRare = true break end
            end
            if haveRare then
                AC.msg = "rare pending (streaming) -> retry"; task.wait(1)
            else
                AC.msg = "Rare empty -> hop"
                if firstScanDone and not hopping then serverHop(function(t) AC.msg = "hop: " .. t end) end
                task.wait(2)
            end
        elseif S.autoFarm then
            -- Farm habis Quantum Berry (cuma ~5/server): JANGAN diem -- train di pad SENDIRI (Force
            -- naik per-detik), lalu cycle berikut scan lagi. Prinsip sAkA: gaboleh diem sedetik pun.
            AC.gotoTrainPad()
            AC.msg = (LP:GetAttribute("Training") == true)
                and "farm: QB habis -> train (Force naik)" or "farm: menuju pad..."
            task.wait(0.5)
        else
            AC.msg = "no reachable tree"; task.wait(1)
        end
        return
    end
    local hb = tree:FindFirstChild("Hitbox") if not hb then return end
    local targetX, targetZ = hb.Position.X, hb.Position.Z -- simpan DULU (hb bisa ter-stream-out saat Travel)
    -- WAJIB pakai Farm GUI: kalau karakter di belakang pintu masuk farm (X<=100, mis. kena
    -- teleport ke base saat reset), Travel("Trees") -- JANGAN jalan kaki nembus bangunan base/
    -- lobby (bikin nyangkut spt di Christmas Shop). Baru walkRoadTo DI DALAM farm (jalan bersih).
    if not (AC.pos() and AC.pos().X > 100) then AC.travel("Trees") end
    AC.msg = (jack and "JACKPOT" or (rare and "Rare" or "Farm")) .. " z" .. tostring(zone) .. " walking"
    if not AC.walkRoadTo(targetX, 30) then AC.msg = "walk stuck"; return end
    local t2 = AC.findTreeNear(Vector3.new(targetX, 5, targetZ), mz) or tree
    -- Capture the drop spot (tree hitbox) + a snapshot of ground fruit BEFORE chopping,
    -- so pickup can tell OUR fresh drop from leftovers and wait in place for it.
    local t2hb = t2:FindFirstChild("Hitbox")
    local dropAt = (t2hb and t2hb.Position) or Vector3.new(targetX, 5, targetZ)
    local preFruit = {}
    local gf0 = workspace:FindFirstChild("GroundFruits")
    if gf0 then for _, m in ipairs(gf0:GetChildren()) do preFruit[m] = true end end
    AC.msg = "chop z" .. tostring(zone)
    if not AC.chopTree(t2, 25) then AC.msg = "chop failed (low force?)"; return end
    AC.msg = "pickup"
    if not AC.pickupNear(dropAt, preFruit, 10) then AC.msg = "pickup failed"; return end
    AC.msg = "carry home"
    AC.msg = AC.deposit(35) and "deposit OK" or "deposit failed"
end

-- ===================== AUTO CHOP CHOCO =====================
-- Chop ONLY trees carrying the Chocolate (event) mutation. Uses the same proven chop ->
-- pickup -> deposit primitives as Rare/Farm, just filtered to Chocolate, and jumps
-- base<->farm with the game's own Travel remote so it does not walk the long road.

-- Fire the game's Travel button remote ("Base"=training, "Trees"=farm) and wait until the
-- character has actually moved (teleport landed) or a short timeout. Server-authorized, so
-- it is NOT the bannable kind of teleport.
function AC.travel(dest)
    if not AC.travelRemote then return false end
    local before = AC.pos()
    pcall(function() AC.travelRemote:FireServer(dest) end)
    local t0 = os.clock()
    repeat
        task.wait(0.15)
        local p = AC.pos()
        if p and before and (p - before).Magnitude > 20 then break end
    until os.clock() - t0 > 3
    task.wait(0.5) -- let the destination stream in
    return true
end

-- One full server sweep for standing Chocolate trees in reach (Zone <= mz). A tree's
-- Mutation can STACK ("Shiny+Chocolate+...") so match by SUBSTRING, not equality. Dedup by
-- TreeId. A completed sweep is the "100% scan". Progress shown in AC.msg.
function AC.scanChoco(mz)
    local found, seen = {}, {}
    for i, x in ipairs(SCAN_X) do
        if not S.autoChoco then break end
        AC.msg = ("choco: scan %d/%d"):format(i, #SCAN_X)
        forceStream(Vector3.new(x, 5, 0), 0.35)
        for _, tr in ipairs(CollectionService:GetTagged("FruitTree")) do
            if tr:GetAttribute("State") == "Standing"
                and string.find(tostring(tr:GetAttribute("Mutation")), "Chocolate", 1, true) then
                local z = tonumber(tr:GetAttribute("Zone")) or 0
                local hb = tr:FindFirstChild("Hitbox")
                local id = tostring(tr:GetAttribute("TreeId") or tr:GetDebugId())
                if z <= mz and hb and hb:IsA("BasePart") and not seen[id] then
                    seen[id] = true
                    found[#found + 1] = { x = hb.Position.X, z = hb.Position.Z, zone = z }
                end
            end
        end
    end
    -- Urutkan dari X terkecil -> terbesar: tebang menyapu satu arah dari pintu masuk farm ke
    -- ujung, TANPA bolak-balik. Dulu "pilih terdekat per-cycle" bikin karakter mondar-mandir
    -- (user: "ada coklat 2 deketan, tebang 1, balik jauh, tebang 1 lagi"). Sapuan monoton = efisien.
    table.sort(found, function(a, b) return a.x < b.x end)
    return found
end

-- Posisi dunia TrainingPad MILIK SENDIRI (plot pemain). WAJIB pad sendiri -- tiap plot punya
-- pad berbeda & server cuma kasih Force di pad plot kita (user: "beda pen beda training").
-- Dihitung persis seperti standsOnPad game: Zones.plotOf -> frameOf, lalu pusat
-- Layout.Training.Pad (ruang desain) dibalik ke dunia via cframe. Terbukti akurat 0.1 stud.
function AC.ownPadWorld()
    local ok, res = pcall(function()
        local rs = game:GetService("ReplicatedStorage")
        local Config = require(rs.Shared.Config)
        local Zones = require(rs.EggGame.Zones)
        local plot = Zones.plotOf(LP)
        local frame = plot and Zones.frameOf(plot)
        local pad = Config.Layout and Config.Layout.Training and Config.Layout.Training.Pad
        if not (frame and pad and frame.cframe) then return nil end
        local s = frame.scale or 1
        -- toDesign: dX=obj.X/s, dZ=-obj.Z/s  ->  balikan: obj=(dX*s, 0, -dZ*s)
        local cx, cz = (pad[1] + pad[2]) / 2, (pad[3] + pad[4]) / 2
        return frame.cframe:PointToWorldSpace(Vector3.new(cx * s, 0, -cz * s))
    end)
    return ok and res or nil
end

-- Antar karakter ke pad plot SENDIRI supaya atribut "Training" nyala -> server memberi
-- trainingForcePerSecond (force naik per-detik, BUKAN per-ayun). Dipakai mode Stay saat coklat
-- habis: alih-alih diem, karakter train. RequestStreamAroundAsync (scan coklat) TIDAK memindah
-- karakter, jadi scan tetap jalan sambil berdiri di pad. Return true kalau Training sudah nyala.
function AC.gotoTrainPad()
    if LP:GetAttribute("Training") == true then return true end
    local world = AC.ownPadWorld()
    local me = AC.pos()
    -- Travel Base kalau pad sendiri belum ketemu (plot ter-stream-out) atau masih jauh (>60).
    -- Travel("Base") mendarat ~38 stud dari pad sendiri (terukur), jadi tinggal jalan dikit.
    if (not world) or (me and (me - world).Magnitude > 60) then
        AC.travel("Base")
        world = AC.ownPadWorld()
    end
    if not world then AC.msg = "train: plot belum ter-stream"; return false end
    local h = AC.hum()
    local t0 = os.clock()
    -- Dipakai mode Choco Stay DAN Farm (Quantum Berry habis): jalan selama masih ada mode auto yang
    -- aktif (bukan lagi hardcode ke choco). User matiin semua mode -> berhenti jalan ke pad.
    while os.clock() - t0 < 8 and AC.anyAuto() do
        if LP:GetAttribute("Training") == true then return true end
        local p = AC.pos()
        if h and p then h:MoveTo(Vector3.new(world.X, p.Y, world.Z)) end
        AC.msg = "train: ke pad sendiri"
        task.wait(0.15)
    end
    return LP:GetAttribute("Training") == true
end

-- Choco driver cycle. HANYA TEBANG pohon mutasi Chocolate -- TIDAK ambil buahnya (user:
-- "cukup tebang aja"). Efisiensi #1: jangan buang 1 detik -- tiap jeda diisi TRAINING di pad
-- SENDIRI (Force naik), bukan diem. Tirai reset dihormati: farm tutup -> train (jangan maksa
-- masuk); mau reset <=40 dtk -> jangan hop (restock sebentar lagi), train dulu. chocoList sudah
-- diurut X -> ambil index 1 = sapuan satu arah pintu->ujung, tanpa bolak-balik.
AC.chocoList = nil
function AC.chocoCycle()
    local mz = AC.maxZone()
    local closed, untilOpen, untilClose = AC.curtain()

    -- (#5) Tirai TUTUP (pergantian hari): farm tak bisa dimasuki. JANGAN maksa. Train di pad
    -- sendiri sampai buka (Force tetap naik, bukan diem). Batch lama dibuang (pohon direset).
    if closed then
        AC.chocoList = nil
        AC.gotoTrainPad()
        AC.msg = ("choco: tirai tutup, buka %ds -> train"):format(math.floor(untilOpen))
        task.wait(0.5)
        return
    end

    if not AC.chocoList or #AC.chocoList == 0 then
        -- Stay: train di pad sendiri DULU supaya Force naik selama scan (scan tak memindah char).
        if not S.chocoHop then AC.gotoTrainPad() end
        AC.chocoList = AC.scanChoco(mz)
        if #AC.chocoList == 0 then
            if S.chocoHop then
                -- (#4) Mau reset <=40 dtk: JANGAN hop (restock sebentar lagi di server ini).
                -- Train dulu sampai pohon baru muncul -- bukan diem, bukan buang server bagus.
                if untilClose <= 40 then
                    AC.gotoTrainPad()
                    AC.msg = ("choco: reset %ds -> train, tunggu restock"):format(math.floor(untilClose))
                    task.wait(1)
                else
                    AC.msg = "choco empty -> hop"
                    if firstScanDone and not hopping then serverHop(function(t) AC.msg = "hop: " .. t end) end
                    task.wait(2)
                end
            else
                -- Jujur soal status: hanya "Force naik" kalau atribut Training beneran nyala.
                AC.msg = (LP:GetAttribute("Training") == true)
                    and "choco: train (Force naik)" or "choco: menuju pad..."
            end
            return
        end
    end
    -- Ada coklat: ke farm (skip kalau sudah di area farm, X>100). Ambil index 1 (X terkecil,
    -- sudah terurut) = sapuan satu arah dari pintu masuk ke ujung, tanpa mondar-mandir.
    AC.msg = ("choco: %d left -> farm"):format(#AC.chocoList)
    local me = AC.pos()
    if not (me and me.X > 100) then AC.travel("Trees") end
    local c = table.remove(AC.chocoList, 1)
    if not c then return end
    AC.msg = "choco: walk z" .. tostring(c.zone)
    if not AC.walkRoadTo(c.x, 30) then AC.msg = "choco walk stuck"; return end
    local tr = AC.findTreeNear(Vector3.new(c.x, 5, c.z), mz)
    if not (tr and string.find(tostring(tr:GetAttribute("Mutation")), "Chocolate", 1, true)) then
        AC.msg = "choco: gone"; return -- ditebang orang lain / mutasi berubah -> cycle berikut
    end
    AC.msg = "choco: tebang z" .. tostring(c.zone)
    if not AC.chopTree(tr, 25) then AC.msg = "choco chop gagal (force kurang?)"; return end
    -- SELESAI tebang. Tidak ambil buah, tidak carry. Sisa coklat ditebang di cycle berikutnya.
    AC.msg = "choco: tebang OK z" .. tostring(c.zone)
end

-- ===== Auto Chop: Snowy =====
-- Tebang SEMUA pohon ber-child "SnowLayers" (pohon bersalju), apa pun fruit/mutasinya. Diminta
-- user: "sama kek auto chop farm tapi versi nebang semua pohon yang ada snowy layer." HANYA
-- tebang (tak ambil buah). Mode STAY saja: kalau habis -> train di pad sendiri (Force naik),
-- TIDAK hop. SnowLayers = penanda pohon bersalju. Batasi Zone <= maxZone biar tak melangkah ke
-- zona mematikan.
--
-- Beda dgn choco (pohon coklat LANGKA, ~beberapa/server): pohon bersalju PADAT (terukur 85 dari
-- 141 pohon). Dulu pakai urut-X + walkRoadTo tiap pohon -> karakter mundur ke jalan Z=0, geser X,
-- lalu masuk lagi ke Z pohon -- diulang TIAP pohon. Di hutan padat itu jadi "muter-muter" (user).
-- Sekarang: (1) nearest-neighbor serakah dari posisi SEKARANG -> merayap pohon-ke-pohon; (2) lewati
-- mundur-ke-jalan kalau target dekat (beda X <= 70) -> langsung dekati; (3) findSnowyNear cuma
-- balikin pohon BERSALJU -> tak salah sasar tetangga non-salju yg bikin "gone" sia-sia.
AC.snowyList = nil
AC.snowyBad = {} -- id pohon salju yg gagal didekati/ditebang -> jangan dicoba lagi sebentar (TTL)
function AC.hasSnow(tr)
    return tr:FindFirstChild("SnowLayers") ~= nil
end
function AC.snowyMarkBad(id)
    if id then AC.snowyBad[id] = os.clock() + 20 end -- 20 dtk: skip pohon yg barusan gagal
end
function AC.snowyIsBad(id)
    local t = id and AC.snowyBad[id]
    return t ~= nil and os.clock() < t
end
-- Kumpulkan pohon bersalju yg SEDANG ter-stream ke tabel (tanpa forceStream, tanpa pindah char).
-- Dipakai live-collect (cepat, nol gerak) & sbg badan tiap langkah scanSnowy. Lewati id yg bad.
function AC._collectSnowyTagged(mz, found, seen)
    for _, tr in ipairs(CollectionService:GetTagged("FruitTree")) do
        if tr:GetAttribute("State") == "Standing" and AC.hasSnow(tr) then
            local z = tonumber(tr:GetAttribute("Zone")) or 0
            local hb = tr:FindFirstChild("Hitbox")
            local id = tostring(tr:GetAttribute("TreeId") or tr:GetDebugId())
            if z <= mz and hb and hb:IsA("BasePart") and not seen[id] and not AC.snowyIsBad(id) then
                seen[id] = true
                found[#found + 1] = { x = hb.Position.X, z = hb.Position.Z, zone = z, id = id }
            end
        end
    end
end
-- Live-collect: pohon salju yg SUDAH ter-stream di sekitar posisi sekarang. Nol gerak, nol tunggu
-- -> inilah yg bikin chop CONTINUOUS termasuk pohon yg TUMBUH LAGI, tanpa pulang/scan penuh.
function AC.collectSnowyLive(mz)
    local found, seen = {}, {}
    AC._collectSnowyTagged(mz, found, seen)
    return found
end
-- Finder khusus salju: SEARCH-FIRST. Pohon biasanya sudah ter-stream (kita baru jalan ke situ) ->
-- cari dulu TANPA nunggu; cuma kalau tak ketemu baru RequestStream + tunggu singkat lalu cari lagi.
-- Dulu selalu wait 0.45s duluan -> ~0.45s/chop terbuang padahal pohonnya sudah ada = inefisien.
-- findTreeNear biasa balikin pohon apa pun -> di hutan campur sering dapat non-salju -> filter di sini.
function AC.findSnowyNear(p, mz)
    local function search()
        local best, bd
        for _, tr in ipairs(CollectionService:GetTagged("FruitTree")) do
            if tr:GetAttribute("State") == "Standing" and AC.hasSnow(tr) then
                local z = tonumber(tr:GetAttribute("Zone")) or 0
                local hb = tr:FindFirstChild("Hitbox")
                if z <= mz and hb and hb:IsA("BasePart") then
                    local d = (hb.Position - p).Magnitude
                    if d <= 120 and (not bd or d < bd) then best, bd = tr, d end
                end
            end
        end
        return best
    end
    local tr = search()
    if tr then return tr end
    pcall(function() LP:RequestStreamAroundAsync(p, 2) end)
    task.wait(0.18)
    return search()
end
function AC.scanSnowy(mz)
    -- Fallback MAHAL (sweep ~6s): HANYA dipanggil kalau live-collect kosong. Kumpulkan SEMUA pohon
    -- bersalju lintas zona (tak perlu diurut -- snowyCycle pilih terdekat per-cycle).
    local found, seen = {}, {}
    local n = math.floor((1650 - 50) / 100) + 1
    local i = 0
    for x = 50, 1650, 100 do
        if not S.autoSnowy then break end
        i = i + 1
        AC.msg = ("snowy: scan %d/%d"):format(i, n)
        forceStream(Vector3.new(x, 5, 0), 0.35)
        AC._collectSnowyTagged(mz, found, seen)
    end
    return found
end

-- ===== Snowman "Rebuild" (Puddles) -- bagian dari auto snowy =====
-- Chop pohon bersalju menaikkan atribut "Snow". Cukup Snow -> Rebuild bagian snowman berikutnya
-- lewat EggGame.Remotes.Snowman:FireServer("Rebuild") (DISALIN dari game, bukan karangan). Gerbang
-- klien: event buka + belum selesai + Snow >= biaya part berikutnya, jadi remote TAK PERNAH ditembak
-- saat bakal ditolak (hindari spam/kick). Butuh dekat Puddles (base) -> jalan ke sana dulu, baru
-- bangun (pilihan user). Part & biaya dibaca dari modul Shared.Snowman (bukan hardcode).
AC.snowmanRemote = nil
AC._snowmanInit = function()
    if AC._snowmanInitDone then return end
    local rs = game:GetService("ReplicatedStorage")
    if not AC.snowmanRemote then
        local rem = rs:FindFirstChild("EggGame"); rem = rem and rem:FindFirstChild("Remotes")
        rem = rem and rem:FindFirstChild("Snowman")
        if rem and rem:IsA("RemoteEvent") then AC.snowmanRemote = rem end
    end
    if not AC._snowParts then
        pcall(function()
            local shared = rs:FindFirstChild("Shared")
            local mod = shared and shared:FindFirstChild("Snowman")
            if mod then local m = require(mod); AC._snowParts = m.Parts; AC._snowAt = m.At and m.At.Position end
        end)
    end
    if AC.snowmanRemote and AC._snowParts then AC._snowmanInitDone = true end
end
function AC.snowmanReady()
    if not (AC.snowmanRemote and AC._snowParts) then return false end
    local rs = game:GetService("ReplicatedStorage")
    if rs:GetAttribute("SnowmanOpen") ~= true then return false end
    local ends = rs:GetAttribute("SnowmanEnds")
    if typeof(ends) == "number" and (ends - workspace:GetServerTimeNow()) <= 0 then return false end
    local sp = LP:GetAttribute("SnowParts"); sp = (typeof(sp) == "number") and sp or 0
    if sp >= #AC._snowParts then return false end -- snowman selesai
    local part = AC._snowParts[sp + 1]
    local need = part and part.Snow
    if type(need) ~= "number" then return false end
    local snow = LP:GetAttribute("Snow"); snow = (typeof(snow) == "number") and snow or 0
    return snow >= need
end
-- Detour ke Puddles lalu bangun SEMUA part yang mampu dalam satu kunjungan (biaya naik cepat:
-- 250/500/1000/1750/2500/4000 -> jarang). Gagal (SnowParts tak naik 2,5 dtk = ditolak server) ->
-- stop, jangan spam.
function AC.snowmanBuild()
    local at = AC._snowAt
    if not at then return end
    local h = AC.hum()
    local me = AC.pos()
    if me and (me - at).Magnitude > 55 then AC.travel("Base") end
    AC.msg = "snowman: ke Puddles"
    local t0 = os.clock()
    while os.clock() - t0 < 8 and S.autoSnowy do
        local p = AC.pos(); if not (p and h) then break end
        if (p - at).Magnitude <= 12 then break end
        h:MoveTo(Vector3.new(at.X, p.Y, at.Z))
        task.wait(0.15)
    end
    local built = 0
    while AC.snowmanReady() and built < 6 and S.autoSnowy do
        local sp0 = LP:GetAttribute("SnowParts"); sp0 = (typeof(sp0) == "number") and sp0 or 0
        AC.msg = "snowman: rebuild part " .. tostring(sp0 + 1)
        AC.snowmanRemote:FireServer("Rebuild")
        local tw = os.clock()
        repeat task.wait(0.15)
        until ((LP:GetAttribute("SnowParts") or 0) > sp0) or (os.clock() - tw > 2.5)
        if (LP:GetAttribute("SnowParts") or 0) <= sp0 then break end -- ditolak -> stop
        built = built + 1
        task.wait(0.3)
    end
    AC.msg = built > 0 and ("snowman: +%d part"):format(built) or "snowman: batal"
end

function AC.snowyCycle()
    -- Rebuild snowman dulu kalau Snow sudah cukup (detour ke Puddles), baru lanjut chop.
    AC._snowmanInit()
    if AC.snowmanReady() then AC.snowmanBuild(); return end
    local mz = AC.maxZone()
    local closed, untilOpen = AC.curtain()
    -- Tirai tutup (pergantian hari): tak ada pohon utk ditebang. User: JANGAN auto-train & jangan
    -- trek pulang -- diam DEKAT ladang sampai tirai buka, lalu langsung lanjut tanpa jalan jauh.
    if closed then
        AC.snowyList = nil
        AC.msg = ("snowy: tirai tutup, buka %ds"):format(math.floor(untilOpen))
        task.wait(1)
        return
    end
    -- Isi ulang daftar kalau kosong. URUTAN demi EFISIENSI (user: "jangan biarkan 1 detik sia-sia"):
    --   1) live-collect pohon yg SUDAH ter-stream di sekitar kita (nol gerak, nol tunggu) -- ini yg
    --      nangkep pohon TUMBUH LAGI tanpa pulang; 2) sweep forceStream (~6s) cuma kalau live nihil;
    --   3) kalau dua-duanya nihil -> TAK ada pohon salju di mana pun (semua ditebang, nunggu tumbuh).
    --      User: "gausah auto training" -> JANGAN trek pulang & train. Diam DEKAT ladang & cek lagi
    --      tiap tik; begitu tumbuh (timer "New trees"), langsung lanjut. Kalau habis LAMA (depleted
    --      beneran), watchdog mandek->rejoin yg ambil server baru (pohon penuh) -- bukan training.
    if not AC.snowyList or #AC.snowyList == 0 then
        AC.snowyList = AC.collectSnowyLive(mz)
        if #AC.snowyList == 0 then AC.snowyList = AC.scanSnowy(mz) end
        if #AC.snowyList == 0 then
            AC.msg = "snowy: nunggu pohon tumbuh"
            task.wait(1.5)
            return
        end
    end
    -- Masuk area pohon dulu kalau masih di Base/pad (X<=100) SEBELUM pilih target -- biar jarak
    -- terdekat dihitung dari posisi di dalam hutan, bukan dari pad.
    local me = AC.pos()
    if not me then return end
    if not (me.X > 100) then AC.travel("Trees"); me = AC.pos() end
    if not me then return end
    -- Nearest-neighbor serakah: ambil pohon bersalju TERDEKAT dari posisi sekarang (jarak XZ^2).
    local bi, bd
    for idx, c in ipairs(AC.snowyList) do
        local dx, dz = c.x - me.X, c.z - me.Z
        local d = dx * dx + dz * dz
        if not bd or d < bd then bi, bd = idx, d end
    end
    local c = table.remove(AC.snowyList, bi)
    if not c then return end
    AC.msg = ("snowy: %d left -> z%s"):format(#AC.snowyList, tostring(c.zone))
    -- Beda X besar (pindah zona) -> susuri jalan dulu biar tak nabrak. Dekat -> langsung approach
    -- (chopTree jalan sendiri ke pohon dgn dodge), TIDAK mundur ke jalan Z=0 = inti anti muter-muter.
    if math.abs(c.x - me.X) > 70 then
        if not AC.walkRoadTo(c.x, 30) then AC.snowyMarkBad(c.id); AC.msg = "snowy walk stuck"; return end
    end
    local tr = AC.findSnowyNear(Vector3.new(c.x, 5, c.z), mz)
    if not tr then AC.snowyMarkBad(c.id); AC.msg = "snowy: gone"; return end -- ditebang orang / tak ter-stream
    AC.msg = "snowy: tebang z" .. tostring(c.zone)
    if not AC.chopTree(tr, 25) then AC.snowyMarkBad(c.id); AC.msg = "snowy chop gagal (force kurang?)"; return end
    AC.msg = "snowy: tebang OK z" .. tostring(c.zone)
    -- Daftar habis? Live-collect LAGI sekarang (regrowth + pohon sekitar yg ter-stream) biar cycle
    -- berikut langsung lanjut tanpa pulang/scan -> benar-benar continuous.
    if #AC.snowyList == 0 then AC.snowyList = AC.collectSnowyLive(mz) end
end

-- Driver loop: active only while an Auto Chop toggle is on & the Trees module is available.
-- Liveness lewat AC.alive() (token generasi), BUKAN gui.Parent -> loop ini TIDAK ikut mati kalau
-- game menghapus panel/CoreGui. Inilah inti "pengaman biar loop nggak mati": auto chop lanjut
-- terus; reload tetap aman (run baru -> AC.alive() lama jadi false).
task.spawn(function()
    while AC.alive() do
        if AC.anyAuto() and AC.Trees then
            if not (AC.char() and AC.hrp() and AC.hum()) then task.wait(0.4)
            else
                -- Choco has its own loop and takes priority; else the Rare/Farm cycle runs.
                -- Prioritas: Choco > Snowy > Rare/Farm (satu cycle per tik).
                local fn = S.autoChoco and AC.chocoCycle or (S.autoSnowy and AC.snowyCycle or AC.cycle)
                local ok, err = pcall(fn)
                if not ok then AC.msg = "err: " .. tostring(err); task.wait(1) end
            end
        else
            if AC.msg ~= "" then AC.msg = "" end
            AC.chocoList = nil -- idle -> drop any pending batch
            AC.farmList = nil
            AC.snowyList = nil
            task.wait(0.4)
        end
    end
end)

-- ===== Pengaman "mandek -> rejoin" (khusus Auto Snowy) =====
-- Kadang char mandek saat auto snowy: cycle nyangkut (mis. chopTree tak bisa capai pohon, atau
-- pohon target tak kunjung ter-stream) -> posisi DIAM & Snow TAK naik, padahal BUKAN lagi training
-- dan tirai BUKA (jadi harusnya kerja). Deteksi diam total >STUCK dtk lalu REJOIN server biar lepas
-- (char respawn, cycle reset). Sinyal "kemajuan nyata" = Snow naik ATAU posisi pindah >8 stud --
-- BUKAN AC.msg (cycle bisa muter tanpa hasil). Guard ketat biar tak rejoin saat idle yg SAH:
--   * autoSnowy harus ON (fitur ini khusus snowy, diminta user),
--   * Training=true (lagi naik Force di pad karena pohon habis) -> reset, jangan rejoin,
--   * tirai tutup (pergantian hari) -> reset, jangan rejoin,
--   * anti-loop: minimal 180 dtk antar rejoin, dan skip kalau char/hrp belum ada (lagi respawn).
-- Matikan sewaktu-waktu: getgenv().__snowyNoRejoin = true.
AC.STUCK_SECS = 90
do
    local lastSig, lastProgT, lastRejoin = nil, os.clock(), 0
    task.spawn(function()
        task.wait(12) -- beri waktu load + cycle pertama jalan
        while AC.alive() do
            local on = S.autoSnowy == true
            local training = LP:GetAttribute("Training") == true
            local closed = (AC.curtain()) == true
            local haveChar = AC.char() and AC.hrp()
            local p = AC.pos()
            local snow = LP:GetAttribute("Snow"); snow = (typeof(snow) == "number") and snow or 0
            local sig = p and (tostring(snow) .. "|" .. math.floor(p.X / 8) .. "," .. math.floor(p.Z / 8)) or "nil"
            if (not on) or training or closed or (not haveChar) or getgenv().__snowyNoRejoin then
                lastSig = sig; lastProgT = os.clock() -- idle SAH / fitur mati -> reset
            elseif sig ~= lastSig then
                lastSig = sig; lastProgT = os.clock() -- ada kemajuan (chop/pindah) -> reset
            elseif (os.clock() - lastProgT) > AC.STUCK_SECS and (os.clock() - lastRejoin) > 180 then
                lastRejoin = os.clock(); lastProgT = os.clock()
                AC.msg = "snowy mandek -> rejoin"
                pcall(function()
                    game:GetService("TeleportService"):Teleport(game.PlaceId, LP)
                end)
            end
            task.wait(5)
        end
    end)
end

-- ===== Auto Spin: Holiday lucky wheel =====
-- Belanja HANYA spin GRATIS (atribut HolidaySpins); TIDAK PERNAH auto-beli (jalur "buy" di game
-- bayar currency). Remote = EggGame.Remotes.HolidaySpin (RemoteFunction). Panggilan DIREKAM dari
-- game sendiri (bukan ngarang): InvokeServer("spin", count) -> {ok=true, wedge=n, ...} atau
-- {ok=false, why=...}. Tombol "Ten" batch 10, jadi kita spin min(spins,10) per panggilan. Loop
-- SENDIRI (lepas dari Auto Chop) & default OFF. Tidak perlu buka GUI wheel -- spin server-authoritative.
AC.spinRemote = (function()
    local rem = game:GetService("ReplicatedStorage"):FindFirstChild("EggGame")
    rem = rem and rem:FindFirstChild("Remotes")
    local r = rem and rem:FindFirstChild("HolidaySpin")
    return (r and r:IsA("RemoteFunction")) and r or nil
end)()
task.spawn(function()
    while AC.alive() do
        if S.autoSpin and AC.spinRemote then
            local sp = LP:GetAttribute("HolidaySpins")
            sp = (typeof(sp) == "number") and sp or 0
            if sp >= 1 then
                local ok, res = pcall(function() return AC.spinRemote:InvokeServer("spin", math.min(sp, 10)) end)
                if ok and typeof(res) == "table" and res.ok == true then
                    task.wait(0.6)       -- beri server waktu update atribut HolidaySpins
                else
                    task.wait(3)         -- gagal (Closed/Wait/TooFar/dll) -> jeda, jangan spam
                end
                pcall(refresh)
            else
                task.wait(1)             -- tak ada spin -> cek lagi (spin nambah dari gameplay)
            end
        else
            task.wait(0.5)
        end
    end
end)

-- ===== Risk: phase through OBSTACLES (trees & walls) while Risk is ON =====
-- Expensive lesson: noclipping the CHARACTER (CanCollide=false on all its parts) drops
-- the humanoid into the Freefall state -> MoveTo barely moves it (maju=0) and the walk
-- animation disappears. So we flip it: we noclip the OBSTACLE, not the character. The
-- collidable parts belonging to a tree (TrunkBase Y~1 & Hitbox Y~10) + walls
-- (InvisibleWall) around the character are set CanCollide=false. The character is LEFT
-- UNTOUCHED -> it stays grounded (the floor is not noclipped), walk animation normal,
-- speed normal, not a teleport. It walks through trees because the tree becomes
-- collision-transparent. Applies to auto-chop AND manual walking (one mechanism, no
-- mode gate needed).
do
    local saved = {} -- part -> true : obstacle parts we set CanCollide=false
    local lastTick = 0
    -- Does this part belong to a tree? (the FruitTree tag is on the model, not the part)
    local function isTreePart(inst)
        local n = inst
        for _ = 1, 5 do
            if not n then break end
            if CollectionService:HasTag(n, "FruitTree") then return true end
            n = n.Parent
        end
        return false
    end
    -- PERSIS versi pre-choco (backup 20261219_022851) yang kemarin tembus. Noclip semua part
    -- pohon (TrunkBase Y0-2.4 = penghalang kaki, Hitbox Y5-10 = cabang di atas) + InvisibleWall.
    -- Terbukti: game TIDAK menyalakan ulang CanCollide (202 frame tetap false), jadi set sekali
    -- cukup. Jangan diutak-atik lagi tanpa kamu minta.
    local function isObstacle(part)
        return isTreePart(part) or string.find(part.Name, "InvisibleWall", 1, true) ~= nil
    end
    local function restoreAll()
        for part in pairs(saved) do
            if part.Parent then part.CanCollide = true end
            saved[part] = nil
        end
    end
    -- Restore collision on parts that have moved far away (so trees behind us go solid
    -- again and do not disturb other physics), then noclip the nearby collidable obstacles.
    local function sweep(here)
        for part in pairs(saved) do
            if (not part.Parent) or (part.Position - here).Magnitude > 26 then
                if part.Parent then part.CanCollide = true end
                saved[part] = nil
            end
        end
        -- GetPartBoundsInRadius = a cheap spatial query; only collidable parts in range.
        local ok, near = pcall(function()
            return workspace:GetPartBoundsInRadius(here, 16)
        end)
        if ok and near then
            for _, part in ipairs(near) do
                if part.CanCollide and not saved[part] and isObstacle(part) then
                    saved[part] = true
                    part.CanCollide = false
                end
            end
        end
    end
    -- ===== Instant interact (ikut Risk, digabung dengan phase walls) =====
    -- Untuk main manual: ProximityPrompt BuyPrompt pada buah RARE di GroundFruits
    -- yang masuk jangkauan langsung ditembak fireproximityprompt (tanpa tahan E /
    -- mendekat dulu). Primitif sama dengan pickup di Auto Chop. Daftar prompt
    -- di-cache + di-update lewat DescendantAdded supaya tidak memanggil
    -- GetDescendants() tiap tick (10x/dtk terlalu mahal).
    local prompts, firedAt = {}, {}
    -- Reach dipatok ke MaxActivationDistance prompt (~10). DIUKUR 2026-12-24: server
    -- menolak pickup di luar ~10 stud WALAU MaxActivationDistance dipaksa 1000 di client
    -- & tak ada remote pickup terpisah -> "gedein range" mustahil, jarak dicek server.
    -- Maka yang dinaikin cuma REAKSI: cooldown 0.35->0.08 (tembak ~12x/dtk) supaya begitu
    -- kamu lewat dalam 10 stud (termasuk saat kelempar balik lewat radius) langsung keambil.
    -- CEILING 64 (bukan 16): reach efektif = min(MaxActivationDistance, ceiling). Buah GIANT
    -- itu BESAR -> game menaikkan MaxActivationDistance-nya ikut ukuran (terukur 130% -> 12.78,
    -- 1000% ~30), dan kita ukur jarak ke PUSAT buah; cap 16 lama bikin buah 1000% (radius > 16)
    -- tak pernah "cukup dekat" -> gak pernah nembak. Astral/Divine/Nebula (ukuran normal, ~10)
    -- aman. 64 = pakai batas server apa adanya (server tetap gate, jadi aman) -> 1000% ikut.
    local INSTANT_RADIUS, INSTANT_COOLDOWN = 64, 0.08
    local function trackPrompt(inst)
        if inst:IsA("ProximityPrompt") then prompts[inst] = true end
    end
    for _, d in ipairs(workspace:GetDescendants()) do trackPrompt(d) end
    local connAdded = workspace.DescendantAdded:Connect(trackPrompt)
    local connRemoved = workspace.DescendantRemoving:Connect(function(inst)
        if prompts[inst] then prompts[inst] = nil; firedAt[inst] = nil end
    end)
    local function promptPos(p)
        local par = p.Parent
        if not par then return nil end
        if par:IsA("BasePart") then return par.Position end
        if par:IsA("Attachment") then return par.WorldPosition end
        local ok, piv = pcall(function() return par:GetPivot().Position end)
        return ok and piv or nil
    end
    -- Instant interact HANYA untuk buah rare di GroundFruits (Nebula/Divine/Astral/
    -- Glitched, atau Giant >= 1000%). Prompt lain (EggPrompt, HatchPrompt, Garden,
    -- Upgrade, dll) sengaja TIDAK disentuh supaya interaksi manual tidak kebajak --
    -- mis. baru dekat egg malah langsung "take".
    local function rareGroundModel(prompt)
        local node = prompt
        for _ = 1, 6 do
            node = node.Parent
            if not node then return nil end
            local par = node.Parent
            if par and par.Name == "GroundFruits" then
                local mut = tostring(node:GetAttribute("Mutation") or "Normal")
                local giant = tonumber(node:GetAttribute("Giant")) or 0
                if AC.hasGroundMut(mut) ~= nil or giant >= AC.GROUND_GIANT_MIN then
                    return node
                end
                return nil
            end
        end
        return nil
    end
    local function firePrompts(here)
        if type(fireproximityprompt) ~= "function" then return end
        local now = os.clock()
        for p in pairs(prompts) do
            if not p.Parent then
                prompts[p] = nil; firedAt[p] = nil
            elseif p.Enabled and p.Name == "BuyPrompt" and rareGroundModel(p) then
                local last = firedAt[p]
                if not last or now - last >= INSTANT_COOLDOWN then
                    local pp = promptPos(p)
                    if pp then
                        local reach = math.min(tonumber(p.MaxActivationDistance) or 10, INSTANT_RADIUS)
                        if (pp - here).Magnitude <= reach then
                            firedAt[p] = now
                            pcall(fireproximityprompt, p)
                        end
                    end
                end
            end
        end
    end
    local conn
    conn = RunService.Heartbeat:Connect(function()
        if not gui.Parent then -- reload: stop, do not stack
            conn:Disconnect(); restoreAll()
            connAdded:Disconnect(); connRemoved:Disconnect()
            return
        end
        if not S.risk then
            if next(saved) then restoreAll() end -- Risk off -> make every obstacle solid again
            return -- do NOT touch LP/hrp when off (also guards against a nil LP flood)
        end
        local p = AC.hrp()
        if p and os.clock() - lastTick > 0.1 then -- 10x/sec is plenty; no need every frame
            lastTick = os.clock()
            sweep(p.Position)
            firePrompts(p.Position)
        end
    end)
end

-- ===== WARN2x: 2x move speed (BLATANT exploit, DWYOR-gated) =====
-- This is the double-speed we pulled out of Risk earlier. Each frame we push the HRP
-- an extra WalkSpeed*dt in the humanoid's own MoveDirection, on TOP of the humanoid's
-- own movement -> effective ~2x speed. It only runs while warn2x is ON (which can only
-- be enabled through the center-screen DWYOR confirm). Self-disconnects on reload so
-- it never stacks.
do
    local conn
    conn = RunService.Heartbeat:Connect(function(dt)
        if not gui.Parent then conn:Disconnect(); return end
        if not S.warn2x then return end
        local h, p = AC.hum(), AC.hrp()
        if h and p then
            local md = h.MoveDirection
            if md.Magnitude > 0.05 then
                p.CFrame = p.CFrame + md * h.WalkSpeed * dt
            end
        end
    end)
end

-- ===================== Xuan Hub (GUI clone UI game — script ESP) =====================
-- Ganti GUI lama dengan clone window setelan asli game (PlayerGui.SettingsMenu):
-- relabel + repurpose baris toggle jadi SEMUA kontrol ESP (wired LANGSUNG ke S,
-- efek samping sama spt handler lama), plus stepper Giant & tombol Server Hop.
-- Body dibuat ScrollingFrame biar belasan baris muat & bisa di-scroll; tiap baris
-- di-clone dari toggle asli game -> tampilan 100% native. SNIPE sengaja TIDAK
-- dipindah (GUI terpisah menyusul). GUI lama disembunyikan (gui.Enabled=false) tapi
-- loop-nya (refresh/hop/anti-afk cek gui.Parent) tetap jalan di belakang. Label UI
-- Inggris (buyer internasional). Dibungkus pcall(function) -> 0 local baru di chunk utama (aman thd
-- batas 200). Template tak ada -> hub dilewati,
-- GUI lama tetap tampil (fallback aman).
-- Dijadikan FUNGSI (bukan pcall anonim) supaya watchdog bisa MEMBANGUN ULANG panel kalau game
-- menghapusnya. Idempoten: di awal ia Destroy XuanHub lama lalu clone ulang dari template game.
function AC.buildHub()
        local TS = game:GetService("TweenService")
        local okTpl, sm = pcall(function() return LP:WaitForChild("PlayerGui"):WaitForChild("SettingsMenu", 5) end)
        local src = okTpl and sm and sm:FindFirstChild("Group")
        src = src and src:FindFirstChild("Window")
        if not src then return end -- game lain / template hilang -> GUI lama tetap jalan

        local host = game:GetService("CoreGui")
        pcall(function() if gethui then host = gethui() end end)
        local old = host:FindFirstChild("XuanHub"); if old then old:Destroy() end

        local xg = Instance.new("ScreenGui")
        xg.Name = "XuanHub"; xg.ResetOnSpawn = false; xg.IgnoreGuiInset = true
        xg.DisplayOrder = 999; xg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling; xg.Parent = host

        local win = src:Clone()
        for _, d in ipairs(win:GetDescendants()) do if d:IsA("LuaSourceContainer") then d:Destroy() end end
        win.Parent = xg; win.Visible = true; win.Active = true
        win.AnchorPoint = Vector2.new(0.5, 0.5); win.Position = UDim2.fromScale(0.5, 0.5)
        pcall(function() win.Header.Title.Text = "Xuan" end)

        -- Skala responsif: samakan dgn window setelan ASLI game (UIScale di SettingsMenu.Group)
        -- lalu kecilkan kalau tak muat layar. Window game 480x460 OFFSET tetap -> di HP layar
        -- kecil jadi kebesaran (user: "di hp aneh"). UIScale ini bikin hub ikut skala game +
        -- auto-fit, di-update tiap detik (viewport HP bisa berubah mis. rotasi).
        local bw = (win.Size.X.Offset > 0 and win.Size.X.Offset) or 480
        local bh = (win.Size.Y.Offset > 0 and win.Size.Y.Offset) or 460
        local winScale = win:FindFirstChildWhichIsA("UIScale") or Instance.new("UIScale")
        winScale.Parent = win
        local function fitScale()
            local base = 1
            pcall(function()
                local grp = LP.PlayerGui:FindFirstChild("SettingsMenu")
                grp = grp and grp:FindFirstChild("Group")
                local u = grp and grp:FindFirstChildWhichIsA("UIScale")
                if u and u.Scale > 0 then base = u.Scale end
            end)
            local cam = workspace.CurrentCamera
            if cam then
                local vp = cam.ViewportSize
                if vp.X > 10 and vp.Y > 10 then
                    base = math.min(base, (vp.X * 0.46) / bw, (vp.Y * 0.84) / bh)
                end
            end
            winScale.Scale = math.clamp(base, 0.4, 1.5)
        end
        fitScale()
        task.spawn(function() while xg.Parent do fitScale(); task.wait(1) end end)

        local page = win:FindFirstChild("SettingsPage")
        if not page then return end
        page.Visible = true
        -- ambil 1 baris toggle sbg template, lalu buang semua baris asli
        local tpl = page:FindFirstChild("Music") or page:FindFirstChildWhichIsA("TextButton")
        if not tpl then return end
        tpl = tpl:Clone()
        local TH = (tpl.Size and tpl.Size.Y.Offset > 0 and tpl.Size.Y.Offset) or 56
        for _, c in ipairs(page:GetChildren()) do if c:IsA("TextButton") then c:Destroy() end end

        -- body scroll: banyak baris muat & bisa digeser
        local body = Instance.new("ScrollingFrame")
        body.Name = "XuanBody"; body.BackgroundTransparency = 1; body.BorderSizePixel = 0
        body.Size = UDim2.fromScale(1, 1); body.Position = UDim2.fromScale(0, 0)
        body.ScrollBarThickness = 4; body.ScrollBarImageColor3 = Color3.fromRGB(120, 90, 40)
        body.CanvasSize = UDim2.new(); body.AutomaticCanvasSize = Enum.AutomaticSize.Y
        body.Active = true; body.Parent = page
        local lay = Instance.new("UIListLayout"); lay.Padding = UDim.new(0, 10)
        lay.SortOrder = Enum.SortOrder.LayoutOrder; lay.HorizontalAlignment = Enum.HorizontalAlignment.Center
        lay.Parent = body
        local pad = Instance.new("UIPadding")
        pad.PaddingTop = UDim.new(0, 8); pad.PaddingBottom = UDim.new(0, 8)
        pad.PaddingLeft = UDim.new(0, 6); pad.PaddingRight = UDim.new(0, 6); pad.Parent = body

        -- ===== switch helper (knob geser + gradient on/off) =====
        local GREEN = { Color3.fromRGB(125, 235, 75), Color3.fromRGB(40, 155, 40) }
        local RED = { Color3.fromRGB(235, 95, 85), Color3.fromRGB(175, 40, 45) }
        local GRAY = { Color3.fromRGB(150, 156, 168), Color3.fromRGB(96, 101, 114) }
        local function setSwitch(r, on, danger)
            local sw = r:FindFirstChild("Switch"); if not sw then return end
            local g = sw:FindFirstChildOfClass("UIGradient")
            local pal = on and (danger and RED or GREEN) or GRAY
            if g then g.Color = ColorSequence.new(pal[1], pal[2]) end
            local knob = sw:FindFirstChild("Knob")
            if knob then
                knob.AnchorPoint = Vector2.new(on and 1 or 0, 0.5)
                TS:Create(knob, TweenInfo.new(0.12), { Position = on and UDim2.new(1, -4, 0.5, 0) or UDim2.new(0, 4, 0.5, 0) }):Play()
            end
            local tl = sw:FindFirstChildWhichIsA("TextLabel"); if tl then tl.Text = on and "ON" or "OFF" end
        end

        local ord = 0
        local syncers = {}
        local function newRow()
            ord = ord + 1
            local r = tpl:Clone()
            r.Size = UDim2.new(1, -8, 0, TH); r.LayoutOrder = ord; r.Visible = false
            r.Parent = body
            local h = r:FindFirstChild("Hint"); if h then h.Visible = false end
            local ic = r:FindFirstChild("Icon"); if ic then ic.Visible = false end
            return r
        end
        local function nameOf(r) return r:FindFirstChild("Name") end

        -- toggle wired LANGSUNG ke S[flag]
        local function toggle(flag, text, opts)
            opts = opts or {}
            local r = newRow()
            local nm = nameOf(r)
            if nm then nm.Text = text; nm.Position = UDim2.new(0, 16, 0.5, 0); nm.AnchorPoint = Vector2.new(0, 0.5)
                if opts.danger then nm.TextColor3 = Color3.fromRGB(185, 40, 45) end end
            local sw = r:FindFirstChild("Switch"); if sw then sw.Visible = true end
            local cur = S[flag] and true or false
            setSwitch(r, cur, opts.danger)
            r.MouseButton1Click:Connect(function()
                if (not cur) and opts.confirm then
                    -- nyalakan HARUS lewat konfirmasi DWYOR dulu (mis. 2x speed)
                    AC.confirmDWYOR(function()
                        S[flag] = true; cur = true; setSwitch(r, true, opts.danger)
                        if opts.side then pcall(opts.side, true) end
                        saveCfg(); refresh()
                    end)
                    return
                end
                S[flag] = not S[flag]; cur = S[flag] and true or false
                setSwitch(r, cur, opts.danger)
                if opts.side then pcall(opts.side, cur) end
                saveCfg(); refresh()
            end)
            syncers[#syncers + 1] = function()
                local v = S[flag] and true or false
                if v ~= cur then cur = v; setSwitch(r, v, opts.danger) end
            end
            return r
        end

        -- stepper Giant Size (−/+ di sisi kanan)
        local function stepper()
            local r = newRow()
            local sw = r:FindFirstChild("Switch"); if sw then sw.Visible = false end
            local nm = nameOf(r)
            if nm then nm.Text = "Giant Size"; nm.Position = UDim2.new(0, 16, 0.5, 0); nm.AnchorPoint = Vector2.new(0, 0.5) end
            local function mkBtn(x, txt)
                local b = Instance.new("TextButton")
                b.Size = UDim2.fromOffset(30, 30); b.AnchorPoint = Vector2.new(1, 0.5)
                b.Position = UDim2.new(1, x, 0.5, 0); b.Text = txt; b.TextSize = 20
                b.Font = Enum.Font.FredokaOne; b.TextColor3 = Color3.fromRGB(255, 255, 255)
                b.BackgroundColor3 = Color3.fromRGB(242, 146, 28); b.AutoButtonColor = true
                b.ZIndex = 3; b.Parent = r
                local c = Instance.new("UICorner", b); c.CornerRadius = UDim.new(0, 8)
                local s = Instance.new("UIStroke", b); s.Thickness = 2; s.Color = Color3.fromRGB(20, 20, 26)
                return b
            end
            local val = Instance.new("TextLabel")
            val.Size = UDim2.fromOffset(70, 30); val.AnchorPoint = Vector2.new(1, 0.5)
            val.Position = UDim2.new(1, -46, 0.5, 0); val.BackgroundTransparency = 1
            val.TextSize = 16; val.ZIndex = 3; val.TextXAlignment = Enum.TextXAlignment.Center
            -- ikut warna + font label game (teks baris game putih di latar gelap)
            val.Font = Enum.Font.FredokaOne; val.TextColor3 = Color3.fromRGB(255, 255, 255)
            if nm then val.TextColor3 = nm.TextColor3; pcall(function() val.FontFace = nm.FontFace end) end
            val.Parent = r
            local function paint() val.Text = "\xE2\x89\xA5 " .. tostring(S.giantMin) .. "%" end
            paint()
            local bMinus = mkBtn(-120, "-")
            local bPlus = mkBtn(-8, "+")
            bMinus.MouseButton1Click:Connect(function() S.giantMin = math.max(100, S.giantMin - 100); paint(); pcall(readStreamed); saveCfg(); refresh() end)
            bPlus.MouseButton1Click:Connect(function() S.giantMin = math.min(1000, S.giantMin + 100); paint(); pcall(readStreamed); saveCfg(); refresh() end)
            syncers[#syncers + 1] = paint
            return r
        end

        -- tombol aksi (Server Hop): label = Name, feedback lewat Name
        local function hopRow()
            local r = newRow()
            local sw = r:FindFirstChild("Switch"); if sw then sw.Visible = false end
            local nm = nameOf(r)
            if nm then nm.Text = HOP_LABEL; nm.Position = UDim2.new(0, 16, 0.5, 0); nm.AnchorPoint = Vector2.new(0, 0.5) end
            r.MouseButton1Click:Connect(function()
                if not firstScanDone or hopping then return end
                if nm then serverHop(function(t) nm.Text = t end) end
            end)
            -- loop label siap/scan (saat tdk hopping)
            task.spawn(function()
                while r.Parent do
                    if nm and not hopping then
                        if firstScanDone then
                            if nm.Text:sub(1, 7) == "Scannin" then nm.Text = HOP_LABEL end
                        else
                            local frac = math.clamp((os.clock() - (scanStartClock or os.clock())) / (INITIAL_SCAN_SECS or 6), 0, 1)
                            nm.Text = ("Scanning server... %d%%"):format(math.floor(frac * 100))
                        end
                    end
                    task.wait(0.2)
                end
            end)
            return r
        end

        -- kartu status (baca status.Text yg di-refresh script tiap 1 dtk)
        local function statusRow()
            local r = newRow()
            r.AutoButtonColor = false
            local sw = r:FindFirstChild("Switch"); if sw then sw.Visible = false end
            local nm = nameOf(r)
            if nm then
                nm.Position = UDim2.new(0, 16, 0, 6); nm.AnchorPoint = Vector2.new(0, 0)
                nm.Size = UDim2.new(1, -24, 1, -12); nm.TextWrapped = true
                nm.TextXAlignment = Enum.TextXAlignment.Left; nm.TextYAlignment = Enum.TextYAlignment.Top
                local tc = nm:FindFirstChildOfClass("UITextSizeConstraint"); if tc then tc.MaxTextSize = 13 end
            end
            r.Size = UDim2.new(1, -8, 0, TH + 24)
            task.spawn(function()
                while r.Parent do if nm then nm.Text = tostring(status.Text) end; task.wait(0.5) end
            end)
            return r
        end

        -- baris input Job ID: tempel Job ID dari sniper -> Join ke INSTANCE itu
        -- (TeleportToPlaceInstance), bukan server acak spt tombol Hop. Place = game ini
        -- otomatis, user cukup Job ID. Feedback lewat teks tombol Join.
        local function jobRow()
            local r = newRow()
            r.AutoButtonColor = false
            local sw = r:FindFirstChild("Switch"); if sw then sw.Visible = false end
            local nm = nameOf(r); if nm then nm.Visible = false end
            -- kotak input
            local tb = Instance.new("TextBox")
            tb.Size = UDim2.new(1, -92, 0, 34); tb.AnchorPoint = Vector2.new(0, 0.5)
            tb.Position = UDim2.new(0, 16, 0.5, 0)
            tb.BackgroundColor3 = Color3.fromRGB(28, 30, 40)
            tb.Text = ""; tb.PlaceholderText = "Job ID dari sniper..."
            tb.PlaceholderColor3 = Color3.fromRGB(150, 156, 168)
            tb.ClearTextOnFocus = false; tb.TextSize = 14; tb.TextXAlignment = Enum.TextXAlignment.Left
            tb.Font = Enum.Font.FredokaOne; tb.TextColor3 = Color3.fromRGB(255, 255, 255)
            tb.ZIndex = 3; tb.Parent = r
            if nm then pcall(function() tb.FontFace = nm.FontFace end) end
            local tbc = Instance.new("UICorner", tb); tbc.CornerRadius = UDim.new(0, 8)
            local tbs = Instance.new("UIStroke", tb); tbs.Thickness = 2; tbs.Color = Color3.fromRGB(20, 20, 26)
            local tbp = Instance.new("UIPadding", tb)
            tbp.PaddingLeft = UDim.new(0, 8); tbp.PaddingRight = UDim.new(0, 8)
            -- tombol Join
            local jb = Instance.new("TextButton")
            jb.Size = UDim2.fromOffset(60, 34); jb.AnchorPoint = Vector2.new(1, 0.5)
            jb.Position = UDim2.new(1, -10, 0.5, 0); jb.Text = "Join"; jb.TextSize = 16
            jb.Font = Enum.Font.FredokaOne; jb.TextColor3 = Color3.fromRGB(255, 255, 255)
            jb.BackgroundColor3 = Color3.fromRGB(56, 160, 90); jb.AutoButtonColor = true
            jb.ZIndex = 3; jb.Parent = r
            local jbc = Instance.new("UICorner", jb); jbc.CornerRadius = UDim.new(0, 8)
            local jbs = Instance.new("UIStroke", jb); jbs.Thickness = 2; jbs.Color = Color3.fromRGB(20, 20, 26)
            local busy = false
            local function flash(t) jb.Text = t; task.delay(2.5, function() if not busy then jb.Text = "Join" end end) end
            local function go()
                if hopping or busy then return end
                local jid, extracted = extractJobId(tb.Text)
                if jid == "" then flash("kosong"); return end
                if extracted then tb.Text = jid end
                if jid == game.JobId then flash("server ini"); return end
                busy = true; jb.Text = "Join..."
                local ok = pcall(function() TeleportService:TeleportToPlaceInstance(game.PlaceId, jid, LP) end)
                if not ok then busy = false; flash("gagal") end
            end
            jb.MouseButton1Click:Connect(go)
            tb.FocusLost:Connect(function(enter) if enter then go() end end)
            return r
        end

        -- ===== bangun kontrol per tab =====
        local espRows = {
            toggle("espOn", "Fruit ESP"),
            -- Glow: chams tembus dinding pada pohon + buahnya (target rare). OFF -> buang
            -- semua Highlight sekarang juga (tak nunggu loop). State sama dgn panel driver.
            toggle("glow", "Glow", { side = function(on) if not on then pcall(AC.clearAllGlow) end end }),
            toggle("deepScan", "Deep Scan"),
            toggle("mut", "Rare Mutation"),
            toggle("giant", "Giant Fruit"),
            stepper(),
        }
        -- Tab "Join": Server Hop + tempel Job ID dari sniper + kartu status. Dipisah ke tab sendiri
        -- & ditaruh PALING KIRI + jadi tab default (showTab di bawah) -> alur sniper (dapat Job ID ->
        -- Join) langsung kelihatan pas script dijalankan, tanpa harus scroll ke dasar tab ESP dulu.
        local joinRows = {
            hopRow(),
            jobRow(),
            statusRow(),
        }
        local autoRows = {
            toggle("autoRare", "Auto Chop: Rare"),
            toggle("autoFarm", "Auto Chop: Farm", { side = function() AC.farmList = nil end }),
            toggle("autoChoco", "Auto Chop: Chocolate", { side = function() AC.chocoList = nil end }),
            toggle("autoSnowy", "Auto Chop: Snowy", { side = function() AC.snowyList = nil end }),
            toggle("chocoHop", "Chocolate: Hop when empty"),
            toggle("autoSpin", "Auto Spin (free wheel)"),
        }
        local miscRows = {
            toggle("antiHit", "Anti-hit (swerve)"),
            toggle("antiAfk", "Anti-AFK"),
            toggle("risk", "Risk: phase obstacles", { danger = true }),
            toggle("warn2x", "2x Speed (blatant)", { danger = true, confirm = true }),
        }

        -- ===== tab: relabel + tata ulang + tampil/sembunyi =====
        -- Tab "Join" = repurpose frame native "Alerts" (tak terpakai) biar gaya tab 100% native.
        local function tabLabel(fn, txt)
            local t = win:FindFirstChild(fn); local l = t and t:FindFirstChild("Text", true)
            if l then l.Text = txt end
        end
        tabLabel("Alerts", "Join"); tabLabel("Graphics", "ESP"); tabLabel("Game", "Auto"); tabLabel("Pets", "Misc")
        -- Tata ulang dari kiri: Join, ESP, Auto, Misc (lebar seragam 81, jarak 8). Tab native pakai
        -- posisi ABSOLUT (bukan UIListLayout) -> set manual. Graphics asalnya 104 (label "Graphics")
        -- dikecilkan jadi 81 ("ESP" muat). Y tetap 62.
        local function tabPos(fn, x)
            local t = win:FindFirstChild(fn)
            if t then t.Position = UDim2.fromOffset(x, 62); t.Size = UDim2.fromOffset(81, 38) end
        end
        tabPos("Alerts", 10); tabPos("Graphics", 99); tabPos("Game", 188); tabPos("Pets", 277)
        -- Sembunyikan tab sisa (Stats) + SEMUA hit-button native (klik lewat overlay XuanTabHit).
        -- Hit-button native tak ikut dipindah; kalau dibiarkan jadi orphan di posisi lama & bisa nyangkut klik.
        for _, n in ipairs({ "Stats", "StatsHit", "GraphicsHit", "GameHit", "PetsHit", "AlertsHit" }) do
            local e = win:FindFirstChild(n); if e then e.Visible = false end
        end
        local TAB = { Alerts = joinRows, Graphics = espRows, Game = autoRows, Pets = miscRows }
        local function setActive(fn)
            for _, k in ipairs({ "Alerts", "Graphics", "Game", "Pets" }) do
                local t = win:FindFirstChild(k); local l = t and t:FindFirstChild("Text", true)
                if l then l.TextTransparency = (k == fn) and 0 or 0.45 end
            end
        end
        local function showTab(fn)
            for k, set in pairs(TAB) do
                local v = (k == fn)
                for _, r in ipairs(set) do if r then r.Visible = v end end
            end
            setActive(fn)
            body.CanvasPosition = Vector2.new(0, 0)
        end
        local function wireTab(fn)
            local frame = win:FindFirstChild(fn); if not frame then return end
            local ov = Instance.new("TextButton")
            ov.Name = "XuanTabHit"; ov.Text = ""; ov.BackgroundTransparency = 1
            ov.Size = UDim2.fromScale(1, 1); ov.ZIndex = 50; ov.Parent = frame
            ov.MouseButton1Click:Connect(function() showTab(fn) end)
        end
        wireTab("Alerts"); wireTab("Graphics"); wireTab("Game"); wireTab("Pets")

        -- syncer loop (pantulkan perubahan S dari luar)
        task.spawn(function()
            while xg.Parent do for _, f in ipairs(syncers) do pcall(f) end; task.wait(1) end
        end)

        -- ===== close -> sembunyi + tombol apung =====
        local function hideHub() win.Visible = false; if xg:FindFirstChild("Fab") then xg.Fab.Visible = true end end
        -- tombol buka-lagi: CLONE tombol Shop asli game (gaya 100% sama), recolor BIRU,
        -- hide icon shop, relabel "Xuan", taruh TEPAT di atas tombol Shop & ikut resize.
        -- Fallback pill biru sederhana kalau tombol Shop tak ketemu (game lain/HUD beda).
        local shopBtn; pcall(function() shopBtn = LP.PlayerGui.SideMenu.Column.Shop.Button end)
        local fab
        if shopBtn then
            fab = shopBtn:Clone()
            for _, d in ipairs(fab:GetDescendants()) do if d:IsA("LuaSourceContainer") then d:Destroy() end end
            fab.Name = "Fab"; fab.Visible = false; fab.Active = true; fab.AutoButtonColor = true
            fab.BackgroundColor3 = Color3.fromRGB(25, 80, 160) -- dasar/outline biru tua
            local face = fab:FindFirstChild("Face", true); if face then face.BackgroundColor3 = Color3.fromRGB(70, 160, 240) end
            local sq = fab:FindFirstChild("Squares", true); if sq then sq.ImageColor3 = Color3.fromRGB(70, 150, 220) end
            local lt = fab:FindFirstChild("Light", true); if lt then lt.ImageColor3 = Color3.fromRGB(165, 205, 250) end
            local pic = fab:FindFirstChild("Picture", true); if pic then pic.Visible = false end
            local icn = fab:FindFirstChild("Icon", true); if icn then icn.Visible = false end
            local gph = fab:FindFirstChild("GamepadHint", true); if gph then gph.Visible = false end
            local txt = fab:FindFirstChild("Text", true); if txt then txt.Text = "Xuan" end
            fab.Parent = xg
            local GuiSvc = game:GetService("GuiService")
            local function placeFab()
                if not shopBtn.Parent then return end
                local p, s = shopBtn.AbsolutePosition, shopBtn.AbsoluteSize
                -- xg IgnoreGuiInset=true -> AbsolutePosition = offset - inset. Shop.AbsolutePosition
                -- sudah koordinat layar nyata, jadi tambahkan inset balik agar benar-benar sejajar.
                local gi = GuiSvc:GetGuiInset()
                fab.Size = UDim2.fromOffset(s.X, s.Y)
                fab.Position = UDim2.fromOffset(p.X + gi.X, (p.Y - s.Y - 8) + gi.Y) -- 8px di atas Shop
            end
            placeFab()
            task.spawn(function() while xg.Parent do placeFab(); task.wait(1) end end)
        else
            fab = Instance.new("TextButton")
            fab.Name = "Fab"; fab.Text = "Xuan"; fab.Font = Enum.Font.FredokaOne; fab.TextSize = 18
            fab.AutoButtonColor = true; fab.Visible = false
            fab.Size = UDim2.fromOffset(84, 40); fab.Position = UDim2.fromOffset(16, 120)
            fab.BackgroundColor3 = Color3.fromRGB(72, 148, 235); fab.TextColor3 = Color3.fromRGB(255, 255, 255); fab.Parent = xg
            Instance.new("UICorner", fab).CornerRadius = UDim.new(0, 12)
            local fsk = Instance.new("UIStroke", fab); fsk.Thickness = 3; fsk.Color = Color3.fromRGB(20, 20, 26)
        end
        local closeBtn = win:FindFirstChild("Header"); closeBtn = closeBtn and closeBtn:FindFirstChild("Close")
        closeBtn = closeBtn and (closeBtn:FindFirstChild("Button") or (closeBtn:IsA("GuiButton") and closeBtn))
        if closeBtn and closeBtn:IsA("GuiButton") then closeBtn.MouseButton1Click:Connect(hideHub) end
        fab.MouseButton1Click:Connect(function() win.Visible = true; fab.Visible = false end)

        -- ===== drag via header =====
        local hdr = win:FindFirstChild("Header")
        if hdr then
            local drag, ds, sp
            hdr.InputBegan:Connect(function(i)
                if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
                    drag = true; ds = i.Position; sp = win.Position
                end
            end)
            UIS.InputEnded:Connect(function(i)
                if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then drag = false end
            end)
            UIS.InputChanged:Connect(function(i)
                if drag and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
                    local d = i.Position - ds
                    win.Position = UDim2.new(sp.X.Scale, sp.X.Offset + d.X, sp.Y.Scale, sp.Y.Offset + d.Y)
                end
            end)
        end

        showTab("Alerts") -- tab Join (paling kiri) muncul pertama saat script dijalankan
        pcall(function() if gui then gui.Enabled = false end end) -- sembunyikan GUI lama; logikanya tetap jalan di belakang
        print("[Xuan Hub] ESP panel aktif (clone UI game)")
end
pcall(AC.buildHub) -- build pertama (perilaku sama spt dulu: langsung dibangun sekali di start)

-- Watchdog: jaga container & panel selalu ADA, tanpa mematikan loop logika (itu sudah anti-mati
-- via AC.alive). (1) rehome markerGui & gui kalau ter-orphan -> instance SAMA, upvalue loop utuh,
-- markers + loop pulih tanpa rebuild. (2) Kalau panel XuanHub hilang TOTAL (CoreGui diwipe game),
-- bangun ULANG dari nol lewat AC.buildHub, tapi hanya SAAT lingkungan sudah FULL (PlayerGui +
-- SettingsMenu siap) -- user: "rebuild pas udah full". Auto chop sendiri tak menunggu watchdog ini.
task.spawn(function()
    task.wait(2)
    while AC.alive() do
        pcall(function()
            AC.rehome(markerGui)
            AC.rehome(gui)
            local host = (gethui and gethui()) or game:GetService("CoreGui")
            local hub = (host and host:FindFirstChild("XuanHub"))
                or game:GetService("CoreGui"):FindFirstChild("XuanHub")
            if (not hub) and type(AC.buildHub) == "function" then
                local pg = LP:FindFirstChild("PlayerGui")
                if pg and pg:FindFirstChild("SettingsMenu") then pcall(AC.buildHub) end
            end
        end)
        task.wait(3)
    end
end)

-- ============================================================================
-- SNIPE WINDOW (jendela TERPISAH + tombol native di samping "Base")
-- ============================================================================
-- Snipe = GUI SENDIRI (bukan tab sempit di panel ESP). Prinsip sama XuanHub: JANGAN bikin window
-- dari nol -> KLON window setelan asli game (SettingsMenu.Group.Window) biar tampilan 100% native
-- (header candy, Title, tombol Close X, stroke, Studs) & otomatis "nyatu". Tab native disembunyikan,
-- SettingsPage dipakai jadi area isi: dibelah dua -> kiri filter buah mutasi, kanan daftar server.
-- Tiap baris (buah & server) = KLON baris native (template "Music") -> card/corner/stroke native.
-- Filter buah = PILIH (highlight), BUKAN switch on/off. Server: jumlah pemain, Job ID, countdown
-- reset, buah, + tombol Join (TeleportToPlaceInstance). Pembuka = KLON tombol "Base" game.
-- Window FIXED di tengah (tak bisa digeser, spt UI Shop) & seukuran UI Shop (~50% viewport).
-- DATA ASLI dari frame /snipelist?key=... (gate server-side). Key = S.snipeKey (device, lewat SNP).
-- SNP.onData -> SNW.ingest tiap fetch. Semua dibungkus 1 tabel SNW biar chunk utama tak nambah local.
local SNW = { sel = nil, fruitBtns = {}, serverRows = {}, servers = {}, open = false, min = false, unlocked = false, loading = false }

-- Opsi filter (chip kiri) = mutasi RARE yg dipantau (sama MUT di atas). "Semua" ditambah otomatis.
-- Frame TIDAK kirim array mutasi; mutasi dibaca dari `label` server (mis. "Divine Golden Pepper").
SNW.fruits = { "Divine", "Astral", "Glitched", "Nebula", "Candy Cane" }

-- Ambang BASI: entri dianggap sudah lewat (buah diambil / sumber relay keluar server) kalau
-- `age` (detik sejak frame terakhir di-refresh relay) > ini -> disembunyikan dari daftar. Sumber
-- relay nyegerin tiap <~30 dtk selama buah masih ada, jadi entri HIDUP age-nya kecil; begitu buah
-- diambil, refresh berhenti & age naik. 45 < TTL frame (70) -> buang entri "nyangkut" lebih cepat
-- tanpa false-hide yg hidup. Dasar keluhan: entri tetap tampil padahal buah sudah diambil.
SNW.FRESH_MAX = 45

-- Chip = multi on/off (S.huntMut + S.huntBig), dipakai utk DUA hal: filter tampil server + target
-- mana yg DIBURU auto hunt. "Semua" = semua mutasi ON *dan* Big ON (benar2 semua).
function SNW.allHunt()
    for _, m in ipairs(SNW.fruits) do if not (S.huntMut and S.huntMut[m]) then return false end end
    return S.huntBig == true
end
-- Server lolos filter kalau "Semua", atau salah satu mutasinya diburu, atau (Big ON & server giant
-- 1000%). Giant 1000% = SIZE di label ("+1000%"), bukan mutasi -> dicek lewat s.big.
function SNW.huntMatch(s)
    if SNW.allHunt() then return true end
    for _, f in ipairs(s.fruits or {}) do if S.huntMut and S.huntMut[f] then return true end end
    if S.huntBig and s.big then return true end
    return false
end

-- Map 1 server mentah dari frame -> bentuk window.
--  reset: frame kirim STRING "M:SS" (timer "New trees"); dukung juga angka detik / epoch.
--  fruits: diturunkan dari `label` (cocokkan nama mutasi), karena frame tak kirim array.
function SNW.mapServer(raw)
    local label = tostring(raw.label or "")
    local resetIn
    local rv = raw.reset or raw.resetIn or raw.resetAt
    if type(rv) == "string" then
        local mm, ss = rv:match("^(%d+):(%d+)$")
        if mm then resetIn = tonumber(mm) * 60 + tonumber(ss) else resetIn = tonumber(rv) end
    elseif tonumber(rv) then
        local n = tonumber(rv); resetIn = (n > 100000) and (n - os.time()) or n
    end
    local muts = {}
    for _, m in ipairs(SNW.fruits) do if label:find(m, 1, true) then muts[#muts + 1] = m end end
    -- Size diturunkan dari label "+NNNN%" (monitor relay giant >=1000). big = ada size 1000%+.
    local bigPct = tonumber(label:match("(%d+)%%"))
    return {
        players = tonumber(raw.players) or 0, max = tonumber(raw.max) or 0,
        jobId = raw.jobId, placeId = raw.placeId or game.PlaceId,
        resetIn = resetIn, fruits = muts, label = label,
        bigPct = bigPct, big = (bigPct ~= nil and bigPct >= 1000) or false,
        age = tonumber(raw.age), -- dtk sejak relay terakhir nyegerin; dipakai filter BASI
    }
end
-- Terima data mentah dari SNP.fetch -> isi SNW.servers + render (kalau window kebuka).
function SNW.ingest(raw)
    local list = {}
    if type(raw) == "table" then for _, s in ipairs(raw) do list[#list + 1] = SNW.mapServer(s) end end
    SNW.servers = list; SNW.unlocked = true
    AC.snipeServers = list -- feed Auto Hunt (AC.huntHop baca ini; dibutuhkan walau window ketutup)
    if SNW.open and not SNW.min then SNW.renderServers() end
end
-- Ambil data (lewat SNP.fetch -> memicu SNP.onData -> SNW.ingest). Key dari device (S.snipeKey).
function SNW.doFetch(silent)
    if SNW.loading then return end
    local key = S.snipeKey
    if key == nil or key == "" then if SNW.setLock then SNW.setLock(true, "Masukkan key") end; return end
    SNW.loading = true
    task.spawn(function()
        local res = SNP.fetch(key)
        SNW.loading = false
        if res == "ok" then
            if SNW.setLock then SNW.setLock(false) end
        elseif res == "badkey" then
            SNW.unlocked = false; if SNW.setLock then SNW.setLock(true, "Key salah") end
        elseif not silent and SNW.setLock then SNW.setLock(true, "Gagal nyambung, coba lagi") end
    end)
end

SNW.font = Font.new("rbxasset://fonts/families/FredokaOne.json") -- font asli game Chop a Tree
function SNW.shortJob(j) j = tostring(j); return (#j > 16) and (j:sub(1, 13) .. "...") or j end
function SNW.fmtTime(sec) sec = math.max(0, math.floor(sec)); return ("reset %d:%02d"):format(math.floor(sec / 60), sec % 60) end

-- Skala window: SEUKURAN UI Shop game (~50% viewport, Shop di PC = 1290x705 ~ scale 1.5).
-- Shop/menu besar game pakai scale lebih besar dari menu setelan (1.0), jadi basisnya fraksi
-- viewport, BUKAN UIScale settings. Tetap responsif: di HP otomatis mengecil. base 880x520.
function SNW.fit()
    if not SNW.win or not SNW.scale then return end
    local s = 1.3
    local cam = workspace.CurrentCamera
    if cam then
        local vp = cam.ViewportSize
        if vp.X > 10 and vp.Y > 10 then s = math.min(vp.X * 0.52 / 880, vp.Y * 0.54 / 520) end
    end
    SNW.scale.Scale = math.clamp(s, 0.45, 1.7)
end

-- Chip = multi on/off: baris aktif di-highlight hijau candy (teks gelap), sisanya kartu gelap native.
-- "__all__" = Semua, "__big__" = size 1000%+ (S.huntBig), lainnya = nama mutasi (S.huntMut).
function SNW.highlight()
    for _, r in ipairs(SNW.fruitBtns) do
        local fr = r:GetAttribute("fruit")
        local on
        if fr == "__all__" then on = SNW.allHunt()
        elseif fr == "__big__" then on = S.huntBig == true
        else on = (S.huntMut and S.huntMut[fr] == true) end
        r.BackgroundColor3 = on and Color3.fromRGB(120, 210, 70) or Color3.fromRGB(34, 36, 44)
        local nm = r:FindFirstChild("Name")
        if nm then nm.TextColor3 = on and Color3.fromRGB(22, 44, 12) or Color3.fromRGB(235, 235, 240) end
        local st = r:FindFirstChildOfClass("UIStroke")
        if st then st.Color = on and Color3.fromRGB(60, 130, 30) or Color3.fromRGB(20, 20, 26) end
    end
end

-- Baris buah = KLON kartu native (template Music), TANPA switch: Name = nama buah (tengah), klik = pilih.
function SNW.renderFruits()
    for _, b in ipairs(SNW.fruitBtns) do b:Destroy() end
    SNW.fruitBtns = {}
    if not SNW.rowTpl then return end
    local function addRow(label, val, order)
        local r = SNW.rowTpl:Clone()
        r.Name = "Fruit_" .. tostring(order); r.LayoutOrder = order
        -- AutoButtonColor OFF: tint hover/press bawaan bikin warna hijau/gelap kita "aneh" saat
        -- di-hover/klik (dilapis tint). Kita yg atur warna ON/OFF sendiri lewat highlight().
        r.Size = UDim2.new(1, -6, 0, 44); r.Visible = true; r.AutoButtonColor = false
        local ic = r:FindFirstChild("Icon"); if ic then ic.Visible = false end
        local hn = r:FindFirstChild("Hint"); if hn then hn.Visible = false end
        local sw = r:FindFirstChild("Switch"); if sw then sw.Visible = false end -- PILIH, bukan toggle
        local nm = r:FindFirstChild("Name")
        if nm then
            nm.Visible = true; nm.Text = label
            nm.Position = UDim2.fromScale(0.5, 0.5); nm.AnchorPoint = Vector2.new(0.5, 0.5)
            nm.Size = UDim2.new(1, -16, 0, 40); nm.TextXAlignment = Enum.TextXAlignment.Center
        end
        r:SetAttribute("fruit", val)
        r.Parent = SNW.fruitList
        r.MouseButton1Click:Connect(function()
            if val == "__all__" then
                -- "Semua": belum semua ON -> nyalakan semua (mutasi + Big); sudah semua ON -> matikan semua.
                local turnOn = not SNW.allHunt()
                for _, m in ipairs(SNW.fruits) do S.huntMut[m] = turnOn end
                S.huntBig = turnOn
            elseif val == "__big__" then
                S.huntBig = not (S.huntBig == true)
            else
                S.huntMut[val] = not (S.huntMut[val] == true)
            end
            saveCfg(); SNW.highlight(); SNW.renderServers()
        end)
        SNW.fruitBtns[#SNW.fruitBtns + 1] = r
    end
    addRow("Semua", "__all__", 0)
    for i, f in ipairs(SNW.fruits) do addRow(f, f, i) end
    addRow("Big (1000%+)", "__big__", #SNW.fruits + 1) -- size 1000%+ = target buru tersendiri (bukan mutasi)
    SNW.highlight()
end

-- Baris server = KLON card native (sembunyikan Name/Switch/Icon/Hint, isi label custom):
-- atas = label pohon (mutasi+buah+stage, diwarnai per-mutasi) + countdown reset di kanan,
-- bawah = jumlah pemain + Job ID. Tombol Join di kanan.
function SNW.renderServers()
    for _, r in ipairs(SNW.serverRows) do r.frame:Destroy() end
    SNW.serverRows = {}
    if not SNW.rowTpl then return end
    local nmFont; pcall(function() nmFont = SNW.rowTpl:FindFirstChild("Name").FontFace end)
    local function lbl(parent, txt, x, y, w, sz, col)
        local l = Instance.new("TextLabel")
        l.BackgroundTransparency = 1; l.Position = UDim2.fromScale(x, y); l.Size = UDim2.new(w, 0, 0, sz + 4)
        l.Text = txt; l.TextSize = sz; l.TextColor3 = col; l.TextXAlignment = Enum.TextXAlignment.Left
        l.TextYAlignment = Enum.TextYAlignment.Center; l.ZIndex = 3
        if nmFont then l.FontFace = nmFont else l.Font = Enum.Font.FredokaOne end
        l.Parent = parent; return l
    end
    local shown = 0
    for i, s in ipairs(SNW.servers) do
        -- Buang entri BASI: age > FRESH_MAX = relay berhenti nyegerin (buah sudah diambil / relay
        -- keluar server). Ini yg bikin entri "nyangkut" padahal buahnya sudah diambil orang.
        if s.age and s.age > SNW.FRESH_MAX then continue end
        -- Filter chip multi-select (S.huntMut): "Semua" tampil semua, selain itu cocokkan mutasi.
        local pass = SNW.huntMatch(s)
        if pass then
            shown = shown + 1
            local r = SNW.rowTpl:Clone()
            r.Name = "Srv_" .. i; r.LayoutOrder = i
            r.Size = UDim2.new(1, -8, 0, 64); r.Visible = true; r.AutoButtonColor = false
            for _, n in ipairs({ "Icon", "Name", "Switch", "Hint" }) do local e = r:FindFirstChild(n); if e then e.Visible = false end end
            -- label pohon diwarnai per mutasi (MUT_COLOR, dari Config game) biar nyambung ESP
            local mutCol = Color3.fromRGB(250, 245, 235)
            if s.fruits and s.fruits[1] and MUT_COLOR[s.fruits[1]] then mutCol = MUT_COLOR[s.fruits[1]] end
            local top = lbl(r, (s.label ~= "" and s.label) or "(server)", 0.045, 0.16, 0.58, 15, mutCol)
            top.TextTruncate = Enum.TextTruncate.AtEnd
            local cd = lbl(r, s.resetIn and SNW.fmtTime(s.resetIn) or "", 0.63, 0.16, 0.22, 14, Color3.fromRGB(250, 210, 120))
            local sub = lbl(r, ("%d/%d players   %s"):format(s.players or 0, s.max or 0, SNW.shortJob(s.jobId)), 0.045, 0.60, 0.80, 12, Color3.fromRGB(190, 185, 175))
            sub.TextTruncate = Enum.TextTruncate.AtEnd
            -- tombol Join gaya native hijau (sama spt jobRow Xuan): corner 8 + stroke gelap tebal
            local jb = Instance.new("TextButton")
            jb.AnchorPoint = Vector2.new(1, 0.5); jb.Position = UDim2.new(1, -10, 0.5, 0); jb.Size = UDim2.fromOffset(58, 36)
            jb.Text = "Join"; jb.TextSize = 15; jb.Font = Enum.Font.FredokaOne; jb.TextColor3 = Color3.fromRGB(255, 255, 255)
            jb.BackgroundColor3 = Color3.fromRGB(56, 160, 90); jb.AutoButtonColor = true; jb.ZIndex = 4; jb.Parent = r
            Instance.new("UICorner", jb).CornerRadius = UDim.new(0, 8)
            local js = Instance.new("UIStroke", jb); js.Thickness = 2; js.Color = Color3.fromRGB(20, 20, 26)
            jb.MouseButton1Click:Connect(function() SNP.join(jb, s.placeId, s.jobId) end) -- reuse Join yg sudah ada
            r.Parent = SNW.list
            SNW.serverRows[#SNW.serverRows + 1] = { frame = r, cd = cd, data = s }
        end
    end
    if SNW.empty then SNW.empty.Visible = (shown == 0) end
end

function SNW.toggle(force)
    if not SNW.win then return end
    if force == nil then SNW.open = not SNW.open else SNW.open = force and true or false end
    SNW.win.Visible = SNW.open
    if SNW.open then
        SNW.renderServers()
        -- buka -> refresh data (kalau sudah unlock); kalau belum, overlay key sudah tampil
        if S.snipeKey and S.snipeKey ~= "" then SNW.doFetch(true) end
    end
end

function SNW.toggleMin()
    SNW.min = not SNW.min
    if SNW.body then SNW.body.Visible = not SNW.min end
    if SNW.win then SNW.win.Size = SNW.min and UDim2.fromOffset(880, 52) or UDim2.fromOffset(880, 520) end
    if SNW.minGlyph then SNW.minGlyph.Text = SNW.min and "+" or "\xE2\x80\x93" end
end

-- Judul kolom kecil (dipakai kiri "Buah Mutasi" & kanan "Server"), font native.
function SNW.colTitle(parent, txt, x, w)
    local l = Instance.new("TextLabel")
    l.BackgroundTransparency = 1; l.Position = UDim2.fromScale(x, 0); l.Size = UDim2.new(w, 0, 0, 20)
    l.Text = txt; l.TextSize = 14; l.TextColor3 = Color3.fromRGB(235, 210, 160)
    l.TextXAlignment = Enum.TextXAlignment.Left; l.Font = Enum.Font.FredokaOne
    if SNW.rowTpl then pcall(function() l.FontFace = SNW.rowTpl:FindFirstChild("Name").FontFace end) end
    l.Parent = parent; return l
end

-- Tampil/sembunyi overlay key + pesan error. Data TIDAK masuk sebelum key benar (gate server-side).
function SNW.setLock(show, msg)
    if not SNW.lock then return end
    SNW.lock.Visible = show and true or false
    if SNW.lockErr then SNW.lockErr.Text = msg or "" end
end

function SNW.build()
    -- KLON window setelan asli game (resep sama AC.buildHub) -> tampilan 100% native.
    local okTpl, sm = pcall(function() return LP:WaitForChild("PlayerGui"):WaitForChild("SettingsMenu", 5) end)
    local src = okTpl and sm and sm:FindFirstChild("Group")
    src = src and src:FindFirstChild("Window")
    if not src then SNW.failed = true; return end -- game lain / template hilang

    local host = (gethui and gethui()) or game:GetService("CoreGui")
    pcall(function() local o = host:FindFirstChild("MozeSnipeUI"); if o then o:Destroy() end end)
    local g = Instance.new("ScreenGui")
    g.Name = "MozeSnipeUI"; g.ResetOnSpawn = false; g.IgnoreGuiInset = true
    g.DisplayOrder = 1000; g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    pcall(function() if typeof(syn) == "table" and syn.protect_gui then syn.protect_gui(g) end end)
    g.Parent = host; if not g.Parent then g.Parent = game:GetService("CoreGui") end
    SNW.gui = g

    local win = src:Clone()
    for _, d in ipairs(win:GetDescendants()) do if d:IsA("LuaSourceContainer") then d:Destroy() end end
    win.Parent = g; win.Visible = false; win.Active = true
    -- FIXED di tengah (TIDAK bisa digeser, spt UI Shop game) -> tak ada drag handler.
    win.AnchorPoint = Vector2.new(0.5, 0.5); win.Position = UDim2.fromScale(0.5, 0.5)
    win.Size = UDim2.fromOffset(880, 520) -- seukuran UI Shop (Shop base 860x470); landscape ~1.7:1
    pcall(function() win.Header.Title.Text = "Snipe" end)
    SNW.win = win
    SNW.scale = win:FindFirstChildWhichIsA("UIScale") or Instance.new("UIScale")
    SNW.scale.Parent = win

    -- JAGA tetap tampil saat open: game menyembunyikan UI-nya pas masuk stage/zona (window Snipe
    -- ikut hilang -- user mau tetap kelihatan). Re-assert lewat SINYAL (instan, tanpa kedip/poll).
    -- toggle(false) set SNW.open=false SEBELUM Visible=false, jadi nutup manual tetap jalan.
    g:GetPropertyChangedSignal("Enabled"):Connect(function()
        if SNW.open and not g.Enabled then g.Enabled = true end
    end)
    win:GetPropertyChangedSignal("Visible"):Connect(function()
        if SNW.open and not SNW.min and not win.Visible then win.Visible = true end
    end)

    -- tab native (Graphics/Game/Pets/Alerts/Stats) tak dipakai di Snipe -> sembunyikan
    for _, n in ipairs({ "Graphics", "Game", "Pets", "Alerts", "Stats",
        "GraphicsHit", "GameHit", "PetsHit", "AlertsHit", "StatsHit" }) do
        local c = win:FindFirstChild(n); if c then c.Visible = false end
    end

    -- Close native (X di header) -> tutup window
    pcall(function() win.Header.Close.Button.MouseButton1Click:Connect(function() SNW.toggle(false) end) end)
    -- Minimize: KLON frame Close native, geser kiri, ganti glyph "X" -> "-" (tampilan 100% native)
    pcall(function()
        local mn = win.Header.Close:Clone(); mn.Name = "MozeMin"
        mn.Position = UDim2.new(mn.Position.X.Scale, mn.Position.X.Offset - 44, mn.Position.Y.Scale, mn.Position.Y.Offset)
        local xl = mn:FindFirstChild("X", true)
        if xl then xl.Text = "\xE2\x80\x93"; SNW.minGlyph = xl end
        mn.Parent = win.Header
        local b = mn:FindFirstChildWhichIsA("TextButton", true)
        if b then b.MouseButton1Click:Connect(function() SNW.toggleMin() end) end
    end)

    -- Area isi = SettingsPage (ikut resize window: size scale, height {1,-108}). Naikkan sedikit
    -- (reclaim band tab yg disembunyikan) biar daftar lebih lega.
    local page = win:FindFirstChild("SettingsPage")
    if not page then SNW.failed = true; return end
    page.Visible = true
    page.Position = UDim2.new(0, 0, 0, 60); page.Size = UDim2.new(1, 0, 1, -68)
    SNW.body = page

    -- template baris native (card/corner/stroke/switch), lalu buang semua baris asli
    local tpl = page:FindFirstChild("Music") or page:FindFirstChildWhichIsA("TextButton")
    if not tpl then SNW.failed = true; return end
    SNW.rowTpl = tpl:Clone()
    for _, c in ipairs(page:GetChildren()) do if c:IsA("TextButton") then c:Destroy() end end

    -- kiri: filter buah mutasi (~28% lebar) -> dibungkus panel ber-background (corner+stroke native)
    -- biar "cantik" & nyatu sama game, bukan transparan nembus. Tinggi dipangkas (0.74) buat ruang
    -- tombol Auto Hunt di bawahnya.
    SNW.colTitle(page, "Buah Mutasi", 0.02, 0.28)
    SNW.fruitList = Instance.new("ScrollingFrame")
    SNW.fruitList.Name = "FruitPanel"; SNW.fruitList.BorderSizePixel = 0
    SNW.fruitList.BackgroundColor3 = Color3.fromRGB(26, 28, 36); SNW.fruitList.BackgroundTransparency = 0.1
    SNW.fruitList.Position = UDim2.fromScale(0.02, 0.08); SNW.fruitList.Size = UDim2.fromScale(0.28, 0.74)
    SNW.fruitList.ScrollBarThickness = 4; SNW.fruitList.CanvasSize = UDim2.new()
    SNW.fruitList.AutomaticCanvasSize = Enum.AutomaticSize.Y; SNW.fruitList.Active = true; SNW.fruitList.Parent = page
    Instance.new("UICorner", SNW.fruitList).CornerRadius = UDim.new(0, 10)
    local fls = Instance.new("UIStroke", SNW.fruitList); fls.Thickness = 2; fls.Color = Color3.fromRGB(14, 16, 22); fls.Transparency = 0.1
    local flp = Instance.new("UIPadding", SNW.fruitList)
    flp.PaddingTop = UDim.new(0, 8); flp.PaddingBottom = UDim.new(0, 8); flp.PaddingLeft = UDim.new(0, 6); flp.PaddingRight = UDim.new(0, 6)
    local fl = Instance.new("UIListLayout"); fl.Padding = UDim.new(0, 6)
    fl.SortOrder = Enum.SortOrder.LayoutOrder; fl.HorizontalAlignment = Enum.HorizontalAlignment.Center; fl.Parent = SNW.fruitList

    -- Tombol Auto Hunt (bawah kolom kiri). Hop ke server sniped (mutasi terpilih di chip) lalu chop
    -- rare di sana, berulang. RISIKO (teleport beruntun) -> DWYOR saat dinyalakan + default OFF.
    SNW.huntBtn = Instance.new("TextButton")
    SNW.huntBtn.Name = "AutoHuntBtn"; SNW.huntBtn.Position = UDim2.fromScale(0.02, 0.85); SNW.huntBtn.Size = UDim2.fromScale(0.28, 0.11)
    SNW.huntBtn.Font = Enum.Font.FredokaOne; SNW.huntBtn.TextSize = 18; SNW.huntBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    SNW.huntBtn.AutoButtonColor = true; SNW.huntBtn.BorderSizePixel = 0; SNW.huntBtn.Parent = page
    Instance.new("UICorner", SNW.huntBtn).CornerRadius = UDim.new(0, 10)
    local hbs = Instance.new("UIStroke", SNW.huntBtn); hbs.Thickness = 2.5; hbs.Color = Color3.fromRGB(14, 16, 22)
    function SNW.paintHunt()
        if not SNW.huntBtn then return end
        local on = S.autoHunt == true
        SNW.huntBtn.Text = on and "Auto Hunt: ON" or "Auto Hunt: OFF"
        SNW.huntBtn.BackgroundColor3 = on and Color3.fromRGB(70, 180, 70) or Color3.fromRGB(70, 74, 86)
    end
    SNW.paintHunt()
    SNW.huntBtn.MouseButton1Click:Connect(function()
        if not S.autoHunt then
            AC.confirmDWYOR(function() S.autoHunt = true; saveCfg(); SNW.paintHunt() end,
                "Auto Hunt pindah-pindah server sendiri (teleport) & chop buah mutasi otomatis.\nTeleport beruntun bisa kena rate-limit / deteksi.\nDo With Your Own Risk.\n\nNyalakan?")
        else
            S.autoHunt = false; saveCfg(); SNW.paintHunt()
        end
    end)

    -- kanan: daftar server (~66% lebar) -> panel ber-background senada kolom kiri (biar seimbang/cantik)
    SNW.colTitle(page, "Server", 0.32, 0.66)
    SNW.list = Instance.new("ScrollingFrame")
    SNW.list.Name = "ServerPanel"; SNW.list.BorderSizePixel = 0
    SNW.list.BackgroundColor3 = Color3.fromRGB(26, 28, 36); SNW.list.BackgroundTransparency = 0.1
    SNW.list.Position = UDim2.fromScale(0.32, 0.08); SNW.list.Size = UDim2.fromScale(0.66, 0.88)
    SNW.list.ScrollBarThickness = 5; SNW.list.CanvasSize = UDim2.new()
    SNW.list.AutomaticCanvasSize = Enum.AutomaticSize.Y; SNW.list.Active = true; SNW.list.Parent = page
    Instance.new("UICorner", SNW.list).CornerRadius = UDim.new(0, 10)
    local sls = Instance.new("UIStroke", SNW.list); sls.Thickness = 2; sls.Color = Color3.fromRGB(14, 16, 22); sls.Transparency = 0.1
    local slp = Instance.new("UIPadding", SNW.list)
    slp.PaddingTop = UDim.new(0, 8); slp.PaddingBottom = UDim.new(0, 8); slp.PaddingLeft = UDim.new(0, 8); slp.PaddingRight = UDim.new(0, 8)
    local sl = Instance.new("UIListLayout"); sl.Padding = UDim.new(0, 8); sl.SortOrder = Enum.SortOrder.LayoutOrder; sl.Parent = SNW.list

    SNW.empty = Instance.new("TextLabel")
    SNW.empty.BackgroundTransparency = 1; SNW.empty.Position = UDim2.fromScale(0.32, 0.46); SNW.empty.Size = UDim2.new(0.66, 0, 0, 24)
    SNW.empty.Text = "Belum ada server (lagi menganukan anunya anu)..."; SNW.empty.TextSize = 14; SNW.empty.TextColor3 = Color3.fromRGB(180, 170, 155)
    SNW.empty.Font = Enum.Font.FredokaOne; SNW.empty.Visible = false; SNW.empty.Parent = page

    -- Overlay key: nutup area isi sampai key benar. Data TIDAK masuk client sebelum itu (gate
    -- server-side di frame; overlay murni UX). Pakai S.snipeKey (device) -> share sama SNP lama.
    SNW.lock = Instance.new("Frame")
    SNW.lock.Name = "Lock"; SNW.lock.BackgroundColor3 = Color3.fromRGB(20, 22, 28); SNW.lock.BackgroundTransparency = 0.04
    SNW.lock.BorderSizePixel = 0; SNW.lock.Size = UDim2.fromScale(1, 1); SNW.lock.ZIndex = 50; SNW.lock.Active = true; SNW.lock.Visible = false; SNW.lock.Parent = page
    local lt = Instance.new("TextLabel")
    lt.BackgroundTransparency = 1; lt.Position = UDim2.fromScale(0.5, 0.3); lt.AnchorPoint = Vector2.new(0.5, 0.5)
    lt.Size = UDim2.new(0.8, 0, 0, 30); lt.Text = "\xF0\x9F\x94\x92 Snipe terkunci \xE2\x80\x94 masukkan key"
    lt.TextColor3 = Color3.fromRGB(240, 240, 245); lt.Font = Enum.Font.FredokaOne; lt.TextSize = 18; lt.ZIndex = 51; lt.Parent = SNW.lock
    local kb = Instance.new("TextBox")
    kb.AnchorPoint = Vector2.new(0.5, 0.5); kb.Position = UDim2.fromScale(0.5, 0.45); kb.Size = UDim2.new(0.5, 0, 0, 38)
    kb.BackgroundColor3 = Color3.fromRGB(34, 36, 44); kb.Text = ""; kb.PlaceholderText = "key..."
    kb.PlaceholderColor3 = Color3.fromRGB(130, 136, 148); kb.TextColor3 = Color3.fromRGB(240, 240, 245)
    kb.Font = Enum.Font.FredokaOne; kb.TextSize = 16; kb.ClearTextOnFocus = false; kb.ZIndex = 51; kb.Parent = SNW.lock
    Instance.new("UICorner", kb).CornerRadius = UDim.new(0, 8)
    local kbs = Instance.new("UIStroke", kb); kbs.Thickness = 2; kbs.Color = Color3.fromRGB(20, 20, 26)
    local ub = Instance.new("TextButton")
    ub.AnchorPoint = Vector2.new(0.5, 0.5); ub.Position = UDim2.fromScale(0.5, 0.58); ub.Size = UDim2.fromOffset(150, 40)
    ub.BackgroundColor3 = Color3.fromRGB(242, 146, 28); ub.Text = "Unlock"; ub.TextColor3 = Color3.fromRGB(255, 255, 255)
    ub.Font = Enum.Font.FredokaOne; ub.TextSize = 17; ub.AutoButtonColor = true; ub.ZIndex = 51; ub.Parent = SNW.lock
    Instance.new("UICorner", ub).CornerRadius = UDim.new(0, 8)
    local ubs = Instance.new("UIStroke", ub); ubs.Thickness = 2; ubs.Color = Color3.fromRGB(20, 20, 26)
    SNW.lockErr = Instance.new("TextLabel")
    SNW.lockErr.BackgroundTransparency = 1; SNW.lockErr.AnchorPoint = Vector2.new(0.5, 0.5); SNW.lockErr.Position = UDim2.fromScale(0.5, 0.68)
    SNW.lockErr.Size = UDim2.new(0.8, 0, 0, 24); SNW.lockErr.Text = ""; SNW.lockErr.TextColor3 = Color3.fromRGB(235, 120, 120)
    SNW.lockErr.Font = Enum.Font.FredokaOne; SNW.lockErr.TextSize = 14; SNW.lockErr.ZIndex = 51; SNW.lockErr.Parent = SNW.lock
    local function submitKey()
        local k = kb.Text
        if k == nil or k == "" then SNW.setLock(true, "Key kosong"); return end
        S.snipeKey = k; pcall(saveCfg) -- simpan ke device (share sama SNP), tak ketik ulang
        SNW.setLock(true, "cek key..."); SNW.doFetch(false)
    end
    ub.MouseButton1Click:Connect(submitKey)
    kb.FocusLost:Connect(function(enter) if enter then submitKey() end end)

    SNW.renderFruits()
    SNW.renderServers()
    SNW.fit()
    task.spawn(function() for _ = 1, 8 do task.wait(1); if not AC.alive() then return end; SNW.fit() end end)
    -- Status awal: ada key -> coba fetch diam2; belum -> tampilkan overlay key.
    if S.snipeKey and S.snipeKey ~= "" then kb.Text = S.snipeKey; SNW.setLock(false); SNW.doFetch(true)
    else SNW.setLock(true, "") end
end

-- Tombol native "Snipe": KLON tombol Base game -> masuk ke Travel.Buttons (ikut UIListLayout +
-- UIScale game). Mascot diganti kaca pembesar + badge "!" merah (mirip badge notif game).
function SNW.makeButton()
    local pg = LP:FindFirstChild("PlayerGui")
    local buttons = pg and pg:FindFirstChild("Travel")
    buttons = buttons and buttons:FindFirstChild("Buttons")
    if not buttons then return end
    if buttons:FindFirstChild("MozeSnipe") then return end
    local base = buttons:FindFirstChild("Base")
    if not base then return end
    local ok, b = pcall(function() return base:Clone() end)
    if not ok or not b then return end
    b.Name = "MozeSnipe"; b.LayoutOrder = 50
    for _, d in ipairs(b:GetDescendants()) do if d:IsA("LuaSourceContainer") then d:Destroy() end end
    -- CATATAN: b.Button.Text itu properti string TextButton (kosong), BUKAN child TextLabel "Text".
    -- Harus FindFirstChild biar dapat label-nya (dulu rename senyap gagal -> tetap "Base").
    pcall(function()
        local tl = b.Button:FindFirstChild("Text")
        if tl and tl:IsA("TextLabel") then tl.Text = "Snipe" end
    end)
    for _, d in ipairs(b:GetDescendants()) do
        if d:IsA("ImageLabel") and d.Name == "Picture" then
            d.Image = "rbxassetid://3926305904"            -- material icons sheet (hosted Roblox)
            d.ImageRectOffset = Vector2.new(964, 324)       -- ikon "search" / kaca pembesar
            d.ImageRectSize = Vector2.new(36, 36)
            d.ImageColor3 = Color3.fromRGB(255, 255, 255)
        end
    end
    pcall(function() local gh = b.Button:FindFirstChild("GamepadHint"); if gh then gh.Visible = false end end)
    local badge = mk("Frame", {
        Name = "SnipeBadge", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 2, 0, -2), Size = UDim2.fromOffset(18, 18),
        BackgroundColor3 = Color3.fromRGB(220, 50, 50), ZIndex = 20,
    }, b)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, badge)
    mk("UIStroke", { Color = Color3.fromRGB(120, 20, 20), Thickness = 2 }, badge)
    mk("TextLabel", {
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, FontFace = SNW.font, TextSize = 13,
        TextColor3 = Color3.fromRGB(255, 255, 255), Text = "!", ZIndex = 21,
    }, badge)
    b.Parent = buttons
    local tb = b:FindFirstChild("Button")
    if tb and tb:IsA("TextButton") then tb.MouseButton1Click:Connect(function() SNW.toggle() end) end
end

-- Game SEMBUNYIKAN baris nav (Travel.Buttons) saat keluar Base / masuk zona, jadi tombol Snipe
-- (yg nebeng di baris itu) ikut hilang. User mau: HANYA Snipe yg tetap muncul in-zone, Base/Farm
-- biar ikut game (sembunyi). Jadi tombol Snipe "mirror" ditaruh di overlay SENDIRI (navGui, selalu
-- enabled); muncul HANYA saat baris game tersembunyi, meniru PERSIS posisi+ukuran tombol asli
-- (di-set oleh loop di bawah). pinNav() cuma memastikan overlay + mirror ADA (idempoten; watchdog
-- panggil ulang kalau game rebuild toolbar / CoreGui diwipe).
function SNW.pinNav()
    if not SNW.navGui or not SNW.navGui.Parent then
        local host = (gethui and gethui()) or game:GetService("CoreGui")
        local old = host:FindFirstChild("MozeSnipeNav"); if old then old:Destroy() end
        local g = Instance.new("ScreenGui")
        g.Name = "MozeSnipeNav"; g.ResetOnSpawn = false; g.IgnoreGuiInset = true
        g.DisplayOrder = 20; g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        pcall(function()
            if typeof(syn) == "table" and syn.protect_gui then syn.protect_gui(g) end
            g.Parent = host
        end)
        if not g.Parent then g.Parent = game:GetService("CoreGui") end
        SNW.navGui = g
    end
    local pg = LP:FindFirstChild("PlayerGui")
    local buttons = pg and pg:FindFirstChild("Travel"); buttons = buttons and buttons:FindFirstChild("Buttons")
    local src = buttons and buttons:FindFirstChild("MozeSnipe")
    if src and (not SNW.mirror or not SNW.mirror.Parent) then
        -- Render IDENTIK ke tombol asli. Tombol asli = Frame 138x50 di dalam Travel.Buttons yg
        -- punya UIScale ~1.95 -> render 269x97.5. Kalau cuma di-clone lalu Size DIPAKSA ke angka
        -- jadi (269x97), layout dalam melenceng -> tombol tampak "kepotong" di atas. Maka tiru
        -- strukturnya: wrap -> UIScale(skala game) -> klon (Size asli 138x50). AnchorPoint 0,0
        -- biar Position=offset wrap = pojok kiri-atas = sama dgn AbsolutePosition tombol asli.
        -- Skala + posisi diisi loop di bawah (ikut device/scale game).
        local wrap = Instance.new("Frame")
        wrap.Name = "MozeSnipeWrap"; wrap.BackgroundTransparency = 1
        wrap.Size = UDim2.fromOffset(0, 0); wrap.AnchorPoint = Vector2.new(0, 0); wrap.Visible = false
        wrap.Parent = SNW.navGui
        SNW.mirrorScale = Instance.new("UIScale"); SNW.mirrorScale.Scale = 1.95; SNW.mirrorScale.Parent = wrap
        local m = src:Clone()
        m.Name = "MozeSnipeMirror"; m.AnchorPoint = Vector2.new(0, 0); m.Position = UDim2.fromOffset(0, 0); m.LayoutOrder = 0
        m.Parent = wrap
        local tb = m:FindFirstChild("Button")
        if tb and tb:IsA("TextButton") then tb.MouseButton1Click:Connect(function() SNW.toggle() end) end
        SNW.mirror = wrap
        SNW.mirrorClone = m
    end
end

-- SNP.fetch -> umpan data asli ke window ini. Dipasang SEBELUM build biar fetch awal ketangkap.
SNP.onData = function(raw) pcall(SNW.ingest, raw) end
pcall(SNW.build)
-- Tick countdown tiap detik (hanya saat window kebuka & tak di-minimize). resetIn di-reset tiap
-- fetch (tiap ~5 dtk) jadi tetap akurat; tick cuma mengisi jeda antar-fetch.
task.spawn(function()
    while AC.alive() do
        if SNW.open and not SNW.min then
            for _, r in ipairs(SNW.serverRows) do
                if r.data and r.data.resetIn then r.data.resetIn = math.max(0, r.data.resetIn - 1); if r.cd then r.cd.Text = SNW.fmtTime(r.data.resetIn) end end
            end
        end
        task.wait(1)
    end
end)
-- Auto-refresh data server tiap ~2 dtk saat window kebuka & sudah unlock (mendekati realtime di sisi
-- klien; latensi utama ada di sweep monitor). Pakai key device; gagal diam-diam (jangan ganggu kalau
-- sekejap putus). Fetch dilewati kalau yg sebelumnya belum selesai (SNW.loading) -> tak menumpuk.
task.spawn(function()
    while AC.alive() do
        -- Fetch saat window kebuka & unlock, ATAU saat Auto Hunt nyala (butuh daftar server walau
        -- window ketutup). Key tetap wajib (gate server-side); loading-guard biar tak numpuk.
        if ((SNW.open and not SNW.min and SNW.unlocked) or S.autoHunt) and not SNW.loading and S.snipeKey and S.snipeKey ~= "" then
            SNW.doFetch(true)
        end
        task.wait(2)
    end
end)
-- Bootstrap: Travel.Buttons & SettingsMenu bisa load telat -> coba pasang tombol & re-fit awal.
task.spawn(function() for _ = 1, 10 do task.wait(1); if not AC.alive() then return end; pcall(SNW.makeButton); pcall(SNW.pinNav); SNW.fit() end end)
-- Watchdog: tombol native bisa hilang kalau game rebuild toolbar; window bisa ter-orphan saat
-- CoreGui diwipe -> pasang ulang & rehome (instance SAMA, state utuh). Lepas dari watchdog hub.
task.spawn(function()
    task.wait(2)
    while AC.alive() do
        pcall(SNW.makeButton)
        pcall(SNW.pinNav)
        if SNW.gui then AC.rehome(SNW.gui) end
        task.wait(3)
    end
end)
-- Posisi + tampil/sembunyi mirror Snipe. Geometri DITANGKAP saat baris nav game tampil (di Base)
-- lalu DIBEKUKAN -> posisi tetap benar walau AbsolutePosition anak dari frame tersembunyi bisa tak
-- ter-update saat in-zone. Mirror muncul HANYA saat baris game tersembunyi (buttons.Visible=false);
-- di Base ia sembunyi (tombol asli di baris yg dipakai). 0,15 dtk: transisi zona terasa instan.
task.spawn(function()
    local GuiSvc = game:GetService("GuiService")
    while AC.alive() do
        local wrap = SNW.mirror
        if wrap and wrap.Parent then
            local pg = LP:FindFirstChild("PlayerGui")
            local buttons = pg and pg:FindFirstChild("Travel"); buttons = buttons and buttons:FindFirstChild("Buttons")
            local src = buttons and buttons:FindFirstChild("MozeSnipe")
            if src and buttons then
                -- Tangkap posisi + skala game saat baris tampil; bekukan utk dipakai saat in-zone.
                if buttons.Visible then
                    SNW._navP = src.AbsolutePosition
                    for _, x in ipairs(buttons:GetChildren()) do if x:IsA("UIScale") then SNW._navScale = x.Scale; break end end
                end
                if SNW._navP then
                    if SNW.mirrorScale and SNW._navScale then SNW.mirrorScale.Scale = SNW._navScale end
                    -- UIScale di ScreenGui IgnoreGuiInset menggeser KLON sebesar -GuiInset; kompensasi
                    -- +inset supaya KLON mendarat PERSIS di posisi tombol native (terukur: inset.Y=58 -> pas).
                    local inset = GuiSvc:GetGuiInset()
                    wrap.Position = UDim2.fromOffset(SNW._navP.X - inset.X, SNW._navP.Y + inset.Y)
                    wrap.Visible = not buttons.Visible
                else
                    wrap.Visible = false
                end
            else
                wrap.Visible = false
            end
        end
        task.wait(0.15)
    end
end)
