-- ============================================================
-- uidev/main.lua —— 九号仪表风格「氮气加速」特效演示 (LVGL 7.4 / 320x240)
--
-- 画面构成（z 从下到上）：
--   1. 氮气背景：黑底 + 连续不断的倾斜红色色块，从屏幕中线向左右两侧扩散，
--      边缘用 4 层不同宽度/不透明度叠画做羽化。用 canvas 预渲染成两块
--      「可横向无缝平铺」的 tile，运行期只改两个 canvas 的 x 坐标做滚动，
--      每帧没有逐像素运算，320x240 全屏刷新也能稳在 20~30fps。
--   2. NOS 图标 /luadb/nos.png (128x64)，屏幕中间靠上
--   3. 速度数字（JBM56 56px，10 → 100 循环加速）
--   4. 单位、功率条、氮气功率读数
--
-- 速度 > 70 km/h：数字转红并闪烁。
--
-- 可调参数集中在下面「参数区」，改常量即可改手感。
-- 色块表 BANDS 由 uidev/_mock_final.py 离线标定导出（同一套几何与分层），
-- 想换图案就改那个脚本重新导出。
-- ============================================================
PROJECT = "SMC"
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
-- 参数区
------------------------------------------------------------
-- 屏幕 320x240（与 drv.lua 的 lcd_config 一致）
local TW, TH = 160, 240      -- 单侧 tile 宽 / 高：左半屏与右半屏各一块
local CF_TRUE_COLOR = 4      -- LV_IMG_CF_TRUE_COLOR（LVGL 7 枚举值）

local FONT_SPEED_PATH = "/luadb/JBM56.bin"
-- 注意：LVGL 只保存字符串指针，路径变量必须是长期存在的引用，不能被 GC
local ICON_PATH = "/luadb/nos.png"

local BOOST_SPEED = 70       -- 超过该速度：红字 + 闪烁
local BLINK_HZ    = 3.5      -- 闪烁频率（次/秒）
local SPEED_MIN, SPEED_MAX = 10, 100
local POWER_MIN, POWER_MAX = 3000, 5000

-- 演示节奏（秒）
local T_ACC  = 5.0           -- 加速段 10 → 100
local T_HOLD = 1.0           -- 满速保持
local T_REL  = 1.1           -- 回落 100 → 10

-- 色块滚动速度（像素/秒）：低速时轻微飘动，满氮气时明显外扩
local SCROLL_MIN, SCROLL_MAX = 45, 380

-- 整体亮度缩放（1.0 = 标定原值；调小 => 黑底更多、压字更清楚）
local BAND_OPA = 0.82

-- 版面（y 坐标，控件都按 ALIGN_IN_TOP_MID 居中摆放）
local LAY = {
    icon    = 8,      -- NOS 图标顶部（128x64 => 8..72，速度数字压在其下沿）
    speed   = 70,     -- 速度数字顶部（56px 字体，笔画约 75..116）
    unit    = 128,    -- KM/H
    bar     = 154,    -- 功率条
    pwTitle = 166,    -- "氮气功率"
    power   = 186,    -- "4200W"
}

local C = {
    bg        = 0x000000,
    text      = 0xF2F6FA,
    dim       = 0x8A949E,
    red       = 0xFF3036,    -- 色块主体
    redHot    = 0xFF6E64,    -- 色块热芯
    alert     = 0xFF4A52,    -- 超速红字
    track     = 0x2A1014,    -- 功率条底槽
    barIndic  = 0xFF3A40,
}

-- 色块表：{ a=倾角(度), x=中心x, y=中心y, l=长度, th=厚度, opa=不透明度 }
local BANDS = {
    { a = 154.0, x =  48.7, y =   5.1, l = 218.4, th = 10.8, opa = 187 },
    { a = 174.6, x =  98.7, y =  40.2, l = 141.0, th =  8.6, opa = 154 },
    { a = 175.6, x =  78.8, y =  67.2, l = 168.1, th =  6.7, opa = 157 },
    { a = 159.0, x =  69.3, y =  92.4, l = 176.6, th = 10.0, opa = 130 },
    { a = 172.6, x =  89.5, y = 120.7, l = 218.3, th =  6.5, opa = 163 },
    { a = 175.7, x = 146.6, y = 145.0, l = 206.0, th =  7.7, opa = 132 },
    { a = 155.8, x =  41.6, y = 141.4, l = 188.0, th = 10.3, opa = 196 },
    { a = 180.0, x =  81.6, y = 186.0, l = 217.2, th =  9.7, opa = 147 },
    { a = 180.6, x =  43.0, y = 199.6, l = 175.2, th = 10.6, opa = 131 },
    { a = 153.4, x = 134.3, y = 223.6, l = 226.5, th = 12.6, opa = 194 },
    -- 细亮线，给画面加「火花」细节
    { a = 160.7, x = 132.9, y = 193.7, l = 147.3, th =  2.1, opa = 224 },
    { a = 158.3, x =  20.8, y =  78.4, l = 110.8, th =  2.5, opa = 201 },
    { a = 170.8, x = 160.0, y =  53.6, l = 108.9, th =  2.3, opa = 178 },
    { a = 159.8, x =   7.6, y =  77.1, l = 122.7, th =  2.8, opa = 205 },
    { a = 159.7, x =  35.5, y = 118.0, l = 127.1, th =  2.2, opa = 168 },
}

-- 羽化分层：k=相对厚度的倍数, o=相对不透明度的倍数
local LAYERS = {
    { k = 2.40, o = 0.12, hot = false },   -- 外光晕
    { k = 1.60, o = 0.36, hot = false },   -- 过渡
    { k = 1.00, o = 1.00, hot = false },   -- 主体
    { k = 0.42, o = 0.55, hot = true  },   -- 热芯
}

local RAD, PI = math.pi / 180, math.pi

-- draw_line_dsc_t.color 是 lv_color_t.full（RGB565 16bit），
-- 与样式接口一样必须先经过 color_hex 转换，不能直接塞 0xRRGGBB
local COL_CORE = lvgl.color_hex(C.red)
local COL_HOT  = lvgl.color_hex(C.redHot)

------------------------------------------------------------
-- 运行时状态
------------------------------------------------------------
local ui = {}                -- 控件句柄
local g = {
    off = 0,                  -- 色块滚动相位 0..TW
    t = 0,                    -- 演示时间
    speed = SPEED_MIN,
    power = POWER_MIN,
    lastText = "",
    lastColor = -1,
    lastPwText = "",
    lastPw = -1,
    lastBoost = nil,
    bgOK = false,             -- canvas 是否创建成功
}

------------------------------------------------------------
-- 通用小工具
------------------------------------------------------------
local function color(v) return lvgl.color_hex(v) end

-- 字体：优先内置字库，缺失时退化，避免 nil 传给样式接口
local function fontOf(name, fallback)
    local f = lvgl.font_get(name)
    if not f then f = lvgl.font_get(fallback or "montserrat_14") end
    return f
end

local function mkLabel(txt, font, colorHex, parent)
    local o = lvgl.label_create(parent or lvgl.scr_act(), nil)
    lvgl.label_set_text(o, txt)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, font)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, color(colorHex))
    return o
end

local function transparent(o)
    lvgl.obj_set_style_local_bg_opa(o, lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(o, lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(o, lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(o, lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, 0)
end

------------------------------------------------------------
-- 背景 tile 绘制（一次性）
------------------------------------------------------------
local pts = { { 0, 0 }, { 0, 0 } }   -- 复用点表，避免每帧新建 table
-- 注意：lvgl.draw_line_dsc_t() 内部是 lua_newuserdata，内存未清零，
-- 所有会影响绘制的字段必须显式赋值，否则是随机值。
local dsc = lvgl.draw_line_dsc_t()
dsc.dash_width  = 0
dsc.dash_gap    = 0
dsc.blend_mode  = 0          -- LV_BLEND_MODE_NORMAL
dsc.round_start = 0
dsc.round_end   = 0
dsc.raw_end     = 0          -- 0 = 端面垂直于轴线（倾斜色块）

local function drawLine(cv, x1, y1, x2, y2, w, opa, color565)
    local wi = math.floor(w + 0.5)
    if wi < 1 then wi = 1 end
    local op = math.floor(opa + 0.5)
    if op < 5 then return end
    if op > 255 then op = 255 end

    pts[1][1] = math.floor(x1 + 0.5)
    pts[1][2] = math.floor(y1 + 0.5)
    pts[2][1] = math.floor(x2 + 0.5)
    pts[2][2] = math.floor(y2 + 0.5)

    dsc.color = color565
    dsc.width = wi
    dsc.opa   = op
    lvgl.canvas_draw_line(cv, pts, 2, dsc)
end

-- 把整张 tile 画出来；mirror=true 时按 x 轴镜像（给右半屏用）
local function paintTile(cv, mirror)
    local t0 = mcu.ticks()
    local n = 0

    for i = 1, #BANDS do
        local b = BANDS[i]
        local ang = b.a * RAD
        if mirror then ang = PI - ang end      -- 镜像后倾角反号

        local dx = math.cos(ang) * b.l
        local dy = math.sin(ang) * b.l
        -- 镜像时中心点也要镜像（几何镜像 == 像素镜像，线框对称）
        local cx = mirror and (TW - b.x) or b.x
        local x1, y1 = cx - dx * 0.5, b.y - dy * 0.5
        local x2, y2 = cx + dx * 0.5, b.y + dy * 0.5

        local pad = b.th * LAYERS[1].k
        if not (math.max(y1, y2) + pad < 0 or math.min(y1, y2) - pad > TH) then
            -- 横向 -TW / 0 / +TW 三份，保证 tile 左右接缝无缝
            for k = -1, 1 do
                local bx1, bx2 = x1 + k * TW, x2 + k * TW
                if not (math.max(bx1, bx2) + pad < 0
                        or math.min(bx1, bx2) - pad > TW) then
                    for li = 1, #LAYERS do
                        local L = LAYERS[li]
                        drawLine(cv, bx1, y1, bx2, y2,
                            b.th * L.k,
                            b.opa * BAND_OPA * L.o,
                            L.hot and COL_HOT or COL_CORE)
                        n = n + 1
                    end
                end
            end
        end
    end

    log.info("nosfx", string.format("tile %s: %d 条线, %dms",
        mirror and "R" or "L", n, mcu.ticks() - t0))
end

------------------------------------------------------------
-- 建界面
------------------------------------------------------------
local function buildBg()
    -- 两个「半屏窗口」：自身透明，只负责裁剪各自的 canvas
    ui.contL = lvgl.obj_create(lvgl.scr_act(), nil)
    lvgl.obj_set_size(ui.contL, TW, TH)
    lvgl.obj_set_pos(ui.contL, 0, 0)
    transparent(ui.contL)

    ui.contR = lvgl.obj_create(lvgl.scr_act(), nil)
    lvgl.obj_set_size(ui.contR, TW, TH)
    lvgl.obj_set_pos(ui.contR, TW, 0)
    transparent(ui.contR)

    -- 每侧一块 tile 缓冲区（PSRAM），两块 canvas 共用同一份数据做无缝滚动
    -- 注意：luat 的 canvas_set_buffer 会在 canvas 的 CLEANUP 信号里 free 这块内存，
    --       所以不要让 canvas 被 obj_del，也别让 zbuff 先被 GC（ui.bufL/bufR 持有引用）
    local bufL, err1 = zbuff.create({ TW, TH, 16 }, 0, zbuff.HEAP_AUTO)
    local bufR, err2 = zbuff.create({ TW, TH, 16 }, 0, zbuff.HEAP_AUTO)
    if not bufL or not bufR then
        log.error("nosfx", "zbuff 申请失败:", err1 or "", err2 or "")
        return false
    end
    ui.bufL, ui.bufR = bufL, bufR

    local function mkCanvas(par, buf)
        local cv = lvgl.canvas_create(par, nil)
        lvgl.canvas_set_buffer(cv, buf, TW, TH, CF_TRUE_COLOR)
        lvgl.obj_set_pos(cv, 0, 0)
        return cv
    end

    ui.cvLA = mkCanvas(ui.contL, bufL)
    ui.cvLB = mkCanvas(ui.contL, bufL)
    ui.cvRA = mkCanvas(ui.contR, bufR)
    ui.cvRB = mkCanvas(ui.contR, bufR)

    return true
end

local function buildUI()
    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, color(C.bg))

    g.bgOK = buildBg()

    -- NOS 图标：屏幕中间靠上；先于速度标签创建 => z 在速度下方
    ui.icon = lvgl.img_create(lvgl.scr_act(), nil)
    lvgl.img_set_src(ui.icon, ICON_PATH)
    lvgl.obj_align(ui.icon, nil, lvgl.ALIGN_IN_TOP_MID, 0, LAY.icon)

    -- 速度（JBM56，56px）
    local fSpeed = lvgl.font_load(FONT_SPEED_PATH)
    if not fSpeed then
        log.warn("nosfx", "JBM56 加载失败, 退化为 opposans_m_22")
        fSpeed = fontOf("opposans_m_22")
    end
    ui.speed = mkLabel("--", fSpeed, C.text)
    lvgl.obj_align(ui.speed, nil, lvgl.ALIGN_IN_TOP_MID, 0, LAY.speed)
    -- 数字从 10 变到 100 时会变宽，开自动重对齐才能始终居中
    lvgl.obj_set_auto_realign(ui.speed, true)

    ui.unit = mkLabel("KM/H", fontOf("opposans_m_12"), C.dim)
    lvgl.obj_align(ui.unit, nil, lvgl.ALIGN_IN_TOP_MID, 0, LAY.unit)

    -- 功率条：3000 ~ 5000W 的理论氮气功率区间
    ui.pbar = lvgl.bar_create(lvgl.scr_act(), nil)
    lvgl.obj_set_size(ui.pbar, 140, 5)
    lvgl.obj_align(ui.pbar, nil, lvgl.ALIGN_IN_TOP_MID, 0, LAY.bar)
    lvgl.bar_set_range(ui.pbar, 0, POWER_MAX - POWER_MIN)
    lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, color(C.track))
    lvgl.obj_set_style_local_bg_opa(ui.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.OPA_40)
    lvgl.obj_set_style_local_radius(ui.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 3)
    lvgl.obj_set_style_local_border_width(ui.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(ui.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC,
        lvgl.STATE_DEFAULT, color(C.barIndic))
    lvgl.obj_set_style_local_radius(ui.pbar, lvgl.BAR_PART_INDIC,
        lvgl.STATE_DEFAULT, 3)

    ui.pwTitle = mkLabel("氮气功率", fontOf("opposans_m_12"), C.dim)
    lvgl.obj_align(ui.pwTitle, nil, lvgl.ALIGN_IN_TOP_MID, 0, LAY.pwTitle)

    ui.power = mkLabel("3000W", fontOf("opposans_m_22"), C.text)
    lvgl.obj_align(ui.power, nil, lvgl.ALIGN_IN_TOP_MID, 0, LAY.power)
    lvgl.obj_set_auto_realign(ui.power, true)
end

------------------------------------------------------------
-- 每帧：滚动色块 + 刷新读数
------------------------------------------------------------
local function place()
    local off = math.floor(g.off + 0.5)
    if off >= TW then off = off - TW end
    -- 左半屏：可见内容 = L[(off + x) % TW] => 相位增大即内容向左流
    lvgl.obj_set_pos(ui.cvLA, -off, 0)
    lvgl.obj_set_pos(ui.cvLB, TW - off, 0)
    -- 右半屏：镜像 tile，可见内容 = R[(x' - off) % TW] => 内容向右流
    lvgl.obj_set_pos(ui.cvRA, off, 0)
    lvgl.obj_set_pos(ui.cvRB, off - TW, 0)
end

local function setSpeedText(idx, colorHex)
    local txt = string.format("%d", idx)
    if txt ~= g.lastText then
        lvgl.label_set_text(ui.speed, txt)
        g.lastText = txt
    end
    if colorHex ~= g.lastColor then
        lvgl.obj_set_style_local_text_color(ui.speed, lvgl.LABEL_PART_MAIN,
            lvgl.STATE_DEFAULT, color(colorHex))
        g.lastColor = colorHex
    end
end

local function step(dt)
    g.t = g.t + dt

    --------------------------------------------------------
    -- 1. 演示曲线：加速 → 保持 → 回落
    --------------------------------------------------------
    local cyc = T_ACC + T_HOLD + T_REL
    local tt = g.t % cyc
    local r                                              -- 0..1 加速进度
    if tt < T_ACC then
        r = (tt / T_ACC) ^ 1.45                           -- 起步钝、后段猛
    elseif tt < T_ACC + T_HOLD then
        r = 1
    else
        r = 1 - (((tt - T_ACC - T_HOLD) / T_REL) ^ 0.8)
    end
    if r < 0 then r = 0 end

    -- 顶部轻微抖动，避免数字死板
    local jitter = 0
    if r > 0.97 then jitter = math.sin(g.t * 21) * 0.6 end

    g.speed = SPEED_MIN + (SPEED_MAX - SPEED_MIN) * r + jitter
    g.power = POWER_MIN + (POWER_MAX - POWER_MIN) * (r ^ 1.15)

    --------------------------------------------------------
    -- 2. 色块滚动（速度随氮气功率上升）
    --------------------------------------------------------
    if g.bgOK then
        local k = (g.power - POWER_MIN) / (POWER_MAX - POWER_MIN)
        g.off = (g.off + (SCROLL_MIN + (SCROLL_MAX - SCROLL_MIN) * k) * dt) % TW
        place()
    end

    --------------------------------------------------------
    -- 3. 读数：速度 > 70 红字闪烁
    --------------------------------------------------------
    local idx = math.floor(g.speed + 0.5)
    if idx > SPEED_MAX then idx = SPEED_MAX end
    local boost = idx > BOOST_SPEED
    local digitColor = C.text
    if boost then
        local phase = math.floor(g.t * BLINK_HZ * 2) % 2
        digitColor = (phase == 0) and C.alert or C.text
    end
    setSpeedText(idx, digitColor)

    -- 功率读数 / 功率条：只在整数变化时刷新，省一次文本重排
    local pw = math.floor(g.power + 0.5)
    local pwTxt = string.format("%dW", pw)
    if pwTxt ~= g.lastPwText then
        lvgl.label_set_text(ui.power, pwTxt)
        g.lastPwText = pwTxt
    end
    if pw ~= g.lastPw then
        lvgl.bar_set_value(ui.pbar, pw - POWER_MIN, lvgl.ANIM_OFF)
        g.lastPw = pw
    end

    -- 氮气阶段整体偏红（闪烁只作用于速度数字）
    if boost ~= g.lastBoost then
        g.lastBoost = boost
        lvgl.obj_set_style_local_text_color(ui.power, lvgl.LABEL_PART_MAIN,
            lvgl.STATE_DEFAULT, color(boost and C.redHot or C.text))
        lvgl.obj_set_style_local_text_color(ui.pwTitle, lvgl.LABEL_PART_MAIN,
            lvgl.STATE_DEFAULT, color(boost and C.redHot or C.dim))
        lvgl.obj_set_style_local_text_color(ui.unit, lvgl.LABEL_PART_MAIN,
            lvgl.STATE_DEFAULT, color(boost and C.redHot or C.dim))
    end
end

------------------------------------------------------------
-- 主任务
------------------------------------------------------------
sys.taskInit(function()
    buildUI()

    -- 预渲染两块 tile（先隐藏，画完再显示，避免看到半成品）
    if g.bgOK then
        lvgl.obj_set_hidden(ui.contL, true)
        lvgl.obj_set_hidden(ui.contR, true)
        ui.bufL:clear(0)                          -- 黑底（memset，比逐像素快）
        paintTile(ui.cvLA, false)
        ui.bufR:clear(0)
        paintTile(ui.cvRB, true)
        place()
        lvgl.obj_set_hidden(ui.contL, false)
        lvgl.obj_set_hidden(ui.contR, false)
    end

    local t0 = mcu.ticks()
    while true do
        local now = mcu.ticks()
        local dt = (now - t0) / 1000
        if dt <= 0 or dt > 0.3 then dt = 0.033 end   -- 首次/卡顿保护
        t0 = now

        step(dt)
        sys.wait(30)
    end
end)

-- 启动系统主循环
sys.run()
