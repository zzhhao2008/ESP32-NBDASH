// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/** 启动应用（初始化外设、NVS、BLE，并创建主循环任务） */
void nb_app_start(void);

#ifdef __cplusplus
}
#endif
