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

sys.taskInit(function()
    staLabel = lvgl.label_create(lvgl.scr_act(), nil)
    lvgl.label_set_text(staLabel, "等待配对")
    lvgl.obj_align(staLabel, nil, lvgl.ALIGN_CENTER, 0, 0)

    local fskv_ok, err = pcall(function()
        fskv.init()
    end)

    nbdash.on("found", function(name)
        log.info("nbdash", "发现车机", name)
        lvgl.label_set_text(staLabel, "发现设备:" .. name)
        -- 广播名是密钥派生材料，配对后必须原样保存！
    end)

    nbdash.on("connected", function(mtu)
        log.info("nbdash", "已连接 MTU=" .. mtu .. "，发起配对")
        lvgl.label_set_text(staLabel, "发起配对")
        nbdash.pair()
    end)

    nbdash.on("pair_ready", function()
        log.info("nbdash", "请短按车上的 P 键完成配对")
        lvgl.label_set_text(staLabel, "请短按车上的 P 键完成配对")
    end)

    nbdash.on("pair_done", function(key)
        -- key: 32 字节新密钥（原始字节串）
        log.info("nbdash", "配对成功，密钥=" .. (key:toHex()))
        fskv.set("nb_name", nbdash.target())
        fskv.set("nb_key", key)
        fskv.set("nb_mac", nbdash.peer())
        lvgl.label_set_text(staLabel, "配对OK" .. (key:toHex()))
    end)

    nbdash.on("pair_fail", function(reason)
        log.warn("nbdash", "配对失败", reason)
        lvgl.label_set_text(staLabel, "配对失败:" .. reason)
    end)

    -- 开始自动发现+连接
    nbdash.start()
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
                lvgl.label_set_text(infoLabel, "已连接:" .. json.encode(info))
            end
        end
        sys.wait(500)
    end
end)

-- 启动系统主循环
sys.run()
