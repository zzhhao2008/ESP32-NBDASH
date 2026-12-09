// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only

#include "nb_poller.h"

#include <string.h>

#include "nb_config.h"
#include "nb_log.h"

#define TAG "NB_POLL"

/* 电压备用探测序列 */
typedef struct {
    uint8_t board;
    uint8_t reg;
    const char *label;
} volt_cand_t;

static const volt_cand_t k_volt[] = {
    { 0x01, 0x33, "DIS 0x01:0x33" },
    { 0x07, 0x1A, "BMS1 0x07:0x1A" },
    { 0x06, 0x1A, "BMS2 0x06:0x1A" },
    { 0x05, 0x1A, "BMS3 0x05:0x1A" },
    { 0x01, 0xB1, "DIS 0x01:0xB1" },
};

#define NB_VOLT_CAND_COUNT ((int)(sizeof(k_volt) / sizeof(k_volt[0])))

/* 低频频段轮转顺序 */
static const nb_field_t k_low_order[] = {
    NB_F_BATTERY, NB_F_VOLTAGE, NB_F_DIS_STATUS,
    NB_F_RANGE_REMAIN, NB_F_RANGE_EST,
    NB_F_TRIP_DIST, NB_F_TRIP_TIME, NB_F_TIRE,
    NB_F_TRIP_MAX, NB_F_TRIP_AVG, NB_F_MAIN_POWER,
};

#define NB_LOW_COUNT ((int)(sizeof(k_low_order) / sizeof(k_low_order[0])))

static struct {
    uint32_t cooldown_until[NB_F_COUNT];
    uint32_t last_ok_ms[NB_F_COUNT];
    uint32_t last_poll_ms[NB_F_COUNT];
    uint8_t  fail_count[NB_F_COUNT];

    uint8_t  hf_step;
    uint8_t  polls_since_low;
    uint8_t  low_idx;

    int      volt_idx;
    bool     volt_locked;
} P;

void nb_poller_init(void)
{
    memset(&P, 0, sizeof(P));
    P.volt_idx = 0;
}

void nb_poller_reset(void)
{
    uint32_t keep_volt = P.volt_locked ? (uint32_t)P.volt_idx : 0;

    memset(&P, 0, sizeof(P));
    P.volt_locked = (keep_volt != 0);
    P.volt_idx = (int)keep_volt;
}

static bool field_enabled(nb_field_t f)
{
    switch (f) {
    case NB_F_TIRE:
        return CONFIG_NB_ENABLE_TIRE != 0;
    case NB_F_GEAR:
        return CONFIG_NB_ENABLE_GEAR != 0;
    case NB_F_NOS:
        return CONFIG_NB_ENABLE_NOS != 0;
    default:
        return true;
    }
}

static bool ready(nb_field_t f, uint32_t now)
{
    if (!field_enabled(f)) {
        return false;
    }
    return (int32_t)(now - P.cooldown_until[f]) >= 0;
}

static void fill(nb_poll_req_t *req, nb_field_t f, uint32_t now)
{
    const nb_reg_t *r = nb_field_reg(f);

    req->field = f;
    req->board = r->board;
    req->reg = r->reg;
    req->len = r->len;

    if (f == NB_F_VOLTAGE) {
        if (P.volt_idx < 0 || P.volt_idx >= NB_VOLT_CAND_COUNT) {
            P.volt_idx = 0;
        }
        req->board = k_volt[P.volt_idx].board;
        req->reg = k_volt[P.volt_idx].reg;
        req->len = 2;
    }
    P.last_poll_ms[f] = now;
}

bool nb_poller_next(nb_poll_req_t *req, uint32_t now_ms)
{
    if (!req) {
        return false;
    }

    /* 1. 车速防饿死 */
    if (ready(NB_F_SPEED, now_ms) &&
        (P.last_ok_ms[NB_F_SPEED] == 0 ||
         (uint32_t)(now_ms - P.last_ok_ms[NB_F_SPEED]) >= NB_SPEED_STARVE_MS)) {
        P.polls_since_low++;
        fill(req, NB_F_SPEED, now_ms);
        return true;
    }

    /* 2. 档位 */
    if (CONFIG_NB_ENABLE_GEAR && ready(NB_F_GEAR, now_ms) &&
        (P.last_poll_ms[NB_F_GEAR] == 0 ||
         (uint32_t)(now_ms - P.last_poll_ms[NB_F_GEAR]) >= NB_GEAR_INTERVAL_MS)) {
        P.polls_since_low++;
        fill(req, NB_F_GEAR, now_ms);
        return true;
    }

    /* 3. 氮气 */
    if (CONFIG_NB_ENABLE_NOS && ready(NB_F_NOS, now_ms) &&
        (P.last_poll_ms[NB_F_NOS] == 0 ||
         (uint32_t)(now_ms - P.last_poll_ms[NB_F_NOS]) >= NB_NOS_INTERVAL_MS)) {
        P.polls_since_low++;
        fill(req, NB_F_NOS, now_ms);
        return true;
    }

    /* 4. 每 8 次高频插 1 次低频 */
    if (P.polls_since_low >= NB_HF_PER_LF) {
        for (int i = 0; i < NB_LOW_COUNT; i++) {
            int idx = (P.low_idx + i) % NB_LOW_COUNT;
            nb_field_t f = k_low_order[idx];
            if (ready(f, now_ms)) {
                P.low_idx = (uint8_t)((idx + 1) % NB_LOW_COUNT);
                P.polls_since_low = 0;
                fill(req, f, now_ms);
                return true;
            }
        }
    }

    /* 5. 车速:功率 = 2:1 */
    nb_field_t hf[2];
    if ((P.hf_step % 3) != 2) {
        hf[0] = NB_F_SPEED;
        hf[1] = NB_F_POWER;
    } else {
        hf[0] = NB_F_POWER;
        hf[1] = NB_F_SPEED;
    }
    P.hf_step++;
    for (int i = 0; i < 2; i++) {
        if (ready(hf[i], now_ms)) {
            P.polls_since_low++;
            fill(req, hf[i], now_ms);
            return true;
        }
    }

    /* 6. 高频都不可用，退回任意低频 */
    for (int i = 0; i < NB_LOW_COUNT; i++) {
        int idx = (P.low_idx + i) % NB_LOW_COUNT;
        nb_field_t f = k_low_order[idx];
        if (ready(f, now_ms)) {
            P.low_idx = (uint8_t)((idx + 1) % NB_LOW_COUNT);
            P.polls_since_low = 0;
            fill(req, f, now_ms);
            return true;
        }
    }
    return false;
}

void nb_poller_result(nb_field_t f, bool ok, uint32_t now_ms)
{
    if ((int)f < 0 || f >= NB_F_COUNT) {
        return;
    }

    if (ok) {
        P.fail_count[f] = 0;
        P.cooldown_until[f] = 0;
        P.last_ok_ms[f] = now_ms;
        if (f == NB_F_VOLTAGE) {
            P.volt_locked = true;
            NB_LOGI(TAG, "已锁定电压寄存器：%s", k_volt[P.volt_idx].label);
        }
        return;
    }

    P.fail_count[f]++;
    if (f == NB_F_VOLTAGE && !P.volt_locked) {
        if (P.volt_idx + 1 < NB_VOLT_CAND_COUNT) {
            P.volt_idx++;
            NB_LOGW(TAG, "电压寄存器回值无效，切换到 %s", k_volt[P.volt_idx].label);
            return; /* 立即重试下一个候选，不进入冷却 */
        }
    }

    uint32_t cd = NB_COOLDOWN_MIN_MS;
    for (uint8_t i = 1; i < P.fail_count[f] && cd < NB_COOLDOWN_MAX_MS; i++) {
        cd *= 2;
    }
    if (cd > NB_COOLDOWN_MAX_MS) {
        cd = NB_COOLDOWN_MAX_MS;
    }
    P.cooldown_until[f] = now_ms + cd;

    NB_LOGW(TAG, "字段 %s 读取失败（第 %u 次），冷却 %u ms",
            nb_field_name(f), P.fail_count[f], (unsigned)cd);
}

const char *nb_poller_voltage_source(void)
{
    return k_volt[P.volt_idx].label;
}
