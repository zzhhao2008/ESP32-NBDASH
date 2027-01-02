# singletheme/apex — APEX 竞速舱（单主题 · 独立工程）

从 [`multitheme/thm_apex.lua`](../../multitheme/thm_apex.lua) 抽离出来的 **APEX 竞速舱** 单主题工程：
不再有主题管理器、主题表和热切换，`ui.lua` 本身就是 APEX 仪表；手机配置页保留**除主题切换外的全部远程配置**，
并保留设备端**一键预览**（约 34s 虚拟遥测演示）。

> 本工程独立于 `singletheme/` 下已有工程（`minitemplate` / `ntm` / `speedui` / `uidesign`），
> 目录、文件与代码均不依赖它们；`multitheme/` 保持原样未改动。
> 旧版 `singletheme/speedui/` 是早期 APEX 完整版，本工程是 multitheme 内优化版 `thm_apex` 的抽离 + 深度性能优化版。

## 文件构成

| 文件 | 说明 |
|---|---|
| `main.lua` | 业务入口：BLE 凭证/事件/刷新循环（沿用 multitheme/main.lua，`PROJECT="NBDASH_APEX"`） |
| `ui.lua` | **APEX 竞速舱 UI 本体**：实例工厂 + 全局 UI 接口 + 一键预览管理（无主题切换） |
| `wlanfuc.lua` | AP + HTTP 配置服务：扫描/绑定/清除、配色、图片上传/预览、OTA、日志、`/preview` 一键预览；已移除 `/themes` `/setTheme` `/previewTheme` |
| `thm_demo.lua` | 一键预览与离线演示共用虚拟遥测时间轴（34s 一轮） |
| `index.html` | 手机配置页：仪表 / 扫描 / 个性化（主题预览 + 配色 + 车辆图片 + 背景图片）/ 升级 / 日志；无主题切换列表 |
| `previews/main.lua` | 离线演示入口：替换 `main.lua` 上电即循环播放虚拟遥测（不连车/不配网） |
| `previews/_dryrun.py` | lupa + LVGL 桩干跑测试（A~H 用例 + 静态守护 + 性能计数器） |
| `JBM56.bin` / `car.png` / `lock.png` | 车速字体、车模、小锁（放 `/luadb/`） |

## 保留 / 移除的功能

**保留（远程配置，除主题切换外全部保留）**

- 热点 `DASH_<MAC后4位>` + 随机口令（`fskv ap_pass`），`http://192.168.4.1/` 配置页
- 扫描车辆 / 手动添加 / 选车绑定（车上按 P 键配对）/ 清除已配对车辆
- 仪表实时信息、事件日志
- 个性化：`/theme` 13 项配色（预设/取色器/hex，落盘 `/ui_theme.json`，实时生效）
- 个性化：车辆图片、背景图片裁剪压缩上传（`/upload` `/img`，清单 `/ui_images.json`）
- OTA 分块上传 + MD5 校验（`/ota/*`）
- **一键预览**：设备屏幕临时播放 34s 虚拟遥测（锁车→解锁点火→加速→巡航→全油门 Boost→回收→低电→离线→恢复），
  不改变车辆连接、不改变常驻页面与遥测，结束/停止后自动恢复

**移除（仅主题相关）**

- `fskv ui_theme` 持久化、`THEME_META` / `THEME_ORDER` / `require "thm_*"` 分支
- `/themes`、`/setTheme`、`/previewTheme` 接口与网页「主题方案」卡片/应用主题按钮
- `uiThemeCurrent/uiThemeList/uiThemeSelect/uiThemePreview/uiThemePreviewStatus` 等主题管理接口

## 打包与上电

1. 复制 `../../drv/smc/drv.lua` 或 `../../drv/smct/drv.lua` 为本工程目录下 `drv.lua`（按板卡选择）。
2. 用 LuatOS Tools 打包到 `/luadb`：`main.lua`、`ui.lua`、`wlanfuc.lua`、`thm_demo.lua`、`drv.lua`、`index.html`、
   `JBM56.bin`、`car.png`、`lock.png`（`thm_demo.lua` 必须打包，一鍵预览/离线演示 `require "thm_demo"`）。
3. 烧录固件 [`../../../luatos/LuatOS-SoC_V1008_15_ESP32S3.soc`](../../../luatos/LuatOS-SoC_V1008_15_ESP32S3.soc)（**必须 V1008_15 及以上**；该固件含 `nbdash`、`qlcd`、`lvgl`、`httpsrv`、`fskv`）。
   > ⚠️ 不要用 V1008_14：V1008_14 的后备 Lua 堆是 .bss 里的 92KB 静态数组（PSRAM 下未使用却白占内部 RAM），
   > 叠加 LVGL 后内部堆不足，`wlan.createAP` 走到 `ieee80211_hostap_attach` 分配信标失败会空指针崩溃
   > （LoadProhibited / EXCVADDR 0x2c，开机即重启）。V1008_15 已修复（静态数组改按需分配 + 内部堆优化）。
4. 只看 UI：把 `previews/main.lua` 覆盖为 `main.lua` 后打包，上电即 34s 循环演示。

## 全局 UI 接口（`ui.lua`）

与 `minitemplate/ui.lua` 约定一致，`main.lua` / `wlanfuc.lua` 直接调用：

| 函数 | 说明 |
|---|---|
| `setSta(txt[, color])` / `setCfgSta(txt[, color])` | 顶栏状态、配置页状态行（同值重复调用直接跳过） |
| `refreshCfg()` | 从 `AP_SSID`/`AP_PASS` 刷新引导页文字与二维码（SSID/口令未变不重建二维码） |
| `configShow(on)` / `cfgVisible()` | 首次配置引导页显隐（与仪表互斥） |
| `dashShow(on)` / `dashVisible()` | 仪表显隐（显示时触发入场位移与点火扫表） |
| `updateDash(info)` | 写入遥测目标值；只记录缓存，绘制在 `uiTick` |
| `dashClear(msg[, color])` | 断链/超时清空读数、保留骨架并显示提示 |
| `uiTick(dt)` | 约 30ms 一帧：缓动、告警闪烁、重区域按节拍刷新 |
| `uiImageInfo/Path/Save/Reset` | 自定义车辆/背景图片（PNG，根目录持久化） |
| `uiThemeGet/Apply/Reset` | 配色读取/应用/恢复（立即刷新当前实例，演示预览期间同样生效） |
| `uiPreviewStart(sec)` / `uiPreviewStop()` / `uiPreviewStatus()` / `uiPreviewActive()` | 一键预览（`sec` 默认 34，限制 5..120） |

### 一键预览 HTTP 接口（`wlanfuc.lua`）

| 方法与路径 | 说明 | 返回要点 |
|---|---|---|
| `GET /preview` | 查询预览状态 | `{ code=1, data={ preview = {name,elapsed,total,left,phase}|nil } }` |
| `POST /preview[?sec=N]` | 启动/替换预览 | 同上 |
| `POST /preview/stop` 或 `POST /preview?stop=1` | 停止预览 | 同上（`preview` 为空） |
| `GET /info` | 原有接口，含 `preview` 字段（预览中才有值；已无 `theme` 字段） | — |
| `GET/POST /theme`、`POST /upload`、`GET /img`、`/ota/*` | 与 multitheme 相同的配色/图片/OTA 接口 | — |

网页「个性化」页顶部为「主题预览」卡片：一个 **一键预览 / 停止预览** 按钮 + 静态说明；
不做秒级轮询——只在进入个性化页、点击按钮、预览预计结束时各读一次 `/preview`，预览状态也会随 `/info` 同步。

### 时间轴（`thm_demo.lua`，34s 一轮）

| 时间 | 场景 | APEX 表现 |
|---|---|---|
| 0–3s | 锁车驻车 | P 档 / 锁车环 + 小锁呼吸 + 车模滑入 |
| 3–5s | 解锁待机 | 车模滑出、锁车环淡出、仪表淡入 + 0.68s 点火扫表自检 |
| 5–12s | 加速 0→58 km/h | 速度弧随分级变色（冰青→琥珀→赤红）、速度线粒子 |
| 12–16s | 巡航 58 km/h | 稳态读数 |
| 16–22s | 全油门 76 km/h | 4.2kW：紫红辉光弧 + 紫红粒子 + 红字闪烁 |
| 22–26s | 动能回收 | 绿色功率条 + 向心绿色回收线 |
| 26–29s | 低电告警 | E 档 18%，电量数字/8 段条闪烁 |
| 29–32s | 离线 | 读数退为 `--`、画布只留暗刻度、`离线, 自动重连中…` |
| 32–34s | 恢复在线 | D 档起步 22 km/h |

## 性能优化（相对 `multitheme/thm_apex.lua`）

优化目标：**在保留 APEX 全部视觉元素的前提下，压缩每帧 Lua 执行量、LVGL 调用次数与 182×182 重区域的刷新频率/面积。**

1. **重区域节拍化（`BIG_DT = 0.04s`，约 22Hz）**
   182×182 速度弧区的所有大开销操作——主弧值/颜色、弧后辉光、粒子物理与 FX 画布重绘——统一放到同一个节拍里执行；
   小控件（车速数字、状态、档位、电量、功率条、状态灯）仍随 30ms 主循环按需更新。
   30ms 主循环下节拍约每 4 帧刷新 3 帧（22.5Hz），且弧值与画布在同一次节拍中失效，LVGL 合并为一次重区域刷新。
2. **弧后辉光从 canvas 宽折线改为原生 arc**
   旧版 `drawHalo` 每帧在画布上画最多 17 笔 22px 半透明粗斜线（`canvas_draw_line` 走逐像素 mask，成本极高）；
   现改为 1 个 22px 原生 `arc`（`ui.glow`），仅在 Boost 条件满足时显示，透明度按 8 级量化脉动（约 20Hz 仅一次样式变化），
   不再进入 canvas 绘制。静止/普通行驶时该对象隐藏，零成本。
3. **待机心跳从整块 canvas 9Hz 重绘改为 8×8 原生圆点**
   旧版怠速时每 0.11s 清空并重绘整块 182×182 画布（连带使 LVGL 重绘整块弧区）。现改为弧起点处 8×8 圆角方块
   `ui.hb`，按 15 级透明度量化呼吸；每次只失效 8×8 区域。**怠速时 canvas 与速度弧完全不再刷新。**
4. **FX 画布按需重绘**
   只有存在活跃粒子、刻度点亮数变化、或显式 `fxRedraw`（入场/点火/换肤/去背景）时才清屏重绘；
   无粒子滑行/怠速不触碰画布。粒子步进使用节拍累计的真实 dt，运动速度与旧版一致。
5. **粒子对象池 + 交换删除**
   预分配 `MAX_PARTS=24` 个粒子表，活跃区 `pool[1..active]`，删除用「与末尾交换」O(1)；
   不再每帧 `math.random` 生成新表、不再 `table.remove` 搬移数组 → 零逐帧表分配/GC 压力。
   并发上限 38→24，生成率上限 70/s→44/s（行驶）/40/s（回收），单帧画线峰值从 ~48 降到 ~25（实测见下表）。
6. **刻度/几何/衍生色预计算**
   17 根刻度线的取整坐标、粗细、红线标记在模块加载时一次性算好；刻度灰/红线暗底/红线区色/Power 刻度色在主题加载/改色时
   预混合，绘制路径不再做三角函数与 `mixColor` 运算。
7. **颜色/函数/缓存局部化**
   `lvgl.color_hex` 结果按 RGB 缓存；热路径 lvgl/math 函数经局部 `LV` 表访问；
   所有控件坚持「变化才调 LVGL」：车速整数不变不 `set_text/align`、文本不变不 setColor、
   电池 8 段只刷新颜色变化的那几段（旧版每次重设全部 8 段）、同值 `setSta/setCfgSta` 直接返回、
   `refreshCfg` 在 SSID/口令未变时不重建二维码；功率条可见性切换时才调 `obj_set_hidden`。
8. **一键预览改为「同一实例演示模式」，不再建第二棵树**
   旧版预览会再创建一个完整实例（约 66 个 LVGL 对象 + 第二块 182×182×2 的 66KB `zbuff`）并隐藏常驻根容器，结束后再销毁；
   现复用常驻实例：进入预览时瞬时复位（取消在途补间/场景任务、清运行期缓存、置 `instant` 跳过入场滑动），由 `thm_demo`
   驱动同一套控件；预览期间实时遥测只写入 `S` 缓存、不落控件树；结束/停止时按 `S` 回放页面/状态/遥测（`snapValues`
   直接落到目标值，不扫表）。预览期间对象数/画布数不变，无第二块 zbuff、无销毁与双重释放风险；
   `thm_demo.lua` 改为首次预览时才 `require`（离线演示入口 `previews/main.lua` 自行 require）。
9. **去掉额外全屏根容器**
   仪表盘顶层 `cont` 与配置页 `cfg` 直接挂 `scr_act`（各自不透明底色，`applyColors` 同步屏幕底色），
   不再多包一层 320×240 root 容器；少一个全屏对象与一层绘制。预览/恢复现场通过同一实例的复位与回放完成。
10. **入场动画去掉全屏透明度级联**
    旧版 `contSlide` 同时动画全屏容器位置 + `opa_scale`（整屏 alpha 混合）；现只做 16px→0 位移。
11. **热路径去重复 pcall / 看门狗降频 / 日志收口**
    `main.lua` 刷新循环已有 `pcall(refreshTickOnce)`，`uiTick`、`updateDash`、`dashClear`、`dashVisible` 等每帧/每 150ms
    路径不再二次 `pcall`；`setSta/setCfgSta/refreshCfg/configShow/dashShow` 等可能来自 HTTP 回调的入口仍保留错误隔离 `pcall`。
    扫描 18s / 连接 20s / 离开 AP 1.5s 恢复的看门狗由每 30ms 检查降为每 8 帧（约 240ms）检查；遥测 `json.encode`
    串口日志 3s→15s→60s 一次；`S.dashInfo` 直接保存快照引用，不再每 150ms 拷贝表。顺带修复 `setSta` 漏写实例前向 `local`
    声明、实例方法覆盖全局 `setSta`（导致 `S.staTxt` 不更新、预览结束后状态栏被清空）的隐藏问题。

### 干跑对比（同一 LVGL 桩、同一脚本场景，统计 Lua 侧调用次数）

场景：进入仪表后 **怠速 150 帧（4.5s）** / **行驶 300 帧（9s，每 5 帧喂一次 72km/h·3.6kW）**。
统计对象为桩内 lvgl 调用次数，只用于对比相对开销，不代表真机帧率。

| 指标 | 旧 `thm_apex.lua` | 新 `ui.lua` | 变化 |
|---|---|---|---|
| 怠速 canvas 画线调用 | 722（38 次整块重绘） | **0** | −100% |
| 怠速 `arc_set_value` | 0 | 0 | — |
| 行驶 canvas 重绘帧 | 297 / 300 | **222 / 300**（约 22Hz 节拍） | −25% |
| 行驶 canvas 画线总数 | 12,849 | **4,619** | −64% |
| 行驶画布宽线(≥10px)次数 | 5,550 | **0** | −100% |
| 单帧 canvas 画线峰值 | 48 | **25** | −48% |
| 行驶背景色样式调用 | 214 | **50** | −77% |
| 行驶 `obj_align` 调用 | 107 | 107 | 相同（已是最小变化集） |

> 注：LVGL 桩不模拟 SPI 刷新面积；真机上重区域刷新还受 `lv_inval` 合并与 QLCD 刷新面积影响，节拍化 + 去掉宽线 + 怠速零画布
> 对 SPI 占用与帧预算的改善会比表中 Lua 调用次数更明显。真机仍待目视验证。

## 自测

```sh
cd nbdash/singletheme/apex
python previews/_dryrun.py          # 需要 python3 + pip install lupa
```

覆盖：A 启动/全局接口/配置页缓存/控件拓扑（5 arc 含 1 个 22px 辉光弧、8×8 心跳点）·
B 数据/锁车解锁/电量 100%/低电/离线恢复 · C 一键预览（同实例演示：对象数/画布数不变、实时遥测仅缓存且结束后恢复、
34s 全时间轴 + 节拍与画线预算、停止/最短 5s、配置页与锁车页发起预览/恢复、预览中断链恢复离线仪表）·
D 配色/自定义图片/背景图模式（背景图下画布零重绘）· E `previews/main.lua` 离线演示 2 轮 ·
F wlanfuc 单主题路由（`/preview` 起停、`/info` 无 `theme`、旧主题接口已移除、固件版本告警）· G 性能不变量（怠速零画布/零弧值、节拍/预算、
无宽线、只 1 块 canvas）· H 场景补间看门狗兜底；并对 main / previews/main / wlanfuc / ui.lua 做静态守护
（不得依赖 `sys.wait` 驱动循环、热路径不得新建 `pcall` 闭包、ui.lua 无 `table.remove`/`drawHalo`/主题切换接口、无实例 root 容器）。

## 已知边界

- 尚未在真实 320×240 QLCD / 实车完成上板目视验证；干跑通过只代表 Lua 逻辑、参数与调用预算正确。
- 视觉差异：辉光由「沿指示弧的 22px 脉动折线」改为「22px 原生 arc 辉光」；心跳由「canvas 十字粗线圆点」改为「8×8 原生圆点」；
  粒子上限与生成率下调（密度略减，单笔速度线粗细/寿命不变）；入场动画只位移不淡入。均保持同一配色与几何布局。
- 一键预览复用常驻实例：不再创建第二棵控件树/第二块 66KB `zbuff`，也不调用 `destroy()`；进入与退出预览时取消在途补间/场景任务
  并瞬时复位（`resetRuntime`），随后按缓存的 `S` 回放页面/状态/最新遥测。预览期间改动配色/图片即时生效并保留，预览结束后不改变
  车辆连接，只恢复预览前页面并应用期间缓存的最新遥测/断链状态（`lastLocked` 决定离线时停在锁车还是离线仪表页）。
  `thm_demo.lua` 仍必须打包（首次预览时 `require`，缺失会导致预览启动失败并回到原现场）。
- 固件要求：**LuatOS V1008_15 及以上**（见 `../../../luatos/LuatOS-SoC_V1008_15_ESP32S3.soc`，MD5 `36df43fd81cd705efc5eeb22c4fb29fb`）；
  V1008_14 会在 `wlan.createAP` 处因内部 RAM 不足触发 `ieee80211_hostap_attach` 空指针崩溃（已由脚本启动时打印告警）。
  Lua 5.3+ 均可，代码未使用 5.4 专属语法。
