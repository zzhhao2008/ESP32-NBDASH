// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only
// Ported from NinebotDash NinebotBLETelemetryClient.selectNextField (GPL-3.0-only).

#pragma once

#include <stdint.h>
#include <stdbool.h>

#include "nb_telemetry.h"

#ifdef __cplusplus
extern "C" {
#endif

/** 一次轮询请求 */
typedef struct {
    nb_field_t field;
    uint8_t    board;
    uint8_t    reg;
    uint8_t    len;
} nb_poll_req_t;

void nb_poller_init(void);

/** 连接建立/断开时重置调度状态 */
void nb_poller_reset(void);

/**
 * 选出下一个要读的字段（含冷却与频率控制）。
 * @return true 表示有可读字段，已填入 req
 */
bool nb_poller_next(nb_poll_req_t *req, uint32_t now_ms);

/** 上报上一次读的结果，用于冷却与电压候选切换 */
void nb_poller_result(nb_field_t f, bool ok, uint32_t now_ms);

/** 当前锁定的电压寄存器描述（调试用） */
const char *nb_poller_voltage_source(void);

#ifdef __cplusplus
}
#endif
