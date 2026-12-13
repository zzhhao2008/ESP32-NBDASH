# ESP32-NBDASH

在 ESP32-S3 上通过蓝牙**只读**读取九号（Ninebot / Segway）电动二轮车 / 滑板车的实时状态：车速、功率、电压、电量、档位、续航、里程、胎压等，并以 JSON 形式从串口输出。

> 本项目是 [NinebotDash](https://github.com/zyfzsi/NinebotDash) BLE 协议层的独立移植，遵循 GPL-3.0-only（详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)）。
> **运行期只发送 `cmd = 0x01` 读寄存器指令，绝不写入任何控车/改参命令。**
> [soc文档](https://github.com/zzhhao2008/LUATOS_NG/blob/main/docs/nbdash.md)
> 核心底层实现已经集成在 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) 中。提供ESP32-S3的soc包。
> [可用固件 v12](./luatos)

# ESP32-BYDBLE

在 ESP32-S3 上通过蓝牙读取比亚迪二轮车锂电的电池信息

> [soc文档](https://github.com/zzhhao2008/LUATOS_NG/blob/main/docs/bydble.md)
> 核心底层实现已经集成在 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) 中。提供ESP32-S3的soc包。
> [可用固件 v13](./luatos)