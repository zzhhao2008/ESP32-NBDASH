// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only
//
// 唯一硬件耦合点：换板只改本文件。
// 引脚来源：GPIOTO.xlsx（主板_V2 / S3_V2）；详见 docs/01-hardware.md

#pragma once

/* ---------------- LCD（8 pin FPC，SPI，无 MISO） ---------------- */
/* 本版本不驱动屏幕，仅保留定义，便于后续接入 */

#define NB_PIN_LCD_BL    13   /* 背光 */
#define NB_PIN_LCD_CS    14
#define NB_PIN_LCD_DC    15   /* 表中记作 AD */
#define NB_PIN_LCD_RST   16
#define NB_PIN_LCD_MOSI  17   /* 表中记作 SDA */
#define NB_PIN_LCD_SCK   18   /* 表中记作 SCL */

/* ---------------- 板载外设 ---------------- */

#define NB_PIN_BEEP      9    /* 蜂鸣器，经三极管驱动 */
#define NB_PIN_VBUS_DET  6    /* USB 插入检测 */
#define NB_PIN_BAT_ADC   7    /* 电池分压 → ADC1_CH6 */

/* ---------------- 按键 ---------------- */

#define NB_PIN_KEY_A     11
#define NB_PIN_KEY_B     12
#define NB_PIN_KEY_X     38
#define NB_PIN_KEY_O     47
#define NB_PIN_ACC       48

/* ---------------- 可选：UART1 数据输出（与 SDIO 复用） ---------------- */

#define NB_UART_NUM      1
#define NB_PIN_UART_TX   1
#define NB_PIN_UART_RX   2

/* ---------------- 电气特性（推断值，见文档「待实测确认」） ---------------- */

/** 按键有效电平：0 = 低有效（上拉），1 = 高有效（下拉） */
#define NB_KEY_ACTIVE_LEVEL   0

/** 蜂鸣器有效电平（经 NPN 三极管时通常为 1） */
#define NB_BEEP_ACTIVE_LEVEL  1

/** 蜂鸣器频率（有源/无源蜂鸣器都适用） */
#define NB_BEEP_FREQ_HZ       2700

/** USB 插入检测有效电平（待实测） */
#define NB_VBUS_DET_ACTIVE_LEVEL 1

/** 电池 ADC 通道（GPIO7 = ADC1_CH6） */
#define NB_BAT_ADC_UNIT      1
#define NB_BAT_ADC_CHANNEL   6
