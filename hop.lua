local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")

local Config = {
    MinRarity = 7,
    BatasTungguKantong = 90,
    JedaSebelumHop = 5,
    JedaGagalHop = 5,
    LimitDaftar = 100,

    Log = true,
}

local PlaceId = game.PlaceId
local JobId = game.JobId
local Player = Players.LocalPlayer

local function log(...)
    if Config.Log then
        print("[HOP]", ...)
    end
end

local EggCmds = require(RS.Library.Client.EggCmds)
local Assets = require(RS.Directory.Assets)

local function rarityDari(kategori)
    local cfg = Assets.Directory[kategori]
    if not cfg or not cfg.Rarity then
        return 0, "?"
    end
    return cfg.Rarity.RarityNumber or 0, cfg.Rarity._id or "?"
end

local function eggTerbaik()
    local ok, snap = pcall(EggCmds.GetAreaEggSnapshot)
    if not ok or type(snap) ~= "table" or type(snap.Records) ~= "table" then
        return nil
    end
    
    local function berat(rec)
        local cfg = Assets.Directory[rec.AssetCategory]
        return (cfg and cfg.ModelWeight or 0) * (rec.AssetScale or 1)
    end

    local layak, angkaL, namaL, beratL = nil, -1, nil, 0
    local tertinggi, angkaT, namaT = nil, -1, nil
    for _, rec in pairs(snap.Records) do
        if rec.State == "Slot" then
            local angka, nama = rarityDari(rec.AssetCategory)
            local b = berat(rec)
           
            if angka > angkaT then
                tertinggi, angkaT, namaT = rec, angka, nama
            end
            
            if angka >= Config.MinRarity then
                if angka > angkaL or (angka == angkaL and b > beratL) then
                    layak, angkaL, namaL, beratL = rec, angka, nama, b
                end
            end
        end
    end
    if layak then
        return layak, angkaL, namaL, beratL
    end
    return nil, angkaT, namaT, 0
end


local function cacahKantong()
    local hasil = {}
    local bp = Player:FindFirstChildOfClass("Backpack")
    if bp then
        for _, t in ipairs(bp:GetChildren()) do
            if t:IsA("Tool") then
                hasil[t.Name] = (hasil[t.Name] or 0) + 1
            end
        end
    end
   
    local ch = Player.Character
    if ch then
        for _, t in ipairs(ch:GetChildren()) do
            if t:IsA("Tool") then
                hasil[t.Name] = (hasil[t.Name] or 0) + 1
            end
        end
    end
    return hasil
end

local function cacahEggTool()
    local n = 0
    for nama, jml in pairs(cacahKantong()) do
        if string.find(string.lower(nama), "egg") then
            n = n + jml
        end
    end
    return n
end

local function stateEgg(uid)
    local ok, snap = pcall(EggCmds.GetAreaEggSnapshot)
    if not ok or type(snap) ~= "table" or type(snap.Records) ~= "table" then
        return "?"
    end
    for _, rec in pairs(snap.Records) do
        if rec.Uid == uid then
            return rec.State
        end
    end
    return nil
end

local function tungguEggAman(uid, batas)
    local eggAwal = cacahEggTool()
    local mulai = os.clock()

    while os.clock() - mulai < batas do
        local st = stateEgg(uid)

        if st == "Claimed" or st == nil then
            return "aman"
        end
        if st == "Dropped" or st == "GuardCarried" then
            return "gagal"
        end
       
        if cacahEggTool() > eggAwal then
            return "aman"
        end

        task.wait(0.5)
    end
    return "waktu_habis"
end

local function ambilDaftarServer(cursor)
    local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=%d")
        :format(PlaceId, Config.LimitDaftar)
    if cursor and cursor ~= "" then
        url = url .. "&cursor=" .. cursor
    end
    local ok, mentah = pcall(function()
        return game:HttpGet(url)
    end)
    if not ok then
        return nil, tostring(mentah)
    end
    local ok2, data = pcall(function()
        return HttpService:JSONDecode(mentah)
    end)
    if not ok2 or type(data) ~= "table" then
        return nil, "JSON tak terbaca"
    end
    return data, nil
end

local function pilihServer()
    local kandidat = {}
    local cursor = nil
    
    for _ = 1, 2 do
        local data, err = ambilDaftarServer(cursor)
        if not data then
            log("daftar server gagal:", err)
            break
        end
        for _, s in ipairs(data.data or {}) do
            if s.id ~= JobId
                and type(s.playing) == "number"
                and type(s.maxPlayers) == "number"
                and s.playing < s.maxPlayers
            then
                kandidat[#kandidat + 1] = s.id
            end
        end
        cursor = data.nextPageCursor
        if not cursor then
            break
        end
    end
    if #kandidat == 0 then
        return nil
    end
    return kandidat[math.random(1, #kandidat)]
end

local function hop()
    local target = pilihServer()
    if target then
        log("hop ke", target:sub(1, 8) .. "...")
        local ok, err = pcall(function()
            TeleportService:TeleportToPlaceInstance(PlaceId, target, Player)
        end)
        if ok then
            return true
        end
        log("TeleportToPlaceInstance gagal:", tostring(err))
    else
        log("tidak ada kandidat server, pakai teleport acak")
    end
    local ok2, err2 = pcall(function()
        TeleportService:Teleport(PlaceId, Player)
    end)
    if not ok2 then
        log("teleport acak juga gagal:", tostring(err2))
    end
    return ok2
end

local berjalan = true
getgenv().HopStealAnEggStop = function()
    berjalan = false
end

local function utama()
    log(("aktif. ambang rarity=%d | place=%d"):format(Config.MinRarity, PlaceId))

    while berjalan do
        local rec, angka, nama, berat = eggTerbaik()

        if not rec then
            log(("tak ada egg >= rarity %d (terbaik cuma %s/%s) — hop")
                :format(Config.MinRarity, tostring(nama), tostring(angka)))
            task.wait(Config.JedaSebelumHop)
            if not hop() then
                task.wait(Config.JedaGagalHop)
            else
            
                return
            end
        else
            log(("ADA %s %.0fkg [%s/%d] di %s — tunggu masuk kantong")
                :format(rec.AssetCategory, berat or 0, tostring(nama), angka, tostring(rec.AreaId)))

            local vonis = tungguEggAman(rec.Uid, Config.BatasTungguKantong)
            if vonis == "aman" then
                log("AMAN di kantong:", rec.AssetCategory, "— hop")
            elseif vonis == "gagal" then
                log("egg jatuh / direbut guard — hop")
            else
                log("kehabisan waktu, state egg tak berubah — hop juga")
            end

            task.wait(Config.JedaSebelumHop)
            if not hop() then
                task.wait(Config.JedaGagalHop)
            else
                return
            end
        end
    end
    log("dihentikan")
end

task.spawn(utama)

-- @MOZEFRAME-EOF@
