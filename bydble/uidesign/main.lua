------------------------------------------------------------
-- 此版本采取使用手机连接AP进行配置的方式
-- AP名称为DASH_MAC, 密码114514..
-- HTTP_SRV API见wlanfuc.lua
------------------------------------------------------------
PROJECT = "BYD"
VERSION = "1.0.0"
-- sys库是标配
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化watchdog设置为15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s喂一次狗
end

require "drv"

STATUS = {
    MAC = "", -- 本机MAC

    BAT_MAC = "", -- 电池MAC
    BAT_NAME = "" -- 电池名称
}

scanResults = {} -- { {name=, mac=, rssi=}, ... }
scanBusy = false -- 扫描进行中标志, 防止并发扫描
ui = {} -- UI内的组件列表

require "tools"
require "ui" -- screen/buildUI/updateDash/updateDashAdv/dashClear/setSta
--   require 即建界面并自动播 5s 开机动画(车右入→镜头同速巡航→左出 + 暖黄气流粒子); 动画期间
--   startConfigScr 自动挂起, 播完补显(无需在此额外调用)

-- 记录扫描结果 (scan 事件上报顺序为 name, rssi, mac)
local function addDevice(name, rssi, mac)
    table.insert(scanResults, {
        name = name,
        mac = mac,
        rssi = rssi
    })
end

-- 启动后台扫描
function startScan()
    if scanBusy then
        record("扫描进行中, 忽略重复请求")
        return false, "扫描进行中"
    end
    scanBusy = true
    scanResults = {}
    record("发起扫描")
    local ok = bydble.scan(15000)
    if not ok then
        record("扫描失败")
    else
        record("开始扫描")
    end
    return ok
end

require "wlanfuc"

local CHARGE_NAMES = {
    [0] = "静置",
    [1] = "充电中",
    [2] = "放电中"
}

-----------------------------------------------------------
-- bydble 事件注册
------------------------------------------------------------
sys.taskInit(function()
    pcall(function()
        fskv.init()
    end)

    -- 2.5Hz 实时刷新(400ms): 电压/电流/温度/压差/SoC 每轮都读;
    -- 电芯电压/均衡/探针/循环次数走全量轮, 约 10 轮(4s)补齐一次
    bydble.interval(400)

    -- 扫描结果经事件上报(含名称/RSSI/MAC)
    bydble.on("scan", function(name, rssi, mac)
        addDevice(name, rssi, mac)
    end)
    bydble.on("scan_done", function()
        record("扫描结束")
        setSta("扫描结束")
        scanBusy = false
    end)

    bydble.on("found", function(name)
        record("自动发现 " .. tostring(name))
    end)

    -- 链路就绪
    bydble.on("connected", function(mtu)
        record("已连接 MTU=" .. mtu)
        setSta("已连接, 轮询中")
    end)

    bydble.on("disconnected", function(reason)
        record("断链 0x" .. string.format("%02X", reason))
        setSta("断开, 自动重连")
        dashClear()
    end)

    -- 广播快照(免连接): 记录到历史, 刷新循环会用于离线兜底显示
    bydble.on("adv", function(v, soc)
        record(string.format("广播 %.2fV %.1f%%", v, soc))
    end)

    -- 首轮有效数据到达
    bydble.on("ready", function()
        record("首轮数据到达")
        setSta("在线")
    end)

    -- 原始寄存器读验证
    bydble.on("read", function(addr, payload)
        record(string.format("raw %04X %dB %s", addr, payload and #payload or 0,
            payload and payload:sub(1, 8):toHex() or ""))
    end)
    bydble.on("read_timeout", function(addr)
        record(string.format("raw %04X 超时", addr))
    end)

    local mac, name = getDev(true)
    if name then
        log.info("bydble", "日常模式: 定点连接", name, string.toHex(mac))
        local ok = bydble.connect(name, mac)
        if ok then
            record("连接 " .. name)
            setSta("连接 " .. name)
        else
            log.info("bydble", "连接失败, 扫描并选择电池")
            startConfigScr()
            startScan()
        end
    else
        startScan()
        record("无记忆, 扫描并选择电池")
        log.info("bydble", "首次使用: 扫描并选择电池")
        startConfigScr()
    end
end)

------------------------------------------------------------
-- 仪表盘刷新循环
--   数据侧: bydble 2.5Hz 快轮询(400ms, 电压/电流/温度/压差/SoC),
--           电芯/均衡/探针/循环 由全量轮约 4s 补齐一次
--   显示侧: 100ms 采样一次, 只在快照 tick 变化时重绘
------------------------------------------------------------
sys.taskInit(function()
    local logTick = 0
    local lastTick = -1
    local lastAdv = ""
    local lastCells = ""
    while 1 do
        sys.wait(100)
        local info = bydble.info()
        if info then
            local fresh = (info.time and info.time ~= lastTick) and true or false
            if fresh then
                lastTick = info.time
            end
            if info.voltage then
                -- 在线: 只在快照 tick 变化时重绘(100ms 采样, 400ms 数据)
                if fresh then
                    updateDash(info)
                end
            elseif info.adv_voltage then
                -- 离线兜底: 广播快照变化时才重绘
                local key = tostring(info.adv_voltage) .. "/" .. tostring(info.adv_soc)
                if key ~= lastAdv then
                    lastAdv = key
                    updateDashAdv(info)
                end
            end
            logTick = logTick + 1
            if logTick >= 50 then
                logTick = 0
                log.info("bydble", json.encode(info))
            end
        end
    end
end)

-- 启动系统主循环
sys.run()
