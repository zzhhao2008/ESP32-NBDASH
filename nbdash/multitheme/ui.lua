------------------------------------------------------------
-- nbdash multitheme · ui.lua — 主题管理器 / UI 操作分发器
--
-- 启动时按已保存的配置（fskv key "ui_theme"）选择主题，并通过
--   写死的 require "thm_ntm" / require "thm_apex" / require "thm_def" / require "thm_pure"
-- 加载对应主题模块（LuatOS 的 require 只接受字面量路径，不能传变量）。
-- 主题模块用 new() 创建独立 UI 实例，本文件把 main.lua / wlanfuc.lua
-- 调用的全局 UI 操作转发给当前实例；支持运行时热切换与一键预览。
--
-- 对外保持与 minitemplate/ui.lua 一致的全局函数：
--   setSta / setCfgSta / refreshCfg / configShow / cfgVisible /
--   dashShow / dashVisible / updateDash / dashClear / uiTick /
--   uiImageInfo / uiImagePath / uiImageSave / uiImageReset /
--   uiThemeGet / uiThemeApply / uiThemeReset
-- 额外提供给网页主题面板（wlanfuc.lua）：
--   uiThemeCurrent / uiThemeList / uiThemeSelect /
--   uiThemePreview / uiThemePreviewStop / uiThemePreviewStatus
------------------------------------------------------------
ui = ui or {}

local DEMO = require "thm_demo"

------------------------------------------------------------
-- 主题表：新增主题时在 ui.lua 里补充这里 + requireTheme 分支
------------------------------------------------------------
local THEME_KEY = "ui_theme"       -- fskv 持久化 key（重启后仍生效）
local DEFAULT_THEME = "def"        -- 首次启动默认主题：默认(uidesign)
local THEME_ORDER = { "ntm", "apex", "def", "pure" }
local THEME_META = {
    ntm = {
        id = "ntm", name = "NTM", order = 1,
        desc = "熔岩 C1：梯形状态签 / 栅格底 / Boost 能量带",
        colors = false, images = false,
    },
    apex = {
        id = "apex", name = "APEX", order = 2,
        desc = "竞速舱：200° 速度主弧 / 粒子速度线 / 点火扫表",
        colors = true, images = true,
    },
    def = {
        id = "def", name = "默认", order = 3,
        desc = "大环速度表 / 右侧磁贴 / 锁车车模（uidesign）",
        colors = true, images = true,
    },
    pure = {
        id = "pure", name = "纯净", order = 4,
        desc = "纯净仪表：280° 速度弧 / 双向功率弧 / 粒子辉光",
        colors = false, images = false,
    },
}

local FALLBACK_THEME = {
    bg = "0b1015", panel = "151e27", track = "1e2a35", text = "e8f1f6",
    dim = "74848f", accent = "00c896", amber = "f5a623", green = "36c26e",
    orange = "ff9f43", red = "e0555a", stale = "3c4a57", spark = "c6f5e6",
    sparkBoost = "ff4bd8",
}

local function themeExists(id)
    return type(id) == "string" and THEME_META[id] ~= nil
end

------------------------------------------------------------
-- 写死的 require 分支：只接受字面量模块名
--   不要改成 require(变量) 或 require(path)：LuatOS 固件不支持动态路径
------------------------------------------------------------
local function requireTheme(id)
    if id == "ntm" then
        local ok, m = pcall(function() return require "thm_ntm" end)
        if ok and type(m) == "table" then return m end
        log.error("nbdash", "加载主题 thm_ntm 失败", tostring(m))
        return nil
    elseif id == "apex" then
        local ok, m = pcall(function() return require "thm_apex" end)
        if ok and type(m) == "table" then return m end
        log.error("nbdash", "加载主题 thm_apex 失败", tostring(m))
        return nil
    elseif id == "def" then
        local ok, m = pcall(function() return require "thm_def" end)
        if ok and type(m) == "table" then return m end
        log.error("nbdash", "加载主题 thm_def 失败", tostring(m))
        return nil
    elseif id == "pure" then
        local ok, m = pcall(function() return require "thm_pure" end)
        if ok and type(m) == "table" then return m end
        log.error("nbdash", "加载主题 thm_pure 失败", tostring(m))
        return nil
    end
    return nil
end

------------------------------------------------------------
-- 运行期状态（跨主题切换保留，用于重建新主题界面）
------------------------------------------------------------
local S = {
    id = nil,
    mod = nil,
    inst = nil,
    page = "none",            -- none / cfg / dash
    staTxt = "", staCol = nil,
    cfgTxt = nil, cfgCol = nil,
    dashInfo = nil,           -- 最近一份遥测（切换主题后重放）
    cleared = true,
    clearMsg = "等待数据", clearCol = nil,
    preview = nil,            -- { id, name, inst, t, frame, duration, phase, offline }
}

local function copyInfo(info)
    if type(info) ~= "table" then
        return nil
    end
    local t = {}
    for k, v in pairs(info) do
        t[k] = v
    end
    return t
end

local function savedThemeId()
    -- previews/main.lua 可用 UI_THEME_FORCE 指定离线演示主题
    local force = rawget(_G, "UI_THEME_FORCE")
    if themeExists(force) then
        return force
    end
    local ok, v = pcall(function()
        if fskv and fskv.get then
            return fskv.get(THEME_KEY)
        end
    end)
    if ok and themeExists(v) then
        return v
    end
    return DEFAULT_THEME
end

local function buildInstance(id, opts)
    local mod = requireTheme(id)
    if type(mod) ~= "table" or type(mod.new) ~= "function" then
        return nil, nil, "主题模块无效"
    end
    local ok, inst = pcall(mod.new, type(opts) == "table" and opts or {})
    if not ok or type(inst) ~= "table" then
        log.error("nbdash", "创建主题实例失败", id, tostring(inst))
        return nil, mod, tostring(inst)
    end
    return inst, mod
end

-- 把缓存的页面/状态重放到新实例（主题热切换时调用）
local function restoreState(inst)
    if inst.setSta then
        inst.setSta(S.staTxt, S.staCol)
    end
    -- 先显示配置页(部分主题的 setCfgSta 需要页面已创建)，再回填状态行
    if S.page == "cfg" and inst.configShow then
        inst.configShow(true)
    end
    if inst.setCfgSta and S.cfgTxt ~= nil then
        inst.setCfgSta(S.cfgTxt, S.cfgCol)
    end
    if S.page == "dash" and inst.dashShow then
        inst.dashShow(true)
    elseif S.page == "none" then
        if inst.configShow then inst.configShow(false) end
        if inst.dashShow then inst.dashShow(false) end
    end
    if inst.refreshCfg then
        inst.refreshCfg()
    end
    if S.cleared then
        if inst.dashClear then
            inst.dashClear(S.clearMsg or "等待数据", S.clearCol)
        end
    elseif S.dashInfo and inst.updateDash then
        inst.updateDash(S.dashInfo)
    end
end

------------------------------------------------------------
-- 预览：临时创建一个主题实例播放 thm_demo 虚拟时间轴
--   预览实例根容器最后创建 → 覆盖在当前界面之上；结束销毁根容器即恢复
------------------------------------------------------------
local function stopPreview(reason)
    local p = S.preview
    if not p then
        return false
    end
    S.preview = nil
    if p.inst and p.inst.destroy then
        pcall(p.inst.destroy)
    end
    -- 预览期间底层主题暂停了刷新；移除预览覆盖层后把缓存的页面/状态/遥测补回，
    -- 否则底层会停在进入预览前的那一帧（看起来也像"卡住"）。
    if S.inst then
        local ok, err = pcall(restoreState, S.inst)
        if not ok then
            log.warn("nbdash", "预览结束后恢复主题状态失败", tostring(err))
        end
    end
    log.info("nbdash", "主题预览结束", tostring(p.id), tostring(reason or ""))
    return true
end

local function previewAdvance(dt)
    local p = S.preview
    if not p then
        return
    end
    p.t = p.t + dt
    if p.t >= p.duration then
        stopPreview("done")
        return
    end
    local inst = p.inst
    if inst.uiTick then
        inst.uiTick(dt)
    end
    p.frame = p.frame + 1
    if p.frame >= 5 then
        p.frame = 0
        local tt = math.fmod(p.t, DEMO.CYCLE)
        local ph = DEMO.phase(tt)
        if ph ~= p.curPhase then
            p.curPhase = ph
            p.phase = ph
            log.info("nbdash-preview", string.format("t=%.1fs %s", p.t, ph))
        end
        local info, off = DEMO.snap(tt)
        if off then
            if not p.offline then
                p.offline = true
                if inst.setSta then inst.setSta("断开, 自动重连") end
                if inst.dashClear then inst.dashClear("离线, 自动重连中…") end
            end
        else
            if p.offline then
                p.offline = false
                if inst.setSta then inst.setSta("在线") end
            end
            if inst.updateDash then
                inst.updateDash(info)
            end
        end
    end
end

------------------------------------------------------------
-- 公开 API：状态转发（main.lua / wlanfuc.lua 调用）
------------------------------------------------------------
function setSta(txt, color)
    S.staTxt = tostring(txt or "")
    S.staCol = color
    if S.inst and not S.preview and S.inst.setSta then
        local ok, err = pcall(S.inst.setSta, txt, color)
        if not ok then
            log.warn("nbdash", "主题 setSta 出错", tostring(err))
        end
    end
end

function setCfgSta(txt, color)
    S.cfgTxt = tostring(txt or "")
    S.cfgCol = color
    if S.inst and not S.preview and S.inst.setCfgSta then
        local ok, err = pcall(S.inst.setCfgSta, txt, color)
        if not ok then
            log.warn("nbdash", "主题 setCfgSta 出错", tostring(err))
        end
    end
end

function refreshCfg()
    if S.inst and not S.preview and S.inst.refreshCfg then
        local ok, err = pcall(S.inst.refreshCfg)
        if not ok then
            log.warn("nbdash", "主题 refreshCfg 出错", tostring(err))
        end
    end
end

function configShow(on)
    on = on and true or false
    if on then
        S.page = "cfg"
    elseif S.page == "cfg" then
        S.page = "none"
    end
    if S.inst and not S.preview and S.inst.configShow then
        local ok, err = pcall(S.inst.configShow, on)
        if not ok then
            log.warn("nbdash", "主题 configShow 出错", tostring(err))
        end
    end
end

function cfgVisible()
    if S.inst and S.inst.cfgVisible then
        local ok, v = pcall(S.inst.cfgVisible)
        if ok then
            return v and true or false
        end
    end
    return false
end

function dashShow(on)
    on = on and true or false
    if on then
        S.page = "dash"
    elseif S.page == "dash" then
        S.page = "none"
    end
    if S.inst and not S.preview and S.inst.dashShow then
        local ok, err = pcall(S.inst.dashShow, on)
        if not ok then
            log.warn("nbdash", "主题 dashShow 出错", tostring(err))
        end
    end
end

function dashVisible()
    if S.inst and S.inst.dashVisible then
        local ok, v = pcall(S.inst.dashVisible)
        if ok then
            return v and true or false
        end
    end
    return false
end

function updateDash(info)
    if type(info) ~= "table" then
        return
    end
    local cp = copyInfo(info)
    S.dashInfo = cp
    S.cleared = false
    -- 预览覆盖层显示期间，底层主题不再刷新(否则两套主题同时绘制，耗时翻倍)
    if S.inst and not S.preview and S.inst.updateDash then
        local ok, err = pcall(S.inst.updateDash, cp)
        if not ok then
            log.warn("nbdash", "主题 updateDash 出错", tostring(err))
        end
    end
end

function dashClear(msg, color)
    S.cleared = true
    S.clearMsg = msg or "离线"
    S.clearCol = color
    S.dashInfo = nil
    if S.inst and not S.preview and S.inst.dashClear then
        local ok, err = pcall(S.inst.dashClear, msg, color)
        if not ok then
            log.warn("nbdash", "主题 dashClear 出错", tostring(err))
        end
    end
end

function uiTick(dt)
    dt = tonumber(dt) or 0
    if S.preview then
        local ok, err = pcall(previewAdvance, dt)
        if not ok then
            -- 预览主题内部抛错时只结束预览并清理临时根容器，不能让 main 刷新循环退出
            log.error("nbdash", "主题预览运行出错, 已停止预览", tostring(err))
            stopPreview("error")
        end
        return
    end
    if S.inst and S.inst.uiTick then
        local ok, err = pcall(S.inst.uiTick, dt)
        if not ok then
            log.error("nbdash", "主题 uiTick 出错", tostring(S.id), tostring(err))
        end
    end
end

------------------------------------------------------------
-- 图片 / 配色（主题可选能力，缺失时提供安全兜底）
------------------------------------------------------------
local function fallbackImageInfo()
    local size = 0
    if io and io.fileSize then
        local ok, n = pcall(io.fileSize, "/luadb/car.png")
        if ok then
            size = tonumber(n) or 0
        end
    end
    return {
        car = { custom = false, path = "/luadb/car.png", size = size, ver = "builtin:0" },
        bg = { custom = false, path = "", size = 0, ver = "builtin:0" },
    }
end

function uiImageInfo()
    local inst = S.inst
    if inst and inst.uiImageInfo then
        local ok, v = pcall(inst.uiImageInfo)
        if ok and type(v) == "table" then
            return v
        end
    end
    return fallbackImageInfo()
end

function uiImagePath(kind)
    local inst = S.inst
    if inst and inst.uiImagePath then
        local ok, v = pcall(inst.uiImagePath, kind)
        if ok then
            return v
        end
    end
    if kind == "car" then
        return "/luadb/car.png"
    end
    return nil
end

function uiImageSave(kind, data)
    local inst = S.inst
    if inst and inst.uiImageSave then
        local ok, a, b = pcall(inst.uiImageSave, kind, data)
        if ok then
            return a, b
        end
        return false, "保存失败: " .. tostring(a)
    end
    return false, "当前主题不支持自定义图片"
end

function uiImageReset(kind)
    local inst = S.inst
    if inst and inst.uiImageReset then
        local ok, a, b = pcall(inst.uiImageReset, kind)
        if ok then
            return a, b
        end
        return false, "操作失败: " .. tostring(a)
    end
    return false, "当前主题不支持自定义图片"
end

function uiThemeGet()
    local inst = S.inst
    if inst and inst.uiThemeGet then
        local ok, v = pcall(inst.uiThemeGet)
        if ok and type(v) == "table" then
            return v
        end
    end
    return FALLBACK_THEME
end

function uiThemeApply(t)
    local inst = S.inst
    if inst and inst.uiThemeApply then
        local ok, a, b = pcall(inst.uiThemeApply, t)
        if ok then
            return a, b
        end
        return false, "应用失败: " .. tostring(a)
    end
    return false, "当前主题为固定配色，不支持自定义配色"
end

function uiThemeReset()
    local inst = S.inst
    if inst and inst.uiThemeReset then
        local ok, a, b = pcall(inst.uiThemeReset)
        if ok then
            return a, b
        end
        return false, "恢复失败: " .. tostring(a)
    end
    return false, "当前主题为固定配色，不支持自定义配色"
end

------------------------------------------------------------
-- 主题列表 / 切换 / 预览（网页主题面板 & wlanfuc 接口）
------------------------------------------------------------
function uiThemeCurrent()
    return S.id or ""
end

function uiThemeList()
    local out = {}
    for _, id in ipairs(THEME_ORDER) do
        local m = THEME_META[id]
        out[#out + 1] = {
            id = id,
            name = m.name,
            order = m.order,
            desc = m.desc,
            colors = m.colors and true or false,
            images = m.images and true or false,
            current = (id == S.id),
            previewing = (S.preview ~= nil and S.preview.id == id),
        }
    end
    return out
end

function uiThemePreviewStatus()
    local p = S.preview
    if not p then
        return nil
    end
    local left = p.duration - p.t
    if left < 0 then
        left = 0
    end
    return {
        id = p.id,
        name = p.name,
        elapsed = math.floor(p.t * 10 + 0.5) / 10,
        total = p.duration,
        left = math.ceil(left),
        phase = p.phase or "",
    }
end

-- 运行时热切换主题 + 持久化到 fskv（下次开机 ui.lua 直接 require 对应文件）
function uiThemeSelect(id)
    if not themeExists(id) then
        return false, "未知主题: " .. tostring(id)
    end
    if S.id == id then
        pcall(fskv.set, THEME_KEY, id)
        return true, "当前已是 " .. THEME_META[id].name .. " 主题"
    end
    stopPreview("switch")
    local inst, mod, err = buildInstance(id)
    if not inst then
        return false, "主题切换失败: " .. tostring(err or "加载失败")
    end
    local old = S.inst
    -- 新实例根容器创建在旧实例之后 → 覆盖旧界面；恢复完状态再销毁旧实例
    S.inst, S.id, S.mod = inst, id, mod
    local okRestore, rerr = pcall(restoreState, inst)
    if not okRestore then
        log.warn("nbdash", "恢复场景状态失败", tostring(rerr))
    end
    if old and old.destroy then
        pcall(old.destroy)
    end
    local saved = true
    if fskv and fskv.set then
        local ok = pcall(fskv.set, THEME_KEY, id)
        saved = ok and true or false
    end
    log.info("nbdash", "切换 UI 主题:", id, saved and "(已保存)" or "(保存失败)")
    local msg = "已切换到 " .. THEME_META[id].name .. " 主题"
    if not saved then
        msg = msg .. "（保存失败，重启后可能恢复原主题）"
    end
    return true, msg
end

-- 一键预览：id=nil/""/"stop" 停止；sec 为预览秒数（默认一轮演示 34s）
function uiThemePreview(id, sec)
    if id == nil or id == "" or id == "stop" then
        local was = stopPreview("stop")
        return was, was and "已停止预览" or "当前没有预览"
    end
    if not themeExists(id) then
        return false, "未知主题: " .. tostring(id)
    end
    stopPreview("replace")
    local inst = buildInstance(id, { preview = true })
    if not inst then
        return false, "主题加载失败"
    end
    local dur = tonumber(sec) or DEMO.CYCLE
    if dur < 5 then
        dur = 5
    elseif dur > 120 then
        dur = 120
    end
    -- 预览实例初始化：按正常开机顺序先藏后显(触发入场与场景逻辑)、喂第 0 秒快照
    local initOk, initErr = pcall(function()
        if inst.configShow then inst.configShow(false) end
        if inst.dashShow then inst.dashShow(false) end
        if inst.setSta then inst.setSta("在线") end
        if inst.dashShow then inst.dashShow(true) end
        local info0 = DEMO.snap(0)
        if info0 and inst.updateDash then
            inst.updateDash(info0)
        end
    end)
    if not initOk then
        log.error("nbdash", "预览主题初始化失败", tostring(id), tostring(initErr))
        if inst.destroy then pcall(inst.destroy) end
        return false, "预览初始化失败: " .. tostring(initErr)
    end
    local ph0 = DEMO.phase(0)
    S.preview = {
        id = id,
        name = THEME_META[id].name,
        inst = inst,
        t = 0,
        frame = 0,
        duration = dur,
        phase = ph0,
        curPhase = "",
        offline = false,
    }
    log.info("nbdash", "开始预览主题", id, "时长", dur, "秒")
    return true, "开始预览 " .. THEME_META[id].name .. "（" .. dur .. " 秒）"
end

function uiThemePreviewStop()
    local was = stopPreview("stop")
    return was, was and "已停止预览" or "当前没有预览"
end

------------------------------------------------------------
-- 开机加载：按已保存配置 require 对应主题并注册实例
------------------------------------------------------------
local function boot()
    local id = savedThemeId()
    local inst, mod = buildInstance(id)
    if not inst and id ~= DEFAULT_THEME then
        log.warn("nbdash", "主题加载失败，回退默认主题", id)
        id = DEFAULT_THEME
        inst, mod = buildInstance(id)
    end
    if not inst then
        log.error("nbdash", "默认主题也无法加载，UI 不可用")
        return
    end
    S.id, S.mod, S.inst = id, mod, inst
    log.info("nbdash", "已加载 UI 主题:", id, THEME_META[id] and THEME_META[id].name or "")
end

boot()
