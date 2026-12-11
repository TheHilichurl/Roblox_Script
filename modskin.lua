--[[
    Mod Skin Vũ Khí Theo Loại (Client-Side - Blox Fruits | Zero-Leak)
    - 4 nhóm vũ khí: Kiếm (Sword), Súng (Gun), Trái (Demon Fruit), Melee
    - Mỗi loại 5 bảng màu khác nhau hoàn toàn (20 màu độc nhất, không trùng)
    - Chống lẫn màu cũ triệt để bằng:
      1) Đồng bộ hệ thống màu gốc (*FruitVFXColor / Shifted_Color1..3)
      2) Hỗ trợ toàn bộ Part, MeshPart, UnionOperation, SpecialMesh, SurfaceAppearance,
         ParticleEmitter, Trail, Beam, Fire, Smoke, Sparkles, Light, Decal/Texture,
         BillboardGui/SurfaceGui (ImageLabel/UIGradient), Highlight, SelectionBox
      3) Một vòng quét chung giới hạn 2.5s cho VFX đang chạy (không tạo connection/closure trên từng part)
         để chặn Tween/Script gốc ghi đè lại màu cũ, đồng thời giữ linh hồn Pain trong GhostProxyStorage
    - Nâng cấp bảng Pick Color 3 màu tự do ngay trong game (SV Square + Hue Bar + 3 Slot + Hút màu 3D),
      phối hợp đồng thời cả 3 màu lên Part/Mesh/Particle/Beam/Trail/Ánh sáng của từng chiêu thức
]]

if type(_G.__ModSkinCleanup) == "function" then
    pcall(_G.__ModSkinCleanup)
    _G.__ModSkinCleanup = nil
end

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")
local RunService = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local AssetService = game:GetService("AssetService")

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
    task.wait(0.2)
    LocalPlayer = Players.LocalPlayer
end

local worldOrigin = workspace:WaitForChild("_WorldOrigin")

-- ============================================================================
-- CẤU HÌNH & DANH SÁCH 20 MÀU (5 MÀU x 4 LOẠI VŨ KHÍ - KHÔNG TRÙNG NHAU)
-- ============================================================================
local ACTIVE_WINDOW_SECONDS = 20     -- Giữ theo dõi chiêu/linh hồn sinh ra muộn tới 20s
local SWEEP_HOLD_SECONDS = 4.5       -- Thời gian giữ màu (ColorLock giữ trực tiếp bằng event, sweep nhẹ 8Hz chỉ lo lớp phụ)
local MAX_SWEEP_ITEMS = 1200         -- Trần hợp lý tránh quét dư thừa làm tụt FPS
local MAX_DISTANCE_FROM_CHAR = 2600
local CAST_COOLDOWN_SECONDS = 0.08
local SKILL_FX_COOLDOWN = 0.06
local MAX_ACTIVE_ENHANCEMENTS = 8    -- Tối ưu GPU/fill-rate cho trái nhiều mảnh (Pain, Dragon...)

local WEAPON_ORDER = { "Sword", "Gun", "Fruit", "Melee", "Race" }
local WEAPON_LABELS = {
    Sword = "Kiếm",
    Gun = "Súng",
    Fruit = "Trái",
    Melee = "Melee",
    Race = "Tộc"
}

local DEFAULT_FRUIT_TRIADS = {
    { key = "red",    label = "Đỏ (Chủ đạo)",    primary = Color3.fromRGB(255, 40, 40),  secondary = Color3.fromRGB(148, 12, 22),  accent = Color3.fromRGB(255, 128, 112) },
    { key = "black",  label = "Đen (Chủ đạo)",   primary = Color3.fromRGB(10, 10, 14),   secondary = Color3.fromRGB(38, 40, 48),   accent = Color3.fromRGB(98, 102, 116) },
    { key = "purple", label = "Tím (Chủ đạo)",   primary = Color3.fromRGB(138, 52, 248), secondary = Color3.fromRGB(58, 16, 125),  accent = Color3.fromRGB(198, 145, 255) },
    { key = "white",  label = "Trắng (Chủ đạo)", primary = Color3.fromRGB(248, 250, 255), secondary = Color3.fromRGB(195, 204, 218), accent = Color3.fromRGB(235, 248, 255) },
    { key = "pink",   label = "Hồng (Chủ đạo)",  primary = Color3.fromRGB(255, 88, 178), secondary = Color3.fromRGB(155, 28, 102), accent = Color3.fromRGB(255, 188, 226) },
}

local function buildWeaponPresets(idPrefix, labelPrefix)
    local list = {}
    for i = 1, #DEFAULT_FRUIT_TRIADS do
        local d = DEFAULT_FRUIT_TRIADS[i]
        list[i] = {
            id = idPrefix .. "_" .. d.key .. "_tri",
            name = labelPrefix .. " " .. d.label,
            primary = d.primary,
            secondary = d.secondary,
            accent = d.accent
        }
    end
    return list
end

local PALETTES = {
    Sword = buildWeaponPresets("sw", "Kiếm"),
    Gun = buildWeaponPresets("gn", "Súng"),
    Fruit = buildWeaponPresets("fr", "Trái"),
    Melee = buildWeaponPresets("ml", "Melee"),
    Race = buildWeaponPresets("rc", "Tộc")
}

-- KHÔNG bỏ InteractiveEffects vào đây vì Pain lưu GhostProxyStorage trong InteractiveEffects
local IGNORED_ORIGIN_FOLDERS = {
    Locations = true, SafeZones = true, PlayerSpawns = true,
    EnemyRegions = true, EnemySpawns = true, PersistentParts = true,
    LightingZones = true, PermanentCampfires = true, Posters = true,
    BoatSpawns = true, Fireflies = true, FountainPipeNodes = true,
    FountainWireNodes = true, HybridBoxes = true, SewerEnemyRooms = true,
    EarlyAccessBonusMomentAssets = true, MiddleTownTreasureMapSteps = true,
    ActiveFishingSpots = true, FruitSpawns = true,
    Scenes = true, Sounds = true, PlayerAccessoriesProxy = true
}

local IGNORED_WORKSPACE_ROOTS = {
    Map = true, Characters = true, Enemies = true, NPCs = true,
    Boats = true, _WorldOrigin = true, Terrain = true, Camera = true
}

local BODY_PART_NAMES = {
    HumanoidRootPart = true, Head = true, Torso = true,
    UpperTorso = true, LowerTorso = true,
    LeftUpperArm = true, LeftLowerArm = true, LeftHand = true,
    RightUpperArm = true, RightLowerArm = true, RightHand = true,
    LeftUpperLeg = true, LeftLowerLeg = true, LeftFoot = true,
    RightUpperLeg = true, RightLowerLeg = true, RightFoot = true
}

local SKILL_KEYS = {
    [Enum.KeyCode.Z] = true,
    [Enum.KeyCode.X] = true,
    [Enum.KeyCode.C] = true,
    [Enum.KeyCode.V] = true,
    [Enum.KeyCode.F] = true
}

-- ============================================================================
-- TRẠNG THÁI MOD SKIN
-- ============================================================================
local running = true
local stripPartTextures = false
local impactDetailsEnabled = true
local iconColorEnabled = true
local uiHidden = false
local activeTab = "Fruit"

local selectedSkins = {
    Sword = PALETTES.Sword[1],
    Gun = PALETTES.Gun[1],
    Fruit = PALETTES.Fruit[1],
    Melee = PALETTES.Melee[1],
    Race = PALETTES.Race[1]
}

local customHSV = {}
local function seedCustomTriads()
    local def = DEFAULT_FRUIT_TRIADS[1]
    local triad = { def.primary, def.secondary, def.accent }
    for cat, _ in pairs(WEAPON_LABELS) do
        customHSV[cat] = {}
        for i = 1, 3 do
            local h, s, v = triad[i]:ToHSV()
            customHSV[cat][i] = { h = h, s = s, v = v }
        end
    end
end
seedCustomTriads()

local function getSlotColor(cat, slotIdx)
    local hsv = customHSV[cat][slotIdx]
    return Color3.fromHSV(hsv.h, hsv.s, hsv.v)
end

local function colorTo255String(c)
    return string.format("%d, %d, %d", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5))
end

local weaponAdjust = {
    Sword = { brightness = 0, contrast = 1 },
    Gun = { brightness = 0, contrast = 1 },
    Fruit = { brightness = 0, contrast = 1 },
    Melee = { brightness = 0, contrast = 1 },
    Race = { brightness = 0, contrast = 1 }
}

local function computeWhitenessFactor(col)
    if typeof(col) ~= "Color3" then
        return 0
    end
    local _, s, v = col:ToHSV()
    local lumWeight = math.clamp((v - 0.50) / 0.50, 0, 1)
    local satWeight = math.clamp(1 - s / 0.45, 0, 1)
    return lumWeight * satWeight
end

local function adjustColorTone(col, brightness, contrast)
    local b = brightness or 0
    local c = contrast or 1
    if math.abs(b) < 0.002 and math.abs(c - 1) < 0.002 then
        return col
    end
    local r = math.clamp((col.R - 0.5) * c + 0.5, 0, 1)
    local g = math.clamp((col.G - 0.5) * c + 0.5, 0, 1)
    local bl = math.clamp((col.B - 0.5) * c + 0.5, 0, 1)
    if b > 0 then
        r = r + (1 - r) * b
        g = g + (1 - g) * b
        bl = bl + (1 - bl) * b
    elseif b < 0 then
        local k = 1 + b
        r = r * k
        g = g * k
        bl = bl * k
    end
    return Color3.new(math.clamp(r, 0, 1), math.clamp(g, 0, 1), math.clamp(bl, 0, 1))
end

local function buildCustomTheme(cat)
    local c1 = getSlotColor(cat, 1)
    local c2 = getSlotColor(cat, 2)
    local c3 = getSlotColor(cat, 3)
    return {
        id = "custom_" .. cat,
        isCustom = true,
        name = "Mix 3 Màu (" .. WEAPON_LABELS[cat] .. ")",
        primary = c1,
        secondary = c2,
        accent = c3
    }
end

local compiledCache = {}

local savedCustomPalettes = {}
local paletteStore = {}
do
    local HttpService = game:GetService("HttpService")
    local SAVE_FILE = "ModSkin_SavedPalettes.json"
    local nextSavedId = 0

    local function trimString(s)
        if type(s) ~= "string" then
            return ""
        end
        return (s:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[%c]", ""))
    end

    local function colorToBytes(col)
        return {
            math.clamp(math.floor(col.R * 255 + 0.5), 0, 255),
            math.clamp(math.floor(col.G * 255 + 0.5), 0, 255),
            math.clamp(math.floor(col.B * 255 + 0.5), 0, 255)
        }
    end

    local function bytesToColor(arr, fallback)
        if type(arr) == "table" and tonumber(arr[1]) and tonumber(arr[2]) and tonumber(arr[3]) then
            return Color3.fromRGB(
                math.clamp(math.floor(tonumber(arr[1]) + 0.5), 0, 255),
                math.clamp(math.floor(tonumber(arr[2]) + 0.5), 0, 255),
                math.clamp(math.floor(tonumber(arr[3]) + 0.5), 0, 255)
            )
        end
        return fallback
    end

    local function invalidateCompiledForId(themeId)
        local suffix = "::" .. tostring(themeId)
        local slen = #suffix
        for key in pairs(compiledCache) do
            if #key > slen and key:sub(-slen) == suffix then
                compiledCache[key] = nil
            end
        end
    end

    local function serializePalettes()
        local out = {}
        for i = 1, #savedCustomPalettes do
            local p = savedCustomPalettes[i]
            out[i] = {
                id = p.id,
                name = p.name,
                c1 = colorToBytes(p.primary),
                c2 = colorToBytes(p.secondary),
                c3 = colorToBytes(p.accent)
            }
        end
        local ok, encoded = pcall(function()
            return HttpService:JSONEncode(out)
        end)
        if ok and type(encoded) == "string" then
            return encoded
        end
        return nil
    end

    local function persistPalettes()
        local encoded = serializePalettes()
        if not encoded then
            return false
        end
        pcall(function()
            local env = (type(getgenv) == "function" and getgenv()) or _G
            env.__ModSkinSavedPalettesJson = encoded
        end)
        if type(writefile) == "function" then
            pcall(writefile, SAVE_FILE, encoded)
        end
        return true
    end

    function paletteStore.load()
        table.clear(savedCustomPalettes)
        nextSavedId = 0
        local rawJson = nil
        if type(isfile) == "function" and type(readfile) == "function" then
            local okFile, exists = pcall(isfile, SAVE_FILE)
            if okFile and exists then
                local okRead, content = pcall(readfile, SAVE_FILE)
                if okRead and type(content) == "string" and #content > 0 then
                    rawJson = content
                end
            end
        end
        if not rawJson then
            pcall(function()
                local env = (type(getgenv) == "function" and getgenv()) or _G
                if type(env.__ModSkinSavedPalettesJson) == "string" then
                    rawJson = env.__ModSkinSavedPalettesJson
                end
            end)
        end
        if not rawJson then
            return
        end
        local okDec, decoded = pcall(function()
            return HttpService:JSONDecode(rawJson)
        end)
        if not okDec or type(decoded) ~= "table" then
            return
        end
        local seenNames = {}
        for _, item in ipairs(decoded) do
            if type(item) == "table" then
                local name = trimString(item.name)
                if name ~= "" and not seenNames[name] then
                    seenNames[name] = true
                    local id = type(item.id) == "string" and item.id or nil
                    local numPart = id and tonumber(id:match("^saved_(%d+)$"))
                    if numPart and numPart > nextSavedId then
                        nextSavedId = numPart
                    end
                    if not id or id == "" then
                        nextSavedId = nextSavedId + 1
                        id = "saved_" .. tostring(nextSavedId)
                    end
                    table.insert(savedCustomPalettes, {
                        id = id,
                        isSavedCustom = true,
                        name = name,
                        primary = bytesToColor(item.c1, Color3.fromRGB(220, 45, 55)),
                        secondary = bytesToColor(item.c2, Color3.fromRGB(255, 255, 255)),
                        accent = bytesToColor(item.c3, Color3.fromRGB(255, 110, 60))
                    })
                end
            end
        end
    end

    function paletteStore.save(rawName, c1, c2, c3)
        local name = trimString(rawName)
        if name == "" then
            local idx = #savedCustomPalettes + 1
            repeat
                name = "Màu lưu #" .. tostring(idx)
                local taken = false
                for i = 1, #savedCustomPalettes do
                    if savedCustomPalettes[i].name == name then
                        taken = true
                        break
                    end
                end
                if taken then
                    idx = idx + 1
                else
                    break
                end
            until false
        end
        for i = 1, #savedCustomPalettes do
            local existing = savedCustomPalettes[i]
            if existing.name == name then
                existing.primary = c1
                existing.secondary = c2
                existing.accent = c3
                invalidateCompiledForId(existing.id)
                persistPalettes()
                return existing, true
            end
        end
        nextSavedId = nextSavedId + 1
        local entry = {
            id = "saved_" .. tostring(nextSavedId),
            isSavedCustom = true,
            name = name,
            primary = c1,
            secondary = c2,
            accent = c3
        }
        table.insert(savedCustomPalettes, entry)
        persistPalettes()
        return entry, false
    end

    function paletteStore.remove(themeId)
        local removed = false
        for i = #savedCustomPalettes, 1, -1 do
            if savedCustomPalettes[i].id == themeId then
                table.remove(savedCustomPalettes, i)
                removed = true
            end
        end
        if not removed then
            return false
        end
        invalidateCompiledForId(themeId)
        for cat, cur in pairs(selectedSkins) do
            if cur and cur.id == themeId then
                selectedSkins[cat] = nil
            end
        end
        persistPalettes()
        return true
    end

    paletteStore.load()
end
local function getCompiledSkin(theme, cat)
    if not theme then
        return nil
    end
    local adj = cat and weaponAdjust[cat] or nil
    local b = adj and adj.brightness or 0
    local c = adj and adj.contrast or 1
    local cacheKey = (cat or "Any") .. "::" .. theme.id
    local entry = compiledCache[cacheKey]
    if not entry
        or entry.brightness ~= b
        or entry.contrast ~= c
        or (theme.isCustom and (entry.rawPrimary ~= theme.primary or entry.rawSecondary ~= theme.secondary or entry.rawAccent ~= theme.accent))
    then
        local cBoost = (c - 1) * 0.12
        local c1 = adjustColorTone(theme.primary, b, c)
        local c2 = adjustColorTone(theme.secondary, math.clamp(b - cBoost, -0.85, 0.85), c)
        local c3 = adjustColorTone(theme.accent, math.clamp(b + cBoost, -0.85, 0.85), c)
        local w1 = computeWhitenessFactor(c1)
        local w2 = computeWhitenessFactor(c2)
        local w3 = computeWhitenessFactor(c3)
        local skinWhiteness = math.clamp(w1 * 0.50 + w3 * 0.30 + w2 * 0.20, 0, 1)
        if skinWhiteness > 0.05 then
            c2 = c2:Lerp(Color3.new(1, 1, 1), skinWhiteness * 0.50)
            w2 = computeWhitenessFactor(c2)
        end
        local whiteScale = 1 + math.max(skinWhiteness, w1 * 0.92)
        local function toHdrColor(col, wf)
            local s = 1 + math.max(wf, skinWhiteness * 0.85)
            return Color3.new(col.R * s, col.G * s, col.B * s)
        end
        local h1, h2, h3 = toHdrColor(c1, w1), toHdrColor(c2, w2), toHdrColor(c3, w3)
        local seqBlend = ColorSequence.new({
            ColorSequenceKeypoint.new(0, c1),
            ColorSequenceKeypoint.new(0.5, c2),
            ColorSequenceKeypoint.new(1, c3)
        })
        local seqCycle = ColorSequence.new({
            ColorSequenceKeypoint.new(0, c2),
            ColorSequenceKeypoint.new(0.5, c3),
            ColorSequenceKeypoint.new(1, c1)
        })
        local seqReverse = ColorSequence.new({
            ColorSequenceKeypoint.new(0, c3),
            ColorSequenceKeypoint.new(0.5, c2),
            ColorSequenceKeypoint.new(1, c1)
        })
        entry = {
            theme = theme,
            category = cat,
            brightness = b,
            contrast = c,
            rawPrimary = theme.primary,
            rawSecondary = theme.secondary,
            rawAccent = theme.accent,
            primary = c1,
            secondary = c2,
            accent = c3,
            slots = { c1, c2, c3 },
            hdrSlots = { h1, h2, h3 },
            whiteness = skinWhiteness,
            whiteScale = whiteScale,
            seqPrimary = ColorSequence.new(c1),
            seqBlend = seqBlend,
            seqCycle = seqCycle,
            seqReverse = seqReverse,
            seqSet = { seqBlend, seqCycle, seqReverse },
            lightEmission = math.clamp(0.82 + b * 0.42 + (c - 1) * 0.14 + skinWhiteness * 0.18, 0.15, 1),
            lightMult = math.clamp((1 + b * 0.85) * (0.85 + 0.15 * c) * whiteScale, 0.25, 4.4),
            vecPrimary = Vector3.new(h1.R, h1.G, h1.B),
            vecAccent = Vector3.new(h3.R, h3.G, h3.B),
            vecSlots = {
                Vector3.new(h1.R, h1.G, h1.B),
                Vector3.new(h2.R, h2.G, h2.B),
                Vector3.new(h3.R, h3.G, h3.B)
            }
        }
        compiledCache[cacheKey] = entry
    end
    return entry
end

local lastCastCategory = nil
local lastCastCompiled = nil
local activeUntil = 0
local lastCastClock = 0
local lastCategoryTriggerClock = {}
local effectPrefixToCategory = {}
local lastSkillTriggerClock = 0
local lastMovementClock = 0
local lastEnhanceClock = 0
local lastPooledScanClock = 0
local pooledWatchUntil = 0
local scanPooledPartsNearPlayer
local activeFxCount = 0

local globalState = nil
task.spawn(function()
    local gMod = ReplicatedStorage:WaitForChild("Global", 8)
    if gMod then
        local ok, tbl = pcall(require, gMod)
        if ok and type(tbl) == "table" then
            globalState = tbl
        end
    end
end)

local coloredObjects = setmetatable({}, { __mode = "k" })
local enhancedParts = setmetatable({}, { __mode = "k" })
local pooledParts = setmetatable({}, { __mode = "k" })
local pooledPartOwnerCat = setmetatable({}, { __mode = "k" })
local instColorRole = setmetatable({}, { __mode = "k" })
local origFxBrightness = setmetatable({}, { __mode = "k" })
local origFxLightEmission = setmetatable({}, { __mode = "k" })
local origCCBrightness = setmetatable({}, { __mode = "k" })
local roleCursor = 0

-- Ring/sweep dùng chung cho cả batch 0.05s và giữ màu (chống Tween gốc ghi đè lại màu cũ)
local sweepInsts = {}
local sweepComps = {}
local sweepExpires = {}
local pendingDestroy = {}
local fxAnchors = {}
local sweepLoopRunning = false

local connections = {}
local charDescConn = nil
local cameraDescConn = nil
local toolActivatedConn = nil
local hookedTool = nil
local savedVFXDefaults = {}

local function trackConn(conn)
    if conn then
        table.insert(connections, conn)
    end
    return conn
end

-- ============================================================================
-- NHẬN DIỆN LOẠI VŨ KHÍ & ĐỒNG BỘ HỆ THỐNG MÀU GỐC (*FruitVFXColor)
-- ============================================================================
local RACE_TOOL_NAMES = {
    ["Awakening"] = true,
    ["Last Resort"] = true,
    ["Agility"] = true,
    ["Water Body"] = true,
    ["Heavenly Blood"] = true,
    ["Heightened Senses"] = true,
    ["Energy Core"] = true,
    ["Primordial Reign"] = true
}

local function getToolCategory(tool)
    if not (tool and tool:IsA("Tool")) or tool.ToolTip == "Wear" then
        return nil
    end
    local wType = tool:GetAttribute("WeaponType")
    if wType == "Sword" or tool.ToolTip == "Sword" then
        return "Sword"
    elseif wType == "Gun" or tool.ToolTip == "Gun" then
        return "Gun"
    elseif wType == "Demon Fruit" or tool.ToolTip == "Blox Fruit" then
        return "Fruit"
    elseif wType == "Melee" or tool.ToolTip == "Melee" then
        return "Melee"
    end
    if RACE_TOOL_NAMES[tool.Name] then
        return "Race"
    end
    local effRefs = tool:GetAttribute("EffectReferences")
    if type(effRefs) == "string" and (effRefs:find("RaceAura", 1, true) or effRefs:find("RaceTransformation", 1, true) or effRefs:find("DracoRace", 1, true) or effRefs:find("RaceAwakenings", 1, true)) then
        return "Race"
    end
    local fldRefs = tool:GetAttribute("FolderReferences")
    if type(fldRefs) == "string" and (fldRefs:find("Race", 1, true) or fldRefs:find("Draco", 1, true)) then
        return "Race"
    end
    return nil
end

local function getEquippedWeaponAndCategory()
    local char = LocalPlayer.Character
    if not char then
        return nil, nil
    end
    local tool = char:FindFirstChildOfClass("Tool")
    local cat = getToolCategory(tool)
    if cat then
        return tool, cat
    end
    return nil, nil
end

local function applyNativeVFXPaletteFolder(folder, compiled)
    local def = folder:FindFirstChild("Default")
    local shifted = folder:FindFirstChild("Shifted")
    if not (def and shifted) then
        return
    end

    if not savedVFXDefaults[folder] then
        local defAttrs = def:GetAttributes()
        local shAttrs = shifted:GetAttributes()
        local cols = {}
        local shCols = {}
        local hasDegenerateColor = false
        for k, v in pairs(defAttrs) do
            local idx = tonumber(tostring(k):match("^Default_Color(%d+)$"))
            if idx and typeof(v) == "Color3" then
                cols[idx] = v
                shCols[idx] = shAttrs["Shifted_Color" .. idx]
                local _, s, val = v:ToHSV()
                if s <= 0.04 or val <= 0.06 then
                    hasDegenerateColor = true
                end
            end
        end
        savedVFXDefaults[folder] = {
            cols = cols,
            shCols = shCols,
            hasDegenerate = hasDegenerateColor,
            gsSeq = shAttrs.GrayscaleToColorSequence,
            gsStr = shAttrs.GrayscaleToColorStrength
        }
    end

    local orig = savedVFXDefaults[folder]
    -- ControlFruitVFXColor hoặc folder có Default_Color trắng/đen sẽ chia 0 thành NaN trong ColorPaletteCache.getColorShiftHSV
    -- làm sập SetParentOverrideWithColor trước khi gán Parent (mất chiêu). Giữ AllColorsUnchanged=true cho nhóm này, render qua hook spawn.
    if compiled and folder.Name ~= "ControlFruitVFXColor" and not orig.hasDegenerate then
        local function clampPaletteSafe(col)
            local h, s, v = col:ToHSV()
            return Color3.fromHSV(h, math.max(s, 0.05), math.max(v, 0.08))
        end
        local safeTri = {
            clampPaletteSafe(compiled.primary),
            clampPaletteSafe(compiled.secondary),
            clampPaletteSafe(compiled.accent)
        }
        for idx, _ in pairs(orig.cols) do
            shifted:SetAttribute("Shifted_Color" .. idx, safeTri[((idx - 1) % 3) + 1])
        end
        shifted:SetAttribute("GrayscaleToColorSequence", compiled.seqBlend)
        shifted:SetAttribute("GrayscaleToColorStrength", 1)
    else
        for idx, defCol in pairs(orig.cols) do
            shifted:SetAttribute("Shifted_Color" .. idx, orig.shCols[idx] or defCol)
        end
        if orig.gsSeq ~= nil then
            shifted:SetAttribute("GrayscaleToColorSequence", orig.gsSeq)
        end
        if orig.gsStr ~= nil then
            shifted:SetAttribute("GrayscaleToColorStrength", orig.gsStr)
        end
    end
end

local GENERIC_EFFECT_PREFIXES = {
    shakecam = true, tweencharacter = true, blindcam = true, colorcorrection = true,
    trailslash = true, m1weldfor = true, emitparticles = true, highlight = true,
    ringwind = true, debris = true, slash = true, smoke = true,
    explosion = true, aura = true, localscreen = true, afterimage = true,
    afterimagemove = true, dough = true, ope = true,
    dragon = true, dragontest = true, dragonmodel = true, dragonparticle = true,
    dragonflame = true, lightning = true, lightningbolt = true, lightningcache = true,
    subfolder = true, boltpart = true, attachmentpaircontainer = true, flame = true,
    venom = true, meshshockwaves = true, skinnedcylinders = true, particlespooled = true,
    trexmodel = true
}

local function normalizeEffectKey(s)
    if type(s) ~= "string" then
        return ""
    end
    local low = s:lower():gsub("^plastic%s+", "")
    local a, b = low:match("^([%w%-%s]+)%-([%w%-%s]+)$")
    if a and a == b then
        low = a
    end
    return (low:gsub("%b()", ""):gsub("[^%w]+", ""))
end

local SWORD_FOLDER_KEYS = {
    "curseddualkatana", "dragonheart", "dragontrident", "darkblade", "midnightblade",
    "gravityblade", "foxlamp", "hallowscythe", "sharkanchor", "spikeytrident",
    "doughhurricane", "doughtrident", "buddysword", "canvander", "darkdagger", "twinhooks", "hookedblades",
    "tushita", "yama", "truetriplekatana", "triplekatana", "triplex", "saddi", "shisui", "wando", "saber", "purplesaber",
    "rengoku", "koko", "flail", "jitte", "bisento", "pole1stform", "pole2ndform", "polev2", "soulcane", "yoru",
    "swordofthebrat", "dualheadedblade", "dualkatana", "ironmace", "longsword", "pipe", "sharksaw",
    "trident", "wardenssword", "swordcane", "swordteleport", "dimensionslash", "weaponreworks", "cutlass", "katana"
}
local GUN_FOLDER_KEYS = {
    "dragonstorm", "dragongatling", "skullguitar", "soulguitar", "kabuchaxdragon", "kabucha",
    "guitarm", "guitarz", "guitarx", "skullx", "soulorb",
    "acidum", "serpentbow", "venombow", "bizarrerifle", "bazooka",
    "cannon", "dualflintlocks", "flintlock", "gunm1", "magmablaster", "musket", "refinedslingshot", "slingshot", "repeater"
}
local MELEE_FOLDER_KEYS = {
    "dragontalon", "dragonheadtween", "dragonclaw", "dragonbreath",
    "sanguineart", "godhuman", "superhumanv2", "superhuman", "divineart",
    "electricclaw", "electrov2", "electro", "electricstab",
    "sharkman", "deathstep", "darkstep", "blackleg",
    "waterkungfu", "wkffistfx", "fishmankarate", "karatez",
    "combat2", "combats"
}
local RACE_FOLDER_KEYS = {
    "raceaura", "racev3aura", "racetransformation", "raceawakening", "raceeffects",
    "dracorace", "dracowing", "dracotail", "dracorb", "lifestealtrail",
    "cyborgdrone", "cyborgjump", "leechvfx", "lightningring", "splashring", "skypiean"
}

local function matchExplicitWeaponKey(normKey)
    if type(normKey) ~= "string" or normKey == "" then
        return nil
    end
    for i = 1, #RACE_FOLDER_KEYS do
        if normKey:find(RACE_FOLDER_KEYS[i], 1, true) then
            return "Race"
        end
    end
    for i = 1, #GUN_FOLDER_KEYS do
        if normKey:find(GUN_FOLDER_KEYS[i], 1, true) then
            return "Gun"
        end
    end
    -- Phân tách Ghoul (Sanguine Art = Melee) khỏi RaceAwakenings.Ghoul, Talon khỏi FTalon (Phoenix), Angel/Angel2 (Divine Art) khỏi AngelQuest
    if normKey == "ghoul" or normKey == "angel" or normKey == "angel2"
        or normKey == "combat" or normKey == "talon" or normKey:sub(1, 5) == "talon"
    then
        return "Melee"
    end
    for i = 1, #MELEE_FOLDER_KEYS do
        if normKey:find(MELEE_FOLDER_KEYS[i], 1, true) then
            return "Melee"
        end
    end
    if normKey == "buddy" or normKey == "anchor" or normKey == "weapons" then
        return "Sword"
    end
    for i = 1, #SWORD_FOLDER_KEYS do
        if normKey:find(SWORD_FOLDER_KEYS[i], 1, true) then
            return "Sword"
        end
    end
    return nil
end

local function rebuildToolEffectMap()
    table.clear(effectPrefixToCategory)
    local function scanContainer(parentObj)
        if not parentObj then
            return
        end
        for _, tool in ipairs(parentObj:GetChildren()) do
            local cat = getToolCategory(tool)
            if cat then
                local toolKey = normalizeEffectKey(tool.Name)
                if #toolKey >= 3 and not GENERIC_EFFECT_PREFIXES[toolKey] then
                    effectPrefixToCategory[toolKey] = cat
                end
                local effRefs = tool:GetAttribute("EffectReferences")
                if type(effRefs) == "string" and effRefs ~= "" then
                    for entry in effRefs:gmatch("[^#]+") do
                        local rootToken = entry:match("^([^%.]+)")
                        local rawRootKey = normalizeEffectKey(rootToken)
                        local strippedKey = rawRootKey:gsub("%d+$", "")
                        local explicitCat = matchExplicitWeaponKey(rawRootKey) or matchExplicitWeaponKey(strippedKey)
                        -- Giữ nguyên số phiên bản nếu tên gốc là từ khóa chung và không để Trái chiếm tên vũ khí khác (vd: SuperhumanV2 trong Dragon-Dragon)
                        local rootKey = GENERIC_EFFECT_PREFIXES[strippedKey] and rawRootKey or strippedKey
                        if (not explicitCat or explicitCat == cat) and #rootKey >= 4 and not GENERIC_EFFECT_PREFIXES[rootKey] then
                            if effectPrefixToCategory[rootKey] == nil then
                                effectPrefixToCategory[rootKey] = cat
                            end
                        end
                    end
                end
            end
        end
    end
    scanContainer(LocalPlayer:FindFirstChild("Backpack"))
    scanContainer(LocalPlayer.Character)
end

local function getVfxFolderCategory(folderName)
    local norm = normalizeEffectKey((folderName or ""):gsub("FruitVFXColor$", ""):gsub("VFXColor$", ""))
    local explicitCat = matchExplicitWeaponKey(norm)
    if explicitCat then
        return explicitCat
    end
    if norm ~= "" and effectPrefixToCategory[norm] then
        return effectPrefixToCategory[norm]
    end
    return "Fruit"
end

local FRUIT_ANCHOR_PREFIXES = {
    "control", "opeope", "opefruit", "domain", "cdagger", "cfist", "xfist", "varenadimension",
    "xworld", "xportal", "xspikes", "vportal", "cportal", "portal", "spaceatmosphere",
    "pain", "kitsune", "yeti", "fiendyeti", "tiger", "leopard", "dough", "gas", "hellfire", "venom",
    "spirit", "shadow", "quake", "buddha", "magnet", "gravity", "revive",
    "dino", "trex", "mammoth", "blizzard", "phoenix", "rumble", "lightning2", "lightningfruit",
    "magma", "flame", "celestial", "oni", "creation", "eagle", "diamondrework", "controlrework",
    "bomb2", "doghouse", "tyrantcloudbreak", "dragon2", "dragonfruit", "dragoneastern", "dragonwestern",
    "dragonflight", "dragonmover", "dragonhitbox", "dragonxeffect", "dragonxdash",
    "dragontrailingcylinder", "focustrailfolderdragon2", "projectilefolderdragon2", "flyrockfolderdragon2",
    "screencolordtec", "m1weldfor"
}

local function matchExactNameToCategory(instName, isVisualLeaf)
    if type(instName) ~= "string" or instName == "" then
        return nil
    end
    local key = normalizeEffectKey(instName)
    if key == "" or GENERIC_EFFECT_PREFIXES[key] then
        return nil
    end
    if isVisualLeaf and (key == "part" or key == "meshpart" or key == "fire" or key == "smoke" or key == "light" or key == "pointlight" or key == "spotlight" or key == "highlight" or key == "sound" or key == "flame" or key == "boltpart") then
        return nil
    end
    local explicitCat = matchExplicitWeaponKey(key)
    if explicitCat then
        return explicitCat
    end
    if effectPrefixToCategory[key] then
        return effectPrefixToCategory[key]
    end
    if instName:match("^GhostProxyStorage_") or instName == "PainScreen" or instName == "SpaceAtmosphere" or instName:match("^Portal") or key:find("dragon2", 1, true) then
        return "Fruit"
    end
    for i = 1, #FRUIT_ANCHOR_PREFIXES do
        local p = FRUIT_ANCHOR_PREFIXES[i]
        if key == p or key:sub(1, #p) == p then
            return "Fruit"
        end
    end
    if key == "sand" or key:sub(1, 5) == "sandf" or key:sub(1, 5) == "sandz" or key:sub(1, 5) == "sandx" or key:sub(1, 5) == "sandc" or key:sub(1, 5) == "sandv" then
        return "Fruit"
    end
    if key == "ice" or key:sub(1, 4) == "icez" or key:sub(1, 4) == "icex" or key:sub(1, 5) == "icepa" or key:sub(1, 5) == "icesp" or key:sub(1, 5) == "icero" or key:sub(1, 5) == "icera" or key:sub(1, 5) == "icedr" then
        return "Fruit"
    end
    if key == "light2" or key:sub(1, 6) == "lightv" or key:sub(1, 6) == "lighta" or key:sub(1, 6) == "lightr" or key:sub(1, 6) == "lights" or key:sub(1, 6) == "lightk" then
        return "Fruit"
    end
    if key == "darkvortex" or key == "worldofdarkness" or key == "darkfruit" then
        return "Fruit"
    end
    if key == "ope" or key == "bladefruit" or key == "lovefruit" or key == "soundfruit" or key == "eaglefruit" or key == "bombfruit" or key == "worldofdarkness" then
        return "Fruit"
    end
    return nil
end

local function inferCategoryFromInstance(inst)
    if not inst then
        return nil
    end
    local ownerChar = LocalPlayer.Character
    local chain = {}
    local cur = inst
    local depth = 0
    while cur and cur ~= workspace and cur ~= worldOrigin and cur ~= Lighting and cur ~= workspace.Terrain and cur ~= ownerChar and depth < 8 do
        chain[#chain + 1] = cur
        cur = cur.Parent
        depth = depth + 1
    end
    -- Quét từ folder cha gần root xuống node con để folder vũ khí (DragonGatling, KabuchaXDragon, DragonHeadTween) không bị tên con ('Dragon', 'DragonModel') lấn át
    for i = #chain, 1, -1 do
        local node = chain[i]
        if node:IsA("Tool") then
            return getToolCategory(node)
        end
        if node:GetAttribute("IsControlPart") then
            return "Fruit"
        end
    end
    for i = #chain, 1, -1 do
        local node = chain[i]
        local cat = matchExactNameToCategory(node.Name, node == inst)
        if cat then
            return cat
        end
    end
    return nil
end

local syncWeaponFxTemplates = nil

local syncCharacterRaceVisuals = nil

local function syncNativeFruitVFXColors()
    rebuildToolEffectMap()
    for _, child in ipairs(LocalPlayer:GetChildren()) do
        if child:IsA("Folder") and (child.Name:match("VFXColor$") or child.Name:match("VFXColors$")) then
            local cat = getVfxFolderCategory(child.Name)
            applyNativeVFXPaletteFolder(child, getCompiledSkin(selectedSkins[cat], cat))
        end
    end
    local backpack = LocalPlayer:FindFirstChild("Backpack")
    if backpack then
        for _, tool in ipairs(backpack:GetChildren()) do
            local cat = getToolCategory(tool)
            if cat then
                local vf = tool:FindFirstChild("VFXColor")
                if vf then
                    applyNativeVFXPaletteFolder(vf, getCompiledSkin(selectedSkins[cat], cat))
                end
            end
        end
    end
    local char = LocalPlayer.Character
    if char then
        for _, tool in ipairs(char:GetChildren()) do
            local cat = getToolCategory(tool)
            if cat then
                local vf = tool:FindFirstChild("VFXColor")
                if vf then
                    applyNativeVFXPaletteFolder(vf, getCompiledSkin(selectedSkins[cat], cat))
                end
            end
        end
    end
    if syncWeaponFxTemplates then
        pcall(syncWeaponFxTemplates)
    end
    if syncCharacterRaceVisuals then
        pcall(syncCharacterRaceVisuals)
    end
end

trackConn(LocalPlayer.ChildAdded:Connect(function(child)
    if running and child:IsA("Folder") and (child.Name:match("VFXColor$") or child.Name:match("VFXColors$")) then
        local cat = getVfxFolderCategory(child.Name)
        applyNativeVFXPaletteFolder(child, getCompiledSkin(selectedSkins[cat], cat))
    end
end))
task.spawn(function()
    local bp = LocalPlayer:WaitForChild("Backpack", 10)
    if bp and running then
        trackConn(bp.ChildAdded:Connect(function(ch)
            if running and ch:IsA("Tool") then
                task.defer(syncNativeFruitVFXColors)
            end
        end))
    end
end)

-- ============================================================================
-- ĐỔI MÀU THỰC SỰ ICON TRONG Ô ĐỒ (HOTBAR / BACKPACK / INVENTORY, KHÔNG ĐÈ LỚP MÀU)
-- ============================================================================
local syncAllInventoryIcons
local queueIconSync
local cleanupIconPixelCache
local backpackConnAdd, backpackConnRem

do
    local REACT_CATEGORY_MAP = {
        Sword = "Sword",
        Gun = "Gun",
        Fruit = "Fruit",
        ["Blox Fruit"] = "Fruit",
        Melee = "Melee",
        ["Fighting Style"] = "Melee"
    }
    local origImgColors = setmetatable({}, { __mode = "k" })
    local desiredImgColors = setmetatable({}, { __mode = "k" })
    local origImgMeta = setmetatable({}, { __mode = "k" })
    local origAuxProps = setmetatable({}, { __mode = "k" })
    local desiredAuxColors = setmetatable({}, { __mode = "k" })
    local trackedAuxSet = setmetatable({}, { __mode = "k" })
    local trackedAuxObjs = {}
    local tplAuxDefaults = {}
    local origTxtColors = setmetatable({}, { __mode = "k" })
    local hookedSlotObjs = setmetatable({}, { __mode = "k" })
    local hookedContainers = setmetatable({}, { __mode = "k" })
    local displayCatCache = nil
    local sampledIconCache = {}
    local rawIconPixels = {}
    local recoloredEiCache = {}
    local editableSupported = (AssetService ~= nil and AssetService.CreateEditableImageAsync ~= nil and AssetService.CreateEditableImage ~= nil and typeof(Content) == "table" and Content.fromObject ~= nil)
    local toolBaseCache = {}
    local syncQueued = false
    local updatingIconNow = false

    local KNOWN_ICON_BASE = {
        -- Swords
        ["hallowscythe"] = { 0.28, 0.19, 0.28, 0.22 },
        ["curseddualkatana"] = { 0.56, 0.24, 0.38, 0.36 },
        ["darkblade"] = { 0.24, 0.68, 0.34, 0.42 },
        ["truetriplekatana"] = { 0.42, 0.72, 0.80, 0.62 },
        ["sharkanchor"] = { 0.28, 0.72, 0.88, 0.56 },
        ["foxlamp"] = { 0.26, 0.78, 0.96, 0.62 },
        ["spikeytrident"] = { 0.34, 0.68, 0.88, 0.58 },
        ["tushita"] = { 0.44, 0.82, 0.94, 0.68 },
        ["yama"] = { 0.84, 0.24, 0.26, 0.48 },
        ["buddysword"] = { 0.88, 0.56, 0.68, 0.68 },
        ["canvander"] = { 0.46, 0.78, 0.74, 0.66 },
        ["darkdagger"] = { 0.32, 0.66, 0.52, 0.46 },
        ["twinhooks"] = { 0.42, 0.68, 0.58, 0.56 },
        ["dragonheart"] = { 0.86, 0.38, 0.24, 0.52 },
        ["flail"] = { 0.62, 0.74, 0.52, 0.66 },
        ["saber"] = { 0.78, 0.74, 0.38, 0.68 },
        ["rengoku"] = { 0.82, 0.32, 0.26, 0.48 },
        ["shisui"] = { 0.62, 0.38, 0.84, 0.54 },
        ["saddi"] = { 0.80, 0.68, 0.32, 0.62 },
        ["wando"] = { 0.40, 0.74, 0.56, 0.56 },
        ["kokoblade"] = { 0.34, 0.74, 0.92, 0.62 },
        ["polev2"] = { 0.46, 0.78, 0.96, 0.68 },
        ["midnightblade"] = { 0.34, 0.36, 0.78, 0.42 },
        ["gravityblade"] = { 0.56, 0.32, 0.82, 0.50 },
        ["dragontrident"] = { 0.48, 0.62, 0.78, 0.58 },
        -- Guns
        ["soulguitar"] = { 0.18, 0.80, 0.94, 0.56 },
        ["skullguitar"] = { 0.18, 0.80, 0.94, 0.56 },
        ["dragonstorm"] = { 0.90, 0.44, 0.20, 0.58 },
        ["kabucha"] = { 0.58, 0.76, 0.34, 0.62 },
        ["acidumrifle"] = { 0.46, 0.86, 0.34, 0.64 },
        ["serpentbow"] = { 0.52, 0.78, 0.40, 0.58 },
        ["venombow"] = { 0.66, 0.32, 0.80, 0.50 },
        ["bizarrerifle"] = { 0.64, 0.38, 0.78, 0.52 },
        ["bazooka"] = { 0.62, 0.56, 0.46, 0.54 },
        -- Melee
        ["sanguineart"] = { 0.78, 0.26, 0.28, 0.48 },
        ["godhuman"] = { 0.48, 0.82, 0.96, 0.72 },
        ["dragontalon"] = { 0.88, 0.40, 0.18, 0.54 },
        ["electricclaw"] = { 0.32, 0.78, 0.96, 0.62 },
        ["sharkmankarate"] = { 0.26, 0.68, 0.92, 0.54 },
        ["deathstep"] = { 0.88, 0.44, 0.20, 0.56 },
        ["superhuman"] = { 0.46, 0.72, 0.84, 0.62 },
        ["darkstep"] = { 0.62, 0.36, 0.26, 0.44 },
        ["waterkungfu"] = { 0.28, 0.66, 0.90, 0.54 },
        ["electro"] = { 0.36, 0.76, 0.94, 0.62 },
        -- Fruits
        ["pain"] = { 0.90, 0.42, 0.24, 0.58 },
        ["portal"] = { 0.24, 0.78, 0.92, 0.58 },
        ["kitsune"] = { 0.28, 0.76, 0.98, 0.66 },
        ["dragon"] = { 0.86, 0.36, 0.22, 0.54 },
        ["dough"] = { 0.92, 0.82, 0.66, 0.80 },
        ["leopard"] = { 0.92, 0.72, 0.32, 0.72 },
        ["buddha"] = { 0.96, 0.80, 0.24, 0.78 },
        ["ice"] = { 0.34, 0.84, 0.98, 0.72 },
        ["flame"] = { 0.96, 0.44, 0.16, 0.60 },
        ["magma"] = { 0.90, 0.32, 0.16, 0.48 },
        ["light"] = { 0.98, 0.90, 0.36, 0.86 },
        ["dark"] = { 0.32, 0.22, 0.42, 0.28 },
        ["shadow"] = { 0.40, 0.24, 0.52, 0.32 },
        ["venom"] = { 0.66, 0.24, 0.82, 0.46 },
        ["spirit"] = { 0.82, 0.42, 0.74, 0.62 },
        ["control"] = { 0.36, 0.78, 0.96, 0.66 },
        ["trex"] = { 0.42, 0.76, 0.34, 0.56 },
        ["mammoth"] = { 0.68, 0.46, 0.30, 0.50 },
        ["gas"] = { 0.54, 0.32, 0.86, 0.48 },
        ["yeti"] = { 0.64, 0.86, 0.98, 0.82 },
        ["lightning"] = { 0.28, 0.78, 0.98, 0.66 },
        ["rumble"] = { 0.28, 0.78, 0.98, 0.66 },
        ["blizzard"] = { 0.46, 0.84, 0.98, 0.74 },
        ["phoenix"] = { 0.40, 0.78, 0.94, 0.66 },
        ["love"] = { 0.96, 0.44, 0.72, 0.66 },
        ["sound"] = { 0.84, 0.44, 0.86, 0.62 },
        ["creation"] = { 0.44, 0.76, 0.94, 0.66 },
        ["blade"] = { 0.62, 0.66, 0.74, 0.62 },
        ["eagle"] = { 0.74, 0.58, 0.40, 0.58 },
        ["quake"] = { 0.44, 0.72, 0.92, 0.64 },
        ["gravity"] = { 0.56, 0.28, 0.78, 0.44 }
    }

    local function normalizeIconKey(itemName)
        if type(itemName) ~= "string" or itemName == "" then
            return ""
        end
        local s = itemName:lower():gsub("^plastic%s+", "")
        local a, b = s:match("^([%w%-%s]+)%-([%w%-%s]+)$")
        if a and a == b then
            s = a
        end
        s = s:gsub("%b()", ""):gsub("[^%w]+", "")
        return s
    end

    local function readKnownIconBase(normKey)
        if normKey == "" then
            return nil, nil
        end
        local row = KNOWN_ICON_BASE[normKey]
        if row then
            return Color3.new(row[1], row[2], row[3]), row[4]
        end
        for k, v in pairs(KNOWN_ICON_BASE) do
            if #k >= 4 and normKey:find(k, 1, true) then
                return Color3.new(v[1], v[2], v[3]), v[4]
            end
        end
        return nil, nil
    end

    local function sampleEditableImagePixels(ei, off, sz)
        local eiSize = ei.Size
        if not eiSize or eiSize.X < 4 or eiSize.Y < 4 then
            return nil, nil, nil
        end
        local rx, ry, rw, rh = 0, 0, eiSize.X, eiSize.Y
        if sz.X >= 8 and sz.Y >= 8 then
            if off.X >= 0 and off.Y >= 0 and (off.X + sz.X) <= eiSize.X and (off.Y + sz.Y) <= eiSize.Y then
                rx, ry, rw, rh = off.X, off.Y, sz.X, sz.Y
            elseif (off.X + sz.X) > eiSize.X and eiSize.X <= 1024 then
                local origDim = (math.max(off.X + sz.X, off.Y + sz.Y) <= 2048) and 2048 or 4096
                local sc = eiSize.X / origDim
                local sx, sy = math.floor(off.X * sc + 0.5), math.floor(off.Y * sc + 0.5)
                local sw = math.min(math.max(8, math.floor(sz.X * sc + 0.5)), eiSize.X - sx)
                local sh = math.min(math.max(8, math.floor(sz.Y * sc + 0.5)), eiSize.Y - sy)
                if sx >= 0 and sy >= 0 and (sx + sw) <= eiSize.X and (sy + sh) <= eiSize.Y then
                    rx, ry, rw, rh = sx, sy, sw, sh
                end
            end
        end
        local buf = ei:ReadPixelsBuffer(Vector2.new(rx, ry), Vector2.new(rw, rh))
        if not buf then
            return nil, nil, nil
        end
        local stepX = math.max(1, math.floor(rw / 14))
        local stepY = math.max(1, math.floor(rh / 14))
        local padX = math.floor(rw * 0.10)
        local padY = math.floor(rh * 0.10)
        local rSum, gSum, bSum, wSum = 0, 0, 0, 0
        local lumSum, lumCnt = 0, 0
        for iy = padY, rh - 1 - padY, stepY do
            local rowOff = iy * rw
            for ix = padX, rw - 1 - padX, stepX do
                local idx = (rowOff + ix) * 4
                local a = buffer.readu8(buf, idx + 3) / 255
                if a >= 0.25 then
                    local r = buffer.readu8(buf, idx) / 255
                    local g = buffer.readu8(buf, idx + 1) / 255
                    local b = buffer.readu8(buf, idx + 2) / 255
                    local mx = math.max(r, g, b)
                    local mn = math.min(r, g, b)
                    local lum = r * 0.299 + g * 0.587 + b * 0.114
                    lumSum = lumSum + lum
                    lumCnt = lumCnt + 1
                    local sat = (mx > 0.02) and ((mx - mn) / mx) or 0
                    local w = a * (0.18 + sat * 2.1) * (0.25 + mx * 0.75)
                    rSum = rSum + r * w
                    gSum = gSum + g * w
                    bSum = bSum + b * w
                    wSum = wSum + w
                end
            end
        end
        if wSum <= 0.05 or lumCnt < 3 then
            return nil, nil, nil
        end
        return Color3.new(
            math.clamp(rSum / wSum, 0.04, 1),
            math.clamp(gSum / wSum, 0.04, 1),
            math.clamp(bSum / wSum, 0.04, 1)
        ), math.clamp(lumSum / lumCnt, 0.12, 0.95), { buf = buf, w = rw, h = rh }
    end

    local function makeImgRectKey(assetStr, off, sz)
        return string.format("%s|%d,%d|%d,%d", assetStr, math.floor(off.X + 0.5), math.floor(off.Y + 0.5), math.floor(sz.X + 0.5), math.floor(sz.Y + 0.5))
    end

    local function trySampleIconPixels(img, metaOverride)
        local assetStr = metaOverride and metaOverride.Image or img.Image
        if type(assetStr) ~= "string" or assetStr == "" then
            return nil
        end
        local off = metaOverride and metaOverride.RectOff or img.ImageRectOffset
        local sz = metaOverride and metaOverride.RectSize or img.ImageRectSize
        local rectKey = makeImgRectKey(assetStr, off, sz)
        local cached = sampledIconCache[rectKey]
        if cached ~= nil then
            return (type(cached) == "table") and cached or nil, rectKey
        end
        sampledIconCache[rectKey] = false
        if editableSupported then
            task.spawn(function()
                local ok, ei = pcall(function()
                    if typeof(Content) == "table" and Content.fromUri then
                        return AssetService:CreateEditableImageAsync(Content.fromUri(assetStr))
                    end
                    return AssetService:CreateEditableImageAsync(assetStr)
                end)
                if ok and ei then
                    local okRead, col, lum, crop = pcall(sampleEditableImagePixels, ei, off, sz)
                    pcall(function()
                        ei:Destroy()
                    end)
                    if okRead and col then
                        sampledIconCache[rectKey] = { color = col, luma = lum }
                        if crop and crop.w <= 256 and crop.h <= 256 then
                            rawIconPixels[rectKey] = crop
                        end
                        if running then
                            queueIconSync()
                        end
                    end
                else
                    rawIconPixels[rectKey] = false
                end
            end)
        end
        return nil, rectKey
    end

    local function getOrBuildRecoloredEditableImage(rectKey, comp)
        local raw = rawIconPixels[rectKey]
        if not (editableSupported and type(raw) == "table" and raw.buf) then
            return nil
        end
        local c1 = adjustColorTone(comp.slots[1], 0.14, 1.05)
        local c2 = adjustColorTone(comp.slots[2]:Lerp(comp.slots[1], 0.65), 0.16, 1.05)
        local c3 = adjustColorTone(comp.slots[3], 0.20, 1.05)
        local sk = string.format("%d_%d_%d|%d_%d_%d|%d_%d_%d",
            math.floor(c1.R * 255), math.floor(c1.G * 255), math.floor(c1.B * 255),
            math.floor(c2.R * 255), math.floor(c2.G * 255), math.floor(c2.B * 255),
            math.floor(c3.R * 255), math.floor(c3.G * 255), math.floor(c3.B * 255)
        )
        local ck = rectKey .. "::" .. sk
        local hit = recoloredEiCache[ck]
        if hit ~= nil then
            return hit or nil
        end
        recoloredEiCache[ck] = false
        local okBuild, outEi = pcall(function()
            local newEi = AssetService:CreateEditableImage({ Size = Vector2.new(raw.w, raw.h) })
            local w, h = raw.w, raw.h
            local srcBuf = raw.buf
            local dstBuf = buffer.create(w * h * 4)
            local whiteFac = comp.whiteness or 0
            local c1R, c1G, c1B = c1.R, c1.G, c1.B
            local c2R, c2G, c2B = c2.R, c2.G, c2.B
            local c3R, c3G, c3B = c3.R, c3.G, c3.B
            local isBlack = math.max(c1R, c1G, c1B, c2R, c2G, c2B) < 0.24 and whiteFac < 0.05

            for iy = 0, h - 1 do
                local ny = iy / math.max(1, h - 1)
                local rowOff = iy * w
                for ix = 0, w - 1 do
                    local idx = (rowOff + ix) * 4
                    local a = buffer.readu8(srcBuf, idx + 3)
                    if a > 0 then
                        local r = buffer.readu8(srcBuf, idx) / 255
                        local g = buffer.readu8(srcBuf, idx + 1) / 255
                        local b = buffer.readu8(srcBuf, idx + 2) / 255
                        local t = math.clamp((ix / math.max(1, w - 1)) * 0.55 + ny * 0.45, 0, 1)
                        local tr, tg, tb
                        if t < 0.5 then
                            local k = t * 2
                            tr = c1R + (c2R - c1R) * k
                            tg = c1G + (c2G - c1G) * k
                            tb = c1B + (c2B - c1B) * k
                        else
                            local k = (t - 0.5) * 2
                            tr = c2R + (c3R - c2R) * k
                            tg = c2G + (c3G - c2G) * k
                            tb = c2B + (c3B - c2B) * k
                        end
                        local lum = r * 0.299 + g * 0.587 + b * 0.114
                        local shade
                        if isBlack then
                            shade = (lum < 0.12) and (0.20 + lum) or math.clamp(0.45 + lum * 0.9, 0.35, 1.35)
                        elseif whiteFac > 0.25 then
                            shade = (lum < 0.12) and (0.22 + lum * 1.4) or math.clamp(0.68 + math.pow(lum, 0.55) * 0.32, 0.45, 1.0)
                        else
                            shade = (lum < 0.12) and (0.25 + lum * 1.5) or math.clamp(0.38 + math.pow(lum, 0.55) * 0.62, 0.32, 1.0)
                        end
                        buffer.writeu8(dstBuf, idx, math.clamp(math.floor(tr * shade * 255 + 0.5), 0, 255))
                        buffer.writeu8(dstBuf, idx + 1, math.clamp(math.floor(tg * shade * 255 + 0.5), 0, 255))
                        buffer.writeu8(dstBuf, idx + 2, math.clamp(math.floor(tb * shade * 255 + 0.5), 0, 255))
                        buffer.writeu8(dstBuf, idx + 3, a)
                    else
                        buffer.writeu8(dstBuf, idx + 3, 0)
                    end
                end
            end
            newEi:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), dstBuf)
            return newEi
        end)
        if okBuild and outEi then
            recoloredEiCache[ck] = outEi
            return outEi
        end
        return nil
    end

    local function extractUntouchedToolBase(tool, itemName, normKey)
        if normKey ~= "" and toolBaseCache[normKey] ~= nil then
            local c = toolBaseCache[normKey]
            return c and c.color or nil, c and c.luma or nil
        end
        local rSum, gSum, bSum, wSum = 0, 0, 0, 0
        local function addSampleColor(col, weightMult)
            if typeof(col) ~= "Color3" then
                return
            end
            local mx = math.max(col.R, col.G, col.B)
            local mn = math.min(col.R, col.G, col.B)
            local sat = (mx > 0.02) and ((mx - mn) / mx) or 0
            local w = (weightMult or 1) * (0.25 + sat * 2.0) * (0.30 + mx * 0.70)
            rSum = rSum + col.R * w
            gSum = gSum + col.G * w
            bSum = bSum + col.B * w
            wSum = wSum + w
        end

        local vfx = (tool and tool:FindFirstChild("VFXColor")) or (normKey ~= "" and LocalPlayer:FindFirstChild(itemName .. "FruitVFXColor"))
        local def = vfx and vfx:FindFirstChild("Default")
        if def then
            addSampleColor(def:GetAttribute("Default_Color1"), 1.6)
            addSampleColor(def:GetAttribute("Default_Color2"), 1.2)
            addSampleColor(def:GetAttribute("Default_Color3"), 1.0)
        end

        local pg = LocalPlayer:FindFirstChild("PlayerGui")
        local wCache = pg and pg:FindFirstChild("WeaponAssetCache")
        local assetModel = nil
        if wCache then
            local wAttr = tool and tool:GetAttribute("WeaponAssetName")
            if type(wAttr) == "string" and wAttr ~= "" then
                assetModel = wCache:FindFirstChild(wAttr)
            end
            if not assetModel and type(itemName) == "string" and itemName ~= "" then
                assetModel = wCache:FindFirstChild(itemName) or wCache:FindFirstChild(normKey)
            end
        end
        if assetModel then
            for _, d in ipairs(assetModel:GetDescendants()) do
                if not coloredObjects[d] then
                    if d:IsA("BasePart") and d.Transparency < 0.95 then
                        local w = (d.Material == Enum.Material.Neon) and 1.8 or 0.9
                        addSampleColor(d.Color, w)
                    elseif d:IsA("ParticleEmitter") or d:IsA("Trail") then
                        local kps = d.Color and d.Color.Keypoints
                        if kps and #kps > 0 then
                            addSampleColor(kps[1].Value, 1.3)
                        end
                    end
                end
            end
        end

        if wSum > 0.05 then
            local c = Color3.new(math.clamp(rSum / wSum, 0.06, 1), math.clamp(gSum / wSum, 0.06, 1), math.clamp(bSum / wSum, 0.06, 1))
            local lum = math.clamp(c.R * 0.299 + c.G * 0.587 + c.B * 0.114, 0.16, 0.92)
            if normKey ~= "" then
                toolBaseCache[normKey] = { color = c, luma = lum }
            end
            return c, lum
        end
        if normKey ~= "" and (assetModel or def) then
            toolBaseCache[normKey] = false
        end
        return nil, nil
    end

    local function detectIconBaseInfo(img, itemName, tool)
        local nativeTint = origImgColors[img] or img.ImageColor3
        local hasNativeTint = nativeTint and (math.abs(nativeTint.R - 1) > 0.04 or math.abs(nativeTint.G - 1) > 0.04 or math.abs(nativeTint.B - 1) > 0.04)

        local sampled = trySampleIconPixels(img)
        if sampled then
            local col = sampled.color
            local lum = sampled.luma
            if hasNativeTint then
                col = Color3.new(col.R * nativeTint.R, col.G * nativeTint.G, col.B * nativeTint.B)
                lum = math.clamp(col.R * 0.299 + col.G * 0.587 + col.B * 0.114, 0.12, 0.95)
            end
            return col, lum
        end

        local normKey = normalizeIconKey(itemName)
        local knownCol, knownLum = readKnownIconBase(normKey)
        if knownCol then
            if hasNativeTint then
                knownCol = Color3.new(knownCol.R * nativeTint.R, knownCol.G * nativeTint.G, knownCol.B * nativeTint.B)
                knownLum = math.clamp(knownCol.R * 0.299 + knownCol.G * 0.587 + knownCol.B * 0.114, 0.12, 0.95)
            end
            return knownCol, knownLum
        end

        local toolCol, toolLum = extractUntouchedToolBase(tool, itemName, normKey)
        if toolCol then
            return toolCol, toolLum
        end

        if hasNativeTint then
            local lum = math.clamp(nativeTint.R * 0.299 + nativeTint.G * 0.587 + nativeTint.B * 0.114, 0.14, 0.95)
            return nativeTint, lum
        end
        return Color3.new(0.72, 0.72, 0.72), 0.70
    end

    local function solveCompensatedStop(baseCol, targetCol, brightBoost, floorVal)
        local tAdj = adjustColorTone(targetCol, brightBoost, 1.08)
        local tCol = Color3.new(
            math.max(floorVal, tAdj.R),
            math.max(floorVal, tAdj.G),
            math.max(floorVal, tAdj.B)
        )
        local tMax = math.max(tCol.R, tCol.G, tCol.B, 0.05)

        local bMax = math.max(baseCol.R, baseCol.G, baseCol.B, 0.05)
        local nr = baseCol.R / math.max(0.32, bMax)
        local ng = baseCol.G / math.max(0.32, bMax)
        local nb = baseCol.B / math.max(0.32, bMax)
        local nMean = (nr + ng + nb) / 3
        nr = math.max(0.42, nr * 0.58 + nMean * 0.42)
        ng = math.max(0.42, ng * 0.58 + nMean * 0.42)
        nb = math.max(0.42, nb * 0.58 + nMean * 0.42)

        local wr = tCol.R / nr
        local wg = tCol.G / ng
        local wb = tCol.B / nb
        local wMax = math.max(wr, wg, wb, 0.01)
        local compR = (wr / wMax) * tMax
        local compG = (wg / wMax) * tMax
        local compB = (wb / wMax) * tMax

        local clash = math.clamp((math.abs(baseCol.R - tCol.R) + math.abs(baseCol.G - tCol.G) + math.abs(baseCol.B - tCol.B)) * 0.5, 0, 1)
        local compAlpha = math.clamp(0.16 + clash * 0.22, 0.16, 0.38)

        return Color3.new(
            math.clamp(tCol.R + (compR - tCol.R) * compAlpha, 0, 1),
            math.clamp(tCol.G + (compG - tCol.G) * compAlpha, 0, 1),
            math.clamp(tCol.B + (compB - tCol.B) * compAlpha, 0, 1)
        )
    end

    local function buildIconGradientFallback(img, itemName, tool, comp)
        local baseCol = detectIconBaseInfo(img, itemName, tool)
        local wBoost = comp.whiteness or 0
        local midTarget = comp.slots[2]:Lerp(comp.slots[1], 0.70)
        local s1 = solveCompensatedStop(baseCol, comp.slots[1], math.min(0.85, 0.28 + wBoost * 0.35), 0.24)
        local s2 = solveCompensatedStop(baseCol, midTarget,     math.min(0.85, 0.26 + wBoost * 0.38), 0.24)
        local s3 = solveCompensatedStop(baseCol, comp.slots[3], math.min(0.85, 0.34 + wBoost * 0.35), 0.28)
        return ColorSequence.new({
            ColorSequenceKeypoint.new(0, s1),
            ColorSequenceKeypoint.new(0.5, s2),
            ColorSequenceKeypoint.new(1, s3)
        })
    end

    local function getDisplayCategoryMap()
        if displayCatCache ~= nil then
            return displayCatCache
        end
        displayCatCache = {}
        local ic = ReplicatedStorage:FindFirstChild("ItemConfig")
        local data = ic and ic:FindFirstChild("Data")
        local dispMod = data and data:FindFirstChild("Display")
        if dispMod then
            local ok, rows = pcall(require, dispMod)
            if ok and type(rows) == "table" then
                for i = 1, #rows do
                    local row = rows[i]
                    local rawCat = type(row) == "table" and type(row.Category) == "string" and (row.Category:gsub("<[^>]+>", ""):gsub("^%s+", ""):gsub("%s+$", "")) or nil
                    local mapped = rawCat and REACT_CATEGORY_MAP[rawCat] or nil
                    if mapped then
                        if type(row.Name) == "string" and row.Name ~= "" then
                            displayCatCache[row.Name] = mapped
                        end
                        if type(row.Title) == "string" and row.Title ~= "" then
                            displayCatCache[row.Title] = mapped
                        end
                        if type(row.Id) == "string" and row.Id ~= "" and row.Id:sub(1, 2) ~= "--" then
                            local cleanId = row.Id:gsub("%s*%[.-%]%s*$", "")
                            if cleanId ~= "" then
                                displayCatCache[cleanId] = mapped
                            end
                        end
                    end
                end
            end
        end
        return displayCatCache
    end

    local function ensureTemplateAuxDefaults(bpGui)
        if next(tplAuxDefaults) ~= nil or not bpGui then
            return
        end
        local tpl = bpGui:FindFirstChild("Template")
        if not tpl then
            return
        end
        for _, name in ipairs({ "Border", "InnerGlow", "OutterGlow" }) do
            local ch = tpl:FindFirstChild(name)
            if ch and (ch:IsA("ImageLabel") or ch:IsA("ImageButton")) then
                tplAuxDefaults[name] = ch.ImageColor3
            end
        end
    end

    local function hookAuxObj(obj)
        if not (obj and (obj:IsA("ImageLabel") or obj:IsA("ImageButton"))) or hookedSlotObjs[obj] then
            return
        end
        hookedSlotObjs[obj] = true
        local function checkAuxDrift()
            if not running or updatingIconNow then
                return
            end
            local want = desiredAuxColors[obj] or origAuxProps[obj] or tplAuxDefaults[obj.Name]
            if want and obj.ImageColor3 ~= want then
                queueIconSync()
            end
        end
        trackConn(obj:GetPropertyChangedSignal("ImageColor3"):Connect(checkAuxDrift))
        trackConn(obj:GetPropertyChangedSignal("ImageTransparency"):Connect(checkAuxDrift))
        trackConn(obj:GetPropertyChangedSignal("Visible"):Connect(checkAuxDrift))
    end

    local function tintAuxIcon(obj, col, templateDefault)
        if not (obj and (obj:IsA("ImageLabel") or obj:IsA("ImageButton"))) then
            return
        end
        hookAuxObj(obj)
        if not trackedAuxSet[obj] then
            trackedAuxSet[obj] = true
            trackedAuxObjs[#trackedAuxObjs + 1] = obj
        end
        if col then
            if origAuxProps[obj] == nil then
                origAuxProps[obj] = templateDefault or obj.ImageColor3
            elseif templateDefault then
                origAuxProps[obj] = templateDefault
            end
            desiredAuxColors[obj] = col
            updatingIconNow = true
            obj.ImageColor3 = col
            updatingIconNow = false
        else
            local resetCol = templateDefault or origAuxProps[obj] or tplAuxDefaults[obj.Name]
            desiredAuxColors[obj] = nil
            if resetCol ~= nil then
                updatingIconNow = true
                obj.ImageColor3 = resetCol
                updatingIconNow = false
            end
            origAuxProps[obj] = nil
        end
    end

    local function hookIconImage(img)
        if not (img and img:IsA("ImageLabel")) or hookedSlotObjs[img] then
            return
        end
        hookedSlotObjs[img] = true
        local function onExternalImgPropChanged()
            if not updatingIconNow then
                origImgMeta[img] = nil
                queueIconSync()
            end
        end
        trackConn(img:GetPropertyChangedSignal("Image"):Connect(onExternalImgPropChanged))
        trackConn(img:GetPropertyChangedSignal("ImageRectOffset"):Connect(onExternalImgPropChanged))
        trackConn(img:GetPropertyChangedSignal("ImageRectSize"):Connect(onExternalImgPropChanged))
        trackConn(img:GetPropertyChangedSignal("Visible"):Connect(queueIconSync))
        trackConn(img:GetPropertyChangedSignal("ImageColor3"):Connect(function()
            local wantCol = desiredImgColors[img] or Color3.new(1, 1, 1)
            if running and not updatingIconNow and img:FindFirstChild("ModSkinIconGrad") and img.ImageColor3 ~= wantCol then
                queueIconSync()
            end
        end))
    end

    local function applyRealIconColor(img, comp, itemName, tool)
        if not (img and img:IsA("ImageLabel")) then
            return
        end
        hookIconImage(img)
        local foreignGrad = nil
        for _, ch in ipairs(img:GetChildren()) do
            if ch:IsA("UIGradient") and ch.Name ~= "ModSkinIconGrad" then
                foreignGrad = ch
                break
            end
        end
        local existing = img:FindFirstChild("ModSkinIconGrad")
        local existingVeil = img:FindFirstChild("ModSkinIconVeil")
        if existingVeil then
            existingVeil:Destroy()
        end

        local meta = origImgMeta[img]
        if comp and not foreignGrad then
            if not meta and type(img.Image) == "string" and img.Image ~= "" then
                meta = {
                    Image = img.Image,
                    RectOff = img.ImageRectOffset,
                    RectSize = img.ImageRectSize
                }
                origImgMeta[img] = meta
            end
            if origImgColors[img] == nil then
                origImgColors[img] = img.ImageColor3
            end

            local appliedPx = false
            if meta and editableSupported then
                local _, rectKey = trySampleIconPixels(img, meta)
                local outEi = rectKey and getOrBuildRecoloredEditableImage(rectKey, comp) or nil
                if outEi then
                    updatingIconNow = true
                    local okSet = pcall(function()
                        img.ImageRectOffset = Vector2.zero
                        img.ImageRectSize = Vector2.zero
                        img.ImageContent = Content.fromObject(outEi)
                    end)
                    updatingIconNow = false
                    if okSet then
                        appliedPx = true
                        if existing then
                            existing:Destroy()
                        end
                    end
                end
            end

            if not appliedPx then
                if meta then
                    local okRest = false
                    if img.Image ~= meta.Image or img.ImageRectOffset ~= meta.RectOff or img.ImageRectSize ~= meta.RectSize then
                        updatingIconNow = true
                        okRest = pcall(function()
                            img.Image = meta.Image
                            img.ImageRectOffset = meta.RectOff
                            img.ImageRectSize = meta.RectSize
                        end)
                        updatingIconNow = false
                    end
                    local _ = okRest
                end
                local grad = existing
                if not grad then
                    grad = Instance.new("UIGradient")
                    grad.Name = "ModSkinIconGrad"
                    grad.Rotation = 35
                    grad.Parent = img
                end
                grad.Color = buildIconGradientFallback(img, itemName, tool, comp)
            end

            updatingIconNow = true
            img.ImageColor3 = Color3.new(1, 1, 1)
            desiredImgColors[img] = img.ImageColor3
            updatingIconNow = false
        else
            if existing then
                existing:Destroy()
            end
            if meta then
                updatingIconNow = true
                pcall(function()
                    if typeof(Content) == "table" and Content.fromUri and meta.Image ~= "" then
                        img.ImageContent = Content.fromUri(meta.Image)
                    end
                    img.Image = meta.Image
                    img.ImageRectOffset = meta.RectOff
                    img.ImageRectSize = meta.RectSize
                end)
                updatingIconNow = false
                origImgMeta[img] = nil
            end
            desiredImgColors[img] = nil
            if origImgColors[img] ~= nil then
                updatingIconNow = true
                img.ImageColor3 = origImgColors[img]
                updatingIconNow = false
                origImgColors[img] = nil
            end
        end
    end

    cleanupIconPixelCache = function()
        for i = 1, #trackedAuxObjs do
            local obj = trackedAuxObjs[i]
            if obj then
                local resetCol = origAuxProps[obj] or tplAuxDefaults[obj.Name]
                desiredAuxColors[obj] = nil
                if resetCol ~= nil then
                    pcall(function()
                        updatingIconNow = true
                        obj.ImageColor3 = resetCol
                        updatingIconNow = false
                    end)
                end
                origAuxProps[obj] = nil
            end
        end
        table.clear(trackedAuxObjs)
        for k, v in pairs(recoloredEiCache) do
            if typeof(v) == "Instance" or (v and type(v) == "userdata") then
                pcall(function()
                    v:Destroy()
                end)
            end
            recoloredEiCache[k] = nil
        end
        table.clear(rawIconPixels)
    end

    local function applySlotTitleColor(titleLbl, comp)
        if not (titleLbl and titleLbl:IsA("TextLabel")) then
            return
        end
        local sub = titleLbl:FindFirstChild("TextLabel")
        if comp then
            if origTxtColors[titleLbl] == nil then
                origTxtColors[titleLbl] = {
                    c1 = titleLbl.TextColor3,
                    c2 = (sub and sub:IsA("TextLabel")) and sub.TextColor3 or nil
                }
            end
            titleLbl.TextColor3 = comp.primary
            if sub and sub:IsA("TextLabel") then
                sub.TextColor3 = comp.accent
            end
        else
            local orig = origTxtColors[titleLbl]
            if orig then
                titleLbl.TextColor3 = orig.c1
                if sub and sub:IsA("TextLabel") and orig.c2 then
                    sub.TextColor3 = orig.c2
                end
                origTxtColors[titleLbl] = nil
            end
        end
    end

    local function buildOwnedToolCatMap()
        local map = {}
        local tools = {}
        local function scanParent(parentObj)
            if not parentObj then
                return
            end
            for _, ch in ipairs(parentObj:GetChildren()) do
                local cat = getToolCategory(ch)
                if cat then
                    map[ch.Name] = cat
                    tools[ch.Name] = ch
                    if ch:GetAttribute("IsAprilFoolsFruit") then
                        map["Plastic " .. ch.Name] = cat
                        tools["Plastic " .. ch.Name] = ch
                    end
                end
            end
        end
        scanParent(LocalPlayer:FindFirstChild("Backpack"))
        scanParent(LocalPlayer.Character)
        return map, tools
    end

    local function readTileDisplayName(details)
        local parts = {}
        for i = 1, 5 do
            local line = details:FindFirstChild("Line-" .. i)
            if line and line:IsA("TextLabel") and line.Text ~= "" then
                parts[#parts + 1] = line.Text
            else
                break
            end
        end
        if #parts > 0 then
            return table.concat(parts, " ")
        end
        return nil
    end

    local function hookSlotFrame(slot, bpGui)
        if hookedSlotObjs[slot] then
            return
        end
        hookedSlotObjs[slot] = true
        trackConn(slot:GetAttributeChangedSignal("ItemName"):Connect(queueIconSync))
        trackConn(slot:GetPropertyChangedSignal("Visible"):Connect(queueIconSync))
        trackConn(slot.AncestryChanged:Connect(function(_, newParent)
            if not newParent or (bpGui and not slot:IsDescendantOf(bpGui)) then
                tintAuxIcon(slot:FindFirstChild("Border"), nil, tplAuxDefaults.Border)
                tintAuxIcon(slot:FindFirstChild("InnerGlow"), nil, tplAuxDefaults.InnerGlow)
                tintAuxIcon(slot:FindFirstChild("OutterGlow"), nil, tplAuxDefaults.OutterGlow)
                applySlotTitleColor(slot:FindFirstChild("Title"), nil)
                applyRealIconColor(slot:FindFirstChild("Image"), nil, nil, nil)
            end
        end))
        hookIconImage(slot:FindFirstChild("Image"))
        hookAuxObj(slot:FindFirstChild("Border"))
        hookAuxObj(slot:FindFirstChild("InnerGlow"))
        hookAuxObj(slot:FindFirstChild("OutterGlow"))
    end

    local function hookContainerOnce(container, hookVisibleOnly)
        if not container or hookedContainers[container] then
            return
        end
        hookedContainers[container] = true
        if hookVisibleOnly then
            trackConn(container:GetPropertyChangedSignal("Visible"):Connect(queueIconSync))
        else
            trackConn(container.ChildAdded:Connect(queueIconSync))
        end
    end

    syncAllInventoryIcons = function()
        local pg = LocalPlayer:FindFirstChild("PlayerGui")
        if not pg then
            return
        end
        local ownedMap, toolMap = {}, {}
        if running then
            ownedMap, toolMap = buildOwnedToolCatMap()
        end
        local dispMap = running and getDisplayCategoryMap() or {}

        local function resolveComp(name, explicitCat)
            if not (running and iconColorEnabled) then
                return nil
            end
            local cat = explicitCat or (name and (ownedMap[name] or dispMap[name])) or nil
            if cat and selectedSkins[cat] then
                return getCompiledSkin(selectedSkins[cat], cat)
            end
            return nil
        end

        -- 1. Ô đồ Hotbar & Túi phụ (`PlayerGui.Backpack.Hotbar` / `Inventory`)
        local bpGui = pg:FindFirstChild("Backpack")
        if bpGui then
            ensureTemplateAuxDefaults(bpGui)
            local hb = bpGui:FindFirstChild("Hotbar")
            local inv = bpGui:FindFirstChild("Inventory")
            local containers = {
                hb and hb:FindFirstChild("Container"),
                inv and inv:FindFirstChild("Container")
            }
            for i = 1, 2 do
                local cont = containers[i]
                if cont then
                    hookContainerOnce(cont, false)
                    for _, slot in ipairs(cont:GetChildren()) do
                        -- LocalScriptB clone mọi ô từ Template và giữ nguyên slot.Name == "Template", phân biệt bằng Attribute "ItemName"
                        if slot:IsA("GuiObject") and slot.Name ~= "Padd" and slot.Name ~= "More" then
                            hookSlotFrame(slot, bpGui)
                            local slotImg = slot:FindFirstChild("Image")
                            local slotTitle = slot:FindFirstChild("Title")
                            local itemName = slot:GetAttribute("ItemName")
                            local isDummy = not slot.Visible or (slotImg and slotImg.Image == "" and not origImgMeta[slotImg] and (not slotTitle or slotTitle.Text == ""))
                            local comp = (not isDummy and type(itemName) == "string" and itemName ~= "") and resolveComp(itemName, nil) or nil
                            applyRealIconColor(slotImg, comp, itemName, itemName and toolMap[itemName] or nil)
                            applySlotTitleColor(slotTitle, (comp and comp.category ~= "Race") and comp or nil)
                            tintAuxIcon(slot:FindFirstChild("Border"), comp and comp.primary:Lerp(Color3.new(1, 1, 1), 0.14) or nil, tplAuxDefaults.Border)
                            tintAuxIcon(slot:FindFirstChild("InnerGlow"), comp and comp.primary or nil, tplAuxDefaults.InnerGlow)
                            tintAuxIcon(slot:FindFirstChild("OutterGlow"), comp and comp.accent or nil, tplAuxDefaults.OutterGlow)
                        end
                    end
                end
            end
        end

        -- 2. Bảng Inventory lớn (`PlayerGui.Main.InventoryContainer` - Grid & Preview)
        local mainGui = pg:FindFirstChild("Main")
        local invCont = mainGui and mainGui:FindFirstChild("InventoryContainer")
        if invCont then
            hookContainerOnce(invCont, true)
            if invCont.Visible or not running or not iconColorEnabled then
                local left = invCont:FindFirstChild("Left")
                if left then
                    local leftName = left:FindFirstChild("ItemName")
                    local leftFrame = left:FindFirstChild("Frame")
                    local leftIcon = leftFrame and leftFrame:FindFirstChild("Icon")
                    local leftCat = leftFrame and leftFrame:FindFirstChild("Category")
                    if leftName and leftName:IsA("TextLabel") and not hookedContainers[leftName] then
                        hookedContainers[leftName] = true
                        trackConn(leftName:GetPropertyChangedSignal("Text"):Connect(queueIconSync))
                    end
                    local rawLeftCat = (leftCat and leftCat:IsA("TextLabel")) and leftCat.Text:gsub("<[^>]+>", ""):gsub("^%s+", ""):gsub("%s+$", "") or nil
                    local explicit = rawLeftCat and REACT_CATEGORY_MAP[rawLeftCat] or nil
                    local leftStr = (leftName and leftName:IsA("TextLabel")) and leftName.Text or nil
                    local comp = resolveComp(leftStr, explicit)
                    applyRealIconColor(leftIcon, comp, leftStr, leftStr and toolMap[leftStr] or nil)
                    if leftFrame then
                        tintAuxIcon(leftFrame:FindFirstChild("Glow"), comp and comp.primary or nil)
                        tintAuxIcon(leftFrame:FindFirstChild("Godrays"), comp and comp.accent or nil)
                        tintAuxIcon(leftFrame:FindFirstChild("IconOutline"), comp and comp.primary or nil)
                    end
                end

                local right = invCont:FindFirstChild("Right")
                local content = right and right:FindFirstChild("Content")
                local scroll = content and content:FindFirstChild("ScrollingFrame")
                if scroll then
                    hookContainerOnce(scroll, false)
                    for _, tile in ipairs(scroll:GetChildren()) do
                        if tile:IsA("GuiObject") then
                            local tileIcon = tile:FindFirstChild("Icon")
                            local details = tile:FindFirstChild("Details")
                            if tileIcon and tileIcon:IsA("ImageLabel") and details then
                                local catLbl = details:FindFirstChild("Category")
                                local rawCat = (catLbl and catLbl:IsA("TextLabel")) and catLbl.Text:gsub("<[^>]+>", ""):gsub("^%s+", ""):gsub("%s+$", "") or nil
                                local explicit = rawCat and REACT_CATEGORY_MAP[rawCat] or nil
                                local tileName = readTileDisplayName(details)
                                local comp = resolveComp(tileName, explicit)
                                applyRealIconColor(tileIcon, comp, tileName, tileName and toolMap[tileName] or nil)
                            end
                        end
                    end
                end
            end
        end

        -- Bảo đảm xóa sạch màu phụ cho mọi ô từng lưu nếu bị tháo/ẩn khỏi container
        if not (running and iconColorEnabled) then
            for idx = 1, #trackedAuxObjs do
                local aux = trackedAuxObjs[idx]
                if aux and desiredAuxColors[aux] ~= nil then
                    tintAuxIcon(aux, nil, tplAuxDefaults[aux.Name])
                end
            end
        end
    end

    local lastIconSyncAt = 0
    queueIconSync = function()
        if syncQueued or not running then
            return
        end
        syncQueued = true
        local elapsed = os.clock() - lastIconSyncAt
        if elapsed < 0.08 then
            task.delay(0.08 - elapsed, function()
                syncQueued = false
                if running then
                    lastIconSyncAt = os.clock()
                    syncAllInventoryIcons()
                end
            end)
        else
            task.defer(function()
                syncQueued = false
                if running then
                    lastIconSyncAt = os.clock()
                    syncAllInventoryIcons()
                end
            end)
        end
    end
end

local function hookPlayerBackpack(bp)
    if backpackConnAdd then
        backpackConnAdd:Disconnect()
        backpackConnAdd = nil
    end
    if backpackConnRem then
        backpackConnRem:Disconnect()
        backpackConnRem = nil
    end
    if not bp then
        return
    end
    backpackConnAdd = bp.ChildAdded:Connect(queueIconSync)
    backpackConnRem = bp.ChildRemoved:Connect(queueIconSync)
    queueIconSync()
end

if LocalPlayer:FindFirstChild("Backpack") then
    hookPlayerBackpack(LocalPlayer.Backpack)
end
trackConn(LocalPlayer.ChildAdded:Connect(function(ch)
    if running and ch.Name == "Backpack" and ch:IsA("Backpack") then
        hookPlayerBackpack(ch)
    end
end))

-- ============================================================================
-- ĐỔI MÀU TOÀN BỘ PART / MESH / VFX + VÒNG QUÉT GIỮ MÀU (ZERO-LEAK)
-- ============================================================================
local function isIgnoredOriginDescendant(inst)
    local cur = inst
    while cur and cur ~= worldOrigin do
        if cur.Parent == worldOrigin and IGNORED_ORIGIN_FOLDERS[cur.Name] then
            return true
        end
        cur = cur.Parent
    end
    return false
end

local function isOtherPlayersGhostStorage(inst)
    local cur = inst
    while cur and cur ~= worldOrigin do
        if cur.Name:match("^GhostProxyStorage_") and cur.Name ~= ("GhostProxyStorage_" .. LocalPlayer.Name) then
            return true
        end
        cur = cur.Parent
    end
    return false
end

local function getCharRoot()
    local char = LocalPlayer.Character
    return char, char and char:FindFirstChild("HumanoidRootPart")
end

local function getInstanceWorldPosition(inst)
    if inst:IsA("Attachment") then
        return inst.WorldPosition
    elseif inst:IsA("Beam") or inst:IsA("Trail") then
        local a0 = inst.Attachment0
        if a0 and a0:IsA("Attachment") then
            return a0.WorldPosition
        end
        local a1 = inst.Attachment1
        if a1 and a1:IsA("Attachment") then
            return a1.WorldPosition
        end
    elseif inst:IsA("BasePart") then
        if inst.Name == "AttachmentPairContainer" then
            local childAtt = inst:FindFirstChildOfClass("Attachment")
            if childAtt then
                return childAtt.WorldPosition
            end
            return nil
        end
        return inst.Position
    elseif inst:IsA("Model") then
        local ok, pivot = pcall(inst.GetPivot, inst)
        if ok and typeof(pivot) == "CFrame" then
            return pivot.Position
        end
    end
    local att = inst:FindFirstAncestorOfClass("Attachment")
    if att then
        return att.WorldPosition
    end
    local parentPart = inst:FindFirstAncestorWhichIsA("BasePart")
    if parentPart and not parentPart:IsA("Terrain") then
        if parentPart.Name == "AttachmentPairContainer" then
            local childAtt = parentPart:FindFirstChildOfClass("Attachment")
            if childAtt then
                return childAtt.WorldPosition
            end
            return nil
        end
        return parentPart.Position
    end
    return nil
end

local function isNearRoot(inst, root)
    if not root then
        return false
    end
    local pos = getInstanceWorldPosition(inst)
    if pos then
        return (pos - root.Position).Magnitude <= MAX_DISTANCE_FROM_CHAR
    end
    return true
end

local function safeClearMeshPartTex(mp)
    mp.TextureID = ""
end

local function safeClearSpecialMeshTex(sm)
    sm.TextureId = ""
end

local function safeDestroyInst(inst)
    if inst.Parent then
        inst:Destroy()
    end
end

local function safeSetSAColor(sa, c)
    sa.Color = c
end

local function safeSetSAEmissive(sa, c)
    sa.EmissiveTint = c
end

local function isVisualObject(inst)
    return inst:IsA("BasePart")
        or inst:IsA("SurfaceAppearance")
        or inst:IsA("SpecialMesh") or inst:IsA("FileMesh")
        or inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam")
        or inst:IsA("Fire") or inst:IsA("Smoke") or inst:IsA("Sparkles")
        or inst:IsA("Light") or inst:IsA("Decal") or inst:IsA("Texture")
        or inst:IsA("ImageLabel") or inst:IsA("ImageButton") or inst:IsA("UIGradient")
        or inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox")
        or inst:IsA("Frame") or inst:IsA("UIStroke") or inst:IsA("ViewportFrame")
        or inst:IsA("Highlight") or inst:IsA("SelectionBox") or inst:IsA("SelectionSphere")
        or inst:IsA("ColorCorrectionEffect") or inst:IsA("Atmosphere")
end

local function getInstanceRole(inst)
    local r = instColorRole[inst]
    if not r then
        roleCursor = (roleCursor % 3) + 1
        r = roleCursor
        instColorRole[inst] = r
    end
    return r
end

local function isSafeToStripMesh(inst)
    if not inst or not inst.Parent then
        return false
    end
    if inst:FindFirstChildOfClass("SurfaceAppearance") or inst:FindFirstChild("PartIcleProperties") then
        return false
    end
    if inst:GetAttribute("IsControlPart") or inst:GetAttribute("VFXScaled") or inst:GetAttribute("ContainsRetextureForRecolor") then
        return false
    end
    if inst:IsA("Tool") or inst:FindFirstAncestorOfClass("Tool") or inst:FindFirstAncestorOfClass("Accessory") then
        return false
    end
    local char = LocalPlayer.Character
    if char and inst:IsDescendantOf(char) and BODY_PART_NAMES[inst.Name] then
        return false
    end
    -- Giữ nguyên texture alpha cutout của chém/vòng khi Xóa Tex đang tắt; riêng mesh đầu rồng đặc (DragonTalon) vẫn xóa lớp vảy đỏ cam mặc định
    local isSolidDragonHead = (inst.Name == "Body_low" or inst.Name == "Cube_363" or inst.Name == "Cube_361.001")
    if not stripPartTextures and not isSolidDragonHead and inst:IsA("MeshPart") and inst.Transparency > 0.02 and inst.Material ~= Enum.Material.Neon then
        return false
    end
    local p = inst.Parent
    if p and (p:GetAttribute("ContainsRetextureForRecolor") or p:GetAttribute("VFXScaled") or p:FindFirstChild("PartIcleProperties")) then
        return false
    end
    return true
end

local function applyCompiledColor(inst, comp)
    if not (inst and inst.Parent and comp) then
        return
    end
    local role = getInstanceRole(inst)
    local nextRole = (role % 3) + 1
    if inst:IsA("BasePart") then
        if inst:IsA("UnionOperation") and not inst.UsePartColor then
            inst.UsePartColor = true
        end
        if inst:IsA("MeshPart") and inst.TextureID ~= "" and isSafeToStripMesh(inst) then
            pcall(safeClearMeshPartTex, inst)
        end
        -- Phối hợp 3 màu hài hòa (chỉ gán khi màu thực sự khác để tránh dirty render buffer)
        local tgtCol = comp.slots[(inst.Material == Enum.Material.Neon) and nextRole or role]
        if inst.Color ~= tgtCol then
            inst.Color = tgtCol
        end
    elseif inst:IsA("SurfaceAppearance") then
        pcall(safeSetSAColor, inst, comp.slots[role])
        pcall(safeSetSAEmissive, inst, comp.slots[nextRole])
    elseif inst:IsA("SpecialMesh") or inst:IsA("FileMesh") then
        if stripPartTextures and inst.TextureId ~= "" and isSafeToStripMesh(inst.Parent) then
            pcall(safeClearSpecialMeshTex, inst)
        end
        local tgtVec = comp.vecSlots[role]
        if inst.VertexColor ~= tgtVec then
            inst.VertexColor = tgtVec
        end
    elseif inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") then
        if inst.Color ~= comp.seqSet[role] then
            inst.Color = comp.seqSet[role]
        end
        local needBrightBoost = math.abs((comp.whiteScale or 1) - 1) > 0.04
            or math.abs(comp.brightness or 0) > 0.04
            or math.abs((comp.contrast or 1) - 1) > 0.04
        if needBrightBoost then
            if origFxBrightness[inst] == nil then
                origFxBrightness[inst] = inst.Brightness
            end
            local origBr = origFxBrightness[inst] or 1
            if origBr > 0.01 then
                local effBr = math.clamp(origBr * (comp.whiteScale or 1) * (0.85 + 0.15 * (comp.lightMult or 1)), 0.25, 6)
                if math.abs(inst.Brightness - effBr) > 0.01 then
                    inst.Brightness = effBr
                end
            end
        end
        if comp.whiteness and comp.whiteness > 0.05 then
            if origFxLightEmission[inst] == nil then
                origFxLightEmission[inst] = inst.LightEmission
            end
            local tgtLe = math.max(origFxLightEmission[inst] or 0, math.clamp(0.45 + comp.whiteness * 0.55, 0, 1))
            if math.abs(inst.LightEmission - tgtLe) > 0.01 then
                inst.LightEmission = tgtLe
            end
        elseif origFxLightEmission[inst] ~= nil then
            if math.abs(inst.LightEmission - origFxLightEmission[inst]) > 0.01 then
                inst.LightEmission = origFxLightEmission[inst]
            end
        end
    elseif inst:IsA("UIGradient") then
        inst.Color = comp.seqSet[role]
    elseif inst:IsA("Fire") then
        inst.Color = comp.slots[role]
        inst.SecondaryColor = comp.slots[nextRole]
    elseif inst:IsA("Smoke") then
        inst.Color = comp.slots[role]
    elseif inst:IsA("Sparkles") then
        inst.SparkleColor = comp.slots[nextRole]
    elseif inst:IsA("Light") then
        inst.Color = comp.slots[nextRole]
        if origFxBrightness[inst] == nil then
            origFxBrightness[inst] = inst.Brightness
        end
        local origLBr = origFxBrightness[inst] or 1
        if origLBr > 0.01 then
            inst.Brightness = math.clamp(origLBr * (comp.lightMult or 1), 0.2, 12)
        end
    elseif inst:IsA("Decal") or inst:IsA("Texture") then
        inst.Color3 = comp.slots[role]
    elseif inst:IsA("ImageLabel") or inst:IsA("ImageButton") then
        inst.ImageColor3 = comp.slots[role]
    elseif inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox") then
        inst.TextColor3 = comp.slots[role]
        inst.TextStrokeColor3 = comp.slots[nextRole]
    elseif inst:IsA("Frame") then
        if inst.BackgroundTransparency < 1 then
            inst.BackgroundColor3 = comp.slots[role]
        end
    elseif inst:IsA("UIStroke") then
        inst.Color = comp.slots[nextRole]
    elseif inst:IsA("ViewportFrame") then
        inst.ImageColor3 = comp.primary
        inst.LightColor = comp.accent
        inst.Ambient = comp.secondary
    elseif inst:IsA("Highlight") then
        inst.FillColor = comp.slots[1]
        inst.OutlineColor = comp.slots[3]
    elseif inst:IsA("SelectionBox") or inst:IsA("SelectionSphere") then
        inst.Color3 = comp.slots[1]
        inst.SurfaceColor3 = comp.secondary
    elseif inst:IsA("ColorCorrectionEffect") then
        local c = inst.TintColor
        if inst.Name == "PortalXColor" or (math.max(c.R, c.G, c.B) - math.min(c.R, c.G, c.B)) > 0.05 then
            inst.TintColor = comp.slots[2]:Lerp(Color3.new(1, 1, 1), 0.18 + (comp.whiteness or 0) * 0.25)
            if origCCBrightness[inst] == nil then
                origCCBrightness[inst] = inst.Brightness
            end
            inst.Brightness = origCCBrightness[inst] + (comp.whiteness or 0) * 0.22
        end
    elseif inst:IsA("Atmosphere") then
        inst.Color = comp.slots[1]
        inst.Decay = comp.secondary
    end
end

-- Đồng bộ màu trực tiếp trên prefab vũ khí trong ReplicatedStorage.FX & EffectContainer
-- giúp Trail/MeshPart/Beam (DragonTalon, Godhuman, Sharkman, Sanguine, v.v.) mang sẵn màu mới từ frame 0 khi :Clone()
do
    local TEMPLATE_EXACT_CATS = {
        combat = "Melee",
        combats = "Melee",
        ghoul = "Melee",
        talon = "Melee",
        dragontalon = "Melee",
        superhuman = "Melee",
        superhumanv2 = "Melee",
        sharkman = "Melee",
        sharkman2 = "Melee",
        electro = "Melee",
        electrov2 = "Melee",
        deathstep = "Melee",
        deathstep2 = "Melee",
        waterkungfu = "Melee",
        soulguitareffects = "Gun",
        gunm1 = "Gun",
        dualflintlocks = "Gun",
        flintlock = "Gun",
        magmagun = "Gun",
        musket = "Gun",
        refinedslingshot = "Gun",
        longsword = "Sword",
        pole1stform = "Sword",
    }
    local savedTplProps = setmetatable({}, { __mode = "k" })
    local appliedTplKey = { Sword = "OFF", Gun = "OFF", Melee = "OFF" }
    local fxRootRef, ecRootRef

    local function getTemplateFolderCategory(folderName)
        local norm = normalizeEffectKey(folderName)
        if norm == "" then
            return nil
        end
        if TEMPLATE_EXACT_CATS[norm] then
            return TEMPLATE_EXACT_CATS[norm]
        end
        return matchExplicitWeaponKey(norm)
    end

    local function isTemplateVisualSafe(d)
        if d:GetAttribute("IsControlPart") or d:GetAttribute("VFXScaled") or d:GetAttribute("ContainsRetextureForRecolor") or d:FindFirstChild("PartIcleProperties") then
            return false
        end
        local p = d.Parent
        if p and (p:GetAttribute("ContainsRetextureForRecolor") or p:GetAttribute("VFXScaled") or p:FindFirstChild("PartIcleProperties")) then
            return false
        end
        return true
    end

    local function captureOriginalTpl(d)
        if savedTplProps[d] then
            return savedTplProps[d]
        end
        local rec = {}
        if d:IsA("BasePart") then
            rec.kind = "BasePart"
            rec.col = d.Color
            if d:IsA("MeshPart") then
                rec.tex = d.TextureID
            elseif d:IsA("UnionOperation") then
                rec.upc = d.UsePartColor
            end
        elseif d:IsA("SpecialMesh") or d:IsA("FileMesh") then
            rec.kind = "Mesh"
            rec.vc = d.VertexColor
            rec.tex = d.TextureId
        elseif d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") then
            rec.kind = "Fx"
            rec.seq = d.Color
            rec.br = d.Brightness
            rec.le = d.LightEmission
        elseif d:IsA("Fire") then
            rec.kind = "Fire"
            rec.col = d.Color
            rec.sc = d.SecondaryColor
        elseif d:IsA("Smoke") then
            rec.kind = "Smoke"
            rec.col = d.Color
        elseif d:IsA("Sparkles") then
            rec.kind = "Sparkles"
            rec.col = d.SparkleColor
        elseif d:IsA("Light") then
            rec.kind = "Light"
            rec.col = d.Color
            rec.br = d.Brightness
        elseif d:IsA("Decal") or d:IsA("Texture") then
            rec.kind = "Decal"
            rec.col = d.Color3
        elseif d:IsA("SurfaceAppearance") then
            rec.kind = "SA"
            rec.col = d.Color
            rec.em = d.EmissiveTint
        elseif d:IsA("ColorCorrectionEffect") then
            rec.kind = "CC"
            rec.col = d.TintColor
            rec.br = d.Brightness
        else
            return nil
        end
        savedTplProps[d] = rec
        return rec
    end

    local function restoreOriginalTpl(d)
        local rec = savedTplProps[d]
        if not rec then
            return
        end
        if rec.kind == "BasePart" then
            d.Color = rec.col
            if rec.tex ~= nil and d:IsA("MeshPart") then
                pcall(function()
                    d.TextureID = rec.tex
                end)
            elseif rec.upc ~= nil and d:IsA("UnionOperation") then
                d.UsePartColor = rec.upc
            end
        elseif rec.kind == "Mesh" then
            d.VertexColor = rec.vc
            if rec.tex ~= nil then
                pcall(function()
                    d.TextureId = rec.tex
                end)
            end
        elseif rec.kind == "Fx" then
            d.Color = rec.seq
            d.Brightness = rec.br
            d.LightEmission = rec.le
            origFxBrightness[d] = nil
            origFxLightEmission[d] = nil
        elseif rec.kind == "Fire" then
            d.Color = rec.col
            d.SecondaryColor = rec.sc
        elseif rec.kind == "Smoke" then
            d.Color = rec.col
        elseif rec.kind == "Sparkles" then
            d.SparkleColor = rec.col
        elseif rec.kind == "Light" then
            d.Color = rec.col
            d.Brightness = rec.br
            origFxBrightness[d] = nil
        elseif rec.kind == "Decal" then
            d.Color3 = rec.col
        elseif rec.kind == "SA" then
            pcall(safeSetSAColor, d, rec.col)
            pcall(safeSetSAEmissive, d, rec.em)
        elseif rec.kind == "CC" then
            d.TintColor = rec.col
            d.Brightness = rec.br
            origCCBrightness[d] = nil
        end
    end

    local function buildCompSignature(comp)
        if not comp then
            return "OFF"
        end
        return string.format(
            "%s:%d:%.2f,%.2f,%.2f:%.2f,%.2f,%.2f:%.2f,%.2f,%.2f:%.2f:%.2f",
            tostring(comp.theme and comp.theme.id or "custom"),
            stripPartTextures and 1 or 0,
            comp.primary.R, comp.primary.G, comp.primary.B,
            comp.secondary.R, comp.secondary.G, comp.secondary.B,
            comp.accent.R, comp.accent.G, comp.accent.B,
            comp.brightness or 0,
            comp.contrast or 1
        )
    end

    syncWeaponFxTemplates = function()
        -- Không sửa trực tiếp prefab dùng chung trong ReplicatedStorage.FX / EffectContainer
        -- để người chơi khác không bị đổi màu theo client. Chỉ khôi phục nếu từng ghi trước đó.
        if next(savedTplProps) == nil then
            return
        end
        for inst in pairs(savedTplProps) do
            if inst and inst.Parent then
                pcall(restoreOriginalTpl, inst)
            end
        end
        table.clear(savedTplProps)
    end
end

local fxOwner = {}

local lastSweepPassClock = 0
local function runSharedSweepLoop()
    while running and (#sweepInsts > 0 or #pendingDestroy > 0 or #fxAnchors > 0 or os.clock() <= pooledWatchUntil) do
        RunService.RenderStepped:Wait()
        if not running then
            break
        end

        if #pendingDestroy > 0 then
            for i = 1, #pendingDestroy do
                pcall(safeDestroyInst, pendingDestroy[i])
            end
            table.clear(pendingDestroy)
        end

        local now = os.clock()
        if now <= pooledWatchUntil and lastCastCategory and lastCastCompiled and scanPooledPartsNearPlayer and (now - lastPooledScanClock) >= 0.05 then
            lastPooledScanClock = now
            scanPooledPartsNearPlayer(lastCastCategory, lastCastCompiled)
        end

        if (now - lastSweepPassClock) >= 0.12 then
            lastSweepPassClock = now
            for part in pairs(pooledParts) do
                if part and part.Parent and pooledPartOwnerCat[part] ~= nil then
                    local pos = part.Position
                    if math.abs(pos.Y) >= 5e4 or math.abs(pos.X) >= 5e4 or math.abs(pos.Z) >= 5e4 then
                        coloredObjects[part] = nil
                        for _, d in ipairs(part:GetDescendants()) do
                            coloredObjects[d] = nil
                            if fxOwner.detachColorLock then
                                fxOwner.detachColorLock(d)
                            end
                        end
                        if fxOwner.detachColorLock then
                            fxOwner.detachColorLock(part)
                        end
                        pooledPartOwnerCat[part] = nil
                    end
                end
            end

            local i = 1
            while i <= #sweepInsts do
                local inst = sweepInsts[i]
                local isPooledHidden = pooledPartOwnerCat[inst] ~= nil and inst:IsA("BasePart")
                    and (math.abs(inst.Position.Y) >= 5e4 or math.abs(inst.Position.X) >= 5e4 or math.abs(inst.Position.Z) >= 5e4)
                if not (inst and inst.Parent) or now > sweepExpires[i] or isPooledHidden then
                    if fxOwner.detachColorLock then
                        fxOwner.detachColorLock(inst)
                    end
                    if isPooledHidden then
                        coloredObjects[inst] = nil
                        pooledPartOwnerCat[inst] = nil
                    end
                    local last = #sweepInsts
                    sweepInsts[i] = sweepInsts[last]
                    sweepComps[i] = sweepComps[last]
                    sweepExpires[i] = sweepExpires[last]
                    sweepInsts[last] = nil
                    sweepComps[last] = nil
                    sweepExpires[last] = nil
                else
                    -- Đối tượng đã có ColorLock (event-driven) không cần ghi đè lại mỗi chu kỳ nếu không thay đổi
                    if not (fxOwner.hasColorLock and fxOwner.hasColorLock(inst)) then
                        pcall(applyCompiledColor, inst, sweepComps[i])
                    end
                    i = i + 1
                end
            end
        end

        local j = 1
        while j <= #fxAnchors do
            local fx = fxAnchors[j]
            local tgt = fx.target
            if not (tgt and tgt.Parent and fx.node and fx.node.Parent) or now > fx.expire then
                if fx.node and fx.node.Parent then
                    fx.node:Destroy()
                end
                if fx.counted and activeFxCount > 0 then
                    activeFxCount = activeFxCount - 1
                    fx.counted = false
                end
                local last = #fxAnchors
                fxAnchors[j] = fxAnchors[last]
                fxAnchors[last] = nil
            else
                fx.node.CFrame = tgt.CFrame
                j = j + 1
            end
        end
    end
    sweepLoopRunning = false
    if not running then
        for j = 1, #fxAnchors do
            if fxAnchors[j].node and fxAnchors[j].node.Parent then
                pcall(safeDestroyInst, fxAnchors[j].node)
            end
        end
        if fxOwner.clearAllLocks then
            fxOwner.clearAllLocks()
        end
        table.clear(fxAnchors)
        table.clear(sweepInsts)
        table.clear(sweepComps)
        table.clear(sweepExpires)
        table.clear(pendingDestroy)
        table.clear(pooledParts)
        table.clear(pooledPartOwnerCat)
        table.clear(instColorRole)
        table.clear(origFxBrightness)
        table.clear(origFxLightEmission)
        table.clear(origCCBrightness)
    end
end

local function ensureSweepLoop()
    if not sweepLoopRunning then
        sweepLoopRunning = true
        task.spawn(runSharedSweepLoop)
    end
end

local sweepCursor = 1
local function addSweepTarget(inst, comp, holdSeconds)
    local exp = os.clock() + math.max(holdSeconds or SWEEP_HOLD_SECONDS, 3.0)
    if #sweepInsts < MAX_SWEEP_ITEMS then
        local idx = #sweepInsts + 1
        sweepInsts[idx] = inst
        sweepComps[idx] = comp
        sweepExpires[idx] = exp
    else
        if sweepCursor > MAX_SWEEP_ITEMS or sweepCursor < 1 then
            sweepCursor = 1
        end
        if sweepInsts[sweepCursor] and fxOwner.detachColorLock then
            fxOwner.detachColorLock(sweepInsts[sweepCursor])
        end
        sweepInsts[sweepCursor] = inst
        sweepComps[sweepCursor] = comp
        sweepExpires[sweepCursor] = exp
        sweepCursor = sweepCursor + 1
    end
    if fxOwner.attachColorLock then
        fxOwner.attachColorLock(inst, comp)
    end
    ensureSweepLoop()
end

local function colorSingleWith(inst, comp, holdSeconds)
    if not comp or inst.Name:sub(1, 9) == "ModSkinFx" then
        return
    end
    if coloredObjects[inst] == comp then
        if fxOwner.attachColorLock then
            fxOwner.attachColorLock(inst, comp)
        end
        return
    end
    coloredObjects[inst] = comp

    if inst:IsA("SurfaceAppearance") then
        -- Tuyệt đối không Destroy SurfaceAppearance vì ControlRework / Part_Icles cần tham chiếu SurfaceAppearance & alpha mask
        pcall(safeSetSAColor, inst, comp.slots[1])
        pcall(safeSetSAEmissive, inst, comp.slots[2])
        addSweepTarget(inst, comp, holdSeconds)
        return
    end
    if not isVisualObject(inst) then
        return
    end

    pcall(applyCompiledColor, inst, comp)
    addSweepTarget(inst, comp, holdSeconds)
end

local function colorSubtreeWith(rootObj, comp, holdSeconds)
    if not comp then
        return
    end
    colorSingleWith(rootObj, comp, holdSeconds)
    local desc = rootObj:GetDescendants()
    for i = 1, #desc do
        colorSingleWith(desc[i], comp, holdSeconds)
    end
end

-- ============================================================================
-- LOẠI BỎ GEPPO (SKYJUMP), Q-DASH, FLASHSTEP/KEN & HIỆU ỨNG NHỊP ĐỘ DỒN DẬP
-- ============================================================================
local MOVEMENT_EXACT_NAMES = {
    AirModel = true,
    MovementTrail = true,
    __DracoJetpack = true,
    EnableBoost = true,
    WindBallFX = true,
    TpPart = true,
    UpParticles = true,
    Sprial = true
}

local function isMovementNode(obj)
    local name = obj.Name
    if name == "DashTrail" then
        return (os.clock() - lastMovementClock) <= 0.45 and lastMovementClock > lastSkillTriggerClock
    elseif MOVEMENT_EXACT_NAMES[name] then
        return true
    elseif (name == "Motion" or name == "Motion2") and obj:FindFirstChild("ParticleEmitter1") and obj:FindFirstChild("ParticleEmitter2") then
        return true
    elseif name == "Dust" and obj:FindFirstChild("sm2", true) ~= nil then
        return true
    elseif name == "eff" and obj:FindFirstChild("Attachment2") and obj:FindFirstChild("Attachment_") then
        return true
    elseif name == "Effect" and obj:FindFirstChild("ParticleColor1") and obj:FindFirstChild("ParticleColor2") and obj:FindFirstChild("Blur") then
        return true
    elseif (name == "Lines1" or name == "Lines2") then
        local char = LocalPlayer.Character
        if char and (obj.Parent == char or obj:IsDescendantOf(char)) then
            return true
        end
    end
    return false
end

local function isMovementDashOrGeppo(inst)
    if not inst then
        return false
    end
    if isMovementNode(inst) then
        return true
    end
    if inst:FindFirstChild("AirModel") or inst:FindFirstChild("MovementTrail") then
        return true
    end
    local dt = inst:FindFirstChild("DashTrail")
    if dt and isMovementNode(dt) then
        return true
    end
    local cur = inst.Parent
    while cur and cur ~= worldOrigin and cur ~= workspace do
        if isMovementNode(cur) then
            return true
        end
        cur = cur.Parent
    end
    return false
end

local function isMovementWindowActive()
    local now = os.clock()
    if (now - lastMovementClock) <= 0.38 then
        return true
    end
    if globalState and globalState.Dodging == true then
        return true
    end
    return false
end

local function isMovementSuppressedForSpawn(inst, root, isOwnGhost, isCharChild, hasInferredCat)
    if isMovementDashOrGeppo(inst) then
        return true
    end
    if isOwnGhost or hasInferredCat or (fxOwner.hasRecentBindableForInst and fxOwner.hasRecentBindableForInst(inst)) then
        return false
    end
    if (fxOwner.isAnyLocalToolHolding and fxOwner.isAnyLocalToolHolding()) or (os.clock() - lastSkillTriggerClock) <= 0.55 then
        return false
    end
    local now = os.clock()
    local isDodgeFlag = (globalState and globalState.Dodging == true)
    local isRecentMove = (now - lastMovementClock) <= 0.38
    if not (isDodgeFlag or isRecentMove) then
        return false
    end
    -- Bảo vệ hiệu ứng/trail sinh ra trễ tới 2.4s khi vừa tung chiêu (DragonTalon C/Z/X, Godhuman...)
    if lastSkillTriggerClock >= lastMovementClock and (now - lastSkillTriggerClock) <= 2.4 then
        return false
    end
    if isRecentMove and lastMovementClock >= lastSkillTriggerClock then
        if isCharChild then
            return true
        end
        if root then
            local pos = getInstanceWorldPosition(inst)
            if not pos or (pos - root.Position).Magnitude <= 45 then
                return true
            end
        end
    elseif isDodgeFlag and (lastMovementClock >= lastSkillTriggerClock or (now - lastSkillTriggerClock) > 2.4) then
        if isCharChild then
            return true
        end
        if root then
            local pos = getInstanceWorldPosition(inst)
            if not pos or (pos - root.Position).Magnitude <= 45 then
                return true
            end
        end
    end
    return false
end

local TWEEN_GLOW_FADE = TweenInfo.new(0.28, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local FX_TEX_AURA  = "rbxassetid://1690541156"
local FX_TEX_WAVE  = "rbxassetid://2812352733"
local FX_TEX_SPARK = "rbxassetid://2916153928"
local FX_TEX_TRAIL = "rbxassetid://17130908144"

local FX_TRAIL_WIDTH = NumberSequence.new({
    NumberSequenceKeypoint.new(0, 0.9),
    NumberSequenceKeypoint.new(0.45, 0.45),
    NumberSequenceKeypoint.new(1, 0)
})
local FX_TRAIL_ALPHA = NumberSequence.new({
    NumberSequenceKeypoint.new(0, 0.32),
    NumberSequenceKeypoint.new(0.5, 0.68),
    NumberSequenceKeypoint.new(1, 1)
})
local FX_AURA_ALPHA = NumberSequence.new({
    NumberSequenceKeypoint.new(0, 1),
    NumberSequenceKeypoint.new(0.22, 0.50),
    NumberSequenceKeypoint.new(0.75, 0.80),
    NumberSequenceKeypoint.new(1, 1)
})
local FX_WAVE_ALPHA = NumberSequence.new({
    NumberSequenceKeypoint.new(0, 0.90),
    NumberSequenceKeypoint.new(0.18, 0.36),
    NumberSequenceKeypoint.new(1, 1)
})
local FX_SPARK_ALPHA = NumberSequence.new({
    NumberSequenceKeypoint.new(0, 1),
    NumberSequenceKeypoint.new(0.16, 0.24),
    NumberSequenceKeypoint.new(1, 1)
})

local function enhanceSkillSpawnPart(part, comp)
    if not (impactDetailsEnabled and comp and running and part and part.Parent) then
        return
    end
    if not part:IsA("BasePart") or part:IsA("Terrain") then
        return
    end
    local char = LocalPlayer.Character
    if char and part:IsDescendantOf(char) then
        return
    end
    if isMovementDashOrGeppo(part) then
        return
    end
    if part.Transparency >= 0.92 or BODY_PART_NAMES[part.Name] then
        return
    end
    local pName = part.Name
    if pName == "AlignMover" or pName == "WeldPart" or pName == "CameraFocus" or pName == "RootPart" or pName:find("Ghost", 1, true) then
        return
    end
    if part:FindFirstAncestor("Ghost1") or part:FindFirstAncestor("Ghost2") or part:FindFirstAncestor("Ghost3") then
        return
    end

    local now = os.clock()
    if enhancedParts[part] and now < enhancedParts[part] then
        return
    end
    if (now - lastEnhanceClock) < SKILL_FX_COOLDOWN or activeFxCount >= MAX_ACTIVE_ENHANCEMENTS then
        return
    end
    local szCheck = part.Size
    local preMax = math.max(szCheck.X, szCheck.Y, szCheck.Z)
    if preMax < 0.7 or (activeFxCount >= 4 and preMax < 1.35) then
        return
    end

    lastEnhanceClock = now
    enhancedParts[part] = now + 2.5
    activeFxCount = activeFxCount + 1

    -- Dùng task.defer + Part neo gọn nhẹ (1 Trail + 2 burst nhẹ, bỏ PointLight & emitter liên tục để tối ưu FPS)
    task.defer(function()
        if not (running and impactDetailsEnabled and part and part.Parent) then
            if activeFxCount > 0 then
                activeFxCount = activeFxCount - 1
            end
            return
        end

        local okPos, partCFrame, partSize = pcall(function()
            return part.CFrame, part.Size
        end)
        if not okPos or not partCFrame then
            if activeFxCount > 0 then
                activeFxCount = activeFxCount - 1
            end
            return
        end

        local maxDim = math.max(partSize.X, partSize.Y, partSize.Z)
        local baseScale = math.clamp(maxDim * 0.36, 1.15, 3.2)
        local trailHalf = math.clamp(baseScale * 0.42, 0.50, 1.50)
        local fxEmissive = comp.lightEmission or 0.9
        local fxBright = comp.whiteScale or 1

        local fxNode = Instance.new("Part")
        fxNode.Name = "ModSkinFxNode"
        fxNode.Anchored = true
        fxNode.CanCollide = false
        fxNode.CanTouch = false
        fxNode.CanQuery = false
        fxNode.CastShadow = false
        fxNode.Massless = true
        fxNode.Transparency = 1
        fxNode.Size = Vector3.new(0.2, 0.2, 0.2)
        fxNode.CFrame = partCFrame

        -- 1. Dải lụa chuyển động bám theo quỹ đạo chiêu
        local attA = Instance.new("Attachment")
        attA.Name = "ModSkinFxAttA"
        attA.Position = Vector3.new(0, trailHalf, 0)
        coloredObjects[attA] = comp

        local attB = Instance.new("Attachment")
        attB.Name = "ModSkinFxAttB"
        attB.Position = Vector3.new(0, -trailHalf, 0)
        coloredObjects[attB] = comp

        local trail = Instance.new("Trail")
        trail.Name = "ModSkinFxTrail"
        trail.Attachment0 = attA
        trail.Attachment1 = attB
        trail.FaceCamera = true
        trail.Texture = FX_TEX_TRAIL
        trail.TextureMode = Enum.TextureMode.Stretch
        trail.Color = comp.seqBlend
        trail.WidthScale = FX_TRAIL_WIDTH
        trail.Transparency = FX_TRAIL_ALPHA
        trail.LightEmission = fxEmissive
        trail.LightInfluence = 0
        trail.Brightness = 1.15 * fxBright
        trail.Lifetime = 0.20
        trail.MinLength = 0.22
        coloredObjects[trail] = comp

        attA.Parent = fxNode
        attB.Parent = fxNode
        trail.Parent = fxNode

        -- 2. Nhịp chớp gọn tại tâm chiêu (1 Wave + 1 Streak burst, không Rate liên tục / PointLight)
        local fxAtt = Instance.new("Attachment")
        fxAtt.Name = "ModSkinFxAttCore"
        coloredObjects[fxAtt] = comp

        local wave = Instance.new("ParticleEmitter")
        wave.Name = "ModSkinFxWave"
        wave.Texture = FX_TEX_WAVE
        wave.Color = comp.seqReverse
        wave.LightEmission = 1
        wave.LightInfluence = 0
        wave.Brightness = 1.20 * fxBright
        wave.LockedToPart = true
        wave.Orientation = Enum.ParticleOrientation.FacingCamera
        wave.Size = NumberSequence.new({
            NumberSequenceKeypoint.new(0, baseScale * 0.30),
            NumberSequenceKeypoint.new(0.32, baseScale * 1.65),
            NumberSequenceKeypoint.new(1, baseScale * 2.45)
        })
        wave.Transparency = FX_WAVE_ALPHA
        wave.Lifetime = NumberRange.new(0.15, 0.22)
        wave.Speed = NumberRange.new(0, 0)
        wave.Rotation = NumberRange.new(0, 360)
        wave.RotSpeed = NumberRange.new(200, 300)
        wave.Rate = 0
        wave.Enabled = false
        coloredObjects[wave] = comp
        wave.Parent = fxAtt

        local streak = Instance.new("ParticleEmitter")
        streak.Name = "ModSkinFxStreak"
        streak.Texture = FX_TEX_TRAIL
        streak.Color = comp.seqCycle
        streak.LightEmission = 1
        streak.LightInfluence = 0
        streak.Brightness = 1.25 * fxBright
        streak.LockedToPart = false
        streak.Orientation = Enum.ParticleOrientation.VelocityParallel
        streak.Size = NumberSequence.new({
            NumberSequenceKeypoint.new(0, math.clamp(baseScale * 0.22, 0.20, 0.60)),
            NumberSequenceKeypoint.new(0.45, math.clamp(baseScale * 0.14, 0.12, 0.38)),
            NumberSequenceKeypoint.new(1, 0)
        })
        streak.Transparency = FX_SPARK_ALPHA
        streak.Lifetime = NumberRange.new(0.12, 0.18)
        streak.Speed = NumberRange.new(18, 32)
        streak.SpreadAngle = Vector2.new(180, 180)
        streak.Drag = 3.2
        streak.Rate = 0
        streak.Enabled = false
        coloredObjects[streak] = comp
        streak.Parent = fxAtt

        fxAtt.Parent = fxNode
        fxNode.Parent = worldOrigin
        fxAnchors[#fxAnchors + 1] = {
            node = fxNode,
            target = part,
            expire = os.clock() + 0.48,
            counted = true
        }
        ensureSweepLoop()

        wave:Emit(1)
        streak:Emit(4)

        task.delay(0.08, function()
            if running and fxNode.Parent and part.Parent then
                wave:Emit(1)
                streak:Emit(4)
            end
        end)
    end)
end

local PORTAL_GLOBAL_NAMES = {
    VArenaDimension = true,
    XWorldParticles = true,
    XWorldChain = true,
    XPortalSurround = true,
    XSpikes = true,
    VPortal = true,
    CPortal = true,
    Portal = true,
    StagePart = true,
    SpaceAtmosphere = true,
    PortalXColor = true,
    PortalVColorContrast = true,
    PortalVColorFlash = true,
    PortalWaveBloom = true,
    PortalChainAttachment = true,
    PortalChainAttachment0 = true,
    PortalChainAttachment1 = true,
    PortalChainBeam = true,
    XAura = true
}

-- ============================================================================
-- BỘ LỌC QUYỀN SỞ HỮU LOCALPLAYER (CHỈ ĐỔI MÀU CHIÊU DO NGƯỜI DÙNG SCRIPT TUNG)
-- ============================================================================
do
    local PlayersSvc = game:GetService("Players")
    local EffectSvc = ReplicatedStorage:FindFirstChild("Effect")
    local ecRoot = ReplicatedStorage:FindFirstChild("EffectContainer")

    local localWindows = {}
    local foreignWindows = {}
    local ownedFolderComp = setmetatable({}, { __mode = "k" })
    local foreignFolders = setmetatable({}, { __mode = "k" })
    local lastOwnActionAt = 0
    local lastOwnCombatAt = 0
    local lastOwnActionCat = nil
    local lastRaceCastAt = 0
    local lastLocalPortalAt = 0
    local lastForeignPortalAt = 0

    local colorLockConns = setmetatable({}, { __mode = "k" })
    local lockedComps = setmetatable({}, { __mode = "k" })
    local lockApplying = setmetatable({}, { __mode = "k" })
    local lockedInstList = {}
    local lockedCursor = 1
    local grabWatchConns = setmetatable({}, { __mode = "k" })
    local preSyncedInst = setmetatable({}, { __mode = "k" })
    local originWatchConns = setmetatable({}, { __mode = "k" })
    local holdingConns = setmetatable({}, { __mode = "k" })
    local activeHoldBools = setmetatable({}, { __mode = "k" })
    local lastHoldingTrueAt = 0
    local cachedOtherHrps = {}
    local cachedOtherHrpsAt = 0
    local emberConn = nil

    local PERSISTENT_POOL_NAMES = {
        Part_IclesPooled = true,
        LightningCache = true,
        SubFolder = true,
        Debris = true,
        Effects = true,
        Slash = true,
        Effect = true
    }

    local SHARED_CROSS_EFFECTS = {
        ["blastlayer"] = true,
        ["spriteslice"] = true,
        ["trailslash"] = true,
        ["slash"] = true,
        ["swordslash"] = true,
        ["traveltrail"] = true,
        ["chop.punch"] = true,
        ["rubber.transformed.axe"] = true,
        ["superhumanv2.travel"] = true,
        ["dough.misc.debris.trail"] = true,
        ["dough.explosions.dripscatter"] = true,
        ["dough.misc.drip.generic"] = true,
        ["dough.shockwaves.slash"] = true,
        ["ope-ope.lightning.explosion"] = true,
        ["portal.createportal"] = true,
        ["hit.combat"] = true,
        ["ember"] = true,
        ["ringwind"] = true,
        ["expandring"] = true,
        ["groundsmash"] = true,
        ["basicexplosion"] = true,
        ["bangexplosion"] = true,
        ["dustexplosion"] = true,
        ["fireexplosion"] = true,
        ["wind"] = true,
        ["windlayer"] = true,
        ["windknockback"] = true,
        ["windslash"] = true,
        ["windtornado"] = true,
        ["highlight"] = true,
        ["emitparticles"] = true,
        ["m1weldfor"] = true,
        ["visualizepart"] = true,
        ["clonefade"] = true,
        ["afterimage"] = true,
        ["afterimagemove"] = true,
        ["dusttrail"] = true
    }

    local function getInstPlayer(obj)
        if typeof(obj) ~= "Instance" then
            return nil
        end
        if obj == LocalPlayer or obj:IsDescendantOf(LocalPlayer) then
            return LocalPlayer
        end
        local lc = LocalPlayer.Character
        if lc and (obj == lc or obj:IsDescendantOf(lc)) then
            return LocalPlayer
        end
        local pl = PlayersSvc:GetPlayerFromCharacter(obj)
        if pl then
            return pl
        end
        local mdl = obj:FindFirstAncestorOfClass("Model")
        local guard = 0
        while mdl and mdl ~= workspace and guard < 6 do
            local p = PlayersSvc:GetPlayerFromCharacter(mdl)
            if p then
                return p
            end
            guard = guard + 1
            mdl = mdl.Parent and mdl.Parent:FindFirstAncestorOfClass("Model") or nil
        end
        return nil
    end

    local function isFakeLocalProxy(val)
        return type(val) == "table"
            and rawget(val, "__EffectFakePlayer") == true
            and (val.Name == LocalPlayer.Name or val.Character == LocalPlayer.Character)
    end

    local function getRelativeEffectName(modOrImpl, meta)
        if type(meta) == "table" and type(meta.Name) == "string" and meta.Name ~= "" then
            return meta.Name
        end
        local mod = (type(meta) == "table" and typeof(meta.Module) == "Instance") and meta.Module or (typeof(modOrImpl) == "Instance" and modOrImpl or nil)
        if mod and ecRoot and mod:IsDescendantOf(ecRoot) then
            local segs = {}
            local cur = mod
            while cur and cur ~= ecRoot do
                table.insert(segs, 1, cur.Name)
                cur = cur.Parent
            end
            return table.concat(segs, ".")
        end
        return ""
    end

    local function extractParamPos(params)
        if type(params) ~= "table" then
            return nil
        end
        for _, k in ipairs({ "origin", "Position", "StartCFrame", "CFrameGoal", "CFrame", "Start", "goalCF" }) do
            local v = params[k]
            if typeof(v) == "Vector3" then
                return v
            elseif typeof(v) == "CFrame" then
                return v.Position
            end
        end
        for _, k in ipairs({ "Root", "root", "HRP", "hrp", "RootPart", "OriginPart", "Character", "char" }) do
            local inst = params[k]
            if typeof(inst) == "Instance" then
                local p = getInstanceWorldPosition(inst)
                if p then
                    return p
                end
            end
        end
        return nil
    end

    local function refreshOtherHrps(now)
        if (now - cachedOtherHrpsAt) <= 0.15 then
            return cachedOtherHrps
        end
        cachedOtherHrpsAt = now
        table.clear(cachedOtherHrps)
        for _, pl in ipairs(PlayersSvc:GetPlayers()) do
            if pl ~= LocalPlayer then
                local ch = pl.Character
                local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
                if hrp then
                    cachedOtherHrps[#cachedOtherHrps + 1] = hrp
                end
            end
        end
        return cachedOtherHrps
    end

    local function getDistancesForPos(pos)
        local dLocal, dOtherMin = nil, nil
        local _, lRoot = getCharRoot()
        if pos and lRoot then
            dLocal = (pos - lRoot.Position).Magnitude
        end
        if pos then
            local hrps = refreshOtherHrps(os.clock())
            for i = 1, #hrps do
                local hrp = hrps[i]
                if hrp.Parent then
                    local d = (pos - hrp.Position).Magnitude
                    if not dOtherMin or d < dOtherMin then
                        dOtherMin = d
                    end
                end
            end
        end
        return dLocal, dOtherMin
    end

    local function classifyEffectPath(effName, params, fallbackCat)
        local low = type(effName) == "string" and effName:lower() or ""
        local dot = low:find(".", 1, true)
        local seg1 = normalizeEffectKey(dot and low:sub(1, dot - 1) or low)
        local seg1NoNum = seg1:gsub("%d+$", "")
        local _, eqCat = getEquippedWeaponAndCategory()

        if SHARED_CROSS_EFFECTS[low] or SHARED_CROSS_EFFECTS[seg1] then
            if low == "dough.shockwaves.slash" and (fallbackCat == "Race" or (os.clock() - lastRaceCastAt) <= 2.2) then
                return "Race"
            end
            if low == "hit.combat" and type(params) == "table" then
                local ht = tostring(params.Type or "")
                if ht == "Sword" then
                    return "Sword"
                elseif ht == "Kitsune" then
                    return "Fruit"
                else
                    return "Melee"
                end
            end
            if low == "ember" then
                return fallbackCat or eqCat or "Fruit"
            end
            if fallbackCat then
                return fallbackCat
            end
            if eqCat then
                return eqCat
            end
        end

        if seg1 == "raceaura" or seg1 == "racetransformation" or seg1 == "raceawakenings" or seg1 == "dracorace" then
            return "Race"
        end
        if seg1 == "soulguitar" then
            return "Gun"
        end
        if seg1 == "angel" or seg1 == "angel2" or seg1 == "ghoul"
            or seg1 == "dragontalon" or seg1 == "talon" or seg1 == "dragonclaw" or seg1 == "dragonbreath"
            or seg1 == "combat2" or seg1 == "combat2v2" or seg1 == "waterkungfu" or seg1 == "karatez"
            or seg1 == "fishmankarate" or seg1 == "superhuman" or seg1 == "superhumanv2"
            or seg1 == "sharkman" or seg1 == "sharkman2" or seg1 == "electro" or seg1 == "electrov2"
            or seg1 == "electricstab" or seg1 == "deathstep" or seg1 == "deathstep2" or seg1 == "blackleg"
        then
            return "Melee"
        end

        local exp = matchExplicitWeaponKey(seg1) or matchExplicitWeaponKey(seg1NoNum)
        if exp then
            return exp
        end
        local exact = matchExactNameToCategory(seg1, false) or matchExactNameToCategory(seg1NoNum, false)
        if exact then
            return exact
        end
        return fallbackCat or eqCat
    end

    local function pushWindow(list, cap, entry)
        local now = os.clock()
        local i = 1
        while i <= #list do
            if now > list[i].expire then
                table.remove(list, i)
            else
                i = i + 1
            end
        end
        if #list >= cap then
            table.remove(list, 1)
        end
        list[#list + 1] = entry
    end

    function fxOwner.detachColorLock(inst)
        local conn = colorLockConns[inst]
        if conn then
            pcall(function()
                conn:Disconnect()
            end)
            colorLockConns[inst] = nil
        end
        lockedComps[inst] = nil
        lockApplying[inst] = nil
    end

    function fxOwner.attachColorLock(inst, comp)
        if not (running and inst and inst.Parent and comp) then
            return
        end
        local isSeqOrPart = inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") or inst:IsA("BasePart")
        local isCC = inst:IsA("ColorCorrectionEffect")
        if not (isSeqOrPart or isCC) then
            return
        end
        lockedComps[inst] = comp
        if colorLockConns[inst] then
            return
        end
        if #lockedInstList < 800 then
            lockedInstList[#lockedInstList + 1] = inst
        else
            if lockedCursor > 800 or lockedCursor < 1 then
                lockedCursor = 1
            end
            local old = lockedInstList[lockedCursor]
            if old and old ~= inst then
                fxOwner.detachColorLock(old)
            end
            lockedInstList[lockedCursor] = inst
            lockedCursor = lockedCursor + 1
        end
        local propName = isCC and "TintColor" or "Color"
        colorLockConns[inst] = inst:GetPropertyChangedSignal(propName):Connect(function()
            if not running or lockApplying[inst] then
                return
            end
            local lc = lockedComps[inst]
            if not (lc and inst.Parent) then
                fxOwner.detachColorLock(inst)
                return
            end
            lockApplying[inst] = true
            pcall(applyCompiledColor, inst, lc)
            lockApplying[inst] = nil
        end)
    end

    function fxOwner.hasColorLock(inst)
        return colorLockConns[inst] ~= nil
    end

    function fxOwner.clearAllLocks()
        for i = 1, #lockedInstList do
            fxOwner.detachColorLock(lockedInstList[i])
        end
        table.clear(lockedInstList)
        lockedCursor = 1
        table.clear(preSyncedInst)
        for inst, conn in pairs(grabWatchConns) do
            if conn then
                pcall(function()
                    conn:Disconnect()
                end)
            end
            grabWatchConns[inst] = nil
        end
        for obj, conn in pairs(originWatchConns) do
            if conn then
                pcall(function()
                    conn:Disconnect()
                end)
            end
            originWatchConns[obj] = nil
        end
        for obj, conn in pairs(holdingConns) do
            if conn then
                pcall(function()
                    conn:Disconnect()
                end)
            end
            holdingConns[obj] = nil
        end
        table.clear(activeHoldBools)
    end

    function fxOwner.noteLocalAction(cat, isRealTrigger, tool)
        local now = os.clock()
        if isRealTrigger then
            lastOwnActionAt = now
            lastOwnCombatAt = now
            lastOwnActionCat = cat
            if cat == "Race" then
                lastRaceCastAt = now
            end
            if cat == "Fruit" and tool and tool.Name:find("Portal", 1, true) then
                lastLocalPortalAt = now
            end
        elseif cat == "Fruit" and tool and tool.Name:find("Portal", 1, true) then
            lastLocalPortalAt = now
        end
    end

    function fxOwner.isAnyLocalToolHolding()
        local now = os.clock()
        if (now - lastHoldingTrueAt) <= 0.45 then
            return true
        end
        for bv, active in pairs(activeHoldBools) do
            if active and bv.Parent and bv.Value == true then
                return true
            end
            activeHoldBools[bv] = nil
        end
        return false
    end

    local function hookHoldingBool(bv, tool)
        if not (running and bv and bv:IsA("BoolValue") and bv.Name == "Holding") or holdingConns[bv] then
            return
        end
        if bv.Value == true then
            activeHoldBools[bv] = true
            lastHoldingTrueAt = os.clock()
        end
        holdingConns[bv] = bv.Changed:Connect(function(val)
            if not running then
                return
            end
            if val == true then
                local now = os.clock()
                activeHoldBools[bv] = true
                lastHoldingTrueAt = now
                local cat = getToolCategory(tool)
                if cat then
                    lastSkillTriggerClock = now
                    lastCategoryTriggerClock[cat] = now
                    fxOwner.noteLocalAction(cat, true, tool)
                    local comp = getCompiledSkin(selectedSkins[cat], cat)
                    if comp then
                        lastCastClock = now
                        lastCastCategory = cat
                        lastCastCompiled = comp
                        activeUntil = now + ACTIVE_WINDOW_SECONDS
                    end
                else
                    fxOwner.noteLocalAction(nil, true, tool)
                end
            else
                activeHoldBools[bv] = nil
            end
        end)
    end

    function fxOwner.watchToolHolding(tool)
        if not (running and tool and tool:IsA("Tool")) or holdingConns[tool] then
            return
        end
        local existing = tool:FindFirstChild("Holding")
        if existing then
            hookHoldingBool(existing, tool)
        end
        holdingConns[tool] = tool.ChildAdded:Connect(function(ch)
            if running and ch.Name == "Holding" and ch:IsA("BoolValue") then
                hookHoldingBool(ch, tool)
            end
        end)
    end

    local function watchGrabTarget(targetObj, comp)
        if not (targetObj and comp and running) then
            return
        end
        local mdl = targetObj:IsA("Model") and targetObj or targetObj:FindFirstAncestorOfClass("Model")
        if not mdl or mdl == LocalPlayer.Character or grabWatchConns[mdl] then
            return
        end
        local exp = os.clock() + 4.5
        local conn
        conn = mdl.DescendantAdded:Connect(function(d)
            if not running or os.clock() > exp or not mdl.Parent then
                if grabWatchConns[mdl] then
                    grabWatchConns[mdl]:Disconnect()
                    grabWatchConns[mdl] = nil
                end
                return
            end
            if d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Fire") then
                pcall(applyCompiledColor, d, comp)
                colorSingleWith(d, comp, 4.0)
            end
        end)
        grabWatchConns[mdl] = conn
        task.delay(4.6, function()
            if grabWatchConns[mdl] == conn then
                pcall(function()
                    conn:Disconnect()
                end)
                grabWatchConns[mdl] = nil
            end
        end)
    end

    if EffectSvc then
        local bindable = EffectSvc:FindFirstChild("Bindable")
        if bindable and bindable:IsA("BindableEvent") then
            trackConn(bindable.Event:Connect(function(arg1, modOrImpl, params, meta)
                if not running then
                    return
                end
                if arg1 ~= "spawn" then
                    meta = params
                    params = modOrImpl
                    modOrImpl = arg1
                end
                local effName = getRelativeEffectName(modOrImpl, meta)
                local lowEff = effName:lower()
                if lowEff == "shakecam" or lowEff == "tweencharacter" or lowEff == "blindcam" then
                    return
                end

                local isMine, isForeign = false, false
                if type(meta) == "table" then
                    local sender = meta.Sender or meta.Player
                    if typeof(sender) == "Instance" and sender:IsA("Player") then
                        if sender == LocalPlayer then
                            isMine = true
                        else
                            isForeign = true
                        end
                    end
                end
                if not isMine and not isForeign and type(params) == "table" then
                    for _, k in ipairs({ "player", "Player", "plr", "Shooter", "Me", "Character", "char", "Root", "root", "HRP", "hrp", "RootPart", "OriginPart", "Tool", "Holding", "Proxy" }) do
                        local val = params[k]
                        if val == LocalPlayer or isFakeLocalProxy(val) then
                            isMine = true
                            break
                        elseif typeof(val) == "Instance" then
                            local owner = getInstPlayer(val)
                            if owner == LocalPlayer then
                                isMine = true
                                break
                            elseif owner ~= nil then
                                isForeign = true
                                break
                            end
                        end
                    end
                end

                local pos = extractParamPos(params)
                local dLocal, dOtherMin = getDistancesForPos(pos)
                if not isMine and not isForeign then
                    if lowEff == "hit.combat" then
                        if (os.clock() - lastOwnCombatAt) <= 1.35 and dLocal and dLocal <= 90 and (not dOtherMin or dLocal <= dOtherMin + 8) then
                            isMine = true
                        else
                            isForeign = true
                        end
                    elseif dOtherMin and (not dLocal or dOtherMin + 8 < dLocal) then
                        isForeign = true
                    elseif dLocal and dLocal <= 28 then
                        isMine = true
                    elseif (os.clock() - lastOwnActionAt) <= 0.45 and (not dOtherMin or (dLocal and dLocal <= dOtherMin)) then
                        isMine = true
                    end
                end

                local now = os.clock()
                if isForeign then
                    pushWindow(foreignWindows, 32, {
                        pos = pos,
                        eff = lowEff,
                        expire = now + 2.8
                    })
                    if lowEff == "portal.vloaddimension" or lowEff == "portal.x" or lowEff:sub(1, 7) == "portal." then
                        lastForeignPortalAt = now
                    end
                    return
                end

                if not isMine then
                    return
                end

                local paramToolCat = (type(params) == "table" and typeof(params.Tool) == "Instance") and getToolCategory(params.Tool) or nil
                local fallback = paramToolCat or ((now - lastOwnActionAt <= 2.4) and lastOwnActionCat or nil)
                local cat = classifyEffectPath(effName, params, fallback)
                if not cat then
                    return
                end
                if cat == "Race" then
                    lastRaceCastAt = now
                end
                if lowEff:sub(1, 7) == "portal." then
                    lastLocalPortalAt = now
                end
                lastOwnActionAt = now
                lastOwnActionCat = cat
                lastCategoryTriggerClock[cat] = now

                local comp = selectedSkins[cat] and getCompiledSkin(selectedSkins[cat], cat) or nil
                pushWindow(localWindows, 24, {
                    cat = cat,
                    off = (comp == nil),
                    pos = pos,
                    eff = lowEff,
                    expire = now + 6.5
                })
                if comp then
                    lastCastCategory = cat
                    lastCastCompiled = comp
                    lastCastClock = now
                    activeUntil = math.max(activeUntil, now + 6.5)
                    if type(params) == "table" and typeof(params.GrabTarget) == "Instance" then
                        watchGrabTarget(params.GrabTarget, comp)
                    end
                end
            end))
        end
    end

    local function checkDirectWeldOwner(inst)
        local function checkObj(w)
            if w:IsA("Weld") or w:IsA("WeldConstraint") or w:IsA("Motor6D") then
                local p0 = w.Part0 and getInstPlayer(w.Part0) or nil
                if p0 == LocalPlayer then
                    return "local"
                elseif p0 ~= nil then
                    return "foreign"
                end
                local p1 = w.Part1 and getInstPlayer(w.Part1) or nil
                if p1 == LocalPlayer then
                    return "local"
                elseif p1 ~= nil then
                    return "foreign"
                end
            end
            return nil
        end
        local selfRes = checkObj(inst)
        if selfRes then
            return selfRes
        end
        local children = inst:GetChildren()
        local cap = math.min(#children, 10)
        for i = 1, cap do
            local r = checkObj(children[i])
            if r then
                return r
            end
        end
        if inst:IsA("Model") and inst.PrimaryPart then
            local pKids = inst.PrimaryPart:GetChildren()
            for i = 1, math.min(#pKids, 6) do
                local r = checkObj(pKids[i])
                if r then
                    return r
                end
            end
        end
        return nil
    end

    local function findTopFolder(inst, rootContainer)
        if not inst or not rootContainer then
            return nil
        end
        local cur = inst
        local p = cur.Parent
        local guard = 0
        while p and p ~= rootContainer and p ~= workspace and guard < 10 do
            cur = p
            p = cur.Parent
            guard = guard + 1
        end
        if p == rootContainer then
            return cur
        end
        return nil
    end

    local function findBestLocalWindow(pos)
        local now = os.clock()
        local best = nil
        for i = #localWindows, 1, -1 do
            local w = localWindows[i]
            if now <= w.expire then
                if not w.pos or not pos or (pos - w.pos).Magnitude <= 95 then
                    best = w
                    break
                end
            end
        end
        return best
    end

    local function hasForeignWindowNear(pos)
        local now = os.clock()
        for i = #foreignWindows, 1, -1 do
            local fw = foreignWindows[i]
            if now <= fw.expire then
                if fw.pos and pos and (pos - fw.pos).Magnitude <= 85 then
                    return true
                end
            end
        end
        return false
    end

    function fxOwner.hasRecentBindableForInst(inst)
        local pos = getInstanceWorldPosition(inst)
        local w = findBestLocalWindow(pos)
        return w ~= nil and not w.off
    end

    function fxOwner.getLocalWindowCat(pos)
        local w = findBestLocalWindow(pos)
        if w then
            if w.off then
                return "OFF"
            end
            return w.cat
        end
        return nil
    end

    function fxOwner.isForeignNearPos(pos)
        if not pos then
            return false
        end
        local dLocal, dOtherMin = getDistancesForPos(pos)
        if hasForeignWindowNear(pos) and not findBestLocalWindow(pos) then
            return true
        end
        if dOtherMin and (not dLocal or dOtherMin + 12 < dLocal) then
            return true
        end
        return false
    end

    function fxOwner.canColorPortalArena()
        local now = os.clock()
        if (now - lastLocalPortalAt) <= 18 and lastLocalPortalAt >= lastForeignPortalAt then
            return true
        end
        if (now - lastForeignPortalAt) <= 6 and lastForeignPortalAt > lastLocalPortalAt then
            return false
        end
        local bp = LocalPlayer:FindFirstChild("Backpack")
        local ch = LocalPlayer.Character
        if (bp and (bp:FindFirstChild("Portal") or bp:FindFirstChild("Portal-Portal")))
            or (ch and (ch:FindFirstChild("Portal") or ch:FindFirstChild("Portal-Portal")))
        then
            return true
        end
        return false
    end

    function fxOwner.canColorLightingFx(child)
        if not child then
            return false
        end
        if PORTAL_GLOBAL_NAMES[child.Name] then
            return fxOwner.canColorPortalArena()
        end
        local now = os.clock()
        if (now - lastForeignPortalAt) <= 1.5 and lastForeignPortalAt > lastLocalPortalAt then
            return false
        end
        return (now - lastOwnActionAt) <= 3.0 or #localWindows > 0
    end

    function fxOwner.checkSpawn(inst, isTerrain, inferredCat)
        if not running or not inst or not inst.Parent then
            return false, nil
        end
        if not isTerrain and isOtherPlayersGhostStorage(inst) then
            return false, nil
        end
        if not isTerrain and inst:FindFirstAncestor("GhostProxyStorage_" .. LocalPlayer.Name) then
            local comp = selectedSkins.Fruit and getCompiledSkin(selectedSkins.Fruit, "Fruit") or nil
            return (comp ~= nil), comp
        end
        local rootCont = isTerrain and workspace.Terrain or worldOrigin
        local top = findTopFolder(inst, rootCont)
        local cacheTop = (top and not PERSISTENT_POOL_NAMES[top.Name]) and top or nil

        if cacheTop then
            if foreignFolders[cacheTop] then
                return false, nil
            end
            local cached = ownedFolderComp[cacheTop]
            if cached == "OFF" then
                return false, nil
            elseif cached ~= nil then
                return true, cached
            end
        end

        local po = inst:FindFirstChild("PlayerObject") or (cacheTop and cacheTop:FindFirstChild("PlayerObject"))
        if po and po:IsA("ObjectValue") and typeof(po.Value) == "Instance" then
            if po.Value ~= LocalPlayer then
                if cacheTop then
                    foreignFolders[cacheTop] = true
                end
                return false, nil
            end
        end

        local weldOwner = checkDirectWeldOwner(inst) or (cacheTop and cacheTop ~= inst and checkDirectWeldOwner(cacheTop) or nil)
        if weldOwner == "foreign" then
            if cacheTop then
                foreignFolders[cacheTop] = true
            end
            return false, nil
        end

        local isExplicitLocal = (weldOwner == "local") or (po and po.Value == LocalPlayer)
        local pos = getInstanceWorldPosition(inst)
        if not isExplicitLocal and ((not pos and cacheTop and cacheTop == inst and inst:IsA("Folder") and #inst:GetChildren() == 0) or (pos and pos.Magnitude < 2.5)) then
            -- Folder trống hoặc prefab mới clone ở gốc Studio (0,0,0) trước khi dời CFrame/gắn Weld -> đợi bước defer
            return nil, nil
        end

        local dLocal, dOtherMin = getDistancesForPos(pos)
        local localW = findBestLocalWindow(pos)
        local foreignW = hasForeignWindowNear(pos)

        if foreignW and not isExplicitLocal and (not localW or (dOtherMin and dOtherMin < (dLocal or 1e9) and (os.clock() - lastOwnActionAt) > 0.65)) then
            if cacheTop then
                foreignFolders[cacheTop] = true
            end
            return false, nil
        end
        if not isExplicitLocal and not localW and dOtherMin and (not dLocal or dOtherMin + 12 < dLocal) then
            if cacheTop then
                foreignFolders[cacheTop] = true
            end
            return false, nil
        end

        local resolvedCat = (localW and localW.cat) or inferredCat
        if localW and localW.off and not inferredCat then
            if cacheTop then
                ownedFolderComp[cacheTop] = "OFF"
            end
            return false, nil
        end
        if not resolvedCat then
            local now = os.clock()
            local recentOwn = isExplicitLocal or (dLocal and dLocal <= 135 and (now - lastOwnActionAt <= 2.6 or now <= activeUntil))
            if not recentOwn then
                return false, nil
            end
            local _, eqCat = getEquippedWeaponAndCategory()
            if now <= activeUntil and lastCastCategory and (now - lastOwnActionAt <= 3.5) then
                resolvedCat = lastCastCategory
            else
                resolvedCat = eqCat or lastOwnActionCat
            end
        end

        local comp = resolvedCat and selectedSkins[resolvedCat] and getCompiledSkin(selectedSkins[resolvedCat], resolvedCat) or nil
        if not comp then
            if cacheTop and (resolvedCat ~= nil or localW ~= nil) then
                ownedFolderComp[cacheTop] = "OFF"
            end
            return false, nil
        end
        if cacheTop then
            ownedFolderComp[cacheTop] = comp
        end
        return true, comp
    end

    local function disconnectOriginWatch(obj)
        local c = originWatchConns[obj]
        if c then
            pcall(function()
                c:Disconnect()
            end)
            originWatchConns[obj] = nil
        end
    end

    local function watchStudioOriginMove(inst, isTerrain)
        if not (running and inst and inst.Parent) then
            return
        end
        local watchPart = inst:IsA("BasePart") and inst or (inst:IsA("Model") and inst.PrimaryPart or nil)
        if not watchPart or originWatchConns[watchPart] then
            return
        end
        local now = os.clock()
        if (now - math.max(lastOwnActionAt, lastSkillTriggerClock, lastHoldingTrueAt)) > 0.55 then
            return
        end
        for i = #foreignWindows, 1, -1 do
            if foreignWindows[i].expire and now <= foreignWindows[i].expire then
                return
            end
        end
        originWatchConns[watchPart] = watchPart:GetPropertyChangedSignal("CFrame"):Connect(function()
            if not (running and watchPart.Parent and inst.Parent) then
                disconnectOriginWatch(watchPart)
                return
            end
            if watchPart.Position.Magnitude >= 2.5 then
                disconnectOriginWatch(watchPart)
                pcall(fxOwner.preColorSync, inst, isTerrain)
            end
        end)
        task.delay(0.2, function()
            disconnectOriginWatch(watchPart)
        end)
    end

    local function syncQuickVisualNode(obj, comp)
        if preSyncedInst[obj] == comp and colorLockConns[obj] then
            return
        end
        if obj:IsA("ParticleEmitter") or obj:IsA("Trail") or obj:IsA("Beam") then
            preSyncedInst[obj] = comp
            local role = getInstanceRole(obj)
            local seq = comp.seqSet[role]
            if obj.Color ~= seq then
                obj.Color = seq
            end
            if comp.whiteness and comp.whiteness > 0.05 then
                local minLe = math.clamp(0.45 + comp.whiteness * 0.55, 0, 1)
                if obj.LightEmission < minLe then
                    obj.LightEmission = minLe
                end
            end
            fxOwner.attachColorLock(obj, comp)
        elseif obj:IsA("BasePart") then
            preSyncedInst[obj] = comp
            local role = getInstanceRole(obj)
            local c = comp.slots[(obj.Material == Enum.Material.Neon) and ((role % 3) + 1) or role]
            if obj.Color ~= c then
                obj.Color = c
            end
            fxOwner.attachColorLock(obj, comp)
        elseif obj:IsA("Fire") then
            preSyncedInst[obj] = comp
            local role = getInstanceRole(obj)
            obj.Color = comp.slots[role]
            obj.SecondaryColor = comp.slots[(role % 3) + 1]
        elseif obj:IsA("Smoke") then
            preSyncedInst[obj] = comp
            local role = getInstanceRole(obj)
            obj.Color = comp.slots[role]
        elseif obj:IsA("Light") then
            preSyncedInst[obj] = comp
            local role = getInstanceRole(obj)
            local c = comp.slots[(role % 3) + 1]
            if obj.Color ~= c then
                obj.Color = c
            end
        end
    end

    function fxOwner.preColorSync(inst, isTerrain)
        if not (running and inst and inst.Parent) or inst.Name:sub(1, 9) == "ModSkinFx" then
            return
        end
        if not isTerrain and (isIgnoredOriginDescendant(inst) or isOtherPlayersGhostStorage(inst)) then
            return
        end
        if isMovementDashOrGeppo(inst) then
            return
        end
        local inferred = inferCategoryFromInstance(inst)
        local okOwn, comp = fxOwner.checkSpawn(inst, isTerrain, inferred)
        if okOwn == nil then
            watchStudioOriginMove(inst, isTerrain)
            return
        end
        if not (okOwn and comp) then
            return
        end
        if isMovementSuppressedForSpawn(inst, select(2, getCharRoot()), false, false, inferred ~= nil) then
            return
        end
        pcall(syncQuickVisualNode, inst, comp)
        if inst:IsA("Model") or inst:IsA("Folder") or inst:IsA("BasePart") or inst:IsA("Attachment") then
            local desc = inst:GetDescendants()
            local scanned = 0
            for i = 1, #desc do
                local d = desc[i]
                if d:IsA("BasePart") or d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Fire") or d:IsA("Smoke") or d:IsA("Light") then
                    scanned = scanned + 1
                    pcall(syncQuickVisualNode, d, comp)
                    if scanned >= 140 then
                        break
                    end
                end
            end
        end
    end

    function fxOwner.preColorCharSync(char, inst)
        if not (running and char and inst and inst.Parent) or inst.Name:sub(1, 9) == "ModSkinFx" then
            return
        end
        if inst:IsA("Accessory") or inst:FindFirstAncestorOfClass("Accessory") then
            return
        end
        if inst:IsA("BasePart") and BODY_PART_NAMES[inst.Name] then
            return
        end
        if isMovementDashOrGeppo(inst) then
            return
        end
        local comp = nil
        local eqAnc = inst:FindFirstAncestor("EquippedWeapon")
        if eqAnc then
            local wName = eqAnc:GetAttribute("WeaponName")
            local eqCat = (type(wName) == "string" and matchExplicitWeaponKey(normalizeEffectKey(wName))) or select(2, getEquippedWeaponAndCategory())
            comp = eqCat and selectedSkins[eqCat] and getCompiledSkin(selectedSkins[eqCat], eqCat) or nil
        elseif inst.Name == "WingV2" or inst:FindFirstAncestor("WingV2") or inst.Name == "DracoTail" or inst:FindFirstAncestor("DracoTail") then
            comp = selectedSkins.Race and getCompiledSkin(selectedSkins.Race, "Race") or nil
        else
            local inf = inferCategoryFromInstance(inst)
            local wCat = fxOwner.getLocalWindowCat(getInstanceWorldPosition(inst))
            local cat = (wCat and wCat ~= "OFF" and wCat) or inf
            if not cat and os.clock() <= activeUntil and lastCastCategory then
                cat = lastCastCategory
            end
            if wCat ~= "OFF" and cat then
                comp = selectedSkins[cat] and getCompiledSkin(selectedSkins[cat], cat) or nil
            end
        end
        if not comp then
            return
        end
        pcall(syncQuickVisualNode, inst, comp)
        if inst:IsA("Model") or inst:IsA("Folder") or inst:IsA("BasePart") or inst:IsA("Attachment") then
            local desc = inst:GetDescendants()
            local scanned = 0
            for i = 1, #desc do
                local d = desc[i]
                if (d:IsA("BasePart") and not BODY_PART_NAMES[d.Name]) or d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Fire") or d:IsA("Smoke") or d:IsA("Light") then
                    scanned = scanned + 1
                    pcall(syncQuickVisualNode, d, comp)
                    if scanned >= 80 then
                        break
                    end
                end
            end
        end
    end

    -- Bắt Ember sinh trực tiếp trong workspace (Dragonstorm X, BlazeEmber...) chỉ khi thuộc về LocalPlayer
    emberConn = trackConn(workspace.ChildAdded:Connect(function(ch)
        if not running or not (ch:IsA("Model") or ch:IsA("BasePart")) then
            return
        end
        local name = ch.Name
        if not (name:find("Ember", 1, true) or ch:GetAttribute("IsPlayerEmber")) then
            return
        end
        task.defer(function()
            if not (running and ch.Parent) then
                return
            end
            local pos = getInstanceWorldPosition(ch)
            local localW = findBestLocalWindow(pos)
            if not localW and fxOwner.isForeignNearPos(pos) then
                return
            end
            local cat = (localW and localW.cat) or ((os.clock() - lastOwnActionAt <= 2.5) and lastOwnActionCat or nil)
            local comp = cat and selectedSkins[cat] and getCompiledSkin(selectedSkins[cat], cat) or nil
            if comp then
                colorSubtreeWith(ch, comp, 6.0)
            end
        end)
    end))

    function fxOwner.cleanup()
        fxOwner.clearAllLocks()
        table.clear(localWindows)
        table.clear(foreignWindows)
        table.clear(cachedOtherHrps)
        cachedOtherHrpsAt = 0
        lastHoldingTrueAt = 0
        if emberConn then
            pcall(function()
                emberConn:Disconnect()
            end)
            emberConn = nil
        end
    end
end

-- ============================================================================
-- KÍCH HOẠT KHI ĐÁNH / RA CHIÊU (PC + MOBILE UI SKILLS)
-- ============================================================================
local function recolorToolVfx(tool, comp)
    if not comp then
        return
    end
    local function sweepObjVfx(rootObj)
        if not rootObj then
            return
        end
        local desc = rootObj:GetDescendants()
        for i = 1, #desc do
            local d = desc[i]
            if d:IsA("Trail") or d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Light") or d:IsA("Fire") then
                pcall(applyCompiledColor, d, comp)
                if fxOwner.attachColorLock then
                    fxOwner.attachColorLock(d, comp)
                end
            end
        end
    end
    sweepObjVfx(tool)
    local char = LocalPlayer.Character
    local eqModel = char and char:FindFirstChild("EquippedWeapon")
    if eqModel then
        sweepObjVfx(eqModel)
    end
end

local function registerIfPooled(inst)
    if inst:IsA("BasePart") then
        local pos = inst.Position
        if math.abs(pos.Y) >= 5e4 or math.abs(pos.X) >= 5e4 or math.abs(pos.Z) >= 5e4
            or inst:GetAttribute("cached") ~= nil
            or inst:FindFirstAncestor("Part_IclesPooled") ~= nil
            or inst:FindFirstAncestor("LightningCache") ~= nil
        then
            pooledParts[inst] = true
        end
    elseif (inst:IsA("Folder") or inst:IsA("Model")) and (inst.Name == "LightningCache" or inst.Name == "SubFolder" or inst.Name == "Part_IclesPooled" or inst:FindFirstAncestor("LightningCache") ~= nil or inst:FindFirstAncestor("Part_IclesPooled") ~= nil) then
        for _, d in ipairs(inst:GetDescendants()) do
            if d:IsA("BasePart") then
                registerIfPooled(d)
            end
        end
    end
end

for _, child in ipairs(worldOrigin:GetChildren()) do
    if not IGNORED_ORIGIN_FOLDERS[child.Name] then
        if child:IsA("BasePart") then
            registerIfPooled(child)
        elseif child:IsA("Folder") or child:IsA("Model") then
            for _, d in ipairs(child:GetDescendants()) do
                if d:IsA("BasePart") then
                    registerIfPooled(d)
                end
            end
        end
    end
end
do
    local partIclesPool = workspace.Terrain:FindFirstChild("Part_IclesPooled")
    if partIclesPool then
        for _, d in ipairs(partIclesPool:GetDescendants()) do
            if d:IsA("BasePart") then
                registerIfPooled(d)
            end
        end
    end
end

local function clearColorSubtreeCache(obj)
    coloredObjects[obj] = nil
    local desc = obj:GetDescendants()
    for i = 1, #desc do
        coloredObjects[desc[i]] = nil
    end
end

scanPooledPartsNearPlayer = function(cat, comp)
    if not (comp and running) then
        return
    end
    local _, root = getCharRoot()
    if not root then
        return
    end
    local rootPos = root.Position
    for part in pairs(pooledParts) do
        if part and part.Parent then
            local pos = part.Position
            if math.abs(pos.Y) >= 5e4 or math.abs(pos.X) >= 5e4 or math.abs(pos.Z) >= 5e4 then
                if pooledPartOwnerCat[part] ~= nil then
                    clearColorSubtreeCache(part)
                    pooledPartOwnerCat[part] = nil
                end
            elseif not isMovementDashOrGeppo(part) and ((pos - rootPos).Magnitude <= 145 or (fxOwner.hasRecentBindableForInst and fxOwner.hasRecentBindableForInst(part))) then
                if not (fxOwner.isForeignNearPos and fxOwner.isForeignNearPos(pos)) then
                    local partCat = inferCategoryFromInstance(part) or cat
                    local ownerCat = pooledPartOwnerCat[part]
                    if partCat == cat and (ownerCat == nil or ownerCat == cat) then
                        if coloredObjects[part] ~= comp then
                            clearColorSubtreeCache(part)
                            pooledPartOwnerCat[part] = cat
                            colorSubtreeWith(part, comp, 6.5)
                            enhanceSkillSpawnPart(part, comp)
                        end
                    end
                end
            end
        end
    end
end

local function activateCastForCategory(cat, tool, isRealTrigger)
    if not cat then
        return nil
    end
    local now = os.clock()
    if fxOwner.noteLocalAction then
        fxOwner.noteLocalAction(cat, isRealTrigger, tool)
    end
    if isRealTrigger then
        lastSkillTriggerClock = now
        lastCategoryTriggerClock[cat] = now
    end
    local comp = getCompiledSkin(selectedSkins[cat], cat)

    if (now - lastCastClock) >= CAST_COOLDOWN_SECONDS or lastCastCategory ~= cat or isRealTrigger then
        lastCastClock = now
        lastCastCategory = cat
        lastCastCompiled = comp
        if comp and tool then
            recolorToolVfx(tool, comp)
        end
    end
    activeUntil = comp and (now + ACTIVE_WINDOW_SECONDS) or 0

    if comp then
        pooledWatchUntil = math.max(pooledWatchUntil, now + 2.4)
        ensureSweepLoop()
        if (now - lastPooledScanClock) >= 0.04 then
            lastPooledScanClock = now
            scanPooledPartsNearPlayer(cat, comp)
        end
    end
    return comp
end

local function isPortalGlobalFx(inst)
    if not inst then
        return false
    end
    local cur = inst
    while cur and cur ~= workspace and cur ~= Lighting and cur ~= workspace.Terrain do
        if PORTAL_GLOBAL_NAMES[cur.Name] then
            return true
        end
        cur = cur.Parent
    end
    return false
end

local function resolveActiveCompiledForSpawn(inst)
    local now = os.clock()
    if inst and not isOtherPlayersGhostStorage(inst) and inst:FindFirstAncestor("GhostProxyStorage_" .. LocalPlayer.Name) then
        return selectedSkins.Fruit and getCompiledSkin(selectedSkins.Fruit, "Fruit") or nil
    end
    if isPortalGlobalFx(inst) then
        if not fxOwner.canColorPortalArena() then
            return nil
        end
        return selectedSkins.Fruit and getCompiledSkin(selectedSkins.Fruit, "Fruit") or nil
    end
    local winCat = fxOwner.getLocalWindowCat and fxOwner.getLocalWindowCat(getInstanceWorldPosition(inst)) or nil
    if winCat == "OFF" then
        return nil
    elseif winCat then
        return selectedSkins[winCat] and getCompiledSkin(selectedSkins[winCat], winCat) or nil
    end
    local inferredCat = inferCategoryFromInstance(inst)
    if inferredCat then
        return selectedSkins[inferredCat] and getCompiledSkin(selectedSkins[inferredCat], inferredCat) or nil
    end
    local _, currentCat = getEquippedWeaponAndCategory()
    if currentCat then
        if currentCat == lastCastCategory then
            if now <= activeUntil then
                return lastCastCompiled
            end
            return selectedSkins[currentCat] and getCompiledSkin(selectedSkins[currentCat], currentCat) or nil
        end
        if (now - lastCastClock) <= 0.40 and (lastCategoryTriggerClock[currentCat] or 0) < lastCastClock and lastCastCompiled then
            return lastCastCompiled
        end
        return selectedSkins[currentCat] and getCompiledSkin(selectedSkins[currentCat], currentCat) or nil
    end
    if now <= activeUntil and lastCastCompiled then
        return lastCastCompiled
    end
    return nil
end

local function bindToolActivated(tool)
    if fxOwner.watchToolHolding then
        fxOwner.watchToolHolding(tool)
    end
    if hookedTool == tool then
        return
    end
    if toolActivatedConn then
        toolActivatedConn:Disconnect()
        toolActivatedConn = nil
    end
    hookedTool = tool
    local cat = getToolCategory(tool)
    if not cat then
        return
    end
    toolActivatedConn = tool.Activated:Connect(function()
        if running then
            activateCastForCategory(cat, tool, true)
        end
    end)
end

local eyedropHandler = nil
local onUiToggleHidden = nil

-- PC & Mobile: Theo dõi Dash (Q / BoundActionDodge) + Geppo (Space/JumpButton khi đang trên không)
trackConn(UserInputService.JumpRequest:Connect(function()
    if not running then
        return
    end
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum and hum.FloorMaterial == Enum.Material.Air then
        lastMovementClock = os.clock()
    end
end))

-- PC: Bấm & thả phím Z/X/C/V/F -> giữ cửa sổ theo dõi chiêu thức đang tung (tách biệt với Q/Space) + Delete ẩn UI
trackConn(UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if not running then
        return
    end
    if input.KeyCode == Enum.KeyCode.Delete and not UserInputService:GetFocusedTextBox() then
        uiHidden = not uiHidden
        if onUiToggleHidden then
            onUiToggleHidden(uiHidden)
        end
        return
    end
    if eyedropHandler and not gameProcessed and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
        if eyedropHandler(input.Position) then
            return
        end
    end
    if input.KeyCode == Enum.KeyCode.Q or input.KeyCode == Enum.KeyCode.ButtonB then
        lastMovementClock = os.clock()
        return
    elseif input.KeyCode == Enum.KeyCode.Space or input.KeyCode == Enum.KeyCode.ButtonA then
        local char = LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum and hum.FloorMaterial == Enum.Material.Air then
            lastMovementClock = os.clock()
        end
        return
    end
    if (input.KeyCode == Enum.KeyCode.T or input.KeyCode == Enum.KeyCode.Y) and not gameProcessed and not UserInputService:GetFocusedTextBox() then
        activateCastForCategory("Race", nil, true)
        return
    end
    local tool, cat = getEquippedWeaponAndCategory()
    if not cat then
        return
    end
    if SKILL_KEYS[input.KeyCode] then
        activateCastForCategory(cat, tool, true)
    elseif (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) and not gameProcessed then
        activateCastForCategory(cat, tool, true)
    end
end))

trackConn(UserInputService.InputEnded:Connect(function(input)
    if not running then
        return
    end
    if input.KeyCode == Enum.KeyCode.T or input.KeyCode == Enum.KeyCode.Y then
        activateCastForCategory("Race", nil, true)
        return
    end
    if SKILL_KEYS[input.KeyCode] then
        local tool, cat = getEquippedWeaponAndCategory()
        if cat then
            activateCastForCategory(cat, tool, true)
        end
    end
end))

-- Mobile & Chuột bấm vào thanh Skill UI (`PlayerGui.Main.Skills`): vẫn bắt dù gameProcessed == true
task.spawn(function()
    local pg = LocalPlayer:WaitForChild("PlayerGui", 15)
    if not (pg and running) then
        return
    end
    queueIconSync()
    trackConn(pg.ChildAdded:Connect(function(ch)
        if running and (ch.Name == "Backpack" or ch.Name == "Main") then
            queueIconSync()
        end
    end))

    local main = pg:WaitForChild("Main", 15)
    local skillsGui = main and main:WaitForChild("Skills", 15)
    if not (skillsGui and running) then
        return
    end

    local function hookSkillButton(obj)
        if obj:IsA("GuiButton") then
            local function onSkillPress()
                if not running then
                    return
                end
                local tool, cat = getEquippedWeaponAndCategory()
                if cat then
                    activateCastForCategory(cat, tool, true)
                end
            end
            trackConn(obj.MouseButton1Down:Connect(onSkillPress))
            trackConn(obj.MouseButton1Up:Connect(onSkillPress))
            trackConn(obj.Activated:Connect(onSkillPress))
        end
    end

    for _, d in ipairs(skillsGui:GetDescendants()) do
        hookSkillButton(d)
    end
    trackConn(skillsGui.DescendantAdded:Connect(hookSkillButton))

    local function hookMobileMoveBtn(obj)
        if not (running and obj:IsA("GuiButton")) then
            return
        end
        if obj.Name == "BoundActionDodge" then
            trackConn(obj.MouseButton1Down:Connect(function()
                lastMovementClock = os.clock()
            end))
        elseif obj.Name == "JumpButton" then
            trackConn(obj.MouseButton1Down:Connect(function()
                local char = LocalPlayer.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                if hum and hum.FloorMaterial == Enum.Material.Air then
                    lastMovementClock = os.clock()
                end
            end))
        elseif obj.Name == "RaceV4Button" then
            trackConn(obj.MouseButton1Down:Connect(function()
                activateCastForCategory("Race", nil, true)
            end))
        end
    end
    for _, d in ipairs(pg:GetDescendants()) do
        hookMobileMoveBtn(d)
    end
    trackConn(pg.DescendantAdded:Connect(hookMobileMoveBtn))
end)

-- ============================================================================
-- LẮNG NGHE TẤT CẢ PART / LINH HỒN / VFX SINH RA (ĐỔI MÀU + MƯỢT HÓA TRỰC TIẾP)
-- ============================================================================
local pendingDeferChecks = 0

local function syncPortalArenaIfPresent(compOverride)
    if not running then
        return
    end
    local comp = compOverride or getCompiledSkin(selectedSkins.Fruit, "Fruit")
    if not comp then
        return
    end
    local dim = worldOrigin:FindFirstChild("VArenaDimension")
    if dim then
        colorSubtreeWith(dim, comp, 14)
    end
    local xwp = worldOrigin:FindFirstChild("XWorldParticles")
    if xwp then
        colorSubtreeWith(xwp, comp, 10)
    end
    local wsMap = workspace:FindFirstChild("Map")
    local stagePart = wsMap and wsMap:FindFirstChild("StagePart")
    if stagePart then
        colorSubtreeWith(stagePart, comp, 14)
    end
    local layers = Lighting:FindFirstChild("LightingLayers")
    local spaceAtm = layers and layers:FindFirstChild("SpaceAtmosphere")
    if spaceAtm then
        colorSingleWith(spaceAtm, comp, 14)
    end
    local px = Lighting:FindFirstChild("PortalXColor")
    if px and px:IsA("ColorCorrectionEffect") then
        colorSingleWith(px, comp, 8)
    end
end

local function applySpawnedInstance(inst, isOwnGhost, allowSubtree, customHold, forcedComp, isTerrain)
    local _, root = getCharRoot()
    local inferredCat = inferCategoryFromInstance(inst)
    if isMovementSuppressedForSpawn(inst, root, isOwnGhost, false, inferredCat ~= nil) then
        return
    end

    local comp = forcedComp
    if not comp then
        local okOwn, ownedComp = fxOwner.checkSpawn(inst, isTerrain == true, inferredCat)
        if not okOwn or not ownedComp then
            return
        end
        comp = ownedComp
    end

    if pooledParts[inst] and comp.category then
        pooledPartOwnerCat[inst] = comp.category
    end

    local hold = customHold or (isOwnGhost and 8 or 6.5)
    if allowSubtree then
        colorSubtreeWith(inst, comp, hold)
    else
        colorSingleWith(inst, comp, hold)
    end

    if inst:IsA("BasePart") and not isOwnGhost and inst.Name ~= "StagePart" and inst.Name ~= "InvisWall" then
        enhanceSkillSpawnPart(inst, comp)
    end
end

local function handleSpawnedVfx(inst, isTerrain)
    if not running or inst.Name:sub(1, 9) == "ModSkinFx" then
        return
    end
    if not isTerrain and (isIgnoredOriginDescendant(inst) or isOtherPlayersGhostStorage(inst)) then
        return
    end
    if isMovementDashOrGeppo(inst) then
        return
    end
    registerIfPooled(inst)

    if isPortalGlobalFx(inst) then
        if not fxOwner.canColorPortalArena() then
            return
        end
        local fruitComp = selectedSkins.Fruit and getCompiledSkin(selectedSkins.Fruit, "Fruit") or nil
        if fruitComp then
            local allowSub = inst:IsA("Model") or inst:IsA("Folder") or inst:IsA("BasePart") or inst:IsA("Attachment")
            applySpawnedInstance(inst, false, allowSub, 14, fruitComp, isTerrain)
            if inst.Name == "VArenaDimension" or inst.Name == "XWorldParticles" then
                task.delay(0.8, function()
                    if running and inst.Parent and selectedSkins.Fruit and fxOwner.canColorPortalArena() then
                        local c = getCompiledSkin(selectedSkins.Fruit, "Fruit")
                        if c then
                            colorSubtreeWith(inst, c, 14)
                        end
                    end
                end)
            end
        end
        return
    end

    local isOwnGhost = (not isTerrain) and (inst:FindFirstAncestor("GhostProxyStorage_" .. LocalPlayer.Name) ~= nil)
    local allowSubtree = (not isOwnGhost) and inst.Name ~= "AttachmentPairContainer" and (inst:IsA("Model") or inst:IsA("Folder") or inst:IsA("BasePart") or inst:IsA("Attachment"))
    local inferredCat = inferCategoryFromInstance(inst)
    local okOwn, ownComp = fxOwner.checkSpawn(inst, isTerrain, inferredCat)
    if okOwn == true and ownComp then
        applySpawnedInstance(inst, isOwnGhost, allowSubtree, isOwnGhost and 8 or 6.5, ownComp, isTerrain)
        return
    elseif okOwn == false then
        return
    end

    -- okOwn == nil: thư mục trống hoặc prefab mới clone tại (0,0,0) trước khi dời CFrame / gắn Weld
    if not pooledParts[inst] and pendingDeferChecks < 300 then
        pendingDeferChecks = pendingDeferChecks + 1
        task.defer(function()
            pendingDeferChecks = math.max(0, pendingDeferChecks - 1)
            if not (running and inst.Parent) or isMovementDashOrGeppo(inst) then
                return
            end
            local inf2 = inferCategoryFromInstance(inst)
            local ok2, comp2 = fxOwner.checkSpawn(inst, isTerrain, inf2)
            if ok2 == true and comp2 then
                applySpawnedInstance(inst, isOwnGhost, allowSubtree, 6.5, comp2, isTerrain)
            elseif ok2 == nil then
                task.delay(0.035, function()
                    if not (running and inst.Parent) or isMovementDashOrGeppo(inst) then
                        return
                    end
                    local ok3, comp3 = fxOwner.checkSpawn(inst, isTerrain, inferCategoryFromInstance(inst))
                    if ok3 == true and comp3 then
                        applySpawnedInstance(inst, isOwnGhost, allowSubtree, 6.5, comp3, isTerrain)
                    end
                end)
            end
        end)
    end
end

local function shouldProcessVfxNode(inst)
    return inst:IsA("Model")
        or inst:IsA("Folder")
        or inst:IsA("Attachment")
        or inst:IsA("BillboardGui")
        or inst:IsA("SurfaceGui")
        or isVisualObject(inst)
end

-- Sync tức thì màu cơ bản ngay frame 0 trước :Emit() để không lộ màu gốc dù không sửa ReplicatedStorage.FX dùng chung
trackConn(worldOrigin.DescendantAdded:Connect(function(inst)
    if not running or inst.Name:sub(1, 9) == "ModSkinFx" or not shouldProcessVfxNode(inst) then
        return
    end
    pcall(fxOwner.preColorSync, inst, false)
    task.defer(function()
        if running and inst.Parent then
            handleSpawnedVfx(inst, false)
        end
    end)
end))

trackConn(workspace.Terrain.DescendantAdded:Connect(function(inst)
    if not running or inst.Name:sub(1, 9) == "ModSkinFx" or not shouldProcessVfxNode(inst) then
        return
    end
    pcall(fxOwner.preColorSync, inst, true)
    task.defer(function()
        if running and inst.Parent then
            handleSpawnedVfx(inst, true)
        end
    end)
end))

trackConn(Lighting.ChildAdded:Connect(function(child)
    if not running then
        return
    end
    if child:IsA("ColorCorrectionEffect") or child:IsA("Atmosphere") then
        if not fxOwner.canColorLightingFx(child) then
            return
        end
        local comp
        if PORTAL_GLOBAL_NAMES[child.Name] or child.Name == "PainScreen" then
            comp = selectedSkins.Fruit and getCompiledSkin(selectedSkins.Fruit, "Fruit") or nil
        else
            comp = resolveActiveCompiledForSpawn(child)
        end
        if comp then
            colorSingleWith(child, comp, 8)
        end
    end
end))

local lightingLayers = Lighting:FindFirstChild("LightingLayers")
if lightingLayers then
    trackConn(lightingLayers.ChildAdded:Connect(function(child)
        if not running then
            return
        end
        if child.Name == "SpaceAtmosphere" and child:IsA("Atmosphere") then
            local comp = selectedSkins.Fruit and getCompiledSkin(selectedSkins.Fruit, "Fruit") or nil
            if comp then
                colorSingleWith(child, comp, 14)
                syncPortalArenaIfPresent(comp)
            end
        end
    end))
end

local wsMapFolder = workspace:FindFirstChild("Map")
if wsMapFolder then
    trackConn(wsMapFolder.ChildAdded:Connect(function(child)
        if not running then
            return
        end
        if child.Name == "StagePart" then
            local comp = selectedSkins.Fruit and getCompiledSkin(selectedSkins.Fruit, "Fruit") or nil
            if comp then
                colorSubtreeWith(child, comp, 14)
            end
        end
    end))
end

trackConn(workspace.ChildAdded:Connect(function(child)
    if not running or child.Name:sub(1, 9) == "ModSkinFx" or IGNORED_WORKSPACE_ROOTS[child.Name] then
        return
    end
    task.defer(function()
        if not (running and child.Parent) or isMovementDashOrGeppo(child) then
            return
        end
        registerIfPooled(child)
        local inferred = inferCategoryFromInstance(child)
        if os.clock() > activeUntil and not inferred then
            return
        end
        local _, root = getCharRoot()
        if isMovementSuppressedForSpawn(child, root, false, false, inferred ~= nil) then
            return
        end
        if isNearRoot(child, root) then
            local comp = resolveActiveCompiledForSpawn(child)
            if comp then
                if pooledParts[child] and comp.category then
                    pooledPartOwnerCat[child] = comp.category
                end
                colorSubtreeWith(child, comp, SWEEP_HOLD_SECONDS)
                local fxPart = child:IsA("BasePart") and child or child:FindFirstChildWhichIsA("BasePart", true)
                if fxPart and not isMovementDashOrGeppo(fxPart) then
                    enhanceSkillSpawnPart(fxPart, comp)
                end
            end
        elseif lastCastCompiled or inferred then
            task.delay(0.05, function()
                if not (running and child.Parent) or (os.clock() > activeUntil and not inferred) or isMovementDashOrGeppo(child) then
                    return
                end
                local _, curRoot = getCharRoot()
                if isMovementSuppressedForSpawn(child, curRoot, false, false, inferred ~= nil) then
                    return
                end
                local comp = resolveActiveCompiledForSpawn(child)
                if comp and isNearRoot(child, curRoot) then
                    if pooledParts[child] and comp.category then
                        pooledPartOwnerCat[child] = comp.category
                    end
                    colorSubtreeWith(child, comp, SWEEP_HOLD_SECONDS)
                    local fxPart = child:IsA("BasePart") and child or child:FindFirstChildWhichIsA("BasePart", true)
                    if fxPart and not isMovementDashOrGeppo(fxPart) then
                        enhanceSkillSpawnPart(fxPart, comp)
                    end
                end
            end)
        end
    end)
end))

local function bindCharacter(char)
    if charDescConn then
        charDescConn:Disconnect()
        charDescConn = nil
    end
    hookedTool = nil
    if toolActivatedConn then
        toolActivatedConn:Disconnect()
        toolActivatedConn = nil
    end
    if not char then
        return
    end

    local existingTool = char:FindFirstChildOfClass("Tool")
    if existingTool then
        bindToolActivated(existingTool)
    end
    if syncCharacterRaceVisuals then
        task.defer(syncCharacterRaceVisuals)
    end

    charDescConn = char.DescendantAdded:Connect(function(inst)
        if not running then
            return
        end
        if inst:IsA("Tool") and inst.Parent == char then
            bindToolActivated(inst)
            task.defer(syncNativeFruitVFXColors)
            queueIconSync()
            return
        end
        if not shouldProcessVfxNode(inst) then
            return
        end
        pcall(fxOwner.preColorCharSync, char, inst)
        task.defer(function()
            if not (running and inst.Parent) then
                return
            end
            if PORTAL_GLOBAL_NAMES[inst.Name] then
                local fc = selectedSkins.Fruit and getCompiledSkin(selectedSkins.Fruit, "Fruit") or nil
                if fc then
                    colorSingleWith(inst, fc, 8)
                end
                return
            end
            local eqAnc = inst:FindFirstAncestor("EquippedWeapon")
            if eqAnc then
                local wName = eqAnc:GetAttribute("WeaponName")
                local eqCat = (type(wName) == "string" and matchExplicitWeaponKey(normalizeEffectKey(wName))) or select(2, getEquippedWeaponAndCategory())
                local eqComp = eqCat and selectedSkins[eqCat] and getCompiledSkin(selectedSkins[eqCat], eqCat) or nil
                if eqComp and (inst:IsA("Trail") or inst:IsA("ParticleEmitter") or inst:IsA("Beam") or inst:IsA("Light") or inst:IsA("Fire")) then
                    colorSingleWith(inst, eqComp, 6.5)
                end
                return
            end
            local toolAnc = inst:FindFirstAncestorOfClass("Tool")
            if toolAnc then
                local tCat = getToolCategory(toolAnc)
                local tComp = tCat and selectedSkins[tCat] and getCompiledSkin(selectedSkins[tCat], tCat) or nil
                if tComp and (not inst:IsA("BasePart") or inst.Name:match("Slash") or inst.Name:match("VFX") or inst.Name:match("Aura")) and isVisualObject(inst) then
                    colorSingleWith(inst, tComp, 6.5)
                end
                return
            end
            local wingAnc = inst:FindFirstAncestor("WingV2") or (inst.Name == "WingV2" and inst or nil)
            if wingAnc or inst.Name == "DracoTail" or inst:FindFirstAncestor("DracoTail") then
                local rComp = selectedSkins.Race and getCompiledSkin(selectedSkins.Race, "Race") or nil
                if rComp then
                    if inst:IsA("Model") or inst:IsA("BasePart") or inst:IsA("Folder") then
                        colorSubtreeWith(inst, rComp, 8)
                    else
                        colorSingleWith(inst, rComp, 8)
                    end
                end
                return
            end
            local inferred = inferCategoryFromInstance(inst)
            local comp = resolveActiveCompiledForSpawn(inst)
            if not comp or (os.clock() > activeUntil and not inferred and not fxOwner.hasRecentBindableForInst(inst)) then
                return
            end
            if isMovementSuppressedForSpawn(inst, char:FindFirstChild("HumanoidRootPart"), false, true, inferred ~= nil) then
                return
            end
            if inst:IsA("Accessory") or inst:FindFirstAncestorOfClass("Accessory") then
                return
            end
            if inst:IsA("BasePart") and BODY_PART_NAMES[inst.Name] then
                return
            end
            if inst:IsA("Model") or inst:IsA("Folder") or inst:IsA("BasePart") or inst:IsA("Attachment") then
                colorSingleWith(inst, comp, 6.5)
                for _, d in ipairs(inst:GetDescendants()) do
                    if not (d:IsA("BasePart") and BODY_PART_NAMES[d.Name]) and not d:IsA("Accessory") and not d:FindFirstAncestorOfClass("Accessory") then
                        colorSingleWith(d, comp, 6.5)
                    end
                end
            else
                colorSingleWith(inst, comp, 6.5)
            end
        end)
    end)
end

syncCharacterRaceVisuals = function()
    local char = LocalPlayer.Character
    if not char then
        return
    end
    local rComp = selectedSkins.Race and getCompiledSkin(selectedSkins.Race, "Race") or nil
    for _, d in ipairs(char:GetDescendants()) do
        if d.Name == "WingV2" or d.Name == "DracoTail" or d.Name == "RaceAura" or d.Name == "RaceAuraEffect" then
            if rComp then
                if not (d:IsA("BasePart") and BODY_PART_NAMES[d.Name]) then
                    colorSubtreeWith(d, rComp, 8)
                end
            else
                coloredObjects[d] = nil
                if fxOwner.detachColorLock then
                    fxOwner.detachColorLock(d)
                end
                for _, sub in ipairs(d:GetDescendants()) do
                    coloredObjects[sub] = nil
                    if fxOwner.detachColorLock then
                        fxOwner.detachColorLock(sub)
                    end
                end
            end
        end
    end
end

if LocalPlayer.Character then
    bindCharacter(LocalPlayer.Character)
end
trackConn(LocalPlayer.CharacterAdded:Connect(bindCharacter))

do
    local bpWatchConn = nil
    local function watchBackpackTools(bp)
        if bpWatchConn then
            bpWatchConn:Disconnect()
            bpWatchConn = nil
        end
        if not bp then
            return
        end
        for _, ch in ipairs(bp:GetChildren()) do
            if ch:IsA("Tool") and fxOwner.watchToolHolding then
                fxOwner.watchToolHolding(ch)
            end
        end
        bpWatchConn = bp.ChildAdded:Connect(function(ch)
            if running and ch:IsA("Tool") and fxOwner.watchToolHolding then
                fxOwner.watchToolHolding(ch)
            end
        end)
        trackConn(bpWatchConn)
    end
    if LocalPlayer:FindFirstChild("Backpack") then
        watchBackpackTools(LocalPlayer.Backpack)
    end
    trackConn(LocalPlayer.ChildAdded:Connect(function(ch)
        if running and ch.Name == "Backpack" and ch:IsA("Backpack") then
            watchBackpackTools(ch)
        end
    end))
end

local function bindCamera(cam)
    if cameraDescConn then
        cameraDescConn:Disconnect()
        cameraDescConn = nil
    end
    if not cam then
        return
    end
    cameraDescConn = cam.DescendantAdded:Connect(function(inst)
        if not running then
            return
        end
        task.defer(function()
            if running and inst.Parent and (os.clock() <= activeUntil or inferCategoryFromInstance(inst) ~= nil) then
                local comp = resolveActiveCompiledForSpawn(inst)
                if comp then
                    colorSingleWith(inst, comp, SWEEP_HOLD_SECONDS)
                end
            end
        end)
    end)
end

if workspace.CurrentCamera then
    bindCamera(workspace.CurrentCamera)
end
trackConn(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
    bindCamera(workspace.CurrentCamera)
end))

-- ============================================================================
-- ĐIỀU KHIỂN ÁNH SÁNG CLIENT (DAY / NIGHT / LUÔN SÁNG Ở TẦNG LIGHTING)
-- ============================================================================
local lightingMode = "auto" -- "auto" | "day" | "night" | "custom"
local lightingClockTime = Lighting.ClockTime
local alwaysBrightLighting = false
local applyClientLighting
local restoreClientLighting

do
    local capturedOrig = nil
    local lastServerClock = Lighting.ClockTime
    local applyingNow = false
    local syncPending = false
    local nightValueObj = nil
    local origNightValue = nil

    local function ensureNightObj()
        if nightValueObj and nightValueObj.Parent then
            return nightValueObj
        end
        local layers = Lighting:FindFirstChild("LightingLayers")
        local nightAtmos = layers and layers:FindFirstChild("Night")
        local valObj = nightAtmos and nightAtmos:FindFirstChild("Intensity")
        if valObj and valObj:IsA("NumberValue") then
            nightValueObj = valObj
            if origNightValue == nil then
                origNightValue = valObj.Value
            end
            trackConn(valObj:GetPropertyChangedSignal("Value"):Connect(function()
                if not running then
                    return
                end
                if not applyingNow then
                    origNightValue = valObj.Value
                    if alwaysBrightLighting or lightingMode == "day" or (lightingMode == "custom" and lightingClockTime >= 6 and lightingClockTime <= 18) then
                        if not syncPending then
                            syncPending = true
                            task.defer(function()
                                syncPending = false
                                applyClientLighting()
                            end)
                        end
                    end
                end
            end))
        end
        return nightValueObj
    end

    local function captureOriginalLighting()
        if capturedOrig then
            return
        end
        capturedOrig = {
            ClockTime = Lighting.ClockTime,
            Brightness = Lighting.Brightness,
            Ambient = Lighting.Ambient,
            OutdoorAmbient = Lighting.OutdoorAmbient,
            ExposureCompensation = Lighting.ExposureCompensation,
            FogEnd = Lighting.FogEnd
        }
        lastServerClock = capturedOrig.ClockTime
        ensureNightObj()
    end

    applyClientLighting = function()
        if not running then
            return
        end
        captureOriginalLighting()
        applyingNow = true
        if lightingMode ~= "auto" then
            Lighting.ClockTime = math.clamp(lightingClockTime, 0, 24)
        elseif alwaysBrightLighting then
            Lighting.ClockTime = 14
        end

        local nObj = ensureNightObj()
        if alwaysBrightLighting then
            Lighting.Brightness = math.max(capturedOrig.Brightness, 3.2)
            Lighting.Ambient = Color3.fromRGB(168, 172, 182)
            Lighting.OutdoorAmbient = Color3.fromRGB(192, 196, 206)
            Lighting.ExposureCompensation = math.max(capturedOrig.ExposureCompensation, 0.35)
            Lighting.FogEnd = math.max(capturedOrig.FogEnd, 100000)
            if nObj then
                nObj.Value = 0
            end
        else
            Lighting.Brightness = capturedOrig.Brightness
            Lighting.Ambient = capturedOrig.Ambient
            Lighting.OutdoorAmbient = capturedOrig.OutdoorAmbient
            Lighting.ExposureCompensation = capturedOrig.ExposureCompensation
            Lighting.FogEnd = capturedOrig.FogEnd
            if nObj then
                if lightingMode == "day" or (lightingMode == "custom" and lightingClockTime >= 6 and lightingClockTime <= 18) then
                    nObj.Value = 0
                elseif lightingMode == "night" then
                    nObj.Value = math.max(origNightValue or 0, 0.85)
                elseif origNightValue ~= nil then
                    nObj.Value = origNightValue
                end
            end
        end
        applyingNow = false
    end

    restoreClientLighting = function()
        if not capturedOrig then
            return
        end
        applyingNow = true
        Lighting.ClockTime = lastServerClock
        Lighting.Brightness = capturedOrig.Brightness
        Lighting.Ambient = capturedOrig.Ambient
        Lighting.OutdoorAmbient = capturedOrig.OutdoorAmbient
        Lighting.ExposureCompensation = capturedOrig.ExposureCompensation
        Lighting.FogEnd = capturedOrig.FogEnd
        local nObj = ensureNightObj()
        if nObj and origNightValue ~= nil then
            nObj.Value = origNightValue
        end
        applyingNow = false
    end

    local function queueLightingSync(propName)
        if not running or applyingNow then
            return
        end
        if propName == "ClockTime" then
            lastServerClock = Lighting.ClockTime
        elseif capturedOrig then
            if propName == "Brightness" then
                capturedOrig.Brightness = Lighting.Brightness
            elseif propName == "Ambient" then
                capturedOrig.Ambient = Lighting.Ambient
            elseif propName == "OutdoorAmbient" then
                capturedOrig.OutdoorAmbient = Lighting.OutdoorAmbient
            elseif propName == "ExposureCompensation" then
                capturedOrig.ExposureCompensation = Lighting.ExposureCompensation
            elseif propName == "FogEnd" then
                capturedOrig.FogEnd = Lighting.FogEnd
            end
        end
        if lightingMode ~= "auto" or alwaysBrightLighting then
            if not syncPending then
                syncPending = true
                task.defer(function()
                    syncPending = false
                    if running and (lightingMode ~= "auto" or alwaysBrightLighting) then
                        applyClientLighting()
                    end
                end)
            end
        end
    end

    local watchedProps = { "ClockTime", "Brightness", "Ambient", "OutdoorAmbient", "ExposureCompensation", "FogEnd" }
    for _, prop in ipairs(watchedProps) do
        trackConn(Lighting:GetPropertyChangedSignal(prop):Connect(function()
            queueLightingSync(prop)
        end))
    end
end

-- ============================================================================
-- GIAO DIỆN UI LIST CHỌN MÀU CHO TỪNG LOẠI VŨ KHÍ
-- ============================================================================
local function resolveGuiParent()
    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and hui then
            return hui
        end
    end
    local ok = pcall(function()
        return CoreGui.Name
    end)
    if ok then
        return CoreGui
    end
    return LocalPlayer:WaitForChild("PlayerGui")
end

local function createUI()
    local screenGui = Instance.new("ScreenGui")
    screenGui.Name = "ModSkinWeaponUI"
    screenGui.ResetOnSpawn = false
    screenGui.Enabled = not uiHidden
    screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    if type(syn) == "table" and type(syn.protect_gui) == "function" then
        pcall(syn.protect_gui, screenGui)
    end
    screenGui.Parent = resolveGuiParent()

    local cancelEyedrop = nil
    onUiToggleHidden = function(hidden)
        screenGui.Enabled = not hidden
        if hidden and cancelEyedrop then
            cancelEyedrop()
        end
    end

    local mainFrame = Instance.new("Frame")
    mainFrame.Size = UDim2.fromOffset(430, 724)
    mainFrame.Position = UDim2.new(1, -446, 0.5, -362)
    mainFrame.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
    mainFrame.BorderSizePixel = 0
    mainFrame.Active = true
    mainFrame.Parent = screenGui
    Instance.new("UICorner", mainFrame).CornerRadius = UDim.new(0, 10)
    local stroke = Instance.new("UIStroke", mainFrame)
    stroke.Color = Color3.fromRGB(62, 68, 86)
    stroke.Thickness = 1.2

    local uiScale = Instance.new("UIScale", mainFrame)
    local function updateScale()
        local cam = workspace.CurrentCamera
        if not cam then
            return
        end
        local vp = cam.ViewportSize
        local sy = (vp.Y > 0) and ((vp.Y - 20) / 724) or 1
        local sx = (vp.X > 0) and ((vp.X - 20) / 430) or 1
        uiScale.Scale = math.clamp(math.min(sx, sy, 1), 0.50, 1)
    end
    updateScale()
    if workspace.CurrentCamera then
        trackConn(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(updateScale))
    end

    local titleBar = Instance.new("Frame")
    titleBar.Size = UDim2.new(1, 0, 0, 38)
    titleBar.BackgroundColor3 = Color3.fromRGB(29, 32, 42)
    titleBar.BorderSizePixel = 0
    titleBar.Parent = mainFrame
    Instance.new("UICorner", titleBar).CornerRadius = UDim.new(0, 10)
    local titleFix = Instance.new("Frame", titleBar)
    titleFix.Size = UDim2.new(1, 0, 0, 10)
    titleFix.Position = UDim2.new(0, 0, 1, -10)
    titleFix.BackgroundColor3 = Color3.fromRGB(29, 32, 42)
    titleFix.BorderSizePixel = 0

    local titleLbl = Instance.new("TextLabel", titleBar)
    titleLbl.Size = UDim2.new(1, -84, 1, 0)
    titleLbl.Position = UDim2.fromOffset(12, 0)
    titleLbl.BackgroundTransparency = 1
    titleLbl.Font = Enum.Font.GothamBold
    titleLbl.TextSize = 16
    titleLbl.TextXAlignment = Enum.TextXAlignment.Left
    titleLbl.TextColor3 = Color3.fromRGB(238, 242, 250)
    titleLbl.Text = "Mod Skin Vũ Khí  [Del: Ẩn]"

    local minBtn = Instance.new("TextButton", titleBar)
    minBtn.Size = UDim2.fromOffset(30, 28)
    minBtn.Position = UDim2.new(1, -68, 0.5, -14)
    minBtn.BackgroundColor3 = Color3.fromRGB(50, 56, 72)
    minBtn.Font = Enum.Font.GothamBold
    minBtn.TextSize = 17
    minBtn.TextColor3 = Color3.new(1, 1, 1)
    minBtn.Text = "-"
    Instance.new("UICorner", minBtn).CornerRadius = UDim.new(0, 6)

    local closeBtn = Instance.new("TextButton", titleBar)
    closeBtn.Size = UDim2.fromOffset(30, 28)
    closeBtn.Position = UDim2.new(1, -34, 0.5, -14)
    closeBtn.BackgroundColor3 = Color3.fromRGB(165, 52, 52)
    closeBtn.Font = Enum.Font.GothamBold
    closeBtn.TextSize = 15
    closeBtn.TextColor3 = Color3.new(1, 1, 1)
    closeBtn.Text = "X"
    Instance.new("UICorner", closeBtn).CornerRadius = UDim.new(0, 6)

    do
        local dragging = false
        local dragStart, startPos
        trackConn(titleBar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragging = true
                dragStart = input.Position
                startPos = mainFrame.Position
            end
        end))
        trackConn(UserInputService.InputChanged:Connect(function(input)
            if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                local delta = input.Position - dragStart
                mainFrame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
            end
        end))
        trackConn(UserInputService.InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragging = false
            end
        end))
    end

    local body = Instance.new("Frame", mainFrame)
    body.Size = UDim2.new(1, -20, 1, -48)
    body.Position = UDim2.fromOffset(10, 42)
    body.BackgroundTransparency = 1

    local tabsBar = Instance.new("Frame", body)
    tabsBar.Size = UDim2.new(1, 0, 0, 36)
    tabsBar.BackgroundTransparency = 1

    local tabButtons = {}
    local listFrame = Instance.new("ScrollingFrame", body)
    listFrame.Size = UDim2.new(1, 0, 0, 158)
    listFrame.Position = UDim2.fromOffset(0, 42)
    listFrame.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
    listFrame.BorderSizePixel = 0
    listFrame.ScrollBarThickness = 5
    listFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
    listFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
    Instance.new("UICorner", listFrame).CornerRadius = UDim.new(0, 7)

    local listPad = Instance.new("UIPadding", listFrame)
    listPad.PaddingTop = UDim.new(0, 6)
    listPad.PaddingBottom = UDim.new(0, 6)
    listPad.PaddingLeft = UDim.new(0, 6)
    listPad.PaddingRight = UDim.new(0, 6)

    local listLayout = Instance.new("UIListLayout", listFrame)
    listLayout.Padding = UDim.new(0, 6)
    listLayout.SortOrder = Enum.SortOrder.LayoutOrder

    local renderList
    local syncCustomPanelToTab

    local function updateTabStyles()
        for cat, btn in pairs(tabButtons) do
            local isSel = (cat == activeTab)
            btn.BackgroundColor3 = isSel and Color3.fromRGB(64, 108, 198) or Color3.fromRGB(36, 40, 52)
            btn.TextColor3 = isSel and Color3.new(1, 1, 1) or Color3.fromRGB(185, 192, 208)
        end
    end

    local tabFrac = 1 / #WEAPON_ORDER
    for idx, cat in ipairs(WEAPON_ORDER) do
        local btn = Instance.new("TextButton", tabsBar)
        btn.Size = UDim2.new(tabFrac, -4, 1, 0)
        btn.Position = UDim2.new((idx - 1) * tabFrac, idx == 1 and 0 or 2, 0, 0)
        btn.BorderSizePixel = 0
        btn.Font = Enum.Font.GothamBold
        btn.TextSize = 13
        btn.Text = WEAPON_LABELS[cat]
        Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 7)
        tabButtons[cat] = btn

        trackConn(btn.MouseButton1Click:Connect(function()
            activeTab = cat
            updateTabStyles()
            renderList()
            if syncCustomPanelToTab then
                syncCustomPanelToTab()
            end
        end))
    end

    local function makeListRow(order, labelText, themeOrNil, isSelected)
        local isSavedRow = themeOrNil and themeOrNil.isSavedCustom == true
        local row = Instance.new("TextButton", listFrame)
        row.Size = UDim2.new(1, 0, 0, 38)
        row.BackgroundColor3 = isSelected and Color3.fromRGB(40, 58, 88) or Color3.fromRGB(27, 30, 39)
        row.BorderSizePixel = 0
        row.Text = ""
        row.LayoutOrder = order
        Instance.new("UICorner", row).CornerRadius = UDim.new(0, 7)

        if isSelected then
            local s = Instance.new("UIStroke", row)
            s.Color = themeOrNil and themeOrNil.primary or Color3.fromRGB(120, 150, 210)
            s.Thickness = 1.4
        end

        local textLeft = 12
        if themeOrNil then
            local adj = weaponAdjust[activeTab]
            local colors = {
                adjustColorTone(themeOrNil.primary, adj.brightness, adj.contrast),
                adjustColorTone(themeOrNil.secondary, adj.brightness, adj.contrast),
                adjustColorTone(themeOrNil.accent, adj.brightness, adj.contrast)
            }
            for i = 1, 3 do
                local dot = Instance.new("Frame", row)
                dot.Size = UDim2.fromOffset(14, 24)
                dot.Position = UDim2.fromOffset(8 + (i - 1) * 16, 7)
                dot.BackgroundColor3 = colors[i]
                dot.BorderSizePixel = 0
                Instance.new("UICorner", dot).CornerRadius = UDim.new(0, 4)
            end
            textLeft = 62
        end

        local rightReserve = isSavedRow and 132 or 86
        local lbl = Instance.new("TextLabel", row)
        lbl.Size = UDim2.new(1, -(textLeft + rightReserve), 1, 0)
        lbl.Position = UDim2.fromOffset(textLeft, 0)
        lbl.BackgroundTransparency = 1
        lbl.Font = Enum.Font.GothamMedium
        lbl.TextSize = 14
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.TextTruncate = Enum.TextTruncate.AtEnd
        lbl.TextColor3 = Color3.fromRGB(235, 240, 250)
        lbl.Text = labelText

        local badge = Instance.new("TextLabel", row)
        badge.Size = UDim2.fromOffset(80, 24)
        badge.Position = UDim2.new(1, isSavedRow and -126 or -86, 0.5, -12)
        badge.BackgroundTransparency = 1
        badge.Font = Enum.Font.GothamBold
        badge.TextSize = 12
        badge.TextXAlignment = Enum.TextXAlignment.Right
        badge.TextColor3 = isSelected and Color3.fromRGB(110, 235, 150) or Color3.fromRGB(145, 155, 175)
        badge.Text = isSelected and "ĐANG DÙNG" or "Chọn"

        if isSavedRow then
            local delBtn = Instance.new("TextButton", row)
            delBtn.Size = UDim2.fromOffset(36, 24)
            delBtn.Position = UDim2.new(1, -42, 0.5, -12)
            delBtn.BackgroundColor3 = Color3.fromRGB(145, 48, 56)
            delBtn.BorderSizePixel = 0
            delBtn.Font = Enum.Font.GothamBold
            delBtn.TextSize = 11
            delBtn.TextColor3 = Color3.new(1, 1, 1)
            delBtn.Text = "Xóa"
            Instance.new("UICorner", delBtn).CornerRadius = UDim.new(0, 5)
            delBtn.MouseButton1Click:Connect(function()
                paletteStore.remove(themeOrNil.id)
                if lastCastCompiled and lastCastCompiled.theme and lastCastCompiled.theme.id == themeOrNil.id then
                    lastCastCompiled = nil
                    activeUntil = 0
                end
                syncNativeFruitVFXColors()
                syncAllInventoryIcons()
                renderList()
            end)
        end

        row.MouseButton1Click:Connect(function()
            selectedSkins[activeTab] = themeOrNil
            if isSavedRow then
                local slots = { themeOrNil.primary, themeOrNil.secondary, themeOrNil.accent }
                for idx = 1, 3 do
                    local h, s, v = slots[idx]:ToHSV()
                    customHSV[activeTab][idx] = { h = h, s = s, v = v }
                end
                if syncCustomPanelToTab then
                    syncCustomPanelToTab()
                end
            end
            syncNativeFruitVFXColors()
            syncAllInventoryIcons()
            local comp = getCompiledSkin(themeOrNil, activeTab)
            if activeTab == "Fruit" and comp then
                syncPortalArenaIfPresent(comp)
            end
            if lastCastCategory == activeTab then
                lastCastCompiled = comp
                if not comp then
                    activeUntil = 0
                end
            end
            local eqTool, eqCat = getEquippedWeaponAndCategory()
            if eqCat == activeTab and eqTool and comp then
                recolorToolVfx(eqTool, comp)
            end
            renderList()
        end)
    end

    renderList = function()
        for _, child in ipairs(listFrame:GetChildren()) do
            if child:IsA("TextButton") then
                child:Destroy()
            end
        end

        local curTheme = selectedSkins[activeTab]
        makeListRow(1, "Mặc định (Tắt mod màu " .. WEAPON_LABELS[activeTab] .. ")", nil, curTheme == nil)

        local nextOrder = 2
        if curTheme and curTheme.isCustom then
            makeListRow(nextOrder, curTheme.name, curTheme, true)
            nextOrder = nextOrder + 1
        end

        for _, savedTheme in ipairs(savedCustomPalettes) do
            makeListRow(nextOrder, savedTheme.name, savedTheme, curTheme and curTheme.id == savedTheme.id)
            nextOrder = nextOrder + 1
        end

        local list = PALETTES[activeTab]
        for idx, theme in ipairs(list) do
            makeListRow(nextOrder + idx - 1, theme.name, theme, curTheme == theme)
        end
    end

    -- ========================================================================
    -- BẢNG PICK COLOR 3 MÀU KẾT HỢP + ĐỘ SÁNG TỐI / ĐỘ TƯƠNG PHẢN
    -- ========================================================================
    local customPanel = Instance.new("Frame", body)
    customPanel.Size = UDim2.new(1, 0, 0, 332)
    customPanel.Position = UDim2.fromOffset(0, 206)
    customPanel.BackgroundColor3 = Color3.fromRGB(25, 28, 37)
    customPanel.BorderSizePixel = 0
    Instance.new("UICorner", customPanel).CornerRadius = UDim.new(0, 7)

    do
        local activeSlot = 1
        local eyedropArmed = false

        local customTitle = Instance.new("TextLabel", customPanel)
        customTitle.Size = UDim2.fromOffset(175, 20)
        customTitle.Position = UDim2.fromOffset(8, 6)
        customTitle.BackgroundTransparency = 1
        customTitle.Font = Enum.Font.GothamBold
        customTitle.TextSize = 14
        customTitle.TextXAlignment = Enum.TextXAlignment.Left
        customTitle.TextColor3 = Color3.fromRGB(220, 226, 240)
        customTitle.Text = "Pick 3 Màu Kết Hợp:"

        local rgbReadout = Instance.new("TextLabel", customPanel)
        rgbReadout.Size = UDim2.new(1, -190, 0, 20)
        rgbReadout.Position = UDim2.fromOffset(182, 6)
        rgbReadout.BackgroundTransparency = 1
        rgbReadout.Font = Enum.Font.GothamMedium
        rgbReadout.TextSize = 12
        rgbReadout.TextXAlignment = Enum.TextXAlignment.Right
        rgbReadout.TextColor3 = Color3.fromRGB(165, 185, 220)

        local slotButtons = {}
        local slotSwatches = {}
        local slotStrokes = {}

        local eyedropBtn = Instance.new("TextButton", customPanel)
        eyedropBtn.Size = UDim2.fromOffset(68, 32)
        eyedropBtn.Position = UDim2.new(1, -76, 0, 30)
        eyedropBtn.BackgroundColor3 = Color3.fromRGB(48, 54, 70)
        eyedropBtn.BorderSizePixel = 0
        eyedropBtn.Font = Enum.Font.GothamBold
        eyedropBtn.TextSize = 13
        eyedropBtn.TextColor3 = Color3.new(1, 1, 1)
        eyedropBtn.Text = "Hút 3D"
        Instance.new("UICorner", eyedropBtn).CornerRadius = UDim.new(0, 6)

        local slotsRow = Instance.new("Frame", customPanel)
        slotsRow.Size = UDim2.new(1, -90, 0, 32)
        slotsRow.Position = UDim2.fromOffset(8, 30)
        slotsRow.BackgroundTransparency = 1

        for idx = 1, 3 do
            local sb = Instance.new("TextButton", slotsRow)
            sb.Size = UDim2.new(1 / 3, -3, 1, 0)
            sb.Position = UDim2.new((idx - 1) / 3, idx == 1 and 0 or 2, 0, 0)
            sb.BackgroundColor3 = Color3.fromRGB(36, 40, 52)
            sb.BorderSizePixel = 0
            sb.AutoButtonColor = false
            sb.Text = ""
            Instance.new("UICorner", sb).CornerRadius = UDim.new(0, 6)

            local st = Instance.new("UIStroke", sb)
            st.Color = Color3.fromRGB(120, 185, 255)
            st.Thickness = 1.6
            st.Enabled = (idx == 1)

            local sw = Instance.new("Frame", sb)
            sw.Size = UDim2.fromOffset(16, 22)
            sw.Position = UDim2.fromOffset(6, 5)
            sw.BorderSizePixel = 0
            Instance.new("UICorner", sw).CornerRadius = UDim.new(0, 4)

            local lb = Instance.new("TextLabel", sb)
            lb.Size = UDim2.new(1, -28, 1, 0)
            lb.Position = UDim2.fromOffset(26, 0)
            lb.BackgroundTransparency = 1
            lb.Font = Enum.Font.GothamBold
            lb.TextSize = 13
            lb.TextXAlignment = Enum.TextXAlignment.Left
            lb.TextColor3 = Color3.fromRGB(235, 240, 250)
            lb.Text = "Màu " .. idx

            slotButtons[idx] = sb
            slotSwatches[idx] = sw
            slotStrokes[idx] = st
        end

        -- 2D Saturation-Value Color Square
        local svBox = Instance.new("TextButton", customPanel)
        svBox.Size = UDim2.new(1, -96, 0, 100)
        svBox.Position = UDim2.fromOffset(8, 68)
        svBox.BorderSizePixel = 0
        svBox.AutoButtonColor = false
        svBox.Text = ""
        svBox.Active = true
        Instance.new("UICorner", svBox).CornerRadius = UDim.new(0, 6)

        local satLayer = Instance.new("Frame", svBox)
        satLayer.Size = UDim2.fromScale(1, 1)
        satLayer.BackgroundColor3 = Color3.new(1, 1, 1)
        satLayer.BorderSizePixel = 0
        satLayer.ZIndex = 1
        Instance.new("UICorner", satLayer).CornerRadius = UDim.new(0, 5)
        local satGrad = Instance.new("UIGradient", satLayer)
        satGrad.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0),
            NumberSequenceKeypoint.new(1, 1)
        })

        local valLayer = Instance.new("Frame", svBox)
        valLayer.Size = UDim2.fromScale(1, 1)
        valLayer.BackgroundColor3 = Color3.new(0, 0, 0)
        valLayer.BorderSizePixel = 0
        valLayer.ZIndex = 2
        Instance.new("UICorner", valLayer).CornerRadius = UDim.new(0, 5)
        local valGrad = Instance.new("UIGradient", valLayer)
        valGrad.Rotation = 90
        valGrad.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1),
            NumberSequenceKeypoint.new(1, 0)
        })

        local svCursor = Instance.new("Frame", svBox)
        svCursor.Size = UDim2.fromOffset(12, 12)
        svCursor.AnchorPoint = Vector2.new(0.5, 0.5)
        svCursor.BackgroundTransparency = 1
        svCursor.ZIndex = 3
        Instance.new("UICorner", svCursor).CornerRadius = UDim.new(1, 0)
        local svRing = Instance.new("UIStroke", svCursor)
        svRing.Color = Color3.new(1, 1, 1)
        svRing.Thickness = 2
        local svDot = Instance.new("Frame", svCursor)
        svDot.Size = UDim2.fromOffset(4, 4)
        svDot.AnchorPoint = Vector2.new(0.5, 0.5)
        svDot.Position = UDim2.fromScale(0.5, 0.5)
        svDot.BackgroundColor3 = Color3.new(0, 0, 0)
        svDot.BorderSizePixel = 0
        svDot.ZIndex = 4
        Instance.new("UICorner", svDot).CornerRadius = UDim.new(1, 0)

        -- Vertical Rainbow Hue Bar
        local hueBar = Instance.new("TextButton", customPanel)
        hueBar.Size = UDim2.fromOffset(26, 100)
        hueBar.Position = UDim2.new(1, -80, 0, 68)
        hueBar.BackgroundColor3 = Color3.new(1, 1, 1)
        hueBar.BorderSizePixel = 0
        hueBar.AutoButtonColor = false
        hueBar.Text = ""
        hueBar.Active = true
        Instance.new("UICorner", hueBar).CornerRadius = UDim.new(0, 6)

        local hueGrad = Instance.new("UIGradient", hueBar)
        hueGrad.Rotation = 90
        hueGrad.Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 0, 0)),
            ColorSequenceKeypoint.new(1 / 6, Color3.fromRGB(255, 255, 0)),
            ColorSequenceKeypoint.new(2 / 6, Color3.fromRGB(0, 255, 0)),
            ColorSequenceKeypoint.new(3 / 6, Color3.fromRGB(0, 255, 255)),
            ColorSequenceKeypoint.new(4 / 6, Color3.fromRGB(0, 0, 255)),
            ColorSequenceKeypoint.new(5 / 6, Color3.fromRGB(255, 0, 255)),
            ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 0, 0))
        })

        local hueCursor = Instance.new("Frame", hueBar)
        hueCursor.Size = UDim2.new(1, 4, 0, 6)
        hueCursor.AnchorPoint = Vector2.new(0.5, 0.5)
        hueCursor.Position = UDim2.fromScale(0.5, 0)
        hueCursor.BackgroundColor3 = Color3.new(1, 1, 1)
        hueCursor.BorderSizePixel = 0
        hueCursor.ZIndex = 3
        Instance.new("UICorner", hueCursor).CornerRadius = UDim.new(0, 2)
        local hueStroke = Instance.new("UIStroke", hueCursor)
        hueStroke.Color = Color3.new(0, 0, 0)
        hueStroke.Thickness = 1

        -- Preview Gradient Ket Hop Ca 3 Mau
        local mixPreview = Instance.new("Frame", customPanel)
        mixPreview.Size = UDim2.fromOffset(40, 100)
        mixPreview.Position = UDim2.new(1, -48, 0, 68)
        mixPreview.BackgroundColor3 = Color3.new(1, 1, 1)
        mixPreview.BorderSizePixel = 0
        Instance.new("UICorner", mixPreview).CornerRadius = UDim.new(0, 6)
        Instance.new("UIStroke", mixPreview).Color = Color3.fromRGB(80, 88, 110)

        local mixGrad = Instance.new("UIGradient", mixPreview)
        mixGrad.Rotation = 90

        local function makeToneSlider(yPos, cLeft, cMid, cRight)
            local lblBtn = Instance.new("TextButton", customPanel)
            lblBtn.Size = UDim2.new(1, -16, 0, 18)
            lblBtn.Position = UDim2.fromOffset(8, yPos)
            lblBtn.BackgroundTransparency = 1
            lblBtn.Font = Enum.Font.GothamMedium
            lblBtn.TextSize = 13
            lblBtn.TextXAlignment = Enum.TextXAlignment.Left
            lblBtn.TextColor3 = Color3.fromRGB(210, 220, 240)
            lblBtn.Text = ""

            local bar = Instance.new("TextButton", customPanel)
            bar.Size = UDim2.new(1, -16, 0, 12)
            bar.Position = UDim2.fromOffset(8, yPos + 19)
            bar.BackgroundColor3 = Color3.new(1, 1, 1)
            bar.BorderSizePixel = 0
            bar.AutoButtonColor = false
            bar.Text = ""
            bar.Active = true
            Instance.new("UICorner", bar).CornerRadius = UDim.new(1, 0)

            local bgGrad = Instance.new("UIGradient", bar)
            bgGrad.Color = ColorSequence.new({
                ColorSequenceKeypoint.new(0, cLeft),
                ColorSequenceKeypoint.new(0.5, cMid),
                ColorSequenceKeypoint.new(1, cRight)
            })

            local knob = Instance.new("Frame", bar)
            knob.Size = UDim2.fromOffset(16, 16)
            knob.AnchorPoint = Vector2.new(0.5, 0.5)
            knob.Position = UDim2.fromScale(0.5, 0.5)
            knob.BackgroundColor3 = Color3.fromRGB(245, 248, 255)
            knob.BorderSizePixel = 0
            Instance.new("UICorner", knob).CornerRadius = UDim.new(1, 0)
            local kStroke = Instance.new("UIStroke", knob)
            kStroke.Color = Color3.fromRGB(25, 30, 42)
            kStroke.Thickness = 1.6

            return lblBtn, bar, knob
        end

        local brightLbl, brightBar, brightKnob = makeToneSlider(173, Color3.fromRGB(16, 18, 24), Color3.fromRGB(128, 134, 148), Color3.fromRGB(255, 255, 255))
        local contrastLbl, contrastBar, contrastKnob = makeToneSlider(211, Color3.fromRGB(115, 120, 130), Color3.fromRGB(128, 150, 195), Color3.fromRGB(60, 195, 255))

        local customNameBox = Instance.new("TextBox", customPanel)
        customNameBox.Size = UDim2.new(1, -16, 0, 32)
        customNameBox.Position = UDim2.fromOffset(8, 250)
        customNameBox.BackgroundColor3 = Color3.fromRGB(22, 25, 34)
        customNameBox.BorderSizePixel = 0
        customNameBox.Font = Enum.Font.GothamMedium
        customNameBox.TextSize = 13
        customNameBox.TextXAlignment = Enum.TextXAlignment.Left
        customNameBox.TextColor3 = Color3.fromRGB(238, 242, 252)
        customNameBox.PlaceholderColor3 = Color3.fromRGB(130, 140, 162)
        customNameBox.PlaceholderText = "Đặt tên màu tùy chỉnh..."
        customNameBox.Text = ""
        customNameBox.ClearTextOnFocus = false
        Instance.new("UICorner", customNameBox).CornerRadius = UDim.new(0, 6)
        local nameStroke = Instance.new("UIStroke", customNameBox)
        nameStroke.Color = Color3.fromRGB(56, 64, 84)
        nameStroke.Thickness = 1
        local namePad = Instance.new("UIPadding", customNameBox)
        namePad.PaddingLeft = UDim.new(0, 10)
        namePad.PaddingRight = UDim.new(0, 10)

        local applyCustomBtn = Instance.new("TextButton", customPanel)
        applyCustomBtn.Size = UDim2.new(0.62, -12, 0, 34)
        applyCustomBtn.Position = UDim2.fromOffset(8, 290)
        applyCustomBtn.BackgroundColor3 = Color3.fromRGB(54, 118, 186)
        applyCustomBtn.BorderSizePixel = 0
        applyCustomBtn.Font = Enum.Font.GothamBold
        applyCustomBtn.TextSize = 13
        applyCustomBtn.TextColor3 = Color3.new(1, 1, 1)
        Instance.new("UICorner", applyCustomBtn).CornerRadius = UDim.new(0, 6)

        local saveCustomBtn = Instance.new("TextButton", customPanel)
        saveCustomBtn.Size = UDim2.new(0.38, -10, 0, 34)
        saveCustomBtn.Position = UDim2.new(0.62, 2, 0, 290)
        saveCustomBtn.BackgroundColor3 = Color3.fromRGB(48, 148, 96)
        saveCustomBtn.BorderSizePixel = 0
        saveCustomBtn.Font = Enum.Font.GothamBold
        saveCustomBtn.TextSize = 13
        saveCustomBtn.TextColor3 = Color3.new(1, 1, 1)
        saveCustomBtn.Text = "Lưu màu"
        Instance.new("UICorner", saveCustomBtn).CornerRadius = UDim.new(0, 6)

        local function refreshCustomPreview()
            local c1 = getSlotColor(activeTab, 1)
            local c2 = getSlotColor(activeTab, 2)
            local c3 = getSlotColor(activeTab, 3)
            local cols = { c1, c2, c3 }
            for i = 1, 3 do
                slotSwatches[i].BackgroundColor3 = cols[i]
                slotStrokes[i].Enabled = (i == activeSlot)
                slotButtons[i].BackgroundColor3 = (i == activeSlot) and Color3.fromRGB(48, 56, 76) or Color3.fromRGB(34, 38, 50)
            end

            local adj = weaponAdjust[activeTab]
            local m1 = adjustColorTone(c1, adj.brightness, adj.contrast)
            local m2 = adjustColorTone(c2, math.clamp(adj.brightness - (adj.contrast - 1) * 0.12, -0.85, 0.85), adj.contrast)
            local m3 = adjustColorTone(c3, math.clamp(adj.brightness + (adj.contrast - 1) * 0.12, -0.85, 0.85), adj.contrast)

            local hsv = customHSV[activeTab][activeSlot]
            svBox.BackgroundColor3 = Color3.fromHSV(hsv.h, 1, 1)
            svCursor.Position = UDim2.fromScale(hsv.s, 1 - hsv.v)
            hueCursor.Position = UDim2.fromScale(0.5, hsv.h)
            mixGrad.Color = ColorSequence.new({
                ColorSequenceKeypoint.new(0, m1),
                ColorSequenceKeypoint.new(0.5, m2),
                ColorSequenceKeypoint.new(1, m3)
            })
            brightLbl.Text = string.format("Độ sáng tối: %+d%%  (Chạm để về 0%%)", math.floor(adj.brightness * 100 + 0.5))
            brightKnob.Position = UDim2.fromScale(math.clamp((adj.brightness + 0.75) / 1.5, 0, 1), 0.5)
            contrastLbl.Text = string.format("Độ tương phản: %d%%  (Chạm để 100%%)", math.floor(adj.contrast * 100 + 0.5))
            contrastKnob.Position = UDim2.fromScale(math.clamp((adj.contrast - 0.40) / 1.80, 0, 1), 0.5)
            rgbReadout.Text = "Màu " .. activeSlot .. ": (" .. colorTo255String(cols[activeSlot]) .. ")"
            applyCustomBtn.Text = "Áp dụng (" .. WEAPON_LABELS[activeTab] .. ")"
        end

        local function applyToneChangesForTab(skipListRender)
            refreshCustomPreview()
            syncNativeFruitVFXColors()
            syncAllInventoryIcons()
            local comp = getCompiledSkin(selectedSkins[activeTab], activeTab)
            if activeTab == "Fruit" and comp then
                syncPortalArenaIfPresent(comp)
            end
            if lastCastCategory == activeTab then
                lastCastCompiled = comp
                if not comp then
                    activeUntil = 0
                end
            end
            local eqTool, eqCat = getEquippedWeaponAndCategory()
            if eqCat == activeTab and eqTool and comp then
                recolorToolVfx(eqTool, comp)
            end
            if not skipListRender then
                renderList()
            end
        end

        local function applyCustomForCurrentTab(skipListRender)
            local customTheme = buildCustomTheme(activeTab)
            selectedSkins[activeTab] = customTheme
            applyToneChangesForTab(skipListRender)
        end

        for idx = 1, 3 do
            trackConn(slotButtons[idx].MouseButton1Click:Connect(function()
                activeSlot = idx
                refreshCustomPreview()
            end))
        end

        local function setEyedropState(state)
            eyedropArmed = state
            eyedropBtn.Text = state and "Chạm 3D..." or "Hút 3D"
            eyedropBtn.BackgroundColor3 = state and Color3.fromRGB(195, 130, 35) or Color3.fromRGB(48, 54, 70)
        end
        cancelEyedrop = function()
            if eyedropArmed then
                setEyedropState(false)
            end
        end

        trackConn(eyedropBtn.MouseButton1Click:Connect(function()
            setEyedropState(not eyedropArmed)
        end))

        eyedropHandler = function(screenPos)
            if not eyedropArmed then
                return false
            end
            setEyedropState(false)
            local cam = workspace.CurrentCamera
            if not cam then
                return false
            end
            local ray = cam:ViewportPointToRay(screenPos.X, screenPos.Y)
            local params = RaycastParams.new()
            params.FilterType = Enum.RaycastFilterType.Exclude
            local res = workspace:Raycast(ray.Origin, ray.Direction * 1500, params)
            if res and res.Instance then
                local pickedColor = nil
                if res.Instance:IsA("Terrain") then
                    local ok, tc = pcall(function()
                        return workspace.Terrain:GetMaterialColor(res.Material)
                    end)
                    if ok and typeof(tc) == "Color3" then
                        pickedColor = tc
                    end
                elseif res.Instance:IsA("BasePart") then
                    pickedColor = res.Instance.Color
                end
                if pickedColor then
                    local h, s, v = pickedColor:ToHSV()
                    customHSV[activeTab][activeSlot] = { h = h, s = s, v = v }
                    refreshCustomPreview()
                    applyCustomForCurrentTab(false)
                end
            end
            return true
        end

        local dragMode = nil
        local function updateFromPointer(pos)
            if dragMode == "sv" then
                local absPos = svBox.AbsolutePosition
                local absSize = svBox.AbsoluteSize
                local sx = math.clamp((pos.X - absPos.X) / math.max(1, absSize.X), 0, 1)
                local vy = math.clamp(1 - (pos.Y - absPos.Y) / math.max(1, absSize.Y), 0, 1)
                customHSV[activeTab][activeSlot].s = sx
                customHSV[activeTab][activeSlot].v = vy
            elseif dragMode == "hue" then
                local absPos = hueBar.AbsolutePosition
                local absSize = hueBar.AbsoluteSize
                local hy = math.clamp((pos.Y - absPos.Y) / math.max(1, absSize.Y), 0, 1)
                customHSV[activeTab][activeSlot].h = hy
            elseif dragMode == "bright" then
                local rx = math.clamp((pos.X - brightBar.AbsolutePosition.X) / math.max(1, brightBar.AbsoluteSize.X), 0, 1)
                weaponAdjust[activeTab].brightness = -0.75 + rx * 1.50
                applyToneChangesForTab(true)
                return
            elseif dragMode == "contrast" then
                local rx = math.clamp((pos.X - contrastBar.AbsolutePosition.X) / math.max(1, contrastBar.AbsoluteSize.X), 0, 1)
                weaponAdjust[activeTab].contrast = 0.40 + rx * 1.80
                applyToneChangesForTab(true)
                return
            else
                return
            end
            refreshCustomPreview()
            local cur = selectedSkins[activeTab]
            if cur and cur.isCustom then
                applyCustomForCurrentTab(true)
            end
        end

        trackConn(svBox.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragMode = "sv"
                updateFromPointer(input.Position)
            end
        end))
        trackConn(hueBar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragMode = "hue"
                updateFromPointer(input.Position)
            end
        end))
        trackConn(brightBar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragMode = "bright"
                updateFromPointer(input.Position)
            end
        end))
        trackConn(contrastBar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragMode = "contrast"
                updateFromPointer(input.Position)
            end
        end))
        trackConn(brightLbl.MouseButton1Click:Connect(function()
            weaponAdjust[activeTab].brightness = 0
            applyToneChangesForTab(false)
        end))
        trackConn(contrastLbl.MouseButton1Click:Connect(function()
            weaponAdjust[activeTab].contrast = 1
            applyToneChangesForTab(false)
        end))
        trackConn(UserInputService.InputChanged:Connect(function(input)
            if dragMode and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                updateFromPointer(input.Position)
            end
        end))
        trackConn(UserInputService.InputEnded:Connect(function(input)
            if dragMode and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
                local endedMode = dragMode
                dragMode = nil
                local cur = selectedSkins[activeTab]
                if endedMode == "bright" or endedMode == "contrast" or (cur and cur.isCustom) then
                    renderList()
                end
            end
        end))

        syncCustomPanelToTab = refreshCustomPreview

        local saveFeedbackSeq = 0
        trackConn(applyCustomBtn.MouseButton1Click:Connect(function()
            applyCustomForCurrentTab(false)
        end))
        trackConn(saveCustomBtn.MouseButton1Click:Connect(function()
            local c1 = getSlotColor(activeTab, 1)
            local c2 = getSlotColor(activeTab, 2)
            local c3 = getSlotColor(activeTab, 3)
            local savedTheme, wasUpdated = paletteStore.save(customNameBox.Text, c1, c2, c3)
            selectedSkins[activeTab] = savedTheme
            applyToneChangesForTab(false)
            customNameBox.Text = ""
            saveFeedbackSeq = saveFeedbackSeq + 1
            local mySeq = saveFeedbackSeq
            saveCustomBtn.Text = wasUpdated and "Đã cập nhật!" or "Đã lưu!"
            saveCustomBtn.BackgroundColor3 = Color3.fromRGB(38, 170, 128)
            task.delay(1.4, function()
                if running and saveFeedbackSeq == mySeq and saveCustomBtn and saveCustomBtn.Parent then
                    saveCustomBtn.Text = "Lưu màu"
                    saveCustomBtn.BackgroundColor3 = Color3.fromRGB(48, 148, 96)
                end
            end)
        end))
        refreshCustomPreview()
    end

    -- ========================================================================
    -- BẢNG ĐIỀU KHIỂN THỜI GIAN DAY / NIGHT & LUÔN SÁNG (TẦNG LIGHTING)
    -- ========================================================================
    local lightingPanel = Instance.new("Frame", body)
    lightingPanel.Size = UDim2.new(1, 0, 0, 86)
    lightingPanel.Position = UDim2.fromOffset(0, 544)
    lightingPanel.BackgroundColor3 = Color3.fromRGB(25, 28, 37)
    lightingPanel.BorderSizePixel = 0
    Instance.new("UICorner", lightingPanel).CornerRadius = UDim.new(0, 7)

    do
        local lightTitle = Instance.new("TextLabel", lightingPanel)
        lightTitle.Size = UDim2.fromOffset(185, 20)
        lightTitle.Position = UDim2.fromOffset(8, 4)
        lightTitle.BackgroundTransparency = 1
        lightTitle.Font = Enum.Font.GothamBold
        lightTitle.TextSize = 13
        lightTitle.TextXAlignment = Enum.TextXAlignment.Left
        lightTitle.TextColor3 = Color3.fromRGB(225, 232, 245)
        lightTitle.Text = "Ánh sáng & Ngày/Đêm:"

        local lightStatus = Instance.new("TextLabel", lightingPanel)
        lightStatus.Size = UDim2.new(1, -200, 0, 20)
        lightStatus.Position = UDim2.fromOffset(192, 4)
        lightStatus.BackgroundTransparency = 1
        lightStatus.Font = Enum.Font.GothamBold
        lightStatus.TextSize = 12
        lightStatus.TextXAlignment = Enum.TextXAlignment.Right
        lightStatus.TextColor3 = Color3.fromRGB(165, 205, 255)

        local lRow = Instance.new("Frame", lightingPanel)
        lRow.Size = UDim2.new(1, -16, 0, 32)
        lRow.Position = UDim2.fromOffset(8, 28)
        lRow.BackgroundTransparency = 1

        local function makeLightBtn(idx, labelText)
            local b = Instance.new("TextButton", lRow)
            b.Size = UDim2.new(0.25, -4, 1, 0)
            b.Position = UDim2.new((idx - 1) * 0.25, idx == 1 and 0 or 3, 0, 0)
            b.BorderSizePixel = 0
            b.Font = Enum.Font.GothamBold
            b.TextSize = 12
            b.TextColor3 = Color3.new(1, 1, 1)
            b.Text = labelText
            Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
            return b
        end

        local autoBtn = makeLightBtn(1, "Mặc định")
        local dayBtn = makeLightBtn(2, "Ban Ngày")
        local nightBtn = makeLightBtn(3, "Ban Đêm")
        local brightModeBtn = makeLightBtn(4, "Luôn Sáng")

        local timeBar = Instance.new("TextButton", lightingPanel)
        timeBar.Size = UDim2.new(1, -16, 0, 12)
        timeBar.Position = UDim2.fromOffset(8, 67)
        timeBar.BackgroundColor3 = Color3.new(1, 1, 1)
        timeBar.BorderSizePixel = 0
        timeBar.AutoButtonColor = false
        timeBar.Text = ""
        timeBar.Active = true
        Instance.new("UICorner", timeBar).CornerRadius = UDim.new(1, 0)

        local timeGrad = Instance.new("UIGradient", timeBar)
        timeGrad.Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, Color3.fromRGB(14, 18, 42)),
            ColorSequenceKeypoint.new(0.25, Color3.fromRGB(255, 165, 90)),
            ColorSequenceKeypoint.new(0.5, Color3.fromRGB(110, 210, 255)),
            ColorSequenceKeypoint.new(0.75, Color3.fromRGB(245, 118, 72)),
            ColorSequenceKeypoint.new(1, Color3.fromRGB(14, 18, 42))
        })

        local timeKnob = Instance.new("Frame", timeBar)
        timeKnob.Size = UDim2.fromOffset(16, 16)
        timeKnob.AnchorPoint = Vector2.new(0.5, 0.5)
        timeKnob.Position = UDim2.fromScale(0.5, 0.5)
        timeKnob.BackgroundColor3 = Color3.fromRGB(250, 252, 255)
        timeKnob.BorderSizePixel = 0
        Instance.new("UICorner", timeKnob).CornerRadius = UDim.new(1, 0)
        local tStroke = Instance.new("UIStroke", timeKnob)
        tStroke.Color = Color3.fromRGB(25, 30, 42)
        tStroke.Thickness = 1.6

        local function formatClock(hr)
            local h = math.floor(hr) % 24
            local m = math.floor((hr - math.floor(hr)) * 60 + 0.5)
            if m >= 60 then
                m = 0
                h = (h + 1) % 24
            end
            return string.format("%02d:%02d", h, m)
        end

        local function refreshLightingUI()
            autoBtn.BackgroundColor3 = (lightingMode == "auto") and Color3.fromRGB(64, 108, 198) or Color3.fromRGB(40, 44, 58)
            dayBtn.BackgroundColor3 = (lightingMode == "day") and Color3.fromRGB(215, 148, 36) or Color3.fromRGB(40, 44, 58)
            nightBtn.BackgroundColor3 = (lightingMode == "night") and Color3.fromRGB(92, 66, 168) or Color3.fromRGB(40, 44, 58)
            brightModeBtn.BackgroundColor3 = alwaysBrightLighting and Color3.fromRGB(46, 162, 104) or Color3.fromRGB(48, 52, 66)
            brightModeBtn.Text = alwaysBrightLighting and "Sáng: BẬT" or "Luôn Sáng"

            local dispHour = (lightingMode == "auto" and not alwaysBrightLighting) and Lighting.ClockTime
                or (lightingMode == "auto" and alwaysBrightLighting and 14 or lightingClockTime)
            timeKnob.Position = UDim2.fromScale(math.clamp(dispHour / 24, 0, 1), 0.5)

            local modeTxt = (lightingMode == "auto") and "Mặc định" or ("Giờ: " .. formatClock(dispHour))
            if alwaysBrightLighting then
                modeTxt = modeTxt .. " · Luôn Sáng"
            end
            lightStatus.Text = modeTxt
        end

        trackConn(autoBtn.MouseButton1Click:Connect(function()
            lightingMode = "auto"
            alwaysBrightLighting = false
            restoreClientLighting()
            refreshLightingUI()
        end))
        trackConn(dayBtn.MouseButton1Click:Connect(function()
            lightingMode = "day"
            lightingClockTime = 14
            applyClientLighting()
            refreshLightingUI()
        end))
        trackConn(nightBtn.MouseButton1Click:Connect(function()
            lightingMode = "night"
            lightingClockTime = 0
            applyClientLighting()
            refreshLightingUI()
        end))
        trackConn(brightModeBtn.MouseButton1Click:Connect(function()
            alwaysBrightLighting = not alwaysBrightLighting
            if alwaysBrightLighting and lightingMode == "auto" then
                lightingClockTime = 14
            end
            if not alwaysBrightLighting and lightingMode == "auto" then
                restoreClientLighting()
            else
                applyClientLighting()
            end
            refreshLightingUI()
        end))

        local timeDragging = false
        local function updateTimeFromPointer(pos)
            local rx = math.clamp((pos.X - timeBar.AbsolutePosition.X) / math.max(1, timeBar.AbsoluteSize.X), 0, 1)
            lightingMode = "custom"
            lightingClockTime = math.floor(rx * 24 * 4 + 0.5) / 4
            applyClientLighting()
            refreshLightingUI()
        end
        trackConn(timeBar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                timeDragging = true
                updateTimeFromPointer(input.Position)
            end
        end))
        trackConn(UserInputService.InputChanged:Connect(function(input)
            if timeDragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                updateTimeFromPointer(input.Position)
            end
        end))
        trackConn(UserInputService.InputEnded:Connect(function(input)
            if timeDragging and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
                timeDragging = false
            end
        end))
        trackConn(Lighting:GetPropertyChangedSignal("ClockTime"):Connect(function()
            if running and lightingMode == "auto" and not alwaysBrightLighting then
                refreshLightingUI()
            end
        end))
        refreshLightingUI()
    end

    local footer = Instance.new("Frame", body)
    footer.Size = UDim2.new(1, 0, 0, 36)
    footer.Position = UDim2.new(0, 0, 1, -36)
    footer.BackgroundTransparency = 1

    local impactBtn = Instance.new("TextButton", footer)
    impactBtn.Size = UDim2.new(1 / 3, -4, 1, 0)
    impactBtn.Position = UDim2.fromScale(0, 0)
    impactBtn.BackgroundColor3 = Color3.fromRGB(46, 138, 87)
    impactBtn.BorderSizePixel = 0
    impactBtn.Font = Enum.Font.GothamBold
    impactBtn.TextSize = 13
    impactBtn.TextColor3 = Color3.new(1, 1, 1)
    impactBtn.Text = "Hiệu ứng: BẬT"
    Instance.new("UICorner", impactBtn).CornerRadius = UDim.new(0, 7)

    local texBtn = Instance.new("TextButton", footer)
    texBtn.Size = UDim2.new(1 / 3, -4, 1, 0)
    texBtn.Position = UDim2.new(1 / 3, 2, 0, 0)
    texBtn.BackgroundColor3 = stripPartTextures and Color3.fromRGB(64, 102, 185) or Color3.fromRGB(80, 84, 98)
    texBtn.BorderSizePixel = 0
    texBtn.Font = Enum.Font.GothamBold
    texBtn.TextSize = 13
    texBtn.TextColor3 = Color3.new(1, 1, 1)
    texBtn.Text = stripPartTextures and "Xóa Tex: BẬT" or "Xóa Tex: TẮT"
    Instance.new("UICorner", texBtn).CornerRadius = UDim.new(0, 7)

    local iconBtn = Instance.new("TextButton", footer)
    iconBtn.Size = UDim2.new(1 / 3, -4, 1, 0)
    iconBtn.Position = UDim2.new(2 / 3, 4, 0, 0)
    iconBtn.BackgroundColor3 = Color3.fromRGB(142, 74, 194)
    iconBtn.BorderSizePixel = 0
    iconBtn.Font = Enum.Font.GothamBold
    iconBtn.TextSize = 13
    iconBtn.TextColor3 = Color3.new(1, 1, 1)
    iconBtn.Text = "Màu Icon: BẬT"
    Instance.new("UICorner", iconBtn).CornerRadius = UDim.new(0, 7)

    trackConn(impactBtn.MouseButton1Click:Connect(function()
        impactDetailsEnabled = not impactDetailsEnabled
        impactBtn.Text = impactDetailsEnabled and "Hiệu ứng: BẬT" or "Hiệu ứng: TẮT"
        impactBtn.BackgroundColor3 = impactDetailsEnabled and Color3.fromRGB(46, 138, 87) or Color3.fromRGB(110, 60, 60)
    end))

    trackConn(texBtn.MouseButton1Click:Connect(function()
        stripPartTextures = not stripPartTextures
        texBtn.Text = stripPartTextures and "Xóa Tex: BẬT" or "Xóa Tex: TẮT"
        texBtn.BackgroundColor3 = stripPartTextures and Color3.fromRGB(64, 102, 185) or Color3.fromRGB(80, 84, 98)
        syncNativeFruitVFXColors()
    end))

    trackConn(iconBtn.MouseButton1Click:Connect(function()
        iconColorEnabled = not iconColorEnabled
        iconBtn.Text = iconColorEnabled and "Màu Icon: BẬT" or "Màu Icon: TẮT"
        iconBtn.BackgroundColor3 = iconColorEnabled and Color3.fromRGB(142, 74, 194) or Color3.fromRGB(80, 84, 98)
        syncAllInventoryIcons()
    end))

    local minimized = false
    trackConn(minBtn.MouseButton1Click:Connect(function()
        minimized = not minimized
        body.Visible = not minimized
        mainFrame.Size = minimized and UDim2.fromOffset(430, 38) or UDim2.fromOffset(430, 724)
        minBtn.Text = minimized and "+" or "-"
    end))

    local function destroyAll()
        running = false
        pooledWatchUntil = 0
        eyedropHandler = nil
        onUiToggleHidden = nil
        pcall(restoreClientLighting)
        selectedSkins.Sword = nil
        selectedSkins.Gun = nil
        selectedSkins.Fruit = nil
        selectedSkins.Melee = nil
        selectedSkins.Race = nil
        if fxOwner.cleanup then
            pcall(fxOwner.cleanup)
        end
        syncNativeFruitVFXColors()
        pcall(syncAllInventoryIcons)
        if cleanupIconPixelCache then
            pcall(cleanupIconPixelCache)
        end

        if backpackConnAdd then
            backpackConnAdd:Disconnect()
            backpackConnAdd = nil
        end
        if backpackConnRem then
            backpackConnRem:Disconnect()
            backpackConnRem = nil
        end
        if charDescConn then
            charDescConn:Disconnect()
            charDescConn = nil
        end
        if cameraDescConn then
            cameraDescConn:Disconnect()
            cameraDescConn = nil
        end
        if toolActivatedConn then
            toolActivatedConn:Disconnect()
            toolActivatedConn = nil
        end
        for i = 1, #connections do
            pcall(function()
                connections[i]:Disconnect()
            end)
        end
        table.clear(connections)
        for j = 1, #fxAnchors do
            if fxAnchors[j].node and fxAnchors[j].node.Parent then
                pcall(safeDestroyInst, fxAnchors[j].node)
            end
        end
        table.clear(fxAnchors)
        table.clear(sweepInsts)
        table.clear(sweepComps)
        table.clear(sweepExpires)
        table.clear(pendingDestroy)
        table.clear(pooledParts)
        table.clear(pooledPartOwnerCat)
        table.clear(instColorRole)
        if screenGui and screenGui.Parent then
            screenGui:Destroy()
        end
    end

    trackConn(closeBtn.MouseButton1Click:Connect(destroyAll))
    _G.__ModSkinCleanup = destroyAll

    updateTabStyles()
    renderList()
end

syncNativeFruitVFXColors()
queueIconSync()
createUI()
