------------------------------------------------------------
-- nbdash 主题模块 · 默认（uidesign，320x240, LVGL 7.4）
--   由 multitheme/ui.lua 通过写死的 require "thm_def" 加载；
--   每个实例独立持有配色/图片清单/动画模板与控件树，destroy() 整体清理。
--   实例接口与其它主题一致（见 readme.md「主题模块接口」）。
------------------------------------------------------------
local M = {
    id = "def",
    name = "默认",
    desc = "大环速度表 / 右侧磁贴 / 锁车车模（uidesign）",
    order = 3,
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
    stale = 0x3c4a57, -- 离线/锁车时的环
    spark = 0xc6f5e6, -- 粒子
    sparkBoost = 0xff4bd8 -- 粒子: 加速中或功率 > 2000W 时转紫红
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
-- 尺寸常量(集中在此便于微调)
------------------------------------------------------------
local RING_X, RING_Y, RING_SZ, RING_W = 6, 24, 168, 12
local SPD_DY = -12 -- 大号车速相对环心的纵向偏移
local UNIT_DY = 18 -- "km/h" 相对环心的纵向偏移(正数=落到数字下方)
local STATE_DY = 37 -- 行驶状态相对环心的纵向偏移(给 km/h 让位后略下移)
local PBAR_X, PBAR_Y, PBAR_W, PBAR_H = 30, 187, 120, 10
local PWR_DY = 106 -- 功率文本相对环心的纵向偏移
local TILE_X, TILE_W = 186, 128
local T_R_Y, T_V_Y, T_B_Y = 20, 75, 130 -- 续航/电压/电量 磁贴顶部 y
local T_H, T_B_H = 49, 102
local CAP_X, CAP_Y = 10, 6
local VAL_X, VAL_Y = 10, 20
local BAT_DY = 22 -- 电量 56px 大数字相对磁贴顶部的偏移
local BBAR_DY = -8 -- 电量条相对磁贴底边的偏移(负数=往上收)

------------------------------------------------------------
-- 锁车场景(左侧白色小锁 + 右侧车模) 与 车辆进出动画
--   锁车: 仪表淡出 → 小锁在屏幕正中浮现 → 小锁滑到左侧 + 车辆从右侧进场
--   解锁: 车辆原路退出 + 小锁滑到正中后消失 → 仪表淡入
------------------------------------------------------------
local CAR_IMG = "/luadb/car.png" -- 车模 294x200(浅色车壳, 取自 pmodeui/car_nz.png), PNG 带透明底(默认)
local LOCK_IMG = "/luadb/lock.png" -- 小锁 40x52(白色, previews/_gen_lock.py 生成)

-- 当前车模: 网页上传过自定义图片则用根目录里的新图, 否则用内置 car.png
local function currentCarPath()
    return manifest.car or CAR_IMG
end
local function currentBgPath()
    return manifest.bg
end
local CAR_X, CAR_Y = 120, 20 -- 停留位(图右半截在屏幕外, 只露车身)
local CAR_OFF_X = 320 -- 场外: 图左边缘贴住屏幕右边界
local LOCK_W, LOCK_H = 40, 52 -- 小锁位图尺寸(与 lock.png 一致, 只用于算正中位)
local LOCK_X = 44 -- 左侧停靠位(与 pmodeui 的 "P" 同一条竖线)
local LOCK_CX = (320 - LOCK_W) / 2 -- 屏幕水平正中
local LOCK_CY = (240 - LOCK_H) / 2 -- 屏幕垂直居中
local CAR_IN_MS, CAR_OUT_MS = 520, 460 -- 车辆进场 / 离场
local LOCK_MOVE_MS, LOCK_FADE_MS = 400, 200 -- 小锁横移 / 浮现·消失
local DASH_FADE_MS = 260 -- 仪表整体淡入淡出

local SPEED_MAX = 80 -- 环量程 km/h(超出按满环画)
local BLINK_SPEED = 62 -- 超过该车速: 数字红色闪烁(3.5Hz)
local ACCEL_BOOST = 1.0 -- 加速度阈值 km/h/s: 超过即视为加速(粒子转紫红)
local POWER_BOOST = 2000 -- 功率阈值 W: 超过则粒子转紫红
local BLINK_HZ = 3.5
local POWER_MAX = 3000 -- 功率条量程 W

------------------------------------------------------------
-- 粒子层(环内 176x176, 比全屏省 CPU)
------------------------------------------------------------
local FX_W, FX_H, FX_X, FX_Y = 176, 176, 2, 20
local FX_CX, FX_CY = RING_X + RING_SZ / 2 - FX_X, RING_Y + RING_SZ / 2 - FX_Y

------------------------------------------------------------
-- 画布底色
--   canvas 是一块不透明位图, 每帧 clear(0) 会在环内留下一块纯黑方块
--   (黑 ≠ 页面底色 0x0b1015)。zbuff:clear 只能填单字节, 而 16 位真彩色
--   是双字节, 所以要么让 LVGL 自己把底色画进去再读回来(见 probePattern),
--   要么按 lv_color_t.full 的字节序拼(bgPattern)。整块只是逐行 memcpy,
--   比逐像素快, 图形上完全看不出画布边界。
------------------------------------------------------------
local FILL_ROWS = 16 -- 一次写入多少行(176 / 16 = 11 次铺满)

-- 兜底: lvgl.color_hex 返回 lv_color_t.full, 内存里就是 [低字节, 高字节]
local function bgPattern()
    local c = lvgl.color_hex(C.bg)
    return string.char(c % 256, math.floor(c / 256) % 256)
end

local P = {
    spawnMin = 8, spawnMax = 44, -- 每秒生成数(随车速)
    vMin = 40, vMax = 200, -- 初速 px/s
    max = 34, -- 并发上限
    lifeMin = 0.42, lifeMax = 0.88,
    r0Min = 15, r0Max = 27, -- 出生半径(避开数字正中)
    acc = 0.9, -- 向外加速
    t1 = 0.030, t2 = 0.090, -- 拖尾头段/尾段回溯时间
    aMin = 150, aMax = 255,
    edge = 26 -- 距画布边缘淡出宽度
}

------------------------------------------------------------
-- 基础辅助
------------------------------------------------------------
local host = root -- 控件父对象(当前实例根容器; 建好 cont 后切换为 cont)

-- 主题相关控件登记(网页改配色时无需重建 UI, 直接改样式)
local skin = { dim = {}, panel = {}, track = {}, barbg = {}, cfg = {} }
local function skinAdd(list, o)
    list[#list + 1] = o
    return o
end

local function setColor(o, c)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
end

local function setFont(o, f)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, f)
end

local function clamp(v, lo, hi)
    if v < lo then
        return lo
    elseif v > hi then
        return hi
    end
    return v
end

-- 磁贴标题(12px 说明文字)
local function mkCap(tile, txt)
    local o = lvgl.label_create(host, nil)
    lvgl.label_set_text(o, txt)
    setFont(o, F.z12)
    setColor(o, C.dim)
    lvgl.obj_align(o, tile, lvgl.ALIGN_IN_TOP_LEFT, CAP_X, CAP_Y)
    return skinAdd(skin.dim, o)
end

-- 磁贴数值(22px, 左对齐; 变长不影响排版)
local function mkVal(tile, txt, color)
    local o = lvgl.label_create(host, nil)
    lvgl.label_set_text(o, txt)
    setFont(o, F.z22)
    setColor(o, color)
    lvgl.obj_align(o, tile, lvgl.ALIGN_IN_TOP_LEFT, VAL_X, VAL_Y)
    return o
end

-- 磁贴右上角小字(12px, 右对齐; 文本变长后必须重新 align)
local function mkSub(tile, txt)
    local o = lvgl.label_create(host, nil)
    lvgl.label_set_text(o, txt)
    setFont(o, F.z12)
    setColor(o, C.dim)
    lvgl.obj_align(o, tile, lvgl.ALIGN_IN_TOP_RIGHT, -CAP_X, CAP_Y)
    return skinAdd(skin.dim, o)
end

local function realignSub(o, tile)
    lvgl.obj_align(o, tile, lvgl.ALIGN_IN_TOP_RIGHT, -CAP_X, CAP_Y)
end

-- 圆角磁贴(背景面板; 自定义背景图生效时由 applyBgMode 置为透明以露出背景图)
local function mkTile(x, y, w, h)
    local o = lvgl.obj_create(host, nil)
    lvgl.obj_set_size(o, w, h)
    lvgl.obj_set_pos(o, x, y)
    lvgl.obj_set_style_local_radius(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.panel))
    lvgl.obj_set_style_local_bg_opa(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
    lvgl.obj_set_style_local_border_width(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    return skinAdd(skin.panel, o)
end

-- 240° 环(150 -> 30, 开口朝下)的一个弧对象
local function mkArc(value, color)
    local a = lvgl.arc_create(host, nil)
    lvgl.obj_set_size(a, RING_SZ, RING_SZ)
    lvgl.obj_set_pos(a, RING_X, RING_Y)
    lvgl.arc_set_bg_angles(a, 150, 30)
    lvgl.arc_set_range(a, 0, 100)
    lvgl.arc_set_value(a, value)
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
local function speedColor(v)
    if v >= BLINK_SPEED then
        return C.red
    elseif v >= 45 then
        return C.amber
    end
    return C.accent
end

local function batteryColor(v)
    if v < 20 then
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

------------------------------------------------------------
-- 运行期状态(目标值由 updateDash 写, 显示值由 uiTick 缓动)
------------------------------------------------------------
local g = {
    on = false, -- 仪表盘可见
    stale = false,
    prevSpd = 0, accel = 0, boost = false, -- 加速判定(粒子紫红)
    batValid = false, -- 组件是否给过电量 -- 断链/离线: 读数已清空, 跳过缓动重绘
    spd = 0, spdT = 0,
    pw = 0, pwT = 0,
    bat = 0, batT = 0,
    blinkT = 0, blinkOn = true,
    locked = false,
    lastSpdTxt = "", lastSpdColor = -1,
    lastArcV = -1, lastArcHide = nil, lastArcColor = -1,
    lastBarV = -1, lastPwrColor = -1,
    lastBatBarV = -1, lastBatColor = -1,
    lastPwrTxt = "",
    lastBatTxt = "",
    fxOn = false,
    fxAcc = 0,
    fillPat = nil, -- 画布底色字节串(见 probePattern)
    fillOK = false, -- 能否用 write 铺底色(否则退回 clear(0))
    scene = "none", -- "none" 等遥测 / "dash" 仪表 / "lock" 锁车画面(小锁+车)
    sceneBusy = false, -- 场景切换动画播放中(忽略新请求)
    sceneTarget = nil, -- 场景补间目标("lock"/"dash")
    sceneDeadline = nil, -- 补间兜底截止时刻(mcu.ticks, uiTick 到点直接落位)
    sceneGen = 0, -- 场景代次: 新补间/取消时自增, 迟到的 sys.wait 任务据此退出
    lockKnown = false, -- 是否已经知道锁车状态(第一份遥测之后)
    carFirst = true, -- 第一份快照只落位, 不播动画
    lastInfo = nil, -- 最近一份遥测(改配色后重绘用)
    clearMsg = nil -- 最近一次清屏提示(dashClear)
}

local parts = {}

-- 读数清空后必须复位"上次渲染"缓存, 否则同值文本不会重写, 界面上会停在 "--"
local function resetCache()
    g.lastSpdTxt, g.lastSpdColor = "", -1
    g.lastArcV, g.lastArcHide, g.lastArcColor = -1, nil, -1
    g.lastBarV, g.lastPwrColor = -1, -1
    g.lastBatBarV, g.lastBatColor = -1, -1
    g.lastPwrTxt = ""
end

------------------------------------------------------------
-- 粒子: 绘制 / 生成 / 推进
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
local COL_SPARK = lvgl.color_hex(C.spark) -- 运行中会按 boost 切换

local function drawLine(cv, x1, y1, x2, y2, w, opa)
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
    dsc.color = COL_SPARK
    dsc.width = wi
    dsc.opa = op
    lvgl.canvas_draw_line(cv, pts, 2, dsc)
end

-- 让 LVGL 自己把"页面底色"画进画布, 再把写下的一两个字节原样读回来:
-- 这样既不用猜 RGB565 的字节序, 也不受 LV_COLOR_16_SWAP 配置影响。
-- 失败(没 toStr / 画不出来)就退回 bgPattern。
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
    return bgPattern()
end

local function edgeFade(x, y)
    local f = 1
    if x < P.edge then
        f = x / P.edge
    end
    if x > FX_W - P.edge then
        local t = (FX_W - x) / P.edge
        if t < f then
            f = t
        end
    end
    if y < P.edge then
        local t = y / P.edge
        if t < f then
            f = t
        end
    end
    if y > FX_H - P.edge then
        local t = (FX_H - y) / P.edge
        if t < f then
            f = t
        end
    end
    if f < 0 then
        f = 0
    end
    return f
end

local function spawnParticle(k)
    local ang = math.random() * 6.2831853
    local ca, sa = math.cos(ang), math.sin(ang)
    local sp = (P.vMin + (P.vMax - P.vMin) * k) * (0.65 + 0.70 * math.random())
    local r0 = P.r0Min + (P.r0Max - P.r0Min) * math.random()
    parts[#parts + 1] = {
        x = FX_CX + ca * r0,
        y = FX_CY + sa * r0,
        vx = ca * sp,
        vy = sa * sp,
        age = 0,
        life = P.lifeMin + (P.lifeMax - P.lifeMin) * math.random(),
        a0 = (P.aMin + (P.aMax - P.aMin) * math.random()) * (0.55 + 0.45 * k),
        w = (math.random() < 0.30) and 3 or 2
    }
end

local function stepParticles(dt, k)
    g.fxAcc = g.fxAcc + (P.spawnMin + (P.spawnMax - P.spawnMin) * k) * dt
    while g.fxAcc >= 1 do
        g.fxAcc = g.fxAcc - 1
        if #parts < P.max then
            spawnParticle(k)
        end
    end
    for i = #parts, 1, -1 do
        local p = parts[i]
        p.age = p.age + dt
        if p.age >= p.life then
            table.remove(parts, i)
        else
            local acc = 1 + P.acc * dt
            p.vx = p.vx * acc
            p.vy = p.vy * acc
            p.x = p.x + p.vx * dt
            p.y = p.y + p.vy * dt
            if p.x < -8 or p.x > FX_W + 8 or p.y < -8 or p.y > FX_H + 8 then
                table.remove(parts, i)
            end
        end
    end
end

local function drawParticles(cv)
    for i = 1, #parts do
        local p = parts[i]
        local fade = clamp(p.age / 0.05, 0, 1)
            * clamp((p.life - p.age) / (p.life * 0.4), 0, 1)
            * edgeFade(p.x, p.y)
        local a = p.a0 * fade
        if a > 8 then
            local tf = clamp(p.age / P.t2, 0, 1)
            local hf = clamp(p.age / P.t1, 0, 1)
            local xt = p.x - p.vx * P.t2 * tf
            local yt = p.y - p.vy * P.t2 * tf
            local xh = p.x - p.vx * P.t1 * hf
            local yh = p.y - p.vy * P.t1 * hf
            if a > 70 then
                drawLine(cv, xt, yt, xh, yh, 1, a * 0.32) -- 尾段: 淡
            end
            drawLine(cv, xh, yh, p.x, p.y, p.w, a) -- 头段: 亮
        end
    end
end

------------------------------------------------------------
-- 入场动画: 常驻 lv_anim 模板(pmodeui 写法)
--   * 同一对象同时只能有一段 Lua 动画(exec_cb 共用同一个 C 入口)
--   * 模板 + 回调只建一次, 反复复用, 不再往 registry 里加闭包
------------------------------------------------------------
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
        lvgl.anim_set_time(tpl, ms or 520)
        lvgl.anim_set_path_str(tpl, "ease_out")
        lvgl.anim_start(tpl)
    end
end

-- 通用"横移 + 透明度"补间(车辆进出用): 返回 run(x0, x1, o0, o1, ms, path)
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
        lvgl.anim_set_time(tpl, ms or 500)
        lvgl.anim_set_path_str(tpl, path or "ease_out")
        lvgl.anim_start(tpl)
    end
end

------------------------------------------------------------
-- 粒子画布擦除(把整块涂成页面底色, 而不是黑色)
------------------------------------------------------------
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

------------------------------------------------------------
-- 自定义背景图模式
--   背景图生效时:
--    ① 右侧磁贴改为全透明(否则磁贴的 panel 底色会盖住背景图);
--    ② 粒子画布整块隐藏并停掉粒子(画布是不透明位图, 每帧要铺页面底色,
--      放在背景图上会压出一块纯色方块, 无法透出背景图)。
--   背景图移除后原样恢复。
------------------------------------------------------------
local function applyBgMode()
    local on = (manifest.bg ~= nil) and (ui.bgImg ~= nil)
    g.bgOn = on
    local opa = on and lvgl.OPA_TRANSP or 255
    for _, o in ipairs(skin.panel) do
        lvgl.obj_set_style_local_bg_opa(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
    end
    if ui.cv then
        lvgl.obj_set_hidden(ui.cv, on)
    end
    if on then
        parts = {}
        g.fxAcc = 0
    elseif g.fxOn then
        clearCanvas()
    end
end

------------------------------------------------------------
-- build: 创建全部组件
------------------------------------------------------------
local function buildUI()
    ui.elems = ui.elems or {}
    ui.scr = root
    lvgl.obj_set_style_local_bg_color(host, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    -- 仪表盘根容器: 入场动画整体平移 + 淡入(opaque → 子控件一起变)
    local cont = lvgl.cont_create(host, nil)
    lvgl.obj_set_size(cont, 320, 240)
    lvgl.obj_set_pos(cont, 0, 0)
    lvgl.obj_set_style_local_pad_all(cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    host = cont -- 后续所有控件都挂到容器里
    ui.cont = cont
    ui.contSlide = mkSlider(cont)
    ui.elems[1] = cont

    -- 自定义背景图: 压在容器最底层(仪表/锁车/车模都在它之上);
    -- 启动时若根目录清单里有已上传的背景图就加载, 否则保持隐藏
    local bgImg = lvgl.img_create(cont, nil)
    lvgl.obj_set_pos(bgImg, 0, 0)
    lvgl.obj_set_hidden(bgImg, true)
    ui.bgImg = bgImg
    local bgPath = currentBgPath()
    if bgPath then
        lvgl.img_set_src(bgImg, bgPath)
        lvgl.obj_set_hidden(bgImg, false)
    end

    -- 仪表层: 所有读数控件挂这里, 锁车时整层藏起来(只留小锁 + 车模)
    local dash = lvgl.cont_create(cont, nil)
    lvgl.obj_set_size(dash, 320, 240)
    lvgl.obj_set_pos(dash, 0, 0)
    lvgl.obj_set_style_local_pad_all(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.dash = dash
    ui.dashFade = mkTween(dash, 0) -- 只用来淡入淡出(x 恒为 0)
    host = dash

    -- 顶栏: 右档位(左连接状态挂在根容器上, 锁车画面也能显示, 见下方)
    ui.gear = lvgl.label_create(host, nil)
    lvgl.label_set_text(ui.gear, "")
    setFont(ui.gear, F.z16)
    setColor(ui.gear, C.text)
    lvgl.obj_align(ui.gear, nil, lvgl.ALIGN_IN_TOP_RIGHT, -8, 0)

    -- 粒子层: 整块 canvas 压在最底, 画在速度数字后面
    local buf = zbuff.create({ FX_W, FX_H, 16 }, 0, zbuff.HEAP_AUTO)
    if buf then
        local cv = lvgl.canvas_create(host, nil)
        lvgl.canvas_set_buffer(cv, buf, FX_W, FX_H, CF_TRUE_COLOR)
        lvgl.obj_set_pos(cv, FX_X, FX_Y)
        ui.buf, ui.cv, g.fxOn = buf, cv, true
        -- 每帧把画布涂成页面底色, 环内不会出现黑色方块
        g.fillPat = string.rep(probePattern(buf, cv), FX_W * FILL_ROWS)
        g.fillOK = (type(buf.write) == "function")
        if not g.fillOK then
            log.warn("nbdash", "zbuff 无 write 接口, 粒子画布底色退回黑色")
        end
        clearCanvas() -- 取样画了两颗像素, 顺手把整块涂成底色
    else
        log.error("nbdash", "粒子 canvas 内存申请失败, 关闭粒子特效")
    end

    -- 速度环: 底槽 + 指示弧
    ui.trk = skinAdd(skin.track, mkArc(100, C.track))
    ui.arc = mkArc(0, C.accent)

    -- 环内: 大号车速 + 下方的 km/h + 行驶状态
    ui.spd = lvgl.label_create(host, nil)
    lvgl.label_set_text(ui.spd, "--")
    setFont(ui.spd, F.jbm56)
    setColor(ui.spd, C.text)
    lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)

    -- km/h 落到数字正下方: 对齐环心(与 JBM56 行高无关), 12px 弱化
    ui.unit = lvgl.label_create(host, nil)
    lvgl.label_set_text(ui.unit, "km/h")
    setFont(ui.unit, F.z12)
    setColor(ui.unit, C.dim)
    lvgl.obj_align(ui.unit, ui.arc, lvgl.ALIGN_CENTER, 0, UNIT_DY)
    skinAdd(skin.dim, ui.unit)

    ui.state = lvgl.label_create(host, nil)
    lvgl.label_set_text(ui.state, "")
    setFont(ui.state, F.z16)
    setColor(ui.state, C.dim)
    lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)

    -- 环下: 功率条 + 功率文本
    local pbar = lvgl.bar_create(host, nil)
    lvgl.obj_set_size(pbar, PBAR_W, PBAR_H)
    lvgl.obj_set_pos(pbar, PBAR_X, PBAR_Y)
    lvgl.bar_set_range(pbar, 0, POWER_MAX)
    lvgl.bar_set_value(pbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_radius(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, PBAR_H / 2)
    lvgl.obj_set_style_local_border_width(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(pbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, PBAR_H / 2)
    lvgl.obj_set_style_local_bg_color(pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    ui.pbar = pbar
    skinAdd(skin.barbg, pbar)

    ui.pwr = lvgl.label_create(host, nil)
    lvgl.label_set_text(ui.pwr, "--")
    setFont(ui.pwr, F.z22)
    setColor(ui.pwr, C.dim)
    lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, PWR_DY)

    -- 右侧磁贴: 骑行(时长 + 里程) / 电压(+电流) / 电量(+续航)
    local tr = mkTile(TILE_X, T_R_Y, TILE_W, T_H)
    ui.tr = tr
    mkCap(tr, "骑行")
    ui.vTrip = mkSub(tr, "")
    ui.vTime = mkVal(tr, "--", C.text)

    local tv = mkTile(TILE_X, T_V_Y, TILE_W, T_H)
    ui.tv = tv
    mkCap(tv, "电压")
    ui.vCur = mkSub(tv, "")
    ui.vVolt = mkVal(tv, "--", C.text)

    local tb = mkTile(TILE_X, T_B_Y, TILE_W, T_B_H)
    ui.tb = tb
    mkCap(tb, "电量")
    ui.vRange = mkSub(tb, "")
    ui.vBat = lvgl.label_create(host, nil)
    lvgl.label_set_text(ui.vBat, "--")
    setFont(ui.vBat, F.jbm56)
    setColor(ui.vBat, C.text)
    lvgl.obj_align(ui.vBat, tb, lvgl.ALIGN_IN_TOP_LEFT, 9, BAT_DY)
    ui.vBatUnit = lvgl.label_create(host, nil)
    lvgl.label_set_text(ui.vBatUnit, "%")
    setFont(ui.vBatUnit, F.z16)
    setColor(ui.vBatUnit, C.dim)
    lvgl.obj_align(ui.vBatUnit, ui.vBat, lvgl.ALIGN_OUT_RIGHT_MID, 2, 14)
    skinAdd(skin.dim, ui.vBatUnit)

    local bbar = lvgl.bar_create(host, nil)
    lvgl.obj_set_size(bbar, 108, 6)
    lvgl.bar_set_range(bbar, 0, 100)
    lvgl.bar_set_value(bbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_align(bbar, tb, lvgl.ALIGN_IN_BOTTOM_LEFT, 10, BBAR_DY) -- 贴磁贴底边, 磁贴变高变矮都不动
    lvgl.obj_set_style_local_bg_color(bbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_radius(bbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 3)
    lvgl.obj_set_style_local_border_width(bbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(bbar, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(bbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, 3)
    lvgl.obj_set_style_local_bg_color(bbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.accent))
    ui.bbar = bbar
    skinAdd(skin.barbg, bbar)

    -- 锁车场景层: 白色小锁(位图) + 车模(建在仪表层之后 → z 序压在仪表之上)
    host = cont
    local lock = lvgl.img_create(host, nil)
    lvgl.img_set_src(lock, LOCK_IMG)
    lvgl.obj_set_pos(lock, LOCK_X, LOCK_CY)
    ui.lock = lock
    ui.lockRun = mkTween(lock, LOCK_CY)

    local car = lvgl.img_create(host, nil)
    lvgl.img_set_src(car, currentCarPath()) -- 启动时加载自定义车模(无则内置 /luadb/car.png)
    lvgl.obj_set_pos(car, CAR_OFF_X, CAR_Y)
    lvgl.obj_set_style_local_opa_scale(car, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_hidden(car, true)
    ui.car = car
    ui.carRun = mkTween(car, CAR_Y)

    -- 顶栏连接状态: 放在根容器(cont)而不是仪表层(dash)里,
    -- 这样锁车画面隐藏仪表层时它仍然可见, 与正常仪表顶栏一致。
    ui.sta = lvgl.label_create(cont, nil)
    lvgl.label_set_text(ui.sta, "")
    setFont(ui.sta, F.z12)
    setColor(ui.sta, C.dim)
    lvgl.obj_align(ui.sta, cont, lvgl.ALIGN_IN_TOP_LEFT, 7, 2)

    -- 开机先摆"锁车画面"(小锁 + 车模): 避免连接前的黑屏;
    -- 第一份遥测若已解锁, 会播"车骑走 + 小锁消失 → 仪表亮起"
    lvgl.obj_set_hidden(dash, true)
    lvgl.obj_set_pos(car, CAR_X, CAR_Y)
    lvgl.obj_set_style_local_opa_scale(car, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
    lvgl.obj_set_hidden(car, false)
    lvgl.obj_set_pos(ui.lock, LOCK_X, LOCK_CY)
    lvgl.obj_set_style_local_opa_scale(ui.lock, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
    lvgl.obj_set_hidden(ui.lock, false)
    g.scene = "lock"

    -- 启动时若已加载自定义背景图: 磁贴透明 + 隐藏粒子层
    applyBgMode()

    g.on = true
    return ui
end

------------------------------------------------------------
-- 顶栏连接状态
------------------------------------------------------------
local function setSta(txt, color)
    if ui.sta == nil then
        return
    end
    lvgl.label_set_text(ui.sta, "· " .. tostring(txt or ""))
    local c = color
    if c == nil then
        c = (txt == "在线") and C.green or C.dim
    end
    setColor(ui.sta, c)
    lvgl.obj_align(ui.sta, ui.cont, lvgl.ALIGN_IN_TOP_LEFT, 7, 2)
end

------------------------------------------------------------
-- 场景切换(仪表 / 锁车画面)
--   为什么用 sys.wait 串: 一段 lv_anim 只能表达一次补间, "先…再…"用 task
--   串起来最直观; 每段补间都用常驻模板(见 mkTween), 不产生闭包垃圾。
------------------------------------------------------------
local function carSnap(x, opa)
    lvgl.obj_set_pos(ui.car, x, CAR_Y)
    lvgl.obj_set_style_local_opa_scale(ui.car, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
end

local function lockSnap(x, opa)
    lvgl.obj_set_pos(ui.lock, x, LOCK_CY)
    lvgl.obj_set_style_local_opa_scale(ui.lock, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
end

-- 直接落到某个场景, 不播动画(开机第一帧 / 断链后状态跳变 / 从配置页回来)
local function sceneSet(name)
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
        lvgl.obj_set_hidden(ui.car, false)
        lvgl.obj_set_hidden(ui.lock, false)
        carSnap(CAR_X, 255)
        lockSnap(LOCK_X, 255)
        lvgl.obj_set_hidden(ui.sta, false) -- 锁车画面同样显示顶栏连接状态
    elseif name == "dash" then
        lvgl.obj_set_hidden(ui.car, true)
        lvgl.obj_set_hidden(ui.lock, true)
        lvgl.obj_set_style_local_opa_scale(ui.dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
        lvgl.obj_set_hidden(ui.dash, false)
        lvgl.obj_set_hidden(ui.sta, false)
    else -- "none": 两层都不显示(开机等遥测 / 退到配置页)
        lvgl.obj_set_hidden(ui.dash, true)
        lvgl.obj_set_hidden(ui.car, true)
        lvgl.obj_set_hidden(ui.lock, true)
        lvgl.obj_set_hidden(ui.sta, true)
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

-- 锁车: 仪表淡出 → 小锁在正中浮现 → 小锁滑到左侧 + 车辆从右侧进场
local function playLock(gen)
    sys.taskInit(function()
        if not alive or gen ~= g.sceneGen then return end
        if g.scene == "dash" then
            ui.dashFade(0, 0, 255, 0, DASH_FADE_MS) -- 仪表整体淡出
            sys.wait(DASH_FADE_MS + 30)
            if not alive or gen ~= g.sceneGen then return end
            lvgl.obj_set_hidden(ui.dash, true)
        end
        g.scene = "lock"
        lvgl.obj_set_hidden(ui.lock, false)
        lockSnap(LOCK_CX, 0)
        ui.lockRun(LOCK_CX, LOCK_CX, 0, 255, LOCK_FADE_MS) -- ① 正中浮现
        sys.wait(LOCK_FADE_MS + 40)
        if not alive or gen ~= g.sceneGen then return end
        ui.lockRun(LOCK_CX, LOCK_X, 255, 255, LOCK_MOVE_MS) -- ② 滑到左侧
        lvgl.obj_set_hidden(ui.car, false)
        carSnap(CAR_OFF_X, 0)
        ui.carRun(CAR_OFF_X, CAR_X, 0, 255, CAR_IN_MS) -- ③ 车辆同时进场
        sys.wait(CAR_IN_MS + 60)
        if not alive or gen ~= g.sceneGen then return end
        carSnap(CAR_X, 255) -- 落位校正(动画最后一帧可能差 1px)
        lockSnap(LOCK_X, 255)
        g.sceneDeadline = nil
        g.sceneBusy = false
    end)
end

-- 解锁: 车辆原路退出 + 小锁滑到正中后消失 → 仪表淡入
local function playUnlock(gen)
    sys.taskInit(function()
        if not alive or gen ~= g.sceneGen then return end
        g.scene = "dash" -- 提前置位: uiTick 立刻恢复仪表刷新, 淡入时数值已是最新
        lvgl.obj_set_hidden(ui.car, false)
        ui.carRun(CAR_X, CAR_OFF_X, 255, 0, CAR_OUT_MS) -- ① 车辆退出
        ui.lockRun(LOCK_X, LOCK_CX, 255, 255, LOCK_MOVE_MS) -- ② 小锁滑到正中
        sys.wait(LOCK_MOVE_MS + 40)
        if not alive or gen ~= g.sceneGen then return end
        ui.lockRun(LOCK_CX, LOCK_CX, 255, 0, LOCK_FADE_MS) -- ③ 到中间后消失
        sys.wait(LOCK_FADE_MS + 40)
        if not alive or gen ~= g.sceneGen then return end
        lvgl.obj_set_hidden(ui.lock, true)
        if CAR_OUT_MS > LOCK_MOVE_MS + LOCK_FADE_MS then
            sys.wait(CAR_OUT_MS - LOCK_MOVE_MS - LOCK_FADE_MS + 60)
            if not alive or gen ~= g.sceneGen then return end
        end
        lvgl.obj_set_hidden(ui.car, true)
        carSnap(CAR_X, 255) -- 车归位藏着, 下次锁车从这里出场
        lockSnap(LOCK_X, 255)
        lvgl.obj_set_style_local_opa_scale(ui.dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
        lvgl.obj_set_hidden(ui.dash, false)
        ui.dashFade(0, 0, 0, 255, DASH_FADE_MS) -- ④ 仪表淡入
        sys.wait(DASH_FADE_MS + 40)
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
        return false -- 已经是这一幕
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
        if g.fxOn then
            clearCanvas()
        end
        parts = {}
        g.fxAcc = 0
        if not was then
            if previewMode then
                lvgl.obj_set_pos(ui.cont, 0, 0)
                lvgl.obj_set_style_local_opa_scale(ui.cont, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
            else
                ui.contSlide(56, 0, 520) -- 从右侧滑入 + 淡入
            end
            -- 场景: 已知状态直接落位(从配置页回来不用再演一遍);
            -- 未知(刚开机)先摆锁车画面, 等第一份遥测决定"解锁亮仪表"还是"继续锁着"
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
    g.stale = false
    g.lastInfo = info
    g.spdT = clamp(info.speed or 0, 0, 999)
    g.pwT = info.power or 0
    if info.battery ~= nil then
        g.batT = clamp(info.battery, 0, 100)
        g.batValid = true
    else
        g.batValid = false
    end
    -- 锁车状态跳变 → 锁车画面/仪表切换(见 carFx)
    local locked = info.locked and true or false
    local lockChanged = (locked ~= g.locked)
    g.locked = locked
    if g.carFirst then
        g.carFirst = false
        g.lockKnown = true
        -- 开机/重连后的第一份遥测: 和当前画面不一致就切片(解锁 → 车骑走, 仪表亮起)
        if (g.scene == "lock") ~= locked then
            carFx(locked and "lock" or "unlock")
        end
    elseif lockChanged then
        carFx(locked and "lock" or "unlock")
    end

    -- 档位: 直接显示数字(0 档 = A); 锁车(= P 档) 显示 P
    local gearTxt
    if g.locked then
        gearTxt = "P"
    elseif info.gear ~= nil then
        gearTxt = (info.gear == 0) and "A" or tostring(info.gear)
    else
        gearTxt = "—"
    end
    lvgl.label_set_text(ui.gear, gearTxt)
    setColor(ui.gear, g.locked and C.amber or C.text)
    lvgl.obj_align(ui.gear, nil, lvgl.ALIGN_IN_TOP_RIGHT, -8, 0)

    -- 环内状态
    local stTxt, stColor
    if g.locked then
        stTxt, stColor = "已锁车", C.amber
    elseif g.spdT > 1 then
        stTxt, stColor = "行驶中", C.accent
    else
        stTxt, stColor = "待机", C.dim
    end
    lvgl.label_set_text(ui.state, stTxt)
    setColor(ui.state, stColor)
    lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)

    -- 骑行: 时长(大) + 里程(右上)
    lvgl.label_set_text(ui.vTime, info.trip_time and fmtTime(info.trip_time) or "--")
    setColor(ui.vTime, info.trip_time and C.text or C.dim)
    lvgl.label_set_text(ui.vTrip, info.trip and string.format("里程 %.1fkm", info.trip) or "")
    realignSub(ui.vTrip, ui.tr)

    -- 电压(大) + 电流(右上); 组件没给 current 时用 P/V 反推
    lvgl.label_set_text(ui.vVolt, info.voltage and string.format("%.1fV", info.voltage) or "--")
    setColor(ui.vVolt, info.voltage and C.text or C.dim)
    local cur = info.current
    if cur == nil and info.power and info.voltage and info.voltage > 1 then
        cur = info.power / info.voltage
    end
    lvgl.label_set_text(ui.vCur, cur and string.format("%.1fA", cur) or "")
    local ccol = C.dim
    if cur and cur > 0.5 then
        ccol = C.orange -- 放电(驱动)
    elseif cur and cur < -0.5 then
        ccol = C.green -- 回充
    end
    setColor(ui.vCur, ccol)
    realignSub(ui.vCur, ui.tv)

    -- 电量磁贴右上: 续航
    lvgl.label_set_text(ui.vRange, info.range and string.format("续航 %.1fkm", info.range) or "")
    setColor(ui.vRange, C.dim)
    realignSub(ui.vRange, ui.tb)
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
    g.blinkT = 0
    resetCache()
    lvgl.arc_set_value(ui.arc, 0)
    lvgl.obj_set_hidden(ui.arc, true)
    lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    lvgl.label_set_text(ui.spd, "--")
    setColor(ui.spd, C.dim)
    lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)
    lvgl.obj_align(ui.unit, ui.arc, lvgl.ALIGN_CENTER, 0, UNIT_DY)
    lvgl.label_set_text(ui.pwr, "--")
    setColor(ui.pwr, C.dim)
    lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, PWR_DY)
    lvgl.label_set_text(ui.state, msg or "离线")
    setColor(ui.state, color or C.dim)
    lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)
    lvgl.label_set_text(ui.gear, "—")
    setColor(ui.gear, C.dim)
    lvgl.obj_align(ui.gear, nil, lvgl.ALIGN_IN_TOP_RIGHT, -8, 0)
    lvgl.label_set_text(ui.vTime, "--")
    setColor(ui.vTime, C.dim)
    lvgl.label_set_text(ui.vTrip, "")
    realignSub(ui.vTrip, ui.tr)
    lvgl.label_set_text(ui.vVolt, "--")
    setColor(ui.vVolt, C.dim)
    lvgl.label_set_text(ui.vCur, "")
    realignSub(ui.vCur, ui.tv)
    lvgl.label_set_text(ui.vRange, "")
    realignSub(ui.vRange, ui.tb)
    g.bat, g.batT, g.batValid = 0, 0, false
    lvgl.label_set_text(ui.vBat, "--")
    setColor(ui.vBat, C.dim)
    lvgl.obj_align(ui.vBat, ui.tb, lvgl.ALIGN_IN_TOP_LEFT, 9, BAT_DY)
    lvgl.obj_set_hidden(ui.vBatUnit, true)
    lvgl.bar_set_value(ui.bbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(ui.bbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(C.dim))
    g.lastBatBarV, g.lastBatColor = -1, -1
end

------------------------------------------------------------
-- 首次配置引导页(手机连 AP → 浏览器配置)
--   两个二维码: ① 加入 Wi-Fi(内含 SSID/口令)  ② 打开配置页
--   AP 的 SSID/口令由 wlanfuc.lua 生成, 放在全局 AP_SSID / AP_PASS
------------------------------------------------------------
local function mkQR(parent, x, y, text)
    if not lvgl.qrcode_create then
        return nil -- 固件没开二维码: 只显示文字提示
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

    -- 先用已知信息生成(Wi-Fi 口令在模块加载时就有了), SSID 等 AP 起来后 refreshCfg 回填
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
            return -- 没建过就别建(日常启动不该白建二维码)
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
-- 每帧: 平滑 + 环 + 功率 + 电量 + 粒子 + 闪烁
------------------------------------------------------------
local function uiTick(dt)
    sceneWatchdog() -- 场景补间兜底(丢失 sys.wait 唤醒时的自愈)
    if ui.arc == nil or not g.on or g.stale then
        return
    end
    if g.scene ~= "dash" then
        return -- 锁车画面/开机空场: 仪表不可见, 不必逐帧算粒子与缓动
    end

    -- 指数缓动(帧率无关): 车速快 / 功率中 / 电量慢
    g.spd = g.spd + (g.spdT - g.spd) * (1 - math.exp(-dt * 11))
    g.pw = g.pw + (g.pwT - g.pw) * (1 - math.exp(-dt * 7))
    g.bat = g.bat + (g.batT - g.bat) * (1 - math.exp(-dt * 3))

    -- 速度环: 指针位置 + 分级颜色(0 时隐藏指示弧, 免得留一个圆点)
    local v = math.floor(g.spd + 0.5)
    local k = clamp(g.spd / SPEED_MAX, 0, 1)
    local av = math.floor(k * 100 + 0.5)
    if av ~= g.lastArcV then
        lvgl.arc_set_value(ui.arc, av)
        g.lastArcV = av
    end
    local hideArc = k < 0.005
    if hideArc ~= g.lastArcHide then
        lvgl.obj_set_hidden(ui.arc, hideArc)
        g.lastArcHide = hideArc
    end
    local ac = g.locked and C.stale or speedColor(g.spd)
    if ac ~= g.lastArcColor then
        lvgl.obj_set_style_local_line_color(ui.arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
            lvgl.color_hex(ac))
        g.lastArcColor = ac
    end

    -- 车速数字: 高速红/白 3.5Hz 闪烁
    local txt = string.format("%d", v)
    if txt ~= g.lastSpdTxt then
        lvgl.label_set_text(ui.spd, txt)
        lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)
        lvgl.obj_align(ui.unit, ui.arc, lvgl.ALIGN_CENTER, 0, UNIT_DY)
        g.lastSpdTxt = txt
    end
    local c
    if g.locked then
        c = C.dim
        g.blinkT = 0
    elseif g.spd >= BLINK_SPEED then
        g.blinkT = g.blinkT + dt
        c = (math.floor(g.blinkT * BLINK_HZ * 2) % 2 == 0) and C.red or C.text
    else
        g.blinkT = 0
        c = C.text
    end
    if c ~= g.lastSpdColor then
        setColor(ui.spd, c)
        g.lastSpdColor = c
    end

    -- 功率条 + 功率文本(驱动=橙, 动能回收=绿)
    local w = math.floor(g.pw + 0.5)
    local wc, wtxt = C.dim, "0 W"
    if w > 5 then
        wc, wtxt = C.orange, string.format("%d W", w)
    elseif w < -5 then
        wc, wtxt = C.green, string.format("回收 %d W", -w)
    end
    local bv = clamp(math.abs(w), 0, POWER_MAX)
    if bv ~= g.lastBarV then
        lvgl.bar_set_value(ui.pbar, bv, lvgl.ANIM_OFF)
        g.lastBarV = bv
    end
    if wc ~= g.lastPwrColor then
        lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT,
            lvgl.color_hex(wc))
        setColor(ui.pwr, wc)
        g.lastPwrColor = wc
    end
    if wtxt ~= g.lastPwrTxt then
        lvgl.label_set_text(ui.pwr, wtxt)
        lvgl.obj_align(ui.pwr, ui.arc, lvgl.ALIGN_CENTER, 0, PWR_DY)
        g.lastPwrTxt = wtxt
    end
    -- 电量: 大数字 + 电量条(数据缺失时显示 "--" 而不是 0%)
    local bt = math.floor(g.bat + 0.5)
    local btxt = g.batValid and string.format("%d", bt) or "--"
    if btxt ~= g.lastBatTxt then
        lvgl.label_set_text(ui.vBat, btxt)
        lvgl.obj_align(ui.vBat, ui.tb, lvgl.ALIGN_IN_TOP_LEFT, 9, BAT_DY)
        lvgl.obj_align(ui.vBatUnit, ui.vBat, lvgl.ALIGN_OUT_RIGHT_MID, 2, 14)
        lvgl.obj_set_hidden(ui.vBatUnit, not g.batValid)
        g.lastBatTxt = btxt
    end
    local bv = g.batValid and clamp(bt, 0, 100) or 0
    if bv ~= g.lastBatBarV then
        lvgl.bar_set_value(ui.bbar, bv, lvgl.ANIM_OFF)
        g.lastBatBarV = bv
    end
    local bc = g.batValid and batteryColor(bt) or C.dim
    if bc ~= g.lastBatColor then
        lvgl.obj_set_style_local_bg_color(ui.bbar, lvgl.BAR_PART_INDIC, lvgl.STATE_DEFAULT,
            lvgl.color_hex(bc))
        setColor(ui.vBat, (not g.batValid) and C.dim or ((bt < 20) and C.red or C.text))
        g.lastBatColor = bc
    end

    -- 加速判定(车速平滑后求导) / 大功率: 粒子转紫红
    local dv = g.spd - g.prevSpd
    g.prevSpd = g.spd
    local acc = (dt > 0) and (dv / dt) or 0
    g.accel = g.accel + (acc - g.accel) * (1 - math.exp(-dt * 5))
    local boost = (g.accel > ACCEL_BOOST) or (g.pwT > POWER_BOOST)
    if boost ~= g.lastBoost then
        g.boost = boost
        g.lastBoost = boost
        COL_SPARK = lvgl.color_hex(boost and C.sparkBoost or C.spark)
    end

    -- 粒子层(自定义背景图生效时关闭: 不透明画布会遮住背景图)
    if g.fxOn and not g.bgOn then
        local pk = clamp(g.spd / 70, 0, 1)
        if pk > 0.02 or #parts > 0 then
            stepParticles(dt, pk)
            clearCanvas() -- 涂页面底色(memset/逐行拷贝), 环内不再是黑方块
            drawParticles(ui.cv)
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
        lvgl.obj_set_style_local_bg_color(o, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    end
    for _, r in ipairs(skin.cfg) do
        if r.o == ui.cfgSta then
            setColor(r.o, ui.cfgStaColor or C.accent)
        else
            setColor(r.o, C[r.role])
        end
    end

    -- 粒子画布: 重新采样页面底色并铺满; 粒子颜色下一帧按新主题切换
    if ui.buf and ui.cv then
        g.fillPat = string.rep(probePattern(ui.buf, ui.cv), FX_W * FILL_ROWS)
        clearCanvas()
    end
    resetCache()
    g.lastBoost = nil

    -- 动态读数立即用最近一份数据重绘(离线态则重放清空态)
    if g.stale then
        if ui.arc then
            dashClear(g.clearMsg or "离线")
        end
    elseif g.lastInfo then
        updateDash(g.lastInfo)
        uiTick(0)
    end
    if ui.cfgSta then
        setCfgSta(ui.cfgStaTxt or "", ui.cfgStaColor)
    end
    if ui.sta and type(STATUS) == "table" then
        setSta(STATUS.STA or "", nil)
    end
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
