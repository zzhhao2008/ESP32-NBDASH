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

-- 注意: fskv.clear() 必须放在 fskv.init() 之后调用。
-- 放在文件顶层(init 之前)时 fskv 会直接拒绝(只打印 "call fskv.init() first!!!"),
-- 静默失败, 凭证不会被清掉。调试重置见 sys.taskInit 内那行注释。

------------------------------------------------------------
-- nbdash 凭证 key
------------------------------------------------------------
local NB_NAME_KEY = "nb_name"  -- 车机广播名(0x5B 密钥派生材料, 配对后不可改)
local NB_KEY_KEY  = "nb_key"   -- 32 字节配对密钥(原始字节串)
local NB_MAC_KEY  = "nb_mac"   -- 车机 BLE MAC(可选, 免扫描直连)

------------------------------------------------------------
-- 四按键: GPIO11/12/38/47, 低电平有效
--   A(11)=上移    B(12)=下移
--   X(38)=重扫/返回    O(47)=确认/关闭
------------------------------------------------------------
local KEY_A, KEY_B, KEY_X, KEY_O = 11, 12, 38, 47

------------------------------------------------------------
-- LVGL 320x240, LVGL 7.4
-- 字体仅用当前固件已启用的: opposans_m_12/16/22(含中文) + montserrat_14
------------------------------------------------------------
local C = {
    bg     = 0x10141a,
    track  = 0x1c242c,
    text   = 0xe9eef3,
    dim    = 0x76828f,
    accent = 0x00c896,
    orange = 0xff9f43,
    green  = 0x36c26e,
    amber  = 0xf5a623,
    red    = 0xe0555a,
}

local F = {
    z12  = lvgl.font_get("opposans_m_12"),
    z16  = lvgl.font_get("opposans_m_16"),
    z22  = lvgl.font_get("opposans_m_22"),
    e14  = lvgl.font_get("montserrat_14"),
}

local ui = nil       -- 仪表盘元素
local scanUI = nil   -- 扫描界面元素
local errUI = nil    -- 错误详情页元素
local scanSetSta     -- 扫描状态行文本(在 buildScanScreen 内赋值)

local screen = "scan"        -- "scan" | "dash" | "error"
local prevScreen = "scan"    -- 错误页关闭后回到的界面
local scanResults = {}       -- { {name=, mac=, rssi=}, ... }
local scanCursor = 0         -- 选中的行号(1起)
local SCAN_ROWS = 5          -- 一屏最多显示的行数

-- 事件历史环(离线调试): { {t=, txt=}, ... } 最新在前
local hist = {}
local HIST_MAX = 8

------------------------------------------------------------
-- 通用辅助
------------------------------------------------------------
local function mkLabel(txt, font, color)
    local o = lvgl.label_create(lvgl.scr_act(), nil)
    lvgl.label_set_text(o, txt)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, font)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(color))
    return o
end

local function clamp(v, lo, hi)
    if v < lo then return lo elseif v > hi then return hi else return v end
end

local function setVisible(t, visible)
    for _, o in pairs(t) do
        lvgl.obj_set_hidden(o, not visible)
    end
end

local function setSta(txt)
    if ui then lvgl.label_set_text(ui.sta, txt) end
end

-- 凭证 key 必须是 32 字节原始串; 空串/残缺值一律视为无效
local function keyValid(k)
    return type(k) == "string" and #k == 32
end

-- 错误页里展示 key 的实际长度与前 2 字节, 便于区分"没存上"和"内容不对"
local function keyDesc(k)
    if type(k) ~= "string" then return "无" end
    local s = string.format("%dB", #k)
    if #k >= 2 then s = s .. " " .. k:sub(1, 2):toHex() end
    return s
end

local function bootSec()
    return string.format("%.1f", mcu.ticks() / 1000)
end

-- 记录事件历史(错误页可见)
local function record(txt)
    table.insert(hist, 1, string.format("T+%s  %s", bootSec(), txt))
    if #hist > HIST_MAX then table.remove(hist) end
end

local STATE_NAMES = {
    [0] = "IDLE", [1] = "0x5B预通信", [2] = "0x5D认证中", [3] = "READY",
    [4] = "配对等待车机就绪", [5] = "配对等待P键", [6] = "配对验证新密钥",
}
local function stateName()
    return STATE_NAMES[nbdash.state()] or tostring(nbdash.state())
end

------------------------------------------------------------
-- 仪表盘（screen = "dash"）
------------------------------------------------------------
local function buildUI()
    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    local t = {}
    t.elems = {}
    local function reg(o) t.elems[#t.elems + 1] = o; return o end

    t.sta = reg(mkLabel("启动中", F.z12, C.dim))
    lvgl.obj_align(t.sta, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 5)

    t.lock = reg(mkLabel("", F.z16, C.amber))
    lvgl.obj_align(t.lock, nil, lvgl.ALIGN_IN_TOP_MID, 0, 3)

    t.batt = reg(mkLabel("电量 --", F.z16, C.dim))
    lvgl.obj_align(t.batt, nil, lvgl.ALIGN_IN_TOP_RIGHT, -8, 3)

    t.arc = reg(lvgl.arc_create(lvgl.scr_act(), nil))
    lvgl.obj_set_size(t.arc, 150, 150)
    lvgl.obj_set_pos(t.arc, 85, 28)
    lvgl.arc_set_bg_angles(t.arc, 135, 45)
    lvgl.arc_set_range(t.arc, 0, 100)
    lvgl.arc_set_value(t.arc, 0)
    lvgl.obj_set_style_local_bg_opa(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)
    lvgl.obj_set_style_local_border_width(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_line_width(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_line_color(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_line_rounded(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, true)
    lvgl.obj_set_style_local_line_width(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_line_color(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.accent))
    lvgl.obj_set_style_local_line_rounded(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, true)

    t.speed = reg(mkLabel("--", F.z22, C.text))
    lvgl.obj_align(t.speed, t.arc, lvgl.ALIGN_CENTER, 0, -12)
    t.unit = reg(mkLabel("km/h", F.e14, C.dim))
    lvgl.obj_align(t.unit, t.arc, lvgl.ALIGN_CENTER, 0, 16)

    t.pbar = reg(lvgl.bar_create(lvgl.scr_act(), nil))
    lvgl.obj_set_size(t.pbar, 220, 10)
    lvgl.obj_set_pos(t.pbar, 50, 192)
    lvgl.bar_set_range(t.pbar, 0, 3000)
    lvgl.bar_set_value(t.pbar, 0, lvgl.ANIM_OFF)
    lvgl.obj_set_style_local_bg_color(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_radius(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 5)
    lvgl.obj_set_style_local_border_width(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_top(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_bottom(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_left(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_pad_right(t.pbar, lvgl.BAR_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_color(t.pbar, lvgl.BAR_PART_INDIC,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.orange))
    lvgl.obj_set_style_local_radius(t.pbar, lvgl.BAR_PART_INDIC,
        lvgl.STATE_DEFAULT, 5)

    t.power = reg(mkLabel("功率 --", F.z16, C.text))
    lvgl.obj_align(t.power, nil, lvgl.ALIGN_IN_TOP_MID, 0, 204)

    t.info = reg(mkLabel("等待车辆数据", F.z12, C.dim))
    lvgl.obj_align(t.info, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -6)

    t.hint = reg(mkLabel("X:返回扫描", F.z12, C.dim))
    lvgl.obj_align(t.hint, nil, lvgl.ALIGN_IN_BOTTOM_LEFT, 4, -4)

    return t
end

local function updateDash(info)
    if info.speed then
        lvgl.arc_set_value(ui.arc, clamp(math.floor(info.speed + 0.5), 0, 100))
        lvgl.label_set_text(ui.speed, string.format("%d", math.floor(info.speed + 0.5)))
    else
        lvgl.arc_set_value(ui.arc, 0)
        lvgl.label_set_text(ui.speed, "--")
    end

    if info.power then
        local w = math.floor(info.power + 0.5)
        -- ANIM_OFF: 骑行时功率变化快, 动画会带来明显滞后感
        lvgl.bar_set_value(ui.pbar, clamp(math.abs(w), 0, 3000), lvgl.ANIM_OFF)
        if w >= 0 then
            lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC,
                lvgl.STATE_DEFAULT, lvgl.color_hex(C.orange))
            lvgl.label_set_text(ui.power, string.format("功率 %dW", w))
            lvgl.obj_set_style_local_text_color(ui.power, lvgl.LABEL_PART_MAIN,
                lvgl.STATE_DEFAULT, lvgl.color_hex(C.text))
        else
            lvgl.obj_set_style_local_bg_color(ui.pbar, lvgl.BAR_PART_INDIC,
                lvgl.STATE_DEFAULT, lvgl.color_hex(C.green))
            lvgl.label_set_text(ui.power, string.format("回收 %dW", -w))
            lvgl.obj_set_style_local_text_color(ui.power, lvgl.LABEL_PART_MAIN,
                lvgl.STATE_DEFAULT, lvgl.color_hex(C.green))
        end
    else
        lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
        lvgl.label_set_text(ui.power, "功率 --")
    end

    if info.battery then
        lvgl.label_set_text(ui.batt, string.format("电量 %d%%", info.battery))
        local c = C.green
        if info.battery < 20 then c = C.red
        elseif info.battery < 40 then c = C.amber end
        lvgl.obj_set_style_local_text_color(ui.batt, lvgl.LABEL_PART_MAIN,
            lvgl.STATE_DEFAULT, lvgl.color_hex(c))
    else
        lvgl.label_set_text(ui.batt, "电量 --")
    end

    if info.locked ~= nil then
        lvgl.label_set_text(ui.lock, info.locked and "已锁车" or "")
    end

    local s = {}
    if info.voltage then s[#s + 1] = string.format("电压%.1fV", info.voltage) end
    if info.range then s[#s + 1] = string.format("续航%.1fkm", info.range) end
    if info.trip then s[#s + 1] = string.format("里程%.1fkm", info.trip) end
    if info.tp_front and info.tp_rear and info.tp_front > 0 and info.tp_rear > 0 then
        s[#s + 1] = string.format("胎压%.1f/%.1f", info.tp_front, info.tp_rear)
    end
    if #s > 0 then
        lvgl.label_set_text(ui.info, table.concat(s, "   "))
    end
end

-- 断链/会话失败时清空读数: 组件已清空遥测快照, UI 也不能停在旧值上
local function dashClear(msg)
    if not ui then return end
    lvgl.arc_set_value(ui.arc, 0)
    lvgl.label_set_text(ui.speed, "--")
    lvgl.bar_set_value(ui.pbar, 0, lvgl.ANIM_OFF)
    lvgl.label_set_text(ui.power, "功率 --")
    lvgl.label_set_text(ui.batt, "电量 --")
    lvgl.label_set_text(ui.lock, "")
    lvgl.label_set_text(ui.info, msg or "离线")
end

------------------------------------------------------------
-- 扫描界面（screen = "scan"）: A/B 移动光标, O 确认, X 重扫
------------------------------------------------------------
local SCAN_ROW_Y = { 42, 72, 102, 132, 162 }

local function renderScan()
    if not scanUI then return end
    local start = math.max(1, math.min(scanCursor - 2, #scanResults - SCAN_ROWS + 2))
    for i = 1, SCAN_ROWS do
        local row = start + i - 1
        local d = scanResults[row]
        if d then
            local mark = (row == scanCursor) and "> " or "  "
            lvgl.label_set_text(scanUI.rows[i],
                mark .. d.name .. "  " .. d.rssi .. "dBm")
            lvgl.obj_set_style_local_text_color(scanUI.rows[i], lvgl.LABEL_PART_MAIN,
                lvgl.STATE_DEFAULT,
                lvgl.color_hex(row == scanCursor and C.accent or C.dim))
        else
            lvgl.label_set_text(scanUI.rows[i], "")
        end
    end
end

local function addDevice(name, rssi, mac)
    if name == nil or name == "" then return end
    for _, d in ipairs(scanResults) do
        if d.name == name then return end   -- 按广播名去重
    end
    scanResults[#scanResults + 1] = { name = name, mac = mac, rssi = rssi }
    if scanCursor == 0 then scanCursor = 1 end
    renderScan()
end

local function showScanUI()
    screen = "scan"
    setVisible(ui.elems, false)
    setVisible(errUI.elems, false)
    setVisible(scanUI.elems, true)
    renderScan()
end

local showError   -- 前置声明(selectDevice 中可能提前用到)

local function showDash()
    screen = "dash"
    setVisible(scanUI.elems, false)
    setVisible(errUI.elems, false)
    setVisible(ui.elems, true)
end

local function selectDevice()
    local d = scanResults[scanCursor]
    if not d then return end
    scanSetSta("连接 " .. d.name .. " …")
    record("选择设备 " .. d.name)
    -- 步骤3: 用户选定, 定点连接(停止扫描, 只连这辆车)
    local ok, rc = nbdash.connect(d.name, d.mac)
    if not ok then
        showError("连接启动失败",
            "nbdash.connect 启动码 " .. tostring(rc) .. "\n按 X 重新扫描")
        scanSetSta("连接启动失败, 按X重试")
    end
end

local function buildScanScreen()
    local t = {}
    t.elems = {}
    t.rows = {}

    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    t.title = mkLabel("选择要配对的车辆", F.z16, C.text)
    lvgl.obj_align(t.title, nil, lvgl.ALIGN_IN_TOP_MID, 0, 8)
    t.elems[#t.elems + 1] = t.title

    for i = 1, SCAN_ROWS do
        local y = SCAN_ROW_Y[i] or (42 + (i - 1) * 30)
        local r = mkLabel("", F.z16, C.dim)
        lvgl.obj_align(r, nil, lvgl.ALIGN_IN_TOP_LEFT, 14, y)
        t.rows[i] = r
        t.elems[#t.elems + 1] = r
    end

    t.sta = mkLabel("正在扫描附近车机…", F.z12, C.dim)
    lvgl.obj_align(t.sta, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -26)
    t.elems[#t.elems + 1] = t.sta

    t.hint = mkLabel("A上 B下 O确认 X重扫", F.z12, C.dim)
    lvgl.obj_align(t.hint, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -6)
    t.elems[#t.elems + 1] = t.hint

    function scanSetSta(txt)
        lvgl.label_set_text(t.sta, txt)
    end

    return t
end

local function startScan()
    scanResults = {}
    scanCursor = 0
    renderScan()
    scanSetSta("正在扫描附近车机…")
    record("发起扫描")
    local ok = nbdash.scan(15000)
    if not ok then
        scanSetSta("扫描启动失败, 按 X 重试")
    end
end

------------------------------------------------------------
-- 错误详情页（screen = "error"）: 离线调试用
------------------------------------------------------------
local function buildErrorUI()
    local t = {}
    t.elems = {}

    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    t.title = mkLabel("错误详情", F.z16, C.red)
    lvgl.obj_align(t.title, nil, lvgl.ALIGN_IN_TOP_MID, 0, 6)
    t.elems[#t.elems + 1] = t.title

    t.main = mkLabel("", F.z16, C.amber)
    lvgl.obj_align(t.main, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 30)
    t.elems[#t.elems + 1] = t.main

    t.ctx = mkLabel("", F.z12, C.text)
    lvgl.obj_align(t.ctx, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 76)
    t.elems[#t.elems + 1] = t.ctx

    t.hist = mkLabel("", F.z12, C.dim)
    lvgl.obj_align(t.hist, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 132)
    t.elems[#t.elems + 1] = t.hist

    t.hint = mkLabel("按 O 返回", F.z12, C.accent)
    lvgl.obj_align(t.hint, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -4)
    t.elems[#t.elems + 1] = t.hint

    return t
end

local lastErrorKind = nil

showError = function(kind, reason)
    lastErrorKind = kind
    record(kind .. ": " .. tostring(reason))
    prevScreen = (screen == "error") and prevScreen or screen

    if errUI then
        lvgl.label_set_text(errUI.main,
            kind .. "\n" .. tostring(reason))

        -- 上下文快照
        local cred = {}
        pcall(function()
            local c = nbdash.cred()
            cred.name = c and c.name or ""
        end)
        local peer = nbdash.peer()
        local ctx = string.format(
            "状态:%s  连接:%s  MTU:%d\n目标:%s\n对端:%s\n凭证:%s 密钥:%s",
            stateName(),
            nbdash.connected() and "是" or "否",
            nbdash.mtu(),
            nbdash.target() or "-",
            peer and peer:toHex() or "-",
            (cred.name and cred.name ~= "") and cred.name or "-",
            keyDesc(fskv.get(NB_KEY_KEY)))
        lvgl.label_set_text(errUI.ctx, ctx)

        -- 事件历史
        local h = {}
        for i, e in ipairs(hist) do
            h[#h + 1] = e
            if i >= 6 then break end
        end
        lvgl.label_set_text(errUI.hist, table.concat(h, "\n"))

        screen = "error"
        setVisible(scanUI.elems, false)
        setVisible(ui.elems, false)
        setVisible(errUI.elems, true)
    end
end

local function dismissError()
    if screen ~= "error" then return end
    screen = prevScreen
    setVisible(errUI.elems, false)
    if screen == "scan" then
        -- 配对失败后回到扫描列表, 保留上次扫描结果供再次选择
        setVisible(scanUI.elems, true)
        renderScan()
    elseif screen == "dash" then
        setVisible(ui.elems, true)
    end
end

------------------------------------------------------------
-- 按键处理
------------------------------------------------------------
local lastKeyMs = 0

local function dispatchKey(k)
    log.info("按键: " .. k)
    if screen == "error" then
        dismissError()
        return
    end
    if screen == "scan" then
        if k == "A" then
            if #scanResults > 0 then
                scanCursor = clamp(scanCursor - 1, 1, #scanResults)
                renderScan()
            end
        elseif k == "B" then
            if #scanResults > 0 then
                scanCursor = clamp(scanCursor + 1, 1, #scanResults)
                renderScan()
            end
        elseif k == "O" then
            selectDevice()
        elseif k == "X" then
            startScan()
        end
        return
    end
    if screen == "dash" then
        if k == "X" then
            -- 返回扫描列表(停止当前连接)
            nbdash.stop()
            showScanUI()
            startScan()
        end
    end
end

local function setupKeys()
    local pins = { A = KEY_A, B = KEY_B, X = KEY_X, O = KEY_O }
    for k, pin in pairs(pins) do
        gpio.setup(pin, function()
            local t = mcu.ticks()
            if t - lastKeyMs < 200 then return end   -- 软件去抖
            lastKeyMs = t
            dispatchKey(k)
        end, gpio.PULLUP, gpio.FALLING)
        gpio.debounce(pin, 50)
    end
end

------------------------------------------------------------
-- nbdash 事件注册
------------------------------------------------------------
sys.taskInit(function()
    pcall(function() fskv.init() end)

    -- ⚠️ 调试用: 必须在 fskv.init() 之后才能调用, 否则被 fskv 静默拒绝。
    -- 需要"全新连接"(清掉已配对凭证)时临时取消注释跑一次, 看到日志确认清空后
    -- 记得再注释回来; 否则每次开机都会丢掉已配对的 key, 永远进不了日常读数。
    fskv.clear()
    log.info("nbdash", "fskv cleared:", fskv.get(NB_NAME_KEY), fskv.get(NB_KEY_KEY))

    ui = buildUI()
    setVisible(ui.elems, false)      -- 三个界面同屏构建, 先全部隐藏
    scanUI = buildScanScreen()
    setVisible(scanUI.elems, false)
    errUI = buildErrorUI()
    setVisible(errUI.elems, false)   -- 修复: 错误详情页之前从未隐藏, 导致常显重叠
    setupKeys()

    -- 步骤1: 扫描结果经事件上报(含名称/RSSI/MAC), 不自动配对
    nbdash.on("scan", function(name, rssi, mac)
        addDevice(name, rssi, mac)
    end)
    nbdash.on("scan_done", function()
        record("扫描结束")
        if screen == "scan" then
            scanSetSta(#scanResults > 0
                and "扫描结束, A/B选择 O确认" or "未发现车机, 按X重试")
        end
    end)

    nbdash.on("found", function(name)
        record("自动发现 " .. tostring(name))
    end)

    -- 链路就绪(每次重连都会触发; pair() 内部有防重入)
    nbdash.on("connected", function(mtu)
        record("已连接 MTU=" .. mtu)
        showDash()                              -- 步骤3: 进入配对/读数界面
        if not keyValid(fskv.get(NB_KEY_KEY)) then
            setSta("发起配对")
            nbdash.pair()                       -- 步骤3: 开始配对流程
        else
            setSta("认证中")
        end
    end)

    nbdash.on("disconnected", function(reason)
        record("断链 0x" .. string.format("%02X", reason))
        setSta("连接断开, 自动重连")
        dashClear("离线, 自动重连中…")
    end)

    nbdash.on("state", function(st, msg)
        record("状态 " .. (STATE_NAMES[st] or st) .. " " .. tostring(msg))
    end)

    -- 会话失败: 组件已主动断链并自动重连, dash 上不要反复弹全屏错误页
    local failCount = 0
    nbdash.on("fail", function(reason)
        failCount = failCount + 1
        log.warn("nbdash", "会话失败", reason)
        record("会话失败 " .. tostring(reason))
        dashClear("会话失败, 重连中…")
        if screen ~= "dash" then
            showError("会话失败", tostring(reason))
        elseif failCount == 1 then
            -- 读数过程中首次失败给一次详情(按 O 返回继续后台重连)
            showError("会话失败", tostring(reason))
        else
            setSta("连接失败, 自动重连")
        end
        -- 熔断同步: 连续 5 次失败后 15 秒自动重启(错误页关闭后生效)
        if failCount >= 5 then
            failCount = 0
            sys.timerStart(function()
                if not nbdash.connected() then
                    local n, k = fskv.get(NB_NAME_KEY), fskv.get(NB_KEY_KEY)
                    if n and keyValid(k) then
                        nbdash.cred(n, k)
                        nbdash.connect(n, fskv.get(NB_MAC_KEY))
                        record("熔断后自动重连")
                    end
                end
            end, 15000)
        end
    end)

    -- 认证通过 → 步骤4: 读取数据(轮询自动开始)
    nbdash.on("ready", function()
        failCount = 0
        record("认证通过")
        setSta("在线")
    end)

    nbdash.on("pair_ready", function()
        record("车机就绪, 等待P键")
        setSta("请短按车上的 P 键")
    end)

    -- 步骤4: 配对完成, 保存凭证并回读自检
    nbdash.on("pair_done", function(key)
        record(string.format("配对成功 key=%dB %s", #key, key:sub(1, 2):toHex()))
        fskv.set(NB_NAME_KEY, nbdash.target())
        fskv.set(NB_KEY_KEY, key)
        fskv.set(NB_MAC_KEY, nbdash.peer())
        local chk = fskv.get(NB_KEY_KEY)
        if not keyValid(chk) then
            record("警告: key 持久化异常 len=" .. tostring(chk and #chk))
        end
        setSta("配对OK, 重新认证…")
    end)

    -- 配对失败: 停掉后台重连, 弹详情, 关闭后回扫描列表重新选车
    nbdash.on("pair_fail", function(reason)
        log.warn("nbdash", "配对失败", reason)
        record("配对失败 " .. tostring(reason))
        nbdash.stop()
        showError("配对失败", tostring(reason))
        prevScreen = "scan"   -- 关闭错误页后回扫描列表可再次选择
    end)

    nbdash.on("read", function(board, reg, payload)
        record(string.format("raw %02X/%02X %s", board, reg,
                payload and payload:toHex() or ""))
    end)

    -- 启动: 有凭证直接定点连接进仪表盘; 无凭证(或凭证损坏)显示扫描列表
    local name = fskv.get(NB_NAME_KEY)
    local key  = fskv.get(NB_KEY_KEY)
    local mac  = fskv.get(NB_MAC_KEY)

    if type(name) ~= "string" or #name == 0 then name = nil end
    if not keyValid(key) then
        if key ~= nil then
            log.warn("nbdash", "本地 key 长度异常, 已丢弃, len=" .. tostring(#key))
            pcall(fskv.del, NB_KEY_KEY)
        end
        key = nil
    end

    if name and key then
        log.info("nbdash", "日常模式 key", #key, key:sub(1, 4):toHex())
        nbdash.cred(name, key)
        nbdash.connect(name, mac)
        setVisible(scanUI.elems, false)
        setVisible(ui.elems, true)
        screen = "dash"
        setSta("连接 " .. name)
        log.info("nbdash", "日常模式: 定点连接", name)
    else
        setVisible(ui.elems, false)
        setVisible(scanUI.elems, true)
        screen = "scan"
        startScan()
        log.info("nbdash", "首次使用: 扫描并选择车辆配对")
    end
end)

------------------------------------------------------------
-- 仪表盘刷新循环
------------------------------------------------------------
sys.taskInit(function()
    local logTick = 0
    while 1 do
        -- 150ms 刷新: 组件侧车速/功率已到 3~4Hz, 300ms 的 UI 周期会成为瓶颈
        sys.wait(150)
        if ui and screen == "dash" and nbdash.connected()
           and nbdash.state() == nbdash.STATE_READY then
            local info = nbdash.info()
            if info then
                updateDash(info)
                logTick = logTick + 1
                if logTick >= 14 then
                    logTick = 0
                    log.info("nbdash", json.encode(info))
                end
            end
        end
    end
end)

-- 单独加速刷新速度
sys.taskInit(function()
    local logTick = 0
    while 1 do
        sys.wait(200)
        if ui and screen == "dash" and nbdash.connected()
           and nbdash.state() == nbdash.STATE_READY then
            local speed = nbdash.get(nbdash.FIELD_SPEED)
            if speed then
                local tab = {}
                tab.speed = speed
                updateDash(tab)
            end
        end
    end
end)

-- 启动系统主循环
sys.run()
