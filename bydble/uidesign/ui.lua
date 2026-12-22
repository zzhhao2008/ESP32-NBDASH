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
--   默认配色见 THEME_DEFAULT; 网页「个性化」保存后写入根目录 /ui_theme.json,
--   启动加载时覆盖 C 中对应项(掉电保持)
------------------------------------------------------------
UI_THEME_FILE = "/ui_theme.json"     -- 自定义配色(可写根目录, 非 /luadb)
UI_IMG_MANIFEST = "/ui_images.json"  -- 自定义壁纸清单(文件名/序号, 避免 LVGL 图片缓存命中旧文件)

local THEME_KEYS = { "bg", "panel", "track", "text", "dim", "accent", "amber",
    "green", "orange", "red", "stale" }
local THEME_DEFAULT = {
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
        log.warn("bydble", "主题文件解析失败, 使用默认配色")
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
    log.info("bydble", "已加载自定义配色", UI_THEME_FILE)
end

-- 启动加载: 根目录 /ui_images.json → 当前自定义壁纸路径
local manifest = { bg = nil, seq = 0 }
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
        log.warn("bydble", "壁纸清单解析失败, 使用默认背景")
        return
    end
    local seq = tonumber(t.seq) or 0
    if seq < 0 or seq > 100000000 then
        seq = 0
    end
    manifest.seq = math.floor(seq)
    local p = t.bg
    if type(p) == "string" and p:match("^/ui_bg_%d+%.png$") and fileExists(p) then
        manifest.bg = p
    end
    if manifest.bg then
        log.info("bydble", "已加载自定义壁纸", manifest.bg)
    end
end

local function saveManifest()
    if not (io and io.writeFile and json and json.encode) then
        return false
    end
    local ok, r = pcall(io.writeFile, UI_IMG_MANIFEST, json.encode({
        bg = manifest.bg, seq = manifest.seq
    }))
    return ok and r and true or false
end

loadThemeFromFile()
loadManifest()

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

-- 主题相关控件登记(网页改配色时无需重建 UI, 直接改样式)
local skin = { dim = {}, panel = {}, track = {}, barbg = {} }
local function skinAdd(list, o)
    list[#list + 1] = o
    return o
end

-- 最近一帧数据/状态(改配色后即时重绘用)
local lastInfo, lastAdv = nil, nil
local lastStaTxt, lastStaColor = "", nil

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
    lastStaTxt, lastStaColor = tostring(txt or ""), color
    if ui == nil or ui.sta == nil then
        return
    end
    lvgl.label_set_text(ui.sta, "· " .. lastStaTxt)
    local c = color
    if c == nil then
        c = (txt == "在线") and C.green or C.dim
    end
    setColor(ui.sta, c)
    lvgl.obj_align(ui.sta, nil, lvgl.ALIGN_IN_TOP_LEFT, 7, 2)
end

-- 圆角磁贴(纯背景面板, 不接收触摸; 壁纸生效时由 applyBgMode 置为透明以露出壁纸)
local function mkTile(x, y, w, h)
    local o = lvgl.obj_create(parentNode, nil)
    lvgl.obj_set_size(o, w, h)
    lvgl.obj_set_pos(o, x, y)
    lvgl.obj_set_style_local_radius(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.panel))
    lvgl.obj_set_style_local_bg_opa(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
    lvgl.obj_set_style_local_border_width(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    return skinAdd(skin.panel, o)
end

-- 磁贴标题(12px 说明文字)
local function mkCap(tile, txt)
    local o = mkLabel(txt, F.z12, C.dim)
    lvgl.obj_align(o, tile, lvgl.ALIGN_IN_TOP_LEFT, CAP_X, CAP_Y)
    return skinAdd(skin.dim, o)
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
-- 自定义壁纸模式
--   壁纸生效时: 右侧磁贴改为透明(否则磁贴底色会盖住壁纸);
--   壁纸移除后原样恢复。
------------------------------------------------------------
local function applyBgMode()
    local on = (manifest.bg ~= nil) and (ui.bgImg ~= nil)
    local opa = on and lvgl.OPA_TRANSP or 255
    for _, o in ipairs(skin.panel) do
        lvgl.obj_set_style_local_bg_opa(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, opa)
    end
end

------------------------------------------------------------
-- build: 创建全部组件
------------------------------------------------------------
function buildUI()
    lvgl.obj_set_style_local_bg_color(parentNode, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    -- 自定义壁纸: 压在屏幕最底层(仪表控件/配置引导均在其上);
    -- 启动时若清单里有已上传的壁纸就加载, 否则保持隐藏
    local bgImg = lvgl.img_create(parentNode, nil)
    lvgl.obj_set_pos(bgImg, 0, 0)
    lvgl.obj_set_hidden(bgImg, true)
    ui.bgImg = bgImg
    if manifest.bg then
        lvgl.img_set_src(bgImg, manifest.bg)
        lvgl.obj_set_hidden(bgImg, false)
    end

    -- 顶栏: 左连接状态(setSta 更新) / 右压差
    local sta = skinAdd(skin.dim, reg("sta", mkLabel("", F.z12, C.dim)))
    lvgl.obj_align(sta, nil, lvgl.ALIGN_IN_TOP_LEFT, 7, 2)
    local dlt = skinAdd(skin.dim, reg("dlt", mkLabel("", F.z12, C.dim)))
    realignR(dlt, -7, 2)

    -- SoC 圆环: 先画底槽(整圈 240°), 再画指示弧
    local trk = reg("trk", skinAdd(skin.track, mkArc(100, C.track)))
    local arc = reg("arc", mkArc(0, C.accent))

    -- 环内: 大号百分数(JBM56) + 小号 "%" + 充放电状态
    local soc = reg("soc", mkLabel("--", F.jbm56, C.text))
    lvgl.obj_align(soc, arc, lvgl.ALIGN_CENTER, 0, SOC_DY)
    local pct = skinAdd(skin.dim, reg("pct", mkLabel("%", F.z22, C.dim)))
    lvgl.obj_align(pct, soc, lvgl.ALIGN_OUT_RIGHT_MID, 2, PCT_DY)
    lvgl.obj_set_hidden(pct, true)
    local state = skinAdd(skin.dim, reg("state", mkLabel("", F.z16, C.dim)))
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
    skinAdd(skin.barbg, pbar)

    local pwr = skinAdd(skin.dim, reg("pwr", mkLabel("--", F.z22, C.dim)))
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
    reg("vTRange", skinAdd(skin.dim, mkLabel("", F.z12, C.dim)))
    lvgl.obj_align(ui.vTRange, tt, lvgl.ALIGN_IN_TOP_RIGHT, -10, CAP_Y)
    local tBig = reg("vT", mkLabel("--", F.jbm56, C.accent))
    lvgl.obj_align(tBig, tt, lvgl.ALIGN_IN_TOP_LEFT, 9, 30)
    local tUnit = skinAdd(skin.dim, reg("vTUnit", mkLabel("C", F.z16, C.dim)))
    lvgl.obj_align(tUnit, tBig, lvgl.ALIGN_OUT_RIGHT_MID, 2, 14)
    lvgl.obj_set_hidden(tUnit, true)

    applyBgMode() -- 启动时若已加载自定义壁纸: 磁贴透明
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
    lastInfo, lastAdv = info, nil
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
    lastInfo, lastAdv = nil, info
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
    lastInfo, lastAdv = nil, nil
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
-- 个性化: 配色方案 / 自定义壁纸 (网页上传 → 根目录持久化 → 启动加载)
------------------------------------------------------------

-- 当前配色(全部返回 6 位十六进制字符串, 不含 '#')
function uiThemeGet()
    local out = {}
    for _, k in ipairs(THEME_KEYS) do
        out[k] = string.format("%06x", C[k])
    end
    return out
end

-- 把 C 里的颜色重新刷到静态控件 + 立即用最近数据重绘(无需重建 UI)
local function applyThemeStyles()
    lvgl.obj_set_style_local_bg_color(parentNode, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT,
        lvgl.color_hex(C.bg))

    for _, o in ipairs(skin.dim) do
        setColor(o, C.dim)
    end
    for _, o in ipairs(skin.panel) do
        lvgl.obj_set_style_local_bg_color(o, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT,
            lvgl.color_hex(C.panel))
    end
    for _, o in ipairs(skin.track) do
        lvgl.obj_set_style_local_line_color(o, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
            lvgl.color_hex(C.track))
    end
    for _, o in ipairs(skin.barbg) do
        lvgl.obj_set_style_local_bg_color(o, lvgl.BAR_PART_BG, lvgl.STATE_DEFAULT,
            lvgl.color_hex(C.track))
    end

    -- 动态读数立即用最近一份数据重绘(离线态则重放清空态)
    if lastInfo then
        updateDash(lastInfo)
    elseif lastAdv then
        updateDashAdv(lastAdv)
    else
        dashClear()
    end
    if ui.sta then
        setSta(lastStaTxt, lastStaColor)
    end
end

-- 网页应用配色: 校验 → 写 /ui_theme.json → 运行时立即生效
function uiThemeApply(t)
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
        log.warn("bydble", "主题保存失败(仅本次运行生效)")
    end
    applyThemeStyles()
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
    if os and os.remove and fileExists(UI_THEME_FILE) then
        pcall(os.remove, UI_THEME_FILE)
    end
    applyThemeStyles()
    return true, "已恢复默认配色"
end

-- 自定义壁纸清单信息(网页显示"当前壁纸"用)
function uiImageInfo()
    local p = manifest.bg
    local sz = 0
    if p then
        local ok, n = pcall(io.fileSize, p)
        sz = (ok and tonumber(n)) or 0
    end
    return {
        bg = {
            custom = p ~= nil,
            path = p or "",
            size = sz,
            ver = (p or "builtin") .. ":" .. tostring(manifest.seq or 0)
        }
    }
end

-- 当前生效的壁纸文件路径(无自定义壁纸则 nil)
function uiImagePath(kind)
    if kind == "bg" then
        return manifest.bg
    end
    return nil
end

-- 把壁纸路径应用到运行中的 LVGL 控件
local function applyImage(kind, path)
    if kind == "bg" then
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

-- 保存上传的壁纸(PNG): 写入根目录新文件名(序号递增, 避开 LVGL 图片缓存) → 更新清单 → 立即生效
function uiImageSave(kind, data)
    if kind ~= "bg" then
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
        log.warn("bydble", "壁纸清单写入失败", UI_IMG_MANIFEST)
    end
    applyImage(kind, newPath)
    -- 旧文件在新图生效后再删; LVGL 缓存按文件名区分, 不会读到旧内容
    if old and old ~= newPath then
        pcall(os.remove, old)
    end
    return true, newPath
end

-- 清除自定义壁纸, 恢复默认(隐藏壁纸, 露出页面底色)
function uiImageReset(kind)
    if kind ~= "bg" then
        return false, "未知图片类型"
    end
    local old = manifest[kind]
    manifest[kind] = nil
    saveManifest()
    applyImage(kind, nil)
    if old then
        pcall(os.remove, old)
    end
    return true, "已移除自定义壁纸"
end

------------------------------------------------------------
-- 创建界面(本文件被 require 时立即执行, ui 表由 main.lua 预先建好)
------------------------------------------------------------
buildUI()
