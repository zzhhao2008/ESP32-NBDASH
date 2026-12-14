-- 干跑：桩替换 lvgl / zbuff / sys / log，把 ui.lua 的构建 + 逐帧 + 显隐 + 锁车/解锁场景全跑一遍
-- 用法：python -c "import lupa;lupa.LuaRuntime(unpack_returned_tuples=True).execute(open('previews/_dryrun_ui.lua').read())"
-- 目的：抓 nil 调用 / 参数类型 / 画布底色字节 / 功率配色 / 场景切换时序
local calls = {}
local function rec(n)
    calls[n] = (calls[n] or 0) + 1
end

local function obj(tag)
    return setmetatable({ tag = tag }, { __tostring = function(o) return "obj:" .. tostring(o.tag) end })
end

local LV = {}
-- 常量
local K = {
    "OBJ_PART_MAIN", "LABEL_PART_MAIN", "ARC_PART_BG", "ARC_PART_INDIC",
    "BAR_PART_BG", "BAR_PART_INDIC", "STATE_DEFAULT", "OPA_TRANSP", "OPA_COVER",
    "ANIM_OFF", "ALIGN_CENTER", "ALIGN_IN_TOP_LEFT", "ALIGN_IN_TOP_RIGHT",
    "ALIGN_IN_TOP_MID", "ALIGN_IN_BOTTOM_LEFT", "ALIGN_OUT_RIGHT_MID",
    "ALIGN_IN_LEFT_MID", "ALIGN_OUT_BOTTOM_MID"
}
for i, k in ipairs(K) do LV[k] = i end

LV.font_get = function(n)
    assert(type(n) == "string", "font_get 需要字符串")
    return { font = n }
end
LV.font_load = function(p)
    assert(type(p) == "string", "font_load 需要路径")
    return { font = p }
end
LV.draw_line_dsc_t = function() return {} end
LV.color_hex = function(v)
    assert(type(v) == "number" and v >= 0 and v <= 0xffffff, "color_hex 需要 0xRRGGBB")
    local r, g, b = (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff
    -- 桩：按 LVGL 16 位真彩存 [低字节, 高字节]，故意和 RGB888 不同，便于验证取样逻辑
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
end

-- 未列出的 API 一律当"存在且返回对象"，覆盖遗漏
setmetatable(LV, {
    __index = function(t, k)
        local f = function(...)
            rec(k)
            local a = ...
            assert(a ~= nil, k .. ": 第一个参数是 nil")
            return a
        end
        rawset(t, k, f)
        return f
    end
})

-- 有语义的桩
LV.scr_act = function() return obj("scr") end
LV.cont_create = function() return obj("cont") end
LV.label_create = function() return obj("label") end
LV.bar_create = function() return obj("bar") end
LV.arc_create = function() return obj("arc") end
LV.img_create = function() return obj("img") end
LV.obj_create = function() return obj("obj") end

-- 位置轨迹：记录每个对象被摆过的 x（验证"小锁从左边滑到正中"这类时序）
local posTrace = setmetatable({}, { __mode = "k" })
local rawSetPos = LV.obj_set_pos
LV.obj_set_pos = function(o, x, y)
    if type(x) == "number" and y ~= nil then
        local t = posTrace[o]
        if not t then
            t = {}
            posTrace[o] = t
        end
        if #t < 60 then t[#t + 1] = x end
    end
    return rawSetPos(o, x, y)
end

-- 可见性轨迹
local hidden = setmetatable({}, { __mode = "k" })
local rawHidden = LV.obj_set_hidden
LV.obj_set_hidden = function(o, h)
    hidden[o] = h and true or false
    return rawHidden(o, h)
end

-- 透明度轨迹（只留最后一次）
local opa = setmetatable({}, { __mode = "k" })
local rawOpa = LV.obj_set_style_local_opa_scale
LV.obj_set_style_local_opa_scale = function(o, part, st, v)
    assert(type(v) == "number" and v >= 0 and v <= 255, "opa_scale 越界: " .. tostring(v))
    opa[o] = v
    return rawOpa(o, part, st, v)
end

local canvasDraw = 0
LV.canvas_create = function()
    local cv = obj("canvas")
    cv.w, cv.h = 0, 0
    return cv
end

local zbuff = { HEAP_AUTO = 1, HEAP_PSRAM = 2, HEAP_SRAM = 0 }
zbuff.create = function(tbl, fill, ty)
    assert(type(tbl) == "table" and #tbl == 3, "zbuff.create 参数错")
    local b = { w = tbl[1], h = tbl[2], bit = tbl[3], pos = 0 }
    b.size = tbl[1] * tbl[2] * 2
    local data = {}
    for i = 1, b.size do data[i] = 0 end
    function b:len() return self.size end
    function b:clear(v)
        rec("zbuff.clear")
        v = v or 0
        for i = 1, self.size do data[i] = v end
    end
    function b:seek(p)
        self.pos = p
        return p
    end
    function b:write(s)
        assert(type(s) == "string", "zbuff.write 需要字符串")
        rec("zbuff.write")
        for i = 1, #s do
            data[self.pos + i] = s:byte(i)
        end
        self.pos = self.pos + #s
        return #s
    end
    function b:toStr(off, len)
        local out = {}
        for i = 1, len do out[i] = data[off + i] or 0 end
        return string.char(table.unpack(out))
    end
    function b:readByte(i) return data[i + 1] end
    return b
end

-- 画线：桩里把颜色真的写进 zbuff(和真机一样)，用来验证底色取样
local bufRef
LV.canvas_set_buffer = function(cv, buf, w, h, cf)
    rec("canvas_set_buffer")
    assert(buf and w == 176 and h == 176, "canvas_set_buffer 参数错")
    cv.buf, cv.w, cv.h, cv.cf = buf, w, h, cf
    bufRef = buf
end
LV.canvas_draw_line = function(cv, pts, cnt, dsc)
    rec("canvas_draw_line")
    canvasDraw = canvasDraw + 1
    assert(cv ~= nil and cv.buf ~= nil, "canvas 未绑定缓冲")
    assert(pts and #pts == cnt and cnt == 2, "points 数量不符")
    for i = 1, cnt do
        assert(type(pts[i][1]) == "number" and pts[i][1] == math.floor(pts[i][1]),
            "点坐标必须是整数")
    end
    for _, f in ipairs({ "color", "width", "opa", "raw_end", "blend_mode",
        "dash_gap", "dash_width", "round_start", "round_end" }) do
        assert(dsc[f] ~= nil, "dsc." .. f .. " 未赋值")
    end
    assert(type(dsc.color) == "number" and dsc.color >= 0 and dsc.color <= 0xffff,
        "dsc.color 必须是 16 位色")
    -- 16 位真彩：[低字节, 高字节]
    local p = pts[1][2] * cv.w + pts[1][1]
    cv.buf:seek(p * 2)
    cv.buf:write(string.char(dsc.color % 256, (dsc.color >> 8) & 0xff))
end

-- 动画桩：exec_cb 立即以起点/终点各跑一次（模拟到位）
local animCount = 0
LV.anim_create = function() animCount = animCount + 1; return obj("anim") end
LV.anim_set_var = function() end
LV.anim_set_exec_cb = function(tpl, fn)
    tpl = tpl or obj("anim")
    rec("anim_set_exec_cb")
    tpl.cb = fn
end
LV.anim_start = function(tpl)
    rec("anim_start")
    if tpl and tpl.cb then
        tpl.cb(nil, 0)
        tpl.cb(nil, 1000)
    end
end

local log = {
    info = function() end,
    warn = function(_, ...) print("[warn]", ...) end,
    error = function(_, ...) print("[err]", ...) end
}

local taskN, waitN = 0, 0
local sys = {
    taskInit = function(fn)
        taskN = taskN + 1
        pcall(fn) -- 同步执行（wait 直接返回）
    end,
    timerLoopStart = function() end,
    wait = function(ms)
        waitN = waitN + 1
        assert(type(ms) == "number" and ms >= 0, "sys.wait 需要毫秒")
    end,
    run = function() end
}
local wdt = { init = function() end, feed = function() end }
local tick = 0
local mcu = { ticks = function() tick = tick + 1; return tick * 40 end }

_G.lvgl, _G.zbuff, _G.log, _G.sys, _G.wdt, _G.mcu = LV, zbuff, log, sys, wdt, mcu
_G.require = function(m)
    if m == "drv" then return true end
    error("unexpected require " .. m)
end
_G.ui = {}

assert(loadfile("ui.lua"))()
assert(ui.cont and ui.dash and ui.arc and ui.spd and ui.unit and ui.state, "buildUI 关键控件缺失")
assert(ui.car and ui.lock, "锁车场景控件缺失")
print("构建 OK: 仪表层/小锁/车模已创建, 动画模板", animCount)

-- 开机先摆锁车画面(小锁 + 车模), 避免连接前黑屏
assert(hidden[ui.dash] == true, "开机时仪表层应藏起来")
assert(hidden[ui.lock] == false and hidden[ui.car] == false, "开机时该先露锁车画面")
assert(posTrace[ui.car] and posTrace[ui.car][#posTrace[ui.car]] == 120, "开机车模应在 x=120")
assert(opa[ui.car] == 255 and opa[ui.lock] == 255, "开机锁车画面应不透明")
print("开机锁车画面 OK: 小锁在左 + 车模在右")

-- 画布底色：必须和页面底色一致(整块铺满后, 缓冲里每个像素都是页面底色)
assert(ui.buf, "粒子缓冲未创建")
local bg16 = lvgl.color_hex(0x0b1015)
assert(bufRef:readByte(0) == (bg16 & 0xff) and bufRef:readByte(1) == ((bg16 >> 8) & 0xff),
    "画布底色与页面底色不一致")
assert(bufRef:readByte(88 * 176 * 2) == (bg16 & 0xff), "画布中段没铺到底色")
print(string.format("画布底色 OK: 0x%04X (页面底色 565), 整块 %d 字节已铺满", bg16, ui.buf:len()))

dashShow(true)
assert(hidden[ui.dash] == true, "无遥测时不该露出仪表")

-- 第一份遥测: 解锁 → 直接出仪表
updateDash({ speed = 0, power = 0, battery = 66, voltage = 47.7, gear = 3,
    trip = 12.3, trip_time = 4980, range = 42.0, locked = false })
assert(hidden[ui.dash] == false, "解锁后仪表应可见")
assert(hidden[ui.car] == true and hidden[ui.lock] == true, "仪表场景不该有车模/小锁")
print("仪表场景 OK")

-- 逐帧：清屏应该用 write 铺 11 次/帧，而不是 clear(0)
local before = calls["zbuff.write"] or 0
for i = 1, 10 do
    updateDash({ speed = 30, power = 520, battery = 66, voltage = 47.7, gear = 3,
        trip = 12.3, trip_time = 4980, range = 42.0, locked = false })
    uiTick(0.033)
end
assert((calls["zbuff.write"] or 0) - before >= 110, "每帧没有按行铺底色")
assert((calls["zbuff.clear"] or 0) <= 2, "还在用 clear(0) 擦画布")
print("逐帧 OK: 画线", canvasDraw, "次, write", calls["zbuff.write"], "次")

-- 功率配色：驱动=橙(0xff9f43) / 回收=绿(0x36c26e)
local lastPwr
local rawBgColor = LV.obj_set_style_local_bg_color
LV.obj_set_style_local_bg_color = function(o, part, st, c)
    if o == ui.pbar and part == LV.BAR_PART_INDIC then lastPwr = c end
    return rawBgColor(o, part, st, c)
end
updateDash({ speed = 0, power = 0, battery = 66, voltage = 49, gear = 3, locked = false })
for i = 1, 40 do uiTick(0.033) end
assert(lastPwr == lvgl.color_hex(0x74848f), "0W 应为灰色")
updateDash({ speed = 30, power = 520, battery = 66, voltage = 47.7, gear = 3, locked = false })
for i = 1, 30 do uiTick(0.033) end
assert(lastPwr == lvgl.color_hex(0xff9f43), "驱动功率应为橙色")
updateDash({ speed = 18, power = -760, battery = 66, voltage = 49, gear = 0, locked = false })
for i = 1, 40 do uiTick(0.033) end
assert(lastPwr == lvgl.color_hex(0x36c26e), "回收功率应为绿色")
print("功率配色 OK: 0W 灰 / 驱动橙 / 回收绿")

-- 锁车: 仪表藏起, 小锁在左(44), 车模在 120, 两层都不透明
posTrace[ui.lock] = nil
posTrace[ui.car] = nil
updateDash({ speed = 0, power = 0, battery = 66, voltage = 49, locked = true, gear = 3 })
assert(hidden[ui.dash] == true, "锁车后仪表层应隐藏")
assert(hidden[ui.lock] == false and hidden[ui.car] == false, "锁车画面应有小锁+车模")
assert(posTrace[ui.lock] and posTrace[ui.lock][#posTrace[ui.lock]] == 44, "小锁应停在左侧 x=44")
assert(posTrace[ui.car] and posTrace[ui.car][#posTrace[ui.car]] == 120, "车模应停在 x=120")
assert(opa[ui.lock] == 255 and opa[ui.car] == 255, "锁车画面两层都该不透明")
local seenCx = false
for _, x in ipairs(posTrace[ui.lock]) do
    if x == 140 then seenCx = true end
end
assert(seenCx, "锁车时小锁应从屏幕正中登场(未见 x=140)")
print("锁车画面 OK: 小锁 140→44, 车模 →120, 仪表已隐藏")

-- 解锁: 小锁滑到正中后消失, 车模退场, 仪表淡入
posTrace[ui.lock] = nil
updateDash({ speed = 0, power = 0, battery = 66, voltage = 49, locked = false, gear = 3 })
assert(hidden[ui.dash] == false, "解锁后仪表层应可见")
assert(hidden[ui.lock] == true and hidden[ui.car] == true, "解锁后小锁/车模应收起")
assert(opa[ui.dash] == 255, "仪表层应淡到全不透明")
local seenCxU = false
for _, x in ipairs(posTrace[ui.lock] or {}) do
    if x == 140 then seenCxU = true end
end
assert(seenCxU, "解锁时小锁应先滑到正中(未见 x=140)")
print("解锁 OK: 小锁 44→140 后消失, 车模退场, 仪表淡入")

-- 显隐 + 断链 + 配置页
dashShow(false)
assert(hidden[ui.dash] == true and hidden[ui.car] == true, "隐藏仪表时两层都该藏")
dashShow(true)
dashClear("离线, 自动重连中…")
configShow(true)
refreshCfg()
setCfgSta("等待手机配置")
configShow(false)
dashShow(true)
updateDash({ speed = 0, power = 0, battery = 66, voltage = 49, locked = false, gear = 3 })
uiTick(0.033)
print("显隐/断链/配置页 OK, dashVisible=", dashVisible(), "cfgVisible=", cfgVisible())
print("全部通过")

------------------------------------------------------------
-- 附加: 把演示程序(previews/main.lua)也跑一遍时间轴
--   sys.taskInit 改成"捕获函数", sys.wait 到预算就抛错退出循环
------------------------------------------------------------
local demoTasks, demoPhase = {}, {}
local inMain = false -- 主循环里再起的任务(场景动画)同步跑完, 主循环本身最后单独跑
sys.taskInit = function(fn)
    demoTasks[#demoTasks + 1] = fn
    if inMain then pcall(fn) end
end
local waitBudget = 3400
sys.wait = function(ms)
    waitBudget = waitBudget - 1
    if waitBudget <= 0 then error("demo-done", 0) end
end
local rawLog = log.info
log.info = function(tag, ...)
    if tag == "nbdash-demo" then demoPhase[#demoPhase + 1] = table.concat({ ... }, " ") end
end
local uiBuilt = ui -- 演示程序会先 ui = {} 再 require "ui", 这里把已建好的界面还回去
require = function(m)
    if m == "drv" then return true end
    if m == "sys" then return sys end
    if m == "sysplus" then return {} end
    if m == "ui" then ui = uiBuilt; return uiBuilt end
    error("unexpected require " .. m)
end
assert(loadfile("previews/main.lua"))()
assert(#demoTasks >= 1, "演示程序没有起任务")
local ok, err
inMain = true
ok, err = pcall(demoTasks[1])
inMain = false
assert(not ok and tostring(err):find("demo%-done"), "演示主循环异常: " .. tostring(err))
log.info = rawLog
print("演示时间轴跑完 " .. (3400 - waitBudget) .. " 帧, 任务数 " .. #demoTasks .. "(主循环 + 场景切换)")

local seen = {}
for _, l in ipairs(demoPhase) do
    local p = l:match("^t=%s*[%d%.]+s%s+(.+)$")
    if p then seen[p] = true end
end
local want = { "锁车静止(车+锁)", "解锁(车退场/小锁消失)", "加速 0→58", "巡航",
    "刹车回收(绿)", "A 档慢行", "停车待机", "高速(红闪+紫红粒子)",
    "低电量减速", "锁车(车进场/小锁靠左)", "离线" }
for _, w in ipairs(want) do
    assert(seen[w], "演示缺少场景: " .. w)
end
assert(#demoTasks >= 5, "演示应至少播 4 段场景切换, 实际任务数 " .. #demoTasks)
print("演示场景齐全(" .. #want .. " 段), 场景切换动画共 " .. (#demoTasks - 1) .. " 段")
print("全部通过")
