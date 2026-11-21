local Widget = require "widgets/widget"
local Image = require "widgets/image"
local Text = require "widgets/text"
local PlayerUtil = require "util/playerutil"
local CameraUtil = require "util/camerautil"

local BAR_W = 270
local OUTER_BORDER = 3
local FILL_W = BAR_W

-- 默认镜头距离下，角色头顶相对脚底的屏幕高度（逻辑像素）。
-- 整叠状态条的底边 = 头顶高度，向上延伸 total_h，始终不遮住身体。
-- BASE_DIST 与 CameraUtil.GetDistance 的兜底值一致（官方 followcamera.lua:35）。
local BASE_DIST = 30
local HEAD_LIFT = 128

-- 扫描仪跟随条：贴在扫描仪上方的抬高量与单行高度（逻辑像素，抬高随距离反比缩放）。
-- 扫描时扫描仪处于飞行状态、位置较高，抬高需高过它；默认镜头下 = 180 * (30/dist)。
local ENTITY_LIFT = 180
local BAR_H_ENTITY = 5 -- 与玩家条行高一致

local BG_COLOUR = { 19/255, 18/255, 18/255, 1 }
local BORDER_COLOUR = { 0, 0, 0, 1 }
local PENALTY_COLOUR = { 89/255, 89/255, 89/255, .8 }

-- optional = true：无数值时整行收起，不占布局位置（护盾 / WX-78 电路）
local BAR_CONFIGS = {
    health      = { colour = { 179/255, 26/255, 0, 1 },            index = 0, height = 5 },
    sanity      = { colour = { 232/255, 122/255, 15/255, 1 },      index = 1, height = 5 },
    hunger      = { colour = { 242/255, 230/255, 153/255, 1 },     index = 2, height = 5 },
    shield      = { colour = { 51/255, 153/255, 1, 1 },            index = 3, height = 5, optional = true },
    wereness    = { colour = { 120/255, 72/255, 28/255, 1 },       index = 4, height = 5 },
    mightiness  = { colour = { 200/255, 40/255, 40/255, 1 },       index = 5, height = 5 },
    inspiration = { colour = { 240/255, 210/255, 50/255, 1 },      index = 6, height = 5 },
    abigail     = { colour = { 35/255, 152/255, 156/255, 1 },      index = 7, height = 5 },
    woby        = { colour = { 120/255, 180/255, 90/255, 1 },      index = 8, height = 5 },
    -- WX-78 电路：晕眩累积、声波冷却、格挡冷却
    spin        = { colour = { 179/255, 125/255, 51/255, 1 },      index = 9, height = 5, optional = true },
    screech     = { colour = { 153/255, 102/255, 235/255, 1 },      index = 10, height = 5, optional = true },
    shielding   = { colour = { 115/255, 217/255, 140/255, 1 },     index = 11, height = 5, optional = true },
}

local SANITY_NORMAL_TINT = { 232/255, 122/255, 15/255, 1 }
local SANITY_LUNACY_TINT  = { 191/255, 232/255, 240/255, 1 }

-- 扫描条颜色（沃比颜色已内联进 BAR_CONFIGS）。
local SCAN_COLOUR = { 90/255, 180/255, 235/255, 1 }

-- ============================================================
-- WX-78 电路数据
-- 晕眩累积的权威值在服务端 inst.sg.mem.wx_spin_buildup，客户端读不到；
-- 官方 wx78_common.lua 的 DizzyUpdate 会先除以当前上限，再同步成 0~6 档的
-- dizzylevel netvar。直接显示这个比例，就不用在客户端复刻 CalcMaxDizzy：
-- 不管上限是 1 个 spin 电路的 8 秒、2 个的 12 秒，还是技能树多开电路槽
-- 带来的变化，条都自动跟着变。
-- 技能冷却来自双边组件 wx78_abilitycooldowns（wx78.lua 在 common 段挂载）。
-- ============================================================
local DIZZY_LEVELS = 6 -- wx78_common.lua: SetDizzyLevel(inst, math.floor(dizzy * 6))

local function GetModuleCount(inst, name)
    if inst.GetModuleTypeCount ~= nil then
        return inst:GetModuleTypeCount(name)
    end
    local classified = inst.wx78_classified
    if classified ~= nil and classified.GetModuleTypeCount ~= nil then
        return classified:GetModuleTypeCount(name)
    end
    return 0
end

local function HasModule(inst, name)
    return inst ~= nil and inst:IsValid() and GetModuleCount(inst, name) > 0
end

local function GetCooldownLeft(inst, ability, duration)
    local components = inst.components
    local cooldowns = components ~= nil and components.wx78_abilitycooldowns or nil
    if cooldowns == nil or not cooldowns:IsInCooldown(ability) then
        return 0
    end
    local percent = cooldowns:GetAbilityCooldownPercent(ability) or 0
    return math.max(0, math.min(1, percent)) * duration
end

local function ShowStatPopup(value, size, pos, colour, font)
    if not ThePlayer or not ThePlayer.HUD or not ThePlayer.HUD.popupstats_root then
        return
    end
    local PopupNumber = require "widgets/popupnumber"
    local popup = ThePlayer.HUD.popupstats_root:AddChild(PopupNumber(
        ThePlayer, value, size, pos, 40, colour, false))
    if font then
        popup.text:SetFont(font)
    end
end

--------------------------------------------------------------------------------
-- 公共显示层：玩家状态条与扫描条共用的构造 / 布局 / 设值 / 定位 / 显隐。
-- 各子类只负责自己的数据源与事件（见下方 PlayerStatusBars / ScanBar）。
--------------------------------------------------------------------------------
local StatusBarsBase = Class(Widget, function(self, name, owner, configs, lift)
    Widget._ctor(self, name)
    self.owner = owner
    self.configs = configs
    self.lift = lift
    self:UpdateWhilePaused(false)
    self:SetClickable(false)
    self:SetHAnchor(ANCHOR_LEFT)
    self:SetVAnchor(ANCHOR_BOTTOM)

    self.border = self:AddChild(Image("images/ui.xml", "white.tex"))
    self.border:SetTint(unpack(BORDER_COLOUR))
    self.bg = self:AddChild(Image("images/ui.xml", "white.tex"))
    self.bg:SetTint(unpack(BG_COLOUR))

    self.bars = {}
    self.fill_widths = {}
    self.visible = {}
    self.enabled = {}
    self._ghost = false

    for barname, cfg in pairs(configs) do
        self:_CreateBar(barname, cfg.colour, cfg.height, -cfg.height)
        self.visible[barname] = false
        self.fill_widths[barname] = 0
        self.enabled[barname] = false
    end

    self:Relayout()

    -- 位置/数据刷新统一由相机回调驱动；子类可覆盖 _OnCameraUpdate。
    -- 只有定义了 OnUpdate 的子类才调 StartUpdating，否则 FrontEnd 逐帧调用空方法会崩。
    CameraUtil.FollowCamera(self, function() self:_OnCameraUpdate() end)
end)

function StatusBarsBase:_CreateBar(name, colour, height, row_y)
    local bar = {}
    bar._h = height

    bar.fill = self:AddChild(Image("images/ui.xml", "white.tex"))
    bar.fill:SetPosition(0, row_y, 0)
    bar.fill:SetSize(1, height)
    bar.fill:SetTint(unpack(colour))
    bar.fill:SetHRegPoint(ANCHOR_LEFT)

    bar.penalty = self:AddChild(Image("images/ui.xml", "white.tex"))
    bar.penalty:SetTint(unpack(PENALTY_COLOUR))
    bar.penalty:SetSize(1, height)
    bar.penalty:SetHRegPoint(ANCHOR_LEFT)
    bar.penalty:Hide()

    bar.label = self:AddChild(Text(CODEFONT, 12))
    bar.label:SetColour(1, 1, 1, 1)
    bar.label:SetHAlign(ANCHOR_MIDDLE)
    bar.label:SetPosition(BAR_W * 0.5, row_y - 1, 0)

    bar._y = row_y
    self.bars[name] = bar
    return bar
end

function StatusBarsBase:Relayout()
    local active = {}
    for name, cfg in pairs(self.configs) do
        if self.enabled[name] then
            active[#active + 1] = { name = name, index = cfg.index, height = cfg.height }
        end
    end
    table.sort(active, function(a, b) return a.index < b.index end)

    local count = #active
    self._total_h = 0
    if count == 0 then return end

    local total_h = 0
    for _, entry in ipairs(active) do
        total_h = total_h + entry.height
    end
    self._total_h = total_h
    local center_y = -total_h * 0.5

    self.border:SetSize(BAR_W + OUTER_BORDER * 2, total_h + OUTER_BORDER * 2)
    self.border:SetPosition(BAR_W * 0.5, center_y, 0)
    self.bg:SetSize(BAR_W, total_h)
    self.bg:SetPosition(BAR_W * 0.5, center_y, 0)

    local y_offset = 0
    for _, entry in ipairs(active) do
        local bar = self.bars[entry.name]
        if bar then
            local row_y = y_offset - entry.height * 0.5
            bar._y = row_y
            bar._h = entry.height
            local fill_w = bar.fill:GetSize()
            bar.fill:SetSize(fill_w, entry.height)
            local pen_w = bar.penalty:GetSize()
            bar.penalty:SetSize(pen_w, entry.height)
            bar.fill:SetPosition(0, row_y, 0)
            bar.label:SetPosition(BAR_W * 0.5, row_y - 1, 0)
            y_offset = y_offset - entry.height
        end
    end

    for name in pairs(self.configs) do
        if not self.enabled[name] then
            local bar = self.bars[name]
            if bar then
                bar.fill:Hide()
                bar.penalty:Hide()
                bar.label:Hide()
                self.visible[name] = false
                self.fill_widths[name] = 0
            end
        end
    end
end

function StatusBarsBase:SetBarValue(name, current, max_value, label)
    local bar = self.bars[name]
    if not bar then return end

    local show = current > 0 and max_value > 0
    -- optional 条（护盾 / 电路）无数值时整行收起，其余条保持原有行为
    if self.configs[name].optional then
        if show ~= self.enabled[name] then
            self.enabled[name] = show
            self:Relayout()
        end
    elseif max_value > 0 and not self.enabled[name] then
        self.enabled[name] = true
        self:Relayout()
    end

    if show then
        local fill_px = FILL_W * current / max_value
        self.fill_widths[name] = fill_px
        bar.fill:SetSize(fill_px, bar._h)
        bar.fill:Show()
        bar.label:SetString(label or string.format("%d / %d", math.floor(current), max_value))
        bar.label:Show()
        self.visible[name] = true
    else
        self.fill_widths[name] = 0
        bar.fill:Hide()
        bar.label:Hide()
        self.visible[name] = false
    end
end

function StatusBarsBase:SetPenalty(name, penalty_pct)
    local bar = self.bars[name]
    if not bar then return end

    if penalty_pct and penalty_pct > 0 and self.visible[name] then
        local penalty_px = FILL_W * penalty_pct
        local fill_w = self.fill_widths[name] or 0
        bar.penalty:SetPosition(fill_w, bar._y, 0)
        bar.penalty:SetSize(penalty_px, bar._h)
        bar.penalty:Show()
    else
        bar.penalty:Hide()
    end
end

function StatusBarsBase:SetSanityTint(is_lunacy)
    local bar = self.bars.sanity
    if not bar then return end
    if is_lunacy then
        bar.fill:SetTint(unpack(SANITY_LUNACY_TINT))
    else
        bar.fill:SetTint(unpack(SANITY_NORMAL_TINT))
    end
end

function StatusBarsBase:SetAllVisible(visible)
    if visible then
        self.border:Show()
        self.bg:Show()
    else
        self.border:Hide()
        self.bg:Hide()
    end
    for name, bar in pairs(self.bars) do
        if visible then
            if self.visible[name] then
                bar.fill:Show()
                bar.label:Show()
            end
        else
            bar.fill:Hide()
            bar.label:Hide()
            bar.penalty:Hide()
        end
    end
end

-- 公共屏幕定位：居中 / HUD 缩放 / 距离反比抬高，玩家条与扫描条一致。
function StatusBarsBase:_UpdateScreenPosition()
    local owner = self.owner
    if owner == nil or not owner:IsValid() then return end
    local hud_scale = TheFrontEnd:GetHUDScale()
    self:SetScale(hud_scale, hud_scale, hud_scale)
    local x, y = TheSim:GetScreenPos(owner.Transform:GetWorldPosition())
    local half_w = (BAR_W * 0.5 + OUTER_BORDER) * hud_scale
    local total_h = (self._total_h or 0) * hud_scale
    local raise = self.lift * (BASE_DIST / CameraUtil.GetDistance()) + total_h
    self:SetPosition(x - half_w, y + raise, 0)
end

-- 默认相机回调：只更新位置。实体条覆盖它，改为「刷新数据 + 定位」。
function StatusBarsBase:_OnCameraUpdate()
    self:_UpdateScreenPosition()
end

--------------------------------------------------------------------------------
-- 玩家自身状态条：钉在角色头顶。仅保留 PlayerUtil 数据源与幽灵/换人逻辑。
--------------------------------------------------------------------------------
local PlayerStatusBars = Class(StatusBarsBase, function(self, owner)
    StatusBarsBase._ctor(self, "PlayerStatusBars", owner, BAR_CONFIGS, HEAD_LIFT)

    self.enabled.health = true
    self.enabled.sanity = true
    self.enabled.hunger = true
    self:Relayout()
    self:StartUpdating()

    self:_InitEvents()
    self:_UpdateScreenPosition()

    self.owner:DoTaskInTime(0, function()
        if self.owner == nil or self.owner.IsValid == nil then return end
        if not self.owner:IsValid() then return end
        self:_OnHealthDirty()
        self:_OnHungerDirty()
        self:_OnSanityDirty()
        self:_RefreshShield()
        self:_OnAbigailInit()
        self:_RefreshWoby()
        self:_RefreshWx78Bars()
    end)
end)

function PlayerStatusBars:_InitEvents()
    PlayerUtil:On("healthdelta", function() self:_OnHealthDirty() end)
    PlayerUtil:On("hungerdelta", function() self:_OnHungerDirty() end)
    PlayerUtil:On("sanitydelta", function() self:_OnSanityDirty() end)
    PlayerUtil:On("shielddelta", function() self:_RefreshShield() end)
    PlayerUtil:On("werenessdelta", function(data) self:_OnWerenessDelta(data) end)
    PlayerUtil:On("mightinessdelta", function(data) self:_OnMightinessDelta(data) end)
    PlayerUtil:On("inspirationdelta", function(data) self:_OnInspirationDelta(data) end)
    PlayerUtil:On("clientpethealthdirty", function(data) self:_OnAbigailHealthDirty(data) end)
    PlayerUtil:On("clientpetmaxhealthdirty", function(data) self:_OnAbigailMaxHealthDirty(data) end)
    PlayerUtil:On("pet_hungerdelta", function() self:_RefreshWoby() end)
    PlayerUtil:On("show_pet_hunger", function() self:_RefreshWoby() end)
    PlayerUtil:On("ms_becameghost", function() self:_OnBecameGhost() end)
    PlayerUtil:On("ms_respawnedfromghost", function() self:_OnRespawned() end)
    PlayerUtil:On("finishseamlessplayerswap", function()
        self.owner = ThePlayer
        self._ghost = false
        self:_OnRespawned()
    end)
end

function PlayerStatusBars:_OnHealthDirty()
    if self._ghost then return end
    local current = PlayerUtil:GetHealth()
    local max = PlayerUtil:GetMaxHealth()
    if current ~= self._last_health or max ~= self._last_max_health then
        self._last_health = current
        self._last_max_health = max
        self:SetBarValue("health", current, max)
    end
    self:SetPenalty("health", PlayerUtil:GetHealthPenaltyPct())
    self:_StatPopup("health", current, 3.0,
        {1, 80/255, 40/255, 1}, {80/255, 1, 80/255, 1})
end

function PlayerStatusBars:_OnHungerDirty()
    if self._ghost then return end
    local current = PlayerUtil:GetHunger()
    local max = PlayerUtil:GetMaxHunger()
    if current ~= self._last_hunger or max ~= self._last_max_hunger then
        self._last_hunger = current
        self._last_max_hunger = max
        self:SetBarValue("hunger", current, max)
    end
    self:_StatPopup("hunger", current, 2.6,
        {1, 180/255, 80/255, 1}, {200/255, 1, 100/255, 1})
end

function PlayerStatusBars:_OnSanityDirty()
    if self._ghost then return end
    local current = PlayerUtil:GetSanity()
    local max = PlayerUtil:GetMaxSanity()
    if current ~= self._last_sanity or max ~= self._last_max_sanity then
        self._last_sanity = current
        self._last_max_sanity = max
        self:SetBarValue("sanity", current, max)
    end
    self:SetPenalty("sanity", PlayerUtil:GetSanityPenaltyPct())
    self:SetSanityTint(PlayerUtil:IsSanityLunacy())
    self:_StatPopup("sanity", current, 2.8,
        {180/255, 100/255, 1, 1}, {100/255, 1, 1, 1})
end

function PlayerStatusBars:_StatPopup(name, current, offset, colour_down, colour_up)
    local prev_key = "_prev_" .. name
    if self[prev_key] and current ~= self[prev_key] then
        local delta = current - self[prev_key]
        if self.owner and self.owner:IsValid() and self.owner.Transform then
            local px, py, pz = self.owner.Transform:GetWorldPosition()
            if py then
                ShowStatPopup(math.abs(delta), 36, Vector3(px, py + offset, pz),
                    delta < 0 and colour_down or colour_up)
            end
        end
    end
    self[prev_key] = current
end

function PlayerStatusBars:_RefreshShield()
    if self._ghost then return end
    -- shield 是 optional 条，护盾为 0 时 SetBarValue 会把整行收起
    self:SetBarValue("shield", PlayerUtil:GetShield(), PlayerUtil:GetMaxShield())
end

-- 三条电路状态，统一走状态条系统的 SetBarValue
function PlayerStatusBars:_RefreshWx78Bars()
    local inst = self.owner
    if self._ghost or inst == nil or not inst:IsValid() or inst.prefab ~= "wx78" then
        self:_HideWx78Bars()
        return
    end

    -- 晕眩累积：直接显示官方同步的比例，不受上限变化影响
    if HasModule(inst, "spin") then
        local level = inst.dizzylevel ~= nil and inst.dizzylevel:value() or 0
        self:SetBarValue("spin", level, DIZZY_LEVELS,
            string.format("%d%%", math.floor(level / DIZZY_LEVELS * 100 + 0.5)))
    else
        self:SetBarValue("spin", 0, 0)
    end

    -- 声波 / 格挡冷却：显示剩余秒数，就绪时整行收起
    if HasModule(inst, "screech") then
        local total = TUNING.WX78_SCREECH_COOLDOWN
        local left = GetCooldownLeft(inst, "screech", total)
        self:SetBarValue("screech", left, total,
            string.format("%.0f / %d", left, total))
    else
        self:SetBarValue("screech", 0, 0)
    end

    if HasModule(inst, "shielding") then
        local total = TUNING.WX78_SHIELDING_COOLDOWN
        local left = GetCooldownLeft(inst, "shielding", total)
        self:SetBarValue("shielding", left, total,
            string.format("%.0f / %d", left, total))
    else
        self:SetBarValue("shielding", 0, 0)
    end
end

function PlayerStatusBars:_HideWx78Bars()
    self:SetBarValue("spin", 0, 0)
    self:SetBarValue("screech", 0, 0)
    self:SetBarValue("shielding", 0, 0)
end

function PlayerStatusBars:_OnWerenessDelta(data)
    if self._ghost then return end
    local pct = (data and data.newpercent) or PlayerUtil:GetWereness() or 0
    local display_val = math.floor(pct * 100)
    if display_val ~= self._last_wereness then
        self._last_wereness = display_val
        self:SetBarValue("wereness", pct * 100, 100)
    end
end

function PlayerStatusBars:_OnMightinessDelta(data)
    if self._ghost then return end
    local pct = (data and data.newpercent) or PlayerUtil:GetMightiness() or 0
    local display_val = math.floor(pct * 100)
    if display_val ~= self._last_mightiness then
        self._last_mightiness = display_val
        self:SetBarValue("mightiness", pct * 100, 100)
    end
end

function PlayerStatusBars:_OnInspirationDelta(data)
    if self._ghost then return end
    local pct = (data and data.newpercent) or PlayerUtil:GetInspiration() or 0
    local display_val = math.floor(pct * 100)
    if display_val ~= self._last_inspiration then
        self._last_inspiration = display_val
        self:SetBarValue("inspiration", pct * 100, 100)
    end
end

function PlayerStatusBars:_OnAbigailInit()
    if self._ghost then return end
    if PlayerUtil:HasPet() then
        local max = PlayerUtil:GetPetMaxHealth()
        local pct = PlayerUtil:GetPetHealthPct()
        if max > 0 then
            self:SetBarValue("abigail", pct * max, max)
        end
    else
        self.enabled.abigail = false
        self:Relayout()
    end
end

function PlayerStatusBars:_OnAbigailHealthDirty(data)
    if self._ghost then return end
    if not PlayerUtil:HasPet() then
        self.enabled.abigail = false
        self:Relayout()
        return
    end
    local max = PlayerUtil:GetPetMaxHealth()
    local pct = data and data.percent or PlayerUtil:GetPetHealthPct()
    if max > 0 then
        self:SetBarValue("abigail", pct * max, max)
    end
end

function PlayerStatusBars:_OnAbigailMaxHealthDirty(data)
    if self._ghost then return end
    if not PlayerUtil:HasPet() then return end
    local max = data and data.max or PlayerUtil:GetPetMaxHealth()
    local pct = PlayerUtil:GetPetHealthPct()
    if max > 0 then
        self:SetBarValue("abigail", pct * max, max)
    end
end

-- 沃比饥饿：数据来自玩家身上的 pet_hunger_classified（官方客户端镜像）。
-- currenthunger / Max 都是 sync 后的值，沃比消失时该 classified 移除、条整行收起。
function PlayerStatusBars:_RefreshWoby()
    if self._ghost then return end
    local c = ThePlayer ~= nil and ThePlayer.pet_hunger_classified or nil
    if c == nil or c.currenthunger == nil or c.Max == nil then
        self.enabled.woby = false
        self:Relayout()
        return
    end
    local cur = c.currenthunger:value()
    local max = c:Max()
    if max <= 0 then
        self.enabled.woby = false
        self:Relayout()
        return
    end
    self:SetBarValue("woby", cur, max,
        string.format("沃比 %d/%d", math.floor(cur), max))
end

function PlayerStatusBars:_OnBecameGhost()
    self._ghost = true
    self:SetAllVisible(false)
    self._wx78_shown = false
    self:_HideWx78Bars()
    self._prev_health = nil
    self._prev_hunger = nil
    self._prev_sanity = nil
    self._last_health = nil
    self._last_max_health = nil
    self._last_hunger = nil
    self._last_max_hunger = nil
    self._last_sanity = nil
    self._last_max_sanity = nil
    self._last_wereness = nil
    self._last_mightiness = nil
    self._last_inspiration = nil
end

function PlayerStatusBars:_OnRespawned()
    self._ghost = false
    self:SetAllVisible(true)
    self:_OnHealthDirty()
    self:_OnHungerDirty()
    self:_OnSanityDirty()
    self:_RefreshShield()
    self:_OnAbigailInit()
    self:_RefreshWoby()
    self:_OnWerenessDelta(nil)
    self:_OnMightinessDelta(nil)
    self:_OnInspirationDelta(nil)
    self:_RefreshWx78Bars()
end

function PlayerStatusBars:OnUpdate(dt)
    if not self.owner:IsValid() then return end
    -- 电路条复用本 Widget 已有的更新循环，不另起定时任务；冷却进度没有脏事件可用
    if self.owner.prefab == "wx78" and not self._ghost then
        self._wx78_shown = true
        self:_RefreshWx78Bars()
    elseif self._wx78_shown then
        self._wx78_shown = false
        self:_HideWx78Bars()
    end
end

--------------------------------------------------------------------------------
-- 扫描仪进度条：复用公共显示层，仅保留 Exp_Max 客户端时钟数据源逻辑。
--------------------------------------------------------------------------------
-- 官方 _scantime 是服务端私有字段、不联网，只有 _showringfx(0/1/2/3)
-- 与 wx78_scanner_fx 实体同步：ringfx 启停、仅在活动 fx 存在的帧累加。
local RING_NONE, RING_SCANNING, RING_FAILED, RING_SUCCESS = 0, 1, 2, 3
local SCANFX_PREFAB = "wx78_scanner_fx"
local SCANFX_END_ANIM = "scan_fx_pst"
local SCAN_DONE_COLOUR = { 0.45, 1, 0.45, 1 }
local SCAN_FAIL_COLOUR = { 1, 0.45, 0.45, 1 }

local SCAN_CONFIG = {
    progress = { colour = SCAN_COLOUR, index = 0, height = BAR_H_ENTITY },
}

local function GetActiveScanTarget(scanner)
    local x, y, z = scanner.Transform:GetWorldPosition()
    local reach = TUNING.WX78_SCANNER_SCANDIST
    if scanner.GetScannerScanDistance ~= nil then
        reach = scanner:GetScannerScanDistance() or reach
    end
    for _, e in ipairs(TheSim:FindEntities(x, y, z, reach + 6, { "FX" })) do
        if e.prefab == SCANFX_PREFAB and e:IsValid()
            and not (e.AnimState ~= nil and e.AnimState:IsCurrentAnimation(SCANFX_END_ANIM)) then
            local parent = e.entity ~= nil and e.entity:GetParent() or nil
            return parent or e
        end
    end
    return nil
end

local function IsMyScanner(e)
    return e ~= nil and e:IsValid() and e.prefab == "wx78_scanner"
        and e.replica ~= nil and e.replica.follower ~= nil
        and e.replica.follower:GetLeader() == ThePlayer
end

local ScanBar = Class(StatusBarsBase, function(self)
    StatusBarsBase._ctor(self, "ScanBar", nil, SCAN_CONFIG, ENTITY_LIFT)
    self.enabled.progress = false
    self:Relayout()
    self._elapsed = 0
    self._targettime = TUNING.WX78_SCANNER_MODULETARGETSCANTIME
    self._owner = nil
    self.inst:ListenForEvent("onremove", function()
        if self._task ~= nil then self._task:Cancel(); self._task = nil end
        if self._hide ~= nil then self._hide:Cancel(); self._hide = nil end
    end)
    self:_Refresh()
end)

function ScanBar:_OnCameraUpdate()
    self:_Refresh()
end

function ScanBar:_StopTask()
    if self._task ~= nil then
        self._task:Cancel()
        self._task = nil
    end
end

function ScanBar:_StopHide()
    if self._hide ~= nil then
        self._hide:Cancel()
        self._hide = nil
    end
end

function ScanBar:_Finish(success)
    self:_StopTask()
    if success then
        self:SetBarValue("progress", 1, 1, "100%")
        self.bars.progress.fill:SetTint(unpack(SCAN_DONE_COLOUR))
    else
        local pct = math.max(0, math.min(100,
            (self._elapsed / (self._targettime or 1)) * 100))
        self:SetBarValue("progress", pct, 100, string.format("%d%%", math.floor(pct + 0.5)))
        self.bars.progress.fill:SetTint(unpack(SCAN_FAIL_COLOUR))
    end
    if self._owner ~= nil then
        self.owner = self._owner
        self:_UpdateScreenPosition()
    end
    self:SetAllVisible(true)
    self:_StopHide()
    self._hide = self.inst:DoTaskInTime(success and 1.5 or 1.0, function()
        self._hide = nil
        self:SetAllVisible(false)
    end)
end

function ScanBar:_Tick()
    if self._owner == nil or not self._owner:IsValid() then
        self:_StopTask()
        self:SetAllVisible(false)
        return
    end
    local target = GetActiveScanTarget(self._owner)
    if target ~= nil then
        self._elapsed = self._elapsed + FRAMES
        if target.HasTag ~= nil and target:HasTag("epic") then
            self._targettime = TUNING.WX78_SCANNER_MODULETARGETSCANTIME_EPIC
        end
    end
    if self._elapsed >= self._targettime then
        self:_Finish(true)
        return
    end
    local pct = math.max(0, math.min(100, self._elapsed / self._targettime * 100))
    self:SetBarValue("progress", pct, 100, string.format("%d%%", math.floor(pct + 0.5)))
    self.bars.progress.fill:SetTint(unpack(target ~= nil and SCAN_COLOUR or SCAN_COLOUR))
    self.owner = self._owner
    self:_UpdateScreenPosition()
    self:SetAllVisible(true)
end

-- 找当前玩家的扫描仪：命中缓存直接返回，失效时用 replica.follower 归属判定再搜。
function ScanBar:_FindOwner()
    if IsMyScanner(self._owner) then return self._owner end
    self._owner = nil
    if ThePlayer == nil or not ThePlayer:IsValid() then return nil end
    local x, y, z = ThePlayer.Transform:GetWorldPosition()
    for _, e in ipairs(TheSim:FindEntities(x, y, z, 40, { "companion" })) do
        if IsMyScanner(e) then
            self._owner = e
            break
        end
    end
    return self._owner
end

function ScanBar:_Refresh()
    local scanner = self:_FindOwner()
    if scanner == nil or scanner._showringfx == nil then
        self:_StopTask()
        self:SetAllVisible(false)
        return
    end
    local v = scanner._showringfx:value()
    if v == RING_SCANNING then
        if self._task == nil then
            self:_StopHide()
            self._elapsed = 0
            self._targettime = TUNING.WX78_SCANNER_MODULETARGETSCANTIME
            self._tick_fn = self._tick_fn or function() self:_Tick() end
            self._task = self.inst:DoPeriodicTask(FRAMES, self._tick_fn)
            self:_Tick()   -- 立即定位一次；之后由 task 独占累加，避免双 Tick 翻倍
        end
    elseif self._task ~= nil then
        -- SUCCESS/FAIL 会被官方立刻重置为 NONE，故以本机时钟为准判定完成。
        if v == RING_NONE or v == RING_SUCCESS or v == RING_FAILED then
            local done = self._elapsed >= (self._targettime or 1) - 0.25
            self:_Finish(v == RING_SUCCESS or done)
        end
    end
    -- 完成/失败闪屏期间 _task 已停，但仍要跟随飞行中的扫描仪，否则条留在原地。
    -- 新扫描开始时 _StopHide 会清掉 _hide，不会与 _Tick 的定位冲突。
    if self._hide ~= nil then
        self.owner = scanner
        self:_UpdateScreenPosition()
    end
end

return {
    PlayerStatusBars = PlayerStatusBars,
    ScanBar = ScanBar,
}
