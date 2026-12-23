# ESP32-NBDASH

在 ESP32-S3 上通过蓝牙**只读**读取九号（Ninebot / Segway）电动二轮车 / 滑板车的实时状态：车速、功率、电压、电量、档位、续航、里程、胎压等。

> 本项目是 [NinebotDash](https://github.com/zyfzsi/NinebotDash) BLE 协议层的独立移植，遵循 GPL-3.0-only（许可证见上游 NinebotDash 仓库，本仓库暂未附带 LICENSE / NOTICE 文件）。
> [soc文档](https://github.com/zzhhao2008/LUATOS_NG/blob/main/docs/nbdash.md)
> 核心底层实现已经集成在 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) 中。提供ESP32-S3的soc包。
> [可用固件 v14](./luatos)（另保留 v12 / v13 历史包；v14 同时包含 `nbdash` 与 `bydble` 库）

## 仪表盘 UI 与示例工程

`nbdash/` 下为基于 LuatOS + LVGL（320×240 QLCD）的车机仪表盘示例，均支持手机 AP 配置页（热点 `DASH_<MAC后4位>`、`http://192.168.4.1/`）进行蓝牙扫描/绑定、OTA 升级与日志查看。完整说明见 [`nbdash/readme.md`](./nbdash/readme.md)。

| 目录 | 说明 |
|---|---|
| [`minitemplate/`](./nbdash/minitemplate) | 最简 UI 模板，推荐二次开发起点 |
| [`multitheme/`](./nbdash/multitheme/readme.md) | **多主题工程**：NTM / APEX / 默认三套主题，手机配置页可热切换与一键预览（[详细文档](./nbdash/multitheme/readme.md)） |
| [`ntm/`](./nbdash/ntm/README.md) | NTM「熔岩 C1」主题，含浏览器预览与干跑测试（[详细文档](./nbdash/ntm/README.md)） |
| [`speedui/`](./nbdash/speedui) | APEX 竞速舱完整版 UI：自定义配色/图片、粒子动效、点火扫表 |
| [`uidesign/`](./nbdash/uidesign) | 旧版大环仪表 UI |
| [`drv/`](./nbdash/drv) | 公共板卡驱动：`smc/drv.lua`（SPI2 + GPIO13 背光）、`smct/drv.lua`（不同 LCD 脚位 + GPIO40 LDO 上电 + HOME 键） |

打包时按板卡把 `drv/smc/drv.lua` 或 `drv/smct/drv.lua` 复制为 `drv.lua`，与所选示例的 `main.lua`、`ui.lua`、`wlanfuc.lua`、`index.html` 及所需字体/图片一起放入 `/luadb`；固件需含 `nbdash`、`qlcd`、`lvgl`、`httpsrv`、`fskv` 等库。

# ESP32-BYDBLE

在 ESP32-S3 上通过蓝牙读取比亚迪二轮车锂电的电池信息

> [soc文档](https://github.com/zzhhao2008/LUATOS_NG/blob/main/docs/bydble.md)
> 核心底层实现已经集成在 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) 中。提供ESP32-S3的soc包。
> [可用固件 v14](./luatos)
> UI 示例见 [`bydble/uidesign/`](./bydble/uidesign)

---

> `docs/` 为早期 ESP-IDF C 版本的历史文档；当前实现已迁移至 LuatOS，请以本文档及各示例目录说明为准。
