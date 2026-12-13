--!nocheck
--[[
    Mod Skin Vũ Khí Theo Loại (Client-Side - Blox Fruits | Optimized Zero-Leak)
    - 5 nhóm: Kiếm (Sword), Súng (Gun), Trái (Demon Fruit), Melee, Tộc (Race)
    - Tối ưu thuật toán:
        1) Loại bỏ O(N^2) GetDescendants() trong DescendantAdded (xử lý đơn node O(1)/node)
        2) Memoization O(1) cho nhận diện tên vũ khí/hiệu ứng + kiểm tra cache folder trước khi suy luận
        3) Tách RenderStepped (chỉ chạy khi có fxAnchors) khỏi Heartbeat sweep (8Hz/20Hz) + khử trùng lặp sweepInsts O(1)
        4) Tái sử dụng EditableImage theo rectKey (chống leak VRAM) + LUT 256 thay math.pow trong vòng lặp pixel
        5) Throttle slider kéo màu/sáng tối + dùng queueIconSync() bất đồng bộ
        6) Bỏ FindFirstChild đệ quy trong isMovementNode, giới hạn hook UI mobile trong TouchGui/Main
]]

if type(_G.__ModSkinCleanup) == "function" then
    pcall(_G.__ModSkinCleanup)
    _G.__ModSkinCleanup = nil
end

local Players = game:GetService("Players")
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
-- CẤU HÌNH & DANH SÁCH BẢNG MÀU (GOM NHÓM ĐỂ GIỮ TOP-LEVEL REGISTERS THẤP)
-- ============================================================================
local CFG = {
    ACTIVE_WINDOW_SECONDS = 20,
    SWEEP_HOLD_SECONDS = 4.5,
    MAX_SWEEP_ITEMS = 10000,
    MAX_DISTANCE_FROM_CHAR = 2600,
    CAST_COOLDOWN_SECONDS = 0.08,
    SKILL_FX_COOLDOWN = 0.06,
    MAX_ACTIVE_ENHANCEMENTS = 8,
    DRAG_SYNC_INTERVAL = 0.12
}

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
    { key = "pink",   label = "Hồng (Chủ đạo)",  primary = Color3.fromRGB(255, 88, 178), secondary = Color3.fromRGB(155, 28, 102), accent = Color3.fromRGB(255, 188, 226) }
}

local PALETTES = {}
do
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
    PALETTES.Sword = buildWeaponPresets("sw", "Kiếm")
    PALETTES.Gun = buildWeaponPresets("gn", "Súng")
    PALETTES.Fruit = buildWeaponPresets("fr", "Trái")
    PALETTES.Melee = buildWeaponPresets("ml", "Melee")
    PALETTES.Race = buildWeaponPresets("rc", "Tộc")
end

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
    Boats = true, ChestModels = true, _WorldOrigin = true, Terrain = true, Camera = true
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
-- TRẠNG THÁI MOD SKIN (GOM VÀO TABLE STATE ĐỂ GỌN REGISTER)
-- ============================================================================
local state = {
    running = true,
    stripPartTextures = false,
    impactDetailsEnabled = true,
    iconColorEnabled = true,
    transformColorEnabled = true,
    uiHidden = false,
    activeTab = "Fruit",
    lastCastCategory = nil,
    lastCastCompiled = nil,
    activeUntil = 0,
    lastCastClock = 0,
    lastSkillTriggerClock = 0,
    lastDamagedAt = 0,
    lastMovementClock = 0,
    lastEnhanceClock = 0,
    lastPooledScanClock = 0,
    pooledWatchUntil = 0,
    activeFxCount = 0,
    globalState = nil,
    roleCursor = 0,
    pendingDeferChecks = 0,
    lightingMode = "auto",
    lightingClockTime = Lighting.ClockTime,
    alwaysBrightLighting = false,
    lagGraceSec = 0,
    lagGraceUntil = 0
}

local function getLagGrace(now)
    local t = now or os.clock()
    if t <= state.lagGraceUntil and state.lagGraceSec > 0 then
        return state.lagGraceSec
    end
    return 0
end

local selectedSkins = {
    Sword = nil,
    Gun = nil,
    Fruit = nil,
    Melee = nil,
    Race = nil
}

local weaponAdjust = {
    Sword = { brightness = 0, contrast = 1 },
    Gun = { brightness = 0, contrast = 1 },
    Fruit = { brightness = 0, contrast = 1 },
    Melee = { brightness = 0, contrast = 1 },
    Race = { brightness = 0, contrast = 1 }
}

-- Dữ liệu mod màu RIÊNG THEO TỪNG VŨ KHÍ trong mỗi nhóm (v16)
local weaponCfg = {
    catalog = {
        Melee = {
            "Dragon Talon", "Godhuman", "Sanguine Art", "Electric Claw",
            "Sharkman Karate", "Death Step", "Superhuman", "Dragon Breath",
            "Water Kung Fu", "Electro", "Dark Step", "Advanced Combat", "Combat", "Divine Art"
        },
        Sword = {
            "Shark Anchor", "Cursed Dual Katana", "True Triple Katana", "Dragonheart",
            "Dark Blade", "Triple Dark Blade", "Hallow Scythe", "Fox Lamp", "Gravity Blade",
            "Spikey Trident", "Tushita", "Yama", "Buddy Sword",
            "Canvander", "Dark Dagger", "Midnight Blade", "Rengoku",
            "Saber", "Pole (2nd Form)", "Pole (1st Form)", "Dragon Trident",
            "Koko", "Twin Hooks", "Flail", "Bisento",
            "Soul Cane", "Saishi", "Shizu", "Oroshi",
            "Pipe", "Dual-Headed Blade", "Longsword",
            "Warden's Sword", "Shark Saw", "Trident", "Cutlass",
            "Katana", "Dual Katana", "Triple Katana", "Iron Mace",
            "The Sword Of The Brat"
        },
        Gun = {
            "Skull Guitar", "Dragonstorm", "Kabucha",
            "Venom Bow", "Acidum Rifle", "Bizarre Revolver",
            "Bazooka", "Dual Flintlock", "Cannon", "Flintlock",
            "Magma Blaster", "Musket", "Refined Slingshot", "Slingshot"
        },
        Fruit = {
            "Dragon", "Kitsune", "Yeti", "Gas", "T-Rex", "Dough",
            "Leopard", "Tiger", "Control", "Portal", "Spirit", "Venom",
            "Shadow", "Mammoth", "Buddha", "Rumble", "Lightning", "Blizzard",
            "Phoenix", "Pain", "Gravity", "Sound", "Magma", "Flame",
            "Light", "Ice", "Dark", "Sand", "Quake", "Love",
            "Spider", "Ghost", "Diamond", "Creation", "Eagle", "Rubber",
            "Barrier", "Blade", "Magnet", "Bomb", "Spring", "Smoke", "Spike", "Spin", "Rocket"
        },
        Race = {
            "Draco", "Angel", "Shark", "Cyborg", "Ghoul", "Mink", "Human"
        }
    },
    aliases = {
        -- Shark Anchor (Anchor.Z & Anchor.X)
        anchor = "sharkanchor", anchoreffects = "sharkanchor", anchorstartpoint = "sharkanchor",
        anchorgroundimpact = "sharkanchor", sharkmodel = "sharkanchor", sharkgroundwater = "sharkanchor",
        groundexplosionsplashstart = "sharkanchor", downslamgroundhit = "sharkanchor", shieldbreakimpact = "sharkanchor",
        upperslash = "sharkanchor", upperslashimpact = "sharkanchor", upperslashimpact2 = "sharkanchor",
        downslashimpact = "sharkanchor", downslashimpact2 = "sharkanchor",
        groundimpactspark = "sharkanchor", groundcut = "sharkanchor",
        explosionstartimpact2 = "sharkanchor", -- Swords (full dump mapping including renamed Shizu/Saishi/Oroshi/Flail/Gravity Blade)
        cdk = "curseddualkatana", cdkzrelease = "curseddualkatana",
        ttk = "truetriplekatana",
        yoru = "darkblade", yoru2 = "darkblade", yoruslice = "darkblade",
        darkbladedash = "darkblade", darkbladeheld = "darkblade",
        jitte = "flail", smokeapparition = "flail", smokeleopard = "flail", smoketeleport = "flail",
        gravitycane = "gravityblade",
        scythe = "hallowscythe",
        hookedblades = "twinhooks", hbgrabbed = "twinhooks",
        spikeytrident2 = "spikeytrident", doughtrident = "spikeytrident", doughhurricane = "spikeytrident",
        rengokuv2 = "rengoku", midnightblade2 = "midnightblade",
        shisui = "shizu", shisui2 = "shizu", shisuicharge = "shizu", shisuiz = "shizu", shisuix = "shizu",
        saddi = "saishi", saddi2 = "saishi", saddicharge = "saishi", saddiz = "saishi", saddix = "saishi",
        wando = "oroshi", wandocharge = "oroshi", wandodragon = "oroshi", wandoheld = "oroshi", continuousslashing = "oroshi",
        saber2 = "saber", purplesaber = "canvander", purpleslashtint = "canvander", purpledash = "canvander",
        koko2 = "koko", electricstab = "koko", injectionshot = "koko",
        sharksaw2 = "sharksaw",
        bisentov12 = "bisento", bisentov22 = "bisento", bisentoball = "bisento",
        wardenssword2 = "wardenssword",
        buddy = "buddysword",
        soulcane2 = "soulcane", swordcanez = "gravityblade",
        dragontrident2 = "dragontrident",
        tushita2 = "tushita", yama2 = "yama",
        trident2 = "trident", waterpulse = "trident",
        pipe2 = "pipe",
        dualkatana2 = "dualkatana", dualtornado = "dualkatana",
        dualheadedblade2 = "dualheadedblade",
        triplekatana2 = "triplekatana", triplex = "triplekatana", triplexprojectile = "triplekatana",
        polev2 = "pole2ndform",
        swordofthebrat = "theswordofthebrat",
        -- Guns (full dump mapping)
        dragongatling = "dragonstorm",
        soulguitar = "skullguitar", guitarm = "skullguitar", guitarz = "skullguitar", guitarx = "skullguitar", soulorb = "skullguitar",
        skullx = "skullguitar", doubleswirlybeam1 = "skullguitar", basicbeam1 = "skullguitar", pulsingbeam = "skullguitar",
        spiralinner = "skullguitar", spiralouter = "skullguitar",
        guitarxbloom = "skullguitar", guitarxcolorinvert = "skullguitar", guitarxlines = "skullguitar", guitarzcolorinvert = "skullguitar",
        serpentbow = "venombow",
        bizarrerifle = "bizarrerevolver", bizarreholdeffect = "bizarrerevolver", bizarreprojectile = "bizarrerevolver",
        bizarrezexplosion = "bizarrerevolver",
        dualflintlocks = "dualflintlock", dualflintlocksx = "dualflintlock", dualflintlocksx2 = "dualflintlock",
        acidum = "acidumrifle", acidprojectile = "acidumrifle", acidriflex = "acidumrifle",
        bazookaeffects = "bazooka", bazookaexplosion = "bazooka",
        cannonbombeffect = "cannon", cannonchaineffect = "cannon", cannonexplosioneffect = "cannon",
        flintlockxeffect = "flintlock", flintlockzeffect = "flintlock", flintlockzexplosion = "flintlock", flintlockzhold = "flintlock",
        kabuchaxdragon = "kabucha", kabuchaxhold = "kabucha", kabuchazexplosion = "kabucha", kabuchazholdeffect = "kabucha",
        magmagun = "magmablaster",
        musketarroweffect = "musket", musketarrowholdeffect = "musket", musketexplosioneffect = "musket", musketz1 = "musket", musketz2 = "musket",
        refinedoctopusholdeffect = "refinedslingshot", refinedslingshotbomb = "refinedslingshot",
        octopusholdeffect = "slingshot", slingshotbomb = "slingshot", slingshotzboom = "slingshot", octograb = "slingshot",
        -- Melees
        talon = "dragontalon", dragonheadtween = "dragontalon", dragonclaw = "dragonbreath",
        superhumanv2 = "godhuman", shv2cgrabbed = "godhuman", shv2zfinaltrigger = "godhuman",
        electrov2 = "electricclaw",
        sharkman2 = "sharkmankarate", sharkman = "sharkmankarate",
        wkffistfx = "waterkungfu", fishmankarate = "waterkungfu", karatez = "waterkungfu",
        blackleg = "darkstep", blacklegzreleaser = "darkstep", blacklegzreleaser2 = "darkstep", blegtrailbody = "darkstep",
        deathstep2 = "deathstep", combat2 = "combat",
        combat2v2 = "advancedcombat", advcombatarcchunk = "advancedcombat", advcombatfloatrock = "advancedcombat", advcombatspike = "advancedcombat",
        -- Fruits
        dragon2 = "dragon", dragonfruit = "dragon", dragoneastern = "dragon", dragonwestern = "dragon",
        dragonflight = "dragon", dragonmover = "dragon", dragonhitbox = "dragon",
        dragonxeffect = "dragon", dragonxdash = "dragon", dragontrailingcylinder = "dragon",
        opeope = "control", opefruit = "control", controlrework = "control",
        mochimochi = "dough", fiendyeti = "yeti", dino = "trex", lightning2 = "lightning",
        lightningfruit = "lightning", diamondrework = "diamond", bomb2 = "bomb",
        love2 = "love", spin2 = "spin", ice1 = "ice", sand1 = "sand",
        revive = "ghost", revive2 = "ghost", snow = "blizzard",
        string = "spider", paw = "pain", door = "portal", gravity2 = "gravity",
        soul = "spirit", chop = "blade", hellfire = "gas", werewolf = "tiger", empyrean = "kitsune",
        magma1 = "magma", light2 = "light", quakev1 = "quake", phoenix1 = "phoenix",
        flame2blast = "flame", flame2bomb = "flame", flamebeampro = "flame",
        flamebullet = "flame", flameeruption = "flame", flameexplosionmesh = "flame", flamex = "flame", dimensionslash = "dark",
        -- Races
        skypiea = "angel", skypiean = "angel", fishman = "shark", rabbit = "mink",
        dracorace = "draco", dracotail = "draco", dracowing = "draco",
        fieldmodel = "draco", groundaura = "draco", buffmodel = "draco", debuffmodel = "draco",
        roarmodel = "draco", despawnimpact = "draco", meteorrise = "draco",
        cyborgdrone = "cyborg", cyborgjump = "cyborg", shocktrail = "cyborg",
        leechvfx = "ghoul", curse = "ghoul", flashstep = "human",
        -- Auto-mined unique cloned asset names from game_dump.json (zero Fruit/NPC collision)
        cdkcursedaura = "curseddualkatana", cdkslayerbloom = "curseddualkatana", cdkslayertint = "curseddualkatana", electrosmog = "curseddualkatana",
        pixietrail = "curseddualkatana", slayercharge = "curseddualkatana", slayerhit = "curseddualkatana", tornadoexplosion = "curseddualkatana",
        groundwindfx = "twinhooks", hookbeam = "twinhooks", hookbeaml = "twinhooks", hookbeamr = "twinhooks",
        hookedbladeskick = "twinhooks", impacthooks = "twinhooks", spinninghooks = "twinhooks", spinninghooksground = "twinhooks",
        whipwhirlparticles = "twinhooks", barrageimpact1 = "tushita", barrageimpact2 = "tushita", barrageimpact3 = "tushita",
        finalimpactstart = "tushita", redtornado = "yama", hallowslash = "hallowscythe", scytherings = "hallowscythe",
        scytherings2 = "hallowscythe", darkdaggerprojectile = "darkdagger", darkdaggerthrust = "darkdagger", trislash = "darkdagger",
        bigmidcast = "dragontrident", shootexplosion = "dragontrident", whirpool = "dragontrident", orbhit = "foxlamp",
        stafforb = "foxlamp", orbmain = "foxlamp", doughrope = "spikeytrident", mochiswirl = "spikeytrident", dashmesh1 = "spikeytrident",
        dashmesh2 = "spikeytrident", heatslash2 = "buddysword", purpleslash = "canvander", bladeflame2 = "rengoku",
        slasheshrp = "saishi", ringhalf1 = "shizu", multitargetslashvfx = "wardenssword", slashgroundvfx = "wardenssword",
        tornadowind = "wardenssword", beforerocks = "truetriplekatana", startbefore = "truetriplekatana", tornadobefore = "truetriplekatana",
        dashtrailflame = "dragonheart", armball = "bisento", cloudfly = "pole1stform", tornadopart = "dualkatana",
        tornadoe = "dualheadedblade", spinimpact = "sharkanchor", spinimpact2 = "sharkanchor", spinimpact3 = "sharkanchor",
        spinstart = "sharkanchor", beginingfloorflame = "dragonstorm", colorcorrectionshot = "dragonstorm", dragoncrackle = "dragonstorm",
        dragonexplode = "dragonstorm", dragonexplodefinale = "dragonstorm", dragonexplodegrandfinale = "dragonstorm", floorfirecharge = "dragonstorm",
        floorflame = "dragonstorm", floorflametriangle = "dragonstorm", floorglow = "dragonstorm", floorshockwavemodel = "dragonstorm",
        floorshockwaveparticles = "dragonstorm", floorshoot = "dragonstorm", floorexplode = "dragonstorm", floorcrack = "dragonstorm",
        floorcrackbegin = "dragonstorm", dragonparticle = "dragonstorm", startshot = "dragonstorm", orbappear = "dragonstorm",
        postsplitenable = "dragonstorm", presplit = "dragonstorm", presplitenable = "dragonstorm", trailwindup = "dragonstorm", birdapear = "kabucha",
        birdimpact = "kabucha", birdshoot = "kabucha", firebird = "kabucha", floormagma = "magmablaster",
        floorminimagma = "magmablaster", minifloormagma = "magmablaster", minimagma = "magmablaster", smallvolcanoe = "magmablaster",
        disapearkraken = "refinedslingshot", kraken = "refinedslingshot", minioctograb = "refinedslingshot", minioctopus = "refinedslingshot",
        octopus = "slingshot",
        soulabsorb = "skullguitar", soulguitarz = "skullguitar", guitarm1impact = "skullguitar",
        meshshockwaves = "skullguitar", innerbeam = "skullguitar", outerbeam = "skullguitar",
        beamspikes = "skullguitar", initspikes = "skullguitar",
        m1hydra = "venombow", hominghydra = "venombow",
        poisonstart = "venombow", shockwavepoison = "venombow", snakehead = "venombow", xsnakehead = "venombow",
        beamparticlesmodel = "dualflintlock", blackholeimpact = "sanguineart", ghoultentacle = "sanguineart", holdhandgrab = "sanguineart",
        texturedshockwave1 = "midnightblade", texturedshockwave2 = "midnightblade", trailteleport = "midnightblade", trapslash = "midnightblade", clonee = "midnightblade", clawslash = "sanguineart", groundslash = "sanguineart", holdhand = "sanguineart", finaltrail = "sanguineart",
        smalltentacleimpact = "sanguineart", startgrabimpact = "sanguineart", tentacleaura = "sanguineart", tentacleportal = "sanguineart",
        tentacleportalimpact = "sanguineart", clonehitimpact = "sharkmankarate", clonehitimpact2 = "sharkmankarate", clonetrail = "sharkmankarate",
        fishmanc = "sharkmankarate", fishmanz = "sharkmankarate", groundwater = "sharkmankarate", screencolorsfc = "sharkmankarate",
        screencolorsfx = "sharkmankarate", sharkringbeam = "sharkmankarate", smallwatertrailmodel = "sharkmankarate", waterbubble = "sharkmankarate",
        waterclone = "sharkmankarate", waterclonesholder = "sharkmankarate", waterpalm = "sharkmankarate", watertrail = "sharkmankarate",
        afterpunchfx = "godhuman", bluestreaks = "godhuman", chargewindtrail = "godhuman", finalpunch = "godhuman",
        pouncerush = "godhuman", punchburst = "godhuman", punchspike = "godhuman", scintillantpunch = "godhuman",
        slashpartright = "godhuman", starkcc = "godhuman", stomprings = "godhuman", thickwindbeam = "godhuman",
        electricpulse = "electricclaw", electricrumble = "electricclaw", electroexplosionshock = "electricclaw", electrojumpimpact = "electricclaw",
        electrojumpshock = "electricclaw", electrojumpwave = "electricclaw", electrorumbleafterwind = "electricclaw", electrorumbleafterwind2 = "electricclaw",
        electroslice = "electricclaw", electrozag = "electricclaw", lightningaftershock = "electricclaw", lightningafterspark = "electricclaw",
        lightningctrail = "electricclaw", lightningspintrail = "electricclaw", beamclouds = "divineart", beamexplosionimpact = "divineart",
        beamstartground = "divineart", borderclouds = "divineart", bordertrail = "divineart", chainbreak = "divineart",
        cloneaura = "divineart", clonechain = "divineart", cloneoutimpact = "divineart", cloudreflection = "divineart",
        cloudsend = "divineart", dashhitimpact = "divineart", distortioncontainer = "divineart", domeexplosion = "divineart",
        hakaiimpact = "divineart", maindomainsphere = "divineart", prehakaiimpact = "divineart", rapidslashes = "divineart",
        rapidslashes2 = "divineart", rapidslashes3 = "divineart", sphereareaimpact = "divineart", sphereareastars = "divineart",
        spherebeams = "divineart", teleportgroundcrack = "divineart", thunderbolthand = "divineart", timeorb = "divineart",
        timeorbbreakimpact = "divineart", beampartmodel = "dragontalon", firebrush2 = "dragontalon", screencolordfv2 = "dragontalon",
        screencolordfv3 = "dragontalon", screencolordt = "dragontalon", clawhold = "dragonbreath", clawhold1weld = "dragonbreath",
        clawhold2weld = "dragonbreath", clawholdweldhold = "dragonbreath", blacklegspinthing = "darkstep", puddlesource = "waterkungfu",
        tonguestab = "waterkungfu", watearball1weld = "waterkungfu", watearball2weld = "waterkungfu",
        -- [Auto-mined 100%-unique Fruit & Race VFX aliases from game_dump.json]
        adsmokep = "magma", arcsteelmagnetmodel = "magnet", armsideauraarcsteel = "magnet", barrierc = "creation", barrierv = "creation",
        barrierx = "creation", bigghost = "pain", blackholebamp = "gravity", blackholebampweld = "gravity", bladevisual = "blade",
        blizzardevent = "blizzard", bombball = "bomb", boomsand = "sand", buddhaleap = "buddha", buddhatransform = "buddha",
        chainsawglow = "gas", chopglow = "blade", cometmodel = "draco", controlc = "control", controlcce = "control",
        controlm1fx = "control", controlvindicators = "control", controlxshaderscreen = "control", creationc = "creation", creationzholding = "creation",
        crossroadssky = "portal", crowdashcone = "shadow", crown1 = "spider", darkbomb = "dark", darkbombcharge = "dark",
        darkgrab = "dark", darkvortex = "dark", dashflame = "kitsune", dashflameend = "kitsune", dinotail = "trex",
        discoball = "sound", discobeam = "sound", doughwheel = "dough", dracofieldcc = "draco", dracorb = "draco",
        dragonclienthitboxpart = "dragon", dragondashtrail = "dragon", dragondragparticles = "dragon", dragonexplosion = "dragon", dragongrabinitiate = "dragon",
        dragonhitboxesclient = "dragon", dragonrainprojectile = "dragon", dragontrailingcylinderpart = "dragon", dragonwallimpact = "dragon", dragonx = "dragon",
        dragonxvisuals = "dragon", dronemodel = "cyborg", eeriefogplane = "shadow", enkaiball = "flame", enkaicharge = "flame",
        explosionspikebeam = "spider", eyetigerl = "tiger", eyetigerr = "tiger", falcon = "eagle", falcontapeffect = "eagle",
        featherhiteffect = "ghoul", featherspawn = "ghoul", fierybulletlaunchsound = "leopard", fireflakes = "dragon", fireflieblur = "flame",
        fireflyball = "flame", flame2 = "flame", flameaura2 = "dragon", flameauraorbit = "kitsune", flamemark = "dough",
        flyrockfolderdragon = "dragon", flyrockfolderdragon2 = "dragon", focustrailfolderdragon2 = "dragon", freezebody = "ice", freezebodythin = "ice",
        gasarea = "gas", gasareamouth = "gas", gasareasword = "gas", gasring = "gas", gastrail = "gas",
        gattlingdust = "rubber", gattlingrings = "rubber", gear2effect = "rubber", gear2ring = "rubber", gepporing = "mammoth",
        ghostmodel = "pain", ghostpart = "pain", ghostpartbig = "pain", giantstringhead = "spider", giantstringimpact = "spider",
        giantstringsegment = "spider", giantstringsegmentshell = "spider", giantstringtrack = "spider", glidefeathers = "angel", glidewinds = "angel",
        gravitycolor = "gravity", gravityfloor = "gravity", gravityx = "gravity", gravityz = "gravity", groundburnfolderdragon = "dragon",
        groundflamebeam = "kitsune", groundflameend = "kitsune", groundflametrail2 = "kitsune", groundflametrail2end = "kitsune", groundgasbig = "magnet",
        groundlavacrackexplosion = "trex", groundslice = "control", groundsliceexplosion = "control", groundspawn = "dark", healmote = "spirit",
        heartbig = "love", heartsmall = "love", hybridtransformeffects = "phoenix", hybridtransformsound = "phoenix", hydrahead = "venom",
        hydralandblast = "venom", hydraseekerblast = "venom", icebeam = "spirit", icebeamhit = "spirit", icebeamstart = "spirit",
        icebox = "ice", icedragon = "ice", icedragonhead = "ice", icemist = "spirit", icepath = "ice",
        iceradius = "ice", icerockexplosion = "ice", icespear = "ice", icespearshockwave = "ice", icespike = "spirit",
        icez = "ice", kitsunefruitvfxcolor = "kitsune", kitsunetail = "kitsune", kneelaura = "angel", kneelfx = "angel",
        kneelimpact = "angel", lavabeammodel = "dragon", lavaexplosion = "trex", leopardfruitvfxcolor = "tiger", leopardrig = "leopard",
        leopardrigclone = "leopard", leopardrigghost = "leopard", lifestealtrail = "ghoul", lightarrow = "light", lightawakeningv = "light",
        lightcircles = "light", lightexplosion = "light", lightexplosion2 = "light", lightexplosion3 = "light", lightknockback = "light",
        lightningflash = "rumble", lightninghit = "pain", lightningpart = "rumble", lightningprison = "rumble", lightningvortex = "rumble",
        lightray = "light", lights = "gravity", lightswordexplode = "light", lightswordspawn = "light", lightv = "light",
        magmaball = "magma", magmaballphysics = "magma", magmabody = "magma", magmac = "magma", magmagroundp = "magma",
        magmahound = "magma", magmav = "magma", magmazleft = "magma", magmazright = "magma", magnetarms = "magnet",
        magnetaura = "magnet", magnetauramodel = "magnet", magnetauramodel2 = "magnet", magnetcheld = "magnet", magnetctap = "magnet",
        magnetevent = "magnet", magneteventenvironment = "magnet", magnetfjetpack = "magnet", magnetfjetpack2 = "magnet", magnetgrinddebris = "magnet",
        magnethitaura = "magnet", magnetmodel = "magnet", magnetstormatmosphere = "magnet", magnetstormflash = "magnet", mammothaccessory = "mammoth",
        mammothaccessoryjump = "mammoth", mammothdone = "mammoth", mammothsilhouette = "mammoth", minicrow = "shadow", minimusicalexplosion = "sound",
        miniongastrail = "gas", momentumring = "cyborg", mouthflame = "dragon", mouthflame2 = "dragon", musicalblackhole = "sound",
        musicalexplosion = "sound", musicalexplosionwindup = "sound", musicalplasma = "sound", musicalswipe = "sound", overheathit = "spider",
        overheatlrslash = "spider", overheatrlslash = "spider", overheatwhip = "spider", overheatwhiptrail = "spider", overheatxshape = "spider",
        painaura = "pain", painaura2 = "pain", painauradefault = "pain", painaurassjdefault = "pain", painaurassjmode = "pain",
        painball = "pain", paincbeam = "pain", painfaces = "pain", painghost = "pain", painghostdisappear = "pain",
        painsmoke = "pain", painvball = "pain", painzstarted = "pain", pawanimator = "pain", pawjail = "pain",
        pawjailscreen = "pain", pawteleport = "pain", pesado = "sand", pesadoboom = "sand", pesadowave = "sand",
        phoenixexpandingsphere = "phoenix", phoenixhealing = "phoenix", pillarflame = "kitsune", pillarfolderdragon = "dragon", portala = "gravity",
        portalb = "gravity", portalcdeptheffect = "portal", portalchainattachment = "portal", portalchainattachment0 = "portal", portalchainattachment1 = "portal",
        portalchainbeam = "portal", portaldashlines = "portal", portalstartimpact = "dragon", portalvcolorcontrast = "portal", portalvcolorflash = "portal",
        portalxambience = "portal", portalxcolor = "portal", portalzbloom = "portal", portalzcolorinvert = "portal", prepareflame2bomb = "flame",
        projectilefolderdragon = "dragon", projectilefolderdragon2 = "dragon", quakecrack = "quake", quakefinal = "quake", quakefistcrack = "quake",
        quakepull = "quake", quakepulse = "quake", quakeradial = "quake", quakerocks = "quake", quakescreen = "quake",
        quaketrail = "quake", raskypieangliding = "angel", redkitsune = "kitsune", redkitsuneatmosphere = "kitsune", redkitsuneblur = "kitsune",
        refreshingkitsunetail = "kitsune", righeart = "love", rockflame = "dragon", rockflame2 = "dragon", roomgrow = "control",
        roomshaderscreen = "control", ropecontainer = "dough", rumblec = "rumble", rumblez = "rumble", sandc = "sand",
        sandslash = "sand", sandv = "sand", sandwall = "sand", sandx = "sand", sandz = "sand",
        screencolorpaint = "pain", shadowabsorbpart = "shadow", shadowauraattachment = "shadow", shadowmissile = "shadow", shadowoverlay = "shadow",
        shadowpuff = "shadow", shadowvburst = "shadow", shadowvcolorcorrection = "shadow", shadowxexplode = "shadow", shadowzbegin = "shadow",
        shineexplosion = "light", shineflight = "light", sideflamemodel = "dragon", sliceball = "control", slicegroundbeam = "control",
        slices = "mammoth", slices1ground = "mammoth", slices2 = "mammoth", slices2ground = "mammoth", smoke2 = "gravity",
        smokearea = "smoke", smokeback = "mammoth", smokeblast = "smoke", smokefly = "smoke", smokehumanoid = "shadow",
        smokelayer = "gravity", snowballsmall = "yeti", snowweld = "yeti", soundfruitmaxaura = "sound", soundmesh = "sound",
        soundvbloom = "sound", soundvcolorcontrast = "sound", soundvcolorinvert = "sound", sparksring = "mink", spawnaura = "creation",
        spawnimpact = "control", speedmote = "spirit", spikeball = "spike", spikeground = "mammoth", spikeshock = "mammoth",
        splashring = "shark", spring = "spring", startspotlight = "sound", stringarchbeam = "spider", stringc = "spider",
        stringcagesummonray = "spider", stringcasteffect = "spider", stringcurvemesh = "spider", stringf = "spider", stringflight = "spider",
        stringflightshockwave = "spider", stringhold = "spider", stringline = "spider", stringnewx = "spider", strings = "spider",
        stringspindecal = "spider", stringv = "spider", stringwind = "spider", stringx = "spider", stringz = "spider",
        strongpawsplosion = "pain", sunlight = "dragon", tailflame = "kitsune", tailflamesmall = "kitsune", thorcloud = "rumble",
        thornmodel = "draco", threadultspawn = "spider", tier3aurasidearcsteel = "magnet", tigeratmosphere = "tiger", tigerblur = "tiger",
        tigercce = "tiger", tigerclone = "tiger", tigerstart = "tiger", tremorcrack = "quake", tremorspike = "quake",
        trexbossgroundmeteorexplosion = "trex", trexbossmeteor = "trex", trexbossmeteorexplosion = "trex", ulthydrahead = "venom", ulthydraheadsmall = "venom",
        underwaterbubbles = "shark", venombolt = "venom", venomwind = "venom", venomwind2 = "venom", venomxbezier = "venom",
        venomxblast = "venom", venomxshotgun = "venom", venomzblast = "venom", venomzstart = "venom", wallspawn = "gravity",
        worldofdarkness = "dark", xportalsurround = "portal", xspikes = "portal", yetiflooreffects = "yeti",
        -- [Cross-script verified 100%-exclusive 1-to-1 aliases from game_dump.json]
        a001motor6d = "flail", absorbimpact = "magnet", abysschain = "gas", accelerationscheme = "phoenix", afterextra = "dragon",
        afterslash = "ironmace", agonyblast = "pain", aimbeam = "longsword", aimparticle = "longsword", airlines = "dragonbreath",
        airquake = "quake", airquakeinner = "quake", airshot = "deathstep", airspin = "magnet", airswirls = "godhuman",
        airwaves = "curseddualkatana", akumaenergy = "yeti", akumayeti = "yeti", aligncamera = "control", angleddark = "dragon",
        angryeffect = "pain", animatedshockwave = "dough", animatedshockwave2 = "dough", animateisland = "control", animationlogic = "venom",
        apexpoint = "dough", arcsteelcoga = "magnet", arcsteelcogc = "magnet", arcsteelcube = "magnet", arcsteelpassivescraps = "magnet",
        arcsteelscrapmodela = "magnet", arcsteelscrapmodelb = "magnet", arcsteelscrapmodelscene = "magnet", armjointaura = "magnet", armreplace = "rubber",
        armsideaura = "magnet", arrowblast = "light", arrowbreak = "musket", arrowmodel = "musket", arrowtravel = "light",
        assetsc = "pain", attachment6 = "magnet", attachmentc = "yama", attachmentc1 = "yama", attachmentd = "yama",
        attachmentd1 = "yama", attachmentfar = "gravityblade", attachmenthigh = "gravity", attachmentlow = "gravity", attachmentlow2 = "gravity",
        attachmentset = "dough", attachmentt1 = "gravity", attch1 = "dough", attractimpact = "magnet", aura2old = "pain",
        auraattachment = "portal", auraflare = "shadow", auraorbmodel = "pain", awfloorfire = "tiger", backattachment = "dough",
        backbeam = "dragon", backflames = "dragon", backflamesloose = "dragon", backheelikl = "flail", backheelikr = "flail",
        backroundlava = "magmablaster", backroundwind = "kabucha", backspike = "blizzard", backspiked = "blizzard", backstar = "dragon",
        backwave = "dragon", balllocked = "smoke", bampgodahrgahrg = "dragon", bampimpact = "gravity", barriertrail = "longsword",
        barriertrailno = "longsword", bazookax = "bazooka", bazookaz = "bazooka", beakmotor6d = "phoenix", beamattachment0 = "gravity",
        beamattachment1 = "gravity", beamdetail = "gravity", beamdetail2 = "gravity", beamindicator = "gravity", beamindicator2 = "gravity",
        beaming1 = "diamond", beaming10 = "diamond", beaming1022 = "diamond", beaming118 = "diamond", beaming127 = "diamond",
        beaming1310 = "diamond", beaming1410 = "diamond", beaming158 = "diamond", beaming16 = "diamond", beaming1627 = "diamond",
        beaming2 = "diamond", beaming38 = "diamond", beaming41 = "diamond", beaming52 = "diamond", beaming632 = "diamond",
        beaming78 = "diamond", beaming81 = "diamond", beaming91 = "diamond", beamingtackle = "diamond", beaminnerdark = "portal",
        beamlow = "gravity", beams0 = "portal", beamslashlow = "dragon", beamsound = "skullguitar", beamtemplates = "yeti",
        beamwhite = "gravity", becomehuman = "phoenix", beforeexplosionsmall = "dragon", beforeextra = "dragon", behindclouds = "pain",
        beziercurve001 = "longsword", bigauramodel = "magnet", bigbolt = "dough", bigcircle = "flintlock", bigpointlight = "kabucha",
        bigrain = "light", bigspark = "buddha", bigwind = "rubber", bigwind2 = "rubber", bigwindreg = "gas",
        birdie = "ice", bisentox = "bisento", bisentoz = "bisento", blackaura = "pain", blackbeam = "curseddualkatana",
        blackcracks = "gravity", blackcrescents = "longsword", blackfiresharp = "dragonstorm", blackhighlight = "lightning", blackimpact = "dualflintlock",
        blackseep = "magmablaster", blackshards = "longsword", blackshine = "curseddualkatana", blackslash2 = "ironmace", blacksolid = "magmablaster",
        blackswirlingwind = "smoke", blackwaves = "skullguitar", blackwind = "curseddualkatana", bladeat = "darkdagger", bladeendimpact = "blade",
        bladeflame = "rengoku", bladeinside = "gas", bladeoutside = "gas", blades2 = "flame", blastcore = "dragon",
        blasth = "dragon", blastup = "gravity", blastup2 = "gravity", blastupfloor = "gravity", blazestart = "magmablaster",
        blindscreen = "refinedslingshot", blizznadobase = "blizzard", blobhit = "dough", blueimpact = "dualflintlock", blueinner = "gravity",
        bluepaint = "refinedslingshot", bluering = "gravityblade", blurcrescents1 = "spikeytrident", blurcrescents2 = "spikeytrident", blurcrescents3 = "spikeytrident",
        blurlines = "ironmace", blurshockwave1 = "spikeytrident", blurshockwave2 = "spikeytrident", bodyhighlight = "magnet", bodylow001 = "trex",
        bodymotor6d = "phoenix", bodyring = "blizzard", bodyweld = "blizzard", bombleap = "bomb", bombshot = "bomb",
        bondage = "dough", bone004 = "dragontrident", boneboulder = "gravity", bonusphase1 = "lightning", boostimpact = "magnet",
        bossdashgrab = "yeti", bossgrabhold = "yeti", bottomb = "dragon", bottomleftcorner = "spider", bowandarrow = "light",
        bowfire = "light", brightdisolve = "flintlock", btornado = "phoenix", btrail = "spider", bubble1 = "dragontrident",
        bubble2 = "dragontrident", bubbles2 = "dragontrident", buddhabillboard = "buddha", buildingproxy = "control", buildup = "longsword",
        burningpart = "flame", burnog = "rengoku", burnparticle1 = "truetriplekatana", burnparticle2 = "truetriplekatana", burstlines = "blizzard",
        burstmist = "blizzard", burstring = "dragon", burstrings = "dragon", buzzcut = "dough", camerastarimpact = "dragon",
        camshake = "control", cannonarcsteel = "magnet", castflames = "dragon", cattract = "magnet", cattractheld = "magnet",
        cchains = "portal", cchargeaura = "godhuman", ccharged = "lightning", centerdownleft = "spider", centerdownright = "spider",
        centerupleft = "spider", centerupright = "spider", centralattachment = "skullguitar", centrallight = "skullguitar", centrallight2 = "skullguitar",
        centralspark = "phoenix", cexecute = "tiger", chainsawflame = "gas", chaintemplatec = "portal", chainwrapmodel = "portal",
        characterhighlight = "pain", charactertrail = "control", chargeattachment = "portal", chargepart = "bisento", chargerays = "dragon",
        chargetrails = "venombow", charmloop = "love", chromablack = "gravity", chromalines = "gravity", circlechain2 = "portal",
        circlechain3 = "portal", circleee = "gravity", circleinner001 = "phoenix", circleinner001motor6d = "phoenix", circleinnermotor6d = "phoenix",
        circleouter001 = "phoenix", circleouter001motor6d = "phoenix", circleoutermotor6d = "phoenix", clashes = "dualflintlock", clawsmotor6d = "phoenix",
        clientdash = "kitsune", clonetrap = "midnightblade", clonetrapexplosion = "midnightblade", closingembers = "portal", cloudcore = "dragon",
        clouddisappear = "pain", clouddisappear1 = "pain", cloudholder = "lightning", cloudmiddle = "dragon", cloudp22 = "gravity",
        cloudspin = "lightning", cogball = "magnet", cogspark = "magnet", colorbackround = "kabucha", colorcircles = "dough",
        coloring = "buddha", colorspokes = "dough", colorwind = "blizzard", compute2jointikposition = "dragon", contrastshard = "dualflintlock",
        contrastshards = "pain", copyingthe = "dragon", coutside = "control", coutsideprojectiledrag = "control", cportal = "portal",
        crack116 = "diamond", crack21 = "diamond", crack34 = "diamond", crack46 = "diamond", crack56 = "diamond",
        crack610 = "diamond", crack715 = "diamond", crack815 = "diamond", crackedfloor = "dough", crackedwall = "gravity",
        crackstrail = "dough", cratermodes = "dragontrident", createblade = "blade", crecenst = "flame", crescent8 = "longsword",
        crescentblack4 = "longsword", crescentdash = "midnightblade", crescents3 = "spikeytrident", crescents4 = "spikeytrident", crescents5 = "spikeytrident",
        crescents6 = "spikeytrident", crescentsdark = "spikeytrident", crescentsloose = "dragon", cresent = "bazooka", cresent2 = "bazooka",
        cresentpre = "spikeytrident", crevamp = "pain", crust1 = "diamond", crust1010 = "diamond", crust111 = "diamond",
        crust121 = "diamond", crust133 = "diamond", crust137 = "diamond", crust314 = "diamond", crust414 = "diamond",
        crust520 = "diamond", crust54 = "diamond", crust620 = "diamond", crust66 = "diamond", crust714 = "diamond",
        crust75 = "diamond", crust812 = "diamond", crust9 = "diamond", crystalburst = "diamond", cshockwave = "love",
        cstartupcharge = "tiger", ctornado = "phoenix", ctrail = "portal", cubes1 = "magnet", cubes3 = "magnet",
        curst2 = "diamond", curvyring = "ironmace", cutburn = "gas", cutpart = "gas", cutsbig = "smoke",
        cutshock = "love", cutshockblue = "love", cwerewolfexecute = "tiger", cylinder020motor6d = "magnet", cylinder021motor6d = "magnet",
        cylinderbroken = "magnet", cylindershockwave = "pain", cylindervisual = "dough", daggerinside = "control", daggeroutside = "control",
        darkdisolve = "kabucha", darkdust = "shadow", darkerfireshards = "flintlock", darkfireshape = "dragon", darkred = "dragonstorm",
        darkred2 = "dragonstorm", darkring = "spider", darkrocks = "dark", darkroughshard = "kabucha", darkshadeflame = "phoenix",
        darkshadeflamemotor6d = "phoenix", darkshard = "pain", darkslashline = "curseddualkatana", darktrail = "dragon", dashandslash = "tushita",
        dashemit = "pain", dashflipbook = "dragon", dashmodel = "shadow", dashslashes = "trex", dashsound = "phoenix",
        dashtornadomodel = "blade", deadlyrush = "saber", debrislines = "spring", decalfirering = "dragon", defaultc1 = "spikeytrident",
        deformwind = "kabucha", defspine = "ice", deftail = "ice", defwingl = "ice", defwingr = "ice",
        delayedexplosion = "rumble", delaystartimpact = "tiger", demonxheld = "yeti", devilangel = "spirit", dialoguelayout = "gas",
        diamondv = "diamond", disappearimpact = "magnet", disappearmodel = "pain", disassemblebody = "control", disolveinner = "dualflintlock",
        disperseaura = "pain", distortion2 = "gravity", distortionweld = "gravity", dizzyhandle = "pain", dlines1 = "gravityblade",
        dlines2 = "gravityblade", donuts = "dough", donuttween = "dough", doorborder = "portal", doorcc = "portal",
        doorfill = "portal", doorwall = "portal", dotsupper = "magma", dougharm = "dough", doughattachment = "spikeytrident",
        douplosion = "dough", downimpact = "magnet", downleft = "kabucha", downmiddle = "kabucha", downslash = "rengoku",
        dragonaura = "lightning", dragonbasicattack = "dragon", dragonbasicattackbig = "dragon", dragongrow = "lightning", dragonmoverclass = "dragon",
        dragontest = "dragontalon", drawtriangle = "portal", dualbladex = "dualheadedblade", dualbladez = "dualheadedblade", dualbladezhit = "dualheadedblade",
        dualflintlocksz = "dualflintlock", dualwind = "dough", dustbrick = "dough", dustparticle = "sand", dustspike = "control",
        dustspots = "spikeytrident", dusttris = "dragon", dynamicdebris = "tiger", earl001 = "dragontrident", earr001 = "dragontrident",
        electricityaura = "dragon", electricprison = "pole2ndform", emberrings = "flame", embersdough = "spikeytrident", emitdarkattachment = "portal",
        emitedisapear = "dragonstorm", emitlightattachment = "portal", emitonpulse = "love", emitpop = "gravity", emitthese = "light",
        endimpactmodel = "magnet", ending118 = "diamond", ending218 = "diamond", ending321 = "diamond", ending4 = "diamond",
        ending512 = "diamond", ending61 = "diamond", endslash = "truetriplekatana", enemyaura = "pain", enemyhighlight = "pain",
        enemyhit = "koko", enemyrootattach = "diamond", enemyscreen = "refinedslingshot", energybeams = "skullguitar", energychargeinit = "phoenix",
        energychargeloop = "phoenix", energyclouds = "godhuman", energyexplosion = "deathstep", energyripple = "dragon", energysparkles = "skullguitar",
        enhancedash = "gas", expandingpart = "skullguitar", expandingpart2 = "skullguitar", expandmodel = "lightning", explodefloor = "gravity",
        explosio = "sand", explosionbig = "pain", explosionfinal = "magnet", explosionfinalmodel = "magnet", explosionfinalmodelold = "magnet",
        explosionfire = "dough", explosionphase = "pain", explosionsetmodel = "lightning", explosionsmoke = "magma", explosionsource = "skullguitar",
        explosionstars = "dragon", explosionstart1 = "magnet", explosionstart2 = "magnet", explosionstartmodel = "lightning", explosionstartold = "pain",
        explosiontest = "dough", exstartimpact = "magnet", exstartimpact2 = "magnet", extraeffects = "rubber", extraflamemodel = "dragontalon",
        extrasmotor6d = "magnet", eye001motor6d = "flail", eye002 = "flail", eye002motor6d = "flail", eyelines001 = "phoenix",
        eyelines001motor6d = "phoenix", eyesmotor6d = "phoenix", facecamerapart = "buddha", faintlight = "skullguitar", fallauraflame = "magnet",
        fallimpact = "lightning", fan1lp001 = "magnet", fan2lp001 = "magnet", fangurs = "magnet", fastcrescent = "spikeytrident",
        fatspec = "gas", fboulder = "gravity", fbsmoke = "flail", fieldaura = "magnet", fimpact = "dragon",
        finalaura = "pain", finalaura2 = "pain", finalauraface = "pain", finalexplosioncharge = "dragon", finalswipe = "phoenix",
        fingers = "magnet", finguhs = "magnet", finisherphase = "dragontalon", firearrow = "musket", fireaura = "dragontalon",
        firebeamcharge = "flame", fireboom = "dragontalon", fireboom2 = "dragontalon", firebullet = "flame", firecone = "dragontalon",
        firedisapear = "dragonstorm", fireelec = "dragonstorm", fireexplosion1 = "dragonbreath", firefist = "flame", firefistcharge = "flame",
        firefistchargeeffect = "flame", firefliescharge = "flame", firegroundspikeyfire2 = "kabucha", fireline = "dragonstorm", fireorbmodel = "dragon",
        fireorbmodelmain = "dragon", firepillar = "flame", firepillarcharge = "flame", fireprojectile2 = "dragon", firerings = "dragontalon",
        firerise = "dragon", firerootpart = "magmablaster", fireround = "dragonstorm", firesblue = "dragon", fireshapeloose = "dragon",
        firesparks = "phoenix", firesstretch = "dragon", firetrailpart = "dragonstorm", firetrailwindup = "musket", fireyshards = "kabucha",
        fireysmoke = "dragonstorm", fistattachment = "dough", fistextend = "dough", fistlayer = "dough", fistlayerattachment = "dough",
        flake1 = "blizzard", flake2 = "blizzard", flake3 = "blizzard", flameback = "phoenix", flamebackmotor6d = "phoenix",
        flameembers1 = "phoenix", flameembers2 = "phoenix", flamehair2 = "phoenix", flamehair3 = "phoenix", flamekickspin2 = "blizzard",
        flames1 = "phoenix", flamesloose = "dragon", flamewings = "phoenix", flamingoride = "love", flashblue = "pole1stform",
        flashboom = "dragontalon", flashingcircles = "dualflintlock", flashstar = "curseddualkatana", flashstarrays = "curseddualkatana", fleckwind = "blizzard",
        flickout = "yeti", flight3 = "gas", flighttransitionwind = "dragon", flighttransitionwind2 = "dragon", flintlockx = "flintlock",
        flintlockz = "flintlock", flipdust = "gas", floatsparks = "godhuman", floorbasering = "blizzard", floorburst = "dragon",
        floorend = "love", floorexpand = "dough", floorfrost = "yeti", floorhand = "dough", floorlines = "rubber",
        floormark = "dragon", floorrelease = "gravity", floorripple = "gravity", floorripple2 = "gravity", floorshockwaves = "dough",
        floorwindup = "pain", flowera = "longsword", flowerb = "longsword", flowerc = "longsword", fluidlightning = "pole1stform",
        fluidlightningmini = "pole1stform", flyingflames = "phoenix", flyingflames2 = "phoenix", flyingkick = "phoenix", flyingpaint = "refinedslingshot",
        flyingpaintgreen = "refinedslingshot", flyingtridenthit = "spikeytrident", flyingtridentpull = "spikeytrident", foamemitter = "dragon", fogspray = "shadow",
        footspike = "ice", forcefieldparticle = "skullguitar", forearm = "dough", forearmattachment = "dough", forwardlines = "dough",
        fportalteleport = "portal", fracturerings = "dragon", freedust = "blizzard", frepel = "magnet", frontattachment = "dough",
        frontb = "dragon", frontlight = "blizzard", frontstar = "dragon", frontt = "dragon", fshockwave = "phoenix",
        fslashes = "kitsune", fslashestransformed = "kitsune", ftalon = "phoenix", fteleportdamageparticles = "portal", ftrail = "light",
        ftrailpart = "phoenix", ftrailshockwave = "phoenix", fullbodycannon = "phoenix", fullbodyhealing = "phoenix", fullbodyspin = "blade",
        funnelwind = "blizzard", funtransformed = "phoenix", galaxyimpactblack = "gravity", gammaknife = "control", gasblade = "gas",
        gasskillc = "gas", gasskillz = "gas", gattling = "rubber", generalarea = "dualflintlock", generichit = "shadow",
        ghostify = "ghost", giantstringbeam = "spider", glarepart = "light", glide2 = "dragon", glidemodel = "dragon",
        glimmer = "light", glowcracks = "gravity", glowdust = "shadow", glowemit = "gravityblade", glowlayer = "dragon",
        glowlight2 = "dragontrident", glowlight3 = "dragontrident", glowpart = "darkdagger", glowspikes = "blizzard", grabbeamclouds = "gas",
        graborbitclouds = "gas", grabtrailstartimpact = "gas", grassimpact = "longsword", grassimpact2 = "longsword", grassout = "longsword",
        gravity1ballshockwave = "gravity", gravity2ballshockwave = "gravity", gravity3ballshockwave = "gravity", gravity4ballshockwave = "gravity", gravitypush = "gravity",
        gravitywarp = "gravity", gravityzfloor = "gravity", gravprticle = "gravity", gravup = "gravity", gravxfloor = "gravity",
        groundattach = "skullguitar", groundattachment = "portal", groundauramodel = "magnet", groundboulder = "gravity", groundburn1 = "lightning",
        groundburnt = "waterkungfu", groundcrack1 = "magnet", groundcutblue = "gas", groundcutblue2 = "gas", grounddust = "godhuman",
        groundeffs = "spring", groundgas1 = "magnet", groundgas2 = "magnet", groundgasold = "magnet", groundglow1 = "dragontrident",
        groundglow2 = "dragontrident", groundimpact3 = "rocket", groundlines = "curseddualkatana", groundportal = "portal", groundrocksmodel = "dragon",
        groundsand = "sand", groundshards = "magma", groundshockwave1 = "pole1stform", groundshockwavemain = "pole1stform", groundshockwavemain2 = "pole1stform",
        groundslamimpact = "magnet", groundslashblue = "gas", groundslashpurple = "gas", groundtoucher = "gravity", growmodel = "pain",
        guitardistort = "skullguitar", guitarm1 = "skullguitar", gustsound = "phoenix", halfwindsphere = "quake", haloreal = "flail",
        halosmotor6d = "phoenix", hammerarcsteel = "magnet", hammerendimpact = "magnet", handattachment = "blizzard", handlebig = "gas",
        handofgod = "pole2ndform", handpart = "gravity", handpart2 = "gravity", handparticles = "shadow", handthroweffect = "dragon",
        headattachment = "dough", headbox = "dragon", headbut3windup = "pain", headcharge = "pain", headimpact = "pain",
        headimpact2 = "pain", headimpact3 = "pain", headpart = "shadow", headspin = "portal", heartpart = "love",
        heatmark = "dough", heatwavecharge = "dragon", heavywind = "kabucha", heelikl = "flail", heelikr = "flail",
        heldaura = "magnet", heldendimpact = "magnet", heldmotion = "magnet", heldstartimpact = "magnet", hhhcfire2 = "flame",
        highlightinvert = "gravity", hitauram = "lightning", hitbym1 = "tiger", hitemittershadow = "darkdagger", hitmodel = "pain",
        hitpassive = "magnet", hitpoint = "phoenix", hitring = "rumble", hitring2 = "darkstep", hitslash = "yama",
        holdaura2 = "magnet", holdaura2model = "magnet", holdball = "pain", holdbeam = "lightning", holdbeam1 = "lightning",
        holdbeam2 = "lightning", holdcloud = "lightning", holdcloudold = "lightning", holdslashes = "trex", holdxeffect = "shadow",
        holdzeffect = "shadow", hollowcylinder = "rubber", hollowcylinder1 = "rubber", hollowcylinder2 = "rubber", hotdusttris = "dragon",
        hrppush = "gravity", hybridboxes = "dragon", hybridflight = "phoenix", hybridtransform = "phoenix", iceage = "ice",
        iceagecharge = "ice", icearms = "ice", icebird = "ice", icebirdcharge = "ice", icebirdieflapping = "ice",
        icedebris1 = "ice", icedebris2 = "ice", iceshards = "blizzard", icestomp = "ice", icestomp2 = "ice",
        icestompcharge = "ice", icestorm = "ice", icestormcharge = "ice", imagesextremecooltrail3 = "combat", imapctemit = "gravityblade",
        impactair = "gravity", impactfulspikecolor = "gravity", impactfulspikedark = "gravity", impactfx = "longsword", impactline1 = "magnet",
        impactparticles = "darkdagger", impactred = "magmablaster", impactrocks = "yeti", impacttrail = "magnet", initcharmexplosion = "love",
        initialslash = "darkblade", initialsmoke = "smoke", initialsmokelocked = "smoke", initwrap = "refinedslingshot", inkdrop1 = "refinedslingshot",
        inkdrop2 = "refinedslingshot", inlines = "dragon", innerfire = "flame", innerring = "smoke", innerwavelong = "gravity",
        inrays = "curseddualkatana", inring2 = "gravity", insidered = "pain", invertedball = "skullguitar", inviswall = "portal",
        jaggedcylinder = "gravity", jet002 = "magnet", jetpack001 = "magnet", jetpack001motor6d = "magnet", jetpackarcsteel = "magnet",
        jetpackmotor6d = "magnet", jewelsoflight = "light", jewelsoflightcharge = "light", jumpstartimpact = "magnet", kabuchax = "kabucha",
        kabuchaz = "kabucha", kiaura = "darkdagger", kickimpact = "darkstep", kickspin2 = "blizzard", landimpactold = "magnet",
        landminespawn = "bomb", latchenemy = "saishi", launchmodel = "pain", launchparticles = "pain", lavaflow2 = "waterkungfu",
        layer014 = "gravity", layerneon = "portal", lazarmodel = "diamond", lazerhit = "diamond", leaptrail = "longsword",
        leftarm001 = "magnet", leftclickdash = "phoenix", leftclickimpact = "skullguitar", leftclickswipehit = "leopard", leftclickwind = "phoenix",
        leftdriftattachment = "dough", leftenabled = "dragonstorm", leftpart = "smoke", leftphoenixfoot = "phoenix", leftrocket = "magnet",
        leftrocketmotor6d = "magnet", leftshockwave = "godhuman", legmesh = "deathstep", lepoard = "flail", level1smoke = "shadow",
        level2smoke = "shadow", level3smoke = "shadow", lightabsorption1 = "buddha", lightabsorption2 = "buddha", lightkick = "light",
        lightkickcharge = "light", lightningbolt0 = "lightning", lightningbolt1 = "lightning", lightningdelayed = "pole1stform", lightningdragon = "rumble",
        lightningground = "pole1stform", lightningrain = "rumble", lightningsquash = "curseddualkatana", lightwind = "kabucha", lineblue = "longsword",
        linedebris = "dough", linedisapear = "dualflintlock", linepurple = "longsword", lineseff = "longsword", linesin = "gravityblade",
        linesin2 = "gravityblade", linespikes = "godhuman", linesu = "gravityblade", linesu2 = "gravityblade", lingerglowdust = "shadow",
        lingeringcircle = "spikeytrident", lingeringcrescent = "longsword", lingeringrotation = "spikeytrident", lingersmoke = "shadow", lingerwrap = "refinedslingshot",
        littlecircles = "flintlock", littlestars = "pain", longfire = "dragonstorm", longline = "ironmace", longlineblack = "ironmace",
        longsmokepart1 = "dragonbreath", longsmokepart2 = "dragonbreath", loosesmoke = "shadow", lowstrings = "spikeytrident", lpcog1001 = "magnet",
        lpcog2001 = "magnet", lpcube001 = "magnet", lpcurvedpipe001 = "magnet", lpcurvedpipetall001 = "magnet", lplong = "magnet",
        lplong001 = "magnet", lpmisc2001 = "magnet", lpmisc2b001 = "magnet", lpmisc3001 = "magnet", lpmisc4001 = "magnet",
        lpnail001 = "magnet", lpnaildamaged001 = "magnet", lppipe001 = "magnet", lppipe1v2001 = "magnet", lppipe2v2001 = "magnet",
        lppipe3v2001 = "magnet", lppipecurvedv2001 = "magnet", lppipev2001 = "magnet", lpsaw001 = "magnet", lpsawdamaged001 = "magnet",
        lpscrew001 = "magnet", lpscrewdamaged001 = "magnet", lrslashinner = "spider", lrslashouter = "spider", lwindattach = "dragon",
        m1combo = "kitsune", m1groundslamfelku = "yeti", m1uppercutfelku = "yeti", magmadetail = "magma", magmagunx = "magmablaster",
        magnetaura1 = "magnet", magnetaura2 = "magnet", magnetaura3 = "magnet", magnetmodelo = "magnet", magnetmodelold = "magnet",
        mainmotor6d = "magnet", mainprojectile1 = "magnet", mainscale = "lightning", mainwindup = "musket", mammothpunt = "mammoth",
        meshesmagufloorcircle0021 = "magma", meshesmagufloorcircle0041 = "magma", meshestest2icosphere001 = "dragonbreath", meshestridentcircle0011 = "spikeytrident", meshestridentcircle0021 = "spikeytrident",
        meshtornados = "phoenix", meshwind = "kabucha", meteo3rout = "gravity", meteorbampremains = "gravity", meteorexplode = "gravity",
        meteorout = "gravity", metoerin = "gravity", middark = "hallowscythe", middleflame = "gas", middleleft = "kabucha",
        middleright = "kabucha", middlering = "light", midstar = "magmablaster", minicut = "gas", minicut2 = "gas",
        minionspin = "pain", minionstartimpact = "gas", minislashline = "curseddualkatana", minislashrotate = "curseddualkatana", mochibits = "spikeytrident",
        modeblue = "deathstep", mousebampdicator = "gravity", mouthoffset = "dragon", movementassets = "dragon", movewindred = "gravity",
        movewindup = "gravity", multicutspart = "gas", musictrails = "sound", musketx = "musket", needles = "blizzard",
        negativeburst = "godhuman", negativecore = "godhuman", neonbig = "magnet", neonembers = "curseddualkatana", neonmotor6d = "magnet",
        neonsmal = "magnet", newdaggerx = "control", newtex = "rumble", notesbeam = "sound", obisencelines = "gravity",
        objectcache = "yeti", octoarm1 = "refinedslingshot", octoarm2 = "refinedslingshot", octoarm3 = "refinedslingshot", octoarm4 = "refinedslingshot",
        octoarm5 = "refinedslingshot", octoarm6 = "refinedslingshot", octoarm7 = "refinedslingshot", octoarm8 = "refinedslingshot", orangepart = "sand",
        orbhelda1 = "lightning", orbhelda1olddd = "lightning", orbits = "dragon", orblines = "godhuman", orbmodel = "dragonstorm",
        orbpurpleouter = "gravity", orbshoot = "dragon", orbtrailmodel = "dragon", originalshoot = "dragontrident", outerattachment = "portal",
        outerb = "spider", outerimpact = "dualflintlock", outerrays = "portal", outershock = "skullguitar", outert = "spider",
        outside038 = "gravity", outter = "portal", outtermiddle = "portal", overimpact = "lightning", overlava = "magmablaster",
        overwind = "dualflintlock", painscreen = "pain", paint3 = "refinedslingshot", paintrail = "pain", paraboloid = "yeti",
        paritlcexta = "longsword", partic2leemitter = "dragonbreath", particlebox = "curseddualkatana", particlecontainer = "blizzard", particlefolder = "skullguitar",
        particlepart = "darkstep", particlespecs = "spider", passiveaura = "magnet", passivescraps = "magnet", patheticlittleboy = "dragon",
        patternblue = "pole1stform", patterndark1 = "pole1stform", peakaura = "magnet", pesadoexplosion = "sand", phase1old = "magnet",
        phase2b = "magnet", phase3b = "magnet", phaseattachment = "godhuman", phasehold = "pain", phaselines = "godhuman",
        phoenixboxfire = "phoenix", phoenixc = "phoenix", phoenixcirclefire = "phoenix", phoenixdash = "phoenix", phoenixexplosion = "phoenix",
        phoenixexplosion2 = "phoenix", phoenixflamedrip = "phoenix", phoenixhybridcontractwings = "phoenix", phoenixidle = "phoenix", phoenixv = "phoenix",
        phoenixx = "phoenix", phoenixz = "phoenix", physicalfruitmodules = "control", piercecone = "curseddualkatana", pikaflyeffect = "light",
        pipeaura = "magnet", plane002motor6d = "truetriplekatana", playerchargeup = "kabucha", playerwrapchain = "portal", poleexplosivecloud = "pole1stform",
        polelightningrain = "pole1stform", portalattach = "portal", portaleye = "portal", portaljump = "portal", portaljumptrail = "portal",
        portalmodel = "portal", portalsurround = "portal", portaltemplatec = "portal", postexplosionfire = "kabucha", powerup = "pain",
        preanimations = "control", preasure = "dragonstorm", preattachment = "rumble", prebackground = "sand", prechargeaura = "pain",
        preexplosion = "pain", preparedvfxclones = "magnet", primarysmoke = "smoke", projectile3 = "rocket", projectilearcsteel = "magnet",
        projectilebig = "bisento", projectilebreak = "musket", projectileburn = "rengoku", projectileold = "magnet", projectilering = "spikeytrident",
        projectilestart = "yama", projectilewhoosh = "skullguitar", pulldown = "gravity", pullimpact = "magnet", pulllines = "flame",
        pullradius = "portal", pullsphere = "flame", pullsphere2 = "flame", pulse2 = "skullguitar", pulsedistortbig = "gravity",
        pulseeffect = "buddha", punchendair = "godhuman", punches = "blade", purplefire = "flintlock", purpleslashes = "shadow",
        purplesmoke = "gravity", quakec = "quake", quakefist = "quake", quakesphere = "quake", quakev = "quake",
        quakex = "quake", quakez = "quake", radialdebris = "dough", rainbowspikes = "godhuman", rainorigin = "light",
        randlightning = "godhuman", randlightning2 = "godhuman", rayfinal = "magnet", raysin = "dragon", raysmall = "magnet",
        raysout = "dragon", raysthick = "buddha", raywaves = "spikeytrident", readysignal = "diamond", realisticburst = "gravity",
        redcolorcorrection = "pain", redcprojectiledrag = "kitsune", redcutscene = "kitsune", redembers = "kitsune", redfireshard = "magmablaster",
        redlava = "magmablaster", redm1arm = "kitsune", redm1bindableupdate = "kitsune", redm1combo = "kitsune", redorb = "kitsune",
        redseep = "magmablaster", redshine = "curseddualkatana", redsolid = "magmablaster", redwind = "curseddualkatana", reference2 = "dough",
        referenceog = "dough", refinedslingshotx = "refinedslingshot", refinedslingshotz = "refinedslingshot", rengokuskill1 = "rengoku", replicatebody = "dragon",
        returnaura = "blade", returnn = "rubber", rflight = "flame", rightarm001 = "magnet", rightb = "dragon",
        rightdriftattachment = "dough", rightenable = "dragonstorm", rightpart = "smoke", rightphoenixfoot = "phoenix", rightrocket = "magnet",
        rightrocketmotor6d = "magnet", rightshockwave = "godhuman", ring11l = "phoenix", ring11r = "phoenix", ring1fat = "spikeytrident",
        ring1l = "phoenix", ring1r = "phoenix", ring2fat = "spikeytrident", ringbeamimpact = "dragon", ringbeammodelo = "dragon",
        ringbeammodelo2 = "dragon", ringcloud = "gravity", ringin = "gravity", ringinblack = "gravity", ringsout = "gravity",
        ringweld = "magnet", ripple2 = "dragontrident", risingtrail = "dragon", rlslashinner = "spider", rlslashouter = "spider",
        rngrocks = "gravity", rockdebris = "longsword", rocketkick = "deathstep", rocketstartup = "rubber", rockmodule = "eagle",
        rockripple1 = "tiger", rocks14 = "longsword", rocksinner = "portal", rocksouter = "portal", rockspinner = "lightning",
        rocksx = "dough", rocksy = "dough", rootattach = "diamond", roothip = "shadow", rotatedattachment = "curseddualkatana",
        rotatepart = "lightning", rotatingbits1blue = "pole1stform", rotatingbits2blue = "pole1stform", roughshards = "kabucha", roundwind = "blizzard",
        rwindattach = "dragon", saddixvictim = "saishi", saddizheld = "saishi", saddizvictim = "saishi", sandboom = "sand",
        sandcircle = "sand", sandexplosion = "sand", sandflighteff = "sand", sandhand = "sand", sandhandleft = "sand",
        sandhandright = "sand", sandhold = "sand", sandrelease = "sand", sanic2 = "bisento", sanic3 = "bisento",
        scales1 = "dragonbreath", scales2 = "dragonbreath", scene1 = "control", scene2 = "control", scorchlayer = "dragon",
        scrap1 = "magnet", scrap2 = "magnet", scrap3 = "magnet", scrap4 = "magnet", scrapaura = "magnet",
        scrapmodela = "magnet", scrapmodela2 = "magnet", scrapmodela3 = "magnet", scrapparams = "magnet", screamaura = "ghost",
        screamscreeneffect = "ghost", screencolordc2 = "dragon", screencolordrac = "dragon", screencolordtec = "dragon", screencolordv2 = "dragon",
        screencolorgz = "gas", screencolorlc = "lightning", screencolorlc2 = "lightning", screencolorlv = "lightning", screencolorpv = "pain",
        screencolorpv2 = "pain", screentbm = "dough", seadragonfury = "dragontrident", secondaryflares = "dough", secondexplode = "longsword",
        secondfinalswipe = "phoenix", segmentfire = "dragon", segmentglint = "dragon", segmentsmotor6d = "magnet", selfdestruct = "bomb",
        selfweld = "bisento", setcameraattribute = "control", shadowxprojectile = "shadow", shapeshift = "dough", shards6 = "longsword",
        shardscolor1 = "gravity", shardscolordark = "gravity", shardscontrast6 = "longsword", shardsdark = "spikeytrident", shardsdown = "gravity",
        shardsflying = "spikeytrident", shardsflyingblue = "pole1stform", shardslight = "spikeytrident", shardspread = "dough", shardsup = "gravity",
        shardyyycolordark = "gravity", sharky = "sharkmankarate", sharpcrescent = "spikeytrident", sharpfire = "dragonstorm", sharpfire2 = "dragonstorm",
        sharppoint = "dualflintlock", sharprays = "dragon", sharpred = "magmablaster", sharpshared = "flintlock", shell1 = "darkdagger",
        shell2 = "darkdagger", shick1 = "sand", shiftcamera = "dough", shinepartawaken = "light", shisuizheld = "shizu",
        shisuizvictim = "shizu", shockexpl = "combat", shockpillar = "lightning", shocksquashed = "bomb", shockthick = "bomb",
        shockwave4 = "spikeytrident", shockwaveemit = "pain", shockwavefast = "love", shockwavefull = "dough", shockwavemain4 = "spikeytrident",
        shockwavemain5 = "spikeytrident", shockwaveold = "magnet", shockwaveparticles = "shadow", shockwaves2 = "ice", shockwavestart = "love",
        shockwavestart2 = "love", shockwavewind = "quake", shoot3 = "dough", shootcast = "dragontrident", shootfx = "gravity",
        shootimpactold = "magnet", shortcrescent = "longsword", shotgun106 = "diamond", shotgun11 = "diamond", shotgun111 = "diamond",
        shotgun1220 = "diamond", shotgun21 = "diamond", shotgun32 = "diamond", shotgun42 = "diamond", shotgun528 = "diamond",
        shotgun64 = "diamond", shotgun711 = "diamond", shotgun87 = "diamond", shotgun96 = "diamond", shotmodel = "dualflintlock",
        shotparticles = "bazooka", shrinktrail = "control", shuntedfree = "godhuman", sideimpact = "magnet", sidesshockwave = "dough",
        silverlegs = "godhuman", simpleelasticcatenary = "portal", singleembers = "dragon", singularbeam = "pain", sizegraph2 = "gravity",
        skill1projectile = "trident", skill2air = "dragontrident", skill2dash = "rengoku", skill2projectileslashes = "rengoku", skill2pushandslash = "rengoku",
        skill2victimburn = "rengoku", skill2whirlpool = "dragontrident", skillxheld = "bisento", skullexplosion = "skullguitar", skulljaw = "skullguitar",
        skulltop = "skullguitar", slam1028 = "diamond", slam11 = "diamond", slam113 = "diamond", slam124 = "diamond",
        slam1315 = "diamond", slam146 = "diamond", slam151 = "diamond", slam161 = "diamond", slam227 = "diamond",
        slam327 = "diamond", slam412 = "diamond", slam56 = "diamond", slam66 = "diamond", slam736 = "diamond",
        slam820 = "diamond", slam92 = "diamond", slamimpact = "magnet", slashexplosion = "godhuman", slashforwarrd = "longsword",
        slashline = "curseddualkatana", slashlong = "dragon", slashmodel2 = "dragon", slashpartdark = "godhuman", slashparticlepart = "shadow",
        slashpartleft = "godhuman", slashpath = "control", slashsplash = "control", slashswirl = "longsword", slashthingcolor = "gravity",
        slashv1 = "darkblade", slashv2 = "darkblade", slashv3 = "darkblade", slashvictim = "longsword", smallerimpact = "flintlock",
        smallerprojectile = "flintlock", smallfiretrail = "flintlock", smallgrabtrail = "gas", smalllines = "rubber", smallorb = "dragonstorm",
        smallring = "darkstep", smallslash = "soulcane", smallspinny = "flame", smallspintrail = "dragon", smallstabs = "tushita",
        smallstar = "flintlock", smallwave = "ice", smallwind = "rubber", smokebig = "gravity", smokeblobs = "dough",
        smokein = "gravity", smokeloose = "shadow", smokepath = "dough", smokeup5 = "longsword", sniperparticle = "spider",
        snowbasic = "blizzard", snowcloud = "blizzard", snowclouds = "blizzard", snowdot = "blizzard", snowdustwave = "blizzard",
        snowspin = "blizzard", snowtrailpart = "blizzard", softlines = "godhuman", softrays = "dragon", soulbeam = "soulcane",
        soulguitarxflipbook = "skullguitar", soundcskill = "sound", soundcskillv2 = "sound", soundshield = "sound", spaceatmosphere = "portal",
        spaceskybox = "portal", sparkfx = "shadow", sparkle2 = "blizzard", sparks1 = "blizzard", sparksimpact = "dragon",
        sparkup = "bomb", spasmenemy = "saishi", spawnparticles = "spider", specslonger = "flail", spherecrack = "dragon",
        sphereexplosion = "dragon", sphereexplosion2 = "dragon", spherering = "dragon", sphereslicesv1 = "darkblade", sphereslicesv2 = "darkblade",
        sphereslicesv3 = "darkblade", spikeblack = "ironmace", spikeburst = "godhuman", spikedark = "godhuman", spikefire = "magma",
        spikelight = "godhuman", spikespin = "spike", spikesummon = "spike", spikesweld = "refinedslingshot", spikeyshard = "dualflintlock",
        spikeytridentgrip = "spikeytrident", spikyflares = "dough", spikywave = "dough", spinaura = "magnet", spinbig = "gravity",
        spine002 = "flail", spinmesh1 = "yama", spinmesh2 = "yama", spinmodel = "blade", spinningwaves = "portal",
        spinrock = "lightning", spinshockwave = "dough", spinslash1old = "magnet", spinslashmodel = "magnet", spinslashmodel2 = "magnet",
        spinsmoke = "flail", spinwind2 = "gravity", spiralbeams = "yeti", spiralbeams2 = "yeti", splash4 = "dragontrident",
        splashstar = "dragon", splashstar2 = "dragon", splat1 = "refinedslingshot", splat3 = "refinedslingshot", spoke2 = "dough",
        spoke3 = "dough", springknock = "spring", springleap = "spring", spriteparticle = "dough", square2 = "darkstep",
        squashshard = "rubber", stage1swipe = "gravity", stageeffects = "portal", stagefloor1 = "gravity", stagefloor2 = "gravity",
        stagefloor3 = "gravity", stagepart = "portal", standard2 = "dough", staraura = "dragontalon", starbg = "dragon",
        starcolorbig = "light", stardust = "dragonstorm", staremit = "dragonstorm", starexplosion = "dragon", starexplosionbig = "dragon",
        starexplosionsmall = "dragon", starimpact = "magnet", starinner = "light", starorb = "dragon", starorbmodel = "dragon",
        starslinger = "dragonstorm", starssplit = "dragonstorm", starstartimpact = "dragon", starstartimpactsmall = "dragon", startbeammodel = "pain",
        starthin = "light", startimpact0 = "lightning", startimpact1 = "lightning", startparticles = "magmablaster", startstar = "dragonstorm",
        startstars1 = "magnet", startstartimpact = "dragon", startupplayfirst = "spider", stepback = "control", stepimpact = "magnet",
        straightdisperseaura = "pain", straightshock = "spikeytrident", streakflames = "dragon", stretchblack = "flail", stringflighthand = "spider",
        strinhold = "spider", stronghit = "dough", structuremeter = "control", suckin = "flame", sucksparks = "flame",
        suctionfire = "dragon", suctionwave = "shadow", summonheart = "love", suncloud = "spirit", sunlightburst = "dragon",
        sunrays = "light", supercharge = "dragon", superdashready = "yeti", superglow = "portal", swipesignal1 = "gravity",
        swirl1 = "phoenix", swirl3d = "dough", swirlin = "gravity", swirlsc = "tiger", swirlsx = "tiger",
        swirlsz = "gravity", sworddisableeffect = "magnet", swordexplode = "light", swordfx = "gravityblade", swordoutput = "longsword",
        tallspoke = "dough", talonscube = "phoenix", tatterringin = "dragon", tentacles = "dough", texture1 = "magnet",
        texture3 = "magnet", texture4 = "magnet", texture5 = "magnet", texture6 = "magnet", thinblue = "godhuman",
        thinwind = "dough", throwimpactmodel = "pain", throwrocks = "yeti", throwtarget = "dough", thunderimpact = "lightning",
        tier1arcsteel = "magnet", tier1aura = "magnet", tier1auraold = "magnet", tier2arcsteel = "magnet", tier2aura = "magnet",
        tier3arcsteel = "magnet", tier3aura = "magnet", tier3auraside = "magnet", toonlightningstatic = "love", toplayer = "portal",
        topleftcorner = "spider", toprightcorner = "spider", topring = "light", tornado1 = "sand", tornadoelectrons = "phoenix",
        tornadosound = "phoenix", tornadotrails = "truetriplekatana", tornadotrails2 = "truetriplekatana", torturingpulse = "pain", trailattach = "magma",
        trailbody = "darkstep", traileffectbig = "pain", trailing1 = "diamond", trailing2 = "diamond", trailing3 = "diamond",
        trailing4 = "diamond", trailinner = "darkdagger", trailog = "dough", trailouter = "darkdagger", transfloorfire = "tiger",
        travelring = "shadow", travelshockwave = "pain", travelslash = "phoenix", tripleslash = "saber", tsunamifx = "quake",
        ttrail = "spider", twinklebg = "dragon", underwind = "dualflintlock", unpackasdirectory = "advancedcombat", untransformedz1schargeupfelku = "yeti",
        upleft = "kabucha", upmiddle = "kabucha", upperarc = "dragon", upperjaw = "dragonstorm", upperlegl = "phoenix",
        upperlegr = "phoenix", upslash = "rengoku", upwardssmoke = "smoke", varenadimension = "portal", vcharge = "sound",
        vcombo = "eagle", vconductorblackhole = "sound", vconductorexplode = "sound", vconductorminiexplode = "sound", vconductorplasma = "sound",
        vconductorswipe = "sound", vcutscene = "control", verticallightning = "curseddualkatana", vfxhandle = "spikeytrident", vfxpool = "magnet",
        vialsmall = "magnet", vialtall = "magnet", vibrations = "pain", vibrationsleft = "pain", victimhot = "magma",
        victimhot2 = "magma", vineexplosion = "longsword", vlaunchprojectile = "sound", vlightlaser = "light", vloaddimension = "portal",
        vnormal = "control", vorbitingprojectiles = "sound", vortexback = "gravity", vortexwind = "gravity", vportal = "portal",
        vsuckedin = "portal", vtouch = "creation", vtrail = "portal", vwindup = "light", waitforhiddenaim = "sharkmankarate",
        wallcollision = "dragon", waterball = "waterkungfu", waterbullet = "waterkungfu", waterfallbasin3123 = "darkstep", waterfallbasinat1 = "darkstep",
        waterfallbasinat2 = "darkstep", waterfallbasinstuff = "darkstep", waterfx = "quake", waveleft = "spikeytrident", waveright = "spikeytrident",
        wavering = "smoke", waximpactlfip = "longsword", waxshards = "longsword", waxysmoke = "longsword", weightplayer = "longsword",
        weirdidkcolor = "gravity", wh1itelines = "spider", whiptarget = "dough", whirl1 = "blade", whirl2 = "blade",
        whitebackround = "kabucha", whiteblow = "smoke", whitecrescentsshort = "longsword", whitedisolve = "kabucha", whiteimpactgradient = "longsword",
        whitelong = "longsword", whiter = "magma", whiteshards = "longsword", whitesharp = "kabucha", whiteslam = "smoke",
        whiteslash = "gas", whiteswirlingwind = "smoke", whitevine = "smoke", widefire = "gas", widnpartic = "spider",
        windaura = "dragon", windauramodel = "dragon", windball2 = "tiger", windballfire = "tiger", windbeam1 = "portal",
        windbeam2 = "portal", windbeam3 = "portal", windbeamtrail = "portal", windcrescent = "dragon", windcylinder = "quake",
        windfragment = "dragon", windparts = "buddha", windsaucer = "shadow", windstuff = "longsword", windunlocked = "flame",
        windupexplosion = "musket", windwhite = "gravity", windy2 = "combat", wings004 = "phoenix", wings004motor6d = "phoenix",
        wings005 = "phoenix", wings005motor6d = "phoenix", wingsmotor6d = "phoenix", wtornado = "phoenix", xarrow = "musket",
        xattack = "longsword", xattract = "magnet", xattractheld = "magnet", xblasts = "bazooka", xbombs = "cannon",
        xbullet = "flintlock", xcharged = "lightning", xchargeup = "skullguitar", xcoffin = "sand", xdamage = "portal",
        xdragon = "kabucha", xgattling = "bizarrerevolver", xoutside = "control", xrainimpact = "love", xrainprojectile = "love",
        xrainradiusvisual = "love", xrockrise = "gravity", xshoot = "magma", xskyimpact = "love", xskyprojectile = "love",
        xsmoke = "acidumrifle", xsoulorb = "skullguitar", xthrow1 = "yeti", xthrow2 = "yeti", xtransformed = "kitsune",
        xworldchain = "portal", xworldparticles = "portal", yamaskill1 = "yama", yamaskill2 = "yama", yatamirror = "light",
        yatamirrorcharge = "light", yellowflames = "phoenix", yellowflamesmotor6d = "phoenix", yellowlava = "magmablaster", yellowsolid = "magmablaster",
        z1schargeupfelku = "yeti", zattract = "magnet", zattractheld = "magnet", zawakened = "tiger", zchain = "cannon",
        zcharged = "lightning", zchargeparticles = "shadow", zchase = "lightning", zexplosion = "skullguitar", zfierybullet = "leopard",
        zfirebullet = "tiger", zfirecharge = "tiger", zfirechargered = "tiger", zfirechargeredkick = "tiger", zigzagdash = "kitsune",
        zpossess = "shadow", zpossesserupt = "shadow", zprojectile = "love", zpunchhit = "portal", zredheldboss = "yeti",
        zredheldfelku = "yeti", zredtapfelku = "yeti", zredtapshockwave = "yeti", zshards = "flintlock", zshoot = "magma",
        zswipe = "sound", ztransformedhit = "kitsune", ztravel = "longsword",
    },
    selected = { Sword = {}, Gun = {}, Fruit = {}, Melee = {}, Race = {} },
    adjust = { Sword = {}, Gun = {}, Fruit = {}, Melee = {}, Race = {} },
    recent = {},
    hsv = {},
    activeKey = { Sword = "sharkanchor", Gun = "skullguitar", Fruit = "dragon", Melee = "dragontalon", Race = "draco" },
    displayNames = {},
    lastCastKey = {}
}

local function normalizeWeaponKey(rawName)
    if type(rawName) ~= "string" or rawName == "" then
        return ""
    end
    local low = rawName:lower():gsub("^plastic%s+", "")
    -- Xử lý dạng tên trái lặp như "Dough-Dough", "Dragon-Dragon"
    local a, b = low:match("^([%w%-%s]+)%-([%w%-%s]+)$")
    if a and a == b then
        low = a
    end
    -- Kiểm tra alias trực tiếp trước khi cắt hậu tố VFXColor (vd: LeopardFruitVFXColor -> tiger)
    local preKey = low:gsub("[^%w]+", "")
    if weaponCfg.aliases[preKey] then
        return weaponCfg.aliases[preKey]
    end
    -- Bỏ hậu tố VFXColor / FruitVFXColor
    low = low:gsub("fruitvfxcolors?$", ""):gsub("vfxcolors?$", "")
    -- Giữ riêng Pole (1st Form) và Pole (2nd Form), bỏ ngoặc (East)/(West) của Dragon
    local formNum = low:match("%((%d+)[a-z]*%s*form%)")
    low = low:gsub("%b()", "")
    if formNum then
        low = low .. formNum .. "form"
    end
    local key = low:gsub("[^%w]+", "")
    key = key:gsub("^pole1form$", "pole1stform"):gsub("^pole2form$", "pole2ndform")
    if weaponCfg.aliases[key] then
        return weaponCfg.aliases[key]
    end
    return key
end

for _, cat in ipairs(WEAPON_ORDER) do
    local list = weaponCfg.catalog[cat]
    if list then
        for _, disp in ipairs(list) do
            local k = normalizeWeaponKey(disp)
            if k ~= "" then
                weaponCfg.displayNames[cat .. "::" .. k] = disp
            end
        end
    end
end

local function getLocalPlayerRaceKey()
    local ok, val = pcall(function()
        local data = LocalPlayer:FindFirstChild("Data")
        local r = data and data:FindFirstChild("Race")
        return r and tostring(r.Value) or nil
    end)
    if ok and type(val) == "string" and val ~= "" then
        local k = normalizeWeaponKey(val)
        if k ~= "" then
            return k, val
        end
    end
    return nil, nil
end

local function isLocalRaceV4Active()
    local ch = LocalPlayer.Character
    if not ch then
        return false
    end
    local rt = ch:FindFirstChild("RaceTransformed")
    if rt and rt:IsA("BoolValue") then
        return rt.Value == true
    end
    return false
end

local function registerWeaponDisplay(cat, rawName)
    if not (cat and type(rawName) == "string" and rawName ~= "") then
        return ""
    end
    local k = normalizeWeaponKey(rawName)
    if k ~= "" and not weaponCfg.displayNames[cat .. "::" .. k] then
        weaponCfg.displayNames[cat .. "::" .. k] = rawName
    end
    return k
end

local function getWeaponDisplayName(cat, wKey)
    if not (cat and wKey and wKey ~= "") then
        return WEAPON_LABELS[cat] or tostring(cat or "")
    end
    return weaponCfg.displayNames[cat .. "::" .. wKey] or wKey
end

local function getActiveWeaponKey(cat)
    if not cat then
        return nil
    end
    local k = weaponCfg.activeKey[cat]
    if type(k) == "string" and k ~= "" then
        return k
    end
    if cat == "Race" then
        local rk = getLocalPlayerRaceKey()
        if rk then
            weaponCfg.activeKey.Race = rk
            return rk
        end
    end
    local list = weaponCfg.catalog[cat]
    if list and list[1] then
        local fk = normalizeWeaponKey(list[1])
        weaponCfg.activeKey[cat] = fk
        return fk
    end
    return nil
end

local function resolveTargetWeaponKey(cat, rawKey)
    if not cat then
        return nil
    end
    if type(rawKey) == "string" and rawKey ~= "" then
        return normalizeWeaponKey(rawKey)
    end
    if cat == "Race" then
        local rk = getLocalPlayerRaceKey()
        if rk then
            return rk
        end
    end
    local char = LocalPlayer.Character
    local eqTool = char and char:FindFirstChildOfClass("Tool") or nil
    if eqTool and eqTool.ToolTip ~= "Wear" then
        local wType = eqTool:GetAttribute("WeaponType")
        local eqCat = (wType == "Sword" or eqTool.ToolTip == "Sword") and "Sword"
            or ((wType == "Gun" or eqTool.ToolTip == "Gun") and "Gun")
            or ((wType == "Demon Fruit" or eqTool.ToolTip == "Blox Fruit") and "Fruit")
            or ((wType == "Melee" or eqTool.ToolTip == "Melee") and "Melee")
            or nil
        if eqCat == cat then
            return registerWeaponDisplay(cat, eqTool.Name)
        end
    end
    if weaponCfg.lastCastKey[cat] then
        return weaponCfg.lastCastKey[cat]
    end
    return getActiveWeaponKey(cat)
end

local function getSelectedSkinFor(cat, rawKey)
    if not cat then
        return nil
    end
    local tbl = weaponCfg.selected[cat]
    if not tbl then
        return nil
    end
    local wk = resolveTargetWeaponKey(cat, rawKey)
    if wk and wk ~= "" then
        local v = tbl[wk]
        if v == false then
            return nil
        end
        return v
    end
    return nil
end

local fxOwner = {}

local function setSelectedSkinFor(cat, rawKey, themeOrNil)
    if not cat then
        return
    end
    local tbl = weaponCfg.selected[cat]
    if not tbl then
        tbl = {}
        weaponCfg.selected[cat] = tbl
    end
    local wk = (type(rawKey) == "string" and rawKey ~= "") and normalizeWeaponKey(rawKey) or getActiveWeaponKey(cat)
    if wk and wk ~= "" then
        tbl[wk] = themeOrNil or false
    end
    if fxOwner and fxOwner.onSkinColorChanged then
        pcall(fxOwner.onSkinColorChanged, cat, wk, themeOrNil)
    end
end

local function getWeaponAdjustFor(cat, rawKey)
    if not cat then
        return { brightness = 0, contrast = 1 }
    end
    local tbl = weaponCfg.adjust[cat]
    if not tbl then
        tbl = {}
        weaponCfg.adjust[cat] = tbl
    end
    local wk = resolveTargetWeaponKey(cat, rawKey)
    if wk and wk ~= "" then
        local adj = tbl[wk]
        if not adj then
            adj = { brightness = 0, contrast = 1 }
            tbl[wk] = adj
        end
        return adj
    end
    return weaponAdjust[cat] or { brightness = 0, contrast = 1 }
end

local function getRecentKey(cat, rawKey)
    local wk = (type(rawKey) == "string" and rawKey ~= "") and normalizeWeaponKey(rawKey) or getActiveWeaponKey(cat)
    return tostring(cat or "") .. "::" .. tostring(wk or "")
end

local function getCustomHSVFor(cat, rawKey)
    local rk = getRecentKey(cat, rawKey)
    local h = weaponCfg.hsv[rk]
    if not h then
        local def = DEFAULT_FRUIT_TRIADS[1]
        local triad = { def.primary, def.secondary, def.accent }
        h = {}
        for i = 1, 3 do
            local hh, ss, vv = triad[i]:ToHSV()
            h[i] = { h = hh, s = ss, v = vv }
        end
        weaponCfg.hsv[rk] = h
    end
    return h
end

local customHSV = {}
do
    local def = DEFAULT_FRUIT_TRIADS[1]
    local triad = { def.primary, def.secondary, def.accent }
    for cat in pairs(WEAPON_LABELS) do
        customHSV[cat] = {}
        for i = 1, 3 do
            local h, s, v = triad[i]:ToHSV()
            customHSV[cat][i] = { h = h, s = s, v = v }
        end
    end
end

local lastCategoryTriggerClock = {}
local effectPrefixToCategory = {}
local compiledCache = {}
local MAX_SAVED_PALETTES = 8
local recentCustomPalettes = {}
local savedCustomPalettes = {}
local savedVFXDefaults = setmetatable({}, { __mode = "k" })

local coloredObjects = setmetatable({}, { __mode = "k" })
local enhancedParts = setmetatable({}, { __mode = "k" })
local pooledParts = setmetatable({}, { __mode = "k" })
local pooledPartOwnerCat = setmetatable({}, { __mode = "k" })
local instColorRole = setmetatable({}, { __mode = "k" })
local origFxBrightness = setmetatable({}, { __mode = "k" })
local origFxLightEmission = setmetatable({}, { __mode = "k" })
local origCCBrightness = setmetatable({}, { __mode = "k" })
local savedOrigToolVfx = setmetatable({}, { __mode = "k" })

local function snapshotOrigVfxProps(inst)
    if not inst or savedOrigToolVfx[inst] ~= nil then
        return
    end
    local snap = {}
    if inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") then
        snap.Color = inst.Color
        snap.LightEmission = inst.LightEmission
        snap.Brightness = inst.Brightness
    elseif inst:IsA("Fire") then
        snap.Color = inst.Color
        snap.SecondaryColor = inst.SecondaryColor
    elseif inst:IsA("Light") then
        snap.Color = inst.Color
        snap.Brightness = inst.Brightness
    elseif inst:IsA("BasePart") then
        snap.Color = inst.Color
        snap.Material = inst.Material
    else
        return
    end
    savedOrigToolVfx[inst] = snap
end

local function restoreOrigVfxProps(inst)
    local snap = savedOrigToolVfx[inst]
    if not (inst and inst.Parent and snap) then
        return
    end
    pcall(function()
        if snap.Color ~= nil then
            inst.Color = snap.Color
        end
        if snap.SecondaryColor ~= nil then
            inst.SecondaryColor = snap.SecondaryColor
        end
        if snap.LightEmission ~= nil then
            inst.LightEmission = snap.LightEmission
        end
        if snap.Brightness ~= nil then
            inst.Brightness = snap.Brightness
        end
        if snap.Material ~= nil then
            inst.Material = snap.Material
        end
    end)
    coloredObjects[inst] = nil
end

local connections = {}
local connRefs = {
    charDesc = nil,
    healthChanged = nil,
    cameraDesc = nil,
    toolActivated = nil,
    hookedTool = nil,
    backpackAdd = nil,
    backpackRem = nil
}

local function trackConn(conn)
    if conn then
        connections[#connections + 1] = conn
    end
    return conn
end

task.spawn(function()
    local gMod = ReplicatedStorage:WaitForChild("Global", 8)
    if gMod then
        local ok, tbl = pcall(require, gMod)
        if ok and type(tbl) == "table" then
            state.globalState = tbl
        end
    end
end)

-- ============================================================================
-- HÀM XỬ LÝ MÀU & LƯU TRỮ PALETTE
-- ============================================================================
local function getSlotColor(cat, slotIdx)
    local hsv = getCustomHSVFor(cat, getActiveWeaponKey(cat))[slotIdx]
    return Color3.fromHSV(hsv.h, hsv.s, hsv.v)
end

local function colorTo255String(c)
    return string.format("%d, %d, %d", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5))
end

local function colorToHexString(c)
    return string.format("#%02X%02X%02X", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5))
end

local function parseSingleHashHex(tok)
    if type(tok) ~= "string" then
        return nil
    end
    local hex6 = tok:match("^#([%x][%x][%x][%x][%x][%x])$")
    if hex6 then
        local r = tonumber(hex6:sub(1, 2), 16)
        local g = tonumber(hex6:sub(3, 4), 16)
        local b = tonumber(hex6:sub(5, 6), 16)
        if r and g and b then
            return Color3.fromRGB(r, g, b)
        end
        return nil
    end
    local hex3 = tok:match("^#([%x][%x][%x])$")
    if hex3 then
        local r = tonumber(hex3:sub(1, 1) .. hex3:sub(1, 1), 16)
        local g = tonumber(hex3:sub(2, 2) .. hex3:sub(2, 2), 16)
        local b = tonumber(hex3:sub(3, 3) .. hex3:sub(3, 3), 16)
        if r and g and b then
            return Color3.fromRGB(r, g, b)
        end
    end
    return nil
end

local function parseHashHexInput(rawText)
    if type(rawText) ~= "string" then
        return nil
    end
    local parsed = {}
    for tok in rawText:gmatch("[^%s,;]+") do
        local col = parseSingleHashHex(tok)
        if not col then
            return nil
        end
        parsed[#parsed + 1] = col
        if #parsed > 3 then
            return nil
        end
    end
    if #parsed == 1 or #parsed == 3 then
        return parsed
    end
    return nil
end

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

local function _buildCustomTheme(cat)
    return {
        id = "custom_" .. cat,
        isCustom = true,
        name = "Mix 3 Màu (" .. WEAPON_LABELS[cat] .. ")",
        primary = getSlotColor(cat, 1),
        secondary = getSlotColor(cat, 2),
        accent = getSlotColor(cat, 3)
    }
end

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
        local savedOut = table.create(#savedCustomPalettes)
        for i = 1, #savedCustomPalettes do
            local p = savedCustomPalettes[i]
            savedOut[i] = {
                id = p.id,
                name = p.name,
                c1 = colorToBytes(p.primary),
                c2 = colorToBytes(p.secondary),
                c3 = colorToBytes(p.accent)
            }
        end
        local function encodeThemeEntry(cat, cur)
            if cur == nil or cur == false then
                return { kind = "default" }
            elseif cur.isRecentCustom or cur.isCustom then
                return { kind = "recent" }
            elseif cur.isSavedCustom then
                return { kind = "saved", id = cur.id, name = cur.name }
            else
                local presetIdx = nil
                local pList = PALETTES[cat]
                if pList then
                    for idx, item in ipairs(pList) do
                        if item == cur or (cur.id and item.id == cur.id) or item.name == cur.name then
                            presetIdx = idx
                            break
                        end
                    end
                end
                return { kind = "preset", id = cur.id, name = cur.name, index = presetIdx }
            end
        end

        local weaponSelectedOut = {}
        local weaponAdjustOut = {}
        local activeWeaponOut = {}
        for _, cat in ipairs(WEAPON_ORDER) do
            activeWeaponOut[cat] = weaponCfg.activeKey[cat]
            local selCat = {}
            local srcSel = weaponCfg.selected[cat]
            if srcSel then
                for wKey, cur in pairs(srcSel) do
                    selCat[wKey] = encodeThemeEntry(cat, cur)
                end
            end
            weaponSelectedOut[cat] = selCat

            local adjCat = {}
            local srcAdj = weaponCfg.adjust[cat]
            if srcAdj then
                for wKey, adj in pairs(srcAdj) do
                    if adj and ((adj.brightness or 0) ~= 0 or (adj.contrast or 1) ~= 1) then
                        adjCat[wKey] = { b = adj.brightness or 0, c = adj.contrast or 1 }
                    end
                end
            end
            weaponAdjustOut[cat] = adjCat
        end
        local recentByWeaponOut = {}
        for rk, rp in pairs(weaponCfg.recent) do
            if rp then
                recentByWeaponOut[rk] = {
                    c1 = colorToBytes(rp.primary),
                    c2 = colorToBytes(rp.secondary),
                    c3 = colorToBytes(rp.accent)
                }
            end
        end
        local payload = {
            version = 16,
            saved = savedOut,
            weaponSelected = weaponSelectedOut,
            weaponAdjust = weaponAdjustOut,
            recentByWeapon = recentByWeaponOut,
            activeWeapon = activeWeaponOut
        }
        local ok, encoded = pcall(function()
            return HttpService:JSONEncode(payload)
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
        table.clear(recentCustomPalettes)
        if type(decoded.recentByCat) == "table" then
            for _, cat in ipairs(WEAPON_ORDER) do
                local rc = decoded.recentByCat[cat]
                if type(rc) == "table" then
                    recentCustomPalettes[cat] = {
                        id = "recent_custom_" .. cat,
                        isRecentCustom = true,
                        name = "Gần nhất (" .. WEAPON_LABELS[cat] .. ")",
                        primary = bytesToColor(rc.c1, Color3.fromRGB(220, 45, 55)),
                        secondary = bytesToColor(rc.c2, Color3.fromRGB(255, 255, 255)),
                        accent = bytesToColor(rc.c3, Color3.fromRGB(255, 110, 60))
                    }
                end
            end
        elseif type(decoded.recent) == "table" then
            -- Tương thích ngược với file lưu cũ
            for _, cat in ipairs(WEAPON_ORDER) do
                recentCustomPalettes[cat] = {
                    id = "recent_custom_" .. cat,
                    isRecentCustom = true,
                    name = "Gần nhất (" .. WEAPON_LABELS[cat] .. ")",
                    primary = bytesToColor(decoded.recent.c1, Color3.fromRGB(220, 45, 55)),
                    secondary = bytesToColor(decoded.recent.c2, Color3.fromRGB(255, 255, 255)),
                    accent = bytesToColor(decoded.recent.c3, Color3.fromRGB(255, 110, 60))
                }
            end
        end
        local savedSrc = (type(decoded.saved) == "table") and decoded.saved or decoded
        local seenNames = {}
        for _, item in ipairs(savedSrc) do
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
                    savedCustomPalettes[#savedCustomPalettes + 1] = {
                        id = id,
                        isSavedCustom = true,
                        name = name,
                        primary = bytesToColor(item.c1, Color3.fromRGB(220, 45, 55)),
                        secondary = bytesToColor(item.c2, Color3.fromRGB(255, 255, 255)),
                        accent = bytesToColor(item.c3, Color3.fromRGB(255, 110, 60))
                    }
                end
            end
        end
        while #savedCustomPalettes > MAX_SAVED_PALETTES do
            table.remove(savedCustomPalettes, 1)
        end
        table.clear(weaponCfg.recent)
        if type(decoded.recentByWeapon) == "table" then
            for rk, rc in pairs(decoded.recentByWeapon) do
                if type(rk) == "string" and type(rc) == "table" then
                    local cPart, wPart = rk:match("^([^:]+)::(.+)$")
                    local disp = (cPart and wPart) and getWeaponDisplayName(cPart, wPart) or rk
                    weaponCfg.recent[rk] = {
                        id = "recent_custom_" .. rk,
                        isRecentCustom = true,
                        name = "Gần nhất (" .. disp .. ")",
                        primary = bytesToColor(rc.c1, Color3.fromRGB(220, 45, 55)),
                        secondary = bytesToColor(rc.c2, Color3.fromRGB(255, 255, 255)),
                        accent = bytesToColor(rc.c3, Color3.fromRGB(255, 110, 60))
                    }
                end
            end
        end
        if type(decoded.activeWeapon) == "table" then
            for _, cat in ipairs(WEAPON_ORDER) do
                if type(decoded.activeWeapon[cat]) == "string" and decoded.activeWeapon[cat] ~= "" then
                    weaponCfg.activeKey[cat] = normalizeWeaponKey(decoded.activeWeapon[cat])
                end
            end
        end
        if type(decoded.weaponAdjust) == "table" then
            for _, cat in ipairs(WEAPON_ORDER) do
                local adjCat = decoded.weaponAdjust[cat]
                if type(adjCat) == "table" then
                    weaponCfg.adjust[cat] = weaponCfg.adjust[cat] or {}
                    for wKey, a in pairs(adjCat) do
                        if type(wKey) == "string" and type(a) == "table" then
                            local nk = normalizeWeaponKey(wKey)
                            weaponCfg.adjust[cat][nk] = {
                                brightness = type(a.b) == "number" and math.clamp(a.b, -0.75, 0.75) or 0,
                                contrast = type(a.c) == "number" and math.clamp(a.c, 0.40, 2.20) or 1
                            }
                        end
                    end
                end
            end
        end

        local function decodeThemeEntry(cat, wKey, sel)
            if type(sel) ~= "table" or sel.kind == "default" then
                return false
            elseif sel.kind == "recent" then
                local rk = cat .. "::" .. wKey
                local rp = weaponCfg.recent[rk] or recentCustomPalettes[cat]
                if rp then
                    local hsv = getCustomHSVFor(cat, wKey)
                    local slots = { rp.primary, rp.secondary, rp.accent }
                    for idx = 1, 3 do
                        local h, s, v = slots[idx]:ToHSV()
                        hsv[idx] = { h = h, s = s, v = v }
                    end
                    return rp
                end
                return false
            elseif sel.kind == "saved" then
                for _, sp in ipairs(savedCustomPalettes) do
                    if (sel.id and sp.id == sel.id) or (sel.name and sp.name == sel.name) then
                        local hsv = getCustomHSVFor(cat, wKey)
                        local slots = { sp.primary, sp.secondary, sp.accent }
                        for idx = 1, 3 do
                            local h, s, v = slots[idx]:ToHSV()
                            hsv[idx] = { h = h, s = s, v = v }
                        end
                        return sp
                    end
                end
                return false
            elseif sel.kind == "preset" then
                local pList = PALETTES[cat]
                if pList then
                    for _, item in ipairs(pList) do
                        if (sel.id and item.id == sel.id) or (sel.name and item.name == sel.name) then
                            return item
                        end
                    end
                    if type(sel.index) == "number" and pList[sel.index] then
                        return pList[sel.index]
                    end
                end
                return false
            end
            return false
        end

        if type(decoded.weaponSelected) == "table" then
            for _, cat in ipairs(WEAPON_ORDER) do
                local selCat = decoded.weaponSelected[cat]
                if type(selCat) == "table" then
                    weaponCfg.selected[cat] = weaponCfg.selected[cat] or {}
                    for wKey, sel in pairs(selCat) do
                        if type(wKey) == "string" and wKey ~= "" then
                            local nk = normalizeWeaponKey(wKey)
                            weaponCfg.selected[cat][nk] = decodeThemeEntry(cat, nk, sel)
                        end
                    end
                end
            end
        end
    end

    function paletteStore.saveState()
        return persistPalettes()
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
        while #savedCustomPalettes >= MAX_SAVED_PALETTES do
            local evicted = table.remove(savedCustomPalettes, 1)
            if evicted then
                invalidateCompiledForId(evicted.id)
                for cat, cur in pairs(selectedSkins) do
                    if cur and cur.id == evicted.id then
                        selectedSkins[cat] = nil
                    end
                end
                for _, tbl in pairs(weaponCfg.selected) do
                    for wk, cur in pairs(tbl) do
                        if cur and cur.id == evicted.id then
                            tbl[wk] = false
                        end
                    end
                end
            end
        end
        savedCustomPalettes[#savedCustomPalettes + 1] = entry
        persistPalettes()
        return entry, false
    end

    function paletteStore.setRecent(cat, c1, c2, c3, skipPersist, wKey)
        local key = cat or state.activeTab or "Sword"
        local wk = (type(wKey) == "string" and wKey ~= "") and normalizeWeaponKey(wKey) or getActiveWeaponKey(key)
        local rk = key .. "::" .. tostring(wk or "")
        local rid = "recent_custom_" .. rk
        local disp = getWeaponDisplayName(key, wk)
        local rp = weaponCfg.recent[rk]
        if not rp then
            rp = {
                id = rid,
                isRecentCustom = true,
                name = "Gần nhất (" .. disp .. ")",
                primary = c1,
                secondary = c2,
                accent = c3
            }
            weaponCfg.recent[rk] = rp
        else
            rp.primary = c1
            rp.secondary = c2
            rp.accent = c3
        end
        recentCustomPalettes[key] = rp
        invalidateCompiledForId(rid)
        if not skipPersist then
            persistPalettes()
        end
        return rp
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
        for _, tbl in pairs(weaponCfg.selected) do
            for wk, cur in pairs(tbl) do
                if cur and cur.id == themeId then
                    tbl[wk] = false
                end
            end
        end
        persistPalettes()
        return true
    end

    paletteStore.load()
end

local function getCompiledSkin(theme, cat, wKey)
    if not theme or theme == false then
        return nil
    end
    local resolvedKey = cat and resolveTargetWeaponKey(cat, wKey) or nil
    local adj = cat and getWeaponAdjustFor(cat, resolvedKey) or nil
    local b = adj and adj.brightness or 0
    local c = adj and adj.contrast or 1
    local cacheKey = (cat or "Any") .. "::" .. (resolvedKey or "Any") .. "::" .. theme.id
    local entry = compiledCache[cacheKey]
    if not entry
        or entry.brightness ~= b
        or entry.contrast ~= c
        or ((theme.isCustom or theme.isRecentCustom) and (entry.rawPrimary ~= theme.primary or entry.rawSecondary ~= theme.secondary or entry.rawAccent ~= theme.accent))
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

-- ============================================================================
-- NHẬN DIỆN LOẠI VŨ KHÍ & MEMOIZATION O(1) + ĐỒNG BỘ *FruitVFXColor
-- ============================================================================
-- fxOwner forward-declared above
local function getCompiledFor(cat, wKey)
    if not cat then
        return nil
    end
    local rk = resolveTargetWeaponKey(cat, wKey)
    local theme = getSelectedSkinFor(cat, rk)
    if not theme then
        return nil
    end
    return getCompiledSkin(theme, cat, rk)
end

local classifier = {}
local syncCharacterRaceVisuals = nil
local syncNativeFruitVFXColors

do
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

    local VISUAL_LEAF_IGNORED_KEYS = {
        part = true, meshpart = true, fire = true, smoke = true, light = true,
        pointlight = true, spotlight = true, highlight = true, sound = true,
        flame = true, boltpart = true
    }

    local SWORD_FOLDER_KEYS = {
        "curseddualkatana", "cdkzrelease", "dragonheart", "dragontrident", "darkblade", "midnightblade",
        "gravityblade", "gravitycane", "foxlamp", "hallowscythe", "scythe", "sharkanchor",
        "anchoreffects", "anchorstartpoint", "anchorgroundimpact", "sharkmodel", "sharkgroundwater",
        "groundexplosionsplashstart", "downslamgroundhit", "shieldbreakimpact",
        "upperslash", "upperslashimpact", "downslashimpact", "groundimpactspark", "groundcut",
        "explosionstartimpact", "explosionimpact",
        "spikeytrident", "doughhurricane", "doughtrident", "buddysword", "canvander", "darkdagger",
        "twinhooks", "hookedblades", "hbgrabbed",
        "tushita", "yama", "truetriplekatana", "triplekatana", "triplex",
        "saddi", "saishi", "saddicharge", "shisui", "shizu", "shisuicharge",
        "wando", "oroshi", "wandocharge", "continuousslashing", "wandodragon",
        "saber", "purplesaber", "purpleslashtint", "purpledash",
        "rengoku", "koko", "electricstab", "injectionshot",
        "flail", "jitte", "smokeapparition", "bisento", "bisentoball",
        "pole1stform", "pole2ndform", "polev2", "soulcane", "yoru",
        "theswordofthebrat", "swordofthebrat", "dualheadedblade", "dualkatana", "dualtornado",
        "ironmace", "longsword", "pipe", "sharksaw", "trident", "waterpulse",
        "wardenssword", "swordcane", "swordteleport", "weaponreworks", "cutlass", "katana"
    }
    local GUN_FOLDER_KEYS = {
        "dragonstorm", "dragongatling", "floorshoot", "floorshockwave", "floorshockwaveparticles",
        "floorfirecharge", "floorglow", "beginingfloorflame", "floorcrack", "floorexplode", "floorflame",
        "dragonexplode", "dragoncrackle", "dragonexplodefinale", "dragonexplodegrandfinale",
        "skullguitar", "soulguitar", "kabuchaxdragon", "kabucha",
        "guitarm", "guitarm1impact", "guitarz", "guitarx", "guitarxlines", "skullx", "soulorb", "zexplosion", "explosionsource",
        "soulguitarxflipbook", "skinnedcylindercastby", "doubleswirlybeam1", "basicbeam1", "pulsingbeam",
        "meshshockwaves", "innerbeam", "outerbeam", "beamspikes", "initspikes", "spiralinner", "spiralouter",
        "refinedoctopusholdeffect", "octopusholdeffect", "m1hydra", "hominghydra", "poisonstart", "xsnakehead", "snakehead",
        "acidum", "acidprojectile", "acidriflex", "serpentbow", "venombow", "shockwavepoison",
        "bizarrerifle", "bizarrerevolver", "bizarrezeffect", "bizarrezexplosion", "bizarreholdeffect", "bizarreprojectile",
        "bazooka", "cannon", "dualflintlocks", "flintlock", "bulletfolder", "gunm1", "gunm1effect",
        "magmablaster", "magmagun", "musket", "refinedslingshot", "slingshot", "octograb", "repeater"
    }
    local MELEE_FOLDER_KEYS = {
        "dragontalon", "dragonheadtween", "dragonclaw", "dragonbreath",
        "sanguineart", "ghoultentacle", "tentacleportal", "tentacleportalimpact", "smalltentacleimpact", "holdhandgrab", "holdhand", "clawslash", "groundslash", "godhuman", "superhumanv2", "superhuman", "shv2", "divineart",
        "electricclaw", "electrov2", "electro",
        "sharkman", "deathstep", "darkstep", "blackleg", "blegtrail",
        "waterkungfu", "wkffistfx", "fishmankarate", "karatez",
        "advancedcombat", "advcombat", "combat2", "combats"
    }
    local RACE_FOLDER_KEYS = {
        "raceaura", "raceaura1", "raceaura2", "raceaura3", "raceaura4", "raceaura5", "raceaura6", "raceaura7",
        "racev3aura", "racev3", "racev4", "racetransform", "racetransformation", "racetransformed",
        "raceawakening", "raceauraeffect", "raceauracd", "raceeffects", "raceenergy", "awakenaura", "v4aura", "wingv2",
        "playerplatform", "playerplatform2", "platform2",
        "dracorace", "dracotail", "dracowing", "dracoaura", "dracorb", "dracofield", "dracofieldcc", "dracotrial", "dracov4", "relicfire",
        "fieldmodel", "groundaura", "buffmodel", "debuffmodel", "roarmodel", "despawnimpact", "meteorrise", "cometmodel", "thornmodel",
        "lifestealtrail", "cyborgdrone", "cyborgjump", "cyborgv4", "dronemodel", "momentumring", "shocktrail",
        "leechvfx", "featherhiteffect", "featherspawn", "lightningring", "splashring", "sparksring", "skypiean", "raskypiean",
        "raskypieangliding", "glidefeathers", "glidewinds", "kneelaura", "kneelimpact", "kneelfx",
        "underwaterbubbles", "angelwing", "angelv4", "sharktail", "sharkv4", "minkelec", "minktail", "minkv4",
        "ghoulcrow", "ghoulmask", "ghoulaura", "ghoulv4", "humanv4", "flashstep", "screensmoke"
    }
    local RACE_V4_ONLY_KEYS = {
        "racev4", "racetransform", "racetransformation", "racetransformed", "raceawakening", "awakenaura", "v4aura", "wingv2",
        "raceaura1", "raceaura2", "raceaura3", "raceaura4", "raceaura5", "raceaura6", "raceaura7",
        "playerplatform", "playerplatform2", "platform2",
        "dracorace", "dracotail", "dracowing", "dracoaura", "dracorb", "dracofield", "dracofieldcc", "dracov4",
        "fieldmodel", "groundaura", "buffmodel", "debuffmodel", "roarmodel", "despawnimpact", "meteorrise", "cometmodel", "thornmodel",
        "cyborgdrone", "cyborgjump", "cyborgv4", "dronemodel", "momentumring", "shocktrail",
        "lifestealtrail", "featherhiteffect", "featherspawn", "ghoulcrow", "ghoulv4",
        "lightningring", "sparksring", "splashring", "underwaterbubbles", "sharkv4", "minkv4",
        "raskypiean", "raskypieangliding", "glidefeathers", "glidewinds", "kneelaura", "kneelimpact", "kneelfx", "angelv4",
        "humanv4", "flashstep", "screensmoke"
    }
    local FRUIT_ANCHOR_PREFIXES = {
        "control", "opeope", "opefruit", "domain", "cdagger", "cfist", "xfist", "varenadimension",
        "xworld", "xportal", "xspikes", "vportal", "cportal", "portal", "spaceatmosphere",
        "pain", "kitsune", "yeti", "fiendyeti", "tiger", "leopard", "dough", "gas", "hellfire", "venom",
        "spirit", "shadow", "quake", "buddha", "magnet", "gravity", "revive",
        "dino", "trex", "mammoth", "blizzard", "phoenix", "rumble", "lightning2", "lightningfruit",
        "magma", "flame", "celestial", "oni", "creation", "eagle", "diamondrework", "controlrework",
        "bomb2", "mochimochi", "terror", "love2", "spin2", "ice1", "sand1", "doghouse", "tyrantcloudbreak", "dragon2", "dragonfruit", "dragoneastern", "dragonwestern",
        "dragonflight", "dragonmover", "dragonhitbox", "dragonxeffect", "dragonxdash",
        "dragontrailingcylinder", "focustrailfolderdragon2", "projectilefolderdragon2", "flyrockfolderdragon2",
        "screencolordtec", "m1weldfor", "dimensionslash",
        "opeglobe", "controldaggers", "armgrid", "cutrocks", "domerocks", "rockaura", "magicslice", "sliceglow",
        "diamondzeffects", "diamondtapeffect", "diamondtaphiteffect", "diamondxhiteffect", "diamondblindeffect", "diamondblindhold",
        "windspokes", "featherfolder", "shootingstarsspikytrail", "shootingstarstrail", "rockgravf", "birdiemodel",
        "kitsudashstart", "darkbombcharge", "darkbomb", "fireflyball", "magmafisthold", "magmafistvhold",
        "musicvchargefolder", "musiczchargefolder", "glacierball", "hellfireabysschain", "abysschain"
    }

    -- Memoization caches: biến ~160 string.find + gsub thành tra bảng O(1)
    local normKeyCache = {}
    local explicitKeyCache = {}
    local exactNameCacheLeaf = {}
    local exactNameCacheNode = {}
    local ownedToolKeys = {}
    local aliasToCategory = {}
    do
        local wKeyToCat = {}
        for cName, list in pairs(weaponCfg.catalog) do
            for _, disp in ipairs(list) do
                local nk = normalizeWeaponKey(disp)
                if nk ~= "" then
                    wKeyToCat[nk] = cName
                end
            end
        end
        for aKey, targetWKey in pairs(weaponCfg.aliases) do
            local c = wKeyToCat[targetWKey]
            if c then
                aliasToCategory[aKey] = c
            end
        end
    end

    function classifier.normalizeEffectKey(s)
        if type(s) ~= "string" or s == "" then
            return ""
        end
        local cached = normKeyCache[s]
        if cached ~= nil then
            return cached
        end
        local low = s:lower():gsub("^plastic%s+", "")
        local a, b = low:match("^([%w%-%s]+)%-([%w%-%s]+)$")
        if a and a == b then
            low = a
        end
        local out = (low:gsub("%b()", ""):gsub("[^%w]+", ""))
        normKeyCache[s] = out
        return out
    end

    function classifier.getToolCategory(tool)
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

    function classifier.getEquippedWeaponAndCategory()
        local char = LocalPlayer.Character
        if not char then
            return nil, nil
        end
        local tool = char:FindFirstChildOfClass("Tool")
        local cat = classifier.getToolCategory(tool)
        if cat then
            return tool, cat
        end
        return nil, nil
    end

    function classifier.matchExplicitWeaponKey(normKey)
        if type(normKey) ~= "string" or normKey == "" then
            return nil
        end
        local hit = explicitKeyCache[normKey]
        if hit ~= nil then
            return hit or nil
        end
        local res = nil
        for i = 1, #RACE_FOLDER_KEYS do
            if normKey:find(RACE_FOLDER_KEYS[i], 1, true) then
                res = "Race"
                break
            end
        end
        if not res then
            for i = 1, #GUN_FOLDER_KEYS do
                if normKey:find(GUN_FOLDER_KEYS[i], 1, true) then
                    res = "Gun"
                    break
                end
            end
        end
        if not res then
            if normKey == "ghoul" or normKey == "angel" or normKey == "angel2"
                or normKey == "combat" or normKey == "talon" or normKey:sub(1, 5) == "talon"
            then
                res = "Melee"
            else
                for i = 1, #MELEE_FOLDER_KEYS do
                    if normKey:find(MELEE_FOLDER_KEYS[i], 1, true) then
                        res = "Melee"
                        break
                    end
                end
            end
        end
        if not res then
            if normKey == "buddy" or normKey == "anchor" or normKey == "weapons" then
                res = "Sword"
            else
                for i = 1, #SWORD_FOLDER_KEYS do
                    if normKey:find(SWORD_FOLDER_KEYS[i], 1, true) then
                        res = "Sword"
                        break
                    end
                end
            end
        end
        explicitKeyCache[normKey] = res or false
        return res
    end

    function classifier.rebuildToolEffectMap()
        table.clear(effectPrefixToCategory)
        table.clear(exactNameCacheLeaf)
        table.clear(exactNameCacheNode)
        table.clear(ownedToolKeys)
        local function scanContainer(parentObj)
            if not parentObj then
                return
            end
            for _, tool in ipairs(parentObj:GetChildren()) do
                local cat = classifier.getToolCategory(tool)
                if cat then
                    local toolKey = classifier.normalizeEffectKey(tool.Name)
                    if #toolKey >= 3 and not GENERIC_EFFECT_PREFIXES[toolKey] then
                        effectPrefixToCategory[toolKey] = cat
                        ownedToolKeys[toolKey] = cat
                    end
                    local effRefs = tool:GetAttribute("EffectReferences")
                    if type(effRefs) == "string" and effRefs ~= "" then
                        for entry in effRefs:gmatch("[^#]+") do
                            local rootToken = entry:match("^([^%.]+)")
                            local rawRootKey = classifier.normalizeEffectKey(rootToken)
                            local strippedKey = rawRootKey:gsub("%d+$", "")
                            local explicitCat = classifier.matchExplicitWeaponKey(rawRootKey) or classifier.matchExplicitWeaponKey(strippedKey)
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

    function classifier.matchesOwnedToolName(inst)
        local cur = inst
        local depth = 0
        while cur and cur ~= workspace and cur ~= worldOrigin and cur ~= Lighting and cur ~= workspace.Terrain and depth < 6 do
            local k = classifier.normalizeEffectKey(cur.Name)
            if k ~= "" then
                if ownedToolKeys[k] then
                    return ownedToolKeys[k]
                end
                for tk, tcat in pairs(ownedToolKeys) do
                    if #tk >= 4 and k:find(tk, 1, true) then
                        return tcat
                    end
                end
            end
            cur = cur.Parent
            depth = depth + 1
        end
        return nil
    end

    function classifier.getVfxFolderCategory(folderName)
        local norm = classifier.normalizeEffectKey((folderName or ""):gsub("FruitVFXColors?$", ""):gsub("VFXColors?$", ""))
        local explicitCat = classifier.matchExplicitWeaponKey(norm)
        if explicitCat then
            return explicitCat
        end
        if norm ~= "" and effectPrefixToCategory[norm] then
            return effectPrefixToCategory[norm]
        end
        return "Fruit"
    end

    function classifier.matchExactNameToCategory(instName, isVisualLeaf)
        if type(instName) ~= "string" or instName == "" then
            return nil
        end
        local cache = isVisualLeaf and exactNameCacheLeaf or exactNameCacheNode
        local hit = cache[instName]
        if hit ~= nil then
            return hit or nil
        end

        local res = nil
        local key = classifier.normalizeEffectKey(instName)
        if key ~= "" and not GENERIC_EFFECT_PREFIXES[key] and not (isVisualLeaf and VISUAL_LEAF_IGNORED_KEYS[key]) then
            res = aliasToCategory[key] or classifier.matchExplicitWeaponKey(key) or effectPrefixToCategory[key]
            if not res then
                if key:sub(1, 13) == "midnightblade" then
                    res = "Sword"
                elseif key:find("tentacleportal", 1, true) or key:find("ghoultentacle", 1, true) then
                    res = "Melee"
                elseif instName:sub(1, 18) == "GhostProxyStorage_" or instName == "PainScreen" or instName == "SpaceAtmosphere" or instName:sub(1, 6) == "Portal" or key:find("dragon2", 1, true) then
                    res = "Fruit"
                else
                    for i = 1, #FRUIT_ANCHOR_PREFIXES do
                        local p = FRUIT_ANCHOR_PREFIXES[i]
                        if key == p or key:sub(1, #p) == p then
                            res = "Fruit"
                            break
                        end
                    end
                end
            end
            if not res then
                if key == "sand" or key:sub(1, 5) == "sandf" or key:sub(1, 5) == "sandz" or key:sub(1, 5) == "sandx" or key:sub(1, 5) == "sandc" or key:sub(1, 5) == "sandv"
                    or key == "ice" or key:sub(1, 4) == "icez" or key:sub(1, 4) == "icex" or key:sub(1, 5) == "icepa" or key:sub(1, 5) == "icesp" or key:sub(1, 5) == "icero" or key:sub(1, 5) == "icera" or key:sub(1, 5) == "icedr"
                    or key == "light2" or key:sub(1, 6) == "lightv" or key:sub(1, 6) == "lighta" or key:sub(1, 6) == "lightr" or key:sub(1, 6) == "lights" or key:sub(1, 6) == "lightk"
                    or key == "darkvortex" or key == "worldofdarkness" or key == "darkfruit"
                    or key == "ope" or key == "bladefruit" or key == "lovefruit" or key == "soundfruit" or key == "eaglefruit" or key == "bombfruit"
                then
                    res = "Fruit"
                end
            end
        end

        cache[instName] = res or false
        return res
    end

    function classifier.isRaceVfxInstance(inst)
        if not inst then
            return false
        end
        local ownerChar = LocalPlayer.Character
        local cur = inst
        local steps = 0
        while cur and cur ~= workspace and cur ~= worldOrigin and cur ~= Lighting and cur ~= workspace.Terrain and cur ~= ownerChar and steps < 8 do
            if cur:IsA("Tool") then
                if classifier.getToolCategory(cur) == "Race" then
                    return true
                end
                return false
            end
            local nk = classifier.normalizeEffectKey(cur.Name)
            if nk ~= "" then
                if nk == "curse" or (nk == "platform" and cur.Parent == worldOrigin) then
                    return true
                end
                for i = 1, #RACE_FOLDER_KEYS do
                    if nk:find(RACE_FOLDER_KEYS[i], 1, true) then
                        return true
                    end
                end
            end
            cur = cur.Parent
            steps = steps + 1
        end
        return false
    end

    function classifier.isRaceV4ExclusiveInstance(inst)
        if not inst then
            return false
        end
        local ownerChar = LocalPlayer.Character
        local cur = inst
        local steps = 0
        while cur and cur ~= workspace and cur ~= worldOrigin and cur ~= Lighting and cur ~= workspace.Terrain and cur ~= ownerChar and steps < 8 do
            if cur:IsA("Tool") then
                return false
            end
            local nk = classifier.normalizeEffectKey(cur.Name)
            if nk ~= "" then
                if nk == "curse" or (nk == "platform" and cur.Parent == worldOrigin) then
                    return true
                end
                for i = 1, #RACE_V4_ONLY_KEYS do
                    if nk:find(RACE_V4_ONLY_KEYS[i], 1, true) then
                        return true
                    end
                end
            end
            cur = cur.Parent
            steps = steps + 1
        end
        return false
    end

    function classifier.inferWeaponKeyFromInstance(inst, catHint)
        if not inst then
            return nil
        end
        local ownerChar = LocalPlayer.Character
        local cur = inst
        local steps = 0
        while cur and cur ~= workspace and cur ~= worldOrigin and cur ~= Lighting and cur ~= workspace.Terrain and cur ~= ownerChar and steps < 8 do
            if cur:IsA("Tool") then
                return registerWeaponDisplay(catHint or classifier.getToolCategory(cur), cur.Name)
            end
            if cur.Name == "EquippedWeapon" then
                local wName = cur:GetAttribute("WeaponName")
                if type(wName) == "string" and wName ~= "" then
                    return normalizeWeaponKey(wName)
                end
            end
            local nk = normalizeWeaponKey(cur.Name)
            if nk ~= "" then
                if weaponCfg.aliases[nk] then
                    return weaponCfg.aliases[nk]
                end
                if catHint and weaponCfg.displayNames[catHint .. "::" .. nk] then
                    return nk
                end
                -- Kiểm tra khớp prefix cho tên folder hiệu ứng (vd: AnchorEffects, DragonTalonX, SharkAnchorZ)
                if catHint and weaponCfg.catalog[catHint] then
                    for _, disp in ipairs(weaponCfg.catalog[catHint]) do
                        local ck = normalizeWeaponKey(disp)
                        if #ck >= 4 and nk:find(ck, 1, true) then
                            return ck
                        end
                    end
                end
            end
            cur = cur.Parent
            steps = steps + 1
        end
        local nm = inst.Name
        if (nm == "Part" or nm == "Model" or nm == "Folder" or nm == "Slash") and (inst:IsA("BasePart") or inst:IsA("Model") or inst:IsA("Folder")) then
            local kids = inst:GetChildren()
            local cap = math.min(#kids, 6)
            for i = 1, cap do
                local ck = normalizeWeaponKey(kids[i].Name)
                if ck ~= "" and weaponCfg.aliases[ck] then
                    return weaponCfg.aliases[ck]
                end
            end
        end
        return nil
    end

    function classifier.isExplicitWeaponAlias(inst)
        local cur = inst
        local steps = 0
        while cur and cur ~= workspace and cur ~= worldOrigin and cur ~= Lighting and cur ~= workspace.Terrain and steps < 6 do
            local k = classifier.normalizeEffectKey(cur.Name)
            if k ~= "" and aliasToCategory[k] then
                return true
            end
            cur = cur.Parent
            steps = steps + 1
        end
        return false
    end

    function classifier.inferCategoryFromInstance(inst)
        if not inst then
            return nil
        end
        if classifier.isRaceVfxInstance(inst) then
            return "Race"
        end
        local ownerChar = LocalPlayer.Character
        local chain = table.create(8)
        local n = 0
        local cur = inst
        while cur and cur ~= workspace and cur ~= worldOrigin and cur ~= Lighting and cur ~= workspace.Terrain and cur ~= ownerChar and n < 8 do
            n = n + 1
            chain[n] = cur
            cur = cur.Parent
        end
        for i = n, 1, -1 do
            local node = chain[i]
            if node:IsA("Tool") then
                return classifier.getToolCategory(node)
            end
            if node:GetAttribute("IsControlPart") then
                return "Fruit"
            end
        end
        for i = n, 1, -1 do
            local node = chain[i]
            local cat = classifier.matchExactNameToCategory(node.Name, node == inst)
            if cat then
                return cat
            end
        end
        local nm = inst.Name
        if (nm == "Part" or nm == "Model" or nm == "Folder" or nm == "Slash") and (inst:IsA("BasePart") or inst:IsA("Model") or inst:IsA("Folder")) then
            local kids = inst:GetChildren()
            local cap = math.min(#kids, 6)
            for i = 1, cap do
                local ck = classifier.normalizeEffectKey(kids[i].Name)
                if ck ~= "" and aliasToCategory[ck] then
                    return aliasToCategory[ck]
                end
            end
        end
        return nil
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
            for idx in pairs(orig.cols) do
                shifted:SetAttribute("Shifted_Color" .. idx, safeTri[((idx - 1) % 3) + 1])
            end
            shifted:SetAttribute("GrayscaleToColorSequence", compiled.seqBlend)
            shifted:SetAttribute("GrayscaleToColorStrength", 1)
        else
            for idx, defCol in pairs(orig.cols) do
                shifted:SetAttribute("Shifted_Color" .. idx, orig.shCols[idx] or defCol)
            end
            shifted:SetAttribute("GrayscaleToColorSequence", orig.gsSeq)
            shifted:SetAttribute("GrayscaleToColorStrength", orig.gsStr)
        end
        folder:SetAttribute("PaletteVersion", (folder:GetAttribute("PaletteVersion") or 0) + 1)
    end

    syncNativeFruitVFXColors = function(skipRebuildMap, preserveFolderCache)
        if not skipRebuildMap then
            classifier.rebuildToolEffectMap()
        end
        for _, child in ipairs(LocalPlayer:GetChildren()) do
            if child:IsA("Folder") and (child.Name:match("VFXColor$") or child.Name:match("VFXColors$")) then
                local cat = classifier.getVfxFolderCategory(child.Name)
                local wKey = normalizeWeaponKey(child.Name)
                local comp = getCompiledFor(cat, wKey)
                if not comp and child.Name == "LeopardFruitVFXColor" then
                    comp = getCompiledFor(cat, "leopard")
                end
                applyNativeVFXPaletteFolder(child, comp)
            end
        end
        local backpack = LocalPlayer:FindFirstChild("Backpack")
        if backpack then
            for _, tool in ipairs(backpack:GetChildren()) do
                local cat = classifier.getToolCategory(tool)
                if cat then
                    local wKey = registerWeaponDisplay(cat, tool.Name)
                    local vf = tool:FindFirstChild("VFXColor")
                    if vf then
                        applyNativeVFXPaletteFolder(vf, getCompiledFor(cat, wKey))
                    end
                end
            end
        end
        local char = LocalPlayer.Character
        if char then
            for _, tool in ipairs(char:GetChildren()) do
                local cat = classifier.getToolCategory(tool)
                if cat then
                    local wKey = registerWeaponDisplay(cat, tool.Name)
                    local vf = tool:FindFirstChild("VFXColor")
                    if vf then
                        applyNativeVFXPaletteFolder(vf, getCompiledFor(cat, wKey))
                    end
                end
            end
        end
        if not preserveFolderCache and fxOwner and fxOwner.clearFolderCache then
            fxOwner.clearFolderCache()
        end
        if syncCharacterRaceVisuals then
            pcall(syncCharacterRaceVisuals)
        end
    end

    trackConn(LocalPlayer.ChildAdded:Connect(function(child)
        if state.running and child:IsA("Folder") and (child.Name:match("VFXColor$") or child.Name:match("VFXColors$")) then
            local cat = classifier.getVfxFolderCategory(child.Name)
            local wKey = normalizeWeaponKey(child.Name)
            local comp = getCompiledFor(cat, wKey)
            if not comp and child.Name == "LeopardFruitVFXColor" then
                comp = getCompiledFor(cat, "leopard")
            end
            applyNativeVFXPaletteFolder(child, comp)
        end
    end))
    task.spawn(function()
        local bp = LocalPlayer:FindFirstChild("Backpack")
        if bp and state.running then
            trackConn(bp.ChildAdded:Connect(function(ch)
                if state.running and ch:IsA("Tool") then
                    if fxOwner.onToolSwappedOrEquipped then
                        fxOwner.onToolSwappedOrEquipped(ch)
                    end
                    task.defer(syncNativeFruitVFXColors)
                end
            end))
        end
    end)
end

-- ============================================================================
-- ĐỔI MÀU ICON TRONG Ô ĐỒ (TÁI SỬ DỤNG EDITABLEIMAGE + LUT 256 CHỐNG LAG/LEAK)
-- ============================================================================
local iconSystem = {}
do
    local REACT_CATEGORY_MAP = {
        Sword = "Sword",
        Gun = "Gun",
        Fruit = "Fruit",
        ["Blox Fruit"] = "Fruit",
        Melee = "Melee",
        ["Fighting Style"] = "Melee"
    }

    -- Bảng LUT 256 phần tử cho lum^0.55 giúp loại bỏ math.pow trong vòng lặp 65,536 pixel
    local POW_LUT = table.create(256)
    for i = 0, 255 do
        POW_LUT[i] = (i / 255) ^ 0.55
    end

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
    -- Mỗi rectKey chỉ giữ đúng 1 EditableImage duy nhất ({ ei, sig, w, h, dstBuf }), tránh leak VRAM khi kéo slider
    local activeEiByRect = {}
    local editableSupported = (AssetService ~= nil and AssetService.CreateEditableImageAsync ~= nil and AssetService.CreateEditableImage ~= nil and typeof(Content) == "table" and Content.fromObject ~= nil)
    local toolBaseCache = {}
    local syncQueued = false
    local updatingIconNow = false

    local KNOWN_ICON_BASE = {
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
        ["soulguitar"] = { 0.18, 0.80, 0.94, 0.56 },
        ["skullguitar"] = { 0.18, 0.80, 0.94, 0.56 },
        ["dragonstorm"] = { 0.90, 0.44, 0.20, 0.58 },
        ["kabucha"] = { 0.58, 0.76, 0.34, 0.62 },
        ["acidumrifle"] = { 0.46, 0.86, 0.34, 0.64 },
        ["serpentbow"] = { 0.52, 0.78, 0.40, 0.58 },
        ["venombow"] = { 0.66, 0.32, 0.80, 0.50 },
        ["bizarrerifle"] = { 0.64, 0.38, 0.78, 0.52 },
        ["bazooka"] = { 0.62, 0.56, 0.46, 0.54 },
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
            return nil, nil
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
                        if state.running then
                            iconSystem.queueSync()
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

        local slot = activeEiByRect[rectKey]
        if slot and slot.sig == sk and slot.ei then
            return slot.ei
        end

        local okBuild, outEi = pcall(function()
            local w, h = raw.w, raw.h
            local targetEi = (slot and slot.ei and slot.w == w and slot.h == h) and slot.ei or nil
            local dstBuf = (slot and slot.dstBuf and slot.w == w and slot.h == h) and slot.dstBuf or nil
            if not targetEi then
                if slot and slot.ei then
                    pcall(function()
                        slot.ei:Destroy()
                    end)
                end
                targetEi = AssetService:CreateEditableImage({ Size = Vector2.new(w, h) })
                dstBuf = buffer.create(w * h * 4)
            end

            local srcBuf = raw.buf
            local whiteFac = comp.whiteness or 0
            local c1R, c1G, c1B = c1.R, c1.G, c1.B
            local c2R, c2G, c2B = c2.R, c2.G, c2.B
            local c3R, c3G, c3B = c3.R, c3.G, c3.B
            local isBlack = math.max(c1R, c1G, c1B, c2R, c2G, c2B) < 0.24 and whiteFac < 0.05
            local invWm1 = 1 / math.max(1, w - 1)
            local invHm1 = 1 / math.max(1, h - 1)
            local mode = isBlack and 1 or (whiteFac > 0.25 and 2 or 3)

            for iy = 0, h - 1 do
                local nyPart = (iy * invHm1) * 0.45
                local rowOff = iy * w
                for ix = 0, w - 1 do
                    local idx = (rowOff + ix) * 4
                    local a = buffer.readu8(srcBuf, idx + 3)
                    if a > 0 then
                        local r = buffer.readu8(srcBuf, idx)
                        local g = buffer.readu8(srcBuf, idx + 1)
                        local b = buffer.readu8(srcBuf, idx + 2)
                        local t = (ix * invWm1) * 0.55 + nyPart
                        if t > 1 then
                            t = 1
                        end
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
                        local lumByte = math.floor(r * 0.299 + g * 0.587 + b * 0.114 + 0.5)
                        if lumByte > 255 then
                            lumByte = 255
                        end
                        local lum = lumByte * 0.003921568627
                        local shade
                        if mode == 1 then
                            shade = (lum < 0.12) and (0.20 + lum) or math.clamp(0.45 + lum * 0.9, 0.35, 1.35)
                        elseif mode == 2 then
                            shade = (lum < 0.12) and (0.22 + lum * 1.4) or math.clamp(0.68 + POW_LUT[lumByte] * 0.32, 0.45, 1.0)
                        else
                            shade = (lum < 0.12) and (0.25 + lum * 1.5) or math.clamp(0.38 + POW_LUT[lumByte] * 0.62, 0.32, 1.0)
                        end
                        local s255 = shade * 255
                        buffer.writeu8(dstBuf, idx, math.clamp(math.floor(tr * s255 + 0.5), 0, 255))
                        buffer.writeu8(dstBuf, idx + 1, math.clamp(math.floor(tg * s255 + 0.5), 0, 255))
                        buffer.writeu8(dstBuf, idx + 2, math.clamp(math.floor(tb * s255 + 0.5), 0, 255))
                        buffer.writeu8(dstBuf, idx + 3, a)
                    else
                        buffer.writeu8(dstBuf, idx + 3, 0)
                    end
                end
            end
            targetEi:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), dstBuf)
            activeEiByRect[rectKey] = { ei = targetEi, sig = sk, w = w, h = h, dstBuf = dstBuf }
            return targetEi
        end)
        if okBuild and outEi then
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
                        addSampleColor(d.Color, (d.Material == Enum.Material.Neon) and 1.8 or 0.9)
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

        local normKey = classifier.normalizeEffectKey(itemName)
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
        local tCol = Color3.new(math.max(floorVal, tAdj.R), math.max(floorVal, tAdj.G), math.max(floorVal, tAdj.B))
        local tMax = math.max(tCol.R, tCol.G, tCol.B, 0.05)

        local bMax = math.max(baseCol.R, baseCol.G, baseCol.B, 0.05)
        local nr = baseCol.R / math.max(0.32, bMax)
        local ng = baseCol.G / math.max(0.32, bMax)
        local nb = baseCol.B / math.max(0.32, bMax)
        local nMean = (nr + ng + nb) / 3
        nr = math.max(0.42, nr * 0.58 + nMean * 0.42)
        ng = math.max(0.42, ng * 0.58 + nMean * 0.42)
        nb = math.max(0.42, nb * 0.58 + nMean * 0.42)

        local wr, wg, wb = tCol.R / nr, tCol.G / ng, tCol.B / nb
        local wMax = math.max(wr, wg, wb, 0.01)
        local compR, compG, compB = (wr / wMax) * tMax, (wg / wMax) * tMax, (wb / wMax) * tMax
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
        local s2 = solveCompensatedStop(baseCol, midTarget, math.min(0.85, 0.26 + wBoost * 0.38), 0.24)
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
            if not state.running or updatingIconNow then
                return
            end
            local want = desiredAuxColors[obj] or origAuxProps[obj] or tplAuxDefaults[obj.Name]
            if want and obj.ImageColor3 ~= want then
                updatingIconNow = true
                obj.ImageColor3 = want
                updatingIconNow = false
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
            if obj.ImageColor3 ~= col then
                updatingIconNow = true
                obj.ImageColor3 = col
                updatingIconNow = false
            end
        else
            local resetCol = templateDefault or origAuxProps[obj] or tplAuxDefaults[obj.Name]
            desiredAuxColors[obj] = nil
            if resetCol ~= nil and obj.ImageColor3 ~= resetCol then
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
                iconSystem.queueSync()
            end
        end
        trackConn(img:GetPropertyChangedSignal("Image"):Connect(onExternalImgPropChanged))
        trackConn(img:GetPropertyChangedSignal("ImageRectOffset"):Connect(onExternalImgPropChanged))
        trackConn(img:GetPropertyChangedSignal("ImageRectSize"):Connect(onExternalImgPropChanged))
        trackConn(img:GetPropertyChangedSignal("Visible"):Connect(iconSystem.queueSync))
        trackConn(img:GetPropertyChangedSignal("ImageColor3"):Connect(function()
            local wantCol = desiredImgColors[img] or Color3.new(1, 1, 1)
            if state.running and not updatingIconNow and img:FindFirstChild("ModSkinIconGrad") and img.ImageColor3 ~= wantCol then
                updatingIconNow = true
                img.ImageColor3 = wantCol
                updatingIconNow = false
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
                if meta and (img.Image ~= meta.Image or img.ImageRectOffset ~= meta.RectOff or img.ImageRectSize ~= meta.RectSize) then
                    updatingIconNow = true
                    pcall(function()
                        img.Image = meta.Image
                        img.ImageRectOffset = meta.RectOff
                        img.ImageRectSize = meta.RectSize
                    end)
                    updatingIconNow = false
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
                local cat = classifier.getToolCategory(ch)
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
        trackConn(slot:GetAttributeChangedSignal("ItemName"):Connect(iconSystem.queueSync))
        trackConn(slot:GetPropertyChangedSignal("Visible"):Connect(iconSystem.queueSync))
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
            trackConn(container:GetPropertyChangedSignal("Visible"):Connect(iconSystem.queueSync))
        else
            trackConn(container.ChildAdded:Connect(iconSystem.queueSync))
        end
    end

    function iconSystem.syncAll()
        local pg = LocalPlayer:FindFirstChild("PlayerGui")
        if not pg then
            return
        end
        local ownedMap, toolMap = {}, {}
        if state.running then
            ownedMap, toolMap = buildOwnedToolCatMap()
        end
        local dispMap = state.running and getDisplayCategoryMap() or {}

        local function resolveComp(name, explicitCat)
            if not (state.running and state.iconColorEnabled) then
                return nil
            end
            local cat = explicitCat or (name and (ownedMap[name] or dispMap[name])) or nil
            if cat then
                local wKey = name and normalizeWeaponKey(name) or nil
                return getCompiledFor(cat, wKey)
            end
            return nil
        end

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

        local mainGui = pg:FindFirstChild("Main")
        local invCont = mainGui and mainGui:FindFirstChild("InventoryContainer")
        if invCont then
            hookContainerOnce(invCont, true)
            if invCont.Visible or not state.running or not state.iconColorEnabled then
                local left = invCont:FindFirstChild("Left")
                if left then
                    local leftName = left:FindFirstChild("ItemName")
                    local leftFrame = left:FindFirstChild("Frame")
                    local leftIcon = leftFrame and leftFrame:FindFirstChild("Icon")
                    local leftCat = leftFrame and leftFrame:FindFirstChild("Category")
                    if leftName and leftName:IsA("TextLabel") and not hookedContainers[leftName] then
                        hookedContainers[leftName] = true
                        trackConn(leftName:GetPropertyChangedSignal("Text"):Connect(iconSystem.queueSync))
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

        if not (state.running and state.iconColorEnabled) then
            for idx = 1, #trackedAuxObjs do
                local aux = trackedAuxObjs[idx]
                if aux and desiredAuxColors[aux] ~= nil then
                    tintAuxIcon(aux, nil, tplAuxDefaults[aux.Name])
                end
            end
        end
    end

    function iconSystem.queueSync()
        if syncQueued or not state.running then
            return
        end
        syncQueued = true
        task.defer(function()
            syncQueued = false
            if state.running then
                iconSystem.syncAll()
            end
        end)
    end

    function iconSystem.cleanup()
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
        for k, slot in pairs(activeEiByRect) do
            if slot and slot.ei then
                pcall(function()
                    slot.ei:Destroy()
                end)
            end
            activeEiByRect[k] = nil
        end
        table.clear(rawIconPixels)
    end
end

local function hookPlayerBackpack(bp)
    if connRefs.backpackAdd then
        connRefs.backpackAdd:Disconnect()
        connRefs.backpackAdd = nil
    end
    if connRefs.backpackRem then
        connRefs.backpackRem:Disconnect()
        connRefs.backpackRem = nil
    end
    if not bp then
        return
    end
    connRefs.backpackAdd = bp.ChildAdded:Connect(iconSystem.queueSync)
    connRefs.backpackRem = bp.ChildRemoved:Connect(iconSystem.queueSync)
    iconSystem.queueSync()
end

if LocalPlayer:FindFirstChild("Backpack") then
    hookPlayerBackpack(LocalPlayer.Backpack)
end
trackConn(LocalPlayer.ChildAdded:Connect(function(ch)
    if state.running and ch.Name == "Backpack" and ch:IsA("Backpack") then
        hookPlayerBackpack(ch)
    end
end))

-- ============================================================================
-- ĐỔI MÀU PART / MESH / VFX + VÒNG QUÉT TÁCH RENDERSTEPPED / HEARTBEAT
-- ============================================================================
local scanPooledPartsNearPlayer = nil

local BROKEN_TREE_NAMES = {
    Tree = true, Trunk = true, leaves = true, Leaves = true, Leaf = true,
    Bush = true, PalmTree = true, Cactus = true, Stump = true, Bark = true, Branch = true,
    groundstuff = true, wood = true, Window = true, Crate = true, Barrel = true, Fence = true
}

local function isBrokenTreeOrMapDebris(inst)
    if not inst then
        return false
    end
    if BROKEN_TREE_NAMES[inst.Name] then
        return true
    end
    if inst:GetAttribute("AlreadyDestroyedClient") ~= nil or inst:GetAttribute("TreeType") ~= nil or inst:GetAttribute("IsWindow") ~= nil then
        return true
    end
    if inst:IsA("BasePart") then
        local m = inst.Material
        if inst.CanCollide and not inst.Anchored then
            if m == Enum.Material.Wood or m == Enum.Material.WoodPlanks or m == Enum.Material.Grass or m == Enum.Material.LeafyGrass or m == Enum.Material.Glass then
                return true
            end
        elseif inst.Parent == worldOrigin and inst.Name == "Part" and (m == Enum.Material.Grass or m == Enum.Material.LeafyGrass) then
            return true
        end
    end
    return false
end

local function isIgnoredOriginDescendant(inst)
    local cur = inst
    while cur and cur ~= worldOrigin do
        if cur.Parent == worldOrigin and IGNORED_ORIGIN_FOLDERS[cur.Name] then
            return true
        end
        if isBrokenTreeOrMapDebris(cur) then
            return true
        end
        cur = cur.Parent
    end
    return false
end

local function isOtherPlayersGhostStorage(inst)
    local ownGhostName = "GhostProxyStorage_" .. LocalPlayer.Name
    local cur = inst
    while cur and cur ~= worldOrigin do
        local n = cur.Name
        if n:sub(1, 18) == "GhostProxyStorage_" and n ~= ownGhostName then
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
            return childAtt and childAtt.WorldPosition or nil
        end
        local ancPart = inst.Parent and inst.Parent:FindFirstAncestorWhichIsA("BasePart")
        if ancPart and not ancPart:IsA("Terrain") and ancPart.Position.Magnitude >= 2.5
            and (inst.Name == "Cube_363" or inst.Name == "Cube_361.001" or inst.Name == "Body_low")
        then
            return ancPart.Position
        end
        local p = inst.Position
        if p.Magnitude >= 2.5 then
            return p
        end
        if ancPart and not ancPart:IsA("Terrain") and ancPart.Position.Magnitude >= 2.5 then
            return ancPart.Position
        end
        return p
    elseif inst:IsA("Model") then
        local pp = inst.PrimaryPart
        if pp and pp.Position.Magnitude >= 2.5 then
            return pp.Position
        end
        local ok, pivot = pcall(inst.GetPivot, inst)
        if ok and typeof(pivot) == "CFrame" and pivot.Position.Magnitude >= 2.5 then
            return pivot.Position
        end
        local ancPart = inst.Parent and inst.Parent:FindFirstAncestorWhichIsA("BasePart")
        if ancPart and not ancPart:IsA("Terrain") and ancPart.Position.Magnitude >= 2.5 then
            return ancPart.Position
        end
        if pp then
            return pp.Position
        end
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
            return childAtt and childAtt.WorldPosition or nil
        end
        return parentPart.Position
    end
    return nil
end

local function _isNearRoot(inst, root, knownPos)
    if not root then
        return false
    end
    local pos = knownPos or getInstanceWorldPosition(inst)
    if pos then
        return (pos - root.Position).Magnitude <= CFG.MAX_DISTANCE_FROM_CHAR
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

local VISUAL_CLASS_MAP = {
    Part = true, MeshPart = true, UnionOperation = true, WedgePart = true,
    CornerWedgePart = true, TrussPart = true, SpawnLocation = true, Seat = true,
    VehicleSeat = true, SkateboardPlatform = true, NegateOperation = true, IntersectOperation = true,
    SurfaceAppearance = true, SpecialMesh = true, FileMesh = true,
    ParticleEmitter = true, Trail = true, Beam = true,
    Fire = true, Smoke = true, Sparkles = true,
    PointLight = true, SpotLight = true, SurfaceLight = true,
    Decal = true, Texture = true,
    ImageLabel = true, ImageButton = true, UIGradient = true,
    TextLabel = true, TextButton = true, TextBox = true,
    Frame = true, UIStroke = true, ViewportFrame = true,
    Highlight = true, SelectionBox = true, SelectionSphere = true,
    ColorCorrectionEffect = true, Atmosphere = true,
}

local function isVisualObject(inst)
    return VISUAL_CLASS_MAP[inst.ClassName] == true
end

local function getInstanceRole(inst)
    local r = instColorRole[inst]
    if not r then
        state.roleCursor = (state.roleCursor % 3) + 1
        r = state.roleCursor
        instColorRole[inst] = r
    end
    return r
end

local SOLID_FOCAL_MESH_NAMES = {
    Body_low = true,
    Cube_363 = true,
    ["Cube_361.001"] = true,
    UpperJaw = true,
    LowerJaw = true,
    DragonHead = true
}

local solidFocalMeshCache = setmetatable({}, { __mode = "k" })

local function isSolidFocalMesh(inst)
    if not (inst and inst:IsA("BasePart") and inst.Parent) then
        return false
    end
    if SOLID_FOCAL_MESH_NAMES[inst.Name] then
        return true
    end
    local cached = solidFocalMeshCache[inst]
    if cached ~= nil then
        return cached
    end
    if not inst:IsA("MeshPart") or inst.Transparency > 0.20 or inst.TextureID ~= "" then
        solidFocalMeshCache[inst] = false
        return false
    end
    if BODY_PART_NAMES[inst.Name] or inst:IsA("Tool") or inst:FindFirstAncestorOfClass("Tool") or inst:FindFirstAncestorOfClass("Accessory") then
        solidFocalMeshCache[inst] = false
        return false
    end
    -- Chỉ áp Highlight cho mesh đầu/thân sinh vật có AnimationController (skinned VertexColor) để tránh tạo hàng chục Highlight gây tụt FPS
    -- LOẠI TRỪ toàn bộ model linh hồn của Pain (BigGhost, Ghost1/2/3, GhostModel): chúng đổi màu trực tiếp qua MeshPart.Color, tạo Highlight trên skinned Bone model gây tụt FPS nặng!
    local p = inst.Parent
    if p and p:IsA("Model") then
        local pn = p.Name
        if pn == "BigGhost" or pn == "Ghost1" or pn == "Ghost2" or pn == "Ghost3" or pn == "GhostModel" or pn:find("Ghost", 1, true) then
            solidFocalMeshCache[inst] = false
            return false
        end
    end
    local isAnimatedBeastMesh = (p and p:IsA("Model") and p:FindFirstChildOfClass("AnimationController") ~= nil)
        and (inst:FindFirstChildOfClass("Motor6D") ~= nil or inst:FindFirstChildOfClass("Bone") ~= nil)
    solidFocalMeshCache[inst] = isAnimatedBeastMesh
    return isAnimatedBeastMesh
end

local activeFocalHighlights = {}
local MAX_ACTIVE_FOCAL_HIGHLIGHTS = 4

local function registerFocalHighlight(hl)
    local writeIdx = 1
    for i = 1, #activeFocalHighlights do
        local h = activeFocalHighlights[i]
        if h and h.Parent and h ~= hl then
            activeFocalHighlights[writeIdx] = h
            writeIdx = writeIdx + 1
        end
    end
    for k = writeIdx, #activeFocalHighlights do
        activeFocalHighlights[k] = nil
    end
    while #activeFocalHighlights >= MAX_ACTIVE_FOCAL_HIGHLIGHTS do
        local old = table.remove(activeFocalHighlights, 1)
        if old and old.Parent then
            pcall(function()
                old:Destroy()
            end)
        end
    end
    activeFocalHighlights[#activeFocalHighlights + 1] = hl
end

local function safeClearRibbonTex(o)
    o.Texture = ""
end

local function isDragonTalonColoredRibbon(inst)
    if not (inst and inst.Parent) then
        return false
    end
    if state.stripPartTextures then
        return inst:IsA("Trail") or inst:IsA("Beam")
    end
    -- Dải lửa cam-đỏ nướng sẵn trên Dragonheart & DragonTalon (X: Aura5, Z: Dash3/SmallTrail, C: SpinTrail/SpinTrail2/SmallTrail)
    if inst:IsA("Trail") then
        local cur = inst.Parent
        local depth = 0
        while cur and cur ~= workspace and depth < 5 do
            local cn = cur.Name
            if cn == "DashTrail" or cn == "SpinTrail" or cn == "SpinTrail2" or cn == "HoldTrails"
                or cn == "Aura5" or cn == "Dash3" or cn == "SmallTrail"
            then
                return true
            end
            cur = cur.Parent
            depth = depth + 1
        end
    end
    return false
end

-- Màu VertexColor cam-vàng nướng sẵn ước lượng trên mesh đầu rồng Dragon Talon
local FOCAL_BAKED_VTX_R, FOCAL_BAKED_VTX_G, FOCAL_BAKED_VTX_B = 1.0, 0.62, 0.12

-- Bù trừ nghịch đảo C = T / V cho phép nhân màu (V * C = T) trong giới hạn [0, 1] của BasePart.Color
local function computeCompensatedFocalColor(targetColor)
    local r = targetColor.R / FOCAL_BAKED_VTX_R
    local g = targetColor.G / FOCAL_BAKED_VTX_G
    local b = targetColor.B / FOCAL_BAKED_VTX_B
    local overflow = math.max(r, g, b)
    local compensated = Color3.new(
        math.clamp(r, 0, 1),
        math.clamp(g, 0, 1),
        math.clamp(b, 0, 1)
    )
    return compensated, overflow
end

local ZERO_BLACK_COLOR = Color3.new(0, 0, 0)

local function applyFocalHeadVisual(inst, comp)
    if not (inst and inst.Parent and comp and comp.slots) then
        return ZERO_BLACK_COLOR
    end
    local targetColor = comp.slots[1]
    local compCol, overflow = computeCompensatedFocalColor(targetColor)
    local luma = 0.299 * targetColor.R + 0.587 * targetColor.G + 0.114 * targetColor.B
    local b = comp.brightness or 0
    local p = inst.Parent
    local host = (p and p:IsA("Model") and p ~= workspace and p ~= worldOrigin and not Players:GetPlayerFromCharacter(p)) and p or inst
    local hl = host:FindFirstChild("ModSkinFxHeadHL")

    -- Với màu sáng (Trắng, màu ấm sáng) hoặc màu tràn trần [0, 1]:
    -- Tắt hẳn Neon (chặn Bloom cam HDR) + đưa Color về Đen (Cam * 0 = Đen) rồi phủ Highlight chuẩn màu & chỉnh độ sáng trên nền đen
    if overflow > 1.05 or luma > 0.45 then
        if inst.Material ~= Enum.Material.SmoothPlastic then
            inst.Material = Enum.Material.SmoothPlastic
        end
        if not (hl and hl:IsA("Highlight")) then
            hl = Instance.new("Highlight")
            hl.Name = "ModSkinFxHeadHL"
            hl.DepthMode = Enum.HighlightDepthMode.Occluded
            hl.Parent = host
            registerFocalHighlight(hl)
        end
        local fillCol = targetColor
        local fillTrans = 0
        if b > 0.01 then
            fillCol = targetColor:Lerp(Color3.new(1, 1, 1), math.clamp(b * 0.65, 0, 0.70))
        elseif b < -0.01 then
            -- Giảm độ sáng bằng cách hòa với nền đen SmoothPlastic bên dưới (không bao giờ ám cam)
            fillTrans = math.clamp(-b * 0.85, 0, 0.65)
        end
        hl.Adornee = host
        hl.FillColor = fillCol
        hl.FillTransparency = fillTrans
        hl.OutlineColor = comp.slots[2]
        hl.OutlineTransparency = math.clamp(0.25 + fillTrans * 0.4, 0.20, 0.75)
        hl.Enabled = true
        return ZERO_BLACK_COLOR
    end

    -- Màu tối / không tràn trần [0, 1]: dùng thuần màu bù trừ C = T / V; hạ Neon nếu người dùng kéo thanh sáng xuống thấp
    if b < -0.25 and inst.Material == Enum.Material.Neon then
        inst.Material = Enum.Material.SmoothPlastic
    end
    if hl and hl:IsA("Highlight") then
        hl.Enabled = false
    end
    return compCol
end

local function isSafeToStripMesh(inst)
    if not inst or not inst.Parent then
        return false
    end
    if inst:IsA("Tool") or inst:FindFirstAncestorOfClass("Tool") or inst:FindFirstAncestorOfClass("Accessory") then
        return false
    end
    local char = LocalPlayer.Character
    if char and inst:IsDescendantOf(char) and BODY_PART_NAMES[inst.Name] then
        return false
    end
    local isSolidDragonHead = isSolidFocalMesh(inst)
    if isSolidDragonHead then
        return inst:FindFirstChildOfClass("SurfaceAppearance") == nil
    end
    if inst:FindFirstChildOfClass("SurfaceAppearance") or inst:FindFirstChild("PartIcleProperties") then
        return false
    end
    if inst:GetAttribute("IsControlPart") or inst:GetAttribute("VFXScaled") or inst:GetAttribute("ContainsRetextureForRecolor") then
        return false
    end
    if not state.stripPartTextures and inst:IsA("MeshPart") and inst.Transparency > 0.02 and inst.Material ~= Enum.Material.Neon then
        local nm = inst.Name
        local isSgMesh = (nm == "SpiralInner" or nm == "SpiralOuter" or nm == "Groundwave" or nm == "InnerWind" or nm == "OuterWind"
            or nm == "InnerBeam" or nm == "OuterBeam" or nm == "BeamSpikes" or nm == "InitSpikes" or nm == "InvertedBall" or nm == "Spiral"
            or nm == "ExplosionSource" or nm == "Waves" or nm == "OuterShock" or nm == "Shock" or nm == "Shock2" or nm == "Shockwave"
            or (inst.Parent == worldOrigin and nm:match("^[1-8]$") ~= nil))
        if not isSgMesh then
            return false
        end
    end
    local p = inst.Parent
    if p and (p:GetAttribute("ContainsRetextureForRecolor") or p:GetAttribute("VFXScaled") or p:FindFirstChild("PartIcleProperties")) then
        return false
    end
    return true
end

-- Bộ đệm O(1) tên các quái đang tồn tại trong workspace.Enemies để chặn hiệu ứng mồ côi gắn tên quái trong _WorldOrigin (vd: SpikeBallFactory Staff, SpinCircle..., SpikeSpinDust...)
local activeEnemyNameSet = {}
local wsCache = {
    Enemies = workspace:FindFirstChild("Enemies"),
    NPCs = workspace:FindFirstChild("NPCs"),
    Characters = workspace:FindFirstChild("Characters"),
    ChestModels = workspace:FindFirstChild("ChestModels"),
    Map = workspace:FindFirstChild("Map"),
    otherPlrNames = {},
    myName = LocalPlayer.Name
}
local function rebuildEnemyNameSet()
    table.clear(activeEnemyNameSet)
    local enemies = wsCache.Enemies
    if enemies then
        for _, ch in ipairs(enemies:GetChildren()) do
            local n = ch.Name
            if type(n) == "string" and #n >= 5 then
                activeEnemyNameSet[n] = #n
            end
        end
    end
end
do
    local function rebuildOtherPlrNames()
        table.clear(wsCache.otherPlrNames)
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                local pn = plr.Name
                if type(pn) == "string" and #pn >= 5 then
                    wsCache.otherPlrNames[pn] = #pn
                end
            end
        end
    end
    rebuildOtherPlrNames()
    trackConn(Players.PlayerAdded:Connect(function(plr)
        if plr ~= LocalPlayer and #plr.Name >= 5 then
            wsCache.otherPlrNames[plr.Name] = #plr.Name
        end
    end))
    trackConn(Players.PlayerRemoving:Connect(function(plr)
        wsCache.otherPlrNames[plr.Name] = nil
    end))
    local enemyAddedConn, enemyRemovedConn
    local function bindEnemiesFolder(enemies)
        if enemyAddedConn then enemyAddedConn:Disconnect(); enemyAddedConn = nil end
        if enemyRemovedConn then enemyRemovedConn:Disconnect(); enemyRemovedConn = nil end
        wsCache.Enemies = enemies
        rebuildEnemyNameSet()
        if enemies then
            enemyAddedConn = trackConn(enemies.ChildAdded:Connect(function(ch)
                local n = ch.Name
                if type(n) == "string" and #n >= 5 then
                    activeEnemyNameSet[n] = #n
                end
            end))
            enemyRemovedConn = trackConn(enemies.ChildRemoved:Connect(function()
                task.defer(rebuildEnemyNameSet)
            end))
        end
    end
    bindEnemiesFolder(wsCache.Enemies)
    trackConn(workspace.ChildAdded:Connect(function(ch)
        local n = ch.Name
        if n == "Enemies" then
            bindEnemiesFolder(ch)
        elseif n == "NPCs" or n == "Characters" or n == "ChestModels" or n == "Map" then
            wsCache[n] = ch
        end
    end))
    trackConn(workspace.ChildRemoved:Connect(function(ch)
        local n = ch.Name
        if wsCache[n] == ch then
            wsCache[n] = nil
            if n == "Enemies" then table.clear(activeEnemyNameSet) end
        end
    end))
end

local function isNamedAfterEnemyOrForeignPlayer(inst, cacheTop)
    local n1 = (cacheTop and cacheTop.Name) or (inst and inst.Name) or nil
    if not n1 then
        return false
    end
    local n1Len = #n1
    if n1Len < 5 then
        return false
    end
    if n1:find(wsCache.myName, 1, true) then
        return false
    end
    for eName, elen in pairs(activeEnemyNameSet) do
        if n1Len >= elen and n1:sub(-elen) == eName then
            return true
        end
    end
    for pn, plen in pairs(wsCache.otherPlrNames) do
        if n1Len >= plen and n1:sub(-plen) == pn then
            return true
        end
    end
    return false
end

local CHEST_FX_NAMES = {
    BounceLoot = true, ChestEffects = true, LootParticle = true, LootBillboard = true,
    LootTexture = true, IdleBeams = true, ChestOpen = true, ChestIdle = true,
    GoldChest = true, SilverChest = true, DiamondChest = true, FragmentChest = true, MirageChest = true,
    CursedTreasure = true, ChestModel = true, WorldChest = true,
    LeftSpillAt0 = true, RightSpillAt0 = true, FrontBeam = true, LeftBeam = true, RightBeam = true,
    RepeatingParticles = true, OneOffParticles = true, CoinCollect = true,
    Coins = true, Bills = true, Fragments = true, FragmentsSpill = true,
    LooseChains = true, TopDecoration = true, TopMetal = true, TopMetalLip = true,
    TopWood = true, BottomWood = true, BottomMetal = true, BottomDecoration = true,
}
local CHEST_TIER_NAMES = {
    Silver = true, Gold = true, Diamond = true, Mirage = true, Fragment = true,
}

local function isBlockedEnemyOrForeignChar(obj)
    if typeof(obj) ~= "Instance" then
        return false
    end
    local oName = obj.Name
    if CHEST_FX_NAMES[oName] then
        return true
    end
    local p1 = obj.Parent
    if p1 then
        local p1Name = p1.Name
        if CHEST_FX_NAMES[p1Name] then
            return true
        end
        if oName == "Collect" and p1Name == "HumanoidRootPart" then
            return true
        end
        if p1 == worldOrigin then
            if CHEST_TIER_NAMES[oName] then
                return true
            end
            if oName == "Cube" and obj:FindFirstChild("Smoke") ~= nil then
                return true
            end
        end
        local p2 = p1.Parent
        if p2 then
            if CHEST_FX_NAMES[p2.Name] then
                return true
            end
            if p2 == worldOrigin and CHEST_TIER_NAMES[p1Name] then
                return true
            end
            if p2 == worldOrigin and p1Name == "Cube" and oName == "Smoke" then
                return true
            end
            local p3 = p2.Parent
            if p3 == worldOrigin and CHEST_TIER_NAMES[p2.Name] then
                return true
            end
        end
    end
    local lChar = LocalPlayer.Character
    if lChar and (obj == lChar or obj:IsDescendantOf(lChar)) then
        return false
    end
    local chestModels = wsCache.ChestModels
    if chestModels and (obj == chestModels or obj:IsDescendantOf(chestModels)) then
        return true
    end
    local mapRoot = wsCache.Map
    if mapRoot and (obj == mapRoot or obj:IsDescendantOf(mapRoot)) then
        return true
    end
    local enemies = wsCache.Enemies
    if enemies and (obj == enemies or obj:IsDescendantOf(enemies)) then
        return true
    end
    local npcs = wsCache.NPCs
    if npcs and (obj == npcs or obj:IsDescendantOf(npcs)) then
        return true
    end
    local chars = wsCache.Characters
    if chars and obj:IsDescendantOf(chars) then
        return true
    end
    return false
end

local origVisualProps = setmetatable({}, { __mode = "k" })

local function snapshotOriginalVisualColor(inst)
    if origVisualProps[inst] ~= nil then
        return
    end
    if inst:IsA("BasePart") or inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") or inst:IsA("Light") or inst:IsA("Smoke") then
        origVisualProps[inst] = { prop = "Color", val = inst.Color }
    elseif inst:IsA("SurfaceAppearance") then
        origVisualProps[inst] = { prop = "Color", val = inst.Color }
    elseif inst:IsA("Fire") then
        origVisualProps[inst] = { prop = "Fire", val = inst.Color, val2 = inst.SecondaryColor }
    elseif inst:IsA("SpecialMesh") or inst:IsA("FileMesh") then
        origVisualProps[inst] = { prop = "VertexColor", val = inst.VertexColor }
    elseif inst:IsA("Decal") or inst:IsA("Texture") then
        origVisualProps[inst] = { prop = "Color3", val = inst.Color3 }
    elseif inst:IsA("ColorCorrectionEffect") then
        origVisualProps[inst] = { prop = "TintColor", val = inst.TintColor }
    end
end

local function restoreOriginalVisualColor(inst)
    if not (inst and inst.Parent) then
        return
    end
    coloredObjects[inst] = nil
    if fxOwner and fxOwner.detachColorLock then
        fxOwner.detachColorLock(inst)
    end
    local snap = origVisualProps[inst]
    if not snap then
        return
    end
    pcall(function()
        if snap.prop == "Fire" then
            inst.Color = snap.val
            inst.SecondaryColor = snap.val2
        else
            inst[snap.prop] = snap.val
        end
    end)
end

local function restoreForeignSubtree(rootObj)
    if not (rootObj and rootObj.Parent) then
        return
    end
    if origVisualProps[rootObj] ~= nil or coloredObjects[rootObj] ~= nil then
        restoreOriginalVisualColor(rootObj)
    end
    if rootObj:IsA("Model") or rootObj:IsA("Folder") or rootObj:IsA("BasePart") then
        local desc = rootObj:GetDescendants()
        for i = 1, #desc do
            local d = desc[i]
            if origVisualProps[d] ~= nil or coloredObjects[d] ~= nil then
                restoreOriginalVisualColor(d)
            end
        end
    end
end

local function applyCompiledColor(inst, comp, allowMobHitFx)
    if not (inst and inst.Parent and comp) then
        return
    end
    if isBlockedEnemyOrForeignChar(inst) then
        local isAllowedMobParticle = allowMobHitFx == true
            and (inst:IsA("ParticleEmitter") or inst:IsA("Fire"))
            and not inst:FindFirstAncestorOfClass("Tool")
            and not inst:FindFirstAncestorOfClass("Accessory")
        if isAllowedMobParticle then
            local enemiesF = workspace:FindFirstChild("Enemies")
            if not (enemiesF and inst:IsDescendantOf(enemiesF)) then
                isAllowedMobParticle = false
            end
        end
        if not isAllowedMobParticle then
            if origVisualProps[inst] ~= nil or coloredObjects[inst] ~= nil then
                restoreOriginalVisualColor(inst)
            end
            return
        end
    end
    snapshotOriginalVisualColor(inst)
    local role = getInstanceRole(inst)
    local nextRole = (role % 3) + 1
    if inst:IsA("BasePart") then
        if inst:IsA("UnionOperation") and not inst.UsePartColor then
            inst.UsePartColor = true
        end
        if inst:IsA("MeshPart") and inst.TextureID ~= "" and isSafeToStripMesh(inst) then
            pcall(safeClearMeshPartTex, inst)
        end
        local tgtCol
        if isSolidFocalMesh(inst) then
            local sa = inst:FindFirstChildOfClass("SurfaceAppearance")
            if sa then
                pcall(safeSetSAColor, sa, comp.slots[1])
                pcall(safeSetSAEmissive, sa, comp.slots[2])
            end
            tgtCol = applyFocalHeadVisual(inst, comp)
        else
            tgtCol = comp.slots[(inst.Material == Enum.Material.Neon) and nextRole or role]
        end
        if inst.Color ~= tgtCol then
            inst.Color = tgtCol
        end
    elseif inst:IsA("SurfaceAppearance") then
        pcall(safeSetSAColor, inst, comp.slots[role])
        pcall(safeSetSAEmissive, inst, comp.slots[nextRole])
    elseif inst:IsA("SpecialMesh") or inst:IsA("FileMesh") then
        if state.stripPartTextures and inst.TextureId ~= "" and isSafeToStripMesh(inst.Parent) then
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
        local isTrailOrBeam = inst:IsA("Trail") or inst:IsA("Beam")
        local needBrightBoost = math.abs((comp.whiteScale or 1) - 1) > 0.04
            or math.abs(comp.brightness or 0) > 0.04
            or math.abs((comp.contrast or 1) - 1) > 0.04
        if needBrightBoost then
            if origFxBrightness[inst] == nil then
                origFxBrightness[inst] = inst.Brightness
            end
            local origBr = origFxBrightness[inst] or 1
            if origBr > 0.01 then
                local maxBr = isTrailOrBeam and math.max(origBr, 2.2) or 6
                local effBr = math.clamp(origBr * (comp.whiteScale or 1) * (0.85 + 0.15 * (comp.lightMult or 1)), 0.25, maxBr)
                if math.abs(inst.Brightness - effBr) > 0.01 then
                    inst.Brightness = effBr
                end
            end
        end
        local c1 = comp.slots[1]
        local isDarkRibbon = isTrailOrBeam and c1 and (0.299 * c1.R + 0.587 * c1.G + 0.114 * c1.B) < 0.18
        if isDarkRibbon then
            if origFxLightEmission[inst] == nil then
                origFxLightEmission[inst] = inst.LightEmission
            end
            if inst.LightEmission > 0.01 then
                inst.LightEmission = 0
            end
        elseif comp.whiteness and comp.whiteness > (isTrailOrBeam and 0.35 or 0.05) then
            if origFxLightEmission[inst] == nil then
                origFxLightEmission[inst] = inst.LightEmission
            end
            local tgtLe = math.max(origFxLightEmission[inst] or 0, math.clamp((isTrailOrBeam and 0.25 or 0.45) + comp.whiteness * 0.55, 0, 1))
            if math.abs(inst.LightEmission - tgtLe) > 0.01 then
                inst.LightEmission = tgtLe
            end
        elseif origFxLightEmission[inst] ~= nil then
            if math.abs(inst.LightEmission - origFxLightEmission[inst]) > 0.01 then
                inst.LightEmission = origFxLightEmission[inst]
            end
        end
        if isTrailOrBeam and isDragonTalonColoredRibbon(inst) then
            if inst.Texture ~= "" then
                pcall(safeClearRibbonTex, inst)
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
        local tgtDecalCol = comp.slots[role]
        if inst:IsA("Decal") and inst.Parent and inst.Parent.Name == "Wind" and inst.Parent.Parent == worldOrigin and inst.Parent:FindFirstChild("Mesh") then
            local isGreenTarget = (tgtDecalCol.G > tgtDecalCol.R + 0.15) and (tgtDecalCol.G > tgtDecalCol.B + 0.15)
            if not isGreenTarget then
                inst.Color3 = Color3.new(math.min(tgtDecalCol.R * 2.8, 3.0), tgtDecalCol.G * 0.18, math.min(tgtDecalCol.B * 2.8, 3.0))
            else
                inst.Color3 = tgtDecalCol
            end
        else
            inst.Color3 = tgtDecalCol
        end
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
            local srcCol = comp.slots[2] or comp.slots[1]
            -- Giảm mạnh ảnh hưởng màu tùy chỉnh lên lớp phủ màn hình (giữ 82-90% trắng + sàn sáng >= 0.68) để không che sáng hoặc làm tối/đỏ cả map
            local safeTintBase = Color3.new(
                math.max(srcCol.R, 0.35),
                math.max(srcCol.G, 0.35),
                math.max(srcCol.B, 0.35)
            )
            local whiteMix = math.clamp(0.80 + (comp.whiteness or 0) * 0.12, 0.80, 0.92)
            local softTint = safeTintBase:Lerp(Color3.new(1, 1, 1), whiteMix)
            inst.TintColor = Color3.new(
                math.max(softTint.R, 0.68),
                math.max(softTint.G, 0.68),
                math.max(softTint.B, 0.68)
            )
            if origCCBrightness[inst] == nil then
                origCCBrightness[inst] = inst.Brightness
            end
            inst.Brightness = math.clamp((origCCBrightness[inst] or 0) + (comp.whiteness or 0) * 0.08, -0.08, 0.12)
        end
    elseif inst:IsA("Atmosphere") then
        local neutralSky = Color3.fromRGB(214, 220, 232)
        local neutralDecay = Color3.fromRGB(178, 186, 200)
        inst.Color = comp.slots[1]:Lerp(neutralSky, 0.72)
        inst.Decay = comp.secondary:Lerp(neutralDecay, 0.75)
    end
end

-- Quản lý Sweep (Heartbeat 8Hz/20Hz) tách biệt với fxAnchors (RenderStepped chỉ chạy khi có anchor)
local sweepMgr = {}
do
    local sweepInsts = {}
    local sweepComps = {}
    local sweepExpires = {}
    local sweepIndex = {} -- Map O(1) khử trùng lặp
    local sweepCursor = 1
    local sweepLoopRunning = false
    local lastSweepPassClock = 0

    local fxAnchors = {}
    local anchorLoopRunning = false

    local function removeSweepAt(i)
        local inst = sweepInsts[i]
        if inst then
            sweepIndex[inst] = nil
        end
        local last = #sweepInsts
        if i ~= last then
            local moved = sweepInsts[last]
            sweepInsts[i] = moved
            sweepComps[i] = sweepComps[last]
            sweepExpires[i] = sweepExpires[last]
            if moved then
                sweepIndex[moved] = i
            end
        end
        sweepInsts[last] = nil
        sweepComps[last] = nil
        sweepExpires[last] = nil
    end

    local function runAnchorRenderLoop()
        while state.running and #fxAnchors > 0 do
            RunService.RenderStepped:Wait()
            if not state.running then
                break
            end
            local now = os.clock()
            local j = 1
            while j <= #fxAnchors do
                local fx = fxAnchors[j]
                local tgt = fx.target
                if not (tgt and tgt.Parent and fx.node and fx.node.Parent) or now > fx.expire then
                    if fx.node and fx.node.Parent then
                        fx.node:Destroy()
                    end
                    if fx.counted and state.activeFxCount > 0 then
                        state.activeFxCount = state.activeFxCount - 1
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
        anchorLoopRunning = false
    end

    local function runHeartbeatSweepLoop()
        while state.running and (#sweepInsts > 0 or os.clock() <= state.pooledWatchUntil or next(pooledPartOwnerCat) ~= nil) do
            RunService.Heartbeat:Wait()
            if not state.running then
                break
            end

            local now = os.clock()
            if now <= state.pooledWatchUntil and state.lastCastCategory and state.lastCastCompiled and scanPooledPartsNearPlayer and (now - state.lastPooledScanClock) >= 0.10 then
                state.lastPooledScanClock = now
                scanPooledPartsNearPlayer(state.lastCastCategory, state.lastCastCompiled)
            end

            if (now - lastSweepPassClock) >= 0.15 then
                lastSweepPassClock = now

                -- Chỉ duyệt đúng tập pooledPartOwnerCat (O(số part đang hoạt động)) thay vì toàn bộ pooledParts
                for part in pairs(pooledPartOwnerCat) do
                    if not (part and part.Parent) then
                        pooledPartOwnerCat[part] = nil
                    else
                        local pos = part.Position
                        if math.abs(pos.Y) >= 5e4 or math.abs(pos.X) >= 5e4 or math.abs(pos.Z) >= 5e4 then
                            coloredObjects[part] = nil
                            if fxOwner.detachColorLock then
                                fxOwner.detachColorLock(part)
                            end
                            local kids = part:GetChildren()
                            if #kids > 0 then
                                for _, d in ipairs(part:GetDescendants()) do
                                    coloredObjects[d] = nil
                                    if fxOwner.detachColorLock then
                                        fxOwner.detachColorLock(d)
                                    end
                                end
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
                        if isPooledHidden then
                            coloredObjects[inst] = nil
                            pooledPartOwnerCat[inst] = nil
                        end
                        removeSweepAt(i)
                    else
                        pcall(applyCompiledColor, inst, sweepComps[i])
                        i = i + 1
                    end
                end

                if fxOwner.pruneDeadLocks and (now - (state.lastLockPruneClock or 0)) >= 1.5 then
                    state.lastLockPruneClock = now
                    fxOwner.pruneDeadLocks()
                end
            end
        end
        sweepLoopRunning = false
    end

    function sweepMgr.ensureSweepLoop()
        if not sweepLoopRunning and state.running then
            sweepLoopRunning = true
            task.spawn(runHeartbeatSweepLoop)
        end
    end

    function sweepMgr.addAnchor(entry)
        fxAnchors[#fxAnchors + 1] = entry
        if not anchorLoopRunning and state.running then
            anchorLoopRunning = true
            task.spawn(runAnchorRenderLoop)
        end
    end

    function sweepMgr.addSweepTarget(inst, comp, holdSeconds)
        -- Nếu đối tượng hỗ trợ ColorLock (event-driven), chỉ gắn ColorLock chứ không nhồi vào sweepInsts
        if fxOwner.attachColorLock and fxOwner.attachColorLock(inst, comp) then
            return
        end
        local exp = os.clock() + math.max(holdSeconds or CFG.SWEEP_HOLD_SECONDS, 3.0)
        local existingIdx = sweepIndex[inst]
        if existingIdx then
            sweepComps[existingIdx] = comp
            if exp > sweepExpires[existingIdx] then
                sweepExpires[existingIdx] = exp
            end
            sweepMgr.ensureSweepLoop()
            return
        end
        if #sweepInsts < CFG.MAX_SWEEP_ITEMS then
            local idx = #sweepInsts + 1
            sweepInsts[idx] = inst
            sweepComps[idx] = comp
            sweepExpires[idx] = exp
            sweepIndex[inst] = idx
        else
            if sweepCursor > CFG.MAX_SWEEP_ITEMS or sweepCursor < 1 then
                sweepCursor = 1
            end
            local oldInst = sweepInsts[sweepCursor]
            if oldInst then
                sweepIndex[oldInst] = nil
            end
            sweepInsts[sweepCursor] = inst
            sweepComps[sweepCursor] = comp
            sweepExpires[sweepCursor] = exp
            sweepIndex[inst] = sweepCursor
            sweepCursor = sweepCursor + 1
        end
        sweepMgr.ensureSweepLoop()
    end

    function sweepMgr.cleanup()
        for j = 1, #fxAnchors do
            if fxAnchors[j].node and fxAnchors[j].node.Parent then
                pcall(safeDestroyInst, fxAnchors[j].node)
            end
        end
        table.clear(fxAnchors)
        table.clear(sweepInsts)
        table.clear(sweepComps)
        table.clear(sweepExpires)
        table.clear(sweepIndex)
        sweepCursor = 1
        state.activeFxCount = 0
    end
end

local function colorSingleWith(inst, comp, holdSeconds, allowMobHitFx)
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
        pcall(safeSetSAColor, inst, comp.slots[1])
        pcall(safeSetSAEmissive, inst, comp.slots[2])
        sweepMgr.addSweepTarget(inst, comp, holdSeconds)
        return
    end
    if not isVisualObject(inst) then
        return
    end

    pcall(applyCompiledColor, inst, comp, allowMobHitFx)
    if not (fxOwner and fxOwner.attachColorLock and fxOwner.attachColorLock(inst, comp)) then
        sweepMgr.addSweepTarget(inst, comp, holdSeconds)
    end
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
-- LOẠI BỎ GEPPO (SKYJUMP), Q-DASH, FLASHSTEP/KEN & HIỆU ỨNG DỒN DẬP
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

local dustMovementCache = setmetatable({}, { __mode = "k" })

local function isMovementNode(obj)
    local name = obj.Name
    if name == "DashTrail" then
        return (os.clock() - state.lastMovementClock) <= 0.45 and state.lastMovementClock > state.lastSkillTriggerClock
    elseif MOVEMENT_EXACT_NAMES[name] then
        return true
    elseif (name == "Motion" or name == "Motion2") and obj:FindFirstChild("ParticleEmitter1") and obj:FindFirstChild("ParticleEmitter2") then
        return true
    elseif name == "Dust" then
        -- Cache kết quả theo obj để tránh FindFirstChild đệ quy lặp lại O(N^2)
        local cached = dustMovementCache[obj]
        if cached ~= nil then
            return cached
        end
        local hasSm2 = obj:FindFirstChild("sm2") ~= nil
        if not hasSm2 then
            local kids = obj:GetChildren()
            for i = 1, math.min(#kids, 8) do
                if kids[i]:FindFirstChild("sm2") then
                    hasSm2 = true
                    break
                end
            end
        end
        dustMovementCache[obj] = hasSm2
        return hasSm2
    elseif name == "eff" and obj:FindFirstChild("Attachment2") and obj:FindFirstChild("Attachment_") then
        return true
    elseif name == "Effect" and obj:FindFirstChild("ParticleColor1") and obj:FindFirstChild("ParticleColor2") and obj:FindFirstChild("Blur") then
        return true
    elseif name == "Lines1" or name == "Lines2" then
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

local function isMovementSuppressedForSpawn(inst, root, isOwnGhost, isCharChild, hasInferredCat, knownPos)
    if isMovementDashOrGeppo(inst) then
        return true
    end
    if isOwnGhost or hasInferredCat or (fxOwner.hasRecentBindableForInst and fxOwner.hasRecentBindableForInst(inst, knownPos)) then
        return false
    end
    local now = os.clock()
    if (fxOwner.isAnyLocalToolHolding and fxOwner.isAnyLocalToolHolding()) or (now - state.lastSkillTriggerClock) <= 0.55 then
        return false
    end
    local isDodgeFlag = (state.globalState and state.globalState.Dodging == true)
    local isRecentMove = (now - state.lastMovementClock) <= 0.38
    if not (isDodgeFlag or isRecentMove) then
        return false
    end
    if state.lastSkillTriggerClock >= state.lastMovementClock and (now - state.lastSkillTriggerClock) <= 2.4 then
        return false
    end
    if (isRecentMove and state.lastMovementClock >= state.lastSkillTriggerClock)
        or (isDodgeFlag and (state.lastMovementClock >= state.lastSkillTriggerClock or (now - state.lastSkillTriggerClock) > 2.4))
    then
        if isCharChild then
            return true
        end
        if root then
            local pos = knownPos or getInstanceWorldPosition(inst)
            if not pos or (pos - root.Position).Magnitude <= 45 then
                return true
            end
        end
    end
    return false
end

-- ============================================================================
-- HIỆU ỨNG TĂNG CƯỜNG CHIÊU (TRAIL + BURST NHẸ, KHÔNG TẠO POINTLIGHT)
-- ============================================================================
local enhanceSkillSpawnPart
do
    local FX_TEX_WAVE  = "rbxassetid://2812352733"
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

    enhanceSkillSpawnPart = function(part, comp)
        if not (state.impactDetailsEnabled and comp and state.running and part and part.Parent) then
            return
        end
        if not part:IsA("BasePart") or part:IsA("Terrain") then
            return
        end
        local char = LocalPlayer.Character
        if char and part:IsDescendantOf(char) then
            return
        end
        if isMovementDashOrGeppo(part) or part.Transparency >= 0.92 or BODY_PART_NAMES[part.Name] then
            return
        end
        local pName = part.Name
        if pName == "AlignMover" or pName == "WeldPart" or pName == "CameraFocus" or pName == "RootPart" or pName:find("Ghost", 1, true) then
            return
        end
        if part:FindFirstAncestor("Ghost1") or part:FindFirstAncestor("Ghost2") or part:FindFirstAncestor("Ghost3")
            or part:FindFirstAncestor("BigGhost") or part:FindFirstAncestor("GhostModel")
        then
            return
        end

        local now = os.clock()
        if enhancedParts[part] and now < enhancedParts[part] then
            return
        end
        if (now - state.lastEnhanceClock) < CFG.SKILL_FX_COOLDOWN or state.activeFxCount >= CFG.MAX_ACTIVE_ENHANCEMENTS then
            return
        end
        local szCheck = part.Size
        local preMax = math.max(szCheck.X, szCheck.Y, szCheck.Z)
        if preMax < 0.7 or (state.activeFxCount >= 4 and preMax < 1.35) then
            return
        end

        state.lastEnhanceClock = now
        enhancedParts[part] = now + 2.5
        state.activeFxCount = state.activeFxCount + 1

        task.defer(function()
            if not (state.running and state.impactDetailsEnabled and part and part.Parent) then
                if state.activeFxCount > 0 then
                    state.activeFxCount = state.activeFxCount - 1
                end
                return
            end

            local okPos, partCFrame, partSize = pcall(function()
                return part.CFrame, part.Size
            end)
            if not okPos or not partCFrame then
                if state.activeFxCount > 0 then
                    state.activeFxCount = state.activeFxCount - 1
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
            sweepMgr.addAnchor({
                node = fxNode,
                target = part,
                expire = os.clock() + 0.48,
                counted = true
            })

            wave:Emit(1)
            streak:Emit(4)
            task.delay(0.08, function()
                if state.running and fxNode.Parent and part.Parent then
                    wave:Emit(1)
                    streak:Emit(4)
                end
            end)
        end)
    end
end

-- ============================================================================
-- BỘ LỌC QUYỀN SỞ HỮU LOCALPLAYER (CACHE FOLDER TRƯỚC, KHÔNG GETDESCENDANTS)
-- ============================================================================
(function()
    local EffectSvc = ReplicatedStorage:FindFirstChild("Effect")
    local ecRoot = ReplicatedStorage:FindFirstChild("EffectContainer")

    -- 5 luồng cửa sổ độc lập hoàn toàn theo từng slot (Melee / Sword / Gun / Fruit / Race)
    local SLOT_CATS = { "Melee", "Sword", "Gun", "Fruit", "Race" }
    local slotWindows = { Melee = {}, Sword = {}, Gun = {}, Fruit = {}, Race = {} }
    local castStreams = {}
    local slotActionAt = { Melee = 0, Sword = 0, Gun = 0, Fruit = 0, Race = 0 }
    local function pushSlotWindow(entry)
        local c = entry and entry.cat
        local bucket = c and slotWindows[c]
        if not bucket then
            return
        end
        if #bucket >= 48 then
            local nowP = os.clock()
            local dropIdx = nil
            for bi = 1, #bucket do
                if nowP > (bucket[bi].expire or 0) then
                    dropIdx = bi
                    break
                end
            end
            if not dropIdx then
                for bi = 1, #bucket do
                    if bucket[bi].isPreWarm then
                        dropIdx = bi
                        break
                    end
                end
            end
            table.remove(bucket, dropIdx or 1)
        end
        bucket[#bucket + 1] = entry
    end
    local function hasAnySlotWindow()
        for i = 1, #SLOT_CATS do
            if #slotWindows[SLOT_CATS[i]] > 0 then
                return true
            end
        end
        return false
    end
    local foreignWindows = {}
    local recentOwnEffClock = {}
    local recentForeignEffClock = {}
    local recentOwnWeaponClock = {}
    local recentForeignWeaponClock = {}
    local ownedFolderComp = setmetatable({}, { __mode = "k" })
    local ownedFolderExplicit = setmetatable({}, { __mode = "k" })
    local foreignFolders = setmetatable({}, { __mode = "k" })
    local treeBreakZones = {}
    local function recordTreeBreakZone(treeObj)
        if typeof(treeObj) ~= "Instance" then
            return
        end
        local okP, cf = pcall(function()
            return treeObj:IsA("Model") and treeObj:GetPivot() or (treeObj:IsA("BasePart") and treeObj.CFrame or nil)
        end)
        local p = (okP and typeof(cf) == "CFrame") and cf.Position or getInstanceWorldPosition(treeObj)
        if p then
            if #treeBreakZones >= 24 then
                table.remove(treeBreakZones, 1)
            end
            treeBreakZones[#treeBreakZones + 1] = { pos = p, expire = os.clock() + 2.8 }
        end
    end
    local function isNearTreeBreakZone(pos)
        if not pos or #treeBreakZones == 0 then
            return false
        end
        local now = os.clock()
        for i = #treeBreakZones, 1, -1 do
            local z = treeBreakZones[i]
            if now > z.expire then
                table.remove(treeBreakZones, i)
            elseif (pos - z.pos).Magnitude <= 38 then
                return true
            end
        end
        return false
    end
    local lastOwnActionAt = 0
    local lastOwnCombatAt = 0
    local lastOwnActionCat = nil
    local lastRaceCastAt = 0
    local lastLocalPortalAt = 0
    local lastForeignPortalAt = 0

    local colorLockConns = setmetatable({}, { __mode = "k" })
    local texLockConns = setmetatable({}, { __mode = "k" })
    local lockedComps = setmetatable({}, { __mode = "k" })
    local lockApplying = setmetatable({}, { __mode = "k" })
    local lockedInstList = {}
    local lockedInstIndex = {}
    local lockedCursor = 1
    local grabWatchConns = setmetatable({}, { __mode = "k" })
    local preSyncedInst = setmetatable({}, { __mode = "k" })
    local preSyncedAt = setmetatable({}, { __mode = "k" })
    local originWatchConns = setmetatable({}, { __mode = "k" })
    local holdingConns = setmetatable({}, { __mode = "k" })
    local activeHoldBools = setmetatable({}, { __mode = "k" })
    local lastHoldingTrueAt = 0
    local cachedOtherHrps = {}
    local cachedOtherPlayerHrps = {}
    local cachedOtherHrpsAt = 0
    local emberConn = nil

    local PERSISTENT_POOL_NAMES = {
        Part_IclesPooled = true,
        LightningCache = true,
        SkinnedCylinders = true,
        AttachmentPairContainer = true,
        SubFolder = true,
        Debris = true,
        Effects = true,
        InteractiveEffects = true,
        Slash = true,
        Effect = true,
        Projectiles = true,
        Particles = true,
        VFX = true
    }

    -- Snapshot các thư mục cố định đã tồn tại sẵn trong _WorldOrigin và Terrain để KHÔNG BAO GIỜ cache quyền sở hữu trên thư mục dùng chung
    local PERSISTENT_ROOT_FOLDERS = setmetatable({}, { __mode = "k" })
    for _, ch in ipairs(worldOrigin:GetChildren()) do
        if ch:IsA("Folder") or ch:IsA("Model") then
            PERSISTENT_ROOT_FOLDERS[ch] = true
        end
    end
    for _, ch in ipairs(workspace.Terrain:GetChildren()) do
        if ch:IsA("Folder") or ch:IsA("Model") then
            PERSISTENT_ROOT_FOLDERS[ch] = true
        end
    end

    function fxOwner.clearFolderCache()
        table.clear(ownedFolderComp)
        table.clear(ownedFolderExplicit)
        table.clear(foreignFolders)
    end

    function fxOwner.onWeaponSwitched(newCat, newWeaponKey)
        local now = os.clock()
        for ci = 1, #SLOT_CATS do
            local bucket = slotWindows[SLOT_CATS[ci]]
            for i = #bucket, 1, -1 do
                local w = bucket[i]
                local isPrewarm = w.isPreWarm or (type(w.eff) == "string" and w.eff:sub(1, 8) == "prewarm.")
                local diffWeapon = (w.cat ~= newCat) or (newWeaponKey ~= nil and newWeaponKey ~= "" and w.weaponKey ~= newWeaponKey)
                -- Chỉ dọn cửa sổ đã hết hạn hoặc prewarm đã cũ (> 2.2s); GIỮ NGUYÊN 100% luồng chiêu thật VÀ prewarm vừa bấm (<= 2.2s) của slot trước để đổi vũ khí nhanh giữa combo không bị mất màu giữa chừng!
                local isStalePrewarm = isPrewarm and diffWeapon and (now - (w.createdAt or 0)) > 2.2
                if now > (w.expire or 0) or isStalePrewarm then
                    table.remove(bucket, i)
                end
            end
        end
        if newCat and newWeaponKey and newWeaponKey ~= "" then
            weaponCfg.lastCastKey[newCat] = newWeaponKey
            local newComp = getCompiledFor(newCat, newWeaponKey)
            if state.lastCastCategory == newCat then
                state.lastCastCompiled = newComp
            end
        end
    end

    -- =========================================================================
    -- HỆ THỐNG ĐỔI MÀU MODEL BIẾN HÌNH (13 TRÁI — KHÔNG NHỰA, CHỈ LOCALPLAYER)
    -- Tầng 1: SurfaceAppearance.Color (giữ nguyên ColorMap/NormalMap/RoughnessMap/MetalnessMap)
    -- Tầng 2: Neon / ForceField / ParticleEmitter / Trail / Beam / PointLight
    -- Tầng 3: MeshPart/SpecialMesh đời cũ -> giữ nguyên TextureID, tint nhẹ + Highlight bán trong suốt
    -- Tầng 4: Snapshot đầy đủ thuộc tính gốc để hoàn nguyên 100% khi tắt hoặc chọn Mặc định
    -- =========================================================================
    local transformOrigProps = setmetatable({}, { __mode = "k" })
    local transformHighlights = setmetatable({}, { __mode = "k" })
    local TRANSFORM_RIG_HINTS = {
        "fullbody", "bird", "tori", "wings", "hybridphoenixbf", "phoenixbf", "phoenixhybridmodel", "fullbodytori", "phoenix",
        "westerndragonrig", "easternbloxfruitsdragon", "easterndragon", "dragonhybrid", "dragonhead", "dragonwest", "dragoneast", "dragonxvisuals", "dragon",
        "empyrean", "kitsunetail", "kitsune", "armgalaxytransformed",
        "yetirig", "fiendyeti", "redyeti", "yeticlone", "yetiflooreffects", "yeti",
        "gasrig", "hellfire", "gasdomain", "groundgas", "hellfiregaseffects", "chainsawblade", "gas",
        "buddhatransform", "buddha", "buddha2",
        "hydrarig", "hydra", "venom",
        "dinotail", "trex", "dino",
        "mammothaccessory", "mammoth", "rigweld",
        "tigerrig", "tigerclone", "leopardrig", "leopardrigclone", "leopard", "tiger", "werewolf",
        "diamondshard", "diamond",
        "eaglewings", "falconwings", "falconflight", "eagle",
        "gear2effect", "gear2ring",
        "beast", "hybrid"
    }
    local TRANSFORM_BODY_SKIP = {
        HumanoidRootPart = true, Head = true, Torso = true, UpperTorso = true, LowerTorso = true,
        LeftArm = true, RightArm = true, LeftLeg = true, RightLeg = true,
        ["Left Arm"] = true, ["Right Arm"] = true, ["Left Leg"] = true, ["Right Leg"] = true,
        LeftUpperArm = true, LeftLowerArm = true, LeftHand = true,
        RightUpperArm = true, RightLowerArm = true, RightHand = true,
        LeftUpperLeg = true, LeftLowerLeg = true, LeftFoot = true,
        RightUpperLeg = true, RightLowerLeg = true, RightFoot = true
    }

    local function checkLocalTransformedState(lChar)
        if not lChar then
            return false
        end
        local charTfVal = lChar:FindFirstChild("Transformed") or lChar:FindFirstChild("IsTransformed")
        if lChar:GetAttribute("Transformed") == true
            or lChar:GetAttribute("IsTransformed") == true
            or (charTfVal ~= nil and ((not charTfVal:IsA("BoolValue")) or charTfVal.Value == true))
            or lChar:FindFirstChild("FullBody") ~= nil
            or lChar:FindFirstChild("buddhaTransform") ~= nil
            or lChar:FindFirstChild("WesternDragonRig") ~= nil
            or lChar:FindFirstChild("YetiRig") ~= nil
            or lChar:FindFirstChild("GasRig") ~= nil
            or lChar:FindFirstChild("TigerRig") ~= nil
            or lChar:FindFirstChild("HydraRig") ~= nil
        then
            return true
        end
        for _, item in ipairs(lChar:GetChildren()) do
            if item:IsA("Tool") then
                local bv = item:FindFirstChild("IsTransformed") or item:FindFirstChild("Transformed")
                if bv and bv:IsA("BoolValue") and bv.Value == true then
                    return true
                end
            end
        end
        local bp = LocalPlayer:FindFirstChild("Backpack")
        if bp then
            for _, item in ipairs(bp:GetChildren()) do
                if item:IsA("Tool") then
                    local bv = item:FindFirstChild("IsTransformed") or item:FindFirstChild("Transformed")
                    if bv and bv:IsA("BoolValue") and bv.Value == true then
                        return true
                    end
                end
            end
        end
        return false
    end

    local function isTransformRigNode(inst, lChar, precomputedTransformed)
        if not (inst and lChar) then
            return false
        end
        if inst:IsDescendantOf(lChar) then
            if inst:FindFirstAncestor("EquippedWeapon") or inst:FindFirstAncestorOfClass("Tool") then
                return false
            end
            if classifier.isRaceVfxInstance(inst) then
                return false
            end
            local isTransformedAttr = precomputedTransformed
            if isTransformedAttr == nil then
                isTransformedAttr = checkLocalTransformedState(lChar)
            end
            local cur = inst
            local steps = 0
            while cur and cur ~= lChar and steps < 7 do
                local nk = normalizeWeaponKey(cur.Name)
                if nk ~= "" then
                    for i = 1, #TRANSFORM_RIG_HINTS do
                        if nk:find(TRANSFORM_RIG_HINTS[i], 1, true) then
                            return true
                        end
                    end
                end
                cur = cur.Parent
                steps = steps + 1
            end
            if isTransformedAttr then
                if inst:IsA("SurfaceAppearance") or inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") or inst:IsA("Light") then
                    return true
                end
                if inst:IsA("BasePart") and not TRANSFORM_BODY_SKIP[inst.Name] then
                    return true
                end
            end
        end
        return false
    end

    local function restoreTransformVisuals()
        for obj, orig in pairs(transformOrigProps) do
            if obj and obj.Parent then
                pcall(function()
                    if obj:IsA("SurfaceAppearance") then
                        obj.Color = orig.Color
                    elseif obj:IsA("BasePart") then
                        obj.Color = orig.Color
                    elseif obj:IsA("SpecialMesh") then
                        obj.VertexColor = orig.VertexColor
                    elseif obj:IsA("ParticleEmitter") or obj:IsA("Trail") or obj:IsA("Beam") then
                        obj.Color = orig.Color
                    elseif obj:IsA("Light") then
                        obj.Color = orig.Color
                    end
                end)
            end
            transformOrigProps[obj] = nil
        end
        for mdl, hl in pairs(transformHighlights) do
            if hl and hl.Parent then
                pcall(function() hl:Destroy() end)
            end
            transformHighlights[mdl] = nil
        end
    end

    local function applyTransformNode(obj, comp, rigModel)
        if not (obj and obj.Parent and comp) then
            return
        end
        local c1 = comp.primary or comp.c1
        local c2 = comp.secondary or comp.c2 or c1
        local c3 = comp.accent or comp.tertiary or comp.c3 or c2
        if not c1 then
            return
        end
        local lowN = obj.Name:lower()
        if obj:IsA("SurfaceAppearance") then
            if not transformOrigProps[obj] then
                transformOrigProps[obj] = { Color = obj.Color }
            end
            local isAccent = lowN:find("wing", 1, true) or lowN:find("accent", 1, true) or lowN:find("eye", 1, true) or lowN:find("horn", 1, true)
            pcall(function()
                obj.Color = isAccent and c2 or c1
            end)
        elseif obj:IsA("BasePart") then
            local lCharNow = LocalPlayer.Character
            if obj.Parent == lCharNow and TRANSFORM_BODY_SKIP[obj.Name] and obj.Material ~= Enum.Material.Neon and obj.Material ~= Enum.Material.ForceField then
                return
            end
            local sa = obj:FindFirstChildWhichIsA("SurfaceAppearance")
            if sa then
                applyTransformNode(sa, comp, rigModel)
                return
            end
            if obj.Material == Enum.Material.Neon or obj.Material == Enum.Material.ForceField or lowN:find("diamond", 1, true) or lowN:find("eye", 1, true) then
                if not transformOrigProps[obj] then
                    transformOrigProps[obj] = { Color = obj.Color }
                end
                local pick = (lowN:find("eye", 1, true) or lowN:find("core", 1, true)) and c3 or (lowN:find("neon", 1, true) and c2 or c1)
                pcall(function() obj.Color = pick end)
            else
                if not transformOrigProps[obj] then
                    transformOrigProps[obj] = { Color = obj.Color }
                end
                pcall(function()
                    obj.Color = transformOrigProps[obj].Color:Lerp(c1, 0.72)
                end)
                local sm = obj:FindFirstChildWhichIsA("SpecialMesh")
                if sm then
                    if not transformOrigProps[sm] then
                        transformOrigProps[sm] = { VertexColor = sm.VertexColor }
                    end
                    pcall(function()
                        sm.VertexColor = Vector3.new(c1.R, c1.G, c1.B)
                    end)
                end
                if rigModel and rigModel:IsA("Model") and not transformHighlights[rigModel] then
                    local okHl, hl = pcall(function()
                        local h = Instance.new("Highlight")
                        h.Name = "ModSkinFxTransformHL"
                        h.FillColor = c1
                        h.OutlineColor = c2
                        h.FillTransparency = 0.78
                        h.OutlineTransparency = 0.45
                        h.DepthMode = Enum.HighlightDepthMode.Occluded
                        h.Adornee = rigModel
                        h.Parent = rigModel
                        return h
                    end)
                    if okHl and hl then
                        transformHighlights[rigModel] = hl
                    end
                end
            end
        elseif obj:IsA("ParticleEmitter") or obj:IsA("Trail") or obj:IsA("Beam") then
            if not transformOrigProps[obj] then
                transformOrigProps[obj] = { Color = obj.Color }
            end
            pcall(function()
                obj.Color = ColorSequence.new({
                    ColorSequenceKeypoint.new(0, c1),
                    ColorSequenceKeypoint.new(0.5, c2),
                    ColorSequenceKeypoint.new(1, c3),
                })
            end)
        elseif obj:IsA("Light") then
            if not transformOrigProps[obj] then
                transformOrigProps[obj] = { Color = obj.Color }
            end
            pcall(function() obj.Color = c2 end)
        end
    end

    local function syncLocalTransformModels()
        if not state.running or not state.transformColorEnabled then
            restoreTransformVisuals()
            return
        end
        local nowTf = os.clock()
        if state.lastTransformSyncClock and (nowTf - state.lastTransformSyncClock) < 0.14 then
            return
        end
        state.lastTransformSyncClock = nowTf
        local lChar = LocalPlayer.Character
        if not lChar then
            return
        end
        local fruitKey = nil
        for _, cont in ipairs({ lChar, LocalPlayer:FindFirstChild("Backpack") }) do
            if cont then
                for _, item in ipairs(cont:GetChildren()) do
                    if item:IsA("Tool") and classifier.getToolCategory(item) == "Fruit" then
                        fruitKey = registerWeaponDisplay("Fruit", item.Name)
                        break
                    end
                end
            end
            if fruitKey then break end
        end
        fruitKey = fruitKey or resolveTargetWeaponKey("Fruit", nil)
        local comp = getCompiledFor("Fruit", fruitKey)
        if not comp then
            restoreTransformVisuals()
            return
        end
        for mdl, hl in pairs(transformHighlights) do
            if mdl and mdl.Parent and hl and hl.Parent then
                pcall(function()
                    hl.FillColor = comp.primary or comp.c1
                    hl.OutlineColor = comp.secondary or comp.c2 or comp.primary or comp.c1
                end)
            else
                transformHighlights[mdl] = nil
            end
        end
        local isTransformedNow = checkLocalTransformedState(lChar)
        for _, desc in ipairs(lChar:GetDescendants()) do
            if isTransformRigNode(desc, lChar, isTransformedNow) then
                local rigMdl = desc:FindFirstAncestorOfClass("Model")
                if rigMdl == lChar then
                    rigMdl = nil
                end
                applyTransformNode(desc, comp, rigMdl)
            end
        end
        -- Chi quet _WorldOrigin khi dang thuc su bien hinh (tranh quet thua gay drop FPS luc tung chieu thuong)
        if isTransformedNow and worldOrigin then
            local lRootTf = lChar:FindFirstChild("HumanoidRootPart")
            if lRootTf then
                for _, ch in ipairs(worldOrigin:GetChildren()) do
                    local lowCh = ch.Name:lower()
                    local isOwnOriginRig = (ch.Name == LocalPlayer.Name)
                        or (lowCh:find("easterndragon", 1, true) ~= nil)
                        or (lowCh == "halo" or lowCh == "handaura")
                    if isOwnOriginRig and not isBlockedEnemyOrForeignChar(ch) then
                        local chPos = getInstanceWorldPosition(ch)
                        if not chPos or (chPos - lRootTf.Position).Magnitude <= 140 then
                            for _, d in ipairs(ch:GetDescendants()) do
                                if d:IsA("SurfaceAppearance") or d:IsA("BasePart") or d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") then
                                    applyTransformNode(d, comp, ch:IsA("Model") and ch or nil)
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    fxOwner.syncLocalTransformModels = syncLocalTransformModels
    fxOwner.restoreTransformVisuals = restoreTransformVisuals


    function fxOwner.onSkinColorChanged(cat, wKey, themeOrNil)
        if cat and wKey and wKey ~= "" then
            local pref = cat .. "::" .. wKey .. "::"
            for ck in pairs(compiledCache) do
                if ck:sub(1, #pref) == pref then
                    compiledCache[ck] = nil
                end
            end
        else
            table.clear(compiledCache)
        end
        if cat and slotWindows[cat] then
            for folder, c in pairs(ownedFolderComp) do
                if (type(c) == "table" and c.category == cat and (not wKey or wKey == "" or c.weaponKey == wKey)) or c == "OFF" then
                    ownedFolderComp[folder] = nil
                end
            end
            for instKey, c in pairs(preSyncedInst) do
                if type(c) == "table" and c.category == cat and (not wKey or wKey == "" or c.weaponKey == wKey) then
                    preSyncedInst[instKey] = nil
                end
            end
            local bucket = slotWindows[cat]
            for i = #bucket, 1, -1 do
                local w = bucket[i]
                if not wKey or wKey == "" or w.weaponKey == wKey then
                    table.remove(bucket, i)
                end
            end
            local s = castStreams[cat]
            if s and (not wKey or wKey == "" or s.weaponKey == wKey) then
                local liveComp = getCompiledFor(cat, s.weaponKey)
                s.comp = liveComp
                s.off = (liveComp == nil)
            end
        else
            table.clear(ownedFolderComp)
            table.clear(preSyncedInst)
            for ci = 1, #SLOT_CATS do
                table.clear(slotWindows[SLOT_CATS[ci]])
            end
        end
        if cat and wKey and wKey ~= "" then
            local newComp = getCompiledFor(cat, wKey)
            for i = #lockedInstList, 1, -1 do
                local inst = lockedInstList[i]
                local lc = inst and lockedComps[inst]
                if lc and lc.category == cat and (not lc.weaponKey or lc.weaponKey == wKey) then
                    if newComp then
                        lockedComps[inst] = newComp
                        pcall(applyCompiledColor, inst, newComp)
                    else
                        fxOwner.detachColorLock(inst)
                    end
                end
            end
            if state.lastCastCategory == cat and (weaponCfg.lastCastKey[cat] == wKey or not weaponCfg.lastCastKey[cat]) then
                state.lastCastCompiled = newComp
            end
        end
        if cat == "Fruit" or cat == nil then
            task.defer(syncLocalTransformModels)
        end
    end


    local function weaponKeysMatch(a, b)
        if not a or not b or a == "" or b == "" then
            return false
        end
        if a == b then
            return true
        end
        return (a == "lightning" and b == "rumble") or (a == "rumble" and b == "lightning")
    end

    local SHARED_CROSS_EFFECTS = {
        ["blastlayer"] = true, ["spriteslice"] = true, ["trailslash"] = true,
        ["slash"] = true, ["swordslash"] = true, ["traveltrail"] = true,
        ["chop.punch"] = true, ["rubber.transformed.axe"] = true,
        ["superhumanv2.travel"] = true, ["dough.misc.debris.trail"] = true,
        ["dough.explosions.dripscatter"] = true, ["dough.misc.drip.generic"] = true,
        ["dough.shockwaves.slash"] = true, ["ope-ope.lightning.explosion"] = true,
        ["portal.createportal"] = true, ["hit.combat"] = true, ["ember"] = true,
        ["ringwind"] = true, ["expandring"] = true, ["groundsmash"] = true,
        ["basicexplosion"] = true, ["bangexplosion"] = true, ["dustexplosion"] = true,
        ["fireexplosion"] = true, ["wind"] = true, ["windlayer"] = true,
        ["windknockback"] = true, ["windslash"] = true, ["windtornado"] = true,
        ["highlight"] = true, ["emitparticles"] = true, ["m1weldfor"] = true,
        ["visualizepart"] = true, ["clonefade"] = true, ["afterimage"] = true,
        ["afterimagemove"] = true, ["dusttrail"] = true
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
        local pl = Players:GetPlayerFromCharacter(obj)
        if pl then
            return pl
        end
        local mdl = obj:FindFirstAncestorOfClass("Model")
        local guard = 0
        while mdl and mdl ~= workspace and guard < 6 do
            local p = Players:GetPlayerFromCharacter(mdl)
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

    local function extractVecFromVal(v)
        local tv = typeof(v)
        if tv == "Vector3" then
            return v.Magnitude > 0.01 and v or nil
        elseif tv == "CFrame" then
            return v.Position.Magnitude > 0.01 and v.Position or nil
        elseif tv == "RaycastResult" then
            return (v.Position and v.Position.Magnitude > 0.01) and v.Position or nil
        elseif tv == "Instance" then
            if v:IsA("CFrameValue") and v.Value.Position.Magnitude > 0.01 then
                return v.Value.Position
            elseif v:IsA("Vector3Value") and v.Value.Magnitude > 0.01 then
                return v.Value
            else
                return getInstanceWorldPosition(v)
            end
        elseif tv == "table" then
            local p = v.Position or v.position or v.Pos or v.pos
            if typeof(p) == "Vector3" and p.Magnitude > 0.01 then
                return p
            elseif typeof(p) == "CFrame" and p.Position.Magnitude > 0.01 then
                return p.Position
            elseif v[1] ~= nil then
                local p1 = v[1]
                if typeof(p1) == "Vector3" and p1.Magnitude > 0.01 then
                    return p1
                elseif typeof(p1) == "RaycastResult" and p1.Position.Magnitude > 0.01 then
                    return p1.Position
                end
            end
        end
        return nil
    end

    local function extractParamPos(params)
        if type(params) ~= "table" then
            return nil
        end
        for _, k in ipairs({
            "ExplosionCFrame", "TeleportStart", "FirePosition", "TargetPos", "targetPos", "TopCFrame",
            "TargetPosition", "targetPosition", "TargetCFrame", "RayData", "FloorRay",
            "hitPos", "impactPos", "ImpactPos", "HitPos", "HitPosition", "EndCF", "EndCFrame", "SlashCF", "StartCF", "CF1",
            "EndPosition", "EndPoint", "endPoint", "spherePosition", "dragStartPoint", "goalPos", "goalCF", "SlashCFrame", "MousePos",
            "VictimCF", "UserCF", "StartPos", "Origin", "origin", "originPos",
            "Position", "StartCFrame", "CFrameGoal", "CFrame", "cframe", "CF", "Start", "PositionObject"
        }) do
            local p = extractVecFromVal(params[k])
            if p then
                return p
            end
        end
        for _, k in ipairs({ "HitRoot", "EnemyRoot", "VictimRoot", "victimRoot", "VictimChar", "Root", "root", "HRP", "hrp", "RootPart", "OriginPart", "Character", "Char", "char" }) do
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

    local function extractParamSecondaryPos(params, primaryPos)
        if type(params) ~= "table" then
            return nil
        end
        for _, k in ipairs({
            "TargetPos", "targetPos", "TopCFrame", "TargetPosition", "TargetCFrame", "RayData", "FloorRay",
            "FirePosition", "TeleportStart", "VictimCF", "VictimRoot", "victimRoot",
            "MousePos", "EndCFrame", "EndCF", "SlashCF", "StartCF", "CF1", "EndPosition", "EndPoint", "endPoint", "spherePosition", "dragStartPoint", "hitPos", "impactPos", "ImpactPos",
            "goalPos", "goalCF", "SlashCFrame", "StartPos", "Origin", "origin", "originPos",
            "StartCFrame", "CFrame", "cframe", "CF", "UserCF", "CFrameGoal", "Position", "PositionObject"
        }) do
            local p = extractVecFromVal(params[k])
            if p and (not primaryPos or (p - primaryPos).Magnitude > 14) then
                return p
            end
        end
        local baseCF = (typeof(params.CFrame) == "CFrame" and params.CFrame)
            or (typeof(params.StartCFrame) == "CFrame" and params.StartCFrame)
            or (typeof(params.UserCF) == "CFrame" and params.UserCF)
            or nil
        if baseCF then
            local fwd = (baseCF * CFrame.new(0, 0, -32)).Position
            if not primaryPos or (fwd - primaryPos).Magnitude > 18 then
                return fwd
            end
        end
        return nil
    end

    local function isNpcOrForeignCharacter(inst)
        if typeof(inst) ~= "Instance" then
            return false
        end
        local lChar = LocalPlayer.Character
        if lChar and (inst == lChar or inst:IsDescendantOf(lChar)) then
            return false
        end
        local enemiesFolder = workspace:FindFirstChild("Enemies")
        if enemiesFolder and inst:IsDescendantOf(enemiesFolder) then
            return true
        end
        local npcsFolder = workspace:FindFirstChild("NPCs")
        if npcsFolder and inst:IsDescendantOf(npcsFolder) then
            return true
        end
        local mdl = inst:IsA("Model") and inst or inst:FindFirstAncestorOfClass("Model")
        if mdl and mdl ~= lChar and mdl:FindFirstChildOfClass("Humanoid") then
            return true
        end
        return false
    end

    local function refreshOtherHrps(now)
        if (now - cachedOtherHrpsAt) <= 0.20 then
            return cachedOtherHrps, cachedOtherPlayerHrps
        end
        cachedOtherHrpsAt = now
        table.clear(cachedOtherHrps)
        table.clear(cachedOtherPlayerHrps)
        local _, lRoot = getCharRoot()
        local lPos = lRoot and lRoot.Position or nil
        for _, pl in ipairs(Players:GetPlayers()) do
            if pl ~= LocalPlayer then
                local ch = pl.Character
                local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
                if hrp then
                    cachedOtherPlayerHrps[#cachedOtherPlayerHrps + 1] = hrp
                end
            end
        end
        local enemiesFolder = workspace:FindFirstChild("Enemies")
        if enemiesFolder then
            for _, mob in ipairs(enemiesFolder:GetChildren()) do
                local hrp = mob:FindFirstChild("HumanoidRootPart")
                if hrp then
                    if not lPos then
                        cachedOtherHrps[#cachedOtherHrps + 1] = hrp
                    else
                        local diff = hrp.Position - lPos
                        if diff:Dot(diff) <= 176400 then
                            cachedOtherHrps[#cachedOtherHrps + 1] = hrp
                        end
                    end
                end
            end
        end
        return cachedOtherHrps, cachedOtherPlayerHrps
    end

    local function getDistancesForPos(pos)
        if not pos then
            return nil, nil, nil
        end
        local dLocal, dOtherSq, dOtherPlayerSq = nil, nil, nil
        local _, lRoot = getCharRoot()
        if lRoot then
            dLocal = (pos - lRoot.Position).Magnitude
        end
        local mobHrps, pHrps = refreshOtherHrps(os.clock())
        for i = 1, #pHrps do
            local hrp = pHrps[i]
            if hrp.Parent then
                local diff = pos - hrp.Position
                local sq = diff:Dot(diff)
                if not dOtherPlayerSq or sq < dOtherPlayerSq then
                    dOtherPlayerSq = sq
                end
            end
        end
        dOtherSq = dOtherPlayerSq
        for i = 1, #mobHrps do
            local hrp = mobHrps[i]
            if hrp.Parent then
                local diff = pos - hrp.Position
                local sq = diff:Dot(diff)
                if not dOtherSq or sq < dOtherSq then
                    dOtherSq = sq
                end
            end
        end
        return dLocal, (dOtherSq and math.sqrt(dOtherSq) or nil), (dOtherPlayerSq and math.sqrt(dOtherPlayerSq) or nil)
    end

    local function classifyEffectPath(effName, params, fallbackCat)
        local low = type(effName) == "string" and effName:lower() or ""
        local dot = low:find(".", 1, true)
        local seg1 = classifier.normalizeEffectKey(dot and low:sub(1, dot - 1) or low)
        local seg1NoNum = seg1:gsub("%d+$", "")
        local _, eqCat = classifier.getEquippedWeaponAndCategory()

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
            return fallbackCat or eqCat
        end

        if seg1 == "raceaura" or seg1 == "racetransformation" or seg1 == "raceawakenings" or seg1 == "dracorace" then
            return "Race"
        end
        if seg1 == "soulguitar" or seg1 == "gunm1" or seg1 == "gun_m1" or seg1 == "doubleswirlybeam1" or seg1 == "basicbeam1" or seg1 == "pulsingbeam" or seg1 == "serpentbow" or seg1 == "venombow" or seg1 == "bizarrerifle" or seg1 == "bizarrerevolver" then
            return "Gun"
        end
        if seg1 == "anchor" or seg1 == "sharkanchor" then
            return "Sword"
        end
        if seg1 == "angel" or seg1 == "angel2" or seg1 == "ghoul"
            or seg1 == "dragontalon" or seg1 == "talon" or seg1 == "dragonclaw" or seg1 == "dragonbreath"
            or seg1 == "combat2" or seg1 == "combat2v2" or seg1 == "waterkungfu" or seg1 == "karatez"
            or seg1 == "fishmankarate" or seg1 == "superhuman" or seg1 == "superhumanv2"
            or seg1 == "sharkman" or seg1 == "sharkman2" or seg1 == "electro" or seg1 == "electrov2"
            or seg1 == "deathstep" or seg1 == "deathstep2" or seg1 == "blackleg"
        then
            return "Melee"
        end

        local exp = classifier.matchExplicitWeaponKey(seg1) or classifier.matchExplicitWeaponKey(seg1NoNum)
        if exp then
            return exp
        end
        local exact = classifier.matchExactNameToCategory(seg1, false) or classifier.matchExactNameToCategory(seg1NoNum, false)
        if exact then
            return exact
        end
        return fallbackCat or eqCat
    end

    local function findBestForeignWindow(pos, preferredCat)
        if not pos then
            return nil, nil
        end
        local now = os.clock()
        local bestCatW, bestCatD = nil, 1e9
        local bestAnyW, bestAnyD = nil, 1e9
        for i = #foreignWindows, 1, -1 do
            local fw = foreignWindows[i]
            if now <= fw.expire then
                local d = nil
                if fw.pos then
                    local rad = fw.radius or 95
                    local sd = (pos - fw.pos).Magnitude
                    if sd <= rad then
                        d = sd
                    end
                end
                if fw.rayOrigin and fw.rayDir then
                    local rel = pos - fw.rayOrigin
                    local maxD = fw.rayMaxDist or 380
                    local proj = rel:Dot(fw.rayDir)
                    if proj >= -18 and proj <= maxD + 18 then
                        local t = math.clamp(proj, 0, maxD)
                        local closest = fw.rayOrigin + fw.rayDir * t
                        local tubeD = (pos - closest).Magnitude
                        if tubeD <= (fw.tubeRadius or 56) then
                            if not d or tubeD < d then
                                d = tubeD
                            end
                        end
                    end
                end
                if d ~= nil then
                    if preferredCat and fw.cat == preferredCat and d < bestCatD then
                        bestCatW, bestCatD = fw, d
                    end
                    if d < bestAnyD then
                        bestAnyW, bestAnyD = fw, d
                    end
                end
            end
        end
        if bestCatW then
            return bestCatW, bestCatD
        end
        return bestAnyW, (bestAnyW and bestAnyD or nil)
    end

    local function hasForeignWindowNear(pos, preferredCat)
        local fw = findBestForeignWindow(pos, preferredCat)
        return fw ~= nil
    end
    fxOwner.hasForeignWindowNear = hasForeignWindowNear
    fxOwner.getLastRaceCastAt = function()
        return lastRaceCastAt
    end

    local function pushWindow(list, cap, entry)
        local now = os.clock()
        local writeIdx = 1
        local merged = false
        for readIdx = 1, #list do
            local item = list[readIdx]
            if now <= item.expire then
                if not merged and item.eff == entry.eff and item.cat == entry.cat and item.weaponKey == entry.weaponKey
                    and item.pos and entry.pos and (item.pos - entry.pos).Magnitude <= 14
                    and (now - (item.createdAt or 0)) <= 0.35
                then
                    list[writeIdx] = entry
                    merged = true
                else
                    list[writeIdx] = item
                end
                writeIdx = writeIdx + 1
            end
        end
        for k = writeIdx, #list do
            list[k] = nil
        end
        if not merged then
            if #list >= cap then
                table.remove(list, 1)
            end
            list[#list + 1] = entry
        end
    end

    function fxOwner.warmStartTrigger(cat, weaponKey, comp)
        if not cat then
            return
        end
        local now = os.clock()
        local _, lRoot = getCharRoot()
        local p = lRoot and lRoot.Position or nil
        if p then
            local _, _dOtherAny, dOtherPl = getDistancesForPos(p)
            local foreignNear = hasForeignWindowNear(p)
            local pvpTight = foreignNear or (dOtherPl ~= nil and dOtherPl <= 16)
            pushSlotWindow({
                cat = cat,
                weaponKey = weaponKey,
                comp = comp,
                off = (comp == nil),
                pos = p,
                eff = "__warm_trigger__",
                createdAt = now,
                expire = now + (pvpTight and 0.55 or 0.85) + getLagGrace(now),
                radius = pvpTight and 22 or 34,
                isPreWarm = true
            })
        end
    end

    -- Đa luồng độc lập theo từng slot vũ khí (Melee / Sword / Gun / Fruit / Race):
    -- Đổi slot tuyệt đối không ghi đè hay hủy luồng màu chiêu đang bay/cháy của slot khác!

    function fxOwner.setSlotStream(cat, weaponKey, comp, pos, rayOrigin, rayDir, dur, isReal)
        if not cat then
            return
        end
        local now = os.clock()
        local cur = castStreams[cat]
        if not isReal and cur and cur.isReal and now <= (cur.expireAt or 0) then
            -- Không để preWarm ghi đè luồng Effect.Bindable thật cùng slot đang sống
            return
        end
        if slotActionAt[cat] ~= nil then
            slotActionAt[cat] = now
        end
        castStreams[cat] = {
            cat = cat,
            weaponKey = weaponKey,
            comp = comp,
            off = (comp == nil),
            pos = pos,
            rayOrigin = rayOrigin,
            rayDir = rayDir,
            castAt = now,
            expireAt = now + (dur or 6.5),
            isReal = isReal and true or false
        }
    end

    function fxOwner.getSlotStream(cat)
        if not cat then
            return nil
        end
        local s = castStreams[cat]
        if s and os.clock() <= (s.expireAt or 0) then
            return s
        end
        return nil
    end

    function fxOwner.getBestActiveStream(pos)
        local now = os.clock()
        local bestReal, bestRealScore = nil, 1e9
        local realCount = 0
        for _, s in pairs(castStreams) do
            if s and s.isReal and s.cat ~= "Race" and now <= (s.expireAt or 0) then
                realCount = realCount + 1
                local score = (pos and s.pos) and (pos - s.pos).Magnitude or (now - (s.castAt or 0)) * 10
                if pos and s.rayOrigin and s.rayDir then
                    local rel = pos - s.rayOrigin
                    local proj = rel:Dot(s.rayDir)
                    if proj >= -18 and proj <= 438 then
                        local t = math.clamp(proj, 0, 420)
                        local closest = s.rayOrigin + s.rayDir * t
                        local tubeD = (pos - closest).Magnitude
                        if tubeD < score then
                            score = tubeD
                        end
                    end
                end
                local betterS = false
                if not bestReal then
                    betterS = true
                elseif score <= 55 and bestRealScore <= 55 and (s.castAt or 0) > (bestReal.castAt or 0) + 0.35 then
                    betterS = true
                elseif score <= 55 and bestRealScore <= 55 and (bestReal.castAt or 0) > (s.castAt or 0) + 0.35 then
                    betterS = false
                elseif score < bestRealScore then
                    betterS = true
                end
                if betterS then
                    bestReal, bestRealScore = s, score
                end
            end
        end
        return bestReal, realCount
    end

    function fxOwner.hasActiveRealCast(excludeCat)
        local now = os.clock()
        for c, s in pairs(castStreams) do
            if s and s.isReal and now <= (s.expireAt or 0) and (not excludeCat or c ~= excludeCat) then
                return true
            end
        end
        for ci = 1, #SLOT_CATS do
            local cName = SLOT_CATS[ci]
            if not excludeCat or cName ~= excludeCat then
                local bucket = slotWindows[cName]
                for i = #bucket, 1, -1 do
                    local w = bucket[i]
                    if not w.isPreWarm and not w.isPassive and now <= (w.expire or 0) then
                        return true
                    end
                end
            end
        end
        return false
    end

    function fxOwner.isEffectiveRaceVfx(inst, now)
        if not classifier.isRaceVfxInstance(inst) then
            return false
        end
        if classifier.isRaceV4ExclusiveInstance(inst) and not isLocalRaceV4Active() then
            local t = now or os.clock()
            if (t - lastRaceCastAt) > 3.5 and fxOwner.hasActiveRealCast("Race") then
                return false
            end
        end
        return true
    end

    local findEphemeralCacheTop
    local lockDestroyConns = setmetatable({}, { __mode = "k" })
    local folderLockBuckets = setmetatable({}, { __mode = "k" })
    local folderWatchConns = setmetatable({}, { __mode = "k" })

    local function registerLockUnderFolder(inst, folder)
        local bucket = folderLockBuckets[folder]
        if not bucket then
            bucket = {}
            folderLockBuckets[folder] = bucket
            folderWatchConns[folder] = folder.AncestryChanged:Connect(function(_, newParent)
                if newParent == nil then
                    local b = folderLockBuckets[folder]
                    folderLockBuckets[folder] = nil
                    local fc = folderWatchConns[folder]
                    if fc then fc:Disconnect(); folderWatchConns[folder] = nil end
                    if b then
                        for bi = 1, #b do
                            fxOwner.detachColorLock(b[bi])
                        end
                    end
                end
            end)
        end
        bucket[#bucket + 1] = inst
    end

    function fxOwner.detachColorLock(inst)
        local conn = colorLockConns[inst]
        if conn then
            conn:Disconnect()
            colorLockConns[inst] = nil
        end
        local tconn = texLockConns[inst]
        if tconn then
            tconn:Disconnect()
            texLockConns[inst] = nil
        end
        local dconn = lockDestroyConns[inst]
        if dconn then
            dconn:Disconnect()
            lockDestroyConns[inst] = nil
        end
        lockedComps[inst] = nil
        lockApplying[inst] = nil
        local idx = lockedInstIndex[inst]
        if idx then
            lockedInstIndex[inst] = nil
            local last = #lockedInstList
            if idx ~= last then
                local moved = lockedInstList[last]
                lockedInstList[idx] = moved
                if moved then
                    lockedInstIndex[moved] = idx
                end
            end
            lockedInstList[last] = nil
        end
    end

    function fxOwner.pruneDeadLocks()
        local i = 1
        while i <= #lockedInstList do
            local inst = lockedInstList[i]
            if not (inst and inst.Parent) then
                fxOwner.detachColorLock(inst)
            else
                i = i + 1
            end
        end
    end

    function fxOwner.pruneStaleCaches()
        local now = os.clock()
        local function pruneWinList(list)
            local w = 1
            for r = 1, #list do
                if now <= list[r].expire then
                    list[w] = list[r]
                    w = w + 1
                end
            end
            for k = w, #list do
                list[k] = nil
            end
        end
        for ci = 1, #SLOT_CATS do
            pruneWinList(slotWindows[SLOT_CATS[ci]])
        end
        pruneWinList(foreignWindows)
        for k, t in pairs(recentOwnEffClock) do
            if now - t > 12 then
                recentOwnEffClock[k] = nil
            end
        end
        for k, t in pairs(recentForeignEffClock) do
            if now - t > 12 then
                recentForeignEffClock[k] = nil
            end
        end
    end

    local function isPooledReusableObj(inst)
        local cur = inst
        local guard = 0
        while cur and cur ~= workspace and cur ~= game and guard < 8 do
            local n = cur.Name
            -- Pain lưu GhostProxyStorage_<Player> bên trong InteractiveEffects (clone/destroy thật, KHÔNG phải object pool -> không đẩy vào sweepInsts gây lag 6.7Hz!)
            if n:sub(1, 18) == "GhostProxyStorage_" then
                return false
            end
            if n == "Part_IclesPooled" or n == "ParticlesPooled" or n == "LightningCache" or n == "InteractiveEffects" then
                return true
            end
            if cur:GetAttribute("cached") ~= nil then
                return true
            end
            cur = cur.Parent
            guard = guard + 1
        end
        return false
    end

    local function readInstProp(o, p)
        return o[p]
    end
    local function writeInstProp(o, p, v)
        o[p] = v
    end

    function fxOwner.getLockedCount()
        return #lockedInstList
    end

    function fxOwner.attachColorLock(inst, comp)
        if not (state.running and inst and inst.Parent and comp) then
            return false
        end
        local cls = inst.ClassName
        -- Tối ưu FPS cực mạnh (đặc biệt cho Pain C/CHeld/Ghost có 300-475 ParticleEmitter/chiêu):
        -- Hạt bắn 1 lần (Enabled == false) đã được tô màu đồng bộ ở frame 0 + syncBeforeEmit, KHÔNG cần tạo kết nối GetPropertyChangedSignal hay nhồi vào sweepInsts!
        if cls == "ParticleEmitter" and not inst.Enabled and inst:GetAttribute("EmitCount") ~= nil then
            lockedComps[inst] = comp
            return true
        end
        local isBoltPart = (inst.Name == "BoltPart" and cls == "Part" and inst:FindFirstAncestor("LightningCache") ~= nil)
        if isPooledReusableObj(inst) and not isBoltPart then
            return false
        end
        local isSeqOrPart = cls == "ParticleEmitter" or cls == "Trail" or cls == "Beam" or inst:IsA("BasePart")
        local isMesh = cls == "SpecialMesh" or cls == "FileMesh"
        local isCC = cls == "ColorCorrectionEffect"
        local isLight = cls == "PointLight" or cls == "SpotLight" or cls == "SurfaceLight"
        local isSAOrFire = cls == "SurfaceAppearance" or cls == "Fire"
        local isDecalOrTex = cls == "Decal" or cls == "Texture"
        if not (isSeqOrPart or isMesh or isCC or isLight or isSAOrFire or isDecalOrTex) then
            return false
        end
        lockedComps[inst] = comp
        if colorLockConns[inst] then
            return true
        end
        -- Dọn sạch toàn bộ xác VFX đã bị game hủy trước khi cân nhắc đẩy slot cũ (không bao giờ gỡ khóa nhầm chiêu đang sống)
        if #lockedInstList >= 10000 then
            fxOwner.pruneDeadLocks()
        end
        if #lockedInstList < 10000 then
            local idx = #lockedInstList + 1
            lockedInstList[idx] = inst
            lockedInstIndex[inst] = idx
        else
            if lockedCursor > #lockedInstList or lockedCursor < 1 then
                lockedCursor = 1
            end
            local old = lockedInstList[lockedCursor]
            if old and old ~= inst then
                fxOwner.detachColorLock(old)
            end
            local idx = #lockedInstList + 1
            lockedInstList[idx] = inst
            lockedInstIndex[inst] = idx
            lockedCursor = lockedCursor + 1
        end
        local propName = isMesh and "VertexColor" or (isCC and "TintColor" or (isDecalOrTex and "Color3" or "Color"))
        local cachedComp = comp
        local okVal, cachedVal = pcall(readInstProp, inst, propName)
        if not okVal then cachedVal = nil end
        local topFolder = inst:IsDescendantOf(worldOrigin) and findEphemeralCacheTop(inst, worldOrigin) or nil
        if topFolder and topFolder ~= inst and (topFolder:IsA("Folder") or topFolder:IsA("Model")) then
            registerLockUnderFolder(inst, topFolder)
        else
            lockDestroyConns[inst] = inst.AncestryChanged:Connect(function(_, newParent)
                if newParent == nil then
                    fxOwner.detachColorLock(inst)
                end
            end)
        end
        colorLockConns[inst] = inst:GetPropertyChangedSignal(propName):Connect(function()
            if not state.running or lockApplying[inst] then
                return
            end
            local lc = lockedComps[inst]
            if not (lc and inst.Parent) then
                fxOwner.detachColorLock(inst)
                return
            end
            if isBoltPart then
                local bp = inst.Position
                if math.abs(bp.Y) >= 5e4 or math.abs(bp.X) >= 5e4 or math.abs(bp.Z) >= 5e4 then
                    fxOwner.detachColorLock(inst)
                    return
                end
            end
            lockApplying[inst] = true
            if lc == cachedComp and cachedVal ~= nil then
                if propName == "Color" and isSeqOrPart then
                    if inst.Color ~= cachedVal then
                        inst.Color = cachedVal
                    end
                else
                    pcall(writeInstProp, inst, propName, cachedVal)
                end
            else
                pcall(applyCompiledColor, inst, lc)
                cachedComp = lc
                local ok2, v2 = pcall(readInstProp, inst, propName)
                if ok2 then cachedVal = v2 end
            end
            lockApplying[inst] = nil
        end)
        -- Khóa thêm TextureID cho MeshPart (chống xisd/ApplyMesh hoặc streaming ghi đè lại texture gốc sau frame 0, vd đầu rồng Dragon Talon X)
        if inst:IsA("MeshPart") and isSafeToStripMesh(inst) and not texLockConns[inst] then
            texLockConns[inst] = inst:GetPropertyChangedSignal("TextureID"):Connect(function()
                if not state.running or lockApplying[inst] then
                    return
                end
                local lc = lockedComps[inst]
                if not (lc and inst.Parent) then
                    fxOwner.detachColorLock(inst)
                    return
                end
                if inst.TextureID ~= "" and isSafeToStripMesh(inst) then
                    lockApplying[inst] = true
                    pcall(safeClearMeshPartTex, inst)
                    pcall(applyCompiledColor, inst, lc)
                    lockApplying[inst] = nil
                end
            end)
            if isSolidFocalMesh(inst) then
                local headCol = applyFocalHeadVisual(inst, comp)
                if inst.Color ~= headCol then
                    lockApplying[inst] = true
                    inst.Color = headCol
                    lockApplying[inst] = nil
                end
            end
        end
        sweepMgr.ensureSweepLoop()
        return true
    end

    function fxOwner.hasColorLock(inst)
        return colorLockConns[inst] ~= nil
    end

    function fxOwner.clearAllLocks()
        for f, fc in pairs(folderWatchConns) do
            fc:Disconnect()
            folderWatchConns[f] = nil
            folderLockBuckets[f] = nil
        end
        for i = #lockedInstList, 1, -1 do
            fxOwner.detachColorLock(lockedInstList[i])
        end
        table.clear(lockedInstList)
        table.clear(lockedInstIndex)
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
            if cat and slotActionAt[cat] ~= nil then
                slotActionAt[cat] = now
            end
            if cat and typeof(tool) == "Instance" then
                local _wk = registerWeaponDisplay(cat, tool.Name)
                if _wk and _wk ~= "" then
                    recentOwnWeaponClock[_wk] = now
                end
            elseif cat then
                local _wk = resolveTargetWeaponKey(cat, nil)
                if _wk and _wk ~= "" then
                    recentOwnWeaponClock[_wk] = now
                end
            end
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
        if not (state.running and bv and bv:IsA("BoolValue") and bv.Name == "Holding") or holdingConns[bv] then
            return
        end
        if bv.Value == true then
            activeHoldBools[bv] = true
            lastHoldingTrueAt = os.clock()
        end
        holdingConns[bv] = bv.Changed:Connect(function(val)
            if not state.running then
                return
            end
            if val == true then
                local now = os.clock()
                activeHoldBools[bv] = true
                lastHoldingTrueAt = now
                local cat = classifier.getToolCategory(tool)
                if cat then
                    local wKey = registerWeaponDisplay(cat, tool.Name)
                    state.lastSkillTriggerClock = now
                    lastCategoryTriggerClock[cat] = now
                    fxOwner.noteLocalAction(cat, true, tool)
                    local comp = getCompiledFor(cat, wKey)
                    local _, lRoot = getCharRoot()
                    fxOwner.setSlotStream(cat, wKey, comp, lRoot and lRoot.Position or nil, nil, nil, 7.5, false)
                    if comp and not fxOwner.hasActiveRealCast(cat) then
                        state.lastCastClock = now
                        state.lastCastCategory = cat
                        state.lastCastCompiled = comp
                        state.activeUntil = now + CFG.ACTIVE_WINDOW_SECONDS
                    end
                else
                    fxOwner.noteLocalAction(nil, true, tool)
                end
            else
                activeHoldBools[bv] = nil
                -- Khi THẢ chiêu giữ (Holding true -> false): luôn giữ sống luồng màu của CHÍNH vũ khí vừa thả (vd Dragonstorm Z), kể cả khi người chơi vừa đổi sang Talon/Pain!
                local cat = classifier.getToolCategory(tool)
                if cat and cat ~= "Race" then
                    local now = os.clock()
                    local wKey = registerWeaponDisplay(cat, tool.Name)
                    local comp = getCompiledFor(cat, wKey)
                    local _, lRoot = getCharRoot()
                    local p = lRoot and lRoot.Position or nil
                    local dir = lRoot and lRoot.CFrame.LookVector or nil
                    local relDur = (cat == "Gun" or wKey == "dragonstorm") and 10.5 or 7.5
                    fxOwner.setSlotStream(cat, wKey, comp, p, p, dir, relDur, true)
                    if p then
                        pushSlotWindow({
                            cat = cat,
                            weaponKey = wKey,
                            comp = comp,
                            off = (comp == nil),
                            pos = p,
                            lastPos = p,
                            isMovingProj = (cat == "Gun"),
                            rayOrigin = p,
                            rayDir = dir,
                            rayMaxDist = (cat == "Gun") and 420 or 160,
                            tubeRadius = (cat == "Gun") and 56 or 38,
                            eff = "holdrelease." .. tostring(wKey or cat),
                            createdAt = now,
                            expire = now + relDur + getLagGrace(now),
                            radius = (cat == "Gun") and 125 or 95,
                            isRemoteTarget = (cat == "Gun"),
                            isPreWarm = false
                        })
                    end
                end
            end
        end)
    end

    function fxOwner.watchToolHolding(tool)
        if not (state.running and tool and tool:IsA("Tool")) or holdingConns[tool] then
            return
        end
        local existing = tool:FindFirstChild("Holding")
        if existing then
            hookHoldingBool(existing, tool)
        end
        holdingConns[tool] = tool.ChildAdded:Connect(function(ch)
            if state.running and ch.Name == "Holding" and ch:IsA("BoolValue") then
                hookHoldingBool(ch, tool)
            end
        end)
    end

    local function watchGrabTarget(targetObj, comp)
        if not (targetObj and comp and state.running) then
            return
        end
        local mdl = targetObj:IsA("Model") and targetObj or targetObj:FindFirstAncestorOfClass("Model")
        if not mdl or mdl == LocalPlayer.Character then
            return
        end
        local isOtherPlayer = (Players:GetPlayerFromCharacter(mdl) ~= nil)
        -- Với người chơi khác trong PvP: CHỈ theo dõi HumanoidRootPart trong 1.2s và CHỈ tô ParticleEmitter hit-effect (tuyệt đối KHÔNG bám cả Model hay tô Trail/Beam/Tool để tránh cướp màu chiêu phản công của đối thủ!)
        local watchRoot = isOtherPlayer and mdl:FindFirstChild("HumanoidRootPart") or mdl
        if not watchRoot or grabWatchConns[watchRoot] then
            return
        end
        local dur = isOtherPlayer and 1.2 or 2.8
        local exp = os.clock() + dur
        local conn
        conn = watchRoot.DescendantAdded:Connect(function(d)
            if not state.running or os.clock() > exp or not watchRoot.Parent then
                if grabWatchConns[watchRoot] then
                    grabWatchConns[watchRoot]:Disconnect()
                    grabWatchConns[watchRoot] = nil
                end
                return
            end
            if d:FindFirstAncestorOfClass("Tool") or d:FindFirstAncestorOfClass("Accessory") then
                return
            end
            if isOtherPlayer then
                if d:IsA("ParticleEmitter") and (d.Parent == watchRoot or (d.Parent and d.Parent.Parent == watchRoot and d.Parent:IsA("Attachment"))) then
                    pcall(applyCompiledColor, d, comp)
                    colorSingleWith(d, comp, 1.5)
                end
            elseif d:IsA("ParticleEmitter") or d:IsA("Fire") then
                pcall(applyCompiledColor, d, comp, true)
                colorSingleWith(d, comp, 2.8, true)
            end
        end)
        grabWatchConns[watchRoot] = conn
        task.delay(dur + 0.1, function()
            if grabWatchConns[watchRoot] == conn then
                pcall(function()
                    conn:Disconnect()
                end)
                grabWatchConns[watchRoot] = nil
            end
        end)
    end

    if EffectSvc then
        local bindable = EffectSvc:FindFirstChild("Bindable")
        if bindable and bindable:IsA("BindableEvent") then
            trackConn(bindable.Event:Connect(function(arg1, modOrImpl, params, meta)
                if not state.running then
                    return
                end
                if arg1 ~= "spawn" then
                    meta = params
                    params = modOrImpl
                    modOrImpl = arg1
                end
                local effName = getRelativeEffectName(modOrImpl, meta)
                local lowEff = effName:lower()
                -- Bỏ qua toàn bộ hiệu ứng UI / Camera / Cây gãy / Môi trường / Bơi / Thông báo:
                -- TUYỆT ĐỐI KHÔNG tạo foreignWindow (tránh TreeBreak, Misc.Damage, ProKnockback... đầu độc chiêu AoE của chính mình!)
                if lowEff == "treebreak" or (type(params) == "table" and params.Tree ~= nil) then
                    if type(params) == "table" and params.Tree ~= nil then
                        recordTreeBreakZone(params.Tree)
                    end
                    return
                end
                if lowEff:sub(1, 7) == "chests."
                    or lowEff == "misc.damage"
                    or lowEff == "misc.confetti"
                    or lowEff == "shakecam"
                    or lowEff == "tweencharacter"
                    or lowEff == "blindcam"
                    or lowEff == "kamuicam"
                    or lowEff == "raidendcam"
                    or lowEff == "indracutscene"
                    or lowEff == "alert"
                    or lowEff == "bonusmoment"
                    or lowEff == "bossindicatorv2"
                    or lowEff == "bossnotification"
                    or lowEff == "dungeonbossindicator"
                    or lowEff == "dungeonfail"
                    or lowEff == "droppreview"
                    or lowEff == "heartsreward"
                    or lowEff == "levelup"
                    or lowEff == "questtracingline"
                    or lowEff == "respawn"
                    or lowEff == "respawn_old"
                    or lowEff == "death"
                    or lowEff == "water.swim.idle"
                    or lowEff == "water.swim.splash"
                    or lowEff == "movementtrail"
                    or lowEff == "dusttrail"
                    or lowEff == "afterimage"
                    or lowEff == "afterimagemove"
                    or lowEff == "guislash"
                    or lowEff == "proknockback"
                    or lowEff == "visualizepart"
                    or lowEff == "highlight"
                    or lowEff == "colorcorrection"
                    or lowEff == "depthoffield"
                    or lowEff == "whitescreenflash"
                    or (type(params) == "table" and params.Tree ~= nil)
                then
                    return
                end

                local isMine, isForeign, isForeignPlayer = false, false, false
                if type(meta) == "table" then
                    local sender = meta.Sender or meta.Player
                    if typeof(sender) == "Instance" and sender:IsA("Player") then
                        if sender == LocalPlayer then
                            isMine = true
                        else
                            isForeign = true
                            isForeignPlayer = true
                        end
                    end
                end
                if not isMine and not isForeign and type(params) == "table" then
                    -- Kiểm tra SourcePlayer (LocalRunner dùng cho proxy người nguồn)
                    local sp = rawget(params, "SourcePlayer")
                    if typeof(sp) == "Instance" and sp:IsA("Player") then
                        if sp == LocalPlayer then
                            isMine = true
                        else
                            isForeign = true
                            isForeignPlayer = true
                        end
                    end
                end
                if not isMine and not isForeign and type(params) == "table" then
                    -- Kiểm tra userId / UserId / PlayerKey (vd: Dragonstorm.X Stage 2/3 truyền u8.PlayerKey = UserId)
                    local pUid = params.userId or params.UserId
                    if type(pUid) == "number" then
                        if pUid == LocalPlayer.UserId then
                            isMine = true
                        else
                            isForeign = true
                            isForeignPlayer = true
                        end
                    elseif params.PlayerKey ~= nil then
                        local pk = params.PlayerKey
                        if pk == LocalPlayer.UserId or pk == tostring(LocalPlayer.UserId) or pk == LocalPlayer.Name then
                            isMine = true
                        elseif pk ~= "unknown" and pk ~= "" then
                            isForeign = true
                            isForeignPlayer = true
                        end
                    end
                    -- Kiểm tra xem LocalPlayer có phải là NẠN NHÂN bị đánh trúng không (bao gồm cả bảng Victims)
                    local localIsVictim = false
                    if not isMine and not isForeign then
                        for _, vk in ipairs({ "Target", "target", "Victim", "victim", "VictimChar", "VictimRoot", "victimRoot", "VictimHumanoid", "HitTarget", "GrabTarget", "Enemy", "EnemyRoot", "Hit", "HitRoot", "HitLimb" }) do
                            local vVal = params[vk]
                            if vVal == LocalPlayer or (typeof(vVal) == "Instance" and getInstPlayer(vVal) == LocalPlayer) then
                                localIsVictim = true
                                break
                            end
                        end
                        if not localIsVictim and type(params.Victims) == "table" then
                            for _, vItem in pairs(params.Victims) do
                                if vItem == LocalPlayer or (typeof(vItem) == "Instance" and getInstPlayer(vItem) == LocalPlayer) then
                                    localIsVictim = true
                                    break
                                end
                            end
                        end
                    end
                    local VICTIM_KEYS = {
                        Target = true, target = true, Victim = true, victim = true,
                        VictimChar = true, VictimRoot = true, victimRoot = true, VictimHumanoid = true,
                        HitTarget = true, GrabTarget = true, Enemy = true, EnemyRoot = true,
                        Hit = true, HitRoot = true, HitLimb = true, Victims = true, Chars = true, Char2 = true
                    }
                    local isVictimSubEff = lowEff:find("ignite", 1, true) ~= nil
                        or lowEff:find("victimburn", 1, true) ~= nil
                        or lowEff:find("victimhit", 1, true) ~= nil
                        or lowEff:find("zvictim", 1, true) ~= nil
                        or lowEff:find("_victim", 1, true) ~= nil
                    if isVictimSubEff and not localIsVictim then
                        local vHrp = params.hrp or params.HRP or params.Root or params.root
                        if typeof(vHrp) == "Instance" and getInstPlayer(vHrp) == LocalPlayer then
                            localIsVictim = true
                        end
                    end
                    for _, k in ipairs({
                        "player", "Player", "plr", "User", "UserRoot", "Caster", "Owner", "Source",
                        "Shooter", "Attacker", "AttackerHum", "Me", "Character", "character", "Char", "char", "Char1",
                        "Root", "root", "HRP", "hrp", "RootPart", "Humanoid", "RightHand", "Hand", "Handle",
                        "OriginPart", "Tool", "Holding", "HoldValue", "Proxy"
                    }) do
                        if isMine or isForeign then
                            break
                        end
                        if isVictimSubEff and (k == "hrp" or k == "HRP" or k == "Root" or k == "root" or k == "RootPart") then
                            continue
                        end
                        local val = params[k]
                        if val == LocalPlayer or isFakeLocalProxy(val) then
                            if not localIsVictim or k == "player" or k == "Player" or k == "User" or k == "Shooter" or k == "Attacker" or k == "Tool" or k == "Holding" or k == "HoldValue" then
                                isMine = true
                                break
                            end
                        elseif type(val) == "table" and rawget(val, "__EffectFakePlayer") == true then
                            local fc = rawget(val, "Character")
                            if fc and fc ~= LocalPlayer.Character then
                                isForeign = true
                                break
                            end
                        elseif typeof(val) == "Instance" then
                            local owner = getInstPlayer(val)
                            if owner == LocalPlayer then
                                if not localIsVictim then
                                    isMine = true
                                    break
                                end
                            elseif owner ~= nil or isNpcOrForeignCharacter(val) then
                                isForeign = true
                                if owner ~= nil then
                                    isForeignPlayer = true
                                end
                                break
                            end
                        end
                    end
                    if not isMine and not isForeign then
                        for k, val in pairs(params) do
                            if not VICTIM_KEYS[k] and not (isVictimSubEff and (k == "hrp" or k == "HRP" or k == "Root" or k == "root" or k == "RootPart")) then
                                if val == LocalPlayer or isFakeLocalProxy(val) then
                                    if not localIsVictim then
                                        isMine = true
                                        break
                                    end
                                elseif type(val) == "table" and rawget(val, "__EffectFakePlayer") == true then
                                    local fc = rawget(val, "Character")
                                    if fc and fc ~= LocalPlayer.Character then
                                        isForeign = true
                                        break
                                    end
                                elseif typeof(val) == "Instance" then
                                    local owner = getInstPlayer(val)
                                    if owner == LocalPlayer then
                                        if not localIsVictim then
                                            isMine = true
                                            break
                                        end
                                    elseif owner ~= nil or isNpcOrForeignCharacter(val) then
                                        isForeign = true
                                        if owner ~= nil then
                                            isForeignPlayer = true
                                        end
                                        break
                                    end
                                end
                            end
                        end
                    end
                    if localIsVictim and not isMine then
                        isForeign = true
                        isForeignPlayer = true
                        state.lastDamagedAt = os.clock()
                    end
                    -- Chặn hiệu ứng trúng đòn / debuff tầm xa từ người chơi khác gửi Character=LocalPlayer mà không kèm Attacker
                    if isMine and not localIsVictim and lowEff ~= "" then
                        local _chkDot = lowEff:find(".", 1, true)
                        local _chkWKey = normalizeWeaponKey(_chkDot and lowEff:sub(1, _chkDot - 1) or lowEff)
                        local _nowV = os.clock()
                        local _fCastRecent = (_nowV - (recentForeignEffClock[lowEff] or 0)) <= 6.5
                            or (_chkWKey ~= "" and (_nowV - (recentForeignWeaponClock[_chkWKey] or 0)) <= 6.5)
                        local _oCastRecent = (_nowV - (recentOwnEffClock[lowEff] or 0)) <= 6.5
                            or (_chkWKey ~= "" and (_nowV - (recentOwnWeaponClock[_chkWKey] or 0)) <= 6.5)
                        if _fCastRecent and not _oCastRecent and (lowEff:find("victim", 1, true) or lowEff:find("hit", 1, true) or lowEff:find("burn", 1, true) or lowEff:find("freeze", 1, true) or lowEff:find("stun", 1, true) or lowEff:find("impact", 1, true)) then
                            isMine = false
                            isForeign = true
                            isForeignPlayer = true
                            state.lastDamagedAt = _nowV
                        end
                    end
                end

                local pos = extractParamPos(params)
                local dLocal, dOtherMin, dOtherPlayerMin = getDistancesForPos(pos)
                local nowChk = os.clock()
                local justDamaged = (nowChk - state.lastDamagedAt) <= 0.30
                -- Misc.Damage chỉ là số sát thương nổi khi đánh trúng quái/người: TUYỆT ĐỐI KHÔNG tạo foreignWindow đè lên localWindow của chính mình!
                if lowEff == "misc.damage" then
                    return
                end
                local isGenericHitEff = (lowEff == "hit.combat" or lowEff == "hit.basic" or lowEff == "hit.weak" or lowEff == "hit.clash")
                local inheritedWin = nil
                if not isMine and not isForeign then
                    if isGenericHitEff then
                        -- Hit.Combat / Hit.Basic / Hit.Weak: chỉ tính là đòn địch nếu vừa mất máu hoặc nổ sát thân khi mình KHÔNG vừa tấn công;
                        -- cho phép đánh cận chiến sát mặt (0..8 studs) vẫn ăn màu bình thường!
                        local ownAttackFresh = (nowChk - math.max(lastOwnCombatAt, lastOwnActionAt, state.lastSkillTriggerClock)) <= (1.2 + getLagGrace(nowChk))
                        if (justDamaged and dLocal and dLocal <= 15) or (dLocal and dLocal <= 6 and not ownAttackFresh) then
                            isForeign = true
                        elseif ownAttackFresh and dLocal and dLocal <= 115 and (not dOtherPlayerMin or dOtherPlayerMin > 22 or dLocal <= dOtherPlayerMin + 3) and not hasForeignWindowNear(pos) then
                            isMine = true
                        else
                            return
                        end
                    elseif lowEff ~= "" and (nowChk - (recentOwnEffClock[lowEff] or 0)) <= 8.5 and (nowChk - (recentForeignEffClock[lowEff] or 0)) > 7.5
                        and not (justDamaged and dLocal and dLocal <= 12 and hasForeignWindowNear(pos))
                    then
                        -- Pha nổ nối tiếp / hậu chiêu từ server không gửi Sender (Dragonstorm Z/X, SkullGuitar, Kabucha, DragonTalon, Dragonheart...)
                        -- KHÔNG bị cắt chỉ vì bạn đang trao đổi chiêu (justDamaged) hoặc nổ sát người chơi khác!
                        isMine = true
                    elseif lowEff ~= "" and (function()
                        local _dot = lowEff:find(".", 1, true)
                        local _wk = normalizeWeaponKey(_dot and lowEff:sub(1, _dot - 1) or lowEff)
                        if _wk == "" then return false end
                        local _cat = classifyEffectPath(effName, params, nil)
                        return (_cat == "Gun" or _cat == "Sword" or _cat == "Melee" or _cat == "Fruit")
                            and (nowChk - (recentOwnWeaponClock[_wk] or 0)) <= 8.5
                            and (nowChk - (recentForeignWeaponClock[_wk] or 0)) > 7.5
                            and not (justDamaged and dLocal and dLocal <= 12 and hasForeignWindowNear(pos))
                    end)() then
                        -- Hậu chiêu / vụ nổ xa của tất cả chiêu Súng có tên sub-effect khác pha bắn đầu
                        isMine = true
                    elseif lowEff == "buddy.x" and type(params) == "table" then
                        local origPos = extractVecFromVal(params.Origin)
                        local _, eqCatNow = classifier.getEquippedWeaponAndCategory()
                        if origPos and (eqCatNow == "Sword" or (nowChk - (lastCategoryTriggerClock.Sword or 0)) <= 2.2) then
                            local dL, dO = getDistancesForPos(origPos)
                            if dL and dL <= 18 and (not dO or dL + 4 < dO) and not hasForeignWindowNear(origPos) then
                                isMine = true
                            end
                        end
                    else
                        -- Cho phép thừa kế cửa sổ LocalPlayer với các hiệu ứng phụ dùng chung + hiệu ứng nổ/lửa/cháy xuất hiện sau (cả theo cầu bán kính lẫn ống đường bay)
                        local canInheritSub = SHARED_CROSS_EFFECTS[lowEff]
                            or lowEff:sub(1, 16) == "dough.explosions"
                            or lowEff:sub(1, 10) == "dough.misc"
                            or lowEff:sub(1, 16) == "dough.shockwaves"
                            or lowEff:find("explosion", 1, true) ~= nil
                            or lowEff:find("fire", 1, true) ~= nil
                            or lowEff:find("burn", 1, true) ~= nil
                            or lowEff:find("ember", 1, true) ~= nil
                            or lowEff:find("flame", 1, true) ~= nil
                            or lowEff:find("shockwave", 1, true) ~= nil
                            or lowEff:find("impact", 1, true) ~= nil
                        if canInheritSub and pos then
                            local isDoughSubEff = (lowEff:sub(1, 6) == "dough.")
                            local effSubDot = lowEff:find(".", 1, true)
                            local effSubPrefix = effSubDot and lowEff:sub(1, effSubDot - 1) or ""
                            local effSubWKey = (effSubPrefix ~= "") and normalizeWeaponKey(effSubPrefix) or ""
                            local effSubIsKnownW = (effSubWKey ~= "") and (
                                weaponCfg.canonicalCat[effSubWKey] ~= nil
                                or effSubWKey == "lightning" or effSubWKey == "rumble"
                                or effSubWKey == "dough" or effSubWKey == "opeope" or effSubWKey == "control"
                            )
                            local mustMatchSubW = isDoughSubEff
                                or (effSubIsKnownW and (not SHARED_CROSS_EFFECTS[lowEff] or effSubWKey == "opeope" or effSubWKey == "lightning" or effSubWKey == "rumble"))
                            local bestW, bestWD = nil, 1e9
                            local maxAge = 6.5 + getLagGrace(nowChk)
                            for ci = 1, #SLOT_CATS do
                                local bucket = slotWindows[SLOT_CATS[ci]]
                                for i = #bucket, 1, -1 do
                                    local w = bucket[i]
                                    local subWCompat = (not mustMatchSubW)
                                        or (isDoughSubEff and (w.weaponKey == "dough" or w.weaponKey == "spikeytrident"))
                                        or (effSubWKey == "opeope" and w.weaponKey == "control")
                                        or (w.weaponKey ~= nil and weaponKeysMatch(w.weaponKey, effSubWKey))
                                    if subWCompat and not w.isPreWarm and nowChk <= w.expire and (nowChk - (w.createdAt or 0)) <= maxAge then
                                        local candD = nil
                                        if w.pos then
                                            local maxR = math.min(w.radius or 75, 95)
                                            local dist = (pos - w.pos).Magnitude
                                            if dist <= maxR then
                                                candD = dist
                                            end
                                        end
                                        if w.lastPos and w.lastPos ~= w.pos then
                                            local distL = (pos - w.lastPos).Magnitude
                                            if distL <= 55 and (not candD or distL < candD) then
                                                candD = distL
                                            end
                                        end
                                        if w.rayOrigin and w.rayDir then
                                            local rel = pos - w.rayOrigin
                                            local maxD = w.rayMaxDist or 380
                                            local proj = rel:Dot(w.rayDir)
                                            if proj >= -18 and proj <= maxD + 18 then
                                                local t = math.clamp(proj, 0, maxD)
                                                local closest = w.rayOrigin + w.rayDir * t
                                                local td = (pos - closest).Magnitude
                                                if td <= (w.tubeRadius or 52) and (not candD or td < candD) then
                                                    candD = td
                                                end
                                            end
                                        end
                                        if candD ~= nil and candD < bestWD then
                                            bestW, bestWD = w, candD
                                        end
                                    end
                                end
                            end
                            -- Chặn quái/người chơi khác cướp quyền thừa kế nếu hiệu ứng nổ ngay trên thân người chơi khác (hoặc gần địch không phải chiêu tầm xa)
                            if bestW and dOtherPlayerMin and dOtherPlayerMin <= 18 and dLocal and (dOtherPlayerMin + 4 < dLocal) and hasForeignWindowNear(pos) then
                                bestW = nil
                            elseif bestW and not bestW.isRemoteTarget and dOtherMin and dOtherMin <= 18 and dLocal and (dOtherMin + 4 < dLocal) then
                                bestW = nil
                            end
                            if bestW then
                                local newerForeign = false
                                for i = #foreignWindows, 1, -1 do
                                    local fw = foreignWindows[i]
                                    if nowChk <= fw.expire and (fw.createdAt or 0) > (bestW.createdAt or 0) + 0.05 then
                                        if not fw.pos or (pos - fw.pos).Magnitude <= 95 then
                                            newerForeign = true
                                            break
                                        end
                                    end
                                end
                                if not newerForeign then
                                    isMine = true
                                    inheritedWin = bestW
                                end
                            end
                        end
                        if not isMine then
                            local recentTrigger = (nowChk - math.max(state.lastSkillTriggerClock, lastOwnActionAt, lastOwnCombatAt, lastHoldingTrueAt)) <= 0.55
                            local eqToolNowB, eqCatNowB = classifier.getEquippedWeaponAndCategory()
                            local effCatB = classifyEffectPath(effName, params, nil)
                            local effDotB = lowEff:find(".", 1, true)
                            local effWKeyB = normalizeWeaponKey(effDotB and lowEff:sub(1, effDotB - 1) or lowEff)
                            local eqWKeyB = eqToolNowB and normalizeWeaponKey(eqToolNowB.Name) or nil
                            local matchesMyEquipped = (effWKeyB ~= "" and eqWKeyB ~= nil and weaponKeysMatch(effWKeyB, eqWKeyB))
                                or (effCatB ~= nil and eqCatNowB ~= nil and effCatB == eqCatNowB)
                            local slotStreamB = effCatB and fxOwner.getSlotStream(effCatB) or nil
                            local matchesMyRecentSwapCast = (effWKeyB ~= "" and (
                                    (nowChk - (recentOwnWeaponClock[effWKeyB] or 0)) <= 10.5
                                    or (slotStreamB and slotStreamB.weaponKey == effWKeyB and nowChk <= (slotStreamB.expireAt or 0))
                                    or (effCatB and weaponCfg.lastCastKey[effCatB] == effWKeyB and (nowChk - (slotActionAt[effCatB] or 0)) <= 8.5)
                                ))
                                and (nowChk - (recentForeignWeaponClock[effWKeyB] or 0)) > 6.5
                            local fwNearB = findBestForeignWindow(pos, effCatB)
                            local freshForeignNearB = fwNearB ~= nil and (
                                (nowChk - (fwNearB.createdAt or 0)) <= 1.25
                                or (effWKeyB ~= "" and weaponKeysMatch(fwNearB.weaponKey, effWKeyB))
                                or (effCatB ~= nil and fwNearB.cat == effCatB and (nowChk - (fwNearB.createdAt or 0)) <= 2.5)
                            )
                            if matchesMyRecentSwapCast and not freshForeignNearB then
                                -- Pha 2 của chiêu LocalPlayer vừa tung (kể cả khi đang bị đánh trúng hoặc nổ ngay trên người địch!) -> KHÔNG bị đánh dấu nhầm là isForeign!
                                isMine = true
                            elseif recentTrigger and dLocal and dLocal <= 24 and matchesMyEquipped and not freshForeignNearB
                                and not (justDamaged and dLocal <= 10 and fwNearB ~= nil)
                            then
                                -- Chính LocalPlayer vừa bấm M1/chiêu khớp vũ khí đang cầm và không có chiêu địch mới trùng loại -> giữ màu dù đứng sát người khác hoặc đang trao đổi chiêu!
                                isMine = true
                            elseif justDamaged then
                                isForeign = true
                            elseif fwNearB ~= nil then
                                isForeign = true
                            elseif recentTrigger and dLocal and dLocal <= 22 and (not dOtherMin or dLocal <= dOtherMin + 2) and (not dOtherPlayerMin or dLocal <= dOtherPlayerMin + 2) then
                                -- Chính LocalPlayer vừa bấm M1/chiêu và hiệu ứng nổ gần LocalPlayer hơn quái/địch
                                isMine = true
                            elseif dOtherMin and (not dLocal or dOtherMin + 6 < dLocal) then
                                isForeign = true
                            else
                                isForeign = true
                            end
                        end
                    end
                end

                local now = os.clock()
                if isForeign then
                    local _fWKey = nil
                    if lowEff ~= "" then
                        recentForeignEffClock[lowEff] = now
                        local _fDot = lowEff:find(".", 1, true)
                        local wk = normalizeWeaponKey(_fDot and lowEff:sub(1, _fDot - 1) or lowEff)
                        if wk ~= "" then
                            _fWKey = wk
                            recentForeignWeaponClock[wk] = now
                        end
                    end
                    local fCat = classifyEffectPath(effName, params, nil)
                    local fRad = isGenericHitEff and 24 or 95
                    local fDur = isGenericHitEff and 1.4 or (isForeignPlayer and 9.0 or 6.5)
                    local fSecPos = (not isGenericHitEff) and extractParamSecondaryPos(params, pos) or nil
                    -- Tính Ống Đường Bay cho đòn tầm xa của người chơi khác (420 studs) để đạn bay tới trúng LocalPlayer KHÔNG bị lây màu vũ khí LocalPlayer!
                    local fRayOrigin, fRayDir = nil, nil
                    if not isGenericHitEff and fCat ~= "Race" then
                        local fDirRaw = (type(params) == "table" and params.fireDir ~= nil) and extractVecFromVal(params.fireDir) or nil
                        local fOrigRaw = (type(params) == "table") and (extractVecFromVal(params.origin) or extractVecFromVal(params.Origin)) or nil
                        local fCFRaw = (type(params) == "table") and (
                            (typeof(params.StartCFrame) == "CFrame" and params.StartCFrame)
                            or (typeof(params.CFrame) == "CFrame" and params.CFrame)
                            or (typeof(params.cframe) == "CFrame" and params.cframe)
                            or (typeof(params.CF) == "CFrame" and params.CF)
                            or nil
                        ) or nil
                        if fDirRaw and fDirRaw.Magnitude > 0.01 then
                            fRayOrigin = fOrigRaw or pos
                            fRayDir = fDirRaw.Unit
                        elseif fSecPos and pos and (fSecPos - pos).Magnitude > 4 then
                            fRayOrigin = pos
                            fRayDir = (fSecPos - pos).Unit
                        elseif fCFRaw then
                            fRayOrigin = fCFRaw.Position
                            fRayDir = fCFRaw.LookVector
                        elseif type(params) == "table" then
                            local fcInst = params.Character or params.character or params.Char or params.Root or params.HRP or params.HumanoidRootPart
                            if typeof(fcInst) == "Instance" then
                                local fcRoot = fcInst:IsA("BasePart") and fcInst or fcInst:FindFirstChild("HumanoidRootPart")
                                if fcRoot and fcRoot:IsA("BasePart") then
                                    fRayOrigin = pos or fcRoot.Position
                                    fRayDir = fcRoot.CFrame.LookVector
                                end
                            end
                        end
                    end
                    local fMaxDist = isForeignPlayer and 420 or 240
                    local fTubeRad = isForeignPlayer and 56 or 40
                    pushWindow(foreignWindows, 48, {
                        pos = pos,
                        rayOrigin = fRayOrigin,
                        rayDir = fRayDir,
                        rayMaxDist = fMaxDist,
                        tubeRadius = fTubeRad,
                        eff = lowEff,
                        cat = fCat,
                        weaponKey = _fWKey,
                        isOtherPlayer = isForeignPlayer,
                        createdAt = now,
                        expire = now + fDur,
                        radius = fRad
                    })
                    if fSecPos then
                        pushWindow(foreignWindows, 48, {
                            pos = fSecPos,
                            eff = lowEff,
                            cat = fCat,
                            weaponKey = _fWKey,
                            isOtherPlayer = isForeignPlayer,
                            createdAt = now,
                            expire = now + fDur,
                            radius = fRad
                        })
                    end
                    if lowEff == "portal.vloaddimension" or lowEff == "portal.x" or lowEff:sub(1, 7) == "portal." then
                        lastForeignPortalAt = now
                    end
                    return
                end
                if not isMine then
                    return
                end

                local paramToolCat = (type(params) == "table" and typeof(params.Tool) == "Instance") and classifier.getToolCategory(params.Tool) or nil
                local fallback = paramToolCat or (inheritedWin and inheritedWin.cat) or ((now - lastOwnActionAt <= 2.4) and lastOwnActionCat or nil)
                local cat = classifyEffectPath(effName, params, fallback)
                local isBorrowedSubEff = (inheritedWin ~= nil) and (
                    lowEff:sub(1, 16) == "dough.explosions"
                    or lowEff:sub(1, 10) == "dough.misc"
                    or lowEff:sub(1, 16) == "dough.shockwaves"
                    or lowEff == "portal.createportal"
                    or lowEff == "basicexplosion"
                    or lowEff == "fireexplosion"
                    or lowEff == "ringwind"
                    or lowEff == "water.splash"
                    or lowEff == "ope-ope.shockwave"
                    or lowEff == "slash"
                    or lowEff == "groundsmash"
                    or (inheritedWin.cat ~= nil and inheritedWin.cat ~= "Race" and cat ~= inheritedWin.cat)
                )
                local isMidnightPortal = (lowEff == "portal.createportal") and (
                    (now - (recentOwnWeaponClock["midnightblade"] or 0)) <= 6.5
                    or (now - (recentOwnWeaponClock["midnightblade2"] or 0)) <= 6.5
                    or (lastOwnActionCat == "Sword" and weaponCfg.lastCastKey.Sword == "midnightblade" and (now - lastOwnActionAt) <= 5.0)
                )
                if isMidnightPortal then
                    cat = "Sword"
                elseif isBorrowedSubEff and inheritedWin and inheritedWin.cat then
                    cat = inheritedWin.cat
                end
                if not cat then
                    return
                end
                if cat == "Race" then
                    lastRaceCastAt = now
                end
                if lowEff:sub(1, 7) == "portal." and not isMidnightPortal then
                    lastLocalPortalAt = now
                end
                local isPassiveAuraEff = (lowEff:sub(-8) == ".passive"
                    or lowEff:sub(-5) == ".aura"
                    or lowEff == "controlrework.structuremeter"
                    or lowEff == "water.swim.idle"
                    or lowEff == "auras.purpleaura")
                if not isPassiveAuraEff then
                    lastOwnActionAt = now
                    lastOwnActionCat = cat
                    lastCategoryTriggerClock[cat] = now
                end
                if lowEff ~= "" then
                    recentOwnEffClock[lowEff] = now
                    local _oDot = lowEff:find(".", 1, true)
                    local _oWKey = normalizeWeaponKey(_oDot and lowEff:sub(1, _oDot - 1) or lowEff)
                    if _oWKey ~= "" and not isPassiveAuraEff then
                        recentOwnWeaponClock[_oWKey] = now
                    end
                end

                local paramToolName = (type(params) == "table" and typeof(params.Tool) == "Instance") and params.Tool.Name or nil
                local effDot = lowEff:find(".", 1, true)
                local effSeg1 = effDot and lowEff:sub(1, effDot - 1) or lowEff
                if effSeg1 == "gun_m1" then
                    local lastSeg = lowEff:match("([^%.]+)$")
                    if lastSeg and lastSeg ~= "requestm1" and lastSeg ~= "animate" then
                        effSeg1 = lastSeg
                    end
                elseif effSeg1 == "weaponreworks" then
                    if lowEff:find("darkblade", 1, true) then
                        effSeg1 = "darkblade"
                    end
                elseif cat == "Melee" then
                    if effSeg1 == "ghoul" then
                        effSeg1 = "sanguineart"
                    elseif effSeg1 == "angel" or effSeg1 == "angel2" then
                        effSeg1 = "divineart"
                    end
                end
                local effWeaponKey = nil
                if isMidnightPortal then
                    effWeaponKey = "midnightblade"
                elseif isBorrowedSubEff and inheritedWin and inheritedWin.weaponKey then
                    effWeaponKey = inheritedWin.weaponKey
                else
                    effWeaponKey = (paramToolName and registerWeaponDisplay(cat, paramToolName))
                        or (effSeg1 ~= "" and normalizeWeaponKey(effSeg1))
                        or nil
                    if effWeaponKey and effWeaponKey ~= "" and (weaponCfg.displayNames[cat .. "::" .. effWeaponKey] or weaponCfg.aliases[effWeaponKey]) then
                        weaponCfg.lastCastKey[cat] = effWeaponKey
                    else
                        effWeaponKey = resolveTargetWeaponKey(cat, nil)
                    end
                end
                local comp = getCompiledFor(cat, effWeaponKey)
                local secPos = extractParamSecondaryPos(params, pos)
                local isAnchorEff = (effSeg1 == "anchor" or effWeaponKey == "sharkanchor")
                local hasStageOrRemote = (type(params) == "table" and (params.Stage ~= nil or params.stage ~= nil or params.RayData ~= nil or params.FloorRay ~= nil))
                    or (secPos ~= nil)
                    or (dLocal ~= nil and dLocal > 30)
                local hasProjFlight = (type(params) == "table") and (
                    params.fireDir ~= nil or params.targetPos ~= nil or params.TargetPos ~= nil
                    or params.delayUntilTornado ~= nil or params.ProjDist ~= nil
                )
                local primaryIsRemote = hasProjFlight
                    or (dLocal ~= nil and dLocal > 20)
                    or (type(params) == "table" and (params.hitPos ~= nil or params.HitPos ~= nil or params.CF1 ~= nil or params.SlashCF ~= nil or params.EndCF ~= nil or params.EndCFrame ~= nil))
                local isMultiPhaseEff = isAnchorEff
                    or hasStageOrRemote
                    or hasProjFlight
                    or lowEff == "dragontalon.c"
                    or lowEff == "dragonheart.x"
                    or effSeg1 == "dragontalon"
                    or effSeg1 == "dragonstorm"
                    or effSeg1 == "dragonheart"
                    or effSeg1 == "foxlamp"
                    or effSeg1 == "darkdagger"
                    or effSeg1 == "spikeytrident2"
                    or effSeg1 == "doughtrident"
                    or effSeg1 == "sanguineart"
                    or effSeg1 == "midnightblade2" or effWeaponKey == "midnightblade"
                    or effSeg1 == "curseddualkatana"
                    or effSeg1 == "truetriplekatana"
                    or effSeg1 == "soulguitar"
                    or effSeg1 == "skullguitar"
                local isLongRangeEff = (effSeg1 == "dragonstorm" or effWeaponKey == "dragonstorm"
                    or effSeg1 == "soulguitar" or effSeg1 == "skullguitar"
                    or effSeg1 == "truetriplekatana" or effWeaponKey == "truetriplekatana"
                    or effSeg1 == "midnightblade2" or effWeaponKey == "midnightblade"
                    or effSeg1 == "sanguineart" or effWeaponKey == "sanguineart"
                    or hasProjFlight)
                local lagExt = getLagGrace(now)
                local winDur = ((effSeg1 == "dragonstorm" or effWeaponKey == "dragonstorm" or effSeg1 == "foxlamp" or effWeaponKey == "foxlamp") and 10.5 or ((effWeaponKey == "truetriplekatana" or isAnchorEff) and 9.0 or (isLongRangeEff and 8.0 or (isMultiPhaseEff and 7.2 or 6.0)))) + lagExt
                local winRad = (effWeaponKey == "truetriplekatana") and 145 or (isLongRangeEff and 130 or (isAnchorEff and 130 or (isMultiPhaseEff and 115 or 105)))
                -- Tính Ống Đường Bay (Ray/Capsule Window 0..400 studs, bán kính ống 60 studs) cho mọi chiêu của LocalPlayer
                local rayOrigin, rayDir = nil, nil
                if cat ~= "Race" then
                    local fDirRaw = (type(params) == "table" and params.fireDir ~= nil) and extractVecFromVal(params.fireDir) or nil
                    local origRaw = (type(params) == "table") and (extractVecFromVal(params.origin) or extractVecFromVal(params.Origin)) or nil
                    local pCFRaw = (type(params) == "table") and (
                        (typeof(params.CFrame) == "CFrame" and params.CFrame)
                        or (typeof(params.cframe) == "CFrame" and params.cframe)
                        or (typeof(params.CF) == "CFrame" and params.CF)
                        or nil
                    ) or nil
                    if fDirRaw and fDirRaw.Magnitude > 0.01 then
                        rayOrigin = origRaw or pos
                        rayDir = fDirRaw.Unit
                    elseif secPos and pos and (secPos - pos).Magnitude > 4 then
                        rayOrigin = pos
                        rayDir = (secPos - pos).Unit
                    elseif pCFRaw then
                        rayOrigin = pCFRaw.Position
                        rayDir = pCFRaw.LookVector
                    else
                        local _, lRootRay = getCharRoot()
                        if lRootRay then
                            rayOrigin = pos or lRootRay.Position
                            rayDir = lRootRay.CFrame.LookVector
                        end
                    end
                end
                local useLongTube = (not isPassiveAuraEff) and (cat == "Gun" or isLongRangeEff or isMultiPhaseEff or hasProjFlight or secPos ~= nil
                    or effSeg1 == "pain" or effSeg1 == "kitsune" or effSeg1 == "gas" or effSeg1 == "fiendyeti" or effSeg1 == "yeti")
                if not isPassiveAuraEff then
                    fxOwner.setSlotStream(cat, effWeaponKey, comp, pos, rayOrigin, rayDir, winDur, true)
                end
                pushSlotWindow({
                    cat = cat,
                    weaponKey = effWeaponKey,
                    comp = comp,
                    off = (comp == nil),
                    isPassive = isPassiveAuraEff,
                    pos = pos,
                    lastPos = pos,
                    isMovingProj = useLongTube,
                    rayOrigin = if isPassiveAuraEff then nil else rayOrigin,
                    rayDir = if isPassiveAuraEff then nil else rayDir,
                    rayMaxDist = useLongTube and 420 or 160,
                    tubeRadius = useLongTube and 56 or 38,
                    eff = lowEff,
                    createdAt = now,
                    expire = now + (isPassiveAuraEff and 1.5 or winDur),
                    radius = isPassiveAuraEff and 28 or winRad,
                    isRemoteTarget = (not isPassiveAuraEff) and (primaryIsRemote or cat == "Gun" or isLongRangeEff or secPos ~= nil)
                })
                -- Chiêu phóng xa có origin + fireDir (26 kiếm rework như TTK X, Oroshi, Shizu, Saishi, Yama, Tushita, Saber...):
                -- bơm thêm localWindow dọc đường bay để lốc xoáy / vụ nổ trễ xa LocalPlayer luôn ăn đúng màu
                local projectedForward = false
                if type(params) == "table" and params.fireDir ~= nil then
                    local fDir = extractVecFromVal(params.fireDir)
                    local origP = extractVecFromVal(params.origin) or extractVecFromVal(params.Origin) or pos
                    if fDir and fDir.Magnitude > 0.01 and origP then
                        local uDir = fDir.Unit
                        pushSlotWindow({ cat = cat, weaponKey = effWeaponKey, comp = comp, off = (comp == nil), pos = origP + uDir * 85, eff = lowEff, createdAt = now, expire = now + winDur, radius = 110, isRemoteTarget = true })
                        pushSlotWindow({ cat = cat, weaponKey = effWeaponKey, comp = comp, off = (comp == nil), pos = origP + uDir * 170, eff = lowEff, createdAt = now, expire = now + winDur, radius = 120, isRemoteTarget = true })
                        projectedForward = true
                    end
                end
                -- Chiếu thêm localWindow theo hướng CFrame.LookVector cho các chiêu phóng thẳng chỉ truyền CFrame (vd: SuperhumanV2.X Stage 2 có Distance, RengokuV2.Skill2.Attack sinh Burn ở -80 studs)
                if not isPassiveAuraEff and not projectedForward and cat ~= "Race" and type(params) == "table" then
                    local pCF = (typeof(params.CFrame) == "CFrame" and params.CFrame)
                        or (typeof(params.cframe) == "CFrame" and params.cframe)
                        or (typeof(params.CF) == "CFrame" and params.CF)
                        or nil
                    if pCF then
                        local fwdDur = math.max(winDur, 6.5)
                        local distNum = (type(params.Distance) == "number" and params.Distance > 20) and math.min(params.Distance, 380) or nil
                        if distNum then
                            pushSlotWindow({ cat = cat, weaponKey = effWeaponKey, comp = comp, off = (comp == nil), pos = pCF.Position + pCF.LookVector * (distNum * 0.55), eff = lowEff, createdAt = now, expire = now + fwdDur, radius = 110, isRemoteTarget = true })
                            pushSlotWindow({ cat = cat, weaponKey = effWeaponKey, comp = comp, off = (comp == nil), pos = pCF.Position + pCF.LookVector * distNum, eff = lowEff, createdAt = now, expire = now + fwdDur, radius = 120, isRemoteTarget = true })
                        else
                            pushSlotWindow({ cat = cat, weaponKey = effWeaponKey, comp = comp, off = (comp == nil), pos = pCF.Position + pCF.LookVector * 75, eff = lowEff, createdAt = now, expire = now + fwdDur, radius = 110, isRemoteTarget = true })
                        end
                    end
                end
                if secPos then
                    pushSlotWindow({ cat = cat, weaponKey = effWeaponKey, comp = comp, off = (comp == nil), pos = secPos, eff = lowEff, createdAt = now, expire = now + ((effSeg1 == "dragonstorm" or effWeaponKey == "dragonstorm") and 10.5 or ((isAnchorEff or isLongRangeEff) and 7.2 or 6.0)), radius = isLongRangeEff and 105 or (isAnchorEff and 105 or 90), isRemoteTarget = true })
                end
                if effSeg1 == "dragonstorm" and type(params) == "table" then
                    for _, dsk in ipairs({ "origin", "FloorRay", "RayData", "EndPoint" }) do
                        local dp = extractVecFromVal(params[dsk])
                        if dp and (not pos or (dp - pos).Magnitude > 10) then
                            pushSlotWindow({ cat = "Gun", weaponKey = "dragonstorm", comp = comp, off = (comp == nil), pos = dp, lastPos = dp, isMovingProj = true, eff = lowEff, createdAt = now, expire = now + 10.5 + lagExt, radius = 125, isRemoteTarget = true })
                        end
                    end
                end
                -- Anchor.Z ID==2 bay xa theo ProjDist (100-300+ studs): bơm sẵn localWindow tại đúng điểm rơi của AnchorGroundImpact và điểm nổ WaterExplosion/Bite
                if lowEff == "anchor.z" and type(params) == "table" and typeof(params.CFrame) == "CFrame" and type(params.ProjDist) == "number" and params.ProjDist > 10 then
                    local pDist = params.ProjDist
                    local landPos = (params.CFrame * CFrame.new(0, 0, -pDist)).Position
                    local midPos = (params.CFrame * CFrame.new(0, 0, -pDist * 0.75)).Position
                    pushSlotWindow({ cat = "Sword", weaponKey = "sharkanchor", comp = comp, off = (comp == nil), pos = landPos, eff = lowEff, createdAt = now, expire = now + 8.5, radius = 125, isRemoteTarget = true })
                    pushSlotWindow({ cat = "Sword", weaponKey = "sharkanchor", comp = comp, off = (comp == nil), pos = midPos, eff = lowEff, createdAt = now, expire = now + 8.5, radius = 105, isRemoteTarget = true })
                end
                -- Theo dõi VFX gắn trực tiếp lên mục tiêu trúng đòn của LocalPlayer (vd: DarkDagger.X hitEffect trên kẻ địch)
                if comp and type(params) == "table" then
                    for _, vk in ipairs({ "VictimRoot", "victimRoot", "HitRoot", "EnemyRoot", "VictimChar", "PositionObject", "hrp", "HRP" }) do
                        local vObj = params[vk]
                        if typeof(vObj) == "Instance" then
                            watchGrabTarget(vObj, comp)
                        end
                    end
                end
                -- Theo dõi FirePosition trễ (Dragonheart.X CFrameValue, FoxLamp.Z ObjectValue/Vector3Value + VictimRoot nổ pha cuối)
                if type(params) == "table" and params.FirePosition ~= nil then
                    local fp = params.FirePosition
                    task.spawn(function()
                        local tEnd = os.clock() + 9.5
                        local targetInst = (typeof(fp) == "Instance") and fp or nil
                        local pushedPrimary, pushedVictim = false, false
                        while state.running and os.clock() < tEnd do
                            if not targetInst and type(fp) == "number" then
                                local lChar = LocalPlayer.Character
                                if lChar then
                                    local found = lChar:FindFirstChild("DraconicFirePos" .. tostring(fp))
                                    if found and found:IsA("CFrameValue") then
                                        targetInst = found
                                    end
                                end
                            end
                            if targetInst and targetInst.Parent then
                                local resolvedPos = nil
                                if targetInst:IsA("CFrameValue") then
                                    if targetInst.Value.Position.Magnitude > 0.01 then
                                        resolvedPos = targetInst.Value.Position
                                    end
                                elseif targetInst:IsA("Vector3Value") then
                                    if targetInst.Value.Magnitude > 0.01 then
                                        resolvedPos = targetInst.Value
                                    end
                                elseif targetInst:IsA("ObjectValue") then
                                    local v = targetInst.Value
                                    if typeof(v) == "Instance" then
                                        resolvedPos = extractVecFromVal(v)
                                    end
                                end
                                if resolvedPos and not pushedPrimary then
                                    pushedPrimary = true
                                    local tNow = os.clock()
                                    pushSlotWindow({ cat = cat, weaponKey = effWeaponKey, comp = comp, off = (comp == nil), pos = resolvedPos, eff = lowEff, createdAt = tNow, expire = tNow + 8.5, radius = 150, isRemoteTarget = true })
                                end
                                local vr = targetInst:FindFirstChild("VictimRoot")
                                if vr and vr:IsA("ObjectValue") and typeof(vr.Value) == "Instance" and not pushedVictim then
                                    pushedVictim = true
                                    if comp then
                                        watchGrabTarget(vr.Value, comp)
                                    end
                                    local vp = getInstanceWorldPosition(vr.Value)
                                    if vp and vp.Magnitude > 0.01 then
                                        local tNow = os.clock()
                                        pushSlotWindow({ cat = cat, weaponKey = effWeaponKey, comp = comp, off = (comp == nil), pos = vp, eff = lowEff, createdAt = tNow, expire = tNow + 8.5, radius = 150, isRemoteTarget = true })
                                    end
                                    break
                                end
                                if pushedPrimary and targetInst:IsA("CFrameValue") then
                                    break
                                end
                            end
                            task.wait(0.05)
                        end
                    end)
                end
                if comp then
                    state.lastCastCategory = cat
                    state.lastCastCompiled = comp
                    state.lastCastClock = now
                    state.activeUntil = math.max(state.activeUntil, now + 6.5)
                    if type(params) == "table" then
                        for _, tk in ipairs({ "GrabTarget", "Target", "target", "HitTarget", "Enemy", "EnemyRoot", "Victim", "victim", "VictimChar", "VictimRoot", "victimRoot", "HitRoot" }) do
                            local tv = params[tk]
                            if typeof(tv) == "Instance" then
                                watchGrabTarget(tv, comp)
                            end
                        end
                        if type(params.Victims) == "table" then
                            local watchedCount = 0
                            for _, vItem in pairs(params.Victims) do
                                if typeof(vItem) == "Instance" then
                                    watchGrabTarget(vItem, comp)
                                    watchedCount = watchedCount + 1
                                    if watchedCount >= 6 then
                                        break
                                    end
                                end
                            end
                        end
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
        if not (inst:IsA("BasePart") or inst:IsA("Model") or inst:IsA("Folder")) then
            return nil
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

    findEphemeralCacheTop = function(inst, rootContainer)
        if not inst or not rootContainer then
            return nil
        end
        local top, sub = nil, nil
        local cur = inst
        local steps = 0
        while cur and cur ~= rootContainer and cur ~= workspace and steps < 10 do
            sub = top
            top = cur
            cur = cur.Parent
            steps = steps + 1
        end
        if cur ~= rootContainer or not top then
            return nil
        end
        if PERSISTENT_ROOT_FOLDERS[top] or PERSISTENT_POOL_NAMES[top.Name] or (rootContainer == workspace.Terrain and top:FindFirstChild("AttachmentPairContainer") ~= nil) then
            if sub and not PERSISTENT_POOL_NAMES[sub.Name] and (sub:IsA("Folder") or sub:IsA("Model") or sub:IsA("BasePart")) then
                return sub
            end
            return nil
        end
        return top
    end

    local function findBestLocalWindow(pos, preferredCat, dLocal, dOtherMin, allowCrossCat, eqCatHint)
        local now = os.clock()
        local bestMatch, bestMatchD = nil, 1e9
        local bestFallback, bestFallbackD = nil, 1e9
        local function scanSlotBucket(bucket)
            if not bucket then
                return
            end
            for i = #bucket, 1, -1 do
                local w = bucket[i]
                if now <= w.expire then
                    local rad = (w.cat == "Gun" and w.weaponKey == "skullguitar") and math.max(w.radius or 75, 220) or (w.radius or 75)
                    local d = nil
                    if w.pos and pos then
                        local dist = (pos - w.pos).Magnitude
                        if dist <= rad then
                            d = dist
                        end
                    end
                    if w.lastPos and pos and w.lastPos ~= w.pos and w.isMovingProj and not w.isPreWarm then
                        local distLast = (pos - w.lastPos).Magnitude
                        local lastRad = math.min(rad, 52)
                        if distLast <= lastRad and (not d or distLast < d) then
                            d = distLast
                        end
                    end
                    if pos and w.rayOrigin and w.rayDir then
                        local rel = pos - w.rayOrigin
                        local maxD = w.rayMaxDist or 400
                        local proj = rel:Dot(w.rayDir)
                        if proj >= -18 and proj <= maxD + 18 then
                            local t = math.clamp(proj, 0, maxD)
                            local closest = w.rayOrigin + w.rayDir * t
                            local tubeD = (pos - closest).Magnitude
                            if tubeD <= (w.tubeRadius or 56) then
                                if not d or tubeD < d then
                                    d = tubeD
                                end
                            end
                        end
                    end
                    if d == nil and (not w.pos) and pos and dLocal and dLocal <= 65 and (not dOtherMin or dLocal <= dOtherMin + 2) and (now - (w.createdAt or 0)) <= 0.9 then
                        d = dLocal
                    end
                    if d ~= nil then
                        local wWeak = (w.isPreWarm == true or w.isPassive == true)
                        if preferredCat and w.cat == preferredCat then
                            local better = false
                            if not bestMatch then
                                better = true
                            else
                                local bmWeak = (bestMatch.isPreWarm == true or bestMatch.isPassive == true)
                                if bmWeak and not wWeak then
                                    better = true
                                elseif wWeak and not bmWeak then
                                    better = false
                                elseif d <= 55 and bestMatchD <= 55 and (w.createdAt or 0) > (bestMatch.createdAt or 0) + 0.35 then
                                    better = true
                                elseif d <= 55 and bestMatchD <= 55 and (bestMatch.createdAt or 0) > (w.createdAt or 0) + 0.35 then
                                    better = false
                                elseif math.abs(d - bestMatchD) <= 6 then
                                    local dtM = (w.createdAt or 0) - (bestMatch.createdAt or 0)
                                    if math.abs(dtM) <= 0.15 and w.cat == bestMatch.cat and bestMatch.off ~= w.off then
                                        better = (not w.off)
                                    else
                                        better = dtM > 0
                                    end
                                else
                                    better = d < bestMatchD
                                end
                            end
                            if better then
                                bestMatch, bestMatchD = w, d
                            end
                        elseif allowCrossCat or not preferredCat then
                            local betterFb = false
                            if not bestFallback then
                                betterFb = true
                            else
                                local fbWeak = (bestFallback.isPreWarm == true or bestFallback.isPassive == true)
                                if fbWeak and not wWeak then
                                    betterFb = true
                                elseif wWeak and not fbWeak then
                                    betterFb = false
                                elseif d <= 55 and bestFallbackD <= 55 and (w.createdAt or 0) > (bestFallback.createdAt or 0) + 0.35 then
                                    betterFb = true
                                elseif d <= 55 and bestFallbackD <= 55 and (bestFallback.createdAt or 0) > (w.createdAt or 0) + 0.35 then
                                    betterFb = false
                                elseif math.abs(d - bestFallbackD) <= 4 then
                                    local dtFb = (w.createdAt or 0) - (bestFallback.createdAt or 0)
                                    if math.abs(dtFb) <= 0.15 and w.cat == bestFallback.cat and bestFallback.off ~= w.off then
                                        betterFb = (not w.off)
                                    else
                                        betterFb = dtFb > 0
                                    end
                                else
                                    betterFb = d < bestFallbackD
                                end
                            end
                            if betterFb then
                                bestFallback, bestFallbackD = w, d
                            end
                        end
                    end
                end
            end
        end
        -- Đa luồng độc lập tuyệt đối: khi đã biết chính xác slot (preferredCat) và không cho phép mượn chéo -> CHỈ quét duy nhất luồng slotWindows[preferredCat]!
        if preferredCat and not allowCrossCat then
            scanSlotBucket(slotWindows[preferredCat])
        else
            for ci = 1, #SLOT_CATS do
                local cName = SLOT_CATS[ci]
                if cName ~= "Race" or preferredCat == "Race" then
                    scanSlotBucket(slotWindows[cName])
                end
            end
        end
        -- Cửa sổ chiêu THẬT đang hoạt động (not isPreWarm & not isPassive) LUÔN thắng cửa sổ prewarm/passive để tuyệt đối không đè luồng!
        if bestMatch and bestFallback and (bestMatch.isPreWarm or bestMatch.isPassive) and not (bestFallback.isPreWarm or bestFallback.isPassive) then
            return bestFallback, bestFallbackD
        end
        if bestMatch then
            return bestMatch, bestMatchD
        end
        return bestFallback, (bestFallback and bestFallbackD or nil)
    end

    function fxOwner.hasRecentBindableForInst(inst, knownPos)
        local pos = knownPos or getInstanceWorldPosition(inst)
        local dLocal, dOtherMin = getDistancesForPos(pos)
        local w = findBestLocalWindow(pos, nil, dLocal, dOtherMin)
        return w ~= nil and not w.off
    end

    function fxOwner.getLocalWindowCat(pos, preferredCat)
        local dLocal, dOtherMin = getDistancesForPos(pos)
        local w = findBestLocalWindow(pos, preferredCat, dLocal, dOtherMin, true)
        if w then
            return w.off and "OFF" or w.cat
        end
        return nil
    end

    function fxOwner.getLocalWindowComp(pos, preferredCat)
        local dLocal, dOtherMin = getDistancesForPos(pos)
        local w = findBestLocalWindow(pos, preferredCat, dLocal, dOtherMin, true)
        if w then
            if w.off then
                return "OFF", w.cat
            end
            return w.comp or getCompiledFor(w.cat, w.weaponKey), w.cat
        end
        return nil, nil
    end

    function fxOwner.isForeignNearPos(pos)
        if not pos then
            return false
        end
        local dLocal, dOtherMin, dOtherPlayerMin = getDistancesForPos(pos)
        local hasLocalW = findBestLocalWindow(pos, nil, dLocal, dOtherMin) ~= nil
        if hasForeignWindowNear(pos) and not hasLocalW then
            return true
        end
        local sinceOwn = os.clock() - math.max(lastOwnActionAt, state.lastSkillTriggerClock, lastHoldingTrueAt)
        if not hasLocalW and sinceOwn > 1.8 and dOtherPlayerMin and (not dLocal or dOtherPlayerMin + 8 < dLocal) then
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
        if hasAnySlotWindow() then
            return true
        end
        local recentOwn = (now - math.max(lastOwnActionAt, state.lastSkillTriggerClock)) <= 1.6
        if not recentOwn then
            return false
        end
        local _, root = getCharRoot()
        if root and fxOwner.isForeignNearPos(root.Position) then
            return false
        end
        return true
    end

    -- Tự sửa cache EffectsFolder nếu node đầu không định danh (Flame/Charge/Wave) nhưng node sau có alias độc quyền (StartShot/FloorShoot/FloorFlame/DragonExplode)
    local function resolveExplicitFolderOverride(inst, cacheTop, currentCached)
        if cacheTop ~= nil and cacheTop.Name ~= "EffectsFolder" and ownedFolderExplicit[cacheTop] then
            return currentCached, false
        end
        local isGenericTop = cacheTop ~= nil and (cacheTop.Name == "EffectsFolder" or classifier.matchExactNameToCategory(cacheTop.Name, true) == nil)
        if not (isGenericTop and classifier.isExplicitWeaponAlias(inst)) then
            return currentCached, false
        end
        local expCat = classifier.inferCategoryFromInstance(inst)
        if not expCat then
            return currentCached, false
        end
        local expWKey = classifier.inferWeaponKeyFromInstance(inst, expCat)
        local expStream = fxOwner.getSlotStream(expCat)
        -- Nếu EffectsFolder ĐÃ được khóa cho 1 bảng màu hợp lệ, CHỈ cho phép ghi đè nếu nhóm mới thực sự đang có luồng chiêu thật (isReal) khớp đúng vũ khí!
        if type(currentCached) == "table" and currentCached.category ~= expCat then
            if not (expStream and expStream.isReal and (not expWKey or expStream.weaponKey == expWKey)) then
                return currentCached, false
            end
        end
        local expComp = nil
        if expStream and (not expWKey or expStream.weaponKey == expWKey) then
            expComp = expStream.off and "OFF" or expStream.comp
        else
            expComp = getCompiledFor(expCat, expWKey) or "OFF"
        end
        if expComp ~= currentCached then
            ownedFolderComp[cacheTop] = expComp
            ownedFolderExplicit[cacheTop] = true
            return expComp, true
        end
        return currentCached, false
    end

    -- Tách bạch 2 bước: (1) Xác thực quyền sở hữu LocalPlayer chặt chẽ, (2) Phân loại vũ khí ưu tiên tên chiêu -> cửa sổ khớp -> vũ khí đang cầm
    function fxOwner.checkSpawn(inst, isTerrain, inferredCatOverride, knownPos, isFrame0)
        if not state.running or not inst or not inst.Parent or isBlockedEnemyOrForeignChar(inst) then
            return false, nil, nil
        end
        if not isTerrain and isOtherPlayersGhostStorage(inst) then
            return false, nil, nil
        end
        if not isTerrain and inst:FindFirstAncestor("GhostProxyStorage_" .. LocalPlayer.Name) then
            local comp = getCompiledFor("Fruit", nil)
            return (comp ~= nil), comp, "Fruit"
        end

        local rootCont = isTerrain and workspace.Terrain or worldOrigin
        local cacheTop = findEphemeralCacheTop(inst, rootCont)

        if cacheTop then
            if foreignFolders[cacheTop] then
                return false, nil, nil
            end
            local cached = ownedFolderComp[cacheTop]
            if cached ~= nil then
                local fixedComp, changed = resolveExplicitFolderOverride(inst, cacheTop, cached)
                if changed then
                    cached = fixedComp
                end
                if cached == "OFF" then
                    return false, nil, nil
                else
                    return true, cached, cached.category
                end
            end
        end

        local po = inst:FindFirstChild("PlayerObject") or (cacheTop and cacheTop:FindFirstChild("PlayerObject"))
        if po and po:IsA("ObjectValue") and typeof(po.Value) == "Instance" then
            if po.Value ~= LocalPlayer then
                if cacheTop then
                    foreignFolders[cacheTop] = true
                    restoreForeignSubtree(cacheTop)
                else
                    restoreForeignSubtree(inst)
                end
                return false, nil, nil
            end
        end
        local folderUidMine = false
        if isNamedAfterEnemyOrForeignPlayer(inst, cacheTop) then
            if cacheTop then
                foreignFolders[cacheTop] = true
            end
            return false, nil, nil
        end
        if cacheTop then
            local painPlr = cacheTop.Name:match("^PainCBeam_(.+)$")
            if painPlr then
                if painPlr == wsCache.myName then
                    local pComp = getCompiledFor("Fruit", "pain")
                    ownedFolderComp[cacheTop] = pComp or "OFF"
                    return (pComp ~= nil), pComp, "Fruit"
                else
                    foreignFolders[cacheTop] = true
                    return false, nil, nil
                end
            end
            local dgUid = cacheTop.Name:match("^DragonGatlingX_(%d+)")
            if dgUid then
                if dgUid == tostring(LocalPlayer.UserId) then
                    folderUidMine = true
                else
                    foreignFolders[cacheTop] = true
                    return false, nil, nil
                end
            end
            local cnTop = cacheTop.Name
            local namedPlr = cnTop:match("^LightningC_(.+)$")
                or cnTop:match("^LightningZHeld_(.+)$")
                or cnTop:match("^BossCrater_(.+)$")
                or cnTop:match("^(.+)_ThunderNuke$")
                or cnTop:match("^PainAura(.+)$")
                or cnTop:match("^SnowBall_(.+)$")
            if namedPlr and namedPlr ~= "" then
                if namedPlr == wsCache.myName or namedPlr == LocalPlayer.Name then
                    folderUidMine = true
                else
                    foreignFolders[cacheTop] = true
                    restoreForeignSubtree(cacheTop)
                    return false, nil, nil
                end
            end
        end
        local scOwnerName = (cacheTop and cacheTop.Name or inst.Name):match("^SkinnedCylinderCastBy(.+)$")
        if scOwnerName then
            if scOwnerName == LocalPlayer.Name then
                folderUidMine = true
            else
                if cacheTop then
                    foreignFolders[cacheTop] = true
                end
                return false, nil, nil
            end
        end

        local weldOwner = checkDirectWeldOwner(inst) or (cacheTop and cacheTop ~= inst and checkDirectWeldOwner(cacheTop) or nil)
        if weldOwner == "foreign" then
            if cacheTop then
                foreignFolders[cacheTop] = true
            end
            return false, nil, nil
        end

        local now = os.clock()
        local justDamaged = (now - state.lastDamagedAt) <= 0.28
        local ownRecentCast = (now - math.max(lastOwnActionAt, state.lastSkillTriggerClock, lastHoldingTrueAt)) <= 0.65
        local pos = knownPos or getInstanceWorldPosition(inst)
        local dLocalPre, dOtherPre, dOtherPlayerPre = getDistancesForPos(pos)
        local _, eqCat = classifier.getEquippedWeaponAndCategory()
        local inferredCat = inferredCatOverride or classifier.inferCategoryFromInstance(inst)
        local ownedMatchCat = classifier.matchesOwnedToolName(inst)
        local strictPreferredCat = inferredCat or ownedMatchCat
        local foreignWObj, foreignDist = findBestForeignWindow(pos, inferredCat)
        local foreignW = (foreignWObj ~= nil)
        -- Weld gắn trực tiếp lên nhân vật mình: chỉ chặn nếu vừa bị đánh trúng hoặc có chiêu địch ngay sát mà mình không vừa tung chiêu
        local isExplicitLocal = folderUidMine
            or (po and po.Value == LocalPlayer)
            or (weldOwner == "local" and (ownRecentCast or (not justDamaged and not foreignW)))
        -- Không tự duyệt node chưa có vị trí (hoặc mới clone ở gốc 0,0,0) nếu chưa có bằng chứng sở hữu trực tiếp
        if not isExplicitLocal and (not pos or pos.Magnitude < 2.5) then
            return nil, nil, nil
        end

        local dLocal, dOtherMin, dOtherPlayerMin = dLocalPre, dOtherPre, dOtherPlayerPre
        -- Chỉ cho phép mượn cửa sổ khác nhóm khi KHÔNG suy luận được nhóm (hiệu ứng dùng chung) hoặc đúng trường hợp Spikey Trident sinh Dough/Drip/Generic
        local lowInstN = inst.Name:lower()
        local isDoughDripSub = (inst.Name == "Dough/Drip/Generic")
        local isCrossWeaponSub = (isDoughDripSub and (
                weaponCfg.lastCastKey.Sword == "spikeytrident"
                or weaponCfg.lastCastKey.Fruit == "dough"
                or (now - (recentOwnWeaponClock["spikeytrident"] or 0)) <= 9.0
                or (now - (recentOwnWeaponClock["dough"] or 0)) <= 9.0
            ))
            or lowInstN:find("water", 1, true) ~= nil
            or lowInstN:find("splash", 1, true) ~= nil
            or lowInstN:find("shark", 1, true) ~= nil
            or (lowInstN:find("lightning", 1, true) ~= nil and not lowInstN:find("lightningexplosion", 1, true) and not lowInstN:find("lightningc_", 1, true) and not lowInstN:find("lightningzheld_", 1, true) and not (foreignWObj and (foreignWObj.weaponKey == "lightning" or foreignWObj.weaponKey == "rumble")))
            or (lowInstN:find("electric", 1, true) ~= nil and not (foreignWObj and (foreignWObj.weaponKey == "lightning" or foreignWObj.weaponKey == "rumble")))
            or (lowInstN:find("bolt", 1, true) ~= nil and lowInstN ~= "boltpart" and not (foreignWObj and (foreignWObj.weaponKey == "lightning" or foreignWObj.weaponKey == "rumble")))
            or lowInstN:find("petal", 1, true) ~= nil
            or lowInstN:find("rose", 1, true) ~= nil
            or lowInstN:find("spiral", 1, true) ~= nil
            or lowInstN:find("swirly", 1, true) ~= nil
            or lowInstN:find("basicbeam", 1, true) ~= nil
            or lowInstN:find("pulsingbeam", 1, true) ~= nil
            or lowInstN:find("spintrail", 1, true) ~= nil
            or lowInstN:find("dashtrail", 1, true) ~= nil
            or lowInstN:find("upperslash", 1, true) ~= nil
            or lowInstN:find("downslash", 1, true) ~= nil
            or lowInstN:find("groundimpactspark", 1, true) ~= nil
            or lowInstN:find("groundcut", 1, true) ~= nil
            or lowInstN:find("explosionstartimpact", 1, true) ~= nil
            or lowInstN:find("explosionimpact", 1, true) ~= nil
            or lowInstN:find("tornado", 1, true) ~= nil
            or lowInstN:find("groundburn", 1, true) ~= nil
            or lowInstN:find("burn", 1, true) ~= nil
            or lowInstN:find("fire", 1, true) ~= nil
            or lowInstN:find("flame", 1, true) ~= nil
            or lowInstN:find("ember", 1, true) ~= nil
            or lowInstN:find("explosion", 1, true) ~= nil
            or lowInstN:find("shockwave", 1, true) ~= nil
            or lowInstN:find("crater", 1, true) ~= nil
            or lowInstN:find("impact", 1, true) ~= nil
            or lowInstN:find("slashprojectile", 1, true) ~= nil
            or (lowInstN == "wind" and inst.Parent == worldOrigin and inst:FindFirstChild("Decal") ~= nil)
            or lowInstN == "meshshockwaves" or lowInstN == "groundwave" or lowInstN == "innerwind" or lowInstN == "outerwind"
            or lowInstN == "waves" or lowInstN == "explosionsource"
            or (lowInstN == "boltpart" and not (foreignWObj and (foreignWObj.weaponKey == "lightning" or foreignWObj.weaponKey == "rumble")))
            or (inst.Parent == worldOrigin and inst:IsA("MeshPart") and lowInstN:match("^[1-8]$") ~= nil)
        local isExplicitAliasPre = (inferredCat ~= nil) and classifier.isExplicitWeaponAlias(inst)
        local allowCrossCat = (inferredCat == nil) or (isCrossWeaponSub and not isExplicitAliasPre)
        local localW, localDist = findBestLocalWindow(pos, strictPreferredCat, dLocal, dOtherMin, allowCrossCat, eqCat)

        local eqToolNow = select(1, classifier.getEquippedWeaponAndCategory())
        local eqWKeyNow = eqToolNow and normalizeWeaponKey(eqToolNow.Name) or nil
        local instWKeyPre = inferredCat and classifier.inferWeaponKeyFromInstance(inst, inferredCat) or nil
        local ownWeaponKeyMatch = (instWKeyPre ~= nil) and (
            instWKeyPre == eqWKeyNow
            or (inferredCat and instWKeyPre == weaponCfg.lastCastKey[inferredCat])
        )

        -- ĐẤU TAY ĐÔI DANH TÍNH VŨ KHÍ + KHOẢNG CÁCH GỐC + CHỐNG HOÁN ĐỔI KHI 2 NGƯỜI TUNG CHIÊU CÙNG LÚC:
        local fwWins = false
        if localW and foreignWObj then
            local fCatMatches = (inferredCat ~= nil and foreignWObj.cat == inferredCat)
            local lCatMatches = (inferredCat ~= nil and localW.cat == inferredCat)
            local lWeaponMatch = (instWKeyPre ~= nil) and (weaponKeysMatch(instWKeyPre, localW.weaponKey) or ownWeaponKeyMatch)
            local fWeaponMatch = (instWKeyPre ~= nil and foreignWObj.weaponKey ~= nil and weaponKeysMatch(instWKeyPre, foreignWObj.weaponKey))
            local origLD = (pos and localW.pos) and (pos - localW.pos).Magnitude or localDist
            local origFD = (pos and foreignWObj.pos) and (pos - foreignWObj.pos).Magnitude or foreignDist
            if lWeaponMatch and not fWeaponMatch then
                -- Chính tên vũ khí/trái của LocalPlayer (vd chiêu tầm xa của mình bay trúng địch) -> TUYỆT ĐỐI giữ màu cho mình!
                fwWins = false
            elseif fWeaponMatch and not lWeaponMatch then
                -- Chính tên vũ khí/trái của địch (vd chiêu tầm xa của địch bay trúng mình) -> TUYỆT ĐỐI chặn!
                fwWins = true
            elseif fCatMatches and not lCatMatches then
                fwWins = true
            elseif lCatMatches and not fCatMatches and (localW.isRemoteTarget or (dLocal and dLocal <= 45)) then
                fwWins = false
            elseif localW.isPreWarm then
                -- Cửa sổ Effect.Bindable THẬT của quái hoặc người chơi khác LUÔN thắng preWarm (kể cả khi đứng sát quái!)
                local fFreshPre = (now - (foreignWObj.createdAt or 0)) <= 1.5
                local localJustPressedNear = (not justDamaged) and dLocal and dLocal <= 14
                    and (now - (localW.createdAt or 0)) <= 0.28
                    and (not dOtherPlayerMin or dLocal + 3 < dOtherPlayerMin)
                    and (not dOtherMin or dLocal + 3 < dOtherMin)
                if fFreshPre or not localJustPressedNear then
                    fwWins = true
                end
            elseif justDamaged and dLocal and dLocal <= 18 and not lWeaponMatch and not ownedMatchCat
                and ((foreignWObj.createdAt or 0) >= (localW.createdAt or 0) - 0.10 or (now - (localW.createdAt or 0)) > 1.2)
            then
                -- Chỉ coi là đòn địch trúng mình nếu cửa sổ địch MỚI HƠN (hoặc ngang bằng) cửa sổ thật của mình; KHÔNG giết chiêu mình vừa tung trong lúc trao đổi đòn!
                fwWins = true
            elseif dOtherPlayerMin and dOtherPlayerMin <= 34 and dLocal and (dOtherPlayerMin + 3 < dLocal) and not lWeaponMatch
                and (foreignWObj.createdAt or 0) > (localW.createdAt or 0) + 0.10
            then
                -- Chỉ chặn khi cửa sổ địch THỰC SỰ MỚI HƠN chiêu của mình (vì chiêu của mình đánh trúng địch đương nhiên nổ sát địch hơn sát mình!)
                fwWins = true
            elseif dOtherMin and dOtherMin <= 24 and dLocal and (dOtherMin + 3 < dLocal) and not lWeaponMatch and not localW.isRemoteTarget
                and (foreignWObj.createdAt or 0) > (localW.createdAt or 0) + 0.10
            then
                fwWins = true
            elseif foreignWObj.cat == "Race" and inferredCat == nil and not ownedMatchCat and foreignDist and foreignDist <= 65 then
                fwWins = true
            elseif inferredCat == nil and not ownedMatchCat then
                -- Áp dụng cho CẢ người chơi khác lẫn quái: nếu chiêu địch/quái mới hơn chiêu mình và nổ gần tâm chiêu địch -> chặn tuyệt đối!
                local foreignNewer = (foreignWObj.createdAt or 0) > (localW.createdAt or 0) + 0.10
                local localClearlyNewer = (not localW.isPreWarm)
                    and ((localW.createdAt or 0) > (foreignWObj.createdAt or 0) + 0.20)
                if foreignNewer and origFD and (not origLD or origFD <= origLD + 8) then
                    fwWins = true
                elseif not localClearlyNewer then
                    -- Cả 2 tung chiêu gần như cùng lúc (chênh <= 0.2s) & VFX không mang tên riêng: so khoảng cách TỚI GỐC TUNG CHIÊU
                    local clearlyMine = (not (justDamaged and dLocal and dLocal <= 14))
                        and origLD and (not origFD or origLD + 4 < origFD)
                    if not clearlyMine then
                        fwWins = true
                    end
                end
            elseif (foreignWObj.createdAt or 0) > (localW.createdAt or 0) + 0.10 and origFD and origLD and (origFD + 4 < origLD) then
                fwWins = true
            elseif (foreignWObj.createdAt or 0) > (localW.createdAt or 0) + 0.10 and foreignDist and localDist and (foreignDist + 3 < localDist) then
                fwWins = true
            end
            if fwWins then
                localW = nil
            end
        end
        -- Chỉ siết rào dOtherPlayerMin khi cửa sổ địch THỰC SỰ MỚI HƠN chiêu của LocalPlayer (tuyệt đối không xóa localW mới hơn chỉ vì chiêu mình nổ sát người địch hoặc đang bị đánh!)
        if localW and not isExplicitLocal and foreignW and foreignWObj
            and (foreignWObj.createdAt or 0) > (localW.createdAt or 0) + 0.10
        then
            if dOtherPlayerMin and dOtherPlayerMin <= 34 and dLocal and (dOtherPlayerMin + 4 < dLocal) then
                local lWMatch2 = (instWKeyPre ~= nil) and (instWKeyPre == localW.weaponKey or ownWeaponKeyMatch)
                local provenMine = lWMatch2
                    or ((inferredCat ~= nil and inferredCat == localW.cat)
                        and (ownedMatchCat == localW.cat or isCrossWeaponSub)
                        and localW.isRemoteTarget and localDist and localDist <= 26)
                if not provenMine then
                    localW = nil
                end
            end
        end

        -- Nhận diện hiệu ứng hậu trúng đích của chính vũ khí/chiêu mình vừa tung (vd: DownSlamGroundHit, FloorShoot nổ trên người quái/địch)
        local sinceOwnCast = now - math.max(lastOwnActionAt, state.lastSkillTriggerClock, lastHoldingTrueAt)
        local nearRealOtherPlayer = (dOtherPlayerMin ~= nil and (dOtherPlayerMin + 4 < (dLocal or 1e9)))
        local nearOtherPlayer = (foreignW and nearRealOtherPlayer)
            or (not localW and nearRealOtherPlayer and sinceOwnCast > 1.2)
            or (dOtherMin ~= nil and (dOtherMin + 8 < (dLocal or 1e9)) and sinceOwnCast > 1.2)
        local isOwnPostHitMatch = ((ownedMatchCat ~= nil and (ownedMatchCat == eqCat or ownedMatchCat == state.lastCastCategory)) or ownWeaponKeyMatch)
            and sinceOwnCast <= 8.0
            and (dLocal == nil or dLocal <= 420)
            and not (foreignW and foreignWObj and (foreignWObj.cat ~= nil or foreignWObj.isOtherPlayer))

        -- BƯỚC 1: CỔNG QUYỀN SỞ HỮU NGHIÊM NGẶT (ưu tiên bằng chứng Effect.Bindable, không đầu độc nhầm foreignFolders khi vừa tung chiêu)
        if not isExplicitLocal then
            -- Chặn hiệu ứng bị quái/người chơi đánh trúng ngay trên người LocalPlayer CHỈ KHI không có localW thật mới hơn (hoặc mình không vừa tung chiêu)
            local hasNewerRealLocal = localW ~= nil and not localW.isPreWarm
                and (not foreignWObj or (localW.createdAt or 0) >= (foreignWObj.createdAt or 0) - 0.10)
            if justDamaged and not hasNewerRealLocal and dLocal and dLocal <= 18 and inferredCat == nil and not ownedMatchCat and (foreignW or not ownRecentCast) then
                return false, nil, nil
            end
            local lagG = getLagGrace(now)
            if foreignW and (not localW or fwWins) then
                -- Frame 0 khi chính bạn vừa bấm chiêu (<= 0.45s + lagG) mà chỉ gặp foreignWindow cũ (> 1.0s) không khớp tên chiêu -> cho chờ 1-2 frame đợi Effect.Bindable về, KHÔNG đầu độc sớm foreignFolders!
                if isFrame0 and sinceOwnCast <= (0.45 + lagG) and not justDamaged
                    and dLocal and dLocal <= 26
                    and foreignWObj and (now - (foreignWObj.createdAt or 0)) > 1.0
                    and (inferredCat == nil or foreignWObj.cat ~= inferredCat)
                    and (instWKeyPre == nil or foreignWObj.weaponKey ~= instWKeyPre)
                then
                    return nil, nil, nil
                end
                if cacheTop then
                    foreignFolders[cacheTop] = true
                end
                return false, nil, nil
            end
            -- Nếu không có localW hợp lệ mà hiệu ứng sinh gần người chơi/quái khác hơn LocalPlayer -> chặn ngay
            if not localW and not isOwnPostHitMatch and nearOtherPlayer then
                if cacheTop and (foreignW or sinceOwnCast > (2.5 + lagG)) then
                    foreignFolders[cacheTop] = true
                end
                return false, nil, nil
            end
            if not localW and not isOwnPostHitMatch then
                -- Hiệu ứng mồ côi (chưa kịp có Effect.Bindable):
                -- Nhận khi nổ sát LocalPlayer (<= 24 studs) trong 0.55s (+ lagG khi giật lag) sau khi chính bạn bấm chiêu và KHÔNG có foreignWindow/justDamaged;
                -- nếu nổ ngay phía trước bạn (<= 18 studs) lên người chơi/quái đang đứng yên không tung chiêu, nới biên khoảng cách +8 studs để không bị hoàn nguyên màu gốc!
                local proximitySlack = (dLocal ~= nil and dLocal <= 18) and 8 or 2
                local recentOwn = dLocal ~= nil and dLocal <= 24
                    and sinceOwnCast <= (0.55 + lagG)
                    and not foreignW
                    and not (justDamaged and dLocal <= 10)
                    and (not dOtherPlayerMin or dLocal <= dOtherPlayerMin + proximitySlack)
                    and (not dOtherMin or dLocal <= dOtherMin + proximitySlack)
                if not recentOwn then
                    if isFrame0 and sinceOwnCast <= (0.90 + lagG) and not foreignW then
                        return nil, nil, nil
                    end
                    return false, nil, nil
                end
            end
        end

        -- BƯỚC 2: PHÂN LOẠI MÀU ĐÚNG LOẠI VŨ KHÍ + TÊN VŨ KHÍ (bọc 3 lớp cách ly tuyệt đối VFX Tộc)
        local isRaceFx = fxOwner.isEffectiveRaceVfx(inst, now)
        if isRaceFx then
            local myRaceKey = getLocalPlayerRaceKey()
            local instRaceKey = classifier.inferWeaponKeyFromInstance(inst, "Race")
            -- Lớp 2A: Chặn tuyệt đối VFX của Tộc khác với Tộc hiện tại của LocalPlayer
            if instRaceKey and myRaceKey and instRaceKey ~= myRaceKey then
                if cacheTop then
                    foreignFolders[cacheTop] = true
                end
                return false, nil, nil
            end
            -- Lớp 2B: Chặn tuyệt đối VFX độc quyền V4 nếu LocalPlayer chưa bật V4 và cũng không vừa kích hoạt biến hình V4
            if classifier.isRaceV4ExclusiveInstance(inst) and not isLocalRaceV4Active() and (now - lastRaceCastAt) > 8.5 then
                if cacheTop then
                    foreignFolders[cacheTop] = true
                end
                return false, nil, nil
            end
            -- Lớp 1: Khóa cứng bảng màu Race — tắt Race là trả màu gốc, TUYỆT ĐỐI không mượn màu vũ khí
            local raceComp = getCompiledFor("Race", instRaceKey or myRaceKey)
            if not raceComp then
                if cacheTop then
                    ownedFolderComp[cacheTop] = "OFF"
                end
                return false, nil, "Race"
            end
            if cacheTop then
                ownedFolderComp[cacheTop] = raceComp
            end
            return true, raceComp, "Race"
        end
        local resolvedCat = if inferredCat == "Race" then nil else inferredCat
        local preferLocalWinWeapon = false
        local isExplicitAlias = (resolvedCat ~= nil) and classifier.isExplicitWeaponAlias(inst)
        local isGenericFxFolder = (cacheTop ~= nil and cacheTop.Name == "EffectsFolder")
        local canCacheOff = (cacheTop ~= nil) and (not isGenericFxFolder or isExplicitAlias)
        -- CHỈ cho phép mượn nhóm khác với sub-effect dùng chung THỰC SỰ (không ghi đè alias độc quyền như FloorFlame/DragonExplode của Dragonstorm);
        -- TUYỆT ĐỐI KHÔNG cướp hiệu ứng của nhóm khác!
        if not isRaceFx and localW and localW.cat and localW.cat ~= "Race" then
            local crossWKeyConflict = (instWKeyPre ~= nil and localW.weaponKey ~= nil
                and not weaponKeysMatch(instWKeyPre, localW.weaponKey)
                and not (isDoughDripSub and localW.weaponKey == "spikeytrident"))
            if isCrossWeaponSub and not isExplicitAlias and not crossWKeyConflict then
                if localW.off then
                    if canCacheOff then
                        ownedFolderComp[cacheTop] = "OFF"
                    end
                    return false, nil, nil
                end
                resolvedCat = localW.cat
                preferLocalWinWeapon = true
            elseif resolvedCat ~= nil and resolvedCat ~= localW.cat and not isExplicitLocal and not ownedMatchCat and not isExplicitAlias then
                return false, nil, nil
            end
        end
        if not resolvedCat then
            if localW and not localW.isPreWarm and localW.cat ~= "Race" then
                if localW.off then
                    if canCacheOff then
                        ownedFolderComp[cacheTop] = "OFF"
                    end
                    return false, nil, nil
                end
                resolvedCat = localW.cat
            else
                local bestRealStream = fxOwner.getBestActiveStream(pos)
                if bestRealStream and bestRealStream.cat ~= "Race" then
                    if bestRealStream.off then
                        if canCacheOff then
                            ownedFolderComp[cacheTop] = "OFF"
                        end
                        return false, nil, nil
                    end
                    resolvedCat = bestRealStream.cat
                elseif localW and localW.cat ~= "Race" then
                    if localW.off then
                        if canCacheOff then
                            ownedFolderComp[cacheTop] = "OFF"
                        end
                        return false, nil, nil
                    end
                    resolvedCat = localW.cat
                elseif eqCat and eqCat ~= "Race" and (now - (slotActionAt[eqCat] or 0)) <= 3.5 then
                    resolvedCat = eqCat
                end
            end
        end

        local instWKey = classifier.inferWeaponKeyFromInstance(inst, resolvedCat)
        local activeSlotStream = resolvedCat and fxOwner.getSlotStream(resolvedCat) or nil
        -- Chặn quái/boss/người chơi khác tung chiêu KHÁC tên vũ khí với vũ khí LocalPlayer đang sở hữu/cầm (giữ màu hậu chiêu của vũ khí bạn vừa tung trong combo <= 11.5s kể cả khi đã đổi vũ khí!)
        local recentOwnComboWKey = (instWKey ~= nil) and (
            (now - (recentOwnWeaponClock[instWKey] or 0)) <= 11.5
            or (activeSlotStream and activeSlotStream.weaponKey == instWKey and now <= (activeSlotStream.expireAt or 0))
            or (resolvedCat and weaponCfg.lastCastKey[resolvedCat] == instWKey and (now - (slotActionAt[resolvedCat] or 0)) <= 10.5)
        )
        if not isExplicitLocal and not preferLocalWinWeapon and instWKey and not ownedMatchCat and not recentOwnComboWKey then
            if localW and localW.weaponKey and not weaponKeysMatch(instWKey, localW.weaponKey) then
                if cacheTop and not isGenericFxFolder then
                    foreignFolders[cacheTop] = true
                end
                return false, nil, nil
            end
            if not ownWeaponKeyMatch and instWKey ~= eqWKeyNow and instWKey ~= weaponCfg.lastCastKey[resolvedCat] then
                if cacheTop and not isGenericFxFolder then
                    foreignFolders[cacheTop] = true
                end
                return false, nil, nil
            end
        end
        local resolvedWKey = (preferLocalWinWeapon and localW and localW.weaponKey)
            or instWKey
            or (localW and localW.cat == resolvedCat and localW.weaponKey)
            or nil
        local slotStream = resolvedCat and fxOwner.getSlotStream(resolvedCat) or nil
        if slotStream and slotStream.off and (not resolvedWKey or slotStream.weaponKey == resolvedWKey) then
            if canCacheOff then
                ownedFolderComp[cacheTop] = "OFF"
            end
            return false, nil, resolvedCat
        end
        local comp = (localW and localW.cat == resolvedCat and localW.comp)
            or (slotStream and slotStream.comp and (not resolvedWKey or slotStream.weaponKey == resolvedWKey) and slotStream.comp)
            or (resolvedCat and getCompiledFor(resolvedCat, resolvedWKey))
            or nil
        if not comp then
            if canCacheOff and (resolvedCat ~= nil or localW ~= nil) then
                ownedFolderComp[cacheTop] = "OFF"
            end
            return false, nil, resolvedCat
        end
        if cacheTop then
            ownedFolderComp[cacheTop] = comp
            if isExplicitAlias or ownedMatchCat ~= nil then
                ownedFolderExplicit[cacheTop] = true
            end
        end
        -- Theo dõi SharkModel / SharkGroundWater (Shark Anchor Z) để bơm localWindow ngay tại điểm nổ WaterExplosion trễ
        if resolvedCat == "Sword" and (inst.Name == "SharkModel" or inst.Name == "SharkGroundWater" or inst.Name == "AnchorStartPoint") then
            local trackInst = inst
            local trackKey = resolvedWKey or "sharkanchor"
            task.spawn(function()
                local lastP = getInstanceWorldPosition(trackInst)
                local tEnd = os.clock() + 6.5
                while state.running and trackInst.Parent and os.clock() < tEnd do
                    local curP = getInstanceWorldPosition(trackInst)
                    if curP and curP.Magnitude > 2.5 then
                        lastP = curP
                    end
                    task.wait(0.08)
                end
                if state.running and lastP and lastP.Magnitude > 2.5 then
                    local tNow = os.clock()
                    local liveComp = getCompiledFor("Sword", trackKey)
                    pushSlotWindow({
                        cat = "Sword",
                        weaponKey = trackKey,
                        comp = liveComp,
                        off = (liveComp == nil),
                        pos = lastP,
                        eff = "anchor.z.waterexplosion",
                        createdAt = tNow,
                        expire = tNow + 5.8,
                        radius = 120
                    })
                end
            end)
        end
        return true, comp, resolvedCat
    end


    local coloredSubtreeRoots = setmetatable({}, { __mode = "k" })

    -- Làm nóng tức thì (0ms) khi rút vũ khí từ kho / đổi slot cầm tay:
    -- Xóa sạch cache cũ (ownedFolderComp/preSyncedInst), cập nhật activeKey + lastCastKey + biên dịch sẵn bảng màu
    function fxOwner.onToolSwappedOrEquipped(tool)
        if not (state.running and typeof(tool) == "Instance" and tool:IsA("Tool")) then
            return
        end
        local cat = classifier.getToolCategory(tool)
        if not cat then
            return
        end
        local wKey = registerWeaponDisplay(cat, tool.Name)
        if wKey and wKey ~= "" then
            weaponCfg.activeKey[cat] = wKey
            weaponCfg.lastCastKey[cat] = wKey
        end
        -- KHÔNG xóa ownedFolderComp / preSyncedInst khi đổi vũ khí giữa combo để không làm mất màu pha nổ sau của chiêu trước (vd: Anchor Z -> Skull Guitar)
        local comp = getCompiledFor(cat, wKey)
        if fxOwner.onWeaponSwitched then
            fxOwner.onWeaponSwitched(cat, wKey)
        end
        -- Đa luồng: đổi slot KHÔNG được ghi đè state.lastCast khi slot khác vẫn đang có chiêu thật hoạt động!
        if cat ~= "Race" and not fxOwner.hasActiveRealCast(cat) then
            state.lastCastCategory = cat
            state.lastCastCompiled = comp
        end
        if cat == "Fruit" then
            task.defer(syncNativeFruitVFXColors)
            task.defer(syncLocalTransformModels)
        end
    end

    -- Bơm sẵn Ống Đường Bay (0..400 studs) ngay tại frame 0 khi bấm phím Z/X/C/V/F hoặc M1
    -- giúp phát đánh ĐẦU TIÊN sau khi lấy vũ khí từ kho luôn ăn màu tức thì trước cả khi Effect.Bindable kịp về
    function fxOwner.preWarmCastWindow(catOverride, toolOverride)
        if not state.running then
            return
        end
        local eqTool, eqCat = toolOverride, catOverride
        if not eqCat then
            eqTool, eqCat = classifier.getEquippedWeaponAndCategory()
        end
        if not eqCat or eqCat == "Race" then
            return
        end
        local wKey = (eqTool and registerWeaponDisplay(eqCat, eqTool.Name)) or resolveTargetWeaponKey(eqCat, nil)
        if wKey and wKey ~= "" then
            weaponCfg.activeKey[eqCat] = wKey
            weaponCfg.lastCastKey[eqCat] = wKey
        end
        local comp = getCompiledFor(eqCat, wKey)
        local now = os.clock()
        lastOwnActionAt = now
        lastOwnActionCat = eqCat
        state.lastSkillTriggerClock = now
        fxOwner.setSlotStream(eqCat, wKey, comp, nil, nil, nil, 1.2 + getLagGrace(now), false)
        if not fxOwner.hasActiveRealCast(eqCat) then
            state.lastCastCategory = eqCat
            state.lastCastCompiled = comp
        end
        state.activeUntil = math.max(state.activeUntil, now + 5.2)
        if comp then
            local _, lRoot = getCharRoot()
            if lRoot then
                local pos = lRoot.Position
                local dir = lRoot.CFrame.LookVector
                local isGunPre = (eqCat == "Gun")
                pushSlotWindow({
                    cat = eqCat,
                    weaponKey = wKey,
                    comp = comp,
                    off = false,
                    pos = pos,
                    rayOrigin = pos,
                    rayDir = dir,
                    rayMaxDist = isGunPre and 260 or 75,
                    tubeRadius = isGunPre and 38 or 26,
                    eff = "prewarm." .. tostring(wKey or eqCat),
                    createdAt = now,
                    expire = now + 1.6 + getLagGrace(now),
                    radius = isGunPre and 65 or 52,
                    isRemoteTarget = false,
                    isPreWarm = true
                })
            end
        end
    end

    local function watchStudioOriginMove(inst, isTerrain)
        if not (state.running and inst and inst.Parent) then
            return
        end
        local now = os.clock()
        if (now - math.max(lastOwnActionAt, state.lastSkillTriggerClock, lastHoldingTrueAt)) > 2.2 then
            return
        end
        -- Trường hợp đặc biệt Util.AttachmentPair (workspace.Terrain -> Model -> AttachmentPairContainer):
        -- Part gốc luôn đứng yên tại (0,0,0), chỉ có Attachment.WorldCFrame di chuyển (SoulGuitar XSoulOrb, Dough C, Dragon2, Portal, Sound V, Leopard, Tiger...)
        local watchAtt = inst:IsA("Attachment") and inst
            or ((inst:IsA("Trail") or inst:IsA("Beam")) and inst.Attachment0)
            or inst:FindFirstAncestorOfClass("Attachment")
        if watchAtt and watchAtt.Parent and watchAtt.Parent.Name == "AttachmentPairContainer" then
            if originWatchConns[watchAtt] then
                return
            end
            local ca1, ca2
            local function stopAttWatch()
                if ca1 then pcall(function() ca1:Disconnect() end); ca1 = nil end
                if ca2 then pcall(function() ca2:Disconnect() end); ca2 = nil end
                originWatchConns[watchAtt] = nil
            end
            local function onAttMoved()
                if not (state.running and watchAtt.Parent) then
                    stopAttWatch()
                    return
                end
                local wp = watchAtt.WorldPosition
                if wp.Magnitude >= 2.5 then
                    stopAttWatch()
                    local okOwn, comp = fxOwner.checkSpawn(watchAtt, isTerrain, nil, wp)
                    if okOwn == true and comp then
                        colorSubtreeWith(watchAtt, comp, 6.5)
                    end
                end
            end
            ca1 = watchAtt:GetPropertyChangedSignal("WorldCFrame"):Connect(onAttMoved)
            ca2 = watchAtt:GetPropertyChangedSignal("CFrame"):Connect(onAttMoved)
            originWatchConns[watchAtt] = ca1
            task.delay(1.4, stopAttWatch)
            return
        end
        local watchPart = inst:IsA("BasePart") and inst
            or ((inst:IsA("Model") or inst:IsA("Folder")) and ((inst:IsA("Model") and inst.PrimaryPart) or inst:FindFirstChildWhichIsA("BasePart", true)) or nil)
            or inst:FindFirstAncestorWhichIsA("BasePart")
        if not watchPart or watchPart.Name == "AttachmentPairContainer" or originWatchConns[watchPart] then
            return
        end
        local rootCont = isTerrain and workspace.Terrain or worldOrigin
        local targetRoot = findEphemeralCacheTop(inst, rootCont) or (inst:IsA("BasePart") or inst:IsA("Model") or inst:IsA("Folder")) and inst or watchPart
        local c1, c2
        local function stopWatch()
            if c1 then
                pcall(function() c1:Disconnect() end)
                c1 = nil
            end
            if c2 then
                pcall(function() c2:Disconnect() end)
                c2 = nil
            end
            originWatchConns[watchPart] = nil
        end
        local function onMoved()
            if not (state.running and watchPart.Parent and targetRoot.Parent) then
                stopWatch()
                return
            end
            if watchPart.Position.Magnitude >= 2.5 then
                stopWatch()
                local pos = watchPart.Position
                local okOwn, comp = fxOwner.checkSpawn(targetRoot, isTerrain, nil, pos)
                if okOwn == true and comp then
                    if targetRoot ~= worldOrigin and targetRoot ~= workspace.Terrain then
                        ownedFolderComp[targetRoot] = comp
                    end
                    if coloredSubtreeRoots[targetRoot] ~= comp then
                        coloredSubtreeRoots[targetRoot] = comp
                        colorSubtreeWith(targetRoot, comp, 6.5)
                    else
                        if inst and inst.Parent and inst ~= targetRoot then
                            colorSubtreeWith(inst, comp, 6.5)
                        end
                        if watchPart and watchPart.Parent and watchPart ~= inst then
                            colorSubtreeWith(watchPart, comp, 6.5)
                        end
                    end
                end
            end
        end
        c1 = watchPart:GetPropertyChangedSignal("CFrame"):Connect(onMoved)
        c2 = watchPart:GetPropertyChangedSignal("Position"):Connect(onMoved)
        originWatchConns[watchPart] = c1
        task.delay(2.0, stopWatch)
    end

    -- Hàng đợi gắn ColorLock phân bổ theo khung hình (tối đa 28 node/Heartbeat) chống khựng FPS khi Pain C / Ghost spawn 300-500 node cùng lúc
    local deferredLockQueue = {}
    local deferredLockRunning = false
    local function enqueueDeferredLock(d, comp)
        if #deferredLockQueue >= 2400 then
            return
        end
        deferredLockQueue[#deferredLockQueue + 1] = d
        deferredLockQueue[#deferredLockQueue + 1] = comp
        if not deferredLockRunning and state.running then
            deferredLockRunning = true
            task.spawn(function()
                while state.running and #deferredLockQueue > 0 do
                    RunService.Heartbeat:Wait()
                    if not state.running then
                        break
                    end
                    local processed = 0
                    while processed < 48 and #deferredLockQueue >= 2 do
                        local len = #deferredLockQueue
                        local c = deferredLockQueue[len]
                        local obj = deferredLockQueue[len - 1]
                        deferredLockQueue[len] = nil
                        deferredLockQueue[len - 1] = nil
                        if obj and obj.Parent and coloredObjects[obj] == c then
                            if not fxOwner.attachColorLock(obj, c) then
                                sweepMgr.addSweepTarget(obj, c, CFG.SWEEP_HOLD_SECONDS)
                            end
                        end
                        processed = processed + 1
                    end
                end
                table.clear(deferredLockQueue)
                deferredLockRunning = false
            end)
        end
    end

    local function syncQuickVisualNode(obj, comp)
        if not (obj and obj.Parent and comp) then
            return
        end
        if preSyncedInst[obj] == comp and coloredObjects[obj] == comp and (colorLockConns[obj] ~= nil or (os.clock() - (preSyncedAt[obj] or 0)) <= 0.15) then
            return
        end
        if isVisualObject(obj) then
            preSyncedInst[obj] = comp
            preSyncedAt[obj] = os.clock()
            coloredObjects[obj] = comp
            pcall(applyCompiledColor, obj, comp)
            if not fxOwner.attachColorLock(obj, comp) then
                sweepMgr.addSweepTarget(obj, comp, CFG.SWEEP_HOLD_SECONDS)
            end
        end
    end

    local function syncQuickSubtreeIfNeeded(rootObj, comp)
        syncQuickVisualNode(rootObj, comp)
        if (rootObj:IsA("BasePart") or rootObj:IsA("Model") or rootObj:IsA("Folder")) and coloredSubtreeRoots[rootObj] ~= comp then
            coloredSubtreeRoots[rootObj] = comp
            if #rootObj:GetChildren() == 0 then
                return
            end
            local desc = rootObj:GetDescendants()
            local total = #desc
            local immediateLocks = 0
            for i = 1, total do
                local d = desc[i]
                if d.Name:sub(1, 9) ~= "ModSkinFx" and isVisualObject(d) then
                    -- Tô màu NGAY Ở FRAME 0 (0 nháy màu gốc)
                    if preSyncedInst[d] ~= comp then
                        preSyncedInst[d] = comp
                        preSyncedAt[d] = os.clock()
                        coloredObjects[d] = comp
                        pcall(applyCompiledColor, d, comp)
                    end
                    -- Hạt bắn 1 lần (Enabled == false) không cần ColorLock; ưu tiên khóa ngay BasePart/MeshPart/Beam/Trail (tối đa 20/frame), đẩy phần dư vào hàng đợi phân bổ theo Heartbeat
                    local dCls = d.ClassName
                    if dCls == "ParticleEmitter" and not d.Enabled and d:GetAttribute("EmitCount") ~= nil then
                        lockedComps[d] = comp
                    elseif immediateLocks < 36 and (dCls ~= "ParticleEmitter" or total <= 80) then
                        immediateLocks = immediateLocks + 1
                        if not fxOwner.attachColorLock(d, comp) then
                            sweepMgr.addSweepTarget(d, comp, CFG.SWEEP_HOLD_SECONDS)
                        end
                    else
                        enqueueDeferredLock(d, comp)
                    end
                end
            end
        end
    end

    -- Xử lý ĐƠN NODE ở frame 0 với O(1) fast-exit theo cache folder (giảm mạnh CPU + ăn màu tức thì các vụ nổ xa trong cùng Folder)
    -- Trả về: "SKIP" (bỏ qua hoàn toàn, không defer), "DONE" (đã tô màu xong, không cần defer), nil (cần handleSpawnedVfx kiểm tra tiếp)
    function fxOwner.preColorSync(inst, isTerrain)
        if not (state.running and inst and inst.Parent) or inst.Name:sub(1, 9) == "ModSkinFx" then
            return "SKIP"
        end
        local instParent = inst.Parent
        -- Reset cache khi đối tượng từ Object Pool (vd: Dough.Misc.Drip.Generic, Dough/Floor, DoughWheel) tái xuất từ Parent=nil vào InteractiveEffects hoặc _WorldOrigin
        if not isTerrain and instParent and instParent.Name == "InteractiveEffects" then
            foreignFolders[inst] = nil
            ownedFolderComp[inst] = nil
            preSyncedInst[inst] = nil
            preSyncedAt[inst] = nil
        elseif not isTerrain and instParent == worldOrigin and (ownedFolderComp[inst] ~= nil or foreignFolders[inst] ~= nil) and (os.clock() - (preSyncedAt[inst] or 0)) > 0.25 then
            foreignFolders[inst] = nil
            ownedFolderComp[inst] = nil
            preSyncedInst[inst] = nil
            preSyncedAt[inst] = nil
        elseif not isTerrain and instParent ~= worldOrigin and preSyncedInst[inst] ~= nil and coloredObjects[inst] == preSyncedInst[inst] and (os.clock() - (preSyncedAt[inst] or 0)) <= 0.15 then
            -- O(1) fast-exit: CHỈ áp dụng trong 0.15s cho node con vừa được syncQuickSubtreeIfNeeded tô đồng bộ ở chính frame này (tránh ảnh hưởng object tái sử dụng từ pool của Dough!)
            return "DONE"
        end
        if not isTerrain and (isIgnoredOriginDescendant(inst) or isOtherPlayersGhostStorage(inst)) then
            -- CHỈ đánh dấu foreignFolders nếu chính container gốc (ct) thực sự là cây gãy/vật thể map (hoặc nhận đúng node 'leaves' của TreeBreak), TUYỆT ĐỐI KHÔNG đầu độc Folder chiêu thức đã xác thực (như FoxLamp X/Z gọi Rocks:ApplyCollision tạo Rock vật lý ở nửa sau!)
            local ct = findEphemeralCacheTop(inst, worldOrigin)
            if ct then
                local isTreeLeaves = (inst.Name == "leaves" and (inst:FindFirstChild("groundstuff") ~= nil or inst:FindFirstChild("wood") ~= nil))
                local isTreeBreakFolder = BROKEN_TREE_NAMES[ct.Name]
                    or ct:GetAttribute("TreeType") ~= nil
                    or ct:GetAttribute("AlreadyDestroyedClient") ~= nil
                    or (ct:IsA("Folder") and ct.Name == "Folder" and isTreeLeaves)
                if isTreeBreakFolder then
                    foreignFolders[ct] = true
                    ownedFolderComp[ct] = nil
                    restoreForeignSubtree(ct)
                end
            end
            return "SKIP"
        end
        -- Chặn vật thể phá huỷ từ TreeBreak (cửa sổ/cây/thùng có vật liệu bất kỳ) CHỈ KHI nằm trong vùng TreeBreak vừa kích hoạt và Folder CHƯA thuộc chiêu thức nào
        if not isTerrain and inst:IsA("BasePart") and inst.CanCollide and not inst.Anchored and inst.Name ~= "Rock" then
            local ctTb = findEphemeralCacheTop(inst, worldOrigin)
            if ctTb and ctTb:IsA("Folder") and ctTb.Name == "Folder" and ownedFolderComp[ctTb] == nil then
                local pTb = getInstanceWorldPosition(inst)
                if isNearTreeBreakZone(pTb) then
                    foreignFolders[ctTb] = true
                    restoreForeignSubtree(ctTb)
                    return "SKIP"
                end
            end
        end
        if isMovementDashOrGeppo(inst) then
            return "SKIP"
        end
        local rootCont = isTerrain and workspace.Terrain or worldOrigin
        local cacheTop = findEphemeralCacheTop(inst, rootCont)
        if cacheTop then
            if foreignFolders[cacheTop] then
                if origVisualProps[inst] ~= nil or coloredObjects[inst] ~= nil then
                    restoreOriginalVisualColor(inst)
                end
                return "SKIP"
            end
            local cachedComp = ownedFolderComp[cacheTop]
            if cachedComp ~= nil then
                local fixedComp, changed = resolveExplicitFolderOverride(inst, cacheTop, cachedComp)
                if changed then
                    cachedComp = fixedComp
                    if cachedComp == "OFF" then
                        pcall(restoreForeignSubtree, cacheTop)
                        return "SKIP"
                    elseif cachedComp ~= nil then
                        pcall(syncQuickSubtreeIfNeeded, cacheTop, cachedComp)
                        return "DONE"
                    end
                end
                if cachedComp == "OFF" then
                    return "SKIP"
                else
                    -- Tầng 2 O(1): container đã xác thực -> tô thẳng đơn node hiện tại, chỉ duyệt con nếu thực sự là prefab có sẵn con
                    syncQuickVisualNode(inst, cachedComp)
                    if (inst:IsA("BasePart") or inst:IsA("Model") or inst:IsA("Folder")) and coloredSubtreeRoots[inst] ~= cachedComp and #inst:GetChildren() > 0 then
                        pcall(syncQuickSubtreeIfNeeded, inst, cachedComp)
                    end
                    return "DONE"
                end
            end
        elseif not hasAnySlotWindow() and (os.clock() - math.max(lastOwnActionAt, state.lastSkillTriggerClock, lastHoldingTrueAt)) > 5.0 then
            -- Nhàn rỗi > 5s: chỉ bỏ qua nhanh nếu hiệu ứng ở xa LocalPlayer (> 65 studs), tránh bỏ lỡ chiêu đầu tiên vừa tung sau khi đứng yên
            local pIdle = getInstanceWorldPosition(inst)
            local _, lRootIdle = getCharRoot()
            if pIdle and lRootIdle and (pIdle - lRootIdle.Position).Magnitude > 65 then
                return "SKIP"
            end
        end
        local pos = getInstanceWorldPosition(inst)
        local okOwn, comp, resolvedCat = fxOwner.checkSpawn(inst, isTerrain, nil, pos, true)
        if okOwn == nil then
            watchStudioOriginMove(inst, isTerrain)
            return nil
        end
        if not (okOwn and comp) then
            -- Các mesh của Skull Guitar (Spikes "1".."8", DoubleSwirlyBeam1 SpiralInner/SpiralOuter, BasicBeam1)
            -- được game set Parent TRƯỚC khi dịch CFrame từ vị trí gốc Studio (nên frame 0 ở rất xa LocalPlayer -> không được SKIP sớm!)
            if not isTerrain and inst:IsA("BasePart") then
                local nm = inst.Name
                local pName = inst.Parent and inst.Parent.Name or ""
                if (inst.Parent == worldOrigin and inst:IsA("MeshPart") and nm:match("^[1-8]$") ~= nil)
                    or pName == "DoubleSwirlyBeam1"
                    or pName == "BasicBeam1"
                    or nm == "SpiralInner"
                    or nm == "SpiralOuter"
                then
                    watchStudioOriginMove(inst, false)
                    return nil
                end
            end
            return "SKIP"
        end
        if resolvedCat == nil and isMovementSuppressedForSpawn(inst, select(2, getCharRoot()), false, false, false, pos) then
            return "SKIP"
        end
        if pos then
            -- Cập nhật neo di động (Moving Projectile Anchor) cho cửa sổ chiêu thật gần nhất (vd: DragonTalon X bay xa rồi mới ra trail)
            local nowUpd = os.clock()
            local updBucket = comp and comp.category and slotWindows[comp.category] or nil
            if updBucket then
                for wi = #updBucket, 1, -1 do
                    local w = updBucket[wi]
                    if w.isMovingProj and not w.isPreWarm and nowUpd <= (w.expire or 0) and w.comp == comp then
                        local refP = w.lastPos or w.pos
                        if refP and (pos - refP).Magnitude <= 95 then
                            w.lastPos = pos
                            local capExp = (w.createdAt or nowUpd) + ((w.weaponKey == "dragonstorm") and 11.0 or 7.5)
                            if (nowUpd + 1.2) > w.expire and w.expire < capExp then
                                w.expire = math.min(capExp, nowUpd + 1.2)
                            end
                            break
                        end
                    end
                end
            end
        end
        if cacheTop then
            ownedFolderComp[cacheTop] = comp
            pcall(syncQuickSubtreeIfNeeded, cacheTop, comp)
        else
            pcall(syncQuickSubtreeIfNeeded, inst, comp)
        end
        return "DONE"
    end

    -- Tô màu ĐỒNG BỘ ngay trước khi ParticleEmitter:Emit(N) chạy (khắc phục hoàn toàn SignalBehavior.Deferred của Roblox khiến các vụ nổ 1-lần như Dragonstorm Z/X, DragonTalon C bắn hạt màu gốc trước khi DescendantAdded kịp chạy)
    function fxOwner.syncBeforeEmit(pe)
        if not (state.running and pe and pe.Parent) or isBlockedEnemyOrForeignChar(pe) then
            return
        end
        if pe.Name:sub(1, 9) == "ModSkinFx" then
            return
        end
        local inOrigin = pe:IsDescendantOf(worldOrigin)
        local inTerrain = (not inOrigin) and pe:IsDescendantOf(workspace.Terrain)
        if inOrigin or inTerrain then
            if inOrigin and (isIgnoredOriginDescendant(pe) or isOtherPlayersGhostStorage(pe)) then
                return
            end
            if isMovementDashOrGeppo(pe) then
                return
            end
            local rootCont = inTerrain and workspace.Terrain or worldOrigin
            local cacheTop = findEphemeralCacheTop(pe, rootCont)
            if cacheTop then
                if foreignFolders[cacheTop] then
                    return
                end
                local cachedComp = ownedFolderComp[cacheTop]
                if cachedComp ~= nil then
                    local fixedComp, changed = resolveExplicitFolderOverride(pe, cacheTop, cachedComp)
                    if changed then
                        cachedComp = fixedComp
                        if cachedComp ~= "OFF" and cachedComp ~= nil then
                            pcall(syncQuickSubtreeIfNeeded, cacheTop, cachedComp)
                            preSyncedInst[pe] = cachedComp
                            return
                        end
                    end
                    if cachedComp == "OFF" then
                        return
                    else
                        local wantSeq = cachedComp.seqSet and cachedComp.seqSet[getInstanceRole(pe)]
                        if preSyncedInst[pe] ~= cachedComp then
                            syncQuickVisualNode(pe, cachedComp)
                            preSyncedInst[pe] = cachedComp
                        elseif wantSeq and pe.Color ~= wantSeq then
                            pcall(applyCompiledColor, pe, cachedComp)
                        end
                        return
                    end
                end
            end
            local pos = getInstanceWorldPosition(pe)
            local okOwn, comp = fxOwner.checkSpawn(pe, inTerrain, nil, pos, true)
            if okOwn == nil and (not pos or pos.Magnitude < 2.5) then
                local nowEmit = os.clock()
                local sinceOwn = nowEmit - math.max(lastOwnActionAt, state.lastSkillTriggerClock, lastHoldingTrueAt)
                if sinceOwn <= (0.45 + getLagGrace(nowEmit)) and not isNamedAfterEnemyOrForeignPlayer(pe, cacheTop) then
                    local hasRecentForeign = false
                    for fi = #foreignWindows, 1, -1 do
                        local fw = foreignWindows[fi]
                        if fw and nowEmit <= fw.expire and (nowEmit - (fw.createdAt or 0)) <= 0.45 then
                            hasRecentForeign = true
                            break
                        end
                    end
                    if not hasRecentForeign then
                        local infCat = classifier.inferCategoryFromInstance(pe)
                        if infCat == "Race" and not fxOwner.isEffectiveRaceVfx(pe, nowEmit) then
                            infCat = nil
                        end
                        local infWKey = infCat and classifier.inferWeaponKeyFromInstance(pe, infCat) or nil
                        local candComp = nil
                        local bestStream, realStreamCount = fxOwner.getBestActiveStream(nil)
                        if infCat then
                            local s = fxOwner.getSlotStream(infCat)
                            if s and s.off then
                                candComp = nil
                            else
                                candComp = (s and s.comp) or getCompiledFor(infCat, infWKey)
                            end
                        elseif realStreamCount >= 2 then
                            -- Khi đang combo 2+ slot song song và hạt Emit ở frame 0 tại (0,0,0): chọn đúng luồng thật vừa tung mới nhất (<= 1.5s) để KHÔNG bỏ quên màu frame 0 (và không khóa cacheTop sớm)
                            local newestS, newestT = nil, 0
                            for _, s in pairs(castStreams) do
                                if s and s.isReal and s.cat ~= "Race" and nowEmit <= (s.expireAt or 0) and (s.castAt or 0) > newestT then
                                    newestS, newestT = s, (s.castAt or 0)
                                end
                            end
                            if newestS and (nowEmit - newestT) <= 1.5 then
                                candComp = (not newestS.off) and newestS.comp or nil
                            end
                        elseif bestStream then
                            -- Nếu luồng thật duy nhất đang tắt màu (bestStream.off) -> giữ nil, tuyệt đối không rơi xuống slot khác!
                            candComp = (not bestStream.off) and bestStream.comp or nil
                        else
                            local eqT, eqC = classifier.getEquippedWeaponAndCategory()
                            if eqC and (nowEmit - (slotActionAt[eqC] or 0)) <= 1.8 then
                                candComp = getCompiledFor(eqC, eqT and normalizeWeaponKey(eqT.Name) or nil)
                            end
                        end
                        if candComp then
                            okOwn = true
                            comp = candComp
                            -- Khi có 2+ luồng chiêu thật chạy song song và VFX chưa định danh + đang ở (0,0,0), chỉ tô hạt tức thì, KHÔNG khóa cứng ownedFolderComp sớm để tránh ám chéo
                            if cacheTop and not infCat and realStreamCount >= 2 then
                                cacheTop = nil
                            end
                        end
                    end
                end
            end
            if okOwn == true and comp then
                if cacheTop and not ownedFolderComp[cacheTop] then
                    ownedFolderComp[cacheTop] = comp
                end
                if preSyncedInst[pe] ~= comp then
                    syncQuickVisualNode(pe, comp)
                    preSyncedInst[pe] = comp
                end
            end
            return
        end
        local lChar = LocalPlayer.Character
        if lChar and pe:IsDescendantOf(lChar) then
            fxOwner.preColorCharSync(lChar, pe)
        end
    end

    -- Cài hook __namecall siêu nhẹ chỉ bắt đúng method "Emit" trên ParticleEmitter (lấy từ getgenv() ưu tiên trước getfenv() để hoạt động trên mọi executor, không cộng dồn khi chạy lại)
    ;(function()
        local env = getfenv()
        local _getgenv = rawget(env, "getgenv")
        local genv = (type(_getgenv) == "function") and _getgenv() or nil
        local function pickExecFn(name)
            local f = genv and rawget(genv, name) or nil
            if type(f) == "function" then
                return f
            end
            f = rawget(env, name)
            return type(f) == "function" and f or nil
        end
        local _hookmm = pickExecFn("hookmetamethod")
        local _getncm = pickExecFn("getnamecallmethod")
        local _newcc = pickExecFn("newcclosure")
        local _chkcaller = pickExecFn("checkcaller")
        local _TweenSvc = game:GetService("TweenService")
        local TWEEN_COLOR_KEYS = {
            Color = true,
            Color3 = true,
            VertexColor = true,
            TintColor = true,
            SecondaryColor = true
        }
        fxOwner.filterTweenGoal = function(target, goalProps)
            if not (state.running and typeof(target) == "Instance" and type(goalProps) == "table") then
                return goalProps
            end
            if not (lockedComps[target] or coloredObjects[target]) then
                return goalProps
            end
            local hasColorKey = false
            for k in pairs(goalProps) do
                if TWEEN_COLOR_KEYS[k] then
                    hasColorKey = true
                    break
                end
            end
            if not hasColorKey then
                return goalProps
            end
            local clean = {}
            for k, v in pairs(goalProps) do
                if not TWEEN_COLOR_KEYS[k] then
                    clean[k] = v
                end
            end
            return clean
        end
        _G.__ModSkinSyncBeforeEmit = fxOwner.syncBeforeEmit
        _G.__ModSkinFilterTween = fxOwner.filterTweenGoal
        if _hookmm and _getncm and _G.__ModSkinNamecallVer ~= 2 then
            local oldNc
            local wrapFn = function(self, ...)
                local method = _getncm()
                if method == "Emit" then
                    if (not _chkcaller or not _chkcaller()) and typeof(self) == "Instance" and self.ClassName == "ParticleEmitter" then
                        local cb = _G.__ModSkinSyncBeforeEmit
                        if cb then
                            pcall(cb, self)
                        end
                    end
                elseif method == "Create" and self == _TweenSvc then
                    if not _chkcaller or not _chkcaller() then
                        local target, tInfo, goalProps = ...
                        local ft = _G.__ModSkinFilterTween
                        if ft and typeof(target) == "Instance" and type(goalProps) == "table" then
                            local okF, filtered = pcall(ft, target, goalProps)
                            if okF and filtered ~= goalProps then
                                return oldNc(self, target, tInfo, filtered)
                            end
                        end
                    end
                end
                return oldNc(self, ...)
            end
            local okHook = pcall(function()
                oldNc = _hookmm(game, "__namecall", _newcc and _newcc(wrapFn) or wrapFn)
            end)
            if okHook then
                _G.__ModSkinNamecallVer = 2
                _G.__ModSkinEmitHookInstalled = true
            end
        end
    end)()

    function fxOwner.preColorCharSync(char, inst)
        if not (state.running and char and inst and inst.Parent) or inst.Name:sub(1, 9) == "ModSkinFx" then
            return
        end
        local isRaceNode = fxOwner.isEffectiveRaceVfx(inst)
        if not isRaceNode and (inst:IsA("Accessory") or inst:FindFirstAncestorOfClass("Accessory")) then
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
            local eqTool, eqCatFallback = classifier.getEquippedWeaponAndCategory()
            local eqCat = (type(wName) == "string" and classifier.matchExplicitWeaponKey(classifier.normalizeEffectKey(wName))) or eqCatFallback
            local eqKey = (type(wName) == "string" and wName ~= "" and normalizeWeaponKey(wName)) or (eqTool and normalizeWeaponKey(eqTool.Name)) or nil
            comp = eqCat and getCompiledFor(eqCat, eqKey) or nil
        elseif isRaceNode then
            -- Lớp 1 & 2 trên nhân vật LocalPlayer: chặn debuff Tộc khác (Ghoul Curse, Draco DeBuff...) hoặc V4 khi mình chưa bật V4, khóa cứng không mượn màu vũ khí
            local myRaceKey = getLocalPlayerRaceKey()
            local rKey = classifier.inferWeaponKeyFromInstance(inst, "Race")
            if rKey and myRaceKey and rKey ~= myRaceKey then
                return
            end
            if classifier.isRaceV4ExclusiveInstance(inst) and not isLocalRaceV4Active() and (os.clock() - lastRaceCastAt) > 8.5 then
                return
            end
            comp = getCompiledFor("Race", rKey or myRaceKey)
            if not comp then
                return
            end
        elseif state.transformColorEnabled and isTransformRigNode(inst, LocalPlayer.Character) then
            -- Model biến hình của LocalPlayer (Phoenix FullBody, Dragon, Kitsune, Buddha, Yeti, Gas, Venom...): nhuộm trực tiếp không nhựa, không bị chặn bởi ownRecent
            local fKey = nil
            local lCh = LocalPlayer.Character
            for _, cont in ipairs({ lCh, LocalPlayer:FindFirstChild("Backpack") }) do
                if cont then
                    for _, item in ipairs(cont:GetChildren()) do
                        if item:IsA("Tool") and classifier.getToolCategory(item) == "Fruit" then
                            fKey = registerWeaponDisplay("Fruit", item.Name)
                            break
                        end
                    end
                end
                if fKey then break end
            end
            local fComp = getCompiledFor("Fruit", fKey or resolveTargetWeaponKey("Fruit", nil))
            if fComp then
                local rigMdl = inst:FindFirstAncestorOfClass("Model")
                if rigMdl == LocalPlayer.Character then rigMdl = nil end
                applyTransformNode(inst, fComp, rigMdl)
            end
            return
        else
            local now = os.clock()
            local latestOwnCharAt = math.max(lastOwnActionAt, state.lastSkillTriggerClock, lastHoldingTrueAt)
            local ownRecent = (now - latestOwnCharAt) <= 1.25
            local justDamaged = (now - state.lastDamagedAt) <= 0.35
            local ownedMatch = classifier.matchesOwnedToolName(inst)
            local charPos = getInstanceWorldPosition(inst)
            local lowCharN = inst.Name:lower()
            local looksLikeVictimFx = lowCharN:find("hit", 1, true) ~= nil or lowCharN:find("victim", 1, true) ~= nil
                or lowCharN:find("stun", 1, true) ~= nil or lowCharN:find("damage", 1, true) ~= nil
                or lowCharN:find("ignite", 1, true) ~= nil or lowCharN:find("freeze", 1, true) ~= nil
            local fwChar = findBestForeignWindow(charPos, nil)
            local foreignNewerThanOwn = fwChar ~= nil and (fwChar.createdAt or 0) > latestOwnCharAt + 0.10
            -- Chỉ chặn khi không vừa tung chiêu, hoặc dính đòn địch mới hơn / đúng hạt trúng đòn (hit/victim/stun)
            if not ownedMatch and (not ownRecent or foreignNewerThanOwn or (justDamaged and (looksLikeVictimFx or fwChar ~= nil and (fwChar.createdAt or 0) >= latestOwnCharAt - 0.10))) then
                return
            end
            local infCat = classifier.inferCategoryFromInstance(inst)
            if infCat == "Race" and not isRaceNode then
                infCat = nil
            end
            local raceJustCast = (now - lastRaceCastAt) <= 1.8 and lastRaceCastAt >= lastOwnActionAt
            local isV4BodyFx = isLocalRaceV4Active() and ownedMatch == nil and infCat == nil
                and (inst:IsA("ParticleEmitter") or inst:IsA("Beam") or inst:IsA("Trail") or inst:IsA("Light") or inst:IsA("Highlight"))
                and not (now - state.lastSkillTriggerClock <= 0.85 or fxOwner.isAnyLocalToolHolding() or fxOwner.hasActiveRealCast("Race"))
                and not ((now - lastOwnActionAt) <= 2.0 and lastOwnActionCat ~= nil and lastOwnActionCat ~= "Race")
            local isGenericRaceChild = (raceJustCast or isV4BodyFx) and ownedMatch == nil and infCat == nil
            if infCat == "Race" or isGenericRaceChild then
                comp = getCompiledFor("Race", classifier.inferWeaponKeyFromInstance(inst, "Race") or getLocalPlayerRaceKey())
                if not comp then
                    return
                end
            else
                local eqTool, eqCat = classifier.getEquippedWeaponAndCategory()
                local wCat = fxOwner.getLocalWindowCat(getInstanceWorldPosition(inst), infCat or ownedMatch)
                if wCat == "OFF" and ownedMatch == nil and infCat == nil then
                    return
                end
                local cat = ownedMatch or infCat or (wCat and wCat ~= "OFF" and wCat) or (ownRecent and eqCat or nil)
                if (ownedMatch ~= nil or infCat ~= nil or wCat ~= "OFF") and cat then
                    local wKey = classifier.inferWeaponKeyFromInstance(inst, cat)
                        or (eqTool and eqCat == cat and normalizeWeaponKey(eqTool.Name))
                        or nil
                    comp = getCompiledFor(cat, wKey)
                end
            end
        end
        if not comp then
            return
        end
        snapshotOrigVfxProps(inst)
        pcall(syncQuickVisualNode, inst, comp)
    end

    emberConn = trackConn(workspace.ChildAdded:Connect(function(ch)
        if not state.running or not (ch:IsA("Model") or ch:IsA("BasePart")) then
            return
        end
        local name = ch.Name
        if not (name:find("Ember", 1, true) or ch:GetAttribute("IsPlayerEmber")) then
            return
        end
        task.defer(function()
            if not (state.running and ch.Parent) then
                return
            end
            local pos = getInstanceWorldPosition(ch)
            local dLocal, dOtherMin = getDistancesForPos(pos)
            local localW = findBestLocalWindow(pos, nil, dLocal, dOtherMin)
            if not localW and fxOwner.isForeignNearPos(pos) then
                return
            end
            local cat = (localW and localW.cat) or ((os.clock() - lastOwnActionAt <= 2.5) and lastOwnActionCat or nil)
            local wKey = (localW and localW.weaponKey) or nil
            local comp = cat and getCompiledFor(cat, wKey) or nil
            if comp then
                colorSubtreeWith(ch, comp, 6.0)
            end
        end)
    end))

    function fxOwner.clearCategoryState(cat)
        if not cat then
            return
        end
        table.clear(ownedFolderComp)
        table.clear(recentOwnEffClock)
        table.clear(recentOwnWeaponClock)
        if state.lastCastCategory == cat then
            state.lastCastCompiled = nil
        end
        for i = #lockedInstList, 1, -1 do
            local inst = lockedInstList[i]
            local lc = inst and lockedComps[inst]
            if lc and lc.category == cat then
                fxOwner.detachColorLock(inst)
                restoreOrigVfxProps(inst)
                preSyncedInst[inst] = nil
            end
        end
        for folder, c in pairs(ownedFolderComp) do
            if type(c) == "table" and c.category == cat then
                ownedFolderComp[folder] = "OFF"
            end
        end
        if cat and slotWindows[cat] then
            table.clear(slotWindows[cat])
            castStreams[cat] = nil
            slotActionAt[cat] = 0
        end
        for part, pCat in pairs(pooledPartOwnerCat) do
            if pCat == cat then
                pooledPartOwnerCat[part] = nil
                restoreOrigVfxProps(part)
                if part and part.Parent then
                    for _, d in ipairs(part:GetDescendants()) do
                        restoreOrigVfxProps(d)
                    end
                end
            end
        end
    end

    function fxOwner.cleanup()
        fxOwner.clearAllLocks()
        for ci = 1, #SLOT_CATS do
            table.clear(slotWindows[SLOT_CATS[ci]])
        end
        table.clear(castStreams)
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
end)()

-- ============================================================================
-- KÍCH HOẠT KHI ĐÁNH / RA CHIÊU (PC + MOBILE UI SKILLS)
-- ============================================================================
local recoloredToolComp = setmetatable({}, { __mode = "k" })
local recoloredToolAt = setmetatable({}, { __mode = "k" })

local function recolorToolVfx(tool, comp)
    if not comp then
        return
    end
    local nowT = os.clock()
    if tool and recoloredToolComp[tool] == comp and (nowT - (recoloredToolAt[tool] or 0)) < 2.0 then
        return
    end
    if tool then
        recoloredToolComp[tool] = comp
        recoloredToolAt[tool] = nowT
    end
    local function sweepObjVfx(rootObj)
        if not rootObj then
            return
        end
        local desc = rootObj:GetDescendants()
        for i = 1, #desc do
            local d = desc[i]
            if d:IsA("Trail") or d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Light") or d:IsA("Fire") then
                snapshotOrigVfxProps(d)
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

local function restoreCategoryToDefault(cat, weaponKey)
    if not cat then
        return
    end
    local targetKey = (type(weaponKey) == "string" and weaponKey ~= "") and normalizeWeaponKey(weaponKey) or nil
    if fxOwner.clearCategoryState then
        fxOwner.clearCategoryState(cat)
    end
    local function restoreSubtree(rootObj)
        if not rootObj then
            return
        end
        if fxOwner.detachColorLock then
            fxOwner.detachColorLock(rootObj)
        end
        restoreOrigVfxProps(rootObj)
        for _, d in ipairs(rootObj:GetDescendants()) do
            if fxOwner.detachColorLock then
                fxOwner.detachColorLock(d)
            end
            restoreOrigVfxProps(d)
        end
    end
    if cat == "Race" then
        local char = LocalPlayer.Character
        if char then
            for _, d in ipairs(char:GetDescendants()) do
                if classifier.isRaceVfxInstance(d) then
                    restoreSubtree(d)
                end
            end
        end
        return
    end
    local eqTool, eqCat = classifier.getEquippedWeaponAndCategory()
    if eqTool and eqCat == cat and (not targetKey or normalizeWeaponKey(eqTool.Name) == targetKey) then
        restoreSubtree(eqTool)
        local char = LocalPlayer.Character
        local eqModel = char and char:FindFirstChild("EquippedWeapon")
        if eqModel then
            restoreSubtree(eqModel)
        end
    end
    local bp = LocalPlayer:FindFirstChildOfClass("Backpack")
    if bp then
        for _, t in ipairs(bp:GetChildren()) do
            if t:IsA("Tool") and classifier.getToolCategory(t) == cat and (not targetKey or normalizeWeaponKey(t.Name) == targetKey) then
                restoreSubtree(t)
            end
        end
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

do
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
    local kids = obj:GetChildren()
    if #kids > 0 then
        local desc = obj:GetDescendants()
        for i = 1, #desc do
            coloredObjects[desc[i]] = nil
        end
    end
end

scanPooledPartsNearPlayer = function(cat, comp)
    if not (comp and state.running) then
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
            local isBoltPoolPart = (part.Name == "BoltPart")
            if math.abs(pos.Y) >= 5e4 or math.abs(pos.X) >= 5e4 or math.abs(pos.Z) >= 5e4 then
                if pooledPartOwnerCat[part] ~= nil or coloredObjects[part] ~= nil or origVisualProps[part] ~= nil then
                    if fxOwner.detachColorLock then
                        fxOwner.detachColorLock(part)
                    end
                    restoreForeignSubtree(part)
                    local glowOld = part:FindFirstChild("ModSkinFxGlow")
                    if glowOld then pcall(glowOld.Destroy, glowOld) end
                    clearColorSubtreeCache(part)
                    pooledPartOwnerCat[part] = nil
                end
            else
                local dRoot = (pos - rootPos).Magnitude
                local isForeignPoolHit = (fxOwner.isForeignNearPos and fxOwner.isForeignNearPos(pos))
                    or (fxOwner.hasForeignWindowNear and fxOwner.hasForeignWindowNear(pos))
                if isForeignPoolHit then
                    if pooledPartOwnerCat[part] ~= nil or coloredObjects[part] ~= nil then
                        if fxOwner.detachColorLock then
                            fxOwner.detachColorLock(part)
                        end
                        restoreForeignSubtree(part)
                        clearColorSubtreeCache(part)
                        pooledPartOwnerCat[part] = nil
                    end
                elseif dRoot <= (isBoltPoolPart and 40 or 65) or (dRoot <= 420 and fxOwner.hasRecentBindableForInst and fxOwner.hasRecentBindableForInst(part, pos)) then
                if not isMovementDashOrGeppo(part)
                    and (os.clock() - state.lastDamagedAt) > 0.35
                then
                    local isEffRacePart = fxOwner.isEffectiveRaceVfx(part)
                    local infPartCat = isEffRacePart and "Race" or classifier.inferCategoryFromInstance(part)
                    if infPartCat == "Race" and not isEffRacePart then
                        infPartCat = nil
                    end
                    local partCat = infPartCat
                    local partComp = nil
                    local skipOff = false
                    if not partCat and fxOwner.getLocalWindowComp then
                        local wComp, wCat = fxOwner.getLocalWindowComp(pos, nil)
                        if wComp == "OFF" then
                            skipOff = true
                        elseif wCat then
                            partCat = wCat
                            partComp = wComp
                        end
                    end
                    if not skipOff and not partCat and not isBoltPoolPart and fxOwner.getBestActiveStream then
                        local bStream = fxOwner.getBestActiveStream(pos)
                        if bStream then
                            if bStream.off then
                                skipOff = true
                            else
                                partCat = bStream.cat
                                partComp = bStream.comp
                            end
                        end
                    end
                    if not skipOff and partCat then
                        local partKey = classifier.inferWeaponKeyFromInstance(part, partCat)
                        partComp = partComp or getCompiledFor(partCat, partKey)
                    else
                        skipOff = true
                    end
                    local ownerCat = pooledPartOwnerCat[part]
                    if not skipOff and partComp and (ownerCat == nil or ownerCat == partCat) then
                        if coloredObjects[part] ~= partComp or (isBoltPoolPart and not fxOwner.attachColorLock(part, partComp)) then
                            clearColorSubtreeCache(part)
                            pooledPartOwnerCat[part] = partCat
                            colorSubtreeWith(part, partComp, 6.5)
                            if not isBoltPoolPart then
                                enhanceSkillSpawnPart(part, partComp)
                            end
                        elseif isBoltPoolPart then
                            pcall(applyCompiledColor, part, partComp)
                        end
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
        state.lastSkillTriggerClock = now
        lastCategoryTriggerClock[cat] = now
    end
    local castKey = (tool and registerWeaponDisplay(cat, tool.Name)) or resolveTargetWeaponKey(cat, nil)
    if castKey and castKey ~= "" then
        weaponCfg.lastCastKey[cat] = castKey
    end
    local comp = getCompiledFor(cat, castKey)
    if isRealTrigger and fxOwner.warmStartTrigger then
        fxOwner.warmStartTrigger(cat, castKey, comp)
    end

    if (now - state.lastCastClock) >= CFG.CAST_COOLDOWN_SECONDS or state.lastCastCategory ~= cat or isRealTrigger then
        state.lastCastClock = now
        if not (fxOwner.hasActiveRealCast and fxOwner.hasActiveRealCast(cat)) then
            state.lastCastCategory = cat
            state.lastCastCompiled = comp
        end
        if comp and tool then
            recolorToolVfx(tool, comp)
        end
    end
    state.activeUntil = comp and (now + CFG.ACTIVE_WINDOW_SECONDS) or 0

    if comp then
        state.pooledWatchUntil = math.max(state.pooledWatchUntil, now + 2.6)
        sweepMgr.ensureSweepLoop()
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

local function resolveActiveCompiledForSpawn(inst, knownPos)
    local now = os.clock()
    if inst and fxOwner.isEffectiveRaceVfx(inst, now) then
        return getCompiledFor("Race", classifier.inferWeaponKeyFromInstance(inst, "Race"))
    end
    if inst and not isOtherPlayersGhostStorage(inst) and inst:FindFirstAncestor("GhostProxyStorage_" .. LocalPlayer.Name) then
        return getCompiledFor("Fruit", "ghost")
    end
    if isPortalGlobalFx(inst) then
        if not fxOwner.canColorPortalArena() then
            return nil
        end
        return getCompiledFor("Fruit", "portal")
    end
    local inferredCat = classifier.inferCategoryFromInstance(inst)
    if inferredCat == "Race" and not fxOwner.isEffectiveRaceVfx(inst, now) then
        inferredCat = nil
    end
    if inferredCat then
        return getCompiledFor(inferredCat, classifier.inferWeaponKeyFromInstance(inst, inferredCat))
    end
    local eqTool, currentCat = classifier.getEquippedWeaponAndCategory()
    local pos = knownPos or getInstanceWorldPosition(inst)
    local winComp, winCat = fxOwner.getLocalWindowComp and fxOwner.getLocalWindowComp(pos, nil) or nil, nil
    if winComp == "OFF" then
        return nil
    elseif winComp ~= nil then
        return winComp
    elseif winCat then
        return getCompiledFor(winCat, nil)
    end
    local bestRealS = fxOwner.getBestActiveStream and fxOwner.getBestActiveStream(pos) or nil
    if bestRealS then
        if bestRealS.off then
            return nil
        end
        if bestRealS.comp then
            return bestRealS.comp
        end
    end
    if currentCat and (now - (lastCategoryTriggerClock[currentCat] or 0)) <= 4.5 then
        return getCompiledFor(currentCat, eqTool and normalizeWeaponKey(eqTool.Name) or nil)
    end
    return nil
end

local function bindToolActivated(tool)
    if fxOwner.watchToolHolding then
        fxOwner.watchToolHolding(tool)
    end
    if connRefs.hookedTool == tool then
        return
    end
    if connRefs.toolActivated then
        connRefs.toolActivated:Disconnect()
        connRefs.toolActivated = nil
    end
    connRefs.hookedTool = tool
    local cat = classifier.getToolCategory(tool)
    if not cat then
        return
    end
    -- Đồng bộ ngay category khi đổi vũ khí (Kiếm -> Trái, v.v.) để không dính màu vũ khí cũ
    local wKey = registerWeaponDisplay(cat, tool.Name)
    if wKey ~= "" then
        weaponCfg.lastCastKey[cat] = wKey
    end
    if wKey ~= "" then
        weaponCfg.activeKey[cat] = wKey
    end
    local newComp = getCompiledFor(cat, wKey)
    if fxOwner.onWeaponSwitched then
        fxOwner.onWeaponSwitched(cat, wKey)
    end
    -- Chỉ cập nhật lastCast khi KHÔNG có chiêu thật của slot khác đang bay (tránh đổi Súng xanh -> Melee hồng làm ám màu hậu chiêu Súng)
    local otherRealCastAlive = fxOwner.hasActiveRealCast and fxOwner.hasActiveRealCast(cat) or false
    if not otherRealCastAlive and (state.lastCastCategory ~= cat or state.lastCastCompiled ~= newComp) then
        state.lastCastCategory = cat
        state.lastCastCompiled = newComp
    end
    connRefs.toolActivated = tool.Activated:Connect(function()
        if state.running then
            activateCastForCategory(cat, tool, true)
        end
    end)
end

local uiHooks = {
    eyedropHandler = nil,
    onUiToggleHidden = nil
}

trackConn(RunService.Heartbeat:Connect(function(dt)
    if not state.running then
        return
    end
    if dt and dt > 0.075 then
        local bonus = math.min(2.5, dt * 2.2)
        if bonus > state.lagGraceSec or os.clock() > state.lagGraceUntil then
            state.lagGraceSec = bonus
        end
        state.lagGraceUntil = os.clock() + 3.5
    elseif state.lagGraceSec > 0 and os.clock() > state.lagGraceUntil then
        state.lagGraceSec = 0
    end
end))

trackConn(UserInputService.JumpRequest:Connect(function()
    if not state.running then
        return
    end
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum and hum.FloorMaterial == Enum.Material.Air then
        state.lastMovementClock = os.clock()
    end
end))

trackConn(UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if not state.running then
        return
    end
    if input.KeyCode == Enum.KeyCode.Delete and not UserInputService:GetFocusedTextBox() then
        state.uiHidden = not state.uiHidden
        if uiHooks.onUiToggleHidden then
            uiHooks.onUiToggleHidden(state.uiHidden)
        end
        return
    end
    if uiHooks.eyedropHandler and not gameProcessed and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
        if uiHooks.eyedropHandler(input.Position) then
            return
        end
    end
    if input.KeyCode == Enum.KeyCode.Q or input.KeyCode == Enum.KeyCode.ButtonB then
        state.lastMovementClock = os.clock()
        return
    elseif input.KeyCode == Enum.KeyCode.Space or input.KeyCode == Enum.KeyCode.ButtonA then
        local char = LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum and hum.FloorMaterial == Enum.Material.Air then
            state.lastMovementClock = os.clock()
        end
    elseif not gameProcessed and (
        input.KeyCode == Enum.KeyCode.Z
        or input.KeyCode == Enum.KeyCode.X
        or input.KeyCode == Enum.KeyCode.C
        or input.KeyCode == Enum.KeyCode.V
        or input.KeyCode == Enum.KeyCode.F
        or input.UserInputType == Enum.UserInputType.MouseButton1
    ) then
        local preTool, preCat = classifier.getEquippedWeaponAndCategory()
        if preCat and SKILL_KEYS[input.KeyCode] then
            uiHooks.skillKeyStream = uiHooks.skillKeyStream or {}
            uiHooks.skillKeyStream[input.KeyCode] = { tool = preTool, cat = preCat, downAt = os.clock() }
        end
        if fxOwner.preWarmCastWindow then
            fxOwner.preWarmCastWindow(preCat, preTool)
        end
    end
    if (input.KeyCode == Enum.KeyCode.T or input.KeyCode == Enum.KeyCode.Y) and not gameProcessed and not UserInputService:GetFocusedTextBox() then
        activateCastForCategory("Race", nil, true)
        return
    end
    local tool, cat = classifier.getEquippedWeaponAndCategory()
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
    if not state.running then
        return
    end
    if input.KeyCode == Enum.KeyCode.T or input.KeyCode == Enum.KeyCode.Y then
        activateCastForCategory("Race", nil, true)
        return
    end
    if SKILL_KEYS[input.KeyCode] then
        -- Gắn luồng thả phím đúng với vũ khí lúc BẮT ĐẦU giữ phím (vd giữ Z Dragonstorm rồi đổi sang Dragon Talon mới thả Z -> vẫn là luồng Gun!)
        local downInfo = uiHooks.skillKeyStream and uiHooks.skillKeyStream[input.KeyCode] or nil
        if uiHooks.skillKeyStream then
            uiHooks.skillKeyStream[input.KeyCode] = nil
        end
        local tool, cat = nil, nil
        if downInfo and (os.clock() - (downInfo.downAt or 0)) <= 12.0 then
            tool, cat = downInfo.tool, downInfo.cat
        else
            tool, cat = classifier.getEquippedWeaponAndCategory()
        end
        if cat then
            if fxOwner.preWarmCastWindow then
                fxOwner.preWarmCastWindow(cat, tool)
            end
            activateCastForCategory(cat, tool, true)
        end
    end
end))

-- Mobile UI: chỉ lắng nghe trong Main & TouchGui thay vì toàn bộ PlayerGui
task.spawn(function()
    local pg = LocalPlayer:WaitForChild("PlayerGui", 15)
    if not (pg and state.running) then
        return
    end
    iconSystem.queueSync()

    local hookedMobileBtns = setmetatable({}, { __mode = "k" })
    local function hookMobileMoveBtn(obj)
        if not (state.running and obj:IsA("GuiButton")) or hookedMobileBtns[obj] then
            return
        end
        if obj.Name == "BoundActionDodge" then
            hookedMobileBtns[obj] = true
            trackConn(obj.MouseButton1Down:Connect(function()
                state.lastMovementClock = os.clock()
            end))
        elseif obj.Name == "JumpButton" then
            hookedMobileBtns[obj] = true
            trackConn(obj.MouseButton1Down:Connect(function()
                local char = LocalPlayer.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                if hum and hum.FloorMaterial == Enum.Material.Air then
                    state.lastMovementClock = os.clock()
                end
            end))
        elseif obj.Name == "RaceV4Button" then
            hookedMobileBtns[obj] = true
            trackConn(obj.MouseButton1Down:Connect(function()
                activateCastForCategory("Race", nil, true)
            end))
        end
    end

    local function watchMobileRoot(rootGui)
        if not rootGui then
            return
        end
        for _, d in ipairs(rootGui:GetDescendants()) do
            hookMobileMoveBtn(d)
        end
        trackConn(rootGui.DescendantAdded:Connect(hookMobileMoveBtn))
    end

    trackConn(pg.ChildAdded:Connect(function(ch)
        if not state.running then
            return
        end
        if ch.Name == "Backpack" or ch.Name == "Main" then
            iconSystem.queueSync()
        end
        if ch.Name == "TouchGui" or ch.Name == "Main" or ch.Name == "MobileContextButtons" or ch.Name == "UniversalContextButtons" then
            watchMobileRoot(ch)
        end
    end))

    watchMobileRoot(pg:FindFirstChild("TouchGui"))
    watchMobileRoot(pg:FindFirstChild("MobileContextButtons"))
    watchMobileRoot(pg:FindFirstChild("UniversalContextButtons"))

    local main = pg:WaitForChild("Main", 15)
    if not (main and state.running) then
        return
    end
    watchMobileRoot(main)

    local skillsGui = main:WaitForChild("Skills", 15)
    if not (skillsGui and state.running) then
        return
    end
    local function hookSkillButton(obj)
        if obj:IsA("GuiButton") then
            local function onSkillPress()
                if not state.running then
                    return
                end
                if fxOwner.preWarmCastWindow then
                    fxOwner.preWarmCastWindow()
                end
                local tool, cat = classifier.getEquippedWeaponAndCategory()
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
end)

-- ============================================================================
-- LẮNG NGHE VFX SINH RA (ĐƠN NODE O(1) TRÊN DESCENDANTADDED)
-- ============================================================================
local function syncPortalArenaIfPresent(compOverride)
    if not state.running then
        return
    end
    local comp = compOverride or getCompiledFor("Fruit", "portal")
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

local function applySpawnedInstance(inst, isOwnGhost, customHold, forcedComp, isTerrain, knownPos, resolvedCat)
    local _, root = getCharRoot()
    if isMovementSuppressedForSpawn(inst, root, isOwnGhost, false, resolvedCat ~= nil, knownPos) then
        return
    end

    local comp = forcedComp
    if not comp then
        local okOwn, ownedComp = fxOwner.checkSpawn(inst, isTerrain == true, resolvedCat, knownPos)
        if not okOwn or not ownedComp then
            return
        end
        comp = ownedComp
    end

    if pooledParts[inst] and comp.category then
        pooledPartOwnerCat[inst] = comp.category
    end

    local hold = customHold or (isOwnGhost and 8 or 6.5)
    colorSingleWith(inst, comp, hold)

    if inst:IsA("BasePart") and not isOwnGhost and inst.Name ~= "StagePart" and inst.Name ~= "InvisWall" then
        enhanceSkillSpawnPart(inst, comp)
    end
end

local function handleSpawnedVfx(inst, isTerrain)
    if not state.running or inst.Name:sub(1, 9) == "ModSkinFx" then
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
        local fruitComp = getCompiledFor("Fruit", "portal")
        if fruitComp then
            applySpawnedInstance(inst, false, 14, fruitComp, isTerrain, nil, "Fruit")
            if inst.Name == "VArenaDimension" or inst.Name == "XWorldParticles" then
                task.delay(0.8, function()
                    if state.running and inst.Parent and fxOwner.canColorPortalArena() then
                        local c = getCompiledFor("Fruit", "portal")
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
    local pos = getInstanceWorldPosition(inst)
    local okOwn, ownComp, resolvedCat = fxOwner.checkSpawn(inst, isTerrain, nil, pos, true)
    if okOwn == true and ownComp then
        applySpawnedInstance(inst, isOwnGhost, isOwnGhost and 8 or 6.5, ownComp, isTerrain, pos, resolvedCat)
        return
    elseif okOwn == false then
        return
    end

    if not pooledParts[inst] then
        local pq = state.pendingVfxQueue
        if not pq then
            pq = { list = {}, map = {}, running = false }
            state.pendingVfxQueue = pq
        end
        if not pq.map[inst] and #pq.list < 1500 then
            local entry = { inst = inst, isTerrain = isTerrain, isOwnGhost = isOwnGhost, tries = 0 }
            pq.map[inst] = true
            pq.list[#pq.list + 1] = entry
            if not pq.running then
                pq.running = true
                task.spawn(function()
                    local cursor = 1
                    while state.running and #pq.list > 0 do
                        RunService.Heartbeat:Wait()
                        if not state.running then
                            break
                        end
                        local processed = 0
                        if cursor > #pq.list then
                            cursor = 1
                        end
                        while processed < 280 and #pq.list > 0 do
                            if cursor > #pq.list then
                                cursor = 1
                            end
                            local item = pq.list[cursor]
                            local obj = item.inst
                            item.tries = item.tries + 1
                            processed = processed + 1
                            local done = false
                            if not (obj and obj.Parent) or isMovementDashOrGeppo(obj) then
                                done = true
                            else
                                local pNow = getInstanceWorldPosition(obj)
                                local lagPending = getLagGrace() > 0
                                local graceTries = lagPending and 12 or 5
                                local maxTries = lagPending and 22 or 10
                                local okP, compP, catP = fxOwner.checkSpawn(obj, item.isTerrain, nil, pNow, item.tries <= graceTries)
                                if okP == true and compP then
                                    if obj:IsA("Model") or obj:IsA("Folder") or obj:IsA("BasePart") then
                                        colorSubtreeWith(obj, compP, 6.5)
                                        if obj:IsA("BasePart") and not item.isOwnGhost and obj.Name ~= "StagePart" and obj.Name ~= "InvisWall" then
                                            enhanceSkillSpawnPart(obj, compP)
                                        end
                                    else
                                        applySpawnedInstance(obj, item.isOwnGhost, 6.5, compP, item.isTerrain, pNow, catP)
                                    end
                                    done = true
                                elseif okP == false or item.tries >= maxTries then
                                    done = true
                                end
                            end
                            if done then
                                pq.map[obj] = nil
                                local last = #pq.list
                                if cursor ~= last then
                                    pq.list[cursor] = pq.list[last]
                                end
                                pq.list[last] = nil
                            else
                                cursor = cursor + 1
                            end
                        end
                    end
                    pq.running = false
                end)
            end
        end
    end
end

local CONTAINER_VFX_CLASS_MAP = {
    Model = true, Folder = true, Attachment = true, BillboardGui = true, SurfaceGui = true,
}

local function shouldProcessVfxNode(inst)
    local cls = inst.ClassName
    return VISUAL_CLASS_MAP[cls] == true or CONTAINER_VFX_CLASS_MAP[cls] == true
end

trackConn(worldOrigin.DescendantAdded:Connect(function(inst)
    if not state.running or inst.Name:sub(1, 9) == "ModSkinFx" or not shouldProcessVfxNode(inst) then
        return
    end
    local okFast, status = pcall(fxOwner.preColorSync, inst, false)
    if okFast and (status == "SKIP" or status == "DONE") then
        return
    end
    task.defer(function()
        if state.running and inst.Parent then
            handleSpawnedVfx(inst, false)
        end
    end)
end))

trackConn(workspace.Terrain.DescendantAdded:Connect(function(inst)
    if not state.running or inst.Name:sub(1, 9) == "ModSkinFx" or not shouldProcessVfxNode(inst) then
        return
    end
    local okFast, status = pcall(fxOwner.preColorSync, inst, true)
    if okFast and (status == "SKIP" or status == "DONE") then
        return
    end
    task.defer(function()
        if state.running and inst.Parent then
            handleSpawnedVfx(inst, true)
        end
    end)
end))

-- Camera VFX được gộp 1 listener duy nhất trong bindCamera() bên dưới (loại bỏ đăng ký trùng trên CurrentCamera)

trackConn(Lighting.ChildAdded:Connect(function(child)
    if not state.running then
        return
    end
    if child:IsA("ColorCorrectionEffect") or child:IsA("Atmosphere") then
        if not fxOwner.canColorLightingFx(child) then
            return
        end
        local comp
        if PORTAL_GLOBAL_NAMES[child.Name] then
            comp = getCompiledFor("Fruit", "portal")
        elseif child.Name == "PainScreen" then
            comp = getCompiledFor("Fruit", "pain")
        else
            comp = resolveActiveCompiledForSpawn(child)
        end
        if comp then
            colorSingleWith(child, comp, 8)
        end
    end
end))

do
    local lightingLayers = Lighting:FindFirstChild("LightingLayers")
    if lightingLayers then
        trackConn(lightingLayers.ChildAdded:Connect(function(child)
            if state.running and child.Name == "SpaceAtmosphere" and child:IsA("Atmosphere") and fxOwner.canColorPortalArena() then
                local comp = getCompiledFor("Fruit", "portal")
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
            if state.running and child.Name == "StagePart" and fxOwner.canColorPortalArena() then
                local comp = getCompiledFor("Fruit", "portal")
                if comp then
                    colorSubtreeWith(child, comp, 14)
                end
            end
        end))
    end
end

trackConn(workspace.ChildAdded:Connect(function(child)
    if not state.running or child.Name:sub(1, 9) == "ModSkinFx" or IGNORED_WORKSPACE_ROOTS[child.Name] then
        return
    end
    task.defer(function()
        if not (state.running and child.Parent) or isMovementDashOrGeppo(child) or isBlockedEnemyOrForeignChar(child) or isBrokenTreeOrMapDebris(child) then
            return
        end
        registerIfPooled(child)
        local inferred = classifier.inferCategoryFromInstance(child)
        if os.clock() > state.activeUntil and not inferred then
            return
        end
        local _, root = getCharRoot()
        local pos = getInstanceWorldPosition(child)
        if isMovementSuppressedForSpawn(child, root, false, false, inferred ~= nil, pos) then
            return
        end
        local function isOwnedWorkspaceSpawn(obj, r, p)
            if not (r and p) then
                return false
            end
            if fxOwner.isForeignNearPos(p) then
                return false
            end
            if fxOwner.hasRecentBindableForInst(obj, p) then
                return true
            end
            if fxOwner.hasForeignWindowNear and fxOwner.hasForeignWindowNear(p) then
                return false
            end
            return (p - r.Position).Magnitude <= 28 and (os.clock() - state.lastSkillTriggerClock) <= 0.65
        end

        if isOwnedWorkspaceSpawn(child, root, pos) then
            local comp = resolveActiveCompiledForSpawn(child, pos)
            if comp then
                if pooledParts[child] and comp.category then
                    pooledPartOwnerCat[child] = comp.category
                end
                colorSubtreeWith(child, comp, CFG.SWEEP_HOLD_SECONDS)
                local fxPart = child:IsA("BasePart") and child or child:FindFirstChildWhichIsA("BasePart", true)
                if fxPart and not isMovementDashOrGeppo(fxPart) then
                    enhanceSkillSpawnPart(fxPart, comp)
                end
            end
        elseif state.lastCastCompiled or inferred then
            task.delay(0.05, function()
                if not (state.running and child.Parent) or (os.clock() > state.activeUntil and not inferred) or isMovementDashOrGeppo(child) then
                    return
                end
                local _, curRoot = getCharRoot()
                local pos2 = getInstanceWorldPosition(child)
                if isMovementSuppressedForSpawn(child, curRoot, false, false, inferred ~= nil, pos2) then
                    return
                end
                if isOwnedWorkspaceSpawn(child, curRoot, pos2) then
                    local comp = resolveActiveCompiledForSpawn(child, pos2)
                    if comp then
                        if pooledParts[child] and comp.category then
                            pooledPartOwnerCat[child] = comp.category
                        end
                        colorSubtreeWith(child, comp, CFG.SWEEP_HOLD_SECONDS)
                        local fxPart = child:IsA("BasePart") and child or child:FindFirstChildWhichIsA("BasePart", true)
                        if fxPart and not isMovementDashOrGeppo(fxPart) then
                            enhanceSkillSpawnPart(fxPart, comp)
                        end
                    end
                end
            end)
        end
    end)
end))

local function bindCharacter(char)
    if connRefs.charDesc then
        connRefs.charDesc:Disconnect()
        connRefs.charDesc = nil
    end
    if connRefs.healthChanged then
        connRefs.healthChanged:Disconnect()
        connRefs.healthChanged = nil
    end
    connRefs.hookedTool = nil
    if connRefs.toolActivated then
        connRefs.toolActivated:Disconnect()
        connRefs.toolActivated = nil
    end
    if not char then
        return
    end

    local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
    if hum and state.running then
        local lastHp = hum.Health
        connRefs.healthChanged = hum.HealthChanged:Connect(function(newHp)
            if newHp < lastHp - 0.5 then
                state.lastDamagedAt = os.clock()
            end
            lastHp = newHp
        end)
    end

    local existingTool = char:FindFirstChildOfClass("Tool")
    if existingTool then
        bindToolActivated(existingTool)
    end
    if syncCharacterRaceVisuals then
        task.defer(syncCharacterRaceVisuals)
        if fxOwner.syncLocalTransformModels then
            task.defer(fxOwner.syncLocalTransformModels)
        end
        if char then
            trackConn(char.ChildAdded:Connect(function(ch)
                if not state.running then
                    return
                end
                if ch:IsA("Tool") then
                    if fxOwner.onToolSwappedOrEquipped then
                        fxOwner.onToolSwappedOrEquipped(ch)
                    end
                elseif ch.Name ~= "EquippedWeapon" and (ch:IsA("Model") or ch:IsA("Folder") or ch:IsA("Accessory") or ch:IsA("StringValue")) then
                    if fxOwner.syncLocalTransformModels then
                        task.defer(fxOwner.syncLocalTransformModels)
                        task.delay(0.30, fxOwner.syncLocalTransformModels)
                    end
                end
            end))
            trackConn(char:GetAttributeChangedSignal("Transformed"):Connect(function()
                if fxOwner.syncLocalTransformModels then
                    task.delay(0.15, fxOwner.syncLocalTransformModels)
                    task.delay(0.6, fxOwner.syncLocalTransformModels)
                end
            end))
            trackConn(char:GetAttributeChangedSignal("IsTransformed"):Connect(function()
                if fxOwner.syncLocalTransformModels then
                    task.delay(0.15, fxOwner.syncLocalTransformModels)
                    task.delay(0.6, fxOwner.syncLocalTransformModels)
                end
            end))
            -- Doc truc tiep Character Attributes goc cua game de loc Geppo/Dash/Soru/Damage chinh xac tren ca PC lan Mobile
            for _, mvAttr in ipairs({ "LastDash", "LastGeppo", "LastSoru", "LastSoruTick" }) do
                trackConn(char:GetAttributeChangedSignal(mvAttr):Connect(function()
                    if state.running then
                        state.lastMovementClock = os.clock()
                    end
                end))
            end
            trackConn(char:GetAttributeChangedSignal("LastDamageTick"):Connect(function()
                if state.running then
                    state.lastDamagedAt = os.clock()
                end
            end))
            local function hookRaceTransformedVal(rtVal)
                if not (rtVal and rtVal:IsA("BoolValue")) then
                    return
                end
                trackConn(rtVal.Changed:Connect(function(v)
                    if state.running and v == true and syncCharacterRaceVisuals then
                        task.delay(0.15, function()
                            if state.running then pcall(syncCharacterRaceVisuals) end
                        end)
                        task.delay(1.1, function()
                            if state.running then pcall(syncCharacterRaceVisuals) end
                        end)
                    end
                end))
            end
            hookRaceTransformedVal(char:FindFirstChild("RaceTransformed"))
            trackConn(char.ChildAdded:Connect(function(chChild)
                if chChild.Name == "RaceTransformed" then
                    hookRaceTransformedVal(chChild)
                end
            end))
        end
    end

    connRefs.charDesc = char.DescendantAdded:Connect(function(inst)
        if not state.running then
            return
        end
        if inst:IsA("Tool") and inst.Parent == char then
            bindToolActivated(inst)
            task.defer(syncNativeFruitVFXColors, false, true)
            iconSystem.queueSync()
            return
        end
        if not shouldProcessVfxNode(inst) then
            return
        end
        pcall(fxOwner.preColorCharSync, char, inst)
        task.defer(function()
            if not (state.running and inst.Parent) then
                return
            end
            if PORTAL_GLOBAL_NAMES[inst.Name] then
                local fc = getCompiledFor("Fruit", "portal")
                if fc then
                    colorSingleWith(inst, fc, 8)
                end
                return
            end
            local eqAnc = inst:FindFirstAncestor("EquippedWeapon")
            if eqAnc then
                local wName = eqAnc:GetAttribute("WeaponName")
                local eqTool, eqCatFallback = classifier.getEquippedWeaponAndCategory()
                local eqCat = (type(wName) == "string" and classifier.matchExplicitWeaponKey(classifier.normalizeEffectKey(wName))) or eqCatFallback
                local eqKey = (type(wName) == "string" and wName ~= "" and normalizeWeaponKey(wName)) or (eqTool and normalizeWeaponKey(eqTool.Name)) or nil
                local eqComp = eqCat and getCompiledFor(eqCat, eqKey) or nil
                if eqComp and (inst:IsA("Trail") or inst:IsA("ParticleEmitter") or inst:IsA("Beam") or inst:IsA("Light") or inst:IsA("Fire")) then
                    colorSingleWith(inst, eqComp, 6.5)
                end
                return
            end
            local toolAnc = inst:FindFirstAncestorOfClass("Tool")
            if toolAnc then
                local tCat = classifier.getToolCategory(toolAnc)
                local tComp = tCat and getCompiledFor(tCat, normalizeWeaponKey(toolAnc.Name)) or nil
                if tComp and (not inst:IsA("BasePart") or inst.Name:match("Slash") or inst.Name:match("VFX") or inst.Name:match("Aura")) and isVisualObject(inst) then
                    colorSingleWith(inst, tComp, 6.5)
                end
                return
            end
            if fxOwner.isEffectiveRaceVfx(inst) then
                local myRaceKey = getLocalPlayerRaceKey()
                local rKey = classifier.inferWeaponKeyFromInstance(inst, "Race")
                if rKey and myRaceKey and rKey ~= myRaceKey then
                    return
                end
                local lastRaceAt = fxOwner.getLastRaceCastAt and fxOwner.getLastRaceCastAt() or 0
                if classifier.isRaceV4ExclusiveInstance(inst) and not isLocalRaceV4Active() and (os.clock() - lastRaceAt) > 8.5 then
                    return
                end
                local rComp = getCompiledFor("Race", rKey or myRaceKey)
                if rComp then
                    colorSingleWith(inst, rComp, 8)
                end
                return
            end
            if inst:IsA("Accessory") or inst:FindFirstAncestorOfClass("Accessory") then
                return
            end
            if inst:IsA("BasePart") and BODY_PART_NAMES[inst.Name] then
                return
            end
            local now = os.clock()
            local pos = getInstanceWorldPosition(inst)
            local ownedMatch = classifier.matchesOwnedToolName(inst)
            local ownRecent = (now - state.lastSkillTriggerClock) <= 1.25 or fxOwner.isAnyLocalToolHolding()
            local justDamaged = (now - state.lastDamagedAt) <= 0.30
            local hasOwnBindable = fxOwner.hasRecentBindableForInst(inst, pos)
            local lowBindN = inst.Name:lower()
            local looksVictimBind = lowBindN:find("hit", 1, true) ~= nil or lowBindN:find("victim", 1, true) ~= nil
                or lowBindN:find("stun", 1, true) ~= nil or lowBindN:find("damage", 1, true) ~= nil
            -- Chặn hiệu ứng đánh trúng từ địch gắn lên nhân vật LocalPlayer, nhưng KHÔNG chặn VFX chiêu của chính bạn khi đang trao đổi đòn!
            if not ownedMatch and ((not ownRecent and not hasOwnBindable) or (justDamaged and (looksVictimBind or not hasOwnBindable)) or (fxOwner.hasForeignWindowNear(pos) and not hasOwnBindable)) then
                return
            end
            local inferred = ownedMatch or classifier.inferCategoryFromInstance(inst)
            local comp = resolveActiveCompiledForSpawn(inst, pos)
            if not comp then
                return
            end
            if isMovementSuppressedForSpawn(inst, char:FindFirstChild("HumanoidRootPart"), false, true, inferred ~= nil, pos) then
                return
            end
            colorSingleWith(inst, comp, 6.5)
        end)
    end)
end

syncCharacterRaceVisuals = function()
    local char = LocalPlayer.Character
    if not char then
        return
    end
    local myRaceKey = getLocalPlayerRaceKey()
    local rComp = getCompiledFor("Race", myRaceKey)
    local v4On = isLocalRaceV4Active()
    for _, d in ipairs(char:GetDescendants()) do
        local isV4BodyAura = v4On
            and (d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") or d:IsA("Light") or d:IsA("Highlight"))
            and not d:FindFirstAncestorOfClass("Tool")
            and not d:FindFirstAncestor("EquippedWeapon")
            and not d:FindFirstAncestorOfClass("Accessory")
        local lockedOtherCat = coloredObjects[d] and coloredObjects[d].category and coloredObjects[d].category ~= "Race"
        if not lockedOtherCat and (fxOwner.isEffectiveRaceVfx(d) or isV4BodyAura) then
            if rComp then
                if not (d:IsA("BasePart") and BODY_PART_NAMES[d.Name]) then
                    colorSubtreeWith(d, rComp, 8)
                end
            else
                coloredObjects[d] = nil
                if fxOwner.detachColorLock then
                    fxOwner.detachColorLock(d)
                end
                restoreOrigVfxProps(d)
                for _, sub in ipairs(d:GetDescendants()) do
                    coloredObjects[sub] = nil
                    if fxOwner.detachColorLock then
                        fxOwner.detachColorLock(sub)
                    end
                    restoreOrigVfxProps(sub)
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
            if state.running and ch:IsA("Tool") then
                if fxOwner.watchToolHolding then
                    fxOwner.watchToolHolding(ch)
                end
            end
        end)
        trackConn(bpWatchConn)
    end
    if LocalPlayer:FindFirstChild("Backpack") then
        watchBackpackTools(LocalPlayer.Backpack)
    end
    trackConn(LocalPlayer.ChildAdded:Connect(function(ch)
        if state.running and ch.Name == "Backpack" and ch:IsA("Backpack") then
            watchBackpackTools(ch)
        end
    end))
end

local function bindCamera(cam)
    if connRefs.cameraDesc then
        connRefs.cameraDesc:Disconnect()
        connRefs.cameraDesc = nil
    end
    if not cam then
        return
    end
    connRefs.cameraDesc = cam.DescendantAdded:Connect(function(inst)
        if not state.running or not inst or inst.Name:sub(1, 9) == "ModSkinFx" or not isVisualObject(inst) then
            return
        end
        local now = os.clock()
        local recentCast = (now - math.max(state.lastCastClock, state.lastSkillTriggerClock)) <= 2.5 or now <= state.activeUntil
        if not recentCast and classifier.inferCategoryFromInstance(inst) == nil then
            return
        end
        task.defer(function()
            if not (state.running and inst.Parent) then
                return
            end
            local _, rootPart = getCharRoot()
            if rootPart and fxOwner.isForeignNearPos(rootPart.Position) then
                return
            end
            local comp = resolveActiveCompiledForSpawn(inst)
            if comp then
                colorSingleWith(inst, comp, CFG.SWEEP_HOLD_SECONDS)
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
-- ĐIỀU KHIỂN ÁNH SÁNG CLIENT (DAY / NIGHT / LUÔN SÁNG)
-- ============================================================================
local lightingCtl = {}
;(function()
    local capturedOrig = nil
    local lastServerClock = Lighting.ClockTime
    local applyingNow = false
    local syncPending = false
    local FOG_LAYER_NAMES = {
        "DarkFog", "Haze", "KitsuneFog", "LiberationFog",
        "PrehistoricFog", "rip_indra", "GhoulBlind"
    }
    local nightValueObj = nil
    local origNightValue = nil
    local fogValueObjs = {}
    local origFogValues = {}

    local function scheduleApplyDeferred()
        if not syncPending then
            syncPending = true
            task.defer(function()
                syncPending = false
                if state.running then
                    lightingCtl.apply()
                end
            end)
        end
    end

    local function ensureFogLayerObjs()
        local layers = Lighting:FindFirstChild("LightingLayers")
        if not layers then
            return
        end
        for _, layerName in ipairs(FOG_LAYER_NAMES) do
            local existing = fogValueObjs[layerName]
            if not (existing and existing.Parent) then
                local layerInst = layers:FindFirstChild(layerName)
                local valObj = layerInst and layerInst:FindFirstChild("Intensity")
                if valObj and valObj:IsA("NumberValue") then
                    fogValueObjs[layerName] = valObj
                    if origFogValues[layerName] == nil then
                        origFogValues[layerName] = valObj.Value
                    end
                    trackConn(valObj:GetPropertyChangedSignal("Value"):Connect(function()
                        if not state.running or applyingNow then
                            return
                        end
                        origFogValues[layerName] = valObj.Value
                        if state.alwaysBrightLighting then
                            scheduleApplyDeferred()
                        end
                    end))
                end
            end
        end
    end

    local function ensureNightObj()
        ensureFogLayerObjs()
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
                if not state.running then
                    return
                end
                if not applyingNow then
                    origNightValue = valObj.Value
                    if state.alwaysBrightLighting or state.lightingMode == "day" or (state.lightingMode == "custom" and state.lightingClockTime >= 6 and state.lightingClockTime <= 18) then
                        scheduleApplyDeferred()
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

    function lightingCtl.apply()
        if not state.running then
            return
        end
        captureOriginalLighting()
        applyingNow = true
        if state.lightingMode ~= "auto" then
            Lighting.ClockTime = math.clamp(state.lightingClockTime, 0, 24)
        elseif state.alwaysBrightLighting then
            Lighting.ClockTime = 14
        end

        local nObj = ensureNightObj()
        if state.alwaysBrightLighting then
            Lighting.Brightness = math.max(capturedOrig.Brightness, 3.2)
            Lighting.Ambient = Color3.fromRGB(168, 172, 182)
            Lighting.OutdoorAmbient = Color3.fromRGB(192, 196, 206)
            Lighting.ExposureCompensation = math.max(capturedOrig.ExposureCompensation, 0.35)
            Lighting.FogEnd = math.max(capturedOrig.FogEnd, 100000)
            if nObj then
                nObj.Value = 0
            end
            for _, fObj in pairs(fogValueObjs) do
                if fObj and fObj.Parent then
                    fObj.Value = 0
                end
            end
        else
            Lighting.Brightness = capturedOrig.Brightness
            Lighting.Ambient = capturedOrig.Ambient
            Lighting.OutdoorAmbient = capturedOrig.OutdoorAmbient
            Lighting.ExposureCompensation = capturedOrig.ExposureCompensation
            Lighting.FogEnd = capturedOrig.FogEnd
            if nObj then
                if state.lightingMode == "day" or (state.lightingMode == "custom" and state.lightingClockTime >= 6 and state.lightingClockTime <= 18) then
                    nObj.Value = 0
                elseif state.lightingMode == "night" then
                    nObj.Value = math.max(origNightValue or 0, 0.85)
                elseif origNightValue ~= nil then
                    nObj.Value = origNightValue
                end
            end
            for layerName, fObj in pairs(fogValueObjs) do
                if fObj and fObj.Parent and origFogValues[layerName] ~= nil then
                    fObj.Value = origFogValues[layerName]
                end
            end
        end
        applyingNow = false
    end

    function lightingCtl.restore()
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
        for layerName, fObj in pairs(fogValueObjs) do
            if fObj and fObj.Parent and origFogValues[layerName] ~= nil then
                fObj.Value = origFogValues[layerName]
            end
        end
        applyingNow = false
    end

    local function queueLightingSync(propName)
        if not state.running or applyingNow then
            return
        end
        if propName == "ClockTime" then
            lastServerClock = Lighting.ClockTime
        elseif capturedOrig then
            capturedOrig[propName] = Lighting[propName]
        end
        if state.lightingMode ~= "auto" or state.alwaysBrightLighting then
            if not syncPending then
                syncPending = true
                task.defer(function()
                    syncPending = false
                    if state.running and (state.lightingMode ~= "auto" or state.alwaysBrightLighting) then
                        lightingCtl.apply()
                    end
                end)
            end
        end
    end

    for _, prop in ipairs({ "ClockTime", "Brightness", "Ambient", "OutdoorAmbient", "ExposureCompensation", "FogEnd" }) do
        trackConn(Lighting:GetPropertyChangedSignal(prop):Connect(function()
            queueLightingSync(prop)
        end))
    end
end)()

-- ============================================================================
-- GIAO DIỆN UI CHỌN MÀU (THROTTLE SLIDER DRAG CHỐNG LAG)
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
    screenGui.Enabled = not state.uiHidden
    screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    local _syn = rawget(getfenv(), "syn")
    if type(_syn) == "table" and type(_syn.protect_gui) == "function" then
        pcall(_syn.protect_gui, screenGui)
    end
    screenGui.Parent = resolveGuiParent()

    local cancelEyedrop = nil
    uiHooks.onUiToggleHidden = function(hidden)
        screenGui.Enabled = not hidden
        if hidden and cancelEyedrop then
            cancelEyedrop()
        end
    end

    local mainFrame = Instance.new("Frame")
    mainFrame.Size = UDim2.fromOffset(430, 796)
    mainFrame.Position = UDim2.new(1, -446, 0.5, -398)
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
        local sy = (vp.Y > 0) and ((vp.Y - 20) / 796) or 1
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

    -- Hàng chọn tên vũ khí trong nhóm đang chọn (v16)
    local weaponBar = Instance.new("Frame", body)
    weaponBar.Size = UDim2.new(1, 0, 0, 32)
    weaponBar.Position = UDim2.fromOffset(0, 42)
    weaponBar.BackgroundTransparency = 1

    local weaponSelectBtn = Instance.new("TextButton", weaponBar)
    weaponSelectBtn.Size = UDim2.new(1, -86, 1, 0)
    weaponSelectBtn.Position = UDim2.fromOffset(0, 0)
    weaponSelectBtn.BackgroundColor3 = Color3.fromRGB(30, 34, 46)
    weaponSelectBtn.BorderSizePixel = 0
    weaponSelectBtn.Font = Enum.Font.GothamBold
    weaponSelectBtn.TextSize = 13
    weaponSelectBtn.TextXAlignment = Enum.TextXAlignment.Left
    weaponSelectBtn.TextColor3 = Color3.fromRGB(235, 240, 250)
    weaponSelectBtn.Text = ""
    Instance.new("UICorner", weaponSelectBtn).CornerRadius = UDim.new(0, 7)
    local weaponBtnStroke = Instance.new("UIStroke", weaponSelectBtn)
    weaponBtnStroke.Color = Color3.fromRGB(72, 92, 136)
    weaponBtnStroke.Thickness = 1

    local weaponStatusDot = Instance.new("Frame", weaponSelectBtn)
    weaponStatusDot.Size = UDim2.fromOffset(10, 10)
    weaponStatusDot.Position = UDim2.new(0, 10, 0.5, -5)
    weaponStatusDot.BackgroundColor3 = Color3.fromRGB(95, 102, 120)
    weaponStatusDot.BorderSizePixel = 0
    Instance.new("UICorner", weaponStatusDot).CornerRadius = UDim.new(1, 0)

    local weaponSelectLbl = Instance.new("TextLabel", weaponSelectBtn)
    weaponSelectLbl.Size = UDim2.new(1, -46, 1, 0)
    weaponSelectLbl.Position = UDim2.fromOffset(26, 0)
    weaponSelectLbl.BackgroundTransparency = 1
    weaponSelectLbl.Font = Enum.Font.GothamBold
    weaponSelectLbl.TextSize = 13
    weaponSelectLbl.TextXAlignment = Enum.TextXAlignment.Left
    weaponSelectLbl.TextTruncate = Enum.TextTruncate.AtEnd
    weaponSelectLbl.TextColor3 = Color3.fromRGB(235, 240, 250)
    weaponSelectLbl.Text = "Vũ khí"

    local weaponArrowLbl = Instance.new("TextLabel", weaponSelectBtn)
    weaponArrowLbl.Size = UDim2.fromOffset(20, 32)
    weaponArrowLbl.Position = UDim2.new(1, -22, 0, 0)
    weaponArrowLbl.BackgroundTransparency = 1
    weaponArrowLbl.Font = Enum.Font.GothamBold
    weaponArrowLbl.TextSize = 13
    weaponArrowLbl.TextColor3 = Color3.fromRGB(165, 182, 215)
    weaponArrowLbl.Text = "▾"

    local equipPickBtn = Instance.new("TextButton", weaponBar)
    equipPickBtn.Size = UDim2.fromOffset(80, 32)
    equipPickBtn.Position = UDim2.new(1, -80, 0, 0)
    equipPickBtn.BackgroundColor3 = Color3.fromRGB(46, 68, 112)
    equipPickBtn.BorderSizePixel = 0
    equipPickBtn.Font = Enum.Font.GothamBold
    equipPickBtn.TextSize = 12
    equipPickBtn.TextColor3 = Color3.new(1, 1, 1)
    equipPickBtn.Text = "Đang cầm"
    Instance.new("UICorner", equipPickBtn).CornerRadius = UDim.new(0, 7)

    -- Danh sách thả xuống chọn vũ khí (có ô tìm kiếm, ghim vũ khí đang có lên đầu)
    local weaponDropdown = Instance.new("Frame", body)
    weaponDropdown.Size = UDim2.new(1, 0, 0, 252)
    weaponDropdown.Position = UDim2.fromOffset(0, 78)
    weaponDropdown.BackgroundColor3 = Color3.fromRGB(18, 21, 29)
    weaponDropdown.BorderSizePixel = 0
    weaponDropdown.Visible = false
    weaponDropdown.ZIndex = 25
    Instance.new("UICorner", weaponDropdown).CornerRadius = UDim.new(0, 8)
    local wdStroke = Instance.new("UIStroke", weaponDropdown)
    wdStroke.Color = Color3.fromRGB(78, 108, 170)
    wdStroke.Thickness = 1.2

    local weaponSearchBox = Instance.new("TextBox", weaponDropdown)
    weaponSearchBox.Size = UDim2.new(1, -12, 0, 28)
    weaponSearchBox.Position = UDim2.fromOffset(6, 6)
    weaponSearchBox.BackgroundColor3 = Color3.fromRGB(28, 32, 44)
    weaponSearchBox.BorderSizePixel = 0
    weaponSearchBox.Font = Enum.Font.GothamMedium
    weaponSearchBox.TextSize = 12
    weaponSearchBox.TextColor3 = Color3.fromRGB(235, 240, 250)
    weaponSearchBox.PlaceholderColor3 = Color3.fromRGB(130, 140, 165)
    weaponSearchBox.PlaceholderText = "Tìm tên vũ khí trong nhóm..."
    weaponSearchBox.ClearTextOnFocus = false
    weaponSearchBox.Text = ""
    weaponSearchBox.ZIndex = 26
    Instance.new("UICorner", weaponSearchBox).CornerRadius = UDim.new(0, 6)

    local weaponDropScroll = Instance.new("ScrollingFrame", weaponDropdown)
    weaponDropScroll.Size = UDim2.new(1, -12, 1, -44)
    weaponDropScroll.Position = UDim2.fromOffset(6, 38)
    weaponDropScroll.BackgroundTransparency = 1
    weaponDropScroll.BorderSizePixel = 0
    weaponDropScroll.ScrollBarThickness = 5
    weaponDropScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
    weaponDropScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
    weaponDropScroll.ZIndex = 26
    local wdLayout = Instance.new("UIListLayout", weaponDropScroll)
    wdLayout.Padding = UDim.new(0, 4)
    wdLayout.SortOrder = Enum.SortOrder.LayoutOrder

    local listFrame = Instance.new("ScrollingFrame", body)
    listFrame.Size = UDim2.new(1, 0, 0, 158)
    listFrame.Position = UDim2.fromOffset(0, 80)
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
            local isSel = (cat == state.activeTab)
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
            state.activeTab = cat
            weaponDropdown.Visible = false
            weaponArrowLbl.Text = "▾"
            updateTabStyles()
            renderList()
            if syncCustomPanelToTab then
                syncCustomPanelToTab()
            end
        end))
    end

    local function buildWeaponOptionsForTab(cat)
        local opts = {}
        local seen = {}
        local equippedKey = nil
        local ownedSet = {}

        if cat == "Race" then
            local rk, rRaw = getLocalPlayerRaceKey()
            if rk then
                equippedKey = rk
                ownedSet[rk] = true
                registerWeaponDisplay("Race", rRaw or rk)
                seen[rk] = true
                opts[#opts + 1] = { key = rk, display = getWeaponDisplayName("Race", rk), badge = "Tộc hiện tại" }
            end
        else
            local eqTool, eqCat = classifier.getEquippedWeaponAndCategory()
            if eqTool and eqCat == cat then
                local ek = registerWeaponDisplay(cat, eqTool.Name)
                if ek ~= "" and not seen[ek] then
                    equippedKey = ek
                    ownedSet[ek] = true
                    seen[ek] = true
                    opts[#opts + 1] = { key = ek, display = getWeaponDisplayName(cat, ek), badge = "Đang cầm" }
                end
            end
            local bp = LocalPlayer:FindFirstChildOfClass("Backpack")
            if bp then
                for _, t in ipairs(bp:GetChildren()) do
                    if t:IsA("Tool") and classifier.getToolCategory(t) == cat then
                        local bk = registerWeaponDisplay(cat, t.Name)
                        if bk ~= "" and not seen[bk] then
                            ownedSet[bk] = true
                            seen[bk] = true
                            opts[#opts + 1] = { key = bk, display = getWeaponDisplayName(cat, bk), badge = "Đang có" }
                        end
                    end
                end
            end
        end

        local catList = weaponCfg.catalog[cat] or {}
        for _, disp in ipairs(catList) do
            local k = normalizeWeaponKey(disp)
            if k ~= "" and not seen[k] then
                seen[k] = true
                opts[#opts + 1] = { key = k, display = disp, badge = nil }
            end
        end
        return opts, equippedKey
    end

    local function updateWeaponBarUI()
        local cat = state.activeTab
        local wKey = getActiveWeaponKey(cat)
        local disp = getWeaponDisplayName(cat, wKey)
        local curTheme = getSelectedSkinFor(cat, wKey)
        weaponSelectLbl.Text = (cat == "Race" and "Tộc: " or "Vũ khí: ") .. disp
        weaponStatusDot.BackgroundColor3 = curTheme and curTheme.primary or Color3.fromRGB(95, 102, 120)
        equipPickBtn.Text = (cat == "Race") and "Tộc mình" or "Đang cầm"
    end

    local function renderWeaponDropdown()
        for _, ch in ipairs(weaponDropScroll:GetChildren()) do
            if ch:IsA("TextButton") then
                ch:Destroy()
            end
        end
        local cat = state.activeTab
        local curKey = getActiveWeaponKey(cat)
        local q = (weaponSearchBox.Text or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
        local opts = buildWeaponOptionsForTab(cat)
        local order = 1
        for _, item in ipairs(opts) do
            if q == "" or item.display:lower():find(q, 1, true) or item.key:find(q, 1, true) then
                local isSel = (item.key == curKey)
                local wTheme = getSelectedSkinFor(cat, item.key)
                local b = Instance.new("TextButton", weaponDropScroll)
                b.Size = UDim2.new(1, -4, 0, 30)
                b.LayoutOrder = order
                b.BackgroundColor3 = isSel and Color3.fromRGB(48, 72, 114) or Color3.fromRGB(27, 31, 42)
                b.BorderSizePixel = 0
                b.Text = ""
                b.ZIndex = 27
                Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)

                local lbl = Instance.new("TextLabel", b)
                lbl.Size = UDim2.new(1, -98, 1, 0)
                lbl.Position = UDim2.fromOffset(10, 0)
                lbl.BackgroundTransparency = 1
                lbl.Font = isSel and Enum.Font.GothamBold or Enum.Font.GothamMedium
                lbl.TextSize = 12
                lbl.TextXAlignment = Enum.TextXAlignment.Left
                lbl.TextTruncate = Enum.TextTruncate.AtEnd
                lbl.TextColor3 = isSel and Color3.new(1, 1, 1) or Color3.fromRGB(215, 222, 238)
                lbl.Text = item.display .. (item.badge and ("  [" .. item.badge .. "]") or "")
                lbl.ZIndex = 28

                if wTheme then
                    local cols = { wTheme.primary, wTheme.secondary, wTheme.accent }
                    for ci = 1, 3 do
                        local dot = Instance.new("Frame", b)
                        dot.Size = UDim2.fromOffset(10, 10)
                        dot.Position = UDim2.new(1, -48 + (ci - 1) * 14, 0.5, -5)
                        dot.BackgroundColor3 = cols[ci]
                        dot.BorderSizePixel = 0
                        dot.ZIndex = 28
                        Instance.new("UICorner", dot).CornerRadius = UDim.new(1, 0)
                    end
                else
                    local offLbl = Instance.new("TextLabel", b)
                    offLbl.Size = UDim2.fromOffset(56, 18)
                    offLbl.Position = UDim2.new(1, -62, 0.5, -9)
                    offLbl.BackgroundTransparency = 1
                    offLbl.Font = Enum.Font.GothamMedium
                    offLbl.TextSize = 10
                    offLbl.TextXAlignment = Enum.TextXAlignment.Right
                    offLbl.TextColor3 = Color3.fromRGB(125, 134, 155)
                    offLbl.Text = "Mặc định"
                    offLbl.ZIndex = 28
                end

                b.MouseButton1Click:Connect(function()
                    weaponCfg.activeKey[cat] = item.key
                    paletteStore.saveState()
                    weaponDropdown.Visible = false
                    weaponArrowLbl.Text = "▾"
                    weaponSearchBox.Text = ""
                    updateWeaponBarUI()
                    renderList()
                    if syncCustomPanelToTab then
                        syncCustomPanelToTab()
                    end
                end)
                order = order + 1
            end
        end
    end

    trackConn(weaponSelectBtn.MouseButton1Click:Connect(function()
        local open = not weaponDropdown.Visible
        weaponDropdown.Visible = open
        weaponArrowLbl.Text = open and "▴" or "▾"
        if open then
            weaponSearchBox.Text = ""
            renderWeaponDropdown()
        end
    end))

    trackConn(weaponSearchBox:GetPropertyChangedSignal("Text"):Connect(function()
        if weaponDropdown.Visible then
            renderWeaponDropdown()
        end
    end))

    trackConn(equipPickBtn.MouseButton1Click:Connect(function()
        local cat = state.activeTab
        local picked = nil
        if cat == "Race" then
            picked = getLocalPlayerRaceKey()
        else
            local eqTool, eqCat = classifier.getEquippedWeaponAndCategory()
            if eqTool and eqCat == cat then
                picked = registerWeaponDisplay(cat, eqTool.Name)
            elseif eqTool and eqCat then
                -- Nếu đang cầm vũ khí nhóm khác, chuyển thẳng sang tab + vũ khí đó
                state.activeTab = eqCat
                picked = registerWeaponDisplay(eqCat, eqTool.Name)
                cat = eqCat
                updateTabStyles()
            end
        end
        if picked and picked ~= "" then
            weaponCfg.activeKey[cat] = picked
            paletteStore.saveState()
        end
        weaponDropdown.Visible = false
        weaponArrowLbl.Text = "▾"
        updateWeaponBarUI()
        renderList()
        if syncCustomPanelToTab then
            syncCustomPanelToTab()
        end
    end))

    local function makeListRow(order, labelText, themeOrNil, isSelected)
        local isSavedRow = themeOrNil and themeOrNil.isSavedCustom == true
        local isRecentRow = themeOrNil and themeOrNil.isRecentCustom == true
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
            local adj = getWeaponAdjustFor(state.activeTab, getActiveWeaponKey(state.activeTab))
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
                if state.lastCastCompiled and state.lastCastCompiled.theme and state.lastCastCompiled.theme.id == themeOrNil.id then
                    state.lastCastCompiled = nil
                    state.activeUntil = 0
                end
                if getSelectedSkinFor(state.activeTab, getActiveWeaponKey(state.activeTab)) == nil then
                    restoreCategoryToDefault(state.activeTab)
                end
                if fxOwner.restoreTransformVisuals then pcall(fxOwner.restoreTransformVisuals) end
        syncNativeFruitVFXColors(true)
                iconSystem.queueSync()
                renderList()
            end)
        end

        row.MouseButton1Click:Connect(function()
            local cat = state.activeTab
            local wKey = getActiveWeaponKey(cat)
            setSelectedSkinFor(cat, wKey, themeOrNil)
            paletteStore.saveState()
            if isSavedRow or isRecentRow then
                local hsv = getCustomHSVFor(cat, wKey)
                local slots = { themeOrNil.primary, themeOrNil.secondary, themeOrNil.accent }
                for idx = 1, 3 do
                    local h, s, v = slots[idx]:ToHSV()
                    hsv[idx] = { h = h, s = s, v = v }
                end
                if syncCustomPanelToTab then
                    syncCustomPanelToTab()
                end
            end
            syncNativeFruitVFXColors(true)
            iconSystem.queueSync()
            local comp = getCompiledSkin(themeOrNil, cat, wKey)
            if cat == "Fruit" and wKey == "portal" and comp then
                syncPortalArenaIfPresent(comp)
            end
            local eqTool, eqCat = classifier.getEquippedWeaponAndCategory()
            local eqKey = eqTool and normalizeWeaponKey(eqTool.Name) or nil
            if state.lastCastCategory == cat and (not wKey or weaponCfg.lastCastKey[cat] == wKey or eqKey == wKey) then
                state.lastCastCompiled = comp
                if not comp then
                    state.activeUntil = 0
                end
            end
            if not comp then
                restoreCategoryToDefault(cat, wKey)
            elseif eqCat == cat and eqTool and (not wKey or eqKey == wKey) then
                recolorToolVfx(eqTool, comp)
            end
            updateWeaponBarUI()
            renderList()
        end)
    end

    renderList = function()
        for _, child in ipairs(listFrame:GetChildren()) do
            if child:IsA("TextButton") then
                child:Destroy()
            end
        end

        local cat = state.activeTab
        local wKey = getActiveWeaponKey(cat)
        local wDisp = getWeaponDisplayName(cat, wKey)
        updateWeaponBarUI()

        local curTheme = getSelectedSkinFor(cat, wKey)
        makeListRow(1, "Mặc định (Tắt màu " .. wDisp .. ")", nil, curTheme == nil)

        local nextOrder = 2
        local tabRecent = weaponCfg.recent[getRecentKey(cat, wKey)]
        if tabRecent then
            local isRecentSel = (curTheme ~= nil) and (curTheme.id == tabRecent.id or curTheme.isCustom)
            makeListRow(nextOrder, tabRecent.name, tabRecent, isRecentSel)
            nextOrder = nextOrder + 1
        elseif curTheme and curTheme.isCustom then
            makeListRow(nextOrder, curTheme.name, curTheme, true)
            nextOrder = nextOrder + 1
        end

        for _, savedTheme in ipairs(savedCustomPalettes) do
            makeListRow(nextOrder, savedTheme.name, savedTheme, curTheme and curTheme.id == savedTheme.id)
            nextOrder = nextOrder + 1
        end

        local list = PALETTES[cat]
        for idx, theme in ipairs(list) do
            makeListRow(nextOrder + idx - 1, theme.name, theme, curTheme == theme)
        end
    end

    -- ========================================================================
    -- BẢNG PICK COLOR 3 MÀU KẾT HỢP + ĐỘ SÁNG TỐI / ĐỘ TƯƠNG PHẢN
    -- ========================================================================
    local customPanel = Instance.new("Frame", body)
    customPanel.Size = UDim2.new(1, 0, 0, 366)
    customPanel.Position = UDim2.fromOffset(0, 244)
    customPanel.BackgroundColor3 = Color3.fromRGB(25, 28, 37)
    customPanel.BorderSizePixel = 0
    Instance.new("UICorner", customPanel).CornerRadius = UDim.new(0, 7)

    do
        local activeSlot = 1
        local eyedropArmed = false
        local lastDragSyncClock = 0
        local dragSyncScheduled = false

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

        local hexBox = Instance.new("TextBox", customPanel)
        hexBox.Size = UDim2.new(1, -82, 0, 28)
        hexBox.Position = UDim2.fromOffset(8, 173)
        hexBox.BackgroundColor3 = Color3.fromRGB(22, 25, 34)
        hexBox.BorderSizePixel = 0
        hexBox.Font = Enum.Font.Code
        hexBox.TextSize = 13
        hexBox.TextXAlignment = Enum.TextXAlignment.Left
        hexBox.TextColor3 = Color3.fromRGB(238, 242, 252)
        hexBox.PlaceholderColor3 = Color3.fromRGB(130, 140, 162)
        hexBox.PlaceholderText = "#RRGGBB hoặc dán 3 màu (#C1, #C2, #C3)"
        hexBox.Text = ""
        hexBox.ClearTextOnFocus = false
        Instance.new("UICorner", hexBox).CornerRadius = UDim.new(0, 6)
        local hexStroke = Instance.new("UIStroke", hexBox)
        hexStroke.Color = Color3.fromRGB(56, 64, 84)
        hexStroke.Thickness = 1
        local hexPad = Instance.new("UIPadding", hexBox)
        hexPad.PaddingLeft = UDim.new(0, 8)
        hexPad.PaddingRight = UDim.new(0, 8)

        local copyHexBtn = Instance.new("TextButton", customPanel)
        copyHexBtn.Size = UDim2.fromOffset(60, 28)
        copyHexBtn.Position = UDim2.new(1, -68, 0, 173)
        copyHexBtn.BackgroundColor3 = Color3.fromRGB(48, 56, 76)
        copyHexBtn.BorderSizePixel = 0
        copyHexBtn.Font = Enum.Font.GothamBold
        copyHexBtn.TextSize = 12
        copyHexBtn.TextColor3 = Color3.new(1, 1, 1)
        copyHexBtn.Text = "Copy 3"
        Instance.new("UICorner", copyHexBtn).CornerRadius = UDim.new(0, 6)

        local brightLbl, brightBar, brightKnob = makeToneSlider(207, Color3.fromRGB(16, 18, 24), Color3.fromRGB(128, 134, 148), Color3.fromRGB(255, 255, 255))
        local contrastLbl, contrastBar, contrastKnob = makeToneSlider(245, Color3.fromRGB(115, 120, 130), Color3.fromRGB(128, 150, 195), Color3.fromRGB(60, 195, 255))

        local customNameBox = Instance.new("TextBox", customPanel)
        customNameBox.Size = UDim2.new(1, -16, 0, 32)
        customNameBox.Position = UDim2.fromOffset(8, 284)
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
        applyCustomBtn.Position = UDim2.fromOffset(8, 324)
        applyCustomBtn.BackgroundColor3 = Color3.fromRGB(54, 118, 186)
        applyCustomBtn.BorderSizePixel = 0
        applyCustomBtn.Font = Enum.Font.GothamBold
        applyCustomBtn.TextSize = 13
        applyCustomBtn.TextColor3 = Color3.new(1, 1, 1)
        Instance.new("UICorner", applyCustomBtn).CornerRadius = UDim.new(0, 6)

        local saveCustomBtn = Instance.new("TextButton", customPanel)
        saveCustomBtn.Size = UDim2.new(0.38, -10, 0, 34)
        saveCustomBtn.Position = UDim2.new(0.62, 2, 0, 324)
        saveCustomBtn.BackgroundColor3 = Color3.fromRGB(48, 148, 96)
        saveCustomBtn.BorderSizePixel = 0
        saveCustomBtn.Font = Enum.Font.GothamBold
        saveCustomBtn.TextSize = 13
        saveCustomBtn.TextColor3 = Color3.new(1, 1, 1)
        saveCustomBtn.Text = "Lưu màu"
        Instance.new("UICorner", saveCustomBtn).CornerRadius = UDim.new(0, 6)

        local function refreshCustomPreview()
            local c1 = getSlotColor(state.activeTab, 1)
            local c2 = getSlotColor(state.activeTab, 2)
            local c3 = getSlotColor(state.activeTab, 3)
            local cols = { c1, c2, c3 }
            for i = 1, 3 do
                slotSwatches[i].BackgroundColor3 = cols[i]
                slotStrokes[i].Enabled = (i == activeSlot)
                slotButtons[i].BackgroundColor3 = (i == activeSlot) and Color3.fromRGB(48, 56, 76) or Color3.fromRGB(34, 38, 50)
            end

            local adj = getWeaponAdjustFor(state.activeTab, getActiveWeaponKey(state.activeTab))
            local m1 = adjustColorTone(c1, adj.brightness, adj.contrast)
            local m2 = adjustColorTone(c2, math.clamp(adj.brightness - (adj.contrast - 1) * 0.12, -0.85, 0.85), adj.contrast)
            local m3 = adjustColorTone(c3, math.clamp(adj.brightness + (adj.contrast - 1) * 0.12, -0.85, 0.85), adj.contrast)

            local hsv = getCustomHSVFor(state.activeTab, getActiveWeaponKey(state.activeTab))[activeSlot]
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
            if not hexBox:IsFocused() then
                hexBox.Text = colorToHexString(cols[activeSlot])
            end
            applyCustomBtn.Text = "Áp dụng (" .. WEAPON_LABELS[state.activeTab] .. ")"
        end

        local function applyToneChangesForTab(skipListRender)
            local cat = state.activeTab
            local wKey = getActiveWeaponKey(cat)
            refreshCustomPreview()
            syncNativeFruitVFXColors(true)
            iconSystem.queueSync()
            local comp = getCompiledFor(cat, wKey)
            if cat == "Fruit" and wKey == "portal" and comp then
                syncPortalArenaIfPresent(comp)
            end
            local eqTool, eqCat = classifier.getEquippedWeaponAndCategory()
            local eqKey = eqTool and normalizeWeaponKey(eqTool.Name) or nil
            if state.lastCastCategory == cat and (not wKey or weaponCfg.lastCastKey[cat] == wKey or eqKey == wKey) then
                state.lastCastCompiled = comp
                if not comp then
                    state.activeUntil = 0
                end
            end
            if eqCat == cat and eqTool and comp and (not wKey or eqKey == wKey) then
                recolorToolVfx(eqTool, comp)
            end
            updateWeaponBarUI()
            if not skipListRender then
                renderList()
            end
        end

        local function applyCustomForCurrentTab(skipListRender)
            local cat = state.activeTab
            local wKey = getActiveWeaponKey(cat)
            local c1 = getSlotColor(cat, 1)
            local c2 = getSlotColor(cat, 2)
            local c3 = getSlotColor(cat, 3)
            local recentTheme = paletteStore.setRecent(cat, c1, c2, c3, true, wKey)
            setSelectedSkinFor(cat, wKey, recentTheme)
            if not skipListRender then
                paletteStore.saveState()
            end
            applyToneChangesForTab(skipListRender)
        end

        -- Throttle đồng bộ khi đang kéo slider (UI preview vẫn 60fps mượt)
        local function scheduleThrottledDragSync(isCustomColorDrag)
            local now = os.clock()
            local elapsed = now - lastDragSyncClock
            if elapsed >= CFG.DRAG_SYNC_INTERVAL then
                lastDragSyncClock = now
                if isCustomColorDrag then
                    applyCustomForCurrentTab(true)
                else
                    applyToneChangesForTab(true)
                end
            elseif not dragSyncScheduled then
                dragSyncScheduled = true
                task.delay(CFG.DRAG_SYNC_INTERVAL - elapsed, function()
                    dragSyncScheduled = false
                    if state.running then
                        lastDragSyncClock = os.clock()
                        if isCustomColorDrag then
                            local cur = getSelectedSkinFor(state.activeTab, getActiveWeaponKey(state.activeTab))
                            if cur and (cur.isCustom or cur.isRecentCustom) then
                                applyCustomForCurrentTab(true)
                            end
                        else
                            applyToneChangesForTab(true)
                        end
                    end
                end)
            end
        end

        for idx = 1, 3 do
            trackConn(slotButtons[idx].MouseButton1Click:Connect(function()
                activeSlot = idx
                refreshCustomPreview()
            end))
        end

        local function setEyedropState(st)
            eyedropArmed = st
            eyedropBtn.Text = st and "Chạm 3D..." or "Hút 3D"
            eyedropBtn.BackgroundColor3 = st and Color3.fromRGB(195, 130, 35) or Color3.fromRGB(48, 54, 70)
        end
        cancelEyedrop = function()
            if eyedropArmed then
                setEyedropState(false)
            end
        end

        trackConn(eyedropBtn.MouseButton1Click:Connect(function()
            setEyedropState(not eyedropArmed)
        end))

        uiHooks.eyedropHandler = function(screenPos)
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
                    getCustomHSVFor(state.activeTab, getActiveWeaponKey(state.activeTab))[activeSlot] = { h = h, s = s, v = v }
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
                getCustomHSVFor(state.activeTab, getActiveWeaponKey(state.activeTab))[activeSlot].s = math.clamp((pos.X - absPos.X) / math.max(1, absSize.X), 0, 1)
                getCustomHSVFor(state.activeTab, getActiveWeaponKey(state.activeTab))[activeSlot].v = math.clamp(1 - (pos.Y - absPos.Y) / math.max(1, absSize.Y), 0, 1)
            elseif dragMode == "hue" then
                local absPos = hueBar.AbsolutePosition
                local absSize = hueBar.AbsoluteSize
                getCustomHSVFor(state.activeTab, getActiveWeaponKey(state.activeTab))[activeSlot].h = math.clamp((pos.Y - absPos.Y) / math.max(1, absSize.Y), 0, 1)
            elseif dragMode == "bright" then
                local rx = math.clamp((pos.X - brightBar.AbsolutePosition.X) / math.max(1, brightBar.AbsoluteSize.X), 0, 1)
                getWeaponAdjustFor(state.activeTab, getActiveWeaponKey(state.activeTab)).brightness = -0.75 + rx * 1.50
                refreshCustomPreview()
                scheduleThrottledDragSync(false)
                return
            elseif dragMode == "contrast" then
                local rx = math.clamp((pos.X - contrastBar.AbsolutePosition.X) / math.max(1, contrastBar.AbsoluteSize.X), 0, 1)
                getWeaponAdjustFor(state.activeTab, getActiveWeaponKey(state.activeTab)).contrast = 0.40 + rx * 1.80
                refreshCustomPreview()
                scheduleThrottledDragSync(false)
                return
            else
                return
            end
            refreshCustomPreview()
            local cur = getSelectedSkinFor(state.activeTab, getActiveWeaponKey(state.activeTab))
            if cur and (cur.isCustom or cur.isRecentCustom) then
                scheduleThrottledDragSync(true)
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
            getWeaponAdjustFor(state.activeTab, getActiveWeaponKey(state.activeTab)).brightness = 0
            paletteStore.saveState()
            applyToneChangesForTab(false)
        end))
        trackConn(contrastLbl.MouseButton1Click:Connect(function()
            getWeaponAdjustFor(state.activeTab, getActiveWeaponKey(state.activeTab)).contrast = 1
            paletteStore.saveState()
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
                local cur = getSelectedSkinFor(state.activeTab, getActiveWeaponKey(state.activeTab))
                if endedMode == "bright" or endedMode == "contrast" then
                    paletteStore.saveState()
                    applyToneChangesForTab(false)
                elseif cur and (cur.isCustom or cur.isRecentCustom) then
                    applyCustomForCurrentTab(false)
                end
            end
        end))

        syncCustomPanelToTab = refreshCustomPreview

        local saveFeedbackSeq = 0
        trackConn(applyCustomBtn.MouseButton1Click:Connect(function()
            applyCustomForCurrentTab(false)
        end))
        trackConn(saveCustomBtn.MouseButton1Click:Connect(function()
            local c1 = getSlotColor(state.activeTab, 1)
            local c2 = getSlotColor(state.activeTab, 2)
            local c3 = getSlotColor(state.activeTab, 3)
            local savedTheme, wasUpdated = paletteStore.save(customNameBox.Text, c1, c2, c3)
            setSelectedSkinFor(state.activeTab, getActiveWeaponKey(state.activeTab), savedTheme)
            paletteStore.saveState()
            applyToneChangesForTab(false)
            customNameBox.Text = ""
            saveFeedbackSeq = saveFeedbackSeq + 1
            local mySeq = saveFeedbackSeq
            saveCustomBtn.Text = wasUpdated and "Đã cập nhật!" or "Đã lưu!"
            saveCustomBtn.BackgroundColor3 = Color3.fromRGB(38, 170, 128)
            task.delay(1.4, function()
                if state.running and saveFeedbackSeq == mySeq and saveCustomBtn and saveCustomBtn.Parent then
                    saveCustomBtn.Text = "Lưu màu"
                    saveCustomBtn.BackgroundColor3 = Color3.fromRGB(48, 148, 96)
                end
            end)
        end))
        local hexFlashSeq = 0
        local function flashHexBorder(col, dur)
            hexFlashSeq = hexFlashSeq + 1
            local mySeq = hexFlashSeq
            hexStroke.Color = col
            task.delay(dur or 0.6, function()
                if state.running and hexFlashSeq == mySeq and hexStroke and hexStroke.Parent then
                    hexStroke.Color = Color3.fromRGB(56, 64, 84)
                end
            end)
        end

        trackConn(hexBox.FocusLost:Connect(function()
            local parsed = parseHashHexInput(hexBox.Text)
            if not parsed then
                hexBox.Text = colorToHexString(getSlotColor(state.activeTab, activeSlot))
                flashHexBorder(Color3.fromRGB(220, 68, 72), 0.65)
                return
            end
            if #parsed == 3 then
                for i = 1, 3 do
                    local h, s, v = parsed[i]:ToHSV()
                    getCustomHSVFor(state.activeTab, getActiveWeaponKey(state.activeTab))[i] = { h = h, s = s, v = v }
                end
            else
                local h, s, v = parsed[1]:ToHSV()
                getCustomHSVFor(state.activeTab, getActiveWeaponKey(state.activeTab))[activeSlot] = { h = h, s = s, v = v }
            end
            flashHexBorder(Color3.fromRGB(58, 196, 122), 0.45)
            refreshCustomPreview()
            local cur = getSelectedSkinFor(state.activeTab, getActiveWeaponKey(state.activeTab))
            if cur and (cur.isCustom or cur.isRecentCustom) then
                applyCustomForCurrentTab(false)
            end
        end))

        local copyFeedbackSeq = 0
        trackConn(copyHexBtn.MouseButton1Click:Connect(function()
            local triple = colorToHexString(getSlotColor(state.activeTab, 1))
                .. ", " .. colorToHexString(getSlotColor(state.activeTab, 2))
                .. ", " .. colorToHexString(getSlotColor(state.activeTab, 3))
            local _env = getfenv()
            local _setclip = rawget(_env, "setclipboard")
            local _toclip = rawget(_env, "toclipboard")
            local clipFn = (type(_setclip) == "function" and _setclip)
                or (type(_toclip) == "function" and _toclip)
                or nil
            local copied = false
            if clipFn then
                copied = pcall(clipFn, triple)
            end
            if not copied then
                hexBox.Text = triple
            end
            copyFeedbackSeq = copyFeedbackSeq + 1
            local mySeq = copyFeedbackSeq
            copyHexBtn.Text = copied and "Đã chép" or "Đã điền"
            copyHexBtn.BackgroundColor3 = Color3.fromRGB(42, 152, 104)
            task.delay(1.2, function()
                if state.running and copyFeedbackSeq == mySeq and copyHexBtn and copyHexBtn.Parent then
                    copyHexBtn.Text = "Copy 3"
                    copyHexBtn.BackgroundColor3 = Color3.fromRGB(48, 56, 76)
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
    lightingPanel.Position = UDim2.fromOffset(0, 616)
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
            autoBtn.BackgroundColor3 = (state.lightingMode == "auto") and Color3.fromRGB(64, 108, 198) or Color3.fromRGB(40, 44, 58)
            dayBtn.BackgroundColor3 = (state.lightingMode == "day") and Color3.fromRGB(215, 148, 36) or Color3.fromRGB(40, 44, 58)
            nightBtn.BackgroundColor3 = (state.lightingMode == "night") and Color3.fromRGB(92, 66, 168) or Color3.fromRGB(40, 44, 58)
            brightModeBtn.BackgroundColor3 = state.alwaysBrightLighting and Color3.fromRGB(46, 162, 104) or Color3.fromRGB(48, 52, 66)
            brightModeBtn.Text = state.alwaysBrightLighting and "Sáng: BẬT" or "Luôn Sáng"

            local dispHour = (state.lightingMode == "auto" and not state.alwaysBrightLighting) and Lighting.ClockTime
                or (state.lightingMode == "auto" and state.alwaysBrightLighting and 14 or state.lightingClockTime)
            timeKnob.Position = UDim2.fromScale(math.clamp(dispHour / 24, 0, 1), 0.5)

            local modeTxt = (state.lightingMode == "auto") and "Mặc định" or ("Giờ: " .. formatClock(dispHour))
            if state.alwaysBrightLighting then
                modeTxt = modeTxt .. " · Luôn Sáng"
            end
            lightStatus.Text = modeTxt
        end

        trackConn(autoBtn.MouseButton1Click:Connect(function()
            state.lightingMode = "auto"
            state.alwaysBrightLighting = false
            lightingCtl.restore()
            refreshLightingUI()
        end))
        trackConn(dayBtn.MouseButton1Click:Connect(function()
            state.lightingMode = "day"
            state.lightingClockTime = 14
            lightingCtl.apply()
            refreshLightingUI()
        end))
        trackConn(nightBtn.MouseButton1Click:Connect(function()
            state.lightingMode = "night"
            state.lightingClockTime = 0
            lightingCtl.apply()
            refreshLightingUI()
        end))
        trackConn(brightModeBtn.MouseButton1Click:Connect(function()
            state.alwaysBrightLighting = not state.alwaysBrightLighting
            if state.alwaysBrightLighting and state.lightingMode == "auto" then
                state.lightingClockTime = 14
            end
            if not state.alwaysBrightLighting and state.lightingMode == "auto" then
                lightingCtl.restore()
            else
                lightingCtl.apply()
            end
            refreshLightingUI()
        end))

        local timeDragging = false
        local function updateTimeFromPointer(pos)
            local rx = math.clamp((pos.X - timeBar.AbsolutePosition.X) / math.max(1, timeBar.AbsoluteSize.X), 0, 1)
            state.lightingMode = "custom"
            state.lightingClockTime = math.floor(rx * 24 * 4 + 0.5) / 4
            lightingCtl.apply()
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
            if state.running and state.lightingMode == "auto" and not state.alwaysBrightLighting then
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
    impactBtn.Size = UDim2.new(0.25, -4, 1, 0)
    impactBtn.Position = UDim2.fromScale(0, 0)
    impactBtn.BackgroundColor3 = Color3.fromRGB(46, 138, 87)
    impactBtn.BorderSizePixel = 0
    impactBtn.Font = Enum.Font.GothamBold
    impactBtn.TextSize = 12
    impactBtn.TextColor3 = Color3.new(1, 1, 1)
    impactBtn.Text = "Hiệu ứng: BẬT"
    Instance.new("UICorner", impactBtn).CornerRadius = UDim.new(0, 7)

    local texBtn = Instance.new("TextButton", footer)
    texBtn.Size = UDim2.new(0.25, -4, 1, 0)
    texBtn.Position = UDim2.new(0.25, 1, 0, 0)
    texBtn.BackgroundColor3 = state.stripPartTextures and Color3.fromRGB(64, 102, 185) or Color3.fromRGB(80, 84, 98)
    texBtn.BorderSizePixel = 0
    texBtn.Font = Enum.Font.GothamBold
    texBtn.TextSize = 12
    texBtn.TextColor3 = Color3.new(1, 1, 1)
    texBtn.Text = state.stripPartTextures and "Xóa Tex: BẬT" or "Xóa Tex: TẮT"
    Instance.new("UICorner", texBtn).CornerRadius = UDim.new(0, 7)

    local iconBtn = Instance.new("TextButton", footer)
    iconBtn.Size = UDim2.new(0.25, -4, 1, 0)
    iconBtn.Position = UDim2.new(0.50, 2, 0, 0)
    iconBtn.BackgroundColor3 = Color3.fromRGB(142, 74, 194)
    iconBtn.BorderSizePixel = 0
    iconBtn.Font = Enum.Font.GothamBold
    iconBtn.TextSize = 12
    iconBtn.TextColor3 = Color3.new(1, 1, 1)
    iconBtn.Text = "Màu Icon: BẬT"
    Instance.new("UICorner", iconBtn).CornerRadius = UDim.new(0, 7)

    local transformBtn = Instance.new("TextButton", footer)
    transformBtn.Size = UDim2.new(0.25, -4, 1, 0)
    transformBtn.Position = UDim2.new(0.75, 3, 0, 0)
    transformBtn.BackgroundColor3 = state.transformColorEnabled and Color3.fromRGB(204, 118, 38) or Color3.fromRGB(80, 84, 98)
    transformBtn.BorderSizePixel = 0
    transformBtn.Font = Enum.Font.GothamBold
    transformBtn.TextSize = 12
    transformBtn.TextColor3 = Color3.new(1, 1, 1)
    transformBtn.Text = state.transformColorEnabled and "Biến hình: BẬT" or "Biến hình: TẮT"
    Instance.new("UICorner", transformBtn).CornerRadius = UDim.new(0, 7)

    trackConn(impactBtn.MouseButton1Click:Connect(function()
        state.impactDetailsEnabled = not state.impactDetailsEnabled
        impactBtn.Text = state.impactDetailsEnabled and "Hiệu ứng: BẬT" or "Hiệu ứng: TẮT"
        impactBtn.BackgroundColor3 = state.impactDetailsEnabled and Color3.fromRGB(46, 138, 87) or Color3.fromRGB(110, 60, 60)
    end))

    trackConn(texBtn.MouseButton1Click:Connect(function()
        state.stripPartTextures = not state.stripPartTextures
        texBtn.Text = state.stripPartTextures and "Xóa Tex: BẬT" or "Xóa Tex: TẮT"
        texBtn.BackgroundColor3 = state.stripPartTextures and Color3.fromRGB(64, 102, 185) or Color3.fromRGB(80, 84, 98)
        syncNativeFruitVFXColors(true)
    end))

    trackConn(iconBtn.MouseButton1Click:Connect(function()
        state.iconColorEnabled = not state.iconColorEnabled
        iconBtn.Text = state.iconColorEnabled and "Màu Icon: BẬT" or "Màu Icon: TẮT"
        iconBtn.BackgroundColor3 = state.iconColorEnabled and Color3.fromRGB(142, 74, 194) or Color3.fromRGB(80, 84, 98)
        iconSystem.queueSync()
    end))

    trackConn(transformBtn.MouseButton1Click:Connect(function()
        state.transformColorEnabled = not state.transformColorEnabled
        transformBtn.Text = state.transformColorEnabled and "Biến hình: BẬT" or "Biến hình: TẮT"
        transformBtn.BackgroundColor3 = state.transformColorEnabled and Color3.fromRGB(204, 118, 38) or Color3.fromRGB(80, 84, 98)
        if fxOwner.syncLocalTransformModels then
            fxOwner.syncLocalTransformModels()
        end
    end))

    local minimized = false
    trackConn(minBtn.MouseButton1Click:Connect(function()
        minimized = not minimized
        body.Visible = not minimized
        mainFrame.Size = minimized and UDim2.fromOffset(430, 38) or UDim2.fromOffset(430, 796)
        minBtn.Text = minimized and "+" or "-"
    end))

    local function destroyAll()
        state.running = false
        state.pooledWatchUntil = 0
        _G.__ModSkinSyncBeforeEmit = nil
        _G.__ModSkinFilterTween = nil
        uiHooks.eyedropHandler = nil
        uiHooks.onUiToggleHidden = nil
        pcall(lightingCtl.restore)
        selectedSkins.Sword = nil
        selectedSkins.Gun = nil
        selectedSkins.Fruit = nil
        selectedSkins.Melee = nil
        selectedSkins.Race = nil
        for _, tbl in pairs(weaponCfg.selected) do
            table.clear(tbl)
        end
        if fxOwner.cleanup then
            pcall(fxOwner.cleanup)
        end
        syncNativeFruitVFXColors(true)
        pcall(iconSystem.syncAll)
        pcall(iconSystem.cleanup)
        pcall(sweepMgr.cleanup)

        for k, conn in pairs(connRefs) do
            if typeof(conn) == "RBXScriptConnection" or (type(conn) == "userdata") then
                pcall(function()
                    conn:Disconnect()
                end)
            end
            connRefs[k] = nil
        end
        for i = 1, #connections do
            pcall(function()
                connections[i]:Disconnect()
            end)
        end
        table.clear(connections)
        table.clear(pooledParts)
        table.clear(pooledPartOwnerCat)
        table.clear(instColorRole)
        table.clear(origFxBrightness)
        table.clear(origFxLightEmission)
        table.clear(origCCBrightness)
        if screenGui and screenGui.Parent then
            screenGui:Destroy()
        end
    end

    trackConn(closeBtn.MouseButton1Click:Connect(destroyAll))
    _G.__ModSkinCleanup = function()
        _G.__ModSkinSyncBeforeEmit = nil
        _G.__ModSkinFilterTween = nil
        destroyAll()
    end

    -- Dọn dẹp cache & kết nối định kỳ mỗi 8 giây để đánh lâu không bị đầy cache / kẹt kết nối / suy giảm nhận diện
    task.spawn(function()
        while state.running do
            task.wait(8)
            if not state.running then
                break
            end
            if fxOwner.pruneDeadLocks then
                pcall(fxOwner.pruneDeadLocks)
            end
            if fxOwner.pruneStaleCaches then
                pcall(fxOwner.pruneStaleCaches)
            end
            for hi = #activeFocalHighlights, 1, -1 do
                local hl = activeFocalHighlights[hi]
                if not (hl and hl.Parent and hl.Parent.Parent) then
                    if hl then
                        pcall(hl.Destroy, hl)
                    end
                    table.remove(activeFocalHighlights, hi)
                end
            end
            if state.pendingDeferChecks > 400 then
                state.pendingDeferChecks = 0
            end
        end
    end)

    do
        local eqTool, eqCat = classifier.getEquippedWeaponAndCategory()
        if eqTool and eqCat then
            local ek = registerWeaponDisplay(eqCat, eqTool.Name)
            if ek ~= "" then
                weaponCfg.activeKey[eqCat] = ek
            end
        end
        local rk, rRaw = getLocalPlayerRaceKey()
        if rk then
            registerWeaponDisplay("Race", rRaw or rk)
            if not weaponCfg.activeKey.Race then
                weaponCfg.activeKey.Race = rk
            end
        end
    end
    updateTabStyles()
    updateWeaponBarUI()
    renderList()
end

syncNativeFruitVFXColors(false)
iconSystem.queueSync()
createUI()
