-- ============================================================
-- uidev/main.lua —— 「氮气加速」粒子特效演示 (LVGL 7.4 / 320x240)
--
-- 画面构成（z 从下到上）：
--   1. 粒子层：整屏一块 canvas，白色粒子从屏幕中心（= 速度数字后面）
--      向四周发射，带拖尾；粒子数量/飞行速度/亮度都随车速提升。
--   2. NOS 图标 /luadb/nos.png (128x64)，速度数字上方（z 在速度下方），
--      横向做了光学居中修正（图片内容偏左，整体右移 ICON_DX）
--   3. 速度数字（JBM56 56px，10 → 100 循环加速，屏幕正中）
--   4. 单位、功率条、氮气功率读数
--
-- 速度 > 70 km/h：数字转红并闪烁。
--
-- 粒子层每帧：zbuff 清零(memset) + 每个粒子画 2 段线（尾段淡、头段亮），
-- 全部走 LVGL 软件渲染，没有逐像素的 Lua 运算，320x240 全屏约 20fps。
-- 旋钮集中在「参数区」，想改观感只动那一段。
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

------------------------------------------------------------
-- 粒子参数（随车速 k = 0..1 线性插值）
------------------------------------------------------------
local CX, CY   = 160, 112    -- 发射中心 = 速度数字视觉中心
local SPAWN_MIN, SPAWN_MAX = 14, 75    -- 每秒生成数（高速卡顿, 控制画线次数）
local V_MIN,   V_MAX   = 70, 300      -- 初速 px/s
local P_MAX    = 52        -- 并发上限（= 每帧最多 ~104 次画线）
local LIFE_MIN, LIFE_MAX = 0.50, 1.05 -- 存活时间 s
local R0_MIN,  R0_MAX  = 16, 30       -- 出生半径（避开数字正中心）
local ACC      = 0.9       -- 向外加速系数（越飞越快）
local TRAIL_T1 = 0.028     -- 头段回溯时间 s（亮）
local TRAIL_T2 = 0.085     -- 尾段回溯时间 s（淡）
local A_MIN,   A_MAX   = 170, 255    -- 粒子基础不透明度
local EDGE_FADE = 36       -- 距屏幕边缘多少 px 开始淡出（防止边缘突然消失）

------------------------------------------------------------
-- 版面（y 坐标，控件都按 ALIGN_IN_TOP_MID 摆放）
------------------------------------------------------------
local LAY = {
    icon    = 28,     -- NOS 图标顶部（内容实际 30..86，与速度数字留少量间隙）
    speed   = 86,     -- 速度数字顶部（56px 字体，笔画约 91..132 ≈ 屏幕正中）
    unit    = 146,    -- KM/H
    bar     = 166,    -- 功率条
    pwTitle = 176,    -- "氮气功率"
    power   = 196,    -- "4200W"
}

-- 图标光学修正：PNG 内容的浓密部分在列 8..106（光学中心=57），
-- 而图像几何中心是 64，所以整体右移 7px 才是"看着居中"
local ICON_DX = 7

local C = {
    bg        = 0x000000,
    text      = 0xF2F6FA,
    dim       = 0x8A949E,
    spark     = 0xFFFFFF,    -- 粒子
    alert     = 0xFF4A52,    -- 超速红字
    redHot    = 0xFF6E64,    -- 氮气阶段强调色
    track     = 0x2A1014,    -- 功率条底槽
    barIndic  = 0xFF3A40,
}

------------------------------------------------------------
-- 运行时状态
------------------------------------------------------------
local ui = {}                -- 控件句柄
local g = {
    t = 0,                   -- 演示时间
    speed = SPEED_MIN,
    power = POWER_MIN,
    lastText = "",
    lastColor = -1,
    lastPwText = "",
    lastPw = -1,
    lastBoost = nil,
    bgOK = false,            -- canvas 是否创建成功
}

local parts = {}             -- 粒子池
local spawnAcc = 0           -- 生成累加器

------------------------------------------------------------
-- 通用小工具
------------------------------------------------------------
local function color(v) return lvgl.color_hex(v) end

local function clamp(v, lo, hi)
    if v < lo then return lo elseif v > hi then return hi else return v end
end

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

------------------------------------------------------------
-- 粒子层：整屏 canvas + 画线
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
dsc.raw_end     = 0

-- draw_line_dsc_t.color 是 lv_color_t.full（RGB565 16bit），
-- 与样式接口一样必须先经过 color_hex 转换，不能直接塞 0xRRGGBB
local COL_SPARK = lvgl.color_hex(C.spark)

local function drawLine(cv, x1, y1, x2, y2, w, opa)
    local wi = math.floor(w + 0.5)
    if wi < 1 then wi = 1 end
    local op = math.floor(opa + 0.5)
    if op < 6 then return end
    if op > 255 then op = 255 end

    pts[1][1] = math.floor(x1 + 0.5)
    pts[1][2] = math.floor(y1 + 0.5)
    pts[2][1] = math.floor(x2 + 0.5)
    pts[2][2] = math.floor(y2 + 0.5)

    dsc.color = COL_SPARK
    dsc.width = wi
    dsc.opa   = op
    lvgl.canvas_draw_line(cv, pts, 2, dsc)
end

-- 距屏幕边缘的淡出系数（0..1），防止粒子飞出时突然消失
local function edgeFade(x, y)
    local f = 1
    if x < EDGE_FADE then f = x / EDGE_FADE end
    if x > 320 - EDGE_FADE then
        local t = (320 - x) / EDGE_FADE
        if t < f then f = t end
    end
    if y < EDGE_FADE then
        local t = y / EDGE_FADE
        if t < f then f = t end
    end
    if y > 240 - EDGE_FADE then
        local t = (240 - y) / EDGE_FADE
        if t < f then f = t end
    end
    if f < 0 then f = 0 end
    return f
end

local function spawnParticle(k)
    local ang = math.random() * 6.2831853
    local ca, sa = math.cos(ang), math.sin(ang)
    local sp = (V_MIN + (V_MAX - V_MIN) * k) * (0.65 + 0.70 * math.random())
    local r0 = R0_MIN + (R0_MAX - R0_MIN) * math.random()
    local a0 = A_MIN + (A_MAX - A_MIN) * math.random()
    a0 = a0 * (0.55 + 0.45 * k)            -- 低速时整体更暗
    parts[#parts + 1] = {
        x = CX + ca * r0,
        y = CY + sa * r0,
        vx = ca * sp,
        vy = sa * sp,
        age = 0,
        life = LIFE_MIN + (LIFE_MAX - LIFE_MIN) * math.random(),
        a0 = a0,
        w = (math.random() < 0.30) and 5 or 3,   -- 主体 3px, 少量 5px 粗粒子
    }
end

local function stepParticles(dt, k)
    -- 生成
    spawnAcc = spawnAcc + (SPAWN_MIN + (SPAWN_MAX - SPAWN_MIN) * k) * dt
    while spawnAcc >= 1 do
        spawnAcc = spawnAcc - 1
        if #parts < P_MAX then spawnParticle(k) end
    end

    -- 运动 + 淘汰
    for i = #parts, 1, -1 do
        local p = parts[i]
        p.age = p.age + dt
        if p.age >= p.life then
            table.remove(parts, i)
        else
            local acc = 1 + ACC * dt
            p.vx = p.vx * acc
            p.vy = p.vy * acc
            p.x = p.x + p.vx * dt
            p.y = p.y + p.vy * dt
            if p.x < -8 or p.x > 328 or p.y < -8 or p.y > 248 then
                table.remove(parts, i)
            end
        end
    end
end

local function drawParticles(cv)
    for i = 1, #parts do
        local p = parts[i]
        -- 生命周期淡入淡出 + 边缘淡出
        local fade = clamp(p.age / 0.05, 0, 1)
            * clamp((p.life - p.age) / (p.life * 0.4), 0, 1)
            * edgeFade(p.x, p.y)
        local a = p.a0 * fade
        if a > 8 then
            -- 拖尾按存活时间截短（刚出生时不能倒着画到出生点之前）
            local tf = clamp(p.age / TRAIL_T2, 0, 1)
            local hf = clamp(p.age / TRAIL_T1, 0, 1)
            local xt = p.x - p.vx * TRAIL_T2 * tf
            local yt = p.y - p.vy * TRAIL_T2 * tf
            local xh = p.x - p.vx * TRAIL_T1 * hf
            local yh = p.y - p.vy * TRAIL_T1 * hf
            if a > 70 then
                drawLine(cv, xt, yt, xh, yh, 2, a * 0.32)   -- 尾段：淡
            end
            drawLine(cv, xh, yh, p.x, p.y, p.w, a)          -- 头段：亮
        end
    end
end

------------------------------------------------------------
-- 建界面
------------------------------------------------------------
local function buildBg()
    -- 整屏一块 canvas，压在最底层
    -- 注意：luat 的 canvas_set_buffer 会在 canvas 的 CLEANUP 信号里 free 这块内存，
    --       所以不要让 canvas 被 obj_del，也别让 zbuff 先被 GC（ui.buf 持有引用）
    local buf, err = zbuff.create({ 320, 240, 16 }, 0, zbuff.HEAP_AUTO)
    if not buf then
        log.error("nosfx", "zbuff 申请失败:", err or "")
        return false
    end
    ui.buf = buf

    local cv = lvgl.canvas_create(lvgl.scr_act(), nil)
    lvgl.canvas_set_buffer(cv, buf, 320, 240, CF_TRUE_COLOR)
    lvgl.obj_set_pos(cv, 0, 0)
    ui.cv = cv
    return true
end

local function buildUI()
    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, color(C.bg))

    g.bgOK = buildBg()

    -- NOS 图标：速度数字上方；先创建 => z 在速度下方；ICON_DX 做光学居中
    ui.icon = lvgl.img_create(lvgl.scr_act(), nil)
    lvgl.img_set_src(ui.icon, ICON_PATH)
    lvgl.obj_align(ui.icon, nil, lvgl.ALIGN_IN_TOP_MID, ICON_DX, LAY.icon)

    -- 速度（JBM56，56px，屏幕正中）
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
-- 每帧
------------------------------------------------------------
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

    -- 满速轻微抖动，避免数字死板
    local jitter = 0
    if r > 0.97 then jitter = math.sin(g.t * 21) * 0.6 end

    g.speed = SPEED_MIN + (SPEED_MAX - SPEED_MIN) * r + jitter
    g.power = POWER_MIN + (POWER_MAX - POWER_MIN) * (r ^ 1.15)

    --------------------------------------------------------
    -- 2. 粒子层（随车速调节密度/速度/亮度）
    --------------------------------------------------------
    if g.bgOK then
        local k = clamp((g.speed - SPEED_MIN) / (SPEED_MAX - SPEED_MIN), 0, 1)
        stepParticles(dt, k)
        ui.buf:clear(0)                    -- 黑底 memset，比逐像素快
        drawParticles(ui.cv)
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
    math.randomseed(mcu.ticks())
    if g.bgOK then ui.buf:clear(0) end

    local t0 = mcu.ticks()
    while true do
        local now = mcu.ticks()
        local dt = (now - t0) / 1000
        if dt <= 0 or dt > 0.3 then dt = 0.033 end   -- 首次/卡顿保护
        t0 = now

        step(dt)
        sys.wait(28)
    end
end)

-- 启动系统主循环
sys.run()
