-- JanusMonitor_AutoExec (Chép file này vào thư mục autoexec của Executor trên máy/điện thoại)
-- Tự động chờ game tải xong, đọc lại cấu hình JanusMonitor_Config.json đã lưu và khởi chạy script 24/7
if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local lp = Players.LocalPlayer
while not lp do
    task.wait(0.25)
    lp = Players.LocalPlayer
end

task.wait(3)

local RAW_URL = "https://raw.githubusercontent.com/TheHilichurl/Roblox_Script/main/JanusMonitorBot.min.lua"
for _ = 1, 10 do
    local ok, src = pcall(function()
        return game:HttpGet(RAW_URL)
    end)
    if ok and type(src) == "string" and #src > 200 then
        local fn = loadstring(src)
        if fn then
            fn()
            return
        end
    end
    task.wait(3)
end
