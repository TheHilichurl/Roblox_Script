--!nocheck
-- ============================================================================
-- STANDALONE HEADLESS AUTO FARM GIFT BOX (WINTER2026 / CHRISTMAS2026)
-- Pure Gift Box Only | Zero UI | Auto-Start | Never Stops | Default Melee
-- 4x Damage Transmission Speed (2x faster than 0.0625s) | Max 2 Targets
-- Permanent Noclip (Hover-Safe) | Default 30 FPS Cap
-- Stop manually anytime via: _G.StopAutoCandyHeadless()
-- ============================================================================

do
    local env = (type(getgenv) == "function" and getgenv()) or _G
    if type(env.StopAutoCandyHeadless) == "function" then
        pcall(env.StopAutoCandyHeadless)
        task.wait(0.15)
    elseif type(_G.StopAutoCandyHeadless) == "function" then
        pcall(_G.StopAutoCandyHeadless)
        task.wait(0.15)
    end
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local VirtualUser = game:GetService("VirtualUser")

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
    task.wait()
    LocalPlayer = Players.LocalPlayer
end

-- ============================================================================
-- FIXED HEADLESS CONSTANTS (NO SETTINGS MENU REQUIRED)
-- ============================================================================
local CONFIG = {
    FPS_CAP = 60,                   -- Lock FPS to 30 by default
    NOCLIP_PERMANENT = true,        -- Always-on permanent noclip + anti-fall hover
    FLY_SPEED = 300,
    COMBAT_HEIGHT = 18,
    MAX_TARGETS = 2,                -- Maximum simultaneous targets per attack
    MELEE_HIT_INTERVAL = 0.02,     -- 4x+ speed (every frame at 30fps; ~30-35 hits/sec)
    BOX_HIT_INTERVAL = 0.02,       -- 4x+ box hit cadence (every frame at 30fps, zero jitter skip)
    BOX_DUAL_RANGE = 28,            -- Break up to 2 nearby GiftBoxes simultaneously
    THIEF_ENGAGE_RANGE = 140,       -- Immediately clear GiftBox Thieves near broken boxes
    THIEF_PULL_RANGE = 95,          -- Pull 2nd thief next to primary so both register cleanly
    SPILL_CLAIM_RANGE = 65,         -- Instant-claim Candy/Holiday spills dropped by boxes/thieves
    STATUS_LOG_SEC = 20,
}

local NORTH_POLE_FALLBACK = Vector3.new(-1132, 46, -14500)

local PREFERRED_HIT_PARTS = {
    "LeftHand", "RightHand", "Left Arm", "Right Arm",
    "UpperTorso", "Torso", "HumanoidRootPart", "Head",
    "LowerTorso", "LeftLowerArm", "RightLowerArm",
}

-- Apply default 30 FPS cap immediately
do
    local env = (type(getgenv) == "function" and getgenv()) or _G
    local setfps = rawget(env, "setfpscap") or rawget(_G, "setfpscap")
    if type(setfps) == "function" then
        pcall(setfps, CONFIG.FPS_CAP)
    end
end

-- ============================================================================
-- RUNTIME STATE & CONNECTION MANAGEMENT
-- ============================================================================
local _running = true
local _conns = {}
local _charParts = {}
local _respawnUntil = 0
local _lastBusoCheck = 0
local _lastMeleeHitAt = 0
local _lastBoxHitAt = 0
local _lastSleighCall = 0
local _sleighPendingUntil = 0
local _boxSkipUntil = setmetatable({}, { __mode = "k" })
local _boxPartCache = setmetatable({}, { __mode = "k" })
local _mobRootCache = setmetatable({}, { __mode = "k" })
local _mobHitPartCache = setmetatable({}, { __mode = "k" })
local _lastSpillScanAt = 0
local _lastBoxScanAt = 0
local _cachedPrimaryBox = nil
local _cachedPrimaryPart = nil
local _cachedAliveBoxes = 0
local _reusableBoxList = {}
local _reusableBoxPool = {}
local _reusableThiefSort = {}
local _reusableThiefPool = {}
local _reusableThieves = {}
local _reusableValidMobs = {}
local _reusablePairExtras = {}
local _reusableExtraHits = {}
local _reusableExtraPool = {}
local _reusableAdded = {}
local _statusText = "Booting"
local _lastLogAt = 0
local _lastLoggedStatus = ""
local _flyTarget = nil
local _flySpeed = CONFIG.FLY_SPEED
local _flyActive = false
local _cachedRegAtk = nil
local _cachedRegHit = nil

local function trackConn(key, conn)
    local old = _conns[key]
    if old then
        pcall(function() old:Disconnect() end)
        pcall(function() task.cancel(old) end)
    end
    _conns[key] = conn
end

local function setStatus(txt)
    _statusText = tostring(txt or "Running")
end

-- ============================================================================
-- PERMANENT NOCLIP (30 FPS) & HOVER-SAFE FLIGHT ENGINE
-- ============================================================================
local function applyNoclipNow()
    for i = 1, #_charParts do
        local p = _charParts[i]
        if p and p.Parent and p.CanCollide then
            p.CanCollide = false
        end
    end
end

local function refreshCharParts(char)
    table.clear(_charParts)
    if not char then return end
    for _, d in ipairs(char:GetDescendants()) do
        if d:IsA("BasePart") then
            table.insert(_charParts, d)
            if CONFIG.NOCLIP_PERMANENT then
                d.CanCollide = false
            end
        end
    end
end

local function bindCharacter(char)
    refreshCharParts(char)
    trackConn("charDescAdded", char.DescendantAdded:Connect(function(d)
        if d:IsA("BasePart") then
            table.insert(_charParts, d)
            if CONFIG.NOCLIP_PERMANENT then
                d.CanCollide = false
            end
        end
    end))
    local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 10)
    if hum then
        trackConn("charDied", hum.Died:Connect(function()
            _respawnUntil = os.clock() + 4.5
            _flyActive = false
            _flyTarget = nil
        end))
    end
end

if LocalPlayer.Character then
    bindCharacter(LocalPlayer.Character)
end
trackConn("charAdded", LocalPlayer.CharacterAdded:Connect(function(newChar)
    _respawnUntil = os.clock() + 2.5
    _flyActive = false
    _flyTarget = nil
    bindCharacter(newChar)
end))

local function cleanupFlightMovers(root)
    if not root or not root.Parent then return end
    for _, name in ipairs({ "_CandyLV", "_CandyAO", "_CandyAtt" }) do
        local obj = root:FindFirstChild(name)
        if obj then pcall(function() obj:Destroy() end) end
    end
end

-- Hover in place without removing anti-fall LinearVelocity (safe with permanent noclip)
local function hoverStop()
    _flyActive = false
    _flyTarget = nil
    local char = LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if root and root:IsA("BasePart") then
        local lv = root:FindFirstChild("_CandyLV")
        if lv and lv:IsA("LinearVelocity") then
            lv.VectorVelocity = Vector3.zero
        end
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
    end
end

-- Release flight movers completely (only used during Sleigh ride or manual stop)
local function releaseFlightMovers()
    _flyActive = false
    _flyTarget = nil
    local char = LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if root and root:IsA("BasePart") then
        cleanupFlightMovers(root)
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
    end
end

local function flyTo(pos, speed)
    _flyTarget = pos
    _flySpeed = speed or CONFIG.FLY_SPEED
    _flyActive = true
end

-- Permanent Noclip loop (runs every Stepped frame; naturally 30 Hz at 30 FPS cap)
trackConn("noclipStepped", RunService.Stepped:Connect(function()
    if not _running or not CONFIG.NOCLIP_PERMANENT then return end
    applyNoclipNow()
end))

-- Flight & anti-fall hover Heartbeat loop
trackConn("flightHeartbeat", RunService.Heartbeat:Connect(function()
    if not _running then return end
    if os.clock() < _respawnUntil then return end
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not (char and hum and hum.Health > 0 and root and root:IsA("BasePart")) then
        return
    end

    -- Yield cleanly if Christmas Sleigh cutscene holds movement lock
    local moveLock = tonumber(char:GetAttribute("DisableMovement")) or 0
    if moveLock > 0 then
        cleanupFlightMovers(root)
        return
    end

    if hum.Sit then hum.Sit = false end

    local att = root:FindFirstChild("_CandyAtt")
    if not att then
        att = Instance.new("Attachment")
        att.Name = "_CandyAtt"
        att.Parent = root
    end

    local lv = root:FindFirstChild("_CandyLV")
    if not lv then
        lv = Instance.new("LinearVelocity")
        lv.Name = "_CandyLV"
        lv.Attachment0 = att
        lv.MaxForce = math.huge
        lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
        lv.RelativeTo = Enum.ActuatorRelativeTo.World
        lv.Parent = root
    end

    local ao = root:FindFirstChild("_CandyAO")
    if not ao then
        ao = Instance.new("AlignOrientation")
        ao.Name = "_CandyAO"
        ao.Attachment0 = att
        ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
        ao.MaxTorque = math.huge
        ao.Responsiveness = 120
        ao.Parent = root
    end

    if _flyActive and _flyTarget then
        local diff = _flyTarget - root.Position
        local dist = diff.Magnitude
        if dist <= 2.5 then
            lv.VectorVelocity = Vector3.zero
            root.CFrame = CFrame.new(_flyTarget) * root.CFrame.Rotation
        elseif dist <= 16 then
            lv.VectorVelocity = diff.Unit * math.min(_flySpeed, math.max(32, dist * 12))
        else
            lv.VectorVelocity = diff.Unit * _flySpeed
        end
    else
        -- Keep zero-velocity hover active so permanent noclip never drops player through floor
        lv.VectorVelocity = Vector3.zero
        root.AssemblyLinearVelocity = Vector3.zero
    end
    ao.CFrame = CFrame.new(root.Position, root.Position + Vector3.new(0, 0, -1))
end))

-- Anti-AFK (never kicks for idle)
trackConn("antiAfkIdled", LocalPlayer.Idled:Connect(function()
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton2(Vector2.new(0, 0))
    end)
end))

-- ============================================================================
-- MELEE EQUIP, BUSO HAKI & 4X SPEED MAX-2-TARGET COMBAT ENGINE
-- ============================================================================
local function getNetCombatRemotes()
    if _cachedRegAtk and _cachedRegAtk.Parent and _cachedRegHit and _cachedRegHit.Parent then
        return _cachedRegAtk, _cachedRegHit
    end
    local mods = ReplicatedStorage:FindFirstChild("Modules")
    local net = mods and mods:FindFirstChild("Net")
    if net then
        local a = net:FindFirstChild("RE/RegisterAttack")
        local h = net:FindFirstChild("RE/RegisterHit")
        if a and a:IsA("RemoteEvent") then _cachedRegAtk = a end
        if h and h:IsA("RemoteEvent") then _cachedRegHit = h end
    end
    return _cachedRegAtk, _cachedRegHit
end

local function isMeleeTool(tool)
    if not (tool and tool:IsA("Tool")) then return false end
    local tt = tool.ToolTip
    if type(tt) == "string" and tt:lower() == "melee" then
        return true
    end
    local wt = tool:GetAttribute("WeaponType")
    if type(wt) == "string" and wt:lower() == "melee" then
        return true
    end
    return false
end

local function equipMelee()
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not (char and hum and hum.Health > 0) then return nil end

    local equipped = char:FindFirstChildOfClass("Tool")
    if isMeleeTool(equipped) then
        return equipped
    end

    local bp = LocalPlayer:FindFirstChild("Backpack")
    if bp then
        for _, t in ipairs(bp:GetChildren()) do
            if isMeleeTool(t) then
                pcall(function() hum:EquipTool(t) end)
                return t
            end
        end
    end
    return equipped
end

local function ensureBuso()
    local now = os.clock()
    if now - _lastBusoCheck < 6.0 then return end
    _lastBusoCheck = now
    local char = LocalPlayer.Character
    if not char or char:FindFirstChild("HasBuso") then return end
    local rem = ReplicatedStorage:FindFirstChild("Remotes")
    local commF = rem and rem:FindFirstChild("CommF_")
    if commF and commF:IsA("RemoteFunction") then
        task.spawn(function()
            pcall(function() commF:InvokeServer("Buso") end)
        end)
    end
end

local function getEnemyRoot(model)
    if not (model and model:IsA("Model") and model.Parent) then return nil end
    local cached = _mobRootCache[model]
    if cached and cached.Parent == model then
        return cached
    end
    local hrp = model:FindFirstChild("HumanoidRootPart")
    if hrp and hrp:IsA("BasePart") then
        _mobRootCache[model] = hrp
        return hrp
    end
    local p = (model.PrimaryPart and model.PrimaryPart:IsA("BasePart") and model.PrimaryPart)
        or model:FindFirstChildWhichIsA("BasePart")
    if p then
        _mobRootCache[model] = p
    end
    return p
end

local function getEnemyHitPart(model)
    if not (model and model:IsA("Model") and model.Parent) then return nil end
    local cached = _mobHitPartCache[model]
    if cached and cached.Parent == model then
        return cached
    end
    for _, name in ipairs(PREFERRED_HIT_PARTS) do
        local p = model:FindFirstChild(name)
        if p and p:IsA("BasePart") then
            _mobHitPartCache[model] = p
            return p
        end
    end
    local root = getEnemyRoot(model)
    if root then
        _mobHitPartCache[model] = root
    end
    return root
end

local function isEnemyAlive(model)
    if not (model and model:IsA("Model") and model.Parent) then return false end
    if model:GetAttribute("Dead") == true or model:FindFirstChild("Dead") then return false end
    local hum = model:FindFirstChildOfClass("Humanoid")
    if not hum or hum.Health <= 0 then return false end
    local attrHp = model:GetAttribute("Health")
    if typeof(attrHp) == "number" and attrHp <= 0 then return false end
    return getEnemyRoot(model) ~= nil
end

-- 4x Speed Melee Attack strictly capped at MAX_TARGETS = 2 simultaneous targets
local function attackMeleeFast2(primaryMob, extraMobs)
    if os.clock() < _respawnUntil then return false end
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not (char and hum and hum.Health > 0 and not hum.Sit) then return false end

    local busyVal = char:FindFirstChild("Busy")
    if busyVal and busyVal:IsA("BoolValue") and busyVal.Value then return false end
    local stunVal = char:FindFirstChild("Stun")
    if stunVal and stunVal:IsA("ValueBase") and (tonumber(stunVal.Value) or 0) > 0 then return false end

    local now = os.clock()
    if now - _lastMeleeHitAt < CONFIG.MELEE_HIT_INTERVAL then
        return false
    end
    _lastMeleeHitAt = now

    ensureBuso()
    local tool = equipMelee()
    local primaryPart = getEnemyHitPart(primaryMob)
    if not primaryPart then return false end

    -- Strictly cap total simultaneous targets to CONFIG.MAX_TARGETS (primary + 1 extra = 2 max)
    table.clear(_reusableExtraHits)
    table.clear(_reusableAdded)
    _reusableAdded[primaryMob] = true
    if type(extraMobs) == "table" then
        for _, mob in ipairs(extraMobs) do
            if (1 + #_reusableExtraHits) >= CONFIG.MAX_TARGETS then
                break
            end
            if mob and not _reusableAdded[mob] and isEnemyAlive(mob) then
                local part = getEnemyHitPart(mob)
                if part then
                    _reusableAdded[mob] = true
                    local slotIdx = #_reusableExtraHits + 1
                    local slot = _reusableExtraPool[slotIdx]
                    if not slot then
                        slot = { nil, nil }
                        _reusableExtraPool[slotIdx] = slot
                    end
                    slot[1] = mob
                    slot[2] = part
                    _reusableExtraHits[slotIdx] = slot
                end
            end
        end
    end

    if tool then
        pcall(function() tool:Activate() end)
    end
    local regAtk, regHit = getNetCombatRemotes()
    if regAtk and regHit then
        pcall(function() regAtk:FireServer(0) end)
        pcall(function() regHit:FireServer(primaryPart, _reusableExtraHits) end)
        return true
    end
    return false
end

-- Pull up to 1 extra mob toward primary target so both stay in melee range
local function engageUpToTwoMobs(mobsList)
    table.clear(_reusableValidMobs)
    for _, m in ipairs(mobsList) do
        if isEnemyAlive(m) then
            table.insert(_reusableValidMobs, m)
        end
    end
    if #_reusableValidMobs == 0 then return false end

    local primary = _reusableValidMobs[1]
    local pRoot = getEnemyRoot(primary)
    if not pRoot then return false end

    table.clear(_reusablePairExtras)
    if #_reusableValidMobs >= 2 then
        local second = _reusableValidMobs[2]
        local sRoot = getEnemyRoot(second)
        if sRoot and (sRoot.Position - pRoot.Position).Magnitude <= CONFIG.THIEF_PULL_RANGE then
            pcall(function()
                if (sRoot.Position - pRoot.Position).Magnitude > 6 then
                    sRoot.CFrame = pRoot.CFrame * CFrame.new(3, 0, 0)
                    sRoot.AssemblyLinearVelocity = Vector3.zero
                end
            end)
            table.insert(_reusablePairExtras, second)
        end
    end

    flyTo(pRoot.Position + Vector3.new(0, CONFIG.COMBAT_HEIGHT, 0), CONFIG.FLY_SPEED)
    attackMeleeFast2(primary, _reusablePairExtras)
    return true
end

-- ============================================================================
-- GIFT BOX, SPILL & TELEMETRY HELPERS
-- ============================================================================
local function getNorthPolePosition()
    local pad = workspace:FindFirstChild("PresentPad")
    if pad and pad:IsA("BasePart") then
        return pad.Position
    end
    local wo = workspace:FindFirstChild("_WorldOrigin")
    local locs = wo and wo:FindFirstChild("Locations")
    local np = locs and locs:FindFirstChild("North Pole")
    if np and np:IsA("BasePart") then
        return np.Position
    end
    return NORTH_POLE_FALLBACK
end

local function trySleighShortcut(root, destPos, statusLabel)
    local dist = (root.Position - destPos).Magnitude
    setStatus(statusLabel .. " (" .. tostring(math.floor(dist)) .. "m)")
    if dist > 2500 and (os.clock() - _lastSleighCall >= 25) then
        local rem = ReplicatedStorage:FindFirstChild("Remotes")
        local sleighEv = rem and rem:FindFirstChild("ChristmasSleigh")
        if sleighEv and sleighEv:IsA("RemoteEvent") then
            _lastSleighCall = os.clock()
            _sleighPendingUntil = os.clock() + 3.0
            releaseFlightMovers()
            pcall(function() sleighEv:FireServer("Call") end)
            return true
        end
    end
    flyTo(destPos, CONFIG.FLY_SPEED)
    return false
end

local function getLiveCandyCounts()
    local out = { Candy = 0, Stockings = 0, Ornaments = 0 }
    pcall(function()
        local irsMod = ReplicatedStorage:FindFirstChild("ItemReplicationService")
        local icMod = ReplicatedStorage:FindFirstChild("ItemConfig")
        if not (irsMod and icMod) then return end
        local IRS = require(irsMod)
        local IC = require(icMod)
        local qKey = IRS.KEYS and IRS.KEYS.QUANTITY
        if not qKey then return end
        for _, entry in ipairs(IRS:GetItems(qKey) or {}) do
            if entry and entry.ItemId then
                local okM, matched = pcall(function() return IC.match(entry.ItemId):unwrap() end)
                if okM and matched and matched.Index and matched.Index.StorageKey then
                    local sk = matched.Index.StorageKey
                    local qty = tonumber(IRS:ReadItem(qKey, entry.ItemId, entry.NetworkedUID)) or 0
                    if sk == "Candy" then
                        out.Candy = qty
                    elseif sk == "Christmas Stocking" then
                        out.Stockings = qty
                    elseif sk == "Christmas Ornament" then
                        out.Ornaments = qty
                    end
                end
            end
        end
    end)
    return out
end

local function findNearbySpill(myPos)
    local myUid = LocalPlayer.UserId
    local bestFolder, bestId, bestPos, bestDist = nil, nil, nil, CONFIG.SPILL_CLAIM_RANGE
    for _, tag in ipairs({ "HolidayRewardSpill", "HalloweenCandySpill" }) do
        for _, folder in ipairs(CollectionService:GetTagged(tag)) do
            if folder and folder.Parent then
                local owner = folder:GetAttribute("SpillOwner")
                if owner == nil or owner == myUid then
                    for attrName, val in pairs(folder:GetAttributes()) do
                        local idStr = tostring(attrName):match("^SpillDrop_(%d+)$")
                        if idStr and typeof(val) == "string" then
                            local xStr, yStr, zStr = val:match("^([^,]+),([^,]+),([^,]+)")
                            local x, y, z = tonumber(xStr), tonumber(yStr), tonumber(zStr)
                            if x and y and z then
                                local pos = Vector3.new(x, y, z)
                                local d = (pos - myPos).Magnitude
                                if d < bestDist then
                                    bestDist = d
                                    bestFolder = folder
                                    bestId = tonumber(idStr)
                                    bestPos = pos
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return bestFolder, bestId, bestPos, bestDist
end

local function getGiftBoxInfo(box)
    if not (box and box.Parent) then return nil, nil end
    local cached = _boxPartCache[box]
    if cached and cached.Parent then
        return cached, cached.Position
    end
    local body = box:FindFirstChild("BoxBody", true)
    local lid = box:FindFirstChild("BoxLid", true)
    local hitPart = (body and body:IsA("BasePart") and body)
        or (lid and lid:IsA("BasePart") and lid)
    if not hitPart then
        for _, d in ipairs(box:GetDescendants()) do
            if d:IsA("BasePart") and d.CanQuery and d.Name ~= "Core" and d.Name ~= "RootPart" and d.Name ~= "Glints" then
                hitPart = d
                break
            end
        end
    end
    local core = hitPart or box.PrimaryPart or box:FindFirstChildWhichIsA("BasePart", true)
    if core and core:IsA("BasePart") then
        local resolved = hitPart or core
        _boxPartCache[box] = resolved
        return resolved, core.Position
    end
    return nil, nil
end

local function boxDistSort(a, b)
    return a.Dist < b.Dist
end

local function findNearestGiftBoxes(myPos)
    local folder = workspace:FindFirstChild("ChristmasGiftBoxes")
    table.clear(_reusableBoxList)
    if not folder then return _reusableBoxList, 0 end
    local now = os.clock()
    local aliveCount = 0
    local idx = 0
    for _, box in ipairs(folder:GetChildren()) do
        if box:IsA("Model") and box.Parent and box:GetAttribute("GiftBoxState") ~= "Broken" then
            aliveCount += 1
            local skipUntil = _boxSkipUntil[box]
            if skipUntil and now >= skipUntil then
                _boxSkipUntil[box] = nil
                skipUntil = nil
            end
            if not skipUntil then
                local hitPart, pos = getGiftBoxInfo(box)
                if hitPart and pos then
                    idx += 1
                    local slot = _reusableBoxPool[idx]
                    if not slot then
                        slot = {}
                        _reusableBoxPool[idx] = slot
                    end
                    slot.Box = box
                    slot.HitPart = hitPart
                    slot.Pos = pos
                    slot.Dist = (pos - myPos).Magnitude
                    _reusableBoxList[idx] = slot
                end
            end
        end
    end
    if idx > 1 then
        table.sort(_reusableBoxList, boxDistSort)
    end
    return _reusableBoxList, aliveCount
end

local function findGiftMobsSorted(myPos, maxRange)
    table.clear(_reusableThiefSort)
    table.clear(_reusableThieves)
    local limit = maxRange or CONFIG.THIEF_ENGAGE_RANGE
    local idx = 0
    for _, inst in ipairs(CollectionService:GetTagged("ChristmasGiftMob")) do
        if isEnemyAlive(inst) then
            local r = getEnemyRoot(inst)
            if r then
                local d = (r.Position - myPos).Magnitude
                if d <= limit then
                    idx += 1
                    local slot = _reusableThiefPool[idx]
                    if not slot then
                        slot = {}
                        _reusableThiefPool[idx] = slot
                    end
                    slot.Model = inst
                    slot.Dist = d
                    _reusableThiefSort[idx] = slot
                end
            end
        end
    end
    if idx > 1 then
        table.sort(_reusableThiefSort, boxDistSort)
    end
    for i = 1, idx do
        _reusableThieves[i] = _reusableThiefSort[i].Model
    end
    return _reusableThieves
end

-- ============================================================================
-- PURE GIFT BOX LOOP (FLY MAP -> BREAK BOXES -> CLEAR THIEVES -> NEVER STOPS)
-- ============================================================================
local function tickGiftBoxFarm()
    if os.clock() < _respawnUntil then
        setStatus("Respawning...")
        return
    end
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not (char and hum and hum.Health > 0 and root and root:IsA("BasePart")) then
        setStatus("Waiting for character...")
        return
    end

    -- Yield cleanly only while Sleigh shortcut cutscene is active
    local moveLock = tonumber(char:GetAttribute("DisableMovement")) or 0
    if moveLock > 0 or (os.clock() < _sleighPendingUntil and (root.Position - getNorthPolePosition()).Magnitude > 600) then
        setStatus("Sleigh Shortcut -> North Pole")
        return
    end

    -- 1. Instant-claim any Candy/Holiday spill dropped right next to us (light GC scan at 0.15s)
    local nowTick = os.clock()
    if nowTick - _lastSpillScanAt >= 0.15 then
        _lastSpillScanAt = nowTick
        local spillFolder, spillId, spillPos, spillDist = findNearbySpill(root.Position)
        if spillFolder and spillId and spillPos then
            _lastSpillScanAt = 0 -- keep tracking frame-by-frame while actively looting
            setStatus("Looting Spill #" .. tostring(spillId))
            if spillDist > 7 then
                flyTo(spillPos + Vector3.new(0, 3, 0), CONFIG.FLY_SPEED)
            else
                local rem = ReplicatedStorage:FindFirstChild("Remotes")
                local hEv = rem and rem:FindFirstChild("HalloweenEvent")
                if hEv and hEv:IsA("RemoteEvent") then
                    pcall(function() hEv:FireServer("CandySpillClaim", spillFolder.Name, spillId) end)
                end
            end
            return
        end
    end

    -- 2. Clear Gift Box Thieves spawned from broken boxes (4x Melee, strictly max 2 targets)
    local thieves = findGiftMobsSorted(root.Position, CONFIG.THIEF_ENGAGE_RANGE)
    if #thieves > 0 then
        _cachedPrimaryBox = nil
        _cachedPrimaryPart = nil
        setStatus("Gift Thief: " .. tostring(thieves[1].Name) .. " (x" .. tostring(math.min(#thieves, CONFIG.MAX_TARGETS)) .. "/" .. tostring(#thieves) .. ")")
        engageUpToTwoMobs(thieves)
        return
    end

    -- 3. Fly to nearest Gift Box (light GC: reuse cached target while flying > 25 studs for 0.15s)
    if _cachedPrimaryBox and _cachedPrimaryBox.Parent
        and _cachedPrimaryBox:GetAttribute("GiftBoxState") ~= "Broken"
        and _cachedPrimaryPart and _cachedPrimaryPart.Parent
        and not _boxSkipUntil[_cachedPrimaryBox]
        and (nowTick - _lastBoxScanAt < 0.15)
    then
        local cPos = _cachedPrimaryPart.Position
        local cDist = (cPos - root.Position).Magnitude
        if cDist > 25 then
            setStatus("Gift Box (" .. tostring(_cachedAliveBoxes) .. " left) | " .. tostring(math.floor(cDist)) .. "m")
            flyTo(cPos + Vector3.new(0, 4.5, 0), CONFIG.FLY_SPEED)
            return
        end
    end

    _lastBoxScanAt = nowTick
    local boxes, aliveCount = findNearestGiftBoxes(root.Position)
    _cachedAliveBoxes = aliveCount
    if #boxes == 0 then
        _cachedPrimaryBox = nil
        _cachedPrimaryPart = nil
        local npPos = getNorthPolePosition()
        if (root.Position - npPos).Magnitude > 80 then
            trySleighShortcut(root, npPos + Vector3.new(0, 40, 0), "Awaiting Gift Box Respawns")
        else
            setStatus("Awaiting Gift Box Respawns")
            hoverStop()
        end
        return
    end

    local primary = boxes[1]
    _cachedPrimaryBox = primary.Box
    _cachedPrimaryPart = primary.HitPart
    setStatus("Gift Box (" .. tostring(aliveCount) .. " left) | " .. tostring(math.floor(primary.Dist)) .. "m")
    if primary.Dist > 4000 then
        local npPos = getNorthPolePosition()
        if (primary.Pos - npPos).Magnitude + 3500 < primary.Dist then
            trySleighShortcut(root, primary.Pos + Vector3.new(0, 4.5, 0), "Gift Box (" .. tostring(aliveCount) .. " left): Sleigh")
            return
        end
    end
    if primary.Dist > 11 then
        flyTo(primary.Pos + Vector3.new(0, 4.5, 0), CONFIG.FLY_SPEED)
        return
    end

    -- Clear flight cache upon engaging so next scan immediately picks fresh box
    _cachedPrimaryBox = nil
    _cachedPrimaryPart = nil

    flyTo(primary.Pos + Vector3.new(0, 4.0, 0), CONFIG.FLY_SPEED)
    ensureBuso()
    equipMelee()

    local regAtk, regHit = getNetCombatRemotes()
    if regAtk and regHit then
        -- Collect up to MAX_TARGETS (2) boxes within dual-hit range
        local targets = { primary }
        if #boxes >= 2 and (boxes[2].Pos - root.Position).Magnitude <= CONFIG.BOX_DUAL_RANGE then
            table.insert(targets, boxes[2])
        end

        local lastHits = tonumber(primary.Box:GetAttribute("GiftBoxHits")) or 0
        local stallTicks = 0
        for _ = 1, 36 do
            if not _running or not primary.Box.Parent or primary.Box:GetAttribute("GiftBoxState") == "Broken" then
                break
            end
            if (root.Position - primary.Pos).Magnitude > 11 then
                flyTo(primary.Pos + Vector3.new(0, 4.0, 0), CONFIG.FLY_SPEED)
            end
            local now = os.clock()
            if now - _lastBoxHitAt >= CONFIG.BOX_HIT_INTERVAL then
                _lastBoxHitAt = now
                pcall(function() regAtk:FireServer(0) end)
                for _, item in ipairs(targets) do
                    if item.Box.Parent and item.Box:GetAttribute("GiftBoxState") ~= "Broken" then
                        pcall(function() regHit:FireServer(item.HitPart) end)
                    end
                end
            end
            RunService.Heartbeat:Wait()
            local curHits = tonumber(primary.Box:GetAttribute("GiftBoxHits")) or 0
            if curHits > lastHits then
                lastHits = curHits
                stallTicks = 0
            else
                stallTicks += 1
                if stallTicks >= 18 then
                    break
                end
            end
        end
    end

    if not primary.Box.Parent or primary.Box:GetAttribute("GiftBoxState") == "Broken" then
        if primary.Box:GetAttribute("GiftBoxMob") == true then
            setStatus("Gift Box broken -> waiting for thief...")
            local t0 = os.clock()
            while _running and (os.clock() - t0 < 0.95) do
                local spawned = findGiftMobsSorted(primary.Pos, 95)
                if #spawned > 0 then
                    engageUpToTwoMobs(spawned)
                    break
                end
                RunService.Heartbeat:Wait()
            end
        end
    else
        _boxSkipUntil[primary.Box] = os.clock() + 12.0
    end
end

-- ============================================================================
-- CLEAN STOP, TELEMETRY & INFINITE MAIN LOOP
-- ============================================================================
local function stopHeadless()
    _running = false
    releaseFlightMovers()
    for k, c in pairs(_conns) do
        pcall(function() c:Disconnect() end)
        pcall(function() task.cancel(c) end)
        _conns[k] = nil
    end
    _cachedPrimaryBox = nil
    _cachedPrimaryPart = nil
    table.clear(_reusableBoxList)
    table.clear(_reusableBoxPool)
    table.clear(_reusableThiefSort)
    table.clear(_reusableThiefPool)
    table.clear(_reusableThieves)
    table.clear(_reusableValidMobs)
    table.clear(_reusablePairExtras)
    table.clear(_reusableExtraHits)
    table.clear(_reusableExtraPool)
    table.clear(_reusableAdded)
    table.clear(_charParts)
    print("[AutoCandyHeadless] Stopped cleanly.")
end

local env = (type(getgenv) == "function" and getgenv()) or _G
env.StopAutoCandyHeadless = stopHeadless
_G.StopAutoCandyHeadless = stopHeadless
env.GetAutoCandyHeadlessStatus = function()
    local counts = getLiveCandyCounts()
    return {
        Running = _running,
        Status = _statusText,
        Candy = counts.Candy,
        Stockings = counts.Stockings,
        Ornaments = counts.Ornaments,
        MaxTargets = CONFIG.MAX_TARGETS,
        MeleeInterval = CONFIG.MELEE_HIT_INTERVAL,
        BoxInterval = CONFIG.BOX_HIT_INTERVAL,
        FpsCap = CONFIG.FPS_CAP,
        PermanentNoclip = CONFIG.NOCLIP_PERMANENT,
    }
end

-- Periodic Anti-AFK pulse (5 min)
trackConn("antiAfkLoop", task.spawn(function()
    while _running do
        task.wait(300)
        if not _running then break end
        pcall(function()
            VirtualUser:CaptureController()
            VirtualUser:ClickButton2(Vector2.new(0, 0))
        end)
    end
end))

-- Main infinite Gift Box worker loop (Heartbeat-synced for max throughput at 30 FPS)
trackConn("mainLoop", task.spawn(function()
    applyNoclipNow()
    pcall(equipMelee)
    local initCounts = getLiveCandyCounts()
    print(string.format(
        "[AutoCandyHeadless] STARTED | GiftBox-Only | Melee 4x (%.5fs) | Box (%.2fs) | MaxTargets=%d | Noclip=PERMANENT | FPS=%d | Candy=%d | Stockings=%d | Ornaments=%d",
        CONFIG.MELEE_HIT_INTERVAL, CONFIG.BOX_HIT_INTERVAL, CONFIG.MAX_TARGETS, CONFIG.FPS_CAP,
        initCounts.Candy, initCounts.Stockings, initCounts.Ornaments
    ))
    while _running do
        local ok, err = pcall(tickGiftBoxFarm)
        if not ok then
            warn("[AutoCandyHeadless] Tick recovered:", tostring(err))
            task.wait(0.2)
        end
        local now = os.clock()
        if (now - _lastLogAt >= CONFIG.STATUS_LOG_SEC) or (_statusText ~= _lastLoggedStatus and now - _lastLogAt >= 6.0) then
            _lastLogAt = now
            _lastLoggedStatus = _statusText
            local c = getLiveCandyCounts()
            print(string.format(
                "[AutoCandyHeadless] %s | Candy=%d | Stockings=%d | Ornaments=%d",
                _statusText, c.Candy, c.Stockings, c.Ornaments
            ))
        end
        RunService.Heartbeat:Wait()
    end
end))
