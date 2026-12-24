# nbdash / ntm — NTM 主题（320×240）

基于 NTM「熔岩 C1」视觉语言重做的 NBDASH 仪表盘，参考
[MiOS-NTM-Theme-Design](https://shaun071212-cell.github.io/MiOS-NTM-Theme-Design/themes/_template/index.html)
的布局与动效，并按 320×240 单色屏重新排版。只负责 LVGL 绘制，通过 `minitemplate/ui.lua`
相同的一组全局函数与 `main.lua` / `wlanfuc.lua` 配合。

![Boost 状态预览](preview/preview.png)

更多阶段见 [preview/preview_phases.png](preview/preview_phases.png)。

## 文件

| 文件 | 说明 |
|---|---|
| `ui.lua` | NTM 主题 UI（仪表盘 + 首次配置引导页），对外接口与 `minitemplate/ui.lua` 一致 |
| `main.lua` | 业务入口：BLE 事件 / 凭证 / 30ms 刷新循环，沿用 `minitemplate/main.lua`，仅改 `PROJECT` 为 `NBDASH_NTM` |
| `wlanfuc.lua` | AP + HTTP 配置服务，沿用 `minitemplate/wlanfuc.lua` |
| `index.html` | 手机配置页，沿用 `minitemplate/index.html`；已去掉不可用的「个性化」页签 |
| `JBM96.bin` | 车速数字字体（96px，每字符前进 58px），`ui.lua` 从 `/luadb/JBM96.bin` 加载，缺失时回退 `opposans_m_22`；打包时不要漏掉 |
| `preview/main.lua` | 离线演示入口：不连车、不配网，84s 时间轴驱动 `ui.lua` |
| `preview/preview.html` | 同时间轴浏览器预览（320×240 逻辑坐标，2× 显示，可点阶段暂停查看） |
| `preview/_dryrun.py` | lupa + LVGL 桩干跑测试（97 项断言 + 2 轮 84s 演示回放） |
| `preview/preview*.png` | 由浏览器预览导出的效果图（Boost / 普通 / 阶段拼图） |

## 视觉与布局

| 区域 | 实现 |
|---|---|
| 背景 | `#06070a` 近黑底 + 8 条纵向栅格；正常为暗灰线，回收染淡绿，Boost 染橙红 |
| 顶栏 | 左：状态点 + 状态文字（`setSta`）；中：9 行纯色块叠出的梯形签 `READY` / `PARK` / `OFFLINE`；右：电压 `50.1V` |
| 左列 | `BATTERY` 22px 大数字 + `%`，10 段琥珀电量条（`floor(电量/10)` 亮格），`RANGE` 取整 km |
| 中轴 | `JBM96` 三位固定格车速（起点 x=73，格宽 58）：前导 0 用 `ghost #262729`，有效位 `#f4f4f2`，叠 1px 扫描线；下方 `KM/H`（x=214, y=139） |
| 右列 | 46×40 方框档位字（x=256, y=48，向右贴边）+ 4 个 3px 旋转小点准星（绕框右上角，随车速加速）+ 中文模式名；换档时边框/文字闪白 0.28s。准星不用 LVGL arc（真机小尺寸 arc 只渲染成中心圆点并导致演示卡死），改用普通圆角块定位 |
| 底部 | 24 段斜切功率条（每段 3 片错位 2px 形成平行四边形，顶 y=162 整体下移 8px）；左下峰值（y=180）、右下当前 kW（y=172）；右下角 ODO 风格单次里程 |
| Boost | 上下各 8 段 5px 能量带（`#661b12`→`#0d090b`）、顶部横线/底部 3px 亮线、车速下 6 层圆角辉光胶囊、功率条转橙红、`BOOST ACTIVE` 文案；4Hz 柔和脉冲 |
| 回收 | 功率为负且 `< -60W`：数字与功率条转绿，条量程按 1500W 计算，栅格轻微染绿 |
| 低电 | 电量 `<20%`：数字、亮格转红 |
| 调色板 | 熔岩 C1：`BG #06070a`、`INK #f4f4f2`、`DIM #8c8f96`、`ACC #ff5f1f`、`ACC2 #ffb020`、`HOT #ff2a1a`、`N_FX #ff3b1f`、`REGEN #5cff7a`、`BLUE #22d3ff` |

主要坐标写在 `ui.lua` 顶部常量区，`preview/preview.html` 使用同一组常量，修改时两边同步即可。
全部动效仅用 LVGL 7.4 的基础对象（矩形、label、`bg_color` / `opacity`，不含 arc/canvas/渐变/图片），
不依赖 canvas、渐变样式、图片或动画补间；圆角/发光均由纯色块叠加，避免固件差异。

## 数据映射

`updateDash(info)` 读取 `nbdash.info()` 字段：

| `info` 字段 | 界面映射 |
|---|---|
| `speed` | 车速（0–999，缓动显示，3 位补零前导 0 暗显） |
| `power` | 当前 kW = `power/1000`，保留 1 位小数；正=驱动（白/Boost 橙红），负=回收（绿）；功率条驱动量程 0–5000W，回收量程 0–1500W |
| `battery` | 电量百分比（缓动）；`<20` 红色告警；缺失显示 `--` 且 10 格全暗 |
| `range` | 四舍五入为整数 `N km`；缺失 `--` |
| `trip` | 右下 ODO 风格 8 位补零显示（前导 0 暗显）；例如 `12.3` → `000012.3 km` |
| `voltage` | 顶栏右侧 `NN.NV`；缺失 `--` |
| `locked` | 优先于 `gear`：档位显示 `P 已锁车`（琥珀），顶签 `PARK`（琥珀） |
| `gear` | 见下方映射表 |

`nbdash.info()` 只包含已经收到的字段；`nbdash` 当前不提供总里程、环境温度/天气、时钟、电流、骑行时长，
因此本主题的 NTM 仪表盘不显示这些项。右下角明确使用 `trip`（单次里程）做 ODO 风格展示，
不伪造总里程。若外部在 `info` 中额外提供 `peak_power` 或 `peak`（W），峰值会取它与本次统计值的较大者。

### 档位 `gear`

| `gear` | 字符 | 模式名 | 颜色 |
|---|---|---|---|
| `0` | `A` | 助力推行 | `#5cff7a` 绿 |
| `1` | `E` | 节能模式 | `#5cff7a` 绿 |
| `2` | `D` | 通勤模式 | `#22d3ff` 蓝 |
| `3` | `S` | 运动模式 | `#ff2a1a` 红 |
| `4, 5, ...` | `X` | 自定义模式 | `#ff2a1a` 红 |
| 缺失 / 未就绪 | `-` | `--` | `#8c8f96` 灰 |
| 锁车（`locked=true`） | `P` | 已锁车 | `#ffb020` 琥珀 |

### 派生状态

- **峰值功率**：本次在线期间观察到（或外部 `peak_power` 提供）的最大正功率，单位 kW，保留 1 位小数；`dashClear` 时清零。
- **Boost**：以平滑后的功率判定，`≥ 2000W` 进入，`≤ 1700W` 退出（回差防抖），锁车/离线强制退出；
  退出后峰值保留。阈值在 `ui.lua` 的 `BOOST_ON_W` / `BOOST_OFF_W` 中可调。
- 回收判定：平滑功率 `< -60W` 时视为回收；`-60W..+60W` 之间显示 `0.0 kW`。

## 对外接口

与 `minitemplate/ui.lua` 完全一致：

| 函数 | 说明 |
|---|---|
| `setSta(txt[, color])` | 顶栏状态点 + 文字；`color` 省略时「在线」为绿，其它为灰字 + 琥珀点 2Hz 快闪 |
| `setCfgSta(txt[, color])` | 配置引导页状态行（页面未创建时先缓存） |
| `refreshCfg()` | 从全局 `AP_SSID` / `AP_PASS` 刷新引导页文字和 Wi-Fi 二维码 |
| `configShow(on)` / `cfgVisible()` | 配置引导页显隐（与仪表互斥） |
| `dashShow(on)` / `dashVisible()` | 仪表显隐；显示时立即 `uiTick(0)` 绘制一帧 |
| `updateDash(info)` | 写入目标值与静态读数，同时更新档位/峰值，并重绘缓存项 |
| `dashClear(msg[, color])` | 断链/超时清空读数、峰值与 Boost，保留界面骨架并显示提示 |
| `uiTick(dt)` | 30ms 一帧：车速/功率/电量指数缓动、Boost 回差与脉冲、准星旋转、状态灯闪烁；仅变化项调 LVGL |
| `uiImageInfo/Path/Save/Reset` | 兼容 `wlanfuc` 保留路由的只读占位（NTM 主题不启用自定义图片） |
| `uiThemeGet()` | 可选导出；返回当前配色 hex 字符串，`main.lua` 的 `errColor()` 会取其中的 `red` |

## 上板 / 打包

1. 把 `nbdash/drv/smc/drv.lua` 或 `nbdash/drv/smct/drv.lua` 按板卡复制为 `nbdash/ntm/drv.lua`；
   `main.lua` 会 `require "drv"`。
2. 将 `nbdash/ntm/` 下的 `main.lua`、`ui.lua`、`wlanfuc.lua`、`drv.lua`、`index.html`、`JBM96.bin`
   打包进 LuatOS 固件 `/luadb`（或工程脚本搜索路径）。固件需包含 `nbdash`、`qlcd`、`lvgl`、`httpsrv`、`fskv` 等库。
3. 首次无凭证：显示 NTM 风格的「首次配置」引导页（二维码 + SSID/密码/URL + 状态行）；
   手机连 `DASH_xxxx` 后访问 `http://192.168.4.1/` 配对。配对成功后自动进入仪表盘。
4. 之后每次上电自动直连车辆并显示仪表盘。

> 只想看界面：把 `preview/main.lua` 覆盖到 `nbdash/ntm/main.lua` 打包（保留其他文件），
> 上电即循环播放 84s 演示；不初始化蓝牙与 AP。

## 预览与测试

浏览器预览（不需要固件）：

```sh
# 直接打开；或
python -m http.server 8000 --bind 127.0.0.1
# 浏览器访问 http://127.0.0.1:8000/nbdash/ntm/preview/preview.html
# 可加 ?t=41 定格在 Boost 阶段，?t=70 查看离线
```

干跑测试（需要 Python 3 + `pip install lupa`）：

```sh
cd nbdash/ntm
python preview/_dryrun.py
```

当前结果：`ALL PASS: 97 项断言`，`preview/main.lua` 连续 2 轮 84s 回放无 `log.error` / `log.warn`。
浏览器预览的脚本已 `node --check`；截图由无头 Edge 导出后人工核对。

### 演示时间轴（84s，`preview/main.lua` 与 `preview.html` 同步）

| 时间 | 场景 | 重点 |
|---|---|---|
| 0–5s | P 驻车 | 琥珀 `PARK` 签、`P 已锁车`、速度 `000` 灰显 |
| 5–11s | A 助力推行 | 绿色 `A`、10 段琥珀电量、0.3kW 起步 |
| 11–19s | E 节能模式 | 绿色 `E`，约 23km/h |
| 19–27s | D 通勤模式 | 蓝色 `D`，约 1.0kW |
| 27–35s | S 运动模式 | 红色 `S`，加速至 74km/h，功率约 1.9kW（Boost 不触发） |
| 35–47s | X 自定义模式 · BOOST | 红色 `X`，98km/h、5.7kW，`BOOST ACTIVE` + 辉光 + 能量带 + 满功率条 |
| 47–54s | S 高速巡航 | 94→80km/h，退出 Boost，峰值保持 5.7kW |
| 54–62s | D 动能回收 | 绿色负功率、绿色功率条、绿色栅格 |
| 62–68s | E 低电告警 | 18% 红字 + 1 格红色电量、9km 续航 |
| 68–72s | 离线 | `OFFLINE` 红签、琥珀闪烁状态点、`离线, 自动重连中…` |
| 72–84s | 恢复在线 | 回到 D 通勤模式，峰值重新统计 |

## 已知边界

- 真机首版曾出现演示停在 t=0：小尺寸准星 arc 在固件 LVGL 上只渲染成中心圆点，动态旋转更新会中断演示任务；现已改用 4 个普通圆角点，并给 `preview/main.lua` 加上 300ms+120ms 启动缓冲。
- 未在实车/真实 320×240 QLCD 上做硬件验证；干跑测试只验证 Lua 逻辑与 LVGL 调用参数，不能替代上板目视确认。
- 浏览器预览用 Bahnschrift / 微软雅黑近似真机 `opposans_m_12/16/22` 与 `JBM96`，字形宽度与真机可能略有差异；
  布局和颜色一致，最终以固件字体渲染为准。
- NTM 主题为固定熔岩配色，没有 `/theme`、`/upload` 持久化；`uiThemeApply/Reset` 等旧主题接口不提供，
  `index.html` 的「个性化」页签已移除，避免调用不存在的接口。
- `preview/main.lua` 中的低电场景由正常电量直接跳到 18%，用于演示告警样式，并非真实放电曲线。
