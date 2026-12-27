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
--   开机动画播放期间先挂起(pendingCfg), 动画结束自动补显
------------------------------------------------------------
local boot = { active = false, pendingCfg = false } -- 开机动画运行态(见文末「开机动画」段)

local function renderConfigScr()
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

function startConfigScr()
    if boot.active then
        boot.pendingCfg = true
        return
    end
    renderConfigScr()
end

------------------------------------------------------------
-- 开机动画: 车模右侧驶入 → 同速巡航(镜头跟车) → 左侧驶出 + 气流粒子 (5s)
--   画面全部画在一块 320x240 canvas 上(LVGL 逐行画线, 无外部依赖):
--     纯黑底 + 暖金渐变气流线·流带·火花(随风强起落) / 微风带(常驻低速) / 浮尘
--     粒子数量刻意克制(各阶段每帧画线预算接近), 保证车模 25fps 匀速推进不卡顿
--   车模图(/luadb/car.png)压在 canvas 之上(lvgl img), 结束后整层移除并释放 canvas 缓冲。
--   中段不是停车: 镜头与车同速跟拍, 屏幕内车位固定, 但车对地仍以 BA_CRUISE_V 行驶,
--   气流粒子按该速度全程持续吹过; 尾流段对地速度归零, 粒子不新增并淡出。
------------------------------------------------------------
local BA_ENABLED = true                                -- 开机动画总开关
local BA_W, BA_H = 320, 240
local BA_CAR_SRC = "/luadb/car.png"                    -- 车模(240x200 RGBA, 车头朝左, 可见区 y=20..180)
local BA_CAR_W, BA_CAR_Y = 240, 20
local BA_CAR_X_IN, BA_CAR_X_MID, BA_CAR_X_OUT = 324, 40, -248 -- 画外右侧 / 居中 / 画外左侧
local BA_T_ENTER, BA_T_HOLD, BA_T_EXIT, BA_T_TOTAL = 1500, 3300, 4700, 5000 -- ms
local BA_TICK_MS = 40                                  -- 25fps: 整屏 canvas 重绘+SPI 刷屏约 30ms, 留出余量不压满总线
local BA_CF = 4                                        -- LV_IMG_CF_TRUE_COLOR
local BA_FILL_ROWS = 16                                -- 240 / 16 = 15 次写满画布
local BA_BG = 0x000000                                -- 纯黑底
-- 高级暖黄(统一暖金家族, 近亮芯/中暖金/远琥珀的层次):
local BA_C_GLOW = 0xffe08a                             -- 亮金芯 (火花 / 近层头部)
local BA_C_GOLD = 0xffc857                             -- 主暖黄 (#ffc857)
local BA_C_AMBER = 0xf2a93c                            -- 深琥珀 (尾段 / 流带)
local BA_C_SMOKE = 0xcf9a4a                            -- 远景古金 (远层 / 微风带 / 浮尘)
local BA_MAX_STREAK = 20                               -- 上限压低: 进入段也不堆粒子, 防主线程超时掉帧
local BA_SPAWN_RATE = 42                               -- 满风每秒新生粒子数
local BA_RIBBON_SEG = 4                                -- 弯曲流带折线段数(原 6 段, 减调用)
local BA_CRUISE_V = 250                                -- 中段巡航对地速度 px/s (镜头跟车, 车在画内静止但空气照常流过)
local BA_WIND_V = 520                                  -- 风强归一化车速: 对地速度/520 的 0.8 次幂
local BA_TAU = math.pi * 2

local baPts, baDsc                                     -- 画线点集 / draw_line_dsc_t
local baNoop = function() end

-- 0xRRGGBB → RGB565 小端两字节(画布底色取样失败时的兜底)
local function baRgb565Bytes(c)
    local r = math.floor(c / 65536) % 256
    local g = math.floor(c / 256) % 256
    local b = c % 256
    local v = math.floor(r / 8) * 2048 + math.floor(g / 4) * 32 + math.floor(b / 8)
    return string.char(v % 256, math.floor(v / 256) % 256)
end

-- 车辆运动: 返回 x, dy(悬挂回弹), speed(屏幕内相对镜头的速度 px/s), phase(0驶入 1同速巡航 2驶出 3尾流)
local function baCarAt(t)
    if t < BA_T_ENTER then
        -- 驶入: ease-out-quad, 轻快入场 → 平滑减速到位 (初速比 cubic 低 ~33%, 25fps 下步进更细, 同时压低风速/粒子负载)
        local u = t / BA_T_ENTER
        local m = 1 - u
        return BA_CAR_X_IN + (BA_CAR_X_MID - BA_CAR_X_IN) * (1 - m * m), 0,
            (BA_CAR_X_IN - BA_CAR_X_MID) * 2 * m / (BA_T_ENTER / 1000), 0
    elseif t < BA_T_HOLD then
        -- 同速巡航: 镜头与车同速, 屏幕内车位固定(相对速度 0); 对地速度仍是 BA_CRUISE_V,
        -- 所以气流不停。到位瞬间悬挂下沉回弹(衰减正弦, 幅度 3.4px)。
        local tau = (t - BA_T_ENTER) / 1000
        return BA_CAR_X_MID, 3.4 * math.exp(-9 * tau) * math.sin(24 * tau), 0, 1
    elseif t < BA_T_EXIT then
        -- 驶出: ease-in-cubic, 缓起步 → 加速冲向左画外
        local u = (t - BA_T_HOLD) / (BA_T_EXIT - BA_T_HOLD)
        return BA_CAR_X_MID + (BA_CAR_X_OUT - BA_CAR_X_MID) * u * u * u, 0,
            (BA_CAR_X_MID - BA_CAR_X_OUT) * 3 * u * u / ((BA_T_EXIT - BA_T_HOLD) / 1000), 2
    end
    return BA_CAR_X_OUT, 0, 0, 3
end

-- 气流线纵向分布: 64% 落在车顶上方/车底下方两条气流带, 其余全屏
local function baBandY()
    if math.random() < 0.64 then
        if math.random() < 0.5 then
            return 3 + math.random() * 42
        end
        return 195 + math.random() * 42
    end
    return 2 + math.random() * 236
end

-- 新生一条风驱动粒子: kind 1 气流线 / 2 流带(弯曲) / 3 火花(短亮划)
--   w0: 生成时刻的风强, 决定初速与长度(风大则更快更长)
local function baNewStreak(x0, w0)
    local r = math.random()
    local spdK = 0.8 + 0.4 * w0
    if r < 0.11 then
        -- 流带: 正弦弯曲的长气流, 贴着车顶/车底掠过
        local y0
        if math.random() < 0.5 then
            y0 = 8 + math.random() * 42
        else
            y0 = 186 + math.random() * 40
        end
        local bend = 5 + math.random() * 9
        if math.random() < 0.5 then
            bend = -bend
        end
        return { kind = 2, x = x0, y0 = y0, len = 100 + math.random() * 70,
            vx = (360 + math.random() * 300) * spdK, alpha = 0.26 + math.random() * 0.18,
            amp = bend, freq = 0, ph = 0, age = 0, th = 1 }
    elseif r < 0.31 then
        -- 火花: 被风卷起的短亮划
        local layer = (math.random() < 0.5) and 0 or 1
        local th = (math.random() < 0.35) and 3 or 2
        return { kind = 3, layer = layer, x = x0, y0 = 4 + math.random() * 232,
            len = 4 + math.random() * 9, th = th,
            vx = (((layer == 0) and 600 or 440) + math.random() * 180) * spdK,
            alpha = 0.6 + math.random() * 0.4, amp = 1 + math.random() * 2.5,
            freq = 2 + math.random() * 3, ph = math.random() * BA_TAU, age = 0 }
    end
    -- 气流线: 近/中/远三层, 速度、线宽、亮度依次递减
    local lr = math.random()
    local layer = (lr < 0.32) and 0 or ((lr < 0.72) and 1 or 2)
    local speedBase, lenBase, th, alpha
    if layer == 0 then
        speedBase = 480 + math.random() * 320
        lenBase = 64 + math.random() * 78
        th = (math.random() < 0.28) and 3 or 2
        alpha = 0.62 + math.random() * 0.36
    elseif layer == 1 then
        speedBase = 340 + math.random() * 200
        lenBase = 40 + math.random() * 44
        th = (math.random() < 0.45) and 2 or 1
        alpha = 0.44 + math.random() * 0.32
    else
        speedBase = 230 + math.random() * 130
        lenBase = 24 + math.random() * 26
        th = 1
        alpha = 0.24 + math.random() * 0.22
    end
    return { kind = 1, layer = layer, x = x0, y0 = baBandY(),
        len = lenBase * (0.6 + 0.4 * w0), th = th,
        vx = speedBase * spdK, alpha = alpha,
        amp = 0.5 + math.random() * 1.6, freq = 2.2 + math.random() * 3.2,
        ph = math.random() * BA_TAU, age = 0 }
end

-- 常驻微风流带: 低速缓缓飘过, 在粒子密度之上再垫一层「空气在流动」的底噪
local function baNewWisp(first)
    local y0
    if math.random() < 0.5 then
        y0 = 16 + math.random() * 44
    else
        y0 = 180 + math.random() * 44
    end
    local bend = 6 + math.random() * 9
    if math.random() < 0.5 then
        bend = -bend
    end
    local x = -(70 + math.random() * 120)
    if first then
        x = -(30 + math.random() * 120)
    end
    return { x = x, y0 = y0, len = 96 + math.random() * 70, bend = bend,
        vx = 40 + math.random() * 36, alpha = 0.14 + math.random() * 0.1,
        phase = math.random() * BA_TAU, age = 0, wob = 2.4 + math.random() * 3 }
end

-- 常驻浮尘: 极慢速漂移的细小光点
local function baNewMotes()
    local list = {}
    for i = 1, 11 do
        list[i] = { x = math.random() * BA_W, y = 8 + math.random() * (BA_H - 16),
            vx = 12 + math.random() * 22, len = 2.5 + math.random() * 3.5,
            th = (math.random() < 0.3) and 2 or 1,
            amp = 1.5 + math.random() * 4, ph = math.random() * BA_TAU,
            alpha = 0.15 + math.random() * 0.22 }
    end
    return list
end

-- 重置粒子 + 预热(开局首帧就有气流线, 不空场)
local function baResetParticles()
    local s = {}
    for i = 1, 20 do
        local p = baNewStreak(-30 + math.random() * 300, 1)
        p.age = 0.12 + math.random() * 0.25
        s[i] = p
    end
    local w = {}
    for i = 1, 3 do
        local wp = baNewWisp(true)
        wp.x = -wp.len * 0.3 + math.random() * 240
        w[i] = wp
    end
    boot.streaks = s
    boot.wisps = w
    boot.motes = baNewMotes()
    boot.spawnAcc = 0
    boot.wind = 0
end

------------------------------------------------------------
-- 画布绘制 (画布 = 车身后的全部背景层)
------------------------------------------------------------
-- 取画布底色图案: 让 LVGL 自己把页面底色画进画布, 再读回 2 字节
-- (不猜 RGB565 字节序, 也不受 LV_IMG_CF 影响)
local function baProbePattern(buf, cv)
    local ok, s = pcall(function()
        buf:clear(0)
        baDsc.color = lvgl.color_hex(BA_BG)
        baDsc.width = 1
        baDsc.opa = 255
        baPts[1][1], baPts[1][2] = 0, 0
        baPts[2][1], baPts[2][2] = 3, 0
        lvgl.canvas_draw_line(cv, baPts, 2, baDsc)
        return buf:toStr(0, 2)
    end)
    if ok and type(s) == "string" and #s == 2 then
        return s
    end
    log.warn("bydble", "开机动画底色取样失败, 按 RGB565 拼底色")
    return baRgb565Bytes(BA_BG)
end

local function baClearCanvas()
    local buf = boot.buf
    buf:seek(0)
    for _ = 1, BA_H / BA_FILL_ROWS do
        buf:write(boot.fillPat)
    end
end

-- 画一条带透明度的线 (a: 0..1, col: 0xRRGGBB)
local function baLine(x1, y1, x2, y2, w, a, col)
    if a <= 0.008 then
        return
    end
    if a > 1 then
        a = 1
    end
    local wi = math.floor(w + 0.5)
    if wi < 1 then
        wi = 1
    end
    local op = math.floor(a * 255 + 0.5)
    if op < 3 then
        return
    end
    local pts = baPts
    pts[1][1], pts[1][2] = math.floor(x1 + 0.5), math.floor(y1 + 0.5)
    pts[2][1], pts[2][2] = math.floor(x2 + 0.5), math.floor(y2 + 0.5)
    baDsc.color = col
    baDsc.width = wi
    baDsc.opa = op
    lvgl.canvas_draw_line(boot.cv, pts, 2, baDsc)
end

-- 正弦弯曲流带(BA_RIBBON_SEG 段折线逼近, 折点按 sin 曲线偏移)
local function baDrawRibbon(x, y0, len, bend, wob, a, col)
    local x0 = x - len
    local px, py = x0, y0
    for s = 1, BA_RIBBON_SEG do
        local u = s / BA_RIBBON_SEG
        local nx = x0 + len * u
        local ny = y0 + bend * math.sin(u * math.pi) + wob * math.sin(u * 5)
        baLine(px, py, nx, ny, 1, a, col)
        px, py = nx, ny
    end
end

local function baDrawWisps(introK, tailK)
    local ws = boot.wisps
    for i = 1, #ws do
        local wp = ws[i]
        local wob = wp.wob * math.sin(wp.age * 1.3 + wp.phase)
        local a = wp.alpha * (0.78 + 0.22 * math.sin(wp.age * 1.7 + wp.phase)) * introK * tailK
        if a > 0.008 then
            baDrawRibbon(wp.x, wp.y0, wp.len, wp.bend, wob, a, BA_C_AMBER)
        end
    end
end

local function baDrawStreaks(introK, tailK)
    local list = boot.streaks
    local wind = boot.wind
    for i = 1, #list do
        local p = list[i]
        local rem = clamp((BA_W + 14 - (p.x - p.len)) / (p.len * 0.9 + 30), 0, 1)
        local a = p.alpha * rem * rem * introK * tailK
        if a > 0.012 then
            if p.kind == 2 then
                -- 弯曲暖金流带
                baDrawRibbon(p.x, p.y0, p.len, p.amp, 1.2 * math.sin(p.age * 3 + p.ph), a * 0.92, BA_C_AMBER)
            elseif p.kind == 3 then
                -- 亮芯火花
                local y = p.y0 + p.amp * math.sin(p.age * p.freq + p.ph)
                local L = p.len * (0.65 + 0.7 * wind)
                baLine(p.x - L, y, p.x, y, p.th, a, BA_C_GLOW)
            else
                local y = p.y0 + p.amp * math.sin(p.age * p.freq + p.ph)
                local L = p.len * (0.72 + 0.28 * wind)
                local xh = p.x
                local xa = p.x - L
                local xb = p.x - L * 0.52
                local xc = p.x - L * 0.24
                if p.layer == 2 then
                    -- 远景: 古金尾 → 琥珀头 (弱)
                    baLine(xa, y, xb, y, 1, a * 0.42, BA_C_SMOKE)
                    baLine(xb, y, xh, y, 1, a, BA_C_AMBER)
                elseif p.th == 1 then
                    baLine(xa, y, xb, y, 1, a * 0.42, BA_C_AMBER)
                    baLine(xb, y, xh, y, 1, a, BA_C_GOLD)
                else
                    -- 彗尾三段暖金渐变: 琥珀尾 → 主暖金中段 → 香槟亮芯头
                    baLine(xa, y, xc, y, p.th - 1, a * 0.22, BA_C_AMBER)
                    baLine(xc, y, xb, y, p.th - 1, a * 0.55, BA_C_GOLD)
                    baLine(xb, y, xh, y, p.th, a, BA_C_GLOW)
                end
            end
        end
    end
end

local function baDrawMotes(introK, tailK)
    local list = boot.motes
    for i = 1, #list do
        local m = list[i]
        local a = m.alpha * (0.62 + 0.38 * math.sin(m.ph * 11 + m.x * 0.05)) * introK * tailK
        local y = m.y + m.amp * math.sin(m.x * 0.045 + m.ph)
        local col = BA_C_AMBER
        if i % 3 == 0 then
            col = BA_C_GLOW
        elseif i % 3 == 1 then
            col = BA_C_GOLD
        end
        baLine(m.x - m.len, y, m.x, y, m.th, a, col)
    end
end

-- 粒子推进(风速来自 boot.wind)
local function baStepParticles(dt)
    local wind = boot.wind
    boot.spawnAcc = boot.spawnAcc + BA_SPAWN_RATE * wind * dt
    while boot.spawnAcc >= 1 do
        boot.spawnAcc = boot.spawnAcc - 1
        local s = boot.streaks
        if #s < BA_MAX_STREAK then
            s[#s + 1] = baNewStreak(-(24 + math.random() * 86), wind)
        end
    end
    -- 气流粒子: 越过右缘后回收(倒序 + 表尾置换, 避免 table.remove 搬移)
    local s = boot.streaks
    local i = #s
    while i >= 1 do
        local p = s[i]
        p.age = p.age + dt
        p.x = p.x + p.vx * dt
        if p.x - p.len > BA_W + 20 then
            s[i] = s[#s]
            s[#s] = nil
        end
        i = i - 1
    end
    -- 微风流带: 缓慢右移, 出画后从左侧重新飘入
    local ws = boot.wisps
    for k = 1, #ws do
        local wp = ws[k]
        wp.age = wp.age + dt
        wp.x = wp.x + wp.vx * dt
        if wp.x - wp.len > BA_W + 24 then
            local nw = baNewWisp(false)
            for key, v in pairs(nw) do
                wp[key] = v
            end
        end
    end
    -- 浮尘: 越过右缘回卷到左侧, 纵向重新随机
    local ms = boot.motes
    for j = 1, #ms do
        local m = ms[j]
        m.x = m.x + m.vx * dt
        if m.x > BA_W + 8 then
            m.x = -8
            m.y = 8 + math.random() * (BA_H - 16)
        end
    end
end

-- 创建动画层: 不透明根容器(盖住仪表) + canvas(320x240) + 车模 img
local function baBuild()
    local root = lvgl.obj_create(parentNode, nil)
    lvgl.obj_set_size(root, BA_W, BA_H)
    lvgl.obj_set_pos(root, 0, 0)
    lvgl.obj_set_style_local_radius(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_border_width(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_all(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_color(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(BA_BG))
    lvgl.obj_set_style_local_bg_opa(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)
    boot.root = root

    local buf = zbuff.create({ BA_W, BA_H, 16 }, 0, zbuff.HEAP_AUTO)
    if not buf then
        error("canvas 缓冲申请失败")
    end
    boot.buf = buf
    local cv = lvgl.canvas_create(root, nil)
    boot.cv = cv -- 先登记再绑缓冲: 若绑缓冲出错, baFinish 也会先摘 canvas 信号回调再删对象
    lvgl.canvas_set_buffer(cv, buf, BA_W, BA_H, BA_CF)
    lvgl.obj_set_pos(cv, 0, 0)

    -- draw_line_dsc_t 内存未清零, 所有字段必须显式赋值
    baPts = { { 0, 0 }, { 0, 0 } }
    baDsc = lvgl.draw_line_dsc_t()
    baDsc.dash_width = 0
    baDsc.dash_gap = 0
    baDsc.blend_mode = 0
    baDsc.round_start = 0
    baDsc.round_end = 0
    baDsc.raw_end = 0
    baDsc.width = 1
    baDsc.opa = 255
    baDsc.color = BA_C_GOLD

    boot.fillPat = string.rep(baProbePattern(buf, cv), BA_W * BA_FILL_ROWS)

    local car = lvgl.img_create(root, nil)
    lvgl.img_set_src(car, BA_CAR_SRC)
    lvgl.obj_set_pos(car, BA_CAR_X_IN, BA_CAR_Y)
    boot.car = car
    boot.carX, boot.carY = BA_CAR_X_IN, BA_CAR_Y
end

-- 结束: 停表 → 卸掉 canvas 的缓冲释放回调 → 删整层 → 释放引用 → 补显挂起的首次配置页
local function baFinish()
    if not boot.active then
        return
    end
    boot.active = false
    if boot.timer then
        pcall(sys.timerStop, boot.timer)
        boot.timer = nil
    end
    -- 关键: LuatOS 的 canvas_set_buffer 会给 canvas 装上 _canvas_gc, 删对象时会 free 掉
    -- zbuff 自己的缓冲; 之后 Lua GC 回收 zbuff 会二次 free → 堆损坏/崩溃。
    -- 删对象前把 canvas 信号回调换成空函数, 让缓冲只由 zbuff 的 GC 释放。
    if boot.cv and lvgl.obj_set_signal_cb then
        pcall(lvgl.obj_set_signal_cb, boot.cv, baNoop)
    end
    if boot.root and lvgl.obj_del then
        pcall(lvgl.obj_del, boot.root)
    end
    boot.root, boot.cv, boot.buf, boot.car = nil, nil, nil, nil
    boot.streaks, boot.wisps, boot.motes = nil, nil, nil
    boot.fillPat = nil
    baPts, baDsc = nil, nil
    if boot.pendingCfg then
        boot.pendingCfg = false
        startConfigScr()
    end
end

-- 单帧: 求车辆位置/风强 → 推进粒子 → 重绘画布 → 移动车模
local function baFrame()
    local now = mcu.ticks()
    local t = now - boot.t0
    if t < 0 then
        t = 0
    end
    if t >= BA_T_TOTAL then
        baFinish()
        return
    end
    local dt = (now - boot.last) / 1000
    boot.last = now
    if dt < 0 then
        dt = 0
    elseif dt > 0.06 then
        dt = 0.06
    end

    local carX, carDy, speed, phase = baCarAt(t)
    -- 风强 = 对地车速归一(低速段略抬) → 10/s 一阶平滑, 起风/收风有惯性。
    -- 对地速度 = 屏幕相对速度 + 镜头速度:
    --   驶入: 镜头从静止平滑加速追上车 (smoothstep 0→BA_CRUISE_V), 到位时与车同速;
    --   中段: 镜头与车同速, 屏幕相对速度 0, 对地 = BA_CRUISE_V → 风强恒在巡航档, 气流不停;
    --   驶出: 镜头保持巡航, 车加速逃离 → 对地速度一路增强; 尾流段归零淡出。
    local groundV = speed
    if phase == 0 then
        local u = t / BA_T_ENTER
        local camK = u * u * (3 - 2 * u)
        groundV = speed + BA_CRUISE_V * camK
    elseif phase == 1 or phase == 2 then
        groundV = speed + BA_CRUISE_V
    else
        groundV = 0
    end
    local target = clamp(groundV / BA_WIND_V, 0, 1) ^ 0.8
    boot.wind = boot.wind + (target - boot.wind) * (1 - math.exp(-dt * 10))

    baStepParticles(dt)

    -- 车模: 取整到像素, 到位时带悬挂回弹 dy
    if boot.car then
        local cx = math.floor(carX + 0.5)
        local cy = math.floor(BA_CAR_Y + carDy + 0.5)
        if cx ~= boot.carX or cy ~= boot.carY then
            lvgl.obj_set_pos(boot.car, cx, cy)
            boot.carX, boot.carY = cx, cy
        end
    end

    local introK = clamp(t / 150, 0, 1) -- 前 150ms 渐显
    local tk = clamp((BA_T_TOTAL - t) / (BA_T_TOTAL - BA_T_EXIT), 0, 1)
    local tailK = tk * tk * (3 - 2 * tk) -- 末 200ms smoothstep 淡出

    -- 每帧整屏重绘(中段气流持续流动, 不能隔帧)
    baClearCanvas()
    baDrawWisps(introK, tailK)
    baDrawStreaks(introK, tailK)
    baDrawMotes(introK, tailK)
end

local function baTick()
    if not boot.active then
        return
    end
    local ok, err = pcall(baFrame)
    if not ok then
        log.warn("bydble", "开机动画异常, 提前结束: " .. tostring(err))
        baFinish()
    end
end

local function baStart()
    if boot.active or not BA_ENABLED then
        return
    end
    local can = lvgl and lvgl.canvas_create and lvgl.canvas_set_buffer and lvgl.canvas_draw_line
        and lvgl.draw_line_dsc_t and lvgl.obj_set_signal_cb and zbuff and zbuff.create
    if not can then
        log.warn("bydble", "固件缺 canvas/zbuff, 跳过开机动画")
        if boot.pendingCfg then
            boot.pendingCfg = false
            startConfigScr()
        end
        return
    end
    boot.active = true
    pcall(math.randomseed, (mcu.ticks() or 0) % 2147483647)
    local ok, err = pcall(baBuild)
    if not ok or boot.root == nil or boot.cv == nil or boot.car == nil then
        log.warn("bydble", "开机动画初始化失败, 跳过: " .. tostring(err))
        baFinish()
        return
    end
    baResetParticles()
    boot.t0 = mcu.ticks()
    boot.last = boot.t0
    local okT, tid = pcall(sys.timerLoopStart, baTick, BA_TICK_MS)
    if not okT then
        log.warn("bydble", "开机动画定时器启动失败: " .. tostring(tid))
        baFinish()
        return
    end
    boot.timer = tid
    local ok2, err2 = pcall(baFrame) -- 立即出首帧, 不等第一个定时周期
    if not ok2 then
        log.warn("bydble", "开机动画首帧异常: " .. tostring(err2))
        baFinish()
    end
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
--   随后播 5s 开机动画(自右驶入 → 镜头同速巡航 → 向左驶出 + 暖黄气流粒子), 播完自动移除动画层
------------------------------------------------------------
buildUI()
if BA_ENABLED then
    baStart()
end
