------------------------------------------------------------
-- wlanfuc.lua  AP + HTTP 配置服务
--   手机连 AP "DASH_<MAC>" → 浏览器 http://192.168.4.1/ 配置车辆
--   AP 口令: 首次启动随机生成 16 位(剔除 0O1lI 等易混字符), 存 fskv "ap_pass";
--           屏幕以二维码 + 文字给出, 不再用固定弱口令
--   HTTP 接口(JSON):
--     GET /                     → /luadb/index.html(httpsrv 自动静态映射, 这里再兜底读一次)
--     GET /info                 → 状态 + 遥测 + AP 信息
--     GET /startScan            → 异步扫描 15s
--     GET /scanRes              → 扫描结果
--     GET /setDev/<mac>/<name>  → 保存并连接(配对需车上短按 P 键)
--     GET /cls                  → 清除已配对车辆
--     GET /logs                 → 事件历史
--   注: startScan/getScanResults/applyDevice/clearDevice/hasCred 都由 main.lua 提供
------------------------------------------------------------
local AP_PASS_KEY = "ap_pass" -- AP 口令持久化 key
local INDEX_PATH = "/luadb/index.html"
local AP_URL = "http://192.168.4.1/"

------------------------------------------------------------
-- AP 口令: 随机生成 + 持久化(16 位, 58 字符表, 无易混字符)
------------------------------------------------------------
local PW_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
local PW_LEN = 8

local function randomString(n)
    local rnd
    if crypto and crypto.trng then -- 优先真随机字节
        local ok, v = pcall(crypto.trng, n)
        if ok and type(v) == "string" and #v >= n then
            rnd = v
        end
    end
    local out = {}
    for i = 1, n do
        local b
        if rnd then
            b = rnd:byte(i)
        else
            b = math.random(0, 255) -- 退路: 伪随机(至少不是固定口令)
        end
        local idx = b % #PW_ALPHABET + 1
        out[i] = PW_ALPHABET:sub(idx, idx)
    end
    return table.concat(out)
end

local function apPassword()
    local ok, v = pcall(fskv.get, AP_PASS_KEY)
    if ok and type(v) == "string" and #v >= 12 and #v <= 63 then
        return v
    end
    local p = randomString(PW_LEN)
    pcall(fskv.set, AP_PASS_KEY, p)
    log.info("wlan", "已生成新的 AP 口令(16 位)")
    return p
end

local seed = (mcu.ticks() or 0) + 7919
if os and os.time then
    seed = seed + os.time()
end
math.randomseed(seed)

-- 尽量在模块加载时就定下口令: 屏幕引导页可以立刻显示
AP_PASS = apPassword()
AP_SSID = nil -- 由任务内 wlan.getMac() 决定, 就绪后 refreshCfg() 回填

------------------------------------------------------------
-- 工具
------------------------------------------------------------
local function split(input, delimiter)
    input = tostring(input)
    delimiter = tostring(delimiter)
    if (delimiter == "") then
        return false
    end
    local pos, arr = 0, {}
    for st, sp in function()
        return string.find(input, delimiter, pos, true)
    end do
        table.insert(arr, string.sub(input, pos, st - 1))
        pos = sp + 1
    end
    table.insert(arr, string.sub(input, pos))
    return arr
end

-- 名称里可能有空格等, 按 %XX 还原
local function urlDecode(s)
    if type(s) ~= "string" then
        return s
    end
    s = s:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end)
    return (s:gsub("+", " "))
end

-- 静态页: 读一次缓存(httpsrv 对 "/" 有自动静态映射, 这里只是兜底)
local pageCache
local function readPage()
    if pageCache then
        return pageCache
    end
    if io and io.readFile then
        local ok, s = pcall(io.readFile, INDEX_PATH)
        if ok and type(s) == "string" and #s > 0 then
            pageCache = s
            return s
        end
    end
    return nil
end

local function jsonRes(t)
    return 200, { ["Content-Type"] = "application/json; charset=utf-8" }, json.encode(t)
end

------------------------------------------------------------
-- 请求处理
------------------------------------------------------------
local function srv(fd, method, uri, headers, body)
    -- 首页: httpsrv 一般会自动把 "/" 映射到 /luadb/index.html;
    -- 这里再兜底读一次(固件行为不一致时也能出页面)
    if method == "GET" and (uri == "/" or uri == "/index.html") then
        local page = readPage()
        if page then
            return 200, {
                ["Content-Type"] = "text/html; charset=utf-8",
                ["Cache-Control"] = "no-store"
            }, page
        end
        return 200, { ["Content-Type"] = "text/html; charset=utf-8" },
            "<h1>NBDASH</h1><p>index.html 没打包进 luadb, 只能用 API 配置</p>"
    end
    if uri == "/favicon.ico" then
        return 204, {}, ""
    end

    local pathArr = split(uri, "/")
    local cmd = pathArr[2]
    if cmd == nil then
        return jsonRes({ code = 0, msg = "参数错误" })
    end

    -- 页面每秒轮询 /info, 不写日志(免得刷爆事件历史)
    if cmd ~= "info" then
        log.info("SRV", method, uri)
    end

    if cmd == "info" then
        local st = nbdash.state()
        return jsonRes({
            code = 1,
            msg = "ok",
            data = {
                ssid = AP_SSID or "",
                pass = AP_PASS or "",
                url = AP_URL,
                MAC = STATUS.MAC or "",
                name = STATUS.BAT_NAME or "",
                mac = STATUS.BAT_MAC or "",
                sta = STATUS.STA or "",
                state = st,
                stateName = stateName(),
                connected = nbdash.connected() and true or false,
                ready = (st == nbdash.STATE_READY),
                paired = hasCred(),
                info = nbdash.info()
            }
        })
    elseif cmd == "startScan" then
        local ok, msg = startScan()
        return jsonRes({ code = ok and 1 or 0, msg = msg or "" })
    elseif cmd == "scanRes" then
        return jsonRes({ code = 1, msg = "ok", data = getScanResults() })
    elseif cmd == "setDev" then
        local mac = urlDecode(pathArr[3])
        local name = urlDecode(pathArr[4])
        local ok, msg = applyDevice(mac, name)
        return jsonRes({ code = ok and 1 or 0, msg = msg or "" })
    elseif cmd == "cls" then
        clearDevice()
        return jsonRes({ code = 1, msg = "已清除, 请在扫描页重新选择车辆" })
    elseif cmd == "logs" then
        return jsonRes({ code = 1, msg = "ok", data = hist })
    end

    return jsonRes({ code = 0, msg = "未知操作: " .. tostring(cmd) })
end

------------------------------------------------------------
-- 启动 AP + HTTP 服务
--   就是 BYD 版那套最简写法: init → setMode(AP) → createAP → httpsrv.start
--   (httpsrv 第三个"网络适配器"参数可省, 默认走平台协议栈;
--    静态页由 httpsrv 自己把 "/" 映射到 /luadb/index.html)
--   只多了两样: 打印两个调用的返回值 + start 失败时重试(便于定位"拒绝连接")
------------------------------------------------------------
sys.taskInit(function()
    wlan.init()
    local mac = wlan.getMac() or ""
    STATUS.MAC = mac
    AP_SSID = "DASH_" .. string.sub(mac, -4)
    wlan.hostname(AP_SSID)
    log.info("wlan", "MAC", mac, "AP", AP_SSID)

    wlan.setMode(wlan.AP)
    local ok = wlan.createAP(AP_SSID, AP_PASS)
    log.info("wlan", "createAP", ok, AP_SSID)

    sys.wait(500)

    -- AP 信息就绪: 回填屏幕引导页的 SSID / 密钥 / 二维码
    pcall(refreshCfg)

    -- 两行诊断: AP 网卡地址 + 剩余内存(端口起不来常见就这两条原因)
    if socket and socket.localIP then
        log.info("wlan", "AP IP", socket.localIP(socket.LWIP_AP))
    end
    if rtos and rtos.meminfo then
        pcall(function()
            local m, l = rtos.meminfo(), rtos.meminfo("lua")
            log.info("wlan", "mem sys", m and (m.used .. "/" .. m.total) or "?",
                "lua", l and (l.used .. "/" .. l.total) or "?")
        end)
    end

    -- httpsrv 起不来就再试几次(端口没监听 = 手机报"拒绝连接")
    local ret
    for i = 1, 5 do
        ok, ret = pcall(httpsrv.start, 80, srv)
        log.info("wlan", "httpsrv.start", ok, ret, "try", i)
        if ok and ret ~= false then
            break
        end
        sys.wait(1000)
    end

    if ok and ret ~= false then
        setStatus("等待手机配置")
        log.info("wlan", "配置页就绪 http://192.168.4.1/")
    else
        setStatus("配置服务启动失败")
        log.error("wlan", "httpsrv 启动失败, 手机将无法打开配置页")
    end
end)
