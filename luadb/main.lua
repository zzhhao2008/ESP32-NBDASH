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

local NB_NAME_KEY = "nb_name"  -- 车机广播名(0x5B 密钥派生材料, 配对后不可改)
local NB_KEY_KEY  = "nb_key"   -- 32 字节配对密钥(原始字节串)
local NB_MAC_KEY  = "nb_mac"   -- 车机 BLE MAC(可选, 免扫描直连)

-- 需要重新配对时: fskv.del(NB_KEY_KEY) 后重启, 或调用 startPairing()
local function startPairing()
    nbdash.start() -- 不带参数 = 自动发现
end

sys.taskInit(function()
    staLabel = lvgl.label_create(lvgl.scr_act(), nil)
    lvgl.label_set_text(staLabel, "启动中")
    lvgl.obj_align(staLabel, nil, lvgl.ALIGN_CENTER, 0, 0)

    local fskv_ok, err = pcall(function()
        fskv.init()
    end)

    ------------------------------------------------------------
    -- 事件注册
    ------------------------------------------------------------

    -- 自动发现模式发现候选车机(定点模式不触发)
    nbdash.on("found", function(name)
        log.info("nbdash", "发现车机", name)
        lvgl.label_set_text(staLabel, "发现设备:" .. name)
    end)

    -- 链路就绪(每次重连都会触发; pair() 内部有防重入, 重复调用是空操作)
    nbdash.on("connected", function(mtu)
        log.info("nbdash", "已连接 MTU=" .. mtu)
        -- 仅本地无密钥时才发起配对; 已配对设备走日常认证流程
        if not fskv.get(NB_KEY_KEY) then
            lvgl.label_set_text(staLabel, "发起配对")
            nbdash.pair()
        else
            lvgl.label_set_text(staLabel, "认证中")
        end
    end)

    -- 链路断开(组件带退避自动重连: 2s→3s→…→12s)
    nbdash.on("disconnected", function(reason)
        log.warn("nbdash", "链路断开 reason=" .. string.format("0x%02X", reason))
        lvgl.label_set_text(staLabel, "连接断开, 自动重连")
    end)

    -- 会话失败(组件自动重试; 连续 5 次会熔断停止重连)
    local failCount = 0
    nbdash.on("fail", function(reason)
        failCount = failCount + 1
        log.warn("nbdash", "会话失败", reason)
        lvgl.label_set_text(staLabel, "会话失败:" .. reason)
        -- 与组件熔断同步: 连续 5 次失败后 15 秒自动重启一次
        if failCount >= 5 then
            failCount = 0
            sys.timerStart(function()
                if not nbdash.connected() then
                    local n, k = fskv.get(NB_NAME_KEY), fskv.get(NB_KEY_KEY)
                    if n and k then
                        nbdash.cred(n, k)
                        nbdash.start(n, fskv.get(NB_MAC_KEY))
                        lvgl.label_set_text(staLabel, "重连 " .. n)
                    end
                end
            end, 15000)
        end
    end)

    -- 认证通过即清零失败计数
    nbdash.on("ready", function()
        failCount = 0
        log.info("nbdash", "认证通过")
        lvgl.label_set_text(staLabel, "认证通过")
    end)

    -- 配对: 车机已就绪, 等待按 P 键
    nbdash.on("pair_ready", function()
        log.info("nbdash", "请短按车上的 P 键完成配对")
        lvgl.label_set_text(staLabel, "请短按车上的 P 键完成配对")
    end)

    -- 配对成功: 保存三件套凭证
    nbdash.on("pair_done", function(key)
        -- key: 32 字节新密钥（原始字节串）
        log.info("nbdash", "配对成功，密钥=" .. (key:toHex()))
        fskv.set(NB_NAME_KEY, nbdash.target())
        fskv.set(NB_KEY_KEY, key)
        fskv.set(NB_MAC_KEY, nbdash.peer())
        lvgl.label_set_text(staLabel, "配对OK")
    end)

    nbdash.on("pair_fail", function(reason)
        log.warn("nbdash", "配对失败", reason)
        lvgl.label_set_text(staLabel, "配对失败:" .. reason)
        -- 常见原因:
        --   车辆已配对(需在原App解绑) / 等待P键超时 / 校验失败(勿提前按P)
        -- 车辆已被其它设备配对时, 需先解绑再 fskv.del(NB_KEY_KEY) 重启重配
    end)

    -- 原始寄存器读回包(未使用 raw_read 可忽略)
    nbdash.on("read", function(board, reg, payload)
        log.info("nbdash", string.format("raw board=%02X reg=%02X",
                 board, reg), payload and payload:toHex() or "")
    end)

    ------------------------------------------------------------
    -- 启动: 有凭证走日常连接, 无凭证自动发现+配对
    ------------------------------------------------------------
    local name = fskv.get(NB_NAME_KEY)
    local key  = fskv.get(NB_KEY_KEY)
    local mac  = fskv.get(NB_MAC_KEY)

    if name and key then
        nbdash.cred(name, key)
        nbdash.start(name, mac)  -- mac 为 nil 时退化为定点扫描
        lvgl.label_set_text(staLabel, "连接 " .. name)
        log.info("nbdash", "日常模式: 定点连接", name)
    else
        startPairing()
        log.info("nbdash", "首次使用: 自动发现并配对")
    end
end)

sys.taskInit(function()
    local infoLabel = lvgl.label_create(lvgl.scr_act(), nil)
    lvgl.label_set_text(infoLabel, "等待连接")
    lvgl.obj_align(infoLabel, nil, lvgl.ALIGN_CENTER, 0, 30)
    while 1 do
        if nbdash.connected() and nbdash.state() == nbdash.STATE_READY then
            local info = nbdash.info()
            if info then
                log.info("nbdash", json.encode(info))
                lvgl.label_set_text(infoLabel,
                    ("%.1fkm/h %d%% %.2fV %.1fkm%s"):format(
                        info.speed or 0,
                        info.battery or -1,
                        info.voltage or 0,
                        info.range or 0,
                        info.locked and " [锁]" or ""))
            end
        else
            lvgl.label_set_text(infoLabel, "等待连接")
        end
        sys.wait(500)
    end
end)

-- 启动系统主循环
sys.run()
