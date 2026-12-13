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
        elseif ordertype == "scanRes" then
            log.info("SRV", "远端请求：获取扫描结果")
        elseif ordertype == "logs" then
            log.info("SRV", "远端请求：获取日志")
        elseif ordertype == "info" then
            log.info("SRV", "远端请求：获取车辆信息")
            return json.encode({
                code = 1,
                msg = "获取成功",
                data = {
                    nbdash.info()
                }
            })
        elseif ordertype == "cls" then
            log.info("SRV", "远端请求：清空保存的电池信息")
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
