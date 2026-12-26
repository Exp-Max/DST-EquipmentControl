-- 自动灵魂（沃拓克斯 / 灵魂能力者）
-- 移植自 Exp_Max/scripts/Players/wortox.lua；原模块只保留「检查灵魂 → 开关自动倒走」。
-- 由 modmain.lua 以 modimport 加载（本文件使用 AddPlayerPostInit / AddPrefabPostInit）。
-- 纯客户端：背包、技能、容器一律走 replica；动作一律发 RPC 给服务端。
--
-- 功能：
--   1. 自动存罐 / 防爆魂（灵魂超出上限时转进灵魂罐）
--   2. 检查灵魂罐 → 开关自动刷分身（清除 nosouljar 标签）
--   3. 中键灵魂跳跃 + 三准星（鼠标 / 落点 / epic 目标途径点）
--   4. 悬停灵魂显示治疗范围圈
--   5. 过载前转移灵魂、追踪飞来的灵魂；好孩子倾向按飞来数提前存罐留出阈值
--
-- 官方依据：scripts/entityscript.lua:1435 GetDistanceSqToPoint(x,y,z)；
--           scripts/components/inventory_replica.lua:522 InspectItemFromInvTile(item)；
--           scripts/prefabs/inventory_classified.lua:166 GetItems 按槽位索引保留空洞；
--           scripts/prefabs/wortox.lua:313 CheckForOverload（naughty 才有过载缓冲）；
--           scripts/prefabs/wortox.lua:251 RecalculateInclination 注释 "Server and Client ran."，
--                 客户端同样把结果写进 inst.wortox_inclination（由 SkillTreeUtil 统一读取）；
--           scripts/prefabs/skilltree_wortox.lua:95 CalculateInclination 未倾斜时返回 nil（默认倾向）；
--           scripts/prefabs/wortox_soul_common.lua:107 每个 wortox_soul_spawn 对应 1 个灵魂。
-- 工具层：库存/物品/技能树/输入统一走 EC 的 InventoryUtil / ItemUtil / SkillTreeUtil / InputUtil（全局单例）。
--         EC util 没有「最近实体、距离钳制、准星、地面圈、悬停取物」能力，
--         这些按 EC 其它 Auto 模块的惯例保留在模块内（见各段注释）。

local InventoryUtil = require "util/inventoryutil"
local ItemUtil = require "util/itemutil"
local Say = require "util/say"
local InputUtil = require "util/inpututil"
local ConfigUtil = require "util/configutil"

-- 调试日志通道：由 LogUtil 统一管理，游戏内 /eclog soullog 临时开关
local LogUtil = require "util/logutil"
local soullog = LogUtil:Register("soullog", "[EC-AutoSoul]", "自动灵魂")

-- =============================================
-- 核心判定
-- =============================================

-- 倾向统一走 SkillTreeUtil:GetInclination()：工具层封装官方字段，业务层既不直读实体字段，
-- 也不再用 CountTag/IsSkillActivated 二次推算同一套官方算法。

-- 灵魂罐是技能树物品，必须激活 wortox_souljar_1 才能使用。
-- 走 EC 全局 SkillTreeUtil：内部同样调官方 skilltreeupdater:IsActivated，兼容 extraskillcheck 拦截。
local function CanUseSoulJar()
    return SkillTreeUtil:IsSkillActivated("wortox_souljar_1")
end

-- 官方只有 wortox_souljar 一种罐子，没有「破损罐」形态（wortox.lua:318 也是只判此 prefab）
local function IsJar(item)
    return item and item.prefab == "wortox_souljar"
end

-- 找第一个未满罐子：官方 wortox_souljar.lua:63-66 把容器填充度写进 finiteuses，
-- 所以 ItemUtil:GetPercentUsed 读到的就是已装灵魂百分比（0-100）。
-- 只查主物品栏并按槽升序：后续 STORE RPC 需要罐子位于物品栏格子；
-- 不用 InventoryUtil:FindItem，官方实现还会查手持物与背包（inventory_classified.lua:391-396）。
-- 返回 jar, 已装百分比；找不到返回 nil, 0。
local function FindUnfilledJar()
    for slot = 1, InventoryUtil:GetNumSlots() or 0 do
        local item = InventoryUtil:GetItemInSlot(slot)
        if IsJar(item) then
            local pct = ItemUtil:GetPercentUsed(item)
            if pct < 100 then return item, pct end
        end
    end
    return nil, 0
end

local function GetSoulCount(player)
    if not player then return 0 end
    -- Has 返回 (是否足够, 实际数量)；amount=0 时取第二返回值。
    local _, count = InventoryUtil:Has("wortox_soul", 0, false)
    return count or 0
end

-- 能否灵魂跳跃，两类能力分开判：
--   ① 沃拓克斯(soulstealer)：跳消耗灵魂 → 必须有灵魂；
--   ② 噬魂勋章(medal_blinker)：跳消耗勋章耐久 → 不看灵魂，只要勋章"扫得到"
--      （物品栏/融合箱可被 FindMedal 命中即可达；预切由 BLINK 规则负责）。
-- 与勋章模组 medal_hook.lua:998-1003 的判定对齐：耐久或灵魂二选一。
local function CanSoulJump(player)
    if PlayerUtil:HasTag(player, "soulstealer") then
        return GetSoulCount(player) > 0
    end
    local api = ConfigUtil:GetAutoMedalAPI()
    if api and api.FindMedal and api.GetMedalsByPlayerTag then
        local prefabs = api.GetMedalsByPlayerTag("medal_blinker")
        return prefabs ~= nil and api.FindMedal(prefabs) ~= nil
    end
    return false
end

-- =============================================
-- 月相亲和护盾提示（沃拓克斯）
-- 官方 ShouldResistFn 要求：月相亲和 + 亮茄装备 + finishportalhoptask 非空 + 至少 1 魂。
-- 后两项在客户端只能用 freesoulhops netvar 近似；这里只做本地视觉提示，
-- 不参与服务端伤害判定。
-- =============================================

-- 本体 fx.lua:3781-3784 的 elixir_player_forcefield / 目标模组 bubble 样式：
-- bank/build = abigail_shield，anim = player_shield，第 8 帧定格即贴身球形罩。
local SHIELD_BANK = "abigail_shield"
local SHIELD_ANIM = "player_shield"
local SHIELD_FRAME = 8
local SHIELD_TINT = { 0.62, 0.52, 0.95 }
local SHIELD_ADD = { 0.04, 0.05, 0.09 }
local SHIELD_ALPHA = 0.45
local SHIELD_LIGHT_OVERRIDE = 0.1
local SHIELD_SCALE = 1.0
local SHIELD_FADE_IN = 0.15
local SHIELD_FADE_OUT = 0.20

local lunar_shield_fx = nil
local lunar_shield_task = nil
local lunar_shield_alpha = 0
local lunar_shield_target = 0

local function HasLunarGear()
    local body = InventoryUtil:GetEquippedItem(EQUIPSLOTS.BODY)
    local head = InventoryUtil:GetEquippedItem(EQUIPSLOTS.HEAD)
    return (body ~= nil and body.prefab == "armor_lunarplant")
        or (head ~= nil and head.prefab == "lunarplanthat")
end

local function IsLunarShieldReady(player)
    if player == nil or not player:IsValid() or PlayerUtil:HasTag(player, "playerghost") then
        return false
    end
    if not PlayerUtil:IsSoulEchoActive() then return false end
    if not SkillTreeUtil:IsSkillActivated("wortox_allegiance_lunar") then return false end
    if not HasLunarGear() then return false end
    return GetSoulCount(player) > 0
end

local function SetLunarShieldAlpha(alpha)
    if lunar_shield_fx and lunar_shield_fx:IsValid() then
        local anim = lunar_shield_fx.AnimState
        anim:SetMultColour(SHIELD_TINT[1], SHIELD_TINT[2], SHIELD_TINT[3], alpha)
        anim:SetAddColour(SHIELD_ADD[1] * alpha, SHIELD_ADD[2] * alpha, SHIELD_ADD[3] * alpha, 0)
    end
end

local function StopLunarShieldTask()
    if lunar_shield_task then
        lunar_shield_task:Cancel()
        lunar_shield_task = nil
    end
end

local function RemoveLunarShield()
    StopLunarShieldTask()
    if lunar_shield_fx and lunar_shield_fx:IsValid() then
        lunar_shield_fx:Remove()
    end
    lunar_shield_fx = nil
    lunar_shield_alpha = 0
    lunar_shield_target = 0
end

local function CreateLunarShield(player)
    local fx = CreateEntity()
    fx:AddTag("FX")
    fx:AddTag("NOCLICK")
    fx.entity:SetCanSleep(false)
    fx.persists = false
    fx.entity:AddTransform()
    fx.entity:AddAnimState()
    fx.entity:SetParent(player.entity)
    fx.Transform:SetPosition(0, 0, 0)
    fx.Transform:SetScale(SHIELD_SCALE, SHIELD_SCALE, SHIELD_SCALE)

    local anim = fx.AnimState
    anim:SetBank(SHIELD_BANK)
    anim:SetBuild(SHIELD_BANK)
    anim:PlayAnimation(SHIELD_ANIM)
    anim:SetFrame(SHIELD_FRAME)
    anim:Pause()
    anim:SetFinalOffset(1)
    anim:SetLightOverride(SHIELD_LIGHT_OVERRIDE)

    lunar_shield_fx = fx
    lunar_shield_alpha = 0
    lunar_shield_target = 0
    SetLunarShieldAlpha(0)
end

local function FadeLunarShield(player, target, duration, remove_after)
    StopLunarShieldTask()
    lunar_shield_target = target
    local start = lunar_shield_alpha
    local elapsed = 0
    local task
    task = player:DoPeriodicTask(FRAMES, function()
        lunar_shield_task = nil
        if not player:IsValid() or not lunar_shield_fx or not lunar_shield_fx:IsValid() then
            RemoveLunarShield()
            return
        end
        elapsed = elapsed + FRAMES
        local t = math.min(1, elapsed / duration)
        lunar_shield_alpha = start + (target - start) * t
        SetLunarShieldAlpha(lunar_shield_alpha)
        if t >= 1 then
            task:Cancel()
            if remove_after then RemoveLunarShield() end
        end
    end)
    lunar_shield_task = task
end

local function RefreshLunarShield(player)
    if player ~= ThePlayer then return end
    local ready = IsLunarShieldReady(player)
    if ready then
        if lunar_shield_fx == nil or not lunar_shield_fx:IsValid() then
            CreateLunarShield(player)
        end
        if lunar_shield_target ~= SHIELD_ALPHA then
            FadeLunarShield(player, SHIELD_ALPHA, SHIELD_FADE_IN, false)
        end
    elseif lunar_shield_fx ~= nil and lunar_shield_fx:IsValid()
        and lunar_shield_target ~= 0 then
        FadeLunarShield(player, 0, SHIELD_FADE_OUT, true)
    end
end

local function GetJarCount(player)
    if not player then return 0 end
    local jars = 0
    for slot = 1, InventoryUtil:GetNumSlots() or 0 do
        if IsJar(InventoryUtil:GetItemInSlot(slot)) then jars = jars + 1 end
    end
    local active = InventoryUtil:GetActiveItem()
    if active and IsJar(active) then jars = jars + 1 end
    return jars
end

-- 灵魂上限（官方 TUNING + 技能树加成）
local function GetMaxSouls(player)
    local max = TUNING.WORTOX_MAX_SOULS
    if SkillTreeUtil:IsSkillActivated("wortox_souljar_2") then
        max = max + GetJarCount(player) * TUNING.SKILLS.WORTOX.FILLED_SOULJAR_SOULCAP_INCREASE_PER
    end
    return max
end

-- 正在飞向本地玩家的灵魂（wortox_soul_spawn）。客户端没有同步的投射目标，
-- 只能按官方吸取范围猜最近 soulstealer；好孩子/默认倾向落袋即判过载，
-- 自动存罐要按这个数量提前腾出等量的背包位置。
local incoming_souls = {}
local function GetIncomingSoulCount()
    for soul in pairs(incoming_souls) do
        if not soul:IsValid() then incoming_souls[soul] = nil end
    end
    local count = 0
    for _ in pairs(incoming_souls) do count = count + 1 end
    return count
end

-- =============================================
-- 自动存罐（默认启用，爆魂是沃托克斯自身机制，无罐技能时跳过）
-- =============================================

local auto_store_task = nil
local is_opening_jar = false

local function CheckAndStoreSouls(player)
    if not PlayerUtil:HasTag(player, "soulstealer") or is_opening_jar then return end
    -- 坏孩子倾向不自动存罐（nil / 默认视为好孩子）
    if SkillTreeUtil:GetInclination(player) == "naughty" then return end
    -- 无罐技能 → 跳过（非 wortox 没有爆魂机制，无需处理）
    if not CanUseSoulJar() then return end

    local soulnum = GetSoulCount(player)
    local maxnum = GetMaxSouls(player)
    -- nice / 默认倾向没有过载缓冲，灵魂落袋即爆魂（wortox.lua:328-345）。
    -- 先按「正在飞来的灵魂数」压低目标值，提前把等量位置腾进罐子。
    local target = math.max(0, maxnum - GetIncomingSoulCount())
    if soulnum <= target then return end

    local should_store = soulnum - target
    local inv = InventoryUtil:GetInventory()
    if not inv then return end

    local soul_jar, jar_used = FindUnfilledJar()
    if not soul_jar then return end

    -- 找灵魂
    local soul_item, soul_slot = nil, nil
    for slot = 1, InventoryUtil:GetNumSlots() or 0 do
        local item = InventoryUtil:GetItemInSlot(slot)
        if item and item.prefab == "wortox_soul" then
            soul_item, soul_slot = item, slot
            break
        end
    end
    if not soul_item then return end

    is_opening_jar = true
    local jar_space = math.ceil(((100 - jar_used) / 100) * TUNING.STACK_SIZE_SMALLITEM)
    local store_amount = math.min(jar_space, should_store)

    local active = InventoryUtil:GetActiveItem()
    if active then
        SendRPCToServer(RPC.SwapActiveItemWithSlot, soul_slot, nil)
        SendRPCToServer(RPC.UseItemFromInvTile, ACTIONS.STORE.code, soul_jar, nil, nil)
        SendRPCToServer(RPC.SwapActiveItemWithSlot, soul_slot, nil)
    else
        -- 主物品栏空槽（原 INV_util:FindEmptySlot 的等价：只看主物品栏，不占用背包）
        local pos = InventoryUtil:FindEmptySlot(inv)
        if pos then
            SendRPCToServer(RPC.TakeActiveItemFromCountOfSlot, soul_slot, nil, store_amount)
            SendRPCToServer(RPC.UseItemFromInvTile, ACTIONS.STORE.code, soul_jar, nil, nil)
            SendRPCToServer(RPC.PutAllOfActiveItemInSlot, pos)
        else
            SendRPCToServer(RPC.TakeActiveItemFromCountOfSlot, soul_slot, nil, store_amount)
            SendRPCToServer(RPC.UseItemFromInvTile, ACTIONS.STORE.code, soul_jar, nil, nil)
            SendRPCToServer(RPC.PutAllOfActiveItemInSlot, soul_slot, nil)
        end
    end

    if should_store - store_amount > 0 then
        player:DoTaskInTime(0.5, function()
            is_opening_jar = false
            CheckAndStoreSouls(player)
        end)
    else
        player:DoTaskInTime(1, function() is_opening_jar = false end)
    end
end

-- =============================================
-- 自动刷分身（开罐清除 nosouljar 标签）
-- =============================================

local auto_fix_jar = false
local auto_fix_task = nil

local function FixNosouljarSouls(player)
    if not auto_fix_jar or not InventoryUtil:GetInventory() then return end
    if not CanUseSoulJar() then return end

    -- 找带 nosouljar 标签的灵魂
    local has_tagged = false
    local soul_jar = nil
    for slot = 1, InventoryUtil:GetNumSlots() or 0 do
        local item = InventoryUtil:GetItemInSlot(slot)
        if item then
            if item.prefab == "wortox_soul" and ItemUtil:HasTag(item, "nosouljar") then
                has_tagged = true
            elseif IsJar(item) and not soul_jar then
                soul_jar = item
            end
        end
    end
    if not has_tagged or not soul_jar then return end

    -- 罐子已打开则跳过
    if player.HUD and player.HUD.controls and player.HUD.controls.containers then
        for k, _ in pairs(player.HUD.controls.containers) do
            if IsJar(k) then return end
        end
    end

    SendRPCToServer(RPC.UseItemFromInvTile, ACTIONS.RUMMAGE.code, soul_jar)
    player:DoTaskInTime(0, function()
        if player and player:IsValid() then
            local pos = player:GetPosition()
            if pos then SendRPCToServer(RPC.LeftClick, ACTIONS.WALKTO.code, pos.x, pos.z) end
        end
    end)
end

local function ToggleAutoFixJar(player)
    auto_fix_jar = not auto_fix_jar
    local prompts = ConfigUtil.STRINGS.PROMPTS
    local msg = auto_fix_jar and prompts.AUTO_SOUL_FIX_JAR_ON or prompts.AUTO_SOUL_FIX_JAR_OFF
    Say(msg)
    if auto_fix_jar then
        auto_fix_task = player:DoPeriodicTask(0.5, function() FixNosouljarSouls(player) end)
    else
        if auto_fix_task then auto_fix_task:Cancel(); auto_fix_task = nil end
    end
end

-- =============================================
-- 检查背包格子：灵魂罐 → 开关自动刷分身
-- 说明：沿用品类方法补丁链（不用 ActionUtil 实例通道），
--       才能与 Exp_Max 保留的「检查灵魂 → 自动倒走」补丁、EC quickactions 的
--       实例钩子按顺序共存；后加载的补丁先判，不匹配就交回上一层。
-- =============================================

local Inventory = require "components/inventory_replica"
local oldInspectItemFromInvTile = Inventory.InspectItemFromInvTile
function Inventory:InspectItemFromInvTile(item, ...)
    if item and ThePlayer and PlayerUtil:HasTag(ThePlayer, "soulstealer")
        and ItemUtil:HasTag(item, "souljar") and CanUseSoulJar() then
        ToggleAutoFixJar(ThePlayer)
        return
    end
    return oldInspectItemFromInvTile(self, item, ...)
end

-- =============================================
-- 中键灵魂跳跃 + 双光标
-- =============================================

local LEAP_CONFIG = {
    MAX_LEAP_DISTANCE = 36,
    UPDATE_INTERVAL = 0.1,
    MOUSE_SCALE = 1,
    LANDING_SCALE = 1,
    EPIC_SCALE = 1.8,
    SORT_ORDER = 4,
}

-- 修饰键沿用 Exp_Max 原默认 KEY_LALT；按住后锁定 epic 目标，中键跳到 epic 后方落点
local LEAP_MODIFIER_KEY = KEY_LALT

local LEAP_COLOR = {
    MOUSE  = {0.2, 1, 0.2, 1},
    LANDING = {1, 0.2, 0.2, 1},
    EPIC   = {1, 0.8, 0.2, 1},
}

local function UpdateReticule(player, key, position, scale, color)
    if not player or not position then return end
    local marker = player[key]
    if not marker or not marker:IsValid() then
        marker = SpawnPrefab("reticule")
        if not marker then return end
        marker.persists = false
        marker.AnimState:PlayAnimation("idle", true)
        marker.AnimState:SetLightOverride(1)
        marker.Transform:SetScale(scale, scale, scale)
        marker.AnimState:SetSortOrder(LEAP_CONFIG.SORT_ORDER)
        if marker.AnimState.SetBloomEffectHandle then
            marker.AnimState:SetBloomEffectHandle("shaders/anim.ksh")
        end
        player[key] = marker
    end
    marker.Transform:SetPosition(position.x, 0, position.z)
    marker.AnimState:SetMultColour(unpack(color))
end

local function HideReticule(player, key)
    if not player then return end
    local marker = player[key]
    if marker and marker:IsValid() then
        marker:Remove()
        player[key] = nil
    end
end

local function HideAllReticules(player)
    HideReticule(player, "_ec_autosoul_leap_mouse")
    HideReticule(player, "_ec_autosoul_leap_landing")
    HideReticule(player, "_ec_autosoul_leap_epic")
end

local function FindEpicTarget(player, range)
    local pp = player:GetPosition()
    local nearest, nearest_sq = nil, range * range
    local entities = TheSim:FindEntities(pp.x, 0, pp.z, range, {"epic"})
    for _, ent in ipairs(entities) do
        if ent:IsValid() then
            local sq = ent:GetDistanceSqToPoint(pp)
            if sq < nearest_sq then nearest_sq, nearest = sq, ent end
        end
    end
    return nearest
end

-- 获取当前 epic 目标：锁定目标优先，无效则清锁并回退搜索
local function GetEpicTarget(player)
    local locked = player._ec_autosoul_epic_locked
    if locked and locked:IsValid() then
        return locked
    end
    player._ec_autosoul_epic_locked = nil
    return FindEpicTarget(player, LEAP_CONFIG.MAX_LEAP_DISTANCE)
end

-- 钳制目标点到最大跳跃距离
local function ClampLeapTarget(p1, p2, max_dist)
    local dx, dz = p2.x - p1.x, p2.z - p1.z
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist <= 0 then return Vector3(p1.x, 0, p1.z) end
    if dist > max_dist then
        return Vector3(p1.x + max_dist * dx / dist, 0, p1.z + max_dist * dz / dist)
    end
    return Vector3(p2.x, 0, p2.z)
end

-- 计算 epic 落点：玩家→epic 延长线，过 epic 再走相同距离
local function CalcEpicLanding(pp, ep, max_dist)
    local edx, edz = ep.x - pp.x, ep.z - pp.z
    local edist = math.sqrt(edx * edx + edz * edz)
    if edist <= 0 then return nil end
    local total = math.min(edist * 2, max_dist)
    return Vector3(pp.x + total * edx / edist, 0, pp.z + total * edz / edist)
end

local function UpdateLeapReticules(player)
    local mousepos = TheInput:GetWorldPosition()
    if not mousepos then return end

    local pp = player:GetPosition()
    local max_dist = LEAP_CONFIG.MAX_LEAP_DISTANCE

    local clamped = ClampLeapTarget(pp, mousepos, max_dist)
    UpdateReticule(player, "_ec_autosoul_leap_mouse", clamped, LEAP_CONFIG.MOUSE_SCALE, LEAP_COLOR.MOUSE)

    local epic = GetEpicTarget(player)
    if epic then
        local ep = epic:GetPosition()
        UpdateReticule(player, "_ec_autosoul_leap_epic", Vector3(ep.x, 0, ep.z), LEAP_CONFIG.EPIC_SCALE, LEAP_COLOR.EPIC)
        local landing = CalcEpicLanding(pp, ep, max_dist)
        if landing then
            UpdateReticule(player, "_ec_autosoul_leap_landing", landing, LEAP_CONFIG.LANDING_SCALE, LEAP_COLOR.LANDING)
        end
    else
        HideReticule(player, "_ec_autosoul_leap_epic")
        local dx, dz = mousepos.x - pp.x, mousepos.z - pp.z
        local dist = math.sqrt(dx * dx + dz * dz)
        if dist > 0 then
            UpdateReticule(player, "_ec_autosoul_leap_landing",
                Vector3(pp.x + max_dist * dx / dist, 0, pp.z + max_dist * dz / dist),
                LEAP_CONFIG.LANDING_SCALE, LEAP_COLOR.LANDING)
        end
    end
end

-- 服务端 OnRemoteRightClick (playercontroller.lua:5169) 会重算 DoGetMouseActions 校验
-- BLINK.code：靠噬魂勋章跳时要求玩家已带 medal_blinker 标签，否则勋章模组
-- MedalBlinkPointSpecialActions (medal_hook.lua:988) 不返回 BLINK，跳跃被丢弃。
-- 中键首发的 BLINK RPC 会经 actionutil 的 clickRPCHandler 触发 automedal 的 BLINK
-- 预切装备勋章，但装备走 stategraph、与 BLINK RPC 同帧时服务端尚未生效 →
-- 首发只完成装备，等装备生效后补发一次跳跃 RPC（一次性任务，非轮询）。
local LEAP_EQUIP_DELAY = 0.5

local function ExecuteLeap(player, use_epic)
    local pp = player:GetPosition()
    local x, z

    if use_epic then
        local epic = GetEpicTarget(player)
        if epic then
            local landing = CalcEpicLanding(pp, epic:GetPosition(), LEAP_CONFIG.MAX_LEAP_DISTANCE)
            if landing then
                x, z = landing.x, landing.z
            end
        end
    else
        local mousepos = TheInput:GetWorldPosition()
        if mousepos then
            local target = ClampLeapTarget(pp, mousepos, LEAP_CONFIG.MAX_LEAP_DISTANCE)
            x, z = target.x, target.z
        end
    end
    if x == nil then
        soullog:Log("LEAP", "无落点 epic=%s", tostring(use_epic))
        return
    end

    -- 诊断快照：判定能否靠灵魂/勋章跳，以及 automedal 预切接口与候选勋章状态
    local soulstealer = PlayerUtil:HasTag(player, "soulstealer")
    local souls = GetSoulCount(player)
    local has_soul = soulstealer and souls > 0
    local blinker_tag = PlayerUtil:HasTag(player, "medal_blinker")
    local equipped = InventoryUtil:GetEquippedItem(EQUIPSLOTS.MEDAL)
    local api = ConfigUtil:GetAutoMedalAPI()
    local prefabs = api and api.GetMedalsByPlayerTag and api.GetMedalsByPlayerTag("medal_blinker")
    local found = prefabs and api.FindMedal and api.FindMedal(prefabs)
    soullog:Log("STATE", "x=%.1f z=%.1f epic=%s soulstealer=%s souls=%d blinker_tag=%s equipped=%s api=%s prefabs=[%s] find=%s",
        x, z, tostring(use_epic), tostring(soulstealer), souls, tostring(blinker_tag),
        equipped and equipped.prefab or "-", tostring(api ~= nil),
        prefabs and table.concat(prefabs, ",") or "nil",
        found and (found.prefab .. "#" .. tostring(found.GUID)) or "nil")

    -- 首发 BLINK RPC：ACTIONS.BLINK 是右键动作（actions.lua:457 rmb=true），
    -- 官方客户端走 RPC.RightClick、服务端 OnRemoteRightClick 只校验 rmb
    -- （playercontroller.lua:5158/5176）；Exp_Max 原版 DoJump 亦同。
    -- 用 RPC.LeftClick 会走 OnRemoteLeftClick 的左键兜底分支并设置 CONTROL_PRIMARY，
    -- 沃托克斯灵魂跳跃在此路径下会被服务端丢弃。
    soullog:Log("RPC", "首发 BLINK code=%s x=%.1f z=%.1f", tostring(ACTIONS.BLINK.code), x, z)
    SendRPCToServer(RPC.RightClick, ACTIONS.BLINK.code, x, z)

    -- 未佩戴勋章且非"沃拓克斯有灵魂直跳"：显式调 automedal 暴露的预切接口装备噬魂勋章。
    -- 仅依赖 SendRPCToServer 的 clickRPCHandler 在实测中未触发装备（可能因其它模组覆写
    -- SendRPCToServer 或动作屏蔽器），故此处直接走 api.AutoEquipMedal。
    if not has_soul and not blinker_tag then
        if api and api.AutoEquipMedal and prefabs then
            soullog:Log("EQUIP", "显式 AutoEquipMedal prefabs=[%s]", table.concat(prefabs, ","))
            api.AutoEquipMedal(prefabs)
        else
            soullog:Log("EQUIP", "无法预切：api/AutoEquipMedal/prefabs 缺失")
        end
        -- 装备走 stategraph、与首发 RPC 同帧时服务端尚未生效 → 延迟补发一次同落点跳跃。
        soullog:Log("RETRY", "安排补发 delay=%.2f", LEAP_EQUIP_DELAY)
        player:DoTaskInTime(LEAP_EQUIP_DELAY, function()
            if player:IsValid() then
                soullog:Log("RPC", "补发 BLINK code=%s x=%.1f z=%.1f blinker_tag=%s equipped=%s",
                    tostring(ACTIONS.BLINK.code), x, z,
                    tostring(PlayerUtil:HasTag(player, "medal_blinker")),
                    (InventoryUtil:GetEquippedItem(EQUIPSLOTS.MEDAL) or {}).prefab or "-")
                SendRPCToServer(RPC.RightClick, ACTIONS.BLINK.code, x, z)
            else
                soullog:Log("RETRY", "补发取消：玩家已失效")
            end
        end)
    end
end

-- =============================================
-- 治疗范围显示
-- =============================================

local healing_indicator = nil
local is_range_visible = false

local function GetHealingRange()
    local base = TUNING.WORTOX_SOULHEAL_RANGE
    if SkillTreeUtil:IsSkillActivated("wortox_soulprotector_1") then
        base = base + TUNING.SKILLS.WORTOX.WORTOX_SOULPROTECTOR_1_RANGE
        if SkillTreeUtil:IsSkillActivated("wortox_soulprotector_2") then
            base = base + TUNING.SKILLS.WORTOX.WORTOX_SOULPROTECTOR_2_RANGE
        end
    end
    return base
end

local function ShowHealingIndicator(player)
    -- 无被动治疗技能 → 不显示范围圈
    if not SkillTreeUtil:IsSkillActivated("wortox_soulprotector_1")
        and not SkillTreeUtil:IsSkillActivated("wortox_liftedspirits_1") then return end
    if healing_indicator then healing_indicator:Remove() end
    healing_indicator = nil

    local inst = CreateEntity()
    inst:AddTag("FX")
    inst:AddTag("NOCLICK")
    inst.entity:SetCanSleep(false)
    inst.persists = false
    inst.entity:AddTransform()
    inst.entity:AddAnimState()

    local range = GetHealingRange() * 4
    local TEXTURE_SIZE = 1900
    local scale = math.sqrt(range * 300 / TEXTURE_SIZE)

    inst.AnimState:SetBank("firefighter_placement")
    inst.AnimState:SetBuild("firefighter_placement")
    inst.AnimState:PlayAnimation("idle")
    inst.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
    inst.AnimState:SetLayer(LAYER_WORLD_BACKGROUND)
    inst.AnimState:SetSortOrder(3)
    inst.AnimState:SetBloomEffectHandle("shaders/anim.ksh")
    inst.AnimState:SetMultColour(0.2, 1, 0.2, 0.4)
    inst.AnimState:SetAddColour(0, 0.2, 0, 0.2)
    inst.Transform:SetScale(scale, scale, scale)
    inst.entity:SetParent(player.entity)

    healing_indicator = inst
    healing_indicator:Show()
    is_range_visible = true
end

local function HideHealingIndicator()
    is_range_visible = false
    if healing_indicator and healing_indicator:IsValid() then
        healing_indicator:Hide()
    end
end

-- 悬停是否为灵魂：HUD 优先、世界实体兜底；输入查询统一走 InputUtil。
local function IsMouseOverSoul()
    local target = TheInput:GetHUDEntityUnderMouse()
    if target then
        target = target.widget and target.widget.parent and target.widget.parent.item
    else
        target = TheInput:GetWorldEntityUnderMouse()
    end
    return target and target.prefab == "wortox_soul"
end

-- =============================================
-- 过载前转移灵魂到罐子
-- =============================================

local function PutExtraSoulToJar(player)
    if not CanUseSoulJar() then return end
    local max = GetMaxSouls(player)
    local current = GetSoulCount(player)
    if current <= max then return end

    local excess = current - max
    if not InventoryUtil:GetInventory() then return end

    local jar = FindUnfilledJar()

    -- 找灵魂
    local soul_slot = nil
    for slot = 1, InventoryUtil:GetNumSlots() or 0 do
        local item = InventoryUtil:GetItemInSlot(slot)
        if item and item.prefab == "wortox_soul" then soul_slot = slot; break end
    end

    if soul_slot and jar then
        SendRPCToServer(RPC.TakeActiveItemFromCountOfSlot, soul_slot, nil, excess)
        SendRPCToServer(RPC.UseItemFromInvTile, ACTIONS.STORE.code, jar)
        SendRPCToServer(RPC.PutAllOfActiveItemInSlot, soul_slot, nil)
    end
end

-- =============================================
-- 防爆魂：坏孩子倾向的过载缓冲期转移灵魂
-- =============================================

local function GetTotalSoulCount(player)
    local count = GetSoulCount(player)
    -- 坏孩子倾向不计算飞来灵魂（最后 0.5 秒存魂），其它倾向计入
    if SkillTreeUtil:GetInclination(player) ~= "naughty" then
        count = count + GetIncomingSoulCount()
    end
    local active = InventoryUtil:GetActiveItem()
    if active and active.prefab == "wortox_soul" then
        count = count + InventoryUtil:GetStackSize(active)
    end
    return count
end

local function DoNaughtySoulStore(player)
    if not player or not player:IsValid() then return end
    player._ec_autosoul_soul_store_scheduled = nil

    if is_opening_jar then
        player:DoTaskInTime(0.5, function() DoNaughtySoulStore(player) end)
        return
    end

    local max = GetMaxSouls(player)
    local total = GetTotalSoulCount(player)
    if total <= max then return end

    -- 无罐技能 → 跳过（非 wortox 没有爆魂机制）
    if not CanUseSoulJar() then return end

    local excess = total - max
    if not InventoryUtil:GetInventory() then return end

    local jar, jar_used = FindUnfilledJar()
    if not jar then return end

    -- 找灵魂
    local soul_slot = nil
    for slot = 1, InventoryUtil:GetNumSlots() or 0 do
        local item = InventoryUtil:GetItemInSlot(slot)
        if item and item.prefab == "wortox_soul" then soul_slot = slot; break end
    end
    if not soul_slot then return end

    local jar_space = math.ceil(((100 - jar_used) / 100) * TUNING.STACK_SIZE_SMALLITEM)
    local store_amount = math.min(jar_space, excess)
    SendRPCToServer(RPC.TakeActiveItemFromCountOfSlot, soul_slot, nil, store_amount)
    SendRPCToServer(RPC.UseItemFromInvTile, ACTIONS.STORE.code, jar, nil, nil)
    SendRPCToServer(RPC.PutAllOfActiveItemInSlot, soul_slot, nil)

    player:DoTaskInTime(0.5, function()
        if GetTotalSoulCount(player) > GetMaxSouls(player) then
            DoNaughtySoulStore(player)
        end
    end)
end

-- =============================================
-- 中键灵魂跳跃：与 autocontainer 的中键收纳一致，文件加载期注册一次到
-- InputUtil 的 mousebutton 全局源（inst=nil）。回调只用 ThePlayer，
-- 不捕获具体玩家实体，换人/重进无需重注册；PushUnique 按函数身份去重。
-- =============================================

local function SetupMiddleClickLeap()
    local function OnMiddleClick(button, down)
        if not down then return end
        if button ~= MOUSEBUTTON_MIDDLE then return end
        local player = ThePlayer
        if player == nil or not player:IsValid() then return end
        local can = CanSoulJump(player)
        local hud = TheInput:GetHUDEntityUnderMouse() ~= nil
        soullog:Log("INPUT", "中键 can=%s hud=%s", tostring(can), tostring(hud))
        if can and not hud then
            local use_epic = TheInput:IsKeyDown(LEAP_MODIFIER_KEY)
            ExecuteLeap(player, use_epic)
            if auto_fix_jar then FixNosouljarSouls(player) end
        end
    end

    InputUtil:RegisterInputHandler(nil, "mousebutton", MOUSEBUTTON_MIDDLE, 0, OnMiddleClick)
end

SetupMiddleClickLeap()

-- =============================================
-- 主初始化
-- =============================================

local function InitSoulstealerFeatures(player)
    -- 进入游戏时清掉残留
    incoming_souls = {}

    -- 自动存罐
    player:DoTaskInTime(0.5, function()
        if player:IsValid() then
            auto_store_task = player:DoPeriodicTask(0.5, function() CheckAndStoreSouls(player) end)
        end
    end)

    -- 中键跳跃 + 治疗范围
    player:DoTaskInTime(0.5, function()
        if not player:IsValid() then return end

        -- 跳跃光标更新（HUD 上有实体或输入焦点时隐藏准星，拦截冲刺）
        player._ec_autosoul_leap_task = player:DoPeriodicTask(LEAP_CONFIG.UPDATE_INTERVAL, function()
            if not player:IsValid() then
                player._ec_autosoul_leap_task:Cancel()
                player._ec_autosoul_leap_task = nil
                HideAllReticules(player)
                return
            end
            if CanSoulJump(player)
                and not TheInput:GetHUDEntityUnderMouse()
                and not (player.HUD and player.HUD:HasInputFocus()) then
                UpdateLeapReticules(player)
            else
                HideAllReticules(player)
            end
        end)

        -- 修饰键按下 → 锁定当前最近 epic 目标，松开 → 解锁
        InputUtil:RegisterInputHandler(player, "key", LEAP_MODIFIER_KEY, 0, function(key, down)
            if down then
                if CanSoulJump(player) and not player._ec_autosoul_epic_locked then
                    local epic = FindEpicTarget(player, LEAP_CONFIG.MAX_LEAP_DISTANCE)
                    if epic then
                        player._ec_autosoul_epic_locked = epic
                    end
                end
            else
                player._ec_autosoul_epic_locked = nil
            end
        end)

        player:ListenForEvent("onremove", function()
            if player._ec_autosoul_leap_task then
                player._ec_autosoul_leap_task:Cancel()
                player._ec_autosoul_leap_task = nil
            end
            HideAllReticules(player)
        end)
    end)

    -- 治疗范围更新
    player:DoPeriodicTask(0, function()
        if IsMouseOverSoul() then
            ShowHealingIndicator(player)
        else
            HideHealingIndicator()
        end
    end)

    -- 技能激活/停用时重建治疗圈，并刷新月相护盾提示。
    -- 保留玩家实体事件：SkillTreeUtil 的回调列表在换人 Reset 时清空且依赖 TryInit，
    -- 监听实体事件不依赖工具初始化状态。
    local function OnSkillChanged()
        RefreshLunarShield(player)
        if is_range_visible then
            if healing_indicator then healing_indicator:Remove() end
            healing_indicator = nil
            ShowHealingIndicator(player)
        end
    end
    player:ListenForEvent("onactivateskill_client", OnSkillChanged)
    player:ListenForEvent("ondeactivateskill_client", OnSkillChanged)

    -- 月相护盾提示：Echo 跳数走 PlayerUtil 事件，装备/灵魂/生死走玩家实体事件。
    PlayerUtil:On("freesoulhopschanged", function() RefreshLunarShield(player) end)
    local function RefreshShield()
        RefreshLunarShield(player)
    end
    player:ListenForEvent("equip", RefreshShield)
    player:ListenForEvent("unequip", RefreshShield)
    player:ListenForEvent("itemget", RefreshShield)
    player:ListenForEvent("itemlose", RefreshShield)
    player:ListenForEvent("ms_becameghost", RefreshShield)
    player:ListenForEvent("ms_respawnedfromghost", RefreshShield)
    RefreshLunarShield(player)

    -- 清理
    player:ListenForEvent("onremove", function()
        RemoveLunarShield()
        if auto_store_task then auto_store_task:Cancel(); auto_store_task = nil end
        if auto_fix_task then auto_fix_task:Cancel(); auto_fix_task = nil end
        auto_fix_jar = false
        is_opening_jar = false
        incoming_souls = {}
    end)
end

-- 初始化走 EC 的 AutoInits：modmain.lua 在 OnPlayerActivated 里调用，那时 ThePlayer 已赋值。
-- 原 AddPlayerPostInit + DoTaskInTime(0) 常早于 ThePlayer 赋值，整个模块会静默不初始化。
-- 无条件启动 task：能力判定（CanSoulJump）每帧在 task 内做，勋章/灵魂晚获得也自动生效，
-- 不再依赖 soulstealer 标签门槛或 equip 事件——避免"勋章在背包可达但未装备"时错过初始化。
local function Init()
    local player = ThePlayer
    if player == nil or player._ec_autosoul_init then return end
    player._ec_autosoul_init = true
    -- 加载期若 TheInput 尚未就绪，InputUtil 的 mousebutton 监听会自动重试；
    -- 进世界时再补一次幂等注册，确保监听一定装上（PushUnique 按函数身份去重）。
    SetupMiddleClickLeap()
    InitSoulstealerFeatures(player)
end
ConfigUtil:AddAutoInit(Init)

-- 过载前转移灵魂（坏孩子倾向的 10 秒缓冲窗口）
-- 客户端常拿不到服务端 SetParent 的 parent（官方 wortox.lua:1096 也做了 nil 兜底），
-- 改由本地玩家判定；PutExtraSoulToJar 内部有「灵魂数 > 上限」闸门，不会误存。
-- 计时挂在玩家实体上，避免特效提前移除导致任务被取消。
AddPrefabPostInit("wortox_overloading_fx", function(inst)
    inst:DoTaskInTime(0, function()
        if not PlayerUtil:HasTag(ThePlayer, "soulstealer") then return end
        ThePlayer:DoTaskInTime(TUNING.SKILLS.WORTOX.NAUGHTY_OVERLOAD_STOP_TIME - 0.5, function()
            PutExtraSoulToJar(ThePlayer)
        end)
    end)
end)

-- 检测飞来灵魂：客户端没有官方同步的投射目标，按官方吸取范围猜最近 soulstealer。
-- 一旦确认归属立即登记 + 预存罐；确认后取消每帧检测，避免空转。
AddPrefabPostInit("wortox_soul_spawn", function(inst)
    inst:DoTaskInTime(0, function()
        -- 服务端 range_small + 技能加成，客户端取最大范围保守判定
        local range = TUNING.WORTOX_SOULSTEALER_RANGE + TUNING.SKILLS.WORTOX.SOULSTEALER_RANGE_BONUS

        local function TryRegisterIncomingSoul()
            if not inst:IsValid() or inst._soul_target_confirmed then return end
            local x, _, z = inst.Transform:GetWorldPosition()
            local nearest, nearest_sq = nil, range * range
            for _, p in ipairs(AllPlayers or {}) do
                if p and p:IsValid() and p.entity:IsVisible() and PlayerUtil:HasTag(p, "soulstealer")
                    and not (PlayerUtil:HasTag(p, "playerghost") or (p.replica.health and p.replica.health:IsDead())) then
                    local sq = p:GetDistanceSqToPoint(x, 0, z)
                    if sq and sq < nearest_sq then nearest_sq, nearest = sq, p end
                end
            end
            if nearest ~= ThePlayer then return end

            inst._soul_target_confirmed = true
            incoming_souls[inst] = true
            -- 好孩子/默认倾向落袋即爆魂，不能等 0.5s 的周期任务：立即按新阈值预存罐。
            -- CheckAndStoreSouls 内部会自行跳过 naughty 倾向。
            CheckAndStoreSouls(ThePlayer)
            -- 坏孩子倾向有官方过载缓冲，仍走缓冲期末的转移
            if SkillTreeUtil:GetInclination() == "naughty"
                and not ThePlayer._ec_autosoul_soul_store_scheduled then
                ThePlayer._ec_autosoul_soul_store_scheduled = true
                ThePlayer:DoTaskInTime(TUNING.SKILLS.WORTOX.NAUGHTY_OVERLOAD_STOP_TIME - 0.5, function()
                    DoNaughtySoulStore(ThePlayer)
                end)
            end
            if inst._detection_task then
                inst._detection_task:Cancel()
                inst._detection_task = nil
            end
        end

        -- 生成后立刻尝试一次（原来 initialdelay=1 秒，常错过飞行窗口）
        TryRegisterIncomingSoul()
        if not inst._soul_target_confirmed then
            inst._detection_task = inst:DoPeriodicTask(FRAMES, TryRegisterIncomingSoul)
        end

        inst:ListenForEvent("onremove", function()
            incoming_souls[inst] = nil
            if inst._detection_task then inst._detection_task:Cancel(); inst._detection_task = nil end
        end)
    end)
end)
