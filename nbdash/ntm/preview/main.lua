------------------------------------------------------------
-- NBDASH NTM 主题演示专用 main.lua (不连车, 虚拟遥测驱动 ui.lua)
--
-- 用法(做演示固件):
--   把本文件复制成上层目录的 main.lua(替换真实车机入口), 保留 ui.lua / drv.lua /
--   JBM56.bin 一起打包即可上电自动循环播放。
--   本文件不 require wlanfuc, 不初始化蓝牙/配网, 只跑 UI + 虚拟数据。
--
-- 一轮 84s 时间轴(与 preview/preview.html 同步):
--    0 ~  5   P 驻车(锁定, 琥珀 PARK 签 + P 档)
--    5 ~ 11   A 助力推行(绿, 起步 0→11 km/h, 功率约 0.3 kW)
--   11 ~ 19   E 节能模式(绿, 23 km/h, 功率约 0.6 kW)
--   19 ~ 27   D 通勤模式(蓝, 26→43 km/h, 功率约 1.0 kW)
--   27 ~ 35   S 运动模式(红, 40→74 km/h, 功率升至 1.9 kW, 未触发 Boost)
--   35 ~ 47   X 自定义模式红色(红), 全油门 74→98 km/h, 功率 2.1→5.7 kW
--             ≥2000W 触发 BOOST ACTIVE + 上下能量带 + 车速下辉光 + 红栅格
--   47 ~ 54   S 运动模式 · 高速巡航: 94→80 km/h, 功率约 1.45 kW, 退出 Boost
--   54 ~ 62   D 通勤模式 · 动能回收: 64→15 km/h, 功率 -0.5→-1.25 kW, 绿条+负值
--   62 ~ 68   E 节能模式 · 低电告警场景: 电量 18% 红色, 1 格电量, 续航 9 km
--   68 ~ 72   离线: setSta("断开, 自动重连") + dashClear("离线, 自动重连中…")
--   72 ~ 84   恢复在线: D 通勤模式 0→22 km/h, 完轮后回到 0s
--
-- 档位: 0=A 助力推行/绿, 1=E 节能模式/绿, 2=D 通勤模式/蓝,
--       3=S 运动模式/红, 4+=X 自定义模式/红。
------------------------------------------------------------
PROJECT = "NBDASH_NTM_DEMO"
VERSION = "1.0.0-demo"
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化 watchdog 设置为 15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s 喂一次狗
end

require "drv"

ui = {}
require "ui" -- buildUI 在 require 时执行

local CYCLE = 84 -- 演示一轮秒数
local OFFLINE_A, OFFLINE_B = 68, 72

local function clamp(v, lo, hi)
    if v < lo then
        return lo
    elseif v > hi then
        return hi
    end
    return v
end

local function lerp(a, b, k)
    return a + (b - a) * k
end

-- 线性段
local function seg(t, t0, t1, a, b)
    return lerp(a, b, clamp((t - t0) / (t1 - t0), 0, 1))
end

-- smoothstep 缓入缓出段
local function smoothSeg(t, t0, t1, a, b)
    local u = clamp((t - t0) / (t1 - t0), 0, 1)
    return lerp(a, b, u * u * (3 - 2 * u))
end

------------------------------------------------------------
-- 演示时间轴
------------------------------------------------------------
function DEMO_PHASE(t)
    if t < 5 then
        return "P 驻车"
    elseif t < 11 then
        return "A 助力推行"
    elseif t < 19 then
        return "E 节能模式"
    elseif t < 27 then
        return "D 通勤模式"
    elseif t < 35 then
        return "S 运动模式"
    elseif t < 47 then
        return "X 自定义模式 · BOOST"
    elseif t < 54 then
        return "S 运动模式 · 高速巡航"
    elseif t < 62 then
        return "D 通勤模式 · 动能回收"
    elseif t < 68 then
        return "E 节能模式 · 低电告警"
    elseif t < 72 then
        return "离线 · 自动重连中"
    end
    return "D 恢复在线"
end

-- 时间轴快照: 返回 info, offline
--   offline=true 时 info 为 nil; info 形状同 nbdash.info() 的裁剪版
function DEMO_SNAP(t)
    if t >= OFFLINE_A and t < OFFLINE_B then
        return nil, true
    end

    local locked, gear = false, 0
    local speed, power, battery, range = 0, 0, 76, 41
    local trip = 12.3 + t * 0.008

    if t < 5 then
        locked, gear, speed, power, battery, range = true, 0, 0, 0, 78, 43
    elseif t < 11 then
        gear = 0
        local u = clamp((t - 5) / 2.2, 0, 1)
        speed = 11 * (u * u * (3 - 2 * u)) + 0.8 * math.sin((t - 7.2) * 1.8)
        power = seg(t, 5, 6.2, 120, 330) + 30 * math.sin((t - 5) * 2.1)
        battery, range = 77, 42
    elseif t < 19 then
        gear = 1
        speed = 23 + 2.2 * math.sin((t - 11) * 0.9)
        power = 560 + 70 * math.sin((t - 11) * 1.4)
        battery, range = 75, 41
    elseif t < 27 then
        gear = 2
        speed = smoothSeg(t, 19, 22, 26, 43) + 2.0 * math.sin((t - 22) * 1.1)
        power = smoothSeg(t, 19, 22, 600, 1050) + 110 * math.sin((t - 19) * 1.5)
        battery, range = 72, 39
    elseif t < 35 then
        gear = 3
        speed = smoothSeg(t, 27, 31.5, 40, 74) + 1.2 * math.sin((t - 31.5) * 1.3)
        power = smoothSeg(t, 27, 31.5, 1000, 1900) + 60 * math.sin((t - 27) * 1.7)
        battery, range = 68, 37
    elseif t < 47 then
        gear = 4
        if t < 40.5 then
            speed = smoothSeg(t, 35, 40.5, 74, 98)
        else
            speed = 98 + 1.6 * math.sin((t - 40.5) * 1.4)
        end
        if t < 39.5 then
            power = smoothSeg(t, 35, 39.5, 2100, 5700)
        else
            power = 5700 + 130 * math.sin((t - 39.5) * 2.2)
        end
        battery, range = 60, 33
    elseif t < 54 then
        gear = 3
        speed = smoothSeg(t, 47, 50, 94, 80) + 1.8 * math.sin((t - 50) * 1.2)
        power = smoothSeg(t, 47, 50, 1900, 1450) + 120 * math.sin((t - 47) * 1.5)
        battery, range = 56, 30
    elseif t < 62 then
        gear = 2
        local u = clamp((t - 54) / 7, 0, 1)
        speed = smoothSeg(t, 54, 61, 64, 15)
        power = -(500 + 750 * math.sin(math.pi * clamp(u * 0.92 + 0.04, 0, 1))) + 40 * math.sin((t - 54) * 2.2)
        battery, range = 56 + 1.2 * u, 30
    elseif t < 68 then
        gear = 1
        speed = 27 + 2.0 * math.sin((t - 62) * 1.2)
        power = 430 + 55 * math.sin((t - 62) * 1.8)
        battery, range = 18, 9
    elseif t < 72 then
        return nil, true
    else
        gear = 2
        speed = smoothSeg(t, 72, 74, 0, 22) + 1.6 * math.sin((t - 74) * 1.1)
        power = smoothSeg(t, 72, 74, 0, 620) + 50 * math.sin((t - 72) * 1.5)
        battery, range = 76, 41
    end

    local bat = math.floor(clamp(battery, 0, 100) + 0.5)
    return {
        speed = speed,
        power = power,
        battery = bat,
        voltage = 40 + battery * 0.13,
        locked = locked,
        gear = gear,
        range = range,
        trip = trip,
        trip_time = 5000
    }, false
end

------------------------------------------------------------
-- 演示主循环: 30ms 一帧驱动动效, 每 5 帧喂一次虚拟遥测
------------------------------------------------------------
sys.taskInit(function()
    -- 等 LCD / LVGL 启动稳定后再绘制(与其他演示固件一致), 避免首帧卡死
    sys.wait(300)
    setSta("在线")
    dashShow(false)
    sys.wait(120)
    local info0 = DEMO_SNAP(0)
    if info0 then
        updateDash(info0)
    end
    dashShow(true)
    log.info("nbdash-ntm-demo", "NTM 仪表盘演示模式启动, 一轮 " .. CYCLE .. "s")

    local t = 0
    local frame = 0
    local offline = false
    local phase = ""
    local last = mcu.ticks()
    while true do
        sys.wait(30)
        local now = mcu.ticks()
        local dt = (now - last) / 1000
        if dt <= 0 or dt > 0.3 then
            dt = 0.033
        end
        last = now
        t = t + dt
        if t >= CYCLE then
            t = t - CYCLE
        end

        uiTick(dt)

        frame = frame + 1
        if frame >= 5 then
            frame = 0
            local ph = DEMO_PHASE(t)
            if ph ~= phase then
                phase = ph
                log.info("nbdash-ntm-demo", string.format("t=%5.1fs  %s", t, ph))
            end
            local info, off = DEMO_SNAP(t)
            if off then
                if not offline then
                    offline = true
                    setSta("断开, 自动重连")
                    dashClear("离线, 自动重连中…")
                    log.info("nbdash-ntm-demo", "离线场景")
                end
            else
                if offline then
                    offline = false
                    setSta("在线")
                    log.info("nbdash-ntm-demo", "恢复在线")
                end
                updateDash(info)
            end
        end
    end
end)

-- 启动系统主循环
sys.run()
