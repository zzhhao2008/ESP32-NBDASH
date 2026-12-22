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

-- 名称/参数里可能有空格等, 按 %XX 还原
local function urlDecode(s)
    if type(s) ~= "string" then
        return s
    end
    s = s:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end)
    return (s:gsub("+", " "))
end

-- 查询串解析: "type=bg&off=0" → { type = "bg", off = "0" }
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

-- HTTP 配置服务
local function Srv(method, uri, body)
    local reqPath, query = tostring(uri):match("^([^?]*)%??(.*)$")
    reqPath = reqPath or tostring(uri)
    query = query or ""
    -- 按'/'分割URI
    local pathArr = split(reqPath, '/')
    if pathArr[2] == nil then
        return json.encode({
            code = 0,
            msg = "参数错误"
        })
    else
        local ordertype = pathArr[2]
        if ordertype == "startScan" then
            log.info("SRV", "远端请求：开始扫描")
            local res, msg = startScan()
            return json.encode({
                code = res and 1 or 0,
                msg = msg or "已开始扫描"
            })
        elseif ordertype == "scanRes" then
            log.info("SRV", "远端请求：获取扫描结果")
            -- 拷贝一份扫描结果
            local scanRes = deepCopy(scanResults)
            for i = 1, #scanRes do
                -- 转换MAC
                scanRes[i].mac = string.toHex(scanRes[i].mac or 0)
            end
            return json.encode({
                code = 1,
                msg = "获取成功",
                data = scanRes
            })
        elseif ordertype == "setDev" then
            log.info("SRV", "远端请求：设置电池信息")
            local mac = pathArr[3]
            if mac == nil or #mac ~= 12 then
                return json.encode({
                    code = 0,
                    msg = "MAC格式错误"
                })
            end
            local name = pathArr[4]
            if name == nil or #name > 64 then
                return json.encode({
                    code = 0,
                    msg = "名称格式错误"
                })
            end
            if setDev(string.fromHex(mac), name) then
                return json.encode({
                    code = 1,
                    msg = "设置成功,重启后自动连接电池"
                })
            else
                return json.encode({
                    code = 0,
                    msg = "设置失败"
                })
            end
        elseif ordertype == "logs" then
            log.info("SRV", "远端请求：获取日志")
            return json.encode({
                code = 1,
                msg = "获取成功",
                data = hist
            })
        elseif ordertype == "info" then
            log.info("SRV", "远端请求：获取电池信息")
            return json.encode({
                code = 1,
                msg = "获取成功",
                data = {
                    MAC = string.toHex(STATUS.BAT_MAC or 0),
                    BAT_NAME = STATUS.BAT_NAME or "",
                    info = bydble.info()
                }
            })
        elseif ordertype == "cls" then
            log.info("SRV", "远端请求：清空保存的电池信息")
            fskv.clear()
            STATUS.BAT_MAC = ""
            STATUS.BAT_NAME = ""
            return json.encode({
                code = 1,
                msg = "已清空"
            })
        elseif ordertype == "theme" then
            if method == "POST" then
                if type(body) ~= "string" or #body == 0 then
                    return json.encode({ code = 0, msg = "缺少配色数据" })
                end
                if #body > 4096 then
                    return json.encode({ code = 0, msg = "配色数据过大" })
                end
                local okj, j = pcall(json.decode, body)
                if not okj or type(j) ~= "table" then
                    return json.encode({ code = 0, msg = "配色 JSON 格式错误" })
                end
                local ok, msg
                if j.reset then
                    ok, msg = uiThemeReset()
                else
                    ok, msg = uiThemeApply(j)
                end
                if not ok then
                    return json.encode({ code = 0, msg = msg or "应用失败" })
                end
                record(string.format("配色更新: %s", tostring(msg)))
                return json.encode({
                    code = 1, msg = msg or "已应用",
                    data = uiThemeGet(), images = uiImageInfo()
                })
            end
            return json.encode({ code = 1, msg = "ok", data = uiThemeGet(), images = uiImageInfo() })
        elseif ordertype == "upload" then
            if method ~= "POST" then
                return json.encode({ code = 0, msg = "请使用 POST 上传" })
            end
            local q = parseQuery(query)
            local kind = q.type
            if kind ~= "bg" then
                return json.encode({ code = 0, msg = "type 需为 bg" })
            end
            if q.reset == "1" or q.reset == "true" then
                local ok, msg = uiImageReset(kind)
                if ok then
                    record("恢复默认壁纸")
                end
                return json.encode({ code = ok and 1 or 0, msg = msg or "", images = uiImageInfo() })
            end
            local ok, msg = uiImageSave(kind, body)
            if not ok then
                return json.encode({ code = 0, msg = msg or "保存失败" })
            end
            record(string.format("上传壁纸 %dB", #(body or "")))
            return json.encode({
                code = 1, msg = "已上传并生效",
                data = { kind = kind, size = #body, path = msg },
                images = uiImageInfo()
            })
        elseif ordertype == "img" then
            -- 分块返回壁纸: 整张 PNG 远超 httpsrv 单次响应体上限, 必须切块供网页拼装
            local q = parseQuery(query)
            local p = uiImagePath(q.type)
            if not p then
                return json.encode({ code = 0, msg = "暂无图片" })
            end
            local off = tonumber(q.off) or 0
            if off < 0 then
                off = 0
            end
            off = math.floor(off)
            local chunk, total = readFileChunk(p, off, IMG_CHUNK)
            if not total or total <= 0 then
                return json.encode({ code = 0, msg = "读取图片失败" })
            end
            chunk = chunk or ""
            local nextOff = off + #chunk
            return json.encode({
                code = 1,
                total = total,
                off = off,
                next = nextOff,
                done = nextOff >= total,
                data = chunk ~= "" and b64encode(chunk) or ""
            })
        else
            return json.encode({
                code = 0,
                msg = "操作类型错误"
            })
        end
    end
end

sys.taskInit(function()
    -- 启动WIFI
    wlan.init()
    local MAC = wlan.getMac()
    STATUS.MAC = MAC
    wlan.hostname("DASH_" .. MAC)
    log.info("wlanInited", "MAC", MAC)
    wlan.setMode(wlan.AP)
    wlan.createAP("DASH_" .. MAC, "114514..")

    sys.wait(500)
    httpsrv.start(80, function(fd, method, uri, headers, body)
        log.info("httpsrv", method, uri, #(body or ""))
        local result = Srv(method, uri, body)
        return 200, {}, result
    end)
end)
