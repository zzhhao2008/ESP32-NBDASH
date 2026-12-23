------------------------------------------------------------
-- NBDASH 最简 UI 示例 (320x240, LVGL 7.4)
--
-- 目的: 用最小可运行的界面，演示 ui.lua 如何与其他模块配合:
--   main.lua    业务/蓝牙/遥测循环 → 调 setSta / setCfgSta / updateDash /
--               dashClear / dashShow / configShow / uiTick，
--               并读 dashVisible / cfgVisible 决定是否刷新页面
--   wlanfuc.lua AP + HTTP 配置服务 → 提供全局量 AP_SSID / AP_PASS，
--               AP 就绪后调 refreshCfg(); 状态仍由 main 的 setStatus 写入 UI
--   drv.lua     初始化 LCD / LVGL (必须在 require "ui" 之前加载)
--
-- 本文件只做"显示": 不直接访问 nbdash / fskv / wlan。
-- 配色固定写在 C 表里; 主题切换、自定义图片、粒子动效、锁车车模等
-- 完整实现请参考 ../speedui 与 ../uidesign。
--
-- 页面:
--   1) 首次配置引导页(手机连 AP 配置车辆): 两个二维码 + SSID/口令/配置页地址 + 状态行
--   2) 仪表盘: 顶栏连接状态 / 中央速度弧 + 车速 / 左侧电量+电压+电流 /
--              右侧档位徽标+续航+里程+骑行 / 底部功率
--   两页互斥，由 configShow() / dashShow() 切换。
--
-- 对外接口(均为全局函数):
--   setSta(txt[, color])        顶栏连接状态(状态点 + 文字)
--   setCfgSta(txt[, color])     首次配置页状态行
--   refreshCfg()                从 AP_SSID/AP_PASS 刷新配置页文字与二维码
--   configShow(on) / cfgVisible()
--   dashShow(on) / dashVisible()
--   updateDash(info)            写入一份遥测快照(只记目标值与静态读数)
--   dashClear(msg[, color])     断链/超时清空读数并显示提示
--   uiTick(dt)                  每帧调用: 平滑缓动 + 仅重绘变化项
--   uiImageInfo/Path/Save/Reset 占位实现(兼容 wlanfuc 保留的 /upload /img 路由)
------------------------------------------------------------
ui = ui or {}

------------------------------------------------------------
-- 固定配色(需要换色直接改这里)
------------------------------------------------------------
local C = {
    bg = 0x0b1015,
    panel = 0x151e27,
    track = 0x1e2a35,
    text = 0xe8f1f6,
    dim = 0x74848f,
    accent = 0x00c896,
    amber = 0xf5a623,
    green = 0x36c26e,
    orange = 0xff9f43,
    red = 0xe0555a
}

local F = {
    z12 = lvgl.font_get("opposans_m_12"),
    z16 = lvgl.font_get("opposans_m_16"),
    z22 = lvgl.font_get("opposans_m_22")
}
F.spd = lvgl.font_load("/luadb/JBM56.bin") or F.z22

------------------------------------------------------------
-- 布局常量(320x240)
------------------------------------------------------------
-- 中央速度弧: 圆心(160,113), 外半径 91, 环宽 12, 170°→10°(顺时针扫 200°)
local CXC, CYC = 160, 113
local R_OUT, RING_W = 91, 12
local ARC_SZ = R_OUT * 2
local ARC_X, ARC_Y = CXC - R_OUT, CYC - R_OUT
local A0, A_END = 170, 10
local SPD_MAX = 80      -- 弧量程 km/h
local REDLINE = 62      -- 红线 / 红字阈值 km/h
local ALARM_BAT = 20    -- 低电量告警阈值 %
local SPD_DY, UNIT_DY, STATE_DY = -12, 22, 40

-- 顶栏
local STA_X, STA_Y = 21, 2

-- 电量条
local SEG_N, SEG_W, SEG_H, SEG_GAP = 8, 5, 8, 2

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

-- 文本 label(align 为空时只创建不定位, 之后由调用方 obj_align)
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

-- 弧: 背景透明, 用指示弧(0~100)着色, 只保留线宽/线色
local function mkArc(parent, x, y, size, w, bgStart, bgEnd, value, c)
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
    lvgl.obj_set_style_local_line_color(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, lvgl.color_hex(c))
    lvgl.obj_set_style_local_line_rounded(a, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT, true)
    return a
end

local function speedColor(v)
    if v >= REDLINE then
        return C.red
    elseif v >= 45 then
        return C.amber
    end
    return C.accent
end

local function fmtTime(sec)
    sec = math.floor(tonumber(sec) or 0)
    local m = math.floor(sec / 60)
    local h = math.floor(m / 60)
    if h > 0 then
        return string.format("%dh%02dm", h, m % 60)
    end
    return string.format("%dm", m)
end

-- 里程类数值: <100 保留 1 位小数, 否则取整; 上限 999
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

-- 渲染缓存: 只有内容变化时才调 LVGL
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
--   updateDash 只写目标值(spdT/pwT/batT)和静态读数;
--   uiTick 每帧把显示值(spd/pw/bat)向目标缓动并重绘
------------------------------------------------------------
local g = {
    on = false,        -- 仪表盘可见
    cfgOn = false,     -- 配置引导页可见
    stale = true,      -- 无有效遥测(占位/离线)
    staleMsg = "等待数据",
    staleCol = C.amber,
    -- 目标值 / 平滑显示值
    spdT = 0, spd = 0,
    pwT = 0, pw = 0,
    batT = 0, bat = 0, batValid = false,
    locked = false,
    gearTxt = "-",
    -- 顶栏
    staTxt = "", staArg = nil,
    -- 配置页状态
    cfgStaTxt = nil, cfgStaColor = nil,
    -- 动画时钟 / 状态灯缓存
    at = 0, dotOpa = -1
}

------------------------------------------------------------
-- 分项渲染(带缓存, 仅变化时调 LVGL)
------------------------------------------------------------
local function renderSpeed()
    if g.stale then
        if putText(ui.spd, "spd", "--") then
            lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)
        end
        putColor(ui.spd, "spdCol", C.dim)
        if cache.arcHide ~= true then
            lvgl.obj_set_hidden(ui.arc, true)
            cache.arcHide = true
        end
        if cache.arcV ~= 0 then
            lvgl.arc_set_value(ui.arc, 0)
            cache.arcV = 0
        end
        return
    end

    local v = math.floor(g.spd + 0.5)
    if putText(ui.spd, "spd", string.format("%d", v)) then
        lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)
    end
    local sc
    if g.locked then
        sc = C.dim
    elseif v >= REDLINE then
        sc = C.red
    else
        sc = C.text
    end
    putColor(ui.spd, "spdCol", sc)

    local k = clamp(g.spd / SPD_MAX, 0, 1)
    local hide = (k < 0.005)
    if cache.arcHide ~= hide then
        lvgl.obj_set_hidden(ui.arc, hide)
        cache.arcHide = hide
    end
    if not hide then
        local av = math.floor(k * 100 + 0.5)
        if cache.arcV ~= av then
            lvgl.arc_set_value(ui.arc, av)
            cache.arcV = av
        end
        local ac = speedColor(g.spd)
        if cache.arcCol ~= ac then
            lvgl.obj_set_style_local_line_color(ui.arc, lvgl.ARC_PART_INDIC, lvgl.STATE_DEFAULT,
                lvgl.color_hex(ac))
            cache.arcCol = ac
        end
    end
end

local function renderState()
    local s, col
    if g.stale then
        s, col = g.staleMsg or "离线", g.staleCol or C.amber
    elseif g.locked then
        s, col = "已锁车", C.amber
    elseif g.spdT > 1 then
        s, col = "行驶中", C.accent
    else
        s, col = "待机", C.dim
    end
    if putText(ui.state, "state", s) then
        lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)
    end
    putColor(ui.state, "stateCol", col)
end

local function renderBattery()
    local valid = g.batValid and not g.stale
    if valid then
        local bt = math.floor(clamp(g.bat, 0, 100) + 0.5)
        putText(ui.batBig, "bat", string.format("%d%%", bt))
        local col, segCol = C.text, C.accent
        if bt < ALARM_BAT then
            col, segCol = C.red, C.red
        elseif bt < 40 then
            col, segCol = C.amber, C.amber
        end
        putColor(ui.batBig, "batCol", col)
        local n = math.floor(clamp(g.bat, 0, 100) / 100 * SEG_N + 0.5)
        for i = 1, SEG_N do
            local c = (i <= n) and segCol or C.track
            local key = "seg" .. i
            if cache[key] ~= c then
                lvgl.obj_set_style_local_bg_color(ui.segs[i], lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT,
                    lvgl.color_hex(c))
                cache[key] = c
            end
        end
    else
        putText(ui.batBig, "bat", "--")
        putColor(ui.batBig, "batCol", C.dim)
        for i = 1, SEG_N do
            local key = "seg" .. i
            if cache[key] ~= C.track then
                lvgl.obj_set_style_local_bg_color(ui.segs[i], lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT,
                    lvgl.color_hex(C.track))
                cache[key] = C.track
            end
        end
    end
end

local function renderPower()
    local s, col
    if g.stale then
        s, col = "功率 --", C.dim
    else
        local w = math.floor(g.pw + 0.5)
        if w > 5 then
            s, col = string.format("功率 %dW", w), C.orange
        elseif w < -5 then
            s, col = string.format("回收 %dW", -w), C.green
        else
            s, col = "功率 0W", C.dim
        end
    end
    if putText(ui.pwr, "pwr", s) then
        lvgl.obj_align(ui.pwr, ui.dash, lvgl.ALIGN_IN_TOP_MID, 0, 211)
    end
    putColor(ui.pwr, "pwrCol", col)
end

local function renderGear()
    local txt = g.gearTxt or "-"
    local col = g.stale and C.dim or (g.locked and C.amber or C.accent)
    if putText(ui.gear, "gear", txt) then
        lvgl.obj_align(ui.gear, ui.gbEdge, lvgl.ALIGN_CENTER, 0, 0)
    end
    putColor(ui.gear, "gearCol", col)
    putBg(ui.gbEdge, "gbEdge", col)
    putBg(ui.gbFill, "gbFill", C.panel)
end

-- 状态灯: 在线常亮; 非在线且未指定错误色时快闪(2Hz)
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

------------------------------------------------------------
-- 顶栏状态: 文字 + 状态点颜色(由 main.setStatus 驱动)
------------------------------------------------------------
function setSta(txt, color)
    if ui.sta == nil then
        return
    end
    g.staTxt = tostring(txt or "")
    g.staArg = color
    putText(ui.sta, "sta", g.staTxt)
    local tc, dc
    if color ~= nil then
        tc, dc = color, color
    elseif g.staTxt == "在线" then
        tc, dc = C.green, C.green
    else
        tc, dc = C.dim, C.amber
    end
    putColor(ui.sta, "staCol", tc)
    putBg(ui.dot, "dot", dc)
    lvgl.obj_align(ui.sta, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, STA_X, STA_Y)
end

------------------------------------------------------------
-- 首次配置引导页(手机连 AP → 浏览器配置)
------------------------------------------------------------
local function mkQR(parent, x, y, text)
    if not lvgl.qrcode_create then
        return nil
    end
    local ok, q = pcall(lvgl.qrcode_create, parent, 100, C.text, C.bg)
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
    local ssid = rawget(_G, "AP_SSID") or "DASH"
    local pass = rawget(_G, "AP_PASS") or "--------"

    local c = lvgl.cont_create(ui.scr, nil)
    lvgl.obj_set_size(c, 320, 240)
    lvgl.obj_set_pos(c, 0, 0)
    lvgl.obj_set_style_local_pad_all(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(c, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.cfg = c

    mkLabel(c, "首次配置", F.z16, C.text, lvgl.ALIGN_IN_TOP_MID, 0, 3)
    ui.cfgQR1 = mkQR(c, 26, 22, "WIFI:T:WPA;S:" .. ssid .. ";P:" .. pass .. ";;")
    ui.cfgQR2 = mkQR(c, 194, 22, "http://192.168.4.1/")
    mkLabel(c, "① 加入 Wi-Fi", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, -84, 126)
    mkLabel(c, "② 打开配置页", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 84, 126)
    ui.cfgSsid = mkLabel(c, ssid, F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 143)
    ui.cfgPass = mkLabel(c, "密码 " .. pass, F.z12, C.text, lvgl.ALIGN_IN_TOP_MID, 0, 159)
    mkLabel(c, "http://192.168.4.1/", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 175)

    local stTxt = g.cfgStaTxt or "等待手机配置"
    local stCol = g.cfgStaColor or C.accent
    ui.cfgSta = mkLabel(c, stTxt, F.z16, stCol, lvgl.ALIGN_IN_TOP_MID, 0, 192)
    cache.cfgSta, cache.cfgStaCol = stTxt, stCol
    mkLabel(c, "配置完成后自动进入仪表盘", F.z12, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 216)

    lvgl.obj_set_hidden(c, not g.cfgOn)
end

-- 配置页状态行(由 main.setStatus 驱动; 在页面尚未创建时先记下)
function setCfgSta(txt, color)
    g.cfgStaTxt = tostring(txt or "")
    g.cfgStaColor = color
    if ui.cfgSta == nil then
        return
    end
    if putText(ui.cfgSta, "cfgSta", g.cfgStaTxt) then
        lvgl.obj_align(ui.cfgSta, ui.cfg, lvgl.ALIGN_IN_TOP_MID, 0, 192)
    end
    putColor(ui.cfgSta, "cfgStaCol", color or C.accent)
end

-- 读取 wlanfuc 写入的 AP_SSID / AP_PASS, 刷新引导页(AP 就绪后调用)
function refreshCfg()
    if ui.cfg == nil then
        return
    end
    local ssid = rawget(_G, "AP_SSID") or "DASH"
    local pass = rawget(_G, "AP_PASS") or "--------"
    if ui.cfgSsid then
        lvgl.label_set_text(ui.cfgSsid, ssid)
        lvgl.obj_align(ui.cfgSsid, ui.cfg, lvgl.ALIGN_IN_TOP_MID, 0, 143)
    end
    if ui.cfgPass then
        lvgl.label_set_text(ui.cfgPass, "密码 " .. pass)
        lvgl.obj_align(ui.cfgPass, ui.cfg, lvgl.ALIGN_IN_TOP_MID, 0, 159)
    end
    if ui.cfgQR1 and lvgl.qrcode_update then
        pcall(lvgl.qrcode_update, ui.cfgQR1, "WIFI:T:WPA;S:" .. ssid .. ";P:" .. pass .. ";;")
    end
end

-- 显示/隐藏首次配置引导页(与仪表盘互斥)
function configShow(on)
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

function cfgVisible()
    return g.cfgOn and true or false
end

------------------------------------------------------------
-- 仪表盘: 写入目标值与静态读数(真正绘制在 uiTick 中逐帧缓动)
--   info 字段(nil 表示缺失):
--     speed km/h, power W(正=驱动/负=回收), battery %, voltage V,
--     current A(缺省用 P/V 反推), gear(0=A, 缺省=-, 锁车=P), locked,
--     range km, trip km, trip_time s
------------------------------------------------------------
function updateDash(info)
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

    -- 档位: 锁车=P, 0=A, 缺失=-
    local gear
    if g.locked then
        gear = "P"
    elseif info.gear == nil then
        gear = "-"
    elseif tonumber(info.gear) == 0 then
        gear = "A"
    else
        gear = tostring(info.gear):sub(1, 1)
    end
    g.gearTxt = gear
    renderGear()

    -- 电压
    local volt = tonumber(info.voltage)
    putText(ui.volt, "volt", volt and string.format("%.1fV", volt) or "--")
    putColor(ui.volt, "voltCol", volt and C.text or C.dim)

    -- 电流(组件未提供时用 P/V 反推)
    local cur = tonumber(info.current)
    if cur == nil and volt and volt > 1 and info.power ~= nil then
        cur = (tonumber(info.power) or 0) / volt
    end
    local ccol = C.dim
    if cur ~= nil then
        if cur > 0.5 then
            ccol = C.orange
        elseif cur < -0.5 then
            ccol = C.green
        end
    end
    putText(ui.cur, "cur", cur and string.format("%.1fA", cur) or "--")
    putColor(ui.cur, "curCol", ccol)

    -- 续航 / 里程 / 骑行时长
    local range = tonumber(info.range)
    putText(ui.range, "range", range and (fmtDist(range) .. "km") or "--")
    putColor(ui.range, "rangeCol", range and C.text or C.dim)

    local trip = tonumber(info.trip)
    putText(ui.trip, "trip", trip and (fmtDist(trip) .. "km") or "--")
    putColor(ui.trip, "tripCol", trip and C.text or C.dim)

    local ride = tonumber(info.trip_time)
    putText(ui.ride, "ride", ride and fmtTime(ride) or "--")
    putColor(ui.ride, "rideCol", ride and C.text or C.dim)
end

------------------------------------------------------------
-- 断链/超时: 清空读数并显示提示(保留界面骨架)
------------------------------------------------------------
function dashClear(msg, color)
    if ui.dash == nil then
        return
    end
    g.stale = true
    g.staleMsg = msg or "离线"
    g.staleCol = color or C.amber
    g.spdT, g.spd = 0, 0
    g.pwT, g.pw = 0, 0
    g.batT, g.bat, g.batValid = 0, 0, false
    g.locked = false
    g.gearTxt = "-"

    putText(ui.volt, "volt", "--")
    putColor(ui.volt, "voltCol", C.dim)
    putText(ui.cur, "cur", "--")
    putColor(ui.cur, "curCol", C.dim)
    putText(ui.range, "range", "--")
    putColor(ui.range, "rangeCol", C.dim)
    putText(ui.trip, "trip", "--")
    putColor(ui.trip, "tripCol", C.dim)
    putText(ui.ride, "ride", "--")
    putColor(ui.ride, "rideCol", C.dim)

    renderSpeed()
    renderState()
    renderBattery()
    renderPower()
    renderGear()
end

------------------------------------------------------------
-- 每帧: 数值缓动 + 重绘变化项 + 状态灯闪烁
------------------------------------------------------------
function uiTick(dt)
    if ui.dash == nil or not g.on then
        return
    end
    dt = tonumber(dt) or 0
    if dt < 0 then
        dt = 0
    end
    g.at = g.at + dt
    tickDot()
    if g.stale then
        return
    end

    -- 指数缓动(帧率无关): 车速快 / 功率中 / 电量慢
    g.spd = g.spd + (g.spdT - g.spd) * (1 - math.exp(-dt * 11))
    g.pw = g.pw + (g.pwT - g.pw) * (1 - math.exp(-dt * 7))
    if g.batValid then
        g.bat = g.bat + (g.batT - g.bat) * (1 - math.exp(-dt * 3))
    end

    renderSpeed()
    renderState()
    renderBattery()
    renderPower()
end

------------------------------------------------------------
-- 仪表盘显隐
------------------------------------------------------------
function dashShow(on)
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

function dashVisible()
    return g.on and true or false
end

------------------------------------------------------------
-- 创建界面(require "ui" 时执行; 依赖 drv.lua 已完成 lvgl 初始化)
------------------------------------------------------------
function buildUI()
    ui.scr = lvgl.scr_act()
    lvgl.obj_set_style_local_bg_color(ui.scr, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    -- 仪表盘容器(默认隐藏, 由 dashShow 显示)
    local dash = lvgl.cont_create(ui.scr, nil)
    lvgl.obj_set_size(dash, 320, 240)
    lvgl.obj_set_pos(dash, 0, 0)
    lvgl.obj_set_style_local_pad_all(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_opa(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(dash, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    ui.dash = dash
    lvgl.obj_set_hidden(dash, true)

    -- 顶栏: 饰线 + 状态点 + 状态文字
    mkBox(dash, 0, 20, 320, 2, 0, C.track)
    mkBox(dash, 0, 20, 46, 2, 0, C.accent)
    ui.dot = mkBox(dash, 8, 6, 8, 8, 4, C.green)
    ui.sta = mkLabel(dash, "", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, STA_X, STA_Y)

    -- 速度主弧: 底槽 + 指示弧; 环内 车速 / km/h / 状态
    mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, 100, C.track)
    ui.arc = mkArc(dash, ARC_X, ARC_Y, ARC_SZ, RING_W, A0, A_END, 0, C.accent)
    lvgl.obj_set_hidden(ui.arc, true)

    ui.spd = mkLabel(dash, "--", F.spd, C.dim, nil)
    lvgl.obj_align(ui.spd, ui.arc, lvgl.ALIGN_CENTER, 0, SPD_DY)
    local unit = mkLabel(dash, "km/h", F.z12, C.dim, nil)
    lvgl.obj_align(unit, ui.arc, lvgl.ALIGN_CENTER, 0, UNIT_DY)
    ui.state = mkLabel(dash, "", F.z16, C.dim, nil)
    lvgl.obj_align(ui.state, ui.arc, lvgl.ALIGN_CENTER, 0, STATE_DY)

    -- 左列: 电量(大数字 + 8 段电量条) / 电压 / 电流
    mkLabel(dash, "电量", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, 28)
    ui.batBig = mkLabel(dash, "--", F.z22, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, 42)
    ui.segs = {}
    for i = 1, SEG_N do
        ui.segs[i] = mkBox(dash, 10 + (i - 1) * (SEG_W + SEG_GAP), 76, SEG_W, SEG_H, 2, C.track)
    end
    mkLabel(dash, "电压", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, 117)
    ui.volt = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, 131)
    mkLabel(dash, "电流", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, 156)
    ui.cur = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 10, 170)

    -- 右列: 档位徽标(外圈色块 + 内底 + 字符) / 续航 / 里程 / 骑行
    ui.gbEdge = mkBox(dash, 266, 24, 46, 46, 11, C.accent)
    ui.gbFill = mkBox(ui.gbEdge, 2, 2, 42, 42, 9, C.panel)
    ui.gear = lvgl.label_create(ui.gbEdge, nil)
    lvgl.label_set_text(ui.gear, "")
    setFont(ui.gear, F.spd)
    setLabelColor(ui.gear, C.accent)
    lvgl.obj_align(ui.gear, ui.gbEdge, lvgl.ALIGN_CENTER, 0, 0)
    local capGear = mkLabel(dash, "档位", F.z12, C.dim, nil)
    lvgl.obj_align(capGear, ui.gbEdge, lvgl.ALIGN_OUT_BOTTOM_MID, 0, 4)

    mkLabel(dash, "续航", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 264, 96)
    ui.range = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 260, 112)
    mkLabel(dash, "里程", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 264, 144)
    ui.trip = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 260, 160)
    mkLabel(dash, "骑行", F.z12, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 264, 192)
    ui.ride = mkLabel(dash, "--", F.z16, C.dim, lvgl.ALIGN_IN_TOP_LEFT, 260, 206)

    -- 底栏: 功率文字(驱动=橙, 回收=绿)
    ui.pwr = mkLabel(dash, "功率 0W", F.z16, C.dim, lvgl.ALIGN_IN_TOP_MID, 0, 211)

    -- 初始占位(--/等待数据), 等 main 喂第一份遥测或调用 dashClear
    dashClear("等待数据", C.amber)
    return ui
end

------------------------------------------------------------
-- 自定义图片占位接口
--   最简模板不包含图片裁剪/上传/清单持久化; 这里仅提供只读占位,
--   使 wlanfuc.lua 保留的 /upload 与 /img 路由不会因函数缺失而报错。
------------------------------------------------------------
function uiImageInfo()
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

function uiImagePath(kind)
    if kind == "car" then
        return "/luadb/car.png"
    end
    return nil
end

function uiImageSave()
    return false, "最简模板未启用自定义图片"
end

function uiImageReset()
    return false, "最简模板未启用自定义图片"
end

------------------------------------------------------------
-- require "ui" 时立即创建界面
------------------------------------------------------------
buildUI()
