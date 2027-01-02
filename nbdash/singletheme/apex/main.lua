------------------------------------------------------------
-- NBDASH 九号车机蓝牙仪表盘 · APEX 竞速舱单主题入口（singletheme/apex）
--   配置方式: 手机连 AP "DASH_<MAC>" → 浏览器 http://192.168.4.1/
--   启动: 有配对凭证 → 直接连车进仪表盘; 无凭证 → 显示首次配置引导(两个二维码)
--   配对: 选车后车机会要求按 P 键, 配对成功自动进仪表盘
--   主题: ui.lua 即 APEX 竞速舱本体（已从 multitheme 抽离，不再有主题切换）；
--         手机配置页保留除主题切换外的全部远程配置 + 「一键预览」（约 34s 演示）
--   注: 无按键、无扫描列表 UI; 扫描/日志/清除配置都在网页上
------------------------------------------------------------
PROJECT = "NBDASH_APEX"
VERSION = "2.5.0"
-- sys库是标配
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化watchdog设置为15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s喂一次狗
end

require "drv"

-- fskv 必须在使用前初始化(AP 口令/配对凭证都在里面);
-- 注意 fskv.clear() 只能在 init 之后调用, 否则会被静默拒绝。
pcall(function()
    fskv.init()
end)

------------------------------------------------------------
-- nbdash 凭证 key
------------------------------------------------------------
local NB_NAME_KEY = "nb_name" -- 车机广播名(0x5B 密钥派生材料, 配对后不可改)
local NB_KEY_KEY  = "nb_key"  -- 32 字节配对密钥(原始字节串)
local NB_MAC_KEY  = "nb_mac"  -- 车机 BLE MAC(可选, 免扫描直连)

------------------------------------------------------------
-- 运行状态(网页 /info 与屏幕都读它)
------------------------------------------------------------
STATUS = {
    MAC = "",      -- 本机 MAC
    BAT_NAME = "", -- 已配置的车机广播名
    BAT_MAC = "",  -- 车机 MAC
    STA = "启动中" -- 当前状态文字
}

ui = {}
require "ui"       -- APEX 竞速舱 UI: 创建常驻实例并暴露全局 UI 接口(buildUI 在 require 时执行)

scanResults = {} -- { {name=, mac=, rssi=}, ... } 按 RSSI 降序, 最多保留 SCAN_MAX 台
scanBusy = false -- 扫描进行中(防重入)
scanStats = { seen = 0, kept = 0 } -- 本轮扫描: 扫到的设备总数 / 当前保留数
local SCAN_MAX = 10       -- 最多保存 10 个结果, 避免网页 JSON 过大/HTTP 失败
local SCAN_RSSI_MIN = -80 -- RSSI < -80 的设备直接丢弃
local lastScanStatusAt = 0 -- 扫描期间状态栏刷新节流(减轻 LVGL/msgbus 压力)
local scanWatchAt = nil    -- 扫描看门狗到期时刻(mcu.ticks()), 防 scan_done 事件丢失导致 scanBusy 卡死
local SCAN_WATCH_MS = 18000 -- 15s 扫描 + 3s 余量

-- 事件历史(网页 /logs 可见): 最新在前
hist = {}
local HIST_MAX = 64

------------------------------------------------------------
-- 通用辅助
------------------------------------------------------------
local function bootSec()
    return string.format("%.1f", mcu.ticks() / 1000)
end

function record(txt)
    table.insert(hist, 1, string.format("T+%s  %s", bootSec(), tostring(txt)))
    if #hist > HIST_MAX then
        table.remove(hist)
    end
end

-- 事件回调保护: LuatOS 的 msgbus 回调(Lua 任务主循环内)一旦抛错且未捕获,
-- 会直接冲出 sys.run() 让整个 Lua 调度循环退出(屏幕永久停在当前帧)。
-- 所有外部事件入口统一包一层 pcall, 出错只记录日志, 不影响主循环。
local function safeSub(tag, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then
            local msg = tostring(err)
            log.error("nbdash", "事件回调异常", tostring(tag), msg)
            pcall(record, "回调异常 " .. tostring(tag) .. ": " .. msg)
        end
    end
end

local function nbOn(ev, fn)
    nbdash.on(ev, safeSub(ev, fn))
end

-- 配对凭证必须是 32 字节原始串
local function keyValid(k)
    return type(k) == "string" and #k == 32
end

local function toHex(s)
    return (tostring(s or ""):gsub(".", function(c)
        return string.format("%02X", string.byte(c))
    end))
end

-- 12 位十六进制 MAC 字符串 → 6 字节原始串
local function hexToMac(hex)
    if type(hex) ~= "string" then
        return nil
    end
    local h = hex:gsub("[^%x]", "")
    if #h ~= 12 then
        return nil
    end
    local t = {}
    for i = 1, 12, 2 do
        t[#t + 1] = string.char(tonumber(h:sub(i, i + 1), 16))
    end
    return table.concat(t)
end

-- 兼容 fskv 里已存的两种格式: 6 字节原始串 / 12 位十六进制串
local function normMac(v)
    if type(v) ~= "string" then
        return nil
    end
    if #v == 6 then
        return v
    end
    if #v == 12 then
        return hexToMac(v)
    end
    return nil
end

-- 是否已保存配对凭证(网页判断"已配置/未配置")
function hasCred()
    return keyValid(fskv.get(NB_KEY_KEY)) and #tostring(fskv.get(NB_NAME_KEY) or "") > 0
end

STATE_NAMES = {
    [0] = "空闲", [1] = "预通信中", [2] = "认证中", [3] = "已就绪",
    [4] = "等待车机就绪", [5] = "等待按 P 键", [6] = "验证新密钥"
}

function stateName()
    local st = nbdash.state()
    return STATE_NAMES[st] or tostring(st)
end

-- 状态文字同时写: 仪表盘顶栏 + 配置引导页 + STATUS(网页可见)
function setStatus(txt, color)
    STATUS.STA = tostring(txt or "")
    setSta(STATUS.STA, color)
    setCfgSta(STATUS.STA, color)
end

------------------------------------------------------------
-- 连接超时看门狗(让出射频窗口的 Lua 层缓解)
--   场景: 车辆 key 已保存(日常模式 / 同车重选)但车辆不在范围内。
--   此时 nbdash 会以 60% 占空比持续 BLE 扫描且永不超时, 同芯片 Wi-Fi AP
--   的射频窗口被挤占, 手机长时间连不上 AP / 拿不到 DHCP。
--   策略: 1) 手机接入 AP 时若蓝牙还在扫描重试, 立即暂停 BLE 让出射频;
--            手机离开 AP 后再恢复连接。
--         2) 兜底: 20s 内未建立 BLE 连接(或断链后 20s 重连不上) →
--            主动 nbdash.stop() 停止 BLE 重试释放射频, 并在屏幕状态栏 /
--            配置页 / 网页 /info 显式报错。
--   仅对"已保存有效配对 key"生效; 首次配对(无 key)不受影响。
------------------------------------------------------------
local CONN_WATCH_MS = 20000
local CONN_TIMEOUT_MSG = "未找到车辆, 已停止蓝牙重试"
local CONN_TIMEOUT_RING = "未找到车辆"

local connWatchGen = 0        -- 看门狗代号(自增作废旧定时任务)
local connWatchAt = nil       -- 看门狗到期时刻 mcu.ticks()，nil 表示未启动
local connWanted = false      -- 当前流程是否期望连接车辆(显式停止后置 false)
local connTimedOut = false    -- 是否已因超时停止(防止重复触发/迟到事件改写 UI)
local failCount = 0           -- 连续会话失败计数(多次失败退回配置页)
local apClientUp = false      -- 手机是否已接入 AP(用于优先让出射频给 DHCP/HTTP)
local blePausedByAp = false   -- 蓝牙重试是否因手机接入而临时暂停(手机离开后恢复)
local apResumeAt = nil        -- 手机离开 AP 后恢复蓝牙的到期时刻，nil 表示无待办
local webPairing = false      -- 网页发起的连接/配对流程(不被 AP 接入事件打断)

local function errColor()
    local fn = rawget(_G, "uiThemeGet")
    if type(fn) == "function" then
        local ok, t = pcall(fn)
        if ok and type(t) == "table" then
            local c = tonumber(t.red or "", 16)
            if c then
                return c
            end
        end
    end
    return 0xe0555a -- 默认主题 red
end

local function connWatchCancel()
    connWatchGen = connWatchGen + 1
    connWatchAt = nil
end

-- 主动停止 BLE 并取消看门狗(清除配置/配对失败/多次失败等显式收尾)
local function stopConnBle(reason)
    connWatchGen = connWatchGen + 1
    connWatchAt = nil
    connWanted = false
    if reason then
        record(reason)
    end
    pcall(nbdash.stop)
end

-- 启动 20s 看门狗(仅已保存有效 key 时生效; 重复调用会顶掉上一轮)
--   注意: 这里只记录到期时刻，由 30ms 循环定时器(uiRefreshTick)检查触发。
--   不能再用 sys.taskInit+sys.wait：LuatOS 的 msgbus 队列满时会静默丢弃
--   一次性定时器消息，sys.wait 的任务将永久挂起；循环定时器丢一帧下帧续上。
local function connWatchArm()
    if not hasCred() then
        connWatchAt = nil
        return
    end
    connWatchGen = connWatchGen + 1
    connWatchAt = mcu.ticks() + CONN_WATCH_MS
end

-- 看门狗检查(由刷新循环每帧调用)
local function connWatchCheck(now)
    if not connWatchAt then
        return
    end
    if now < connWatchAt then
        return
    end
    connWatchAt = nil
    if not connWanted or connTimedOut then
        return
    end
    if nbdash.connected() or nbdash.state() == nbdash.STATE_READY then
        return
    end
    -- 20s 仍未连上: 停止 BLE(释放射频窗口) + 显式报错
    connTimedOut = true
    connWanted = false
    webPairing = false
    connWatchGen = connWatchGen + 1
    pcall(nbdash.stop)
    log.warn("nbdash", "20s 内未连接上车辆, 已停止 BLE 重试(让出射频窗口)")
    record("连接超时20s, 已停止BLE重试")
    local col = errColor()
    setStatus(CONN_TIMEOUT_MSG, col)
    dashClear(CONN_TIMEOUT_RING, col)
end

-- 手机离开 AP 后恢复被暂停的蓝牙连接(延迟调用, 期间若手机重连则放弃)
local function resumeBleAfterAp()
    apResumeAt = nil
    if apClientUp or not blePausedByAp then
        return
    end
    blePausedByAp = false
    if not hasCred() then
        return
    end
    local name = fskv.get(NB_NAME_KEY)
    local key = fskv.get(NB_KEY_KEY)
    if type(name) ~= "string" or #name == 0 or not keyValid(key) then
        return
    end
    local mac = normMac(fskv.get(NB_MAC_KEY))
    record("手机已离开AP, 恢复蓝牙连接")
    setStatus("连接 " .. name)
    nbdash.cred(name, key)
    local okc = nbdash.connect(name, mac)
    nbdash.cred(name, key)
    if okc ~= false then
        connTimedOut = false
        connWanted = true
        connWatchArm()
    else
        connWanted = false
        setStatus("连接启动失败", errColor())
    end
end

------------------------------------------------------------
-- 扫描结果收集: 边收边裁剪
--   1) RSSI < -80 直接丢弃
--   2) 同名设备只保留信号更强的一条
--   3) 最多保留 SCAN_MAX(10) 台, 满额时丢弃 RSSI 最低的那条
------------------------------------------------------------
local function addDevice(name, rssi, mac)
    scanStats.seen = scanStats.seen + 1
    if type(name) ~= "string" or name == "" then
        return
    end
    rssi = tonumber(rssi)
    if rssi == nil then
        rssi = -999
    end
    if rssi < SCAN_RSSI_MIN then
        return -- 信号过弱, 直接抛弃
    end
    -- 同名设备(重复广播): 保留信号更强的一条
    for i = 1, #scanResults do
        local d = scanResults[i]
        if d.name == name then
            if rssi > (d.rssi or -999) then
                d.rssi = rssi
                d.mac = mac or d.mac
            end
            return
        end
    end
    if #scanResults >= SCAN_MAX then
        -- 已满: 找当前 RSSI 最低的一项
        local wi, wr = 1, scanResults[1].rssi or -999
        for i = 2, #scanResults do
            local r = scanResults[i].rssi or -999
            if r < wr then
                wi, wr = i, r
            end
        end
        if rssi <= wr then
            return -- 新设备比现有最低项还弱, 直接丢弃
        end
        table.remove(scanResults, wi)
    end
    scanResults[#scanResults + 1] = { name = name, mac = mac, rssi = rssi }
    table.sort(scanResults, function(a, b)
        return (a.rssi or -999) > (b.rssi or -999)
    end)
    scanStats.kept = #scanResults
end

------------------------------------------------------------
-- 扫描(网页 /startScan): 15s 阻塞扫描必须放独立任务,
-- 否则 HTTP 回调里同步执行会把协议栈拖崩(BYD 版踩过)
------------------------------------------------------------
function startScan()
    if scanBusy then
        return false, "扫描进行中, 请稍候"
    end
    scanBusy = true
    scanResults = {}
    scanStats = { seen = 0, kept = 0 }
    lastScanStatusAt = 0
    scanWatchAt = mcu.ticks() + SCAN_WATCH_MS
    record("发起扫描")
    setStatus("开始扫描 发现0 保留0")
    sys.taskInit(function()
        local ok, rc = nbdash.scan(15000)
        if not ok then
            scanBusy = false
            scanWatchAt = nil
            record("扫描启动失败 rc=" .. tostring(rc))
            setStatus("扫描启动失败, 请重试")
        end
    end)
    return true, "已开始扫描"
end

-- 扫描看门狗检查(由 30ms 循环定时器 uiRefreshTick 调用)
--   BLE 扫描期间大量 scan 事件会挤占 msgbus(256), 若 scan_done 事件被丢弃,
--   scanBusy 会一直为真、网页 /scanRes 永远返回 scanning=true; 到点强制收尾。
local function scanWatchCheck(now)
    if not scanBusy or not scanWatchAt or now < scanWatchAt then
        return
    end
    scanWatchAt = nil
    scanBusy = false
    pcall(nbdash.stop_scan)
    record(string.format("扫描看门狗超时, 发现 %d 台, 保留 %d 台",
        scanStats.seen or 0, #scanResults))
    setStatus(string.format("扫描完成 发现%d 保留%d",
        scanStats.seen or 0, #scanResults))
end

-- 网页 /scanRes: 扫描结果(MAC 转十六进制字符串)
function getScanResults()
    local out = {}
    for i = 1, #scanResults do
        local d = scanResults[i]
        out[#out + 1] = {
            name = d.name,
            rssi = d.rssi,
            mac = toHex(d.mac or "")
        }
    end
    return out
end

------------------------------------------------------------
-- 网页 /setDev: 选定车辆 → 保存并连接(配对时需在车上短按 P 键)
------------------------------------------------------------
function applyDevice(mac, name)
    if type(mac) ~= "string" or #mac ~= 12 or not mac:match("^[%x]+$") then
        return false, "MAC 需为 12 位十六进制"
    end
    local macRaw = hexToMac(mac)
    if not macRaw then
        return false, "MAC 需为 12 位十六进制"
    end
    mac = mac:upper()
    if type(name) ~= "string" or #name == 0 or #name > 64 then
        return false, "名称需为 1-64 个字符"
    end

    -- 新一轮连接: 作废旧看门狗, 清除上次超时状态
    connWatchCancel()
    connTimedOut = false
    -- 网页正在主动配置/配对: 之后手机若再次接入 AP 也不要暂停蓝牙
    webPairing = true
    blePausedByAp = false

    if scanBusy then -- 选定车辆时若还在扫描, 先停掉(connect 本身也会停)
        pcall(nbdash.stop_scan)
        scanBusy = false
        scanWatchAt = nil
    end

    -- 换车作废旧密钥(重新配对); 同一辆车重选则保留
    local oldName = fskv.get(NB_NAME_KEY)
    local savedKey = fskv.get(NB_KEY_KEY)
    local keepKey = (oldName == name) and keyValid(savedKey)
    if not keepKey then
        pcall(fskv.del, NB_KEY_KEY)
    end
    -- 车机 MAC 存 6 字节原始串, 供 nbdash.connect 免扫描直连
    fskv.set(NB_NAME_KEY, name)
    fskv.set(NB_MAC_KEY, macRaw)
    STATUS.BAT_NAME, STATUS.BAT_MAC = name, mac

    record("配置车辆 " .. name .. " " .. mac)
    setStatus("连接 " .. name)
    if not dashVisible() then
        configShow(true) -- 还没进过仪表盘: 引导页保持可见, 状态行实时反映进度
    end

    -- 同一辆车保留旧密钥时, 需要把密钥写回 nbdash 内存凭证
    if keepKey then
        nbdash.cred(name, savedKey)
    end
    local ok, rc = nbdash.connect(name, macRaw)
    if ok and keepKey then
        -- 兜底: 若 connect 才触发 nbdash 首次初始化, 凭证会被清空, 这里重新写入
        nbdash.cred(name, savedKey)
    end
    if not ok then
        webPairing = false
        record("连接启动失败 rc=" .. tostring(rc))
        setStatus("连接启动失败, 请重试", errColor())
        connWanted = false
        connWatchCancel()
        return false, "连接启动失败"
    end
    -- 车辆 key 已保存但可能不在范围内: 20s 未建链则停 BLE 让出射频
    failCount = 0
    connWanted = true
    connWatchArm()
    return true, "已开始连接, 配对时请在车上短按 P 键"
end

------------------------------------------------------------
-- 网页 /cls: 清除已配对车辆, 回到首次配置引导
------------------------------------------------------------
function clearDevice()
    pcall(fskv.del, NB_NAME_KEY)
    pcall(fskv.del, NB_MAC_KEY)
    pcall(fskv.del, NB_KEY_KEY)
    STATUS.BAT_NAME, STATUS.BAT_MAC = "", ""
    stopConnBle()
    connTimedOut = false
    webPairing = false
    blePausedByAp = false
    record("清除已配对车辆")
    dashClear("未配置")
    configShow(true)
    setStatus("等待配置")
    return true
end

------------------------------------------------------------
-- nbdash 事件注册 + 启动决策
------------------------------------------------------------
sys.taskInit(function()
    --------------------------------------------------------
    -- 手机接入/离开 AP(固件 sys_pub 事件):
    --   接入瞬间若蓝牙还在扫描/重试(车辆不在范围), 立即停 BLE,
    --   把 2.4G 射频窗口让给 DHCP 和 HTTP, 避免手机拿不到 IP 后超时断开;
    --   手机离开 AP 后延迟恢复蓝牙重试。
    --------------------------------------------------------
    sys.subscribe("WLAN_AP_CONNECTED", safeSub("WLAN_AP_CONNECTED", function()
        apClientUp = true
        apResumeAt = nil
        if webPairing then
            return -- 网页主动配对中, 不能停蓝牙
        end
        if connWanted and not nbdash.connected() then
            blePausedByAp = true
            connWanted = false
            connWatchCancel()
            connTimedOut = false
            pcall(nbdash.stop)
            record("手机已接入AP, 暂停蓝牙让出射频")
            setStatus("手机已接入, 蓝牙已暂停")
        end
    end))

    sys.subscribe("WLAN_AP_STA_IP_READY", safeSub("WLAN_AP_STA_IP_READY", function(_, ip)
        record("手机已获取IP " .. tostring(ip))
    end))

    sys.subscribe("WLAN_AP_DISCONNECTED", safeSub("WLAN_AP_DISCONNECTED", function()
        apClientUp = false
        if blePausedByAp then
            -- 给手机重连/DHCP 收尾留 1.5s；不再用 sys.taskInit+sys.wait，
            -- 由刷新循环按 apResumeAt 截止时刻触发(避免一次性唤醒消息丢失)。
            apResumeAt = mcu.ticks() + 1500
        end
    end))

    -- 扫描结果(含名称/RSSI/MAC)
    nbOn("scan", function(name, rssi, mac)
        if not scanBusy then
            return -- 忽略非扫描期间(如启动预初始化空扫描)的事件
        end
        addDevice(name, rssi, mac)
        -- 每个广播事件都刷 LVGL 会拖慢 msgbus 消费、挤掉 HTTP 回调消息,
        -- 状态字最多每 800ms 更新一次; 网页 /scanRes 仍能拿到实时计数
        local now = mcu.ticks()
        if now - lastScanStatusAt >= 800 then
            lastScanStatusAt = now
            setStatus(string.format("扫描中 发现%d 保留%d", scanStats.seen, #scanResults))
        end
    end)

    nbOn("scan_done", function()
        if not scanBusy then
            return -- 忽略预初始化空扫描迟到的 scan_done
        end
        scanBusy = false
        scanWatchAt = nil
        record(string.format("扫描结束, 发现 %d 台, 保留 %d 台",
            scanStats.seen or 0, #scanResults))
        setStatus(string.format("扫描完成 发现%d 保留%d",
            scanStats.seen or 0, #scanResults))
    end)

    nbOn("connected", function(mtu)
        -- 已建立 BLE 链路: 撤销"未找到车辆"超时看门狗
        connWatchCancel()
        if connTimedOut then
            -- 极端竞态: 超时停止后链路才连上, 保持已停止状态
            pcall(nbdash.stop)
            record("超时停止后迟到的连接, 已忽略 MTU=" .. tostring(mtu))
            return
        end
        record("已连接 MTU=" .. mtu)
        if not keyValid(fskv.get(NB_KEY_KEY)) then
            setStatus("已连接, 发起配对")
            nbdash.pair() -- 首次配置: 走 0x5C 配对(需按 P 键)
        else
            setStatus("已连接, 认证中")
        end
    end)

    nbOn("pair_ready", function()
        record("车机就绪, 等待 P 键")
        setStatus("请短按车上的 P 键")
    end)

    nbOn("pair_done", function(key)
        record(string.format("配对成功 key=%dB", #key))
        fskv.set(NB_NAME_KEY, nbdash.target() or STATUS.BAT_NAME)
        fskv.set(NB_KEY_KEY, key)
        local peer = nbdash.peer()
        if peer then
            fskv.set(NB_MAC_KEY, peer)
            STATUS.BAT_MAC = toHex(peer)
        end
        setStatus("配对成功, 重新认证…")
        -- 配对成功即已有 key: 重新认证阶段也按 20s 看门狗保护
        connTimedOut = false
        connWanted = true
        connWatchArm()
    end)

    nbOn("pair_fail", function(reason)
        record("配对失败 " .. tostring(reason))
        webPairing = false
        stopConnBle()
        connTimedOut = false
        setStatus("配对失败, 请按 P 键后重试")
        if not dashVisible() then
            configShow(true)
        end
    end)

    nbOn("ready", function()
        failCount = 0
        webPairing = false
        connWatchCancel()
        connTimedOut = false
        record("认证通过")
        setStatus("在线")
        configShow(false)
        dashShow(true)
    end)

    nbOn("disconnected", function(reason)
        if connTimedOut or not connWanted then
            -- 显式停止(清除/配对失败/超时)后的迟到断链事件: 不改写 UI
            record("断链 0x" .. string.format("%02X", reason) .. " (已停止, 忽略)")
            return
        end
        record("断链 0x" .. string.format("%02X", reason))
        setStatus("断开, 自动重连")
        dashClear("离线, 自动重连中…")
        if not dashVisible() then
            configShow(true) -- 还没进过仪表盘: 回引导页显示进度
        end
        -- 断链后车辆离开范围: 20s 内若重连不上, 同样停止 BLE 重试释放射频
        if hasCred() then
            connWatchArm()
        end
    end)

    -- 会话失败: 清读数 + 状态; 连续多次失败退回配置引导(避免无限重试)
    nbOn("fail", function(reason)
        failCount = failCount + 1
        log.warn("nbdash", "会话失败", reason)
        record("会话失败 " .. tostring(reason))
        dashClear("会话失败, 重连中…")
        if failCount >= 5 then
            failCount = 0
            stopConnBle()
            connTimedOut = false
            webPairing = false
            setStatus("多次失败, 请重新配置", errColor())
            configShow(true)
        else
            setStatus("会话失败, 自动重连")
        end
    end)

    nbOn("state", function(st, msg)
        record("状态 " .. (STATE_NAMES[st] or st) .. " " .. tostring(msg))
    end)

    nbOn("read", function(board, reg, payload)
        record(string.format("raw %02X/%02X %s", board, reg,
            payload and payload:toHex() or ""))
    end)

    --------------------------------------------------------
    -- 启动: 有凭证直连仪表盘; 否则显示首次配置引导
    --------------------------------------------------------
    local name = fskv.get(NB_NAME_KEY)
    local key = fskv.get(NB_KEY_KEY)
    local mac = fskv.get(NB_MAC_KEY)

    if type(name) ~= "string" or #name == 0 then
        name = nil
    end
    if not keyValid(key) then
        if key ~= nil then
            log.warn("nbdash", "本地 key 长度异常, 已丢弃 len=" .. tostring(#key))
            pcall(fskv.del, NB_KEY_KEY)
        end
        key = nil
    end

    if name and key then
        local macRaw = normMac(mac)
        STATUS.BAT_NAME, STATUS.BAT_MAC = name, macRaw and toHex(macRaw) or ""
        log.info("nbdash", "日常模式", name, "key=" .. #key .. "B")
        -- 关键: nbdash 首次 API 调用会初始化会话并清空内存凭证
        -- (nb_session_init memset), 若先 cred() 再 connect(), key 会被抹掉,
        -- 连接后报"本地无密钥, 等待发起配对"。这里先用一次极短空扫描完成初始化,
        -- 再写入凭证, 最后发起连接。
        nbdash.scan(1)
        nbdash.cred(name, key)
        dashShow(true)
        configShow(false)
        setStatus("连接 " .. name)
        local okc = nbdash.connect(name, macRaw)
        nbdash.cred(name, key) -- 兜底: 确保凭证(含 key)最终生效
        if okc ~= false then
            -- 日常模式已存 key: 车辆不在范围内时 20s 后停止 BLE 重试让出射频
            connTimedOut = false
            connWanted = true
            connWatchArm()
        else
            connWanted = false
            setStatus("连接启动失败", errColor())
        end
    else
        log.info("nbdash", "首次使用: 手机连 AP 配置")
        dashShow(false)
        configShow(true)
        setStatus("等待手机配置")
        record("无配对凭证, 等待网页配置")
    end
    setBL(100)
end)

------------------------------------------------------------
-- 刷新循环
--   动效侧: 30ms 一帧(车速/功率/电量缓动 + 粒子 + 闪烁)
--   数据侧: 每 5 帧(约 150ms)取一次 nbdash 快照, 只写目标值
--
--   ⚠ 必须用 sys.timerLoopStart 循环定时器，不能用
--   sys.taskInit + while true do sys.wait(30) end：
--   LuatOS 的 msgbus 队列(256)满时 luat_timer_callback 会静默丢弃
--   一次性定时器消息，而 sys.wait 只挂一个一次性定时器 —— 消息一丢，
--   这个任务就永久挂起（Lua 还在跑、看门狗还在喂，但画面永远停在当前帧）。
--   循环定时器每 30ms 重新投递消息，丢一帧下一帧自动续上。
--   连接看门狗、手机离开 AP 后恢复蓝牙等延时动作也统一放到这里按
--   截止时刻检查，不再依赖 sys.wait 的一次性唤醒。
------------------------------------------------------------
local refreshFrame = 0
local refreshLogTick = 0
local refreshT0 = nil
local refreshErrCnt = 0
local watchFrame = 0          -- 看门狗降频: 每 8 帧(约 240ms)检查一次, 18s/20s/1.5s 超时足够
local WATCH_EVERY = 8
local TELEMETRY_LOG_TICKS = 400 -- 遥测快照串口日志间隔: 400×150ms ≈ 60s(原 100≈15s)

-- 刷新体独立成函数: pcall 直接引用函数, 不再每 30ms 新建一个闭包
local function refreshTickOnce()
    local now = mcu.ticks()

    -- 延时动作降频检查(约 240ms 一次): 扫描/连接超时看门狗 / 手机离开 AP 后恢复蓝牙
    watchFrame = watchFrame + 1
    if watchFrame >= WATCH_EVERY then
        watchFrame = 0
        scanWatchCheck(now)
        connWatchCheck(now)
        if apResumeAt and now >= apResumeAt then
            apResumeAt = nil
            if not apClientUp then
                resumeBleAfterAp()
            end
        end
    end

    local dt
    if refreshT0 == nil then
        dt = 0.033 -- 第一帧
    else
        dt = (now - refreshT0) / 1000
        if dt <= 0 or dt > 0.3 then
            dt = 0.033 -- 卡顿/时间跳变保护
        end
    end
    refreshT0 = now
    uiTick(dt)

    refreshFrame = refreshFrame + 1
    if refreshFrame >= 5 then
        refreshFrame = 0
        if dashVisible() and nbdash.connected()
            and nbdash.state() == nbdash.STATE_READY then
            local info = nbdash.info()
            if info then
                updateDash(info)
                refreshLogTick = refreshLogTick + 1
                -- 遥测快照日志降频(原每 3s 一次 json.encode + 串口输出; 现约 60s 一次)
                if refreshLogTick >= TELEMETRY_LOG_TICKS then
                    refreshLogTick = 0
                    log.info("nbdash", "telemetry", json.encode(info))
                end
            end
        end
    end
end

local function uiRefreshTick()
    local ok, err = pcall(refreshTickOnce)
    if not ok then
        refreshErrCnt = refreshErrCnt + 1
        if refreshErrCnt == 1 or refreshErrCnt % 50 == 0 then
            log.error("nbdash", "刷新循环异常(已忽略, 继续运行)", tostring(err), "次数", refreshErrCnt)
        end
    end
end

-- 循环定时器: 每次到期重新入队，msgbus 丢帧也能自动续上
sys.timerLoopStart(uiRefreshTick, 30)

-- AP + HTTP 配置服务(必须放在 main 的函数定义之后: 回调里要用到它们)
require "wlanfuc"

-- 启动系统主循环
sys.run()
