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
--     GET /theme                → 当前配色 + 自定义图片信息
--     POST /theme               → 应用配色(body: JSON {bg:"0b1015",...} 或 {reset:1})
--     POST /upload?type=car|bg  → 上传 PNG 图片(车模/背景); reset=1 恢复默认
--     GET /img?type=car|bg[&off=N] → 当前生效图片预览(分块 JSON + base64)
--        返回 { code=1, total=总字节, off=本块偏移, next=下一块偏移, data=base64 }
--        必须分块: LUATOS_NG 的 httpsrv 把 Lua 响应体一次性 tcp_write, 超过发送缓冲
--        (几 KB) 的整张 PNG 会发送失败, 手机端表现为"图片加载失败"
--   注: startScan/getScanResults/applyDevice/clearDevice/hasCred 都由 main.lua 提供;
--       主题/图片的校验与落盘(根目录 /ui_theme.json /ui_images.json)由 ui.lua 提供
------------------------------------------------------------
local AP_PASS_KEY = "ap_pass" -- AP 口令持久化 key
local INDEX_PATH = "/luadb/index.html"
local AP_URL = "http://192.168.4.1/"

------------------------------------------------------------
-- AP 口令: 随机生成 + 持久化(16 位, 58 字符表, 无易混字符)
------------------------------------------------------------
local PW_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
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
    if ok and type(v) == "string" and #v >= 8 and #v <= 63 then 
        log.info("wlan", "已读出 AP 口令")
        return v
    end
    local p = randomString(PW_LEN)
    pcall(fskv.set, AP_PASS_KEY, p)
    log.info("wlan", "已生成新的 AP 口令")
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

-- 查询串解析: "type=car&reset=1" → { type = "car", reset = "1" }
local function parseQuery(q)
    local out = {}
    if type(q) ~= "string" or q == "" then
        return out
    end
    for k, v in string.gmatch(q, "([^&=]+)=([^&]*)") do
        out[urlDecode(k)] = urlDecode(v)
    end
    return out
end

local function jsonRes(t)
    return 200, { ["Content-Type"] = "application/json; charset=utf-8" }, json.encode(t)
end

-- 图片预览分块大小(原始字节): 768B → base64 1024 字符, 整包 JSON ~1.1KB,
-- 保证单次 tcp_write 一定能塞进 lwIP 发送缓冲(否则响应体被截断/发送失败)
local IMG_CHUNK = 768
local B64_MAP = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- 二进制串 → base64(按块处理, 不依赖第三方库)
local function b64encode(s)
    local out, n = {}, #s
    local i = 1
    while i <= n do
        local a, b, c = s:byte(i, i + 2)
        out[#out + 1] = B64_MAP:sub(math.floor(a / 4) + 1, math.floor(a / 4) + 1)
        local x = (a % 4) * 16 + math.floor((b or 0) / 16)
        out[#out + 1] = B64_MAP:sub(x + 1, x + 1)
        if b then
            local y = (b % 16) * 4 + math.floor((c or 0) / 64)
            out[#out + 1] = B64_MAP:sub(y + 1, y + 1)
        else
            out[#out + 1] = "="
        end
        if c then
            out[#out + 1] = B64_MAP:sub((c % 64) + 1, (c % 64) + 1)
        else
            out[#out + 1] = "="
        end
        i = i + 3
    end
    return table.concat(out)
end

-- 读取文件某一段并返回 (数据, 总大小); 优先 io.open 定点读(省内存), 失败退回整读
local function readFileChunk(path, off, len)
    if io and io.open then
        local ok, f = pcall(io.open, path, "rb")
        if ok and f then
            local ok2, data, total = pcall(function()
                local sz = f:seek("end")
                if type(sz) ~= "number" then
                    return nil, nil
                end
                if off >= sz then
                    return "", sz
                end
                f:seek("set", off)
                local d = f:read(math.min(len, sz - off))
                return d or "", sz
            end)
            pcall(function() f:close() end)
            if ok2 and type(total) == "number" then
                if off >= total then
                    return nil, total
                end
                return data, total
            end
        end
    end
    if io and io.readFile then
        local ok, all = pcall(io.readFile, path)
        if ok and type(all) == "string" and #all > 0 then
            if off >= #all then
                return nil, #all
            end
            return all:sub(off + 1, off + len), #all
        end
    end
    return nil, nil
end

------------------------------------------------------------
-- 请求处理
------------------------------------------------------------
local function srv(fd, method, uri, headers, body)
    if uri == "/favicon.ico" then
        return 204, {}, ""
    end

    local reqPath, query = tostring(uri):match("^([^?]*)%??(.*)$")
    reqPath = reqPath or tostring(uri)
    query = query or ""
    local pathArr = split(reqPath, "/")
    local cmd = pathArr[2]
    if cmd == nil then
        return jsonRes({ code = 0, msg = "参数错误" })
    end

    -- 页面每秒轮询 /info, 不写日志(免得刷爆事件历史); /img 预览同理不刷屏
    if cmd ~= "info" and cmd ~= "img" then
        log.info("SRV", method, reqPath, #(body or ""))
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
        return jsonRes({
            code = 1, msg = "ok",
            data = getScanResults(),
            scanning = scanBusy and true or false,
            scanned = (scanStats and scanStats.seen) or 0,
            kept = #scanResults
        })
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
    elseif cmd == "theme" then
        if method == "POST" then
            if type(body) ~= "string" or #body == 0 then
                return jsonRes({ code = 0, msg = "缺少配色数据" })
            end
            if #body > 4096 then
                return jsonRes({ code = 0, msg = "配色数据过大" })
            end
            local okj, j = pcall(json.decode, body)
            if not okj or type(j) ~= "table" then
                return jsonRes({ code = 0, msg = "配色 JSON 格式错误" })
            end
            local ok, msg
            if j.reset then
                ok, msg = uiThemeReset()
            else
                ok, msg = uiThemeApply(j)
            end
            if not ok then
                return jsonRes({ code = 0, msg = msg or "应用失败" })
            end
            record(string.format("配色更新: %s", tostring(msg)))
            return jsonRes({
                code = 1, msg = msg or "已应用",
                data = uiThemeGet(), images = uiImageInfo()
            })
        end
        return jsonRes({ code = 1, msg = "ok", data = uiThemeGet(), images = uiImageInfo() })
    elseif cmd == "upload" then
        if method ~= "POST" then
            return jsonRes({ code = 0, msg = "请使用 POST 上传" })
        end
        local q = parseQuery(query)
        local kind = q.type
        if kind ~= "car" and kind ~= "bg" then
            return jsonRes({ code = 0, msg = "type 需为 car 或 bg" })
        end
        if q.reset == "1" or q.reset == "true" then
            local ok, msg = uiImageReset(kind)
            if ok then
                record(string.format("恢复默认%s图片", kind == "car" and "车辆" or "背景"))
            end
            return jsonRes({ code = ok and 1 or 0, msg = msg or "", images = uiImageInfo() })
        end
        local ok, msg = uiImageSave(kind, body)
        if not ok then
            return jsonRes({ code = 0, msg = msg or "保存失败" })
        end
        record(string.format("上传%s图片 %dB", kind == "car" and "车辆" or "背景", #(body or "")))
        return jsonRes({
            code = 1, msg = "已上传并生效",
            data = { kind = kind, size = #body, path = msg },
            images = uiImageInfo()
        })
    elseif cmd == "img" then
        -- 分块返回图片: 整张 PNG 远超 httpsrv 单次响应体上限, 必须切块供网页拼装
        local q = parseQuery(query)
        local p = uiImagePath(q.type)
        if not p then
            return jsonRes({ code = 0, msg = "暂无图片" })
        end
        local off = tonumber(q.off) or 0
        if off < 0 then
            off = 0
        end
        off = math.floor(off)
        local chunk, total = readFileChunk(p, off, IMG_CHUNK)
        if not total or total <= 0 then
            return jsonRes({ code = 0, msg = "读取图片失败" })
        end
        chunk = chunk or ""
        local nextOff = off + #chunk
        local res = {
            code = 1,
            total = total,
            off = off,
            next = nextOff,
            done = nextOff >= total,
            data = chunk ~= "" and b64encode(chunk) or ""
        }
        return 200, {
            ["Content-Type"] = "application/json; charset=utf-8",
            ["Cache-Control"] = "no-store, max-age=0"
        }, json.encode(res)
    end

    return jsonRes({ code = 0, msg = "未知操作: " .. tostring(cmd) })
end

------------------------------------------------------------
-- 启动 AP + HTTP 服务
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
