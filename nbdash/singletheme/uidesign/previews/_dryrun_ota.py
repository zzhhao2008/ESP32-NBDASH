#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
OTA 上传功能干跑（lupa / Lua）：
  - wlanfuc.lua: GET /ota、POST /ota/start|chunk|finish|abort
  - 参数校验（size/md5/空间/分片顺序/分片大小）
  - 成功链路：分块写入 /update.ota → MD5 校验 → rename /update.bin → 任务触发 reboot
  - 失败链路：MD5 不符/未收完/取消 清理临时文件且不产生 /update.bin

用法（在 nbdash/uidesign 下）:
  python previews/_dryrun_ota.py
"""
import hashlib
import json as pyjson
import os
import sys

try:
    import lupa
except ImportError:
    print("需要 lupa: python -m pip install lupa")
    sys.exit(1)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def lua_lit(o):
    if o is None:
        return "nil"
    if o is True:
        return "true"
    if o is False:
        return "false"
    if isinstance(o, (int, float)):
        return repr(o)
    if isinstance(o, str):
        return pyjson.dumps(o, ensure_ascii=False)
    if isinstance(o, (list, tuple)):
        return "{" + ",".join(lua_lit(x) for x in o) + "}"
    if isinstance(o, dict):
        return "{" + ",".join("[" + lua_lit(k) + "]=" + lua_lit(v) for k, v in o.items()) + "}"
    raise TypeError(type(o))


def to_py(v, lupa_mod):
    if lupa_mod.lua_type(v) == "table":
        items = list(v.items())
        if not items:
            return {}
        keys = [k for k, _ in items]
        if all(isinstance(k, (int, float)) and k >= 1 for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [to_py(x, lupa_mod) for _, x in sorted(items)]
        return {str(k): to_py(x, lupa_mod) for k, x in items}
    return v


STUB_LUA = r"""
local vfs = {}
_G.__VFS = vfs
_G.__REBOOT = 0
_G.__TASKS = {}
_G.__WAITS = {}
_G.__FREE_BYTES = 100 * 4096

local function file_not_found() return nil, "no such file" end

io = {}
function io.open(path, mode)
    mode = mode or "rb"
    if mode == "rb" or mode == "r" then
        if vfs[path] == nil then return file_not_found() end
    elseif mode == "wb" or mode == "w" then
        vfs[path] = ""
    elseif mode == "ab" or mode == "a" then
        if vfs[path] == nil then vfs[path] = "" end
    else
        return nil, "bad mode"
    end
    local f = { path = path, mode = mode, pos = 0, closed = false }
    function f:write(data)
        if self.closed then return nil, "closed" end
        vfs[self.path] = (vfs[self.path] or "") .. data
        self.pos = #vfs[self.path]
        return self
    end
    function f:seek(whence, offset)
        local cur = vfs[self.path] or ""
        if whence == "end" then return #cur end
        if whence == "set" then self.pos = offset or 0 return self.pos end
        self.pos = (self.pos or 0) + (offset or 0)
        return self.pos
    end
    function f:read(n)
        local cur = vfs[self.path] or ""
        if self.pos >= #cur then return nil end
        local d = cur:sub(self.pos + 1, self.pos + (n or #cur))
        self.pos = self.pos + #d
        return d
    end
    function f:close() self.closed = true return true end
    return f
end
function io.exists(path) return vfs[path] ~= nil end
function io.fileSize(path)
    if vfs[path] == nil then return 0 end
    return #vfs[path]
end
function io.readFile(path) return vfs[path] end
function io.writeFile(path, data, mode)
    if mode == "ab" or mode == "a" then
        vfs[path] = (vfs[path] or "") .. data
    else
        vfs[path] = data
    end
    return true
end

os.remove = function(path)
    if vfs[path] ~= nil then vfs[path] = nil return true end
    return nil, "not found"
end
os.rename = function(src, dst)
    if vfs[src] == nil then return nil, "not found" end
    vfs[dst] = vfs[src]
    vfs[src] = nil
    return true
end

_G.log = {
    info = function() end,
    warn = function() end,
    error = function() end
}
_G.mcu = { ticks = function() return 123456 end }
_G.wdt = nil
_G.sys = {
    taskInit = function(fn) __TASKS[#__TASKS + 1] = fn end,
    wait = function(ms) __WAITS[#__WAITS + 1] = ms end,
    timerLoopStart = function() end
}
local fskv_store = {}
_G.fskv = {
    init = function() end,
    get = function(k) return fskv_store[k] end,
    set = function(k, v) fskv_store[k] = v return true end,
    del = function(k) fskv_store[k] = nil return true end
}
_G.wlan = {
    AP = 0,
    init = function() end,
    getMac = function() return "AABBCC112233" end,
    hostname = function() end,
    setMode = function() end,
    createAP = function() return true end
}
_G.socket = { LWIP_AP = 0, localIP = function() return "192.168.4.1" end }
_G.rtos = {
    meminfo = function() return { used = 100, total = 200 } end,
    reboot = function() _G.__REBOOT = _G.__REBOOT + 1 end
}
_G.crypto = {
    trng = function(n) return string.rep("A", n) end,
    md_file = function(tp, path)
        assert(tp == "MD5", "tp")
        if __VFS[path] == nil then return nil end
        return _G.__md5hex(__VFS[path])
    end
}
_G.fs = {
    fsstat = function(path)
        local block = 4096
        local total = 100000
        local used = total - math.floor(__FREE_BYTES / block)
        if used < 0 then used = 0 end
        return true, total, used, block, "littlefs"
    end,
    fsize = function(path) if __VFS[path] == nil then return 0 end return #__VFS[path] end
}
_G.httpsrv = { start = function(port, cb) _G.SRV_CB = cb return true end }

_G.VERSION = "1.1.0"
_G.STATUS = { MAC = "AABBCC112233", BAT_NAME = "", BAT_MAC = "", STA = "在线" }
_G.hist = {}
function record(t) table.insert(hist, 1, tostring(t)) end
function hasCred() return false end
function stateName() return "空闲" end
function setStatus(t) STATUS.STA = tostring(t) end
_G.scanBusy = false
_G.scanStats = { seen = 0, kept = 0 }
_G.scanResults = {}
function startScan() return true, "ok" end
function getScanResults() return {} end
function applyDevice() return true, "ok" end
function clearDevice() return true end
_G.nbdash = {
    STATE_READY = 3,
    state = function() return 0 end,
    connected = function() return false end,
    info = function() return {} end
}
function uiThemeGet() return {} end
function uiThemeReset() return true, "reset" end
function uiThemeApply() return true, "apply" end
function uiImageInfo() return {} end

function __runTasks()
    local n = #__TASKS
    for i = 1, n do
        local fn = __TASKS[i]
        __TASKS[i] = nil
        fn()
    end
end

assert(loadfile("wlanfuc.lua"))()
__runTasks() -- 跑启动任务: 初始化 AP + 注册 httpsrv
assert(type(SRV_CB) == "function", "wlanfuc 未启动 httpsrv")
"""

TESTS_LUA = r"""
local function call(method, uri, body)
    return SRV_CB(0, method, uri, {}, body)
end
local function jcall(method, uri, body)
    local code, headers, resp = call(method, uri, body)
    assert(code == 200, "HTTP " .. tostring(code) .. " " .. uri)
    return json.decode(resp)
end

function makePayload(n)
    local unit = "NBDASH_OTA_TEST_0123456789abcdef\n"
    local parts = {}
    local total = 0
    while total < n do
        local take = math.min(#unit, n - total)
        parts[#parts + 1] = unit:sub(1, take)
        total = total + take
    end
    return table.concat(parts)
end

-- 1) 初始状态
local j = jcall("GET", "/ota")
assert(j.code == 1 and j.data.version == "1.1.0", "GET /ota version")
assert(j.data.active == false and j.data.recv == 0 and j.data.total == 0, "初始空闲")
assert(j.data.chunk == 16384 and j.data.free == 409600, "chunk/free 字段, free=" .. tostring(j.data.free))
print("[1] GET /ota 初始状态 OK")

-- 2) start 参数校验
j = jcall("POST", "/ota/start?size=40000", nil)
assert(j.code == 0 and j.msg:find("md5"), "缺 md5 应拒绝")
j = jcall("POST", "/ota/start?size=40000&md5=xyz", nil)
assert(j.code == 0, "非法 md5 应拒绝")
j = jcall("POST", "/ota/start?size=100&md5=" .. string.rep("0", 32), nil)
assert(j.code == 0 and j.msg:find("过小"), "过小应拒绝")
j = jcall("POST", "/ota/start?size=9000000&md5=" .. string.rep("0", 32), nil)
assert(j.code == 0 and j.msg:find("过大"), "超上限应拒绝")
j = jcall("POST", "/ota/start?size=500000&md5=" .. string.rep("0", 32), nil)
assert(j.code == 0 and j.msg:find("空间不足"), "空间不足应拒绝: " .. tostring(j.msg))
j = jcall("GET", "/ota/start")
assert(j.code == 0, "GET start 应拒绝")
j = jcall("POST", "/ota/chunk?off=0", "abc")
assert(j.code == 0 and j.msg:find("没有进行中"), "无会话 chunk 应拒绝")
j = jcall("POST", "/ota/finish", nil)
assert(j.code == 0 and j.msg:find("没有进行中"), "无会话 finish 应拒绝")
assert(__VFS["/update.bin"] == nil, "无会话不应生成 update.bin")
print("[2] start/chunk/finish 参数校验 OK")

-- 3) 成功链路: 40000B 分 3 块(16384+16384+7232)
__FREE_BYTES = 1024 * 1024
local payload = makePayload(40000)
local md5 = __md5hex(payload)
j = jcall("POST", "/ota/start?size=" .. #payload .. "&md5=" .. string.upper(md5), nil)
assert(j.code == 1 and j.data.chunk == 16384, "start 成功")
assert(__VFS["/update.ota"] == "", "创建临时文件")
j = jcall("GET", "/ota")
assert(j.data.active and j.data.total == 40000 and j.data.md5 == md5, "GET /ota 显示进行中")
-- 错误偏移被拒且进度不变
j = jcall("POST", "/ota/chunk?off=100", payload:sub(1, 100))
assert(j.code == 0 and j.recv == 0, "偏移不连续应拒绝")
-- 超大分片被拒
j = jcall("POST", "/ota/chunk?off=0", string.rep("X", 131073))
assert(j.code == 0 and j.msg:find("分片过大"), "超大分片拒绝")
-- 正常分片
local off = 0
while off < #payload do
    local chunk = payload:sub(off + 1, off + 16384)
    j = jcall("POST", "/ota/chunk?off=" .. off, chunk)
    assert(j.code == 1 and j.recv == off + #chunk, "chunk 成功")
    off = j.recv
end
assert(off == 40000 and j.done == true, "全部分片接收")
assert(__VFS["/update.ota"] == payload, "临时文件内容与原始固件一致")
-- 未收完 finish 被拒(使用新会话截断场景另测)
j = jcall("POST", "/ota/finish", nil)
assert(j.code == 1 and j.data.reboot == true, "finish 成功")
assert(__VFS["/update.ota"] == nil, "临时文件已重命名")
assert(__VFS["/update.bin"] == payload, "/update.bin 内容一致")
j = jcall("GET", "/ota")
assert(j.data.rebooting == true and j.data.active == false, "状态进入 rebooting")
j = jcall("POST", "/ota/start?size=40000&md5=" .. md5, nil)
assert(j.code == 0 and j.msg:find("重启"), "重启中拒绝新上传")
assert(__REBOOT == 0, "响应返回前不应立即重启")
assert(#__TASKS == 1, "已调度重启任务")
__runTasks()
assert(__REBOOT == 1, "任务执行后调用 rtos.reboot")
assert(__WAITS[#__WAITS] == 1500, "重启前等待 1500ms 发完响应")
assert(STATUS.STA:find("OTA"), "屏幕状态提示已更新")
print("[3] 分块上传 → MD5 校验 → 重命名 /update.bin → 自动重启 OK")
"""

TESTS_FAIL_LUA = r"""
local function call(method, uri, body)
    return SRV_CB(0, method, uri, {}, body)
end
local function jcall(method, uri, body)
    local code, headers, resp = call(method, uri, body)
    assert(code == 200, "HTTP " .. tostring(code) .. " " .. uri)
    return json.decode(resp)
end
function makePayload(n)
    local unit = "NBDASH_OTA_TEST_0123456789abcdef\n"
    local parts, total = {}, 0
    while total < n do
        local take = math.min(#unit, n - total)
        parts[#parts + 1] = unit:sub(1, take)
        total = total + take
    end
    return table.concat(parts)
end

-- 1) MD5 不匹配: 清理临时文件、不生成 update.bin、不重启
local payload = makePayload(20000)
local bad = string.rep("0", 32)
local j = jcall("POST", "/ota/start?size=" .. #payload .. "&md5=" .. bad, nil)
assert(j.code == 1, "start")
local off = 0
while off < #payload do
    local chunk = payload:sub(off + 1, off + 16384)
    j = jcall("POST", "/ota/chunk?off=" .. off, chunk)
    assert(j.code == 1, "chunk")
    off = j.recv
end
j = jcall("POST", "/ota/finish", nil)
assert(j.code == 0 and j.msg:find("MD5"), "MD5 不符应失败")
assert(j.data and j.data.expect == bad and j.data.actual == __md5hex(payload), "返回期望/实际 MD5")
assert(__VFS["/update.ota"] == nil, "失败后删除临时文件")
assert(__VFS["/update.bin"] == nil, "失败后不生成 update.bin")
assert(__REBOOT == 0 and #__TASKS == 0, "失败后不重启")
j = jcall("GET", "/ota")
assert(j.data.active == false and j.data.rebooting == false, "失败后状态复位")
assert(#hist >= 1 and hist[1]:find("MD5 校验失败"), "事件日志记录失败")
print("[4] MD5 校验失败清理且不刷写 OK")

-- 2) 数据未收完 finish 被拒, 可继续补传
payload = makePayload(20000)
local md5 = __md5hex(payload)
j = jcall("POST", "/ota/start?size=" .. #payload .. "&md5=" .. md5, nil)
assert(j.code == 1, "start2")
j = jcall("POST", "/ota/chunk?off=0", payload:sub(1, 1000))
assert(j.code == 1 and j.recv == 1000, "部分分片")
j = jcall("POST", "/ota/finish", nil)
assert(j.code == 0 and j.recv == 1000 and j.total == 20000, "未收完 finish 拒绝且保留会话")
j = jcall("POST", "/ota/chunk?off=1000", payload:sub(1001, #payload))
assert(j.code == 1 and j.recv == #payload and j.done == true, "补齐剩余分片")
j = jcall("POST", "/ota/chunk?off=20000", "x")
assert(j.code == 0 and j.msg:find("超出"), "超总量分片被拒")
j = jcall("POST", "/ota/finish", nil)
assert(j.code == 1 and j.data.reboot == true, "补齐后 finish 成功")
assert(__VFS["/update.bin"] == payload, "update.bin 写入")
print("[5] 未收完可续传, 补齐后成功 OK")

"""

TESTS_CANCEL_LUA = r"""
local function call(method, uri, body)
    return SRV_CB(0, method, uri, {}, body)
end
local function jcall(method, uri, body)
    local code, headers, resp = call(method, uri, body)
    assert(code == 200, "HTTP " .. tostring(code) .. " " .. uri)
    return json.decode(resp)
end
function makePayload(n)
    local unit = "NBDASH_OTA_TEST_0123456789abcdef\n"
    local parts, total = {}, 0
    while total < n do
        local take = math.min(#unit, n - total)
        parts[#parts + 1] = unit:sub(1, take)
        total = total + take
    end
    return table.concat(parts)
end
local payload = makePayload(20000)
local md5 = __md5hex(payload)
-- 3) abort 清理; 新 start 覆盖旧未完成上传
j = jcall("POST", "/ota/start?size=20000&md5=" .. md5, nil)
assert(j.code == 1, "start3")
j = jcall("POST", "/ota/chunk?off=0", payload:sub(1, 500))
assert(j.code == 1, "chunk3")
j = jcall("POST", "/ota/abort", nil)
assert(j.code == 1, "abort")
assert(__VFS["/update.ota"] == nil, "abort 删除临时文件")
j = jcall("GET", "/ota")
assert(j.data.active == false, "abort 后空闲")
-- 未完成时重新 start 覆盖
j = jcall("POST", "/ota/start?size=20000&md5=" .. md5, nil)
j = jcall("POST", "/ota/chunk?off=0", payload:sub(1, 500))
j = jcall("POST", "/ota/start?size=20000&md5=" .. md5, nil)
assert(j.code == 1, "重新 start")
assert(__VFS["/update.ota"] == "", "重新 start 清空临时文件")
j = jcall("GET", "/ota")
assert(j.data.recv == 0, "重新 start 进度归零")
print("[6] abort 清理与重新开始覆盖 OK")

-- 4) 写入失败: 模拟临时文件只读? 通过覆盖 io.open 写方法抛错
local oldOpen = io.open
io.open = function(path, mode)
    local f, e = oldOpen(path, mode)
    if f and mode == "wb" then
        f.write = function() return nil, "no space" end
    end
    return f, e
end
j = jcall("POST", "/ota/start?size=20000&md5=" .. md5, nil)
assert(j.code == 1, "start4")
j = jcall("POST", "/ota/chunk?off=0", payload:sub(1, 500))
assert(j.code == 0 and j.msg:find("写入失败"), "写入失败应报错: " .. tostring(j.msg))
assert(__VFS["/update.ota"] == nil, "写入失败清理临时文件")
io.open = oldOpen
j = jcall("GET", "/ota")
assert(j.data.active == false, "写入失败后会话复位")
print("[7] 写入失败清理并报错 OK")
"""


def boot(lua_code, free_bytes=None):
    rt = lupa.LuaRuntime(unpack_returned_tuples=True)
    g = rt.globals()
    rt.execute("__INIT_VFS = {}")

    def enc(v):
        return pyjson.dumps(to_py(v, lupa), ensure_ascii=False, separators=(",", ":"))

    def dec(s):
        if isinstance(s, bytes):
            s = s.decode("utf-8")
        lit = lua_lit(pyjson.loads(s))
        rt.execute("__JSON_TMP = " + lit)
        return g.__JSON_TMP

    def md5hex(s):
        if isinstance(s, str):
            s = s.encode("latin-1")
        return hashlib.md5(bytes(s)).hexdigest()

    g.json = rt.table_from({"encode": enc, "decode": dec})
    g.__md5hex = md5hex
    rt.execute(STUB_LUA)
    if free_bytes is not None:
        rt.execute("__FREE_BYTES = %d" % free_bytes)
    rt.execute(lua_code)
    return rt, g


def main():
    os.chdir(ROOT)
    boot(TESTS_LUA)
    boot(TESTS_FAIL_LUA)
    boot(TESTS_CANCEL_LUA)
    print("=== OTA 干跑全部通过 ===")


if __name__ == "__main__":
    main()
