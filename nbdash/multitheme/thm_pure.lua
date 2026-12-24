------------------------------------------------------------
-- nbdash 主题模块 · 纯净仪表 PURE（320x240, LVGL 7.4）
--   由 multitheme/ui.lua 通过写死的 require "thm_pure" 加载。
--   只显示：车速 / 功率 / 连接状态；固定配色，不支持自定义配色与图片。
--   每个实例独立持有控件树/画布/粒子与状态，destroy() 整体清理。
--   实例接口与其它主题一致（见 readme.md「主题模块接口」）。
------------------------------------------------------------
local M = {
    id = "pure",
    name = "纯净",
    desc = "纯净仪表：280° 速度弧 / 双向功率弧 / 粒子辉光",
    order = 4,
    caps = { colors = false, images = false },
}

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

------------------------------------------------------------
-- 固定配色（纯净仪表，固定配方）
------------------------------------------------------------
local C = {
    bg       = 0x04070b,   -- 墨黑底
    track    = 0x17232e,   -- 轨道
    trackDim = 0x101922,   -- 离线轨道
    redtrack = 0x3b1a22,   -- 红线区底槽
    text     = 0xf4f9fc,   -- 冷白数字
    sub      = 0xb9c7d2,   -- 自检/次级文字
    dim      = 0x7b8c9b,   -- 单位/零值
    ghost    = 0x2c3946,   -- 前导零幽灵位 (bg→text 0.17)
    accent   = 0x5ee7e0,   -- 冰青 · 主色
    amber    = 0xf7b64a,   -- 琥珀 · 中高速 / 离线
    green    = 0x3fdc9a,   -- 回收绿 / 在线
    orange   = 0xff9b45,   -- 驱动橙
    red      = 0xff5060,   -- 赤红 · 红线
    boost    = 0xff4bd8,   -- Boost 紫红（粒子/辉光）
    spark    = 0xd6fbf6,   -- 普通速度线粒子
    staOnTxt = 0xa9bcc9,   -- 在线状态文案
    line     = 0x1b2a36,   -- 配置页分隔线
}

local F = {
    z12 = lvgl.font_get("opposans_m_12"),
    z16 = lvgl.font_get("opposans_m_16"),
    z22 = lvgl.font_get("opposans_m_22"),
}
-- 车速字体: JBM96（96px 等宽, 每字符前进 58px）；未打包时退回 22px 防止崩溃
F.spd = lvgl.font_load("/luadb/JBM96.bin") or F.z22

------------------------------------------------------------
-- 布局常量（320×240；与 previews/pure_design.html 同一套坐标）
------------------------------------------------------------
local W, H = 320, 240
local CX, CY, R, RING_W = 160, 122, 84, 6
local ARC_SZ = 2 * (R + RING_W / 2)                 -- 174
local ARC_X, ARC_Y = CX - ARC_SZ / 2, CY - ARC_SZ / 2 -- 73, 35
local A0, A_END = 130, 50                           -- 主弧 130°→50°(顺时针, 280°)
local SWEEP = 280
local SPD_MAX, SPEED_TIER, REDLINE = 80, 45, 62
local PWR_D, PWR_R = 3000, 1000                     -- 驱动表底 3.0kW / 回收表底 1.0kW
local PWR_A0, PWR_A1, PWR_MID = 58, 122, 90         -- 底部功率弧(64°), 90° 为零点
local PWR_HALF = 32
local BOOT_MS = 680
local BLINK_HZ = 3.5
local ACCEL_BOOST, POWER_BOOST = 2.5, 2000          -- 急加速(km/h/s) / 大功率(W) → Boost

-- FX 画布：中心 224×224 圆域（覆盖 r≤112，含刻度 r=96.5）
local FX_W, FX_H = 224, 224
local FX_X, FX_Y = CX - 112, CY - 112               -- 48, 10
local FX_CX, FX_CY = 112, 112
local TICK_R = 96.5
local FILL_ROWS = 14
local CF_TRUE_COLOR = 4

-- 辉光弧（宽线宽低透明度 LVGL arc，垫在主弧之下）
--   size = 2*(R + w/2)，使 hv 中心半径恒为 R
local GLOWS = {
    { w = 22, size = 190, x = 65, y = 27, opa = 16 },
    { w = 14, size = 182, x = 69, y = 31, opa = 34 },
    { w = 8,  size = 176, x = 72, y = 34, opa = 64 },
}

-- 文本位置（LVGL label 以标签左上/中上对齐）
local SPD_CELL = 58
local SPD_X = CX - SPD_CELL                          -- 102: 两位字格起点
local SPD_Y = 55
local UNIT_Y = 139                                   -- "km/h" 顶边（视觉中线≈147）
local STA_Y = 4                                      -- 顶部状态行（视觉中线≈11.5）
local DOT_Y = 9
local PWR_Y = 158                                    -- 功率数字 z22 顶边（基线≈177）
local PWR_U_Y = 171                                  -- 功率单位/前缀 z12 顶边
local PWR_NUM_R = 169                                -- 驱动/零值数字右边缘
local PWR_NUM_R_REGEN = 178                          -- 回收数字右边缘（左侧留「回收」）
local PWR_UNIT_X = 173
local PWR_UNIT_X_REGEN = 182
local PWR_PRE_X = 121

local function noop() end

------------------------------------------------------------
-- 文本估算（UTF-8）：ASCII 半宽，其它（中文/全角/间隔号）全宽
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

local function textWidth(s, cjkW, asciiW)
    local pos, w = 1, 0
    while pos <= #s do
        local step, wide = utf8Step(s, pos)
        w = w + ((wide == 1) and asciiW or cjkW)
        pos = pos + step
    end
    return w
end

local function fitText(s, maxW, cjkW, asciiW)
    s = tostring(s or "")
    local total, pos = 0, 1
    while pos <= #s do
        local step, wide = utf8Step(s, pos)
        total = total + ((wide == 1) and asciiW or cjkW)
        pos = pos + step
    end
    if total <= maxW then
        return s
    end
    local limit = maxW - cjkW
    local out, w, p = {}, 0, 1
    while p <= #s do
        local step, wide = utf8Step(s, p)
        local cw = (wide == 1) and asciiW or cjkW
        if w + cw > limit then
            break
        end
        out[#out + 1] = s:sub(p, p + step - 1)
        w = w + cw
        p = p + step
    end
    return table.concat(out) .. "…"
end

local function speedColor(v)
    if v >= REDLINE then
        return C.red
    elseif v >= SPEED_TIER then
        return C.amber
    end
    return C.accent
end

local function bootCurve(b)
    b = clamp(b, 0, 1)
    if b < 0.45 then
        local u = b / 0.45
        return 1 - (1 - u) * (1 - u)
    end
    local u = (b - 0.45) / 0.55
    return 1 - u * u
end

------------------------------------------------------------
-- 状态文案：只表达“连接状态”
------------------------------------------------------------
local function mapStatus(raw)
    local s = tostring(raw or "")
    if s == "" then
        return "在线", "on"
    end
    if s:find("在线", 1, true) then
        return "在线", "on"
    end
    if s:find("断开", 1, true) or s:find("离线", 1, true)
        or s:find("重连", 1, true) or s:find("超时", 1, true)
        or s:find("未找到", 1, true) then
        return "离线 · 重连中", "warn"
    end
    if s:find("失败", 1, true) or s:find("停止", 1, true) or s:find("异常", 1, true) then
        return "连接异常", "warn"
    end
    if s:find("扫描", 1, true) then
        return "扫描中", "warn"
    end
    if s:find("配对", 1, true) or s:find("P 键", 1, true) or s:find("P键", 1, true) then
        return "配对中", "warn"
    end
    if s:find("认证", 1, true) or s:find("验证", 1, true) then
        return "认证中", "warn"
    end
    if s:find("等待", 1, true) then
        return "等待配置", "warn"
    end
    if s:find("连接", 1, true) then
        return "连接中", "warn"
    end
    return fitText(s, 180, 12, 6), "warn"
end

function M.new(opts)
    -- 每个实例自建全屏根容器：所有控件挂它下面，切换/预览结束可整体销毁
    local root = lvgl.cont_create(lvgl.scr_act(), nil)
    lvgl.obj_set_size(root, W, H)
    lvgl.obj_set_pos(root, 0, 0)
    lvgl.obj_set_style_local_pad_all(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_border_width(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_color(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))
    lvgl.obj_set_style_local_bg_opa(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)

    local ui = { root = root, elems = {} }
    local alive = true
    local previewMode = type(opts) == "table" and opts.preview and true or false

    -- 本实例运行状态（所有可变状态都在 new() 内，保证可多实例并存）
    local g = {
        on = false, cfgOn = false,
        stale = true, staleDirty = true, haveData = false,
        spdT = 0, spd = 0, pwT = 0, pw = 0,
        prevSpd = 0, accel = 0, boost = false,
        locked = true, lockKnown = false,
        bootMs = 0, blinkT = 0,
        fxT = 0, at = 0, hbAcc = 0, fxAcc = 0,
        fxRedraw = true, fxOn = false, fillOK = false, fillPat = nil,
        lastCanvasWq = nil,
        staRaw = "", staTxt = "在线", staKind = "on", staCol = nil,
        lastDotOpa = -1,
        cfgStaTxt = nil, cfgStaCol = nil,
    }
    local rc = {}        -- 渲染缓存（只有变化时才调 LVGL）
    local parts = {}     -- 速度线粒子（本实例独立）

    --------------------------------------------------------
    -- 基础控件辅助
    --------------------------------------------------------
    local function alignTL(o, x, y)
        lvgl.obj_align(o, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, x, y)
    end
    local function alignTC(o, cx, y)
        lvgl.obj_align(o, ui.dash, lvgl.ALIGN_IN_TOP_MID, cx - W / 2, y)
    end
    local function alignTR(o, rx, y)
        lvgl.obj_align(o, ui.dash, lvgl.ALIGN_IN_TOP_RIGHT, rx - W, y)
    end

    local function setColor(o, c)
        lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
    end

    local function setFont(o, f)
        lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, f)
    end

    local function mkBox(parent, x, y, w, h, r, color)
        local o = lvgl.obj_create(parent, nil)
        lvgl.obj_set_size(o, w, h)
        lvgl.obj_set_pos(o, x, y)
        lvgl.obj_set_style_local_radius(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, r)
        lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(color))
        lvgl.obj_set_style_local_bg_opa(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        lvgl.obj_set_style_local_border_width(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_style_local_pad_all(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        return o
    end

    local function mkLabel(parent, txt, font, color, align, x, y)
        local o = lvgl.label_create(parent, nil)
        lvgl.label_set_text(o, txt)
        setFont(o, font)
        setColor(o, color)
        if align then
            lvgl.obj_align(o, parent, align, x or 0, y or 0)
        end
        return o
    end

    -- 弧: 背景弧透明, 用指示弧(value=100 即整段)着色, 仅保留 line 样式
    local function mkArc(parent, x, y, size, w, bgStart, bgEnd, value, color)
        local a = lvgl.arc_create(parent, nil)
        lvgl.obj_set_size(a, size, size)
        lvgl.obj_set_pos(a, x, y)
        lvgl.arc_set_bg_angles(a, bgStart, bgEnd)
        lvgl.arc_set_range(a, 0, 100)
        lvgl.arc_set_value(a, value)
        lvgl.obj_set_style_local_bg_opa(a, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
        lvgl.obj_set_style_local_border_width(a, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_style_local_line_width(a, lvgl.ARC_PART_BG, lvgl.STATE_DEFAULT, w)
        lvgl.obj_set_style_local_line_width(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, w)
        lvgl.obj_set_style_local_line_color(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(color))
        lvgl.obj_set_style_local_line_rounded(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, true)
        return a
    end

    --------------------------------------------------------
    -- FX 画布：只用 canvas_draw_line（刻度点 / 功率弧 / 粒子 / 心跳 / 引导珠）
    --------------------------------------------------------
    local pts = { { 0, 0 }, { 0, 0 } }
    -- draw_line_dsc_t 内存未清零, 所有字段必须显式赋值
    local dsc = lvgl.draw_line_dsc_t()
    dsc.dash_width = 0
    dsc.dash_gap = 0
    dsc.blend_mode = 0
    dsc.round_start = 0
    dsc.round_end = 0
    dsc.raw_end = 0
    dsc.color = lvgl.color_hex(C.spark)

    local function drawLine(cv, x1, y1, x2, y2, w, opa, col)
        local wi = math.floor(w + 0.5)
        if wi < 1 then
            wi = 1
        end
        local op = math.floor(opa + 0.5)
        if op < 6 then
            return
        end
        if op > 255 then
            op = 255
        end
        pts[1][1] = math.floor(x1 + 0.5)
        pts[1][2] = math.floor(y1 + 0.5)
        pts[2][1] = math.floor(x2 + 0.5)
        pts[2][2] = math.floor(y2 + 0.5)
        dsc.color = lvgl.color_hex(col)
        dsc.width = wi
        dsc.opa = op
        lvgl.canvas_draw_line(cv, pts, 2, dsc)
    end

    -- 让 LVGL 把页面底色画进画布再读回两字节，规避 RGB565 字节序 / SWAP 差异
    local function probePattern(buf, cv)
        local ok, s = pcall(function()
            buf:clear(0)
            dsc.color = lvgl.color_hex(C.bg)
            dsc.width = 1
            dsc.opa = 255
            pts[1][1], pts[1][2] = 0, 0
            pts[2][1], pts[2][2] = 3, 0
            lvgl.canvas_draw_line(cv, pts, 2, dsc)
            return buf:toStr(0, 2)
        end)
        if ok and type(s) == "string" and #s == 2 and s ~= "\0\0" then
            return s
        end
        local c = lvgl.color_hex(C.bg)
        return string.char(c % 256, math.floor(c / 256) % 256)
    end

    local function clearCanvas()
        if ui.buf == nil then
            return
        end
        if g.fillOK then
            ui.buf:seek(0)
            for _ = 1, FX_H / FILL_ROWS do
                ui.buf:write(g.fillPat)
            end
        else
            ui.buf:clear(0)
        end
    end

    local function localPt(r, deg)
        local a = math.rad(deg)
        return FX_CX + r * math.cos(a), FX_CY + r * math.sin(a)
    end

    -- 圆点：用两笔圆头/粗线叠成（画布只提供 draw_line）
    local function drawDot(cv, x, y, rad, opa, col)
        local w = math.floor(rad * 2 + 0.5)
        if w < 1 then
            w = 1
        end
        drawLine(cv, x - rad, y, x + rad, y, w, opa, col)
        drawLine(cv, x, y - rad, x, y + rad, w, opa, col)
    end

    -- 圆弧折线（画布版）：功率弧 / 引导珠
    local function strokeArcCanvas(cv, r, a0, a1, w, opa, col, step)
        if a1 <= a0 + 0.01 then
            return
        end
        step = step or 1.5
        local px, py = localPt(r, a0)
        local a = a0
        while a < a1 - 0.001 do
            local na = a + step
            if na > a1 then
                na = a1
            end
            local nx, ny = localPt(r, na)
            drawLine(cv, px, py, nx, ny, w, opa, col)
            px, py = nx, ny
            a = na
        end
    end

    -- 刻度点几何（9 颗，每 10 km/h 一颗，r=96.5）
    local tickDefs = {}
    for v = 0, SPD_MAX, 10 do
        local a = math.rad(A0 + SWEEP * v / SPD_MAX)
        tickDefs[#tickDefs + 1] = {
            v = v,
            x = FX_CX + TICK_R * math.cos(a),
            y = FX_CY + TICK_R * math.sin(a),
            red = (v >= REDLINE),
        }
    end

    local function canvasTicks(cv, litV, tier, o)
        for i = 1, #tickDefs do
            local tk = tickDefs[i]
            local col, opa, rad = mix(C.track, C.dim, 0.16), 230, 1.5
            if tk.red then
                col = mix(C.red, C.bg, 0.55)
            end
            local lit = (not o.stale) and (tk.v <= litV + 0.35)
                and (tk.v > 0 or litV > 0.8 or o.booting)
            if o.stale then
                col = mix(C.track, C.dim, 0.24)
                opa = 200
                rad = 1.4
            elseif lit then
                col = tk.red and C.red or tier
                opa = 255
                rad = 1.8
                local glowCol = (o.boost and not o.booting and not tk.red) and C.boost or col
                local gr = (o.boost and not o.booting) and 4.6 or (tk.red and 4.2 or 3.8)
                drawDot(cv, tk.x, tk.y, gr, (o.boost and not o.booting) and 46 or 28, glowCol)
            end
            drawDot(cv, tk.x, tk.y, rad, opa, col)
        end
    end

    -- 功率弧填充：驱动自零点(90°)向右(→58°) / 回收向左(→122°)
    local function fillPower(cv, isDrive, prop, col, boostBeam)
        if prop <= 0.01 then
            return
        end
        local a0, a1
        if isDrive then
            a0 = PWR_MID - PWR_HALF * prop
            a1 = PWR_MID
        else
            a0 = PWR_MID
            a1 = PWR_MID + PWR_HALF * prop
        end
        strokeArcCanvas(cv, R, a0, a1, 12, 26, col, 1.5)
        strokeArcCanvas(cv, R, a0, a1, 8, 40, col, 1.5)
        strokeArcCanvas(cv, R, a0, a1, 5, 255, col, 1.5)
        local ta = isDrive and a0 or a1
        local tx, ty = localPt(R, ta)
        drawDot(cv, tx, ty, 4.4, 58, col)
        drawDot(cv, tx, ty, 2.2, 255, mix(boostBeam and C.boost or col, 0xffffff, 0.55))
    end

    local function canvasPowerArc(cv, stale, booting, bootK)
        strokeArcCanvas(cv, R, PWR_A0, PWR_A1, 5, 255, stale and C.trackDim or C.track, 2)
        local mx, my = localPt(R, PWR_MID)
        drawDot(cv, mx, my, 1.4, stale and 90 or 200,
            mix(C.track, C.dim, stale and 0.18 or 0.46))
        if stale then
            return
        end
        if booting then
            fillPower(cv, true, bootK, C.orange, false)
            fillPower(cv, false, bootK, C.green, false)
            return
        end
        local w = math.floor(g.pw + 0.5)
        if w > 5 then
            fillPower(cv, true, clamp(w / PWR_D, 0, 1), C.orange, g.boost)
        elseif w < -5 then
            fillPower(cv, false, clamp(-w / PWR_R, 0, 1), C.green, false)
        end
    end

    local function canvasHeartbeat(cv, pulse, dimK)
        local hx, hy = localPt(R, A0)
        drawDot(cv, hx, hy, 5.5 + 2.5 * pulse, (20 + 42 * pulse) * dimK, C.accent)
        drawDot(cv, hx, hy, 1.8 + 0.8 * pulse, (120 + 135 * pulse) * dimK,
            mix(C.accent, 0xffffff, 0.3))
    end

    -- 速度线粒子（参考 APEX 并增强）：驱动向外 / 回收向心 / Boost 转紫红
    local MAX_PARTS = 46
    local function spawnStreak(mode, k)
        local side = (math.random() < 0.5) and -1 or 1
        local y = FX_CY - 46 + math.random() * 84
        if mode == 2 then
            local r = 62 + math.random() * 20
            parts[#parts + 1] = {
                x = FX_CX + side * r, y = y,
                vx = -side * (180 + 220 * math.random()), vy = (FX_CY - y) * 0.6,
                age = 0, life = 0.24 + 0.26 * math.random(),
                a0 = 170 + 85 * math.random(),
                w = (math.random() < 0.34) and 3 or 2, mode = 2,
            }
        else
            local x0 = FX_CX + side * (26 + math.random() * 24)
            local v = (150 + 560 * k) * (0.70 + 0.60 * math.random())
            parts[#parts + 1] = {
                x = x0, y = y, vx = side * v, vy = (math.random() - 0.5) * 90 * (0.3 + k),
                age = 0, life = 0.22 + 0.30 * math.random(),
                a0 = 180 + 75 * math.random(),
                w = (math.random() < 0.34) and 3 or 2, mode = 1,
            }
        end
    end

    local function stepStreaks(dt, mode, k, pw)
        if mode == 1 or mode == 2 then
            local rate
            if mode == 2 then
                rate = 24 + 28 * math.min(math.abs(pw), 5000) / 1000
            else
                rate = 10 + 78 * k
            end
            if rate > 86 then
                rate = 86
            end
            g.fxAcc = g.fxAcc + rate * dt
            while g.fxAcc >= 1 do
                g.fxAcc = g.fxAcc - 1
                if #parts < MAX_PARTS then
                    spawnStreak(mode, k)
                end
            end
        end
        local i = #parts
        while i >= 1 do
            local p = parts[i]
            p.age = p.age + dt
            if p.age >= p.life then
                table.remove(parts, i)
            else
                local m = 1 + ((p.mode == 2) and 0.25 or 0.55) * dt
                p.vx = p.vx * m
                p.vy = p.vy * m
                p.x = p.x + p.vx * dt
                p.y = p.y + p.vy * dt
                local dx, dy = p.x - FX_CX, p.y - FX_CY
                if dx * dx + dy * dy > 114 * 114 then
                    table.remove(parts, i)
                end
            end
            i = i - 1
        end
    end

    local function drawStreaks(cv, boost, k)
        local t2 = 0.04 + 0.035 * k
        for i = 1, #parts do
            local p = parts[i]
            local fade = clamp(p.age / 0.04, 0, 1) * clamp((p.life - p.age) / (p.life * 0.5), 0, 1)
            local dx, dy = p.x - FX_CX, p.y - FX_CY
            local dist = math.sqrt(dx * dx + dy * dy)
            local ex = clamp((112 - dist) / 16, 0, 1)
            local a = p.a0 * fade * ex
            if a > 8 then
                local col
                if p.mode == 2 then
                    col = C.green
                elseif boost then
                    col = C.boost
                else
                    col = C.spark
                end
                local tt = (p.mode == 2) and 0.04 or t2
                local th = (p.mode == 2) and 0.02 or 0.04
                local xt, yt = p.x - p.vx * tt, p.y - p.vy * tt
                local xh, yh = p.x - p.vx * th, p.y - p.vy * th
                if a > 66 then
                    drawLine(cv, xt, yt, xh, yh, 1, a * 0.42, col)
                end
                drawLine(cv, xh, yh, p.x, p.y, p.w, a, col)
            end
        end
    end

    local function drawFx(tier, k, o)
        local cv = ui.cv
        if cv == nil then
            return
        end
        clearCanvas()
        drawStreaks(cv, g.boost, k)
        canvasTicks(cv, o.litV, tier, o)
        canvasPowerArc(cv, false, o.booting, o.bootK)
        if o.hb then
            canvasHeartbeat(cv, 0.5 + 0.5 * math.sin(g.fxT * 3.4), o.locked and 0.72 or 1)
        end
    end

    local function drawStaleCanvas()
        local cv = ui.cv
        if cv == nil then
            return
        end
        clearCanvas()
        canvasTicks(cv, 0, C.dim, { stale = true, booting = false, boost = false })
        canvasPowerArc(cv, true, false, 0)
    end

    --------------------------------------------------------
    -- 顶部连接状态（状态点 + 短文案，只表达连接）
    --------------------------------------------------------
    local function applyStatusVisual()
        if ui.sta == nil then
            return
        end
        local txt = g.staTxt or "在线"
        if rc.staTxt ~= txt then
            lvgl.label_set_text(ui.sta, txt)
            alignTC(ui.sta, CX, STA_Y)
            local tw = textWidth(txt, 12, 6)
            local dx = math.floor(CX - tw / 2 - 10 + 0.5)
            if dx < 2 then
                dx = 2
            end
            alignTL(ui.dot, dx, DOT_Y)
            rc.staTxt = txt
        end
        local dcol, tcol
        if g.staKind == "on" then
            dcol, tcol = C.green, C.staOnTxt
        elseif g.staKind == "err" then
            dcol = g.staCol or C.red
            tcol = mix(dcol, C.text, 0.18)
        else
            dcol = C.amber
            tcol = mix(C.amber, C.text, 0.12)
        end
        if rc.staDotCol ~= dcol then
            lvgl.obj_set_style_local_bg_color(ui.dot, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT,
                lvgl.color_hex(dcol))
            rc.staDotCol = dcol
        end
        if rc.staTxtCol ~= tcol then
            setColor(ui.sta, tcol)
            rc.staTxtCol = tcol
        end
    end

    local function tickStatus(dt)
        if ui.dot == nil then
            return
        end
        g.at = g.at + (dt or 0)
        local opa
        if g.staKind == "on" then
            opa = 150 + (0.5 + 0.5 * math.sin(g.at * 3.0)) * 105
        else
            opa = (math.floor(g.at * 4) % 2 == 0) and 255 or 85
        end
        opa = math.floor(opa / 15 + 0.5) * 15
        if opa > 255 then
            opa = 255
        elseif opa < 0 then
            opa = 0
        end
        if opa ~= g.lastDotOpa then
            lvgl.obj_set_style_local_opa_scale(ui.dot, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
            g.lastDotOpa = opa
        end
    end

    --------------------------------------------------------
    -- 首次配置引导页
    --------------------------------------------------------
    local function mkQR(parent, x, y, size, text)
        if not lvgl.qrcode_create then
            return nil
        end
        local ok, q = pcall(lvgl.qrcode_create, parent, size, C.text, C.bg)
        if not ok or not q then
            log.warn("nbdash", "纯净主题: 二维码组件不可用")
            return nil
        end
        if not pcall(lvgl.qrcode_update, q, text) then
            log.warn("nbdash", "纯净主题: 二维码内容生成失败:", text)
            return nil
        end
        lvgl.obj_set_pos(q, x, y)
        return q
    end

    local function buildConfig()
        local ssid = rawget(_G, "AP_SSID") or "DASH"
        local pass = rawget(_G, "AP_PASS") or "--------"
        local QS = 96

        local c = lvgl.cont_create(ui.root, nil)
        lvgl.obj_set_size(c, W, H)
        lvgl.obj_set_pos(c, 0, 0)
        lvgl.obj_set_style_local_pad_all(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_style_local_radius(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_style_local_bg_color(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))
        lvgl.obj_set_style_local_bg_opa(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        lvgl.obj_set_style_local_border_width(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        ui.cfg = c

        -- 标题行
        mkLabel(c, "首次配置", F.z16, C.text, lvgl.ALIGN_IN_TOP_MID, 0, 4)
        mkLabel(c, "PURE", F.z12, C.accent, lvgl.ALIGN_IN_TOP_RIGHT, -10, 6)
        mkBox(c, 22, 24, 276, 1, 0, C.line)
        mkBox(c, 22, 24, 44, 1, 0, C.accent)

        -- 两张二维码卡片（细边框 + 冰青角标）
        for i = 1, 2 do
            local qx = (i == 1) and 40 or 184
            mkBox(c, qx - 1, 30, QS + 2, QS + 2, 2, C.line)
            mkBox(c, qx, 31, QS, QS, 0, C.bg)
            mkBox(c, qx - 1, 30, 12, 1, 0, C.accent)
            mkBox(c, qx - 1, 30, 1, 12, 0, C.accent)
        end

        ui.cfgQR1 = mkQR(c, 40, 31, QS, "WIFI:T:WPA;S:" .. ssid .. ";P:" .. pass .. ";;")
        ui.cfgQR2 = mkQR(c, 184, 31, QS, "http://192.168.4.1/")
        mkLabel(c, "① 加入 Wi-Fi", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, -72, 132)
        mkLabel(c, "② 打开配置页", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 72, 132)

        ui.cfgSsid = mkLabel(c, fitText(ssid, 276, 12, 6), F.z12, C.text, lvgl.ALIGN_IN_TOP_MID, 0, 149)
        ui.cfgPass = mkLabel(c, "密码 " .. pass, F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 163)
        mkLabel(c, "http://192.168.4.1/", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 178)

        local stTxt = g.cfgStaTxt or "等待手机配置"
        local stCol = g.cfgStaCol or C.accent
        ui.cfgSta = mkLabel(c, fitText(stTxt, 296, 16, 8), F.z16, stCol, lvgl.ALIGN_IN_TOP_MID, 0, 194)
        rc.cfgStaTxt, rc.cfgStaCol = stTxt, stCol
        mkLabel(c, "配置完成后自动进入仪表盘", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 219)

        lvgl.obj_set_hidden(c, not g.cfgOn)
    end

    local function setCfgSta(txt, color)
        g.cfgStaTxt = tostring(txt or "")
        g.cfgStaCol = color
        if ui.cfgSta == nil then
            return
        end
        if rc.cfgStaTxt ~= g.cfgStaTxt then
            rc.cfgStaTxt = g.cfgStaTxt
            lvgl.label_set_text(ui.cfgSta, fitText(g.cfgStaTxt, 296, 16, 8))
            alignTC(ui.cfgSta, CX, 194)
        end
        local col = color or C.accent
        if rc.cfgStaCol ~= col then
            rc.cfgStaCol = col
            setColor(ui.cfgSta, col)
        end
    end

    local function refreshCfg()
        if ui.cfg == nil then
            return
        end
        local ssid = rawget(_G, "AP_SSID") or "DASH"
        local pass = rawget(_G, "AP_PASS") or "--------"
        if ui.cfgSsid then
            lvgl.label_set_text(ui.cfgSsid, fitText(ssid, 276, 12, 6))
            alignTC(ui.cfgSsid, CX, 149)
        end
        if ui.cfgPass then
            lvgl.label_set_text(ui.cfgPass, "密码 " .. pass)
            alignTC(ui.cfgPass, CX, 163)
        end
        if ui.cfgQR1 and lvgl.qrcode_update then
            pcall(lvgl.qrcode_update, ui.cfgQR1, "WIFI:T:WPA;S:" .. ssid .. ";P:" .. pass .. ";;")
        end
    end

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
        if ui.dash then
            g.on = false
            lvgl.obj_set_hidden(ui.dash, true)
        end
    end

    local function cfgVisible()
        return g.cfgOn and true or false
    end

    --------------------------------------------------------
    -- 创建仪表盘界面（require 时即执行）
    --------------------------------------------------------
    local function buildUI()
        local dash = lvgl.cont_create(ui.root, nil)
        lvgl.obj_set_size(dash, W, H)
        lvgl.obj_set_pos(dash, 0, 0)
        lvgl.obj_set_style_local_pad_all(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_style_local_radius(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_style_local_bg_opa(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
        lvgl.obj_set_style_local_border_width(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        ui.dash = dash

        -- ① FX 画布（最底层）：刻度点 / 功率弧 / 粒子 / 心跳 / 引导珠
        if zbuff and zbuff.create then
            local okb, buf = pcall(zbuff.create, { FX_W, FX_H, 16 }, 0, zbuff.HEAP_AUTO)
            if okb and buf then
                local cv = lvgl.canvas_create(dash, nil)
                lvgl.canvas_set_buffer(cv, buf, FX_W, FX_H, CF_TRUE_COLOR)
                lvgl.obj_set_pos(cv, FX_X, FX_Y)
                ui.buf, ui.cv = buf, cv
                g.fxOn = true
                g.fillPat = string.rep(probePattern(buf, cv), FX_W * FILL_ROWS)
                g.fillOK = (type(buf.write) == "function")
                clearCanvas()
            else
                log.warn("nbdash", "纯净主题: 画布申请失败, 关闭粒子/功率弧特效")
            end
        else
            log.warn("nbdash", "纯净主题: zbuff 不可用, 关闭粒子/功率弧特效")
        end

        -- ② 弧后辉光（宽线宽低透明度，垫在主弧下）
        ui.glow = {}
        for i = 1, #GLOWS do
            local gl = GLOWS[i]
            local a = mkArc(dash, gl.x, gl.y, gl.size, gl.w, A0, A_END, 0, C.accent)
            lvgl.obj_set_hidden(a, true)
            lvgl.obj_set_style_local_opa_scale(a, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
            ui.glow[i] = a
        end

        -- ③ 速度主弧：轨道 → 红线区 → 进度
        ui.trk = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, 100, C.track)
        local redA0 = A0 + SWEEP * REDLINE / SPD_MAX -- 347°
        ui.rl = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, redA0, A_END, 100, C.redtrack)
        ui.arc = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, 0, C.accent)
        lvgl.obj_set_hidden(ui.arc, true)

        -- ④ 车速（JBM96 两位固定字格，前导零作幽灵位）
        ui.spdGhost = mkLabel(dash, "", F.spd, C.ghost, nil)
        alignTL(ui.spdGhost, SPD_X, SPD_Y)
        ui.spdAct = mkLabel(dash, "--", F.spd, C.dim, nil)
        alignTL(ui.spdAct, SPD_X, SPD_Y)
        ui.unit = mkLabel(dash, "km/h", F.z12, C.dim, nil)
        alignTC(ui.unit, CX, UNIT_Y)

        -- ⑤ 功率读数（前缀 回收 / 数值 / 单位 kW）
        ui.pwrPre = mkLabel(dash, "回收", F.z12, mix(C.green, C.text, 0.15), nil)
        alignTL(ui.pwrPre, PWR_PRE_X, PWR_U_Y)
        lvgl.obj_set_hidden(ui.pwrPre, true)
        ui.pwrNum = mkLabel(dash, "--", F.z22, C.dim, nil)
        alignTR(ui.pwrNum, PWR_NUM_R, PWR_Y)
        ui.pwrUnit = mkLabel(dash, "kW", F.z12, C.dim, nil)
        alignTL(ui.pwrUnit, PWR_UNIT_X, PWR_U_Y)

        -- ⑥ 顶部连接状态（呼吸点 + 短文案）
        ui.dot = mkBox(dash, 138, DOT_Y, 5, 5, 3, C.green)
        ui.sta = mkLabel(dash, "在线", F.z12, C.staOnTxt, nil)
        alignTC(ui.sta, CX, STA_Y)

        lvgl.obj_set_hidden(dash, true)
        applyStatusVisual()
    end

    --------------------------------------------------------
    -- 渲染：重置缓存 / 离线静态帧 / 功率读数
    --------------------------------------------------------
    local function resetRC()
        for k in pairs(rc) do
            rc[k] = nil
        end
        g.lastDotOpa = -1
        g.hbAcc = 0
        g.lastCanvasWq = nil
    end

    local uiTick -- 前向声明（dashShow / dashClear 会立即渲染一帧）

    local function renderStaleOnce()
        if not g.staleDirty then
            return
        end
        g.staleDirty = false
        if ui.trk == nil then
            return
        end
        -- 主弧：轨道压暗，隐藏红线区/进度/辉光
        lvgl.obj_set_style_local_line_color(ui.trk, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
            lvgl.color_hex(C.trackDim))
        lvgl.obj_set_hidden(ui.rl, true)
        lvgl.obj_set_hidden(ui.arc, true)
        lvgl.arc_set_value(ui.arc, 0)
        for i = 1, #ui.glow do
            lvgl.obj_set_hidden(ui.glow[i], true)
        end
        -- 车速：--
        lvgl.label_set_text(ui.spdGhost, "")
        lvgl.label_set_text(ui.spdAct, "--")
        alignTL(ui.spdAct, SPD_X, SPD_Y)
        setColor(ui.spdAct, mix(C.dim, C.bg, 0.42))
        setColor(ui.unit, mix(C.dim, C.bg, 0.30))
        -- 功率：-- kW
        lvgl.obj_set_hidden(ui.pwrPre, true)
        lvgl.label_set_text(ui.pwrNum, "--")
        alignTR(ui.pwrNum, PWR_NUM_R, PWR_Y)
        setColor(ui.pwrNum, mix(C.dim, C.bg, 0.35))
        lvgl.obj_set_hidden(ui.pwrUnit, false)
        alignTL(ui.pwrUnit, PWR_UNIT_X, PWR_U_Y)
        setColor(ui.pwrUnit, mix(C.dim, C.bg, 0.20))
        drawStaleCanvas()
    end

    local function renderPower(booting)
        if ui.pwrNum == nil then
            return
        end
        if booting then
            if rc.pwrPreHide ~= true then
                lvgl.obj_set_hidden(ui.pwrPre, true)
                rc.pwrPreHide = true
            end
            if rc.pwrUnitHide ~= true then
                lvgl.obj_set_hidden(ui.pwrUnit, true)
                rc.pwrUnitHide = true
            end
            if rc.pwrNum ~= "自检" then
                lvgl.label_set_text(ui.pwrNum, "自检")
                rc.pwrNum = "自检"
            end
            if rc.pwrNumAlign ~= "c" then
                alignTC(ui.pwrNum, CX, PWR_Y)
                rc.pwrNumAlign = "c"
            end
            if rc.pwrNumCol ~= C.sub then
                setColor(ui.pwrNum, C.sub)
                rc.pwrNumCol = C.sub
            end
            return
        end

        local w = math.floor(g.pw + 0.5)
        local preHide, unitHide, num, numCol, numR, unitX, unitCol
        unitHide = false
        if w > 5 then
            preHide = true
            num = string.format("%.1f", w / 1000)
            numCol = C.orange
            numR = PWR_NUM_R
            unitX = PWR_UNIT_X
            unitCol = mix(C.orange, C.text, 0.35)
        elseif w < -5 then
            preHide = false
            num = string.format("%.1f", -w / 1000)
            numCol = C.green
            numR = PWR_NUM_R_REGEN
            unitX = PWR_UNIT_X_REGEN
            unitCol = mix(C.green, C.text, 0.35)
        else
            preHide = true
            num = "0.0"
            numCol = C.dim
            numR = PWR_NUM_R
            unitX = PWR_UNIT_X
            unitCol = C.dim
        end

        if rc.pwrPreHide ~= preHide then
            lvgl.obj_set_hidden(ui.pwrPre, preHide)
            rc.pwrPreHide = preHide
        end
        if rc.pwrNum ~= num then
            lvgl.label_set_text(ui.pwrNum, num)
            rc.pwrNum = num
        end
        if rc.pwrNumAlign ~= numR then
            alignTR(ui.pwrNum, numR, PWR_Y)
            rc.pwrNumAlign = numR
        end
        if rc.pwrNumCol ~= numCol then
            setColor(ui.pwrNum, numCol)
            rc.pwrNumCol = numCol
        end
        if rc.pwrUnitHide ~= unitHide then
            lvgl.obj_set_hidden(ui.pwrUnit, unitHide)
            rc.pwrUnitHide = unitHide
        end
        if rc.pwrUnitX ~= unitX then
            alignTL(ui.pwrUnit, unitX, PWR_U_Y)
            rc.pwrUnitX = unitX
        end
        if rc.pwrUnitCol ~= unitCol then
            setColor(ui.pwrUnit, unitCol)
            rc.pwrUnitCol = unitCol
        end
    end

    --------------------------------------------------------
    -- 每帧：状态点呼吸 + 读数缓动 + 主弧/辉光 + 功率弧/粒子
    --------------------------------------------------------
    uiTick = function(dt)
        if ui.dash == nil or not g.on then
            return
        end
        dt = tonumber(dt) or 0
        if dt < 0 then
            dt = 0
        elseif dt > 0.3 then
            dt = 0.3
        end
        tickStatus(dt)

        if g.stale then
            renderStaleOnce()
            return
        end
        g.fxT = g.fxT + dt

        -- 指数缓动（帧率无关）：车速快 / 功率中
        g.spd = g.spd + (g.spdT - g.spd) * (1 - math.exp(-dt * 11))
        g.pw = g.pw + (g.pwT - g.pw) * (1 - math.exp(-dt * 7))

        local booting = false
        local bt, bootK = 0, 0
        if g.bootMs > 0 then
            if dt > 0 then
                g.bootMs = g.bootMs - dt * 1000
                if g.bootMs < 0 then
                    g.bootMs = 0
                end
                if g.bootMs <= 0 then
                    g.fxRedraw = true -- 扫表结束: 下一帧起按正常读数绘制
                end
            end
            if g.bootMs > 0 then
                booting = true
                bt = 1 - clamp(g.bootMs / BOOT_MS, 0, 1)
                bootK = bootCurve(bt)
            end
        end

        local v = math.floor(g.spd + 0.5)
        if v < 0 then
            v = 0
        elseif v > 99 then
            v = 99
        end
        local k = clamp(g.spd / SPD_MAX, 0, 1)
        local tier = speedColor(g.spd)

        -- 加速判定（车速平滑后求导）/ 大功率 → Boost 紫红
        local dv = g.spd - g.prevSpd
        g.prevSpd = g.spd
        local acc = (dt > 0) and (dv / dt) or 0
        g.accel = g.accel + (acc - g.accel) * (1 - math.exp(-dt * 5))
        g.boost = (g.accel > ACCEL_BOOST) or (g.pwT > POWER_BOOST)

        ----------------------------------------------------
        -- ① 车速数字：JBM96 两位固定字格（前导零幽灵位）
        ----------------------------------------------------
        local ghostTxt, actTxt, actX, actCol
        if booting then
            g.blinkT = 0
            ghostTxt = ""
            actTxt = "88"
            actX = SPD_X
            actCol = C.text
        else
            if v < 10 then
                ghostTxt = "0"
                actTxt = string.format("%d", v)
                actX = SPD_X + SPD_CELL
            else
                ghostTxt = ""
                actTxt = string.format("%d", v)
                actX = SPD_X
            end
            actCol = (g.locked or v == 0) and mix(C.text, C.dim, 0.38) or C.text
            if v >= REDLINE and not g.locked then
                g.blinkT = g.blinkT + dt
                if math.floor(g.blinkT * BLINK_HZ * 2) % 2 == 0 then
                    actCol = C.red
                else
                    actCol = C.text
                end
            else
                g.blinkT = 0
            end
        end

        if rc.spdGhost ~= ghostTxt then
            lvgl.label_set_text(ui.spdGhost, ghostTxt)
            rc.spdGhost = ghostTxt
        end
        if rc.spdAct ~= actTxt then
            lvgl.label_set_text(ui.spdAct, actTxt)
            rc.spdAct = actTxt
        end
        if rc.spdActX ~= actX then
            alignTL(ui.spdAct, actX, SPD_Y)
            rc.spdActX = actX
        end
        if rc.spdGhostCol ~= C.ghost then
            setColor(ui.spdGhost, C.ghost)
            rc.spdGhostCol = C.ghost
        end
        if rc.spdActCol ~= actCol then
            setColor(ui.spdAct, actCol)
            rc.spdActCol = actCol
        end

        local unitCol = (booting or g.spd > 1) and mix(C.dim, C.accent, 0.34) or C.dim
        if rc.unitCol ~= unitCol then
            setColor(ui.unit, unitCol)
            rc.unitCol = unitCol
        end

        ----------------------------------------------------
        -- ② 速度主弧 + 弧后辉光
        ----------------------------------------------------
        local pct = booting and math.floor(bootK * 100 + 0.5) or math.floor(k * 100 + 0.5)
        if pct > 100 then
            pct = 100
        elseif pct < 0 then
            pct = 0
        end

        if rc.trkCol ~= C.track then
            lvgl.obj_set_style_local_line_color(ui.trk, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
                lvgl.color_hex(C.track))
            rc.trkCol = C.track
        end
        if rc.rlHide ~= false then
            lvgl.obj_set_hidden(ui.rl, false)
            rc.rlHide = false
        end

        local arcHide = (pct <= 0)
        if rc.arcHide ~= arcHide then
            lvgl.obj_set_hidden(ui.arc, arcHide)
            rc.arcHide = arcHide
        end
        if rc.arcVal ~= pct then
            lvgl.arc_set_value(ui.arc, pct)
            rc.arcVal = pct
        end
        local progCol = booting and C.accent or tier
        if rc.arcCol ~= progCol then
            lvgl.obj_set_style_local_line_color(ui.arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
                lvgl.color_hex(progCol))
            rc.arcCol = progCol
        end

        -- 辉光：booting 冰青 / Boost 紫红 / 常规按速度分级
        local pulse = 0.5 + 0.5 * math.sin(g.fxT * 13)
        local gCol, gStrength
        if booting then
            gCol = C.accent
            gStrength = 0.55 + 0.22 * pulse
        elseif g.boost and g.spd > 0.8 then
            gCol = C.boost
            gStrength = 0.30 + 0.50 * k + 0.30 + 0.38 * pulse
        else
            gCol = tier
            gStrength = 0.30 + 0.50 * k
        end
        local glowHide = (pct <= 0)
        for i = 1, #ui.glow do
            local a = ui.glow[i]
            local keyH = "glowH" .. i
            if rc[keyH] ~= glowHide then
                lvgl.obj_set_hidden(a, glowHide)
                rc[keyH] = glowHide
            end
            if not glowHide then
                local keyV = "glowV" .. i
                if rc[keyV] ~= pct then
                    lvgl.arc_set_value(a, pct)
                    rc[keyV] = pct
                end
                local keyC = "glowC" .. i
                if rc[keyC] ~= gCol then
                    lvgl.obj_set_style_local_line_color(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
                        lvgl.color_hex(gCol))
                    rc[keyC] = gCol
                end
                local opa = math.floor(GLOWS[i].opa * gStrength + 0.5)
                if opa > 255 then
                    opa = 255
                elseif opa < 0 then
                    opa = 0
                end
                local keyO = "glowO" .. i
                if rc[keyO] ~= opa then
                    lvgl.obj_set_style_local_opa_scale(a, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
                    rc[keyO] = opa
                end
            end
        end

        ----------------------------------------------------
        -- ③ 功率读数（驱动橙 / 回收绿 / 零值灰）
        ----------------------------------------------------
        renderPower(booting)

        ----------------------------------------------------
        -- ④ FX 画布：刻度点 / 功率弧 / 粒子 / 心跳
        ----------------------------------------------------
        local kfx = clamp(g.spd / 70, 0, 1)
        local regen = (g.pw < -150) and (g.spd > 1.2)
        local mode = 0
        if not booting then
            if regen then
                mode = 2
            elseif g.spd > 1.5 then
                mode = 1
            end
        end
        if dt > 0 then
            if booting then
                parts = {}
                g.fxAcc = 0
            else
                stepStreaks(dt, mode, kfx, g.pwT)
            end
        end

        -- 零速心跳：约 0.11s 刷新一次画布，避免空转
        local hb = false
        if not booting and g.spd <= 0.8 then
            g.hbAcc = g.hbAcc + dt
            if g.hbAcc >= 0.11 then
                g.hbAcc = 0
                hb = true
            end
        else
            g.hbAcc = 0
        end

        if g.fxOn then
            local wq = math.floor(g.pw / 25 + 0.5)
            local moving = (g.spd > 0.8) or (wq ~= g.lastCanvasWq)
            local need = booting or g.fxRedraw or (#parts > 0) or (mode > 0) or hb or moving
            if need then
                g.lastCanvasWq = wq
                g.fxRedraw = false
                drawFx(tier, kfx, {
                    booting = booting,
                    bootK = bootK,
                    litV = booting and (bootK * SPD_MAX) or g.spd,
                    boost = g.boost,
                    locked = g.locked,
                    hb = hb,
                })
            end
        end
    end

    --------------------------------------------------------
    -- 仪表盘显隐 / 遥测入口 / 离线
    --------------------------------------------------------
    local function dashShow(on)
        if ui.dash == nil then
            return
        end
        local was = g.on
        g.on = on and true or false
        lvgl.obj_set_hidden(ui.dash, not g.on)
        if g.on then
            if ui.cfg then
                lvgl.obj_set_hidden(ui.cfg, true)
                g.cfgOn = false
            end
            if not was then
                g.fxRedraw = true
                resetRC()
            end
            uiTick(0)
        end
    end

    local function updateDash(info)
        if type(info) ~= "table" or ui.dash == nil then
            return
        end
        local wasStale = g.stale
        g.stale = false
        if wasStale then
            resetRC()
            g.staleDirty = false
            parts = {}
            g.fxAcc = 0
            g.fxRedraw = true
        end
        -- 进入在线数据：若顶部状态仍是非在线（如离线/连接中），恢复为在线
        if g.staKind ~= "on" and (wasStale or not g.haveData) then
            g.staTxt, g.staKind, g.staCol = "在线", "on", nil
            applyStatusVisual()
        end
        g.haveData = true

        g.spdT = clamp(tonumber(info.speed) or 0, 0, 130)
        g.pwT = tonumber(info.power) or 0

        local locked = info.locked and true or false
        if not g.lockKnown then
            g.lockKnown = true
            g.locked = locked
            -- 首次数据若已是解锁态：播一次点火扫表（预览首帧为锁车，不会触发）
            if not locked and not previewMode then
                g.bootMs = BOOT_MS
                parts = {}
                g.fxAcc = 0
            end
        elseif locked ~= g.locked then
            g.locked = locked
            if not locked and g.bootMs <= 0 then
                -- 解锁 → 点火扫表自检（0.68s：弧 0→满→0 / 88 / 自检）
                g.bootMs = BOOT_MS
                parts = {}
                g.fxAcc = 0
                g.hbAcc = 0
            end
        end
        g.fxRedraw = true
    end

    local function dashClear(msg, color)
        if ui.dash == nil then
            return
        end
        g.stale = true
        g.staleDirty = true
        g.haveData = false
        g.spdT, g.spd, g.pwT, g.pw = 0, 0, 0, 0
        g.prevSpd, g.accel, g.boost = 0, 0, false
        g.locked = false
        g.lockKnown = true -- 掉线重连后首帧不触发“解锁”扫表
        g.blinkT, g.bootMs = 0, 0
        parts = {}
        g.fxAcc = 0
        resetRC()
        g.fxRedraw = true

        if color ~= nil then
            g.staTxt, g.staKind, g.staCol = "连接异常", "err", color
        else
            g.staTxt, g.staKind, g.staCol = "离线 · 重连中", "warn", nil
        end
        applyStatusVisual()
        if g.on then
            uiTick(0)
        end
    end

    --------------------------------------------------------
    -- 配置页状态 / 在线状态入口
    --------------------------------------------------------
    local function setSta(txt, color)
        local s = tostring(txt or "")
        g.staRaw = s
        local label, kind = mapStatus(s)
        if color ~= nil and kind ~= "on" then
            kind = "err"
        end
        g.staTxt, g.staKind, g.staCol = label, kind, color
        applyStatusVisual()
    end

    local function dashVisible()
        return g.on and true or false
    end

    -- 构建仪表盘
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
        destroy = function()
            if not alive then
                return
            end
            alive = false
            inst.alive = false
            -- 关键: LuatOS 的 canvas_set_buffer 会给 canvas 装上 _canvas_gc,
            -- 删除对象时释放的正是 zbuff 自己的缓冲, 之后 Lua GC 回收 zbuff 会再 free 一次。
            -- 删除前把 canvas 信号回调换成空函数, 让缓冲只由 zbuff 的 GC 释放。
            if ui.cv and lvgl and lvgl.obj_set_signal_cb then
                pcall(lvgl.obj_set_signal_cb, ui.cv, noop)
            end
            if lvgl and lvgl.obj_del then
                pcall(lvgl.obj_del, root)
            end
            parts = {}
            rc = {}
        end,
    }
    return inst
end

return M
