-- ============================================================
-- P 档模式动画演示
--
--  ① carimg 从屏幕右侧滑入并淡入（0.5s），停在 (160, 20)
--  ② 屏幕左侧用 JBM96 大号 "P" 表示当前是 P 档
--  ③ 停留 5s 后：carimg 沿原路滑回右侧并淡出（0.5s）
--  ④ 紧接着 "P" 从左侧平移到屏幕正中，中途换成 "0"
--  ⑤ 再停留 5s 后切回原画面：车辆重新从右侧入场，"0" 回到左侧变回 "P"
--  然后无限循环
--
-- 动画走 LVGL 原生 lv_anim（binding: luat_lib_lvgl_anim.c / luat_lib_lvgl_cb.c）。
-- 这里有两处 binding 的约束，代码按它们组织：
--   * lv_anim_start() 会先删掉"同一 var + 同一 exec_cb"的旧动画，而所有 Lua
--     回调的 C 入口都是同一个 luat_lv_anim_exec_cb，所以一个对象同一时刻
--     只能有一段 Lua 动画 —— 位置和透明度必须在同一个 exec_cb 里一起算。
--   * anim_set_exec_cb 会把 Lua 函数 luaL_ref 进 registry。若每段动画都新建
--     闭包，引用会一直留在 registry 里（长期循环会慢慢涨内存）。所以每个
--     对象只创建一次"模板 anim + 回调"，之后反复复用同一模板。
-- ============================================================
PROJECT = "SMC"
VERSION = "1.0.0"

-- sys库是标配
_G.sys = require("sys")
_G.sysplus = require("sysplus")

if wdt then
    wdt.init(15000) -- 初始化watchdog设置为15s
    sys.timerLoopStart(wdt.feed, 3000) -- 3s喂一次狗
end

require "drv"

FONTLIST = {}

------------------------------------------------------------
-- 布局 / 时间参数
------------------------------------------------------------
local SCREEN_W = 320 -- 屏幕宽（drv.lua: 320x240）

local CAR_X, CAR_Y = 160, 20 -- 车辆停留位置（沿用原坐标，想让车再靠左就把 CAR_X 调小）
local CAR_OFF_X = SCREEN_W   -- 场外起点/退场点：图左边缘贴住屏幕右边界，完全不可见
local CAR_ANIM_MS = 500      -- 入场 / 退场 0.5s

local GEAR_DX = 44           -- "P" 在左侧时距屏幕左边的距离
local GEAR_ANIM_MS = 450     -- "P" ↔ "0"、左 ↔ 中 的过渡时长
local HOLD_MS = 5000         -- 每个状态停留 5s

------------------------------------------------------------
-- 主任务
------------------------------------------------------------
sys.taskInit(function()
    FONTLIST.JBM96 = lvgl.font_load("/luadb/JBM96.bin")
    FONTLIST.JBM56 = lvgl.font_load("/luadb/JBM56.bin")
    FONTLIST.OPPOSANS12 = lvgl.font_get("opposans_m_12")
    FONTLIST.OPPOSANS16 = lvgl.font_get("opposans_m_16")
    FONTLIST.OPPOSANS22 = lvgl.font_get("opposans_m_22")

    -- 纯黑背景：disp 底色 + screen 自身背景色都刷一遍（screen 默认带主题底色，只设 disp 不够）
    lvgl.disp_set_bg_color(lvgl.scr_act(), lvgl.COLOR_WHITE)
    lvgl.obj_set_style_local_bg_color(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(0xffffff))
    lvgl.obj_set_style_local_bg_opa(lvgl.scr_act(), lvgl.OBJ_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.OPA_COVER)

    local parent_node = lvgl.scr_act()

    local carimg = lvgl.img_create(parent_node, nil)
    lvgl.img_set_src(carimg, "/luadb/car.png")
    lvgl.obj_set_pos(carimg, CAR_X, CAR_Y)

    -- 左侧档位文字
    local gear = lvgl.label_create(parent_node, nil)
    local gear_font = FONTLIST.JBM96 or FONTLIST.OPPOSANS22
    if gear_font then
        lvgl.obj_set_style_local_text_font(gear, lvgl.LABEL_PART_MAIN,
            lvgl.STATE_DEFAULT, gear_font)
    end
    lvgl.obj_set_style_local_text_color(gear, lvgl.LABEL_PART_MAIN,
        lvgl.STATE_DEFAULT, lvgl.color_hex(0x111111))

    ----------------------------------------------------------
    -- 小工具
    ----------------------------------------------------------
    -- 透明度 0~255，obj_set_style_local_opa_scale 需要整数
    local function set_opa(obj, opa)
        if opa < 0 then
            opa = 0
        elseif opa > 255 then
            opa = 255
        end
        lvgl.obj_set_style_local_opa_scale(obj, lvgl.OBJ_PART_MAIN,
            lvgl.STATE_DEFAULT, math.floor(opa))
    end

    -- 一个对象一个常驻动画器：模板 + 回调只建一次，返回"启动"函数
    -- apply 收到 0~1 的进度（内部把 anim 的 0~1000 归一化），缓动由 path 负责
    -- 模板常驻不释放（两个对象各一份，几十字节），换来循环里零分配
    local function make_animator(obj, apply)
        local tpl = lvgl.anim_create()
        lvgl.anim_set_var(tpl, obj)
        lvgl.anim_set_exec_cb(tpl, function(_, value)
            apply(value / 1000)
        end)
        return function(ms, path)
            lvgl.anim_set_values(tpl, 0, 1000)
            lvgl.anim_set_time(tpl, ms)
            lvgl.anim_set_path_str(tpl, path or "ease_out")
            lvgl.anim_start(tpl)
        end
    end

    ----------------------------------------------------------
    -- 车辆：位移 + 淡入淡出写在同一段动画里
    ----------------------------------------------------------
    local car_state = { x0 = CAR_OFF_X, x1 = CAR_OFF_X, o0 = 0, o1 = 0 }
    local car_run = make_animator(carimg, function(t)
        local s = car_state
        lvgl.obj_set_pos(carimg, math.floor(s.x0 + (s.x1 - s.x0) * t + 0.5), CAR_Y)
        set_opa(carimg, s.o0 + (s.o1 - s.o0) * t + 0.5)
    end)

    -- 直接落到某个状态（动画时长到点后再校正一次，避免最后一帧差 1px）
    local function car_set(x, opa)
        local s = car_state
        s.x0, s.x1, s.o0, s.o1 = x, x, opa, opa
        lvgl.obj_set_pos(carimg, x, CAR_Y)
        set_opa(carimg, opa)
    end

    -- 从 (x0, o0) 滑到 (x1, o1)
    local function car_tween(x0, x1, o0, o1)
        local s = car_state
        s.x0, s.x1, s.o0, s.o1 = x0, x1, o0, o1
        lvgl.obj_set_pos(carimg, x0, CAR_Y)
        set_opa(carimg, o0)
        car_run(CAR_ANIM_MS, "ease_out")
    end

    ----------------------------------------------------------
    -- 档位文字：位移 + 中途换字 + 淡出淡入写在同一段动画里
    ----------------------------------------------------------
    local gear_state = { x0 = 0, y0 = 0, x1 = 0, y1 = 0, text = "", to = nil }
    local gear_run = make_animator(gear, function(t)
        local s = gear_state
        -- 半程透明度≈0 时换字，看不出文字宽度变化
        if s.to and not s.swapped and t >= 0.5 then
            s.swapped = true
            lvgl.label_set_text(gear, s.to)
        end
        lvgl.obj_set_pos(gear,
            math.floor(s.x0 + (s.x1 - s.x0) * t + 0.5),
            math.floor(s.y0 + (s.y1 - s.y0) * t + 0.5))
        local opa = 255
        if s.to then
            -- 前半程 255 → 0，后半程 0 → 255
            opa = (t < 0.5) and (255 - t * 510) or (t * 510 - 255)
        end
        set_opa(gear, opa + 0.5)
    end)

    -- 按对齐方式摆好并读出左上角坐标（lvgl 里 align 只是算一次坐标）
    local function gear_align_pos(align, dx, dy)
        lvgl.obj_align(gear, nil, align, dx, dy)
        return lvgl.obj_get_x(gear), lvgl.obj_get_y(gear)
    end

    -- 直接摆到某个对齐位并同步状态
    local function gear_snap(text, align, dx, dy)
        lvgl.label_set_text(gear, text)
        local s = gear_state
        s.text, s.to, s.swapped = text, nil, false
        s.x0, s.y0 = gear_align_pos(align, dx, dy)
        s.x1, s.y1 = s.x0, s.y0
        set_opa(gear, 255)
    end

    -- 从当前位置移到新的对齐位，半程换成新文字
    local function gear_move(text, align, dx, dy)
        local s = gear_state
        s.x0, s.y0 = lvgl.obj_get_x(gear), lvgl.obj_get_y(gear)
        local keep = s.text
        lvgl.label_set_text(gear, text)          -- 先用新文字量出终点坐标
        s.x1, s.y1 = gear_align_pos(align, dx, dy)
        lvgl.label_set_text(gear, keep)          -- 复位，动画半程再换
        lvgl.obj_set_pos(gear, s.x0, s.y0)
        s.text = text
        s.to = (keep ~= text) and text or nil
        s.swapped = false
        set_opa(gear, 255)
        gear_run(GEAR_ANIM_MS, "ease_out")
    end

    ----------------------------------------------------------
    -- 初始：车在屏幕右侧外、全透明，"P" 在左侧；先播一次入场
    ----------------------------------------------------------
    car_set(CAR_OFF_X, 0)
    gear_snap("P", lvgl.ALIGN_IN_LEFT_MID, GEAR_DX, 0)
    sys.wait(200)

    -- ① 入场：从右侧滑入 + 淡入 0.5s，停在 (160, 20)
    car_tween(CAR_OFF_X, CAR_X, 0, 255)
    sys.wait(CAR_ANIM_MS + 60)
    car_set(CAR_X, 255)

    while true do
        -- ② P 档画面停留 5s
        sys.wait(HOLD_MS)

        -- ③ 车辆原路退出：沿同一条路径滑回右侧并淡出
        car_tween(CAR_X, CAR_OFF_X, 255, 0)
        sys.wait(CAR_ANIM_MS + 60)
        car_set(CAR_OFF_X, 0)

        -- ④ "P" 从左侧过渡到屏幕正中，中途变成 "0"
        gear_move("0", lvgl.ALIGN_CENTER, 0, 0)
        sys.wait(GEAR_ANIM_MS + 60)
        gear_snap("0", lvgl.ALIGN_CENTER, 0, 0)

        -- ⑤ "0" 居中画面停留 5s
        sys.wait(HOLD_MS)

        -- ⑥ 切回去：车辆重新从右侧入场，"0" 同时回到左侧变回 "P"
        --    （两个对象各有一条动画，可以并行跑）
        car_tween(CAR_OFF_X, CAR_X, 0, 255)
        gear_move("P", lvgl.ALIGN_IN_LEFT_MID, GEAR_DX, 0)
        sys.wait(CAR_ANIM_MS + 60)
        car_set(CAR_X, 255)
        gear_snap("P", lvgl.ALIGN_IN_LEFT_MID, GEAR_DX, 0)
        -- 回到 ② 继续循环
    end
end)

-- 启动系统主循环
sys.run()
