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
-- bydble 演示: 比亚迪骑行堡垒电池监控仪表盘
-- 验证目标: 扫描/连接/轮询快照/电芯明细/广播兜底/原始寄存器读
-- 注意: 需要固件启用 LUAT_USE_BYDBLE(已默认打开), 且与 nbdash
--       互斥共用 BLE 传输层 —— 本 demo 只调 bydble, 不冲突。
------------------------------------------------------------

------------------------------------------------------------
-- 凭证 key(与 nbdash 的 nb_* 完全独立, 互不干扰)
------------------------------------------------------------
local BYD_NAME_KEY = "byd_name"   -- 电池广播名(FD 开头)
local BYD_MAC_KEY  = "byd_mac"    -- 电池 BLE MAC(免扫描直连)

------------------------------------------------------------
-- 四按键: GPIO11/12/38/47, 低电平有效
--   A(11)=上移    B(12)=下移
--   X(38)=切页/重扫    O(47)=确认/断开
------------------------------------------------------------
local KEY_A, KEY_B, KEY_X, KEY_O = 11, 12, 38, 47

------------------------------------------------------------
-- LVGL 320x240, LVGL 7.4
-- 字体仅用当前固件已启用的: opposans_m_12/16/22(含中文) + montserrat_14
------------------------------------------------------------
local C = {
    bg     = 0x10141a,
    track  = 0x1c242c,
    text   = 0xe9eef3,
    dim    = 0x76828f,
    accent = 0x00c896,
    orange = 0xff9f43,
    green  = 0x36c26e,
    amber  = 0xf5a623,
    red    = 0xe0555a,
}

local F = {
    z12  = lvgl.font_get("opposans_m_12"),
    z16  = lvgl.font_get("opposans_m_16"),
    z22  = lvgl.font_get("opposans_m_22"),
    e14  = lvgl.font_get("montserrat_14"),
}

local ui = nil       -- 主仪表盘元素
local cellsUI = nil  -- 电芯电压页元素
local scanUI = nil   -- 扫描界面元素
local errUI = nil    -- 错误详情页元素
local scanSetSta     -- 扫描状态行文本(在 buildScanScreen 内赋值)

local screen = "scan"        -- "scan" | "dash" | "cells" | "error"
local prevScreen = "scan"    -- 错误页关闭后回到的界面
local scanResults = {}       -- { {name=, mac=, rssi=}, ... }
local scanCursor = 0         -- 选中的行号(1起)
local SCAN_ROWS = 5          -- 一屏最多显示的行数

-- 事件历史环(错误页可见): { {t=, txt=}, ... } 最新在前
local hist = {}
local HIST_MAX = 8

------------------------------------------------------------
-- 通用辅助
------------------------------------------------------------
local function mkLabel(txt, font, color)
    local o = lvgl.label_create(lvgl.scr_act(), nil)
    lvgl.label_set_text(o, txt)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, font)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(color))
    return o
end

local function clamp(v, lo, hi)
    if v < lo then return lo elseif v > hi then return hi else return v end
end

-- LVGL7 的 obj_align 只在调用那一刻按对象当前尺寸算位置:
-- 右上角对齐的 label 建出来是空串(宽 0)时, 左边缘会被贴到屏幕右边,
-- 之后再 set_text 变长就整段溢出屏外被裁掉。所以每次改文本后都要重新 align。
local function realignR(o, x, y)
    lvgl.obj_align(o, nil, lvgl.ALIGN_IN_TOP_RIGHT, x, y)
end

local function realignC(o, y)
    lvgl.obj_align(o, nil, lvgl.ALIGN_IN_TOP_MID, 0, y)
end

local function setVisible(t, visible)
    for _, o in pairs(t) do
        lvgl.obj_set_hidden(o, not visible)
    end
end

local function setSta(txt)
    if ui then lvgl.label_set_text(ui.sta, txt) end
end

local function bootSec()
    return string.format("%.1f", mcu.ticks() / 1000)
end

-- 记录事件历史(错误页可见)
local function record(txt)
    table.insert(hist, 1, string.format("T+%s  %s", bootSec(), txt))
    if #hist > HIST_MAX then table.remove(hist) end
end

local CHARGE_NAMES = { [0] = "静置", [1] = "充电中", [2] = "放电中" }

------------------------------------------------------------
-- 主仪表盘（screen = "dash"）
--   布局: 状态 | 充放电状态 | SoH
--         大圆环 = SoC, 环心大数字
--         功率条(放电橙/充电绿)
--         底部两行: 电压/电流/压差/循环 + 温度
------------------------------------------------------------
local function buildUI()
    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    local t = {}
    t.elems = {}
    local function reg(o) t.elems[#t.elems + 1] = o; return o end

    t.sta = reg(mkLabel("启动中", F.z12, C.dim))
    lvgl.obj_align(t.sta, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 5)

    t.state = reg(mkLabel("", F.z16, C.dim))
    lvgl.obj_align(t.state, nil, lvgl.ALIGN_IN_TOP_MID, 0, 3)

    t.soh = reg(mkLabel("SoH --", F.z16, C.dim))
    lvgl.obj_align(t.soh, nil, lvgl.ALIGN_IN_TOP_RIGHT, -8, 3)

    -- SoC 大圆环 (26..176, 下方 64px 留给功率条 + 两行数据)
    t.arc = reg(lvgl.arc_create(lvgl.scr_act(), nil))
    lvgl.obj_set_size(t.arc, 150, 150)
    lvgl.obj_set_pos(t.arc, 85, 26)
    lvgl.arc_set_bg_angles(t.arc, 135, 45)
    lvgl.arc_set_range(t.arc, 0, 100)
    lvgl.arc_set_value(t.arc, 0)
    lvgl.obj_set_style_local_bg_opa(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_line_width(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_line_color(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_line_rounded(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, true)
    lvgl.obj_set_style_local_line_width(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_line_color(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.accent))
    lvgl.obj_set_style_local_line_rounded(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, true)

    -- 圆环内部三段(自上而下): SoC 数字 / % SOC / 实时功率
    --   圆环 26..176, 圆心 y=101, 内半径约 63; 底部的 135°~45° 是缺口, 放字最宽松
    t.soc = reg(mkLabel("--", F.z22, C.text))
    lvgl.obj_align(t.soc, t.arc, lvgl.ALIGN_CENTER, 0, -14)
    t.unit = reg(mkLabel("% SOC", F.e14, C.dim))
    lvgl.obj_align(t.unit, t.arc, lvgl.ALIGN_CENTER, 0, 10)

    -- 实时功率: 放在圆环内部(原来在底部和温度行压字), 充电绿/放电橙/静置灰
    t.pwr = reg(mkLabel("--", F.z16, C.dim))
    lvgl.obj_align(t.pwr, t.arc, lvgl.ALIGN_CENTER, 0, 32)

    -- 功率条(对齐 nbdash 仪表盘习惯: 放电橙 / 充电绿)
    t.pbar = reg(lvgl.bar_create(lvgl.scr_act(), nil))
    lvgl.obj_set_size(t.pbar, 200, 8)
    lvgl.obj_set_pos(t.pbar, 60, 178)
    lvgl.bar_set_range(t.pbar, 0, 1500)
    lvgl.bar_set_value(t.pbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_radius(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 5)
    lvgl.obj_set_style_local_border_width(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_top(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_bottom(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_left(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_right(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_color(t.pbar, lvgl.BAR_PART_INDIC,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.orange))
    lvgl.obj_set_style_local_radius(t.pbar, lvgl.BAR_PART_INDIC,
        lvgl.STATE_DEFAULT, 5)

    -- 底部三行(全部 z12, 行距 17px, y=188/205/222 互不重叠):
    --   188 电压 / 电流 / 压差
    --   205 串数 / 温度 / MOS / 容量
    --   222 左:循环次数    右:按键提示(静态)
    -- 原来 pbar(192-202)/power(204+)/temp(199-214)/info(217-232)/hint(221-236)
    -- 全挤在下 60px 里互相压字, 这是重排后的结果(功率已移进圆环内部)。
    t.info = reg(mkLabel("等待电池数据", F.z12, C.dim))
    lvgl.obj_align(t.info, nil, lvgl.ALIGN_IN_TOP_MID, 0, 188)

    t.temp = reg(mkLabel("温度 --", F.z12, C.dim))
    lvgl.obj_align(t.temp, nil, lvgl.ALIGN_IN_TOP_MID, 0, 205)

    t.cyc = reg(mkLabel("", F.z12, C.dim))
    lvgl.obj_align(t.cyc, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 222)

    t.hint = reg(mkLabel("X:电芯 O:断", F.z12, C.dim))
    lvgl.obj_align(t.hint, nil, lvgl.ALIGN_IN_TOP_RIGHT, -8, 222)

    return t
end

local function socColor(pct)
    if pct < 20 then return C.red
    elseif pct < 50 then return C.amber
    else return C.accent end
end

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
        s2[#s2 + 1] = string.format("%.1f~%.1f℃", info.temp_min, info.temp_max)
    end
    if info.mos_temp then s2[#s2 + 1] = string.format("MOS%.1f℃", info.mos_temp) end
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
end

------------------------------------------------------------
-- 电芯电压页（screen = "cells"）: 4列×6行网格, 均衡中绿色
------------------------------------------------------------
local function buildCellsUI()
    local t = {}
    t.elems = {}
    t.grid = {}

    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    t.title = mkLabel("电芯电压", F.z16, C.text)
    lvgl.obj_align(t.title, nil, lvgl.ALIGN_IN_TOP_MID, 0, 6)
    t.elems[#t.elems + 1] = t.title

    t.delta = mkLabel("压差 --", F.z12, C.amber)
    lvgl.obj_align(t.delta, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 8)
    t.elems[#t.elems + 1] = t.delta

    t.bal = mkLabel("", F.z12, C.green)
    lvgl.obj_align(t.bal, nil, lvgl.ALIGN_IN_TOP_RIGHT, -8, 8)
    t.elems[#t.elems + 1] = t.bal

    -- 4 列 × 6 行: 6 列时列距只有 52px, "01 3489" 宽约 48px 会粘连,
    -- 第 6 列还被屏右边裁掉; 4 列列距 74px, 最后一行结束在 y≈193
    for i = 1, 24 do
        local col = (i - 1) % 4
        local row = math.floor((i - 1) / 4)
        local r = mkLabel("", F.z12, C.dim)
        lvgl.obj_align(r, nil, lvgl.ALIGN_IN_TOP_LEFT,
            26 + col * 74, 38 + row * 28)
        t.grid[i] = r
        t.elems[#t.elems + 1] = r
    end

    t.hint = mkLabel("X:返回  O:raw读0x1000", F.z12, C.dim)
    lvgl.obj_align(t.hint, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -6)
    t.elems[#t.elems + 1] = t.hint

    return t
end

local function updateCells(info)
    if not cellsUI then return end
    lvgl.label_set_text(cellsUI.title,
        string.format("电芯电压 %d串", info.cell_count or 0))
    realignC(cellsUI.title, 6)
    lvgl.label_set_text(cellsUI.delta,
        string.format("压差 %dmV", info.delta or 0))

    -- 均衡位图 → 绿色标记
    local bal = info.balance or 0
    local nbal = 0
    for i = 1, 24 do
        local v = info.cells and info.cells[i] or nil
        if v then
            lvgl.label_set_text(cellsUI.grid[i],
                string.format("%02d %4d", i, v))
            if math.floor(bal / 2 ^ (i - 1)) % 2 == 1 then
                lvgl.obj_set_style_local_text_color(cellsUI.grid[i],
                    lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT,
                    lvgl.color_hex(C.green))
                nbal = nbal + 1
            else
                lvgl.obj_set_style_local_text_color(cellsUI.grid[i],
                    lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT,
                    lvgl.color_hex(C.text))
            end
        else
            lvgl.label_set_text(cellsUI.grid[i], "")
        end
    end
    lvgl.label_set_text(cellsUI.bal,
        (nbal > 0) and string.format("均衡%d串", nbal) or "")
    realignR(cellsUI.bal, -8, 8)   -- 文本变长后重新贴右边, 防越界被裁
end

------------------------------------------------------------
-- 扫描界面（screen = "scan"）: A/B 移动光标, O 确认, X 重扫
------------------------------------------------------------
local SCAN_ROW_Y = { 42, 72, 102, 132, 162 }

local function renderScan()
    if not scanUI then return end
    local start = math.max(1, math.min(scanCursor - 2, #scanResults - SCAN_ROWS + 2))
    for i = 1, SCAN_ROWS do
        local row = start + i - 1
        local d = scanResults[row]
        if d then
            local mark = (row == scanCursor) and "> " or "  "
            lvgl.label_set_text(scanUI.rows[i],
                mark .. d.name .. "  " .. d.rssi .. "dBm")
            lvgl.obj_set_style_local_text_color(scanUI.rows[i], lvgl.LABEL_PART_MAIN,
                lvgl.STATE_DEFAULT,
                lvgl.color_hex(row == scanCursor and C.accent or C.dim))
        else
            lvgl.label_set_text(scanUI.rows[i], "")
        end
    end
end

local function addDevice(name, rssi, mac)
    if name == nil or name == "" then return end
    for _, d in ipairs(scanResults) do
        if d.name == name then return end   -- 按广播名去重
    end
    scanResults[#scanResults + 1] = { name = name, mac = mac, rssi = rssi }
    if scanCursor == 0 then scanCursor = 1 end
    renderScan()
end

local function showScreen(scr)
    screen = scr
    setVisible(ui.elems, scr == "dash")
    setVisible(cellsUI.elems, scr == "cells")
    setVisible(scanUI.elems, scr == "scan")
    setVisible(errUI.elems, scr == "error")
    if scr == "scan" then renderScan() end
end

local showError   -- 前置声明(selectDevice 中可能提前用到)

local function selectDevice()
    local d = scanResults[scanCursor]
    if not d then return end
    scanSetSta("连接 " .. d.name .. " …")
    record("选择电池 " .. d.name)
    -- 定点连接(停止扫描, 只连这块电池), 记住 MAC 下次免扫描直连
    local ok, rc = bydble.connect(d.name, d.mac)
    if not ok then
        showError("连接启动失败",
            "bydble.connect 启动码 " .. tostring(rc) .. "\n按 O 重新扫描")
        scanSetSta("连接启动失败, 按X重试")
        return
    end
    pcall(function()
        fskv.set(BYD_NAME_KEY, d.name)
        if d.mac then fskv.set(BYD_MAC_KEY, d.mac) end
    end)
end

local function buildScanScreen()
    local t = {}
    t.elems = {}
    t.rows = {}

    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    t.title = mkLabel("选择电池(FD 开头)", F.z16, C.text)
    lvgl.obj_align(t.title, nil, lvgl.ALIGN_IN_TOP_MID, 0, 8)
    t.elems[#t.elems + 1] = t.title

    for i = 1, SCAN_ROWS do
        local y = SCAN_ROW_Y[i] or (42 + (i - 1) * 30)
        local r = mkLabel("", F.z16, C.dim)
        lvgl.obj_align(r, nil, lvgl.ALIGN_IN_TOP_LEFT, 14, y)
        t.rows[i] = r
        t.elems[#t.elems + 1] = r
    end

    t.sta = mkLabel("正在扫描附近电池…", F.z12, C.dim)
    lvgl.obj_align(t.sta, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -26)
    t.elems[#t.elems + 1] = t.sta

    t.hint = mkLabel("A上 B下 O确认 X重扫", F.z12, C.dim)
    lvgl.obj_align(t.hint, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -6)
    t.elems[#t.elems + 1] = t.hint

    function scanSetSta(txt)
        lvgl.label_set_text(t.sta, txt)
        lvgl.obj_align(t.sta, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -26)
    end

    return t
end

local function startScan()
    scanResults = {}
    scanCursor = 0
    renderScan()
    scanSetSta("正在扫描附近电池…")
    record("发起扫描")
    local ok = bydble.scan(15000)
    if not ok then
        scanSetSta("扫描启动失败, 按 X 重试")
    end
end

------------------------------------------------------------
-- 错误详情页（screen = "error"）: 离线调试用
------------------------------------------------------------
local function buildErrorUI()
    local t = {}
    t.elems = {}

    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    t.title = mkLabel("错误详情", F.z16, C.red)
    lvgl.obj_align(t.title, nil, lvgl.ALIGN_IN_TOP_MID, 0, 6)
    t.elems[#t.elems + 1] = t.title

    t.main = mkLabel("", F.z16, C.amber)
    lvgl.obj_align(t.main, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 30)
    t.elems[#t.elems + 1] = t.main

    t.ctx = mkLabel("", F.z12, C.text)
    lvgl.obj_align(t.ctx, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 76)
    t.elems[#t.elems + 1] = t.ctx

    t.hist = mkLabel("", F.z12, C.dim)
    lvgl.obj_align(t.hist, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 132)
    t.elems[#t.elems + 1] = t.hist

    t.hint = mkLabel("按 O 返回", F.z12, C.accent)
    lvgl.obj_align(t.hint, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -4)
    t.elems[#t.elems + 1] = t.hint

    return t
end

showError = function(kind, reason)
    record(kind .. ": " .. tostring(reason))
    prevScreen = (screen == "error") and prevScreen or screen

    if errUI then
        lvgl.label_set_text(errUI.main, kind .. "\n" .. tostring(reason))

        -- 上下文快照
        local peer = bydble.peer()
        local ctx = string.format(
            "连接:%s  MTU相关轮询:%s\n目标:%s\n对端:%s\n轮询间隔:%dms",
            bydble.connected() and "是" or "否",
            bydble.connected() and "运行中" or "停止",
            bydble.target() or "-",
            peer and peer:toHex() or "-",
            bydble.interval())
        lvgl.label_set_text(errUI.ctx, ctx)

        -- 事件历史
        local h = {}
        for i, e in ipairs(hist) do
            h[#h + 1] = e
            if i >= 6 then break end
        end
        lvgl.label_set_text(errUI.hist, table.concat(h, "\n"))

        showScreen("error")
    end
end

local function dismissError()
    if screen ~= "error" then return end
    if prevScreen == "scan" then
        showScreen("scan")
    else
        showScreen(prevScreen)
    end
end

------------------------------------------------------------
-- 按键处理
------------------------------------------------------------
local lastKeyMs = 0

local function dispatchKey(k)
    log.info("按键: " .. k)
    if screen == "error" then
        dismissError()
        return
    end
    if screen == "scan" then
        if k == "A" then
            if #scanResults > 0 then
                scanCursor = clamp(scanCursor - 1, 1, #scanResults)
                renderScan()
            end
        elseif k == "B" then
            if #scanResults > 0 then
                scanCursor = clamp(scanCursor + 1, 1, #scanResults)
                renderScan()
            end
        elseif k == "O" then
            selectDevice()
        elseif k == "X" then
            startScan()
        end
        return
    end
    if screen == "dash" then
        if k == "X" then
            showScreen("cells")             -- 电芯电压明细页
        elseif k == "O" then
            -- 断开并回扫描列表
            bydble.stop()
            dashClear()
            showScreen("scan")
            startScan()
        end
        return
    end
    if screen == "cells" then
        if k == "X" then
            showScreen("dash")
        elseif k == "O" then
            -- 原始寄存器读验证: 结果经 read 事件记录到历史(错误页可见)
            if bydble.raw(0x1000, 60) then
                record("发起 raw 0x1000/60")
            else
                record("raw 受理失败(忙?)")
            end
        end
        return
    end
end

local function setupKeys()
    local pins = { A = KEY_A, B = KEY_B, X = KEY_X, O = KEY_O }
    for k, pin in pairs(pins) do
        gpio.setup(pin, function()
            local t = mcu.ticks()
            if t - lastKeyMs < 200 then return end   -- 软件去抖
            lastKeyMs = t
            dispatchKey(k)
        end, gpio.PULLUP, gpio.FALLING)
        gpio.debounce(pin, 50)
    end
end

------------------------------------------------------------
-- bydble 事件注册
------------------------------------------------------------
sys.taskInit(function()
    pcall(function() fskv.init() end)

    -- 2.5Hz 实时刷新(400ms): 电压/电流/温度/压差/SoC 每轮都读;
    -- 电芯电压/均衡/探针/循环次数走全量轮, 约 10 轮(4s)补齐一次
    bydble.interval(400)

    ui = buildUI()
    cellsUI = buildCellsUI()
    scanUI = buildScanScreen()
    errUI = buildErrorUI()
    setVisible(ui.elems, false)          -- 四个界面同屏构建, 先全部隐藏
    setVisible(cellsUI.elems, false)
    setVisible(scanUI.elems, false)
    setVisible(errUI.elems, false)
    setupKeys()

    -- 扫描结果经事件上报(含名称/RSSI/MAC)
    bydble.on("scan", function(name, rssi, mac)
        addDevice(name, rssi, mac)
    end)
    bydble.on("scan_done", function()
        record("扫描结束")
        if screen == "scan" then
            scanSetSta(#scanResults > 0
                and "扫描结束, A/B选择 O确认" or "未发现电池, 按X重试")
        end
    end)

    bydble.on("found", function(name)
        record("自动发现 " .. tostring(name))
    end)

    -- 链路就绪
    bydble.on("connected", function(mtu)
        record("已连接 MTU=" .. mtu)
        if screen == "scan" then
            showScreen("dash")           -- 从扫描列表连上后自动进仪表盘
        end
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
        record(string.format("raw %04X %dB %s", addr,
                payload and #payload or 0,
                payload and payload:sub(1, 8):toHex() or ""))
    end)
    bydble.on("read_timeout", function(addr)
        record(string.format("raw %04X 超时", addr))
    end)

    -- 启动: 有记忆直接定点连接进仪表盘; 否则扫描列表
    local name = fskv.get(BYD_NAME_KEY)
    local mac  = fskv.get(BYD_MAC_KEY)
    if type(name) ~= "string" or #name == 0 then name = nil end

    if name then
        log.info("bydble", "日常模式: 定点连接", name)
        local ok = bydble.connect(name, mac)
        if ok then
            showScreen("dash")
            setSta("连接 " .. name)
        else
            showScreen("scan")
            startScan()
        end
    else
        showScreen("scan")
        startScan()
        log.info("bydble", "首次使用: 扫描并选择电池")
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
            if fresh then lastTick = info.time end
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
            elseif screen == "cells" and info.voltage then
                -- 电芯页只有全量轮(约 4s)才变, 没必要跟着实时值重绘 24 个格子
                local key = tostring(info.cell_count) .. "/" .. tostring(info.delta)
                    .. "/" .. tostring(info.balance)
                    .. "/" .. tostring(info.cells and info.cells[1])
                if key ~= lastCells then
                    lastCells = key
                    updateCells(info)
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
