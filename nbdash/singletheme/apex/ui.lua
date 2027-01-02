------------------------------------------------------------
-- nbdash · APEX 竞速舱（singletheme/apex 单主题工程 ui.lua）
--
--   由 multitheme/thm_apex.lua 抽离而来：不再有主题管理器、主题表和热切换，
--   直接作为本工程的 ui.lua 暴露全局 UI 接口：
--     setSta / setCfgSta / refreshCfg / configShow / cfgVisible /
--     dashShow / dashVisible / updateDash / dashClear / uiTick /
--     uiImageInfo / uiImagePath / uiImageSave / uiImageReset /
--     uiThemeGet / uiThemeApply / uiThemeReset /
--     uiPreviewStart / uiPreviewStop / uiPreviewStatus / uiPreviewActive
--
--   保留「一键预览」：临时创建一个预览实例播放 thm_demo 虚拟时间轴（默认 34s），
--   预览期间隐藏常驻实例根容器（只绘制预览控件树），结束/停止后销毁预览实例并恢复
--   常驻实例的页面、状态与最新遥测。
--
--   性能优化（相对 thm_apex.lua 的改动，详见 README.md「性能优化」）：
--     1. 重区域节拍化：182×182 速度弧区的弧值 / 辉光弧 / 粒子画布统一按约 22Hz
--        节拍更新（BIG_DT=0.04s），小控件（数字/功率条/电量等）仍随 30ms 主循环按需更新；
--     2. 粒子光晕从 canvas 宽折线（≤17 笔 22px 粗线/帧）改为 1 个原生 arc（boost 时显示）；
--     3. 待机心跳从整块 canvas 9Hz 重绘改为 8×8 原生圆点按透明度量化呼吸，
--        静止时几乎不再失效 182×182 大区域；
--     4. canvas 只在有粒子 / 刻度变化 / 显式重绘时清屏重绘；
--     5. 粒子改用预分配对象池 + 交换删除，零逐帧表分配；刻度几何与衍生色预计算；
--        颜色转换缓存、lvgl/math 热路径函数局部化；
--     6. 电量 8 段只刷新颜色变化的段；文本/颜色/样式全部「变化才调 LVGL」；
--     7. 预览期间隐藏常驻实例根容器，避免两套控件树叠加绘制；预览实例不创建补间模板；
--     8. 不透明容器入场只做位移不做全屏透明度级联，减少全屏 alpha 混合。
------------------------------------------------------------
ui = ui or {}

-- thm_demo 仅在首次「一键预览」时加载(离线演示入口 previews/main.lua 自行 require)
local DEMO = nil
local function loadDemo()
    if DEMO == nil then
        DEMO = require "thm_demo"
    end
    return DEMO
end

------------------------------------------------------------
-- 热路径函数局部化（避免每帧全局表查找）
------------------------------------------------------------
local LV = lvgl
local color_hex = LV.color_hex
local floor, ceil, abs, min, max = math.floor, math.ceil, math.abs, math.min, math.max
local sin, cos, exp, rad = math.sin, math.cos, math.exp, math.rad
local random = math.random
local fmt = string.format

local MAIN_PART = LV.OBJ_PART_MAIN
local LABEL_PART = LV.LABEL_PART_MAIN
local ARC_BG = LV.ARC_PART_BG
local ARC_IND = LV.ARC_PART_INDIC
local ST_DEF = LV.STATE_DEFAULT
local OPA_TRANSP = LV.OPA_TRANSP
local ALIGN_IN_TOP_LEFT = LV.ALIGN_IN_TOP_LEFT
local ALIGN_IN_TOP_MID = LV.ALIGN_IN_TOP_MID
local ALIGN_CENTER = LV.ALIGN_CENTER
local ALIGN_OUT_RIGHT_TOP = LV.ALIGN_OUT_RIGHT_TOP
local ALIGN_OUT_RIGHT_BOTTOM = LV.ALIGN_OUT_RIGHT_BOTTOM
local ALIGN_OUT_BOTTOM_MID = LV.ALIGN_OUT_BOTTOM_MID

local function noop() end

-- 颜色缓存: RGB888 → lvgl.color_hex 结果, 主题色/衍生色重复使用
local colorCache = {}
local function col(v)
    local c = colorCache[v]
    if c == nil then
        c = color_hex(v)
        colorCache[v] = c
    end
    return c
end

local function setColor(o, c)
    LV.obj_set_style_local_text_color(o, LABEL_PART, ST_DEF, col(c))
end

local function setBgColor(o, c)
    LV.obj_set_style_local_bg_color(o, MAIN_PART, ST_DEF, col(c))
end

local function setFont(o, f)
    LV.obj_set_style_local_text_font(o, LABEL_PART, ST_DEF, f)
end

local F = {
    z12 = LV.font_get("opposans_m_12"),
    z16 = LV.font_get("opposans_m_16"),
    z22 = LV.font_get("opposans_m_22"),
}
F.jbm56 = LV.font_load("/luadb/JBM56.bin") or F.z22

------------------------------------------------------------
-- 配色 / 字体 / 自定义图片清单
--   默认配色见 THEME_DEFAULT; 网页「个性化」保存后写入根目录 /ui_theme.json,
--   启动加载时覆盖 C 中对应项(掉电保持)
------------------------------------------------------------
local UI_THEME_FILE = "/ui_theme.json"     -- 自定义配色(可写根目录, 非 /luadb)
local UI_IMG_MANIFEST = "/ui_images.json"  -- 自定义图片清单(文件名/序号, 避免 LVGL 图片缓存命中旧文件)

local THEME_KEYS = { "bg", "panel", "track", "text", "dim", "accent", "amber",
    "green", "orange", "red", "stale", "spark", "sparkBoost" }
local THEME_DEFAULT = {
    bg = 0x0b1015,
    panel = 0x151e27,
    track = 0x1e2a35,
    text = 0xe8f1f6,
    dim = 0x74848f,
    accent = 0x00c896,
    amber = 0xf5a623,
    green = 0x36c26e, -- 动能回收(回充, 绿色=省电)
    orange = 0xff9f43, -- 驱动(放电, 橙色=耗电)
    red = 0xe0555a,
    stale = 0x3c4a57, -- 离线/锁车时的灰
    spark = 0xc6f5e6, -- 速度线粒子
    sparkBoost = 0xff4bd8 -- 粒子/光晕: 加速中或功率 > 2000W 时转紫红
}
local C = {}
for k, v in pairs(THEME_DEFAULT) do
    C[k] = v
end

local function parseColor(v)
    if type(v) == "number" then
        v = floor(v)
        if v >= 0 and v <= 0xffffff then
            return v
        end
    elseif type(v) == "string" then
        local h = v:match("^#?(%x%x%x%x%x%x)$")
        if h then
            return tonumber(h, 16)
        end
    end
    return nil
end

-- 两色线性混合(t=0 → a, t=1 → b), 用于衍生色(刻度灰/红线暗底/告警亮度)
local function mixColor(a, b, t)
    local ar, ag, ab = floor(a / 65536) % 256, floor(a / 256) % 256, a % 256
    local br, bg, bb = floor(b / 65536) % 256, floor(b / 256) % 256, b % 256
    local r = floor(ar + (br - ar) * t + 0.5)
    local g = floor(ag + (bg - ag) * t + 0.5)
    local bl = floor(ab + (bb - ab) * t + 0.5)
    if r < 0 then r = 0 elseif r > 255 then r = 255 end
    if g < 0 then g = 0 elseif g > 255 then g = 255 end
    if bl < 0 then bl = 0 elseif bl > 255 then bl = 255 end
    return r * 65536 + g * 256 + bl
end

local function fileExists(p)
    return (io and io.exists) and io.exists(p) and true or false
end

-- 启动加载: 根目录 /ui_theme.json → 覆盖默认配色
local function loadThemeFromFile()
    if not (io and io.readFile and fileExists(UI_THEME_FILE) and json and json.decode) then
        return
    end
    local ok, s = pcall(io.readFile, UI_THEME_FILE)
    if not ok or type(s) ~= "string" or #s == 0 then
        return
    end
    local ok2, t = pcall(json.decode, s)
    if not ok2 or type(t) ~= "table" then
        log.warn("nbdash", "主题文件解析失败, 使用默认配色")
        return
    end
    for k, v in pairs(t) do
        if THEME_DEFAULT[k] ~= nil then
            local c = parseColor(v)
            if c then
                C[k] = c
            end
        end
    end
    log.info("nbdash", "已加载自定义配色", UI_THEME_FILE)
end

-- 启动加载: 根目录 /ui_images.json → 当前自定义车模/背景图路径
local manifest = { car = nil, bg = nil, seq = 0 }
local function loadManifest()
    if not (io and io.readFile and fileExists(UI_IMG_MANIFEST) and json and json.decode) then
        return
    end
    local ok, s = pcall(io.readFile, UI_IMG_MANIFEST)
    if not ok or type(s) ~= "string" or #s == 0 then
        return
    end
    local ok2, t = pcall(json.decode, s)
    if not ok2 or type(t) ~= "table" then
        log.warn("nbdash", "图片清单解析失败, 使用默认图片")
        return
    end
    local seq = tonumber(t.seq) or 0
    if seq < 0 or seq > 100000000 then
        seq = 0
    end
    manifest.seq = floor(seq)
    for _, kind in ipairs({ "car", "bg" }) do
        local p = t[kind]
        if type(p) == "string" and p:match("^/ui_" .. kind .. "_%d+%.png$") and fileExists(p) then
            manifest[kind] = p
        end
    end
    if manifest.car or manifest.bg then
        log.info("nbdash", "已加载自定义图片", manifest.car or "-", manifest.bg or "-")
    end
end

local function saveManifest()
    if not (io and io.writeFile and json and json.encode) then
        return false
    end
    local ok, r = pcall(io.writeFile, UI_IMG_MANIFEST, json.encode({
        car = manifest.car, bg = manifest.bg, seq = manifest.seq
    }))
    return ok and r and true or false
end

loadThemeFromFile()
loadManifest()

------------------------------------------------------------
-- 尺寸常量(集中在此便于微调; 与 preview/preview.html 同一套坐标)
------------------------------------------------------------
-- 中央速度主弧: 圆心(CX,CY) 外半径 R_OUT, 环宽 RING_W, 170°→10°(扫过 200°)
local CXC, CYC = 160, 113
local R_OUT, RING_W = 91, 12
local ARC_SZ = R_OUT * 2                         -- 182
local ARC_X, ARC_Y = CXC - R_OUT, CYC - R_OUT    -- 69, 22
local ARC_MID = R_OUT - RING_W / 2               -- 85 环线中心半径
local A0, A_END = 170, 10                        -- 起止角(0°=3 点方向, 顺时针)
local A_SWEEP = 200
local RED_START = 325                            -- 62km/h 对应角度(红线区起点)
local SPD_MAX = 80                               -- 弧量程 km/h
local REDLINE = 62                               -- 高速红线 / 数字闪烁阈值
local BLINK_HZ = 3.5
local ALARM_BAT = 20                             -- 低电量告警阈值 %
local POWER_MAX = 3000                           -- 功率条单侧满量程 W
local ACCEL_BOOST = 2.5                          -- 加速度阈值 km/h/s(粒子转紫红+光晕)
local POWER_BOOST = 2000                         -- 功率阈值 W
local BOOT_MS = 680                              -- 点火扫表时长
local GEAR_FLASH = 0.32                          -- 换档反白闪烁时长(s)
local GLOW_W = 22                                -- 弧后辉光宽度(原生 arc, 替代 canvas 宽折线)

-- 节拍与粒子预算
local BIG_DT = 0.04                              -- 重区域(182×182)最小刷新间隔(s) → 约 22Hz
local MAX_PARTS = 24                             -- 并发粒子上限(原 38)
local SPAWN_CAP_MOVE = 44                        -- 行驶粒子生成率上限/s(原 70)
local SPAWN_CAP_REGEN = 40                       -- 回收粒子生成率上限/s(原 70)

-- 环内纵向(相对弧心)
local SPD_DY = -12                               -- JBM56 车速
local UNIT_DY = 22                               -- km/h
local STATE_DY = 40                              -- 行驶状态

-- 低频率布局坐标收进 L 表(减少模块级 local 数量, 规避 Lua 200 局部变量上限);
-- 高频坐标(SPD_DY/STATE_DY/PWR_TXT/PB_*)仍保留为局部量
local SEG_N = 8
local L = {
    -- 顶栏
    RAIL_Y = 20, RAIL_ACC_W = 46,
    DOT_X = 8, DOT_Y = 6, DOT_SZ = 8,
    STA_X = 21, STA_Y = 2,
    -- 左列: 电量 / 电压 / 电流
    BAT_CAP_Y = 28, BAT_BIG_X = 4, BAT_TOP = 36,
    SEG_X = 6, SEG_Y = 98, SEG_W = 5, SEG_H = 8, SEG_GAP = 2,
    VOLT_CAP_Y = 117, VOLT_VAL_Y = 131,
    CURR_CAP_Y = 156, CURR_VAL_Y = 170,
    -- 右列: 档位徽标 / 续航 / 里程 / 骑行
    GEAR_X = 266, GEAR_Y = 24, GEAR_SZ = 46,
    COL_R_CAP = 264, COL_R_VAL = 260,
    RANGE_CAP_Y = 96, RANGE_VAL_Y = 110,
    TRIP_CAP_Y = 144, TRIP_VAL_Y = 158,
    RIDE_CAP_Y = 192, RIDE_VAL_Y = 206,
}

-- 底栏: 功率(中心零点双向条 + 文字)
local PB_X, PB_Y, PB_W, PB_H = 62, 217, 96, 10
local PB_CX = PB_X + PB_W / 2                    -- 110
local PB_HALF = 46                               -- 单侧最大填充宽
local PWR_TXT_X, PWR_TXT_Y = 166, 211

-- 粒子/刻度画布 = 主弧外接方框(182 可被 14 整除 → 13 次写满)
local FX_W, FX_H, FX_X, FX_Y = ARC_SZ, ARC_SZ, ARC_X, ARC_Y
local FX_CX, FX_CY = CXC - FX_X, CYC - FX_Y      -- 画布内弧心 (91, 91)
local FILL_ROWS = 14
local FILL_CHUNKS = FX_H / FILL_ROWS

-- 待机心跳: 8×8 原生圆点(弧起点 170° 处), 替代整块 canvas 重绘
local HB_SZ = 8
local HB_BX = floor(FX_X + FX_CX + 85.5 * cos(rad(A0)) - HB_SZ / 2 + 0.5) -- 72
local HB_BY = floor(FX_Y + FX_CY + 85.5 * sin(rad(A0)) - HB_SZ / 2 + 0.5) -- 124

-- 锁车场景(左侧锁车环 + 小锁, 右侧车模)
local CAR_IMG = "/luadb/car.png"
local LOCK_IMG = "/luadb/lock.png"
local CAR_X, CAR_Y = 118, 24
local CAR_OFF_X = 330
local LOCK_CX, LOCK_CY, LOCK_R = 72, 112, 46     -- 锁车环圆心/半径(宽 8)
local LOCK_W, LOCK_H = 40, 52
local LOCK_ICON_X, LOCK_ICON_Y = LOCK_CX - LOCK_W / 2, LOCK_CY - LOCK_H / 2
local LOCK_TXT_Y = 166
local CAR_IN_MS, CAR_OUT_MS = 460, 380
local LOCK_FADE_MS, DASH_FADE_MS = 200, 170

------------------------------------------------------------
-- 基础辅助 / 配色分级
------------------------------------------------------------
local function clamp(v, lo, hi)
    if v < lo then
        return lo
    elseif v > hi then
        return hi
    end
    return v
end

local function speedColor(v)
    if v >= REDLINE then
        return C.red
    elseif v >= 45 then
        return C.amber
    end
    return C.accent
end

local function batteryColor(v)
    if v < ALARM_BAT then
        return C.red
    elseif v < 40 then
        return C.amber
    end
    return C.accent
end

local function fmtTime(sec)
    sec = floor(sec or 0)
    local m = floor(sec / 60)
    local h = floor(m / 60)
    if h > 0 then
        return fmt("%dh%02dm", h, m % 60)
    end
    return fmt("%dm", m)
end

-- 里程类数值: <100 保留 1 位小数, 否则取整(防右列溢出); 上限 999
local function fmtDist(v)
    v = tonumber(v) or 0
    if v > 999 then
        v = 999
    end
    if v >= 100 then
        return fmt("%d", floor(v + 0.5))
    end
    return fmt("%.1f", v)
end

-- 衍生色(随主题/底色联动): 预计算, 绘制时不再每帧混合
local COL_TICK_DIM, COL_TICK_RED, COL_REDLINE, COL_PB_TICK
local function refreshDerivedColors()
    COL_TICK_DIM = mixColor(C.dim, C.bg, 0.52)
    COL_TICK_RED = mixColor(C.red, C.bg, 0.50)
    COL_REDLINE = mixColor(C.red, C.track, 0.42)
    COL_PB_TICK = mixColor(C.dim, C.track, 0.35)
end
refreshDerivedColors()

------------------------------------------------------------
-- 通用控件工厂(模块级, 减少每实例闭包)
------------------------------------------------------------
-- 圆角纯色块(无边框/无内边距)
local function mkBox(parent, x, y, w, h, r, color)
    local o = LV.obj_create(parent, nil)
    LV.obj_set_size(o, w, h)
    LV.obj_set_pos(o, x, y)
    LV.obj_set_style_local_radius(o, MAIN_PART, ST_DEF, r)
    LV.obj_set_style_local_bg_color(o, MAIN_PART, ST_DEF, col(color))
    LV.obj_set_style_local_bg_opa(o, MAIN_PART, ST_DEF, 255)
    LV.obj_set_style_local_border_width(o, MAIN_PART, ST_DEF, 0)
    LV.obj_set_style_local_pad_all(o, MAIN_PART, ST_DEF, 0)
    return o
end

-- 文本 label(align 为空时只创建不定位)
local function mkLabel(parent, txt, font, color, align, x, y)
    local o = LV.label_create(parent, nil)
    LV.label_set_text(o, txt)
    setFont(o, font)
    setColor(o, color)
    if align then
        LV.obj_align(o, parent, align, x or 0, y or 0)
    end
    return o
end

-- 弧: 显式设置 BG/INDIC 两部分的 line 样式
--   bgOpa=0 时背景弧不绘制(只用指示弧); indOpa=0 时指示弧不绘制
local function mkArc(parent, x, y, size, w, bgStart, bgEnd,
                     bgCol, bgOpa, indCol, indOpa, bgRound, indRound)
    local a = LV.arc_create(parent, nil)
    LV.obj_set_size(a, size, size)
    LV.obj_set_pos(a, x, y)
    LV.arc_set_bg_angles(a, bgStart, bgEnd)
    LV.obj_set_style_local_bg_opa(a, ARC_BG, ST_DEF, OPA_TRANSP)
    LV.obj_set_style_local_border_width(a, ARC_BG, ST_DEF, 0)
    LV.obj_set_style_local_line_width(a, ARC_BG, ST_DEF, w)
    LV.obj_set_style_local_line_color(a, ARC_BG, ST_DEF, col(bgCol))
    LV.obj_set_style_local_line_opa(a, ARC_BG, ST_DEF, bgOpa)
    LV.obj_set_style_local_line_rounded(a, ARC_BG, ST_DEF, bgRound)
    LV.obj_set_style_local_line_width(a, ARC_IND, ST_DEF, w)
    LV.obj_set_style_local_line_color(a, ARC_IND, ST_DEF, col(indCol))
    LV.obj_set_style_local_line_opa(a, ARC_IND, ST_DEF, indOpa)
    LV.obj_set_style_local_line_rounded(a, ARC_IND, ST_DEF, indRound)
    return a
end

-- 整段着色的实心弧(BG 隐藏, INDIC=100 覆盖整段)
local function mkSolidArc(parent, x, y, size, w, bgStart, bgEnd, color, rounded)
    local a = mkArc(parent, x, y, size, w, bgStart, bgEnd, color, 0, color, 255, false, rounded)
    LV.arc_set_range(a, 0, 100)
    LV.arc_set_value(a, 100)
    return a
end

------------------------------------------------------------
-- FX 画布绘制辅助(模块级; pts/dsc 复用)
------------------------------------------------------------
local CF_TRUE_COLOR = 4
local pts = { { 0, 0 }, { 0, 0 } }
-- draw_line_dsc_t 内存未清零, 所有字段必须显式赋值
local dsc = LV.draw_line_dsc_t()
dsc.dash_width = 0
dsc.dash_gap = 0
dsc.blend_mode = 0
dsc.round_start = 0
dsc.round_end = 0
dsc.raw_end = 0
dsc.color = col(C.spark)

-- 坐标已由调用方取整; 颜色传 RGB888
local function drawLine(cv, x1, y1, x2, y2, w, opa, color)
    local op = floor(opa + 0.5)
    if op < 6 then
        return
    end
    if op > 255 then
        op = 255
    end
    local p1, p2 = pts[1], pts[2]
    p1[1], p1[2] = x1, y1
    p2[1], p2[2] = x2, y2
    dsc.color = col(color)
    dsc.width = w
    dsc.opa = op
    LV.canvas_draw_line(cv, pts, 2, dsc)
end

local function probeOnce(buf, cv)
    buf:clear(0)
    dsc.color = col(C.bg)
    dsc.width = 1
    dsc.opa = 255
    pts[1][1], pts[1][2] = 0, 0
    pts[2][1], pts[2][2] = 3, 0
    LV.canvas_draw_line(cv, pts, 2, dsc)
    return buf:toStr(0, 2)
end

-- 让 LVGL 自己把"页面底色"画进画布, 再把写下的两个字节原样读回来:
-- 不用猜 RGB565 字节序, 也不受 LV_COLOR_16_SWAP 影响; 失败退回按 color_hex 拼。
local function probePattern(buf, cv)
    local ok, s = pcall(probeOnce, buf, cv)
    if ok and type(s) == "string" and #s == 2 and s ~= "\0\0" then
        return s
    end
    log.warn("nbdash", "画布底色取样失败, 退回按 color_hex 拼")
    local c = color_hex(C.bg)
    return string.char(c % 256, floor(c / 256) % 256)
end

-- 刻度几何(预计算并取整): 每 5km/h 一根, 整十加粗加长; >=62 为红线区
local TICK_N = 0
local TICK_X1, TICK_Y1, TICK_X2, TICK_Y2 = {}, {}, {}, {}
local TICK_W, TICK_V, TICK_RED = {}, {}, {}
do
    for v = 0, SPD_MAX, 5 do
        local a = rad(A0 + A_SWEEP * v / SPD_MAX)
        local ca, sa = cos(a), sin(a)
        local r0 = (v % 10 == 0) and 63 or 67
        TICK_N = TICK_N + 1
        TICK_X1[TICK_N] = floor(FX_CX + r0 * ca + 0.5)
        TICK_Y1[TICK_N] = floor(FX_CY + r0 * sa + 0.5)
        TICK_X2[TICK_N] = floor(FX_CX + 72 * ca + 0.5)
        TICK_Y2[TICK_N] = floor(FX_CY + 72 * sa + 0.5)
        TICK_W[TICK_N] = (v % 10 == 0) and 2 or 1
        TICK_V[TICK_N] = v
        TICK_RED[TICK_N] = (v >= REDLINE)
    end
end

local function canvasTicks(cv, litV, tier)
    local dimC, redC = COL_TICK_DIM, COL_TICK_RED
    local redColor = C.red
    for i = 1, TICK_N do
        local v = TICK_V[i]
        local isRed = TICK_RED[i]
        local c, opa = dimC, 255
        if isRed then
            c = redC
        end
        if v > 0 and v <= litV then
            c = isRed and redColor or tier
            opa = 245
        end
        drawLine(cv, TICK_X1[i], TICK_Y1[i], TICK_X2[i], TICK_Y2[i], TICK_W[i], opa, c)
    end
end

-- 首次配置引导页二维码(组件缺失时静默跳过)
local function mkQR(parent, x, y, text)
    if not LV.qrcode_create then
        return nil
    end
    local ok, q = pcall(LV.qrcode_create, parent, 100, 0xe8f1f6, 0x0b1015)
    if not ok or not q then
        log.warn("nbdash", "二维码组件不可用")
        return nil
    end
    if not pcall(LV.qrcode_update, q, text) then
        log.warn("nbdash", "二维码内容生成失败:", text)
        return nil
    end
    LV.obj_align(q, parent, ALIGN_IN_TOP_LEFT, x, y)
    return q
end

------------------------------------------------------------
-- 活跃实例表(配色/图片深改时同步当前实例与预览实例)
------------------------------------------------------------
local liveInstances = setmetatable({}, { __mode = "k" })

local function applyAllColors()
    for inst in pairs(liveInstances) do
        if inst.alive and inst.applyColors then
            local ok, err = pcall(inst.applyColors)
            if not ok then
                log.warn("nbdash", "刷新配色失败", tostring(err))
            end
        end
    end
end

------------------------------------------------------------
-- 实例工厂
------------------------------------------------------------
local function newInstance()
    local ui = { elems = {} }
    local alive = true
    local animList = {}
    -- 瞬时模式(预览演示/预览结束恢复现场): 跳过入场滑动与场景补间，场景直接切换
    local instant = false

    -- 主题相关控件登记(网页改配色时无需重建 UI, 直接改样式)
    local skin = { dim = {}, panel = {}, track = {}, barbg = {}, bg = {}, cfg = {} }
    local function skinAdd(list, o)
        list[#list + 1] = o
        return o
    end

    --------------------------------------------------------
    -- 运行期状态(目标值由 updateDash 写, 显示值由 uiTick 缓动)
    --------------------------------------------------------
    local g = {
        on = false, -- 仪表盘可见
        stale = false,
        -- 目标值 / 平滑显示值
        spdT = 0, spd = 0,
        pwT = 0, pw = 0,
        batT = 0, bat = 0, batValid = false,
        prevSpd = 0, accel = 0, boost = false,
        locked = false,
        blinkT = 0,
        at = 0, fxT = 0, -- 运行时钟(告警/呼吸/光晕相位)
        bootMs = 0, -- 点火扫表剩余毫秒
        gearFlash = 0, gearTxt = nil,
        -- 顶栏
        staTxt = "", staArg = nil, staOk = false,
        -- 配置页状态行
        cfgStaTxt = nil, cfgStaColor = nil,
        cfgStaAppliedTxt = nil, cfgStaAppliedCol = nil, cfgStaOk = false,
        cfgSsidLast = nil, cfgPassLast = nil,
        -- 场景
        scene = "none", -- none / dash / lock
        sceneBusy = false,
        sceneTarget = nil, -- 场景补间目标("lock"/"dash")
        sceneDeadline = nil, -- 补间兜底截止时刻(mcu.ticks, uiTick 到点直接落位)
        sceneGen = 0, -- 场景代次: 新补间/取消时自增, 迟到的 sys.wait 任务据此退出
        lockKnown = false, -- 是否已经知道锁车状态(第一份遥测之后)
        carFirst = true, -- 下一份快照只同步状态, 不播动画
        lockT = 0,
        dashShown = false, -- 仪表层当前是否真正可见(锁车/过场补间期间为 false, 跳过绘制)
        -- 数据缓存
        lastInfo = nil,
        clearMsg = nil, clearColor = nil,
        -- 粒子 / 画布
        fxOn = false, bgOn = false,
        fxAcc = 0, fxStepAcc = 0, bigAcc = 0, fxRedraw = false,
        -- 渲染缓存(变化才调 LVGL)
        lastSpdV = -1, lastSpdColor = -1,
        lastArcV = -1, lastArcColor = -1, lastArcHide = nil,
        glowOn = false, lastGlowVal = -1, lastGlowOpa = -1,
        hbOn = false, lastHbOpa = -1,
        lastPwrSide = -2, lastPwrFillW = -1, lastPwrFillCol = -1,
        lastPwrTxt = "", lastPwrColor = -1,
        lastGearTxt = nil, lastGearCol = -1, lastGearStep = -1,
        lastStateTxt = "", lastStateCol = -1,
        lastBatBig = "", lastBatBigCol = -1, lastBatFullCol = -1,
        segCur = {},
        lastVoltTxt = nil, lastVoltCol = -1,
        lastCurTxt = nil, lastCurCol = -1,
        lastRangeTxt = nil, lastRangeUnitHide = nil, lastRangeCol = -1,
        lastTripTxt = nil, lastTripUnitHide = nil, lastTripCol = -1,
        lastRideTxt = nil, lastRideCol = -1,
        lastDotOpa = -1, lastLockOpa = -1,
        lastTickLit = -1,
        fillPat = nil, fillOK = false,
    }

    local function resetCache()
        g.lastSpdV, g.lastSpdColor = -1, -1
        g.lastArcV, g.lastArcColor, g.lastArcHide = -1, -1, nil
        g.glowOn, g.lastGlowVal, g.lastGlowOpa = false, -1, -1
        g.hbOn, g.lastHbOpa = false, -1
        g.lastPwrSide, g.lastPwrFillW, g.lastPwrFillCol = -2, -1, -1
        g.lastPwrTxt, g.lastPwrColor = "", -1
        g.lastGearTxt, g.lastGearCol, g.lastGearStep = nil, -1, -1
        g.lastStateTxt, g.lastStateCol = "", -1
        g.lastBatBig, g.lastBatBigCol, g.lastBatFullCol = "", -1, -1
        for i = 1, SEG_N do
            g.segCur[i] = nil
        end
        g.lastVoltTxt, g.lastVoltCol = nil, -1
        g.lastCurTxt, g.lastCurCol = nil, -1
        g.lastRangeTxt, g.lastRangeUnitHide, g.lastRangeCol = nil, nil, -1
        g.lastTripTxt, g.lastTripUnitHide, g.lastTripCol = nil, nil, -1
        g.lastRideTxt, g.lastRideCol = nil, -1
        g.lastTickLit = -1
        g.lastDotOpa = -1
        g.lastLockOpa = -1
    end

    --------------------------------------------------------
    -- 前向声明(实例内互相调用)
    --------------------------------------------------------
    local sceneSet, dashShow, configShow, refreshCfg
    local setSta, setCfgSta, applyBgMode
    local renderArc, renderPowerBar, renderGear, renderBattery
    local updateDash, dashClear, applyColors, tickStatus, updateHeartbeat, hideGlow
    local buildConfig, buildUI, applyImage, uiTick, carFx

    --------------------------------------------------------
    -- 粒子对象池: 预分配 MAX_PARTS 个表, 活跃区 pool[1..active]
    --   不再每帧 new table / table.remove(整体移动); 交换删除 O(1)
    --------------------------------------------------------
    local pool = {}
    for i = 1, MAX_PARTS do
        pool[i] = { x = 0, y = 0, vx = 0, vy = 0, age = 0, life = 0, a0 = 0, w = 2, mode = 1 }
    end
    local active = 0

    local function spawnStreak(mode, k)
        if active >= MAX_PARTS then
            return
        end
        active = active + 1
        local p = pool[active]
        local side = (random() < 0.5) and -1 or 1
        local y = FX_CY - 46 + random() * 84
        p.age = 0
        p.w = (random() < 0.28) and 3 or 2
        p.mode = mode
        if mode == 2 then
            -- 动能回收: 从外圈向弧心收束的绿色能量线
            local r = 62 + random() * 22
            local v = 180 + 220 * random()
            p.x = FX_CX + side * r
            p.y = y
            p.vx = -side * v
            p.vy = (FX_CY - y) * 0.6
            p.life = 0.24 + 0.26 * random()
            p.a0 = 150 + 100 * random()
        else
            -- 行驶: 自车速两侧向外掠出的速度线
            local x0 = FX_CX + side * (28 + random() * 22)
            local v = (150 + 560 * k) * (0.70 + 0.60 * random())
            p.x = x0
            p.y = y
            p.vx = side * v
            p.vy = (random() - 0.5) * 90 * (0.3 + k)
            p.life = 0.22 + 0.30 * random()
            p.a0 = 150 + 100 * random()
        end
    end

    local function stepStreaks(dt, mode, k, pw)
        if mode == 1 or mode == 2 then
            local rate
            if mode == 2 then
                local apw = abs(pw)
                if apw > POWER_MAX then
                    apw = POWER_MAX
                end
                rate = 16 + 24 * apw / 1000
                if rate > SPAWN_CAP_REGEN then
                    rate = SPAWN_CAP_REGEN
                end
            else
                rate = 8 + 36 * k
                if rate > SPAWN_CAP_MOVE then
                    rate = SPAWN_CAP_MOVE
                end
            end
            local acc = g.fxAcc + rate * dt
            while acc >= 1 do
                acc = acc - 1
                if active < MAX_PARTS then
                    spawnStreak(mode, k)
                else
                    acc = 0
                    break
                end
            end
            g.fxAcc = acc
        end
        local i = 1
        while i <= active do
            local p = pool[i]
            p.age = p.age + dt
            local dead = false
            if p.age >= p.life then
                dead = true
            else
                local m = 1 + ((p.mode == 2) and 0.25 or 0.55) * dt
                p.vx = p.vx * m
                p.vy = p.vy * m
                p.x = p.x + p.vx * dt
                p.y = p.y + p.vy * dt
                if p.x < -10 or p.x > FX_W + 10 or p.y < -10 or p.y > FX_H + 10 then
                    dead = true
                end
            end
            if dead then
                local last = active
                if i ~= last then
                    pool[i] = pool[last]
                    pool[last] = p
                end
                active = last - 1
            else
                i = i + 1
            end
        end
    end

    local function drawStreaks(cv, boost, k)
        local t1 = 0.04
        local t2 = 0.04 + 0.035 * k
        local cGreen, cBoost, cSpark = C.green, C.sparkBoost, C.spark
        for i = 1, active do
            local p = pool[i]
            local fade = p.age / 0.04
            if fade > 1 then
                fade = 1
            end
            local tail = (p.life - p.age) / (p.life * 0.5)
            if tail > 1 then
                tail = 1
            end
            local a = p.a0 * fade * tail
            if a > 10 then
                local ex = min(p.x, FX_W - p.x, p.y, FX_H - p.y) / 12
                if ex < 0 then
                    ex = 0
                elseif ex > 1 then
                    ex = 1
                end
                a = a * ex
                if a > 10 then
                    local c
                    if p.mode == 2 then
                        c = cGreen
                    elseif boost then
                        c = cBoost
                    else
                        c = cSpark
                    end
                    local tt = (p.mode == 2) and 0.04 or t2
                    local th = (p.mode == 2) and 0.02 or t1
                    local px, py = floor(p.x + 0.5), floor(p.y + 0.5)
                    local hx, hy = floor(p.x - p.vx * th + 0.5), floor(p.y - p.vy * th + 0.5)
                    if a > 90 then
                        drawLine(cv, floor(p.x - p.vx * tt + 0.5), floor(p.y - p.vy * tt + 0.5),
                            hx, hy, 1, a * 0.35, c) -- 尾段: 细淡
                    end
                    drawLine(cv, hx, hy, px, py, p.w, a, c) -- 头段: 粗亮
                end
            end
        end
    end

    local function clearCanvas()
        local buf = ui.buf
        if buf == nil then
            return
        end
        if g.fillOK then
            buf:seek(0)
            local pat = g.fillPat
            for _ = 1, FILL_CHUNKS do
                buf:write(pat)
            end
        else
            buf:clear(0)
        end
    end

    --------------------------------------------------------
    -- 补间模板: 常驻 lv_anim(回调只建一次, 反复复用, 避免 registry 泄漏)
    --------------------------------------------------------
    -- 入场横移(仅位移, 不做全屏 opacity 级联, 避免全屏 alpha 混合)
    local function mkSlider(obj)
        local tpl = LV.anim_create()
        animList[#animList + 1] = { tpl = tpl, var = obj }
        local st = { x0 = 0, x1 = 0 }
        LV.anim_set_var(tpl, obj)
        LV.anim_set_exec_cb(tpl, function(_, v)
            if not alive then return end
            local t = v / 1000
            LV.obj_set_pos(obj, floor(st.x0 + (st.x1 - st.x0) * t + 0.5), 0)
        end)
        return function(from, to, ms)
            if not alive then return end
            st.x0, st.x1 = from, to
            LV.obj_set_pos(obj, from, 0)
            LV.anim_set_values(tpl, 0, 1000)
            LV.anim_set_time(tpl, ms or 260)
            LV.anim_set_path_str(tpl, "ease_out")
            LV.anim_start(tpl)
        end
    end

    -- 通用"横移 + 透明度"补间: run(x0, x1, o0, o1, ms, path)
    local function mkTween(obj, y)
        local tpl = LV.anim_create()
        animList[#animList + 1] = { tpl = tpl, var = obj }
        local st = { x0 = 0, x1 = 0, o0 = 0, o1 = 0 }
        LV.anim_set_var(tpl, obj)
        LV.anim_set_exec_cb(tpl, function(_, v)
            if not alive then return end
            local t = v / 1000
            LV.obj_set_pos(obj, floor(st.x0 + (st.x1 - st.x0) * t + 0.5), y)
            LV.obj_set_style_local_opa_scale(obj, MAIN_PART, ST_DEF, floor(st.o0 + (st.o1 - st.o0) * t + 0.5))
        end)
        return function(x0, x1, o0, o1, ms, path)
            if not alive then return end
            st.x0, st.x1, st.o0, st.o1 = x0, x1, o0, o1
            LV.obj_set_pos(obj, x0, y)
            LV.obj_set_style_local_opa_scale(obj, MAIN_PART, ST_DEF, o0)
            LV.anim_set_values(tpl, 0, 1000)
            LV.anim_set_time(tpl, ms or 400)
            LV.anim_set_path_str(tpl, path or "ease_out")
            LV.anim_start(tpl)
        end
    end

    --------------------------------------------------------
    -- 自定义背景图模式
    --   背景图生效时: 面板/徽标底透明, 隐藏粒子画布/辉光/心跳(不透明位图会压住背景图);
    --   移除背景后恢复。
    --------------------------------------------------------
    applyBgMode = function()
        local on = (manifest.bg ~= nil) and (ui.bgImg ~= nil)
        g.bgOn = on
        local opa = on and OPA_TRANSP or 255
        local panels = skin.panel
        for i = 1, #panels do
            LV.obj_set_style_local_bg_opa(panels[i], MAIN_PART, ST_DEF, opa)
        end
        if ui.gbEdge then
            LV.obj_set_hidden(ui.gbEdge, on)
        end
        if ui.cv then
            LV.obj_set_hidden(ui.cv, on)
        end
        if on then
            active = 0
            g.fxAcc = 0
            g.fxStepAcc = 0
            hideGlow()
            if g.hbOn then
                LV.obj_set_hidden(ui.hb, true)
                g.hbOn = false
                g.lastHbOpa = -1
            end
        elseif g.fxOn then
            clearCanvas()
            g.fxRedraw = true
        end
        g.lastGearCol = -1
    end

    --------------------------------------------------------
    -- 顶栏连接状态 / 配置页状态
    --------------------------------------------------------
    setSta = function(txt, color)
        if ui.sta == nil then
            return
        end
        txt = tostring(txt or "")
        if g.staOk and txt == g.staTxt and color == g.staArg then
            return
        end
        g.staTxt = txt
        g.staArg = color
        g.staOk = true
        LV.label_set_text(ui.sta, txt)
        local tc, dc
        if color ~= nil then
            tc, dc = color, color
        elseif txt == "在线" then
            tc, dc = C.green, C.green
        else
            tc, dc = C.dim, C.amber
        end
        setColor(ui.sta, tc)
        setBgColor(ui.dot, dc)
        LV.obj_align(ui.sta, ui.cont, ALIGN_IN_TOP_LEFT, L.STA_X, L.STA_Y)
    end

    -- 配置页状态行(页面未创建时先缓存, buildConfig 后回填)
    setCfgSta = function(txt, color)
        txt = tostring(txt or "")
        g.cfgStaTxt = txt
        g.cfgStaColor = color
        if ui.cfgSta == nil then
            return
        end
        if g.cfgStaOk and txt == g.cfgStaAppliedTxt and color == g.cfgStaAppliedCol then
            return
        end
        g.cfgStaAppliedTxt, g.cfgStaAppliedCol, g.cfgStaOk = txt, color, true
        LV.label_set_text(ui.cfgSta, txt)
        setColor(ui.cfgSta, color or C.accent)
        LV.obj_align(ui.cfgSta, ui.cfg, ALIGN_IN_TOP_MID, 0, 192)
    end

    --------------------------------------------------------
    -- 首次配置引导页(手机连 AP → 浏览器配置; 非仪表视觉重点, 沿用原版式)
    --------------------------------------------------------
    buildConfig = function()
        local c = LV.cont_create(LV.scr_act(), nil) -- 独立顶层页(不挂在仪表盘容器里)
        LV.obj_set_size(c, 320, 240)
        LV.obj_set_pos(c, 0, 0)
        LV.obj_set_style_local_pad_all(c, MAIN_PART, ST_DEF, 0)
        LV.obj_set_style_local_radius(c, MAIN_PART, ST_DEF, 0)
        setBgColor(c, C.bg)
        LV.obj_set_style_local_bg_opa(c, MAIN_PART, ST_DEF, 255)
        LV.obj_set_style_local_border_width(c, MAIN_PART, ST_DEF, 0)
        skinAdd(skin.bg, c)
        ui.cfg = c
        g.cfgStaOk = false

        local function lab(txt, font, colKey, align, dx, dy)
            local o = LV.label_create(c, nil)
            LV.label_set_text(o, txt)
            setFont(o, font)
            setColor(o, C[colKey])
            LV.obj_align(o, c, align, dx, dy)
            skin.cfg[#skin.cfg + 1] = { o = o, role = colKey }
            return o
        end

        lab("首次配置", F.z16, "text", ALIGN_IN_TOP_MID, 0, 3)

        local ssid0 = AP_SSID or "DASH"
        local pass0 = AP_PASS or "--------"
        ui.cfgQR1 = mkQR(c, 26, 22, "WIFI:T:WPA;S:" .. ssid0 .. ";P:" .. pass0 .. ";;")
        ui.cfgQR2 = mkQR(c, 194, 22, "http://192.168.4.1/")
        lab("① 加入 Wi-Fi", F.z12, "dim", ALIGN_IN_TOP_MID, -84, 126)
        lab("② 打开配置页", F.z12, "dim", ALIGN_IN_TOP_MID, 84, 126)

        ui.cfgSsid = lab(ssid0, F.z12, "dim", ALIGN_IN_TOP_MID, 0, 143)
        ui.cfgPass = lab("密码 " .. pass0, F.z12, "text", ALIGN_IN_TOP_MID, 0, 159)
        lab("http://192.168.4.1/", F.z12, "dim", ALIGN_IN_TOP_MID, 0, 175)

        ui.cfgSta = lab("等待手机配置", F.z16, "accent", ALIGN_IN_TOP_MID, 0, 192)
        lab("配置完成后自动进入仪表盘", F.z12, "dim", ALIGN_IN_TOP_MID, 0, 216)

        LV.obj_set_hidden(c, true)
        g.cfgOn = false
        g.cfgSsidLast, g.cfgPassLast = ssid0, pass0
        if g.cfgStaTxt ~= nil then
            setCfgSta(g.cfgStaTxt, g.cfgStaColor)
        end
    end

    --------------------------------------------------------
    -- 创建界面
    --------------------------------------------------------
    buildUI = function()
        -- 仪表盘顶层容器直接挂 scr_act(不再多包一层全屏 root); 不透明页面底色
        setBgColor(LV.scr_act(), C.bg)
        local cont = LV.cont_create(LV.scr_act(), nil)
        LV.obj_set_size(cont, 320, 240)
        LV.obj_set_pos(cont, 0, 0)
        LV.obj_set_style_local_pad_all(cont, MAIN_PART, ST_DEF, 0)
        LV.obj_set_style_local_radius(cont, MAIN_PART, ST_DEF, 0)
        setBgColor(cont, C.bg)
        LV.obj_set_style_local_bg_opa(cont, MAIN_PART, ST_DEF, 255)
        LV.obj_set_style_local_border_width(cont, MAIN_PART, ST_DEF, 0)
        ui.scr = cont
        ui.cont = cont
        skinAdd(skin.bg, cont)
        ui.contSlide = mkSlider(cont)
        ui.elems[1] = cont

        -- 自定义背景图: 压在容器最底层(仪表/锁车场景都在它之上)
        local bgImg = LV.img_create(cont, nil)
        LV.obj_set_pos(bgImg, 0, 0)
        LV.obj_set_hidden(bgImg, true)
        ui.bgImg = bgImg
        if manifest.bg then
            LV.img_set_src(bgImg, manifest.bg)
            LV.obj_set_hidden(bgImg, false)
        end

        -- 仪表层: 读数全部挂这里, 锁车时整层隐藏
        local dash = LV.cont_create(cont, nil)
        LV.obj_set_size(dash, 320, 240)
        LV.obj_set_pos(dash, 0, 0)
        LV.obj_set_style_local_pad_all(dash, MAIN_PART, ST_DEF, 0)
        LV.obj_set_style_local_radius(dash, MAIN_PART, ST_DEF, 0)
        LV.obj_set_style_local_bg_opa(dash, MAIN_PART, ST_DEF, OPA_TRANSP)
        LV.obj_set_style_local_border_width(dash, MAIN_PART, ST_DEF, 0)
        ui.dash = dash
        ui.dashFade = mkTween(dash, 0)

        -- ① FX 画布(最底层): 刻度 + 速度粒子
        local buf = zbuff.create({ FX_W, FX_H, 16 }, 0, zbuff.HEAP_AUTO)
        if buf then
            local cv = LV.canvas_create(dash, nil)
            LV.canvas_set_buffer(cv, buf, FX_W, FX_H, CF_TRUE_COLOR)
            LV.obj_set_pos(cv, FX_X, FX_Y)
            ui.buf, ui.cv = buf, cv
            g.fxOn = true
            g.fillPat = string.rep(probePattern(buf, cv), FX_W * FILL_ROWS)
            g.fillOK = (type(buf.write) == "function")
            if not g.fillOK then
                log.warn("nbdash", "zbuff 无 write 接口, 粒子画布底色退回黑色")
            end
            clearCanvas()
        else
            log.error("nbdash", "粒子 canvas 内存申请失败, 关闭粒子特效")
        end

        -- ② 速度主弧: 弧后辉光(原生 arc, boost 时显示) → 底槽 → 红线区 → 指示弧
        ui.glow = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, GLOW_W, A0, A_END,
            C.sparkBoost, 0, C.sparkBoost, 0, false, false)
        LV.arc_set_range(ui.glow, 0, 100)
        LV.arc_set_value(ui.glow, 0)
        LV.obj_set_hidden(ui.glow, true)

        ui.trk = skinAdd(skin.track, mkSolidArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, C.track, true))
        ui.rl = mkSolidArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, RED_START, A_END, COL_REDLINE, true)
        ui.arc = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, C.track, 0, C.accent, 255, false, true)
        LV.arc_set_range(ui.arc, 0, 100)
        LV.arc_set_value(ui.arc, 0)
        LV.obj_set_hidden(ui.arc, true)

        -- 待机心跳: 弧起点处的 8×8 圆点(透明呼吸), 不再让整块画布 9Hz 重绘
        ui.hb = mkBox(dash, HB_BX, HB_BY, HB_SZ, HB_SZ, HB_SZ / 2, C.accent)
        LV.obj_set_hidden(ui.hb, true)

        -- ③ 环内: 车速 / km/h / 状态
        ui.spd = mkLabel(dash, "--", F.jbm56, C.text, nil)
        LV.obj_align(ui.spd, ui.arc, ALIGN_CENTER, 0, SPD_DY)
        ui.unit = skinAdd(skin.dim, mkLabel(dash, "km/h", F.z12, C.dim, nil))
        LV.obj_align(ui.unit, ui.arc, ALIGN_CENTER, 0, UNIT_DY)
        ui.state = mkLabel(dash, "", F.z16, C.dim, nil)
        LV.obj_align(ui.state, ui.arc, ALIGN_CENTER, 0, STATE_DY)

        -- ④ 左列: 电量(大字 + % / 100% 兜底 + 8 段条) / 电压 / 电流
        skinAdd(skin.dim, mkLabel(dash, "电量", F.z12, C.dim, ALIGN_IN_TOP_LEFT, 10, L.BAT_CAP_Y))
        ui.vBatBig = mkLabel(dash, "--", F.jbm56, C.dim, ALIGN_IN_TOP_LEFT, L.BAT_BIG_X, L.BAT_TOP)
        ui.vBatPct = skinAdd(skin.dim, mkLabel(dash, "%", F.z16, C.dim, nil))
        LV.obj_align(ui.vBatPct, ui.vBatBig, ALIGN_OUT_RIGHT_TOP, 4, 15)
        LV.obj_set_hidden(ui.vBatPct, true)
        ui.vBatFull = mkLabel(dash, "100%", F.z22, C.text, ALIGN_IN_TOP_LEFT, 8, 52)
        LV.obj_set_hidden(ui.vBatFull, true)
        ui.segs = {}
        for i = 1, SEG_N do
            ui.segs[i] = mkBox(dash, L.SEG_X + (i - 1) * (L.SEG_W + L.SEG_GAP), L.SEG_Y, L.SEG_W, L.SEG_H, 2, C.track)
        end
        skinAdd(skin.dim, mkLabel(dash, "电压", F.z12, C.dim, ALIGN_IN_TOP_LEFT, 10, L.VOLT_CAP_Y))
        ui.vVolt = mkLabel(dash, "--", F.z16, C.dim, ALIGN_IN_TOP_LEFT, 10, L.VOLT_VAL_Y)
        skinAdd(skin.dim, mkLabel(dash, "电流", F.z12, C.dim, ALIGN_IN_TOP_LEFT, 10, L.CURR_CAP_Y))
        ui.vCur = mkLabel(dash, "--", F.z16, C.dim, ALIGN_IN_TOP_LEFT, 10, L.CURR_VAL_Y)

        -- ⑤ 右列: 档位徽标(外圈色块 + 内底) / 续航 / 里程 / 骑行
        ui.gbEdge = mkBox(dash, L.GEAR_X, L.GEAR_Y, L.GEAR_SZ, L.GEAR_SZ, 11, C.accent)
        ui.gbFill = skinAdd(skin.panel, mkBox(ui.gbEdge, 2, 2, L.GEAR_SZ - 4, L.GEAR_SZ - 4, 9, C.panel))
        ui.gear = LV.label_create(ui.gbEdge, nil)
        LV.label_set_text(ui.gear, "")
        setFont(ui.gear, F.jbm56)
        setColor(ui.gear, C.accent)
        LV.obj_align(ui.gear, ui.gbEdge, ALIGN_CENTER, 0, 0)
        local capGear = mkLabel(dash, "档位", F.z12, C.dim, nil)
        LV.obj_align(capGear, ui.gbEdge, ALIGN_OUT_BOTTOM_MID, 0, 4)
        skinAdd(skin.dim, capGear)

        skinAdd(skin.dim, mkLabel(dash, "续航", F.z12, C.dim, ALIGN_IN_TOP_LEFT, L.COL_R_CAP, L.RANGE_CAP_Y))
        ui.vRange = mkLabel(dash, "--", F.z22, C.dim, ALIGN_IN_TOP_LEFT, L.COL_R_VAL, L.RANGE_VAL_Y)
        ui.vRangeU = skinAdd(skin.dim, mkLabel(dash, "km", F.z12, C.dim, nil))
        LV.obj_align(ui.vRangeU, ui.vRange, ALIGN_OUT_RIGHT_BOTTOM, 2, -3)
        LV.obj_set_hidden(ui.vRangeU, true)

        skinAdd(skin.dim, mkLabel(dash, "里程", F.z12, C.dim, ALIGN_IN_TOP_LEFT, L.COL_R_CAP, L.TRIP_CAP_Y))
        ui.vTrip = mkLabel(dash, "--", F.z22, C.dim, ALIGN_IN_TOP_LEFT, L.COL_R_VAL, L.TRIP_VAL_Y)
        ui.vTripU = skinAdd(skin.dim, mkLabel(dash, "km", F.z12, C.dim, nil))
        LV.obj_align(ui.vTripU, ui.vTrip, ALIGN_OUT_RIGHT_BOTTOM, 2, -3)
        LV.obj_set_hidden(ui.vTripU, true)

        skinAdd(skin.dim, mkLabel(dash, "骑行", F.z12, C.dim, ALIGN_IN_TOP_LEFT, L.COL_R_CAP, L.RIDE_CAP_Y))
        ui.vRide = mkLabel(dash, "--", F.z16, C.dim, ALIGN_IN_TOP_LEFT, L.COL_R_VAL, L.RIDE_VAL_Y)

        -- ⑥ 底栏: 功率(中心零点双向条, 驱动向右橙 / 回收向左绿)
        ui.pbTrack = skinAdd(skin.barbg, mkBox(dash, PB_X, PB_Y, PB_W, PB_H, 5, C.track))
        ui.pbFillL = mkBox(dash, PB_X, PB_Y, 0, PB_H, 5, C.green)
        ui.pbFillR = mkBox(dash, PB_CX, PB_Y, 0, PB_H, 5, C.orange)
        LV.obj_set_hidden(ui.pbFillL, true)
        LV.obj_set_hidden(ui.pbFillR, true)
        ui.pbMark = skinAdd(skin.bg, mkBox(dash, PB_CX - 1, PB_Y - 2, 2, PB_H + 4, 0, C.bg))
        ui.pbT1 = mkBox(dash, PB_CX - 1, PB_Y - 4, 2, 2, 0, COL_PB_TICK)
        ui.pbT2 = mkBox(dash, PB_CX - 1, PB_Y + PB_H + 2, 2, 2, 0, COL_PB_TICK)
        ui.pwr = mkLabel(dash, "0W", F.z16, C.dim, ALIGN_IN_TOP_LEFT, PWR_TXT_X, PWR_TXT_Y)

        -- ⑦ 锁车场景层: 琥珀锁车环 + 小锁(呼吸) + 已锁车
        local lockLayer = LV.cont_create(cont, nil)
        LV.obj_set_size(lockLayer, 320, 240)
        LV.obj_set_pos(lockLayer, 0, 0)
        LV.obj_set_style_local_pad_all(lockLayer, MAIN_PART, ST_DEF, 0)
        LV.obj_set_style_local_radius(lockLayer, MAIN_PART, ST_DEF, 0)
        LV.obj_set_style_local_bg_opa(lockLayer, MAIN_PART, ST_DEF, OPA_TRANSP)
        LV.obj_set_style_local_border_width(lockLayer, MAIN_PART, ST_DEF, 0)
        ui.lockLayer = lockLayer
        ui.lockFade = mkTween(lockLayer, 0)

        -- 270° 锁车环(135° → 45°, 开口朝下)
        ui.lkArc = mkSolidArc(lockLayer, LOCK_CX - LOCK_R, LOCK_CY - LOCK_R, LOCK_R * 2, 8,
            135, 45, C.amber, true)
        ui.lock = LV.img_create(lockLayer, nil)
        LV.img_set_src(ui.lock, LOCK_IMG)
        LV.obj_set_pos(ui.lock, LOCK_ICON_X, LOCK_ICON_Y)
        ui.lockTxt = mkLabel(lockLayer, "已锁车", F.z16, C.amber, nil)
        LV.obj_align(ui.lockTxt, ui.lkArc, ALIGN_OUT_BOTTOM_MID, 0, 6)

        -- 车模: 锁车画面右半屏滑入
        ui.car = LV.img_create(cont, nil)
        LV.img_set_src(ui.car, manifest.car or CAR_IMG)
        LV.obj_set_pos(ui.car, CAR_X, CAR_Y)
        ui.carRun = mkTween(ui.car, CAR_Y)

        -- ⑧ 顶栏(挂根容器, 锁车画面同样可见): 饰线 + 呼吸状态灯 + 状态文字
        ui.rail = skinAdd(skin.barbg, mkBox(cont, 0, L.RAIL_Y, 320, 2, 0, C.track))
        ui.railAcc = mkBox(cont, 0, L.RAIL_Y, L.RAIL_ACC_W, 2, 0, C.accent)
        ui.dot = mkBox(cont, L.DOT_X, L.DOT_Y, L.DOT_SZ, L.DOT_SZ, 4, C.green)
        ui.sta = skinAdd(skin.dim, mkLabel(cont, "", F.z12, C.dim, ALIGN_IN_TOP_LEFT, L.STA_X, L.STA_Y))

        applyBgMode()

        -- 先摆锁车驻车画面(开机等待遥测期间不黑屏)
        g.on = true
        g.lockKnown = false
        g.carFirst = true
        sceneSet("lock")
        return ui
    end

    refreshCfg = function()
        if ui.cfg == nil then
            return
        end
        local ssid = AP_SSID or "DASH"
        local pass = AP_PASS or "--------"
        if g.cfgSsidLast == ssid and g.cfgPassLast == pass then
            return
        end
        g.cfgSsidLast, g.cfgPassLast = ssid, pass
        if ui.cfgSsid then
            LV.label_set_text(ui.cfgSsid, ssid)
            LV.obj_align(ui.cfgSsid, ui.cfg, ALIGN_IN_TOP_MID, 0, 143)
        end
        if ui.cfgPass then
            LV.label_set_text(ui.cfgPass, "密码 " .. pass)
            LV.obj_align(ui.cfgPass, ui.cfg, ALIGN_IN_TOP_MID, 0, 159)
        end
        if ui.cfgQR1 then
            pcall(LV.qrcode_update, ui.cfgQR1, "WIFI:T:WPA;S:" .. ssid .. ";P:" .. pass .. ";;")
        end
    end

    --------------------------------------------------------
    -- 场景切换(仪表 / 锁车画面)
    --------------------------------------------------------
    local function carSnap(x, opa)
        LV.obj_set_pos(ui.car, x, CAR_Y)
        LV.obj_set_style_local_opa_scale(ui.car, MAIN_PART, ST_DEF, opa)
    end

    -- 直接落到某个场景, 不播动画(开机第一帧 / 断链回退 / 从配置页回来)
    sceneSet = function(name)
        g.scene = name
        if name == "none" then
            g.sceneBusy = false
            g.sceneDeadline = nil
            g.sceneGen = g.sceneGen + 1
            g.sceneTarget = nil
        elseif name == "lock" or name == "dash" then
            g.sceneTarget = name
        end
        if name == "lock" then
            LV.obj_set_hidden(ui.dash, true)
            g.dashShown = false
            LV.obj_set_hidden(ui.lockLayer, false)
            LV.obj_set_hidden(ui.car, false)
            LV.obj_set_style_local_opa_scale(ui.lockLayer, MAIN_PART, ST_DEF, 255)
            carSnap(CAR_X, 255)
            g.bootMs = 0
        elseif name == "dash" then
            LV.obj_set_hidden(ui.lockLayer, true)
            LV.obj_set_hidden(ui.car, true)
            LV.obj_set_hidden(ui.dash, false)
            g.dashShown = true
            LV.obj_set_style_local_opa_scale(ui.dash, MAIN_PART, ST_DEF, 255)
            g.bootMs = BOOT_MS
            g.fxRedraw = true
        else -- "none": 全部隐藏(退到配置页 / 开机空场)
            LV.obj_set_hidden(ui.dash, true)
            g.dashShown = false
            LV.obj_set_hidden(ui.lockLayer, true)
            LV.obj_set_hidden(ui.car, true)
            g.bootMs = 0
        end
    end

    -- 锁车: 仪表淡出 → 锁车环/小锁淡入 + 车模从右侧滑入
    local function playLock(gen)
        sys.taskInit(function()
            if not alive or gen ~= g.sceneGen then return end
            if g.scene == "dash" then
                ui.dashFade(0, 0, 255, 0, DASH_FADE_MS)
                sys.wait(DASH_FADE_MS + 30)
                if not alive or gen ~= g.sceneGen then return end
                LV.obj_set_hidden(ui.dash, true)
                g.dashShown = false
            end
            g.scene = "lock"
            g.bootMs = 0
            LV.obj_set_hidden(ui.lockLayer, false)
            LV.obj_set_style_local_opa_scale(ui.lockLayer, MAIN_PART, ST_DEF, 0)
            ui.lockFade(0, 0, 0, 255, LOCK_FADE_MS)
            LV.obj_set_hidden(ui.car, false)
            carSnap(CAR_OFF_X, 0)
            ui.carRun(CAR_OFF_X, CAR_X, 0, 255, CAR_IN_MS)
            sys.wait(CAR_IN_MS + 50)
            if not alive or gen ~= g.sceneGen then return end
            carSnap(CAR_X, 255)
            LV.obj_set_style_local_opa_scale(ui.lockLayer, MAIN_PART, ST_DEF, 255)
            g.sceneDeadline = nil
            g.sceneBusy = false
        end)
    end

    -- 解锁: 车模右滑退场 + 锁车环淡出 → 仪表淡入 + 点火扫表
    local function playUnlock(gen)
        sys.taskInit(function()
            if not alive or gen ~= g.sceneGen then return end
            g.scene = "dash"
            LV.obj_set_hidden(ui.car, false)
            LV.obj_set_hidden(ui.lockLayer, false)
            ui.carRun(CAR_X, CAR_OFF_X, 255, 0, CAR_OUT_MS, "ease_in")
            ui.lockFade(0, 0, 255, 0, LOCK_FADE_MS)
            sys.wait(CAR_OUT_MS + 40)
            if not alive or gen ~= g.sceneGen then return end
            LV.obj_set_hidden(ui.car, true)
            LV.obj_set_hidden(ui.lockLayer, true)
            carSnap(CAR_X, 255)
            LV.obj_set_style_local_opa_scale(ui.lockLayer, MAIN_PART, ST_DEF, 255)
            -- 仪表淡入 + 点火扫表(uiTick 按 bootMs 驱动)
            LV.obj_set_style_local_opa_scale(ui.dash, MAIN_PART, ST_DEF, 0)
            LV.obj_set_hidden(ui.dash, false)
            g.dashShown = true
            ui.dashFade(0, 0, 0, 255, DASH_FADE_MS)
            g.bootMs = BOOT_MS
            g.fxRedraw = true
            active = 0
            g.fxStepAcc = 0
            g.bigAcc = 0
            sys.wait(DASH_FADE_MS + 30)
            if not alive or gen ~= g.sceneGen then return end
            LV.obj_set_style_local_opa_scale(ui.dash, MAIN_PART, ST_DEF, 255)
            g.sceneDeadline = nil
            g.sceneBusy = false
        end)
    end

    -- 对外入口: 切到锁车画面 / 回仪表画面(动画未播完时忽略新请求, 避免来回抽搐)
    carFx = function(kind)
        if not g.on or ui.car == nil then
            return false
        end
        local locked = (kind == "lock")
        if (g.scene == "lock") == locked then
            return false
        end
        if instant then
            -- 瞬时模式(预览/恢复现场): 直接切场景(不建 sys.wait 补间任务、不置 sceneBusy)
            g.sceneBusy = false
            g.sceneDeadline = nil
            g.lockKnown = true
            sceneSet(locked and "lock" or "dash")
            return true
        end
        if g.sceneBusy then
            return false
        end
        g.sceneBusy = true
        g.lockKnown = true
        g.sceneTarget = locked and "lock" or "dash"
        -- 兜底截止时刻: sys.wait 任务若因定时器消息丢失而卡死, uiTick 到点直接落位
        g.sceneDeadline = mcu.ticks() + 4000
        g.sceneGen = g.sceneGen + 1
        local gen = g.sceneGen
        if locked then
            playLock(gen)
        else
            playUnlock(gen)
        end
        return true
    end

    --------------------------------------------------------
    -- 仪表盘显隐 + 入场动画
    --------------------------------------------------------
    dashShow = function(on)
        if ui.cont == nil then
            return
        end
        local was = g.on
        g.on = on and true or false
        LV.obj_set_hidden(ui.cont, not g.on)
        if g.on and ui.cfg then -- 与配置引导页互斥
            LV.obj_set_hidden(ui.cfg, true)
            g.cfgOn = false
        end
        if g.on then
            if g.fxOn and not g.bgOn then
                clearCanvas()
            end
            active = 0
            g.fxAcc = 0
            g.fxStepAcc = 0
            g.bigAcc = 0
            g.fxRedraw = true
            if not was then
                if instant then
                    LV.obj_set_pos(ui.cont, 0, 0)
                else
                    ui.contSlide(16, 0, 260)
                end
                if g.lockKnown then
                    sceneSet(g.locked and "lock" or "dash")
                else
                    sceneSet("lock")
                end
            end
        else
            sceneSet("none")
        end
    end

    configShow = function(on)
        on = on and true or false
        if ui.cfg == nil then
            if not on then
                return
            end
            buildConfig()
        end
        g.cfgOn = on
        LV.obj_set_hidden(ui.cfg, not on)
        if on then
            dashShow(false)
        end
    end

    local function dashVisible()
        return g.on and true or false
    end

    local function cfgVisible()
        return g.cfgOn and true or false
    end

    --------------------------------------------------------
    -- 分项渲染(带缓存, 仅变化时调 LVGL)
    --------------------------------------------------------
    renderArc = function(av, color, hide)
        if hide ~= g.lastArcHide then
            LV.obj_set_hidden(ui.arc, hide)
            g.lastArcHide = hide
        end
        if not hide then
            if av ~= g.lastArcV then
                LV.arc_set_value(ui.arc, av)
                g.lastArcV = av
            end
            if color ~= g.lastArcColor then
                LV.obj_set_style_local_line_color(ui.arc, ARC_IND, ST_DEF, col(color))
                g.lastArcColor = color
            end
        end
    end

    hideGlow = function()
        if g.glowOn then
            LV.obj_set_hidden(ui.glow, true)
            g.glowOn = false
            g.lastGlowVal = -1
            g.lastGlowOpa = -1
        end
    end

    -- 待机心跳(原生 8×8 圆点): 速度 <1.2 时显示, 透明度量化到 15 级呼吸
    updateHeartbeat = function(dt, booting)
        local show = g.fxOn and not g.bgOn and not booting and not g.stale and g.spd < 1.2
        if show then
            if not g.hbOn then
                LV.obj_set_hidden(ui.hb, false)
                g.hbOn = true
                g.lastHbOpa = -1
            end
            local op = floor((60 + 180 * (0.5 + 0.5 * sin(g.fxT * 3.4))) / 15 + 0.5) * 15
            if op ~= g.lastHbOpa then
                LV.obj_set_style_local_opa_scale(ui.hb, MAIN_PART, ST_DEF, op)
                g.lastHbOpa = op
            end
        elseif g.hbOn then
            LV.obj_set_hidden(ui.hb, true)
            g.hbOn = false
            g.lastHbOpa = -1
        end
    end

    renderPowerBar = function(side, w, color)
        if w > PB_HALF then
            w = PB_HALF
        end
        if w < 0 then
            w = 0
        end
        local prevSide, prevW = g.lastPwrSide, g.lastPwrFillW
        local newVis = (side > 0 and w > 0) or (side < 0 and w > 0)
        if side ~= prevSide or w ~= prevW then
            if side > 0 and w > 0 then
                if not (prevSide > 0 and prevW > 0) then
                    LV.obj_set_hidden(ui.pbFillL, true)
                    LV.obj_set_hidden(ui.pbFillR, false)
                end
                LV.obj_set_size(ui.pbFillR, w, PB_H)
                LV.obj_set_pos(ui.pbFillR, PB_CX + 2, PB_Y)
            elseif side < 0 and w > 0 then
                if not (prevSide < 0 and prevW > 0) then
                    LV.obj_set_hidden(ui.pbFillR, true)
                    LV.obj_set_hidden(ui.pbFillL, false)
                end
                LV.obj_set_size(ui.pbFillL, w, PB_H)
                LV.obj_set_pos(ui.pbFillL, PB_CX - 2 - w, PB_Y)
            else
                local wasVis = (prevSide > 0 and prevW > 0) or (prevSide < 0 and prevW > 0)
                if wasVis or prevSide == -2 then
                    LV.obj_set_hidden(ui.pbFillL, true)
                    LV.obj_set_hidden(ui.pbFillR, true)
                end
            end
            g.lastPwrSide, g.lastPwrFillW = side, w
        end
        if color ~= g.lastPwrFillCol then
            local c = col(color)
            LV.obj_set_style_local_bg_color(ui.pbFillL, MAIN_PART, ST_DEF, c)
            LV.obj_set_style_local_bg_color(ui.pbFillR, MAIN_PART, ST_DEF, c)
            g.lastPwrFillCol = color
        end
    end

    renderGear = function(dt)
        local flash = g.gearFlash
        local step = 0
        if flash > 0 then
            flash = flash - dt
            if flash < 0 then
                flash = 0
            end
            g.gearFlash = flash
            step = floor(clamp(flash / GEAR_FLASH, 0, 1) * 9 + 0.5)
        end
        local txt = g.gearTxt or "-"
        local colTxt = g.stale and C.dim or ((g.locked and C.amber) or C.accent)
        if txt ~= g.lastGearTxt then
            LV.label_set_text(ui.gear, txt)
            LV.obj_align(ui.gear, ui.gbEdge, ALIGN_CENTER, 0, 0)
            g.lastGearTxt = txt
        end
        if colTxt ~= g.lastGearCol or step ~= g.lastGearStep then
            local f = step / 9
            local bgc = (step > 0) and mixColor(C.panel, colTxt, f) or C.panel
            setBgColor(ui.gbFill, bgc)
            setBgColor(ui.gbEdge, colTxt)
            setColor(ui.gear, (step > 4) and C.bg or colTxt)
            g.lastGearCol, g.lastGearStep = colTxt, step
        end
    end

    renderBattery = function()
        local bt = floor(g.bat + 0.5)
        local alarm = g.batValid and bt < ALARM_BAT
        local blinkOn = alarm and (floor(g.at * 2.4) % 2 == 0)
        local colBig
        if not g.batValid then
            colBig = C.dim
        elseif alarm then
            colBig = blinkOn and C.red or C.text
        else
            colBig = C.text
        end

        if g.batValid and bt >= 100 then
            if g.lastBatBig ~= "FULL" then
                LV.obj_set_hidden(ui.vBatBig, true)
                LV.obj_set_hidden(ui.vBatPct, true)
                LV.obj_set_hidden(ui.vBatFull, false)
                g.lastBatBig = "FULL"
            end
            if colBig ~= g.lastBatFullCol then
                setColor(ui.vBatFull, colBig)
                g.lastBatFullCol = colBig
            end
        else
            local big = g.batValid and tostring(bt) or "--"
            if g.lastBatBig ~= big then
                LV.obj_set_hidden(ui.vBatFull, true)
                LV.obj_set_hidden(ui.vBatBig, false)
                LV.label_set_text(ui.vBatBig, big)
                LV.obj_align(ui.vBatBig, ui.dash, ALIGN_IN_TOP_LEFT, L.BAT_BIG_X, L.BAT_TOP)
                LV.obj_set_hidden(ui.vBatPct, not g.batValid)
                LV.obj_align(ui.vBatPct, ui.vBatBig, ALIGN_OUT_RIGHT_TOP, 4, 15)
                g.lastBatBig = big
            end
            if colBig ~= g.lastBatBigCol then
                setColor(ui.vBatBig, colBig)
                g.lastBatBigCol = colBig
            end
        end

        -- 8 段电量条: 只刷新颜色变化的段(原版每次变化重设全部 8 段)
        local n = 0
        if g.batValid then
            n = floor(clamp(g.bat, 0, 100) / 100 * SEG_N + 0.5)
        end
        local segCol = g.batValid and batteryColor(bt) or C.track
        if blinkOn then
            segCol = mixColor(segCol, C.track, 0.55)
        end
        local trackC = C.track
        local segCur = g.segCur
        for i = 1, SEG_N do
            local want = (g.batValid and i <= n) and segCol or trackC
            if segCur[i] ~= want then
                setBgColor(ui.segs[i], want)
                segCur[i] = want
            end
        end
    end

    -- 状态灯: 在线慢呼吸(1.5Hz) / 其他状态快闪(2Hz) / 显式错误色常亮
    tickStatus = function()
        if ui.dot == nil then
            return
        end
        local opa
        if g.staArg ~= nil then
            opa = 255
        elseif g.staTxt == "在线" then
            opa = 150 + (0.5 + 0.5 * sin(g.at * 3.0)) * 105
        else
            opa = (floor(g.at * 4) % 2 == 0) and 255 or 85
        end
        opa = floor(opa / 15 + 0.5) * 15
        if opa > 255 then
            opa = 255
        end
        if opa ~= g.lastDotOpa then
            LV.obj_set_style_local_opa_scale(ui.dot, MAIN_PART, ST_DEF, opa)
            g.lastDotOpa = opa
        end
    end

    --------------------------------------------------------
    -- update: 写目标值(真正的绘制在 uiTick 里逐帧缓动)
    --------------------------------------------------------
    updateDash = function(info)
        if ui.arc == nil then
            return
        end
        g.stale = false
        g.lastInfo = info
        g.spdT = clamp(tonumber(info.speed) or 0, 0, 999)
        g.pwT = tonumber(info.power) or 0
        if info.battery ~= nil then
            g.batT = clamp(tonumber(info.battery) or 0, 0, 100)
            g.batValid = true
        else
            g.batValid = false
        end

        -- 锁车 / 解锁 → 场景切换
        local locked = info.locked and true or false
        local lockChanged = (locked ~= g.locked)
        g.locked = locked

        -- 档位: 0 档显示 A; 锁车(= P 档)显示 P; 缺失显示 -
        local gearTxt
        if g.locked then
            gearTxt = "P"
        elseif info.gear ~= nil then
            gearTxt = (info.gear == 0) and "A" or tostring(info.gear)
        else
            gearTxt = "-"
        end
        if #gearTxt > 1 then
            gearTxt = gearTxt:sub(1, 1) -- 徽标为单字符位
        end

        if g.carFirst then
            g.carFirst = false
            g.lockKnown = true
            g.gearTxt = gearTxt
            if (g.scene == "lock") ~= locked then
                carFx(locked and "lock" or "unlock")
            end
        else
            if gearTxt ~= g.gearTxt then
                g.gearTxt = gearTxt
                g.gearFlash = GEAR_FLASH
            end
            if lockChanged then
                carFx(locked and "lock" or "unlock")
            end
        end
        renderGear(0) -- 同步档位徽标(数据事件驱动; 闪烁衰减在 uiTick)

        -- 电压(大) + 电流(大, 按充放电着色; 组件没给 current 时用 P/V 反推)
        local vTxt = info.voltage and fmt("%.1fV", info.voltage) or "--"
        local vCol = info.voltage and C.text or C.dim
        if vTxt ~= g.lastVoltTxt then
            LV.label_set_text(ui.vVolt, vTxt)
            g.lastVoltTxt = vTxt
        end
        if vCol ~= g.lastVoltCol then
            setColor(ui.vVolt, vCol)
            g.lastVoltCol = vCol
        end

        local cur = info.current
        if cur == nil and info.power and info.voltage and info.voltage > 1 then
            cur = info.power / info.voltage
        end
        local cTxt = cur and fmt("%.1fA", cur) or "--"
        local cCol = C.dim
        if cur and cur > 0.5 then
            cCol = C.orange
        elseif cur and cur < -0.5 then
            cCol = C.green
        end
        if cTxt ~= g.lastCurTxt then
            LV.label_set_text(ui.vCur, cTxt)
            g.lastCurTxt = cTxt
        end
        if cCol ~= g.lastCurCol then
            setColor(ui.vCur, cCol)
            g.lastCurCol = cCol
        end

        -- 续航 / 里程 (z22 数值 + z12 单位) / 骑行时长
        local rTxt = info.range and fmtDist(info.range) or "--"
        local rHide = (info.range == nil)
        if rTxt ~= g.lastRangeTxt or rHide ~= g.lastRangeUnitHide then
            LV.label_set_text(ui.vRange, rTxt)
            LV.obj_set_hidden(ui.vRangeU, rHide)
            LV.obj_align(ui.vRangeU, ui.vRange, ALIGN_OUT_RIGHT_BOTTOM, 2, -3)
            g.lastRangeTxt, g.lastRangeUnitHide = rTxt, rHide
        end
        local rCol = info.range and C.text or C.dim
        if rCol ~= g.lastRangeCol then
            setColor(ui.vRange, rCol)
            g.lastRangeCol = rCol
        end

        local tTxt = info.trip and fmtDist(info.trip) or "--"
        local tHide = (info.trip == nil)
        if tTxt ~= g.lastTripTxt or tHide ~= g.lastTripUnitHide then
            LV.label_set_text(ui.vTrip, tTxt)
            LV.obj_set_hidden(ui.vTripU, tHide)
            LV.obj_align(ui.vTripU, ui.vTrip, ALIGN_OUT_RIGHT_BOTTOM, 2, -3)
            g.lastTripTxt, g.lastTripUnitHide = tTxt, tHide
        end
        local tCol = info.trip and C.text or C.dim
        if tCol ~= g.lastTripCol then
            setColor(ui.vTrip, tCol)
            g.lastTripCol = tCol
        end

        local rideTxt = info.trip_time and fmtTime(info.trip_time) or "--"
        local rideCol = info.trip_time and C.text or C.dim
        if rideTxt ~= g.lastRideTxt then
            LV.label_set_text(ui.vRide, rideTxt)
            g.lastRideTxt = rideTxt
        end
        if rideCol ~= g.lastRideCol then
            setColor(ui.vRide, rideCol)
            g.lastRideCol = rideCol
        end
    end

    --------------------------------------------------------
    -- 断链清空读数, 保留骨架
    --------------------------------------------------------
    dashClear = function(msg, color)
        if ui.arc == nil then
            return
        end
        g.stale = true
        g.lastInfo = nil
        g.clearMsg = msg or "离线"
        g.clearColor = color
        g.spdT, g.spd, g.pwT, g.pw = 0, 0, 0, 0
        g.prevSpd, g.accel, g.boost = 0, 0, false
        g.locked = false
        g.carFirst = true -- 断链后的第一份快照只同步状态, 不播车辆动画
        g.blinkT, g.gearFlash, g.bootMs = 0, 0, 0
        g.bat, g.batT, g.batValid = 0, 0, false
        g.gearTxt = "-"
        active = 0
        g.fxAcc, g.fxStepAcc, g.bigAcc = 0, 0, 0
        hideGlow()
        if g.hbOn then
            LV.obj_set_hidden(ui.hb, true)
            g.hbOn = false
            g.lastHbOpa = -1
        end
        resetCache()

        -- 速度弧
        LV.arc_set_value(ui.arc, 0)
        LV.obj_set_hidden(ui.arc, true)
        g.lastArcV, g.lastArcHide = 0, true

        -- 车速 / 状态
        LV.label_set_text(ui.spd, "--")
        setColor(ui.spd, C.dim)
        LV.obj_align(ui.spd, ui.arc, ALIGN_CENTER, 0, SPD_DY)
        g.lastSpdV, g.lastSpdColor = -1, C.dim
        local stTxt = g.clearMsg
        local stCol = color or C.amber
        LV.label_set_text(ui.state, stTxt)
        setColor(ui.state, stCol)
        LV.obj_align(ui.state, ui.arc, ALIGN_CENTER, 0, STATE_DY)
        g.lastStateTxt, g.lastStateCol = stTxt, stCol

        -- 功率
        renderPowerBar(0, 0, C.dim)
        LV.label_set_text(ui.pwr, "0W")
        setColor(ui.pwr, C.dim)
        LV.obj_align(ui.pwr, ui.dash, ALIGN_IN_TOP_LEFT, PWR_TXT_X, PWR_TXT_Y)
        g.lastPwrTxt, g.lastPwrColor = "0W", C.dim

        -- 档位徽标
        renderGear(0)

        -- 电量
        LV.label_set_text(ui.vBatBig, "--")
        setColor(ui.vBatBig, C.dim)
        LV.obj_align(ui.vBatBig, ui.dash, ALIGN_IN_TOP_LEFT, L.BAT_BIG_X, L.BAT_TOP)
        LV.obj_set_hidden(ui.vBatBig, false)
        LV.obj_set_hidden(ui.vBatPct, true)
        LV.obj_set_hidden(ui.vBatFull, true)
        g.lastBatBig, g.lastBatBigCol = "--", C.dim
        for i = 1, SEG_N do
            setBgColor(ui.segs[i], C.track)
            g.segCur[i] = C.track
        end

        -- 电压 / 电流 / 续航 / 里程 / 骑行
        LV.label_set_text(ui.vVolt, "--")
        setColor(ui.vVolt, C.dim)
        g.lastVoltTxt, g.lastVoltCol = "--", C.dim
        LV.label_set_text(ui.vCur, "--")
        setColor(ui.vCur, C.dim)
        g.lastCurTxt, g.lastCurCol = "--", C.dim
        LV.label_set_text(ui.vRange, "--")
        setColor(ui.vRange, C.dim)
        LV.obj_set_hidden(ui.vRangeU, true)
        g.lastRangeTxt, g.lastRangeUnitHide, g.lastRangeCol = "--", true, C.dim
        LV.label_set_text(ui.vTrip, "--")
        setColor(ui.vTrip, C.dim)
        LV.obj_set_hidden(ui.vTripU, true)
        g.lastTripTxt, g.lastTripUnitHide, g.lastTripCol = "--", true, C.dim
        LV.label_set_text(ui.vRide, "--")
        setColor(ui.vRide, C.dim)
        g.lastRideTxt, g.lastRideCol = "--", C.dim

        -- FX: 清画布, 只留暗刻度
        if g.fxOn and not g.bgOn then
            clearCanvas()
            canvasTicks(ui.cv, 0, C.accent)
        end
        g.fxRedraw = false
    end

    --------------------------------------------------------
    -- 每帧: 平滑 + 轻量控件每帧按需 + 重区域按节拍(BIG_DT)
    --------------------------------------------------------
    uiTick = function(dt)
        -- 场景补间兜底(丢失 sys.wait 唤醒时自愈)
        if g.sceneBusy and g.sceneDeadline and mcu.ticks() >= g.sceneDeadline then
            local target = g.sceneTarget or (g.locked and "lock" or "dash")
            g.sceneBusy = false
            g.sceneDeadline = nil
            g.sceneGen = g.sceneGen + 1
            if g.on and (target == "lock" or target == "dash") then
                sceneSet(target)
            end
        end
        if ui.cont == nil or not g.on then
            return
        end
        if dt == nil or dt <= 0 then
            dt = 0
        end
        g.at = g.at + dt
        g.fxT = g.fxT + dt

        tickStatus()

        if g.scene == "lock" then
            -- 锁车画面: 小锁呼吸(锁车环淡入淡出由补间控制)
            g.lockT = g.lockT + dt
            local opa = floor((170 + (0.5 + 0.5 * sin(g.lockT * 3.4)) * 85) / 5 + 0.5) * 5
            if opa ~= g.lastLockOpa then
                LV.obj_set_style_local_opa_scale(ui.lock, MAIN_PART, ST_DEF, opa)
                g.lastLockOpa = opa
            end
            return
        end
        if g.scene ~= "dash" or g.stale then
            return
        end

        -- 指数缓动(帧率无关): 车速快 / 功率中 / 电量慢
        g.spd = g.spd + (g.spdT - g.spd) * (1 - exp(-dt * 11))
        g.pw = g.pw + (g.pwT - g.pw) * (1 - exp(-dt * 7))
        g.bat = g.bat + (g.batT - g.bat) * (1 - exp(-dt * 3))

        -- 锁车补间/解锁过场期间仪表层不可见: 只继续缓动, 跳过全部绘制
        if not g.dashShown then
            return
        end

        local spd = g.spd
        local v = floor(spd + 0.5)
        local k = spd / SPD_MAX
        if k < 0 then
            k = 0
        elseif k > 1 then
            k = 1
        end
        local tier = speedColor(spd)

        -- 点火扫表状态
        local booting, bootSk, bootBt = false, 0, 0
        if g.bootMs > 0 then
            g.bootMs = g.bootMs - dt * 1000
            booting = true
            local bt = 1 - clamp(g.bootMs / BOOT_MS, 0, 1)
            bootBt = bt
            if bt < 0.45 then
                local s = bt / 0.45
                bootSk = 1 - (1 - s) * (1 - s)
            else
                local u = (bt - 0.45) / 0.55
                bootSk = 1 - u * u
            end
            if g.bootMs <= 0 then
                g.bootMs = 0
                g.fxRedraw = true
            end
        end

        -- ① 车速数字(整数变化才 set_text/align; 文本转换只在变化时做)
        if v ~= g.lastSpdV then
            LV.label_set_text(ui.spd, tostring(v))
            LV.obj_align(ui.spd, ui.arc, ALIGN_CENTER, 0, SPD_DY)
            g.lastSpdV = v
        end
        -- 高速红/白 3.5Hz 闪烁
        local sc
        if g.locked then
            g.blinkT = 0
            sc = C.dim
        elseif spd >= REDLINE then
            g.blinkT = g.blinkT + dt
            sc = (floor(g.blinkT * BLINK_HZ * 2) % 2 == 0) and C.red or C.text
        else
            g.blinkT = 0
            sc = C.text
        end
        if sc ~= g.lastSpdColor then
            setColor(ui.spd, sc)
            g.lastSpdColor = sc
        end

        -- ② 环内状态
        local stTxt, stCol
        if g.locked then
            stTxt, stCol = "已锁车", C.amber
        elseif g.spdT > 1 then
            stTxt, stCol = "行驶中", C.accent
        else
            stTxt, stCol = "待机", C.dim
        end
        if stTxt ~= g.lastStateTxt then
            LV.label_set_text(ui.state, stTxt)
            LV.obj_align(ui.state, ui.arc, ALIGN_CENTER, 0, STATE_DY)
            g.lastStateTxt = stTxt
        end
        if stCol ~= g.lastStateCol then
            setColor(ui.state, stCol)
            g.lastStateCol = stCol
        end

        -- ③ 档位徽标 / ④ 电量
        renderGear(dt)
        renderBattery()

        -- ⑤ 底栏功率: 中心零点双向条 + 文字(驱动=橙 "580W" / 回收=绿 "回收900W")
        local w = floor(g.pw + 0.5)
        if booting then
            local fw = floor(PB_HALF * (0.5 - 0.5 * cos(bootBt * 6.2831853)) + 0.5)
            renderPowerBar(1, fw, C.orange)
            if g.lastPwrTxt ~= "自检" then
                LV.label_set_text(ui.pwr, "自检")
                LV.obj_align(ui.pwr, ui.dash, ALIGN_IN_TOP_LEFT, PWR_TXT_X, PWR_TXT_Y)
                g.lastPwrTxt = "自检"
            end
            if g.lastPwrColor ~= C.orange then
                setColor(ui.pwr, C.orange)
                g.lastPwrColor = C.orange
            end
        else
            local wc, wtxt, side, mag = C.dim, "0W", 0, 0
            if w > 5 then
                wc, wtxt, side, mag = C.orange, fmt("%dW", w), 1, w
            elseif w < -5 then
                wc, wtxt, side, mag = C.green, fmt("回收%dW", -w), -1, -w
            end
            renderPowerBar(side, floor(clamp(mag / POWER_MAX, 0, 1) * PB_HALF + 0.5), wc)
            if wtxt ~= g.lastPwrTxt then
                LV.label_set_text(ui.pwr, wtxt)
                LV.obj_align(ui.pwr, ui.dash, ALIGN_IN_TOP_LEFT, PWR_TXT_X, PWR_TXT_Y)
                g.lastPwrTxt = wtxt
            end
            if wc ~= g.lastPwrColor then
                setColor(ui.pwr, wc)
                g.lastPwrColor = wc
            end
        end

        -- ⑥ 加速判定(车速平滑后求导) / 大功率: 粒子与光晕转紫红
        local dv = spd - g.prevSpd
        g.prevSpd = spd
        local acc = (dt > 0) and (dv / dt) or 0
        g.accel = g.accel + (acc - g.accel) * (1 - exp(-dt * 5))
        g.boost = (g.accel > ACCEL_BOOST) or (g.pwT > POWER_BOOST)

        -- ⑦ 重区域节拍: 182×182 速度弧区(弧值/辉光弧/粒子画布)统一按 BIG_DT 更新
        local bigDue = false
        if dt <= 0 then
            bigDue = true
        else
            g.bigAcc = g.bigAcc + dt
            if g.bigAcc >= BIG_DT then
                g.bigAcc = g.bigAcc - BIG_DT
                if g.bigAcc >= BIG_DT then
                    g.bigAcc = 0
                end
                bigDue = true
            end
            g.fxStepAcc = g.fxStepAcc + dt
        end
        if g.fxRedraw then
            bigDue = true
        end
        if not bigDue then
            updateHeartbeat(dt, booting)
            return
        end

        -- 速度弧: 点火扫表期间覆盖为 0→满→0 自检
        if booting then
            renderArc(floor(bootSk * 100 + 0.5), speedColor(bootSk * SPD_MAX), false)
        else
            renderArc(floor(k * 100 + 0.5), tier, k < 0.005)
        end

        if g.fxOn and not g.bgOn and not g.stale then
            if booting then
                hideGlow()
                g.fxStepAcc = 0
                if g.fxRedraw then
                    g.fxRedraw = false
                    clearCanvas()
                    canvasTicks(ui.cv, floor(spd / 5 + 0.001), tier)
                end
            else
                local av = floor(k * 100 + 0.5)
                -- 弧后辉光(原生 arc): 加速/大功率时显示, 透明度量化到 8 级脉动
                local boostFx = g.boost and (k > 0.22)
                if boostFx then
                    if not g.glowOn then
                        LV.obj_set_hidden(ui.glow, false)
                        g.glowOn = true
                        g.lastGlowVal = -1
                        g.lastGlowOpa = -1
                    end
                    if g.lastGlowVal ~= av then
                        LV.arc_set_value(ui.glow, av)
                        g.lastGlowVal = av
                    end
                    local gop = floor((40 + (0.5 + 0.5 * sin(g.fxT * 13.0)) * 55) / 8 + 0.5) * 8
                    if gop > 255 then
                        gop = 255
                    end
                    if gop ~= g.lastGlowOpa then
                        LV.obj_set_style_local_line_opa(ui.glow, ARC_IND, ST_DEF, gop)
                        g.lastGlowOpa = gop
                    end
                else
                    hideGlow()
                end

                -- 速度线粒子: 只在此节拍步进(粒子坐标/透明度按累计 dt 积分)
                local regen = (g.pw < -150) and (spd > 1.2)
                local mode = 0
                if regen then
                    mode = 2
                elseif spd > 1.5 then
                    mode = 1
                end
                local sdt = g.fxStepAcc
                g.fxStepAcc = 0
                if sdt <= 0 then
                    sdt = dt
                end
                local kk = spd / 70
                if kk < 0 then
                    kk = 0
                elseif kk > 1 then
                    kk = 1
                end
                stepStreaks(sdt, mode, kk, g.pwT)
                local lit = floor(spd / 5 + 0.001)
                -- 画布只在有粒子 / 刻度点亮变化 / 显式重绘时清屏重绘
                if g.fxRedraw or active > 0 or lit ~= g.lastTickLit then
                    g.lastTickLit = lit
                    g.fxRedraw = false
                    clearCanvas()
                    canvasTicks(ui.cv, lit, tier)
                    if active > 0 then
                        drawStreaks(ui.cv, g.boost, kk)
                    end
                end
            end
        else
            g.fxRedraw = false
            hideGlow()
        end
        updateHeartbeat(dt, booting)
    end

    --------------------------------------------------------
    -- 配色应用: 把 C 里的颜色重新刷到本实例静态控件 + 重绘动态读数
    --------------------------------------------------------
    applyColors = function()
        setBgColor(LV.scr_act(), C.bg)

        local list = skin.dim
        for i = 1, #list do
            setColor(list[i], C.dim)
        end
        list = skin.panel
        for i = 1, #list do
            setBgColor(list[i], C.panel)
        end
        list = skin.track
        for i = 1, #list do
            LV.obj_set_style_local_line_color(list[i], ARC_IND, ST_DEF, col(C.track))
        end
        list = skin.barbg
        for i = 1, #list do
            setBgColor(list[i], C.track)
        end
        list = skin.bg
        for i = 1, #list do
            setBgColor(list[i], C.bg)
        end
        if ui.cfgSta then
            g.cfgStaOk = false
            setCfgSta(g.cfgStaTxt or "", g.cfgStaColor)
        end
        list = skin.cfg
        for i = 1, #list do
            local r = list[i]
            if r.o ~= ui.cfgSta then
                setColor(r.o, C[r.role])
            end
        end

        -- 衍生色静态件
        setBgColor(ui.railAcc, C.accent)
        LV.obj_set_style_local_line_color(ui.rl, ARC_IND, ST_DEF, col(COL_REDLINE))
        LV.obj_set_style_local_line_color(ui.lkArc, ARC_IND, ST_DEF, col(C.amber))
        setColor(ui.lockTxt, C.amber)
        setBgColor(ui.pbT1, COL_PB_TICK)
        setBgColor(ui.pbT2, COL_PB_TICK)
        LV.obj_set_style_local_line_color(ui.glow, ARC_IND, ST_DEF, col(C.sparkBoost))
        setBgColor(ui.hb, C.accent)

        -- 画布: 重新采样页面底色并铺满; 粒子/刻度颜色在绘制时取 C
        if ui.buf and ui.cv then
            g.fillPat = string.rep(probePattern(ui.buf, ui.cv), FX_W * FILL_ROWS)
            clearCanvas()
        end
        -- resetCache 会清掉可见标记: 先把可能仍显示的辉光/心跳真正隐藏
        if g.glowOn then
            LV.obj_set_hidden(ui.glow, true)
        end
        if g.hbOn then
            LV.obj_set_hidden(ui.hb, true)
        end
        resetCache()
        g.staOk = false
        setSta(g.staTxt, g.staArg)

        -- 动态读数立即用最近一份数据重绘(离线态则重放清空态)
        if g.stale then
            dashClear(g.clearMsg or "离线", g.clearColor)
        elseif g.lastInfo then
            updateDash(g.lastInfo)
        end
        g.fxRedraw = true
        uiTick(0)
    end

    --------------------------------------------------------
    -- 个性化: 自定义图片
    --------------------------------------------------------
    applyImage = function(kind, path)
        if kind == "car" then
            if ui.car then
                LV.img_set_src(ui.car, path or CAR_IMG)
            end
        elseif kind == "bg" then
            if ui.bgImg then
                if path then
                    LV.img_set_src(ui.bgImg, path)
                    LV.obj_set_hidden(ui.bgImg, false)
                else
                    LV.obj_set_hidden(ui.bgImg, true)
                end
            end
            applyBgMode()
            g.fxRedraw = true
        end
    end

    local function uiImageInfo()
        local out = {}
        for _, kind in ipairs({ "car", "bg" }) do
            local p = manifest[kind]
            local sz = 0
            if p then
                local ok, n = pcall(io.fileSize, p)
                sz = (ok and tonumber(n)) or 0
            elseif kind == "car" then
                local ok, n = pcall(io.fileSize, CAR_IMG)
                sz = (ok and tonumber(n)) or 0
            end
            out[kind] = {
                custom = p ~= nil,
                path = p or ((kind == "car") and CAR_IMG or ""),
                size = sz,
                ver = (p or "builtin") .. ":" .. tostring(manifest.seq or 0)
            }
        end
        return out
    end

    local function uiImagePath(kind)
        if kind == "car" then
            return manifest.car or CAR_IMG
        elseif kind == "bg" then
            return manifest.bg
        end
        return nil
    end

    -- 保存上传的图片(PNG): 写入根目录新文件名(序号递增, 避开 LVGL 图片缓存) → 更新清单 → 立即生效
    local function uiImageSave(kind, data)
        if kind ~= "car" and kind ~= "bg" then
            return false, "未知图片类型"
        end
        if type(data) ~= "string" or #data == 0 then
            return false, "图片数据为空"
        end
        if #data > 320 * 1024 then
            return false, "图片过大(超过 320KB)"
        end
        if data:sub(1, 8) ~= "\137PNG\r\n\26\n" then
            return false, "仅支持 PNG 图片"
        end
        if #data < 32 then
            return false, "图片数据不完整"
        end
        if not (io and io.writeFile) then
            return false, "文件系统不可用"
        end

        manifest.seq = (tonumber(manifest.seq) or 0) + 1
        local newPath = fmt("/ui_%s_%d.png", kind, manifest.seq)
        local ok, r = pcall(io.writeFile, newPath, data)
        if not ok or not r then
            manifest.seq = manifest.seq - 1
            return false, "写入失败(存储空间不足?)"
        end
        local old = manifest[kind]
        manifest[kind] = newPath
        if not saveManifest() then
            log.warn("nbdash", "图片清单写入失败", UI_IMG_MANIFEST)
        end
        applyImage(kind, newPath)
        -- 旧文件在新图生效后再删; LVGL 缓存按文件名区分, 不会读到旧内容
        if old and old ~= newPath then
            pcall(os.remove, old)
        end
        return true, newPath
    end

    -- 清除自定义图片, 恢复内置默认(车模 car.png / 背景隐藏)
    local function uiImageReset(kind)
        if kind ~= "car" and kind ~= "bg" then
            return false, "未知图片类型"
        end
        local old = manifest[kind]
        manifest[kind] = nil
        saveManifest()
        applyImage(kind, nil)
        if old then
            pcall(os.remove, old)
        end
        return true, (kind == "car") and "已恢复默认车辆图片" or "已移除背景图片"
    end

    --------------------------------------------------------
    -- 创建界面(实例化时即执行)
    --------------------------------------------------------
    buildUI()

    -- 运行期软复位: 预览演示与预览结束恢复现场前调用, 清掉在途补间/任务与动态缓存,
    -- 让同一套控件树可以立即重放另一份状态(不再新建第二棵树/第二块 zbuff)
    local function resetRuntime()
        g.sceneGen = g.sceneGen + 1
        g.sceneBusy = false
        g.sceneDeadline = nil
        g.sceneTarget = nil
        if LV.anim_del then
            for i = 1, #animList do
                local a = animList[i]
                if type(a) == "table" and a.var then
                    pcall(LV.anim_del, a.var)
                end
            end
        end
        g.spdT, g.spd = 0, 0
        g.pwT, g.pw = 0, 0
        g.batT, g.bat, g.batValid = 0, 0, false
        g.prevSpd, g.accel, g.boost = 0, 0, false
        g.blinkT, g.bootMs = 0, 0
        g.gearFlash, g.gearTxt = 0, nil
        g.locked = false
        g.lockKnown = false
        g.carFirst = true
        g.lockT = 0
        g.lastInfo = nil
        g.clearMsg, g.clearColor = nil, nil
        g.stale = false
        g.dashShown = false
        g.fxAcc, g.fxStepAcc, g.bigAcc = 0, 0, 0
        g.fxRedraw = false
        g.staOk = false
        g.cfgStaOk = false
        g.on = false
        g.cfgOn = false
        active = 0
        if g.glowOn then
            LV.obj_set_hidden(ui.glow, true)
        end
        if g.hbOn then
            LV.obj_set_hidden(ui.hb, true)
        end
        resetCache()
        sceneSet("none")
        if ui.cont then
            LV.obj_set_pos(ui.cont, 0, 0)
            LV.obj_set_style_local_opa_scale(ui.cont, MAIN_PART, ST_DEF, 255)
        end
        if ui.dash then
            LV.obj_set_style_local_opa_scale(ui.dash, MAIN_PART, ST_DEF, 255)
        end
        if ui.lockLayer then
            LV.obj_set_style_local_opa_scale(ui.lockLayer, MAIN_PART, ST_DEF, 255)
        end
        if ui.car then
            carSnap(CAR_X, 255)
        end
    end

    -- 把缓动显示值直接落到目标值(恢复现场后数值立即正确, 不出现从 0 爬升)
    local function snapValues()
        g.spd, g.pw, g.bat = g.spdT, g.pwT, g.batT
        g.prevSpd, g.accel = g.spd, 0
        g.bootMs = 0
    end

    local inst
    inst = {
        id = "apex",
        name = "APEX",
        alive = true,
        setInstant = function(on)
            instant = on and true or false
        end,
        resetRuntime = resetRuntime,
        snapValues = snapValues,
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
        carFx = carFx,
        uiImageInfo = uiImageInfo,
        uiImagePath = uiImagePath,
        uiImageSave = uiImageSave,
        uiImageReset = uiImageReset,
        applyColors = applyColors,
        destroy = function()
            if not alive then
                return
            end
            alive = false
            inst.alive = false
            liveInstances[inst] = nil
            -- 关键: LuatOS 的 canvas_set_buffer 会给 canvas 装上 _canvas_gc,
            -- 删除对象(LV_SIGNAL_CLEANUP)时 lu_heap_free(ext->dsc.data) 释放的正是
            -- zbuff 自己的缓冲; 之后 Lua GC 回收 zbuff 会再 free 一次 → 堆损坏/崩溃。
            -- 删除前把 canvas 信号回调换成空函数, 让缓冲只由 zbuff 的 GC 释放。
            if ui.cv and LV.obj_set_signal_cb then
                pcall(LV.obj_set_signal_cb, ui.cv, noop)
            end
            -- 先停掉各对象上仍在运行的动画副本(否则动画还会用已删除的对象回调)
            if LV.anim_del then
                for i = 1, #animList do
                    local a = animList[i]
                    if type(a) == "table" and a.var then
                        pcall(LV.anim_del, a.var)
                    end
                end
            end
            -- 整体删除控件树(仪表盘顶层容器 + 懒创建的配置页)
            if LV.obj_del then
                if ui.cont then
                    pcall(LV.obj_del, ui.cont)
                end
                if ui.cfg then
                    pcall(LV.obj_del, ui.cfg)
                end
            end
            -- 释放常驻动画模板
            if LV.anim_free then
                for i = 1, #animList do
                    local a = animList[i]
                    local t = type(a) == "table" and a.tpl or a
                    if t then
                        pcall(LV.anim_free, t)
                    end
                end
            end
            animList = {}
            active = 0
        end,
    }
    liveInstances[inst] = true
    return inst
end

------------------------------------------------------------
-- 配色读取/应用/恢复(模块级: 直接操作 C 并刷新所有活跃实例)
------------------------------------------------------------
function uiThemeGet()
    local out = {}
    for i = 1, #THEME_KEYS do
        local k = THEME_KEYS[i]
        out[k] = fmt("%06x", C[k])
    end
    return out
end

-- 网页应用配色: 校验 → 写 /ui_theme.json → 运行时立即生效
function uiThemeApply(t)
    if type(t) ~= "table" then
        return false, "参数错误"
    end
    local update = {}
    local n = 0
    for i = 1, #THEME_KEYS do
        local k = THEME_KEYS[i]
        local v = t[k]
        if v ~= nil then
            local c = parseColor(v)
            if not c then
                return false, "颜色格式错误: " .. k .. "（需 6 位十六进制）"
            end
            update[k] = c
            n = n + 1
        end
    end
    if n == 0 then
        return false, "没有可应用的配色项"
    end
    for k, c in pairs(update) do
        C[k] = c
    end
    refreshDerivedColors()
    colorCache = {}

    local saved = false
    if io and io.writeFile and json and json.encode then
        local ok, r = pcall(io.writeFile, UI_THEME_FILE, json.encode(uiThemeGet()))
        saved = ok and r and true or false
    end
    if not saved then
        log.warn("nbdash", "主题保存失败(仅本次运行生效)")
    end
    applyAllColors()
    if saved then
        return true, "已保存并应用"
    end
    return true, "已应用(保存失败, 重启后可能失效)"
end

-- 恢复默认配色: 删 /ui_theme.json + 复位 C + 立即重绘
function uiThemeReset()
    for k, v in pairs(THEME_DEFAULT) do
        C[k] = v
    end
    refreshDerivedColors()
    colorCache = {}
    if os and os.remove and fileExists(UI_THEME_FILE) then
        pcall(os.remove, UI_THEME_FILE)
    end
    applyAllColors()
    return true, "已恢复默认配色"
end

------------------------------------------------------------
-- 单主题运行期状态: 常驻实例 + 一键预览(同一实例的演示模式, 不建第二棵树)
------------------------------------------------------------
local S = {
    inst = nil,
    page = "none",            -- none / cfg / dash
    staTxt = "", staCol = nil,
    cfgTxt = nil, cfgCol = nil,
    dashInfo = nil,           -- 最近一份遥测（预览结束后恢复）
    lastLocked = nil,         -- 最近遥测的锁车状态（离线恢复时判断该停在锁车还是仪表页）
    cleared = true,
    clearMsg = "等待数据", clearCol = nil,
    preview = nil,            -- { demo, t, frame, duration, phase, curPhase, offline }
}

local function buildInstance()
    local ok, inst = pcall(newInstance)
    if not ok or type(inst) ~= "table" then
        log.error("nbdash", "创建 APEX 实例失败", tostring(inst))
        return nil, tostring(inst)
    end
    return inst
end

-- 把缓存的页面/状态重放到实例（预览结束后恢复常驻现场）
--   注意: 同一实例刚跑完演示, 控件树可能停在演示数据上, 因此这里按 S 完整回放,
--   并配合 snapValues 让读数直接落到目标值。
local function restoreState(inst)
    if inst.setSta then
        inst.setSta(S.staTxt, S.staCol)
    end
    -- 先显示配置页(部分主题的 setCfgSta 需要页面已创建)，再回填状态行
    if S.page == "cfg" and inst.configShow then
        inst.configShow(true)
    end
    if inst.setCfgSta and S.cfgTxt ~= nil then
        inst.setCfgSta(S.cfgTxt, S.cfgCol)
    end
    if S.page == "dash" and inst.dashShow then
        inst.dashShow(true)
    elseif S.page == "none" then
        if inst.configShow then inst.configShow(false) end
        if inst.dashShow then inst.dashShow(false) end
    end
    if inst.refreshCfg then
        inst.refreshCfg()
    end
    if S.cleared then
        -- 离线恢复: 之前已解锁过 → 停在仪表页显示离线读数; 否则保持锁车画面(同断链前状态)
        if S.page == "dash" and S.lastLocked == false and inst.updateDash then
            inst.updateDash({ locked = false, speed = 0, power = 0 })
        end
        if inst.dashClear then
            inst.dashClear(S.clearMsg or "等待数据", S.clearCol)
        end
    elseif S.dashInfo and inst.updateDash then
        inst.updateDash(S.dashInfo)
    end
    if inst.snapValues then
        inst.snapValues()
    end
    if inst.uiTick then
        inst.uiTick(0)
    end
end

-- 结束演示并恢复常驻现场(瞬时完成, 不播放补间/点火扫表, 不创建任务)
local function restoreLive(inst)
    if not inst then
        return
    end
    inst.setInstant(true)
    inst.resetRuntime()
    local ok, err = pcall(restoreState, inst)
    if not ok then
        log.warn("nbdash", "预览结束后恢复状态失败", tostring(err))
    end
    inst.setInstant(false)
end

local function stopPreview(reason)
    local p = S.preview
    if not p then
        return false
    end
    S.preview = nil
    restoreLive(S.inst)
    log.info("nbdash", "主题预览结束", tostring(reason or ""))
    return true
end

local function previewAdvance(dt)
    local p = S.preview
    if not p then
        return
    end
    p.t = p.t + dt
    if p.t >= p.duration then
        stopPreview("done")
        return
    end
    local inst = S.inst
    inst.uiTick(dt)
    p.frame = p.frame + 1
    if p.frame >= 5 then
        p.frame = 0
        local demo = p.demo
        local tt = math.fmod(p.t, demo.CYCLE)
        local ph = demo.phase(tt)
        if ph ~= p.curPhase then
            p.curPhase = ph
            p.phase = ph
            log.info("nbdash-preview", string.format("t=%.1fs %s", p.t, ph))
        end
        local info, off = demo.snap(tt)
        if off then
            if not p.offline then
                p.offline = true
                inst.setSta("断开, 自动重连")
                inst.dashClear("离线, 自动重连中…")
            end
        else
            if p.offline then
                p.offline = false
                inst.setSta("在线")
            end
            inst.updateDash(info)
        end
    end
end

------------------------------------------------------------
-- 公开 API：状态转发（main.lua / wlanfuc.lua 调用）
------------------------------------------------------------
function setSta(txt, color)
    S.staTxt = tostring(txt or "")
    S.staCol = color
    local inst = S.inst
    if inst and not S.preview and inst.setSta then
        local ok, err = pcall(inst.setSta, txt, color)
        if not ok then
            log.warn("nbdash", "setSta 出错", tostring(err))
        end
    end
end

function setCfgSta(txt, color)
    S.cfgTxt = tostring(txt or "")
    S.cfgCol = color
    local inst = S.inst
    if inst and not S.preview and inst.setCfgSta then
        local ok, err = pcall(inst.setCfgSta, txt, color)
        if not ok then
            log.warn("nbdash", "setCfgSta 出错", tostring(err))
        end
    end
end

function refreshCfg()
    local inst = S.inst
    if inst and not S.preview and inst.refreshCfg then
        local ok, err = pcall(inst.refreshCfg)
        if not ok then
            log.warn("nbdash", "refreshCfg 出错", tostring(err))
        end
    end
end

function configShow(on)
    on = on and true or false
    if on then
        S.page = "cfg"
    elseif S.page == "cfg" then
        S.page = "none"
    end
    local inst = S.inst
    if inst and not S.preview and inst.configShow then
        local ok, err = pcall(inst.configShow, on)
        if not ok then
            log.warn("nbdash", "configShow 出错", tostring(err))
        end
    end
end

function cfgVisible()
    local inst = S.inst
    if inst and inst.cfgVisible then
        local ok, v = pcall(inst.cfgVisible)
        if ok then
            return v and true or false
        end
    end
    return false
end

function dashShow(on)
    on = on and true or false
    if on then
        S.page = "dash"
    elseif S.page == "dash" then
        S.page = "none"
    end
    local inst = S.inst
    if inst and not S.preview and inst.dashShow then
        local ok, err = pcall(inst.dashShow, on)
        if not ok then
            log.warn("nbdash", "dashShow 出错", tostring(err))
        end
    end
end

function dashVisible()
    local inst = S.inst
    if inst and inst.dashVisible then
        return inst.dashVisible() and true or false
    end
    return false
end

function updateDash(info)
    if type(info) ~= "table" then
        return
    end
    -- 直接保存引用(主循环每次 nbdash.info() 都是新表, 不会被改写), 避免每 150ms 拷贝分配
    S.dashInfo = info
    S.cleared = false
    if info.locked ~= nil then
        S.lastLocked = info.locked and true or false
    end
    local inst = S.inst
    -- 预览(演示模式)期间不改动控件树, 只记录最新遥测, 结束后由 restoreState 回放
    -- 热路径: 主循环/演示入口外层均有 pcall 错误边界, 不再套内层 pcall
    if inst and not S.preview then
        inst.updateDash(info)
    end
end

function dashClear(msg, color)
    S.cleared = true
    S.clearMsg = msg or "离线"
    S.clearCol = color
    S.dashInfo = nil
    local inst = S.inst
    if inst and not S.preview then
        inst.dashClear(msg, color)
    end
end

function uiTick(dt)
    dt = tonumber(dt) or 0
    if S.preview then
        local ok, err = pcall(previewAdvance, dt)
        if not ok then
            log.error("nbdash", "主题预览运行出错, 已停止预览", tostring(err))
            stopPreview("error")
        end
        return
    end
    local inst = S.inst
    if inst then
        inst.uiTick(dt) -- 外层 main/uiRefreshTick 已有 pcall, 热路径不再重复套 pcall
    end
end

------------------------------------------------------------
-- 图片接口转发
------------------------------------------------------------
local function fallbackImageInfo()
    local size = 0
    if io and io.fileSize then
        local ok, n = pcall(io.fileSize, "/luadb/car.png")
        if ok then
            size = tonumber(n) or 0
        end
    end
    return {
        car = { custom = false, path = "/luadb/car.png", size = size, ver = "builtin:0" },
        bg = { custom = false, path = "", size = 0, ver = "builtin:0" },
    }
end

function uiImageInfo()
    local inst = S.inst
    if inst and inst.uiImageInfo then
        local ok, v = pcall(inst.uiImageInfo)
        if ok and type(v) == "table" then
            return v
        end
    end
    return fallbackImageInfo()
end

function uiImagePath(kind)
    local inst = S.inst
    if inst and inst.uiImagePath then
        local ok, v = pcall(inst.uiImagePath, kind)
        if ok then
            return v
        end
    end
    if kind == "car" then
        return "/luadb/car.png"
    end
    return nil
end

function uiImageSave(kind, data)
    local inst = S.inst
    if inst and inst.uiImageSave then
        local ok, a, b = pcall(inst.uiImageSave, kind, data)
        if ok then
            return a, b
        end
        return false, "保存失败: " .. tostring(a)
    end
    return false, "当前主题不支持自定义图片"
end

function uiImageReset(kind)
    local inst = S.inst
    if inst and inst.uiImageReset then
        local ok, a, b = pcall(inst.uiImageReset, kind)
        if ok then
            return a, b
        end
        return false, "操作失败: " .. tostring(a)
    end
    return false, "当前主题不支持自定义图片"
end

------------------------------------------------------------
-- 一键预览: 同一实例进入演示模式, 播放 thm_demo 虚拟时间轴
--   不新建第二棵控件树 / 第二块 zbuff; 预览期间 S 继续缓存实时状态(不写入控件树),
--   结束/停止后瞬时复位并回放常驻现场
------------------------------------------------------------
local function enterDemo(inst, demo)
    inst.setInstant(true)
    inst.resetRuntime()
    inst.configShow(false)
    inst.dashShow(false)
    inst.setSta("在线")
    inst.dashShow(true)
    local info0 = demo.snap(0)
    if info0 then
        inst.updateDash(info0)
    end
end

function uiPreviewActive()
    return S.preview ~= nil
end

function uiPreviewStatus()
    local p = S.preview
    if not p then
        return nil
    end
    local left = p.duration - p.t
    if left < 0 then
        left = 0
    end
    return {
        name = "APEX",
        elapsed = floor(p.t * 10 + 0.5) / 10,
        total = p.duration,
        left = ceil(left),
        phase = p.phase or "",
    }
end

-- 启动预览: sec 为预览秒数(默认一轮演示 34s, 限制 5..120)
function uiPreviewStart(sec)
    stopPreview("replace")
    local inst = S.inst
    if not inst then
        return false, "UI 未就绪"
    end
    local demo = loadDemo()
    local dur = tonumber(sec) or demo.CYCLE
    if dur < 5 then
        dur = 5
    elseif dur > 120 then
        dur = 120
    end
    local initOk, initErr = pcall(enterDemo, inst, demo)
    if not initOk then
        log.error("nbdash", "预览初始化失败", tostring(initErr))
        restoreLive(inst)
        return false, "预览初始化失败: " .. tostring(initErr)
    end
    S.preview = {
        demo = demo,
        t = 0,
        frame = 0,
        duration = dur,
        phase = demo.phase(0),
        curPhase = "",
        offline = false,
    }
    log.info("nbdash", "开始预览 APEX", "时长", dur, "秒")
    return true, "开始预览 APEX（" .. dur .. " 秒）"
end

function uiPreviewStop()
    local was = stopPreview("stop")
    return was, was and "已停止预览" or "当前没有预览"
end

------------------------------------------------------------
-- 开机加载: 创建常驻 APEX 实例
------------------------------------------------------------
local function boot()
    local inst, err = buildInstance()
    if not inst then
        log.error("nbdash", "APEX 实例创建失败, UI 不可用", tostring(err))
        return
    end
    S.inst = inst
    log.info("nbdash", "已加载 UI 主题: APEX")
end

boot()
