------------------------------------------------------------
-- thm_demo.lua — 主题预览 / 离线演示共用虚拟时间轴（34s 一轮）
--
-- 不访问蓝牙/网络，按 t 秒返回 nbdash.info() 形状的假快照：
--   0 ~  3  s  锁车驻车（P / 锁车画面）
--   3 ~  5  s  解锁待机
--   5 ~ 12  s  加速 0 → 58 km/h（驱动功率 0.9 → 2.6 kW）
--  12 ~ 16  s  巡航 58 km/h（约 0.9 kW）
--  16 ~ 22  s  全油门 58 → 76 km/h（约 4.2 kW：Boost / 高速告警 / 红色刻度）
--  22 ~ 26  s  动能回收 74 → 16 km/h（负功率约 -1.2 kW，绿色）
--  26 ~ 29  s  低电告警：E 档 18% 电量慢行
--  29 ~ 32  s  离线：返回 nil, true（应调用 dashClear）
--  32 ~ 34  s  恢复在线：D 档起步 0 → 22 km/h
--
-- 由 ui.lua（手机一键预览）与 previews/main.lua（离线演示入口）引用。
------------------------------------------------------------
local M = { CYCLE = 34, OFFLINE_A = 29, OFFLINE_B = 32 }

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

local function seg(t, t0, t1, a, b)
    return lerp(a, b, clamp((t - t0) / (t1 - t0), 0, 1))
end

local function smoothSeg(t, t0, t1, a, b)
    local u = clamp((t - t0) / (t1 - t0), 0, 1)
    return lerp(a, b, u * u * (3 - 2 * u))
end

-- 当前演示阶段文案（日志 / 网页预览状态）
function M.phase(t)
    t = math.fmod(tonumber(t) or 0, M.CYCLE)
    if t < 0 then
        t = t + M.CYCLE
    end
    if t < 3 then
        return "锁车驻车（P 档 / 锁车画面）"
    elseif t < 5 then
        return "解锁待机"
    elseif t < 12 then
        return "加速 0→58 km/h"
    elseif t < 16 then
        return "巡航 58 km/h"
    elseif t < 22 then
        return "全油门 76 km/h（Boost / 高速）"
    elseif t < 26 then
        return "动能回收（绿色）"
    elseif t < 29 then
        return "低电量告警（E 档 18%）"
    elseif t < 32 then
        return "离线（自动重连中…）"
    end
    return "恢复在线（D 档）"
end

-- 时间轴快照：返回 info（nbdash.info() 裁剪版形状）, offline
function M.snap(t)
    t = math.fmod(tonumber(t) or 0, M.CYCLE)
    if t < 0 then
        t = t + M.CYCLE
    end
    if t >= M.OFFLINE_A and t < M.OFFLINE_B then
        return nil, true
    end

    local locked, gear = false, 2
    local speed, power = 0, 0
    local battery = 78 - t * 1.0 -- 26s 时约 52%
    if battery < 40 then
        battery = 40
    end

    if t < 3 then
        locked, gear, speed, power = true, 0, 0, 0
    elseif t < 5 then
        gear, speed, power = 2, 0, 0
    elseif t < 12 then
        gear = 2
        speed = smoothSeg(t, 5, 12, 0, 58) + 1.2 * math.sin((t - 5) * 1.6)
        power = smoothSeg(t, 5, 11.5, 900, 2600) + 90 * math.sin((t - 5) * 2.0)
    elseif t < 16 then
        gear = 2
        speed = 58 + 2.0 * math.sin((t - 12) * 1.0)
        power = 900 + 110 * math.sin((t - 12) * 1.5)
    elseif t < 22 then
        gear = 3
        speed = smoothSeg(t, 16, 18.6, 58, 76) + 1.4 * math.sin((t - 18.6) * 1.4)
        power = 4200 + 180 * math.sin((t - 16) * 1.8)
    elseif t < 26 then
        gear = 2
        speed = smoothSeg(t, 22, 26, 74, 16) + 1.0 * math.sin((t - 22) * 1.5)
        power = -(300 + 900 * clamp((t - 22) / 3.2, 0, 1)) + 40 * math.sin((t - 22) * 2.0)
    elseif t < 29 then
        gear = 1
        speed = 24 + 1.8 * math.sin((t - 26) * 1.2)
        power = 430 + 50 * math.sin((t - 26) * 1.8)
        battery = 18
    else -- 32 ~ 34 恢复在线
        gear = 2
        speed = smoothSeg(t, 32, 34, 0, 22) + 1.0 * math.sin((t - 32) * 1.5)
        power = smoothSeg(t, 32, 34, 0, 620)
        battery = 76
    end

    local bat = math.floor(clamp(battery, 0, 100) + 0.5)
    return {
        speed = speed,
        power = power,
        battery = bat,
        voltage = 40 + battery * 0.13,
        locked = locked,
        powered_on = not locked,
        gear = gear,
        range = battery * 0.55,
        trip = 12.3 + t * 0.011,
        trip_time = 4980 + math.floor(t * 0.8),
    }, false
end

return M
