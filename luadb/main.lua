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
-- nbdash 凭证 key
------------------------------------------------------------
local NB_NAME_KEY = "nb_name"  -- 车机广播名(0x5B 密钥派生材料, 配对后不可改)
local NB_KEY_KEY  = "nb_key"   -- 32 字节配对密钥(原始字节串)
local NB_MAC_KEY  = "nb_mac"   -- 车机 BLE MAC(可选, 免扫描直连)

------------------------------------------------------------
-- LVGL 仪表盘 (320x240, LVGL 7.4)
-- 字体仅用当前固件已启用的: opposans_m_12/16/22(含中文) + montserrat_14
------------------------------------------------------------
local C = {
    bg     = 0x10141a,   -- 背景深灰蓝
    track  = 0x1c242c,   -- 轨道/面板
    text   = 0xe9eef3,   -- 主文字
    dim    = 0x76828f,   -- 次要文字
    accent = 0x00c896,   -- 主题绿
    orange = 0xff9f43,   -- 驱动功率
    green  = 0x36c26e,   -- 回收/电量充足
    amber  = 0xf5a623,   -- 警示/锁车
    red    = 0xe0555a,   -- 低电量
}

local ui = nil   -- 仪表盘元素表, buildUI() 后可用

local function mkLabel(txt, font, color)
    local o = lvgl.label_create(lvgl.scr_act(), nil)
    lvgl.label_set_text(o, txt)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, font)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(color))
    return o
end

local function buildUI()
    -- 全屏深色背景
    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.bg))

    local f12 = lvgl.font_get("opposans_m_12")
    local f16 = lvgl.font_get("opposans_m_16")
    local f22 = lvgl.font_get("opposans_m_22")
    local fE14 = lvgl.font_get("montserrat_14")
    local t = {}

    -- 顶部状态栏 ----------------------------------------------
    t.sta = mkLabel("启动中", f12, C.dim)
    lvgl.obj_align(t.sta, nil, lvgl.ALIGN_IN_TOP_LEFT, 8, 5)

    t.lock = mkLabel("", f16, C.amber)          -- 锁车指示
    lvgl.obj_align(t.lock, nil, lvgl.ALIGN_IN_TOP_MID, 0, 3)

    t.batt = mkLabel("电量 --", f16, C.dim)      -- 电量
    lvgl.obj_align(t.batt, nil, lvgl.ALIGN_IN_TOP_RIGHT, -8, 3)

    -- 车速弧形仪表 --------------------------------------------
    t.arc = lvgl.arc_create(lvgl.scr_act(), nil)
    lvgl.obj_set_size(t.arc, 150, 150)
    lvgl.obj_set_pos(t.arc, 85, 28)
    lvgl.arc_set_bg_angles(t.arc, 135, 45)      -- 底部开口的经典表盘
    lvgl.arc_set_range(t.arc, 0, 100)           -- 0~100 km/h
    lvgl.arc_set_value(t.arc, 0)
    -- 背景轨道
    lvgl.obj_set_style_local_bg_opa(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP)    -- 关掉弧后面的矩形底
    lvgl.obj_set_style_local_border_width(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_line_width(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_line_color(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.track))
    lvgl.obj_set_style_local_line_rounded(t.arc, lvgl.ARC_PART_BG,
        lvgl.STATE_DEFAULT, true)
    -- 数值弧
    lvgl.obj_set_style_local_line_width(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, 12)
    lvgl.obj_set_style_local_line_color(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, lvgl.color_hex(C.accent))
    lvgl.obj_set_style_local_line_rounded(t.arc, lvgl.ARC_PART_INDIC,
        lvgl.STATE_DEFAULT, true)

    -- 弧心: 车速数值 + 单位
    t.speed = mkLabel("--", f22, C.text)
    lvgl.obj_align(t.speed, t.arc, lvgl.ALIGN_CENTER, 0, -12)
    t.unit = mkLabel("km/h", fE14, C.dim)
    lvgl.obj_align(t.unit, t.arc, lvgl.ALIGN_CENTER, 0, 16)

    -- 功率条 (0~3000W, 回收时变绿) ----------------------------
    t.pbar = lvgl.bar_create(lvgl.scr_act(), nil)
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

    t.power = mkLabel("功率 --", f16, C.text)
    lvgl.obj_align(t.power, nil, lvgl.ALIGN_IN_TOP_MID, 0, 204)

    -- 底部信息行 ----------------------------------------------
    t.info = mkLabel("等待车辆数据", f12, C.dim)
    lvgl.obj_align(t.info, nil, lvgl.ALIGN_IN_BOTTOM_MID, 0, -6)

    return t
end

-- 状态栏文本快捷设置
local function setSta(txt)
    if ui then lvgl.label_set_text(ui.sta, txt) end
end

------------------------------------------------------------
-- 遥测数据刷新到仪表盘
------------------------------------------------------------
local function clamp(v, lo, hi)
    if v < lo then return lo elseif v > hi then return hi else return v end
end

local function updateDash(info)
    -- 车速: 弧 + 数字
    if info.speed then
        lvgl.arc_set_value(ui.arc, clamp(math.floor(info.speed + 0.5), 0, 100))
        lvgl.label_set_text(ui.speed, string.format("%d", math.floor(info.speed + 0.5)))
    else
        lvgl.arc_set_value(ui.arc, 0)
        lvgl.label_set_text(ui.speed, "--")
    end

    -- 功率: 正=驱动(橙) 负=回收(绿)
    if info.power then
        local w = math.floor(info.power + 0.5)
        lvgl.bar_set_value(ui.pbar, clamp(math.abs(w), 0, 3000), lvgl.ANIM_ON)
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

    -- 电量: 右上角, 分级变色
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

    -- 锁车指示
    if info.locked ~= nil then
        lvgl.label_set_text(ui.lock, info.locked and "已锁车" or "")
    end

    -- 底部信息行: 电压/续航/里程/胎压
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

------------------------------------------------------------
-- nbdash 事件注册 + 双模式启动
------------------------------------------------------------
sys.taskInit(function()
    local fskv_ok, err = pcall(function()
        fskv.init()
    end)

    ui = buildUI()

    -- 自动发现模式发现候选车机(定点模式不触发)
    nbdash.on("found", function(name)
        log.info("nbdash", "发现车机", name)
        setSta("发现设备:" .. name)
    end)

    -- 链路就绪(每次重连都会触发; pair() 内部有防重入, 重复调用是空操作)
    nbdash.on("connected", function(mtu)
        log.info("nbdash", "已连接 MTU=" .. mtu)
        -- 仅本地无密钥时才发起配对; 已配对设备走日常认证流程
        if not fskv.get(NB_KEY_KEY) then
            setSta("发起配对")
            nbdash.pair()
        else
            setSta("认证中")
        end
    end)

    -- 链路断开(组件带退避自动重连: 2s→3s→…→12s)
    nbdash.on("disconnected", function(reason)
        log.warn("nbdash", "链路断开 reason=" .. string.format("0x%02X", reason))
        setSta("连接断开, 自动重连")
    end)

    -- 会话失败(组件自动重试; 连续 5 次会熔断停止重连)
    local failCount = 0
    nbdash.on("fail", function(reason)
        failCount = failCount + 1
        log.warn("nbdash", "会话失败", reason)
        setSta("会话失败:" .. reason)
        -- 与组件熔断同步: 连续 5 次失败后 15 秒自动重启一次
        if failCount >= 5 then
            failCount = 0
            sys.timerStart(function()
                if not nbdash.connected() then
                    local n, k = fskv.get(NB_NAME_KEY), fskv.get(NB_KEY_KEY)
                    if n and k then
                        nbdash.cred(n, k)
                        nbdash.start(n, fskv.get(NB_MAC_KEY))
                        setSta("重连 " .. n)
                    end
                end
            end, 15000)
        end
    end)

    -- 认证通过, 遥测轮询自动开始
    nbdash.on("ready", function()
        failCount = 0
        log.info("nbdash", "认证通过")
        setSta("在线")
    end)

    -- 配对: 车机已就绪, 等待按 P 键
    nbdash.on("pair_ready", function()
        log.info("nbdash", "请短按车上的 P 键完成配对")
        setSta("请短按车上的 P 键")
    end)

    -- 配对成功: 保存三件套凭证
    nbdash.on("pair_done", function(key)
        log.info("nbdash", "配对成功")
        fskv.set(NB_NAME_KEY, nbdash.target())
        fskv.set(NB_KEY_KEY, key)
        fskv.set(NB_MAC_KEY, nbdash.peer())
        setSta("配对OK")
    end)

    nbdash.on("pair_fail", function(reason)
        log.warn("nbdash", "配对失败", reason)
        setSta("配对失败:" .. reason)
        -- 常见: 车辆已配对(需原App解绑) / 等待P键超时 / 校验失败(勿提前按P)
    end)

    -- 原始寄存器读回包(未使用 raw_read 可忽略)
    nbdash.on("read", function(board, reg, payload)
        log.info("nbdash", string.format("raw board=%02X reg=%02X",
                 board, reg), payload and payload:toHex() or "")
    end)

    -- 启动: 有凭证走日常连接, 无凭证自动发现+配对
    local name = fskv.get(NB_NAME_KEY)
    local key  = fskv.get(NB_KEY_KEY)
    local mac  = fskv.get(NB_MAC_KEY)

    if name and key then
        nbdash.cred(name, key)
        nbdash.start(name, mac)  -- mac 为 nil 时退化为定点扫描
        setSta("连接 " .. name)
        log.info("nbdash", "日常模式: 定点连接", name)
    else
        nbdash.start()           -- 不带参数 = 自动发现
        setSta("扫描车机中")
        log.info("nbdash", "首次使用: 自动发现并配对")
    end
end)

------------------------------------------------------------
-- 仪表盘刷新循环
------------------------------------------------------------
sys.taskInit(function()
    local logTick = 0
    while 1 do
        sys.wait(300)
        if ui and nbdash.connected()
           and nbdash.state() == nbdash.STATE_READY then
            local info = nbdash.info()
            if info then
                updateDash(info)
                logTick = logTick + 1
                if logTick >= 7 then      -- 约每 2 秒打一次完整日志
                    logTick = 0
                    log.info("nbdash", json.encode(info))
                end
            end
        end
    end
end)

-- 启动系统主循环
sys.run()
