------------------------------------------------------------
-- UI 界面设计和暴露工具 (320x240, LVGL 7.11)
-- 布局(参考成熟 BMS 仪表盘的「大表盘 + 指标磁贴」结构):
--   顶栏  左: · 在线(连接状态)      右: 压差 xx mV
--   左侧  240° SoC 圆环(开口朝下, 有底槽) + 环内 56px 大号百分数
--         + 环内下方充放电状态; 环下 功率条(充电绿/放电橙) + 功率文本
--   右侧  电压 / 电流 两枚指标磁贴 + 温度主视觉磁贴(56px 大数字 + 区间)
-- 已移除 SoH / 循环次数, 温度放大为主视觉
-- 暴露给 main.lua 的全局入口:
--   screen / buildUI / updateDash / updateDashAdv / dashClear / setSta
------------------------------------------------------------
screen = "dash"

------------------------------------------------------------
-- 配色 / 字体
------------------------------------------------------------
local C = {
    bg = 0x0b1015, -- 屏幕底色
    panel = 0x151e27, -- 磁贴底色
    track = 0x1e2a35, -- 圆环底槽 / 进度条底槽
    text = 0xe8f1f6, -- 主数值
    dim = 0x74848f, -- 说明文字 / 单位
    accent = 0x00c896, -- 正常(SoC >= 50)
    amber = 0xf5a623, -- 注意(SoC < 50 / 温度偏高 / 压差偏大)
    green = 0x36c26e, -- 充电 / 在线
    orange = 0xff9f43, -- 放电
    red = 0xe0555a, -- 告警(SoC < 20 / 温度过高 / 压差过大)
    stale = 0x3c4a57 -- 离线时的圆环
}

local F = {
    z12 = lvgl.font_get("opposans_m_12"),
    z16 = lvgl.font_get("opposans_m_16"),
    z22 = lvgl.font_get("opposans_m_22")
}
-- 大号数字字体(缺失时退化为 22px, 保证不崩)
F.jbm56 = lvgl.font_load("/luadb/JBM56.bin") or F.z22

local CHARGE_NAMES = {
    [0] = "静置",
    [1] = "充电中",
    [2] = "放电中"
}

------------------------------------------------------------
-- 尺寸常量(全部集中在此, 便于微调)
------------------------------------------------------------
local RING_X, RING_Y, RING_SZ, RING_W = 6, 24, 168, 12 -- 圆环: 左上角/直径/线宽
local SOC_DY = -13 -- 大号数字相对环心的纵向偏移
local PCT_DY = 14 -- "%" 相对数字中线的纵向偏移
local STATE_DY = 29 -- 充放电状态相对环心的纵向偏移
local PBAR_X, PBAR_Y, PBAR_W, PBAR_H = 30, 180, 120, 9
local PWR_DY = 104 -- 功率文本相对环心的纵向偏移
local TILE_X, TILE_W = 186, 128 -- 右侧磁贴列
local T_V_Y, T_I_Y, T_T_Y = 20, 70, 120 -- 电压/电流/温度 磁贴顶部 y
local T_H, T_T_H = 46, 108 -- 磁贴高度
local CAP_X, CAP_Y = 10, 6 -- 磁贴标题内边距
local VAL_X, VAL_Y = 10, 20 -- 磁贴数值内边距

------------------------------------------------------------
-- 基础辅助
------------------------------------------------------------
local parentNode = lvgl.scr_act()

local function reg(name, obj)
    if (ui == nil) then
        ui = {}
    end
    if ui[name] ~= nil then
        log.info("UI", "UI元素已存在:", name)
        return
    end
    ui[name] = obj
    return obj
end

local function setColor(o, c)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
end

local function setFont(o, f)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, f)
end

-- 顶栏连接状态: setSta("在线") / setSta("扫描中") / setSta(txt, 颜色)
function setSta(txt, color)
    if ui == nil or ui.sta == nil then
        return
    end
    lvgl.label_set_text(ui.sta, "· " .. tostring(txt or ""))
    local c = color
    if c == nil then
        c = (txt == "在线") and C.green or C.dim
    end
    setColor(ui.sta, c)
    lvgl.obj_align(ui.sta, nil, lvgl.ALIGN_IN_TOP_LEFT, 7, 2)
end

-- 圆角磁贴(纯背景面板, 不接收触摸)
local function mkTile(x, y, w, h)
    local o = lvgl.obj_create(parentNode, nil)
    lvgl.obj_set_size(o, w, h)
    lvgl.obj_set_pos(o, x, y)
    lvgl.obj_set_style_local_radius(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.panel))
    lvgl.obj_set_style_local_border_width(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    return o
end

-- 磁贴标题(12px 说明文字)
local function mkCap(tile, txt)
    local o = mkLabel(txt, F.z12, C.dim)
    lvgl.obj_align(o, tile, lvgl.ALIGN_IN_TOP_LEFT, CAP_X, CAP_Y)
    return o
end

-- 磁贴数值(22px 主数值, 左对齐, 变长不影响排版)
local function mkVal(tile, txt, color)
    local o = mkLabel(txt, F.z22, color)
    lvgl.obj_align(o, tile, lvgl.ALIGN_IN_TOP_LEFT, VAL_X, VAL_Y)
    return o
end

-- 240° 环(150 -> 30, 开口朝下)的一个弧对象
local function mkArc(value, color)
    local a = lvgl.arc_create(parentNode, nil)
    lvgl.obj_set_size(a, RING_SZ, RING_SZ)
    lvgl.obj_set_pos(a, RING_X, RING_Y)
    lvgl.arc_set_bg_angles(a, 150, 30)
    lvgl.arc_set_range(a, 0, 100)
    lvgl.arc_set_value(a, value)
    -- 底槽不用圆弧自带背景, 由独立的弧对象绘制
    lvgl.obj_set_style_local_bg_opa(a, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(a, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_line_width(a, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, RING_W)
    lvgl.obj_set_style_local_line_width(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, RING_W)
    lvgl.obj_set_style_local_line_color(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(color))
    lvgl.obj_set_style_local_line_rounded(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, true)
    return a
end

------------------------------------------------------------
-- 分级配色
------------------------------------------------------------
local function socColor(pct)
    if pct < 20 then
        return C.red
    elseif pct < 50 then
        return C.amber
    end
    return C.accent
end

local function tempColor(t)
    if t >= 55 then
        return C.red
    elseif t >= 45 then
        return C.amber
    end
    return C.accent
end

local function deltaColor(d)
    if d >= 60 then
        return C.red
    elseif d >= 30 then
        return C.amber
    end
    return C.dim
end

------------------------------------------------------------
-- build: 创建全部组件
------------------------------------------------------------
function buildUI()
    lvgl.obj_set_style_local_bg_color(parentNode, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    -- 顶栏: 左连接状态(setSta 更新) / 右压差
    local sta = reg("sta", mkLabel("", F.z12, C.dim))
    lvgl.obj_align(sta, nil, lvgl.ALIGN_IN_TOP_LEFT, 7, 2)
    local dlt = reg("dlt", mkLabel("", F.z12, C.dim))
    realignR(dlt, -7, 2)

    -- SoC 圆环: 先画底槽(整圈 240°), 再画指示弧
    local trk = reg("trk", mkArc(100, C.track))
    local arc = reg("arc", mkArc(0, C.accent))

    -- 环内: 大号百分数(JBM56) + 小号 "%" + 充放电状态
    local soc = reg("soc", mkLabel("--", F.jbm56, C.text))
    lvgl.obj_align(soc, arc, lvgl.ALIGN_CENTER, 0, SOC_DY)
    local pct = reg("pct", mkLabel("%", F.z22, C.dim))
    lvgl.obj_align(pct, soc, lvgl.ALIGN_OUT_RIGHT_MID, 2, PCT_DY)
    lvgl.obj_set_hidden(pct, true)
    local state = reg("state", mkLabel("", F.z16, C.dim))
    lvgl.obj_align(state, arc, lvgl.ALIGN_CENTER, 0, STATE_DY)

    -- 环下: 功率条 + 功率文本
    local pbar = reg("pbar", lvgl.bar_create(parentNode, nil))
    lvgl.obj_set_size(pbar, PBAR_W, PBAR_H)
    lvgl.obj_set_pos(pbar, PBAR_X, PBAR_Y)
    lvgl.bar_set_range(pbar, 0, 5100)
    lvgl.bar_set_value(pbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_radius(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 3)
    lvgl.obj_set_style_local_border_width(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, 3)
    lvgl.obj_set_style_local_bg_color(pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.orange))

    local pwr = reg("pwr", mkLabel("--", F.z22, C.dim))
    lvgl.obj_align(pwr, arc, lvgl.ALIGN_CENTER, 0, PWR_DY)

    -- 右侧磁贴: 电压 / 电流 / 温度
    local tv = reg("tv", mkTile(TILE_X, T_V_Y, TILE_W, T_H))
    reg("vVCap", mkCap(tv, "电压"))
    reg("vV", mkVal(tv, "--", C.text))

    local ti = reg("ti", mkTile(TILE_X, T_I_Y, TILE_W, T_H))
    reg("vICap", mkCap(ti, "电流"))
    reg("vI", mkVal(ti, "--", C.text))

    local tt = reg("tt", mkTile(TILE_X, T_T_Y, TILE_W, T_T_H))
    reg("vTCap", mkCap(tt, "温度"))
    reg("vTRange", mkLabel("", F.z12, C.dim))
    lvgl.obj_align(ui.vTRange, tt, lvgl.ALIGN_IN_TOP_RIGHT, -10, CAP_Y)
    local tBig = reg("vT", mkLabel("--", F.jbm56, C.accent))
    lvgl.obj_align(tBig, tt, lvgl.ALIGN_IN_TOP_LEFT, 9, 30)
    local tUnit = reg("vTUnit", mkLabel("C", F.z16, C.dim))
    lvgl.obj_align(tUnit, tBig, lvgl.ALIGN_OUT_RIGHT_MID, 2, 14)
    lvgl.obj_set_hidden(tUnit, true)
end

------------------------------------------------------------
-- 内部: SoC 圆环 + 数字(online=false 时整体降为灰色)
------------------------------------------------------------
local function applySoc(soc, online)
    local pct = clamp(math.floor((soc or 0) + 0.5), 0, 100)
    lvgl.arc_set_value(ui.arc, soc and pct or 0)
    lvgl.obj_set_hidden(ui.arc, soc == nil or pct == 0)

    lvgl.label_set_text(ui.soc, soc and string.format("%d", pct) or "--")
    lvgl.obj_align(ui.soc, ui.arc, lvgl.ALIGN_CENTER, -3, SOC_DY)
    lvgl.obj_align(ui.pct, ui.soc, lvgl.ALIGN_OUT_RIGHT_MID, 0, PCT_DY)
    lvgl.obj_set_hidden(ui.pct, soc == nil)

    local c, rc = C.dim, C.stale
    if soc ~= nil and online then
        c = (pct < 20) and C.red or C.text
        rc = socColor(pct)
    end
    setColor(ui.soc, c)
    lvgl.obj_set_style_local_line_color(ui.arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(rc))
end

------------------------------------------------------------
-- 内部: 充放电状态文字
------------------------------------------------------------
local function applyState(txt, color)
    lvgl.label_set_text(ui.state, txt or "")
    lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)
    setColor(ui.state, color or C.dim)
end

------------------------------------------------------------
-- 内部: 功率条 + 功率文本(静置/离线时归零)
------------------------------------------------------------
local function applyPower(w, online)
    if not online then
        lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
        lvgl.label_set_text(ui.pwr, "离线")
        setColor(ui.pwr, C.dim)
        lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, PWR_DY)
        return 0
    end

    local dir, c, txt = 0, C.dim, "0 W"
    w = w or 0
    w = w * 10
    if w > 5 then
        dir, c, txt = 1, C.green, string.format("%d W", math.floor(w + 0.5))
    elseif w < -5 then
        dir, c, txt = -1, C.orange, string.format("%d W", math.floor(-w + 0.5))
    end
    lvgl.bar_set_value(ui.pbar, dir == 0 and 0 or clamp(math.floor(math.abs(w) + 0.5), 0, 5100), lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
    lvgl.label_set_text(ui.pwr, txt)
    lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, PWR_DY)
    setColor(ui.pwr, c)
    return dir
end

------------------------------------------------------------
-- 内部: 温度主视觉(大数字 + 区间)
------------------------------------------------------------
local function applyTemp(tmin, tmax)
    local has = (tmin ~= nil and tmax ~= nil)
    if has then
        setFont(ui.vT, F.jbm56)
        lvgl.label_set_text(ui.vT, string.format("%d", math.floor(tmax + 0.5)))
        setColor(ui.vT, tempColor(tmax))
        lvgl.label_set_text(ui.vTRange, string.format("%.1f ~ %.1f", tmin, tmax))
        setColor(ui.vTRange, C.dim)
    else
        setFont(ui.vT, F.z22)
        lvgl.label_set_text(ui.vT, "--")
        setColor(ui.vT, C.dim)
        lvgl.label_set_text(ui.vTRange, "")
    end
    -- 字宽变化后重新贴位(数字靠磁贴左边, ℃ 跟在大数字右侧)
    lvgl.obj_align(ui.vT, ui.tt, lvgl.ALIGN_IN_TOP_LEFT, 9, has and 30 or 34)
    lvgl.obj_align(ui.vTUnit, ui.vT, lvgl.ALIGN_OUT_RIGHT_MID, 2, 14)
    lvgl.obj_set_hidden(ui.vTUnit, not has)
    lvgl.obj_align(ui.vTRange, ui.tt, lvgl.ALIGN_IN_TOP_RIGHT, -10, CAP_Y)
end

------------------------------------------------------------
-- update: 在线实时刷新 (info = bydble.info())
------------------------------------------------------------
function updateDash(info)
    applySoc(info.soc, true)

    -- 充放电状态(静置灰 / 充电绿 / 放电橙); 无 charge_state 时按功率推断
    local dir = applyPower(info.power, true)
    local cs = info.charge_state
    if cs == nil then
        cs = (dir > 0) and 1 or ((dir < 0) and 2 or 0)
    end
    applyState(CHARGE_NAMES[cs] or "静置",
        (cs == 1) and C.green or ((cs == 2) and C.orange or C.dim))

    -- 电压 / 电流
    lvgl.label_set_text(ui.vV, info.voltage and string.format("%.2f V", info.voltage) or "--")
    setColor(ui.vV, info.voltage and C.text or C.dim)
    lvgl.label_set_text(ui.vI, info.current and string.format("%.2f A", info.current) or "--")
    setColor(ui.vI, (not info.current) and C.dim or
        ((dir > 0) and C.green or ((dir < 0) and C.orange or C.text)))

    -- 温度(主视觉) / 压差(顶栏)
    applyTemp(info.temp_min, info.temp_max)
    if info.delta then
        lvgl.label_set_text(ui.dlt, string.format("压差 %dmV", info.delta))
        setColor(ui.dlt, deltaColor(info.delta))
    else
        lvgl.label_set_text(ui.dlt, "压差 --")
        setColor(ui.dlt, C.dim)
    end
    realignR(ui.dlt, -7, 2)
end

------------------------------------------------------------
-- 离线降级: 广播快照(免连接) — 只有 SoC / 电压可信
------------------------------------------------------------
function updateDashAdv(info)
    applySoc(info.adv_soc, false)
    applyState("广播快照", C.dim)
    applyPower(nil, false)

    lvgl.label_set_text(ui.vV, info.adv_voltage and string.format("%.2f V", info.adv_voltage) or "--")
    setColor(ui.vV, info.adv_voltage and C.text or C.dim)
    lvgl.label_set_text(ui.vI, "--")
    setColor(ui.vI, C.dim)

    applyTemp(nil, nil)
    lvgl.label_set_text(ui.dlt, "压差 --")
    setColor(ui.dlt, C.dim)
    realignR(ui.dlt, -7, 2)
end

------------------------------------------------------------
-- 断链清空读数, 保留 UI 骨架
------------------------------------------------------------
function dashClear()
    if ui == nil or ui.arc == nil then
        return
    end
    applySoc(nil, false)
    applyState("", C.dim)
    applyPower(nil, false)
    lvgl.label_set_text(ui.pwr, "--")
    setColor(ui.pwr, C.dim)
    lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, PWR_DY)

    lvgl.label_set_text(ui.vV, "--")
    setColor(ui.vV, C.dim)
    lvgl.label_set_text(ui.vI, "--")
    setColor(ui.vI, C.dim)
    applyTemp(nil, nil)
    lvgl.label_set_text(ui.dlt, "压差 --")
    setColor(ui.dlt, C.dim)
    realignR(ui.dlt, -7, 2)
end

------------------------------------------------------------
-- 显示首次配置提示页面
------------------------------------------------------------
function startConfigScr()
    local scr = parentNode

    local img = lvgl.img_create(scr, nil)
    lvgl.img_set_src(img, "/luadb/cfgbg.png")
    lvgl.obj_set_pos(img, 0, 0)

    -- 使用二维码连接wifi
    local qrcode_w = lvgl.qrcode_create(scr, 100, 0xffffff, 0x0)
    lvgl.qrcode_update(qrcode_w, "WIFI:T:WPA;S:DASH_" .. STATUS.MAC .. ";P:114514..;;")
    lvgl.obj_align(qrcode_w, lvgl.scr_act(), lvgl.ALIGN_CENTER, -60, 20)

    local qrcode_t = lvgl.qrcode_create(scr, 100, 0xffffff, 0x0)
    lvgl.qrcode_update(qrcode_t, "http://192.168.4.1/")
    lvgl.obj_align(qrcode_t, lvgl.scr_act(), lvgl.ALIGN_CENTER, 80, 20)
end

------------------------------------------------------------
-- 创建界面(本文件被 require 时立即执行, ui 表由 main.lua 预先建好)
------------------------------------------------------------
buildUI()
