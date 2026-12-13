------------------------------------------------------------
-- UI界面设计和暴露工具
------------------------------------------------------------
function setSta(txt)
    if ui and ui.sta then
        lvgl.label_set_text(ui.sta, txt)
    end
end

local function reg(name, obj)
    if (ui == nil) then
        ui = {}
    end
    if ui[name] ~= nil then
        log.info("UI", "UI元素已存在:", name)
        return
    end
    ui[name] = obj
    return obj
end

local parentNode = lvgl.scr_act()

function buildUI()

end

-- 显示首次配置提示页面
function startConfigScr()
    local scr = parentNode

    local img = lvgl.img_create(scr, nil)
    lvgl.img_set_src(img, "/luadb/cfgbg.png")
    lvgl.obj_set_pos(img, 0, 0)

    -- 使用二维码连接wifi
    local qrcode_w = lvgl.qrcode_create(scr, 100,0xffffff,0x0)
    lvgl.qrcode_update(qrcode_w, "WIFI:T:WPA;S:DASH_" .. STATUS.MAC .. ";P:114514..;;")
    lvgl.obj_align(qrcode_w, lvgl.scr_act(), lvgl.ALIGN_CENTER, -60, 20)

    local qrcode_t = lvgl.qrcode_create(scr, 100,0xffffff,0x0)
    lvgl.qrcode_update(qrcode_t, "http://192.168.4.1/")
    lvgl.obj_align(qrcode_t, lvgl.scr_act(), lvgl.ALIGN_CENTER, 80, 20)
end
