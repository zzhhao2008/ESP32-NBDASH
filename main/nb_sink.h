// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only

#pragma once

#include <stddef.h>
#include <stdint.h>

#include "nb_telemetry.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * 把遥测快照序列化为一行 JSON（不含换行）。
 * @param cap     输出缓冲容量，建议 256
 * @param bat_mv  电池电压毫伏，<0 表示无效
 * @return 写入的字符数（不含结尾 '\0'）；缓冲不足时返回 -1
 */
int nb_sink_json(char *out, size_t cap, const nb_telemetry_t *t,
                 uint32_t now_ms, int bat_mv);

#ifdef __cplusplus
}
#endif
