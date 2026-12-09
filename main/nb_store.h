// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only

#pragma once

#include <stdbool.h>

#include "esp_err.h"
#include "nb_session.h"

#ifdef __cplusplus
extern "C" {
#endif

/** 初始化 NVS（会自动处理分区满/版本不匹配） */
esp_err_t nb_store_init(void);

/** 读取凭证；无凭证返回 false */
bool nb_store_load(nb_credentials_t *cred);

/** 保存凭证 */
esp_err_t nb_store_save(const nb_credentials_t *cred);

/** 清除凭证 */
esp_err_t nb_store_erase(void);

#ifdef __cplusplus
}
#endif
