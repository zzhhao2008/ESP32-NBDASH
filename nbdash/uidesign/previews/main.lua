------------------------------------------------------------
-- nbdash 仪表盘演示模式 (不连车, 虚拟数据驱动 ui.lua)
--   用法: 把本文件临时改名为 main.lua 打包(或与 main.lua 互换文件名)即可上电自动播放
--   60s 一循环: P档静止 -> 加速 -> 巡航 -> 刹车回收 -> 低档慢行 -> 待机
--                -> 高速(闪烁) -> 低电量 -> 锁车 -> 离线
--   可直接看粒子/缓动/闪烁/入场动画的真实观感, 满意后换回 main.lua
------------------------------------------------------------
PROJECT = "NBDASH"
VERSION = "1.0.0-demo"
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化watchdog设置为15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s喂一次狗
end

require "drv"

ui = {}
require "ui" -- buildUI 在 require 时执行

local CYCLE = 60 -- 演示一轮秒数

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

-- 在 [t0,t1] 内把 a 线性过渡到 b
local function seg(t, t0, t1, a, b)
    return lerp(a, b, clamp((t - t0) / (t1 - t0), 0, 1))
end

-- 演示时间轴: 返回 nbdash.info() 形状的假快照
--   t: 0..CYCLE 秒; 返回 info, offline
function DEMO_SNAP(t)
    local spd, power, gear, locked = 0, 0, 3, false
    -- 电量: 前 42s 78% -> 22%, 之后继续掉到 15%(低电量红字告警), 不回弹
    local bat = (t < 42) and seg(t, 0, 42, 78, 22) or seg(t, 42, CYCLE, 22, 15)
    local trip = 12.3 + t * 0.006 -- 单次里程
    local rng = 42.5 - t * 0.06 -- 剩余续航

    if t < 4 then -- ① P 档静止(锁车)
        locked = true
    elseif t < 12 then -- ② 加速 0 -> 45
        spd = seg(t, 4, 12, 0, 45)
        power = seg(t, 4, 12, 900, 330)
    elseif t < 20 then -- ③ 巡航 45(高速段, 环变红闪烁)
        spd = 45 + 1.5 * math.sin(t * 0.8)
        power = 340 + 120 * math.sin(t * 1.1)
    elseif t < 24 then -- ④ 刹车回收
        spd = seg(t, 20, 24, 45, 8)
        power = -seg(t, 20, 24, 120, 760)
    elseif t < 30 then -- ⑤ A 档慢行 18
        spd = 18 + 1 * math.sin(t * 1.3)
        power = 180 + 60 * math.sin(t * 1.6)
        gear = 0
    elseif t < 34 then -- ⑥ 停车待机 0W
        spd, power = 0, 0
        gear = 2
    elseif t < 42 then -- ⑦ 高速 62(红字闪烁 + 粒子最密且转紫红: >2000W)
        spd = 62
        power = 2300
    elseif t < 48 then -- ⑧ 低电量减速(bat 快掉到 15, 红字)
        spd = seg(t, 42, 48, 62, 15)
        power = -seg(t, 42, 48, 0, 420)
    elseif t < 56 then -- ⑨ 回到 P 档锁车
        locked = true
        spd, power = 0, 0
    else -- ⑩ 离线(断链兜底)
        return nil, true
    end

    return {
        speed = spd,
        power = power,
        battery = math.floor(bat + 0.5),
        voltage = 42 + bat * 0.085, -- 48V 平台: 42..50V 左右
        locked = locked,
        powered_on = not locked,
        gear = gear,
        range = math.max(0, rng),
        trip = trip,
        trip_time = 4980 + math.floor(t) -- 累计骑行时长
    }, false
end

------------------------------------------------------------
-- 演示主循环: 30ms 一帧驱动动效, 每 5 帧喂一次虚拟遥测
------------------------------------------------------------
sys.taskInit(function()
    sys.wait(300)
    setSta("在线")
    log.info("nbdash-demo", "仪表盘演示模式启动, 一轮 " .. CYCLE .. "s")

    local t = 0
    local frame = 0
    local offline = false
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
            t = 0
        end

        uiTick(dt)

        frame = frame + 1
        if frame >= 5 then
            frame = 0
            local info, off = DEMO_SNAP(t)
            if off then
                if not offline then
                    offline = true
                    setSta("断开, 自动重连")
                    dashClear("离线, 自动重连中…")
                    log.info("nbdash-demo", "离线场景")
                end
            else
                if offline then
                    offline = false
                    setSta("在线")
                    log.info("nbdash-demo", "恢复在线")
                end
                updateDash(info)
            end
        end
    end
end)

-- 启动系统主循环
sys.run()
