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

-- HTTP 配置服务
local function Srv(uri)
    -- 按'/'分割URI
    local pathArr = split(uri, '/')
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
        log.info("httpsrv", method, uri, json.encode(headers), body)
        local result = Srv(uri)
        return 200, {}, result
    end)
end)
