-- 事件历史环(错误页可见): { {t=, txt=}, ... } 最新在前
hist = {}
local HIST_MAX = 256

-- LVGL7 的 obj_align 只在调用那一刻按对象当前尺寸算位置:
-- 右上角对齐的 label 建出来是空串(宽 0)时, 左边缘会被贴到屏幕右边,
-- 之后再 set_text 变长就整段溢出屏外被裁掉。所以每次改文本后都要重新 align。
function realignR(o, x, y)
    lvgl.obj_align(o, nil, lvgl.ALIGN_IN_TOP_RIGHT, x, y)
end

function realignC(o, y)
    lvgl.obj_align(o, nil, lvgl.ALIGN_IN_TOP_MID, 0, y)
end

function setVisible(t, visible)
    for _, o in pairs(t) do
        lvgl.obj_set_hidden(o, not visible)
    end
end

------------------------------------------------------------
-- 通用辅助
------------------------------------------------------------
function mkLabel(txt, font, color)
    o = lvgl.label_create(lvgl.scr_act(), nil)
    lvgl.label_set_text(o, txt)
    lvgl.obj_set_style_local_text_font(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, font)
    lvgl.obj_set_style_local_text_color(o, lvgl.LABEL_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(color))
    return o
end

function clamp(v, lo, hi)
    if v < lo then
        return lo
    elseif v > hi then
        return hi
    else
        return v
    end
end

function bootSec()
    return string.format("%.1f", mcu.ticks() / 1000)
end

-- 记录事件历史
function record(txt)
    table.insert(hist, 1, string.format("T+%s  %s", bootSec(), txt))
    if #hist > HIST_MAX then
        table.remove(hist)
    end
end

local BYD_NAME_KEY = "byd_name" -- 电池广播名(FD 开头)
local BYD_MAC_KEY = "byd_mac" -- 电池 BLE MAC(免扫描直连)

-- 保存要连接的设备
function setDev(mac, name)
    pcall(function()
        fskv.set(BYD_NAME_KEY, name)
        if mac then
            fskv.set(BYD_MAC_KEY, mac)
        end
    end)
    STATUS.BAT_MAC = mac
    STATUS.BAT_NAME = name
    log.info("setDev", "MAC", string.toHex(mac), "name", name)
    return true
end

-- 读取要连接的设备
function getDev(initial)
    if initial then
        -- 启动: 有记忆直接定点连接进仪表盘; 否则扫描列表
        local name = fskv.get(BYD_NAME_KEY)
        local mac = fskv.get(BYD_MAC_KEY)
        if type(name) ~= "string" or #name == 0 or mac == nil then
            log.info("no dev mem")
        end

        STATUS.BAT_MAC = mac
        STATUS.BAT_NAME = name
    end
    return STATUS.BAT_MAC, STATUS.BAT_NAME
end

-- 深拷贝
function deepCopy(t)
    if type(t) ~= "table" then
        return t
    end
    local copy = {}
    for k, v in pairs(t) do
        copy[deepCopy(k)] = deepCopy(v)
    end
    return copy
end
