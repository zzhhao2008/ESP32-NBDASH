------------------------------------------------------------
-- nbdash 仪表盘演示模式 (不连车, 虚拟数据驱动 ui.lua)
--   用法: 把本文件临时改名为 main.lua 打包(或与 main.lua 互换文件名)即可上电自动播放
--   68s 一循环:
--     0   锁车画面(小锁在左 + 车模在右, 其余控件全隐藏)
--     4   解锁: 车退场 + 小锁滑到正中消失 → 仪表淡入
--     7   加速 0→58 (功率条橙色)     15 巡航
--     22  刹车回收 (功率条/文字绿色) 26 A 档慢行
--     32  停车待机 0W                36 高速 62~66 (红字闪烁 + 紫红粒子)
--     44  低电量减速                 50 锁车: 仪表淡出, 小锁正中浮现 → 靠左, 车模进场
--     58  解锁(同 4)                 64 离线(断链兜底)
--   可直接看粒子/缓动/闪烁/三角色/锁车场景切换的真实观感, 满意后换回 main.lua
------------------------------------------------------------
PROJECT = "NBDASH"
VERSION = "1.2.0-demo"
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化watchdog设置为15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s喂一次狗
end

require "drv"

ui = {}
require "ui" -- buildUI 在 require 时执行

local CYCLE = 68 -- 演示一轮秒数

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

-- 当前处于哪个演示场景(日志用, 也是干跑校验的锚点)
function DEMO_PHASE(t)
    if t < 4 then
        return "锁车静止(车+锁)"
    elseif t < 7 then
        return "解锁(车退场/小锁消失)"
    elseif t < 15 then
        return "加速 0→58"
    elseif t < 22 then
        return "巡航"
    elseif t < 26 then
        return "刹车回收(绿)"
    elseif t < 32 then
        return "A 档慢行"
    elseif t < 36 then
        return "停车待机"
    elseif t < 44 then
        return "高速(红闪+紫红粒子)"
    elseif t < 50 then
        return "低电量减速"
    elseif t < 58 then
        return "锁车(车进场/小锁靠左)"
    elseif t < 61 then
        return "解锁(车退场/小锁消失)"
    elseif t < 64 then
        return "待机"
    end
    return "离线"
end

-- 演示时间轴: 返回 nbdash.info() 形状的假快照
--   t: 0..CYCLE 秒; 返回 info, offline
function DEMO_SNAP(t)
    local spd, power, gear, locked = 0, 0, 3, false
    -- 电量: 78% 一路掉到 15%(低电量红字告警), 不回弹
    local bat
    if t < 44 then
        bat = seg(t, 0, 44, 78, 20)
    elseif t < 58 then
        bat = seg(t, 44, 58, 20, 15)
    else
        bat = 15
    end
    local trip = 12.3 + t * 0.006 -- 单次里程
    local rng = math.max(0, 42.5 - t * 0.06) -- 剩余续航

    if t < 4 then -- ① 锁车画面(小锁 + 车模)
        locked = true
    elseif t < 7 then -- ② 解锁过渡: 车退场/小锁消失, 仪表淡入后待机
        spd, power = 0, 0
    elseif t < 15 then -- ③ 加速 0 -> 58, 功率 2600 -> 560 (驱动=橙)
        spd = seg(t, 7, 15, 0, 58)
        power = seg(t, 7, 15, 2600, 560)
    elseif t < 22 then -- ④ 巡航 58 (功率条橙色)
        spd = 56 + 3 * math.sin(t * 0.8)
        power = 520 + 180 * math.sin(t * 1.1)
    elseif t < 26 then -- ⑤ 刹车回收: -150 -> -900W (功率条/文字绿色)
        spd = seg(t, 22, 26, 56, 8)
        power = -seg(t, 22, 26, 150, 900)
    elseif t < 32 then -- ⑥ A 档慢行 18
        spd = 18 + 1 * math.sin(t * 1.3)
        power = 180 + 60 * math.sin(t * 1.6)
        gear = 0
    elseif t < 36 then -- ⑦ 停车待机 0W(功率条灰)
        spd, power = 0, 0
        gear = 2
    elseif t < 44 then -- ⑧ 高速 62~66: 红字闪烁 + 粒子最密(>2000W 转紫红)
        spd = 62 + 4 * math.sin(t * 0.7)
        power = 2350
    elseif t < 50 then -- ⑨ 低电量减速(bat 掉到 15%, 红字)
        spd = seg(t, 44, 50, 64, 12)
        power = -seg(t, 44, 50, 400, 720)
    elseif t < 58 then -- ⑩ 锁车: 仪表淡出 → 小锁正中浮现 → 靠左 + 车模进场
        locked = true
    elseif t < 64 then -- ⑪ 解锁(同 ②): 车退场/小锁消失, 仪表淡入
        spd, power = 0, 0
    else -- ⑫ 离线(断链兜底)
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
        range = rng,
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

    -- 刚开机: 先空场, 等第一份遥测(锁车)决定演"锁车画面"
    dashShow(false)
    sys.wait(120)
    dashShow(true)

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
            t = 0
        end

        uiTick(dt)

        frame = frame + 1
        if frame >= 5 then
            frame = 0
            local ph = DEMO_PHASE(t)
            if ph ~= phase then
                phase = ph
                log.info("nbdash-demo", string.format("t=%5.1fs  %s", t, ph))
            end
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
