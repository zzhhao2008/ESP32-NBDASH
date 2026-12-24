------------------------------------------------------------
-- NBDASH 仪表盘演示专用 main.lua (不连车, 虚拟遥测驱动 ui.lua)
--
-- 用法(做演示固件):
--   把本文件复制成上层目录的 main.lua(替换真实车机入口), 保留 ui.lua / drv.lua /
--   JBM56.bin / car.png / lock.png 一起打包即可上电自动循环播放。
--   本文件不 require wlanfuc, 不初始化蓝牙/配网, 只跑 UI + 虚拟数据。
--
-- 一轮 78s 时间轴(与 preview/preview.html 浏览器预览同步):
--    0 ~  5  锁车驻车(琥珀锁车环 + 小锁呼吸 + 车模)
--    5 ~  7  解锁: 车模右滑退场 + 锁车环淡出 → 仪表淡入 + 点火扫表自检
--    7 ~ 12  起步加速 0→34 (功率条橙, 速度线粒子)
--   12 ~ 18  巡航 42 (刻度随速度点亮)
--   18 ~ 20.5 收油滑行 44→30
--   20.5~25  全油门 30→64 (功率 2250W: 紫红光晕 + 紫红粒子)
--   25 ~ 32  高速巡航 64→70 (≥62 红字 3.5Hz 闪烁 + 红线区点亮)
--   32 ~ 36  减速 (轻回收, 电流转绿)
--   36 ~ 40  强动能回收 44→6 (功率条绿向左 + 绿色向心回收线)
--   40 ~ 44  A 档慢行 (档位徽标 A)
--   44 ~ 48  停车待机 (0W, 弧起点待机心跳光点)
--   48 ~ 52  再次加速 0→52 → 52~56 巡航(电量跌破 20%: 数字/电量段告警闪烁)
--   56 ~ 60  锁车: 仪表淡出, 锁车环淡入 + 车模滑入
--   60 ~ 66  锁车驻车(低电闪烁)
--   66 ~ 68  解锁 → 点火扫表
--   68 ~ 72  待机 (A 档, 心跳)
--   72 ~ 75  离线: dashClear("离线, 自动重连中…") + 状态灯快闪
--   75 ~ 78  恢复在线: 待机 → 回到 0s 下一轮
------------------------------------------------------------
PROJECT = "NBDASH"
VERSION = "2.0.0-demo"
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化 watchdog 设置为 15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s 喂一次狗
end

require "drv"

ui = {}
require "ui" -- buildUI 在 require 时执行

local CYCLE = 78 -- 演示一轮秒数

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

-- 缓入缓出段(加速/减速更像真实工况)
local function smooth(t, t0, t1, a, b)
    local u = clamp((t - t0) / (t1 - t0), 0, 1)
    if u < 0.5 then
        u = 2 * u * u
    else
        local w = -2 * u + 2
        u = 1 - w * w / 2
    end
    return lerp(a, b, u)
end

local function easeOut(u)
    u = clamp(u, 0, 1)
    return 1 - (1 - u) * (1 - u)
end

------------------------------------------------------------
-- 演示时间轴: 各物理量
------------------------------------------------------------
local function demoLocked(t)
    return t < 5 or (t >= 56 and t < 66)
end

local function demoGear(t)
    if t < 40 then
        return 3
    elseif t < 44 then
        return 0 -- A 档
    elseif t < 48 then
        return 1
    elseif t < 56 then
        return 2
    elseif t < 66 then
        return 3
    end
    return 0 -- A 档待机
end

local function demoBattery(t)
    if t < 7 then
        return 78
    elseif t < 52 then
        return 78 - (t - 7) * (59 / 45) -- 7s→52s: 78 → 19
    end
    return 18
end

local function demoOffline(t)
    return t >= 72 and t < 75
end

local function demoSpeed(t)
    if t < 7 then
        return 0
    elseif t < 12 then
        return 34 * easeOut((t - 7) / 5)
    elseif t < 18 then
        return 42 + 2.2 * math.sin((t - 12) * 1.1)
    elseif t < 20.5 then
        return smooth(t, 18, 20.5, 44, 30)
    elseif t < 25 then
        return smooth(t, 20.5, 25, 30, 64)
    elseif t < 32 then
        local u = clamp((t - 25) / 2, 0, 1)
        return 64 + 5 * easeOut(u) + 1.6 * math.sin((t - 25) * 1.6)
    elseif t < 36 then
        return smooth(t, 32, 36, 70, 44)
    elseif t < 40 then
        return smooth(t, 36, 40, 44, 6)
    elseif t < 44 then
        return 12 + 1.5 * math.sin((t - 40) * 1.3)
    elseif t < 46 then
        return smooth(t, 44, 46, 12, 0)
    elseif t < 48 then
        return 0
    elseif t < 52 then
        return smooth(t, 48, 52, 0, 52)
    elseif t < 56 then
        return 51 + 1.2 * math.sin((t - 52) * 0.8)
    end
    return 0
end

local function demoPower(t)
    if t < 7 then
        return 0
    elseif t < 12 then
        return 900 + 450 * math.sin((t - 7) * 1.4) * clamp((t - 7) / 1.2, 0, 1)
    elseif t < 18 then
        return 420 + 140 * math.sin((t - 12) * 1.3)
    elseif t < 20.5 then
        return 80
    elseif t < 25 then
        return 2250 + 150 * math.sin((t - 20.5) * 2.0)
    elseif t < 32 then
        return 2450 + 200 * math.sin((t - 25) * 0.9) -- >2000W: boost 紫红光晕
    elseif t < 36 then
        return lerp(-180, -400, (t - 32) / 4)
    elseif t < 40 then
        return -950 + 60 * math.sin((t - 36) * 1.5) -- 强回收: 绿向左 + 向心回收线
    elseif t < 44 then
        return 160 + 50 * math.sin((t - 40) * 1.6)
    elseif t < 46 then
        return lerp(60, 0, clamp((t - 44) / 2, 0, 1))
    elseif t < 48 then
        return 0
    elseif t < 52 then
        return 1450 + 100 * math.sin((t - 48) * 2.0)
    elseif t < 56 then
        return 650 + 120 * math.sin((t - 52) * 1.4)
    end
    return 0
end

------------------------------------------------------------
-- 当前处于哪个演示场景(日志用, 也是干跑校验的锚点)
------------------------------------------------------------
function DEMO_PHASE(t)
    if t < 5 then
        return "锁车驻车(锁车环+车模)"
    elseif t < 7 then
        return "解锁(车退场/点火扫表)"
    elseif t < 12 then
        return "起步加速 0→34"
    elseif t < 18 then
        return "巡航 42"
    elseif t < 20.5 then
        return "收油滑行"
    elseif t < 25 then
        return "全油门加速(紫红光晕)"
    elseif t < 32 then
        return "高速巡航(红字闪烁)"
    elseif t < 36 then
        return "减速(轻回收)"
    elseif t < 40 then
        return "强动能回收(绿色向心线)"
    elseif t < 44 then
        return "A 档慢行"
    elseif t < 48 then
        return "停车待机(心跳光点)"
    elseif t < 52 then
        return "再次加速 0→52"
    elseif t < 56 then
        return "巡航(低电量告警闪烁)"
    elseif t < 60 then
        return "锁车(车模滑入)"
    elseif t < 66 then
        return "锁车驻车(低电闪烁)"
    elseif t < 68 then
        return "解锁(点火扫表)"
    elseif t < 72 then
        return "待机(A 档)"
    elseif t < 75 then
        return "离线(自动重连中)"
    end
    return "恢复在线"
end

------------------------------------------------------------
-- 演示时间轴: 返回 nbdash.info() 形状的假快照
--   t: 0..CYCLE 秒; 返回 info, offline
--   不传 current: 让 ui.lua 用 P/V 反推电流(顺带验证派生路径)
------------------------------------------------------------
function DEMO_SNAP(t)
    if demoOffline(t) then
        return nil, true
    end
    local bat = demoBattery(t)
    return {
        speed = demoSpeed(t),
        power = demoPower(t),
        battery = math.floor(bat + 0.5),
        voltage = 40 + bat * 0.13, -- 18%≈42.3V, 78%≈50.1V
        locked = demoLocked(t),
        powered_on = not demoLocked(t),
        gear = demoGear(t),
        range = bat * 0.55, -- 78%≈42.9km, 18%≈9.9km
        trip = 12.3 + t * 0.014, -- 单次里程缓慢累加
        trip_time = 4980 + math.floor(t * 0.9) -- 累计骑行时长
    }, false
end

------------------------------------------------------------
-- 演示主循环: 30ms 一帧驱动动效, 每 5 帧喂一次虚拟遥测
------------------------------------------------------------
sys.taskInit(function()
    sys.wait(300)
    setSta("在线")
    log.info("nbdash-demo", "APEX 仪表盘演示模式启动, 一轮 " .. CYCLE .. "s")

    -- 刚开机: 先空场, 等第一份遥测(锁车)决定演"锁车驻车画面"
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
            t = t - CYCLE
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
