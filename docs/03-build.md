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

> 最低版本要求 **v5.1**：本工程用了 `adc_oneshot` + `adc_cali_curve_fitting`、`ADC_ATTEN_DB_12`、`ble_gattc_write_no_rsp_flat` 等 5.x 才有的 API。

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

`set-target` 会把 `sdkconfig.defaults` 复制成 `sdkconfig`。**如果 `sdkconfig` 已存在，defaults 不会生效**——需要删掉 `sdkconfig`（或 `idf.py fullclean`）后重新 set-target。

首次构建约 3–6 分钟（含 NimBLE 编译）。

产物（工程名 `esp32_nbdash`）：

```
build/esp32_nbdash.bin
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

菜单位置：**Ninebot Dash**（定义在 `main/Kconfig.projbuild`）

| 菜单项 | 符号 | 默认 | 说明 |
|---|---|---|---|
| JSON 输出周期 (ms) | `CONFIG_NB_JSON_PERIOD_MS` | 200 | 输出周期 |
| 寄存器轮询间隔 (ms) | `CONFIG_NB_POLL_INTERVAL_MS` | 40 | 两次请求之间的最小间隔 |
| 单次读请求超时 (ms) | `CONFIG_NB_REQ_TIMEOUT_MS` | 450 | 超时后计入失败冷却 |
| 读取胎压/胎温 | `CONFIG_NB_ENABLE_TIRE` | y | 无胎压模块的车型建议关 |
| 读取档位 | `CONFIG_NB_ENABLE_GEAR` | y | — |
| 读取 NOS 氮气 | `CONFIG_NB_ENABLE_NOS` | n | — |
| 分压比 × 100 | `CONFIG_NB_BAT_DIV_X100` | 200 | 即 2.00，**按实测改** |
| 把 JSON 同时从 UART 输出 | `CONFIG_NB_OUTPUT_UART` | n | 用 UART1（GPIO1/2），与 SDIO 复用 |
| UART 波特率 | `CONFIG_NB_UART_BAUD` | 115200 | 启用 UART 输出时有效 |
| 打印收发原始字节 | `CONFIG_NB_LOG_HEX` | n | 日志量极大，仅排障 |

BLE 相关（不在本工程菜单里，需要去 `Component config → Bluetooth`）：

| 符号 | 值 |
|---|---|
| `CONFIG_BT_ENABLED` | y |
| `CONFIG_BT_NIMBLE_ENABLED` | y |
| `CONFIG_BT_NIMBLE_ROLE_CENTRAL` | y |
| `CONFIG_BT_NIMBLE_ROLE_OBSERVER` | y |
| `CONFIG_BT_NIMBLE_ROLE_PERIPHERAL` | n |
| `CONFIG_BT_NIMBLE_ATT_PREFERRED_MTU` | 247 |

---

## 5. host 侧单元测试（不需要硬件）

`nb_crypto.c` / `nb_framer.c` 是纯 C、零依赖，可在 PC 上单独编译验证。

### 5.1 一键编译运行

需要 gcc 或 clang（Windows 可用 MSYS2 / Git Bash + mingw-w64，或 WSL）。

```bash
cd test
make run
```

等价的手工命令：

```bash
gcc -O2 -Wall -Wextra -std=c11 -I../main \
    ../main/nb_crypto.c ../main/nb_framer.c test_nb_core.c -o nb_test
./nb_test
```

期望输出（节选）：

```
=== ESP32-NBDASH 主机端单元测试 ===
[SHA-1]
[AES-128 ECB]
[KDF]
[明文帧 0x5B]
  frame = 5AA518...
[会话加密帧]
[帧重组]

----------------------------------
PASS 45 / 45
ALL TESTS PASSED
```

用例覆盖：

| 分组 | 内容 |
|---|---|
| SHA-1 | `"abc"`、空串、跨块边界（FIPS 180-1 / RFC 3174 向量） |
| AES-128 | FIPS-197 附录 C.1 与附录 B 向量 |
| KDF | `name_key16` 的「取后 16 字节 + 零填充」，派生结果确定性与雪崩 |
| 明文帧 | 0x5B 帧的构造/解析、尾部形态、广播名不匹配必须失败 |
| 会话帧 | serial 从 2 起、payload 一致、重放拒绝、单 bit 篡改检出、错误 authParam 拒绝、明文降级拒绝 |
| 帧重组 | 3 字节分片重组、垃圾前缀重同步、假同步头 `5A A5 FF`、双帧连发 |

### 5.2 Python 参考实现

`tools/nb_ref.py` 是同一套算法的独立 Python 版本（纯标准库，无依赖），用于交叉验证与现场排障：

```bash
python tools/nb_ref.py vectors      # 算法自检（SHA-1 / AES-128 / KDF）
python tools/nb_ref.py regs         # 打印寄存器表
```

解码一条抓到的帧：

```bash
# 明文帧（serial==0，例如 0x5B 响应）只需广播名
python tools/nb_ref.py decode --name N2GZ1234ABCD5678 --frame 5AA518...

# 加密帧需要 32 字节密钥与 16 字节 authParam
python tools/nb_ref.py decode --key <64位HEX> --ap <32位HEX> --frame 5AA5...
```

生成「车机侧」应答序列（用于离线验证帧重组/解码逻辑，或灌给逻辑分析仪）：

```bash
python tools/nb_ref.py mock --name N2GZ1234ABCD5678 > frames.txt
```

输出每行一个完整十六进制帧：1 条 0x5B 明文响应 + 1 条 0x5D 认证通过 + 13 条读回包（车速、功率、电量、电压、锁车、续航、里程、时长、极速、均速、档位、主电源、胎压）。

---

## 6. 写入凭证的两种方式

### 6.1 正常方式：按 P 键配对（推荐）

见 [README 第 4 节](../README.md#4-首次使用配对)。**串口命令式写入当前未实现**，不做额外承诺。

### 6.2 调试方式：临时硬编码

如果你已有一份可信的 32 字节 hex 密钥与对应广播名，可以跳过 P 键：在 `nb_app.c` 的 `nb_app_start()` 里，`nb_store_load()` 失败之后插入一段（仅调试用，勿提交真实凭证）：

```c
/* --- 临时：手工注入凭证 --- */
static const char *DBG_NAME = "N2GZ1234ABCD5678";
static const char *DBG_SN   = "N2GZ1234ABCD5678";
static const char *DBG_KEY  = "00112233445566778899aabbccddeeff"
                              "00112233445566778899aabbccddeeff";

static int hexval(char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static void dbg_inject(nb_credentials_t *c)
{
    size_t n = strlen(DBG_KEY) / 2;
    memset(c, 0, sizeof(*c));
    strncpy(c->ble_name, DBG_NAME, sizeof(c->ble_name) - 1);
    c->sn_len = (uint8_t)strlen(DBG_SN);
    memcpy(c->sn, DBG_SN, c->sn_len);
    c->key_len = (uint8_t)(n > 32 ? 32 : n);
    for (size_t i = 0; i < c->key_len; i++) {
        c->key[i] = (uint8_t)((hexval(DBG_KEY[i * 2]) << 4) | hexval(DBG_KEY[i * 2 + 1]));
    }
    c->ble_board = 0x04;
    nb_store_save(c);
}
/* --- 结束 --- */
```

然后在 `g_have_cred = nb_store_load(&g_cred);` 之后加：

```c
if (!g_have_cred && strlen(DBG_KEY) == 64) {
    dbg_inject(&g_cred);
    g_have_cred = true;
}
```

> 前提是车机里**已经**是这把密钥。若车机未被配对（`0x5B` 回 idx=0），任何密钥都不会通过 `0x5D`，只能走 P 键流程。

---

## 7. 预期日志

正常启动到出数据（真实 tag 为 `NBDASH` / `NB_STORE` / `NB_BLE` / `NB_SESS` / `NB_POLL`）：

```
I (312) NBDASH: ESP32-NBDASH v1.0.0  build Dec  9 2026 ...
I (325) NB_STORE: 凭证已加载：name=N2GZ1234ABCD5678 snLen=14 keyLen=32 mac=yes
I (330) NBDASH: 凭证已加载：name='N2GZ1234ABCD5678' snLen=14 keyLen=32 mac=yes
I (400) NB_BLE: NimBLE 就绪，地址类型=0
I (410) NB_BLE: 使用已保存地址直连
I (1140) NB_BLE: 已连接，协商 MTU 并发现 NUS…
I (1220) NB_BLE: MTU = 247（有效载荷 244）
I (1240) NB_BLE: 发现 NUS 服务 0x001C-0x0023
I (1290) NB_BLE: 已开启通知（CCCD handle=0x0023）
I (1292) NB_BLE: 链路就绪 MTU=247 有效载荷=244
I (1295) NB_SESS: 发送 0x5B 预通信
I (1296) NB_SESS: tx dst=0x04 cmd=0x5B idx=0x00 len=13 serial=0
I (1420) NB_SESS: 0x5B ok idx=1 sn_len=14
I (1421) NB_SESS: 0x5B 完成，发送 0x5D
I (1422) NB_SESS: tx dst=0x04 cmd=0x5D idx=0x00 len=27 serial=2
I (1500) NB_SESS: 认证通过，进入只读模式
W (1501) NBDASH: [会话] 认证通过，进入只读模式
I (1502) NBDASH: 进入只读遥测模式
{"t":1,"v":0.0,"p":0,"b":87,"u":71.94,"g":2,"lk":1,"on":1,"r":42.0,"d":13.7,"tm":1024,"tp":[4.80,5.00],"tt":[28,25],"mv":8210}
```

> 注意 `serial=0`（0x5B 明文）之后第一帧加密帧的 `serial=2`，不是 1——这是协议规定的「接收端要求 `serial > rx`，且 `rx` 初值为 1」。见 `docs/02-protocol.md`。

配对流程日志：

```
W (5100) NBDASH: 长按 KEY_A：进入配对模式（将覆盖车机现有密钥）
I (5101) NB_SESS: 进入配对模式（等待重新建链后发 0x5B）
I (5400) NB_BLE: 开始扫描：自动发现模式
I (6100) NB_BLE: 发现候选 'N2GZ1234ABCD5678' rssi=-52 (广播含 NUS)
I (6101) NBDASH: 锁定车机广播名 'N2GZ1234ABCD5678'（配对材料）
I (6300) NB_SESS: 0x5B ok idx=0 sn_len=14
I (6301) NB_SESS: 已发送 0x5C，等待车机就绪
W (7300) NBDASH: >>> 车机已就绪，请立即短按车上的 P 键 <<<
I (9800) NB_SESS: 收到 P 键确认，切换到新密钥验证
I (9950) NB_SESS: 配对完成
I (9951) NB_STORE: 凭证已保存：name=N2GZ1234ABCD5678 snLen=14 keyLen=32
```

---

## 8. 常见编译问题

| 报错 | 原因 | 修正 |
|---|---|---|
| `nimble/nimble_port.h: No such file` | 未启用 NimBLE | `CONFIG_BT_NIMBLE_ENABLED=y`，然后 `idf.py fullclean` |
| `ble_gattc_write_no_rsp_flat` 未声明 | IDF < 5.0 | 升级 IDF；v4.4 需改用 `ble_gattc_write_no_rsp` + `os_mbuf` |
| `adc_oneshot_new_unit` 未声明 | IDF < 5.0 | 升级 IDF |
| `ADC_ATTEN_DB_12` 未声明 | IDF < 5.0（旧名为 `ADC_ATTEN_DB_11`） | 升级 IDF，或把 `nb_app.c` 里两处改成 `ADC_ATTEN_DB_11` |
| `adc_cali_create_scheme_curve_fitting` 未声明 | 芯片不支持曲线拟合 | S3 支持；若换芯片，改用 `..._line_fitting` |
| `undefined reference to 'nb_xxx'` | `main/CMakeLists.txt` 的 `SRCS` 漏文件 | 检查 `SRCS` 列表 |
| `'BLE_ERR_REM_USER_CONN_TERM' undeclared` | 忘了 include | `nb_ble.c` 已包含 `host/ble_hs.h` |
| `region dram0_0_seg overflowed` | 缓冲太大 | 减小 `NB_RX_BUF`（默认 512 已足够） |
| `CMake Error: Could not find... bt` | 组件名写错 | IDF 5.x 的 NimBLE 属于 `bt` 组件，本工程 `REQUIRES bt` 即可 |

---

## 9. 固件体积参考

| 配置 | 大小（估算，未实测） |
|---|---|
| 默认（NimBLE Central + ADC + LEDC） | ~800–850 KB |
| 关闭日志、关闭胎压轮询 | ~780 KB |

默认分区表 `Single app large`（1.5 MB app）足够，无需自定义分区。

NVS 只占一个 24 KB 分区中的一小块，凭证约 100 字节。
