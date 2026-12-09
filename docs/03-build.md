# 03 · 构建、烧录与配置

---

## 1. 环境准备

### 1.1 安装 ESP-IDF

任选其一：

**A. 官方安装器（推荐 Windows）**

下载 [ESP-IDF Installer](https://dl.espressif.com/dl/esp-idf/)，选择 **v5.2.x** 或 **v5.3.x**，勾选 ESP32-S3 支持。

**B. Git 手动安装**

```bash
git clone -b v5.2.3 --recursive https://github.com/espressif/esp-idf.git
cd esp-idf
./install.bat esp32s3
```

### 1.2 激活环境

每次打开新终端都要执行：

```bat
C:\Espressif\frameworks\esp-idf-v5.2.3\export.bat
```

验证：

```bat
idf.py --version
```

---

## 2. 构建

```bat
cd D:\works\ESP32-NBDASH
idf.py set-target esp32s3
idf.py build
```

首次构建约 3–6 分钟（含 NimBLE 与 mbedtls 编译）。

产物：

```
build/ESP32-NBDASH.bin
build/bootloader/bootloader.bin
build/partition_table/partition-table.bin
```

---

## 3. 烧录

板子通过 USB-C 连接，识别为 `USB 串行设备 (COMx)` 或 `USB JTAG/serial debug unit`。

```bat
idf.py -p COM5 flash monitor
```

- 若不识别：按住 `BOOT` 再插线，进入下载模式，烧完按 `RST`；
- 退出 monitor：`Ctrl + ]`；
- 只烧不监控：`idf.py -p COM5 flash`。

常用辅助命令：

```bat
idf.py -p COM5 erase-flash      :: 全片擦除（含 NVS 凭证）
idf.py -p COM5 app-flash        :: 只烧应用，保留 NVS
idf.py size                     :: 查看固件占用
```

---

## 4. 配置项（menuconfig）

```bat
idf.py menuconfig
```

菜单位置：`NBDASH Configuration`

| 配置项 | 默认 | 说明 |
|---|---|---|
| Output baud rate | 115200 | UART1 输出波特率（启用 UART 输出时） |
| Emit JSON to USB console | `y` | JSON 打到 USB-Serial-JTAG |
| Emit JSON to UART1 (GPIO1) | `n` | 与 SDIO 复用，用 SD 卡时必须关 |
| JSON period (ms) | 200 | 输出周期 |
| Poll interval (ms) | 40 | 轮询间隔 |
| Request timeout (ms) | 450 | 单请求超时 |
| Enable tire pressure polling | `y` | 无胎压传感器的车建议关 |
| Enable gear polling | `y` | — |
| Enable NOS polling | `n` | — |
| Battery divider ratio ×100 | 200 | 即 2.00，按实测改 |
| Log level | INFO | `DEBUG` 会打印每帧十六进制 |

也可以用 `sdkconfig.defaults` 批量管理（已预置合理默认值）。

---

## 5. host 侧单元测试（不需要硬件）

`nb_crypto.c` / `nb_framer.c` 是纯 C、零依赖，可在 PC 上单独编译验证。

### 5.1 用 gcc 编译

```bash
cd test
gcc -O2 -Wall -Wextra -std=c11 -I../main \
    ../main/nb_crypto.c ../main/nb_framer.c test_nb_core.c -o nb_test
./nb_test
```

期望输出：

```
[PASS] sha1 vector
[PASS] aes128 ecb vector
[PASS] derive key
[PASS] precomm roundtrip
[PASS] session frame roundtrip
[PASS] framer split/merge
ALL TESTS PASSED
```

### 5.2 Python 参考实现

`tools/nb_ref.py` 是同一套算法的 Python 版本，用于：

- 生成测试向量（`python nb_ref.py vectors`）；
- 与设备日志逐字节比对（`python nb_ref.py decode <hex帧> <key> <authparam>`）；
- 在没有车的情况下，用 Mock 模式验证调度逻辑（`python nb_ref.py mock`）。

```bash
python tools/nb_ref.py vectors
```

---

## 6. 手动写入凭证（跳过 P 键配对）

适用于已有一份可信 32 字节 hex 凭证的场景。

### 6.1 通过串口命令

设备启动后（任一状态），在 monitor 里输入一行：

```
nbkey <SN> <32字节hex> <广播名>
```

例：

```
nbkey N4GSD2501A1234 0f1e2d3c4b5a69788796a5b4c3d2e1f0 N4GSD2501A1234
```

写入成功后自动重启。

### 6.2 代码内硬编码（仅调试）

修改 `nb_store.c` 的 `nb_store_defaults()`，把 `NB_DEFAULT_SN` / `NB_DEFAULT_KEY_HEX` / `NB_DEFAULT_NAME` 填上，首次启动自动落盘。

> ⚠️ 不要把真实凭证提交进公开仓库。

---

## 7. 预期日志

正常启动到出数据：

```
I (312) NBDASH: ESP32-NBDASH v1.0.0  build Dec  9 2026
I (318) NBDASH: board: S3_V2  flash 8MB  heap 268KB
I (325) NB_STORE: credential loaded: sn=N4GS...A1234 name=N4GS...A1234
I (340) NB_BLE: scanning (active, 100ms/50ms)...
I (1820) NB_BLE: found N4GSD2501A1234 rssi=-52 proto=3
I (1835) NB_BLE: connecting...
I (2160) NB_BLE: connected, mtu=247
I (2178) NB_SESS: tx 0x5B (13B)
I (2295) NB_SESS: 0x5B ok idx=1 snLen=14
I (2296) NB_SESS: tx 0x5D (27B)
I (2410) NB_SESS: authenticated -> READY
I (2504) NB_TEL: speed=0.0 power=0
I (2504) NB_SINK: {"t":2503,"v":0.0,"p":0,"b":87,"u":71.94,...}
```

配对流程日志：

```
I (5100) NB_PAIR: 0x5B idx=0 -> need pairing
I (5102) NB_PAIR: tx 0x5C (45B)
I (6120) NB_PAIR: vehicle ready (idx=0) -> 请短按车上 P 键
W (6121) NB_BEEP: beep x2
I (9480) NB_PAIR: P key confirmed (idx=1)
I (9482) NB_PAIR: verify 0x5D
I (9600) NB_PAIR: paired ok, credential saved
```

---

## 8. 常见编译问题

| 报错 | 原因 | 修正 |
|---|---|---|
| `nimble/nimble_port.h: No such file` | 未启用 NimBLE | 确认 `sdkconfig.defaults` 里 `CONFIG_BT_NIMBLE_ENABLED=y`，并 `idf.py fullclean` |
| `ble_gattc_write_no_rsp_flat` 未声明 | 老版本 IDF | IDF ≥5.0 才有；v4.4 请改用 `ble_gattc_write_no_rsp` + `os_mbuf` |
| `adc_oneshot_new_unit` 未声明 | IDF <5.0 | 升级 IDF，或改用 `adc1_get_raw` |
| `undefined reference to nb_...` | `main/CMakeLists.txt` 漏了源文件 | 检查 `SRCS` 列表 |
| `region dram0_0_seg overflowed` | 缓冲太大 | 减小 `NB_RX_BUF`（默认 512 足够） |

---

## 9. 固件体积参考

| 配置 | 大小 |
|---|---|
| 默认（NimBLE + ADC + LEDC） | ~810 KB |
| 关闭日志、关闭胎压 | ~780 KB |

默认分区表 `Single app large`（1.5 MB app）足够，无需自定义分区。

NVS 只占一个 24 KB 分区中的一小块，凭证约 100 字节。
