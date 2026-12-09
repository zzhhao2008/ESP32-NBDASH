// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only

#include "nb_app.h"

#include <stdio.h>
#include <string.h>

#include "driver/gpio.h"
#include "driver/ledc.h"
#include "driver/uart.h"
#include "esp_err.h"
#include "esp_log.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_cali_scheme.h"
#include "esp_adc/adc_oneshot.h"

#include "nb_ble.h"
#include "nb_board.h"
#include "nb_config.h"
#include "nb_poller.h"
#include "nb_session.h"
#include "nb_sink.h"
#include "nb_store.h"
#include "nb_telemetry.h"

#define TAG "NBDASH"

#define NB_LEDC_MODE   LEDC_LOW_SPEED_MODE
#define NB_LEDC_CH     LEDC_CHANNEL_0
#define NB_LEDC_TIMER  LEDC_TIMER_0
#define NB_LEDC_BITS   LEDC_TIMER_10_BIT
#define NB_LEDC_DUTY   512   /* 10bit 的 50% */

/* ------------------------------------------------------------------ */

static nb_credentials_t g_cred;
static bool             g_have_cred;
static nb_telemetry_t   g_tel;

static bool     g_want_connect = true;
static bool     g_pairing;
static uint32_t g_reconnect_at;
static uint32_t g_backoff = NB_RECONNECT_MIN_MS;

static uint32_t g_last_req;
static uint32_t g_json_next;
static uint32_t g_bat_next;
static int      g_bat_mv = -1;

static adc_oneshot_unit_handle_t g_adc;
static adc_cali_handle_t         g_cali;

static uint32_t g_key_a_since, g_key_b_since;
static bool     g_key_a_fired, g_key_b_fired;

static struct {
    uint8_t  left;
    uint16_t on_ms;
    uint16_t off_ms;
    bool     on_phase;
    bool     active;
    uint32_t next_at;
} BEEP;

static uint32_t app_now(void)
{
    return (uint32_t)(esp_timer_get_time() / 1000);
}

/* ------------------------------------------------------------------ */
/* 蜂鸣器                                                              */
/* ------------------------------------------------------------------ */

static void beep_set(bool on)
{
    uint32_t duty;

    if (on) {
        duty = NB_BEEP_ACTIVE_LEVEL ? NB_LEDC_DUTY : 0;
    } else {
        duty = NB_BEEP_ACTIVE_LEVEL ? 0 : NB_LEDC_DUTY;
    }
    ledc_set_duty(NB_LEDC_MODE, NB_LEDC_CH, duty);
    ledc_update_duty(NB_LEDC_MODE, NB_LEDC_CH);
}

static void beep(uint8_t count, uint16_t on_ms, uint16_t off_ms)
{
    BEEP.left = count;
    BEEP.on_ms = on_ms;
    BEEP.off_ms = off_ms;
    BEEP.on_phase = true;
    BEEP.active = true;
    BEEP.next_at = 0;
}

static void beep_tick(uint32_t now)
{
    if (!BEEP.active) {
        return;
    }
    if ((int32_t)(now - BEEP.next_at) < 0) {
        return;
    }
    if (BEEP.left == 0) {
        beep_set(false);
        BEEP.active = false;
        return;
    }
    if (BEEP.on_phase) {
        beep_set(true);
        BEEP.on_phase = false;
        BEEP.next_at = now + BEEP.on_ms;
        BEEP.left--;
    } else {
        beep_set(false);
        BEEP.on_phase = true;
        BEEP.next_at = now + BEEP.off_ms;
    }
}

/* ------------------------------------------------------------------ */
/* 按键                                                                */
/* ------------------------------------------------------------------ */

static bool key_pressed(int pin)
{
    int level = gpio_get_level((gpio_num_t)pin);
    return NB_KEY_ACTIVE_LEVEL ? (level != 0) : (level == 0);
}

static void nb_app_begin_pairing(void)
{
    ESP_LOGW(TAG, "长按 KEY_A：进入配对模式（将覆盖车机现有密钥）");
    beep(1, 120, 80);
    g_pairing = true;
    g_have_cred = false;

    /* 清空广播名与地址 → BLE 层转入自动发现，由 on_found 回填 */
    memset(g_cred.ble_name, 0, sizeof(g_cred.ble_name));
    g_cred.key_len = 0;
    g_cred.sn_len = 0;
    g_cred.mac_valid = false;
    nb_session_set_credentials(&g_cred);

    nb_session_begin_pairing(app_now());
    nb_ble_set_target(NULL, NULL, false);
    nb_ble_stop();
    g_backoff = NB_RECONNECT_MIN_MS;
    g_reconnect_at = app_now();
}

static void nb_app_clear_credentials(void)
{
    ESP_LOGW(TAG, "长按 KEY_B：清除凭证并重启");
    nb_store_erase();
    beep(3, 60, 60);
    vTaskDelay(pdMS_TO_TICKS(600));
    esp_restart();
}

static void keys_tick(uint32_t now)
{
    if (key_pressed(NB_PIN_KEY_A)) {
        if (g_key_a_since == 0) {
            g_key_a_since = now ? now : 1;
        }
        if (!g_key_a_fired && (now - g_key_a_since) >= NB_KEY_LONG_PRESS_MS) {
            g_key_a_fired = true;
            nb_app_begin_pairing();
        }
    } else {
        g_key_a_since = 0;
        g_key_a_fired = false;
    }

    if (key_pressed(NB_PIN_KEY_B)) {
        if (g_key_b_since == 0) {
            g_key_b_since = now ? now : 1;
        }
        if (!g_key_b_fired && (now - g_key_b_since) >= NB_KEY_LONG_PRESS_MS) {
            g_key_b_fired = true;
            nb_app_clear_credentials();
        }
    } else {
        g_key_b_since = 0;
        g_key_b_fired = false;
    }
}

/* ------------------------------------------------------------------ */
/* 字段映射 / 会话回调                                                 */
/* ------------------------------------------------------------------ */

static nb_field_t field_from_reg(uint8_t board, uint8_t reg)
{
    for (int i = 0; i < NB_F_COUNT; i++) {
        const nb_reg_t *r = nb_field_reg((nb_field_t)i);
        if (r && r->board == board && r->reg == reg) {
            return (nb_field_t)i;
        }
    }
    /* 电压备用探测候选 */
    if (reg == 0x1A && (board == 0x05 || board == 0x06 || board == 0x07)) {
        return NB_F_VOLTAGE;
    }
    if (reg == 0xB1 && board == 0x01) {
        return NB_F_VOLTAGE;
    }
    return NB_F_COUNT;
}

static int sess_write(const uint8_t *data, size_t len)
{
    return nb_ble_write(data, len);
}

static void sess_state(nb_sess_state_t st, const char *msg)
{
    (void)st;
    ESP_LOGI(TAG, "[会话] %s", msg ? msg : "");
}

static void sess_fail(const char *reason)
{
    ESP_LOGW(TAG, "[会话] 失败：%s", reason);
    nb_ble_stop();
}

static void sess_ready(void)
{
    nb_poller_reset();
    beep(1, 60, 60);
    ESP_LOGI(TAG, "进入只读遥测模式");
}

static void sess_read(uint8_t board, uint8_t reg, const uint8_t *payload, uint8_t len)
{
    nb_field_t f = field_from_reg(board, reg);
    bool ok = false;
    uint32_t now = app_now();

    if ((int)f < NB_F_COUNT) {
        ok = nb_telemetry_apply(&g_tel, f, payload, len, now);
    }
    nb_poller_result(f, ok, now);
}

static void sess_timeout(uint8_t board, uint8_t reg)
{
    nb_field_t f = field_from_reg(board, reg);
    if ((int)f < NB_F_COUNT) {
        nb_poller_result(f, false, app_now());
    }
}

static void sess_pair_ready(void)
{
    beep(2, 80, 120);
    ESP_LOGW(TAG, ">>> 车机已就绪，请立即短按车上的 P 键 <<<");
}

static void sess_pair_done(const uint8_t key[32])
{
    const nb_credentials_t *live = nb_session_credentials();

    memcpy(g_cred.key, key, 32);
    g_cred.key_len = 32;
    if (live) {
        memcpy(g_cred.sn, live->sn, sizeof(g_cred.sn));
        g_cred.sn_len = live->sn_len;
    }
    g_have_cred = true;
    g_pairing = false;
    nb_store_save(&g_cred);

    /* 配对拿到名字后转入定点连接，避免下次断链时又去自动发现别的车 */
    nb_ble_set_target(g_cred.ble_name, g_cred.mac_valid ? g_cred.mac : NULL,
                      g_cred.mac_valid);

    beep(1, 300, 100);
    nb_poller_reset();
}

static void sess_pair_fail(const char *reason)
{
    ESP_LOGE(TAG, "配对失败：%s", reason);
    g_pairing = false;
    beep(3, 80, 80);
}

static const nb_session_io_t SESS_IO = {
    .write = sess_write,
    .now_ms = app_now,
    .on_state = sess_state,
    .on_fail = sess_fail,
    .on_ready = sess_ready,
    .on_read = sess_read,
    .on_read_timeout = sess_timeout,
    .on_pair_ready = sess_pair_ready,
    .on_pair_done = sess_pair_done,
    .on_pair_fail = sess_pair_fail,
};

/* ------------------------------------------------------------------ */
/* BLE 回调                                                            */
/* ------------------------------------------------------------------ */

static void on_ble_found(const char *name)
{
    if (!name || name[0] == '\0') {
        return;
    }
    ESP_LOGI(TAG, "锁定车机广播名 '%s'（配对材料）", name);
    memset(g_cred.ble_name, 0, sizeof(g_cred.ble_name));
    strncpy(g_cred.ble_name, name, sizeof(g_cred.ble_name) - 1);
    nb_session_set_credentials(&g_cred);
}

static void on_ble_connected(uint16_t mtu)
{
    ESP_LOGI(TAG, "蓝牙已连接，MTU=%u", mtu);
    g_backoff = NB_RECONNECT_MIN_MS;

    if (nb_ble_peer_addr(g_cred.mac)) {
        g_cred.mac_valid = true;
    }
    nb_session_on_connected(app_now());
}

static void on_ble_disconnected(int reason)
{
    ESP_LOGW(TAG, "蓝牙断开 reason=0x%x", reason);
    nb_session_on_disconnected();
    nb_telemetry_reset(&g_tel);
    nb_poller_reset();

    if (g_pairing) {
        g_reconnect_at = app_now() + 300;
        return;
    }
    g_reconnect_at = app_now() + g_backoff;
    g_backoff *= 2;
    if (g_backoff > NB_RECONNECT_MAX_MS) {
        g_backoff = NB_RECONNECT_MAX_MS;
    }
    ESP_LOGI(TAG, "%u ms 后尝试重连", (unsigned)(g_reconnect_at - app_now()));
}

static void on_ble_data(const uint8_t *data, size_t len)
{
    nb_session_on_data(data, len);
}

/* ------------------------------------------------------------------ */
/* 外设初始化                                                          */
/* ------------------------------------------------------------------ */

static void beep_init(void)
{
    ledc_timer_config_t t = {
        .speed_mode = NB_LEDC_MODE,
        .duty_resolution = NB_LEDC_BITS,
        .timer_num = NB_LEDC_TIMER,
        .freq_hz = NB_BEEP_FREQ_HZ,
        .clk_cfg = LEDC_AUTO_CLK,
    };
    ledc_channel_config_t c = {
        .gpio_num = NB_PIN_BEEP,
        .speed_mode = NB_LEDC_MODE,
        .channel = NB_LEDC_CH,
        .intr_type = LEDC_INTR_DISABLE,
        .timer_sel = NB_LEDC_TIMER,
        .duty = 0,
        .hpoint = 0,
    };
    ledc_timer_config(&t);
    ledc_channel_config(&c);
    beep_set(false);
}

static void keys_init(void)
{
    gpio_config_t cfg = {
        .pin_bit_mask = (1ULL << NB_PIN_KEY_A) | (1ULL << NB_PIN_KEY_B) |
                        (1ULL << NB_PIN_KEY_X) | (1ULL << NB_PIN_KEY_O) |
                        (1ULL << NB_PIN_ACC),
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = NB_KEY_ACTIVE_LEVEL ? GPIO_PULLUP_DISABLE : GPIO_PULLUP_ENABLE,
        .pull_down_en = NB_KEY_ACTIVE_LEVEL ? GPIO_PULLDOWN_ENABLE : GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    gpio_config(&cfg);
}

static void adc_init(void)
{
    adc_oneshot_unit_init_cfg_t u = {
        .unit_id = ADC_UNIT_1,
        .clk_src = ADC_RTC_CLK_SRC_DEFAULT,
        .ulp_mode = ADC_ULP_MODE_DISABLE,
    };
    if (adc_oneshot_new_unit(&u, &g_adc) != ESP_OK) {
        ESP_LOGW(TAG, "ADC 初始化失败，电池检测不可用");
        g_adc = NULL;
        return;
    }

    adc_oneshot_chan_cfg_t ch = {
        .atten = ADC_ATTEN_DB_12,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    adc_oneshot_config_channel(g_adc, NB_BAT_ADC_CHANNEL, &ch);

    adc_cali_curve_fitting_config_t cal = {
        .unit_id = ADC_UNIT_1,
        .chan = NB_BAT_ADC_CHANNEL,
        .atten = ADC_ATTEN_DB_12,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    if (adc_cali_create_scheme_curve_fitting(&cal, &g_cali) != ESP_OK) {
        g_cali = NULL;
    }
}

static int read_bat_mv(void)
{
    int raw = 0;
    int mv = 0;

    if (!g_adc) {
        return -1;
    }
    if (adc_oneshot_read(g_adc, NB_BAT_ADC_CHANNEL, &raw) != ESP_OK) {
        return -1;
    }
    if (g_cali && adc_cali_raw_to_voltage(g_cali, raw, &mv) == ESP_OK) {
        return (int)((float)mv * NB_BAT_DIV_RATIO);
    }
    return (int)((float)raw * 3300.0f / 4095.0f * NB_BAT_DIV_RATIO);
}

static void uart_init(void)
{
#if CONFIG_NB_OUTPUT_UART
    uart_config_t cfg = {
        .baud_rate = CONFIG_NB_UART_BAUD,
        .data_bits = UART_DATA_8_BITS,
        .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT,
    };
    uart_driver_install(NB_UART_NUM, 1024, 1024, 0, NULL, 0);
    uart_param_config(NB_UART_NUM, &cfg);
    uart_set_pin(NB_UART_NUM, NB_PIN_UART_TX, NB_PIN_UART_RX,
                 UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE);
    ESP_LOGI(TAG, "UART%d 输出已启用 TX=GPIO%d", NB_UART_NUM, NB_PIN_UART_TX);
#endif
}

/* ------------------------------------------------------------------ */
/* 主循环                                                              */
/* ------------------------------------------------------------------ */

static void emit_json(uint32_t now)
{
    char buf[256];
    int n = nb_sink_json(buf, sizeof(buf), &g_tel, now, g_bat_mv);

    if (n <= 0) {
        return;
    }
    printf("%s\n", buf);
#if CONFIG_NB_OUTPUT_UART
    uart_write_bytes(NB_UART_NUM, buf, (size_t)n);
    uart_write_bytes(NB_UART_NUM, "\n", 1);
#endif
}

static void app_task(void *arg)
{
    uint32_t now = app_now();
    (void)arg;

    g_last_req = now;
    g_json_next = now + NB_JSON_PERIOD_MS;
    g_bat_next = now;

    for (;;) {
        now = app_now();

        beep_tick(now);
        keys_tick(now);
        nb_session_tick(now);

        if (g_want_connect && (g_have_cred || g_pairing) && !nb_ble_connected() &&
            (int32_t)(now - g_reconnect_at) >= 0) {
            int rc = nb_ble_start();
            if (rc < 0) {
                g_reconnect_at = now + 200;      /* 协议栈未就绪，稍后再试 */
            } else if (rc == 0) {
                g_reconnect_at = now + 500;      /* 已在扫描/连接中 */
            } else {
                g_reconnect_at = now + 8000;     /* 兜底：8s 后仍未连上再试 */
            }
        }

        if (nb_ble_connected() && nb_session_state() == NB_SESS_READY &&
            !nb_session_busy() &&
            (uint32_t)(now - g_last_req) >= NB_POLL_INTERVAL_MS) {
            nb_poll_req_t req;
            if (nb_poller_next(&req, now)) {
                if (nb_session_read(req.board, req.reg, req.len, now) == 0) {
                    g_last_req = now;
                }
            }
        }

        if ((int32_t)(now - g_bat_next) >= 0) {
            g_bat_next = now + NB_BAT_SAMPLE_MS;
            g_bat_mv = read_bat_mv();
        }

        if ((int32_t)(now - g_json_next) >= 0) {
            g_json_next = now + NB_JSON_PERIOD_MS;
            if (nb_session_state() == NB_SESS_READY) {
                emit_json(now);
            }
        }

        vTaskDelay(pdMS_TO_TICKS(20));
    }
}

/* ------------------------------------------------------------------ */

void nb_app_start(void)
{
    static const nb_ble_cb_t BLE_CB = {
        .on_found = on_ble_found,
        .on_connected = on_ble_connected,
        .on_disconnected = on_ble_disconnected,
        .on_data = on_ble_data,
    };

    ESP_LOGI(TAG, "ESP32-NBDASH v%s  build %s %s", NB_VERSION_STR, __DATE__, __TIME__);

    if (nb_store_init() != ESP_OK) {
        ESP_LOGE(TAG, "NVS 初始化失败");
    }

    memset(&g_cred, 0, sizeof(g_cred));
    g_cred.ble_board = 0x04;
    g_have_cred = nb_store_load(&g_cred);
    nb_telemetry_reset(&g_tel);

    beep_init();
    keys_init();
    adc_init();
    uart_init();
    nb_poller_init();

    nb_session_init(&g_cred, &SESS_IO);
    nb_ble_init(&BLE_CB);

    if (g_have_cred) {
        ESP_LOGI(TAG, "凭证已加载：name='%s' snLen=%u keyLen=%u mac=%s",
                 g_cred.ble_name, g_cred.sn_len, g_cred.key_len,
                 g_cred.mac_valid ? "yes" : "no");
        nb_ble_set_target(g_cred.ble_name, g_cred.mac_valid ? g_cred.mac : NULL,
                          g_cred.mac_valid);
    } else {
        ESP_LOGW(TAG, "未找到凭证：请长按 KEY_A（GPIO%d）2 秒开始配对",
                 NB_PIN_KEY_A);
    }

    g_reconnect_at = app_now();

    xTaskCreate(app_task, "nb_app", 4096, NULL, 5, NULL);
}
