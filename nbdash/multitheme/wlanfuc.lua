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
--     GET /themes               → 多主题列表 + 当前主题 + 预览状态
--     POST /setTheme?id=xxx     → 热切换主题并保存到 fskv(下次开机仍生效)
--     POST /previewTheme?id=xxx[&sec=N] → 一键预览主题(虚拟遥测演示, id=stop 停止)
--     POST /upload?type=car|bg  → 上传 PNG 图片(车模/背景); reset=1 恢复默认
--     GET /img?type=car|bg[&off=N] → 当前生效图片预览(分块 JSON + base64)
--        返回 { code=1, total=总字节, off=本块偏移, next=下一块偏移, data=base64 }
--        必须分块: LUATOS_NG 的 httpsrv 把 Lua 响应体一次性 tcp_write, 超过发送缓冲
--        (几 KB) 的整张 PNG 会发送失败, 手机端表现为"图片加载失败"
--   OTA 升级接口(手机浏览器上传 update.ota, MD5 校验后重命名为 /update.bin 并重启):
--        LUATOS_NG 的 httpsrv 会把整个请求体读入内存且上限 512KB, 所以固件按 16KB 分块上传
--     GET  /ota                       → 版本号/上传进度/可用存储
--     POST /ota/start?size=N&md5=HEX  → 建立上传会话(删除旧临时文件 /update.ota)
--     POST /ota/chunk?off=N           → 顺序追加分片(off 必须等于设备已收字节数)
--     POST /ota/finish                → 校验大小与 MD5 → rename /update.bin → 自动重启
--     POST /ota/abort                 → 取消并清理临时文件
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

-- 图片预览分块大小(原始字节): 3072B → base64 4096 字符, 整包 JSON ~4.2KB,
-- 加上状态行/响应头共 ~4.3KB, 仍小于 lwIP TCP_SND_BUF(5760B), 单次 tcp_write 可容纳;
-- 比旧 768B 块请求数减少 4 倍, 大幅加快车辆/背景图片加载
local IMG_CHUNK = 3072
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
-- OTA 升级: 分块上传 update.ota → MD5 校验 → rename 为 /update.bin → 自动重启
--   临时文件 /update.ota; 重启后由固件 luat_ota 检查 /update.bin 并刷写
------------------------------------------------------------
local OTA_TMP = "/update.ota"
local OTA_BIN = "/update.bin"
local OTA_CHUNK = 16 * 1024        -- 推荐分片大小(远小于 httpsrv 512KB body 上限)
local OTA_MAX_REQ = 128 * 1024     -- 单次分片最大长度(防异常请求占内存)
local OTA_MIN_SIZE = 1024          -- 固件不可能小于 1KB
local OTA_MAX_SIZE = 8 * 1024 * 1024
local OTA_SPACE_MARGIN = 64 * 1024 -- 文件系统预留余量(元数据/对齐)

-- 全局只允许一个上传会话(GET /ota 用于网页恢复进度)
local otaState = {
    active = false,
    fh = nil,
    total = 0,
    recv = 0,
    md5 = "",
    rebooting = false
}

local function otaCloseFile()
    if otaState.fh then
        pcall(function()
            otaState.fh:close()
        end)
        otaState.fh = nil
    end
end

local function otaReset(removeTmp)
    otaCloseFile()
    otaState.active = false
    otaState.total = 0
    otaState.recv = 0
    otaState.md5 = ""
    if removeTmp then
        pcall(os.remove, OTA_TMP)
    end
end

-- 文件系统剩余字节(拿不到返回 nil, 不阻断上传)
local function otaFreeBytes()
    if not (fs and fs.fsstat) then
        return nil
    end
    local ok, success, total, used, block = pcall(fs.fsstat, "/")
    if not ok or not success then
        return nil
    end
    total, used, block = tonumber(total), tonumber(used), tonumber(block)
    if not total or not used or not block or total <= 0 or block <= 0 then
        return nil
    end
    local free = (total - used) * block
    if free < 0 then
        free = 0
    end
    return free
end

local function otaFileSize(path)
    if io and io.fileSize then
        local ok, n = pcall(io.fileSize, path)
        if ok then
            return tonumber(n)
        end
    end
    if fs and fs.fsize then
        local ok, n = pcall(fs.fsize, path)
        if ok then
            return tonumber(n)
        end
    end
    return 0
end

local function otaFileExists(path)
    if io and io.exists then
        local ok, v = pcall(io.exists, path)
        if ok then
            return v and true or false
        end
    end
    if fs and fs.fsize then
        local ok, n = pcall(fs.fsize, path)
        if ok then
            return (tonumber(n) or 0) > 0
        end
    end
    return false
end

local function otaNormMd5(s)
    if type(s) ~= "string" then
        return nil
    end
    s = s:match("^%s*(.-)%s*$") or s
    if #s ~= 32 or s:match("[^0-9a-fA-F]") then
        return nil
    end
    return string.lower(s)
end

local function otaMd5File(path)
    if not (crypto and crypto.md_file) then
        return nil, "固件不支持 crypto.md_file"
    end
    local ok, v = pcall(crypto.md_file, "MD5", path)
    if not ok or type(v) ~= "string" or #v ~= 32 then
        return nil, "MD5 计算失败"
    end
    return string.lower(v)
end

local function otaStatus()
    local free = otaFreeBytes()
    return {
        version = tostring(VERSION or ""),
        active = otaState.active and true or false,
        recv = otaState.recv,
        total = otaState.total,
        md5 = otaState.md5,
        rebooting = otaState.rebooting and true or false,
        chunk = OTA_CHUNK,
        maxSize = OTA_MAX_SIZE,
        free = free,
        hasUpdate = otaFileExists(OTA_BIN)
    }
end

local function otaStart(q)
    if otaState.rebooting then
        return jsonRes({ code = 0, msg = "设备正在重启升级, 请稍候" })
    end
    local size = tonumber(q.size)
    if not size or size ~= math.floor(size) then
        return jsonRes({ code = 0, msg = "size 参数无效" })
    end
    size = math.floor(size)
    if size < OTA_MIN_SIZE then
        return jsonRes({ code = 0, msg = "固件文件过小(" .. tostring(size) .. "B)" })
    end
    if size > OTA_MAX_SIZE then
        return jsonRes({ code = 0, msg = string.format("固件过大(上限 %dKB)", math.floor(OTA_MAX_SIZE / 1024)) })
    end
    local md5 = otaNormMd5(q.md5)
    if not md5 then
        return jsonRes({ code = 0, msg = "md5 需为 32 位十六进制" })
    end
    if not (io and io.open) then
        return jsonRes({ code = 0, msg = "文件系统不可用" })
    end

    otaReset(true) -- 清掉上一轮残留会话与临时文件
    local free = otaFreeBytes()
    if free and size + OTA_SPACE_MARGIN > free then
        return jsonRes({
            code = 0,
            msg = string.format("存储空间不足(需要 %dKB, 可用 %dKB)", math.floor((size + 1023) / 1024), math.floor(free / 1024))
        })
    end
    local ok, fh = pcall(io.open, OTA_TMP, "wb")
    if not ok or not fh then
        log.error("ota", "open tmp fail", tostring(fh))
        return jsonRes({ code = 0, msg = "无法创建临时文件" })
    end
    otaState.active = true
    otaState.fh = fh
    otaState.total = size
    otaState.recv = 0
    otaState.md5 = md5
    record(string.format("OTA 开始上传 %dB md5=%s", size, md5))
    log.info("ota", "start", size, md5)
    return jsonRes({
        code = 1, msg = "开始上传",
        data = { size = size, md5 = md5, chunk = OTA_CHUNK }
    })
end

local function otaChunk(q, body)
    if otaState.rebooting then
        return jsonRes({ code = 0, msg = "设备正在重启升级, 请稍候" })
    end
    if not otaState.active or not otaState.fh then
        return jsonRes({ code = 0, msg = "没有进行中的上传" })
    end
    if type(body) ~= "string" or #body == 0 then
        return jsonRes({ code = 0, msg = "分片数据为空" })
    end
    if #body > OTA_MAX_REQ then
        return jsonRes({ code = 0, msg = string.format("分片过大(上限 %dKB)", math.floor(OTA_MAX_REQ / 1024)) })
    end
    local off = tonumber(q.off)
    if off == nil then
        off = otaState.recv
    end
    off = math.floor(off)
    if off ~= otaState.recv then
        return jsonRes({
            code = 0, msg = "分片偏移不连续",
            recv = otaState.recv, total = otaState.total
        })
    end
    if otaState.recv + #body > otaState.total then
        return jsonRes({ code = 0, msg = "超出声明的固件大小" })
    end
    local okw, r = pcall(function()
        return otaState.fh:write(body)
    end)
    if not okw or not r then
        log.error("ota", "write fail", tostring(r))
        otaReset(true)
        record("OTA 写入失败, 已清理临时文件")
        return jsonRes({ code = 0, msg = "写入失败(存储空间不足?)" })
    end
    otaState.recv = otaState.recv + #body
    return jsonRes({
        code = 1, msg = "ok",
        recv = otaState.recv, total = otaState.total,
        done = otaState.recv >= otaState.total
    })
end

local function otaFinish()
    if otaState.rebooting then
        return jsonRes({ code = 1, msg = "正在重启升级...", data = { reboot = true } })
    end
    if not otaState.active then
        return jsonRes({ code = 0, msg = "没有进行中的上传" })
    end
    local total, expect = otaState.total, otaState.md5
    if otaState.recv ~= total then
        return jsonRes({
            code = 0,
            msg = string.format("数据未接收完整(%d/%dB)", otaState.recv, total),
            recv = otaState.recv, total = total
        })
    end

    otaCloseFile()
    local fsz = otaFileSize(OTA_TMP)
    if fsz ~= total then
        otaReset(true)
        record(string.format("OTA 大小校验失败 %d/%dB", fsz or -1, total))
        return jsonRes({
            code = 0, msg = string.format("文件大小校验失败(%d/%dB)", fsz or -1, total)
        })
    end

    local actual, err = otaMd5File(OTA_TMP)
    if not actual then
        otaReset(true)
        record("OTA 校验失败: " .. tostring(err))
        return jsonRes({ code = 0, msg = err or "MD5 计算失败" })
    end
    if actual ~= expect then
        otaReset(true)
        log.warn("ota", "md5 mismatch", "expect", expect, "actual", actual)
        record(string.format("OTA MD5 校验失败 期望=%s 实际=%s", expect, actual))
        return jsonRes({
            code = 0, msg = "MD5 校验失败",
            data = { expect = expect, actual = actual, size = total }
        })
    end

    -- 校验通过: 替换旧包并重命名为 /update.bin
    pcall(os.remove, OTA_BIN)
    local rok, rerr = pcall(os.rename, OTA_TMP, OTA_BIN)
    if not rok or not otaFileExists(OTA_BIN) then
        log.error("ota", "rename fail", tostring(rerr))
        otaReset(true)
        record("OTA 重命名为 /update.bin 失败")
        return jsonRes({ code = 0, msg = "重命名为 /update.bin 失败" })
    end
    local bsz = otaFileSize(OTA_BIN)
    if bsz ~= total then
        pcall(os.remove, OTA_BIN)
        otaReset(true)
        record("OTA 目标文件大小异常, 已删除")
        return jsonRes({ code = 0, msg = "目标文件大小校验失败" })
    end

    otaReset(false) -- 文件已改名, 仅清理内存状态
    otaState.rebooting = true
    record(string.format("OTA 校验通过, 已写入 /update.bin (%dB), 即将重启", total))
    log.info("ota", "verified", total, actual, "reboot in 1500ms")
    pcall(setStatus, "OTA 升级中, 即将重启")
    sys.taskInit(function()
        sys.wait(1500) -- 留出时间让 HTTP 响应发出
        log.info("ota", "reboot now")
        if rtos and rtos.reboot then
            rtos.reboot()
        end
    end)
    return jsonRes({
        code = 1, msg = "校验通过, 设备即将自动重启",
        data = { size = total, md5 = actual, reboot = true }
    })
end

------------------------------------------------------------
-- 多主题接口: 汇总当前主题/预览状态(供网页「主题」页轮询)
------------------------------------------------------------
local function themeState()
    local current, preview, themes = "", nil, {}
    if type(uiThemeCurrent) == "function" then
        current = uiThemeCurrent() or ""
    end
    if type(uiThemePreviewStatus) == "function" then
        preview = uiThemePreviewStatus()
    end
    if type(uiThemeList) == "function" then
        themes = uiThemeList() or {}
    end
    return { current = current, preview = preview, themes = themes }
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

    -- 页面每秒轮询 /info, 不写日志(免得刷爆事件历史); /img 预览、OTA 分片同理不刷屏
    if cmd ~= "info" and cmd ~= "themes" and cmd ~= "img" and not (cmd == "ota" and pathArr[3] == "chunk") then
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
                theme = (type(uiThemeCurrent) == "function" and uiThemeCurrent()) or "",
                preview = (type(uiThemePreviewStatus) == "function") and uiThemePreviewStatus() or nil,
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
    elseif cmd == "themes" then
        return jsonRes({ code = 1, msg = "ok", data = themeState() })
    elseif cmd == "setTheme" then
        if method ~= "POST" then
            return jsonRes({ code = 0, msg = "请使用 POST 切换主题" })
        end
        local q = parseQuery(query)
        local id = q.id or pathArr[3]
        if type(id) ~= "string" or id == "" then
            return jsonRes({ code = 0, msg = "缺少主题 id" })
        end
        if type(uiThemeSelect) ~= "function" then
            return jsonRes({ code = 0, msg = "当前固件不支持主题切换" })
        end
        local ok, msg = uiThemeSelect(id)
        if not ok then
            return jsonRes({ code = 0, msg = msg or "切换失败" })
        end
        record(string.format("切换主题: %s", tostring(msg)))
        return jsonRes({ code = 1, msg = msg or "已切换", data = themeState() })
    elseif cmd == "previewTheme" then
        if method ~= "POST" then
            return jsonRes({ code = 0, msg = "请使用 POST 预览主题" })
        end
        local q = parseQuery(query)
        local id = q.id or pathArr[3]
        if id == nil or id == "" or id == "stop" then
            local was = false
            if type(uiThemePreviewStop) == "function" then
                was = uiThemePreviewStop() and true or false
            end
            if was then
                record("停止主题预览")
            end
            return jsonRes({
                code = 1, msg = was and "已停止预览" or "当前没有预览",
                data = themeState()
            })
        end
        if type(uiThemePreview) ~= "function" then
            return jsonRes({ code = 0, msg = "当前固件不支持主题预览" })
        end
        local sec = tonumber(q.sec)
        local ok, msg = uiThemePreview(id, sec)
        if not ok then
            return jsonRes({ code = 0, msg = msg or "预览失败" })
        end
        record(string.format("预览主题: %s %s", tostring(id), tostring(msg or "")))
        return jsonRes({ code = 1, msg = msg or "开始预览", data = themeState() })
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
    elseif cmd == "ota" then
        local action = pathArr[3]
        if action == nil or action == "" then
            if method ~= "GET" then
                return jsonRes({ code = 0, msg = "请使用 GET" })
            end
            return jsonRes({ code = 1, msg = "ok", data = otaStatus() })
        end
        if method ~= "POST" then
            return jsonRes({ code = 0, msg = "请使用 POST" })
        end
        local q = parseQuery(query)
        if action == "start" then
            return otaStart(q)
        elseif action == "chunk" then
            return otaChunk(q, body)
        elseif action == "finish" then
            return otaFinish()
        elseif action == "abort" then
            if otaState.rebooting then
                return jsonRes({ code = 0, msg = "设备正在重启升级, 无法取消" })
            end
            otaReset(true)
            record("OTA 已取消")
            return jsonRes({ code = 1, msg = "已取消并清理临时文件" })
        end
        return jsonRes({ code = 0, msg = "未知 OTA 操作: " .. tostring(action) })
    end

    return jsonRes({ code = 0, msg = "未知操作: " .. tostring(cmd) })
end

------------------------------------------------------------
-- 启动 AP + HTTP 服务
--   注意: 这里不再用 sys.taskInit + sys.wait(500/1000) 做延时。
--   LuatOS 的 msgbus 队列满时会丢弃一次性定时器消息(sys.wait 只挂一个
--   一次性定时器)，消息一丢启动任务永久挂起 → AP/HTTP 永远起不来。
--   改用 100ms 循环定时器按截止时刻推进各步骤，丢一帧下帧续上。
------------------------------------------------------------
local wlanBootTimer = nil
local wlanBootStage = 0     -- 0 未初始化(首帧) / 1 等 AP 稳定 / 2 重试 HTTP / 3 完成
local wlanBootAt = 0
local wlanHttpTry = 0

local function wlanBootStop()
    if wlanBootTimer then
        pcall(sys.timerStop, wlanBootTimer)
        wlanBootTimer = nil
    end
end

local function wlanHttpTryStart()
    wlanHttpTry = wlanHttpTry + 1
    local ok, ret = pcall(httpsrv.start, 80, srv)
    log.info("wlan", "httpsrv.start", ok, ret, "try", wlanHttpTry)
    if ok and ret ~= false then
        setStatus("等待手机配置")
        log.info("wlan", "配置页就绪 http://192.168.4.1/")
        wlanBootStage = 3
        wlanBootStop()
        return
    end
    if wlanHttpTry >= 5 then
        setStatus("配置服务启动失败")
        log.error("wlan", "httpsrv 启动失败, 手机将无法打开配置页")
        wlanBootStage = 3
        wlanBootStop()
        return
    end
    wlanBootStage = 2
    wlanBootAt = mcu.ticks() + 1000
end

local function wlanBootStep()
    local ok, err = pcall(function()
        local now = mcu.ticks()
        if wlanBootStage == 0 then
            wlanBootStage = 1
            wlan.init()
            local mac = wlan.getMac() or ""
            STATUS.MAC = mac
            AP_SSID = "DASH_" .. string.sub(mac, -4)
            wlan.hostname(AP_SSID)
            log.info("wlan", "MAC", mac, "AP", AP_SSID)

            wlan.setMode(wlan.AP)
            local okap = wlan.createAP(AP_SSID, AP_PASS, "192.168.4.1", "255.255.255.0", 8)
            log.info("wlan", "createAP", okap, AP_SSID)
            wlanBootAt = now + 500
            return
        end

        if now < wlanBootAt then
            return
        end

        if wlanBootStage == 1 then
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
            wlanBootStage = 3
            wlanHttpTryStart()
        elseif wlanBootStage == 2 then
            wlanHttpTryStart()
        end
    end)
    if not ok then
        -- 单帧异常不能拖死整个刷新循环；下一帧继续推进
        log.error("wlan", "启动流程异常", tostring(err))
    end
end

wlanBootTimer = sys.timerLoopStart(wlanBootStep, 100)
