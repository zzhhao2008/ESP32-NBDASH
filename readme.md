# ESP32-NBDASH

在 ESP32-S3 上通过蓝牙**只读**读取九号（Ninebot / Segway）电动二轮车 / 滑板车的实时状态：车速、功率、电压、电量、档位、续航、里程、胎压等。

> 本项目是 [NinebotDash](https://github.com/zyfzsi/NinebotDash) BLE 协议层的独立移植，遵循 GPL-3.0-only（许可证见上游 NinebotDash 仓库，本仓库暂未附带 LICENSE / NOTICE 文件）。
> [soc文档](https://github.com/zzhhao2008/LUATOS_NG/blob/main/docs/nbdash.md)
> 核心底层实现已经集成在 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) 中。提供ESP32-S3的soc包。
> [可用固件 v15](./luatos)（推荐；同时包含 `nbdash` 与 `bydble` 库，并保留 v12 / v13 / v14 历史包）
> ⚠️ v14 把 92KB 后备 Lua 堆静态放在内部 RAM（PSRAM 下未使用却白占），叠加 LVGL 后内部堆不足，WiFi SoftAP 启动会在 `ieee80211_hostap_attach` 空指针崩溃（LoadProhibited / EXCVADDR 0x2c）；带屏幕/AP 配置的工程请务必用 v15。

## 工程结构

```text
ESP32-NBDASH/
├── nbdash/                 九号车机仪表盘示例（LuatOS + LVGL）
│   ├── singletheme/        单主题工程
│   │   ├── minitemplate/   最简 UI 模板，二次开发推荐起点
│   │   ├── ntm/            NTM「熔岩 C1」主题
│   │   ├── apex/           APEX 竞速舱单主题版（multitheme 抽离 + 深度性能优化，带一键预览）
│   │   ├── speedui/        APEX 竞速舱完整版 UI（旧版）
│   │   └── uidesign/       旧版大环仪表 UI
│   ├── multitheme/         多主题工程：NTM / APEX / 默认 / 纯净 四主题热切换与一键预览
│   ├── drv/                公共板卡驱动（smc / smct）
│   └── readme.md           九号示例总说明
├── bydble/uidesign/        比亚迪二轮车电池信息读取 UI 示例
├── luatos/                 ESP32-S3 LuatOS SoC 固件包（v12 / v13 / v14 / v15，带 UI 的工程请用 v15）
└── docs/                   早期 ESP-IDF C 版本历史文档
```

## 九号仪表盘示例

`nbdash/` 下的工程均面向 320×240 QLCD，支持手机 AP 配置页（热点 `DASH_<MAC后4位>`、`http://192.168.4.1/`）进行蓝牙扫描/绑定、OTA 升级与日志查看。

| 入口 | 用途 |
|---|---|
| [`nbdash/readme.md`](./nbdash/readme.md) | 目录导航、快速上手、UI 接口与二次开发说明 |
| [`singletheme/minitemplate/`](./nbdash/singletheme/minitemplate) | 最简模板：保留完整配网 / BLE / OTA / 日志业务，UI 最精简 |
| [`singletheme/ntm/`](./nbdash/singletheme/ntm/README.md) | NTM「熔岩 C1」主题：JBM96 大字号车速、Boost 能量带与辉光、档位准星 |
| [`singletheme/apex/`](./nbdash/singletheme/apex/README.md) | **APEX 竞速舱单主题版**：从 multitheme 抽离，保留一键预览与全部远程配置（无主题切换）；重区域节拍刷新、原生辉光/心跳、粒子池等深度性能优化，8 组干跑测试 |
| [`singletheme/speedui/`](./nbdash/singletheme/speedui) | APEX 竞速舱完整版 UI（旧版）：自定义配色 / 图片、canvas 粒子、锁车车模与动画 |
| [`singletheme/uidesign/`](./nbdash/singletheme/uidesign) | 旧版大环仪表 UI |
| [`multitheme/`](./nbdash/multitheme/readme.md) | 四主题集成工程（NTM / APEX / 默认 / 纯净仪表），手机配置页可热切换并一键预览 |
| [`drv/smc/drv.lua`](./nbdash/drv/smc/drv.lua) | SMC 板驱动：SPI2，背光 GPIO13 |
| [`drv/smct/drv.lua`](./nbdash/drv/smct/drv.lua) | SMCT 板驱动：不同 LCD 脚位，含 GPIO40 LDO 上电与 HOME 键 |

多主题工程已处理热切换 / 预览时的 `zbuff` + canvas 双重释放崩溃，预览模式不再依赖异步入场动画，预览结束会恢复当前主题的最新页面与遥测；手机网页的 `/info` 轮询在已连接时 1 秒一次、未连接时 10 秒一次，`/themes` 不做秒级轮询。详见 [`multitheme/readme.md`](./nbdash/multitheme/readme.md)。

[`singletheme/apex/`](./nbdash/singletheme/apex/README.md) 是 APEX 从 multitheme 抽离后的单主题独立工程：去掉主题管理器与主题切换（`/themes` `/setTheme` `/previewTheme`），保留 `ui.lua` 全局接口、`/theme` 配色、`/upload` 图片、OTA、日志与一键预览（`POST /preview`、`POST /preview/stop`）；性能上把 182×182 速度弧区统一节拍到约 22Hz、辉光与待机心跳改为原生 arc / 8×8 圆点、粒子改对象池并把并发 38→24；一键预览复用同一实例进入演示模式（不建第二棵树/第二块 zbuff，实时遥测仅缓存、结束瞬时回放），并去掉额外 root 容器、热路径重复 `pcall`、看门狗每 8 帧检查、遥测日志 60s 一次；干跑实测怠速零画布重绘、行驶画布画线 −64%。

# ESP32-BYDBLE

在 ESP32-S3 上通过蓝牙读取比亚迪二轮车锂电的电池信息

> [soc文档](https://github.com/zzhhao2008/LUATOS_NG/blob/main/docs/bydble.md)
> 核心底层实现已经集成在 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) 中。提供ESP32-S3的soc包。
> [可用固件 v15](./luatos)（v14 内部 RAM 偏紧，仅作历史包保留）
> UI 示例见 [`bydble/uidesign/`](./bydble/uidesign)

---

> `docs/` 为早期 ESP-IDF C 版本的历史文档；当前实现已迁移至 LuatOS，请以本文档及各示例目录说明为准。
