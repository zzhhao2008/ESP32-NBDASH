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

------------------------------------------------------------
-- LVGL 320x240, LVGL 7.11
------------------------------------------------------------
local C = {
    bg = 0x2F4F4F,
    track = 0x1c242c,
    text = 0xe9eef3,
    dim = 0x76828f,
    accent = 0x00c896,
    orange = 0xff9f43,
    green = 0x36c26e,
    amber = 0xf5a623,
    red = 0xe0555a
}

local FONTS = {
    z12 = lvgl.font_get("opposans_m_12"),
    z16 = lvgl.font_get("opposans_m_16"),
    z22 = lvgl.font_get("opposans_m_22"),
    e14 = lvgl.font_get("montserrat_14"),
    jbm56 = lvgl.font_load("/luadb/JBM56.bin"),
    jbm96 = lvgl.font_load("/luadb/JBM96.bin")
}

STATUS = {
    MAC = "", -- 本机MAC

    BAT_MAC = "", -- 电池MAC
    BAT_NAME = "" -- 电池名称
}

scanResults = {} -- { {name=, mac=, rssi=}, ... }
scanBusy = false -- 扫描进行中标志, 防止并发扫描
ui = {} -- UI内的组件列表

require "tools"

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
        return false,"扫描进行中"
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
require "ui"

local CHARGE_NAMES = {
    [0] = "静置",
    [1] = "充电中",
    [2] = "放电中"
}

--[[
local function updateDash(info)
    -- SoC 大圆环 (圆环内居中, 数字由 "--" 变 "100" 后要重新居中)
    local soc = info.soc
    lvgl.arc_set_value(ui.arc, clamp(math.floor((soc or 0) + 0.5), 0, 100))
    lvgl.label_set_text(ui.soc,
        soc and string.format("%d", math.floor(soc + 0.5)) or "--")
    lvgl.obj_align(ui.soc, ui.arc, lvgl.ALIGN_CENTER, 0, -14)
    lvgl.obj_set_style_local_text_color(ui.soc, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(socColor(soc or 0)))
    lvgl.obj_set_style_local_line_color(ui.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, lvgl.color_hex(socColor(soc or 0)))

    -- 充放电状态
    if info.charge_state then
        lvgl.label_set_text(ui.state, CHARGE_NAMES[info.charge_state] or "?")
        realignC(ui.state, 3)          -- "" -> "放电中" 后重新贴中, 否则会偏右
        local c = C.dim
        if info.charge_state == 1 then c = C.green
        elseif info.charge_state == 2 then c = C.orange end
        lvgl.obj_set_style_local_text_color(ui.state, lvgl.LABEL_PART_MAIN,
            lvgl.STATE_DEFAULT, lvgl.color_hex(c))
    end

    -- SoH (右上角: 文本变长后必须重新 align, 否则会被屏边裁掉)
    if info.soh and info.soh > 0 then
        lvgl.label_set_text(ui.soh, string.format("SoH %.1f%%", info.soh))
        realignR(ui.soh, -8, 3)
    end

    -- 实时功率: 圆环内部大数字 + 底部功率条(本协议充电为正 → 充电绿/放电橙)
    local w = info.power or 0
    local wc = C.dim
    local wtxt
    if math.abs(w) > 5 then
        lvgl.bar_set_value(ui.pbar, clamp(math.abs(w), 0, 1500), lvgl.ANIM_ON)
        if w > 0 then
            wc = C.green
            wtxt = string.format("充电 %dW", w)
            lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC,
                lvgl.STATE_DEFAULT, lvgl.color_hex(C.green))
        else
            wc = C.orange
            wtxt = string.format("放电 %dW", -w)
            lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC,
                lvgl.STATE_DEFAULT, lvgl.color_hex(C.orange))
        end
    else
        -- 静置/极小电流: 清掉上一次的 "放电 xxW", 别留旧读数
        lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
        wtxt = "0W"
    end
    lvgl.label_set_text(ui.pwr, wtxt)
    lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, 32)
    lvgl.obj_set_style_local_text_color(ui.pwr, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(wc))

    -- 行 1: 电压 / 电流 / 压差（约 150px, 居中不会触边）
    local s = {}
    if info.voltage then s[#s + 1] = string.format("%.2fV", info.voltage) end
    if info.current then s[#s + 1] = string.format("%.2fA", info.current) end
    if info.delta then s[#s + 1] = string.format("压差%dmV", info.delta) end
    if #s > 0 then
        lvgl.label_set_text(ui.info, table.concat(s, "   "))
        realignC(ui.info, 188)
        lvgl.obj_set_style_local_text_color(ui.info, lvgl.LABEL_PART_MAIN,
            lvgl.STATE_DEFAULT, lvgl.color_hex(C.text))
    end

    -- 行 2: 串数 / 温度(全域 min/max + MOS) / 容量
    local s2 = {}
    if info.cell_count then s2[#s2 + 1] = string.format("%d串", info.cell_count) end
    if info.temp_min and info.temp_max then
        s2[#s2 + 1] = string.format("%.1f~%.1f", info.temp_min, info.temp_max)
    end
    if info.mos_temp then s2[#s2 + 1] = string.format("MOS:%.1f", info.mos_temp) end
    if info.cap_full and info.cap_full > 0 then
        s2[#s2 + 1] = string.format("%.1fAh", info.cap_full)
    end
    if #s2 > 0 then
        lvgl.label_set_text(ui.temp, table.concat(s2, "  "))
        realignC(ui.temp, 205)
    end

    -- 行 3 左: 循环次数
    lvgl.label_set_text(ui.cyc,
        info.cycles and string.format("循环%d", info.cycles) or "")
end

-- 离线降级: 用广播快照(免连接)刷新 SoC/电压
local function updateDashAdv(info)
    lvgl.label_set_text(ui.state, "广播快照")
    realignC(ui.state, 3)
    lvgl.obj_set_style_local_text_color(ui.state, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    local soc = info.adv_soc
    lvgl.arc_set_value(ui.arc, clamp(math.floor((soc or 0) + 0.5), 0, 100))
    lvgl.label_set_text(ui.soc,
        soc and string.format("%d", math.floor(soc + 0.5)) or "--")
    lvgl.obj_align(ui.soc, ui.arc, lvgl.ALIGN_CENTER, 0, -14)
    lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
    lvgl.label_set_text(ui.pwr, "离线")
    lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, 32)
    lvgl.obj_set_style_local_text_color(ui.pwr, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    lvgl.label_set_text(ui.info,
        string.format("离线 %.2fV (广播)", info.adv_voltage or 0))
    realignC(ui.info, 188)
    lvgl.obj_set_style_local_text_color(ui.info, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    if info.sn then
        lvgl.label_set_text(ui.temp, "SN " .. info.sn)
        realignC(ui.temp, 205)
    end
    lvgl.label_set_text(ui.cyc, "")
end

-- 断链时清空读数, 但保留广播兜底显示
local function dashClear()
    if not ui then return end
    lvgl.arc_set_value(ui.arc, 0)
    lvgl.label_set_text(ui.soc, "--")
    lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
    lvgl.label_set_text(ui.state, "")
    lvgl.label_set_text(ui.info, "离线")
    realignC(ui.info, 188)
    lvgl.obj_set_style_local_text_color(ui.info, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    lvgl.label_set_text(ui.temp, "")
    lvgl.label_set_text(ui.cyc, "")
    lvgl.label_set_text(ui.pwr, "--")
    lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, 32)
    lvgl.obj_set_style_local_text_color(ui.pwr, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
end]]

------------------------------------------------------------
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
            if screen == "dash" then
                if info.voltage then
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
