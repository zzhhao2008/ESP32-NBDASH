# nbdash / multitheme — 多主题切换示例

基于 [LUATOS_NG](https://github.com/zzhhao2008/LUATOS_NG) 的九号车机仪表盘**多主题**工程：
把现有的 `ntm` / `speedui` / `uidesign` 三套 UI 与新增的 **纯净仪表 PURE** 集成为可切换主题，手机配置页可**直接热切换**并**一键预览**，
开机时 `ui.lua` 根据已保存配置，用**写死的 `require "thm_xxx"`** 加载对应主题模块。

| 主题 | 主题 id | 源 UI | 模块文件 | 配色/图片 |
|---|---|---|---|---|
| **NTM**（熔岩 C1） | `ntm` | `../ntm/ui.lua` | `thm_ntm.lua` | 固定配色，不支持自定义配色/图片 |
| **APEX**（竞速舱） | `apex` | `../speedui/ui.lua` | `thm_apex.lua` | 支持 `/theme` 配色与 `/upload` 图片 |
| **默认**（uidesign） | `def`（默认主题） | `../uidesign/ui.lua` | `thm_def.lua` | 支持 `/theme` 配色与 `/upload` 图片 |
| **纯净**（PURE 纯净仪表） | `pure` | 新增（无单主题副本） | `thm_pure.lua` | 固定配色，不支持自定义配色/图片 |

## 文件构成

| 文件 | 说明 |
|---|---|
| `main.lua` | 业务入口：BLE 凭证/事件/刷新循环，沿用 `minitemplate/main.lua`，`PROJECT="NBDASH_MULTITHEME"` |
| `ui.lua` | **主题管理器**：开机读取 `fskv` 的 `ui_theme`，写死 `require` 加载主题模块；转发全部 UI 操作给当前实例；提供运行时热切换与一键预览 |
| `thm_ntm.lua` | NTM 主题模块（`new()` 工厂创建独立实例 + `destroy()` 整体销毁） |
| `thm_apex.lua` | APEX 主题模块（同上） |
| `thm_def.lua` | 默认主题模块（uidesign，同上） |
| `thm_pure.lua` | **纯净仪表**主题模块：只显示车速 / 功率 / 连接状态；280° 速度弧（R=94，线宽 8，单个 arc：BG=轨道/INDIC=进度）+ JBM96 两位数字、底部双向功率弧（单个原生 arc，驱动表底 3.0 kW / 回收表底 1.0 kW）+ 数字读数；周围 9 颗刻度 LED、1 层固定透明度辉光 arc、10 个轻量粒子方块、心跳/引导 LED、点火扫表自检；**不使用 canvas，仅 3 个 arc**；固定配色 |
| `thm_demo.lua` | 共享虚拟遥测时间轴（34s 一轮），在线「一键预览」与离线 `previews/main.lua` 共用 |
| `wlanfuc.lua` | AP + HTTP 配置服务：在原有接口上新增 `/themes`、`/setTheme`、`/previewTheme`，`/info` 附带当前主题与预览状态 |
| `index.html` | 手机配置页：新增「主题」页签（主题卡片、应用主题、一键预览/停止；不秒级轮询预览状态；NTM 下自动隐藏配色/图片设置） |
| `previews/main.lua` | 离线演示入口：替换 `main.lua` 上电自动循环播放虚拟遥测（不连车/不配网），可用顶部 `THEME` 指定主题 |
| `previews/pure_design.html` / `pure_design.png` | 纯净仪表设计稿浏览器预览（可交互 34s 时间轴 / 关键帧 / 尺寸标注）与静态截图 |
| `previews/_dryrun.py` | lupa + LVGL 桩干跑测试：启动/热切换/预览四主题全时间轴/纯净主题专项/HTTP 路由 |
| `JBM96.bin` | NTM 车速数字字体（`thm_ntm.lua` 从 `/luadb/JBM96.bin` 加载，缺失回退 `opposans_m_22`） |
| `JBM56.bin` / `car.png` / `lock.png` | APEX / 默认主题的车速字体、车模、小锁（`/luadb/...`） |
| `ReleaseNote_v1.4.0.md` | v1.4.0 发版说明（预览卡死 / WiFi 共存 / 扫描与图片加载修复，配套固件 V1008_15） |

## 鸟瞰：主题如何接入与切换

```
                  fskv "ui_theme"（保存的主题 id：ntm / apex / def / pure）
                              │
开机 main.lua → require "drv" → fskv.init() → require "ui"
                              │
                    ui.lua 读取 ui_theme
                              │
       逐项写死 require（不接受动态路径/变量）:
         if id == "ntm"  → require "thm_ntm"
         if id == "apex" → require "thm_apex"
         if id == "def"  → require "thm_def"
         if id == "pure" → require "thm_pure"
                              │
               mod.new() 创建实例（独立 root 容器）
                              │
     main / wlanfuc 调用 setSta / updateDash / dashShow / uiTick ...
                              │
                  ui.lua 转发给当前实例
                              │
    ┌─────────────────────────┴─────────────────────────┐
    │ 手机 POST /setTheme?id=xxx                        │
    │   → 保存 fskv → 新建目标主题实例 → 恢复页面/遥测缓存 │
    │   → 销毁旧实例（obj_del(root)）→ 立即生效，无需重启  │
    │                                                   │
    │ 手机 POST /previewTheme?id=xxx&sec=34             │
    │   → 临时 new() 一个预览实例（根容器在上层）         │
    │   → uiTick 驱动 thm_demo 虚拟遥测演示               │
    │   → 到时或停止 → destroy() 临时实例，原界面原样恢复  │
    └───────────────────────────────────────────────────┘
```

- **持久化**：`fskv` key `ui_theme`，值为主题 id 字符串；写入失败会在接口提示，重启后回退默认主题。
- **开机只加载选中的主题**：未选中的 `thm_*.lua` 不会被 `require`，节省 RAM；`ui.lua` 里的 `require "thm_xxx"` 必须保持字面量（不能拼变量或传路径）。
- **运行时热切换**：旧实例 `destroy()` 会调用 LUATOS_NG 的 `lvgl.obj_del(root)` 释放控件树；主题内所有 `sys.taskInit` 补间和 `lv_anim` 回调都带 `alive` 守卫，销毁后自动空转退出。
- **一键预览**：不改当前主题、不写 `ui_theme`；预览实例以 `new({ preview = true })` 创建，播放完（默认 34s）自动销毁并恢复当前主题的最新状态。预览期间底层当前主题暂停接收遥测刷新（避免两套主题同时绘制），结束后由 `restoreState` 回放最新页面状态与遥测。

## 手机配置页

打开 `http://192.168.4.1/` → **主题** 页签：

- 顶部「主题方案」列出 NTM / APEX / 默认 / 纯净 四张卡片：当前主题高亮，固定配色主题（NTM / 纯净）带标签；
- **一键预览**：`POST /previewTheme?id=xxx&sec=34`，设备屏幕临时播放虚拟遥测演示，可点「停止预览」。网页端**不实时轮询预览状态**：进入「主题」页、点击应用/预览/停止时读取一次 `/themes`，开始预览后仅挂一个一次性定时器在演示结束时同步一次，页面提示为静态的“约 34 秒后自动结束”。
- **应用主题**：`POST /setTheme?id=xxx`，立即热切换并保存，网页自动刷新配色/图片卡片的可见性；
- **个性化（配色方案 / 车辆图片 / 背景图片）**：仅当当前主题 `caps.colors` / `caps.images` 为 true 时显示（APEX 与默认主题）；NTM / 纯净 固定配色时隐藏并显示提示。
- **信息同步节奏**：网页 `/info` 轮询在**已连接车辆/就绪时 1 秒一次**；**未连接车辆时降为 10 秒一次**（点选车辆后的 30 秒配对窗口、清除配置后的 5 秒内仍保持快刷，避免配对提示迟滞）。`/themes`（主题列表/预览状态）**不做秒级轮询**：页面初始化、切到「主题」页、应用主题、开始/停止预览时各读取一次；预览启动后仅用一次性定时器在结束时补读一次，页面不实时刷新剩余秒数/演示阶段（接口本身仍返回实时 `preview` 字段供调试或其他前端使用）。

### 预览/演示时间轴（`thm_demo.lua`，34s 一轮）

| 时间 | 场景 | 重点效果 |
|---|---|---|
| 0–3s | 锁车驻车 | P 档 / 锁车画面 / `PARK` |
| 3–5s | 解锁待机 | APEX/默认的解锁过场，NTM 回 `READY` |
| 5–12s | 加速 0→58 km/h | 驱动功率 0.9→2.6 kW |
| 12–16s | 巡航 58 km/h | 稳定读数 |
| 16–22s | 全油门 76 km/h | 约 4.2 kW：NTM Boost 能量带/辉光、APEX 紫红粒子光晕、默认主题高速红闪 |
| 22–26s | 动能回收 | 负功率约 -1.2 kW，绿色功率条/回收线 |
| 26–29s | 低电告警 | E 档 18%，红色电量/闪烁 |
| 29–32s | 离线 | `dashClear("离线, 自动重连中…")` |
| 32–34s | 恢复在线 | D 档起步 22 km/h |

纯净主题对应表现：0–3s 锁车/零速心跳（LED 亮度呼吸）；3–5s 解锁触发 0.68s 点火扫表自检（弧 0→满→0、数字 `88`、功率「自检」、功率弧双向展开）；5–22s 冰青→琥珀→赤红主弧 + 9 颗 LED 刻度逐颗点亮 + 速度线粒子（≥2 kW 或急加速转紫红 Boost，刻度 LED 同时转紫红）；22–26s 绿色回收弧与向心绿线；29–32s 读数退为 `--`、LED/轨道压暗、状态「离线 · 重连中」琥珀闪烁。功率弧表底：驱动 3.0 kW / 回收 1.0 kW，超过表底时弧饱和而数字仍显示实际功率。

### HTTP 接口（`wlanfuc.lua`）

| 方法与路径 | 说明 | 返回要点 |
|---|---|---|
| `GET /themes` | 主题列表 + 当前主题 + 预览状态 | `data = { current, preview, themes[...] }` |
| `POST /setTheme?id=xxx` | 热切换并保存到 `fskv` | `{code, msg, data=themeState}`；未知主题/GET 拒绝 |
| `POST /previewTheme?id=xxx&sec=N` | 启动/替换预览（`sec` 限制 5..120，默认 34） | `data.preview = {id,name,elapsed,total,left,phase}` |
| `POST /previewTheme?id=stop` | 停止预览 | `data.preview = nil` |
| `GET /info` | 原有接口，新增 `theme`、`preview` 字段 | — |
| `GET/POST /theme`、`POST /upload` | 原有配色/图片接口；当前主题不支持时由 `ui.lua` 兜底拒绝并返回提示 | — |

---

## 如何加入一个新主题（重点）

> 目标：新增 `thm_new.lua`，在主题面板出现「New」卡片，可热切换、可一键预览、开机可持久化。

### 1. 新建 `thm_new.lua`：工厂 + 实例接口

主题文件是一个普通 Lua 模块，**不要写全局函数/全局变量**（所有状态放进 `new()` 内，保证可多实例并存：当前主题 + 预览实例）。最小骨架：

```lua
local F = {
    z12 = lvgl.font_get("opposans_m_12"),
    z16 = lvgl.font_get("opposans_m_16"),
    z22 = lvgl.font_get("opposans_m_22"),
}
F.spd = lvgl.font_load("/luadb/JBM56.bin") or F.z22

local M = {
    id = "new",                 -- 唯一 id（fskv/HTTP 用）
    name = "New",               -- 显示名
    desc = "一句话简介",
    order = 4,
    caps = { colors = true, images = true }, -- 是否支持 /theme 配色、/upload 图片
}

function M.new(opts)
    -- 1) 本实例独立根容器：所有控件必须挂在 root 下，不要直接挂 lvgl.scr_act()
    local root = lvgl.cont_create(lvgl.scr_act(), nil)
    lvgl.obj_set_size(root, 320, 240)
    lvgl.obj_set_pos(root, 0, 0)
    lvgl.obj_set_style_local_pad_all(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_radius(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_border_width(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 0)
    lvgl.obj_set_style_local_bg_color(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, lvgl.color_hex(0x0b1015))
    lvgl.obj_set_style_local_bg_opa(root, lvgl.OBJ_PART_MAIN, lvgl.STATE_DEFAULT, 255)

    local alive = true           -- 销毁守卫：动画/补间任务恢复后先判断
    local ui = { root = root }   -- 本实例控件表
    local g = { on = false, cfgOn = false, stale = true } -- 本实例运行状态

    local function alignTL(o, x, y)
        lvgl.obj_align(o, ui.dash, lvgl.ALIGN_IN_TOP_LEFT, x, y)
    end

    -- 2) 建界面：仪表放在 root 下；配置页也放 root 下（lazy 创建亦可）
    local function buildUI()
        local dash = lvgl.cont_create(root, nil)
        -- ... 创建 label / box / arc / canvas，坐标 320x240 ...
        ui.dash = dash
        lvgl.obj_set_hidden(dash, true)
    end
    buildUI()

    -- 3) 实现实例方法（通过 inst.xxx 暴露给 ui.lua）
    local function setSta(txt, color)
        -- 顶栏状态文字/状态点；不访问 nbdash / fskv / wlan
    end
    local function setCfgSta(txt, color) end
    local function refreshCfg() end
    local function configShow(on) g.cfgOn = on and true or false end
    local function cfgVisible() return g.cfgOn end
    local function dashShow(on) g.on = on and true or false end
    local function dashVisible() return g.on end
    local function updateDash(info) end
    local function dashClear(msg, color) end
    local function uiTick(dt) end
    -- 可选：uiImageInfo/Path/Save/Reset、uiThemeGet/Apply/Reset、carFx

    local inst
    inst = {
        id = M.id, name = M.name, root = root, alive = true,
        setSta = setSta, setCfgSta = setCfgSta, refreshCfg = refreshCfg,
        configShow = configShow, cfgVisible = cfgVisible,
        dashShow = dashShow, dashVisible = dashVisible,
        updateDash = updateDash, dashClear = dashClear, uiTick = uiTick,
        destroy = function()
            if not alive then return end
            alive = false
            inst.alive = false
            if lvgl and lvgl.obj_del then pcall(lvgl.obj_del, root) end
        end,
    }
    return inst
end

return M
```

#### 实例接口契约

| 方法 | 说明 |
|---|---|
| `setSta(txt[, color])` | 顶栏状态文字 + 状态点颜色；`color` 为 nil 时自行给默认样式（如「在线」绿、其余灰/琥珀闪烁由 `uiTick` 处理） |
| `setCfgSta(txt[, color])` | 首次配置引导页状态行；注意若页面未创建，最好缓存后回填（`ui.lua` 热切换时也会先 `configShow(true)` 再回放） |
| `refreshCfg()` | 从全局 `AP_SSID` / `AP_PASS` 刷新引导页文字与二维码（不直接调 wlan） |
| `configShow(on)` / `cfgVisible()` | 配置页显隐查询；`configShow(true)` 时隐藏仪表盘（主题内部互斥） |
| `dashShow(on)` / `dashVisible()` | 仪表显隐查询；显示时隐藏配置页并立即 `uiTick(0)` 渲染一帧 |
| `updateDash(info)` | 接收 `nbdash.info()` 裁剪快照，只记录目标值/读数，缓动重绘放在 `uiTick`；字段：`speed, power, battery, voltage, current?, gear, locked, range, trip, trip_time`（缺失为 nil） |
| `dashClear(msg[, color])` | 断链/超时：清空读数、保留骨架并显示提示（建议同时重置缓存/场景状态） |
| `uiTick(dt)` | main 循环每 30ms 调用一次；`dt` 秒；不可见/离线快速返回，只对变化项调 LVGL |
| `destroy()` | **必须实现**：置 `alive=false`，停止/忽略动画回调，`lvgl.obj_del(root)`；若创建了 `lv_anim` 模板可 `lvgl.anim_free(tpl)` |
| 可选 `uiImageInfo/Path/Save/Reset` | 支持 `/img`、`/upload` 时实现；不实现则 `ui.lua` 兜底返回 `false, "当前主题不支持自定义图片"` |
| 可选 `uiThemeGet/Apply/Reset` | 支持 `/theme` 时实现；`uiThemeGet()` 返回 6 位 hex 字段表（`main.errColor()` 读 `red`）；不实现则 `ui.lua` 返回固定配色提示 |
| 可选 `carFx(kind)` | 主题特有锁车/解锁场景接口（APEX/默认保留，供外部扩展调用）。有场景补间任务的推荐主题在 `new(opts)` 读取 `opts.preview`：`true` 时跳过 `sys.wait` 补间和入场滑动，直接 `sceneSet` 目标场景，保证预览不依赖动画时序 |

#### 动画 / 异步任务清理约定（热切换与预览必需）

主题可能在动画播放中途被销毁（切换或预览结束），所有异步回调都要有 `alive` 守卫：

```lua
-- 补间任务
sys.taskInit(function()
    sys.wait(300)
    if not alive then return end
    -- 操作控件...
end)

-- lv_anim 回调
lvgl.anim_set_exec_cb(tpl, function(_, v)
    if not alive then return end
    -- 操作控件...
end)
```

除回调外的补间入口本身也要判 `alive`（避免销毁后补间闭包再用到已释放的 `lv_anim` 模板）：

```lua
return function(x0, x1, o0, o1, ms, path)
    if not alive then return end
    -- anim_set_values / anim_start ...
end
```

`destroy()` 推荐顺序（现有 `thm_apex.lua` / `thm_def.lua` 已按此实现）：

```lua
destroy = function()
    if not alive then return end
    alive = false
    inst.alive = false
    -- ① 若主题用了 zbuff + lvgl.canvas_set_buffer：
    --    LuatOS 的 canvas_set_buffer 会装上 _canvas_gc，删除对象时会
    --    luat_heap_free(ext->dsc.data) 释放 zbuff 自己的缓冲；之后 Lua GC 回收 zbuff
    --    会再 free 一次 → 堆损坏/内核崩溃。删除前先把 canvas 信号回调换成空函数！
    if ui.cv and lvgl.obj_set_signal_cb then
        pcall(lvgl.obj_set_signal_cb, ui.cv, noop)
    end
    -- ② 停掉各对象上运行中的 lv_anim 副本（binder 的 anim_del 会按 var 删除该对象全部动画）
    for _, a in ipairs(animList) do
        if a.var then pcall(lvgl.anim_del, a.var) end
    end
    -- ③ 整体删除控件树
    pcall(lvgl.obj_del, root)
    -- ④ 释放补间模板
    for _, a in ipairs(animList) do
        pcall(lvgl.anim_free, a.tpl or a)
    end
    animList = {}
end
```

> ⚠️ **用 `zbuff` 当 LVGL canvas 缓冲的主题务必保留步骤 ①**：这是 LUATOS_NG `canvas_set_buffer` 绑定里 `_canvas_gc` 的坑，不处理时第一次热切换/预览销毁就可能破坏堆，之后加载字体或其他内存分配时随机崩溃（`StoreProhibited`）。同时 `obj_set_signal_cb` 不能传 `nil`（LVGL 删除对象时会直接调用 `signal_cb`），要传一个空的 Lua 函数。

现有四个主题已是这种写法（`thm_*.lua` 顶部 `M.new` 内 `alive` + `destroy`；`thm_apex` / `thm_def` 另含 `animList` 补间模板）。

#### 预览模式约定（避免"预览卡在第一幕"）

`uiThemePreview()` 创建预览实例时传入 `{ preview = true }`。新主题若包含锁车/解锁等场景动画，请按 `thm_apex.lua` / `thm_def.lua` 的写法处理：

- `M.new(opts)` 读取 `local previewMode = type(opts) == "table" and opts.preview and true or false`；
- 预览模式下 `dashShow(true)` 跳过入场滑动（直接把 `cont` 置 `(0,0)`、不透明 255），不要把控件留在动画起始的 0 透明度；
- 场景切换（`carFx`）在预览模式下直接 `sceneSet(...)`，不要 `sys.taskInit`/`sys.wait` 播补间，也不置 `sceneBusy`；虚拟时间轴在 3s 就会切到仪表盘，不能等异步动画把场景"解锁"出来；
- 没有任何场景状态的主题（如 `thm_ntm`、`thm_pure`）可只靠 `updateDash` + `uiTick` 驱动；`thm_pure` 仍读取 `opts.preview`，用于避免首次进入仪表时与预览时间轴重复触发点火扫表。

### 2. 在 `ui.lua` 注册元数据 + 写死 `require` 分支

1) `THEME_META` 增加一项，并把 id 加进 `THEME_ORDER`（可选改 `DEFAULT_THEME`）：

```lua
local THEME_ORDER = { "ntm", "apex", "def", "new" }
local THEME_META = {
    -- ... 已有主题 ...
    new = {
        id = "new", name = "New", order = 4,
        desc = "一句话简介",
        colors = true, images = true,
    },
}
```

2) 在 `requireTheme(id)` 中按**完全相同格式**添加写死分支（不要 `require(id .. ".lua")` 或传路径）：

```lua
    elseif id == "new" then
        local ok, m = pcall(function() return require "thm_new" end)
        if ok and type(m) == "table" then return m end
        log.error("nbdash", "加载主题 thm_new 失败", tostring(m))
        return nil
```

> 为什么强调写死：LuatOS 打包脚本/固件从 `/luadb` 按模块名字面量加载，动态路径既无法被静态收集也容易在真机找不到文件；三个分支在开机时也只会加载选中的那一个。

### 3. 打包

将 `ui.lua`、`wlanfuc.lua`、`index.html`、`thm_demo.lua`、**选中的 `thm_*.lua`**（新主题要连 `thm_new.lua` 一起）、新增主题用到的字体/图片放到 `/luadb` 根目录（文件名与 `require` 名称一致）；`drv.lua` 按板卡从 `../drv/smc/drv.lua` 或 `../drv/smct/drv.lua` 复制。固件需包含 `nbdash`、`qlcd`、`lvgl`（含 `lvgl.obj_del` / `lvgl.anim_free`，LUATOS_NG 已提供）、`httpsrv`、`fskv`。

若新主题不需要 `thm_demo.lua` 的通用演示字段，仍建议保持 `updateDash` 对上述字段的兼容，这样一键预览与离线演示无需额外改动即可工作；确实需要专属演示时，修改 `thm_demo.lua` 的 `snap/phase` 即可。

### 4. 自测

在 `previews/_dryrun.py` 的测试用例中加一段（或新增用例）：`require "ui"` → `uiThemeSelect("new")` → 喂 `updateDash` / 跑 `uiTick` → `uiThemePreview("new")` 跑完整 34s 自动结束。运行：

```sh
cd nbdash/multitheme
python previews/_dryrun.py          # 需要 python3 + pip install lupa
```

当前离线预览：

```sh
# 直接看界面（不连车/不配网）：把 previews/main.lua 复制覆盖 main.lua，
# 顶部 THEME 改成 "ntm" / "apex" / "def"，打包上电即循环播放。
# 浏览器预览手机配置页：任意静态服务器打开 index.html 即可看主题卡片 UI（接口需真机 AP）。
```

## 当前四主题的差异备忘

| 项目 | NTM（`thm_ntm.lua`） | APEX（`thm_apex.lua`） | 默认（`thm_def.lua`） | 纯净（`thm_pure.lua`） |
|---|---|---|---|---|
| 视觉 | 近黑栅格 + 梯形签 + Boost 能量带/辉光 | 200° 速度主弧 + 粒子速度线 + 点火扫表 | 大环速度表 + 右侧磁贴 + 车模锁车动画 | 墨黑留白 + 280° 速度主弧（R=94）+ 底部双向功率弧（原生 arc）+ LED 刻度；只显示车速/功率/连接状态 |
| 字体 | `JBM96.bin`（车速）+ `opposans_m_12/16/22` | `JBM56.bin`（车速）+ `opposans_m_*` | `JBM56.bin` + `opposans_m_*` | `JBM96.bin`（两位车速）+ `opposans_m_12/16/22` |
| 图片 | 无 | `car.png` / `lock.png` + 自定义上传 | 同 APEX | 无 |
| 配色 | 固定 | `/ui_theme.json` 持久化 | `/ui_theme.json` 持久化 | 固定（冰青/琥珀/赤红分级 + 橙驱动/绿回收 + 紫红 Boost） |
| 锁车/解锁 | 仅状态显示（无车模动画） | 车模滑入/锁车环淡入 | 小锁+车模场景 | 无锁车场景：零速心跳；解锁播 0.68s 点火扫表自检 |
| 粒子/画布 | 无（仅基础块） | 有（canvas 速度线） | 有（canvas 粒子） | 无 canvas：原生 arc ×3（主弧/辉光/功率单弧）+ LED ×13（9 刻度/心跳/3 引导珠）+ 10 个小方块速度线 |

- 四套主题均只做显示：不访问 `nbdash` / `fskv` / `wlan`；配置页/仪表盘互斥由主题内部实现，整体页面状态由 `ui.lua` 缓存并在热切换时重放。
- 运行期只读车辆状态（底层 `nbdash` 只发 `0x01` 读寄存器），本工程不写任何控车指令。

## 已知边界

- 尚未在真实 320×240 QLCD / 实车完成上板目视验证；`previews/_dryrun.py` 用 lupa + LVGL 桩验证 Lua 逻辑、参数与路由，不能替代真机验证。
- `thm_ntm.lua` / `thm_apex.lua` / `thm_def.lua` 由原 `ui.lua` 机械改造为实例工厂，内部渲染逻辑与原工程一致；如原主题有问题需回到对应目录同步修复。`thm_pure.lua` 是 multitheme 独有的新主题，没有 `singletheme/` 单主题副本。
- `thm_pure.lua` 已移除 canvas 并压缩为 **3 个原生 arc**：主弧用单个 arc 的 BG 部分画 280° 轨道、INDIC 部分画进度；辉光用单层 22px arc（固定 `line_opa`，不逐帧改样式）；底部功率弧合并为单个 arc（BG 画轨道，INDIC 由 `arc_set_angles` 按驱动/回收/自检动态设角度，颜色只在方向切换时改）。刻度/心跳/引导珠为 13 颗 LED，速度线为 10 个轻量圆角方块。之前版本 8 个 arc 每帧反复整块重绘会显著拉低帧率/堵塞渲染队列（加大下面的 msgbus 溢出风险），因此已压缩为 3 个 arc。表底固定为驱动 3.0 kW / 回收 1.0 kW，数字按实际功率显示；`caps.colors=false, images=false`，不实现配色/图片/carFx 接口。
- **预览卡第一帧 / 实连画面卡住根因（已修）**：LuatOS 的 `luat_msgbus_freertos.c` 队列仅 256 且满时 `xQueueSendFromISR` **静默丢弃**消息；而 `luat_timer_callback` 也走这个队列。`sys.wait(30)` 只挂一个一次性定时器，唤醒消息一旦被丢，该协程永久挂起（Lua 仍在跑、看门狗仍在喂，但画面永远停在当前帧）。LVGL 的 `lv_task_handler` 每 10ms 就往同一队列投一条消息，一帧渲染耗时超过 10ms 就会积压，把队列挤满。表现为：一键预览停在第一帧、实际连接后仪表不刷新、`playLock/playUnlock` 的半透明动画卡住、手机离开 AP 后恢复蓝牙的 `sys.wait(1500)` 永不执行。修复分两层：
  - **Lua 层（当前固件即生效）**：`main.lua` 刷新循环改为 `sys.timerLoopStart(uiRefreshTick, 30)` 循环定时器（丢一帧下帧续上）；连接 20s 看门狗、手机离开 AP 后 1.5s 恢复蓝牙都改为循环定时器内按截止时刻检查；`previews/main.lua` 离线演示与 `wlanfuc.lua` 的 AP/HTTP 启动（原 `sys.wait(500/1000)`）同样改为循环定时器状态机；`thm_apex/thm_def` 的锁车/解锁补间加代次 `sceneGen` 与 4s 截止兜底（`uiTick` 到点直接落位，迟到的 `sys.wait` 任务自动作废）；`main.lua` 全部 nbdash/WLAN 事件回调包 `pcall`，避免单次异常让 `sys.run()` 退出。
  - **固件层（需重新编译 LUATOS_NG）**：`main/idf5_main.c` 合并投递 `lv_task_handler`（队列最多 1 条，消除 100Hz 消息洪水）；`luat_msgbus_freertos.c` 队列 256→512 并新增任务上下文可阻塞的 `luat_msgbus_put_wait()`；`luat_timer_freertos.c` 的定时器消息改用 `luat_msgbus_put_wait(&msg, 50)`，瞬时拥塞不再丢唤醒。只刷脚本不重编固件也能解决卡死（Lua 层自愈）；重编后从根上避免丢消息。
- 多次「一键预览」会反复 `new()/destroy()` 主题实例，产生少量 Lua GC 垃圾（`zbuff`/闭包），由 LuatOS GC 回收；`destroy()` 会先按对象 `lvgl.anim_del(var)` 停掉运行中的动画副本、再 `obj_del(root)`、最后 `anim_free` 模板，任务/回调/补间入口均有 `alive` 守卫。若长期频繁预览担心内存碎片，建议在预览次数较多后重启或按需 `collectgarbage()`。
- 预览/切换时的主题异常已隔离：预览初始化失败会立即销毁临时根容器并返回错误；预览 `uiTick` 抛错只记日志/结束预览。常驻主题的 `uiTick/updateDash` 热路径直接调用、不再每帧套 `pcall`，异常由 `main.lua` 刷新循环的 `pcall(refreshTickOnce)` 错误边界统一兜住（限频记日志，不会退出刷新循环）。`setSta/setCfgSta/refreshCfg/configShow/dashShow/dashClear` 等低频转发仍用 `pcall` 保护。
- 预览层出现后，`ui.lua` 的全局转发改为只缓存状态（页面/状态行/遥测），不再往被遮住的当前主题实例写入/重绘，同时隐藏常驻实例根容器避免两套控件树叠加绘制；预览结束时恢复根容器显示并由 `restoreState` 把缓存的最新状态补回，避免预览停在旧帧或底层恢复后不更新。
- 性能整理：`main.lua` 刷新循环的 `pcall` 改为引用固定函数 `refreshTickOnce`（不再每 30ms 新建闭包）；看门狗/AP 恢复/扫描超时等秒级任务从每帧检查降为每 8 帧（约 240ms）检查一次；遥测快照日志由约 3s 降为约 15s 一次；`ui.lua` 的 `updateDash` 直接保存快照引用（不再每 150ms 拷贝表），`uiTick/dashVisible/updateDash` 去掉热路径上的重复 `pcall`；`wlanfuc.lua` 启动状态机与 `previews/main.lua` 的 `pcall` 也改为引用固定函数。
- `require` 的字面量分支是硬约束：**新增/删除主题必须同步修改 `ui.lua` 的 `requireTheme()`，不能改为传文件路径**。
- 主题热切换只在 `main.lua` 已启动的界面生命周期内安全；若运行中收到异常事件导致页面状态与 `ui.lua` 缓存不一致，可在手机「主题」页重新点一次「应用主题」重建目标主题。
- 手机配置页的「个性化」配色预览面板沿用 APEX 旧版造型示意，仅作配色参考，不代表当前主题实际版式。
