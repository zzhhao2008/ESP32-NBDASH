------------------------------------------------------------
-- UI界面设计和暴露工具
-- 布局(320x240, 参考设计稿):
--   深色背景, 前景红色
--   左侧: SoC 大圆环(蓝色, 无底槽, 开口朝下) + 环内大号百分数
--         + 功率条(放电橙/充电绿) + 功率文本
--   右上: · 状态(在线绿/其他灰) + 充放电状态文字
--   右列: SoH / 电压 / 电流 / 温度(min/max) / 压差 / 循环
-- 暴露给 main.lua 的全局入口:
--   screen / buildUI / updateDash / updateDashAdv / dashClear / setSta
------------------------------------------------------------
screen = "dash"

function setSta(txt, color)
    if ui and ui.sta then
        lvgl.label_set_text(ui.sta, "· " .. tostring(txt or ""))
        local c = color
        if c == nil then
            c = (txt == "在线") and 0x36c26e or 0x76828f
        end
        lvgl.obj_set_style_local_text_color(ui.sta, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
        realignR(ui.sta, -8, 6)
    end
end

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

local parentNode = lvgl.scr_act()

------------------------------------------------------------
-- LVGL 320x240, LVGL 7.11
------------------------------------------------------------
local C = {
    bg = 0x0, -- 屏幕深色背景
    track = 0x1c242c, -- 功率条底槽
    fg = 0xF0484C, -- 前景红色(数字/数值)
    dim = 0xE0EEEE, -- 次要文字
    blue = 0x1E6BE6, -- 电量圆弧
    orange = 0xff9f43, -- 放电
    green = 0x36c26e -- 充电/在线
}

local F = {
    z16 = lvgl.font_get("opposans_m_16"),
    z22 = lvgl.font_get("opposans_m_22"),
    jbm56 = lvgl.font_load("/luadb/JBM56.bin")
}

local CHARGE_NAMES = {
    [0] = "静置",
    [1] = "充电中",
    [2] = "放电中"
}

-- 右列指标行: {注册名, 行y坐标} (y 84..214, 行距 26, 末行 214+16=230 不触底)
local VAL_ROWS = {{"vSoh", 84}, {"vV", 110}, {"vI", 136}, {"vT", 162}, {"vD", 188}, {"vCyc", 214}}
local VAL_NAMES = {"SoH:", "电压:", "电流:", "温度:", "压差:", "循环:"}

------------------------------------------------------------
-- build: 创建全部组件
------------------------------------------------------------
function buildUI()
    -- 屏幕深色背景
    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    -- 左侧 SoC 大圆环: 160x160 @(10,14), 135°->45° 开口朝下, 无底槽
    local arc = reg("arc", lvgl.arc_create(parentNode, nil))
    lvgl.obj_set_size(arc, 160, 160)
    lvgl.obj_set_pos(arc, 10, 14)
    lvgl.arc_set_bg_angles(arc, 150, 30)
    lvgl.arc_set_range(arc, 0, 100)
    lvgl.arc_set_value(arc, 0)
    -- 去掉圆环底槽背景
    lvgl.obj_set_style_local_bg_opa(arc, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_line_width(arc, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, 8)
    lvgl.obj_set_style_local_border_width(arc, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, 0)
    -- 指示弧: 蓝色, 12px, 圆头
    lvgl.obj_set_style_local_line_width(arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, 8)
    lvgl.obj_set_style_local_line_color(arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.blue))
    lvgl.obj_set_style_local_line_rounded(arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, true)

    -- 环内大号百分数: 数字用 JBM56, "%" 小一号贴在数字右侧
    local soc = reg("soc", mkLabel("--", F.jbm56, C.fg))
    lvgl.obj_align(soc, arc, lvgl.ALIGN_CENTER, 0, 6)
    local pct = reg("pct", mkLabel("%", F.z22, C.fg))
    lvgl.obj_align(pct, soc, lvgl.ALIGN_OUT_RIGHT_MID, 2, 4)
    lvgl.obj_set_hidden(pct, true)

    -- 功率条(圆角胶囊): 直接用 0-1500W 量程
    local pbar = reg("pbar", lvgl.bar_create(parentNode, nil))
    lvgl.obj_set_size(pbar, 140, 14)
    lvgl.obj_set_pos(pbar, 20, 162)
    lvgl.bar_set_range(pbar, 0, 5000)
    lvgl.bar_set_value(pbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_radius(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 7)
    lvgl.obj_set_style_local_border_width(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_top(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_bottom(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_left(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_right(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, 7)
    lvgl.obj_set_style_local_bg_color(pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.orange))

    -- 功率文本: 功率条下方居中
    local pwr = reg("pwr", mkLabel("--", F.z22, C.dim))
    lvgl.obj_align(pwr, pbar, lvgl.ALIGN_OUT_BOTTOM_MID, 0, 6)

    -- 右上: 状态(setSta 更新) + 充放电状态文字(updateDash 更新)
    local sta = reg("sta", mkLabel("", F.z16, C.dim))
    realignR(sta, -8, 6)
    local state = reg("state", mkLabel("", F.z16, C.dim))
    realignR(state, -8, 30)

    -- 右列: 静态名(左对齐 x=200) + 值(右对齐 -8)
    for i, row in ipairs(VAL_ROWS) do
        local k = mkLabel(VAL_NAMES[i], F.z16, C.dim)
        lvgl.obj_align(k, nil, lvgl.ALIGN_IN_TOP_LEFT, 200, row[2])
        reg(row[1], mkLabel("--", F.z16, C.fg))
        realignR(ui[row[1]], -8, row[2])
    end
end

buildUI()

------------------------------------------------------------
-- update: 在线实时刷新 (info = bydble.info())
------------------------------------------------------------
function updateDash(info)
    -- SoC 圆环 + 数字 (文本变宽后必须重新对齐, 否则偏离环心/溢出屏)
    local soc = info.soc
    lvgl.arc_set_value(ui.arc, clamp(math.floor((soc or 0) + 0.5), 0, 100))
    lvgl.label_set_text(ui.soc, soc and string.format("%d", math.floor(soc + 0.5)) or "--")
    lvgl.obj_align(ui.soc, ui.arc, lvgl.ALIGN_CENTER, 0, 6)
    lvgl.obj_align(ui.pct, ui.soc, lvgl.ALIGN_OUT_RIGHT_MID, 2, 4)
    lvgl.obj_set_hidden(ui.pct, soc == nil)
    lvgl.obj_set_style_local_text_color(ui.soc, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.fg))

    -- 充放电状态文字(右上): 静置灰 / 充电绿 / 放电橙
    if info.charge_state then
        lvgl.label_set_text(ui.state, CHARGE_NAMES[info.charge_state] or "?")
        local c = C.dim
        if info.charge_state == 1 then
            c = C.green
        elseif info.charge_state == 2 then
            c = C.orange
        end
        lvgl.obj_set_style_local_text_color(ui.state, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
        realignR(ui.state, -8, 30)
    end

    -- 实时功率: 功率条(充电绿/放电橙) + 功率文本
    local w = info.power or 0
    local wc = C.dim
    local wtxt
    if math.abs(w) > 5 then
        lvgl.bar_set_value(ui.pbar, clamp(math.abs(w), 0, 1500), w > 0 and lvgl.ANIM_ON or lvgl.ANIM_OFF)
        if w > 0 then
            wc = C.green
            wtxt = string.format("充电 %dW", w)
        else
            wc = C.orange
            wtxt = string.format("放电 %dW", -w)
        end
        lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(wc))
    else
        -- 静置/极小电流: 清掉上一次的 "放电 xxW", 别留旧读数
        lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
        wtxt = "0W"
    end
    lvgl.label_set_text(ui.pwr, wtxt)
    lvgl.obj_align(ui.pwr, ui.pbar, lvgl.ALIGN_OUT_BOTTOM_MID, 0, 6)
    lvgl.obj_set_style_local_text_color(ui.pwr, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(wc))

    -- 右列: SoH / 电压 / 电流 / 温度 / 压差 / 循环
    lvgl.label_set_text(ui.vSoh, (info.soh and info.soh > 0) and string.format("%.1f%%", info.soh) or "--")
    realignR(ui.vSoh, -8, VAL_ROWS[1][2])

    lvgl.label_set_text(ui.vV, info.voltage and string.format("%.2fV", info.voltage) or "--")
    realignR(ui.vV, -8, VAL_ROWS[2][2])

    lvgl.label_set_text(ui.vI, info.current and string.format("%.2fA", info.current) or "--")
    realignR(ui.vI, -8, VAL_ROWS[3][2])

    if info.temp_min and info.temp_max then
        lvgl.label_set_text(ui.vT,
            string.format("%d/%d", math.floor(info.temp_min + 0.5), math.floor(info.temp_max + 0.5)))
    else
        lvgl.label_set_text(ui.vT, "--")
    end
    realignR(ui.vT, -8, VAL_ROWS[4][2])

    lvgl.label_set_text(ui.vD, info.delta and string.format("%dmV", info.delta) or "--")
    realignR(ui.vD, -8, VAL_ROWS[5][2])

    lvgl.label_set_text(ui.vCyc, info.cycles and string.format("%d", info.cycles) or "--")
    realignR(ui.vCyc, -8, VAL_ROWS[6][2])
end

------------------------------------------------------------
-- 离线降级: 广播快照(免连接)刷新 SoC/电压, 其余清空
------------------------------------------------------------
function updateDashAdv(info)
    local soc = info.adv_soc
    lvgl.arc_set_value(ui.arc, clamp(math.floor((soc or 0) + 0.5), 0, 100))
    lvgl.label_set_text(ui.soc, soc and string.format("%d", math.floor(soc + 0.5)) or "--")
    lvgl.obj_align(ui.soc, ui.arc, lvgl.ALIGN_CENTER, 0, 6)
    lvgl.obj_align(ui.pct, ui.soc, lvgl.ALIGN_OUT_RIGHT_MID, 2, 4)
    lvgl.obj_set_hidden(ui.pct, soc == nil)
    lvgl.obj_set_style_local_text_color(ui.soc, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))

    lvgl.label_set_text(ui.state, "广播快照")
    lvgl.obj_set_style_local_text_color(ui.state, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    realignR(ui.state, -8, 30)

    lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
    lvgl.label_set_text(ui.pwr, "离线")
    lvgl.obj_align(ui.pwr, ui.pbar, lvgl.ALIGN_OUT_BOTTOM_MID, 0, 6)
    lvgl.obj_set_style_local_text_color(ui.pwr, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))

    lvgl.label_set_text(ui.vSoh, "--")
    realignR(ui.vSoh, -8, VAL_ROWS[1][2])
    lvgl.label_set_text(ui.vV, info.adv_voltage and string.format("%.2fV", info.adv_voltage) or "--")
    realignR(ui.vV, -8, VAL_ROWS[2][2])
    lvgl.label_set_text(ui.vI, "--")
    realignR(ui.vI, -8, VAL_ROWS[3][2])
    lvgl.label_set_text(ui.vT, "--")
    realignR(ui.vT, -8, VAL_ROWS[4][2])
    lvgl.label_set_text(ui.vD, "--")
    realignR(ui.vD, -8, VAL_ROWS[5][2])
    lvgl.label_set_text(ui.vCyc, "--")
    realignR(ui.vCyc, -8, VAL_ROWS[6][2])
end

------------------------------------------------------------
-- 断链清空读数, 保留 UI 骨架
------------------------------------------------------------
function dashClear()
    if ui == nil or ui.arc == nil then
        return
    end
    lvgl.arc_set_value(ui.arc, 0)
    lvgl.label_set_text(ui.soc, "--")
    lvgl.obj_align(ui.soc, ui.arc, lvgl.ALIGN_CENTER, 0, 6)
    lvgl.obj_set_hidden(ui.pct, true)
    lvgl.obj_set_style_local_text_color(ui.soc, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    lvgl.label_set_text(ui.state, "")
    lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
    lvgl.label_set_text(ui.pwr, "--")
    lvgl.obj_align(ui.pwr, ui.pbar, lvgl.ALIGN_OUT_BOTTOM_MID, 0, 6)
    lvgl.obj_set_style_local_text_color(ui.pwr, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    for _, row in ipairs(VAL_ROWS) do
        lvgl.label_set_text(ui[row[1]], "--")
        realignR(ui[row[1]], -8, row[2])
    end
end

-- 显示首次配置提示页面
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
