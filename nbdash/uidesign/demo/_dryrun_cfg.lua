-- 干跑: 配置流程(main + ui + wlanfuc) — 手机连 AP/浏览器配置/配对 全链路
-- 不进固件: 用桩替换 lvgl/nbdash/wlan/httpsrv/fskv/sys/json

------------------------------------------------------------
-- lvgl 桩
------------------------------------------------------------
local ALIGN = {}
for _, k in ipairs({ "CENTER", "IN_TOP_LEFT", "IN_TOP_MID", "IN_TOP_RIGHT",
    "IN_LEFT_MID", "IN_BOTTOM_LEFT", "IN_BOTTOM_MID", "OUT_RIGHT_MID" }) do
    ALIGN[k] = k
end
local lvgl = {}
for k, v in pairs(ALIGN) do lvgl["ALIGN_" .. k] = v end
lvgl.OBJ_PART_MAIN = 0 lvgl.LABEL_PART_MAIN = 0 lvgl.ARC_PART_BG = 0
lvgl.ARC_PART_INDIC = 1 lvgl.BAR_PART_BG = 0 lvgl.BAR_PART_INDIC = 1
lvgl.STATE_DEFAULT = 0 lvgl.OPA_TRANSP = 0 lvgl.ANIM_OFF = 0 lvgl.ANIM_ON = 1

local objs = {}
local function newObj(kind) return { kind = kind, text = "", hidden = false } end
local function chk(n, o)
    if o == nil then error(n .. ": 对象为 nil", 2) end
end
lvgl.scr_act = function() return { kind = "scr" } end
lvgl.color_hex = function(v) assert(type(v) == "number"); return v end
lvgl.font_get = function(n) return { f = n } end
lvgl.font_load = function(p) return { p = p } end

lvgl.obj_create = function(p) local o = newObj("obj"); objs[#objs + 1] = o; return o end
lvgl.cont_create = function(p) local o = newObj("cont"); objs[#objs + 1] = o; return o end
lvgl.arc_create = function(p) local o = newObj("arc"); objs[#objs + 1] = o; return o end
lvgl.bar_create = function(p) local o = newObj("bar"); objs[#objs + 1] = o; return o end
lvgl.label_create = function(p) local o = newObj("label"); objs[#objs + 1] = o; return o end
lvgl.qrcode_create = function(p, sz, fg, bg)
    assert(sz and fg and bg, "qrcode_create 参数不全")
    local o = newObj("qr"); o.size = sz; objs[#objs + 1] = o; return o
end
lvgl.qrcode_update = function(o, s)
    chk("qrcode_update", o)
    assert(type(s) == "string" and #s > 0, "二维码内容为空")
    o.qr = s
end
lvgl.obj_set_size = function(o, w, h) chk("obj_set_size", o); assert(w and h); o.w, o.h = w, h end
lvgl.obj_set_pos = function(o, x, y) chk("obj_set_pos", o); assert(x and y); o.x, o.y = x, y end
lvgl.obj_set_hidden = function(o, b) chk("obj_set_hidden", o); o.hidden = b and true or false end
lvgl.obj_align = function(o, base, al, dx, dy)
    chk("obj_align", o)
    assert(al ~= nil and type(dx) == "number" and type(dy) == "number", "obj_align 参数错")
    o.al, o.dx, o.dy = al, dx, dy
end
local function styleFn(n)
    return function(o, part, st, v)
        chk(n, o)
        assert(part ~= nil and st ~= nil, n .. " 缺 part/state")
        if v == nil then error(n .. " 值为 nil", 2) end
    end
end
for _, n in ipairs({ "obj_set_style_local_radius", "obj_set_style_local_bg_color",
    "obj_set_style_local_bg_opa", "obj_set_style_local_border_width",
    "obj_set_style_local_pad_all", "obj_set_style_local_line_width",
    "obj_set_style_local_line_color", "obj_set_style_local_line_rounded",
    "obj_set_style_local_text_color", "obj_set_style_local_text_font",
    "obj_set_style_local_opa_scale" }) do
    lvgl[n] = styleFn(n)
end
lvgl.label_set_text = function(o, s)
    chk("label_set_text", o)
    assert(type(s) == "string", "label_set_text 需要 string, 得到 " .. type(s))
    o.text = s
end
lvgl.arc_set_bg_angles = function(o) chk("arc_set_bg_angles", o) end
lvgl.arc_set_range = function(o) chk("arc_set_range", o) end
lvgl.arc_set_value = function(o, v) chk("arc_set_value", o); assert(v) end
lvgl.bar_set_range = function(o) chk("bar_set_range", o) end
lvgl.bar_set_value = function(o, v, a) chk("bar_set_value", o); assert(v and a ~= nil) end
lvgl.anim_create = function() local a = {}; objs[#objs + 1] = a; return a end
lvgl.anim_set_var = function(a, o) assert(a and o); a.var = o end
lvgl.anim_set_exec_cb = function(a, cb) assert(a and type(cb) == "function"); a.cb = cb end
lvgl.anim_set_values = function(a, v0, v1) assert(a); a.v0, a.v1 = v0, v1 end
lvgl.anim_set_time = function(a, ms) assert(a and ms) end
lvgl.anim_set_path_str = function(a, p) assert(a and type(p) == "string") end
lvgl.anim_start = function(a) assert(a and a.cb); a.cb(a.var, a.v0); a.cb(a.var, a.v1) end
lvgl.draw_line_dsc_t = function() return {} end
lvgl.canvas_create = function(p) local o = newObj("cv"); objs[#objs + 1] = o; return o end
lvgl.canvas_set_buffer = function(o, b, w, h, f) chk("canvas_set_buffer", o); assert(b and w and h and f) end
lvgl.canvas_draw_line = function(o, pts, n, dsc) chk("canvas_draw_line", o); assert(dsc.color) end

------------------------------------------------------------
-- 系统/其它桩
------------------------------------------------------------
local waits, frames = 0, 0
local tasks = {}
local sys = {
    taskInit = function(fn) tasks[#tasks + 1] = fn end,
    timerLoopStart = function() end,
    timerStart = function() end,
    wait = function(ms)
        waits = waits + 1
        if waits > 120 then error("DONE", 0) end
    end,
    run = function() end
}

local ticks = 0
local mcu = { ticks = function() ticks = ticks + 40; return ticks end }

local log = { info = function() end, warn = function() end, error = function() end }

-- fskv: 内存实现
local kv = {}
local fskv = {
    init = function() end,
    get = function(k) return kv[k] end,
    set = function(k, v) kv[k] = v; return true end,
    del = function(k) kv[k] = nil; return true end,
    clear = function() kv = {} end
}

-- nbdash: 状态机桩
local nb = { state = 0, connected = false, handlers = {} }
nbdash = {
    STATE_READY = 3,
    on = function(ev, fn) nb.handlers[ev] = fn end,
    scan = function(ms) assert(ms and ms > 0, "scan 需要超时"); return true, 0 end,
    connect = function(name, mac)
        assert(type(name) == "string" and #name > 0, "connect 名称无效")
        nb.target, nb.mac = name, mac
        nb.connected = true; nb.state = 1
        return true, 0
    end,
    pair = function() nb.paired = true; return true end,
    stop = function() nb.connected = false; nb.state = 0 end,
    cred = function(n, k) assert(type(k) == "string" and #k == 32, "cred key 长度错") end,
    connected = function() return nb.connected end,
    state = function() return nb.state end,
    info = function()
        return { speed = 12.5, power = 300, battery = 80, voltage = 48.0,
                 gear = 3, locked = false, range = 40.1, trip = 12.3, trip_time = 4980 }
    end,
    peer = function() return nil end,
    target = function() return nb.target end
}

-- wlan / httpsrv 桩
wlan = {
    init = function() end,
    getMac = function() return "A4CF12BEEF01" end,
    setMode = function() end,
    hostname = function() end,
    createAP = function(ssid, pass)
        assert(type(ssid) == "string" and #ssid > 0, "SSID 无效")
        assert(type(pass) == "string" and #pass >= 8 and #pass <= 63,
            "WPA2 口令长度必须 8-63: " .. tostring(pass))
        wlan.apSsid, wlan.apPass = ssid, pass
        return true
    end,
    AP = 1
}
local srvCb
httpsrv = { start = function(port, cb) assert(port == 80 and type(cb) == "function"); srvCb = cb; return true end }

json = {
    encode = function(t)
        if type(t) ~= "table" then return '"' .. tostring(t) .. '"' end
        local parts = {}
        for k, v in pairs(t) do
            local sv
            if type(v) == "table" then sv = json.encode(v)
            elseif type(v) == "boolean" then sv = tostring(v)
            elseif type(v) == "number" then sv = tostring(v)
            else sv = '"' .. tostring(v) .. '"' end
            parts[#parts + 1] = '"' .. tostring(k) .. '":' .. sv
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
}

string.toHex = function(v)
    if type(v) == "string" then return v end
    return ""
end

_G.lvgl, _G.sys, _G.mcu, _G.log = lvgl, sys, mcu, log
_G.fskv, _G.wlan, _G.httpsrv, _G.json, _G.nbdash = fskv, wlan, httpsrv, json, nbdash
_G.crypto = nil
_G.io = nil -- 走静态页读取失败分支(验证兜底)
_G.wdt = nil
_G.require = function(m)
    if m == "sys" then return sys end
    if m == "sysplus" or m == "drv" then return true end
    if m == "ui" or m == "wlanfuc" then
        assert(loadfile(m .. ".lua"))()
        return true
    end
    error("unexpected require " .. tostring(m))
end

-- zbuff 桩(粒子 canvas)
zbuff = {
    HEAP_AUTO = 1,
    create = function(t, f, a)
        local b = { w = t[1], h = t[2] }
        function b:clear() end
        return b
    end
}

------------------------------------------------------------
-- 跑 main.lua
------------------------------------------------------------
assert(loadfile("main.lua"))()
print("任务数:", #tasks, "  (事件+启动决策, 刷新循环, AP+HTTP)")
print("AP 口令长度:", #(AP_PASS or ""))
assert(#(AP_PASS or "") == 16, "AP 口令应为 16 位")

-- 依次跑: 事件任务(含启动决策) → AP/HTTP 任务 → 刷新循环(120 帧后停)
for i = 1, #tasks do
    waits = 0 -- 每个任务独立预算(桩用 wait 次数来掐断循环)
    local ok, err = pcall(tasks[i])
    print(string.format("task%d: %s %s", i, ok and "ok" or "stop", tostring(err)))
end
print("AP:", AP_SSID or "nil")
assert(AP_SSID == "DASH_A4CF12BEEF01", "AP SSID 不对: " .. tostring(AP_SSID))
assert(wlan.apPass == AP_PASS, "createAP 用的口令与屏幕显示不一致")
assert(srvCb ~= nil, "HTTP 服务没启动")

-- 首次启动: 应该停在配置引导页
assert(ui.cfg and ui.cfg.hidden == false, "首次启动应显示配置引导页")
assert(ui.cont.hidden == true, "首次启动不该显示仪表盘")
assert(ui.cfgSsid and ui.cfgSsid.text == AP_SSID, "引导页 SSID 未回填")
assert(ui.cfgPass and ui.cfgPass.text:find(AP_PASS, 1, true), "引导页口令未回填")
assert(ui.cfgQR1 and ui.cfgQR1.qr and ui.cfgQR1.qr:find("WIFI:", 1, true), "Wi-Fi 二维码内容缺失")
print("引导页: SSID/口令/二维码 ✓ 状态:", ui.cfgSta.text)

local function call(uri)
    local code, hdr, body = srvCb(nil, "GET", uri, {}, "")
    return code, body
end

-- /info
local code, body = call("/info")
assert(code == 200 and body:find("DASH_A4CF12BEEF01", 1, true), "/info 未返回 AP 信息")
print("/info →", code, #body, "B")

-- / 首页(io 不可用 → 兜底 HTML)
code, body = call("/")
print("/ →", code, body:sub(1, 40):gsub("\n", " "))
code = call("/favicon.ico")
assert(code == 204, "favicon 应返回 204")

-- /startScan: 触发独立扫描任务
code, body = call("/startScan")
assert(code == 200 and body:find('"code":1'), "startScan 应成功")
local scanTask = tasks[#tasks]
pcall(scanTask) -- 跑刚建的扫描任务

-- 模拟扫描事件
nb.handlers["scan"]("NBM3", -55, "A4CF12BEEF01")
nb.handlers["scan"]("NBM3", -55, "A4CF12BEEF01") -- 去重
nb.handlers["scan"]("NBM5", -70, "B0B0B0B0B0B0")
nb.handlers["scan_done"]()
code, body = call("/scanRes")
assert(body:find("NBM3", 1, true) and body:find("B0B0B0B0B0B0", 1, true), "scanRes 结果缺失")
print("/scanRes →", body)
assert(ui.cfgSta.text:find("扫描完成", 1, true), "扫描完成后状态未更新: " .. ui.cfgSta.text)

-- /setDev: 选车 → 连接 + 配对(名称含 %20 走 urlDecode)
code, body = call("/setDev/B0B0B0B0B0B0/Ninebot%20M3")
assert(code == 200 and body:find('"code":1'), "setDev 应成功: " .. body)
assert(fskv.get("nb_name") == "Ninebot M3", "名称未 URL 解码/未保存: " .. tostring(fskv.get("nb_name")))
assert(fskv.get("nb_mac") == "B0B0B0B0B0B0", "MAC 未保存")
print("/setDev →", body)

-- 配对链路: connected → pair_ready → pair_done(32B) → ready
nb.handlers["connected"](247)
assert(nb.paired, "首次配置应发起配对")
nb.handlers["pair_ready"]()
assert(ui.cfgSta.text:find("P 键", 1, true), "未提示按 P 键: " .. ui.cfgSta.text)
nb.handlers["pair_done"](string.rep("k", 32))
assert(fskv.get("nb_key") == string.rep("k", 32), "配对 key 未保存")
nb.state = 3
nb.handlers["ready"]()
assert(ui.cont.hidden == false and ui.cfg.hidden == true, "ready 后应切到仪表盘")
assert(ui.sta.text:find("在线", 1, true), "仪表盘顶栏状态不对: " .. ui.sta.text)
print("配对 → 仪表盘 ✓ 顶栏:", ui.sta.text)

-- ready 后刷新循环喂数据
local ok2, err2 = pcall(function()
    for i = 1, 10 do
        local info = nbdash.info()
        updateDash(info)
        uiTick(0.033)
    end
end)
assert(ok2, "仪表盘刷新失败: " .. tostring(err2))
print("仪表盘读数: 速度", ui.spd.text, "电量", ui.vBat.text, "电压", ui.vVolt.text)

-- 已配置状态下 /info 应显示 paired/ready
code, body = call("/info")
assert(body:find('"ready":true'), "/info ready 标记缺失")
assert(body:find('"paired":true'), "/info paired 标记缺失")

-- 断链 → 清读数 + 回引导页(此时已进过仪表盘, 保持仪表盘)
nb.state = 0
nb.connected = false
nb.handlers["disconnected"](0x08)
assert(ui.spd.text == "--", "断链后速度应清空")
print("断链 → 读数清空 ✓ 状态:", ui.sta.text)

-- /cls: 清除配置 → 回引导页
code, body = call("/cls")
assert(code == 200 and fskv.get("nb_name") == nil, "cls 未清除名称")
assert(ui.cfg.hidden == false and ui.cont.hidden == true, "cls 后应回引导页")
print("/cls → 引导页 ✓ 状态:", ui.cfgSta.text)

-- /logs
code, body = call("/logs")
assert(code == 200 and #body > 10, "logs 为空")
print("/logs →", #body, "B")

-- 重启(重新加载 main) → 已无凭证, 仍是引导页
print("干跑通过 ✓")
