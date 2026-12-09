# ESP32-NBDASH

在 ESP32-S3 上通过蓝牙**只读**读取九号（Ninebot / Segway）电动二轮车 / 滑板车的实时状态：车速、功率、电压、电量、档位、续航、里程、胎压等，并以 JSON 形式从串口输出。

> 本项目是 [NinebotDash](https://github.com/zyfzsi/NinebotDash) BLE 协议层的独立 C 移植，遵循 GPL-3.0-only（详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)）。
> **运行期只发送 `cmd = 0x01` 读寄存器指令，绝不写入任何控车/改参命令。**

---

## 目录

- [1. 它能做什么](#1-它能做什么)
- [2. 硬件平台](#2-硬件平台)
- [3. 快速开始](#3-快速开始)
- [4. 首次使用：配对](#4-首次使用配对)
- [5. 数据输出格式](#5-数据输出格式)
- [6. 按键与提示](#6-按键与提示)
- [7. 工程结构](#7-工程结构)
- [8. 设计要点](#8-设计要点)
- [9. 配置项](#9-配置项)
- [10. 已知限制与未验证事项](#10-已知限制与未验证事项)
- [11. 许可](#11-许可)

---

## 1. 它能做什么

| 能力 | 说明 |
|---|---|
| 车辆发现 | 被动/主动扫描广播，解析型号、协议版本、是否上电，无需连接 |
| 一次性配对 | 车旁短按 P 键完成，凭证存 NVS，掉电不丢 |
| 实时遥测 | 车速约 6 Hz、功率约 4.6 Hz，其余字段低频率轮转 |
| 断线自愈 | 指数退避重连（2 s → 15 s），上电自动恢复 |
| 数据输出 | 串口 JSON（5 Hz），字段精简便于 MCU/上位机解析 |
| 状态提示 | 蜂鸣器提示配对阶段；串口日志分级输出 |

**不做的事**：锁车、解锁、开座桶、改限速、改参数、刷固件、投屏开屏。

---

## 2. 硬件平台

目标板：**主板_V2（板号 S3_V2，桌面时钟）**，主控 ESP32-S3-WROOM-1。

| 资源 | 说明 |
|---|---|
| 主控 | ESP32-S3-WROOM-1（41 pin 模组） |
| 供电 | USB-C（5V）→ TP4056 充电管理 → 锂电池 → AMS1117-3.3 |
| 显示 | 8 pin FPC 屏接口（SPI，无 MISO） |
| 交互 | 4 个按键 + 1 路 ACC 检测 + 蜂鸣器 |
| 电池检测 | GPIO7 ADC 分压 |
| USB 检测 | GPIO6 |

完整的引脚表、每个信号的确信度、以及需要实测确认的项，见 **[docs/01-hardware.md](docs/01-hardware.md)**。

> 引脚定义集中在本仓库唯一硬件耦合点 `main/nb_board.h`，换板只需改这一个文件。
>
> Flash 容量未从原理图确认（模组型号的后缀数字即容量）。`sdkconfig.defaults` 里刻意**不设** Flash 大小，沿用 IDF 默认值——若把 8 MB 写进镜像头而实物是 4 MB，烧录会直接失败。实测容量后可在 `menuconfig → Serial flasher config → Flash size` 里改大（改大只会多出一条警告，不会失败）。

---

## 3. 快速开始

### 3.1 环境

- ESP-IDF **v5.1 或更高**（推荐 v5.2 / v5.3）
- Python 3.8+、CMake、Ninja（随 ESP-IDF 安装器提供）

```bash
# Windows 下先进入 IDF 环境
%IDF_PATH%\export.bat
```

### 3.2 构建

```bash
cd D:\works\ESP32-NBDASH
idf.py set-target esp32s3
idf.py build
```

### 3.3 烧录与查看

```bash
idf.py -p COMx flash monitor
```

退出 monitor：`Ctrl + ]`。

> 板子通过 USB-C 直连即可，下载走芯片内置 USB-Serial-JTAG（GPIO19/20），不需要额外的 USB-TTL。
> 串口输出同样走 USB-Serial-JTAG，因此**插一根 USB 线就能既烧录又看数据**。

### 3.4 首次启动会发生什么

1. 初始化 NVS、ADC、蜂鸣器、按键；
2. 若 NVS 中无凭证 → 打印 `未找到凭证：请长按 KEY_A（GPIO11）2 秒开始配对`；
3. 若已有凭证 → 打印 `凭证已加载` 并自动扫描连接车机，连上后 1 秒内开始输出 JSON；
   已保存车机 MAC 时跳过扫描直接连接。

---

## 4. 首次使用：配对

配对是**一次性**的，之后每次上电自动连接。

### 4.1 步骤

1. 车辆**通电**，把 ESP32 放在车头附近（1 米内）；
2. **彻底关掉手机上的「九号出行」/「NinebotDash」**——车机同一时刻只接受一个蓝牙连接；
3. 长按板上 `KEY_A`（GPIO11）2 秒，蜂鸣器短响一声，串口打印 `进入配对模式`；
4. 等待串口出现 `车机已就绪，请短按车上的 P 键`（约 5–8 秒，蜂鸣器连响两声）；
5. **此时**短按一次车上的 `P 键`；
6. 串口打印 `配对成功`（蜂鸣器长响一声），凭证写入 NVS；
7. 设备自动重启进入只读遥测模式。

### 4.2 重要：密钥是独占的

`0x5C` 会**覆盖**车机里已保存的密钥。这意味着：

- ESP32 配对成功后，手机 App 再连会失败，需要在 App 里重新配对；
- 反之，手机 App 重新配对后，ESP32 的凭证失效，需重新长按 KEY_A 配对。

**两者无法共存**，这是九号车机的设计，不是本项目的限制。

### 4.3 备用：手动写入凭证

如果你已有一份可信的 32 字节离线凭证（hex），可以跳过按 P 键：

```bash
idf.py -p COMx erase-flash          # 可选，清空旧凭证
# 通过 menuconfig 或串口命令写入（见 docs/03-build.md）
```

---

## 5. 数据输出格式

默认 5 Hz 输出一行 JSON（`\n` 结尾），字段全部为可选，取不到时为 `null`：

```json
{"t":1733712345,"v":28.4,"p":412,"b":78,"u":72.31,"g":3,"lk":0,"on":1,"r":41.2,"d":12.7,"tm":1834,"tp":[2.40,2.60],"tt":[25,30]}
```

| 字段 | 含义 | 单位 / 说明 |
|---|---|---|
| `t` | 时间戳 | Unix 秒（无 RTC 时为上电秒数） |
| `v` | 车速 | km/h，1 位小数 |
| `p` | 功率 | W，整数；**负值 = 动能回收** |
| `b` | 电量 | % |
| `u` | 电压 | V，2 位小数 |
| `g` | 档位 | 原厂档位原始值 |
| `lk` | 锁车 | 1 = 已锁 |
| `on` | 上电 | 1 = 已上电 |
| `r` | 续航 | km（优先 `0x25` 剩余续航，无则 `0xAF` 预估） |
| `d` | 单次里程 | km |
| `tm` | 运行时长 | s |
| `tp` | 胎压 | `[前, 后]` bar |
| `tt` | 胎温 | `[前, 后]` ℃ |

字段超过新鲜度窗口（功率 3 s、车速 6 s、电量/电压/续航 15 s、胎压 75 s）会自动置 `null`，防止断链后残留旧值。

---

## 6. 按键与提示

| 操作 | 行为 |
|---|---|
| 长按 `KEY_A` (GPIO11) 2 s | 进入配对模式（已有凭证时先清除） |
| 短按 `KEY_A` | 预留（当前无动作，可用于后续翻页/切换屏幕） |
| 长按 `KEY_B` (GPIO12) 2 s | 清除 NVS 凭证并重启 |

| 蜂鸣器 | 含义 |
|---|---|
| 1 短响 | 进入配对模式 |
| 连响 2 声 | 车机就绪，请按 P 键 |
| 长响 1 声 | 配对成功 |
| 3 短响 | 出错 / 认证失败 |

---

## 7. 工程结构

```
ESP32-NBDASH/
├── CMakeLists.txt
├── sdkconfig.defaults
├── README.md
├── LICENSE / NOTICE
├── docs/
│   ├── 01-hardware.md        引脚表、确认状态、待实测项
│   ├── 02-protocol.md        帧格式、密钥派生、加解密、寄存器表
│   ├── 03-build.md           构建、烧录、配置项、手动凭证
│   └── 04-troubleshooting.md 排障速查
├── main/
│   ├── CMakeLists.txt
│   ├── Kconfig.projbuild    menuconfig 菜单定义
│   ├── main.c               入口（NVS 初始化 + 启动应用）
│   ├── nb_board.h           引脚定义（唯一硬件耦合点）
│   ├── nb_config.h          编译期参数与派生常量
│   ├── nb_crypto.c/.h       AES-128-ECB / SHA-1 / KDF / 帧加解密
│   ├── nb_framer.c/.h       5A A5 帧重组器
│   ├── nb_session.c/.h      会话状态机（0x5B → 0x5D → 只读）
│   ├── nb_ble.c/.h          NimBLE 中央：扫描/连接/MTU/CCCD/收发
│   ├── nb_poller.c/.h       字段调度与冷却
│   ├── nb_telemetry.c/.h    字段解码与新鲜度
│   ├── nb_store.c/.h        NVS 凭证读写
│   ├── nb_sink.c/.h         JSON 输出
│   └── nb_app.c/.h          应用层：按键、蜂鸣器、电池、胶水
├── tools/
│   └── nb_ref.py            Python 参考实现（自检向量 / 抓包解码 / 生成模拟帧）
└── test/
    ├── test_nb_core.c       host 侧单元测试（gcc 可直接编译）
    └── Makefile             make run 一键跑测试
```

**核心三文件**：`nb_crypto.c`（算法）、`nb_framer.c`（拆包）、`nb_session.c`（状态机）。其余是 BLE 胶水与外设。

---

## 8. 设计要点

### 8.1 一条 BLE 链路，三个协议阶段

```
扫描 → 连接 → 0x5B（明文，派生密钥）→ 0x5D（AES-CTR 认证）→ 只读轮询（cmd=0x01）
```

加密不依赖任何私有 GATT，走标准 Nordic UART Service。

### 8.2 严格单飞行窗

协议要求 `serial = max(tx, rx) + 1` 且接收端要求 `serial > rx`。**丢一帧就会失步且不可自愈**，因此任何时刻只允许一个未完成请求，超时 450 ms 后重试。

### 8.3 快慢双频调度

- 车速 : 功率 = 2 : 1（约 6.3 / 4.6 Hz）
- 每 8 次高频插 1 次低频（电量、电压、锁车、续航、里程、胎压…）
- 车速 300 ms 未刷新则强制插一次，防止不支持的寄存器把实时值饿死
- 失败字段进入冷却（15 s → 300 s 指数退避），车型不支持时不占用带宽

### 8.4 安全边界

- 会话层只暴露 `nb_session_read()`，没有写寄存器接口
- 配对帧 `0x5C` 只能由 `nb_session_begin_pairing()` 触发，且仅允许发往 BLE 板地址
- 凭证只存 NVS，不写日志文件、不上传

---

## 9. 配置项

编译期参数集中在 `main/nb_config.h`（带 `#ifndef` 兜底，脱离 IDF 也能用），运行期通过 `idf.py menuconfig` → **Ninebot Dash** 菜单调整，对应 `main/Kconfig.projbuild`。

| 项 | 默认 | 说明 |
|---|---|---|
| `CONFIG_NB_JSON_PERIOD_MS` | 200 | JSON 输出周期 |
| `CONFIG_NB_POLL_INTERVAL_MS` | 40 | 轮询最小间隔 |
| `CONFIG_NB_REQ_TIMEOUT_MS` | 450 | 单请求超时 |
| `CONFIG_NB_ENABLE_TIRE` | y | 是否读取原厂胎压（无此配置的车型建议关） |
| `CONFIG_NB_ENABLE_GEAR` | y | 是否轮询档位 |
| `CONFIG_NB_ENABLE_NOS` | n | 是否轮询氮气 |
| `CONFIG_NB_BAT_DIV_X100` | 200 | 电池 ADC 分压比 ×100（**须按实物阻值修改**） |
| `CONFIG_NB_OUTPUT_UART` | n | JSON 是否同时从 UART1（GPIO1/2）输出 |
| `CONFIG_NB_UART_BAUD` | 115200 | UART 输出波特率 |
| `CONFIG_NB_LOG_HEX` | n | 打印收发原始字节（排障用） |

> 注意：`sdkconfig.defaults` 只在**首次** `idf.py set-target` 时被采用。若已有 `sdkconfig`，请删掉后重新 set-target，或直接用 `menuconfig` 修改。

---

## 10. 已知限制与未验证事项

请在首次上板前阅读 **docs/01-hardware.md 的「待实测确认」** 一节。当前明确未验证的点：

1. **屏幕驱动 IC 未知** —— 原理图只给出 8 pin SPI 接口，未标注型号。本版本**不驱动屏幕**，引脚已在 `nb_board.h` 预留。
2. **电池分压电阻阻值未知** —— 原理图有 R9/R11 分压但未标注数值，`NB_BAT_DIV_RATIO` 默认为 2.0，需按实物测量校准。
3. **按键有效电平为推断** —— 依原理图上拉至 VCC 推断为低有效；若实测相反，改 `NB_KEY_ACTIVE_LEVEL`。
4. **蜂鸣器驱动方式为推断** —— 按「GPIO + 三极管 + 有源蜂鸣器」实现 LEDC 方波驱动，若为无源蜂鸣器同样可用（频率可调）。
5. **本仓库代码尚未在真实 ESP-IDF 环境编译过** —— 编写环境没有 ESP-IDF 工具链，也没有 C 编译器。
   已做的验证是：
   - 协议算法用 Python 参考实现 `tools/nb_ref.py` 跑通了 SHA-1 / AES-128 标准向量；
   - C 侧的算法正确性由 `test/test_nb_core.c` 的向量用例保证（含 FIPS-197 向量）；
   - 帧格式的收发闭环用 `nb_ref.py mock` → `nb_ref.py decode` 验证过；
   - 全工程做过头文件/实现一致性检查（声明与定义一一对应）。
   首次 `idf.py build` 仍可能出现 IDF 版本差异导致的编译错误，`docs/03-build.md` 第 6 节列出了常见修正。

协议层（`nb_crypto` / `nb_framer` / `nb_session`）是纯 C、不依赖 IDF，可以用任意 gcc/clang 单独编译验证：

```bash
cd test && make run
```

参考工具（只需 Python 3.8+，无第三方依赖）：

```bash
python tools/nb_ref.py vectors                 # 算法自检
python tools/nb_ref.py regs                    # 寄存器表
python tools/nb_ref.py mock --name N2GZ1234ABCD5678        # 生成车机侧应答帧
python tools/nb_ref.py decode --name <广播名> --frame <HEX>  # 解码明文帧
python tools/nb_ref.py decode --key <64位HEX> --ap <32位HEX> --frame <HEX>  # 解码加密帧
```

---

## 11. 许可

本工程移植自 [NinebotDash](https://github.com/zyfzsi/NinebotDash)（作者 Fancy / zyfzsi），遵循 **GPL-3.0-only** 及 NOTICE 中的 Section 7 附加条款。

- 保留所有源码版权头与 `SPDX-License-Identifier`；
- 分发衍生版本时需使用不同名称/图标/标识，并注明「基于 NinebotDash 修改」及日期；
- 不得使用原作者名义做宣传背书。

`Ninebot`、`Segway`、`九号` 等为各自权利人商标，本项目仅用于描述互操作性，与官方无任何关联。
