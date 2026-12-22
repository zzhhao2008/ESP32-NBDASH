-- QLCD
local lcd_config = {
    width = 320,
    height = 240,
    spi_host = 2,
    mosi_pin = 17, -- MOSI
    clk_pin = 18, -- SCK
    dc_pin = 15, -- D/C
    rst_pin = 16, -- RESET
    cs_pin = 14, -- CS
    freq = 80000000, -- 40MHz (如果失败会自动降频)
    draw_buf_height = 40, -- LVGL绘制缓冲区高度

    -- 屏幕方向配置 (根据您的硬件调整)
    swap_xy = true, -- 交换X/Y轴
    mirror_x = true, -- 水平镜像(与mirror_y组合 = 旋转180°)
    mirror_y = false, -- 垂直镜像

    invert_color = true
}

-- 初始化LCD
local success, err = qlcd.init(lcd_config)

if not success then
    log.error("LCD initialization failed: " .. tostring(err or "unknown error"))
    return
end
qlcd.lvgl_register()

pwm.open(13, 5000, 0)
pwm.fade(13,100,500)

------------------------------------------------------------
-- 四按键: GPIO11/12/38/47, 低电平有效
--   A(11)=上移    B(12)=下移
--   X(38)=重扫/返回    O(47)=确认/关闭
------------------------------------------------------------
local KEY_A, KEY_B, KEY_X, KEY_O = 11, 12, 38, 47

------------------------------------------------------------
-- 按键处理
------------------------------------------------------------
local lastKeyMs = 0

local function setupKeys()
    local pins = { A = KEY_A, B = KEY_B, X = KEY_X, O = KEY_O }
    for k, pin in pairs(pins) do
        gpio.setup(pin, function()
            local t = mcu.ticks()
            if t - lastKeyMs < 200 then return end   -- 软件去抖
            lastKeyMs = t
            sys.publish("KEY_" .. k)
        end, gpio.PULLUP, gpio.FALLING)
        gpio.debounce(pin, 50)
    end
end