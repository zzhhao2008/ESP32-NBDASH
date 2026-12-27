------------------------------------------------------------
-- multitheme 离线演示入口（替换 main.lua 上电即循环播放，不连车/不配网）
--
-- 用法:
--   1. 把本文件复制成 multitheme/main.lua（或打包时直接当 main.lua 使用），
--      与 drv.lua、ui.lua、thm_*.lua、thm_demo.lua、字体/图片一起打包；
--   2. 用下面的 THEME 指定要演示的主题（"ntm" / "apex" / "def" / "pure"）；
--      设为 nil 则按 fskv "ui_theme" 里已保存的主题演示；
--   3. 线上「一键预览主题」走 ui.lua 的 uiThemePreview()，播放的就是同一份
--      thm_demo.lua 虚拟时间轴（34s 一轮）。
--
-- 34s 时间轴:
--   0~3s   锁车驻车(P / 锁车画面)      3~5s   解锁待机
--   5~12s  加速 0→58 km/h             12~16s 巡航 58 km/h
--   16~22s 全油门 76 km/h(Boost/高速)  22~26s 动能回收(绿色)
--   26~29s 低电告警(E 档 18%)          29~32s 离线(自动重连中…)
--   32~34s 恢复在线(D 档)
------------------------------------------------------------
local THEME = "ntm" -- "ntm" / "apex" / "def" / "pure" / nil(按已保存配置)

if THEME then
    _G.UI_THEME_FORCE = THEME
end

PROJECT = "NBDASH_MULTITHEME_DEMO"
VERSION = "1.0.0-demo"
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化 watchdog 设置为 15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s 喂一次狗
end

require "drv"
-- 不依赖 drv 里 500ms 一次性定时器开背光(唤醒消息若丢失会黑屏)；直接点亮一次
if type(setBL) == "function" then
    pcall(setBL, 100)
end

ui = {}
require "ui" -- 主题管理器: 根据 UI_THEME_FORCE / 已保存配置 require 对应 thm_xxx

local DEMO = require "thm_demo"

-- 逐帧驱动用 30ms 循环定时器，而不是 sys.taskInit + while true do sys.wait(30) end：
-- LuatOS 的 msgbus 队列满时会丢弃一次性定时器消息，sys.wait 只挂一个一次性
-- 定时器，消息一丢任务就永久挂起 → 演示画面停在第一帧。循环定时器丢一帧
-- 下一帧自动续上；开机等待也用"时间点到哪一步"的状态推进，不依赖 sys.wait。
local bootAt = mcu.ticks()
local phase = 0          -- 0 等开机稳定 / 1 等入场延时 / 2 已启动
local armAt = 0
local t, frame = 0, 0
local offline = false
local lastPhase = ""
local lastTick = nil

local function demoStep()
    local ok, err = pcall(function()
        local now = mcu.ticks()
        if phase == 0 then
            if now - bootAt < 300 then
                return
            end
            setSta("在线")
            configShow(false)
            dashShow(false)
            phase = 1
            armAt = now + 120
            return
        end
        if phase == 1 then
            if now < armAt then
                return
            end
            local info0 = DEMO.snap(0)
            if info0 then
                updateDash(info0)
            end
            dashShow(true)
            log.info("nbdash-multitheme-demo", "演示启动, 主题=" .. tostring(uiThemeCurrent() or "")
                .. ", 一轮 " .. DEMO.CYCLE .. "s")
            lastTick = now
            phase = 2
            return
        end

        if lastTick == nil then
            lastTick = now
        end
        local dt = (now - lastTick) / 1000
        if dt <= 0 or dt > 0.3 then
            dt = 0.033
        end
        lastTick = now
        t = t + dt
        if t >= DEMO.CYCLE then
            t = t - DEMO.CYCLE
        end

        uiTick(dt)

        frame = frame + 1
        if frame >= 5 then
            frame = 0
            local ph = DEMO.phase(t)
            if ph ~= lastPhase then
                lastPhase = ph
                log.info("nbdash-multitheme-demo", string.format("t=%5.1fs  %s", t, ph))
            end
            local info, off = DEMO.snap(t)
            if off then
                if not offline then
                    offline = true
                    setSta("断开, 自动重连")
                    dashClear("离线, 自动重连中…")
                    log.info("nbdash-multitheme-demo", "离线场景")
                end
            else
                if offline then
                    offline = false
                    setSta("在线")
                    log.info("nbdash-multitheme-demo", "恢复在线")
                end
                updateDash(info)
            end
        end
    end)
    if not ok then
        log.error("nbdash-multitheme-demo", "刷新异常(已忽略)", tostring(err))
    end
end

sys.timerLoopStart(demoStep, 30)

-- 启动系统主循环
sys.run()
