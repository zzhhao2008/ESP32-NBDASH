------------------------------------------------------------
-- UI 演示模式 (不连接电池, 用虚拟数据驱动 ui.lua)
--   用法: 把本文件临时改名为 main.lua 打包(或与 main.lua 互换文件名)即可上电自动播放
--   60s 一循环: 充电 -> 放电 -> 静置 -> 低电量放电 -> 高温告警 -> 离线广播 -> 重来
--   看真机配色/字号/排版是否满意, 满意后换回 main.lua 即可
------------------------------------------------------------
PROJECT = "BYD"
VERSION = "1.0.0-demo"
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化watchdog设置为15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s喂一次狗
end

require "drv"

STATUS = {
    MAC = "DEMO", -- 本机MAC
    BAT_MAC = "", -- 电池MAC
    BAT_NAME = "DEMO" -- 电池名称
}

scanResults = {}
ui = {}

require "tools"
require "ui" -- screen/buildUI/updateDash/updateDashAdv/dashClear/setSta

local CYCLE = 60 -- 演示一轮的秒数

local function lerp(a, b, k)
    return a + (b - a) * k
end

-- 在 [t0,t1] 区间内把 a 线性过渡到 b
local function seg(t, t0, t1, a, b)
    return lerp(a, b, clamp((t - t0) / (t1 - t0), 0, 1))
end

------------------------------------------------------------
-- 虚拟数据: t = 0..CYCLE 秒, 返回 (info表, 是否离线广播态)
--   电压按 68V + SoC*0.19 虚拟, 电流由功率/电压反推
------------------------------------------------------------
function DEMO_SNAP(t)
    local mode, soc, power, tmax

    if t < 14 then -- 充电: SoC 42%→76%, 功率 980W→430W, 温度升到 33℃
        mode, soc, power = 1, seg(t, 0, 14, 42, 76), seg(t, 0, 14, 980, 430)
        tmax = seg(t, 0, 14, 27, 33)
    elseif t < 30 then -- 放电: SoC 76%→44%, 功率 -420W→-1400W
        mode, soc, power = 2, seg(t, 14, 30, 76, 44), -seg(t, 14, 30, 420, 1400)
        tmax = seg(t, 14, 30, 33, 31)
    elseif t < 38 then -- 静置: 0W
        mode, soc, power, tmax = 0, 44, 0, 30
    elseif t < 46 then -- 低电量放电: SoC 30%→9%, 压差随之变大
        mode, soc, power, tmax = 2, seg(t, 38, 46, 30, 9), -980, 31
    elseif t < 52 then -- 高温告警: 温度冲到 57℃
        mode, soc, power = 2, 28, -700
        tmax = seg(t, 46, 52, 44, 57)
    else -- 离线: 只有广播快照(SoC/电压)
        local asc = seg(t, 52, CYCLE, 27, 25)
        return { adv_soc = asc, adv_voltage = 68 + asc * 0.19 }, true
    end

    local v = 68 + soc * 0.19
    return {
        soc = soc,
        voltage = v,
        current = power / v,
        power = power,
        charge_state = mode,
        temp_min = tmax - 3.4,
        temp_max = tmax,
        delta = math.max(4, math.floor(6 + (40 - soc) * 1.2)),
        time = math.floor(t * 2.5)
    }, false
end

------------------------------------------------------------
-- 演示主循环: 与 main.lua 的刷新循环同节奏(400ms 一帧)
------------------------------------------------------------
sys.taskInit(function()
    sys.wait(300)
    setSta("在线")
    log.info("demo", "UI 演示模式启动, 一轮 " .. CYCLE .. "s")

    local t = 0
    local offline = false
    while true do
        local info, isAdv = DEMO_SNAP(t)
        if isAdv then
            if not offline then
                offline = true
                setSta("断开, 广播兜底")
                log.info("demo", "离线广播场景")
            end
            updateDashAdv(info)
        else
            if offline then
                offline = false
                setSta("在线")
                log.info("demo", "恢复在线")
            end
            updateDash(info)
        end
        t = t + 0.4
        if t >= CYCLE then
            t = 0
        end
        sys.wait(400)
    end
end)

-- 启动系统主循环
sys.run()
