------------------------------------------------------------
-- nbdash 主题模块 · NTM（320x240, LVGL 7.4）
--   由 multitheme/ui.lua 通过写死的 require "thm_ntm" 加载；
--   每个实例独立创建根容器与全部控件，destroy() 整体删除。
--   实例接口与其它主题一致（见 readme.md「主题模块接口」）。
------------------------------------------------------------
local M = {
    id = "ntm",
    name = "NTM",
    desc = "熔岩 C1：梯形状态签 / 栅格底 / Boost 能量带",
    order = 1,
    caps = { colors = false, images = false },
}

------------------------------------------------------------
-- 颜色令牌(NTM 熔岩 C1) / 字体 / 布局常量（模块级只读）
------------------------------------------------------------
local C = {
    bg = 0x06070a,
    bg2 = 0x101218,
    line = 0x2a2e36,
    ink = 0xf4f4f2,
    dim = 0x8c8f96,
    ghost = 0x262729,   -- #f4f4f222 叠在 BG 上的实色
    acc = 0xff5f1f,     -- 主橙
    acc2 = 0xffb020,    -- 琥珀(电量 / PARK)
    hot = 0xff2a1a,     -- 红(高速 / X 档 / 条尾)
    nfx = 0xff3b1f,     -- Boost 橙红
    regen = 0x5cff7a,   -- 动能回收绿
    green = 0x5cff7a,   -- A / E 档绿
    blue = 0x22d3ff,    -- D 档蓝
    red = 0xff2a1a      -- S / X 档红
}
local C_AMBER = C.acc2

local F = {
    z12 = lvgl.font_get("opposans_m_12"),
    z16 = lvgl.font_get("opposans_m_16"),
    z22 = lvgl.font_get("opposans_m_22")
}
-- 速度字体: JBM96(96px 等宽, 每字符前进 58px); 未打包时退回 22px 防止崩溃
F.spd = lvgl.font_load("/luadb/JBM96.bin") or F.z22

------------------------------------------------------------
-- 布局常量(320x240; 与 preview/preview.html 同一套坐标)
------------------------------------------------------------
local W, H = 320, 240
local TOP_LINE_Y, HOTLINE_Y = 19, 237

-- 纵向栅格与 Boost 能量带
local GRID_X = { 23, 62, 101, 140, 179, 218, 257, 296 }
local GRID_A = { 0.34, 0.46, 0.40, 0.34, 0.30, 0.34, 0.40, 0.46 }
local GRID_N = #GRID_X
local BAND_TOP = { 0x661b12, 0x591911, 0x4c1610, 0x40130f,
                   0x33110e, 0x260e0d, 0x1a0b0b, 0x0d090b }
local BAND_BOT = { 0x0d090b, 0x1a0b0b, 0x260e0d, 0x33110e,
                   0x40130f, 0x4c1610, 0x591911, 0x661b12 }
local BAND_N, BAND_H, BAND_TY, BAND_BY = 8, 5, 20, 196

-- 左列: 电量 / 续航
local BAT_LABEL_Y, BAT_NUM_Y = 32, 45
local BAT_SEG_X, BAT_SEG_Y = 12, 82
local BAT_SEG_N, BAT_SEG_W, BAT_SEG_H, BAT_SEG_GAP = 10, 5, 6, 1 -- 总宽 10*5+9*1=59, 避免被 96px 前导 0 压住
local RANGE_LABEL_Y, RANGE_VAL_Y = 95, 107

-- 中轴: 车速 / 单位 / 提示 / 辉光
local SPD_CELL, SPD_START_X, SPD_Y = 58, 73, 50
local SPD_W = SPD_CELL * 3
local UNIT_X, UNIT_Y = 214, 139
local HINT_Y = 43
local GLOW_CX, GLOW_CY = 160, 139
local GLOW = {
    { w = 160, h = 22, a = 0.10 },
    { w = 146, h = 20, a = 0.19 },
    { w = 132, h = 18, a = 0.32 },
    { w = 116, h = 16, a = 0.50 },
    { w = 98,  h = 13, a = 0.74 },
    { w = 80,  h = 10, a = 1.00 }
}

-- 右列: 档位方框 + 旋转准星(4 个普通圆角小点, 不用 arc, 真机稳定)
local GEAR_X, GEAR_Y, GEAR_W, GEAR_H = 256, 48, 46, 40
local GEAR_LABEL_CX, GEAR_LABEL_Y = 279, 93
local RET_CX, RET_CY, RET_R = 302, 48, 16
local RET_DOT = 3
local GEAR_FLASH = 0.28

-- 底部: 斜切 24 段功率条 / 峰值 / 功率 / 里程
local PB_X0, PB_Y = 76, 162
local PB_N, PB_ADV, PB_W, PB_SLANT = 24, 7, 5, 2
local PB_SLICE_H = 4
local PEAK_X, PEAK_Y = 76, 180
local PWR_RIGHT, PWR_Y = 238, 172
local KW_X, KW_Y = 242, 186
local ODO_Y, ODO_KM_RIGHT, ODO_VAL_RIGHT = 221, 313, 297

-- 顶栏
local TOP_RIGHT_X = 313
local STA_X, STA_Y = 18, 2
local BADGE_N, BADGE_TOPH, BADGE_ROWH = 9, 48, 2

-- 功率阈值 / 量程
local BOOST_ON_W, BOOST_OFF_W = 2000, 1700
local PWR_MAX, REGEN_MAX, REGEN_ON = 5000, 1500, -60
local ALARM_BAT = 20

------------------------------------------------------------
-- 基础辅助
------------------------------------------------------------
local function clamp(v, lo, hi)
    if v < lo then
        return lo
    elseif v > hi then
        return hi
    end
    return v
end

-- 两色线性混合(t=0→a, t=1→b); 返回 24bit RGB
local function mix(a, b, t)
    t = clamp(t, 0, 1)
    local ar, ag, ab = math.floor(a / 65536) % 256, math.floor(a / 256) % 256, a % 256
    local br, bg, bb = math.floor(b / 65536) % 256, math.floor(b / 256) % 256, b % 256
    local r = math.floor(ar + (br - ar) * t + 0.5)
    local g = math.floor(ag + (bg - ag) * t + 0.5)
    local bl = math.floor(ab + (bb - ab) * t + 0.5)
    if r < 0 then r = 0 elseif r > 255 then r = 255 end
    if g < 0 then g = 0 elseif g > 255 then g = 255 end
    if bl < 0 then bl = 0 elseif bl > 255 then bl = 255 end
    return r * 65536 + g * 256 + bl
end

local function hex6(v)
    return string.format("%06x", math.floor(v) % 0x1000000)
end

-- NTM pulse(): ph 的小数部分 0→1, 前 20% 快速上升, 后 80% 缓降
local function eo4(x)
    local u = 1 - clamp(x, 0, 1)
    return 1 - u * u * u * u
end

local function pulse(ph)
    ph = ph - math.floor(ph)
    if ph < 0.2 then
        return eo4(ph / 0.2)
    end
    return 1 - eo4((ph - 0.2) / 0.8)
end

local function setLabelColor(o, c)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
end

local function setFont(o, f)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, f)
end

-- 圆角纯色块(无边框/无内边距)
local function mkBox(parent, x, y, w, h, r, c)
    local o = lvgl.obj_create(parent, nil)
    lvgl.obj_set_size(o, w, h)
    lvgl.obj_set_pos(o, x, y)
    lvgl.obj_set_style_local_radius(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, r)
    lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
    lvgl.obj_set_style_local_bg_opa(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
    lvgl.obj_set_style_local_border_width(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    return o
end

-- 文本 label(align 为 nil 时只创建不定位)
local function mkLabel(parent, txt, font, c, align, x, y)
    local o = lvgl.label_create(parent, nil)
    lvgl.label_set_text(o, txt)
    setFont(o, font)
    setLabelColor(o, c)
    if align then
        lvgl.obj_align(o, parent, align, x or 0, y or 0)
    end
    return o
end


function M.new(opts)
    -- 每个实例自建全屏根容器：所有控件挂它下面，切换/预览结束可整体销毁
    local root = lvgl.cont_create(lvgl.scr_act(), nil)
    lvgl.obj_set_size(root, 320, 240)
    lvgl.obj_set_pos(root, 0, 0)
    lvgl.obj_set_style_local_pad_all(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_border_width(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_color(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(0x0b1015))
    lvgl.obj_set_style_local_bg_opa(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
    local ui = { root = root, elems = {} }
    local alive = true
    local animList = {}

-- 仪表盘内绝对像素对齐(基对象为 320 宽的 dash)
local function alignTL(o, x, y)
    lvgl.obj_align(o, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, x, y)
end

local function alignTC(o, cx, y)
    lvgl.obj_align(o, ui.dash, lvgl.ALIGN_IN_TOP_MID, cx - W / 2, y)
end

local function alignTR(o, rx, y)
    lvgl.obj_align(o, ui.dash, lvgl.ALIGN_IN_TOP_RIGHT, rx - W, y)
end

-- 准星小点位置: 以档位框右上角为圆心, rot 为当前旋转角(度)
local function retPos(rot)
    local a = math.rad(rot)
    return math.floor(RET_CX + RET_R * math.cos(a) - RET_DOT / 2 + 0.5),
           math.floor(RET_CY + RET_R * math.sin(a) - RET_DOT / 2 + 0.5)
end

------------------------------------------------------------
-- 文本宽度估算(UTF-8): ASCII 半宽, 其它(中文/全角)全宽
------------------------------------------------------------
local function utf8Step(s, i)
    local b = s:byte(i) or 0
    if b < 0x80 then
        return 1, 1
    elseif b < 0xE0 then
        return 2, 2
    elseif b < 0xF0 then
        return 3, 2
    end
    return 4, 2
end

local function fitText(s, maxW, cjkW, asciiW)
    s = tostring(s or "")
    local total, i = 0, 1
    while i <= #s do
        local step, wide = utf8Step(s, i)
        total = total + ((wide == 1) and asciiW or cjkW)
        i = i + step
    end
    if total <= maxW then
        return s
    end
    local limit = maxW - cjkW
    local out, w, pos = {}, 0, 1
    while pos <= #s do
        local step, wide = utf8Step(s, pos)
        local cw = (wide == 1) and asciiW or cjkW
        if w + cw > limit then
            break
        end
        out[#out + 1] = s:sub(pos, pos + step - 1)
        w = w + cw
        pos = pos + step
    end
    return table.concat(out) .. "…"
end

local function fmtDist(v)
    v = tonumber(v) or 0
    if v < 0 then
        v = 0
    elseif v > 999 then
        v = 999
    end
    if v >= 100 then
        return string.format("%d", math.floor(v + 0.5))
    end
    return string.format("%.1f", v)
end

------------------------------------------------------------
-- 渲染缓存: 只有值变化时才调用 LVGL
------------------------------------------------------------
local cache = {}

local function putText(o, key, s)
    if cache[key] == s then
        return false
    end
    lvgl.label_set_text(o, s)
    cache[key] = s
    return true
end

local function putColor(o, key, c)
    if cache[key] == c then
        return
    end
    setLabelColor(o, c)
    cache[key] = c
end

local function putBg(o, key, c)
    if cache[key] == c then
        return
    end
    lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
    cache[key] = c
end

------------------------------------------------------------
-- 运行期状态
------------------------------------------------------------
local g = {
    on = false,         -- 仪表盘可见
    cfgOn = false,      -- 配置引导页可见
    stale = true,       -- 无有效遥测(占位/离线)
    staleMsg = "等待数据",
    staleCol = C_AMBER,

    -- 目标值 / 平滑显示值
    spdT = 0, spd = 0,
    pwT = 0, pw = 0,
    batT = 0, bat = 0, batValid = false,
    locked = false,
    gearVal = nil, gearTxt = "-", gearMode = "--", gearCol = C.dim,
    gearFlash = 0,
    boostOn = false, boost = 0, peak = 0,
    range = nil, trip = nil, volt = nil,

    -- 顶栏
    staTxt = "", staArg = nil,
    dotOpa = -1,

    -- 配置页状态
    cfgStaTxt = nil, cfgStaCol = nil,

    -- 时钟 / 衍生缓存
    at = 0, p4 = 1, boostQ = 0,
    ret = 0, retQ = -1,
    barKey = "", glowShown = false, hintShown = false, ghostHidden = nil
}

------------------------------------------------------------
-- 档位映射
------------------------------------------------------------
local function gearSpec(gearVal, locked, stale)
    if stale then
        return "-", "--", C.dim
    end
    if locked then
        return "P", "已锁车", C_AMBER
    end
    local n = tonumber(gearVal)
    if n == nil then
        return "-", "--", C.dim
    end
    n = math.floor(n)
    if n >= 4 then
        return "X", "自定义模式", C.red
    elseif n == 0 then
        return "A", "助力推行", C.green
    elseif n == 1 then
        return "E", "节能模式", C.green
    elseif n == 2 then
        return "D", "通勤模式", C.blue
    elseif n == 3 then
        return "S", "运动模式", C.red
    end
    return "-", "--", C.dim
end

local function applyGear(gearVal, locked, stale)
    local txt, mode, col = gearSpec(gearVal, locked, stale)
    if txt ~= g.gearTxt or mode ~= g.gearMode or col ~= g.gearCol then
        g.gearFlash = GEAR_FLASH
    end
    g.gearTxt, g.gearMode, g.gearCol = txt, mode, col
    g.gearVal = gearVal
end

------------------------------------------------------------
-- 分项渲染(全部带缓存, 仅变化时调 LVGL)
------------------------------------------------------------
local function syncDerived()
    g.p4 = pulse(g.at * 4)
    g.boostQ = math.floor(clamp(g.boost, 0, 1) * 20 + 0.5) / 20
end

-- 栅格 / 上下能量带 / Boost 辉光胶囊
local function renderAtmosphere()
    local n = clamp(g.boost, 0, 1)
    local nQ = g.boostQ

    -- 上下 8 段能量带(纯色块叠出 NTM 的 grad bands 效果)
    local pulseQ = math.floor((0.55 + 0.45 * g.p4) * 10 + 0.5) / 10
    local bandS = math.floor(n * (0.78 + 0.22 * pulseQ) * 20 + 0.5) / 20
    for i = 1, BAND_N do
        putBg(ui.bandT[i], "bt" .. i, mix(C.bg, BAND_TOP[i], bandS))
        putBg(ui.bandB[i], "bb" .. i, mix(C.bg, BAND_BOT[i], bandS))
    end

    -- 纵向栅格(普通=暗灰线 / Boost 染橙红 / 回收染淡绿)
    local regenK = 0
    if not g.stale and g.pw < REGEN_ON then
        regenK = clamp(-g.pw / REGEN_MAX, 0, 1)
    end
    for i = 1, GRID_N do
        local col = mix(C.bg, C.line, GRID_A[i])
        if n > 0.01 then
            col = mix(col, C.nfx, 0.36 * nQ)
        elseif regenK > 0.05 then
            col = mix(col, C.regen, 0.22 * regenK)
        end
        putBg(ui.grid[i], "grid" .. i, col)
    end

    -- 底部高亮线: 普通与 BG 同色(隐形), Boost 转橙红
    putBg(ui.hotLine, "hotLine", mix(C.bg, C.nfx, 0.90 * nQ))
    putBg(ui.topLine, "topLine", nQ > 0.02 and mix(C.line, C.nfx, 0.85 * nQ) or C.line)

    -- 车速下方辉光胶囊: 6 层同心圆角块
    if n > 0.01 then
        if not g.glowShown then
            for i = 1, #GLOW do
                lvgl.obj_set_hidden(ui.glow[i], false)
            end
            g.glowShown = true
        end
        local gs = math.floor(n * pulseQ * 20 + 0.5) / 20
        for i = 1, #GLOW do
            local gd = GLOW[i]
            local a = clamp(gs * gd.a * 1.05, 0, 1)
            local target = (i == #GLOW) and C.nfx or C.acc
            putBg(ui.glow[i], "glow" .. i, mix(C.bg, target, a))
        end
    elseif g.glowShown then
        for i = 1, #GLOW do
            lvgl.obj_set_hidden(ui.glow[i], true)
        end
        g.glowShown = false
        for i = 1, #GLOW do
            cache["glow" .. i] = nil
        end
    end
end

-- 车速: 三位固定格, 前导 0 暗显; 扫描线为独立 1px 遮罩(只切数字区域)
local function renderSpeed()
    local ghost, act, ghostCol, actCol
    if g.stale then
        ghost, act = "00", "-"
        ghostCol = mix(C.ghost, C.nfx, 0.12 * g.boostQ)
        actCol = C.dim
    else
        local v = clamp(math.floor(g.spd + 0.5), 0, 999)
        local s = string.format("%03d", v)
        local first = 1
        while first < 3 and s:sub(first, first) == "0" do
            first = first + 1
        end
        ghost, act = s:sub(1, first - 1), s:sub(first)
        if g.locked then
            ghostCol = mix(C.ghost, C.dim, 0.22)
            actCol = C.dim
        else
            ghostCol = mix(C.ghost, C.nfx, 0.16 * g.boost)
            actCol = C.ink
        end
    end

    if putText(ui.spdGhost, "spdG", ghost) then
        alignTL(ui.spdGhost, SPD_START_X, SPD_Y)
    end
    local hideGhost = (ghost == "")
    if g.ghostHidden ~= hideGhost then
        lvgl.obj_set_hidden(ui.spdGhost, hideGhost)
        g.ghostHidden = hideGhost
    end
    putColor(ui.spdGhost, "spdGCol", ghostCol)

    if putText(ui.spdAct, "spdA", act) then
        alignTL(ui.spdAct, SPD_START_X + #ghost * SPD_CELL, SPD_Y)
    end
    putColor(ui.spdAct, "spdACol", actCol)

    local ucol = C.dim
    if g.boost > 0.2 then
        ucol = mix(C.dim, C_AMBER, 0.60 * g.p4 * g.boostQ)
    end
    putColor(ui.unit, "unitCol", ucol)
end

-- 左列: 电量大数字 + % + 10 段电量条 + 续航
local function renderBattery()
    local valid = g.batValid and not g.stale
    local bt, bTxt, bCol, segCol, segN = 0, "--", C.dim, C.dim, 0
    if valid then
        bt = math.floor(clamp(g.bat, 0, 100) + 0.5)
        bTxt = tostring(bt)
        if bt < ALARM_BAT then
            bCol, segCol = C.red, C.red
        else
            bCol, segCol = C.ink, C_AMBER
        end
        segN = math.floor(clamp(g.bat, 0, 100) / 10 + 1e-6)
        if segN > BAT_SEG_N then
            segN = BAT_SEG_N
        end
    end
    if putText(ui.batBig, "bat", bTxt) then
        lvgl.obj_align(ui.batPct, ui.batBig, lvgl.ALIGN_OUT_RIGHT_BOTTOM, 2, 0)
    end
    putColor(ui.batBig, "batCol", bCol)
    local off = mix(C.bg, C_AMBER, 0.16)
    for i = 1, BAT_SEG_N do
        putBg(ui.segs[i], "batSeg" .. i, (i <= segN) and segCol or off)
    end

    local rTxt, rCol
    if g.stale or g.range == nil then
        rTxt, rCol = "--", C.dim
    else
        rTxt = string.format("%d km", math.floor(clamp(g.range, 0, 999) + 0.5))
        rCol = C.ink
    end
    putText(ui.rangeVal, "range", rTxt)
    putColor(ui.rangeVal, "rangeCol", rCol)
end

-- 顶部提示行: 离线/占位提示 或 BOOST ACTIVE
local function renderHint()
    local show, txt, col = true, "", C_AMBER
    if g.stale then
        txt = fitText(g.staleMsg or "离线", 190, 12, 6)
        col = g.staleCol or C_AMBER
    elseif g.boost > 0.18 then
        txt = "BOOST ACTIVE"
        col = mix(C.nfx, C_AMBER, 0.35 * g.p4 * g.boostQ)
    else
        show = false
    end
    if show then
        if putText(ui.hint, "hint", txt) then
            alignTC(ui.hint, 160, HINT_Y)
        end
        putColor(ui.hint, "hintCol", col)
        if not g.hintShown then
            lvgl.obj_set_hidden(ui.hint, false)
            g.hintShown = true
        end
    elseif g.hintShown then
        lvgl.obj_set_hidden(ui.hint, true)
        g.hintShown = false
    end
end

-- 右列: 档位字符 + 模式名 + 方框 / 准星配色
local function renderGear()
    local col = g.gearCol
    if g.gearFlash > 0 then
        local fk = math.floor(clamp(g.gearFlash / GEAR_FLASH, 0, 1) * 10 + 0.5) / 10
        col = mix(col, C.ink, 0.55 * fk)
    end
    if putText(ui.gear, "gear", g.gearTxt) then
        lvgl.obj_align(ui.gear, ui.gbFill, lvgl.ALIGN_CENTER, 0, 0)
    end
    putColor(ui.gear, "gearCol", col)
    putBg(ui.gbEdge, "gbEdge", col)

    if putText(ui.gearMode, "gearMode", g.gearMode) then
        alignTC(ui.gearMode, GEAR_LABEL_CX, GEAR_LABEL_Y)
    end
    local mcol = C.dim
    if not g.stale and g.gearTxt == "P" then
        mcol = C_AMBER
    end
    putColor(ui.gearMode, "gearModeCol", mcol)

    for i = 1, 4 do
        putBg(ui.ret[i], "ret" .. i, col)
    end
end

-- 底部: 24 段斜切功率条 + 峰值 + 当前 kW + ODO 风格单次里程
local function renderPower()
    -- 峰值
    local peakTxt
    if g.stale then
        peakTxt = "峰值 -- kW"
    else
        peakTxt = string.format("峰值 %.1f kW", g.peak / 1000)
    end
    putText(ui.peak, "peak", peakTxt)

    -- 当前功率数字
    local pTxt, pCol = "--", C.dim
    if not g.stale then
        local kw = g.pw / 1000
        if math.abs(kw) < 0.05 then
            kw = 0 -- 避免缓动趋近 0 时出现 "-0.0"
        end
        pTxt = string.format("%.1f", kw)
        if g.pw < REGEN_ON then
            pCol = C.regen
        elseif g.boost > 0.25 then
            pCol = mix(C.nfx, C_AMBER, 0.35 * g.p4 * g.boostQ)
        else
            pCol = C.ink
        end
    end
    if putText(ui.pwrNum, "pwr", pTxt) then
        alignTR(ui.pwrNum, PWR_RIGHT, PWR_Y)
    end
    putColor(ui.pwrNum, "pwrCol", pCol)

    -- 功率条: 驱动 0..5000W / 回收 0..1500W(绿)
    local regen = (not g.stale) and g.pw < REGEN_ON
    local fill = 0
    if not g.stale then
        if g.pw < REGEN_ON then
            fill = clamp(-g.pw / REGEN_MAX, 0, 1)
        else
            fill = clamp(g.pw / PWR_MAX, 0, 1)
        end
    end
    local segN = math.floor(fill * PB_N + 1e-6)
    if segN > PB_N then
        segN = PB_N
    end
    local bq = math.floor(g.boostQ * 20 + 0.5)
    local barKey = string.format("%d:%d:%d:%d", segN, regen and 1 or 0, bq, g.stale and 1 or 0)
    if barKey ~= g.barKey then
        g.barKey = barKey
        local offCol = mix(C.bg, C.nfx, 0.10 + 0.05 * g.boostQ)
        for i = 1, PB_N do
            local col = offCol
            if i <= segN then
                local k = (i - 1) / (PB_N - 1)
                if regen then
                    col = mix(C.regen, C.green, 0.20 * k)
                else
                    col = mix(C.acc, C.hot, 0.75 * k)
                    if g.boostQ > 0.01 then
                        col = mix(col, mix(C.nfx, C.hot, 0.85 * k), g.boostQ)
                    end
                end
            end
            local seg = ui.pbar[i]
            putBg(seg[1], "pb" .. i .. "b", col)
            putBg(seg[2], "pb" .. i .. "m", col)
            putBg(seg[3], "pb" .. i .. "t", col)
        end
    end

    -- 单次里程(ODO 风格)
    local val, zstr, vCol = "--", "", C.dim
    if not g.stale and g.trip ~= nil then
        val = fmtDist(g.trip)
        vCol = C.ink
        if #val < 8 then
            zstr = string.rep("0", 8 - #val)
        end
    end
    if putText(ui.odoVal, "odoV", val) then
        alignTR(ui.odoVal, ODO_VAL_RIGHT, ODO_Y)
    end
    putColor(ui.odoVal, "odoVCol", vCol)
    if putText(ui.odoZero, "odoZ", zstr) then
        local vw = math.floor(#val * 6.2 + 0.5)
        alignTR(ui.odoZero, ODO_VAL_RIGHT - vw, ODO_Y)
    end
    putColor(ui.odoZero, "odoZCol", C.dim)
end

-- 顶栏: 电压 / 梯形签 / 状态点闪烁由 tickDot 处理
local function renderTop()
    local vTxt = "--"
    if not g.stale and g.volt ~= nil then
        vTxt = string.format("%.1fV", g.volt)
    end
    if putText(ui.topVolt, "topVolt", vTxt) then
        alignTR(ui.topVolt, TOP_RIGHT_X, 2)
    end

    local bTxt, bCol
    if g.stale then
        bTxt, bCol = "OFFLINE", C.hot
    elseif g.locked then
        bTxt, bCol = "PARK", C_AMBER
    else
        bTxt, bCol = "READY", C.acc
        if g.boost > 0.5 then
            bCol = mix(C.acc, C.nfx, 0.35 * g.boostQ)
        end
    end
    if putText(ui.badgeTxt, "badge", bTxt) then
        alignTC(ui.badgeTxt, 160, 1)
    end
    for i = 1, BADGE_N do
        putBg(ui.badge[i], "bd" .. i, bCol)
    end
end

local function renderAll()
    syncDerived()
    renderAtmosphere()
    renderSpeed()
    renderBattery()
    renderHint()
    renderPower()
    renderGear()
    renderTop()
end

------------------------------------------------------------
-- 状态灯 / 准星
------------------------------------------------------------
local function tickDot()
    if ui.dot == nil then
        return
    end
    local opa = 255
    if g.staArg == nil and g.staTxt ~= "在线" then
        opa = (math.floor(g.at * 4) % 2 == 0) and 255 or 85
    end
    if opa ~= g.dotOpa then
        lvgl.obj_set_style_local_opa_scale(ui.dot, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
        g.dotOpa = opa
    end
end

local function tickReticle(dt)
    local rotSpeed = 40 + math.min(g.spd, 120) * 3.2
    g.ret = (g.ret + dt * rotSpeed) % 360
    local q = math.floor(g.ret / 2 + 0.5) % 180
    if q == g.retQ then
        return
    end
    g.retQ = q
    local rot = q * 2
    for i = 1, 4 do
        local x, y = retPos(rot + (i - 1) * 90)
        lvgl.obj_set_pos(ui.ret[i], x, y)
    end
end

------------------------------------------------------------
-- 顶栏状态: 文字 + 状态点颜色(由 main.setStatus 驱动)
------------------------------------------------------------
local function setSta(txt, color)
    if ui.sta == nil then
        return
    end
    g.staTxt = tostring(txt or "")
    g.staArg = color
    local shown = fitText(g.staTxt, 110, 12, 6)
    if putText(ui.sta, "sta", shown) then
        alignTL(ui.sta, STA_X, STA_Y)
    end
    local tc, dc
    if color ~= nil then
        tc, dc = color, color
    elseif g.staTxt == "在线" then
        tc, dc = C.green, C.green
    else
        tc, dc = C.dim, C_AMBER
    end
    putColor(ui.sta, "staCol", tc)
    putBg(ui.dot, "dot", dc)
end

------------------------------------------------------------
-- 首次配置引导页(手机连 AP → 浏览器配置)
------------------------------------------------------------
local function mkQR(parent, x, y, size, text)
    if not lvgl.qrcode_create then
        return nil
    end
    local ok, q = pcall(lvgl.qrcode_create, parent, size, C.ink, C.bg)
    if not ok or not q then
        log.warn("nbdash", "二维码组件不可用")
        return nil
    end
    if not pcall(lvgl.qrcode_update, q, text) then
        log.warn("nbdash", "二维码内容生成失败:", text)
        return nil
    end
    lvgl.obj_set_pos(q, x, y)
    return q
end

local function buildConfig()
    local ssid = rawget(_G, "AP_SSID") or "DASH"
    local pass = rawget(_G, "AP_PASS") or "--------"
    local QS = 96

    local c = lvgl.cont_create(ui.scr, nil)
    lvgl.obj_set_size(c, W, H)
    lvgl.obj_set_pos(c, 0, 0)
    lvgl.obj_set_style_local_pad_all(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_color(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))
    lvgl.obj_set_style_local_bg_opa(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
    lvgl.obj_set_style_local_border_width(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.cfg = c

    -- 标题行: NTM 橙签 + 细饰线
    mkLabel(c, "首次配置", F.z16, C.ink, lvgl.ALIGN_IN_TOP_MID, 0, 4)
    mkLabel(c, "NTM", F.z12, C.acc, lvgl.ALIGN_IN_TOP_RIGHT, -10, 6)
    mkBox(c, 22, 24, 276, 1, 0, C.line)
    mkBox(c, 22, 24, 44, 1, 0, C.acc)

    -- 两张二维码卡片(外框 + 内底)
    for i = 1, 2 do
        local qx = (i == 1) and 40 or 184
        mkBox(c, qx - 1, 30, QS + 2, QS + 2, 0, C.line)
        mkBox(c, qx, 31, QS, QS, 0, C.bg)
        mkBox(c, qx - 1, 30, 12, 1, 0, C.acc)
        mkBox(c, qx - 1, 30, 1, 12, 0, C.acc)
    end

    ui.cfgQR1 = mkQR(c, 40, 31, QS, "WIFI:T:WPA;S:" .. ssid .. ";P:" .. pass .. ";;")
    ui.cfgQR2 = mkQR(c, 184, 31, QS, "http://192.168.4.1/")
    mkLabel(c, "① 加入 Wi-Fi", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, -72, 132)
    mkLabel(c, "② 打开配置页", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 72, 132)

    ui.cfgSsid = mkLabel(c, fitText(ssid, 276, 12, 6), F.z12, C.ink, lvgl.ALIGN_IN_TOP_MID, 0, 149)
    ui.cfgPass = mkLabel(c, "密码 " .. pass, F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 163)
    mkLabel(c, "http://192.168.4.1/", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 178)

    local stTxt = g.cfgStaTxt or "等待手机配置"
    local stCol = g.cfgStaCol or C.acc
    ui.cfgSta = mkLabel(c, fitText(stTxt, 296, 16, 8), F.z16, stCol, lvgl.ALIGN_IN_TOP_MID, 0, 194)
    cache.cfgSta, cache.cfgStaCol = stTxt, stCol
    mkLabel(c, "配置完成后自动进入仪表盘", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 219)

    lvgl.obj_set_hidden(c, not g.cfgOn)
end

-- 配置页状态行(由 main.setStatus 驱动; 页面未创建时先缓存)
local function setCfgSta(txt, color)
    g.cfgStaTxt = tostring(txt or "")
    g.cfgStaCol = color
    if ui.cfgSta == nil then
        return
    end
    if cache.cfgSta ~= g.cfgStaTxt then
        cache.cfgSta = g.cfgStaTxt
        lvgl.label_set_text(ui.cfgSta, fitText(g.cfgStaTxt, 296, 16, 8))
        alignTC(ui.cfgSta, 160, 194)
    end
    putColor(ui.cfgSta, "cfgStaCol", color or C.acc)
end

-- 读取 wlanfuc 写入的 AP_SSID / AP_PASS, 刷新引导页(AP 就绪后调用)
local function refreshCfg()
    if ui.cfg == nil then
        return
    end
    local ssid = rawget(_G, "AP_SSID") or "DASH"
    local pass = rawget(_G, "AP_PASS") or "--------"
    if ui.cfgSsid then
        lvgl.label_set_text(ui.cfgSsid, fitText(ssid, 276, 12, 6))
        alignTC(ui.cfgSsid, 160, 149)
    end
    if ui.cfgPass then
        lvgl.label_set_text(ui.cfgPass, "密码 " .. pass)
        alignTC(ui.cfgPass, 160, 163)
    end
    if ui.cfgQR1 and lvgl.qrcode_update then
        pcall(lvgl.qrcode_update, ui.cfgQR1, "WIFI:T:WPA;S:" .. ssid .. ";P:" .. pass .. ";;")
    end
end

-- 显示/隐藏首次配置引导页(与仪表盘互斥)
local function configShow(on)
    g.cfgOn = on and true or false
    if not g.cfgOn then
        if ui.cfg then
            lvgl.obj_set_hidden(ui.cfg, true)
        end
        return
    end
    if ui.cfg == nil then
        buildConfig()
    end
    refreshCfg()
    lvgl.obj_set_hidden(ui.cfg, false)
    -- 互斥: 隐藏仪表盘
    if ui.dash then
        g.on = false
        lvgl.obj_set_hidden(ui.dash, true)
    end
end

local function cfgVisible()
    return g.cfgOn and true or false
end

------------------------------------------------------------
-- 仪表盘: 写入目标值与静态读数(真正绘制在 uiTick 中逐帧缓动)
--   info 字段(nil 表示缺失):
--     speed km/h, power W(正=驱动/负=回收), battery %, voltage V,
--     gear(0=A 1=E 2=D 3=S 4+=X, 缺省=-, 锁车=P), locked,
--     range km, trip km, trip_time s
--   可选 info.peak_power / info.peak: 由外部提供的峰值 W; 缺省由本 UI 统计
------------------------------------------------------------
local function updateDash(info)
    if ui.dash == nil or type(info) ~= "table" then
        return
    end
    g.stale = false
    g.spdT = clamp(tonumber(info.speed) or 0, 0, 999)
    g.pwT = tonumber(info.power) or 0
    local bat = tonumber(info.battery)
    if bat ~= nil then
        g.batT = clamp(bat, 0, 100)
        g.batValid = true
    else
        g.batValid = false
    end
    g.locked = info.locked and true or false
    g.range = tonumber(info.range)
    g.trip = tonumber(info.trip)
    g.volt = tonumber(info.voltage)

    local pk = tonumber(info.peak_power) or tonumber(info.peak)
    if pk and pk > g.peak then
        g.peak = pk
    end
    if g.pwT > g.peak then
        g.peak = g.pwT
    end

    applyGear(info.gear, g.locked, false)
    renderAll()
end

------------------------------------------------------------
-- 断链/超时: 清空读数并显示提示(保留界面骨架)
------------------------------------------------------------
local function dashClear(msg, color)
    if ui.dash == nil then
        return
    end
    g.stale = true
    g.staleMsg = msg or "离线"
    g.staleCol = color or C_AMBER
    g.spdT, g.spd = 0, 0
    g.pwT, g.pw = 0, 0
    g.batT, g.bat, g.batValid = 0, 0, false
    g.locked = false
    g.boostOn, g.boost = false, 0
    g.peak = 0
    g.range, g.trip, g.volt = nil, nil, nil

    applyGear(nil, false, true)
    g.gearFlash = 0
    renderAll()
end

------------------------------------------------------------
-- 每帧: 数值缓动 + Boost 回差 + 准星旋转 + 仅重绘变化项
------------------------------------------------------------
local function uiTick(dt)
    if ui.dash == nil or not g.on then
        return
    end
    dt = tonumber(dt) or 0
    if dt < 0 then
        dt = 0
    elseif dt > 0.3 then
        dt = 0.3
    end
    g.at = g.at + dt
    tickDot()

    if not g.stale then
        -- 指数缓动(帧率无关): 车速快 / 功率中 / 电量慢
        local k1 = 1 - math.exp(-dt * 11)
        local k2 = 1 - math.exp(-dt * 7)
        g.spd = g.spd + (g.spdT - g.spd) * k1
        g.pw = g.pw + (g.pwT - g.pw) * k2
        if g.batValid then
            g.bat = g.bat + (g.batT - g.bat) * (1 - math.exp(-dt * 3))
        end

        -- Boost: 功率回差判定(进入 ≥2000W / 退出 ≤1700W), 锁车强制退出
        if g.locked then
            g.boostOn = false
        elseif g.boostOn then
            if g.pw < BOOST_OFF_W then
                g.boostOn = false
            end
        elseif g.pw >= BOOST_ON_W then
            g.boostOn = true
        end
        local tb = g.boostOn and 1 or 0
        g.boost = g.boost + (tb - g.boost) * (1 - math.exp(-dt * (g.boostOn and 14 or 7)))
        if math.abs(tb - g.boost) < 0.004 then
            g.boost = tb
        end
    else
        g.boostOn, g.boost = false, 0
    end

    if g.gearFlash > 0 then
        g.gearFlash = g.gearFlash - dt
        if g.gearFlash < 0 then
            g.gearFlash = 0
        end
    end

    tickReticle(dt)
    renderAll()
end

------------------------------------------------------------
-- 仪表盘显隐
------------------------------------------------------------
local function dashShow(on)
    if ui.dash == nil then
        return
    end
    g.on = on and true or false
    lvgl.obj_set_hidden(ui.dash, not g.on)
    if g.on then
        if ui.cfg then
            lvgl.obj_set_hidden(ui.cfg, true)
            g.cfgOn = false
        end
        uiTick(0)
    end
end

local function dashVisible()
    return g.on and true or false
end

------------------------------------------------------------
-- 创建界面(require "ui" 时执行; 依赖 drv.lua 已完成 lvgl 初始化)
------------------------------------------------------------
local function buildUI()
    ui.scr = root
    lvgl.obj_set_style_local_bg_color(ui.scr, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    -- 仪表盘容器(默认隐藏, 由 dashShow 显示)
    local dash = lvgl.cont_create(ui.scr, nil)
    lvgl.obj_set_size(dash, W, H)
    lvgl.obj_set_pos(dash, 0, 0)
    lvgl.obj_set_style_local_pad_all(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.dash = dash
    lvgl.obj_set_hidden(dash, true)

    local offCol = mix(C.bg, C_AMBER, 0.16)

    -- ① 背景: 上下 8 段能量带 ↔ 纵向栅格 ↔ 顶/底饰线
    ui.bandT, ui.bandB = {}, {}
    for i = 1, BAND_N do
        ui.bandT[i] = mkBox(dash, 0, BAND_TY + (i - 1) * BAND_H, W, BAND_H, 0, C.bg)
        ui.bandB[i] = mkBox(dash, 0, BAND_BY + (i - 1) * BAND_H, W, BAND_H, 0, C.bg)
    end
    ui.grid = {}
    for i = 1, GRID_N do
        ui.grid[i] = mkBox(dash, GRID_X[i], BAND_TY, 1, H - BAND_TY, 0, mix(C.bg, C.line, GRID_A[i]))
    end
    ui.hotLine = mkBox(dash, 0, HOTLINE_Y, W, H - HOTLINE_Y, 0, C.bg)
    ui.topLine = mkBox(dash, 0, TOP_LINE_Y, W, 1, 0, C.line)

    -- ② 车速下方辉光胶囊(6 层同心圆角块, 普通隐藏)
    ui.glow = {}
    for i = 1, #GLOW do
        local gd = GLOW[i]
        local o = mkBox(dash, GLOW_CX - gd.w / 2, GLOW_CY - gd.h / 2, gd.w, gd.h,
            math.floor(gd.h / 2), C.bg)
        lvgl.obj_set_hidden(o, true)
        ui.glow[i] = o
    end

    -- ③ 左列: BATTERY 大数字 + % + 10 段电量条 + RANGE
    mkLabel(dash, "BATTERY", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, BAT_SEG_X, BAT_LABEL_Y)
    ui.batBig = mkLabel(dash, "--", F.z22, C.dim, lvgl.ALIGN_IN_TOP_LEFT, BAT_SEG_X, BAT_NUM_Y)
    ui.batPct = mkLabel(dash, "%", F.z12, C.dim, nil)
    lvgl.obj_align(ui.batPct, ui.batBig, lvgl.ALIGN_OUT_RIGHT_BOTTOM, 2, 0)
    ui.segs = {}
    for i = 1, BAT_SEG_N do
        ui.segs[i] = mkBox(dash, BAT_SEG_X + (i - 1) * (BAT_SEG_W + BAT_SEG_GAP), BAT_SEG_Y,
            BAT_SEG_W, BAT_SEG_H, 1, offCol)
    end
    mkLabel(dash, "RANGE", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, BAT_SEG_X, RANGE_LABEL_Y)
    ui.rangeVal = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, BAT_SEG_X, RANGE_VAL_Y)

    -- ④ 中轴: 3 位速度(暗前导 0 + 实色数字) + 扫描线遮罩 + KM/H
    ui.spdGhost = mkLabel(dash, "", F.spd, C.ghost, lvgl.ALIGN_IN_TOP_LEFT, SPD_START_X, SPD_Y)
    ui.spdAct = mkLabel(dash, "-", F.spd, C.dim, lvgl.ALIGN_IN_TOP_LEFT, SPD_START_X + SPD_CELL * 2, SPD_Y)
    for yy = SPD_Y + 18, SPD_Y + 84, 3 do
        mkBox(dash, SPD_START_X, yy, SPD_W, 1, 0, C.bg)
    end
    ui.unit = mkLabel(dash, "KM/H", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, UNIT_X, UNIT_Y)

    -- 顶部提示行(BOOST ACTIVE / 离线提示), 默认隐藏
    ui.hint = mkLabel(dash, "", F.z12, C_AMBER, lvgl.ALIGN_IN_TOP_MID, 0, HINT_Y)
    lvgl.obj_set_hidden(ui.hint, true)

    -- ⑤ 右列: 档位方框(1px 边 = 外块 + 内底) + 4 点旋转准星 + 模式名
    ui.gbEdge = mkBox(dash, GEAR_X, GEAR_Y, GEAR_W, GEAR_H, 0, C.dim)
    ui.gbFill = mkBox(dash, GEAR_X + 1, GEAR_Y + 1, GEAR_W - 2, GEAR_H - 2, 0, C.bg)
    ui.ret = {}
    for i = 1, 4 do
        local x, y = retPos((i - 1) * 90)
        ui.ret[i] = mkBox(dash, x, y, RET_DOT, RET_DOT, 1, C.dim)
    end
    ui.gear = mkLabel(dash, "-", F.z22, C.dim, nil)
    lvgl.obj_align(ui.gear, ui.gbFill, lvgl.ALIGN_CENTER, 0, 0)
    ui.gearMode = mkLabel(dash, "--", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID,
        GEAR_LABEL_CX - W / 2, GEAR_LABEL_Y)

    -- ⑥ 底部: 24 段斜切功率条(每段 3 片错位形成平行四边形)
    ui.pbar = {}
    for i = 1, PB_N do
        local bx = PB_X0 + (i - 1) * PB_ADV
        local sb = mkBox(dash, bx, PB_Y + 8, PB_W, PB_SLICE_H, 0, offCol)
        local sm = mkBox(dash, bx + 1, PB_Y + 4, PB_W, PB_SLICE_H, 0, offCol)
        local st = mkBox(dash, bx + PB_SLANT, PB_Y, PB_W, PB_SLICE_H, 0, offCol)
        ui.pbar[i] = { sb, sm, st }
    end
    ui.peak = mkLabel(dash, "峰值 -- kW", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, PEAK_X, PEAK_Y)
    ui.pwrNum = mkLabel(dash, "--", F.z22, C.dim, nil)
    alignTR(ui.pwrNum, PWR_RIGHT, PWR_Y)
    mkLabel(dash, "kW", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, KW_X, KW_Y)

    -- ⑦ 右下: ODO 风格单次里程(前导 0 暗显 + 实色读数 + km)
    ui.odoZero = mkLabel(dash, "", F.z12, C.dim, nil)
    alignTR(ui.odoZero, 272, ODO_Y)
    ui.odoVal = mkLabel(dash, "--", F.z12, C.dim, nil)
    alignTR(ui.odoVal, ODO_VAL_RIGHT, ODO_Y)
    ui.odoKm = mkLabel(dash, "km", F.z12, C.dim, nil)
    alignTR(ui.odoKm, ODO_KM_RIGHT, ODO_Y)

    -- ⑧ 顶栏: 状态点 + 状态文字 / 9 行梯形签 + 签文字 / 电压
    ui.dot = mkBox(dash, 8, 7, 6, 6, 3, C_AMBER)
    ui.sta = mkLabel(dash, "", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, STA_X, STA_Y)
    ui.badge = {}
    for i = 1, BADGE_N do
        local w = BADGE_TOPH + (i - 1) * 2
        ui.badge[i] = mkBox(dash, 160 - w / 2, (i - 1) * 2, w, BADGE_ROWH, 0, C.acc)
    end
    ui.badgeTxt = mkLabel(dash, "READY", F.z12, C.bg, lvgl.ALIGN_IN_TOP_MID, 0, 1)
    ui.topVolt = mkLabel(dash, "--", F.z12, C.dim, nil)
    alignTR(ui.topVolt, TOP_RIGHT_X, 2)

    -- 初始占位(-- / 等待数据); 等 main 喂第一份遥测或调用 dashClear
    dashClear("等待数据", C_AMBER)
    setSta("", nil)
    return ui
end

------------------------------------------------------------
-- 自定义图片占位接口(与 minitemplate 一致, 兼容 wlanfuc 保留路由)
------------------------------------------------------------
local function uiImageInfo()
    local size = 0
    if io and io.fileSize then
        local ok, n = pcall(io.fileSize, "/luadb/car.png")
        if ok then
            size = tonumber(n) or 0
        end
    end
    return {
        car = { custom = false, path = "/luadb/car.png", size = size, ver = "builtin:0" },
        bg = { custom = false, path = "", size = 0, ver = "builtin:0" }
    }
end

local function uiImagePath(kind)
    if kind == "car" then
        return "/luadb/car.png"
    end
    return nil
end

local function uiImageSave()
    return false, "NTM 主题未启用自定义图片"
end

local function uiImageReset()
    return false, "NTM 主题未启用自定义图片"
end

-- main.errColor() 会读取 uiThemeGet().red; 返回当前配色(hex 字符串)
local function uiThemeGet()
    return {
        bg = hex6(C.bg), panel = hex6(C.bg2), track = hex6(C.line),
        text = hex6(C.ink), dim = hex6(C.dim), accent = hex6(C.acc),
        amber = hex6(C.acc2), green = hex6(C.green), orange = hex6(C.acc),
        red = hex6(C.red), stale = hex6(mix(C.bg, C.dim, 0.5)),
        spark = hex6(C.ink), sparkBoost = hex6(C.nfx)
    }
end

------------------------------------------------------------
-- require "ui" 时立即创建界面
------------------------------------------------------------

    buildUI()

    local inst
    inst = {
        id = M.id,
        name = M.name,
        root = root,
        alive = true,
        setSta = setSta,
        setCfgSta = setCfgSta,
        refreshCfg = refreshCfg,
        configShow = configShow,
        cfgVisible = cfgVisible,
        dashShow = dashShow,
        dashVisible = dashVisible,
        updateDash = updateDash,
        dashClear = dashClear,
        uiTick = uiTick,
        uiImageInfo = uiImageInfo,
        uiImagePath = uiImagePath,
        uiImageSave = uiImageSave,
        uiImageReset = uiImageReset,
        uiThemeGet = uiThemeGet,
        destroy = function()
            if not alive then
                return
            end
            alive = false
            inst.alive = false
            if lvgl and lvgl.anim_del then
                for _, a in ipairs(animList) do
                    if type(a) == "table" and a.var then
                        pcall(lvgl.anim_del, a.var)
                    end
                end
            end
            if lvgl and lvgl.obj_del then
                pcall(lvgl.obj_del, root)
            end
            if lvgl and lvgl.anim_free then
                for _, a in ipairs(animList) do
                    local t = type(a) == "table" and a.tpl or a
                    if t then
                        pcall(lvgl.anim_free, t)
                    end
                end
            end
            animList = {}
        end,
    }
    return inst
end

return M
