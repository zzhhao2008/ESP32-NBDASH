# nbdash 示例与模板

`nbdash` 目录存放基于 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) `nbdash` 蓝牙库的九号（Ninebot / Segway）车机仪表盘示例。核心要求只有一个：**运行期只发送读寄存器指令，绝不写入控车/改参命令**。

## 目录一览

| 目录 / 文件 | 说明 |
|---|---|
| `minitemplate/` | **最简 UI 示例模板（推荐从这里开始）**：完整保留配网 / 蓝牙配对 / OTA / 日志业务，`ui.lua` 只保留最小可读的“配置引导页 + 仪表盘”，重点演示 UI 如何与其他模块配合 |
| `ntm/` | **NTM 主题（320×240 熔岩 C1 风格）**：梯形状态签、栅格底、JBM96 大字暗前导 0 扫描线车速、红框档位 + 四点旋转准星、斜切 24 段功率条、Boost 能量带/辉光胶囊；接口与 `minitemplate` 一致，含 `preview/` 浏览器预览与 97 项干跑测试 |
| `multitheme/` | **多主题工程**：把 `ntm` / `speedui` / `uidesign` 集成为 `thm_ntm.lua` / `thm_apex.lua` / `thm_def.lua`，开机由 `ui.lua` 按 fskv `ui_theme` 写死 `require` 加载；手机配置页「主题」可热切换与一键预览（`thm_demo.lua` 虚拟遥测），详见 [`multitheme/readme.md`](./multitheme/readme.md) |
| `speedui/` | 完整版「APEX 竞速舱」UI：200° 速度主弧、canvas 粒子、点火扫表、锁车车模、主题配色与自定义图片；含 `preview/` 浏览器预览与干跑测试 |
| `uidesign/` | 旧版大环仪表 UI 设计与预览产物 |
| `drv/smc/drv.lua` | SMC 板 LCD / 背光驱动（QLCD 320×240，SPI2，背光 GPIO13） |
| `drv/smct/drv.lua` | SMCT 板驱动（RESET/CS/背光脚位不同，含 GPIO40 LDO 上电与 HOME 键） |

`minitemplate/` 文件构成：

| 文件 | 角色 |
|---|---|
| `main.lua` | 业务入口：凭证读写（fskv）、BLE 事件状态机、`setStatus()` 统一状态分发、30ms 刷新循环（`uiTick`）与约 150ms 遥测轮询（`updateDash`） |
| `ui.lua` | **最简 UI 示例**：只负责 LVGL 绘制，不访问 `nbdash` / `fskv` / `wlan` |
| `wlanfuc.lua` | AP + HTTP 配置服务：热点 `DASH_<MAC后4位>`、随机 8 位口令、配置页、扫描/绑定/清除、OTA 分块上传、日志接口 |
| `index.html` | 手机配置网页（`http://192.168.4.1/`）：仪表只读展示、扫描车辆、手动添加、升级、日志 |
| `JBM56.bin` | 车速数字字体（`ui.lua` 从 `/luadb/JBM56.bin` 加载，缺失时回退 `opposans_m_22`） |
| `car.png` / `lock.png` / `JBM96.bin` | 完整版 UI 的车模 / 锁车图标 / 备用字体；最简 `ui.lua` 不使用 |
| `preview/main.lua` | 离线演示入口：不连车、不配网，用虚拟时间轴驱动 `ui.lua`（可复制为 `main.lua` 直接看界面） |

---

## 快速上手

1. 把 `drv/smc/drv.lua` 或 `drv/smct/drv.lua` 复制到 `minitemplate/drv.lua`（按你的板卡选择；`main.lua` 会 `require "drv"`）。
2. 将 `minitemplate/` 下的 `main.lua`、`ui.lua`、`wlanfuc.lua`、`drv.lua`、`index.html`、`JBM56.bin` 打包进 LuatOS 固件的 `/luadb`（或工程脚本搜索路径）。固件需包含 `nbdash`、`qlcd`、`lvgl`、`httpsrv`、`fskv` 等库；`luatos/` 目录提供 ESP32-S3 的 `.soc` 固件包（见根目录 [README](../readme.md)）。
3. 首次启动无配对凭证：屏幕显示「首次配置」引导页，手机连接热点 `DASH_xxxx`（口令显示在屏幕上），浏览器打开 `http://192.168.4.1/`，在「扫描」页选择车辆；配对时按车上的 P 键，认证通过后自动进入仪表盘并记住凭证。
4. 之后每次上电自动直连车辆并进入仪表盘。

> 只看 UI 效果：把 `minitemplate/preview/main.lua` 覆盖到 `minitemplate/main.lua` 后打包（或直接替换运行），不初始化蓝牙与 AP，虚拟遥测循环播放。
> 完整版 `speedui/preview/` 还提供 `preview.html` 浏览器预览与 `_dryrun.py`（lupa + LVGL 桩）干跑测试。


! 实际上 LuatOS Tools打包时可以直接手动指定每个需要的文件，不一定非要全部放在同一目录！
---

## `minitemplate/ui.lua` 的设计：UI 如何与其他组件配合

### 模块关系

```
            drv.lua
   (LCD 初始化 + lvgl 注册，必须先于 ui)
                 │
                 ▼
   ┌───────────────────────────┐
   │          ui.lua           │ ←── 只读全局 AP_SSID / AP_PASS
   │  配置引导页 + 仪表盘       │
   └───────────────────────────┘
      ▲        ▲           ▲
      │        │           │ refreshCfg()
 setSta /   updateDash /  │
 setCfgSta  dashClear /   │
 dashShow / dashClear /   │
 configShow uiTick        │
      │        │           │
   main.lua ───┘     wlanfuc.lua
 (BLE/遥测/状态机)  (AP + HTTP 配置服务)
```

- **`drv.lua` → `ui.lua`**：`drv` 初始化 QLCD 并注册 LVGL；`main.lua` 在其后 `require "ui"`，`ui.lua` 在加载时立即 `buildUI()`（创建默认隐藏的仪表盘容器和占位读数）。
- **`main.lua` → `ui.lua`**：业务侧只把状态和遥测数据推进 UI，不直接操作 LVGL：
  - `setStatus(txt[, color])`（`main.lua`）同时更新 `STATUS.STA`（网页 `/info` 可见）、顶栏 `setSta` 和配置页 `setCfgSta`，**一份状态驱动屏幕与网页**。
  - 刷新循环每 30ms 调 `uiTick(dt)`；每 5 帧（约 150ms）在已就绪且仪表可见时取 `nbdash.info()` → `updateDash(info)`。
  - 断链 / 会话失败 / 超时 → `dashClear(msg[, color])`；就绪 → `configShow(false)` + `dashShow(true)`；未配置 → `configShow(true)`，仪表自动隐藏。
- **`wlanfuc.lua` ←→ `ui.lua`**：
  - `wlanfuc` 持有全局量 `AP_SSID` / `AP_PASS`；热点创建完成后调用 `refreshCfg()`，配置页文字与两个二维码随之更新。
  - `ui.lua` 反向只读这两个全局量（`rawget(_G, ...)`），不直接调用 `wlan`。
  - 状态行仍由 `main.setStatus` → `setCfgSta` 写入（如“连接 xxx”“扫描中 发现N 保留M”）。
- **页面互斥**：`configShow(true)` 隐藏仪表盘；`dashShow(true)` 隐藏配置页。`dashVisible()` / `cfgVisible()` 供业务层查询当前页面，`main.lua` 用它决定是否刷新遥测、以及出错时是否回退到配置页。

### 启动时序

```
main: require drv → fskv.init → require ui (buildUI, 全部隐藏 + 占位)
     → 注册 nbdash 事件 → require wlanfuc (准备 AP_PASS)
     → 启动任务：
        有凭证: dashShow(true) + configShow(false) + setStatus("连接 xxx") + connect
        无凭证: dashShow(false) + configShow(true) + setStatus("等待手机配置")
wlanfuc: 创建 AP DASH_xxxx → refreshCfg() 回填配置页 SSID/口令/二维码
nbdash ready: setStatus("在线") → configShow(false) → dashShow(true)
refresh 循环: 每 30ms uiTick(dt) + 每 5 帧 updateDash(info)
disconnected: setStatus("断开, 自动重连") + dashClear("离线, 自动重连中…")
```

### 暴露给其他模块的函数

| 函数 | 调用方 | 行为 |
|---|---|---|
| `setSta(txt[, color])` | `main.setStatus` | 顶栏状态点 + 文字。`color` 为空时：`"在线"` → 绿色常亮；其他 → 灰色文字 + 琥珀色点并在 `uiTick` 中 2Hz 快闪。显式 `color` 时状态点常亮同色 |
| `setCfgSta(txt[, color])` | `main.setStatus` | 配置引导页状态行。配置页尚未创建时先缓存，`buildConfig` 后自动带上 |
| `refreshCfg()` | `wlanfuc`、`configShow` | 从 `_G.AP_SSID` / `_G.AP_PASS` 刷新 SSID、密码文字、Wi-Fi 与 URL 二维码 |
| `configShow(on)` / `cfgVisible()` | `main` | 创建（按需）/显示/隐藏首次配置引导页；显示时隐藏仪表盘 |
| `dashShow(on)` / `dashVisible()` | `main` | 显示/隐藏仪表盘；显示时隐藏配置页并立即绘制一帧 |
| `updateDash(info)` | `main` 刷新循环 | 写入遥测目标值与静态读数（电压/电流/续航/里程/骑行/档位）；此时不重建控件 |
| `dashClear(msg[, color])` | `main` | 断链/超时：清空全部读数为 `--`、隐藏速度弧、保留骨架并显示提示与颜色 |
| `uiTick(dt)` | `main` 每帧 | 指数缓动车速/功率/电量，仅对变化项调用 LVGL；状态灯闪烁；隐藏或离线时快速返回 |
| `uiImageInfo/Path/Save/Reset` | `wlanfuc` 的 `/img`、`/upload` | 最简模板的只读占位：`car` 返回默认 `/luadb/car.png`，上传/重置返回失败提示，保证保留的路由不因函数缺失报错 |

`updateDash(info)` 接受的字段（`nbdash.info()` 的裁剪版，缺失用 `nil`）：

| 字段 | 单位 / 含义 | UI 处理 |
|---|---|---|
| `speed` | km/h | 目标车速，`uiTick` 缓动；≥45 弧转琥珀，≥62 红字 + 红弧 |
| `power` | W，正=驱动 / 负=回收 | 底栏“功率 nW”（橙）/“回收 nW”（绿）/“功率 0W”（灰） |
| `battery` | % | 缓动电量数字 + 8 段电量条；<40 琥珀，<20 红 |
| `voltage` | V | “50.1V”，缺失 `--` |
| `current` | A，可缺省 | 缺省时用 `power / voltage` 反推；充电/驱动橙，回收绿 |
| `gear` | 档位 | `0` → `A`，缺失 → `-`，多字符截断首字符；锁车时强制 `P` |
| `locked` | boolean | 档位 `P`、状态“已锁车”、车速灰暗 |
| `range` / `trip` | km | 格式化（<100 保留 1 位，否则取整，上限 999）+ `km` |
| `trip_time` | s | `XhYYm` / `Ym` |

### 屏幕布局

**仪表盘**（320×240，固定配色 `C`）：

```
┌──────────────────────────────────────────────┐
│ ● 在线                                       │  ← 顶栏: 状态点 + 状态文字(饰线 y=20)
│ 电量                 ╭─ 200° 速度弧 ─╮   档位 │
│ 78%                  │     30        │  ┌──┐ │  ← 档位徽标 46×46(外框 accent/amber)
│ ▮▮▮▮▮▮▯▯             │     km/h      │  └──┘ │    0=A, 锁车=P, 缺失=-
│                      │    行驶中     │   续航  │
│ 电压                  ╰──────────────╯  42.9km│
│ 50.1V                                    里程 │
│ 电流                                    12.3km│
│ 17.9A                                    骑行  │
│                  功率 700W               1h23m│  ← 底部功率文字(驱动橙/回收绿)
└──────────────────────────────────────────────┘
```

- 速度弧：`170°→10°` 顺时针 200°，半径 91、环宽 12，底槽 `track`，指示弧按车速分级 `accent` / `amber` / `red`；0 速时隐藏指示弧。
- 左列：电量大数字（z22）+ 8 段电量条；电压、电流（z16）。
- 右列：档位徽标（外框色块 + 内底色块 + 居中字符）；续航、里程、骑行。
- 顶栏状态点由 `setSta` 控制颜色，非在线且未指定错误色时 `uiTick` 以 2Hz 闪烁。

**首次配置引导页**：

```
              首次配置
   ┌─────────┐        ┌─────────┐
   │ Wi-Fi   │        │ 配置页  │
   │ 二维码  │        │ 二维码  │
   └─────────┘        └─────────┘
   ① 加入 Wi-Fi       ② 打开配置页
            DASH_1234
           密码 ABCD2345
        http://192.168.4.1/
        [ 状态行: 等待手机配置 ]
      配置完成后自动进入仪表盘
```

配置页背景透明，复用屏幕底色 `C.bg`；二维码通过 `lvgl.qrcode_create` / `lvgl.qrcode_update` 生成（固件无此接口时 `mkQR` 返回 `nil`，文字信息仍正常显示）。状态行由 `setCfgSta` 更新，并在 AP 就绪后随 `refreshCfg` 回填。

### 固定配色与字体

`ui.lua` 顶部 `C` 表集中定义 10 个颜色（无主题文件、无 `uiTheme*` 接口，需要换色直接改表）：

| 键 | 值 | 用途 |
|---|---|---|
| `bg` | `0x0b1015` | 屏幕底色 |
| `panel` | `0x151e27` | 档位徽标内底 |
| `track` | `0x1e2a35` | 速度弧底槽、电量空段、饰线 |
| `text` | `0xe8f1f6` | 主读数 |
| `dim` | `0x74848f` | 次要文字/占位 |
| `accent` | `0x00c896` | 主强调色（弧/档位/电量段） |
| `amber` | `0xf5a623` | 中速 / 锁车 / 未在线 / 中电量 |
| `green` | `0x36c26e` | 动能回收 / 在线 |
| `orange` | `0xff9f43` | 驱动功率 / 充电电流 |
| `red` | `0xe0555a` | 高速红线 / 低电告警 |

字体：`opposans_m_12/16/22` + `/luadb/JBM56.bin`（车速与档位字符）。

---

## `ntm/` NTM 主题（320×240）

`ntm/` 是以 `minitemplate/` 为骨架实现的 NTM 主题（参考 MiOS-NTM-Theme-Design 的「熔岩 C1」配色与构图），
业务层 `main.lua`、`wlanfuc.lua` 与模板保持一致，只替换 `ui.lua` 并附带独立预览/测试。详情见
[`ntm/README.md`](./ntm/README.md)。

![NTM 主题 Boost 状态](./ntm/preview/preview.png)

阶段效果：`ntm/preview/preview_phases.png`（驻车 / D 档 / 低电 / Boost / 回收 / 离线）。

### 界面与动效

- **背景**：`#06070a` 近黑底 + 8 条 1px 纵向栅格；Boost 时上下各 8 段纯色块叠出能量带（`#661b12`→`#0d090b`）、栅格染橙红，底部 3px 亮线。
- **顶栏**：左状态点 + 状态文字（`setSta`）；中 9 行纯色块叠成的梯形签 `READY`（橙）/ `PARK`（琥珀）/ `OFFLINE`（红）；右电压。
- **左列**：`BATTERY` 22px 数字 + `%`、10 段琥珀电量条（`floor(电量/10)` 格亮）、`RANGE` 取整 km。
- **中轴**：`JBM96`（96px，格宽 58）三位固定格车速，起点 x=73，前导 0 暗显（`#262729`），有效位 `#f4f4f2`，上覆 1px 扫描线；右下 `KM/H`。Boost 时数字下方出现 6 层同心圆角辉光胶囊与 `BOOST ACTIVE`。
- **右列**：46×40 红/绿/蓝/琥珀方框档位字符（x=256, y=48，右移贴边）+ 4 个 3px 旋转小点准星（绕框右上角，车速越快转越快，普通圆角块而非 arc）+ 中文模式名；换档时边框/文字闪白 0.28s。
- **底部**：24 段斜切功率条（每段 3 片错位 2px，整体下移至 y=162）；左下峰值（y=180）、右下当前 kW（y=172）；右下角 ODO 风格里程；回收时数字与功率条转绿。
- **全部动效只用 LVGL 基础对象**（矩形、label 的 `bg_color`/`bg_opa`/`opa_scale`，不使用 arc），不依赖 canvas、渐变样式或图片；`preview/preview.html` 使用同一套坐标与配色，可点击阶段定格查看。
- **固定配色无 `/theme`**：`ntm/index.html` 移除了不可用的「个性化」页签，其余配网/扫描/OTA/日志页沿用模板。

### 档位与数值

档位严格按文末「对应数值映射关系」：`0→A 助力推行/绿`、`1→E 节能模式/绿`、`2→D 通勤模式/蓝`、`3→S 运动模式/红`、`4+→X 自定义模式/红`；
`locked=true` 时优先显示 `P 已锁车`（琥珀）+ 顶签 `PARK`；`gear` 缺失显示 `-`（灰）。

`updateDash(info)` 字段处理：

| 字段 | 处理 |
|---|---|
| `speed` | 0–999 km/h，指数缓动，3 位补零 |
| `power` | 当前 kW 保留 1 位小数；正=驱动（Boost 时橙红），负=回收（绿）；条量程驱动 0–5000W / 回收 0–1500W |
| `battery` | 百分比缓动；`<20%` 数字与亮格转红；缺失 `--` 且电量条全暗 |
| `range` | 四舍五入整数 km |
| `trip` | 右下角 `000012.3 km` 形式（8 位补零，前导 0 暗显）；`nbdash.info()` 无总里程，故明确用单次里程 |
| `voltage` | 顶栏右侧 `NN.NV` |
| `locked` / `gear` | 见上方档位映射 |
| 可选 `peak_power` / `peak` | 外部峰值 W；缺省由 UI 统计本次在线期间最大正功率，`dashClear` 清零 |

**Boost 判定**：平滑功率 `≥2000W` 进入、`≤1700W` 退出（回差防抖），锁车/离线强制退出；退出后峰值保留。
`nbdash.info()` 不含的温度/天气/时钟/电流/骑行时长/总里程不在 NTM 仪表盘中显示。

### 演示与测试

```sh
cd nbdash
# 干跑测试
python ntm/preview/_dryrun.py
# 浏览器预览（直接打开 preview/preview.html 亦可）
python -m http.server 8000 --bind 127.0.0.1
# http://127.0.0.1:8000/ntm/preview/preview.html?t=41
```

- `preview/_dryrun.py`：本机运行 `ALL PASS: 97 项断言`，并完成 `preview/main.lua` 两轮 84s 回放（`log.error`/`log.warn` 均为 0）。
- `preview/main.lua` 可与 `preview/preview.html` 同步回放：P 驻车 → A 助力 → E 节能 → D 通勤 → S 运动 → X Boost → S 高速 → D 回收 → E 低电 → 离线 → 恢复。
- 真机首版演示停在 t=0 已修复：准星弃用 arc、改为 4 个普通圆角点，`preview/main.lua` 增加 300ms+120ms 启动缓冲。
- 尚未在真实 320×240 QLCD / 实车上完成修改后的二次目视验证；预览图由无头 Edge 导出，字体用 Bahnschrift/微软雅黑近似真机 `opposans_m_*` 与 `JBM96`。

---

## 二次开发与替换 UI

保持 `ui.lua` 导出的全局函数名与语义，即可直接替换 `minitemplate/ui.lua` 而不改 `main.lua` / `wlanfuc.lua`：

- 所有 LVGL 控件只在 `buildUI()` / `buildConfig()` 中创建；`uiTick` 内只更新属性，并用类似的渲染缓存（`putText` / `putColor` / `putBg`）避免每帧重复调用 LVGL。
- `updateDash(info)` 只记录目标和静态读数，把缓动/动画留给 `uiTick(dt)`；断链走 `dashClear(msg, color)` 恢复占位。
- 页面切换保持互斥并维护 `dashVisible()` / `cfgVisible()`，`main.lua` 依赖它们判断是否刷新数据。
- 状态统一走 `main.setStatus`，不要绕过它单独改屏，否则网页 `/info` 的 `sta` 会不同步。
- 需要新增页面/弹窗时，参考 `configShow` / `dashShow` 的显隐互斥模式；`dashClear` 里的 `g.stale` 可避免离线瞬间闪回旧数据。

### 简化范围说明

本模板相对于 `speedui/` 去掉了主题配色（`wlanfuc.lua` 已移除 `/theme` 接口，`ui.lua` 不再提供 `uiTheme*`）、自定义图片清单/上传落盘、粒子画布、锁车车模场景与动画补间。`minitemplate/index.html` 目前仍沿用完整版网页（含「个性化」页签及其对 `/theme` 的调用，该接口在本模板不存在，会提示读取失败；`/upload`、`/img` 为只读占位），不需要该页签时从 `index.html` 删除即可。完整特性请参考 `../speedui/`。

### 对应数值映射关系

#### Gear：挡位
 0 ： A - 助力推行 绿色
 1 ： E - 节能模式 绿色
 2 ： D - 通勤模式 蓝色
 3 ： S - 运动模式 红色
 4、5... : X - 自定义模式 红色

 