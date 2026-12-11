--[[
    Giám Sát NPC Janus 24/7 (Blox Fruits - Middle Town / Early Access)
    Thiết kế tối ưu cho Executor Mobile Auto-Execute 24/7 & giảm thiểu rác bộ nhớ (Low GC):
    - Mặc định BẬT sẵn: Tự động giảm toàn bộ đồ họa khi khởi chạy, Tự động Rejoin khi bị out/kick, và Tự động Execute lại khi chuyển server/rejoin
    - Lưu cấu hình cục bộ (Webhook / Ping / Bật-Tắt Auto Rejoin & Auto Exec) vào JanusMonitor_Config.json trên máy
    - Đợi game/nhân vật tải hoàn tất trước khi gắn listener
    - Tự bay tới Vector3.new(-1043.1, 27.9, 1690.3) (buffer 2 studs -> ngắt Heartbeat, đứng im 0% tải frame)
    - Anti-AFK nhẹ bằng VirtualUser (1 vòng lặp 1s duy nhất, không spam remote)
    - Nhận diện 100% client-side (quét 10s + passive listener gộp debounce, không cấp phát closure lặp)
    - Logic Webhook theo thay đổi trạng thái (chỉ báo 1 lần mỗi đợt xuất hiện, chờ NPC biến mất rồi đợt sau mới báo tiếp)
    - UI gọn vừa màn hình điện thoại, hỗ trợ kéo cảm ứng và tắt/bật 3D Render
]]

-- ============================================================================
-- CẤU HÌNH CƠ BẢN (MẶC ĐỊNH BẬT AUTO-REDUCE, AUTO-REJOIN, AUTO-EXEC)
-- ============================================================================
local DISCORD_WEBHOOK_URL = ""       -- Để trống nếu đẩy public; script tự đọc từ getgenv().JanusWebhook hoặc file config lưu trên máy
local DISCORD_PING_TARGETS = ""      -- Nhập 1 hoặc nhiều ping cách bởi / (vd: "<@&ID_ROLE>/<@&ID_ROLE>/@here" hoặc "ID_ROLE/@here")

local GITHUB_RAW_URL = "https://raw.githubusercontent.com/TheHilichurl/Roblox_Script/main/JanusMonitorBot.min.lua"
local CONFIG_FILE_NAME = "JanusMonitor_Config.json"
local AUTOEXEC_FILE_NAME = "JanusMonitor_AutoExec.lua"

local AUTO_OPTIMIZE_ON_START = true     -- Mặc định BẬT: vừa chạy script là tự giảm hết đồ họa & dọn map thừa
local AUTO_REJOIN_ON_DISCONNECT = true  -- Mặc định BẬT: tự động vào lại game nếu bị mất kết nối / kick
local AUTO_EXECUTE_ON_REJOIN = true     -- Mặc định BẬT: tự queue_on_teleport + cài AutoExec khi được hỗ trợ
local AUTO_DISABLE_3D_RENDER = false    -- Đổi thành true nếu muốn tự tắt màn hình 3D ngay khi bật
local AUTO_LOW_FPS = true               -- Mặc định BẬT: giới hạn 15 FPS giảm nhiệt & chống treo máy khi treo 24/7
local LOW_FPS_CAP = 15
local NORMAL_FPS_CAP = 60
local TIMEZONE_OFFSET_HOURS = 7         -- Múi giờ Việt Nam (GMT+7) đồng bộ theo thời gian thực bên ngoài

local TARGET_POSITION = Vector3.new(-1043.1, 27.9, 1690.3)
local ARRIVAL_BUFFER_STUDS = 2          -- Trong bán kính <= 2 studs -> tắt bay, đứng im
local REFLY_THRESHOLD_STUDS = 4         -- Chỉ bay lại nếu bị đẩy/respawn ra xa > 4 studs
local FLY_SPEED = 240                   -- Tốc độ bay (studs/s, giới hạn bước tối đa 12 studs/frame)
local SCAN_INTERVAL_SECONDS = 10        -- Chu kỳ quét trạng thái 10 giây/lần
local ANTI_AFK_INTERVAL = 120           -- Chống AFK nhẹ mỗi 2 phút (dưới mốc 900s của ClientRejoinController)
local JANITOR_INTERVAL_SECONDS = 90     -- Chu kỳ dọn nhẹ rác workspace mới sinh tránh đầy RAM sau > 5h
local WEBHOOK_RETRY_COOLDOWN = 10       -- Nếu gửi HTTP lỗi/mất mạng thì đợi ít nhất 10s mới thử lại
local WEBHOOK_HANG_TIMEOUT = 25         -- Tự mở khóa nếu request HTTP bị treo quá 25s
local UNCERTAIN_RESET_SECONDS = 25      -- Thời gian mất liên tục tối thiểu (nếu không thấy dấu hiệu ẩn chắc chắn) trước khi mở khóa lại webhook

-- ============================================================================
-- ĐỢI GAME & LOCALPLAYER SẴN SÀNG (AN TOÀN KHI AUTO-EXECUTE TRÊN MOBILE)
-- ============================================================================
if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
    task.wait(0.25)
    LocalPlayer = Players.LocalPlayer
end

-- Dọn phiên chạy cũ nếu người dùng chạy lại script
if type(_G.__JanusMonitorCleanup) == "function" then
    pcall(_G.__JanusMonitorCleanup)
    _G.__JanusMonitorCleanup = nil
end

-- ============================================================================
-- SERVICES & HẰNG SỐ ĐƯỢC CACHE SẴN (KHÔNG CẤP PHÁT LẠI KHI CHẠY 24/7)
-- ============================================================================
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local VirtualUser = game:GetService("VirtualUser")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CoreGui = game:GetService("CoreGui")
local GuiService = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local NetworkClient = game:GetService("NetworkClient")

local MAX_FORCE_VEC = Vector3.new(1e5, 1e5, 1e5)
local ZERO_VEC = Vector3.zero
local JSON_HEADERS = { ["Content-Type"] = "application/json" }

local COLOR_GREEN = Color3.fromRGB(100, 235, 140)
local COLOR_ORANGE = Color3.fromRGB(245, 160, 100)
local COLOR_YELLOW = Color3.fromRGB(240, 200, 90)
local COLOR_RED = Color3.fromRGB(255, 115, 115)
local COLOR_GRAY = Color3.fromRGB(160, 168, 185)
local COLOR_BTN_ON = Color3.fromRGB(46, 138, 87)
local COLOR_BTN_OFF = Color3.fromRGB(128, 62, 62)
local COLOR_BTN_OPT_DONE = Color3.fromRGB(48, 125, 88)
local COLOR_BTN_RENDER_OFF = Color3.fromRGB(130, 82, 165)
local COLOR_BTN_RENDER_ON = Color3.fromRGB(64, 68, 82)

local MSG_NOT_IN_TOWN_PREFIX = "Chưa ở Middle Town: "
local MSG_DEVBROS_CHILLING = "Janus đang trong phòng nghỉ (DevBrosChilling)"
local MSG_SIGN_PROMPT = "TesterSign đang bật -> Janus chưa ra quầy"
local MSG_EA_COMPLETED = "Tài khoản đã hoàn thành nhiệm vụ Early Access"
local MSG_EA_UNAVAILABLE = "Trạng thái Early Access chưa mở (available = false)"
local MSG_RS_HIDDEN = "Janus đang ẩn (NPCHidden = true trong ReplicatedStorage)"
local MSG_NOT_STREAMED = "Janus chưa xuất hiện trong Workspace.NPCs"
local MSG_NO_MODEL = "Không tìm thấy model robotmega superfan"
local MSG_ATTR_HIDDEN = "Janus đang ẩn (NPCHidden = true)"
local MSG_LOCKED = "Janus đang bị khóa tương tác"
local MSG_LOADING = "Janus đang tải dữ liệu NPC"
local MSG_NO_SIGN_PROMPT = "Chưa tải scene Early Access (chưa thấy TesterSignPrompt)"
local MSG_WAIT_EA_LOAD = "Đang chờ Early Access đồng bộ trạng thái từ server..."
local MSG_AVAILABLE = "Janus đã ra ngoài — Có thể nhận nhiệm vụ!"

-- ============================================================================
-- TRẠNG THÁI NỘI BỘ (LOW-GC: HẠN CHẾ TỐI ĐA BẢNG ĐỘNG & CLOSURE LẶP)
-- ============================================================================
local running = true
local botEnabled = true
local autoRejoinEnabled = AUTO_REJOIN_ON_DISCONNECT
local autoExecEnabled = AUTO_EXECUTE_ON_REJOIN
local lowFpsEnabled = AUTO_LOW_FPS
local render3dDisabled = AUTO_DISABLE_3D_RENDER
local isFlying = false
local isRejoining = false
local queuedThisTeleport = false
local mapOptimized = false
local isOptimizing = false
local prunersAttached = false
local minimized = false

local persistentConns = {}
local flyConn = nil
local janusHiddenConn = nil
local janusReadyConn = nil
local wsNpcWatcherConn = nil
local rsNpcWatcherConn = nil
local remotesWatcherConn = nil

local activeMover = nil
local noclipParts = {}
local savedCollideStates = {}

local cachedChar = nil
local cachedRoot = nil
local cachedHum = nil
local cachedBMC = nil
local cachedReqFn = nil
local cachedQueueFn = nil
local cachedSignPrompt = nil

local lastCanQuest = nil
local hasNotifiedCurrentSpawn = false
local isSendingWebhook = false
local sendingWebhookSince = 0
local isTestingWebhook = false
local lastWebhookAttemptClock = -999
local uncertainUnavailableSince = nil
local passiveEvalQueued = false
local pendingConfigSave = false

local nextScanCountdown = SCAN_INTERVAL_SECONDS
local nextAntiAfkCountdown = ANTI_AFK_INTERVAL
local nextJanitorCountdown = JANITOR_INTERVAL_SECONDS
local startClock = os.clock()

local extTime = {
    utcBase = nil,
    clockBase = 0,
    lastSyncClock = -999,
    tzHours = TIMEZONE_OFFSET_HOURS,
    source = "Dự phòng"
}

local autoExecState = {
    installed = false,
    sandboxed = false,
    path = nil,
    statusText = "AutoExec: Đang kiểm tra..."
}

local lastStatusText = "Đang khởi tạo..."
local lastDetailText = "Chờ quét lần đầu..."
local lastWebhookText = "Chưa gửi thông báo nào"
local lastWebhookOk = nil

local evaluateJanus
local updateUINow
local optimizeBtnRef = nil

-- ============================================================================
-- TIỆN ÍCH CƠ BẢN
-- ============================================================================
local function trackConn(conn)
    if conn then
        table.insert(persistentConns, conn)
    end
    return conn
end

local function trimString(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("^%s*(.-)%s*$", "%1"))
end

local function formatDuration(seconds)
    seconds = math.max(0, math.floor(seconds))
    local h = math.floor(seconds / 3600)
    local m = math.floor((seconds % 3600) / 60)
    local s = seconds % 60
    return string.format("%02d:%02d:%02d", h, m, s)
end

local function refreshCharacterCache()
    local char = LocalPlayer.Character
    if char ~= cachedChar then
        cachedChar = char
        cachedRoot = nil
        cachedHum = nil
    end
    if cachedChar then
        if not (cachedRoot and cachedRoot.Parent == cachedChar) then
            cachedRoot = cachedChar:FindFirstChild("HumanoidRootPart")
        end
        if not (cachedHum and cachedHum.Parent == cachedChar) then
            cachedHum = cachedChar:FindFirstChildOfClass("Humanoid")
        end
    end
    return cachedChar, cachedRoot, cachedHum
end

local function resolveHttpRequestFn()
    if cachedReqFn then
        return cachedReqFn
    end
    if type(request) == "function" then
        cachedReqFn = request
    elseif type(http_request) == "function" then
        cachedReqFn = http_request
    elseif type(syn) == "table" and type(syn.request) == "function" then
        cachedReqFn = syn.request
    elseif type(fluxus) == "table" and type(fluxus.request) == "function" then
        cachedReqFn = fluxus.request
    elseif type(http) == "table" and type(http.request) == "function" then
        cachedReqFn = http.request
    end
    return cachedReqFn
end

local function resolveQueueOnTeleportFn()
    if cachedQueueFn then
        return cachedQueueFn
    end
    if type(queue_on_teleport) == "function" then
        cachedQueueFn = queue_on_teleport
    elseif type(queueonteleport) == "function" then
        cachedQueueFn = queueonteleport
    elseif type(syn) == "table" and type(syn.queue_on_teleport) == "function" then
        cachedQueueFn = syn.queue_on_teleport
    elseif type(fluxus) == "table" and type(fluxus.queue_on_teleport) == "function" then
        cachedQueueFn = fluxus.queue_on_teleport
    end
    return cachedQueueFn
end

local function applyFpsSetting(targetLow)
    local cap = targetLow and LOW_FPS_CAP or NORMAL_FPS_CAP
    local fn = (type(setfpscap) == "function" and setfpscap) or (type(set_fps_cap) == "function" and set_fps_cap)
    if fn then
        pcall(fn, cap)
        return true
    end
    return false
end

local function copyTextToClipboard(text)
    local fn = (type(setclipboard) == "function" and setclipboard) or (type(toclipboard) == "function" and toclipboard)
    if fn then
        local ok = pcall(fn, text)
        return ok
    end
    return false
end

-- ============================================================================
-- LƯU & ĐỌC CẤU HÌNH CỤC BỘ TRÊN MÁY (GIỮ WEBHOOK & CÀI ĐẶT KHI VĂNG / REJOIN)
-- ============================================================================
local function readGlobalVar(key)
    if type(getgenv) == "function" then
        local ok, env = pcall(getgenv)
        if ok and type(env) == "table" and type(env[key]) == "string" and env[key] ~= "" then
            return env[key]
        end
    end
    if type(_G[key]) == "string" and _G[key] ~= "" then
        return _G[key]
    end
    return nil
end

local function saveLocalConfig()
    if type(writefile) ~= "function" then
        return
    end
    local data = {
        webhook = trimString(DISCORD_WEBHOOK_URL),
        ping = trimString(DISCORD_PING_TARGETS),
        autoRejoin = autoRejoinEnabled,
        autoExec = autoExecEnabled,
        lowFps = lowFpsEnabled,
        autoDisable3D = render3dDisabled,
        tzHours = extTime.tzHours
    }
    pcall(function()
        writefile(CONFIG_FILE_NAME, HttpService:JSONEncode(data))
    end)
end

local function loadLocalConfig()
    local gHook = readGlobalVar("JanusWebhook")
    if trimString(DISCORD_WEBHOOK_URL) == "" and gHook then
        DISCORD_WEBHOOK_URL = trimString(gHook)
    end
    local gPing = readGlobalVar("JanusPing")
    if trimString(DISCORD_PING_TARGETS) == "" and gPing then
        DISCORD_PING_TARGETS = trimString(gPing)
    end

    if type(isfile) == "function" and type(readfile) == "function" then
        local ok, exists = pcall(isfile, CONFIG_FILE_NAME)
        if ok and exists then
            local readOk, raw = pcall(readfile, CONFIG_FILE_NAME)
            if readOk and type(raw) == "string" and raw ~= "" then
                local decOk, tbl = pcall(function()
                    return HttpService:JSONDecode(raw)
                end)
                if decOk and type(tbl) == "table" then
                    if trimString(DISCORD_WEBHOOK_URL) == "" and type(tbl.webhook) == "string" and tbl.webhook ~= "" then
                        DISCORD_WEBHOOK_URL = tbl.webhook
                    end
                    if trimString(DISCORD_PING_TARGETS) == "" and type(tbl.ping) == "string" and tbl.ping ~= "" then
                        DISCORD_PING_TARGETS = tbl.ping
                    end
                    if type(tbl.autoRejoin) == "boolean" then
                        autoRejoinEnabled = tbl.autoRejoin
                    end
                    if type(tbl.autoExec) == "boolean" then
                        autoExecEnabled = tbl.autoExec
                    end
                    if type(tbl.lowFps) == "boolean" then
                        lowFpsEnabled = tbl.lowFps
                    end
                    if type(tbl.autoDisable3D) == "boolean" then
                        render3dDisabled = tbl.autoDisable3D
                    end
                    if type(tbl.tzHours) == "number" and tbl.tzHours >= -12 and tbl.tzHours <= 14 then
                        extTime.tzHours = tbl.tzHours
                    end
                end
            end
        end
    end

    -- Lưu lại cấu hình để tự khôi phục qua các lần văng game / rejoin
    if trimString(DISCORD_WEBHOOK_URL) ~= "" or trimString(DISCORD_PING_TARGETS) ~= "" then
        saveLocalConfig()
    end
end

-- ============================================================================
-- AUTO EXECUTE FILE + QUEUE_ON_TELEPORT + AUTO REJOIN TOÀN DIỆN
-- ============================================================================
local function buildAutoExecLoaderCode(includeCurrentSecrets)
    local hook = includeCurrentSecrets and trimString(DISCORD_WEBHOOK_URL) or ""
    local ping = includeCurrentSecrets and trimString(DISCORD_PING_TARGETS) or ""
    local envHook = (hook ~= "") and string.format("if getgenv then getgenv().JanusWebhook=%q end\n", hook) or ""
    local envPing = (ping ~= "") and string.format("if getgenv then getgenv().JanusPing=%q end\n", ping) or ""

    return string.format(
        "-- JanusMonitor_AutoExec (Dat vao thu muc autoexec cua Executor)\nif not game:IsLoaded() then game.Loaded:Wait() end\nlocal P=game:GetService(\"Players\")\nlocal L=P.LocalPlayer\nwhile not L do task.wait(0.25) L=P.LocalPlayer end\ntask.wait(3)\n%s%sfor i=1,10 do\n    local ok,s=pcall(function() return game:HttpGet(%q) end)\n    if ok and type(s)==\"string\" and #s>200 then\n        local f=loadstring(s)\n        if f then f() return end\n    end\n    task.wait(3)\nend\n",
        envHook,
        envPing,
        GITHUB_RAW_URL
    )
end

local function installAutoExecFile()
    if not autoExecEnabled then
        autoExecState.installed = false
        autoExecState.sandboxed = false
        autoExecState.path = nil
        autoExecState.statusText = "AutoExec: Đang TẮT"
        return false
    end
    if type(writefile) ~= "function" then
        autoExecState.installed = false
        autoExecState.sandboxed = true
        autoExecState.statusText = "AutoExec: Executor không có writefile"
        return false
    end

    local code = buildAutoExecLoaderCode(true)
    local hasFolderFn = type(isfolder) == "function"
    local hasIsFile = type(isfile) == "function" and type(readfile) == "function"

    local function verifyWritten(path)
        if not hasIsFile then
            return true
        end
        local okExist, exists = pcall(isfile, path)
        if not (okExist and exists) then
            return false
        end
        local okRead, content = pcall(readfile, path)
        return okRead and type(content) == "string" and content:find("JanusMonitor_AutoExec", 1, true) ~= nil
    end

    local candidateDirs = {
        "../autoexec", "../Autoexec", "../AutoExec",
        "../autoexecute", "../AutoExecute"
    }
    -- Trường hợp một số executor mobile đặt root tại thư mục chứa cả autoexec lẫn workspace
    if hasFolderFn then
        local okW, hasWs = pcall(isfolder, "workspace")
        local okW2, hasWs2 = pcall(isfolder, "Workspace")
        if (okW and hasWs) or (okW2 and hasWs2) then
            table.insert(candidateDirs, "autoexec")
            table.insert(candidateDirs, "Autoexec")
        end
    end

    for i = 1, #candidateDirs do
        local dir = candidateDirs[i]
        local canUseDir = true
        if hasFolderFn then
            local okDir, existsDir = pcall(isfolder, dir)
            canUseDir = (okDir and existsDir == true)
        end
        if canUseDir then
            local targetPath = dir .. "/" .. AUTOEXEC_FILE_NAME
            local okWrite = pcall(writefile, targetPath, code)
            if okWrite and verifyWritten(targetPath) then
                autoExecState.installed = true
                autoExecState.sandboxed = false
                autoExecState.path = targetPath
                autoExecState.statusText = "File AutoExec: ĐÃ CÀI (" .. dir .. ")"
                return true
            end
        end
    end

    -- Nếu sandbox chặn ghi ra ngoài Workspace -> lưu sẵn file trong Workspace/ để người dùng chuyển vào autoexec
    pcall(writefile, AUTOEXEC_FILE_NAME, code)
    autoExecState.installed = false
    autoExecState.sandboxed = true
    autoExecState.path = AUTOEXEC_FILE_NAME
    autoExecState.statusText = "AutoExec: Sandbox chặn ../autoexec -> Bấm Chép File"
    return false
end

local function buildReexecBootstrap()
    local hook = trimString(DISCORD_WEBHOOK_URL)
    local ping = trimString(DISCORD_PING_TARGETS)
    local envHook = (hook ~= "") and string.format("if getgenv then getgenv().JanusWebhook=%q end ", hook) or ""
    local envPing = (ping ~= "") and string.format("if getgenv then getgenv().JanusPing=%q end ", ping) or ""

    return string.format(
        'task.spawn(function() if not game:IsLoaded() then game.Loaded:Wait() end task.wait(2) %s%sfor i=1,8 do local ok,s=pcall(function() return game:HttpGet(%q) end) if ok and type(s)=="string" and #s>200 then local f=loadstring(s) if f then f() return end end task.wait(3) end end)',
        envHook,
        envPing,
        GITHUB_RAW_URL
    )
end

local function queueAutoExecute()
    if not autoExecEnabled then
        return false
    end
    saveLocalConfig()
    local qFn = resolveQueueOnTeleportFn()
    if not qFn then
        return false
    end
    local ok = pcall(qFn, buildReexecBootstrap())
    return ok
end

local function readActiveErrorReason(fallbackText)
    local msg = ""
    pcall(function()
        local gMsg = GuiService:GetErrorMessage()
        if type(gMsg) == "string" and gMsg ~= "" then
            msg = gMsg
        end
    end)
    pcall(function()
        local promptGui = CoreGui:FindFirstChild("RobloxPromptGui")
        local overlay = promptGui and promptGui:FindFirstChild("promptOverlay")
        local errPrompt = overlay and overlay:FindFirstChild("ErrorPrompt")
        if errPrompt then
            for _, d in ipairs(errPrompt:GetDescendants()) do
                if d:IsA("TextLabel") and (d.Name == "ErrorMessage" or d.Name == "ErrorTitle") and type(d.Text) == "string" and d.Text ~= "" then
                    if msg == "" or not msg:find(d.Text, 1, true) then
                        msg = (msg ~= "" and (msg .. " | ") or "") .. d.Text
                    end
                end
            end
        end
    end)
    if msg ~= "" then
        return msg
    end
    return tostring(fallbackText or "Mất kết nối")
end

local function shouldTrySameJobId(reasonText)
    if type(reasonText) ~= "string" then
        return false
    end
    local low = reasonText:lower()
    if low:find("kick") or low:find("shutdown") or low:find("closed") or low:find("restricted")
        or low:find("idle") or low:find("same account") or low:find("264") or low:find("267")
        or low:find("272") or low:find("273") or low:find("277") or low:find("278") or low:find("279") then
        return false
    end
    local errCodeOk, errCode = pcall(function()
        return GuiService:GetErrorCode()
    end)
    if errCodeOk and errCode ~= nil and errCode ~= Enum.ConnectionError.OK then
        return false
    end
    return true
end

local function scheduleAutoRejoin(reasonText)
    if not running or not autoRejoinEnabled or isRejoining then
        return
    end
    isRejoining = true
    saveLocalConfig()

    local fullReason = readActiveErrorReason(reasonText)
    lastStatusText = "ĐANG TỰ ĐỘNG REJOIN..."
    lastDetailText = "[Rejoin] " .. fullReason:sub(1, 70)
    if updateUINow then
        updateUINow(true)
    end

    task.spawn(function()
        task.wait(2.5)
        local triedSameServer = false
        local attempt = 0
        while running and autoRejoinEnabled do
            attempt = attempt + 1
            queuedThisTeleport = false
            if autoExecEnabled then
                if queueAutoExecute() then
                    queuedThisTeleport = true
                end
            end

            fullReason = readActiveErrorReason(reasonText)
            local ok = false
            if not triedSameServer and game.JobId ~= "" and shouldTrySameJobId(fullReason) then
                triedSameServer = true
                ok = pcall(function()
                    TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, LocalPlayer)
                end)
            elseif attempt % 3 == 0 then
                ok = pcall(function()
                    TeleportService:TeleportAsync(game.PlaceId, { LocalPlayer })
                end)
            else
                ok = pcall(function()
                    TeleportService:Teleport(game.PlaceId, LocalPlayer)
                end)
            end

            lastDetailText = string.format("[Rejoin #%d] %s", attempt, fullReason:sub(1, 55))
            if updateUINow then
                updateUINow(true)
            end

            if ok then
                task.wait(6)
            else
                task.wait(4)
            end
        end
        isRejoining = false
    end)
end

local function hookErrorOverlay(overlay)
    if not (overlay and running) then
        return
    end
    local function inspectPrompt(child)
        if not (running and autoRejoinEnabled and child and child.Name == "ErrorPrompt") then
            return
        end
        task.delay(0.15, function()
            if running and autoRejoinEnabled and child.Parent then
                scheduleAutoRejoin("ErrorPrompt")
            end
        end)
        trackConn(child:GetPropertyChangedSignal("Visible"):Connect(function()
            if child.Visible and running and autoRejoinEnabled then
                scheduleAutoRejoin("ErrorPrompt")
            end
        end))
    end

    local existing = overlay:FindFirstChild("ErrorPrompt")
    if existing then
        inspectPrompt(existing)
    end
    trackConn(overlay.ChildAdded:Connect(inspectPrompt))
end

local function attachRejoinAndAutoExecListeners()
    trackConn(LocalPlayer.OnTeleport:Connect(function(state)
        if state == Enum.TeleportState.Started then
            saveLocalConfig()
            if autoExecEnabled and not queuedThisTeleport then
                if queueAutoExecute() then
                    queuedThisTeleport = true
                end
            end
        elseif state == Enum.TeleportState.Failed then
            queuedThisTeleport = false
        end
    end))

    trackConn(TeleportService.TeleportInitFailed:Connect(function(player)
        if player == LocalPlayer then
            queuedThisTeleport = false
            if running and autoRejoinEnabled and isRejoining then
                lastDetailText = "[Rejoin] Lỗi vào server cũ, đang thử server khác..."
                if updateUINow then
                    updateUINow(true)
                end
            end
        end
    end))

    trackConn(NetworkClient.ChildRemoved:Connect(function(child)
        if running and autoRejoinEnabled and (child:IsA("ClientReplicator") or #NetworkClient:GetChildren() == 0) then
            scheduleAutoRejoin("Ngắt kết nối NetworkClient")
        end
    end))

    trackConn(GuiService.ErrorMessageChanged:Connect(function(msg)
        if running and autoRejoinEnabled and type(msg) == "string" and msg ~= "" then
            scheduleAutoRejoin(msg:sub(1, 60))
        end
    end))

    local function bindPromptGui(promptGui)
        if not (promptGui and running) then
            return
        end
        local overlay = promptGui:FindFirstChild("promptOverlay")
        if overlay then
            hookErrorOverlay(overlay)
        else
            trackConn(promptGui.ChildAdded:Connect(function(ch)
                if ch.Name == "promptOverlay" then
                    hookErrorOverlay(ch)
                end
            end))
        end
    end

    local promptGuiNow = CoreGui:FindFirstChild("RobloxPromptGui")
    if promptGuiNow then
        bindPromptGui(promptGuiNow)
    else
        trackConn(CoreGui.ChildAdded:Connect(function(ch)
            if ch.Name == "RobloxPromptGui" then
                bindPromptGui(ch)
            end
        end))
    end

    pcall(function()
        local currentErr = GuiService:GetErrorMessage()
        local errCode = GuiService:GetErrorCode()
        if autoRejoinEnabled and ((type(currentErr) == "string" and currentErr ~= "") or (errCode and errCode ~= Enum.ConnectionError.OK)) then
            scheduleAutoRejoin(currentErr)
        end
    end)
end

-- ============================================================================
-- ĐỒNG BỘ THỜI GIAN THỰC TỪ SERVER BÊN NGOÀI (CHỐNG LỆCH MÚI GIỜ GIẢ LẬP / GAME)
-- ============================================================================
do
    local HTTP_MONTHS = {
        Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6,
        Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12
    }
    local GOOGLE_TIME_REQ = { Url = "https://www.google.com/generate_204", Method = "GET" }
    local DISCORD_TIME_REQ = { Url = "https://discord.com/api/v10/gateway", Method = "GET" }

    local function daysFromCivil(y, m, d)
        y = y - ((m <= 2) and 1 or 0)
        local era = math.floor(y / 400)
        local yoe = y - era * 400
        local mp = m + (m > 2 and -3 or 9)
        local doy = math.floor((153 * mp + 2) / 5) + d - 1
        local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
        return era * 146097 + doe - 719468
    end

    local function parseHttpDateHeader(dateStr)
        if type(dateStr) ~= "string" then
            return nil
        end
        local dStr, monStr, yStr, hStr, minStr, sStr = dateStr:match("(%d+)%s+(%a+)%s+(%d+)%s+(%d+):(%d+):(%d+)")
        local month = HTTP_MONTHS[monStr]
        if not (dStr and month and yStr) then
            return nil
        end
        local days = daysFromCivil(tonumber(yStr), month, tonumber(dStr))
        return days * 86400 + tonumber(hStr) * 3600 + tonumber(minStr) * 60 + tonumber(sStr)
    end

    function extTime.fromHeaders(headers, sourceName)
        if type(headers) ~= "table" then
            return false
        end
        local dateVal = headers.date or headers.Date or headers.DATE
        local parsed = parseHttpDateHeader(dateVal)
        if not parsed then
            return false
        end
        local nowClock = os.clock()
        extTime.utcBase = parsed
        extTime.clockBase = nowClock
        extTime.lastSyncClock = nowClock
        extTime.source = sourceName or "HTTP"
        return true
    end

    function extTime.sync(forceRefresh)
        local nowClock = os.clock()
        if not forceRefresh and extTime.utcBase and (nowClock - extTime.lastSyncClock) <= 300 then
            return true
        end
        local reqFn = resolveHttpRequestFn()
        if not reqFn then
            return false
        end
        local okG, resG = pcall(reqFn, GOOGLE_TIME_REQ)
        if okG and type(resG) == "table" and extTime.fromHeaders(resG.Headers, "HTTP") then
            return true
        end
        local okD, resD = pcall(reqFn, DISCORD_TIME_REQ)
        if okD and type(resD) == "table" and extTime.fromHeaders(resD.Headers, "Discord") then
            return true
        end
        return false
    end

    local function getCurrentExternalUtc()
        if extTime.utcBase then
            return extTime.utcBase + math.max(0, os.clock() - extTime.clockBase)
        end
        local dtOk, unixTs = pcall(function()
            return DateTime.now().UnixTimestamp
        end)
        if dtOk and type(unixTs) == "number" and unixTs > 1700000000 then
            return unixTs
        end
        return os.time()
    end

    function extTime.format(includeDate, utcOverride)
        local utc = utcOverride or getCurrentExternalUtc()
        local localSec = math.floor(utc) + math.floor((extTime.tzHours or 7) * 3600)
        local okDate, t = pcall(os.date, "!*t", localSec)
        if okDate and type(t) == "table" then
            if includeDate then
                return string.format("%02d:%02d:%02d - %02d/%02d/%04d", t.hour, t.min, t.sec, t.day, t.month, t.year)
            end
            return string.format("%02d:%02d:%02d", t.hour, t.min, t.sec)
        end
        return os.date(includeDate and "%H:%M:%S - %d/%m/%Y" or "%H:%M:%S")
    end
end

-- ============================================================================
-- DISCORD WEBHOOK (CHỈ BÁO NGẮN GỌN TIẾNG VIỆT CÓ DẤU + THỜI GIAN NGOÀI + PING)
-- ============================================================================
local sendDiscordWebhook
do
    local ALLOWED_MENTIONS_ALL = {
        parse = { "everyone", "roles", "users" }
    }
    local WEBHOOK_AVATAR_URL = "https://raw.githubusercontent.com/TheHilichurl/Roblox_Script/main/gai_alime_roblox.png"
    local questPayloadWrapper = {
        Url = "",
        Method = "POST",
        Headers = JSON_HEADERS,
        Body = ""
    }
    local questBodyTable = {
        username = "Gái Alime Roblox",
        avatar_url = WEBHOOK_AVATAR_URL,
        content = "",
        allowed_mentions = ALLOWED_MENTIONS_ALL
    }
    local testPayloadWrapper = {
        Url = "",
        Method = "POST",
        Headers = JSON_HEADERS,
        Body = ""
    }
    local testBodyTable = {
        username = "Gái Alime Roblox",
        avatar_url = WEBHOOK_AVATAR_URL,
        content = "",
        allowed_mentions = ALLOWED_MENTIONS_ALL
    }

    local cachedRawPing = nil
    local cachedFormattedPing = ""

    local function normalizePingToken(tok)
        local t = trimString(tok)
        if t == "" then
            return nil
        end
        if t:match("^@<@") then
            t = t:sub(2)
        end
        local low = t:lower()
        if low == "here" or low == "@here" then
            return "@here"
        elseif low == "everyone" or low == "@everyone" then
            return "@everyone"
        elseif t:match("^<@!?%d+>$") or t:match("^<@&%d+>$") then
            return t
        end
        local bareDigits = t:match("^@?&?(%d+)$")
        if bareDigits and #bareDigits >= 15 then
            return "<@&" .. bareDigits .. ">"
        end
        if t:sub(1, 1) ~= "@" then
            return "@" .. t
        end
        return t
    end

    local function appendPingToken(list, seen, rawTok)
        local norm = normalizePingToken(rawTok)
        if norm and not seen[norm] then
            seen[norm] = true
            list[#list + 1] = norm
        end
    end

    local function getFormattedPingPrefix()
        local raw = tostring(DISCORD_PING_TARGETS or "")
        if raw == cachedRawPing then
            return cachedFormattedPing
        end
        cachedRawPing = raw

        local trimmed = trimString(raw)
        if trimmed == "" then
            cachedFormattedPing = ""
            return ""
        end

        local out = {}
        local seen = {}
        for chunk in trimmed:gmatch("[^/,;\r\n]+") do
            local c = trimString(chunk)
            if c ~= "" then
                if c:find('"', 1, true) or c:find("'", 1, true) then
                    c = c:gsub('["\']', "")
                    appendPingToken(out, seen, c)
                else
                    for sub in c:gmatch("%S+") do
                        appendPingToken(out, seen, sub)
                    end
                end
            end
        end

        cachedFormattedPing = #out > 0 and table.concat(out, " ") or ""
        return cachedFormattedPing
    end

    local function executeHttpPost(wrapper)
        return cachedReqFn(wrapper)
    end

    sendDiscordWebhook = function(isTest)
        local url = trimString(DISCORD_WEBHOOK_URL)
        if url == "" then
            lastWebhookOk = false
            lastWebhookText = "Lỗi: Chưa nhập link Discord Webhook!"
            return false, lastWebhookText
        end
        if not url:match("^https?://") then
            lastWebhookOk = false
            lastWebhookText = "Lỗi: Link Webhook không hợp lệ (cần http/https)"
            return false, lastWebhookText
        end

        local reqFn = resolveHttpRequestFn()
        if not reqFn then
            lastWebhookOk = false
            lastWebhookText = "Lỗi: Executor không hỗ trợ HTTP request"
            return false, lastWebhookText
        end

        -- Đồng bộ trực tiếp thời gian thực từ server HTTP bên ngoài trước khi đóng gói tin nhắn
        extTime.sync(true)
        local nowStr = extTime.format(true)
        local baseMsg = "Đã xuất hiện Janus NPC có thể nhận nhiệm vụ — Phát hiện lúc: " .. nowStr
        local pingPrefix = getFormattedPingPrefix()
        local msgContent = (pingPrefix ~= "") and (pingPrefix .. "\n" .. baseMsg) or baseMsg

        local bodyTable = isTest and testBodyTable or questBodyTable
        local wrapper = isTest and testPayloadWrapper or questPayloadWrapper
        bodyTable.content = msgContent
        wrapper.Url = url
        local encOk, encodedBody = pcall(function()
            return HttpService:JSONEncode(bodyTable)
        end)
        if not encOk or type(encodedBody) ~= "string" then
            lastWebhookOk = false
            lastWebhookText = "Lỗi đóng gói JSON"
            return false, lastWebhookText
        end
        wrapper.Body = encodedBody

        local ok, res = pcall(executeHttpPost, wrapper)
        if not ok then
            lastWebhookOk = false
            lastWebhookText = "Gửi thất bại: " .. tostring(res):sub(1, 60)
            return false, lastWebhookText
        end

        if type(res) == "table" and res.Headers then
            extTime.fromHeaders(res.Headers, "Discord")
        end

        local code = type(res) == "table" and (res.StatusCode or res.Status) or 0
        if code >= 200 and code < 300 then
            lastWebhookOk = true
            lastWebhookText = string.format("%s thành công (HTTP %d) lúc %s", isTest and "Test" or "Đã báo", code, extTime.format(false))
            return true, lastWebhookText
        end

        lastWebhookOk = false
        lastWebhookText = "Lỗi HTTP " .. tostring(code)
        return false, lastWebhookText
    end
end

-- ============================================================================
-- LOGIC BAY ĐẾN TỌA ĐỘ + BUFFER 2 STUDS (NGẮT HEARTBEAT KHI ĐỨNG IM -> 0% CPU IDLE)
-- ============================================================================
local function clearNoclipState()
    for i = 1, #noclipParts do
        local part = noclipParts[i]
        local oldCollide = savedCollideStates[part]
        if part and part.Parent and oldCollide ~= nil then
            part.CanCollide = oldCollide
        end
    end
    table.clear(noclipParts)
    table.clear(savedCollideStates)
end

local function applyNoclipOnce(char)
    if not char or #noclipParts > 0 then
        return
    end
    local descendants = char:GetDescendants()
    for i = 1, #descendants do
        local inst = descendants[i]
        if inst:IsA("BasePart") then
            savedCollideStates[inst] = inst.CanCollide
            noclipParts[#noclipParts + 1] = inst
            inst.CanCollide = false
        end
    end
end

local function stopFlying()
    isFlying = false
    if flyConn then
        flyConn:Disconnect()
        flyConn = nil
    end
    if activeMover then
        if activeMover.Parent then
            activeMover:Destroy()
        end
        activeMover = nil
    end

    local _, root, hum = refreshCharacterCache()
    if hum then
        hum.PlatformStand = false
    end
    if root then
        root.AssemblyLinearVelocity = ZERO_VEC
        root.AssemblyAngularVelocity = ZERO_VEC
    end
    clearNoclipState()
end

local function ensureFlyMover(root)
    if activeMover and activeMover.Parent == root then
        return activeMover
    end
    if activeMover then
        activeMover:Destroy()
    end
    local bv = Instance.new("BodyVelocity")
    bv.Name = "JanusBotHold"
    bv.MaxForce = MAX_FORCE_VEC
    bv.Velocity = ZERO_VEC
    bv.P = 1250
    bv.Parent = root
    activeMover = bv
    return bv
end

local function onFlyHeartbeat(dt)
    if not (running and botEnabled) then
        stopFlying()
        return
    end

    local char, root, hum = refreshCharacterCache()
    if not (char and root and hum and hum.Health > 0) then
        stopFlying()
        return
    end

    local offset = TARGET_POSITION - root.Position
    local dist = offset.Magnitude
    if dist <= ARRIVAL_BUFFER_STUDS then
        stopFlying()
        return
    end

    hum.PlatformStand = true
    applyNoclipOnce(char)
    ensureFlyMover(root)

    root.AssemblyLinearVelocity = ZERO_VEC
    root.AssemblyAngularVelocity = ZERO_VEC

    local stepDist = math.min(dist, FLY_SPEED * math.min(dt, 0.05))
    local nextPos = root.Position + offset.Unit * stepDist
    local rotOnly = root.CFrame - root.CFrame.Position
    root.CFrame = CFrame.new(nextPos) * rotOnly
end

local function onFlyHeartbeatSafe(dt)
    local ok = pcall(onFlyHeartbeat, dt)
    if not ok then
        stopFlying()
    end
end

local function ensureFlyStarted()
    if flyConn or not (running and botEnabled) then
        return
    end
    local char, root, hum = refreshCharacterCache()
    if not (char and root and hum and hum.Health > 0) then
        return
    end
    if (TARGET_POSITION - root.Position).Magnitude <= REFLY_THRESHOLD_STUDS then
        return
    end
    isFlying = true
    flyConn = RunService.Heartbeat:Connect(onFlyHeartbeatSafe)
end

trackConn(LocalPlayer.CharacterRemoving:Connect(function()
    stopFlying()
    cachedChar = nil
    cachedRoot = nil
    cachedHum = nil
end))

trackConn(LocalPlayer.CharacterAdded:Connect(function()
    cachedChar = nil
    cachedRoot = nil
    cachedHum = nil
end))

-- ============================================================================
-- ANTI-AFK NHẸ NHÀNG (ZERO CLOSURE + HỖ TRỢ MOBILE/ANDROID + PC)
-- ============================================================================
local pulseAntiAfk
do
    local cachedVim = nil
    local vimChecked = false

    local function doVirtualUserClick()
        local cam = workspace.CurrentCamera
        local cf = cam and cam.CFrame or CFrame.new()
        VirtualUser:CaptureController()
        VirtualUser:Button2Down(Vector2.zero, cf)
        VirtualUser:Button2Up(Vector2.zero, cf)
        VirtualUser:ClickButton2(Vector2.zero)
        if not vimChecked then
            vimChecked = true
            local okV, v = pcall(game.GetService, game, "VirtualInputManager")
            if okV and v then
                cachedVim = v
            end
        end
        if cachedVim then
            pcall(cachedVim.SendKeyEvent, cachedVim, true, Enum.KeyCode.F15, false, game)
            pcall(cachedVim.SendKeyEvent, cachedVim, false, Enum.KeyCode.F15, false, game)
        end
    end

    pulseAntiAfk = function()
        pcall(doVirtualUserClick)
    end
end

trackConn(LocalPlayer.Idled:Connect(function()
    if running and botEnabled then
        pulseAntiAfk()
    end
end))

-- ============================================================================
-- NHẬN DIỆN TRẠNG THÁI NPC JANUS (100% CLIENT-SIDE, LOW-GC)
-- ============================================================================
local function findTesterSignPrompt()
    if cachedSignPrompt and cachedSignPrompt.Parent then
        return cachedSignPrompt
    end
    cachedSignPrompt = nil

    local map = workspace:FindFirstChild("Map")
    local town = map and map:FindFirstChild("Town")
    local hideout = town and town:FindFirstChild("JanusHideout")
    if hideout then
        local p = hideout:FindFirstChild("EarlyAccessTesterSignPrompt", true)
        if p and p:IsA("ProximityPrompt") then
            cachedSignPrompt = p
            return p
        end
    end

    local scene = workspace:FindFirstChild("EarlyAccessLocalScene")
    if scene then
        local p = scene:FindFirstChild("EarlyAccessTesterSignPrompt", true)
        if p and p:IsA("ProximityPrompt") then
            cachedSignPrompt = p
            return p
        end
    end

    return nil
end

local function readEarlyAccessRaw()
    if not cachedBMC then
        local ctrlFolder = ReplicatedStorage:FindFirstChild("Controllers")
        local bmcMod = ctrlFolder and ctrlFolder:FindFirstChild("BonusMomentsController")
        if not bmcMod then
            return nil
        end
        cachedBMC = require(bmcMod)
    end
    if type(cachedBMC.GetLoadedMoments) ~= "function" then
        return nil
    end
    local moments = cachedBMC:GetLoadedMoments()
    return moments and moments["Early Access"] or nil
end

local function readLoadedEarlyAccessState()
    local ok, loaded = pcall(readEarlyAccessRaw)
    if ok then
        return loaded
    end
    return nil
end

local function checkJanusQuestStatus()
    local currentLoc = LocalPlayer:GetAttribute("CurrentLocation")
    if currentLoc ~= "Middle Town" then
        return false, MSG_NOT_IN_TOWN_PREFIX .. tostring(currentLoc), false
    end

    if workspace:FindFirstChild("DevBrosChilling") then
        return false, MSG_DEVBROS_CHILLING, true
    end

    local signPrompt = findTesterSignPrompt()
    if signPrompt and signPrompt.Enabled then
        return false, MSG_SIGN_PROMPT, true
    end

    local eaMoment = readLoadedEarlyAccessState()
    if eaMoment then
        if eaMoment.Completed == true then
            return false, MSG_EA_COMPLETED, true
        end
        local eaState = eaMoment.MiscData and eaMoment.MiscData._earlyAccessState
        if eaState then
            if eaState.available == false then
                return false, MSG_EA_UNAVAILABLE, true
            end
        elseif not (signPrompt and not signPrompt.Enabled) then
            return false, MSG_WAIT_EA_LOAD, false
        end
    else
        if not workspace:FindFirstChild("EarlyAccessLocalScene") then
            return false, MSG_WAIT_EA_LOAD, false
        end
        if not signPrompt or signPrompt.Enabled then
            return false, MSG_NO_SIGN_PROMPT, false
        end
    end

    local wsNPCs = workspace:FindFirstChild("NPCs")
    local janus = wsNPCs and wsNPCs:FindFirstChild("robotmega superfan")
    if not janus then
        local rsNPCs = ReplicatedStorage:FindFirstChild("NPCs")
        local rsJanus = rsNPCs and rsNPCs:FindFirstChild("robotmega superfan")
        if rsJanus then
            if rsJanus:GetAttribute("NPCHidden") == true then
                return false, MSG_RS_HIDDEN, true
            end
            return false, MSG_NOT_STREAMED, false
        end
        return false, MSG_NO_MODEL, false
    end

    if janus:GetAttribute("NPCHidden") == true then
        return false, MSG_ATTR_HIDDEN, true
    end
    if janus:GetAttribute("LockedInteraction") == true or janus:GetAttribute("Destroyed") == true then
        return false, MSG_LOCKED, true
    end
    if not (janus:GetAttribute("Optimized") and janus:GetAttribute("NPCLoaded") and janus:GetAttribute("NPCReady")) then
        return false, MSG_LOADING, false
    end

    return true, MSG_AVAILABLE, false
end

local function asyncSendQuestWebhook()
    local ok, sentOk = pcall(sendDiscordWebhook, false)
    if ok and sentOk and lastCanQuest == true then
        hasNotifiedCurrentSpawn = true
    end
    isSendingWebhook = false
    sendingWebhookSince = 0
    if updateUINow then
        updateUINow(true)
    end
end

evaluateJanus = function(triggerSource)
    if not running or isRejoining then
        return
    end

    local okStatus, canQuest, reason, definiteUnavailable = pcall(checkJanusQuestStatus)
    if not okStatus then
        lastStatusText = "ĐANG THỬ QUÉT LẠI"
        lastDetailText = "[Lỗi tạm] " .. tostring(canQuest):sub(1, 55)
        if updateUINow then
            updateUINow(true)
        end
        return
    end

    lastCanQuest = canQuest
    lastStatusText = canQuest and "CÓ THỂ NHẬN NHIỆM VỤ" or "CHƯA SẴN SÀNG"
    lastDetailText = "[" .. (triggerSource or "Quét") .. "] " .. reason

    if isSendingWebhook and (os.clock() - sendingWebhookSince) >= WEBHOOK_HANG_TIMEOUT then
        isSendingWebhook = false
        sendingWebhookSince = 0
        lastWebhookOk = false
        lastWebhookText = "Quá thời gian chờ HTTP (>25s), đã mở khóa thử lại"
    end

    if canQuest then
        uncertainUnavailableSince = nil
        if botEnabled and not hasNotifiedCurrentSpawn and not isSendingWebhook then
            local now = os.clock()
            if (now - lastWebhookAttemptClock) >= WEBHOOK_RETRY_COOLDOWN then
                lastWebhookAttemptClock = now
                isSendingWebhook = true
                sendingWebhookSince = now
                task.spawn(asyncSendQuestWebhook)
            end
        end
    else
        if definiteUnavailable then
            hasNotifiedCurrentSpawn = false
            uncertainUnavailableSince = nil
            lastWebhookAttemptClock = -999
        else
            local now = os.clock()
            if not uncertainUnavailableSince then
                uncertainUnavailableSince = now
            elseif (now - uncertainUnavailableSince) >= UNCERTAIN_RESET_SECONDS then
                hasNotifiedCurrentSpawn = false
                lastWebhookAttemptClock = -999
            end
        end
    end

    if updateUINow then
        updateUINow(true)
    end
end

-- ============================================================================
-- PASSIVE LISTENERS (GỘP DEBOUNCE + TỰ ĐỘNG GẮN KHI AUTO-EXECUTE)
-- ============================================================================
local function runDeferredEval()
    passiveEvalQueued = false
    if running then
        evaluateJanus("Thay đổi")
    end
end

local function schedulePassiveEvaluate()
    if not running or passiveEvalQueued then
        return
    end
    passiveEvalQueued = true
    task.delay(0.15, runDeferredEval)
end

local function disconnectJanusAttrSignals()
    if janusHiddenConn then
        janusHiddenConn:Disconnect()
        janusHiddenConn = nil
    end
    if janusReadyConn then
        janusReadyConn:Disconnect()
        janusReadyConn = nil
    end
end

local function bindJanusAttrSignals(model)
    if not model or model.Name ~= "robotmega superfan" then
        return
    end
    disconnectJanusAttrSignals()
    janusHiddenConn = model:GetAttributeChangedSignal("NPCHidden"):Connect(schedulePassiveEvaluate)
    janusReadyConn = model:GetAttributeChangedSignal("NPCReady"):Connect(schedulePassiveEvaluate)
end

local function hookWorkspaceNPCs(wsNPCs)
    if not wsNPCs then
        return
    end
    local existing = wsNPCs:FindFirstChild("robotmega superfan")
    if existing then
        bindJanusAttrSignals(existing)
    end
    trackConn(wsNPCs.ChildAdded:Connect(function(child)
        if child.Name == "robotmega superfan" then
            bindJanusAttrSignals(child)
            schedulePassiveEvaluate()
        end
    end))
    trackConn(wsNPCs.ChildRemoved:Connect(function(child)
        if child.Name == "robotmega superfan" then
            disconnectJanusAttrSignals()
            schedulePassiveEvaluate()
        end
    end))
end

local function hookReplicatedNPCs(rsNPCs)
    if not rsNPCs then
        return
    end
    local existing = rsNPCs:FindFirstChild("robotmega superfan")
    if existing then
        bindJanusAttrSignals(existing)
    end
    trackConn(rsNPCs.ChildAdded:Connect(function(child)
        if child.Name == "robotmega superfan" then
            local wsNPCs = workspace:FindFirstChild("NPCs")
            if not (wsNPCs and wsNPCs:FindFirstChild("robotmega superfan")) then
                bindJanusAttrSignals(child)
            end
        end
    end))
end

local function hookBonusMomentsRemote(remotes)
    if not remotes or remotesWatcherConn then
        return
    end
    local bmRemote = remotes:FindFirstChild("BonusMomentsRemoteEvent")
    if bmRemote and bmRemote:IsA("RemoteEvent") then
        trackConn(bmRemote.OnClientEvent:Connect(function(momentName, action)
            if momentName == "Early Access" and (action == "Available" or action == "Completed" or action == "Loaded" or action == "State") then
                schedulePassiveEvaluate()
            end
        end))
        return
    end

    remotesWatcherConn = remotes.ChildAdded:Connect(function(child)
        if child.Name == "BonusMomentsRemoteEvent" and child:IsA("RemoteEvent") then
            if remotesWatcherConn then
                remotesWatcherConn:Disconnect()
                remotesWatcherConn = nil
            end
            trackConn(child.OnClientEvent:Connect(function(momentName, action)
                if momentName == "Early Access" and (action == "Available" or action == "Completed" or action == "Loaded" or action == "State") then
                    schedulePassiveEvaluate()
                end
            end))
        end
    end)
end

local function attachPassiveListeners()
    local wsNPCs = workspace:FindFirstChild("NPCs")
    if wsNPCs then
        hookWorkspaceNPCs(wsNPCs)
    else
        wsNpcWatcherConn = workspace.ChildAdded:Connect(function(child)
            if child.Name == "NPCs" then
                if wsNpcWatcherConn then
                    wsNpcWatcherConn:Disconnect()
                    wsNpcWatcherConn = nil
                end
                hookWorkspaceNPCs(child)
                schedulePassiveEvaluate()
            end
        end)
    end

    local rsNPCs = ReplicatedStorage:FindFirstChild("NPCs")
    if rsNPCs then
        hookReplicatedNPCs(rsNPCs)
    else
        rsNpcWatcherConn = ReplicatedStorage.ChildAdded:Connect(function(child)
            if child.Name == "NPCs" then
                if rsNpcWatcherConn then
                    rsNpcWatcherConn:Disconnect()
                    rsNpcWatcherConn = nil
                end
                hookReplicatedNPCs(child)
            end
        end)
    end

    local remotes = ReplicatedStorage:FindFirstChild("Remotes")
    if remotes then
        hookBonusMomentsRemote(remotes)
    else
        trackConn(ReplicatedStorage.ChildAdded:Connect(function(child)
            if child.Name == "Remotes" then
                hookBonusMomentsRemote(child)
            end
        end))
    end

    trackConn(workspace.ChildAdded:Connect(function(child)
        if child.Name == "DevBrosChilling" or child.Name == "EarlyAccessLocalScene" then
            schedulePassiveEvaluate()
        end
    end))
    trackConn(workspace.ChildRemoved:Connect(function(child)
        if child.Name == "DevBrosChilling" or child.Name == "EarlyAccessLocalScene" then
            schedulePassiveEvaluate()
        end
    end))

    trackConn(LocalPlayer:GetAttributeChangedSignal("CurrentLocation"):Connect(schedulePassiveEvaluate))
end

-- ============================================================================
-- TỐI ƯU ĐỒ HỌA TỐI ĐA & DỌN MAP THỪA (TỰ CHẠY KHI KHỞI ĐỘNG)
-- ============================================================================
local pruneRuntimeBloat, runOptimizeGraphicsTask
do
    local PROTECTED_MAP_CHILDREN = {
        Town = true,
        ["WaterBase-Plane"] = true,
        InvisWall = true
    }

local PROTECTED_WORLD_ORIGIN = {
    Locations = true,
    SafeZones = true,
    PlayerSpawns = true,
    EnemyRegions = true,
    EarlyAccessBonusMomentAssets = true,
    MiddleTownTreasureMapSteps = true,
    PersistentParts = true
}

local EXTRA_ISLAND_MODELS = {
    Colosseum = true,
    Desert = true,
    FanArt = true,
    Fountain = true,
    Ice = true,
    Magma = true,
    Prison = true,
    Boats = true,
    ChestModels = true,
    CloudPieces = true,
    CutParts = true,
    FishmenBubbles = true,
    SeaBeasts = true,
    SeaEvents = true,
    SlappingMinigameFolder = true,
    ActiveFishingSpots = true
}

local function safeDestroyInst(inst)
    inst:Destroy()
end

local function safeDisableAndDestroy(inst)
    inst.Enabled = false
    inst:Destroy()
end

local function safeClearMeshVisual(mesh)
    mesh.TextureID = ""
    mesh.RenderFidelity = Enum.RenderFidelity.Performance
end

local function safeSetLightingCompat()
    if type(sethiddenproperty) == "function" then
        sethiddenproperty(Lighting, "Technology", Enum.Technology.Compatibility)
    end
end

local function hideOtherCharacterVisuals(charObj)
    if not (charObj and charObj.Parent and charObj.Name ~= LocalPlayer.Name) then
        return 0
    end
    local count = 0
    local desc = charObj:GetDescendants()
    for j = 1, #desc do
        local d = desc[j]
        if d:IsA("BasePart") or d:IsA("Decal") then
            if d.Transparency < 1 then
                d.Transparency = 1
                count = count + 1
            end
        elseif d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") or d:IsA("Highlight") then
            if d.Enabled then
                d.Enabled = false
            end
        end
    end
    return count
end

local function handlePostEffectOrSky(item)
    if not (item and item.Parent) then
        return false
    end
    if item:IsA("PostEffect") then
        item.Enabled = false
        return false
    elseif item:IsA("Atmosphere") or item:IsA("Sky") or item:IsA("Clouds") then
        return pcall(safeDestroyInst, item)
    end
    return false
end

local function attachIncrementalPruners()
    if prunersAttached then
        return
    end
    prunersAttached = true

    local charsFolder = workspace:FindFirstChild("Characters")
    if charsFolder then
        trackConn(charsFolder.ChildAdded:Connect(function(ch)
            if running and mapOptimized and ch.Name ~= LocalPlayer.Name then
                task.delay(1.2, hideOtherCharacterVisuals, ch)
            end
        end))
    end

    local worldOrigin = workspace:FindFirstChild("_WorldOrigin")
    if worldOrigin then
        trackConn(worldOrigin.ChildAdded:Connect(function(ch)
            if running and mapOptimized and not PROTECTED_WORLD_ORIGIN[ch.Name] then
                task.defer(pcall, safeDestroyInst, ch)
            end
        end))
    end

    local mapFolder = workspace:FindFirstChild("Map")
    if mapFolder then
        trackConn(mapFolder.ChildAdded:Connect(function(ch)
            if running and mapOptimized and not PROTECTED_MAP_CHILDREN[ch.Name] then
                task.defer(pcall, safeDestroyInst, ch)
            end
        end))
    end

    trackConn(workspace.ChildAdded:Connect(function(ch)
        if running and mapOptimized and EXTRA_ISLAND_MODELS[ch.Name] then
            task.defer(pcall, safeDestroyInst, ch)
        end
    end))

    trackConn(Lighting.ChildAdded:Connect(function(item)
        if running and mapOptimized then
            task.defer(handlePostEffectOrSky, item)
        end
    end))
end

pruneRuntimeBloat = function()
    if not (running and mapOptimized) then
        return
    end
    local worldOrigin = workspace:FindFirstChild("_WorldOrigin")
    if worldOrigin then
        for _, ch in ipairs(worldOrigin:GetChildren()) do
            if not PROTECTED_WORLD_ORIGIN[ch.Name] then
                pcall(safeDestroyInst, ch)
            end
        end
    end
    local mapFolder = workspace:FindFirstChild("Map")
    if mapFolder then
        for _, ch in ipairs(mapFolder:GetChildren()) do
            if not PROTECTED_MAP_CHILDREN[ch.Name] then
                pcall(safeDestroyInst, ch)
            end
        end
    end
    for _, ch in ipairs(workspace:GetChildren()) do
        if EXTRA_ISLAND_MODELS[ch.Name] then
            pcall(safeDestroyInst, ch)
        end
    end
    local charsFolder = workspace:FindFirstChild("Characters")
    if charsFolder then
        for _, c in ipairs(charsFolder:GetChildren()) do
            hideOtherCharacterVisuals(c)
        end
    end
    for _, item in ipairs(Lighting:GetChildren()) do
        handlePostEffectOrSky(item)
    end
end

local function optimizeGraphicsAndMap()
    local removedCount = 0
    local tweakedCount = 0

    local wsNPCs = workspace:FindFirstChild("NPCs")
    local eaScene = workspace:FindFirstChild("EarlyAccessLocalScene")
    local worldOrigin = workspace:FindFirstChild("_WorldOrigin")
    local eaAssets = worldOrigin and worldOrigin:FindFirstChild("EarlyAccessBonusMomentAssets")
    local char = LocalPlayer.Character

    local function isProtected(inst)
        if char and (inst == char or inst:IsDescendantOf(char)) then
            return true
        end
        if wsNPCs and (inst == wsNPCs or inst:IsDescendantOf(wsNPCs)) then
            return true
        end
        if eaScene and (inst == eaScene or inst:IsDescendantOf(eaScene)) then
            return true
        end
        if eaAssets and (inst == eaAssets or inst:IsDescendantOf(eaAssets)) then
            return true
        end
        return false
    end

    -- 1. Xóa các đảo khác trong Workspace.Map (giữ lại Town, WaterBase-Plane, InvisWall)
    local mapFolder = workspace:FindFirstChild("Map")
    if mapFolder then
        local mapChildren = mapFolder:GetChildren()
        for i = 1, #mapChildren do
            local child = mapChildren[i]
            if not PROTECTED_MAP_CHILDREN[child.Name] and pcall(safeDestroyInst, child) then
                removedCount = removedCount + 1
            end
        end
    end

    -- 2. Xóa các cụm model đảo/biển không cần thiết ở cấp Workspace
    local wsChildren = workspace:GetChildren()
    for i = 1, #wsChildren do
        local child = wsChildren[i]
        if EXTRA_ISLAND_MODELS[child.Name] and pcall(safeDestroyInst, child) then
            removedCount = removedCount + 1
        end
    end

    -- 3. Dọn hiệu ứng rác trong Workspace._WorldOrigin
    if worldOrigin then
        local woChildren = worldOrigin:GetChildren()
        for i = 1, #woChildren do
            local child = woChildren[i]
            if not PROTECTED_WORLD_ORIGIN[child.Name] and pcall(safeDestroyInst, child) then
                removedCount = removedCount + 1
            end
        end
    end

    -- 4. Ẩn nhân vật người chơi khác để giảm tải GPU mobile
    local charsFolder = workspace:FindFirstChild("Characters")
    if charsFolder then
        local otherChars = charsFolder:GetChildren()
        for i = 1, #otherChars do
            tweakedCount = tweakedCount + hideOtherCharacterVisuals(otherChars[i])
        end
    end

    -- 5. Giảm đồ họa phần còn lại (giữ nguyên collider và ProximityPrompt của Town/JanusHideout)
    if mapFolder then
        local desc = mapFolder:GetDescendants()
        for i = 1, #desc do
            local inst = desc[i]
            if not isProtected(inst) then
                if inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam")
                    or inst:IsA("Smoke") or inst:IsA("Fire") or inst:IsA("Sparkles")
                    or inst:IsA("Explosion") or inst:IsA("PointLight") or inst:IsA("SpotLight") or inst:IsA("SurfaceLight") then
                    if pcall(safeDisableAndDestroy, inst) then
                        removedCount = removedCount + 1
                    end
                elseif inst:IsA("Decal") or inst:IsA("Texture") or inst:IsA("SurfaceAppearance") then
                    if not inst:FindFirstAncestor("TesterSign") and pcall(safeDestroyInst, inst) then
                        removedCount = removedCount + 1
                    end
                elseif inst:IsA("BasePart") then
                    inst.CastShadow = false
                    inst.Material = Enum.Material.SmoothPlastic
                    inst.Reflectance = 0
                    if inst:IsA("MeshPart") then
                        pcall(safeClearMeshVisual, inst)
                    end
                    tweakedCount = tweakedCount + 1
                end
            end
            if i % 350 == 0 then
                task.wait()
            end
        end
    end

    -- 6. Giảm Lighting, Terrain, Clouds, QualityLevel & áp dụng FPS tiết kiệm
    Lighting.GlobalShadows = false
    Lighting.FogEnd = 9e9
    Lighting.Brightness = 1
    Lighting.EnvironmentDiffuseScale = 0
    Lighting.EnvironmentSpecularScale = 0
    pcall(safeSetLightingCompat)

    local lightChildren = Lighting:GetChildren()
    for i = 1, #lightChildren do
        if handlePostEffectOrSky(lightChildren[i]) then
            removedCount = removedCount + 1
        end
    end

    local terrain = workspace.Terrain
    if terrain then
        terrain.WaterWaveSize = 0
        terrain.WaterWaveSpeed = 0
        terrain.WaterReflectance = 0
        terrain.WaterTransparency = 0
        local clouds = terrain:FindFirstChildOfClass("Clouds")
        if clouds and pcall(safeDestroyInst, clouds) then
            removedCount = removedCount + 1
        end
        if type(sethiddenproperty) == "function" then
            pcall(sethiddenproperty, terrain, "Decoration", false)
        end
    end

    pcall(function()
        settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
    end)

    mapOptimized = true
    attachIncrementalPruners()
    applyFpsSetting(lowFpsEnabled)
    return removedCount, tweakedCount
end

    runOptimizeGraphicsTask = function()
        if isOptimizing or not running then
            return
        end
        isOptimizing = true
        if optimizeBtnRef and optimizeBtnRef.Parent then
            optimizeBtnRef.Text = "Đang giảm đồ họa..."
        end
        local removed, tweaked = optimizeGraphicsAndMap()
        isOptimizing = false
        if optimizeBtnRef and optimizeBtnRef.Parent then
            optimizeBtnRef.Text = string.format("Đã giảm (-%d | %d)", removed, tweaked)
            optimizeBtnRef.BackgroundColor3 = COLOR_BTN_OPT_DONE
        end
        if updateUINow then
            updateUINow(true)
        end
    end
end

-- ============================================================================
-- GIAO DIỆN UI GỌN NHẸ CHO MOBILE & PC (TIẾNG VIỆT CÓ DẤU)
-- ============================================================================
local function resolveGuiParent()
    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and hui then
            return hui
        end
    end
    local coreOk = pcall(function()
        return CoreGui.Name
    end)
    if coreOk then
        return CoreGui
    end
    return LocalPlayer:WaitForChild("PlayerGui")
end

local function createUI()
    local guiParent = resolveGuiParent()

    local screenGui = Instance.new("ScreenGui")
    screenGui.Name = "JanusMonitorBotUI"
    screenGui.ResetOnSpawn = false
    screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    if type(syn) == "table" and type(syn.protect_gui) == "function" then
        pcall(syn.protect_gui, screenGui)
    end
    screenGui.Parent = guiParent

    local mainFrame = Instance.new("Frame")
    mainFrame.Name = "MainFrame"
    mainFrame.Size = UDim2.fromOffset(320, 382)
    mainFrame.Position = UDim2.new(0, 14, 0.5, -191)
    mainFrame.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
    mainFrame.BorderSizePixel = 0
    mainFrame.Active = true
    mainFrame.Parent = screenGui

    local uiScale = Instance.new("UIScale")
    uiScale.Parent = mainFrame

    local function updateViewportScale()
        local cam = workspace.CurrentCamera
        if not cam then
            return
        end
        local vp = cam.ViewportSize
        if vp.Y > 0 and vp.Y < 405 then
            uiScale.Scale = math.max(0.70, (vp.Y - 22) / 382)
        elseif vp.X > 0 and vp.X < 340 then
            uiScale.Scale = math.max(0.75, (vp.X - 16) / 320)
        else
            uiScale.Scale = 1
        end
    end
    updateViewportScale()
    if workspace.CurrentCamera then
        trackConn(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(updateViewportScale))
    end

    Instance.new("UICorner", mainFrame).CornerRadius = UDim.new(0, 8)
    local mainStroke = Instance.new("UIStroke", mainFrame)
    mainStroke.Color = Color3.fromRGB(58, 65, 82)
    mainStroke.Thickness = 1

    -- Thanh tiêu đề (hỗ trợ kéo bằng chuột hoặc cảm ứng)
    local titleBar = Instance.new("Frame")
    titleBar.Size = UDim2.new(1, 0, 0, 30)
    titleBar.BackgroundColor3 = Color3.fromRGB(30, 34, 44)
    titleBar.BorderSizePixel = 0
    titleBar.Parent = mainFrame

    Instance.new("UICorner", titleBar).CornerRadius = UDim.new(0, 8)
    local titleFix = Instance.new("Frame")
    titleFix.Size = UDim2.new(1, 0, 0, 8)
    titleFix.Position = UDim2.new(0, 0, 1, -8)
    titleFix.BackgroundColor3 = Color3.fromRGB(30, 34, 44)
    titleFix.BorderSizePixel = 0
    titleFix.Parent = titleBar

    local titleLabel = Instance.new("TextLabel")
    titleLabel.Size = UDim2.new(1, -66, 1, 0)
    titleLabel.Position = UDim2.fromOffset(10, 0)
    titleLabel.BackgroundTransparency = 1
    titleLabel.Font = Enum.Font.GothamBold
    titleLabel.Text = "Giám Sát NPC Janus"
    titleLabel.TextColor3 = Color3.fromRGB(235, 240, 250)
    titleLabel.TextSize = 13
    titleLabel.TextXAlignment = Enum.TextXAlignment.Left
    titleLabel.Parent = titleBar

    local minBtn = Instance.new("TextButton")
    minBtn.Size = UDim2.fromOffset(24, 22)
    minBtn.Position = UDim2.new(1, -54, 0.5, -11)
    minBtn.BackgroundColor3 = Color3.fromRGB(48, 54, 70)
    minBtn.Text = "-"
    minBtn.Font = Enum.Font.GothamBold
    minBtn.TextSize = 14
    minBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    minBtn.Parent = titleBar
    Instance.new("UICorner", minBtn).CornerRadius = UDim.new(0, 5)

    local closeBtn = Instance.new("TextButton")
    closeBtn.Size = UDim2.fromOffset(24, 22)
    closeBtn.Position = UDim2.new(1, -27, 0.5, -11)
    closeBtn.BackgroundColor3 = Color3.fromRGB(165, 52, 52)
    closeBtn.Text = "X"
    closeBtn.Font = Enum.Font.GothamBold
    closeBtn.TextSize = 12
    closeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    closeBtn.Parent = titleBar
    Instance.new("UICorner", closeBtn).CornerRadius = UDim.new(0, 5)

    -- Kéo thả khung (Mouse + Touch)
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

    -- Body Container (tổng chiều cao nội dung = 295px <= 298px)
    local body = Instance.new("Frame")
    body.Size = UDim2.new(1, -16, 1, -40)
    body.Position = UDim2.fromOffset(8, 34)
    body.BackgroundTransparency = 1
    body.Parent = mainFrame

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 4)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = body

    -- Thẻ Trạng Thái
    local statusCard = Instance.new("Frame")
    statusCard.Size = UDim2.new(1, 0, 0, 90)
    statusCard.BackgroundColor3 = Color3.fromRGB(29, 32, 41)
    statusCard.BorderSizePixel = 0
    statusCard.LayoutOrder = 1
    statusCard.Parent = body
    Instance.new("UICorner", statusCard).CornerRadius = UDim.new(0, 6)

    local npcBadge = Instance.new("TextLabel")
    npcBadge.Size = UDim2.new(1, -14, 0, 18)
    npcBadge.Position = UDim2.fromOffset(7, 4)
    npcBadge.BackgroundTransparency = 1
    npcBadge.Font = Enum.Font.GothamBold
    npcBadge.TextSize = 12
    npcBadge.TextXAlignment = Enum.TextXAlignment.Left
    npcBadge.TextColor3 = COLOR_YELLOW
    npcBadge.Text = "NPC Janus: Đang kiểm tra..."
    npcBadge.Parent = statusCard

    local detailLabel = Instance.new("TextLabel")
    detailLabel.Size = UDim2.new(1, -14, 0, 28)
    detailLabel.Position = UDim2.fromOffset(7, 23)
    detailLabel.BackgroundTransparency = 1
    detailLabel.Font = Enum.Font.Gotham
    detailLabel.TextSize = 11
    detailLabel.TextWrapped = true
    detailLabel.TextXAlignment = Enum.TextXAlignment.Left
    detailLabel.TextYAlignment = Enum.TextYAlignment.Top
    detailLabel.TextColor3 = Color3.fromRGB(190, 198, 214)
    detailLabel.Text = "..."
    detailLabel.Parent = statusCard

    local posInfoLabel = Instance.new("TextLabel")
    posInfoLabel.Size = UDim2.new(1, -14, 0, 18)
    posInfoLabel.Position = UDim2.fromOffset(7, 52)
    posInfoLabel.BackgroundTransparency = 1
    posInfoLabel.Font = Enum.Font.Gotham
    posInfoLabel.TextSize = 11
    posInfoLabel.TextTruncate = Enum.TextTruncate.AtEnd
    posInfoLabel.TextXAlignment = Enum.TextXAlignment.Left
    posInfoLabel.TextColor3 = Color3.fromRGB(150, 165, 190)
    posInfoLabel.Text = "Cách điểm: -- | Đứng chờ"
    posInfoLabel.Parent = statusCard

    local scanInfoLabel = Instance.new("TextLabel")
    scanInfoLabel.Size = UDim2.new(1, -14, 0, 16)
    scanInfoLabel.Position = UDim2.fromOffset(7, 71)
    scanInfoLabel.BackgroundTransparency = 1
    scanInfoLabel.Font = Enum.Font.GothamMedium
    scanInfoLabel.TextSize = 10
    scanInfoLabel.TextTruncate = Enum.TextTruncate.AtEnd
    scanInfoLabel.TextXAlignment = Enum.TextXAlignment.Left
    scanInfoLabel.TextColor3 = Color3.fromRGB(130, 200, 255)
    scanInfoLabel.Text = "Quét: 10s | Giờ: --:--:-- | Treo: 00:00:00 | CHƯA"
    scanInfoLabel.Parent = statusCard

    -- Ô Nhập Webhook
    local webhookBox = Instance.new("TextBox")
    webhookBox.Size = UDim2.new(1, 0, 0, 25)
    webhookBox.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
    webhookBox.BorderSizePixel = 0
    webhookBox.Font = Enum.Font.Gotham
    webhookBox.TextSize = 11
    webhookBox.PlaceholderText = "Dán link Discord Webhook vào đây..."
    webhookBox.PlaceholderColor3 = Color3.fromRGB(105, 112, 128)
    webhookBox.TextColor3 = Color3.fromRGB(235, 240, 250)
    webhookBox.ClearTextOnFocus = false
    webhookBox.TextTruncate = Enum.TextTruncate.AtEnd
    webhookBox.Text = DISCORD_WEBHOOK_URL
    webhookBox.LayoutOrder = 2
    webhookBox.Parent = body
    Instance.new("UICorner", webhookBox).CornerRadius = UDim.new(0, 6)
    local boxPad = Instance.new("UIPadding", webhookBox)
    boxPad.PaddingLeft = UDim.new(0, 8)
    boxPad.PaddingRight = UDim.new(0, 8)

    trackConn(webhookBox:GetPropertyChangedSignal("Text"):Connect(function()
        DISCORD_WEBHOOK_URL = webhookBox.Text
        pendingConfigSave = true
    end))
    trackConn(webhookBox.FocusLost:Connect(function()
        DISCORD_WEBHOOK_URL = webhookBox.Text
        pendingConfigSave = false
        saveLocalConfig()
    end))

    -- Ô Nhập Ping (nhiều mục cách nhau bởi /)
    local pingBox = Instance.new("TextBox")
    pingBox.Size = UDim2.new(1, 0, 0, 25)
    pingBox.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
    pingBox.BorderSizePixel = 0
    pingBox.Font = Enum.Font.Gotham
    pingBox.TextSize = 11
    pingBox.PlaceholderText = "Ping (vd: <@&ID_ROLE>/@here hoặc cách nhau bởi /)"
    pingBox.PlaceholderColor3 = Color3.fromRGB(105, 112, 128)
    pingBox.TextColor3 = Color3.fromRGB(235, 240, 250)
    pingBox.ClearTextOnFocus = false
    pingBox.TextTruncate = Enum.TextTruncate.AtEnd
    pingBox.Text = DISCORD_PING_TARGETS
    pingBox.LayoutOrder = 3
    pingBox.Parent = body
    Instance.new("UICorner", pingBox).CornerRadius = UDim.new(0, 6)
    local pingPad = Instance.new("UIPadding", pingBox)
    pingPad.PaddingLeft = UDim.new(0, 8)
    pingPad.PaddingRight = UDim.new(0, 8)

    trackConn(pingBox:GetPropertyChangedSignal("Text"):Connect(function()
        DISCORD_PING_TARGETS = pingBox.Text
        pendingConfigSave = true
    end))
    trackConn(pingBox.FocusLost:Connect(function()
        DISCORD_PING_TARGETS = pingBox.Text
        pendingConfigSave = false
        saveLocalConfig()
    end))

    local webhookLog = Instance.new("TextLabel")
    webhookLog.Size = UDim2.new(1, 0, 0, 15)
    webhookLog.BackgroundTransparency = 1
    webhookLog.Font = Enum.Font.Gotham
    webhookLog.TextSize = 10
    webhookLog.TextXAlignment = Enum.TextXAlignment.Left
    webhookLog.TextTruncate = Enum.TextTruncate.AtEnd
    webhookLog.TextColor3 = COLOR_GRAY
    webhookLog.Text = lastWebhookText
    webhookLog.LayoutOrder = 4
    webhookLog.Parent = body

    local autoExecStatusLabel = Instance.new("TextLabel")
    autoExecStatusLabel.Size = UDim2.new(1, 0, 0, 14)
    autoExecStatusLabel.BackgroundTransparency = 1
    autoExecStatusLabel.Font = Enum.Font.Gotham
    autoExecStatusLabel.TextSize = 10
    autoExecStatusLabel.TextXAlignment = Enum.TextXAlignment.Left
    autoExecStatusLabel.TextTruncate = Enum.TextTruncate.AtEnd
    autoExecStatusLabel.TextColor3 = autoExecState.installed and COLOR_GREEN or (autoExecState.sandboxed and COLOR_YELLOW or COLOR_GRAY)
    autoExecStatusLabel.Text = autoExecState.statusText
    autoExecStatusLabel.LayoutOrder = 5
    autoExecStatusLabel.Parent = body

    local function makeRowContainer(order, height)
        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, 0, 0, height)
        row.BackgroundTransparency = 1
        row.LayoutOrder = order
        row.Parent = body
        return row
    end

    local function makeButton(parent, size, pos, text, color, order)
        local btn = Instance.new("TextButton")
        btn.Size = size
        if pos then
            btn.Position = pos
        end
        btn.BackgroundColor3 = color
        btn.BorderSizePixel = 0
        btn.Font = Enum.Font.GothamBold
        btn.TextSize = 11
        btn.TextColor3 = Color3.fromRGB(255, 255, 255)
        btn.Text = text
        if order then
            btn.LayoutOrder = order
        end
        btn.Parent = parent
        Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)
        return btn
    end

    local row1 = makeRowContainer(6, 26)
    local toggleBotBtn = makeButton(row1, UDim2.new(0.5, -3, 1, 0), UDim2.fromScale(0, 0), "Bot: ĐANG BẬT", COLOR_BTN_ON)
    local testWebhookBtn = makeButton(row1, UDim2.new(0.5, -3, 1, 0), UDim2.new(0.5, 3, 0, 0), "Test Webhook", Color3.fromRGB(68, 102, 198))

    local row2 = makeRowContainer(7, 26)
    local scanNowBtn = makeButton(row2, UDim2.new(0.5, -3, 1, 0), UDim2.fromScale(0, 0), "Quét Ngay", Color3.fromRGB(72, 78, 96))
    local optimizeBtn = makeButton(row2, UDim2.new(0.5, -3, 1, 0), UDim2.new(0.5, 3, 0, 0), AUTO_OPTIMIZE_ON_START and "Đang giảm đồ họa..." or "Giảm Đồ Họa", Color3.fromRGB(185, 118, 38))
    optimizeBtnRef = optimizeBtn

    local row3 = makeRowContainer(8, 26)
    local rejoinBtn = makeButton(row3, UDim2.new(0.5, -3, 1, 0), UDim2.fromScale(0, 0), autoRejoinEnabled and "Auto Rejoin: BẬT" or "Auto Rejoin: TẮT", autoRejoinEnabled and COLOR_BTN_ON or COLOR_BTN_OFF)
    local autoExecBtn = makeButton(row3, UDim2.new(0.5, -3, 1, 0), UDim2.new(0.5, 3, 0, 0), autoExecEnabled and "Auto Exec: BẬT" or "Auto Exec: TẮT", autoExecEnabled and COLOR_BTN_ON or COLOR_BTN_OFF)

    local row4 = makeRowContainer(9, 26)
    local fpsBtn = makeButton(row4, UDim2.new(0.5, -3, 1, 0), UDim2.fromScale(0, 0), lowFpsEnabled and "FPS: 15 (Siêu nhẹ)" or "FPS: Tối đa (60)", lowFpsEnabled and COLOR_BTN_ON or COLOR_BTN_RENDER_ON)
    local copyAutoExecBtn = makeButton(row4, UDim2.new(0.5, -3, 1, 0), UDim2.new(0.5, 3, 0, 0), "Cài / Chép AutoExec", Color3.fromRGB(78, 92, 138))

    local renderBtn = makeButton(body, UDim2.new(1, 0, 0, 24), nil, render3dDisabled and "3D Render: ĐANG TẮT (Siêu nhẹ GPU - Bấm để bật)" or "3D Render: ĐANG BẬT (Tắt để treo 24/7 siêu nhẹ)", render3dDisabled and COLOR_BTN_RENDER_OFF or COLOR_BTN_RENDER_ON, 10)
    if render3dDisabled then
        pcall(function()
            RunService:Set3dRenderingEnabled(false)
        end)
    end

    -- Cache giá trị UI trước đó để tránh gán Property lặp gây tốn CPU/bridge
    local prevBadgeText, prevBadgeColor
    local prevDetailText
    local prevPosText
    local prevScanText
    local prevWebhookText, prevWebhookOk
    local prevAutoExecText

    updateUINow = function(force)
        if not running or minimized or not screenGui.Parent then
            return
        end

        local targetBadgeText = (lastCanQuest ~= nil or isRejoining) and ("NPC Janus: " .. lastStatusText) or "NPC Janus: Đang kiểm tra..."
        local targetBadgeColor = isRejoining and COLOR_RED or ((lastCanQuest == true) and COLOR_GREEN or ((lastCanQuest == false) and COLOR_ORANGE or COLOR_YELLOW))
        if force or targetBadgeText ~= prevBadgeText then
            prevBadgeText = targetBadgeText
            npcBadge.Text = targetBadgeText
        end
        if force or targetBadgeColor ~= prevBadgeColor then
            prevBadgeColor = targetBadgeColor
            npcBadge.TextColor3 = targetBadgeColor
        end

        if force or lastDetailText ~= prevDetailText then
            prevDetailText = lastDetailText
            detailLabel.Text = lastDetailText
        end

        local _, root = refreshCharacterCache()
        local distText = "--"
        local moveState = "Đứng chờ"
        if root then
            local d = (root.Position - TARGET_POSITION).Magnitude
            local roundedD = math.floor(d * 2 + 0.5) / 2
            distText = string.format("%.1f studs", roundedD)
            if isRejoining then
                moveState = "Đang vào lại game"
            elseif isFlying then
                moveState = "Đang bay tới điểm"
            elseif d <= ARRIVAL_BUFFER_STUDS then
                moveState = "Đã tới (Đứng im)"
            elseif not botEnabled then
                moveState = "Bot đang tắt"
            else
                moveState = "Chờ bay vào vùng"
            end
        end
        local targetPosText = "Cách điểm: " .. distText .. " | " .. moveState
        if force or targetPosText ~= prevPosText then
            prevPosText = targetPosText
            posInfoLabel.Text = targetPosText
        end

        local targetScanText = string.format(
            "Quét: %ds | Giờ: %s | Treo: %s | %s",
            math.max(0, math.ceil(nextScanCountdown)),
            extTime.format(false),
            formatDuration(os.clock() - startClock),
            hasNotifiedCurrentSpawn and "RỒI" or "CHƯA"
        )
        if force or targetScanText ~= prevScanText then
            prevScanText = targetScanText
            scanInfoLabel.Text = targetScanText
        end

        if force or lastWebhookText ~= prevWebhookText then
            prevWebhookText = lastWebhookText
            webhookLog.Text = lastWebhookText
        end
        if force or lastWebhookOk ~= prevWebhookOk then
            prevWebhookOk = lastWebhookOk
            if lastWebhookOk == true then
                webhookLog.TextColor3 = COLOR_GREEN
            elseif lastWebhookOk == false then
                webhookLog.TextColor3 = COLOR_RED
            else
                webhookLog.TextColor3 = COLOR_GRAY
            end
        end
        if force or autoExecState.statusText ~= prevAutoExecText then
            prevAutoExecText = autoExecState.statusText
            autoExecStatusLabel.Text = autoExecState.statusText
            autoExecStatusLabel.TextColor3 = autoExecState.installed and COLOR_GREEN or (autoExecState.sandboxed and COLOR_YELLOW or COLOR_GRAY)
        end
    end

    trackConn(minBtn.MouseButton1Click:Connect(function()
        minimized = not minimized
        body.Visible = not minimized
        mainFrame.Size = minimized and UDim2.fromOffset(320, 30) or UDim2.fromOffset(320, 382)
        minBtn.Text = minimized and "+" or "-"
        if not minimized then
            updateUINow(true)
        end
    end))

    trackConn(toggleBotBtn.MouseButton1Click:Connect(function()
        botEnabled = not botEnabled
        if not botEnabled then
            stopFlying()
            toggleBotBtn.Text = "Bot: ĐANG TẮT"
            toggleBotBtn.BackgroundColor3 = COLOR_BTN_OFF
        else
            toggleBotBtn.Text = "Bot: ĐANG BẬT"
            toggleBotBtn.BackgroundColor3 = COLOR_BTN_ON
            ensureFlyStarted()
            evaluateJanus("Tiếp tục")
        end
        updateUINow(true)
    end))

    trackConn(testWebhookBtn.MouseButton1Click:Connect(function()
        if isTestingWebhook then
            return
        end
        isTestingWebhook = true
        DISCORD_WEBHOOK_URL = webhookBox.Text
        DISCORD_PING_TARGETS = pingBox.Text
        pendingConfigSave = false
        saveLocalConfig()
        testWebhookBtn.Text = "Đang gửi..."
        task.spawn(function()
            sendDiscordWebhook(true)
            testWebhookBtn.Text = "Test Webhook"
            isTestingWebhook = false
            updateUINow(true)
        end)
    end))

    trackConn(scanNowBtn.MouseButton1Click:Connect(function()
        nextScanCountdown = SCAN_INTERVAL_SECONDS
        evaluateJanus("Thủ công")
    end))

    trackConn(optimizeBtn.MouseButton1Click:Connect(function()
        task.spawn(runOptimizeGraphicsTask)
    end))

    trackConn(rejoinBtn.MouseButton1Click:Connect(function()
        autoRejoinEnabled = not autoRejoinEnabled
        rejoinBtn.Text = autoRejoinEnabled and "Auto Rejoin: BẬT" or "Auto Rejoin: TẮT"
        rejoinBtn.BackgroundColor3 = autoRejoinEnabled and COLOR_BTN_ON or COLOR_BTN_OFF
        saveLocalConfig()
    end))

    trackConn(autoExecBtn.MouseButton1Click:Connect(function()
        autoExecEnabled = not autoExecEnabled
        autoExecBtn.Text = autoExecEnabled and "Auto Exec: BẬT" or "Auto Exec: TẮT"
        autoExecBtn.BackgroundColor3 = autoExecEnabled and COLOR_BTN_ON or COLOR_BTN_OFF
        installAutoExecFile()
        saveLocalConfig()
        updateUINow(true)
    end))

    trackConn(fpsBtn.MouseButton1Click:Connect(function()
        lowFpsEnabled = not lowFpsEnabled
        local okFps = applyFpsSetting(lowFpsEnabled)
        if okFps then
            fpsBtn.Text = lowFpsEnabled and "FPS: 15 (Siêu nhẹ)" or "FPS: Tối đa (60)"
        else
            fpsBtn.Text = "FPS Cap: K.hỗ trợ"
        end
        fpsBtn.BackgroundColor3 = lowFpsEnabled and COLOR_BTN_ON or COLOR_BTN_RENDER_ON
        saveLocalConfig()
    end))

    trackConn(copyAutoExecBtn.MouseButton1Click:Connect(function()
        DISCORD_WEBHOOK_URL = webhookBox.Text
        DISCORD_PING_TARGETS = pingBox.Text
        saveLocalConfig()
        local okInst = installAutoExecFile()
        local okClip = copyTextToClipboard(buildAutoExecLoaderCode(true))
        if okInst then
            copyAutoExecBtn.Text = "Đã cài AutoExec!"
        elseif okClip then
            copyAutoExecBtn.Text = "Đã chép vào Clipboard!"
        else
            copyAutoExecBtn.Text = "Đã lưu Workspace/"
        end
        updateUINow(true)
        task.delay(2.5, function()
            if running and copyAutoExecBtn.Parent then
                copyAutoExecBtn.Text = "Cài / Chép AutoExec"
            end
        end)
    end))

    trackConn(renderBtn.MouseButton1Click:Connect(function()
        render3dDisabled = not render3dDisabled
        pcall(function()
            RunService:Set3dRenderingEnabled(not render3dDisabled)
        end)
        if render3dDisabled then
            renderBtn.Text = "3D Render: ĐANG TẮT (Siêu nhẹ GPU - Bấm để bật)"
            renderBtn.BackgroundColor3 = COLOR_BTN_RENDER_OFF
        else
            renderBtn.Text = "3D Render: ĐANG BẬT (Tắt để treo 24/7 siêu nhẹ)"
            renderBtn.BackgroundColor3 = COLOR_BTN_RENDER_ON
        end
        saveLocalConfig()
    end))

    local function destroyAll()
        running = false
        botEnabled = false
        isRejoining = false
        optimizeBtnRef = nil
        stopFlying()
        disconnectJanusAttrSignals()
        if wsNpcWatcherConn then
            wsNpcWatcherConn:Disconnect()
            wsNpcWatcherConn = nil
        end
        if rsNpcWatcherConn then
            rsNpcWatcherConn:Disconnect()
            rsNpcWatcherConn = nil
        end
        if remotesWatcherConn then
            remotesWatcherConn:Disconnect()
            remotesWatcherConn = nil
        end
        applyFpsSetting(false)
        pcall(function()
            RunService:Set3dRenderingEnabled(true)
        end)
        for i = 1, #persistentConns do
            pcall(function()
                persistentConns[i]:Disconnect()
            end)
        end
        table.clear(persistentConns)
        if screenGui and screenGui.Parent then
            screenGui:Destroy()
        end
    end

    trackConn(closeBtn.MouseButton1Click:Connect(destroyAll))
    _G.__JanusMonitorCleanup = destroyAll
end

-- ============================================================================
-- KHỞI CHẠY HỆ THỐNG (TỰ ĐỌC CONFIG, ĐỒNG BỘ GIỜ NGOÀI, TỰ CÀI AUTOEXEC & REJOIN)
-- ============================================================================
loadLocalConfig()
if autoExecEnabled then
    pcall(installAutoExecFile)
end
applyFpsSetting(lowFpsEnabled)
task.spawn(extTime.sync, true)
createUI()
attachRejoinAndAutoExecListeners()
attachPassiveListeners()
ensureFlyStarted()
evaluateJanus("Khởi tạo")

-- Tự động giảm hết đồ họa ngay khi bật (chờ Map/Town tải tối đa 5s để dọn sạch triệt để)
if AUTO_OPTIMIZE_ON_START then
    task.spawn(function()
        local mapObj = workspace:FindFirstChild("Map")
        local waitStart = os.clock()
        while running and (os.clock() - waitStart) < 5 do
            if mapObj and mapObj:FindFirstChild("Town") then
                break
            end
            task.wait(0.25)
            mapObj = workspace:FindFirstChild("Map")
        end
        if not running then
            return
        end
        pcall(runOptimizeGraphicsTask)
    end)
end

local function runMonitorTick()
    if pendingConfigSave then
        pendingConfigSave = false
        saveLocalConfig()
    end

    -- Kiểm tra dự phòng nếu bị ngắt kết nối mà sự kiện Prompt không kích hoạt kịp
    if autoRejoinEnabled and not isRejoining then
        local okErr, errCode = pcall(function()
            return GuiService:GetErrorCode()
        end)
        if okErr and errCode ~= nil and errCode ~= Enum.ConnectionError.OK then
            scheduleAutoRejoin("ConnectionError: " .. tostring(errCode))
            return
        end
    end

    if botEnabled and not isRejoining then
        if not isFlying then
            ensureFlyStarted()
        end

        nextAntiAfkCountdown = nextAntiAfkCountdown - 1
        if nextAntiAfkCountdown <= 0 then
            nextAntiAfkCountdown = ANTI_AFK_INTERVAL
            pulseAntiAfk()
        end

        nextScanCountdown = nextScanCountdown - 1
        if nextScanCountdown <= 0 then
            nextScanCountdown = SCAN_INTERVAL_SECONDS
            evaluateJanus("Quét 10s")
        end

        nextJanitorCountdown = nextJanitorCountdown - 1
        if nextJanitorCountdown <= 0 then
            nextJanitorCountdown = JANITOR_INTERVAL_SECONDS
            pruneRuntimeBloat()
        end
    end

    updateUINow(false)
end

task.spawn(function()
    while running do
        task.wait(1)
        if not running then
            break
        end
        local okTick, errTick = pcall(runMonitorTick)
        if not okTick then
            lastDetailText = "[Khôi phục vòng lặp] " .. tostring(errTick):sub(1, 55)
        end
    end
end)
