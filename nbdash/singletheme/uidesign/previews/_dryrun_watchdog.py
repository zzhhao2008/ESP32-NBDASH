#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Lua 层 15s 连接超时看门狗干跑（lupa / Lua 5.5，桩 sys/lvgl UI/nbdash/fskv）。"""
import os
import sys
import lupa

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
        import json
        return json.dumps(o)
    if isinstance(o, dict):
        return "{" + ",".join("[" + lua_lit(k) + "]=" + lua_lit(v) for k, v in o.items()) + "}"
    if isinstance(o, (list, tuple)):
        return "{" + ",".join(lua_lit(x) for x in o) + "}"
    raise TypeError(type(o))


STUBS = r"""
__FSKV_INIT = __FSKV_INIT or {}
FSKV = {}
for k, v in pairs(__FSKV_INIT) do FSKV[k] = v end
fskv = {
    init = function() end,
    get = function(k) return FSKV[k] end,
    set = function(k, v) FSKV[k] = v; return true end,
    del = function(k) FSKV[k] = nil; return true end
}

TASKS = {}
SYS_TIME = 0

local function fmtArgs(...)
    local n = select("#", ...)
    local out = {}
    for i = 1, n do out[i] = tostring((select(i, ...))) end
    return table.concat(out, " ")
end
LOGS = {}
log = {
    info = function(tag, ...) LOGS[#LOGS + 1] = "I/" .. tostring(tag) .. " " .. fmtArgs(...) end,
    warn = function(tag, ...) LOGS[#LOGS + 1] = "W/" .. tostring(tag) .. " " .. fmtArgs(...) end,
    error = function(tag, ...) LOGS[#LOGS + 1] = "E/" .. tostring(tag) .. " " .. fmtArgs(...) end
}
json = { encode = function(t) return "{}" end }
mcu = { ticks = function() return SYS_TIME + 1000 end }
wdt = nil
_G.SYS_RUN_CALLED = false

SUBS = {}
sys = {
    subscribe = function(ev, fn) SUBS[ev] = fn end,
    taskInit = function(fn)
        TASKS[#TASKS + 1] = { co = coroutine.create(fn), wake = SYS_TIME }
    end,
    wait = function(ms)
        coroutine.yield(SYS_TIME + (ms or 0))
    end,
    timerLoopStart = function() end,
    run = function() _G.SYS_RUN_CALLED = true end
}
_G.sys = sys   -- main 会重新 _G.sys = require("sys")，返回同一个表

function run_until(limit)
    local steps = 0
    while true do
        local nextwake = nil
        local i = 1
        while i <= #TASKS do
            local t = TASKS[i]
            if coroutine.status(t.co) ~= "dead" then
                if t.wake <= SYS_TIME then
                    local ok, res = coroutine.resume(t.co, SYS_TIME)
                    if not ok then
                        error("task error at " .. tostring(SYS_TIME) .. ": " .. tostring(res))
                    end
                    if coroutine.status(t.co) ~= "dead" then
                        t.wake = res or SYS_TIME
                    end
                end
                if coroutine.status(t.co) ~= "dead" then
                    if not nextwake or t.wake < nextwake then nextwake = t.wake end
                end
            end
            i = i + 1
        end
        if not nextwake then break end
        if nextwake > limit then break end
        if nextwake > SYS_TIME then SYS_TIME = nextwake end
        steps = steps + 1
        if steps > 100000 then error("scheduler stuck") end
    end
    if SYS_TIME < limit then SYS_TIME = limit end
end

-- UI 桩(只关心状态栏/配置页/仪表清屏调用)
UI = { dashOn = false, cfgOn = false, sta = nil, staColor = nil, cfgSta = nil, cfgColor = nil,
       clearMsg = nil, clearColor = nil, lastInfo = nil }
function setSta(txt, color) UI.sta = txt; UI.staColor = color end
function setCfgSta(txt, color) UI.cfgSta = txt; UI.cfgColor = color end
function dashShow(on) UI.dashOn = on and true or false end
function configShow(on) UI.cfgOn = on and true or false end
function dashVisible() return UI.dashOn end
function cfgVisible() return UI.cfgOn end
function dashClear(msg, color) UI.clearMsg = msg; UI.clearColor = color end
function updateDash(info) UI.lastInfo = info end
function uiTick(dt) end
function refreshCfg() end
function uiThemeGet()
    return { bg = "0b1015", panel = "151e27", track = "1e2a35", text = "e8f1f6", dim = "74848f",
             accent = "00c896", amber = "f5a623", green = "36c26e", orange = "ff9f43",
             red = "e0555a", stale = "3c4a57", spark = "c6f5e6", sparkBoost = "ff4bd8" }
end

-- nbdash 桩
HANDLERS = {}
NB = { connectCount = 0, stopCount = 0, pairCount = 0, scanCount = 0,
       connectedFlag = false, stateVal = 0, lastTarget = nil, lastCred = nil }
nbdash = {
    STATE_READY = 3,
    on = function(ev, fn) HANDLERS[ev] = fn end,
    scan = function(ms) NB.scanCount = NB.scanCount + 1; return true, 1 end,
    stop_scan = function() end,
    cred = function(name, key) NB.lastCred = name end,
    connect = function(name, mac) NB.connectCount = NB.connectCount + 1; NB.lastTarget = name; return true, 1 end,
    stop = function() NB.stopCount = NB.stopCount + 1; NB.connectedFlag = false; NB.stateVal = 0 end,
    connected = function() return NB.connectedFlag end,
    state = function() return NB.stateVal end,
    pair = function() NB.pairCount = NB.pairCount + 1; return true end,
    target = function() return NB.lastTarget end,
    peer = function() return nil end,
    info = function()
        return { speed = 0, power = 0, battery = 80, voltage = 48, gear = 1,
                 trip = 1, trip_time = 60, range = 30, locked = false }
    end
}
function emit(ev, ...)
    if ev == "connected" then NB.connectedFlag = true; NB.stateVal = 2 end
    if ev == "ready" then NB.stateVal = 3 end
    if ev == "disconnected" then NB.connectedFlag = false; NB.stateVal = 0 end
    local fn = HANDLERS[ev]
    assert(type(fn) == "function", "no handler for " .. tostring(ev))
    fn(...)
end

require = function(m)
    if m == "sys" then return sys end
    if m == "sysplus" then return {} end
    if m == "drv" then return true end
    if m == "ui" then _G.ui = _G.ui or {}; return _G.ui end
    if m == "wlanfuc" then return true end
    error("unexpected require " .. tostring(m))
end
_G.wlanfuc_started = true
"""

VALID_FSKV = {"nb_name": "CAR1", "nb_key": "K" * 32, "nb_mac": "M" * 6}


def boot(initial_fskv):
    os.chdir(ROOT)
    rt = lupa.LuaRuntime(unpack_returned_tuples=True)
    rt.execute("__FSKV_INIT = " + lua_lit(initial_fskv))
    rt.execute(STUBS)
    rt.execute('assert(loadfile("main.lua"))()')
    assert rt.eval("SYS_RUN_CALLED") is True, "main 未调用 sys.run"
    rt.execute("run_until(0)")  # 执行启动任务(sys.taskInit 里的连接/配置决策)
    return rt


def main():
    # ---------- 场景 A: 日常模式 key 已保存, 车辆不在范围内 ----------
    rt = boot(VALID_FSKV)
    assert rt.eval("NB.connectCount") == 1
    assert rt.eval("UI.sta") == "连接 CAR1"
    rt.execute("run_until(19999)")
    assert rt.eval("NB.stopCount") == 0, "20s 前不应停 BLE"
    rt.execute("run_until(20000)")
    assert rt.eval("NB.stopCount") == 1, "20s 未连上应 stop BLE"
    assert rt.eval("UI.sta") == "未找到车辆, 已停止蓝牙重试", rt.eval("UI.sta")
    assert rt.eval("UI.staColor") == 0xe0555a, "报错应为红色"
    assert rt.eval("UI.clearMsg") == "未找到车辆" and rt.eval("UI.clearColor") == 0xe0555a, "仪表清屏应为报错态"
    # 记录写入了事件历史
    assert rt.eval('(function() for _,h in ipairs(hist) do if h:find("连接超时20s") then return true end end return false end)()') is True
    # 停止后不会继续重试
    rt.execute("run_until(40000)")
    assert rt.eval("NB.stopCount") == 1 and rt.eval("NB.connectCount") == 1, "超时停止后不应继续重试"
    print("[W1] 日常模式 key 已保存 + 找不到车: 20s 整停止 BLE 并红字报错, 之后不再重试 OK")

    # 迟到的 disconnected 事件不能覆盖报错 UI
    rt.execute("emit('disconnected', 8)")
    assert rt.eval("UI.sta") == "未找到车辆, 已停止蓝牙重试"
    assert rt.eval("NB.stopCount") == 1
    print("[W2] 停止后迟到 disconnected 事件被忽略, 不覆盖报错 OK")

    # 用户页面上重新选择同一辆车(key 保留): 重新起表, 15s 后再报错
    rt.execute("local ok, msg = applyDevice('AABBCC112233', 'CAR1'); assert(ok, msg)")
    assert rt.eval("NB.connectCount") == 2, "重新保存应重新发起连接"
    assert rt.eval("UI.sta") == "连接 CAR1"
    t0 = rt.eval("SYS_TIME")
    rt.execute(f"run_until({t0 + 19999})")
    assert rt.eval("NB.stopCount") == 1, "新一轮 20s 未到不应停止"
    rt.execute(f"run_until({t0 + 20000})")
    assert rt.eval("NB.stopCount") == 2, "新一轮 20s 到应再次停止"
    assert rt.eval("UI.sta") == "未找到车辆, 已停止蓝牙重试"
    print("[W3] 网页重选车辆 → 重新计时 20s → 仍未找到则再次停止并报错 OK")

    # clearDevice 后不再触发看门狗
    rt.execute("clearDevice()")
    assert rt.eval("UI.sta") == "等待配置"
    stops = rt.eval("NB.stopCount")
    t1 = rt.eval("SYS_TIME")
    rt.execute(f"run_until({t1 + 30000})")
    assert rt.eval("NB.stopCount") == stops, "clearDevice 后看门狗应已取消"
    assert rt.eval("UI.sta") == "等待配置"
    print("[W4] 清除配置后取消看门狗, 不再误报 OK")

    # ---------- 场景 B: 连接成功后断链(车骑走), 15s 重连不上 → 停 BLE ----------
    rt = boot(VALID_FSKV)
    rt.execute("run_until(1000)")
    rt.execute("emit('connected', 247); emit('ready')")
    assert rt.eval("UI.sta") == "在线"
    rt.execute("run_until(2000)")
    rt.execute("emit('disconnected', 0x08)")
    assert rt.eval("UI.sta") == "断开, 自动重连", "正常断链应提示自动重连"
    td = rt.eval("SYS_TIME")
    rt.execute(f"run_until({td + 19999})")
    assert rt.eval("NB.stopCount") == 0, "断链 20s 内不应停止 BLE"
    rt.execute(f"run_until({td + 20000})")
    assert rt.eval("NB.stopCount") == 1, "断链 20s 重连不上应停止 BLE"
    assert rt.eval("UI.sta") == "未找到车辆, 已停止蓝牙重试"
    print("[W5] 在线后断链(车辆远离): 15s 重连不上停止 BLE 并报错 OK")

    # ---------- 场景 C: 正常连接/重连成功, 看门狗不触发 ----------
    rt = boot(VALID_FSKV)
    rt.execute("run_until(800)")
    rt.execute("emit('connected', 247); emit('ready')")
    assert rt.eval("UI.sta") == "在线"
    rt.execute("run_until(3000)")
    # 断链后 2s 内重连上(真实库 1.5s 断链重连节奏)
    rt.execute("emit('disconnected', 0x08)")
    rt.execute("run_until(5000)")
    rt.execute("emit('connected', 247); emit('ready')")
    rt.execute("run_until(40000)")
    assert rt.eval("NB.stopCount") == 0, "20s 内重连成功不应停止 BLE"
    assert rt.eval("UI.sta") == "在线"
    print("[W6] 正常连接/15s 内重连成功: 看门狗被撤销, 不误停 BLE OK")

    # ---------- 场景 D: 首次使用(无 key)不启用看门狗 ----------
    rt = boot({})
    assert rt.eval("UI.sta") == "等待手机配置"
    assert rt.eval("NB.connectCount") == 0
    rt.execute("run_until(30000)")
    assert rt.eval("NB.stopCount") == 0
    assert rt.eval("UI.sta") == "等待手机配置"
    print("[W7] 首次使用无 key: 不启动 BLE / 看门狗不生效 OK")

    # ---------- 场景 E: 首次配对(无 key) → pair_done 后有 key 才启用看门狗 ----------
    rt = boot({})
    rt.execute("run_until(100)")
    assert rt.eval("UI.sta") == "等待手机配置"
    rt.execute("local ok, msg = applyDevice('AABBCC112233', 'NEWCAR'); assert(ok, msg)")
    assert rt.eval("NB.connectCount") == 1
    rt.execute("run_until(20000)")
    assert rt.eval("NB.stopCount") == 0, "首次配对不应用未找到超时"
    # 连上 → 配对 → P 键确认
    rt.execute("emit('connected', 247)")
    assert rt.eval("NB.pairCount") == 1, "无 key 连接后应发起配对"
    rt.execute("emit('pair_ready')")
    rt.execute(f"emit('pair_done', string.rep('N', 32))")
    assert rt.eval('FSKV["nb_key"]') is not None
    # 配对成功后库主动断链 1.5s 重连认证
    tp = rt.eval("SYS_TIME")
    rt.execute("emit('disconnected', 8)")
    rt.execute(f"run_until({tp + 1500})")
    rt.execute("emit('connected', 247); emit('ready')")
    assert rt.eval("UI.sta") == "在线"
    rt.execute(f"run_until({tp + 30000})")
    assert rt.eval("NB.stopCount") == 0, "配对后 20s 内重连认证成功, 不应误停"
    print("[W8] 首次配对完成后才有 key, 重新认证成功不误停 OK")

    # ---------- 场景 F: 5 次会话失败熔断优先, 不被 15s 看门狗误写为未找到 ----------
    rt = boot(VALID_FSKV)
    rt.execute("run_until(500)")
    rt.execute("emit('connected', 247); emit('ready')")
    rt.execute("run_until(1000)")
    for i in range(1, 6):
        # 每次会话失败: fail 事件 → 库主动断链/重连; 前 4 次库自动重连
        rt.execute("emit('fail', '0x5D 超时')")
        if i < 5:
            rt.execute("emit('disconnected', 0x13)")
            rt.execute("emit('connected', 247)")
    assert rt.eval("UI.sta") == "多次失败, 请重新配置", rt.eval("UI.sta")
    # 第 5 次熔断 nbdash.stop() 之后迟到的 disconnected 事件不应覆盖报错
    rt.execute("emit('disconnected', 0x13)")
    assert rt.eval("UI.sta") == "多次失败, 请重新配置"
    s5 = rt.eval("NB.stopCount")
    tf = rt.eval("SYS_TIME")
    rt.execute(f"run_until({tf + 16000})")
    assert rt.eval("NB.stopCount") == s5, "熔断后看门狗应被取消"
    assert rt.eval("UI.sta") == "多次失败, 请重新配置", "熔断报错不被超时覆盖"
    print("[W9] 5 次会话失败熔断后取消看门狗, 报错不被覆盖 OK")

    # ---------- 场景 G: 手机接入 AP 时暂停蓝牙扫描/重试, 离开后恢复 ----------
    rt = boot(VALID_FSKV)
    rt.execute("run_until(2000)")
    assert rt.eval("NB.connectCount") == 1
    rt.execute('SUBS["WLAN_AP_CONNECTED"]("WLAN_AP_CONNECTED")')
    assert rt.eval("NB.stopCount") == 1, "手机接入AP应立即停止扫描中的BLE"
    assert rt.eval("UI.sta") == "手机已接入, 蓝牙已暂停"
    rt.execute('SUBS["WLAN_AP_STA_IP_READY"]("WLAN_AP_STA_IP_READY", "192.168.4.2")')
    rt.execute("run_until(30000)")  # 手机在线期间不得恢复 BLE / 不得触发看门狗
    assert rt.eval("NB.connectCount") == 1 and rt.eval("NB.stopCount") == 1
    assert rt.eval("UI.sta") == "手机已接入, 蓝牙已暂停"
    rt.execute('SUBS["WLAN_AP_DISCONNECTED"]("WLAN_AP_DISCONNECTED")')
    tl = rt.eval("SYS_TIME")
    rt.execute(f"run_until({tl + 1499})")
    assert rt.eval("NB.connectCount") == 1, "手机刚断开应稍等再恢复"
    rt.execute(f"run_until({tl + 1500})")
    assert rt.eval("NB.connectCount") == 2, "手机断开后应恢复蓝牙连接"
    assert rt.eval("UI.sta") == "连接 CAR1"
    print("[W10] 手机接入AP暂停BLE让出射频, 离开后延迟恢复连接 OK")

    # ---------- 场景 H: 手机中途重连, 不误恢复 ----------
    rt = boot(VALID_FSKV)
    rt.execute("run_until(1000)")
    rt.execute('SUBS["WLAN_AP_CONNECTED"]("WLAN_AP_CONNECTED")')
    assert rt.eval("NB.stopCount") == 1
    rt.execute('SUBS["WLAN_AP_DISCONNECTED"]("WLAN_AP_DISCONNECTED")')
    rt.execute("run_until(1500)")
    rt.execute('SUBS["WLAN_AP_CONNECTED"]("WLAN_AP_CONNECTED")')
    rt.execute("run_until(6000)")
    assert rt.eval("NB.connectCount") == 1, "手机重连后应继续保持暂停"
    assert rt.eval("UI.sta") == "手机已接入, 蓝牙已暂停"
    print("[W11] 手机短暂断开又重连时不误恢复蓝牙 OK")

    # ---------- 场景 I: BLE 已连上车(在线), 手机接入不打断 ----------
    rt = boot(VALID_FSKV)
    rt.execute("run_until(500)")
    rt.execute("emit('connected', 247); emit('ready')")
    rt.execute('SUBS["WLAN_AP_CONNECTED"]("WLAN_AP_CONNECTED")')
    assert rt.eval("NB.stopCount") == 0 and rt.eval("UI.sta") == "在线"
    print("[W12] 蓝牙已在线时手机接入不打断连接 OK")

    print("=== 看门狗干跑全部通过 ===")


if __name__ == "__main__":
    main()
