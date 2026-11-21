-------------------------------------------------------------------------------
-- WX-78 无人机派遣：按 rmb.action 白名单接管，强制官方地图动作发送。
--
-- 显示层（通道 D）：Ctrl 反转 / 注入标签——WX-78 运输机空→运送、满→收回；
--   普通角色只注入运送（官方 candismantle / deployable 均要 batteryuser，收回是点不动的假动作）；
--   侦察机→探索。
-- 点击层（通道 A）：仅 STARTMAPDELIVER / MAPSCOUTSELECT_MAP 接管，
--   一律 PullUpMap(机, MAPDELIVER_MAP)；其余放行，显示与执行同源。
-- 绕过：MAPDELIVER_MAP 跳过 StartMapAction 的 batteryuser / required_skill /
--   空门槛，直达 SendToPoint；服务端只查飞行路径。
--   运输机：WX-78 满机无条件绕过，空机收回放行，普通角色只有 Ctrl 运送一条路。
--   侦察机：官方世界动作被 mapscout 标签排除，改借通用的 MAPDELIVER_MAP.fn；
--   只认鼠标精确指向的实体（automedal.lua:2079 同法），不扫描世界。
--   落点须已探索（无 map_works_on_unexplored），探图仍归 owner。
--   满→收回的 NOTEMPTY 在服务端，纯客户端绕不过，保留此限制。
-------------------------------------------------------------------------------
local EC_CTRL_REVERSE_ENABLED = true

local DELIVERY_LARGE = "wx78_drone_delivery"
local DELIVERY_SMALL = "wx78_drone_delivery_small"
local SCOUT = "wx78_drone_scout"

local function IsDeliveryDrone(entity)
    return entity ~= nil and entity:IsValid()
        and (entity.prefab == DELIVERY_LARGE or entity.prefab == DELIVERY_SMALL)
end

local function IsScout(entity)
    return entity ~= nil and entity:IsValid() and entity.prefab == SCOUT
end

local function CanSend(entity)
    if IsScout(entity) then return true end
    if not IsDeliveryDrone(entity) or entity:HasTag("flying") then return false end
    local container = entity.replica and entity.replica.container
    return container ~= nil and container:CanBeOpened()
end

local function RegisterPlayerHandlers(player)
    if player ~= ThePlayer or player._ec_dispatch_handlers
        or player.components == nil or player.components.playercontroller == nil
        or player.replica == nil or player.replica.inventory == nil then
        return
    end
    player._ec_dispatch_handlers = true

    ActionUtil:RegisterRightClickHandler(player, -100, function(_, act, down)
        if not down or player ~= ThePlayer or TheInput == nil then
            return
        end
        -- 兼容裸 ACTIONS.xxx 与 BufferedAction（quickdeploy.lua:178 同口径）
        -- act 可为 nil（原版无世界动作，如未 Ctrl 右键侦察机），须在取 target 前退出
        local actiondef = type(act) == "table" and (act.action or act) or nil
        local wants_scout = actiondef == ACTIONS.MAPSCOUTSELECT_MAP
        if not wants_scout and actiondef ~= ACTIONS.STARTMAPDELIVER then
            return
        end
        -- 点击目标优先（等价 automedal.lua:2085 的 lmb.target 兜底），否则鼠标下实体
        local target = act.target
        if not (IsDeliveryDrone(target) or IsScout(target)) then
            target = TheInput:GetWorldEntityUnderMouse()
        end
        if wants_scout then
            if not IsScout(target) then return end
        elseif not IsDeliveryDrone(target) then
            return
        end
        if not CanSend(target) then
            return
        end
        player.components.playercontroller:PullUpMap(target, ACTIONS.MAPDELIVER_MAP)
        return "stop"
    end)

    -- Ctrl 反转标签：WX-78 运输机空→运送 / 满→收回；普通角色只注入运送；
    -- 侦察机注入探索（原版无世界动作）。
    -- DoGetMouseActions 无参调用，target / position 入参恒 nil（playercontroller:2821）。
    if EC_CTRL_REVERSE_ENABLED then
        ActionUtil:RegisterMouseActionModifier(player, function(self, position, target, lmb, rmb)
            -- 非 Ctrl 直接返回，连鼠标实体查询都不做
            if TheInput == nil or not TheInput:IsControlPressed(CONTROL_FORCE_ATTACK) then
                return lmb, rmb
            end
            local uetarget = target or TheInput:GetWorldEntityUnderMouse()
            if not CanSend(uetarget) then
                return lmb, rmb
            end
            local act
            if IsScout(uetarget) then
                act = ACTIONS.MAPSCOUTSELECT_MAP
            elseif not player:HasTag("batteryuser") then
                -- 官方 CanDismantle / CanMapDeliver 都要 doer:HasTag("batteryuser")，
                -- deployable.restrictedtag 也是 batteryuser；普通角色没有收回/部署资格，
                -- 满机反转成 DISMANTLE 只会被服务端 NOTEMPTY + candismantle 拒掉。
                -- 仅注入能由点击层接管、借 MAPDELIVER_MAP 绕过的运送。
                act = ACTIONS.STARTMAPDELIVER
            else
                local container = uetarget.replica.container
                local isempty
                if uetarget.isempty ~= nil then
                    -- net_bool 权威：false 也是有效值，不能用 and/or 落到客户端 replica
                    isempty = uetarget.isempty:value()
                else
                    isempty = container:IsEmpty()
                end
                act = isempty and ACTIONS.STARTMAPDELIVER or ACTIONS.DISMANTLE
            end
            local pos = position or (TheInput ~= nil and TheInput:GetWorldPosition()) or nil
            return lmb, BufferedAction(self.inst, uetarget, act, nil, pos)
        end)
    end
end

-- ============================================================
-- 重点技能：出生请求补技能位、客户端镜像、迁移后点回合法技能
-- 整套机制由 SkillTreeUtil（util/skilltreeutil.lua）提供，本文件只注册清单。
-- WX-78 三个无人机技能与 Walter 的 Woby 快递技能都只在选人出生那次由
-- SetPlayerSkillSelection 静默激活；下地 / 上地握手后由官方 ActivateSkill
-- 点回原有的合法技能，服务端按 ≤15 落地、不返还技能点。
-- ============================================================
SkillTreeUtil:RegisterFocusSkills("wx78", {
    wx78_deliverydrone_1 = true,
    wx78_deliverydrone_2 = true,
    wx78_scoutdrone_1 = true,
})
SkillTreeUtil:RegisterFocusSkills("walter", {
    walter_camp_wobycourier = true,
})
SkillTreeUtil:InstallFocusSkills(AddPlayerPostInit, AddPrefabPostInit)

-- ============================================================
-- Woby 快递绕过 (DIRECTCOURIER_MAP)
-- 与无人机派遣同源：技能门控只在客户端 UI，服务端 SendCourierWoby
--   不查 walter_camp_wobycourier 技能（actions.lua:3420 的 or/and 优先级）。
-- 实现：hook spellbook:OpenSpellBook，把无技能时被填成 BLANK 的 COURIER 槽位
--   (_spells[3]) 还原为 COURIER_SPELL（替换而非追加 → 零漂移）。
-- 出生时重点技能已让槽位显示真实 COURIER；下地 / 重连后技能被剥离、
--   槽位变 BLANK 时由这里接手。
-- 约束：玩家须是 Walter 且绑定 Woby（hook 条件 user.woby_commands_classified 限定）。
-- ============================================================

-- 照抄原版 wobycommon.lua 的 SetupMouseOver：为 spell 按钮加 Image 命中区，
-- 否则按钮尺寸/点击区异常。Image 可能非全局，做兜底 require。
local Image = require("widgets/image")
local function EC_SetupMouseOver(w)
    w.uianim:SetClickable(false)
    w.mouseover = w:AddChild(Image())
    w.mouseover:SetRadiusForRayTraces(60)  -- 原版 ICON_RADIUS
    w.mouseover:MoveToBack()
end

-- 原版 COURIER 按钮定义（wobycommon.lua 318-342），逐字照抄，仅去掉 skill 字段
-- （我们不靠技能门控，由下面 OpenSpellBook 的"替换 BLANK 槽位"逻辑控制显示）。
-- 注意：原版 execute 本身就是 PullUpMap(ACTIONS.DIRECTCOURIER_MAP)，无需改动。
local COURIER_SPELL = {
    label = STRINGS.WOBY_COMMANDS.COURIER,
    onselect = function(inst)
        inst.components.spellbook:SetSpellName(STRINGS.WOBY_COMMANDS.COURIER)
        inst.components.spellbook.closeonexecute = true
    end,
    execute = function(inst)
        local playercontroller = ThePlayer.components.playercontroller
        if playercontroller then
            playercontroller:PullUpMap(inst, ACTIONS.DIRECTCOURIER_MAP)
        end
    end,
    bank = "spell_icons_woby",
    build = "spell_icons_woby",
    anims = {
        idle = { anim = "courier" },
        focus = { anim = "courier_focus" },
        down = { anim = "courier_pressed" },
    },
    widget_scale = 0.6,  -- 原版 ICON_SCALE
    postinit = EC_SetupMouseOver,
    -- 故意不设 skill，避免任何基于技能的 UI 门控
}

-- 轮盘触发：hook spellbook:OpenSpellBook，把 COURIER 槽位（_spells[3]：
--   SPACER 占 1，RIGHT 组 COURIER 是第 2 个，大小形态都一致）被 RefreshCommands
--   在无技能时填成的 BLANK 占位"还原"成真实 COURIER。这是"替换"而非"追加"，
--   数组数量/位置不变 → 零漂移，且按钮出现在原版固定位置。
--   已激活技能时该槽位本就是真实 COURIER（label 非空），自动跳过（沿用原版按钮）。
AddClassPostConstruct("components/spellbook", function(self)
    local oldOpen = self.OpenSpellBook
    self.OpenSpellBook = function(self, user, ...)
        if self.inst.prefab and self.inst.prefab:find("woby")
            and user and user.woby_commands_classified then
            local slot = self.items[3]
            if slot and slot.label == "" then  -- 是 BLANK 占位（无技能）
                self.items[3] = COURIER_SPELL
            end
        end
        return oldOpen(self, user, ...)
    end
end)

AddPrefabPostInit("world", function(world)
    world:ListenForEvent("playeractivated", function(_, player)
        RegisterPlayerHandlers(player)
    end)
end)
