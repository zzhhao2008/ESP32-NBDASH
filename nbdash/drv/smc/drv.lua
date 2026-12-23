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
    freq = 40000000, -- 40MHz (如果失败会自动降频)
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
function setBL(v)
    if v == nil then
        v = 100
    end
    pwm.fade(13, v, 500)
end

sys.timerStart(setBL,500)