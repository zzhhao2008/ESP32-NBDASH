# nbdash 示例与模板

`nbdash/` 存放基于 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) `nbdash` 蓝牙库的九号（Ninebot / Segway）车机仪表盘示例，面向 320×240 QLCD。底层运行期只发送读寄存器指令，UI 工程只负责显示与配置，不写入控车 / 改参命令。

## 目录导航

```text
nbdash/
├── singletheme/            单主题工程（每个目录可独立打包）
│   ├── minitemplate/       最简 UI 模板，推荐二次开发起点
│   ├── ntm/                NTM「熔岩 C1」主题
│   ├── apex/               APEX 竞速舱单主题版（multitheme 抽离 + 深度优化 + 一键预览）
│   ├── speedui/            APEX 竞速舱完整版 UI（旧版）
│   └── uidesign/           旧版大环仪表 UI
├── multitheme/             多主题工程（NTM / APEX / 默认 / 纯净）
├── drv/
│   ├── smc/drv.lua        SMC 板 LCD / 背光驱动
│   └── smct/drv.lua       SMCT 板 LCD / 背光 / 电源键驱动
└── readme.md
```

| 工程 | 说明 | 文档 / 预览 |
|---|---|---|
| [`singletheme/minitemplate/`](./singletheme/minitemplate) | **最简 UI 示例模板**：完整保留配网、BLE 配对、OTA、日志业务，`ui.lua` 只保留配置引导页 + 最简仪表盘 | [`preview/main.lua`](./singletheme/minitemplate/preview/main.lua) 可离线演示 |
| [`singletheme/ntm/`](./singletheme/ntm/README.md) | **NTM「熔岩 C1」主题**：JBM96 大字号车速、梯形状态签、四点旋转准星、24 段斜切功率条、Boost 能量带 / 辉光 | [`ntm/README.md`](./singletheme/ntm/README.md)、`preview/` 浏览器预览与 97 项干跑测试 |
| [`singletheme/apex/`](./singletheme/apex/README.md) | **APEX 竞速舱单主题版**（multitheme 抽离）：保留一键预览与除主题切换外全部远程配置；重区域节拍刷新、原生辉光/心跳、粒子对象池、变化才调 LVGL | [`apex/README.md`](./singletheme/apex/README.md)、`previews/_dryrun.py` 干跑与性能计数器 |
| [`singletheme/speedui/`](./singletheme/speedui) | **APEX 竞速舱完整版**（旧版）：200° 速度弧、canvas 粒子、点火扫表、锁车车模、自定义配色 / 图片 | `preview/` 浏览器预览与干跑测试 |
| [`singletheme/uidesign/`](./singletheme/uidesign) | 旧版大环仪表 UI：右侧磁贴、车模与锁车场景动画 | `previews/` 配置页 / 锁车 / OTA / 看门狗测试 |
| [`multitheme/`](./multitheme/readme.md) | **多主题工程**：把 NTM / APEX / 默认集成为 `thm_ntm.lua` / `thm_apex.lua` / `thm_def.lua`，并新增「纯净仪表」`thm_pure.lua`（只显示车速/功率/连接状态，圆弧+数字+粒子辉光）；手机配置页可热切换与一键预览 | [`multitheme/readme.md`](./multitheme/readme.md)、`previews/pure_design.html`、`previews/` 干跑测试 |

选择建议：

- **从零开发自己的 UI**：复制 `singletheme/minitemplate/`，保留 `main.lua` / `wlanfuc.lua`，只改 `ui.lua`。
- **想要换肤但不改业务**：直接使用 `multitheme/`，或在 `singletheme/` 选一套主题后继续改。
- **看效果最快**：运行对应目录的离线预览入口，不需要连接车辆。

## 公共板卡驱动

| 文件 | 板卡 | 要点 |
|---|---|---|
| [`drv/smc/drv.lua`](./drv/smc/drv.lua) | SMC | QLCD 320×240，SPI2；CS14 / DC15 / RST16 / MOSI17 / SCK18，背光 GPIO13 |
| [`drv/smct/drv.lua`](./drv/smct/drv.lua) | SMCT | CS6 / DC15 / RST7 / MOSI17 / SCK18，背光 GPIO8；GPIO40 控制 LDO 上电，HOME 键处理 |

打包时按板卡把其中一个复制为 `drv.lua`。`main.lua` 会 `require "drv"`，因此驱动必须先于 `ui.lua` 加载。

## 快速上手（以 `singletheme/minitemplate` 为例）

1. 复制 `singletheme/minitemplate/` 作为自己的工程目录。
2. 把 `drv/smc/drv.lua` 或 `drv/smct/drv.lua` 复制为工程目录下的 `drv.lua`。
3. 用 [LuatOS Tools](https://github.com/zzhhao2008/LUATOS_NG) 打包以下文件到 `/luadb`：
   - `main.lua`、`ui.lua`、`wlanfuc.lua`、`drv.lua`、`index.html`
   - 所需字体 / 图片：`JBM56.bin`；完整版 UI 可能还需要 `JBM96.bin`、`car.png`、`lock.png`
4. 烧录 ESP32-S3 固件包（见 [`../luatos/`](../luatos) 与根目录 [README](../readme.md)）。固件需包含 `nbdash`、`qlcd`、`lvgl`、`httpsrv`、`fskv` 等库。
   > ⚠️ 必须用 **V1008_15 及以上**（`luatos/LuatOS-SoC_V1008_15_ESP32S3.soc`）：V1008_14 把 92KB 后备 Lua 堆静态放在内部 RAM，叠加 LVGL 后内部堆不足，`wlan.createAP` 启动 SoftAP 时会在 `ieee80211_hostap_attach` 空指针崩溃（LoadProhibited / EXCVADDR 0x2c）。
5. 首次启动无配对凭证时，屏幕显示「首次配置」引导页：
   - 手机连接热点 `DASH_xxxx`，口令显示在屏幕上；
   - 浏览器打开 `http://192.168.4.1/`，在「扫描」页选择车辆；
   - 配对时按车上的 P 键，认证通过后自动进入仪表盘并记住凭证。
6. 之后每次上电自动直连车辆并进入仪表盘；断链后显示离线提示并自动重连。

> LuatOS Tools 打包时可以直接在资源管理器中手动指定每个文件，不要求源文件与 `drv.lua` 放在同一目录；`require` 使用模块名字面量，文件最终需要位于脚本搜索路径或 `/luadb` 下。
>
> 只看 UI：把 `singletheme/minitemplate/preview/main.lua` 覆盖为工程目录的 `main.lua` 后打包，上电即用虚拟时间轴播放，不初始化蓝牙与 AP。

## APEX 单主题工程 `singletheme/apex/`

把 [`multitheme/thm_apex.lua`](./multitheme/thm_apex.lua) 抽离成独立单主题工程：`ui.lua` 直接就是 APEX 竞速舱（`new()` 工厂 + 全局 UI 接口 + 一键预览管理），不再有 `ui_theme` 持久化、主题列表与热切换。手机配置页保留除主题切换外的全部远程配置（仪表 / 扫描绑定 / 配色 `/theme` / 车辆与背景图片 `/upload`·`/img` / OTA / 日志），并保留「一键预览」：网页「个性化」页顶部按钮或 `POST /preview[?sec=N]`（`POST /preview/stop` 停止，`GET /preview` 查询），预览改为同一实例进入演示模式（不建第二棵树/第二块 zbuff，期间实时遥测只缓存），结束后瞬时回放常驻页面与最新遥测；`thm_demo.lua` 首次预览时才加载。详见 [`apex/README.md`](./singletheme/apex/README.md)。

性能优化要点（相对 `thm_apex.lua`）：182×182 速度弧区的弧值/辉光/粒子画布统一按约 22Hz 节拍刷新（`BIG_DT=0.04`），小控件仍按 30ms 按需更新；弧后辉光由 canvas 宽折线改为 1 个 22px 原生 arc；待机心跳由整块画布 9Hz 重绘改为 8×8 原生圆点（透明度量化）；粒子改用预分配对象池 + 交换删除，并发 38→24（行驶单帧画线峰值 ~48→~25）；刻度几何/衍生色预计算、颜色转换缓存、电池 8 段只刷变化段、同值状态不重复刷新；一键预览改为同实例演示模式（不建第二棵树/第二块 zbuff）；仪表盘顶层容器直接挂 `scr_act`（去掉额外 root 容器）；热路径去掉重复 `pcall`、看门狗每 8 帧检查、遥测日志 60s 一次；主循环 `pcall` 不再每帧建闭包。干跑实测（同桩对比）：怠速 150 帧 canvas 画线 722→0；行驶 300 帧 canvas 画线 12849→4619（−64%）、宽线 5550→0、背景色样式 214→50。

## 多主题工程 `multitheme/`

`multitheme/` 将现有三套 UI 与新增的「纯净仪表」集成为四个可切换主题，开机时 `ui.lua` 根据 `fskv` 的 `ui_theme` 用字面量 `require` 加载选中模块；手机配置页「主题」页签支持应用主题与一键预览。

| 主题 | id | 模块 | 源 UI | 能力 |
|---|---|---|---|---|
| NTM（熔岩 C1） | `ntm` | `thm_ntm.lua` | [`../singletheme/ntm/ui.lua`](./singletheme/ntm/ui.lua) | 固定配色，无自定义图片 |
| APEX（竞速舱） | `apex` | `thm_apex.lua` | [`../singletheme/speedui/ui.lua`](./singletheme/speedui/ui.lua) | `/theme` 配色、`/upload` 图片 |
| 默认（uidesign） | `def` | `thm_def.lua` | [`../singletheme/uidesign/ui.lua`](./singletheme/uidesign/ui.lua) | `/theme` 配色、`/upload` 图片 |
| 纯净（PURE 纯净仪表） | `pure` | `thm_pure.lua` | 新增（multitheme 独有） | 固定配色，无自定义图片；驱动表底 3.0 kW / 回收表底 1.0 kW |

关键行为：

- **持久化**：主题 id 写入 `fskv` 的 `ui_theme`；开机只加载选中的主题，节省 RAM。
- **热切换**：`POST /setTheme?id=xxx` 创建新实例、恢复页面 / 遥测缓存，再销毁旧实例，无需重启。
- **一键预览**：`POST /previewTheme?id=xxx&sec=34` 创建临时实例播放虚拟遥测，结束或停止后销毁并恢复当前主题最新状态；预览期间暂停底层主题刷新，避免两套 UI 同时绘制。
- **预览模式**：同一实例置 `instant`/瞬时复位后播放 `thm_demo` 虚拟遥测（不建第二棵树、不创建依赖 `sys.wait` 的入场 / 锁车动画），结束后回放预览前页面与最新遥测。
- **异常隔离**：主题初始化、转发与 `uiTick` 均有 `pcall` 保护；预览异常会结束预览并清理临时实例，不让 `main.lua` 刷新循环退出。
- **canvas 销毁顺序**：使用 `zbuff` 作为 LVGL canvas 缓冲的主题，销毁前必须先把 canvas 的 signal callback 置为空函数，再停止动画、删除控件树、释放动画模板，避免 `zbuff` 被双重释放导致堆损坏 / `StoreProhibited` 崩溃。
- **网页轮询**：`/info` 在已连接 / 就绪时 1 秒一次，未连接时 10 秒一次（配对窗口与清除配置后的短时间内保持快刷）；`/themes` 不做秒级轮询，只在页面初始化、切到主题页、应用 / 开始 / 停止预览时读取。

新增主题的工厂接口、动画清理顺序与预览模式约定见 [`multitheme/readme.md`](./multitheme/readme.md)。

## 单主题 UI 的模块关系

以 `singletheme/minitemplate/` 为例，`drv`、`main`、`ui`、`wlanfuc` 的职责如下：

```text
drv.lua  →  初始化 QLCD 并注册 LVGL
                 │
main.lua  →  require "ui"（建立配置页 / 仪表盘）
  │           ▲
  │ BLE 事件  │ setSta / setCfgSta / dashShow / configShow
  │ 凭证      │ updateDash / dashClear / uiTick
  ▼           │
wlanfuc.lua ──┘  AP + HTTP 配置服务，提供 AP_SSID / AP_PASS
```

- `main.lua`：凭证读写（`fskv`）、BLE 事件状态机、`setStatus()` 统一状态分发、约 30ms 的 `uiTick(dt)` 与约 150ms 的 `updateDash(info)`。
- `ui.lua`：只负责 LVGL 绘制，不直接访问 `nbdash` / `fskv` / `wlan`；配置页通过 `rawget(_G, "AP_SSID" / "AP_PASS")` 读取热点信息。
- `wlanfuc.lua`：创建 AP、提供手机配置页、扫描 / 绑定 / 清除凭证、OTA 分块上传与日志接口。
- 配置页与仪表盘互斥：`configShow(true)` 隐藏仪表盘，`dashShow(true)` 隐藏配置页；`cfgVisible()` / `dashVisible()` 供业务层查询。

### UI 接口约定

替换 `ui.lua` 时保持以下全局函数名与语义，即可不改 `main.lua` / `wlanfuc.lua`：

| 函数 | 行为 |
|---|---|
| `setSta(txt[, color])` | 顶栏状态点 + 文字；未指定颜色时「在线」绿色常亮，其余灰字 + 琥珀点闪烁 |
| `setCfgSta(txt[, color])` | 首次配置引导页状态行；页面未创建时先缓存 |
| `refreshCfg()` | 从 `_G.AP_SSID` / `_G.AP_PASS` 刷新 SSID、口令与二维码 |
| `configShow(on)` / `cfgVisible()` | 配置页显隐与查询 |
| `dashShow(on)` / `dashVisible()` | 仪表盘显隐与查询；显示时立即绘制一帧 |
| `updateDash(info)` | 写入遥测目标值与静态读数，不重建控件 |
| `dashClear(msg[, color])` | 断链 / 超时时清空读数、保留骨架并显示提示 |
| `uiTick(dt)` | 每帧更新缓动、动画与状态灯；不可见 / 离线时快速返回 |
| `uiImageInfo/Path/Save/Reset` | 图片路由兼容接口；不支持自定义图片的主题返回占位 / 失败提示 |

多主题工程使用实例接口：主题模块导出 `new(opts)` 创建独立 root 容器，并实现 `destroy()`；`ui.lua` 负责转发、缓存与生命周期管理。

### `updateDash(info)` 数据字段

| 字段 | 单位 / 含义 | 说明 |
|---|---|---|
| `speed` | km/h | 目标车速，通常由 `uiTick` 缓动 |
| `power` | W | 正值为驱动，负值为动能回收 |
| `battery` | % | 电量百分比 |
| `voltage` | V | 电池电压 |
| `current` | A，可缺省 | 缺省时可用 `power / voltage` 反推 |
| `gear` | 档位 | 常见映射：`0=A`、`1=E`、`2=D`、`3=S`、`4+=X` |
| `locked` | boolean | 锁车时优先显示 `P` / 已锁车 |
| `range` / `trip` | km | 续航 / 单次里程；NTM 的 ODO 风格数字明确使用 `trip`，不伪造总里程 |
| `trip_time` | s | 骑行时长，可格式化为 `XhYYm` / `Ym` |

字段缺失时为 `nil`，UI 应显示 `--` 或对应占位。`nbdash.info()` 当前不提供总里程、温度、天气、时钟等字段。

## 二次开发与替换 UI

- 所有 LVGL 控件在 `buildUI()` / `buildConfig()` 中创建；`uiTick` 内只更新属性，并用 `putText` / `putColor` / `putBg` 等缓存避免每帧重复调用 LVGL。
- `updateDash(info)` 只记录目标值与静态读数，把缓动 / 动画留给 `uiTick(dt)`；断链统一走 `dashClear(msg, color)`。
- 页面切换保持互斥并维护 `dashVisible()` / `cfgVisible()`；状态统一走 `main.setStatus`，否则屏幕与网页 `/info` 可能不同步。
- 多主题模块必须实现 `destroy()`，并让所有异步任务、动画回调与补间入口带 `alive` 守卫。
- 使用 `zbuff` + `lvgl.canvas_set_buffer` 时，删除 canvas 前必须先 `lvgl.obj_set_signal_cb(canvas, noop)`；不能传 `nil`，且必须先于 `obj_del(root)` 执行。
- 单主题与多主题是两套并行维护的代码：修改 `singletheme/` 下的 `ui.lua` 后，若多主题工程也需要该效果，要同步修改对应的 `thm_*.lua`。

## 预览与测试

| 工程 | 浏览器预览 | 干跑测试 |
|---|---|---|
| `singletheme/ntm/` | `preview/preview.html`（84s 时间轴，可 `?t=41` 定格 Boost） | `python preview/_dryrun.py`（97 项断言 + 2 轮回放） |
| `singletheme/speedui/` | `preview/preview.html` | `python preview/_dryrun.py` |
| `singletheme/uidesign/` | `previews/preview.html` / `preview_cfg.html` | `previews/` 下 UI / OTA / 看门狗测试 |
| `multitheme/` | 手机配置页 `index.html`；纯净仪表设计稿 `previews/pure_design.html`；离线 `previews/main.lua` | `python previews/_dryrun.py`（需 Python 3 + `lupa`） |

在仓库根目录启动静态服务器即可查看浏览器预览：

```sh
python -m http.server 8000 --bind 127.0.0.1
# http://127.0.0.1:8000/nbdash/singletheme/ntm/preview/preview.html
```

## 已知边界

- 尚未在真实 320×240 QLCD / 实车上完成全部上板目视验证；干跑测试使用 lupa + LVGL 桩，只能验证 Lua 逻辑、参数与路由，不能替代真机验证。
- `singletheme/minitemplate/index.html` 仍保留「个性化」页签及对 `/theme` 的调用，但最简模板的 `wlanfuc.lua` 未实现该接口，读取会提示失败；不需要该页签时可直接从 `index.html` 删除。
- NTM 使用固定熔岩配色、纯净主题使用固定墨黑/冰青配方，不提供个性化配色 / 图片设置；APEX 与默认主题支持 `/theme` 与 `/upload`。
- 多次一键预览会反复创建 / 销毁主题实例，产生少量 Lua GC 垃圾；长时间频繁预览后可重启设备或按需调用 `collectgarbage()`。
- `../docs/` 为早期 ESP-IDF C 版本的历史文档，不适用于当前 LuatOS 示例。
