------------------------------------------------------------
-- nbdash 主题模块 · 纯净仪表 PURE（320x240, LVGL 7.4/7.11）
--   由 multitheme/ui.lua 通过写死的 require "thm_pure" 加载。
--   只显示：车速 / 功率 / 连接状态；固定配色，不支持自定义配色与图片。
--
--   性能版（无 canvas）：
--     车速主弧  : LVGL arc（半径 94 / 线宽 8 / 280°）+ 2 层宽线辉光 arc
--     功率弧    : LVGL arc ×3（底弧 + 驱动填充 + 回收填充，arc_set_angles 直接设角度）
--     周围刻度点: 9 颗原生 LED（颜色缓存，仅点亮集合/分级变化时更新）
--     引导珠/心跳: 原生 LED ×4（移动/亮度呼吸）
--     速度线粒子: 10 个轻量圆角小方块（不再整屏清画布）
--   每个实例独立持有控件树与状态，destroy() 整体清理。
------------------------------------------------------------
local M = {
    id = "pure",
    name = "纯净",
    desc = "纯净仪表：280° 速度弧 / 双向功率弧 / LED 刻度 / 粒子辉光",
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
local CX, CY = 160, 128             -- 仪表圆心（较旧版下移并放大）
local R, RING_W = 94, 8             -- 主弧半径 94（旧 84）/ 线宽 8
local ARC_SZ = 2 * (R + RING_W / 2) -- 196
local ARC_X, ARC_Y = CX - ARC_SZ / 2, CY - ARC_SZ / 2 -- 62, 30
local A0, A_END = 130, 50           -- 主弧 130°→50°(顺时针, 280°)
local SWEEP = 280
local SPD_MAX, SPEED_TIER, REDLINE = 80, 45, 62
local PWR_D, PWR_R = 3000, 1000     -- 驱动表底 3.0kW / 回收表底 1.0kW
local PWR_A0, PWR_A1, PWR_MID = 58, 122, 90 -- 底部功率弧(64°), 90° 为零点
local PWR_HALF = 32
local PWR_W = 6
local PWR_SZ = 2 * (R + PWR_W / 2)  -- 194（中心半径同为 R=94）
local PWR_X, PWR_ARC_Y = CX - PWR_SZ / 2, CY - PWR_SZ / 2 -- 63, 31
local BOOT_MS = 680
local BLINK_HZ = 3.5
local ACCEL_BOOST, POWER_BOOST = 2.5, 2000 -- 急加速(km/h/s) / 大功率(W) → Boost

-- 辉光弧：2 层宽线宽低透明度弧（垫在主弧之下；尺寸 = 2*(R + w/2)）
local GLOWS = {
    { w = 24, size = 212, x = 54, y = 22, opa = 20 },
    { w = 12, size = 200, x = 60, y = 28, opa = 52 },
}

-- 周围刻度 LED：9 颗（每 10km/h 一颗，r=103）
local TICK_LED = 8
local TICK_R = 103
-- 速度线粒子：10 个轻量小方块（宽 × 高）
local PART_DEF = {
    { 14, 2 }, { 9, 2 }, { 16, 2 }, { 11, 3 }, { 7, 2 },
    { 13, 2 }, { 10, 2 }, { 15, 3 }, { 8, 2 }, { 12, 2 },
}

-- 文本位置（LVGL label 以标签左上/中上对齐）
local SPD_CELL = 58
local SPD_X = CX - SPD_CELL          -- 102: 两位字格起点
local SPD_Y = 58
local UNIT_Y = 142                   -- "km/h" 顶边（视觉中线≈150）
local STA_Y = 3                      -- 顶部状态行（视觉中线≈10.5）
local DOT_Y = 8
local PWR_Y = 162                    -- 功率数字 z22 顶边（基线≈181）
local PWR_U_Y = 174                  -- 功率单位/前缀 z12 顶边
local PWR_NUM_R = 169                -- 驱动/零值数字右边缘
local PWR_NUM_R_REGEN = 178          -- 回收数字右边缘（左侧留「回收」）
local PWR_UNIT_X = 173
local PWR_UNIT_X_REGEN = 182
local PWR_PRE_X = 121
local HB_LED = 10
local TIP_LED = 9
local PTIP_LED = 7

local function polar(r, deg)
    local a = math.rad(deg)
    return CX + r * math.cos(a), CY + r * math.sin(a)
end

-- 刻度 LED 初始位置（LED 左上角）
local TICK_DEFS = {}
for v = 0, SPD_MAX, 10 do
    local deg = A0 + SWEEP * v / SPD_MAX
    local x, y = polar(TICK_R, deg)
    TICK_DEFS[#TICK_DEFS + 1] = {
        v = v, red = (v >= REDLINE),
        x = math.floor(x - TICK_LED / 2 + 0.5),
        y = math.floor(y - TICK_LED / 2 + 0.5),
    }
end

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

    local ui = { root = root }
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
        fxT = 0, at = 0, pAcc = 0,
        staRaw = "", staTxt = "在线", staKind = "on", staCol = nil,
        lastDotOpa = -1,
        cfgStaTxt = nil, cfgStaCol = nil,
    }
    local rc = {}        -- 渲染缓存（只有变化时才调 LVGL）
    local parts = {}     -- 速度线粒子（轻量小方块，本实例独立）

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

    local function setBgColor(o, c)
        lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
    end

    local function setHidden(o, key, hide)
        if rc[key] ~= hide then
            lvgl.obj_set_hidden(o, hide)
            rc[key] = hide
        end
    end

    -- 可选样式调用（老固件缺某个样式 API 时安全跳过）
    local function tryStyle(name, ...)
        local f = lvgl[name]
        if type(f) == "function" then
            pcall(f, ...)
        end
    end

    local function mkBox(parent, x, y, w, h, r, color)
        local o = lvgl.obj_create(parent, nil)
        lvgl.obj_set_size(o, w, h)
        lvgl.obj_set_pos(o, x, y)
        lvgl.obj_set_style_local_radius(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, r)
        setBgColor(o, color)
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

    -- LED 小灯：颜色 = bg_color & shadow_color；亮度由 led_set_bright 控制
    local function setLedColor(led, c)
        setBgColor(led, c)
        tryStyle("obj_set_style_local_shadow_color", led, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT,
            lvgl.color_hex(c))
    end

    local function mkLed(parent, size, shadowW, color, x, y)
        local led = lvgl.led_create(parent, nil)
        lvgl.obj_set_size(led, size, size)
        lvgl.obj_set_pos(led, x or 0, y or 0)
        lvgl.obj_set_style_local_radius(led, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, math.floor(size / 2))
        lvgl.obj_set_style_local_border_width(led, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_style_local_pad_all(led, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_style_local_bg_opa(led, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        tryStyle("obj_set_style_local_shadow_width", led, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, shadowW)
        tryStyle("obj_set_style_local_shadow_opa", led, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 120)
        setLedColor(led, color)
        lvgl.led_set_bright(led, 255)
        return led
    end

    local function placeLed(led, cx, cy, size)
        lvgl.obj_set_pos(led, math.floor(cx - size / 2 + 0.5), math.floor(cy - size / 2 + 0.5))
    end

    --------------------------------------------------------
    -- 首次配置引导页（固定配色布局）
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

        mkLabel(c, "首次配置", F.z16, C.text, lvgl.ALIGN_IN_TOP_MID, 0, 4)
        mkLabel(c, "PURE", F.z12, C.accent, lvgl.ALIGN_IN_TOP_RIGHT, -10, 6)
        mkBox(c, 22, 24, 276, 1, 0, C.line)
        mkBox(c, 22, 24, 44, 1, 0, C.accent)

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
            setBgColor(ui.dot, dcol)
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

        -- ① 速度线粒子（最底层，10 个轻量圆角小方块）
        parts = {}
        for i = 1, #PART_DEF do
            local pw, ph = PART_DEF[i][1], PART_DEF[i][2]
            local o = mkBox(dash, 0, 0, pw, ph, math.floor(ph / 2), C.spark)
            lvgl.obj_set_hidden(o, true)
            parts[i] = {
                obj = o, w = pw, h = ph, active = false, hidden = true,
                age = 0, life = 0, x = 0, y = 0, vx = 0, vy = 0,
                px = nil, py = nil, mode = 0, col = C.spark,
            }
        end

        -- ② 弧后辉光（2 层宽线宽低透明度 arc，垫在主弧下）
        ui.glow = {}
        for i = 1, #GLOWS do
            local gl = GLOWS[i]
            local a = mkArc(dash, gl.x, gl.y, gl.size, gl.w, A0, A_END, 0, C.accent)
            lvgl.obj_set_hidden(a, true)
            lvgl.obj_set_style_local_line_opa(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, 0)
            ui.glow[i] = a
        end

        -- ③ 速度主弧：轨道 → 红线区 → 进度
        ui.trk = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, 100, C.track)
        local redA0 = A0 + SWEEP * REDLINE / SPD_MAX -- 347°
        ui.rl = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, redA0, A_END, 100, C.redtrack)
        ui.arc = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, 0, C.accent)
        lvgl.obj_set_hidden(ui.arc, true)

        -- ④ 功率弧：原生 arc 组件（底弧 + 驱动弧 + 回收弧）
        ui.pwrTrk = mkArc(dash, PWR_X, PWR_ARC_Y, PWR_SZ, PWR_W, PWR_A0, PWR_A1, 100, C.track)
        ui.pwrD = mkArc(dash, PWR_X, PWR_ARC_Y, PWR_SZ, PWR_W, PWR_A0, PWR_A1, 100, C.orange)
        lvgl.obj_set_hidden(ui.pwrD, true)
        ui.pwrR = mkArc(dash, PWR_X, PWR_ARC_Y, PWR_SZ, PWR_W, PWR_A0, PWR_A1, 100, C.green)
        lvgl.obj_set_hidden(ui.pwrR, true)
        -- 零点(90°)标记小圆点
        local zx, zy = polar(R, PWR_MID)
        ui.pwrZero = mkBox(dash, math.floor(zx - 2 + 0.5), math.floor(zy - 2 + 0.5), 4, 4, 2,
            mix(C.track, C.dim, 0.46))

        -- ⑤ 周围刻度 LED ×9（每 10 km/h 一颗）
        ui.ticks = {}
        for i = 1, #TICK_DEFS do
            local td = TICK_DEFS[i]
            ui.ticks[i] = mkLed(dash, TICK_LED, 7, C.track, td.x, td.y)
        end

        -- ⑥ 引导珠 / 心跳 LED
        local tipCol = mix(C.accent, 0xffffff, 0.35)
        ui.tip = mkLed(dash, TIP_LED, 9, tipCol, 0, 0)
        lvgl.obj_set_hidden(ui.tip, true)
        ui.pwrTipD = mkLed(dash, PTIP_LED, 8, mix(C.orange, 0xffffff, 0.35), 0, 0)
        lvgl.obj_set_hidden(ui.pwrTipD, true)
        ui.pwrTipR = mkLed(dash, PTIP_LED, 8, mix(C.green, 0xffffff, 0.35), 0, 0)
        lvgl.obj_set_hidden(ui.pwrTipR, true)
        local hx, hy = polar(R, A0)
        ui.hb = mkLed(dash, HB_LED, 12, C.accent,
            math.floor(hx - HB_LED / 2 + 0.5), math.floor(hy - HB_LED / 2 + 0.5))
        lvgl.obj_set_hidden(ui.hb, true)

        -- ⑦ 车速（JBM96 两位固定字格，前导零作幽灵位）
        ui.spdGhost = mkLabel(dash, "", F.spd, C.ghost, nil)
        alignTL(ui.spdGhost, SPD_X, SPD_Y)
        ui.spdAct = mkLabel(dash, "--", F.spd, C.dim, nil)
        alignTL(ui.spdAct, SPD_X, SPD_Y)
        ui.unit = mkLabel(dash, "km/h", F.z12, C.dim, nil)
        alignTC(ui.unit, CX, UNIT_Y)

        -- ⑧ 功率读数（前缀 回收 / 数值 / 单位 kW）
        ui.pwrPre = mkLabel(dash, "回收", F.z12, mix(C.green, C.text, 0.15), nil)
        alignTL(ui.pwrPre, PWR_PRE_X, PWR_U_Y)
        lvgl.obj_set_hidden(ui.pwrPre, true)
        ui.pwrNum = mkLabel(dash, "--", F.z22, C.dim, nil)
        alignTR(ui.pwrNum, PWR_NUM_R, PWR_Y)
        ui.pwrUnit = mkLabel(dash, "kW", F.z12, C.dim, nil)
        alignTL(ui.pwrUnit, PWR_UNIT_X, PWR_U_Y)

        -- ⑨ 顶部连接状态（呼吸点 + 短文案）
        ui.dot = mkBox(dash, 138, DOT_Y, 5, 5, 3, C.green)
        ui.sta = mkLabel(dash, "在线", F.z12, C.staOnTxt, nil)
        alignTC(ui.sta, CX, STA_Y)

        lvgl.obj_set_hidden(dash, true)
        applyStatusVisual()
    end

    --------------------------------------------------------
    -- 渲染：缓存重置 / 粒子隐藏 / 离线静态帧 / 功率读数
    --------------------------------------------------------
    local function hideParticles()
        for i = 1, #parts do
            local p = parts[i]
            if not p.hidden then
                lvgl.obj_set_hidden(p.obj, true)
                p.hidden = true
            end
            p.active = false
        end
        g.pAcc = 0
    end

    local function resetRC()
        for k in pairs(rc) do
            rc[k] = nil
        end
        g.lastDotOpa = -1
    end

    local uiTick -- 前向声明（dashShow / dashClear 会立即渲染一帧）

    -- 刻度 LED：只在“点亮集合 / 颜色分级”变化时改色
    local function renderTickLeds(litV, tier, boost, booting, stale)
        for i = 1, #ui.ticks do
            local td = TICK_DEFS[i]
            local col
            if stale then
                col = mix(C.track, C.dim, 0.24)
            else
                local lit = (td.v <= litV + 0.35) and (td.v > 0 or litV > 0.8 or booting)
                if lit then
                    if td.red then
                        col = C.red
                    elseif boost and not booting then
                        col = C.boost
                    else
                        col = tier
                    end
                else
                    if td.red then
                        col = mix(C.red, C.bg, 0.55)
                    else
                        col = mix(C.track, C.dim, 0.16)
                    end
                end
            end
            local key = "tickC" .. i
            if rc[key] ~= col then
                setLedColor(ui.ticks[i], col)
                rc[key] = col
            end
        end
    end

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
        -- 功率弧：底弧压暗，隐藏填充弧与引导珠
        lvgl.obj_set_style_local_line_color(ui.pwrTrk, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
            lvgl.color_hex(C.trackDim))
        lvgl.obj_set_hidden(ui.pwrD, true)
        lvgl.obj_set_hidden(ui.pwrR, true)
        lvgl.obj_set_hidden(ui.pwrTipD, true)
        lvgl.obj_set_hidden(ui.pwrTipR, true)
        setBgColor(ui.pwrZero, mix(C.track, C.dim, 0.18))
        -- 刻度 LED 全部压暗；隐藏心跳/速度引导珠/粒子
        renderTickLeds(0, C.dim, false, false, true)
        lvgl.obj_set_hidden(ui.hb, true)
        lvgl.obj_set_hidden(ui.tip, true)
        hideParticles()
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

    -- 功率弧（原生 arc）与两端引导 LED：
    --   驱动: 指示段 [a0→90°] 向 58° 收窄；回收: [90°→a1] 向 122° 展开
    local function updatePowerArc(booting, bootK)
        local driveP, regenP = 0, 0
        if booting then
            driveP, regenP = bootK, bootK
        else
            local w = math.floor(g.pw + 0.5)
            if w > 5 then
                driveP = clamp(w / PWR_D, 0, 1)
            elseif w < -5 then
                regenP = clamp(-w / PWR_R, 0, 1)
            end
        end

        -- 驱动弧
        local dActive = driveP > 0.01
        if dActive then
            local a0 = math.floor(PWR_MID - PWR_HALF * driveP + 0.5)
            if a0 >= PWR_MID then
                dActive = false
            else
                if rc.pwrD0 ~= a0 then
                    lvgl.arc_set_angles(ui.pwrD, a0, PWR_MID)
                    rc.pwrD0 = a0
                end
                setHidden(ui.pwrD, "pwrDHide", false)
                local tx, ty = polar(R, a0)
                local ix = math.floor(tx - PTIP_LED / 2 + 0.5)
                local iy = math.floor(ty - PTIP_LED / 2 + 0.5)
                if rc.pwrTipDX ~= ix or rc.pwrTipDY ~= iy then
                    lvgl.obj_set_pos(ui.pwrTipD, ix, iy)
                    rc.pwrTipDX, rc.pwrTipDY = ix, iy
                end
                setHidden(ui.pwrTipD, "pwrTipDHide", false)
            end
        end
        if not dActive then
            setHidden(ui.pwrD, "pwrDHide", true)
            setHidden(ui.pwrTipD, "pwrTipDHide", true)
        end

        -- 回收弧
        local rActive = regenP > 0.01
        if rActive then
            local a1 = math.floor(PWR_MID + PWR_HALF * regenP + 0.5)
            if a1 <= PWR_MID then
                rActive = false
            else
                if rc.pwrR1 ~= a1 then
                    lvgl.arc_set_angles(ui.pwrR, PWR_MID, a1)
                    rc.pwrR1 = a1
                end
                setHidden(ui.pwrR, "pwrRHide", false)
                local tx, ty = polar(R, a1)
                local ix = math.floor(tx - PTIP_LED / 2 + 0.5)
                local iy = math.floor(ty - PTIP_LED / 2 + 0.5)
                if rc.pwrTipRX ~= ix or rc.pwrTipRY ~= iy then
                    lvgl.obj_set_pos(ui.pwrTipR, ix, iy)
                    rc.pwrTipRX, rc.pwrTipRY = ix, iy
                end
                setHidden(ui.pwrTipR, "pwrTipRHide", false)
            end
        end
        if not rActive then
            setHidden(ui.pwrR, "pwrRHide", true)
            setHidden(ui.pwrTipR, "pwrTipRHide", true)
        end
    end

    --------------------------------------------------------
    -- 速度线粒子：10 个轻量小方块（只在显示期间移动）
    --------------------------------------------------------
    local function spawnParticle(mode, k)
        local idx = nil
        for i = 1, #parts do
            if not parts[i].active then
                idx = i
                break
            end
        end
        if idx == nil then
            return
        end
        local p = parts[idx]
        local side = (math.random() < 0.5) and -1 or 1
        local y = CY - 48 + math.random() * 96
        if mode == 2 then
            local r = 64 + math.random() * 24
            p.x = CX + side * r
            p.y = y
            p.vx = -side * (200 + 240 * math.random())
            p.vy = (CY - y) * 0.6
            p.life = 0.24 + 0.22 * math.random()
        else
            p.x = CX + side * (28 + math.random() * 28)
            p.y = y
            p.vx = side * (170 + 520 * k) * (0.75 + 0.50 * math.random())
            p.vy = (math.random() - 0.5) * 70 * (0.3 + k)
            p.life = 0.22 + 0.24 * math.random()
        end
        p.mode = mode
        p.age = 0
        p.active = true
        p.px, p.py = nil, nil
    end

    local function stepParticles(dt, mode, k, booting)
        if booting then
            for i = 1, #parts do
                if parts[i].active then
                    hideParticles()
                    break
                end
            end
            return
        end
        if dt > 0 and (mode == 1 or mode == 2) then
            local rate
            if mode == 2 then
                rate = 16 + 16 * math.min(math.abs(g.pwT), 5000) / 1000
            else
                rate = 12 + 14 * k
            end
            if rate > 28 then
                rate = 28
            end
            g.pAcc = g.pAcc + rate * dt
            while g.pAcc >= 1 do
                g.pAcc = g.pAcc - 1
                spawnParticle(mode, k)
            end
        end
        for i = 1, #parts do
            local p = parts[i]
            if p.active then
                p.age = p.age + dt
                p.x = p.x + p.vx * dt
                p.y = p.y + p.vy * dt
                local killed = (p.age >= p.life)
                if not killed then
                    local dx, dy = p.x - CX, p.y - CY
                    local d2 = dx * dx + dy * dy
                    if p.mode == 2 then
                        killed = d2 < 20 * 20
                    else
                        local v = 1 + 0.5 * dt
                        p.vx, p.vy = p.vx * v, p.vy * v
                        killed = d2 > 112 * 112
                    end
                end
                if killed then
                    p.active = false
                    if not p.hidden then
                        lvgl.obj_set_hidden(p.obj, true)
                        p.hidden = true
                    end
                else
                    local px = math.floor(p.x - p.w / 2 + 0.5)
                    local py = math.floor(p.y - p.h / 2 + 0.5)
                    if p.hidden then
                        lvgl.obj_set_pos(p.obj, px, py)
                        lvgl.obj_set_hidden(p.obj, false)
                        p.hidden = false
                    elseif px ~= p.px or py ~= p.py then
                        lvgl.obj_set_pos(p.obj, px, py)
                    end
                    p.px, p.py = px, py
                    local col
                    if p.mode == 2 then
                        col = C.green
                    elseif g.boost then
                        col = C.boost
                    else
                        col = C.spark
                    end
                    if p.col ~= col then
                        setBgColor(p.obj, col)
                        p.col = col
                    end
                end
            end
        end
    end

    --------------------------------------------------------
    -- 每帧：状态点 + 读数缓动 + 弧/辉光 + LED + 粒子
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
        if rc.pwrTrkCol ~= C.track then
            lvgl.obj_set_style_local_line_color(ui.pwrTrk, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
                lvgl.color_hex(C.track))
            rc.pwrTrkCol = C.track
        end
        local zeroCol = mix(C.track, C.dim, 0.46)
        if rc.zeroCol ~= zeroCol then
            setBgColor(ui.pwrZero, zeroCol)
            rc.zeroCol = zeroCol
        end
        setHidden(ui.rl, "rlHide", false)

        local arcHide = (pct <= 0)
        setHidden(ui.arc, "arcHide", arcHide)
        if arcHide then
            if rc.arcVal ~= 0 then
                lvgl.arc_set_value(ui.arc, 0)
                rc.arcVal = 0
            end
        elseif rc.arcVal ~= pct then
            lvgl.arc_set_value(ui.arc, pct)
            rc.arcVal = pct
        end
        local progCol = booting and C.accent or tier
        if rc.arcCol ~= progCol then
            lvgl.obj_set_style_local_line_color(ui.arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
                lvgl.color_hex(progCol))
            rc.arcCol = progCol
        end

        -- 辉光：booting 冰青 / Boost 紫红 / 常规按速度分级（分档透明度，避免逐帧改样式）
        local gCol, gStrength
        if booting then
            gCol = C.accent
            gStrength = 0.65
        elseif g.boost and g.spd > 0.8 then
            gCol = C.boost
            gStrength = 0.30 + 0.50 * k + 0.38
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
                local opa = math.floor(GLOWS[i].opa * gStrength / 8 + 0.5) * 8
                if opa > 255 then
                    opa = 255
                elseif opa < 0 then
                    opa = 0
                end
                local keyO = "glowO" .. i
                if rc[keyO] ~= opa then
                    lvgl.obj_set_style_local_line_opa(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, opa)
                    rc[keyO] = opa
                end
            end
        end

        ----------------------------------------------------
        -- ③ 功率读数（驱动橙 / 回收绿 / 零值灰）
        ----------------------------------------------------
        renderPower(booting)

        ----------------------------------------------------
        -- ④ 功率弧（原生 arc）+ 两端引导 LED
        ----------------------------------------------------
        updatePowerArc(booting, bootK)

        ----------------------------------------------------
        -- ⑤ 周围刻度 LED + 速度引导珠 + 零速心跳 LED
        ----------------------------------------------------
        renderTickLeds(booting and (bootK * SPD_MAX) or g.spd, tier, g.boost, booting, false)

        -- 速度引导珠（LED）
        if pct > 0 then
            local deg = booting and (A0 + SWEEP * bootK) or (A0 + SWEEP * clamp(g.spd / SPD_MAX, 0, 1))
            local q = math.floor(deg + 0.5)
            if rc.tipDeg ~= q then
                local tx, ty = polar(R, q)
                placeLed(ui.tip, tx, ty, TIP_LED)
                rc.tipDeg = q
            end
            setHidden(ui.tip, "tipHide", false)
            local tcol = (g.boost and not booting) and C.boost or progCol
            tcol = mix(tcol, 0xffffff, 0.35)
            if rc.tipCol ~= tcol then
                setLedColor(ui.tip, tcol)
                rc.tipCol = tcol
            end
        else
            setHidden(ui.tip, "tipHide", true)
            rc.tipDeg = nil
        end

        -- 零速心跳：起点 LED 呼吸（亮度分 12 档，仅变化时调用）
        if not booting and g.spd <= 0.8 then
            setHidden(ui.hb, "hbHide", false)
            local pulse = 0.5 + 0.5 * math.sin(g.fxT * 3.4)
            local dimK = g.locked and 0.72 or 1
            local bright = math.floor(((80 + 175 * pulse) * dimK) / 16 + 0.5) * 16
            if bright < 80 then
                bright = 80
            elseif bright > 255 then
                bright = 255
            end
            if rc.hbB ~= bright then
                lvgl.led_set_bright(ui.hb, bright)
                rc.hbB = bright
            end
        else
            setHidden(ui.hb, "hbHide", true)
        end

        ----------------------------------------------------
        -- ⑥ 速度线粒子（10 个轻量方块）
        ----------------------------------------------------
        local regen = (g.pw < -150) and (g.spd > 1.2)
        local mode = 0
        if not booting then
            if regen then
                mode = 2
            elseif g.spd > 1.5 then
                mode = 1
            end
        end
        stepParticles(dt, mode, clamp(g.spd / 70, 0, 1), booting)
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
            hideParticles()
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
                hideParticles()
            end
        elseif locked ~= g.locked then
            g.locked = locked
            if not locked and g.bootMs <= 0 then
                -- 解锁 → 点火扫表自检（0.68s：弧 0→满→0 / 88 / 自检）
                g.bootMs = BOOT_MS
                hideParticles()
            end
        end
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
        hideParticles()
        resetRC()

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
