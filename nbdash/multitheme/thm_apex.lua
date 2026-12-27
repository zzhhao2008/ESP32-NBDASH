------------------------------------------------------------
-- nbdash 主题模块 · APEX 竞速舱（320x240, LVGL 7.4）
--   由 multitheme/ui.lua 通过写死的 require "thm_apex" 加载；
--   每个实例独立持有配色/图片清单/动画模板与控件树，destroy() 整体清理。
--   实例接口与其它主题一致（见 readme.md「主题模块接口」）。
------------------------------------------------------------
local M = {
    id = "apex",
    name = "APEX",
    desc = "竞速舱：200° 速度主弧 / 粒子速度线 / 点火扫表",
    order = 2,
    caps = { colors = true, images = true },
}

local F = {
    z12 = lvgl.font_get("opposans_m_12"),
    z16 = lvgl.font_get("opposans_m_16"),
    z22 = lvgl.font_get("opposans_m_22")
}
F.jbm56 = lvgl.font_load("/luadb/JBM56.bin") or F.z22

-- 空信号回调: 删除 canvas 前替换 LuatOS 的 _canvas_gc(见 destroy 注释)
local function noop() end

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
    -- 预览模式: 不播锁车/解锁补间与入场滑动，场景直接切换(预览由虚拟时间轴驱动，
    -- 不依赖 sys.wait 任务/动画模板，避免底层动画时序或模板问题把预览卡在第一幕)
    local previewMode = type(opts) == "table" and opts.preview and true or false

------------------------------------------------------------
-- 配色 / 字体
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
        v = math.floor(v)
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
    manifest.seq = math.floor(seq)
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

-- 环内纵向(相对弧心)
local SPD_DY = -12                               -- JBM56 车速
local UNIT_DY = 22                               -- km/h
local STATE_DY = 40                              -- 行驶状态

-- 顶栏
local RAIL_Y = 20
local RAIL_ACC_W = 46
local DOT_X, DOT_Y, DOT_SZ = 8, 6, 8
local STA_X, STA_Y = 21, 2

-- 左列: 电量 / 电压 / 电流
local BAT_CAP_Y = 28
local BAT_BIG_X, BAT_TOP = 4, 36                 -- JBM56 顶(行盒顶)
local SEG_X, SEG_Y, SEG_W, SEG_H, SEG_GAP, SEG_N = 6, 98, 5, 8, 2, 8
local VOLT_CAP_Y, VOLT_VAL_Y = 117, 131
local CURR_CAP_Y, CURR_VAL_Y = 156, 170

-- 右列: 档位徽标 / 续航 / 里程 / 骑行
local GEAR_X, GEAR_Y, GEAR_SZ = 266, 24, 46
local COL_R_CAP, COL_R_VAL = 264, 260
local RANGE_CAP_Y, RANGE_VAL_Y = 96, 110
local TRIP_CAP_Y, TRIP_VAL_Y = 144, 158
local RIDE_CAP_Y, RIDE_VAL_Y = 192, 206

-- 底栏: 功率(中心零点双向条 + 文字)
local PB_X, PB_Y, PB_W, PB_H = 62, 217, 96, 10
local PB_CX = PB_X + PB_W / 2                    -- 110
local PB_HALF = 46                               -- 单侧最大填充宽
local PWR_TXT_X, PWR_TXT_Y = 166, 211

-- 粒子/刻度画布 = 主弧外接方框(182 可被 14 整除 → 13 次写满)
local FX_W, FX_H, FX_X, FX_Y = ARC_SZ, ARC_SZ, ARC_X, ARC_Y
local FX_CX, FX_CY = CXC - FX_X, CYC - FX_Y      -- 画布内弧心 (91, 91)
local FILL_ROWS = 14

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

local function setColor(o, c)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
end

local function setFont(o, f)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, f)
end

-- 主题相关控件登记(网页改配色时无需重建 UI, 直接改样式)
local skin = { dim = {}, panel = {}, track = {}, barbg = {}, bg = {}, cfg = {} }
local function skinAdd(list, o)
    list[#list + 1] = o
    return o
end

-- 圆角纯色块(无边框/无内边距)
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

-- 文本 label(align 为空时只创建不定位)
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

-- 分级配色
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
    sec = math.floor(sec or 0)
    local m = math.floor(sec / 60)
    local h = math.floor(m / 60)
    if h > 0 then
        return string.format("%dh%02dm", h, m % 60)
    end
    return string.format("%dm", m)
end

-- 里程类数值: <100 保留 1 位小数, 否则取整(防右列溢出); 上限 999
local function fmtDist(v)
    v = tonumber(v) or 0
    if v > 999 then
        v = 999
    end
    if v >= 100 then
        return string.format("%d", math.floor(v + 0.5))
    end
    return string.format("%.1f", v)
end

-- 衍生色(随主题/底色联动)
local function tickDimCol()
    return mixColor(C.dim, C.bg, 0.52)
end
local function tickRedCol()
    return mixColor(C.red, C.bg, 0.50)
end
local function redlineCol()
    return mixColor(C.red, C.track, 0.42)
end

------------------------------------------------------------
-- 运行期状态(目标值由 updateDash 写, 显示值由 uiTick 缓动)
------------------------------------------------------------
local g = {
    on = false, -- 仪表盘可见
    stale = false,
    -- 目标值 / 平滑显示值
    spdT = 0, spd = 0,
    pwT = 0, pw = 0,
    batT = 0, bat = 0, batValid = false,
    prevSpd = 0, accel = 0, boost = false,
    blinkT = 0,
    at = 0, fxT = 0, -- 运行时钟(告警/呼吸/光晕相位)
    bootMs = 0, -- 点火扫表剩余毫秒
    gearFlash = 0, gearTxt = nil,
    -- 顶栏
    staTxt = "", staArg = nil,
    -- 场景
    scene = "none", -- none / dash / lock
    sceneBusy = false,
    sceneTarget = nil, -- 场景补间目标("lock"/"dash")
    sceneDeadline = nil, -- 补间兜底截止时刻(mcu.ticks, uiTick 到点直接落位)
    sceneGen = 0, -- 场景代次: 新补间/取消时自增, 迟到的 sys.wait 任务据此退出
    lockKnown = false, -- 是否已经知道锁车状态(第一份遥测之后)
    carFirst = true, -- 下一份快照只同步状态, 不播动画
    lockT = 0,
    -- 数据缓存
    lastInfo = nil,
    clearMsg = nil,
    -- 粒子
    fxOn = false, bgOn = false,
    fxAcc = 0, hbAcc = 0, fxRedraw = false,
    -- 渲染缓存(变化才调 LVGL)
    lastSpdTxt = "", lastSpdColor = -1,
    lastArcV = -1, lastArcColor = -1, lastArcHide = nil,
    lastPwrSide = -2, lastPwrFillW = -1, lastPwrFillCol = -1,
    lastPwrTxt = "", lastPwrColor = -1,
    lastGearTxt = nil, lastGearCol = -1, lastGearStep = -1,
    lastStateTxt = "", lastStateCol = -1,
    lastBatBig = "", lastBatBigCol = -1, lastBatFullCol = -1,
    lastBatSegN = -1, lastBatSegCol = -1,
    lastVoltTxt = nil, lastVoltCol = -1,
    lastCurTxt = nil, lastCurCol = -1,
    lastRangeTxt = nil, lastRangeUnitHide = nil, lastRangeCol = -1,
    lastTripTxt = nil, lastTripUnitHide = nil, lastTripCol = -1,
    lastRideTxt = nil, lastRideCol = -1,
    lastDotOpa = -1, lastLockOpa = -1,
    lastTickLit = -1,
    fillPat = nil, fillOK = false
}

local function resetCache()
    g.lastSpdTxt, g.lastSpdColor = "", -1
    g.lastArcV, g.lastArcColor, g.lastArcHide = -1, -1, nil
    g.lastPwrSide, g.lastPwrFillW, g.lastPwrFillCol = -2, -1, -1
    g.lastPwrTxt, g.lastPwrColor = "", -1
    g.lastGearTxt, g.lastGearCol, g.lastGearStep = nil, -1, -1
    g.lastStateTxt, g.lastStateCol = "", -1
    g.lastBatBig, g.lastBatBigCol, g.lastBatFullCol = "", -1, -1
    g.lastBatSegN, g.lastBatSegCol = -1, -1
    g.lastVoltTxt, g.lastVoltCol = nil, -1
    g.lastCurTxt, g.lastCurCol = nil, -1
    g.lastRangeTxt, g.lastRangeUnitHide, g.lastRangeCol = nil, nil, -1
    g.lastTripTxt, g.lastTripUnitHide, g.lastTripCol = nil, nil, -1
    g.lastRideTxt, g.lastRideCol = nil, -1
    g.lastTickLit = -1
end

------------------------------------------------------------
-- FX 画布: 刻度 / 速度线粒子 / 回收线 / 光晕 / 待机心跳
------------------------------------------------------------
local CF_TRUE_COLOR = 4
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
    dsc.color = col or lvgl.color_hex(C.spark)
    dsc.width = wi
    dsc.opa = op
    lvgl.canvas_draw_line(cv, pts, 2, dsc)
end

-- 让 LVGL 自己把"页面底色"画进画布, 再把写下的两个字节原样读回来:
-- 不用猜 RGB565 字节序, 也不受 LV_COLOR_16_SWAP 影响; 失败退回 bgPattern。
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
    log.warn("nbdash", "画布底色取样失败, 退回按 color_hex 拼")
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

-- 刻度几何(预计算): 每 5km/h 一根, 整十加粗加长; >=62 为红线区
local ticks = {}
do
    for v = 0, SPD_MAX, 5 do
        local a = math.rad(A0 + A_SWEEP * v / SPD_MAX)
        local ca, sa = math.cos(a), math.sin(a)
        local r0 = (v % 10 == 0) and 63 or 67
        ticks[#ticks + 1] = {
            x1 = FX_CX + r0 * ca, y1 = FX_CY + r0 * sa,
            x2 = FX_CX + 72 * ca, y2 = FX_CY + 72 * sa,
            v = v, major = (v % 10 == 0), red = (v >= REDLINE)
        }
    end
end

local function canvasTicks(cv, litV, tier, dimCol, redCol)
    for i = 1, #ticks do
        local tk = ticks[i]
        local col, opa = dimCol, 255
        if tk.red then
            col = redCol
        end
        if tk.v > 0 and tk.v <= litV then
            col = tk.red and C.red or tier
            opa = 245
        end
        drawLine(cv, tk.x1, tk.y1, tk.x2, tk.y2, tk.major and 2 or 1, opa, col)
    end
end

local MAX_PARTS = 38
local parts = {}
local function spawnStreak(mode, k)
    local side = (math.random() < 0.5) and -1 or 1
    local y = FX_CY - 46 + math.random() * 84
    if mode == 2 then
        -- 动能回收: 从外圈向弧心收束的绿色能量线
        local r = 62 + math.random() * 22
        local v = 180 + 220 * math.random()
        parts[#parts + 1] = {
            x = FX_CX + side * r, y = y,
            vx = -side * v, vy = (FX_CY - y) * 0.6,
            age = 0, life = 0.24 + 0.26 * math.random(),
            a0 = 150 + 100 * math.random(), w = (math.random() < 0.28) and 3 or 2, mode = 2
        }
    else
        -- 行驶: 自车速两侧向外掠出的速度线
        local x0 = FX_CX + side * (28 + math.random() * 22)
        local v = (150 + 560 * k) * (0.70 + 0.60 * math.random())
        parts[#parts + 1] = {
            x = x0, y = y, vx = side * v, vy = (math.random() - 0.5) * 90 * (0.3 + k),
            age = 0, life = 0.22 + 0.30 * math.random(),
            a0 = 150 + 100 * math.random(), w = (math.random() < 0.28) and 3 or 2, mode = 1
        }
    end
end

local function stepStreaks(dt, mode, k, pw)
    if mode == 1 or mode == 2 then
        local rate
        if mode == 2 then
            rate = 24 + 28 * math.min(math.abs(pw), POWER_MAX) / 1000
        else
            rate = 10 + 78 * k
        end
        if rate > 70 then
            rate = 70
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
            if p.x < -10 or p.x > FX_W + 10 or p.y < -10 or p.y > FX_H + 10 then
                table.remove(parts, i)
            end
        end
        i = i - 1
    end
end

local function drawStreaks(cv, boost, k)
    local t1 = 0.04
    local t2 = 0.04 + 0.035 * k
    for i = 1, #parts do
        local p = parts[i]
        local fade = clamp(p.age / 0.04, 0, 1) * clamp((p.life - p.age) / (p.life * 0.5), 0, 1)
        local ex = math.min(p.x, FX_W - p.x, p.y, FX_H - p.y) / 12
        if ex < 0 then
            ex = 0
        elseif ex > 1 then
            ex = 1
        end
        local a = p.a0 * fade * ex
        if a > 10 then
            local col
            if p.mode == 2 then
                col = C.green
            elseif boost then
                col = C.sparkBoost
            else
                col = C.spark
            end
            local tt = (p.mode == 2) and 0.04 or t2
            local th = (p.mode == 2) and 0.02 or t1
            local xt, yt = p.x - p.vx * tt, p.y - p.vy * tt
            local xh, yh = p.x - p.vx * th, p.y - p.vy * th
            if a > 90 then
                drawLine(cv, xt, yt, xh, yh, 1, a * 0.35, col) -- 尾段: 细淡
            end
            drawLine(cv, xh, yh, p.x, p.y, p.w, a, col) -- 头段: 粗亮
        end
    end
end

-- 弧后光晕(加速/大功率): 沿当前指示弧的宽半透明折线, 位于弧之下形成辉光
local function drawHalo(cv, sweepK, opa)
    local aEnd = A0 + A_SWEEP * clamp(sweepK, 0, 1)
    local px, py
    local a = A0
    while a <= aEnd + 0.001 do
        local r = math.rad(a)
        local x, y = FX_CX + ARC_MID * math.cos(r), FX_CY + ARC_MID * math.sin(r)
        if px then
            drawLine(cv, px, py, x, y, 22, opa, C.sparkBoost)
        end
        px, py = x, y
        a = a + 10
    end
    if px then
        local r = math.rad(aEnd)
        drawLine(cv, px, py, FX_CX + ARC_MID * math.cos(r), FX_CY + ARC_MID * math.sin(r), 22, opa, C.sparkBoost)
    end
end

-- 待机心跳: 弧起点(左下)呼吸光点, 由两笔圆头粗线叠成圆点
local function drawHeartbeat(cv, pulse)
    local r0 = math.rad(A0)
    local x = FX_CX + 85.5 * math.cos(r0)
    local y = FX_CY + 85.5 * math.sin(r0)
    local rad = 2 + math.floor(pulse * 2)
    drawLine(cv, x, y - rad, x, y + rad, rad + 2, 60 + 180 * pulse, C.accent)
    drawLine(cv, x - rad, y, x + rad, y, rad + 2, 60 + 180 * pulse, C.accent)
end

local function drawFx(tier, k, boostFx, hb)
    local cv = ui.cv
    clearCanvas()
    canvasTicks(cv, g.spd, tier, tickDimCol(), tickRedCol())
    if hb then
        drawHeartbeat(cv, 0.5 + 0.5 * math.sin(g.fxT * 3.4))
    end
    if boostFx then
        drawHalo(cv, k, 40 + (0.5 + 0.5 * math.sin(g.fxT * 13.0)) * 55)
    end
    drawStreaks(cv, g.boost, k)
end

------------------------------------------------------------
-- 补间模板: 常驻 lv_anim(回调只建一次, 反复复用, 避免 registry 泄漏)
------------------------------------------------------------
-- 横移 + 透明度(入场滑入用): run(x0, x1, ms)
local function mkSlider(obj)
    local tpl = lvgl.anim_create()
    animList[#animList + 1] = { tpl = tpl, var = obj }
    local st = { x0 = 0, x1 = 0 }
    lvgl.anim_set_var(tpl, obj)
    lvgl.anim_set_exec_cb(tpl, function(_, v)
        if not alive then return end
        local t = v / 1000
        lvgl.obj_set_pos(obj, math.floor(st.x0 + (st.x1 - st.x0) * t + 0.5), 0)
        lvgl.obj_set_style_local_opa_scale(obj, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT,
            math.floor(255 * t + 0.5))
    end)
    return function(from, to, ms)
        if not alive then return end
        st.x0, st.x1 = from, to
        lvgl.obj_set_pos(obj, from, 0)
        lvgl.obj_set_style_local_opa_scale(obj, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.anim_set_values(tpl, 0, 1000)
        lvgl.anim_set_time(tpl, ms or 260)
        lvgl.anim_set_path_str(tpl, "ease_out")
        lvgl.anim_start(tpl)
    end
end

-- 通用"横移 + 透明度"补间: run(x0, x1, o0, o1, ms, path)
local function mkTween(obj, y)
    local tpl = lvgl.anim_create()
    animList[#animList + 1] = { tpl = tpl, var = obj }
    local st = { x0 = 0, x1 = 0, o0 = 0, o1 = 0 }
    lvgl.anim_set_var(tpl, obj)
    lvgl.anim_set_exec_cb(tpl, function(_, v)
        if not alive then return end
        local t = v / 1000
        lvgl.obj_set_pos(obj, math.floor(st.x0 + (st.x1 - st.x0) * t + 0.5), y)
        lvgl.obj_set_style_local_opa_scale(obj, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT,
            math.floor(st.o0 + (st.o1 - st.o0) * t + 0.5))
    end)
    return function(x0, x1, o0, o1, ms, path)
        if not alive then return end
        st.x0, st.x1, st.o0, st.o1 = x0, x1, o0, o1
        lvgl.obj_set_pos(obj, x0, y)
        lvgl.obj_set_style_local_opa_scale(obj, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, o0)
        lvgl.anim_set_values(tpl, 0, 1000)
        lvgl.anim_set_time(tpl, ms or 400)
        lvgl.anim_set_path_str(tpl, path or "ease_out")
        lvgl.anim_start(tpl)
    end
end

------------------------------------------------------------
-- 自定义背景图模式
--   背景图生效时: 面板/徽标底透明, 隐藏粒子画布(不透明位图会压住背景图);
--   移除背景后恢复。
------------------------------------------------------------
local function applyBgMode()
    local on = (manifest.bg ~= nil) and (ui.bgImg ~= nil)
    g.bgOn = on
    local opa = on and lvgl.OPA_TRANSP or 255
    for _, o in ipairs(skin.panel) do
        lvgl.obj_set_style_local_bg_opa(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
    end
    if ui.gbEdge then
        lvgl.obj_set_hidden(ui.gbEdge, on)
    end
    if ui.cv then
        lvgl.obj_set_hidden(ui.cv, on)
    end
    if on then
        parts = {}
        g.fxAcc = 0
    elseif g.fxOn then
        clearCanvas()
        g.fxRedraw = true
    end
    g.lastGearCol = -1
end

------------------------------------------------------------
-- 创建界面
------------------------------------------------------------
local host = root -- 控件父对象(当前实例根容器; 建好 cont 后切换)
local sceneSet -- 前向声明(定义在场景切换段)
local renderPowerBar, renderGear -- 前向声明(定义在分项渲染段)

local function buildUI()
    ui.elems = ui.elems or {}
    ui.scr = root
    lvgl.obj_set_style_local_bg_color(host, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    -- 根容器: 入场滑入 + 淡入(不透明度级联到子控件)
    local cont = lvgl.cont_create(host, nil)
    lvgl.obj_set_size(cont, 320, 240)
    lvgl.obj_set_pos(cont, 0, 0)
    lvgl.obj_set_style_local_pad_all(cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.cont = cont
    ui.contSlide = mkSlider(cont)
    ui.elems[1] = cont

    -- 自定义背景图: 压在容器最底层(仪表/锁车场景都在它之上)
    local bgImg = lvgl.img_create(cont, nil)
    lvgl.obj_set_pos(bgImg, 0, 0)
    lvgl.obj_set_hidden(bgImg, true)
    ui.bgImg = bgImg
    if manifest.bg then
        lvgl.img_set_src(bgImg, manifest.bg)
        lvgl.obj_set_hidden(bgImg, false)
    end

    -- 仪表层: 读数全部挂这里, 锁车时整层隐藏
    local dash = lvgl.cont_create(cont, nil)
    lvgl.obj_set_size(dash, 320, 240)
    lvgl.obj_set_pos(dash, 0, 0)
    lvgl.obj_set_style_local_pad_all(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.dash = dash
    ui.dashFade = mkTween(dash, 0) -- 只用于整体淡入淡出(x 恒为 0)

    -- ① FX 画布(最底层): 刻度 + 粒子 + 光晕 + 心跳
    local buf = zbuff.create({ FX_W, FX_H, 16 }, 0, zbuff.HEAP_AUTO)
    if buf then
        local cv = lvgl.canvas_create(dash, nil)
        lvgl.canvas_set_buffer(cv, buf, FX_W, FX_H, CF_TRUE_COLOR)
        lvgl.obj_set_pos(cv, FX_X, FX_Y)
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

    -- ② 速度主弧: 底槽 → 红线区 → 指示弧
    ui.trk = skinAdd(skin.track, mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, 100, C.track))
    ui.rl = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, RED_START, A_END, 100, redlineCol())
    ui.arc = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, 0, C.accent)
    lvgl.obj_set_hidden(ui.arc, true)

    -- ③ 环内: 车速 / km/h / 状态
    ui.spd = mkLabel(dash, "--", F.jbm56, C.text, nil)
    lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)
    ui.unit = skinAdd(skin.dim, mkLabel(dash, "km/h", F.z12, C.dim, nil))
    lvgl.obj_align(ui.unit, ui.arc, lvgl.ALIGN_CENTER, 0, UNIT_DY)
    ui.state = mkLabel(dash, "", F.z16, C.dim, nil)
    lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)

    -- ④ 左列: 电量(大字 + % / 100% 兜底 + 8 段条) / 电压 / 电流
    skinAdd(skin.dim, mkLabel(dash, "电量", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, BAT_CAP_Y))
    ui.vBatBig = mkLabel(dash, "--", F.jbm56, C.dim, lvgl.ALIGN_IN_TOP_LEFT, BAT_BIG_X, BAT_TOP)
    ui.vBatPct = skinAdd(skin.dim, mkLabel(dash, "%", F.z16, C.dim, nil))
    lvgl.obj_align(ui.vBatPct, ui.vBatBig, lvgl.ALIGN_OUT_RIGHT_TOP, 4, 15)
    lvgl.obj_set_hidden(ui.vBatPct, true)
    ui.vBatFull = mkLabel(dash, "100%", F.z22, C.text, lvgl.ALIGN_IN_TOP_LEFT, 8, 52)
    lvgl.obj_set_hidden(ui.vBatFull, true)
    ui.segs = {}
    for i = 1, SEG_N do
        ui.segs[i] = mkBox(dash, SEG_X + (i - 1) * (SEG_W + SEG_GAP), SEG_Y, SEG_W, SEG_H, 2, C.track)
    end
    skinAdd(skin.dim, mkLabel(dash, "电压", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, VOLT_CAP_Y))
    ui.vVolt = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, VOLT_VAL_Y)
    skinAdd(skin.dim, mkLabel(dash, "电流", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, CURR_CAP_Y))
    ui.vCur = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, CURR_VAL_Y)

    -- ⑤ 右列: 档位徽标(外圈色块 + 内底, 不依赖 border_color) / 续航 / 里程 / 骑行
    ui.gbEdge = mkBox(dash, GEAR_X, GEAR_Y, GEAR_SZ, GEAR_SZ, 11, C.accent)
    ui.gbFill = skinAdd(skin.panel, mkBox(ui.gbEdge, 2, 2, GEAR_SZ - 4, GEAR_SZ - 4, 9, C.panel))
    ui.gear = lvgl.label_create(ui.gbEdge, nil)
    lvgl.label_set_text(ui.gear, "")
    setFont(ui.gear, F.jbm56)
    setColor(ui.gear, C.accent)
    lvgl.obj_align(ui.gear, ui.gbEdge, lvgl.ALIGN_CENTER, 0, 0)
    local capGear = mkLabel(dash, "档位", F.z12, C.dim, nil)
    lvgl.obj_align(capGear, ui.gbEdge, lvgl.ALIGN_OUT_BOTTOM_MID, 0, 4)
    skinAdd(skin.dim, capGear)

    skinAdd(skin.dim, mkLabel(dash, "续航", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, COL_R_CAP, RANGE_CAP_Y))
    ui.vRange = mkLabel(dash, "--", F.z22, C.dim, lvgl.ALIGN_IN_TOP_LEFT, COL_R_VAL, RANGE_VAL_Y)
    ui.vRangeU = skinAdd(skin.dim, mkLabel(dash, "km", F.z12, C.dim, nil))
    lvgl.obj_align(ui.vRangeU, ui.vRange, lvgl.ALIGN_OUT_RIGHT_BOTTOM, 2, -3)
    lvgl.obj_set_hidden(ui.vRangeU, true)

    skinAdd(skin.dim, mkLabel(dash, "里程", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, COL_R_CAP, TRIP_CAP_Y))
    ui.vTrip = mkLabel(dash, "--", F.z22, C.dim, lvgl.ALIGN_IN_TOP_LEFT, COL_R_VAL, TRIP_VAL_Y)
    ui.vTripU = skinAdd(skin.dim, mkLabel(dash, "km", F.z12, C.dim, nil))
    lvgl.obj_align(ui.vTripU, ui.vTrip, lvgl.ALIGN_OUT_RIGHT_BOTTOM, 2, -3)
    lvgl.obj_set_hidden(ui.vTripU, true)

    skinAdd(skin.dim, mkLabel(dash, "骑行", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, COL_R_CAP, RIDE_CAP_Y))
    ui.vRide = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, COL_R_VAL, RIDE_VAL_Y)

    -- ⑥ 底栏: 功率(中心零点双向条, 驱动向右橙 / 回收向左绿)
    ui.pbTrack = skinAdd(skin.barbg, mkBox(dash, PB_X, PB_Y, PB_W, PB_H, 5, C.track))
    ui.pbFillL = mkBox(dash, PB_X, PB_Y, 0, PB_H, 5, C.green)
    ui.pbFillR = mkBox(dash, PB_CX, PB_Y, 0, PB_H, 5, C.orange)
    lvgl.obj_set_hidden(ui.pbFillL, true)
    lvgl.obj_set_hidden(ui.pbFillR, true)
    ui.pbMark = skinAdd(skin.bg, mkBox(dash, PB_CX - 1, PB_Y - 2, 2, PB_H + 4, 0, C.bg))
    local tickC = mixColor(C.dim, C.track, 0.35)
    ui.pbT1 = mkBox(dash, PB_CX - 1, PB_Y - 4, 2, 2, 0, tickC)
    ui.pbT2 = mkBox(dash, PB_CX - 1, PB_Y + PB_H + 2, 2, 2, 0, tickC)
    ui.pwr = mkLabel(dash, "0W", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, PWR_TXT_X, PWR_TXT_Y)

    -- ⑦ 锁车场景层: 琥珀锁车环 + 小锁(呼吸) + 已锁车
    local lockLayer = lvgl.cont_create(cont, nil)
    lvgl.obj_set_size(lockLayer, 320, 240)
    lvgl.obj_set_pos(lockLayer, 0, 0)
    lvgl.obj_set_style_local_pad_all(lockLayer, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(lockLayer, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(lockLayer, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(lockLayer, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.lockLayer = lockLayer
    ui.lockFade = mkTween(lockLayer, 0)

    -- 270° 锁车环(135° → 45°, 开口朝下)
    ui.lkArc = mkArc(lockLayer, LOCK_CX - LOCK_R, LOCK_CY - LOCK_R, LOCK_R * 2, 8, 135, 45, 100, C.amber)
    ui.lock = lvgl.img_create(lockLayer, nil)
    lvgl.img_set_src(ui.lock, LOCK_IMG)
    lvgl.obj_set_pos(ui.lock, LOCK_ICON_X, LOCK_ICON_Y)
    ui.lockTxt = mkLabel(lockLayer, "已锁车", F.z16, C.amber, nil)
    lvgl.obj_align(ui.lockTxt, ui.lkArc, lvgl.ALIGN_OUT_BOTTOM_MID, 0, 6)

    -- 车模: 锁车画面右半屏滑入
    ui.car = lvgl.img_create(cont, nil)
    lvgl.img_set_src(ui.car, manifest.car or CAR_IMG)
    lvgl.obj_set_pos(ui.car, CAR_X, CAR_Y)
    ui.carRun = mkTween(ui.car, CAR_Y)

    -- ⑧ 顶栏(挂根容器, 锁车画面同样可见): 饰线 + 呼吸状态灯 + 状态文字
    ui.rail = skinAdd(skin.barbg, mkBox(cont, 0, RAIL_Y, 320, 2, 0, C.track))
    ui.railAcc = mkBox(cont, 0, RAIL_Y, RAIL_ACC_W, 2, 0, C.accent)
    ui.dot = mkBox(cont, DOT_X, DOT_Y, DOT_SZ, DOT_SZ, 4, C.green)
    ui.sta = skinAdd(skin.dim, mkLabel(cont, "", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, STA_X, STA_Y))

    applyBgMode()

    -- 先摆锁车驻车画面(开机等待遥测期间不黑屏)
    g.on = true
    g.lockKnown = false
    g.carFirst = true
    sceneSet("lock")
    return ui
end

------------------------------------------------------------
-- 顶栏连接状态(文字 + 状态灯颜色; 呼吸/快闪在 uiTick)
------------------------------------------------------------
local function setSta(txt, color)
    if ui.sta == nil then
        return
    end
    g.staTxt = tostring(txt or "")
    g.staArg = color
    lvgl.label_set_text(ui.sta, g.staTxt)
    local tc, dc
    if color ~= nil then
        tc, dc = color, color
    elseif g.staTxt == "在线" then
        tc, dc = C.green, C.green
    else
        tc, dc = C.dim, C.amber
    end
    setColor(ui.sta, tc)
    lvgl.obj_set_style_local_bg_color(ui.dot, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(dc))
    lvgl.obj_align(ui.sta, ui.cont, lvgl.ALIGN_IN_TOP_LEFT, STA_X, STA_Y)
end

------------------------------------------------------------
-- 场景切换(仪表 / 锁车画面)
------------------------------------------------------------
local function carSnap(x, opa)
    lvgl.obj_set_pos(ui.car, x, CAR_Y)
    lvgl.obj_set_style_local_opa_scale(ui.car, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
end

-- 直接落到某个场景, 不播动画(开机第一帧 / 断链回退 / 从配置页回来)
sceneSet = function(name)
    g.scene = name
    if name == "none" then
        -- 退到配置页/空场: 取消进行中的场景补间(迟到的 sys.wait 任务按代次退出)
        g.sceneBusy = false
        g.sceneDeadline = nil
        g.sceneGen = g.sceneGen + 1
        g.sceneTarget = nil
    elseif name == "lock" or name == "dash" then
        g.sceneTarget = name
    end
    if name == "lock" then
        lvgl.obj_set_hidden(ui.dash, true)
        lvgl.obj_set_hidden(ui.lockLayer, false)
        lvgl.obj_set_hidden(ui.car, false)
        lvgl.obj_set_style_local_opa_scale(ui.lockLayer, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        carSnap(CAR_X, 255)
        g.bootMs = 0
    elseif name == "dash" then
        lvgl.obj_set_hidden(ui.lockLayer, true)
        lvgl.obj_set_hidden(ui.car, true)
        lvgl.obj_set_hidden(ui.dash, false)
        lvgl.obj_set_style_local_opa_scale(ui.dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        g.bootMs = BOOT_MS
        g.fxRedraw = true
    else -- "none": 全部隐藏(退到配置页 / 开机空场)
        lvgl.obj_set_hidden(ui.dash, true)
        lvgl.obj_set_hidden(ui.lockLayer, true)
        lvgl.obj_set_hidden(ui.car, true)
        g.bootMs = 0
    end
end

-- 场景补间兜底: 若 sys.wait 的唤醒消息被 msgbus 丢弃, 补间任务会永久挂起
-- (半透明/未完成场景), 这里在 uiTick 里按截止时刻直接落到目标场景并作废迟到任务
local function sceneWatchdog()
    if g.sceneBusy and g.sceneDeadline and mcu.ticks() >= g.sceneDeadline then
        local target = g.sceneTarget or (g.locked and "lock" or "dash")
        g.sceneBusy = false
        g.sceneDeadline = nil
        g.sceneGen = g.sceneGen + 1
        if g.on and (target == "lock" or target == "dash") then
            sceneSet(target)
        end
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
            lvgl.obj_set_hidden(ui.dash, true)
        end
        g.scene = "lock"
        g.bootMs = 0
        lvgl.obj_set_hidden(ui.lockLayer, false)
        lvgl.obj_set_style_local_opa_scale(ui.lockLayer, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        ui.lockFade(0, 0, 0, 255, LOCK_FADE_MS)
        lvgl.obj_set_hidden(ui.car, false)
        carSnap(CAR_OFF_X, 0)
        ui.carRun(CAR_OFF_X, CAR_X, 0, 255, CAR_IN_MS)
        sys.wait(CAR_IN_MS + 50)
        if not alive or gen ~= g.sceneGen then return end
        carSnap(CAR_X, 255)
        lvgl.obj_set_style_local_opa_scale(ui.lockLayer, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        g.sceneDeadline = nil
        g.sceneBusy = false
    end)
end

-- 解锁: 车模右滑退场 + 锁车环淡出 → 仪表淡入 + 点火扫表
local function playUnlock(gen)
    sys.taskInit(function()
        if not alive or gen ~= g.sceneGen then return end
        g.scene = "dash"
        lvgl.obj_set_hidden(ui.car, false)
        lvgl.obj_set_hidden(ui.lockLayer, false)
        ui.carRun(CAR_X, CAR_OFF_X, 255, 0, CAR_OUT_MS, "ease_in")
        ui.lockFade(0, 0, 255, 0, LOCK_FADE_MS)
        sys.wait(CAR_OUT_MS + 40)
        if not alive or gen ~= g.sceneGen then return end
        lvgl.obj_set_hidden(ui.car, true)
        lvgl.obj_set_hidden(ui.lockLayer, true)
        carSnap(CAR_X, 255)
        lvgl.obj_set_style_local_opa_scale(ui.lockLayer, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        -- 仪表淡入 + 点火扫表(uiTick 按 bootMs 驱动)
        lvgl.obj_set_style_local_opa_scale(ui.dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_hidden(ui.dash, false)
        ui.dashFade(0, 0, 0, 255, DASH_FADE_MS)
        g.bootMs = BOOT_MS
        g.fxRedraw = true
        sys.wait(DASH_FADE_MS + 30)
        if not alive or gen ~= g.sceneGen then return end
        lvgl.obj_set_style_local_opa_scale(ui.dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        g.sceneDeadline = nil
        g.sceneBusy = false
    end)
end

-- 对外入口: 切到锁车画面 / 回仪表画面(动画未播完时忽略新请求, 避免来回抽搐)
local function carFx(kind)
    if not g.on or ui.car == nil then
        return false
    end
    local locked = (kind == "lock")
    if (g.scene == "lock") == locked then
        return false
    end
    if previewMode then
        -- 预览模式: 直接切场景(不建 sys.wait 补间任务、不置 sceneBusy)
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

------------------------------------------------------------
-- 仪表盘显隐 + 入场动画
------------------------------------------------------------
local function dashShow(on)
    if ui.cont == nil then
        return
    end
    local was = g.on
    g.on = on and true or false
    lvgl.obj_set_hidden(ui.cont, not g.on)
    if g.on and ui.cfg then -- 与配置引导页互斥
        lvgl.obj_set_hidden(ui.cfg, true)
        ui.cfgOn = false
    end
    if g.on then
        if g.fxOn and not g.bgOn then
            clearCanvas()
        end
        parts = {}
        g.fxAcc = 0
        g.fxRedraw = true
        if not was then
            if previewMode then
                lvgl.obj_set_pos(ui.cont, 0, 0)
                lvgl.obj_set_style_local_opa_scale(ui.cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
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

------------------------------------------------------------
-- update: 写目标值(真正的绘制在 uiTick 里逐帧缓动)
------------------------------------------------------------
local function updateDash(info)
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
    local vTxt = info.voltage and string.format("%.1fV", info.voltage) or "--"
    local vCol = info.voltage and C.text or C.dim
    if vTxt ~= g.lastVoltTxt then
        lvgl.label_set_text(ui.vVolt, vTxt)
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
    local cTxt = cur and string.format("%.1fA", cur) or "--"
    local cCol = C.dim
    if cur and cur > 0.5 then
        cCol = C.orange
    elseif cur and cur < -0.5 then
        cCol = C.green
    end
    if cTxt ~= g.lastCurTxt then
        lvgl.label_set_text(ui.vCur, cTxt)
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
        lvgl.label_set_text(ui.vRange, rTxt)
        lvgl.obj_set_hidden(ui.vRangeU, rHide)
        lvgl.obj_align(ui.vRangeU, ui.vRange, lvgl.ALIGN_OUT_RIGHT_BOTTOM, 2, -3)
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
        lvgl.label_set_text(ui.vTrip, tTxt)
        lvgl.obj_set_hidden(ui.vTripU, tHide)
        lvgl.obj_align(ui.vTripU, ui.vTrip, lvgl.ALIGN_OUT_RIGHT_BOTTOM, 2, -3)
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
        lvgl.label_set_text(ui.vRide, rideTxt)
        g.lastRideTxt = rideTxt
    end
    if rideCol ~= g.lastRideCol then
        setColor(ui.vRide, rideCol)
        g.lastRideCol = rideCol
    end
end

------------------------------------------------------------
-- 断链清空读数, 保留骨架
------------------------------------------------------------
local function dashClear(msg, color)
    if ui.arc == nil then
        return
    end
    g.stale = true
    g.lastInfo = nil
    g.clearMsg = msg or "离线"
    g.spdT, g.spd, g.pwT, g.pw = 0, 0, 0, 0
    g.prevSpd, g.accel, g.boost = 0, 0, false
    g.locked = false
    g.carFirst = true -- 断链后的第一份快照只同步状态, 不播车辆动画
    g.blinkT, g.gearFlash, g.bootMs = 0, 0, 0
    g.bat, g.batT, g.batValid = 0, 0, false
    g.gearTxt = "-"
    parts = {}
    g.fxAcc, g.hbAcc = 0, 0
    resetCache()

    -- 速度弧
    lvgl.arc_set_value(ui.arc, 0)
    lvgl.obj_set_hidden(ui.arc, true)
    g.lastArcV, g.lastArcHide = 0, true

    -- 车速 / 状态
    lvgl.label_set_text(ui.spd, "--")
    setColor(ui.spd, C.dim)
    lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)
    g.lastSpdTxt, g.lastSpdColor = "--", C.dim
    local stTxt = g.clearMsg
    local stCol = color or C.amber
    lvgl.label_set_text(ui.state, stTxt)
    setColor(ui.state, stCol)
    lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)
    g.lastStateTxt, g.lastStateCol = stTxt, stCol

    -- 功率
    renderPowerBar(0, 0, C.dim)
    lvgl.label_set_text(ui.pwr, "0W")
    setColor(ui.pwr, C.dim)
    lvgl.obj_align(ui.pwr, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, PWR_TXT_X, PWR_TXT_Y)
    g.lastPwrTxt, g.lastPwrColor = "0W", C.dim

    -- 档位徽标
    renderGear(0)

    -- 电量
    lvgl.label_set_text(ui.vBatBig, "--")
    setColor(ui.vBatBig, C.dim)
    lvgl.obj_align(ui.vBatBig, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, BAT_BIG_X, BAT_TOP)
    lvgl.obj_set_hidden(ui.vBatBig, false)
    lvgl.obj_set_hidden(ui.vBatPct, true)
    lvgl.obj_set_hidden(ui.vBatFull, true)
    g.lastBatBig, g.lastBatBigCol = "--", C.dim
    for i = 1, SEG_N do
        lvgl.obj_set_style_local_bg_color(ui.segs[i], lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    end
    g.lastBatSegN, g.lastBatSegCol = 0, C.track

    -- 电压 / 电流 / 续航 / 里程 / 骑行
    lvgl.label_set_text(ui.vVolt, "--")
    setColor(ui.vVolt, C.dim)
    g.lastVoltTxt, g.lastVoltCol = "--", C.dim
    lvgl.label_set_text(ui.vCur, "--")
    setColor(ui.vCur, C.dim)
    g.lastCurTxt, g.lastCurCol = "--", C.dim
    lvgl.label_set_text(ui.vRange, "--")
    setColor(ui.vRange, C.dim)
    lvgl.obj_set_hidden(ui.vRangeU, true)
    g.lastRangeTxt, g.lastRangeUnitHide, g.lastRangeCol = "--", true, C.dim
    lvgl.label_set_text(ui.vTrip, "--")
    setColor(ui.vTrip, C.dim)
    lvgl.obj_set_hidden(ui.vTripU, true)
    g.lastTripTxt, g.lastTripUnitHide, g.lastTripCol = "--", true, C.dim
    lvgl.label_set_text(ui.vRide, "--")
    setColor(ui.vRide, C.dim)
    g.lastRideTxt, g.lastRideCol = "--", C.dim

    -- FX: 清画布, 只留暗刻度
    if g.fxOn and not g.bgOn then
        clearCanvas()
        canvasTicks(ui.cv, 0, C.accent, tickDimCol(), tickRedCol())
    end
    g.fxRedraw = false
end

------------------------------------------------------------
-- 首次配置引导页(手机连 AP → 浏览器配置; 非仪表视觉重点, 沿用原版式)
------------------------------------------------------------
local function mkQR(parent, x, y, text)
    if not lvgl.qrcode_create then
        return nil
    end
    local ok, q = pcall(lvgl.qrcode_create, parent, 100, 0xe8f1f6, 0x0b1015)
    if not ok or not q then
        log.warn("nbdash", "二维码组件不可用")
        return nil
    end
    if not pcall(lvgl.qrcode_update, q, text) then
        log.warn("nbdash", "二维码内容生成失败:", text)
        return nil
    end
    lvgl.obj_align(q, parent, lvgl.ALIGN_IN_TOP_LEFT, x, y)
    return q
end

local function buildConfig()
    local c = lvgl.cont_create(root, nil) -- 注意: 不挂在仪表盘容器里
    lvgl.obj_set_size(c, 320, 240)
    lvgl.obj_set_pos(c, 0, 0)
    lvgl.obj_set_style_local_pad_all(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.cfg = c

    local function lab(txt, font, colKey, align, dx, dy)
        local o = lvgl.label_create(c, nil)
        lvgl.label_set_text(o, txt)
        setFont(o, font)
        setColor(o, C[colKey])
        lvgl.obj_align(o, c, align, dx, dy)
        skin.cfg[#skin.cfg + 1] = { o = o, role = colKey }
        return o
    end

    lab("首次配置", F.z16, "text", lvgl.ALIGN_IN_TOP_MID, 0, 3)

    local ssid0 = AP_SSID or "DASH"
    local pass0 = AP_PASS or "--------"
    ui.cfgQR1 = mkQR(c, 26, 22, "WIFI:T:WPA;S:" .. ssid0 .. ";P:" .. pass0 .. ";;")
    ui.cfgQR2 = mkQR(c, 194, 22, "http://192.168.4.1/")
    lab("① 加入 Wi-Fi", F.z12, "dim", lvgl.ALIGN_IN_TOP_MID, -84, 126)
    lab("② 打开配置页", F.z12, "dim", lvgl.ALIGN_IN_TOP_MID, 84, 126)

    ui.cfgSsid = lab(ssid0, F.z12, "dim", lvgl.ALIGN_IN_TOP_MID, 0, 143)
    ui.cfgPass = lab("密码 " .. pass0, F.z12, "text", lvgl.ALIGN_IN_TOP_MID, 0, 159)
    lab("http://192.168.4.1/", F.z12, "dim", lvgl.ALIGN_IN_TOP_MID, 0, 175)

    ui.cfgSta = lab("等待手机配置", F.z16, "accent", lvgl.ALIGN_IN_TOP_MID, 0, 192)
    lab("配置完成后自动进入仪表盘", F.z12, "dim", lvgl.ALIGN_IN_TOP_MID, 0, 216)

    lvgl.obj_set_hidden(c, true)
    ui.cfgOn = false
end

-- 显示/隐藏首次配置引导页(与仪表盘互斥)
local function configShow(on)
    if ui.cfg == nil then
        if not on then
            return
        end
        buildConfig()
    end
    ui.cfgOn = on and true or false
    lvgl.obj_set_hidden(ui.cfg, not ui.cfgOn)
    if ui.cfgOn then
        dashShow(false)
    end
end

-- AP 信息就绪后刷新引导页(SSID/口令/二维码)
local function refreshCfg()
    if ui.cfg == nil then
        return
    end
    local ssid = AP_SSID or "DASH"
    local pass = AP_PASS or "--------"
    if ui.cfgSsid then
        lvgl.label_set_text(ui.cfgSsid, ssid)
        lvgl.obj_align(ui.cfgSsid, ui.cfg, lvgl.ALIGN_IN_TOP_MID, 0, 143)
    end
    if ui.cfgPass then
        lvgl.label_set_text(ui.cfgPass, "密码 " .. pass)
        lvgl.obj_align(ui.cfgPass, ui.cfg, lvgl.ALIGN_IN_TOP_MID, 0, 159)
    end
    if ui.cfgQR1 then
        pcall(lvgl.qrcode_update, ui.cfgQR1, "WIFI:T:WPA;S:" .. ssid .. ";P:" .. pass .. ";;")
    end
end

-- 配置页状态行
local function setCfgSta(txt, color)
    if ui.cfgSta == nil then
        return
    end
    ui.cfgStaTxt = tostring(txt or "")
    ui.cfgStaColor = color
    lvgl.label_set_text(ui.cfgSta, ui.cfgStaTxt)
    setColor(ui.cfgSta, color or C.accent)
    lvgl.obj_align(ui.cfgSta, ui.cfg, lvgl.ALIGN_IN_TOP_MID, 0, 192)
end

local function dashVisible()
    return g.on and true or false
end

local function cfgVisible()
    return ui.cfgOn and true or false
end

------------------------------------------------------------
-- 分项渲染(带缓存, 仅变化时调 LVGL)
------------------------------------------------------------
local function renderArc(av, color, hide)
    if hide ~= g.lastArcHide then
        lvgl.obj_set_hidden(ui.arc, hide)
        g.lastArcHide = hide
    end
    if not hide then
        if av ~= g.lastArcV then
            lvgl.arc_set_value(ui.arc, av)
            g.lastArcV = av
        end
        if color ~= g.lastArcColor then
            lvgl.obj_set_style_local_line_color(ui.arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
                lvgl.color_hex(color))
            g.lastArcColor = color
        end
    end
end

renderPowerBar = function(side, w, color)
    if w > PB_HALF then
        w = PB_HALF
    end
    if w < 0 then
        w = 0
    end
    if side ~= g.lastPwrSide or w ~= g.lastPwrFillW then
        if side > 0 and w > 0 then
            lvgl.obj_set_hidden(ui.pbFillL, true)
            lvgl.obj_set_hidden(ui.pbFillR, false)
            lvgl.obj_set_size(ui.pbFillR, w, PB_H)
            lvgl.obj_set_pos(ui.pbFillR, PB_CX + 2, PB_Y)
        elseif side < 0 and w > 0 then
            lvgl.obj_set_hidden(ui.pbFillR, true)
            lvgl.obj_set_hidden(ui.pbFillL, false)
            lvgl.obj_set_size(ui.pbFillL, w, PB_H)
            lvgl.obj_set_pos(ui.pbFillL, PB_CX - 2 - w, PB_Y)
        else
            lvgl.obj_set_hidden(ui.pbFillL, true)
            lvgl.obj_set_hidden(ui.pbFillR, true)
        end
        g.lastPwrSide, g.lastPwrFillW = side, w
    end
    if color ~= g.lastPwrFillCol then
        local c = lvgl.color_hex(color)
        lvgl.obj_set_style_local_bg_color(ui.pbFillL, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, c)
        lvgl.obj_set_style_local_bg_color(ui.pbFillR, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, c)
        g.lastPwrFillCol = color
    end
end

renderGear = function(dt)
    if g.gearFlash > 0 then
        g.gearFlash = g.gearFlash - dt
        if g.gearFlash < 0 then
            g.gearFlash = 0
        end
    end
    local txt = g.gearTxt or "-"
    local col = g.stale and C.dim or (g.locked and C.amber or C.accent)
    local step = math.floor(clamp(g.gearFlash / GEAR_FLASH, 0, 1) * 9 + 0.5)
    if txt ~= g.lastGearTxt then
        lvgl.label_set_text(ui.gear, txt)
        lvgl.obj_align(ui.gear, ui.gbEdge, lvgl.ALIGN_CENTER, 0, 0)
        g.lastGearTxt = txt
    end
    if col ~= g.lastGearCol or step ~= g.lastGearStep then
        local f = step / 9
        local bgc = (step > 0) and mixColor(C.panel, col, f) or C.panel
        lvgl.obj_set_style_local_bg_color(ui.gbFill, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(bgc))
        lvgl.obj_set_style_local_bg_color(ui.gbEdge, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(col))
        setColor(ui.gear, (step > 4) and C.bg or col)
        g.lastGearCol, g.lastGearStep = col, step
    end
end

local function renderBattery()
    local bt = math.floor(g.bat + 0.5)
    local alarm = g.batValid and bt < ALARM_BAT
    local blinkOn = alarm and (math.floor(g.at * 2.4) % 2 == 0)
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
            lvgl.obj_set_hidden(ui.vBatBig, true)
            lvgl.obj_set_hidden(ui.vBatPct, true)
            lvgl.obj_set_hidden(ui.vBatFull, false)
            g.lastBatBig = "FULL"
        end
        if colBig ~= g.lastBatFullCol then
            setColor(ui.vBatFull, colBig)
            g.lastBatFullCol = colBig
        end
    else
        local big = g.batValid and string.format("%d", bt) or "--"
        if g.lastBatBig ~= big then
            lvgl.obj_set_hidden(ui.vBatFull, true)
            lvgl.obj_set_hidden(ui.vBatBig, false)
            lvgl.label_set_text(ui.vBatBig, big)
            lvgl.obj_align(ui.vBatBig, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, BAT_BIG_X, BAT_TOP)
            lvgl.obj_set_hidden(ui.vBatPct, not g.batValid)
            lvgl.obj_align(ui.vBatPct, ui.vBatBig, lvgl.ALIGN_OUT_RIGHT_TOP, 4, 15)
            g.lastBatBig = big
        end
        if colBig ~= g.lastBatBigCol then
            setColor(ui.vBatBig, colBig)
            g.lastBatBigCol = colBig
        end
    end

    -- 8 段电量条: 四舍五入到最近一段; 低电告警时亮段随数字一同闪烁(压暗)
    local n = 0
    if g.batValid then
        n = math.floor(clamp(g.bat, 0, 100) / 100 * SEG_N + 0.5)
    end
    local col = g.batValid and batteryColor(bt) or C.track
    if blinkOn then
        col = mixColor(col, C.track, 0.55)
    end
    if n ~= g.lastBatSegN or col ~= g.lastBatSegCol then
        for i = 1, SEG_N do
            local c = (g.batValid and i <= n) and col or C.track
            lvgl.obj_set_style_local_bg_color(ui.segs[i], lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
        end
        g.lastBatSegN, g.lastBatSegCol = n, col
    end
end

-- 状态灯: 在线慢呼吸(1.5Hz) / 其他状态快闪(2Hz) / 显式错误色常亮
local function tickStatus()
    if ui.dot == nil then
        return
    end
    local opa
    if g.staArg ~= nil then
        opa = 255
    elseif g.staTxt == "在线" then
        opa = 150 + (0.5 + 0.5 * math.sin(g.at * 3.0)) * 105
    else
        opa = (math.floor(g.at * 4) % 2 == 0) and 255 or 85
    end
    opa = math.floor(opa / 15 + 0.5) * 15
    if opa > 255 then
        opa = 255
    end
    if opa ~= g.lastDotOpa then
        lvgl.obj_set_style_local_opa_scale(ui.dot, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
        g.lastDotOpa = opa
    end
end

------------------------------------------------------------
-- 每帧: 平滑 + 弧 + 功率 + 电量 + 档位 + 粒子/闪烁
------------------------------------------------------------
local function uiTick(dt)
    sceneWatchdog() -- 场景补间兜底(丢失 sys.wait 唤醒时的自愈)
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
        local opa = 170 + (0.5 + 0.5 * math.sin(g.lockT * 3.4)) * 85
        opa = math.floor(opa / 5 + 0.5) * 5
        if opa ~= g.lastLockOpa then
            lvgl.obj_set_style_local_opa_scale(ui.lock, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
            g.lastLockOpa = opa
        end
        return
    end
    if g.scene ~= "dash" or g.stale then
        return
    end

    -- 指数缓动(帧率无关): 车速快 / 功率中 / 电量慢
    g.spd = g.spd + (g.spdT - g.spd) * (1 - math.exp(-dt * 11))
    g.pw = g.pw + (g.pwT - g.pw) * (1 - math.exp(-dt * 7))
    g.bat = g.bat + (g.batT - g.bat) * (1 - math.exp(-dt * 3))

    local v = math.floor(g.spd + 0.5)
    local k = clamp(g.spd / SPD_MAX, 0, 1)
    local tier = speedColor(g.spd)

    -- ① 速度弧: 点火扫表期间覆盖为 0→满→0 自检
    local booting = false
    if g.bootMs > 0 then
        g.bootMs = g.bootMs - dt * 1000
        booting = true
        local bt = 1 - clamp(g.bootMs / BOOT_MS, 0, 1)
        local sk
        if bt < 0.45 then
            sk = bt / 0.45
            sk = 1 - (1 - sk) * (1 - sk)
        else
            local u = (bt - 0.45) / 0.55
            sk = 1 - u * u
        end
        renderArc(math.floor(sk * 100 + 0.5), speedColor(sk * SPD_MAX), false)
        if g.bootMs <= 0 then
            g.bootMs = 0
            g.fxRedraw = true
        end
    else
        renderArc(math.floor(k * 100 + 0.5), tier, k < 0.005)
    end

    -- ② 车速数字: 高速红/白 3.5Hz 闪烁
    local txt = string.format("%d", v)
    if txt ~= g.lastSpdTxt then
        lvgl.label_set_text(ui.spd, txt)
        lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)
        g.lastSpdTxt = txt
    end
    local sc
    if g.locked then
        g.blinkT = 0
        sc = C.dim
    elseif g.spd >= REDLINE then
        g.blinkT = g.blinkT + dt
        sc = (math.floor(g.blinkT * BLINK_HZ * 2) % 2 == 0) and C.red or C.text
    else
        g.blinkT = 0
        sc = C.text
    end
    if sc ~= g.lastSpdColor then
        setColor(ui.spd, sc)
        g.lastSpdColor = sc
    end

    -- ③ 环内状态
    local stTxt, stCol
    if g.locked then
        stTxt, stCol = "已锁车", C.amber
    elseif g.spdT > 1 then
        stTxt, stCol = "行驶中", C.accent
    else
        stTxt, stCol = "待机", C.dim
    end
    if stTxt ~= g.lastStateTxt then
        lvgl.label_set_text(ui.state, stTxt)
        lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)
        g.lastStateTxt = stTxt
    end
    if stCol ~= g.lastStateCol then
        setColor(ui.state, stCol)
        g.lastStateCol = stCol
    end

    -- ④ 档位徽标 / ⑤ 电量
    renderGear(dt)
    renderBattery()

    -- ⑥ 底栏功率: 中心零点双向条 + 文字(驱动=橙 "580W" / 回收=绿 "回收900W")
    local w = math.floor(g.pw + 0.5)
    if booting then
        local bt = 1 - clamp(g.bootMs / BOOT_MS, 0, 1)
        local fw = math.floor(PB_HALF * (0.5 - 0.5 * math.cos(bt * 6.2831853)) + 0.5)
        renderPowerBar(1, fw, C.orange)
        if g.lastPwrTxt ~= "自检" then
            lvgl.label_set_text(ui.pwr, "自检")
            lvgl.obj_align(ui.pwr, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, PWR_TXT_X, PWR_TXT_Y)
            g.lastPwrTxt = "自检"
        end
        if g.lastPwrColor ~= C.orange then
            setColor(ui.pwr, C.orange)
            g.lastPwrColor = C.orange
        end
    else
        local wc, wtxt, side, mag = C.dim, "0W", 0, 0
        if w > 5 then
            wc, wtxt, side, mag = C.orange, string.format("%dW", w), 1, w
        elseif w < -5 then
            wc, wtxt, side, mag = C.green, string.format("回收%dW", -w), -1, -w
        end
        renderPowerBar(side, math.floor(clamp(mag / POWER_MAX, 0, 1) * PB_HALF + 0.5), wc)
        if wtxt ~= g.lastPwrTxt then
            lvgl.label_set_text(ui.pwr, wtxt)
            lvgl.obj_align(ui.pwr, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, PWR_TXT_X, PWR_TXT_Y)
            g.lastPwrTxt = wtxt
        end
        if wc ~= g.lastPwrColor then
            setColor(ui.pwr, wc)
            g.lastPwrColor = wc
        end
    end

    -- ⑦ 加速判定(车速平滑后求导) / 大功率: 粒子与光晕转紫红
    local dv = g.spd - g.prevSpd
    g.prevSpd = g.spd
    local acc = (dt > 0) and (dv / dt) or 0
    g.accel = g.accel + (acc - g.accel) * (1 - math.exp(-dt * 5))
    g.boost = (g.accel > ACCEL_BOOST) or (g.pwT > POWER_BOOST)

    -- ⑧ FX 画布(自定义背景图 / 点火扫表 / 离线时不画)
    if g.fxOn and not g.bgOn and not booting and not g.stale then
        local regen = (g.pw < -150) and (g.spd > 1.2)
        local mode = 0
        if regen then
            mode = 2
        elseif g.spd > 1.5 then
            mode = 1
        end
        stepStreaks(dt, mode, clamp(g.spd / 70, 0, 1), g.pwT)
        local lit = math.floor(g.spd / 5 + 0.001)
        local boostFx = g.boost and (k > 0.22)
        local hb = false
        if g.spd < 1.2 then
            g.hbAcc = g.hbAcc + dt
            if g.hbAcc >= 0.11 then -- 待机心跳约 9Hz 刷新, 避免空转整块画布
                g.hbAcc = 0
                hb = true
            end
        else
            g.hbAcc = 0
        end
        local need = g.fxRedraw or #parts > 0 or mode > 0 or boostFx or hb or (lit ~= g.lastTickLit)
        if need then
            g.lastTickLit = lit
            g.fxRedraw = false
            drawFx(tier, k, boostFx, hb)
        end
    end
end

------------------------------------------------------------
-- 个性化: 配色方案 / 自定义图片 (网页上传 → 根目录持久化 → 启动加载)
------------------------------------------------------------

-- 当前配色(全部返回 6 位十六进制字符串, 不含 '#')
local function uiThemeGet()
    local out = {}
    for _, k in ipairs(THEME_KEYS) do
        out[k] = string.format("%06x", C[k])
    end
    return out
end

-- 把 C 里的颜色重新刷到静态控件 + 重绘动态读数(无需重建 UI)
local function applyThemeStyles()
    local scr = ui.scr or root
    lvgl.obj_set_style_local_bg_color(scr, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    for _, o in ipairs(skin.dim) do
        setColor(o, C.dim)
    end
    for _, o in ipairs(skin.panel) do
        lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.panel))
    end
    for _, o in ipairs(skin.track) do
        lvgl.obj_set_style_local_line_color(o, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    end
    for _, o in ipairs(skin.barbg) do
        lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    end
    for _, o in ipairs(skin.bg) do
        lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))
    end
    for _, r in ipairs(skin.cfg) do
        if r.o == ui.cfgSta then
            setColor(r.o, ui.cfgStaColor or C.accent)
        else
            setColor(r.o, C[r.role])
        end
    end

    -- 衍生色静态件
    lvgl.obj_set_style_local_bg_color(ui.railAcc, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.accent))
    lvgl.obj_set_style_local_line_color(ui.rl, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(redlineCol()))
    lvgl.obj_set_style_local_line_color(ui.lkArc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.amber))
    setColor(ui.lockTxt, C.amber)
    local tc = lvgl.color_hex(mixColor(C.dim, C.track, 0.35))
    lvgl.obj_set_style_local_bg_color(ui.pbT1, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, tc)
    lvgl.obj_set_style_local_bg_color(ui.pbT2, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, tc)

    -- 画布: 重新采样页面底色并铺满; 粒子颜色随主题在绘制时取值
    if ui.buf and ui.cv then
        g.fillPat = string.rep(probePattern(ui.buf, ui.cv), FX_W * FILL_ROWS)
        clearCanvas()
    end
    resetCache()
    g.lastLockOpa = -1
    if ui.cfgSta then
        setCfgSta(ui.cfgStaTxt or "", ui.cfgStaColor)
    end
    setSta(g.staTxt, g.staArg)

    -- 动态读数立即用最近一份数据重绘(离线态则重放清空态)
    if g.stale then
        dashClear(g.clearMsg or "离线")
    elseif g.lastInfo then
        updateDash(g.lastInfo)
    end
    g.fxRedraw = true
    uiTick(0)
end

-- 网页应用配色: 校验 → 写 /ui_theme.json → 运行时立即生效
local function uiThemeApply(t)
    if type(t) ~= "table" then
        return false, "参数错误"
    end
    local update = {}
    local n = 0
    for _, k in ipairs(THEME_KEYS) do
        if t[k] ~= nil then
            local c = parseColor(t[k])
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

    local saved = false
    if io and io.writeFile and json and json.encode then
        local ok, r = pcall(io.writeFile, UI_THEME_FILE, json.encode(uiThemeGet()))
        saved = ok and r and true or false
    end
    if not saved then
        log.warn("nbdash", "主题保存失败(仅本次运行生效)")
    end
    applyThemeStyles()
    if saved then
        return true, "已保存并应用"
    end
    return true, "已应用(保存失败, 重启后可能失效)"
end

-- 恢复默认配色: 删 /ui_theme.json + 复位 C + 立即重绘
local function uiThemeReset()
    for k, v in pairs(THEME_DEFAULT) do
        C[k] = v
    end
    if os and os.remove and fileExists(UI_THEME_FILE) then
        pcall(os.remove, UI_THEME_FILE)
    end
    applyThemeStyles()
    return true, "已恢复默认配色"
end

-- 自定义图片清单信息(网页显示"当前图片"用)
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

-- 当前生效的图片文件路径(车模无自定义时回退内置 car.png; 背景无则 nil)
local function uiImagePath(kind)
    if kind == "car" then
        return manifest.car or CAR_IMG
    elseif kind == "bg" then
        return manifest.bg
    end
    return nil
end

-- 把图片路径应用到运行中的 LVGL 控件
local function applyImage(kind, path)
    if kind == "car" then
        if ui.car then
            lvgl.img_set_src(ui.car, path or CAR_IMG)
        end
    elseif kind == "bg" then
        if ui.bgImg then
            if path then
                lvgl.img_set_src(ui.bgImg, path)
                lvgl.obj_set_hidden(ui.bgImg, false)
            else
                lvgl.obj_set_hidden(ui.bgImg, true)
            end
        end
        applyBgMode()
        g.fxRedraw = true
    end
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
    local newPath = string.format("/ui_%s_%d.png", kind, manifest.seq)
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

------------------------------------------------------------
-- 创建界面(require 时即执行)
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
        carFx = carFx,
        uiImageInfo = uiImageInfo,
        uiImagePath = uiImagePath,
        uiImageSave = uiImageSave,
        uiImageReset = uiImageReset,
        uiThemeGet = uiThemeGet,
        uiThemeApply = uiThemeApply,
        uiThemeReset = uiThemeReset,
        destroy = function()
            if not alive then
                return
            end
            alive = false
            inst.alive = false
            -- 关键: LuatOS 的 canvas_set_buffer 会给 canvas 装上 _canvas_gc,
            -- 删除对象(LV_SIGNAL_CLEANUP)时 luat_heap_free(ext->dsc.data) 释放的正是
            -- zbuff 自己的缓冲; 之后 Lua GC 回收 zbuff 会再 free 一次 → 堆损坏/崩溃。
            -- 删除前把 canvas 信号回调换成空函数, 让缓冲只由 zbuff 的 GC 释放。
            if ui.cv and lvgl and lvgl.obj_set_signal_cb then
                pcall(lvgl.obj_set_signal_cb, ui.cv, noop)
            end
            -- 先停掉各对象上仍在运行的动画副本(否则动画还会用已删除的对象回调)
            if lvgl and lvgl.anim_del then
                for _, a in ipairs(animList) do
                    if type(a) == "table" and a.var then
                        pcall(lvgl.anim_del, a.var)
                    end
                end
            end
            -- 整体删除控件树
            if lvgl and lvgl.obj_del then
                pcall(lvgl.obj_del, root)
            end
            -- 释放常驻动画模板(任务入口/等待后/补间入口均检查 alive, 不会再用到已释放模板)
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
