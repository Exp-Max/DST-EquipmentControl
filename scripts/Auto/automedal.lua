local InventoryUtil = require "util/inventoryutil"
local PlayerUtil = require "util/playerutil"
local ItemUtil = require "util/itemutil"
local ActionUtil = require "util/actionutil"
local InputUtil = require "util/inpututil"
local WorldUtil = require "util/worldutil"
local ConfigUtil = require "util/configutil"
local ShowMeUtil = require "util/showmeutil"
local InsightUtil = require "util/insightutil"

-- 调试日志通道：由 LogUtil 统一管理，游戏内 /eclog amlog 临时开关
local LogUtil = require "util/logutil"
local amlog = LogUtil:Register("amlog", "[EC-AutoMedal]", "自动勋章")

-- =============================================
-- 勋章常量配置表
-- =============================================
local MEDAL = {
    -- 伐木勋章
    chopMedal = {
        actions = { "CHOP" },
        small = { smallchop_certificate = {} },
        medium = { mediumchop_certificate = { "woodcutter" } },
        large = { largechop_certificate = { "woodcutter" } },
    },
    -- 挖矿勋章（清理月雹 REMOVELUNARBUILDUP：矿工勋章加快清理并获取经验）
    minerMedal = {
        actions = { "MINE", "REMOVELUNARBUILDUP" },
        small = { smallminer_certificate = {} },
        medium = { mediumminer_certificate = {} },
        large = { largeminer_certificate = {} },
    },
    -- 钓鱼勋章（仅动作驱动，不绑定鱼竿物品）
    fishingMedal = {
        actions = { "FISH", "OCEAN_FISHING_CAST", "OCEAN_FISHING_REEL" },
        small = { smallfishing_certificate = {} },
        medium = { mediumfishing_certificate = { "fast_kill_fish" } },
        large = { largefishing_certificate = { "fast_kill_fish", "has_largefishing_medal" } },
    },
    -- [采]丰收勋章
    HARVEST_ACTIONS = { "DIG", "NET", "SCYTHE", "MEDALSTAFFDEVOUR" },
    harvest_certificate = { "medal_fastpicker" },
    -- [淘气]淘气勋章
    naughty_certificate = { "naughtymedal" },
    -- [正义]正义勋章（通用链只用终档 justice_certificate；逮捕仅两种坎普斯分支）
    justiceMedal = {
        arrest = { arrest_certificate = {} },
        final = { justice_certificate = { "addjustice" } },
    },
    -- ===== 冒险家 =====
    -- [威尔逊][MOD]炼金勋章
    alchemy_certificate = { "alchemyperson" },
    -- [薇洛]浴火勋章
    bathingfire_certificate = { "has_bathfire_medal", "pyromaniac", "bernieowner", "expertchef" },
    -- [沃尔夫冈][MOD]大力士勋章
    -- [温蒂]
    -- [WX-78]
    -- [薇克巴顿]智慧勋章
    wisdomMedal = {
        test = { wisdom_test_certificate = {} },
        final = { wisdom_certificate = { "bookbuilder", "wisdombuilder" } },
    },
    -- [伍迪]
    -- [韦斯]沉默勋章
    silence_certificate = { "mime", "balloonomancer" },
    -- [麦斯威尔]暗影魔法勋章
    shadowmagic_certificate = { "shadowmagic", "has_shadowmagic_medal" },
    -- [薇格弗德]女武神勋章
    valkyrieMedal = {
        examine = { valkyrie_examine_certificate = {} },
        test = { valkyrie_test_certificate = {} },
        final = { valkyrie_certificate = { "valkyrie" } },
    },
    -- [韦伯]蜘蛛勋章
    spiderMedal = {
        final = { spider_certificate = { "spiderwhisperer", "spider_upgradeuser" } },
    },
    -- [薇诺娜]巧手勋章（ 无grouptag，这里本地补上巧手组）
    handyMedal = {
        actions = { "BUILD", "UNWRAP", "UNWRAPGIFTFRUIT", "UNWRAPOVERSIZEDGIFTFRUIT" },
        test = { handy_test_certificate = {} },
        final = { handy_certificate = { "handyperson", "basicengineer", "has_handy_medal" } },
    },
    -- [沃利]主厨勋章
    chefMedal = {
        actions = { "COOK", "CHEFFLAVOUR", "MEDAL_EAT_SPICES", "MEDALPOLLUTE", "MEDAL_GRINDING", "MAKECOOLDOWN", "MURDER" },
        test = { cook_certificate = {} },
        level = { chef_certificate = { "masterchef", "professionalchef", "expertchef" } },
        final = { headchef_certificate = { "masterchef", "professionalchef", "expertchef", "seasoningchef" } },
    },
    -- [沃拓克斯]噬魂勋章
    devoursoulMedal = {
        devour = { devour_soul_certificate = { "soulstealer", "medal_blinker" } },
        soul = { medium_devour_soul_certificate = { "soulstealer", "medal_blinker" } },
        void = { large_devour_soul_certificate = { "soulstealer", "medal_blinker", "medal_map_blinker" } },
    },
    -- [沃姆伍德]植物勋章
    plantMedal = {
        actions = { "PLANT", "TERRAFORM", "PUT_IN_THE_SEEDS",
            "GRAFTING_TREE", "MEDAL_FRUIT_TREE_LEVEL_UP", "MAKEMUSHTREE",
            "MAKEMANDRAKEPLANT", "MEDALMOONTREEHARVEST", "MEDALTREEROCKSHARVEST" },
        level = { plant_certificate = { "plantkin", "has_plant_medal" } },
        final = { transplant_certificate = { "plantkin", "has_plant_medal", "has_transplant_medal" } },
    },
    -- [沃特]鱼人勋章
    mermMedal = {
        final = { merm_certificate = { "merm_builder", "merm", "playermerm", "stronggrip", "mermfluent" } },
    },
    -- [沃尔特]童心勋章
    childMedal = {
        level = { childishness_certificate = { "pebblemaker", "slingshot_sharpshooter", "pinetreepioneer", "troublemaker", "has_childishness" } },
        final = { childlike_certificate = { "pebblemaker", "slingshot_sharpshooter", "pinetreepioneer", "troublemaker", "has_childishness", "senior_childishness" } },
    },
    -- [旺达]
    -- [芜猴]
    -- 友善勋章
    friendlyMedal = {
        level = { friendly_certificate = {} },
        final = { bosom_friend_certificate = {} },
    },
    -- [蜂王]蜂王勋章
    bee_king_certificate = { "is_bee_king", "insect" },
    -- [触手]触手勋章
    tentacle_certificate = { "tentaclemedal" },
    -- 传承勋章
    inherit_certificate = { "traditionalbearer1", "traditionalbearer2", "traditionalbearer3", "traditionalbearer4" },
    -- 羽绒勋章
    down_filled_coat_certificate = {},
    -- 蓝晶勋章
    blue_crystal_certificate = {},
    -- 踏水勋章
    treadwater_certificate = {},
    -- 复眼勋章
    ommateum_certificate = {},
    -- 空间/时空勋章（移动触发）
    speedMedal = {
        actions = { "WALKTO" },
        speed = { speed_certificate = {} },
        space = { space_certificate = { "space_medal" } },
        final = { space_time_certificate = { "space_medal", "spacetime_medal" } },
    },
    -- 空白勋章
    blank_certificate = {},
    -- 仿制勋章 prefab（印刻用空白模板）
    copy_blank_certificate = {},
    -- 融合勋章
    fusionMedal = {
        small = { multivariate_certificate = { "multivariate_certificate" } },
        medium = { medium_multivariate_certificate = { "multivariate_certificate" } },
        large = { large_multivariate_certificate = { "multivariate_certificate" } },
        origin = { origin_certificate = { "multivariate_certificate", "has_origin_medal" } },
    },
}

-- 浴火勋章生效所需的晶甲（特殊配置，不属于勋章表）
local BATHINGFIRE_ARMORS = {
    armor_medal_obsidian   = true, -- 红晶甲
    armor_blue_crystal     = true, -- 蓝晶甲
    armor_medal_space_time = true, -- 时空晶甲
}

local function IsMedalTagList(value)
    if type(value) ~= "table" then return false end
    for key in pairs(value) do
        if type(key) ~= "number" then return false end
    end
    return true
end

local medal_priority = {}
local medal_groups = {}
local prefab_to_grouptag = {}

-- =============================================
-- 从本地 MEDAL 表构建勋章分组（数据全在本表，加载期一次构建完成）
-- =============================================

-- 终档/最高档 tier：优先选中、最后换出
local FINAL_TIERS = {
    final = true,
    large = true,
    void = true,  -- 噬魂组最高档
}

local function BuildMedalGroups()
    if next(medal_groups) ~= nil then return end  -- 已构建则跳过

    for name, entry in pairs(MEDAL) do
        if IsMedalTagList(entry) then
            -- 单枚勋章：自身即一组，也视为自己的终档
            if type(name) == "string" and name:find("_certificate") then
                medal_groups[name] = { name }
                prefab_to_grouptag[name] = name
                medal_priority[name] = 3
            end
        else
            -- 勋章组：entry 形如 { tier = { prefab = taglist }, ... }，档位表的键就是 prefab
            for tier, tier_entry in pairs(entry) do
                if tier ~= "actions" and type(tier_entry) == "table" then
                    for prefab in pairs(tier_entry) do
                        if type(prefab) == "string" and prefab:find("_certificate") then
                            if not medal_groups[name] then medal_groups[name] = {} end
                            table.insert(medal_groups[name], prefab)
                            prefab_to_grouptag[prefab] = name
                            local is_final = FINAL_TIERS[tier] == true
                            medal_priority[prefab] = is_final and 3 or 1
                        end
                    end
                end
            end
        end
    end
end
BuildMedalGroups()

-- tag → prefab 反查（MEDAL 静态，加载期一次建好；GetMedalsByPlayerTag 只查表）
local TAG_TO_PREFABS = {}
do
    local function visit(node)
        for prefab, tags in pairs(node) do
            if IsMedalTagList(tags) then
                for _, tag in ipairs(tags) do
                    if not TAG_TO_PREFABS[tag] then TAG_TO_PREFABS[tag] = {} end
                    if not table.contains(TAG_TO_PREFABS[tag], prefab) then
                        table.insert(TAG_TO_PREFABS[tag], prefab)
                    end
                end
            elseif type(tags) == "table" then
                visit(tags)
            end
        end
    end
    visit(MEDAL)
end

-- ============================================================
-- 动作→勋章组配置
-- ============================================================

-- 动作→勋章组grouptag映射（action_id → [grouptag/prefab, ...]）
-- 由 BuildActionGroupMap 从 MEDAL 表的 actions 字段动态构建
local ACTION_GROUPTAG_MAP = {}

-- 精细化动作→勋章映射已合并进 Init 内的 MEDAL_ACTION_RULES（R1：三套并行 → 一套）

-- 从 MEDAL.actions 构建 ACTION_GROUPTAG_MAP
-- 遍历 MEDAL 中所有含 actions 字段的组，以及 HARVEST_ACTIONS 特殊配置
local function BuildActionGroupMap()
    if next(ACTION_GROUPTAG_MAP) ~= nil then return end
    for grouptag, group in pairs(MEDAL) do
        if type(group) == "table" and group.actions then
            for _, action_id in ipairs(group.actions) do
                if not ACTION_GROUPTAG_MAP[action_id] then
                    ACTION_GROUPTAG_MAP[action_id] = {}
                end
                table.insert(ACTION_GROUPTAG_MAP[action_id], grouptag)
            end
        end
    end
    -- 丰收勋章：非 group 勋章，动态 prefab 名（M），动作列表存于 MEDAL.HARVEST_ACTIONS
    local harvest_pf = "harvest_certificate"
    if harvest_pf and MEDAL.HARVEST_ACTIONS then
        for _, action_id in ipairs(MEDAL.HARVEST_ACTIONS) do
            if not ACTION_GROUPTAG_MAP[action_id] then
                ACTION_GROUPTAG_MAP[action_id] = {}
            end
            table.insert(ACTION_GROUPTAG_MAP[action_id], harvest_pf)
        end
    end
end
-- =============================================
-- 仿制勋章识别（参考 3638564451）
-- 须定义在 ReadFusionContents 之前：箱内刻印体按有效勋章归一，
-- 与 FindMedal / GetContextSets / PickRemovableContent 口径保持一致。
-- =============================================

local function GetEffectivePrefab(item)
    if not item then return nil end
    local prefab = item.prefab
    if prefab == "copy_blank_certificate" then
        local name = nil
        if item.blankmedalchangename then
            name = item.blankmedalchangename:value()
        end
        if (not name or name == "copy_blank_certificate") and item.medalname then
            name = item.medalname
        end
        if name and name ~= "copy_blank_certificate" then
            local ampersand_pos = string.find(name, "&")
            if ampersand_pos then
                return string.sub(name, 1, ampersand_pos - 1)
            end
            return name
        end
    end
    return prefab
end

-- 逐槽遍历容器（replica / components 通用）。槽位索引数组有 nil 空洞，必须按槽位数遍历。
-- fn(slot_item, slot) 返回非 nil 即中断并返回该值
local function ForEachContainerSlot(container, fn)
    if container == nil then return nil end
    local num = InventoryUtil:GetSlotCount(container)
    if num <= 0 then return nil end
    for slot = 1, num do
        local ret = fn(container:GetItemInSlot(slot), slot)
        if ret ~= nil then return ret end
    end
    return nil
end

-- 读融合箱内容：① 开箱从 replica 逐槽实时读 → ② 闭箱走 ShowMe/Insight 工具 → ③ 无数据返回 nil
-- prefabs 为 nil 时返回全部有效 prefab 集合（刻印体按刻印勋章归一），否则返回命中的那个 prefab
local function ReadFusionContents(item, prefabs)
    if not item then return nil end
    local contents = nil
    local container = item.replica and item.replica.container

    if container and InventoryUtil:IsContainerOpened(container)
        and InventoryUtil:GetSlotCount(container) > 0 then
        contents = {}
        ForEachContainerSlot(container, function(slot_item)
            local eff = GetEffectivePrefab(slot_item)
            if eff then
                contents[eff] = true
            end
        end)
    else
        local counts = ShowMeUtil.GetContainerCounts(item) or InsightUtil.GetContainerCounts(item)
        if counts then
            contents = {}
            for prefab in pairs(counts) do
                contents[prefab] = true
            end
        end
    end

    if not contents then return nil end
    if prefabs then
        for _, pf in ipairs(prefabs) do
            if contents[pf] then return pf end
        end
        return nil
    end
    return contents
end

-- 从融合勋章内部查找指定prefab的物品实体引用
-- 通过实体树直接访问，无需 classified 同步
local function FindItemInFusion(item, prefab)
    if not item or not prefab then return nil end

    local function match(slot_item)
        if slot_item and slot_item.prefab == prefab then return slot_item end
    end

    -- 路径1: replica.container（佩戴中的融合箱 opener+classified 已同步）
    local found = item.replica and ForEachContainerSlot(item.replica.container, match)
    if found then return found end

    -- 路径2: 主世界模式直接读 components.container
    if WorldUtil:IsMasterSim() and item.components then
        found = ForEachContainerSlot(item.components.container, match)
        if found then return found end
    end

    -- 只认槽内实体，不按 prefab 去背包猜（会命中箱外同名勋章）。
    -- 布尔结论走 IsPrefabInFusion。
    return nil
end

-- 融合箱内是否含指定 prefab（布尔结论，无需实体引用）
local function IsPrefabInFusion(box, prefab)
    if not box or not prefab then return false end
    if not ItemUtil:HasTag(box, "multivariate_certificate") then return false end
    return ReadFusionContents(box, { prefab }) ~= nil
end

-- 上下文并存：动作/环境各按来源 key 独立登记，互不覆盖。
-- 动作上下文（level 2）> 环境上下文（level 1）> 无上下文（level 0）。
-- 当前动作永远最高（必要时接受掉血），环境上下文保护勋章不被无上下文勋章换下。
-- 环境来源彼此并存（夏天沙暴中移动：过热 + 风暴 + walkto），各按自身条件撤下；
-- 动作来源天然互斥：新动作到来清掉其它动作上下文，唯独不清理 walkto——
-- walkto 上下文因此"因不被清理而常驻"，并非登记了常驻标记。关锅只撤 "cook"。
-- 单勋章只有一个槽位：当前动作凭动作级权重在硬闸里顶掉速度，动作权重取消后
-- 下一次 walkto 再把速度顶上来；不改 ActionUtil 的全局 last_action_id。
local _action_sources = {}
local _event_sources = {}

-- 羽绒/蓝晶勋章钳温边界（medal_hook.lua：nofreezing -> max(value,6)，nooverheat -> min(value,64)）。
-- 体温持续撞在钳温边界上说明仍在冷/热源中，并非真正回温/降温，环境上下文不清除；
-- 只有温度真正离开边界（>6 或 <64）才算解除，才清对应环境来源。
local CLAMP_TEMP_MIN = 6
local CLAMP_TEMP_MAX = 64

local function SetActionSource(key, prefabs, check)
    if key == nil then return end
    -- 新动作到来清掉其它动作上下文，唯独不清理 walkto（常驻保护融合箱内速度）
    if key ~= "walkto" then
        for k in pairs(_action_sources) do
            if k ~= "walkto" then _action_sources[k] = nil end
        end
    end
    if prefabs ~= nil and #prefabs > 0 then
        _action_sources[key] = { prefabs = prefabs, check = check }
    else
        _action_sources[key] = nil
    end
end

local function ClearActionSource(key)
    if key ~= nil then _action_sources[key] = nil end
end

local function SetEventSource(key, prefabs, check)
    if key == nil then return end
    if prefabs ~= nil and #prefabs > 0 then
        _event_sources[key] = { prefabs = prefabs, check = check }
    else
        _event_sources[key] = nil
    end
end

local function ClearEventSource(key)
    if key ~= nil then _event_sources[key] = nil end
end

local function GetContextSets()
    local action, event
    local function add(t, pf)
        if not pf then return end
        t = t or {}
        t[pf] = true
        return t
    end
    for _, src in pairs(_action_sources) do
        if not src.check or src.check() then
            for _, pf in ipairs(src.prefabs) do action = add(action, pf) end
        end
    end
    -- 海上踏水：踏水勋章为高优先级；融合箱内其他勋章仍走正常换入路径
    if PlayerUtil:IsOnOcean(false) then
        action = add(action, "treadwater_certificate")
    end
    for _, src in pairs(_event_sources) do
        if not src.check or src.check() then
            for _, pf in ipairs(src.prefabs) do event = add(event, pf) end
        end
    end
    return action, event
end

local function GetContextLevel(prefab, action, event)
    if action and action[prefab] then return 2 end
    if event and event[prefab] then return 1 end
    return 0
end

-- 从grouptag获取prefab列表（分组表加载期已从 MEDAL 构建完毕）
local function GetGroup(grouptag)
    if type(grouptag) == "table" then
        local result = {}
        for _, gt in ipairs(grouptag) do
            for _, prefab in ipairs(GetGroup(gt)) do
                result[#result + 1] = prefab
            end
        end
        return result
    end

    if type(grouptag) == "string" then
        -- 单档键（如 "chefMedal.final"）直接从 MEDAL 的组键/档位键读取。
        local group, tier = string.match(grouptag, "^([^%.]+)%.([^%.]+)$")
        if group ~= nil then
            local tier_entry = MEDAL[group] and MEDAL[group][tier]
            if type(tier_entry) == "table" then
                for prefab in pairs(tier_entry) do
                    return { prefab }
                end
            end
            return {}
        end
    end

    return medal_groups[grouptag] or (prefab_to_grouptag[grouptag] and { grouptag } or {})
end

-- 烹饪锅上下文：主厨组 + 丰收快收都纳入保护（开锅到关锅期间二者可自由切换），
-- 关锅时只撤 cook，不动 walkto / 环境等其它来源。
-- GetGroup 返回全局分组表引用，须复制后再追加，避免污染 medal_groups。
local function SetCookContext()
    local group = GetGroup("chefMedal")
    local medals = {}
    for _, pf in ipairs(group) do medals[#medals + 1] = pf end
    medals[#medals + 1] = "harvest_certificate"
    SetActionSource("cook", medals)
end

local function ClearCookContext()
    ClearActionSource("cook")
end

local function GetMedalsByPlayerTag(tag)
    return TAG_TO_PREFABS[tag]
end

-- =============================================
-- 工具函数
-- =============================================
local function MedalExcluded(item)
    return ItemUtil:IsBroken(item) or ItemUtil:ShouldAutoUnequip(item)
end

local function GetEquippedMedal()
    return InventoryUtil:GetEquippedItemBySlot(EQUIPSLOTS.MEDAL)
end

-- 物品自身 prefab（含刻印变体归一）是否命中目标列表
local function MatchesAny(item, prefabs)
    if not item then return false end
    local effective = GetEffectivePrefab(item)
    for _, pf in ipairs(prefabs) do
        if effective == pf or item.prefab == pf then
            return true
        end
    end
    return false
end

local function FindMedal(prefabs, no_fusion)
    if #prefabs == 0 then return nil end
    local items = InventoryUtil:GetPlayerInventory(true, false, true)
    local equipped_medal = GetEquippedMedal()
    local equipped_guid = equipped_medal and equipped_medal.GUID
    local single_prefab = (#prefabs == 1) and prefabs[1] or nil

    -- 先处理已佩戴中的融合勋章：目标在其中时直接装备该融合箱，避免单勋章被误判为未命中。
    -- 必须按 prefabs 显式确认目标确在箱内（ReadFusionContents 带 prefabs 时返回命中项），
    -- 否则 no_fusion=nil 档（女武神/速度）会误把融合箱当源物，生成"把佩戴箱自己换进自己槽"的无效 plan
    if equipped_medal and ItemUtil:HasTag(equipped_medal, "multivariate_certificate") and not no_fusion
        and ReadFusionContents(equipped_medal, prefabs) then
        return equipped_medal
    end

    -- 单勋章优先：直接装备单勋章，只有在融合勋章内时才直接装备所在融合勋章
    if single_prefab then
        local item = InventoryUtil:FindItemAnywhere(function(item)
            if equipped_guid and item.GUID == equipped_guid then return false end
            if not ItemUtil:IsMedal(item) then return false end
            if MedalExcluded(item) then return false end
            local eff = GetEffectivePrefab(item)
            return eff == single_prefab or item.prefab == single_prefab
        end)
        if item then

            return item
        end
    end

    -- 融合勋章：目标勋章在融合箱内则装备对应融合箱
    -- （新规：多融合箱场景目标在融合内优先装备箱；只有目标是单勋章才 WEARMEDAL 佩戴）
    -- no_fusion=true 时跳过（攻击链补位/本源联动只认零散单勋章）
    if not no_fusion then
        local box_item = InventoryUtil:FindItemAnywhere(function(item)
            if equipped_guid and item.GUID == equipped_guid then return false end
            return ItemUtil:HasTag(item, "multivariate_certificate") and ReadFusionContents(item, prefabs)
        end)
        if box_item then
            return box_item
        end
    end

    -- 第二轮：独立的单勋章（直接 prefab 匹配）
    -- 收集所有匹配项，按 priority 选最优（isfinal=3 > 无耐久=2 > 有耐久=1 > 未定义=0）
    local best_item = nil
    local best_priority = -1
    for _, item in pairs(items) do
        if not (equipped_guid and item.GUID == equipped_guid) then
            if ItemUtil:IsMedal(item) and not MedalExcluded(item) and MatchesAny(item, prefabs) then
                local pri = medal_priority[GetEffectivePrefab(item)] or medal_priority[item.prefab] or 0
                -- 刻印体视为同等满级，只在同档时作为兜底让位给正品
                if item.prefab == "copy_blank_certificate" then
                    pri = pri - 2.5
                end
                if pri > best_priority then
                    best_priority = pri
                    best_item = item
                end
            end
        end
    end
    if best_item then
        return best_item
    end

    return nil
end

-- 检查物品是否当前已装备在勋章槽位（通过GUID比较，避免对象引用身份问题）
local function IsSameAsEquippedMedal(item)
    if not item or not item.GUID then return false end
    local equipped = GetEquippedMedal()
    if not equipped then return false end
    return item.GUID == equipped.GUID
end

-- =============================================
-- 统一装备方法（勋章 + 手部共用）返回：true=已装备/已就绪，nil=无匹配（盒内等容器勋章可直接佩戴，无需取回）
-- =============================================

-- =============================================
-- 攻击链相关勋章集合（换出腾位时排除——战斗时不可换出战斗勋章）
-- 含分组勋章与独立攻击勋章；皮肤/刻印变体经 GetEffectivePrefab 归一后同样命中
local _attack_prefabs = nil
local function GetAttackPrefabSet()
    if _attack_prefabs == nil then
        _attack_prefabs = {}
        local function add_group(gt)
            for _, pf in ipairs(GetGroup(gt)) do
                _attack_prefabs[pf] = true
            end
        end
        add_group("valkyrieMedal")
        add_group("justiceMedal")
        add_group("devoursoulMedal")
        add_group("speedMedal")
        _attack_prefabs["bee_king_certificate"] = true
        _attack_prefabs["shadowmagic_certificate"] = true
        _attack_prefabs["tentacle_certificate"] = true
        _attack_prefabs["valkyrie_test_certificate"] = true
        _attack_prefabs["bathingfire_certificate"] = true
        _attack_prefabs["silence_certificate"] = true
    end
    return _attack_prefabs
end

local function GetAttackPrefabList()
    local list = {}
    for pf in pairs(GetAttackPrefabSet()) do list[#list + 1] = pf end
    return list
end

-- 判断勋章是否为可换出内容：只保留海上踏水安全保护，其余由动作/事件上下文裁决
local function IsRemovableContent(slot_item)
    if not slot_item or not slot_item.prefab then return false end
    -- 海上守护：踏水勋章不得被任何勋章从融合箱换出
    if PlayerUtil:IsOnOcean(false) and slot_item.prefab == "treadwater_certificate" then
        return false
    end
    return true
end

-- 战斗勋章换出档位（首次调用时构建）：
-- 战斗勋章换出档位：数值越大越后换出，档位与攻击链顺序相反
-- 前置条件不满足 → 降为非战斗勋章（优先被换出），避免无效占用融合箱槽位
local _combat_evict_rank = nil
local function GetCombatEvictRank(pf)
    if _combat_evict_rank == nil then
        _combat_evict_rank = {}
        local rank = 0
        local function add(name, is_group)
            rank = rank + 1
            _combat_evict_rank[name] = rank
            if is_group then
                for _, p in ipairs(GetGroup(name)) do
                    _combat_evict_rank[p] = rank
                end
            end
        end
        add("justiceMedal", true)  -- 1: 功能选择低优先级（boss负面抵抗/掉落物）
        add("tentacle_certificate", false)     -- 2: 期望值伤害低（依赖目标移速）
        add("bathingfire_certificate", false)  -- 3: 需本源+晶甲，前置不满足降非战斗
        add("shadowmagic_certificate", false)  -- 4: 需方尖锏，前置不满足降非战斗
        add("bee_king_certificate", false)     -- 5: 纯战斗直接加伤害
        add("silence_certificate", false)      -- 6: 需本源，累积伤害不可丢
        add("valkyrieMedal", true) -- 7: 伤害+免伤+吸血，最后换出
    end
    local rank = _combat_evict_rank[pf]
    if not rank then return nil end

    -- 前置条件不满足 → 降为非战斗勋章（不返回 rank，PickRemovableContent 走 medal_priority 0~3 优先换出）
    local bathingfire_pf = "bathingfire_certificate"
    local shadowmagic_pf = "shadowmagic_certificate"
    local silence_pf = "silence_certificate"
    if pf == bathingfire_pf then
        if not PlayerUtil:HasTag(ThePlayer, "has_origin_medal") then return nil end
        if not InventoryUtil:HasEquipped(function(item)
            return item and BATHINGFIRE_ARMORS[item.prefab]
        end) then return nil end
    elseif pf == shadowmagic_pf then
        if not InventoryUtil:HasEquipped(function(item)
            -- 方尖锏：shadowlevel 也被暗影魔法勋章自身携带，叠加 weapon 才区分得开
            return ItemUtil:HasTag(item, "shadowlevel") and ItemUtil:HasTag(item, "weapon")
        end) then return nil end
    elseif pf == silence_pf then
        if not ThePlayer or not ThePlayer:HasOriginMedal("mime") then return nil end
    end
    return rank
end

-- 从已佩戴融合箱中挑选可换出勋章：只按 medal_priority 低→高换出；
-- 战斗勋章按攻击链档位（11-19）后于非战斗勋章换出，同级按槽位倒序。
-- 上下文等级高于候选的箱内勋章不可换出（action > event > 无上下文）。
-- occupied: 本轮已占用的槽位；candidate: 待换入勋章的有效 prefab
-- 换出裁决：动作/事件上下文等级（0 < 1 < 2）优先，同级再按 medal_priority / 攻击链档位 / 槽位
-- 返回 item, slot（找不到返回 nil）
local function PickRemovableContent(box, occupied, candidate)
    if not box or not ItemUtil:HasTag(box, "multivariate_certificate") then return nil end
    -- 仅已装备融合箱 classified 已同步，可读取内容实体
    local container = box.replica and box.replica.container
    if not container then return nil end
    -- 客户端预测窗口里 GetItemInSlot 读的是 _itemspreview（预测槽位映射），
    -- 而 RPC.SwapActiveItemWithSlot 作用在服务端真实槽位上；两者不一致会换错牺牲品。
    -- 预测未收敛时不规划，等 classified 刷新后再发起。
    local classified = container.classified
    if classified and (classified._itemspreview ~= nil or classified._busy) then
        amlog:Log("SKIP", "PickRemovableContent 客户端槽位预测未收敛")
        return nil
    end

    local action, event = GetContextSets()
    local cand_level = candidate and GetContextLevel(candidate, action, event) or 0

    local best_item = nil
    local best_slot = nil
    local best_level = math.huge
    local best_priority = math.huge
    ForEachContainerSlot(container, function(slot_item, slot)
        if occupied and occupied[slot] then return end
        if not IsRemovableContent(slot_item) then return end
        local eff = GetEffectivePrefab(slot_item)
        local slot_level = GetContextLevel(eff, action, event)
        -- 上下文等级高于候选 → 不可换出；同级或更低按等级低→高换出
        if slot_level > cand_level then return end
        local combat_rank = GetCombatEvictRank(eff)
        local pri = combat_rank and (10 + combat_rank)
            or medal_priority[eff] or medal_priority[slot_item.prefab] or 0
        -- 上下文等级即换出优先级：无上下文(0) < 环境事件(1) < 当前动作(2)，
        -- 等级必须作为第一排序键，否则无上下文勋章会和动作上下文勋章在 medal_priority 上打平，
        -- 退化为槽号倒序，把当前动作刚换入的联动勋章顶出。
        if slot_level < best_level
            or (slot_level == best_level and (pri < best_priority
                or (pri == best_priority and slot > (best_slot or 0)))) then
            best_level = slot_level
            best_priority = pri
            best_item = slot_item
            best_slot = slot
        end
    end)
    return best_item, best_slot
end

-- =============================================
-- 直换链路：目标勋章取上鼠标 → 换入指定槽位 → 被换出勋章物归原位
-- 不用 WEARMEDAL：满箱时服务端只会把最后一格换掉，做不到"换下指定的那枚"。
-- 这里按预算好的 src→dst 连线逐枚直换，victim 精确可控。
-- =============================================

-- 同一时刻只允许一套三步 RPC 在途：日志显示攻击链+联动会在同帧叠发多批，
-- 两套 RPC 交叉执行会把 victim 留在光标上。这里只做链级串行的布尔门，不按 GUID 打标记。
local _swap_chain_active = false

-- 三步全用裸 RPC：主物品栏端点也直发，绕开 inventory_classified 的 _busy 丢弃门
local function SwapSlotsRaw(src_entity, src_slot, dst_entity, dst_slot, swapMode)
    SendRPCToServer(RPC.TakeActiveItemFromAllOfSlot, src_slot, src_entity)
    if swapMode == "swap" then
        SendRPCToServer(RPC.SwapActiveItemWithSlot, dst_slot, dst_entity)
    else
        SendRPCToServer(RPC.PutAllOfActiveItemInSlot, dst_slot, dst_entity)
    end
    SendRPCToServer(RPC.PutAllOfActiveItemInSlot, src_slot, src_entity)
end

-- 终检残留：统一交官方 ReturnActiveItem 归位（与 sorter.lua 同款）。
-- 不按 GUID 猜测该回 src 还是 dst：victim 回 dst 时若该槽已被目标占据会再交换一次，反而继续卡手。
local function ClearSwapResidue(cursor)
    if cursor == nil then return end
    SendRPCToServer(RPC.ReturnActiveItem)
end

-- 查找容器第一个空槽。occupied: 可选集合，标记本轮已分配的槽位
local function FindEmptySlotInContainer(container_replica, occupied)
    return ForEachContainerSlot(container_replica, function(slot_item, slot)
        if slot_item == nil and not (occupied and occupied[slot]) then
            return slot
        end
    end)
end

-- 单枚直换：目标取上鼠标 → 指定槽 put/swap → 被换出勋章放回目标源槽
local function SwapMedalIntoTargetBox(origin, target, dst_slot, victim)
    if _swap_chain_active then
        return false
    end
    if not InventoryUtil:GetInventory() then
        return false
    end

    local src_replica, src_slot, src_kind = InventoryUtil:FindItemContainer(target)
    if not src_replica or not src_slot then
        return false
    end
    if InventoryUtil:GetActiveItem() ~= nil then
        return false
    end
    local origin_container = origin.replica and origin.replica.container
    if not origin_container then
        return false
    end

    local src_entity = src_kind == "container" and src_replica.inst or nil
    _swap_chain_active = true
    SwapSlotsRaw(src_entity, src_slot, origin_container.inst, dst_slot, victim and "swap" or "put")

    ThePlayer:DoTaskInTime(0.15, function()
        local cursor = InventoryUtil:GetActiveItem()
        ClearSwapResidue(cursor)
        _swap_chain_active = false
    end)
    return true
end

-- 批量直换：plans 为预算好的点对点连线；一次性连发，末尾统一清残留
local function BatchSwapMedalsIntoTargetBox(target, plans)
    if _swap_chain_active then
        amlog:Log("SKIP", "批量直换被在途链挡住 count=%d", #plans)
        return
    end
    if not InventoryUtil:GetInventory() then
        return
    end
    if InventoryUtil:GetActiveItem() ~= nil then
        amlog:Log("SKIP", "批量直换被光标占用挡住 count=%d", #plans)
        return
    end
    local target_container = target.replica and target.replica.container
    if not target_container then
        return
    end

    amlog:Log("SWAP", "批量直换 %d 枚 -> %s", #plans, target.prefab)
    _swap_chain_active = true
    for _, p in ipairs(plans) do
        SwapSlotsRaw(p.src_entity, p.src_slot, target_container.inst, p.dst_slot, p.swapMode)
    end

    ThePlayer:DoTaskInTime(0.15, function()
        local cursor = InventoryUtil:GetActiveItem()
        ClearSwapResidue(cursor)
        _swap_chain_active = false
    end)
end

-- =============================================
-- 把零散攻击勋章直换入佩戴中的融合箱
-- 优先级：action 上下文保护 + medal_priority / 攻击链档位换出
-- 返回 true=已在内/已换入；false=无法换入
local function SwapMedalIntoEquippedBox(prefabs)
    local equipped = GetEquippedMedal()
    if not (equipped and ItemUtil:HasTag(equipped, "multivariate_certificate")) then return false end
    local container = equipped.replica and equipped.replica.container
    if not container then return false end

    local actual = ReadFusionContents(equipped)
    if actual then
        for _, pf in ipairs(prefabs) do
            if actual[pf] then return true end  -- 已在内：就绪
        end
    end

    -- 鼠标占用时不发起新直换（换入中/其它操作进行中）
    if InventoryUtil:GetActiveItem() ~= nil then return false end

    local target = FindMedal(prefabs, true)
    if not target then return false end

    local dst_slot = FindEmptySlotInContainer(container)
    local victim = nil
    if not dst_slot then
        victim, dst_slot = PickRemovableContent(equipped, nil, GetEffectivePrefab(target))
        if not victim or not dst_slot then return false end
    end

    return SwapMedalIntoTargetBox(equipped, target, dst_slot, victim)
end

-- 目标勋章是否已生效：直接佩戴（含印刻还原），或已装在佩戴中的融合箱内（内容级生效）
-- prefabs: 候选 prefab 列表（同组不同档位）
-- equipped: 可选，外部已取到的勋章槽物品，避免重复取槽（该槽有 9 处调用点）
-- 融合箱内容未知时保守返回 false
-- 被 AutoEquipItem 调用，故定义于其前（local function 顺序）
local function IsMedalActive(prefabs, equipped)
    equipped = equipped or GetEquippedMedal()
    if not equipped then return false end
    if ItemUtil:HasTag(equipped, "multivariate_certificate") then
        local contents = ReadFusionContents(equipped)
        if not contents then return false end  -- 内容未知：保守视为未就绪
        for _, pf in ipairs(prefabs) do
            if pf and contents[pf] then return true end
        end
        return false
    end
    return MatchesAny(equipped, prefabs)
end

-- prefab 入参归一：字符串包成单元素数组；其他形态原样返回（nil 由调用方处理）
local function NormalizePrefabs(prefabs)
    if type(prefabs) == "string" then return { prefabs } end
    return prefabs
end

local function AutoEquipItem(prefabs, slot, no_fusion, direct_equip)
    prefabs = NormalizePrefabs(prefabs)
    if not prefabs or #prefabs == 0 then return nil end

    local item
    local equipped = InventoryUtil:GetEquippedItemBySlot(slot)

    if slot == EQUIPSLOTS.MEDAL then
        item = FindMedal(prefabs, no_fusion)
        amlog:Log("LOOKUP", "want=[%s] found=%s", table.concat(prefabs, ","),
            item and (item.prefab .. "#" .. tostring(item.GUID)) or "nil")
        -- FindMedal 已含打开容器（含勋章盒）：盒内勋章可直接佩戴，无需取回背包
        if not item then
            amlog:Log("SKIP", "未找到候选勋章 want=[%s]", table.concat(prefabs, ","))
            return nil
        end
        if IsSameAsEquippedMedal(item) then return true end
        -- 刻印变体不可升级：候选为刻印变体时不替换当前装备——
        -- 同变体已装备（避免两刻印变体互相振荡），或正品已装备且命中列表（正品优于刻印变体）
        if equipped and item.prefab == "copy_blank_certificate" then
            local eq_eff = GetEffectivePrefab(equipped)
            if eq_eff == GetEffectivePrefab(item) then return true end
            if equipped.prefab ~= "copy_blank_certificate" and MatchesAny(equipped, prefabs) then
                return true
            end
        end
        if equipped then
            -- 单枚佩戴硬闸：当前动作 > 环境因素 > 无上下文勋章（候选等级低于已装备则拒绝换下）。
            -- 当前动作永远最高，必要时接受掉血（如顶着过热钓鱼仍切钓鱼勋章）；
            -- 环境上下文勋章只挡无上下文勋章，不挡动作勋章。
            -- 融合箱不在这里整箱拦截，箱内由 PickRemovableContent 的上下文等级逐槽裁决。
            local action_set, event_set = GetContextSets()
            local cand_eff = GetEffectivePrefab(item)
            local eq_eff = GetEffectivePrefab(equipped)
            local cand_lv = GetContextLevel(cand_eff, action_set, event_set)
            local eq_lv = GetContextLevel(eq_eff, action_set, event_set)
            if cand_lv < eq_lv then
                amlog:Log("SKIP", "上下文拦截 cand=%s(%d) < eq=%s(%d)", cand_eff, cand_lv, eq_eff, eq_lv)
                return true
            end
            -- 海上守护：踏水勋章优先级最高。单踏水不可被任何勋章换下（落水）；
            --   融合含踏水不做整箱锁定——融合箱留槽位、箱内其他勋章仍按优先级正常切换（走下方 insert 路径），
            --   仅由 IsRemovableContent 保证箱内踏水不作换出 victim，整体替换由下方 Equip 前守卫拦截。
            if PlayerUtil:IsOnOcean(false) then
                local wants_treadwater = false
                for _, p in ipairs(prefabs) do
                    if p == "treadwater_certificate" then wants_treadwater = true; break end
                end
                if not wants_treadwater and equipped.prefab == "treadwater_certificate" then
                    return true
                end
            end
        end
    else
        if equipped then
            for _, pf in ipairs(prefabs) do
                if equipped.prefab == pf then return true end
            end
        end
        local items = InventoryUtil:GetPlayerInventory(true, false, true)
        if not items then return nil end
        for _, inv_item in pairs(items) do
            for _, pf in ipairs(prefabs) do
                if inv_item.prefab == pf then
                    item = inv_item
                    break
                end
            end
            if item then break end
        end
        if not item then
            return nil
        end
    end

    -- 手部上下文保存：食人花手杖装备前保存当前手持物
    if slot == EQUIPSLOTS.HANDS and item.prefab == "lureplant_rod" then
        InventoryUtil:SaveEquipContext(EQUIPSLOTS.HANDS)
    end

    -- 融合→单勋章：按档位预算 victim 后按指定槽直换，避免顶掉当前有用的勋章
    -- 目标已在箱内 → 已生效，无需重复佩戴
    if slot == EQUIPSLOTS.MEDAL and equipped and ItemUtil:HasTag(equipped, "multivariate_certificate") and not ItemUtil:HasTag(item, "multivariate_certificate") then
        local eff = GetEffectivePrefab(item)
        -- FindItemInFusion 取箱内实体，IsPrefabInFusion 用缓存补布尔结论
        local already_inside = IsMedalActive({ item.prefab, eff }, equipped)
            or FindItemInFusion(equipped, item.prefab) ~= nil
            or IsPrefabInFusion(equipped, item.prefab)
        if not already_inside then
            local container = equipped.replica and equipped.replica.container
            local empty_slot = container and FindEmptySlotInContainer(container)
            if empty_slot then
                amlog:Log("FUSION", "空槽直换 item=%s slot=%s", item.prefab, tostring(empty_slot))
                InventoryUtil:SendEquipAction(ACTIONS.WEARMEDAL, item, "workshop-1909182187")
            elseif direct_equip or InventoryUtil:GetActiveItem() ~= nil then
                -- 鼠标持有物品时，换位链路（SwapMedalIntoTargetBox/BatchSwap）会被自身的
                -- cursor occupied 闸门挡掉（见上方 756/794 行），精确换槽必然失败；故此时
                -- 统一改走 WEARMEDAL 直接佩戴（满箱时顶替同型目标槽），不经过鼠标中转。
                -- 空手仍走下方 PickRemovableContent + SwapMedalIntoTargetBox 的精确连线。
                -- direct_equip 保留为显式强制入口；是否手持物品由这里统一判定，不再逐个 def 标记。
                amlog:Log("FUSION", "满箱直戴 item=%s direct=%s", item.prefab, tostring(direct_equip))
                InventoryUtil:SendEquipAction(ACTIONS.WEARMEDAL, item, "workshop-1909182187")
            else
                local victim, victim_slot = PickRemovableContent(equipped, nil, GetEffectivePrefab(item))
                if victim and victim_slot then
                    amlog:Log("FUSION", "精确换位 item=%s victim=%s slot=%s", item.prefab,
                        victim.prefab, tostring(victim_slot))
                    SwapMedalIntoTargetBox(equipped, item, victim_slot, victim)
                else
                    amlog:Log("SKIP", "融合箱无 victim 可换出 item=%s", item.prefab)
                    return true
                end
            end
        end
        return true
    end

    -- 海上守护：融合箱含踏水时，不可被整体替换为不含踏水的勋章/融合箱（否则踏水下槽→落水）
    --   箱内其他勋章的切换走上方 insert 路径，不受影响
    if slot == EQUIPSLOTS.MEDAL and PlayerUtil:IsOnOcean(false)
        and IsPrefabInFusion(equipped, "treadwater_certificate") then
        local item_keeps_tw = item.prefab == "treadwater_certificate"
            or IsPrefabInFusion(item, "treadwater_certificate")
        if not item_keeps_tw then
            amlog:Log("SKIP", "海上踏水保护：拒绝整体替换 item=%s", item.prefab)
            return true
        end
    end

    amlog:Log("EQUIP", "WEARMEDAL item=%s (want=[%s])", item.prefab, table.concat(prefabs, ","))
    ConfigUtil:AutoEquip("MEDAL", item)
    return true
end

-- 勋章装备（薄封装 AutoEquipItem 到勋章槽）
-- direct_equip=true：显式强制走 WEARMEDAL 直接佩戴（预留入口）。
-- 常规调用无需传：融合箱满箱时是否跳过换位，由 AutoEquipItem 按 GetActiveItem() 统一判定——
-- 手持物品时换位链路必失败，故自动改走直接佩戴；空手仍走精确连线。
local function AutoEquipMedal(prefabs, no_fusion, direct_equip)
    return AutoEquipItem(prefabs, EQUIPSLOTS.MEDAL, no_fusion, direct_equip)
end

-- 食人花手杖（手部装备，独立于勋章槽位；多处动作共用）
local LUREPLANT_ROD = { "lureplant_rod" }
local function AutoEquipLureplantRod()
    return AutoEquipItem(LUREPLANT_ROD, EQUIPSLOTS.HANDS)
end

-- 本源联动前置判定：prefabs 是否可在本源(origin 融合箱)内满足，用于采摘等"本源内含某勋章"类动作的前置显示。
-- 满足：① 本源已佩戴且(目标散装可融合入 或 已在箱内)；② 库存某 origin 融合箱含有目标(可切换佩戴该箱)。
-- 若目标仅存在于非本源融合箱内，无法跨融合装备 → 返回 false（视为不满足前置，不显示动作）。
local function IsOriginSatisfied(prefabs)
    prefabs = NormalizePrefabs(prefabs)
    if not prefabs or #prefabs == 0 then return false end
    local equipped = GetEquippedMedal()
    if equipped and equipped.prefab == "origin_certificate" and ItemUtil:HasTag(equipped, "multivariate_certificate") then
        -- 本源已佩戴：散装目标可融合入；或目标已在箱内
        if FindMedal(prefabs, true) then return true end
        if ReadFusionContents(equipped, prefabs) then return true end
        return false
    end
    -- 本源未佩戴：仅当某 origin 融合箱含有目标（可切换佩戴该箱）才算满足
    local items = InventoryUtil:GetPlayerInventory(true, false, true)
    for _, it in pairs(items) do
        if it.prefab == "origin_certificate" and ItemUtil:HasTag(it, "multivariate_certificate") then
            if ReadFusionContents(it, prefabs) then return true end
        end
    end
    return false
end

-- =============================================
-- 自动勋章 ↔ 快速动作联动：向快速动作模块导出复用接口
-- （动作→勋章组映射、装备/查找勋章），避免两个模块重复维护勋章数据
-- =============================================
-- 导出自动勋章 ↔ 快速动作复用接口（动作→勋章组映射、装备/查找勋章），避免两个模块重复维护勋章数据

-- 动作 → 所需勋章组的全部 prefab（与 BuildActionGroupMap 同源：MEDAL.actions 字段）
-- 普通"动作触发切单勋章"就查这张表：动作要哪枚勋章、戴不戴由 AutoEquipMedal 裁决
local function GetMedalPrefabsForAction(action_id)
    BuildActionGroupMap()
    local groups = ACTION_GROUPTAG_MAP[action_id]
    if not groups then return nil end
    -- GetGroup 已支持 table 入参，按组顺序拼接 prefab
    local prefabs = GetGroup(groups)
    return prefabs ~= nil and #prefabs > 0 and prefabs or nil
end

local automedal_api = {
    AutoEquipMedal = AutoEquipMedal,
    FindMedal = FindMedal,
    GetGroup = GetGroup,
    -- 按"能力标签"派生勋章（如 masterchef/seasoningchef/expertchef）；
    --   与 GetGroup（整组，含不带该标签的基础档）不同，要求动作真能做成就必须用它。
    GetMedalsByPlayerTag = GetMedalsByPlayerTag,
    GetMedalPrefabsForAction = GetMedalPrefabsForAction,
    IsOriginSatisfied = IsOriginSatisfied,
    -- 烹饪上下文：点击锅具时登记，关闭锅具时由 autocook 撤下（只撤 cook 来源）
    SetCookContext = SetCookContext,
    ClearCookContext = ClearCookContext,
}

-- 逮捕勋章目标 prefab 查询表（静态，避免 table.contains + 内联表每次创建新表）
local ARREST_TARGET_PREFABS = { krampus = true, medal_naughty_krampus = true }

-- =============================================
-- 攻击勋章链（缺失顺位继承）
-- 女武神 > 正义(仅终档) > 噬魂 > 蜂王 > 暗影魔法(手持方尖锏) > 浴火(仅本源has_origin_medal) >> 触手 >> 沉默 >> 速度组兜底
-- 逮捕档只对两种坎普斯生效，由 HandleAttackTarget 专门分支换入；通用链只放正义终档
--   - 佩戴融合箱：逐档连续换入（StepAttackTiers 异步链），每档换出优先级最低的非攻击勋章，
--     战斗时把非战斗勋章逐枚换出直至无档可换，本源组合不被打散；
--     无零散候选时该档落下一档；回退直接佩戴成功则终止整链
--   - 未佩戴融合箱：该档存在即装备并终止；不存在（或候选缺失）自动落到下一档
--   - 浴火/沉默：已就绪判定（本源已佩戴+任一晶甲 / 本源含沉默）→ 攻击加成已生效，终止
--   - 多融合箱：仅第 1 档允许匹配融合箱（女武神所在融合箱即攻击勋章），
--     其余档只从零散单勋章补位（不管其他融合箱内候选）
-- =============================================

-- 攻击链档位装备入口：佩戴中融合箱优先直换入箱（保住本源组合），否则直接佩戴
-- 直换连发进行中（~0.15s 链）静默视为本档已处理；0.5s 防抖覆盖连发全程，
-- 并防 GetAttackTarget+HandleAction 双触发竞争（避免叠加多轮直换）
-- 返回 true=该档已就绪/已执行（链终止），false=无候选（落下一档）
local _attack_swap_time = nil

local function EquipAttackMedal(prefabs, no_fusion)
    if _attack_swap_time ~= nil and GetTime() - _attack_swap_time < 0.5 then
        return true
    end
    if IsMedalActive(prefabs) then
        return true
    end
    if SwapMedalIntoEquippedBox(prefabs) then
        _attack_swap_time = GetTime()
        return true
    end
    -- 关键修正：不要在“已佩戴融合勋章”时提前拦住攻击勋章的正常装备流程。
    -- 工具类勋章的通用路径已经验证能正确处理：
    --  1) 单勋章直接装备
    --  2) 已装备融合勋章内存在目标勋章时直接装备所在融合勋章
    --  3) 未在箱内时，走 AutoEquipMedal -> WEARMEDAL 直接放入或顶替
    -- 这条分支必须和工具类一致，不能在融合箱场景下强行 return false。
    local ok = AutoEquipMedal(prefabs, no_fusion)
    return ok and true or false
end

-- 攻击链连续换入（佩戴融合箱时）：逐档把攻击勋章换入箱内，每档换出优先级最低的非攻击勋章，
-- 战斗时把非战斗勋章逐枚换出直至无档可换；档位已就绪则跳过继续（把剩余非战斗勋章也换出去）
-- tiers 项：{ prefabs=..., no_fusion=..., skip=跳过判定（真则落下一档）, stop=被动就绪判定（真则终止整链） }
local _attack_chain_running = false

-- 战斗时把非战斗勋章逐枚换出直至无档可换；档位已就绪则跳过继续（把剩余非战斗勋章也换出去）
-- 逐档模拟 stop/skip/ready，分配空槽/换出目标后逐枚直换。
local function StepAttackTiers(tiers)
    if _swap_chain_active then
        amlog:Log("SKIP", "StepAttackTiers 在途链挡住 tiers=%d", #tiers)
        _attack_chain_running = false
        return
    end
    local equipped = GetEquippedMedal()
    if not (equipped and ItemUtil:HasTag(equipped, "multivariate_certificate")) then
        amlog:Log("SKIP", "StepAttackTiers 无融合箱 equipped=%s", equipped and equipped.prefab or "-")
        _attack_chain_running = false
        return
    end
    local container = equipped.replica and equipped.replica.container
    if not container then
        amlog:Log("SKIP", "StepAttackTiers 无 container")
        _attack_chain_running = false
        return
    end
    local contents = ReadFusionContents(equipped)
    local content_list = {}
    if contents then
        for pf in pairs(contents) do content_list[#content_list + 1] = pf end
        table.sort(content_list)
    end
    local action_ctx, event_ctx = GetContextSets()
    local slot_list = {}
    ForEachContainerSlot(container, function(slot_item, slot)
        local eff = GetEffectivePrefab(slot_item)
        slot_list[#slot_list + 1] = string.format("%d=%s(L%d)", slot,
            slot_item and slot_item.prefab or "-", GetContextLevel(eff, action_ctx, event_ctx))
    end)
    local cursor = InventoryUtil:GetActiveItem()
    amlog:Log("STEP", "箱内=[%s] 槽位=[%s] 光标=%s", table.concat(content_list, ","),
        table.concat(slot_list, ","), cursor and cursor.prefab or "-")
    local occupied = {}
    local plans = {}

    for _, t in ipairs(tiers) do
        if t.stop then
            if t.stop() then break end
        elseif t.skip and t.skip() then
            -- 跳过本档
        elseif IsMedalActive(t.prefabs) then
            amlog:Log("STEP", "已就绪 tier=[%s]", table.concat(t.prefabs, ","))
        else
            local target = FindMedal(t.prefabs, t.no_fusion)
            if not target then
                amlog:Log("STEP", "无候选 tier=[%s] no_fusion=%s", table.concat(t.prefabs, ","), tostring(t.no_fusion == true))
            else
                local src_replica, src_slot, src_kind = InventoryUtil:FindItemContainer(target)
                if not (src_replica and src_slot) then
                    amlog:Log("STEP", "无源槽 cand=%s", target.prefab)
                elseif src_kind == "container" and src_replica == container then
                    -- 候选已在被换入的佩戴箱内：src == dst 的 swap RPC 只会让箱内两枚
                    -- 勋章互换槽位，下一轮再换回来形成震荡（刻印体尤其稳定复现）。
                    amlog:Log("STEP", "跳过箱内在位 cand=%s", target.prefab)
                else
                    local dst_slot = FindEmptySlotInContainer(container, occupied)
                    local victim = nil
                    if not dst_slot then
                        victim, dst_slot = PickRemovableContent(equipped, occupied, GetEffectivePrefab(target))
                    end
                    if not dst_slot then
                        amlog:Log("STEP", "无槽位可换 cand=%s", target.prefab)
                    else
                        local src_entity = src_kind == "container" and src_replica.inst or nil
                        plans[#plans + 1] = { src_entity = src_entity, src_slot = src_slot, dst_slot = dst_slot, swapMode = victim and "swap" or "put", item = target }
                        occupied[dst_slot] = true
                        amlog:Log("STEP", "plan %s -> slot=%s mode=%s victim=%s", target.prefab,
                            tostring(dst_slot), victim and "swap" or "put", victim and victim.prefab or "-")
                    end
                end
            end
        end
    end

    _attack_chain_running = false
    amlog:Log("STEP", "plans=%d", #plans)
    if #plans == 0 then return end
    _attack_swap_time = GetTime()
    BatchSwapMedalsIntoTargetBox(equipped, plans)
end

local function StartAttackTierChain(tiers)
    if _attack_chain_running then return end
    if _attack_swap_time ~= nil and GetTime() - _attack_swap_time < 0.1 then return end
    _attack_chain_running = true
    StepAttackTiers(tiers)
end

-- 联动换入：先读当前已佩戴融合勋章的内容，只对缺失项发起换入。
-- 联动全都没有 → 插全部；缺一个或多个 → 只补缺失项；全部已在内 → 不补。
-- origin_only=true 时仅本源融合箱生效（has_origin_medal 守卫），无本源直接返回。
-- has_origin_medal 只有 origin_certificate 的 onequipfn 会加（multivariate_certificate.lua:82），
-- 普通融合箱加了也没有；它也是源模组 HasOriginMedal 的前提（medal_hook.lua:871）
local function EquipCombo(prefabs, with_harvest, origin_only)
    if origin_only and not PlayerUtil:HasTag(ThePlayer, "has_origin_medal") then return end

    -- 过滤 nil（终档键可能拿不到对应 prefab）
    local list = {}
    for _, pf in ipairs(prefabs or {}) do
        if pf ~= nil then list[#list + 1] = pf end
    end
    if with_harvest then list[#list + 1] = "harvest_certificate" end
    if #list == 0 then return end

    -- 源头：读已佩戴融合勋章的实际内容，算出真正缺失的项
    local equipped = GetEquippedMedal()
    local contents = equipped and ItemUtil:HasTag(equipped, "multivariate_certificate")
        and ReadFusionContents(equipped) or nil
    local have_list, missing = {}, {}
    for _, pf in ipairs(list) do
        if contents and contents[pf] then
            have_list[#have_list + 1] = pf
        else
            missing[#missing + 1] = pf
        end
    end
    amlog:Log("COMBO", "want=[%s] have=[%s] missing=[%s] origin_only=%s has_origin=%s chain=%s cursor=%s",
        table.concat(list, ","), table.concat(have_list, ","), table.concat(missing, ","),
        tostring(origin_only == true), tostring(PlayerUtil:HasTag(ThePlayer, "has_origin_medal")),
        tostring(_swap_chain_active),
        InventoryUtil:GetActiveItem() and InventoryUtil:GetActiveItem().prefab or "-")
    -- 全部已在已佩戴融合勋章内：不补
    if #missing == 0 then return end

    local tiers = {}
    for _, pf in ipairs(missing) do
        tiers[#tiers + 1] = { prefabs = { pf }, no_fusion = true }
    end
    -- 联动目标由 thorny/devour 等动作上下文登记为动作级保护，换出由两套上下文裁决
    StepAttackTiers(tiers)
end

-- 佩戴融合箱时把巧手换入箱内（箱内已有则跳过），使制作/建造吃到巧手加成。
-- 配方前置勋章由 _HandleCraftRecipe 登记为 craft 动作上下文保护，不在此传硬保护集。
local function AutoEquipHandyCraftMedal(recipe)
    local equipped = GetEquippedMedal()

    -- 融合箱已装备：换入箱内而非整箱替换（已在内则不重复）
    if equipped and ItemUtil:HasTag(equipped, "multivariate_certificate") then
        local contents = ReadFusionContents(equipped)
        if contents and (contents["handy_certificate"] or contents["handy_test_certificate"]) then return true end
        -- 完全体优先、只有考验档时换考验；只选一枚，避免两档都塞进箱内
        local target = FindMedal({ "handy_certificate", "handy_test_certificate" }, true)
        local prefab = target and GetEffectivePrefab(target)
        if prefab then
            EquipCombo({ prefab })
        end
        return true
    end

    -- 无 builder_tag 的配方：完全体加速优先，只有考验档时切上去练级（FindMedal 按 medal_priority 选）。
    return AutoEquipMedal({ "handy_certificate", "handy_test_certificate" })
end

automedal_api.EquipCombo = EquipCombo
ConfigUtil:SetAutoMedalAPI(automedal_api)

-- 攻击链档位单一权威表：融合路径(StartAttackTierChain)与非融合(单勋章)路径共用
-- 顺序即优先级：女武神 > 正义 > 噬魂 > 蜂王 > 暗影魔法(持方尖锏) > 浴火(本源+晶甲) > 触手 > 沉默 > 速度兜底
-- 正义档只放终档 justice_certificate（动物掉蓝图、勋章 Boss 控制抵抗）；
-- 逮捕 arrest_certificate 只对两种坎普斯生效，由 HandleAttackTarget 专门分支换入，不进通用链
--   skip：满足则落下一档；stop：满足则终止整链（被动就绪）
--   fusion_only：仅佩戴融合箱时参与（非融合单勋章路径跳过，保留原行为：浴火/沉默不主动装备）
local ATTACK_TIERS = {
    { prefabs = GetGroup("valkyrieMedal") },
    { prefabs = { "justice_certificate" }, no_fusion = true },
    { prefabs = GetGroup("devoursoulMedal"), no_fusion = true },
    { prefabs = { "bee_king_certificate" }, no_fusion = true },
    -- 暗影魔法勋章（手持方尖锏时佩戴，含皮肤）
    { prefabs = { "shadowmagic_certificate" }, no_fusion = true,
        skip = function()
            return not InventoryUtil:HasEquipped(function(i)
                return ItemUtil:HasTag(i, "shadowlevel") and ItemUtil:HasTag(i, "weapon")
            end)
        end },
    -- 浴火：仅装备本源(has_origin_medal) + 穿晶甲时纳入战斗序列（仅融合箱路径）
    { prefabs = { "bathingfire_certificate" }, no_fusion = true, fusion_only = true,
        skip = function()
            if not PlayerUtil:HasTag(ThePlayer, "has_origin_medal") then return true end
            return not InventoryUtil:HasEquipped(function(i)
                return i and BATHINGFIRE_ARMORS[i.prefab]
            end)
        end },
    -- 触手勋章（仅按优先级，无目标过滤）
    { prefabs = { "tentacle_certificate" }, no_fusion = true },
    -- 沉默：需本源前置，主动换入以累积伤害（不满足跳过，避免非本源无效换入）（仅融合箱路径）
    { prefabs = { "silence_certificate" }, no_fusion = true, fusion_only = true,
        skip = function() return not ThePlayer:HasOriginMedal("mime") end },
    -- 浴火已就绪判定：仅本源含浴火 + 穿晶甲 → 终止（仅融合箱路径）
    { fusion_only = true,
        stop = function()
            if PlayerUtil:HasTag(ThePlayer, "has_origin_medal") and ThePlayer:HasOriginMedal("has_bathfire_medal") then
                return InventoryUtil:HasEquipped(function(i)
                    return i and BATHINGFIRE_ARMORS[i.prefab]
                end)
            end
            return false
        end },
    -- 沉默：本源含沉默 → 伤害累积已生效，终止（不切任何勋章）
    { prefabs = { "silence_certificate" }, no_fusion = true,
        stop = function() return ThePlayer:HasOriginMedal("mime") or false end },
    -- 速度组兜底
    { prefabs = GetGroup("speedMedal"), no_fusion = true },
}

-- 小融合箱（<=3 格）攻击链上限：只取优先级最高的前 3 档。
-- 档位多于槽位时，后档会以攻击上下文同级换出前档，下一轮前档又换回来，形成无限轮转；
-- 截断后一轮内即可填满前三档并稳定收敛（不影响 EquipCombo 的联动换入）。
local SMALL_BOX_ATTACK_TIER_LIMIT = 3

local function HandleAttackChain(target, medal_slot)
    local equipped = GetEquippedMedal()
    if equipped and ItemUtil:HasTag(equipped, "multivariate_certificate") then
        local container = equipped.replica and equipped.replica.container
        local slots = container and InventoryUtil:GetSlotCount(container) or 0
        if slots > 0 and slots <= SMALL_BOX_ATTACK_TIER_LIMIT then
            local tiers = {}
            for i = 1, math.min(SMALL_BOX_ATTACK_TIER_LIMIT, #ATTACK_TIERS) do
                tiers[i] = ATTACK_TIERS[i]
            end
            StartAttackTierChain(tiers)
        else
            StartAttackTierChain(ATTACK_TIERS)
        end
        return
    end
    -- 非融合（单勋章）路径：逐档装备，跳融合专属档(fusion_only)以保留原行为
    for _, t in ipairs(ATTACK_TIERS) do
        if not t.fusion_only then
            if t.stop and t.stop() then return end
            if not (t.skip and t.skip()) then
                if EquipAttackMedal(t.prefabs, t.no_fusion) then return end
            end
        end
    end
end

-- 根据攻击目标自动切换勋章（共享逻辑：HandleAction + GetAttackTarget 共用）
local function HandleAttackTarget(target, medal_slot)
    if not target or not target:IsValid() then return end
    -- 攻击来源：独立登记，与其它来源并存；攻击结束即自动失效
    SetActionSource("attack", GetAttackPrefabList(), function()
        return PlayerUtil:IsAttackingState() or ActionUtil:GetLastActionId() == "ATTACK"
    end)
    if ARREST_TARGET_PREFABS[target.prefab] then
        -- 单勋章情况下打两种坎普斯只装备逮捕/正义（获取掉落物）：
        -- 佩戴融合勋章时不整体切换（箱内逮捕/正义击杀时经勋章模组自动生效），
        -- 查找也排除融合勋章（不因坎普斯把整个融合箱拖出来装备）
        local equipped = GetEquippedMedal()
        if equipped and ItemUtil:HasTag(equipped, "multivariate_certificate") then
            -- 佩戴融合箱：不整体切换（箱内正义击杀时经勋章模组自动生效），
            -- 箱内缺正义时把零散正义换入箱内
            EquipAttackMedal(GetGroup("justiceMedal"), true)
        else
            AutoEquipMedal(GetGroup("justiceMedal"), true)
        end
    else
        HandleAttackChain(target, medal_slot)
    end
end

-- 可采集目标判定（排除动物/昆虫避免捕虫网冲突）
local function IsHarvestableTarget(target)
    return target
        and not (target:HasTag("animal") or target:HasTag("insect"))
        and (target:HasTag("pickable") or target:HasTag("crop")
            or target:HasTags({"structure", "_container", "stewer"})
            or target.prefab == "waterplant" or target.prefab == "lureplant")
end

-- =============================================
-- 本源联动（采摘 / 吞噬）
-- 有融合箱 → EquipCombo 把组合换入箱内（本源下植物开月树/巨石枝、丰收开吞噬）；
-- 无箱 → 联动不成立，由调用方按当前动作单戴（法杖只戴丰收，植物在无本源时对它零贡献）。
-- 触发点：MEDALSTAFFDEVOUR / CASTSPELL 规则、quickactions 的物品栏前置与组合装备。
-- =============================================

-- [采]丰收 - PICK动作
local function HandlePickAction(buffaction)
    local target = buffaction and buffaction.target
    if not target then
        return
    end

    if target:HasTag("farm_plant_killjoy") then
        return
    end

    -- 食人花手杖：手部装备，独立于勋章槽位，与勋章联动并行，不参与二选一
    if IsHarvestableTarget(target) or target:HasTag("thorny") or target:HasTag("farm_plant") then
        AutoEquipLureplantRod()
    end

    -- 带刺植物（仙人掌、玫瑰等）：手杖(手部)与勋章(勋章槽)并行切换。
    -- 有融合箱走联动：虫木(bramble_resistant 免伤)+丰收(medal_fastpicker 快采)一起换入箱内；
    -- 无融合箱时勋章槽只能戴一枚，优先虫木免伤，无虫木才退而求其次切丰收快采
    if target:HasTag("thorny") then
        local transplant = GetGroup("plantMedal.final")[1]
        local equipped_medal = GetEquippedMedal()
        local action_medals = {}
        if equipped_medal and ItemUtil:HasTag(equipped_medal, "multivariate_certificate") then
            action_medals = { transplant, "harvest_certificate" }
        elseif transplant and FindMedal({transplant}) then
            action_medals = { transplant }
        elseif FindMedal({"harvest_certificate"}) then
            action_medals = { "harvest_certificate" }
        end
        -- 联动也算工作：先于 EquipCombo 登记动作上下文，且规划时就要生效
        -- （HandleAction 在 DoAction 之前，此时尚未进入 doing/busy，需与 attack 一样认 last_action_id）。
        -- 这样换出选择按上下文等级把联动勋章排在无上下文勋章之后。
        SetActionSource("thorny", action_medals, function()
            return PlayerUtil:IsShortActionState() or ActionUtil:GetLastActionId() == "PICK"
        end)
        if equipped_medal and ItemUtil:HasTag(equipped_medal, "multivariate_certificate") then
            EquipCombo(action_medals)
        elseif transplant and FindMedal({transplant}) then
            AutoEquipMedal(transplant)
        elseif FindMedal({"harvest_certificate"}) then
            AutoEquipMedal("harvest_certificate")
        end
        return
    end

    -- 巨型作物：优先切虫木勋章吃耐久升级；没有虫木但库存能扫到植物勋章才放行丰收快采
    if target:HasTag("farm_plant")
        and target.AnimState
        and target.AnimState:IsCurrentAnimation("crop_oversized") then
        if AutoEquipMedal({ "plant_certificate" }) then
            return
        end
        local plant_prefabs = GetGroup("plantMedal")
        if not (IsMedalActive(plant_prefabs) or FindMedal(plant_prefabs) ~= nil) then
            return
        end
    end

    -- 普通采摘 → 丰收勋章
    if FindMedal({"harvest_certificate"}) then
        AutoEquipMedal("harvest_certificate")
    end
end

-- [采]丰收 / [沃利]烹饪 - HARVEST动作
local function HandleHarvestAction(buffaction)
    local target = buffaction and buffaction.target
    if not target then return end

    -- 食人花手杖：手部装备，独立于勋章槽位
    AutoEquipLureplantRod()

    -- [沃利]烹饪建筑收获：一次性采集动作（不用打开锅），已有终档主厨则无需练级，
    -- 切丰收快收；否则切主厨勋章组——源模组 Harvest 钩子按 grouptag="chefMedal"
    -- 查当前佩戴的勋章（含融合箱内）再触发 HarvestFoodFn 记录料理/消耗耐久。
    if target:HasTags({"structure", "_container", "stewer"}) then
        local final_chef = GetGroup("chefMedal.final")[1]
        local medals = final_chef and (IsMedalActive({ final_chef }) or FindMedal({ final_chef }))
            and { "harvest_certificate" } or GetGroup("chefMedal")
        -- 一次性采集：登记带状态 check 的动作上下文（动作期间权重顶掉速度，结束即取消），
        -- 新来源登记会清掉上一次 COOK 的 cook 来源（保留 walkto），不会挡住切丰收。
        SetActionSource("work", medals, function()
            return PlayerUtil:IsWorkingState() or PlayerUtil:IsShortActionState()
        end)
        AutoEquipMedal(medals)
        return
    end

    -- [沃姆伍德]水上植物 → 植物勋章（官方自带 waterplant 标签，见 prefabs/waterplant.lua:384）
    if target:HasTag("waterplant") then
        AutoEquipMedal(GetGroup("plantMedal"))
        return
    end

end

-- =============================================
-- 主初始化
-- =============================================

local IsMasterSim = false

-- 同一次制作会被两条钩子各调一次（客机）：
--   ① builder_replica:MakeRecipeFromMenu/AtPoint —— 点击时同步
--   ② SendRPCToServer 里的 MakeRecipe* —— 随后 RemoteMakeRecipe* 真正发 RPC 时
-- 两条都保留（② 兜住模组直接发 RPC 的路径），但同一次制作只处理一次：
-- 两批 swap 都基于"尚未回传"的同一份箱内容快照各自预算受害者，
-- 第二批会把第一批刚换入的巧手当成牺牲品顶出去，制作时箱内反而没有巧手。
local CRAFT_HANDLE_DEDUPE = 0.5
local _craft_handled_name = nil
local _craft_handled_time = 0

local function _HandleCraftRecipe(recipe)
    local recipe_name = recipe and recipe.name
    local now = GetTime()
    if recipe_name ~= nil
        and recipe_name == _craft_handled_name
        and now - _craft_handled_time < CRAFT_HANDLE_DEDUPE then
        return
    end
    _craft_handled_name, _craft_handled_time = recipe_name, now

    local builder_tag = recipe and recipe.builder_tag
    local prefabs = builder_tag and GetMedalsByPlayerTag(builder_tag) or nil
    local equipped = GetEquippedMedal()
    -- 本人自带 tag：不需要前置勋章解锁，直接切巧手加速/考验练级
    local inherent_tag = builder_tag and ThePlayer and PlayerUtil:HasInherentTag(builder_tag) or false

    if builder_tag and prefabs and not inherent_tag then
        -- 配方前置勋章登记为动作上下文，靠上下文等级保护（不设硬保护集），
        -- 避免"补巧手把刚换入的前置勋章顶出箱子"→ 标签丢失、制作失败。
        SetActionSource("craft", prefabs)
        -- 单勋章直接换 / 融合箱内插章。
        if not (equipped ~= nil and PlayerUtil:HasBuilderTagFromMedal(builder_tag, equipped)) then
            AutoEquipMedal(prefabs)
            equipped = GetEquippedMedal()
        end
        -- 融合箱：前置勋章与巧手共存；单勋章槽位只有一个，前置优先，不再切巧手。
        if equipped and ItemUtil:HasTag(equipped, "multivariate_certificate") then
            AutoEquipHandyCraftMedal(recipe)
        end
    else
        -- 无 builder_tag / 本人自带 tag：切巧手加速或考验练级
        AutoEquipHandyCraftMedal(recipe)
    end
end

local function _ApplyBuilderRecipeHooks(br)
    local old_menu = br.MakeRecipeFromMenu
    local old_point = br.MakeRecipeAtPoint
    br.MakeRecipeFromMenu = function(self, recipe, skin)
        _HandleCraftRecipe(recipe)
        return old_menu(self, recipe, skin)
    end
    br.MakeRecipeAtPoint = function(self, recipe, pt, rot, skin)
        _HandleCraftRecipe(recipe)
        return old_point(self, recipe, pt, rot, skin)
    end
end

-- 便携厨具（烹饪锅/香料站/研磨器）规则生成：RUMMAGE/STORE/OPEN_CRAFTING 同构
-- 便携厨具打开/存入要求 doer:HasTag("masterchef")(CanOpenCharacterSpecificContainer)，
-- 故按该标签派生勋章集合（仅大厨/主厨），不能用整组 GetGroup("chefMedal")
-- （整组含不带 masterchef 的 test 档 cook_certificate，戴上照样打不开）。
-- 常规烹饪锅(cookpot)只带 stewer 不含 mastercookware，打开不要求 masterchef，可用整组 GetGroup("chefMedal")（含 test 档）。
-- 已部署物带 mastercookware/stewer；物品形态靠 restrictedtag="masterchef"（仅 OPEN_CRAFTING）
local function MasterChefCookwareRule(use_invobject, check_deploy_tag)
    return function(b)
        local t = b.target or (use_invobject and b.invobject)
        if t == nil then return end
        local medals
        if t:HasTag("mastercookware") then
            medals = GetMedalsByPlayerTag("masterchef")
        elseif t:HasTag("stewer") then
            medals = GetGroup("chefMedal")
        elseif check_deploy_tag and ItemUtil:IsDeployRestrictedTo(t, "masterchef") then
            medals = GetMedalsByPlayerTag("masterchef")
        end
        if medals == nil then return end
        -- 打开便携厨具同属烹饪上下文：先登记 cook 来源（持续到关锅）再装备，
        -- 避免旧工作动作来源的硬闸挡住切主厨；期间主厨/丰收受动作级保护。
        SetCookContext()
        AutoEquipMedal(medals)
    end
end

-- 吞噬系法杖规则生成：MEDALSTAFFDEVOUR(喂食补充) 与 CASTSPELL(范围施法) 同一套逻辑。
-- 三条路各行其道：
--   · 戴着本源箱 → 走本源联动，植物+丰收一起换入箱内（植物开月树/巨石枝，丰收开吞噬）；
--   · 目标是带刺植物(thorny)或水上植物(waterplant)且佩戴了融合箱 → 植物+丰收联动（无需本源）；
--   · 否则 → 没有联动效果，走普通"动作→勋章"单勋章逻辑（只切丰收）。
local function DevourStaffRule()
    return function(b)
        local staff = b and (b.invobject or InventoryUtil:GetActiveItem())
        if staff == nil or staff.HasTag == nil or not staff:HasTag("medal_eatfood") then return end
        local equipped = GetEquippedMedal()
        local target = b and b.target
        local cursor = InventoryUtil:GetActiveItem()
        amlog:Log("DEVOUR", "action=%s staff=%s cursor=%s target=%s thorny=%s waterplant=%s equipped=%s fusion=%s",
            tostring(b and b.action and b.action.id), staff.prefab, cursor and cursor.prefab or "-",
            target and target.prefab or "-", tostring(target ~= nil and target:HasTag("thorny")),
            tostring(target ~= nil and target:HasTag("waterplant")),
            equipped and equipped.prefab or "-", tostring(ItemUtil:HasTag(equipped, "multivariate_certificate")))
        local origin = equipped ~= nil and equipped.prefab == "origin_certificate"
        local combo = origin or (target ~= nil and (target:HasTag("thorny") or target:HasTag("waterplant"))
            and ItemUtil:HasTag(equipped, "multivariate_certificate"))
        if combo then
            -- 吞噬联动是植物+丰收两枚高优先级：先登记动作上下文再规划换入，
            -- 否则满箱时这两枚都是 L0，会与无上下文勋章打平、退化为槽号倒序互顶。
            local combo_medals = { GetGroup("plantMedal.final")[1], "harvest_certificate" }
            SetActionSource("devour", combo_medals, function()
                local action_id = ActionUtil:GetLastActionId()
                return PlayerUtil:IsShortActionState()
                    or action_id == "MEDALSTAFFDEVOUR" or action_id == "CASTSPELL"
            end)
            EquipCombo(combo_medals, nil, origin)
        else
            local prefabs = GetMedalPrefabsForAction("MEDALSTAFFDEVOUR")
            if prefabs then AutoEquipMedal(prefabs) end
        end
    end
end

-- 统一动作→勋章规则表：键为 action_id，每项为一组 rule(buffaction, slot) 依次执行。
-- 只按"动作"分派（不按目标）：打开走主厨、清理走矿工，天然不冲突。
local MEDAL_ACTION_RULES = {
    -- 强制冷却：降温要求 expertchef，只能戴真正赋予该标签的勋章。
    -- 上面的 grouptag 默认分支走 GetGroup("chefMedal")（按档位选最高档），
    -- 而 test 档 cook_certificate 没有 expertchef（无降温能力），戴上会被服务端拒绝 → 这里覆盖。
    MAKECOOLDOWN = {
        function(b)
            AutoEquipMedal(GetMedalsByPlayerTag("expertchef"))
        end,
    },
    CHEFFLAVOUR = {
        function(b)
            local final_chef = GetGroup("chefMedal.final")[1]
            if final_chef then AutoEquipMedal({final_chef}) end
        end,
    },
    -- 塞种子进活木：服务端要求 has_transplant_medal，只有终档移植勋章具备。
    -- 与 quickactions 的 PUT_IN_THE_SEEDS def（group={transplant_certificate}）口径统一：
    -- 只认终档，不认基础档 plant_certificate。声明本规则后跳过下方 grouptag 整组分支
    -- （MEDAL.plantMedal.actions 含 PUT_IN_THE_SEEDS，整组会误戴初级虫木勋章）。
    PUT_IN_THE_SEEDS = {
        function(b)
            local final_plant = GetGroup("plantMedal.final")[1]
            if final_plant then AutoEquipMedal({final_plant}) end
        end,
    },
    -- 研磨：要求 seasoningchef，只能戴真正赋予该标签的勋章（final 主厨）。
    -- 上面的 grouptag 默认分支走 GetGroup("chefMedal")（按档位选最高档），
    --   仍可能不是带 seasoningchef 的那一枚 → 这里按能力覆盖。
    --   手持物对物品栏/已部署研磨器都会走到本动作，两条路径共用这一规则。
    MEDAL_GRINDING = {
        function(b)
            -- 必须判空：AutoEquipMedal(nil) 会在 AutoEquipItem 的 #prefabs 处报错。
            -- 没有 seasoningchef 来源（只有烹饪档）时保持不动，不再切到无能力的勋章。
            local prefabs = GetMedalsByPlayerTag("seasoningchef")
            if prefabs then AutoEquipMedal(prefabs) end
        end,
    },
    PICK = { function(b, s) HandlePickAction(b) end },
    HARVEST = { function(b, s) HandleHarvestAction(b) end },
    TAKEITEM = {
        function(b, s)
            if b.target and b.target.prefab == "lureplant" then
                AutoEquipLureplantRod()
            end
        end,
        function(b)
            local t = b.target
            if t and (t:HasTag("inventoryitemholder_take")
                    or t:HasTag("takeshelfitem")
                    or (t.components ~= nil and t.components.shelf ~= nil)) then
                AutoEquipMedal({"harvest_certificate"})
            end
        end,
    },
    MEDALSTAFFDEVOUR = { DevourStaffRule() },
    CASTSPELL = { DevourStaffRule() },
    -- 灵魂跳跃：无 invobject 的 BLINK 是沃拓克斯/噬魂勋章的跳跃，先切噬魂勋章组。
    -- 勋章模组用 switch=true 原地改官方 ACTIONS.BLINK 的字段，code/mod_name 都还是官方的，
    -- 实测 RPC code=25 mod=nil → id=BLINK，走的就是这条规则。
    -- 这是唯一预切点：不要在执行跳跃的 ExecuteLeap 里再切一次，两处 AutoEquipMedal
    -- 之间保存/恢复装备上下文会导致主厨与噬魂交替。
    BLINK = {
        function(b)
            if b.invobject ~= nil then return end
            -- 沃托克斯有灵魂时靠官方灵魂跳跃直跳，不切噬魂勋章：
            -- 同帧装备 RPC 会让服务端 DoAction 因 busy 丢弃 BLINK，导致中键不跳。
            if PlayerUtil:HasTag(ThePlayer, "soulstealer")
                and InventoryUtil:Has("wortox_soul", 1, false) then return end
            local prefabs = GetMedalsByPlayerTag("medal_blinker")
            if prefabs then AutoEquipMedal(prefabs) end
        end,
    },
    ATTACK = { function(b, s) HandleAttackTarget(b.target, s) end },
    PLAY = {
        function(b)
            if b.invobject and b.invobject:HasTag("bell") then
                AutoEquipMedal("naughty_certificate")
            end
        end,
    },
    TOUCHWISDOMTEST = {
        function(b)
            if b.invobject and b.invobject.prefab == "wisdom_test_certificate" then
                local hand = InventoryUtil:GetEquippedItem(EQUIPSLOTS.HANDS)
                if hand and hand.prefab == "xinhua_dictionary" then return end
                for _, item in pairs(InventoryUtil:GetInventoryItems()) do
                    if item.prefab == "xinhua_dictionary" then
                        ACTIONS.EQUIP.fn({ doer = ThePlayer, invobject = item })
                        break
                    end
                end
            end
        end,
    },
    DIG = {
        function(b)
            local t = b.target
            if t and t:HasTag("stump") then AutoEquipMedal(GetGroup("chopMedal")) end
        end,
    },
    DEPLOY = {
        function(b)
            -- Winona 工程物：官方给可部署物设的 deployable.restrictedtag="handyperson"
            -- 走 IsDeployRestrictedTo：deployrestrictedtag 是 net_hash，读出来是数字哈希
            if ItemUtil:IsDeployRestrictedTo(b.invobject, "handyperson") then
                local hc = GetGroup("handyMedal.final")[1]
                if hc then AutoEquipMedal({hc}) end
            end
        end,
        function(b)
            local inv = b.invobject
            if inv and inv:HasTag("deployedfarmplant") then
                AutoEquipMedal(GetGroup("plantMedal"))
            end
        end,
        function(b)
            -- 便携厨具部署要求 doer:HasTag("masterchef")，故按该标签派生勋章集合
            -- （仅大厨/主厨），不能用整组 GetGroup("chefMedal")（含不带 masterchef 的 test 档）
            if ItemUtil:IsDeployRestrictedTo(b.invobject, "masterchef") then
                AutoEquipMedal(GetMedalsByPlayerTag("masterchef"))
            end
        end,
    },
    -- 打开/存入便携厨具：RUMMAGE(开容器) 与 STORE(放入容器) 都会走 CanOpenCharacterSpecificContainer。
    -- 便携厨具同时带 mastercookware 与 stewer（portablecookpot/portablespicer/portableblender）。
    -- 二者是"打开/存入"动作，与清理(MINE/REMOVELUNARBUILDUP)无关，不会和 minerMedal 互切。
    RUMMAGE = { MasterChefCookwareRule(true, false) },
    STORE = { MasterChefCookwareRule(false, false) },
    OPEN_CRAFTING = { MasterChefCookwareRule(false, true) },
}

local function HandleAction(buffaction)
    if not ActionUtil:IsValidBufferedAction(buffaction) then
        return
    end
    -- 快速动作（medal_prefabs + modaction）已由 quickactions.lua 的 MedalSceneUse
    -- 负责勋章切换，此处跳过避免重复触发 SwapMedalIntoTargetBox
    if ActionUtil:IsQuickAction(buffaction) then
        return
    end
    local action_id = ActionUtil:GetActionId(buffaction)
    amlog:Log("ACTION", "id=%s target=%s inv=%s", tostring(action_id),
        buffaction.target and buffaction.target.prefab or "-",
        buffaction.invobject and buffaction.invobject.prefab or "-")

    if not ActionUtil:ShouldProcessAction(action_id) then
        return
    end

    -- 1. grouptag 驱动（MEDAL.actions 构建，巧手动作也在 handyMedal.actions 里）
    --    **与规则表互斥**：规则表按能力精确指定勋章（如研磨要 seasoningchef／冷却要 expertchef），
    --    grouptag 分支则装备整组最优勋章。二者目标不同，串行会互相覆盖，
    --    故规则表里有声明的动作直接跳过 grouptag 分支，只走它自己的能力规则。
    local grouptags = (MEDAL_ACTION_RULES[action_id] == nil) and ACTION_GROUPTAG_MAP[action_id] or nil
    if grouptags then
        local work_medals = {}
        local to_equip = {}
        local function register_work(medals)
            if not medals then return end
            for _, pf in ipairs(medals) do
                work_medals[#work_medals + 1] = pf
            end
        end
        local function queue(medals)
            if not medals then return end
            for _, pf in ipairs(medals) do
                to_equip[#to_equip + 1] = pf
            end
        end
        for _, grouptag in ipairs(grouptags) do
            if grouptag == "chefMedal" then
                -- 烹饪动作：登记 cook 来源，持续到关闭锅具才撤（与 work/walkto/环境并存）
                SetCookContext()
                queue(GetGroup(grouptag))
            elseif grouptag == "plantMedal" then
                if buffaction.invobject or action_id == "GRAFTING_TREE" then
                    register_work(GetGroup(grouptag))
                    queue(GetGroup(grouptag))
                end
            elseif grouptag == "speedMedal" then
                -- WALKTO 分裂形态：
                --   融合箱：登记 walkto 动作上下文保护箱内速度（多槽位不冲突），
                --     其"常驻"来自 SetActionSource 清理时唯独不清理 walkto；
                --   单勋章：不登记 walkto 上下文，无条件把速度作为候选交给硬闸裁决——
                --     当前动作凭动作级权重顶掉速度（单槽被迫让位），动作权重取消后
                --     下一次 walkto 再把速度顶上来。
                local speed_medals = GetGroup(grouptag)
                local equipped = GetEquippedMedal()
                local is_fusion = equipped and ItemUtil:HasTag(equipped, "multivariate_certificate")
                if not PlayerUtil:IsControlPressed(CONTROL_ATTACK) then
                    if is_fusion then
                        SetActionSource("walkto", speed_medals)
                    else
                        ClearActionSource("walkto")
                    end
                    queue(speed_medals)
                end
            else
                register_work(GetGroup(grouptag))
                queue(GetGroup(grouptag))
            end
        end
        -- 先登记来源再装备，确保硬闸按新上下文放行当前动作勋章。
        -- work 覆盖式单槽（动作天然互斥，当前动作优先级最高），动作结束即自动失效，
        -- 与常驻的 cook（关锅撤）/ walkto / 环境来源并存。
        if #work_medals > 0 then
            SetActionSource("work", work_medals, function()
                return PlayerUtil:IsWorkingState() or PlayerUtil:IsShortActionState()
            end)
        end
        if #to_equip > 0 then
            AutoEquipMedal(to_equip)
        end
    end

    -- 2. 统一动作规则表（R1：合并原 SPECIFIC_ACTION_HANDLERS + ACTION_TARGETS + 内联特例）
    local rules = MEDAL_ACTION_RULES[action_id]
    if rules then
        for _, rule in ipairs(rules) do
            rule(buffaction, EQUIPSLOTS.MEDAL)
        end
    end
end

-- 空白/融合勋章检测：装备传承勋章后拿取空白/融合勋章右键或悬停另一空白/融合勋章时切传承
local function IsBlankOrFusion(item)
    if not item then return false end
    local p = item.prefab
    return p == "blank_certificate"
        or p == "copy_blank_certificate"
        or ItemUtil:HasTag(item, "multivariate_certificate")
end

-- 地面实体匹配：鼠标下的实体是空白或融合勋章
local function IsBlankOrFusionEntity(ent)
    return ent and ent:IsValid() and IsBlankOrFusion(ent)
end

-- 手持物品 → 世界目标 配置（悬停注入动作提示，点击时再装备勋章并放行官方动作）

-- medals 允许写成函数（加载期即已构建全部分组表，直接写值也可以）；保留函数形式以便按需取值。
local function ResolveConfigMedals(cfg)
    local medals = cfg.medals
    if type(medals) == "function" then
        medals = medals()
    end
    return NormalizePrefabs(medals) or {}
end

local HOLD_ITEM_TARGET_CONFIG = {
    -- 可研磨物品 → 研磨器 → 主厨勋章（仅 isfinal 有 seasoningchef 标签）
    -- 便携厨具里只有研磨器不带 stewer（烹饪锅/香料站都有），无需点名 prefab
    -- 只管**已部署**那台（prefab portableblender，带 mastercookware）：物品栏形态
    --   portableblender_item 没有该标签，由 quickactions 的研磨快速动作接管。
    {
        testfn = function(active) return TUNING_MEDAL and TUNING_MEDAL.MEDAL_GRINDING_RECIPES and TUNING_MEDAL.MEDAL_GRINDING_RECIPES[active.prefab] end,
        action = "MEDAL_GRINDING",
        matchfn = function(ent) return ent:HasTag("mastercookware") and not ent:HasTag("stewer") end,
        medals = function()
            local final = GetGroup("chefMedal.final")[1]
            return final ~= nil and { final } or GetMedalsByPlayerTag("seasoningchef")
        end,
    },
    -- [沃姆伍德]手持种子 → 地面活木 → 植物勋章（塞入动作）
    {
        testfn = function(active) return active:HasTag("deployedfarmplant") end,
        action = "PUT_IN_THE_SEEDS",
        matchfn = function(ent) return ent ~= nil and ent.prefab == "livinglog" end,
        medals = { "transplant_certificate" },
    },
    -- 手持作物接穗 → 砧木桩/可升级树 → 移植勋章（动作要求 has_transplant_medal）
    {
        testfn = function(active) return active:HasTag("graftingscion") end,
        actionfn = function(ent)
            if ent ~= nil and ent.prefab == "medal_fruit_tree_stump" then return "GRAFTING_TREE" end
            if ent ~= nil and ent.TreeLevelUp ~= nil then return "MEDAL_FRUIT_TREE_LEVEL_UP" end
            return nil
        end,
        matchfn = function(ent) return ent ~= nil and (ent.prefab == "medal_fruit_tree_stump" or ent.TreeLevelUp ~= nil) end,
        medals = function()
            local final = GetGroup("plantMedal.final")[1]
            return final ~= nil and { final } or nil
        end,
    },
    -- 手持空白/融合勋章 → 地面空白/融合勋章实体 → 切换传承勋章（融合仪式；无单独动作）
    {
        testfn = IsBlankOrFusion,
        matchfn = IsBlankOrFusionEntity,
        medals = "inherit_certificate",
    },
}

local function HeldItemTargetMatches(cfg, ctx)
    if cfg == nil then return false end
    if cfg.matchfn then
        local ent = ctx.target
        if ent ~= nil and ent:IsValid() and cfg.matchfn(ent) then
            return true
        end
    end
    if cfg.worldfn then
        return ctx.position ~= nil and cfg.worldfn(ctx.position)
    end
    return false
end

-- 在 actionutil 的统一上下文里按手持物+目标找第一条规则；悬停只取动作，点击才装备勋章
local function FindHeldItemTargetConfig(ctx)
    if ctx.active == nil then return nil end
    for _, cfg in ipairs(HOLD_ITEM_TARGET_CONFIG) do
        if cfg.testfn(ctx.active) and HeldItemTargetMatches(cfg, ctx) then
            return cfg
        end
    end
    return nil
end

local function GetHeldItemActionId(cfg, ctx)
    if cfg == nil then return nil end
    if cfg.actionfn then return cfg.actionfn(ctx.target) end
    return cfg.action
end

-- 8. 风暴/瘴气：进入时装备复眼勋章，离开时回退原勋章
local _hazard_active = false
-- ItemUtil.IsGoggle 是冒号定义，直接传引用会恒返回 false，必须包闭包
local function IsGoggleEquipped()
    return InventoryUtil:HasEquipped(function(item) return ItemUtil:IsGoggle(item) end)
end

local function EnterHazard()
    -- 夏季过热+风暴优先交给自动衣服切护目镜，不用复眼勋章
    if PlayerUtil:IsOverheating() then return end
    if IsGoggleEquipped() then return end  -- autocloth 已穿戴护目镜 → 无需复眼勋章
    if not _hazard_active then
        InventoryUtil:SaveEquipContext(EQUIPSLOTS.MEDAL)
        _hazard_active = true
    end
    SetEventSource("hazard", {"ommateum_certificate"}, function()
        return PlayerUtil:IsInStorm() or PlayerUtil:IsInMiasma()
    end)
    AutoEquipMedal({"ommateum_certificate"})
end
local function LeaveHazard(_, player)
    if _hazard_active and not PlayerUtil:IsInStorm(player) and not PlayerUtil:IsInMiasma(player) then
        -- 环境来源各按独立 key + check 并存，撤掉本来源不会误清过热/烧伤/冻结
        ClearEventSource("hazard")
        InventoryUtil:RestoreEquipContext(EQUIPSLOTS.MEDAL)
        _hazard_active = false
    end
end

local RPC_ID_TO_RECIPE = {}
local function GetRecipeByRpcId(rpc_id)
    if RPC_ID_TO_RECIPE[rpc_id] ~= nil then
        return RPC_ID_TO_RECIPE[rpc_id] or nil
    end
    for _, v in pairs(GLOBAL.AllRecipes) do
        if v.rpc_id then
            if RPC_ID_TO_RECIPE[v.rpc_id] == nil then
                RPC_ID_TO_RECIPE[v.rpc_id] = v
            end
            if v.rpc_id == rpc_id then
                return v
            end
        end
    end
    RPC_ID_TO_RECIPE[rpc_id] = false  -- 非真实配方，记住避免重复扫描
    return nil
end

local function Init(PlayerController, inst)
    if not inst then return end
    if not GLOBAL.TUNING.FUNCTIONAL_MEDAL_IS_OPEN then
        return
    end
    if inst._equipment_control_automedal_initialized then
        return
    end
    inst._equipment_control_automedal_initialized = true

    -- 初始化 PlayerUtil：缓存角色固有标签、组件等（此时勋章尚未装备）
    PlayerUtil:Init(inst)

    _hazard_active = false
    _action_sources = {}
    _event_sources = {}

    -- 单世界判定：主机无洞穴时 ismastersim 为 true（参考 autocontainer.lua）
    IsMasterSim = WorldUtil:IsMasterSim()

    -- 单世界支持：builder_replica 在 ismastersim 时直接调用 component 而非 SendRPCToServer，
    -- 因此需要钩子 builder_replica 来拦截制作/建造动作以切换巧手勋章

    -- 单世界用组件，多世界用复制件
    if IsMasterSim then
        local builder = inst.components.builder
        if builder then
            _ApplyBuilderRecipeHooks(builder)
        end
    else
        local builder_replica = inst.replica.builder
        if builder_replica then
            _ApplyBuilderRecipeHooks(builder_replica)
        end
    end

    -- 让 WEARMEDAL/TAKEOFFMEDAL 走 ControllerUseItemOnSelfFromInvTile（仅单世界，多世界走 SendRPCToServer）
    -- 覆写理由（绕开官方 busy 门 + 动作收集）与实现都收在工具函数里，这里只声明要哪些动作
    if IsMasterSim then
        InventoryUtil:InstallUseItemOnSelfHook(inst.components.inventory, {
            GLOBAL.ACTIONS.WEARMEDAL, GLOBAL.ACTIONS.TAKEOFFMEDAL,
        })
    end

    -- 构建动作→勋章组映射
    BuildActionGroupMap()

    if not PlayerController then return end


    -- 1. 钩子 OnControl：鼠标点击触发勋章切换
    -- OnControl 在 OnLeftClick/OnRightClick 之前执行，可抢先处理勋章切换。
    -- 同时处理 CONTROL_PRIMARY（左键）和 CONTROL_SECONDARY（右键），统一入口。
    -- 迁移到 InputUtil 的「TheInput 输入层」（RegisterControlHandler = control 源）：
    --   排队论(2873533916)用实例级 OnControl 在按住队列键时直接 return，把整条 OnControl 后半段吃掉，
    --   因此任何"包装 pc.OnControl"的做法（不管是类级还是更早的实例级）都会被它遮蔽
    --   —— 这正是"点击切勋章失效"的根因。InputUtil 骑在输入事件总线上，注册时机早于
    --   playercontroller 自己 Activate() 时才注册的监听器，必定先跑且不可能被遮蔽。
    --   代价：输入事件总线只能"抢跑"，不能否决后续处理；原实现本来也只是抢跑（末尾总会调 _OnControl）。
    InputUtil:RegisterControlHandler(inst, 0, function(self, control, down)
        if not down then return end

        if control == CONTROL_PRIMARY then
            if self:IsAOETargeting() then return end
            local lmb = self:GetLeftMouseAction()

            -- 手持物 → 世界目标：这里不换勋章，交给 DoAction 派发前统一前置装备。
            -- 与读书切智慧一致：装备发生在官方动作真正发出前，而不是 OnControl 抢跑阶段，
            -- 否则换装备会冲掉官方 OnLeftClick 刚取到的 LMBaction。
            local ctx = ActionUtil:ResolveHeldItemTarget(self, { action = lmb })
            if FindHeldItemTargetConfig(ctx) == nil then
                HandleAction(lmb)
            end
        elseif control == CONTROL_SECONDARY then
            -- AOE瞄准检测：奔雷矛突刺/法杖范围施法等右键进入AOE瞄准模式时，
            -- 游戏将rmb置nil（CASTAOE由AOE系统处理），此时回退到lmb可能误触发
            -- PICK→植物勋章等错误切换。与PRIMARY分支一致，跳过勋章处理。
            if self:IsAOETargeting() then return end
            local act, source = ActionUtil:GetEffectiveClickAction(self)
            if act then
                HandleAction(act)
            else
                local active = InventoryUtil:GetActiveItem()
                if active then
                    -- lmb/rmb 都为 nil 时，回退到活跃物品（如吞噬法杖右键范围施法首次使用）
                    -- 构造合成 buffaction 让 HandleAction 的 CASTSPELL 分支处理
                    HandleAction({ action = { id = "CASTSPELL" }, invobject = active, target = nil })
                end
            end
        elseif control == CONTROL_MOVE_UP or control == CONTROL_MOVE_DOWN
            or control == CONTROL_MOVE_LEFT or control == CONTROL_MOVE_RIGHT then
            HandleAction({ action = { id = "WALKTO" } })
        end
    end)


    -- 1.2 钩子 OnRightClick：右键点击触发勋章切换
    -- 使用实例级钩子（而非原型级），确保与其他 AddClassPostConstruct 实例钩子独立共存
    local pc = inst.components.playercontroller
    if pc then
        -- WASD 移动键的按下沿由 InputUtil 统一提供（官方不把 WASD 当 oncontrol 派发），
        -- 这里只做勋章侧的守卫与 WALKTO 动作映射。
        InputUtil:RegisterMoveKeyHandler(inst, 0, function(self)
            if PlayerUtil:IsControlPressed(CONTROL_ATTACK) or self:IsAOETargeting() then return end
            HandleAction({ action = { id = "WALKTO" } })
        end)

        -- 1.2 右键点击触发勋章切换：逻辑迁至 actionutil 通用分发（RegisterRightClickHandler）
        -- handler 内 self=playercontroller，rmb=右键 BufferedAction；"consume" 短路（已切到某勋章时跳过 HUD 循环）
        ActionUtil:RegisterRightClickHandler(inst, 0, function(self, rmb)
            if not ActionUtil:IsEmptyClickAction(rmb) then
                local ctx = ActionUtil:ResolveHeldItemTarget(self, { action = rmb })
                if FindHeldItemTargetConfig(ctx) == nil then
                    HandleAction(rmb)
                end
            else
                HandleAction(self:GetLeftMouseAction())
            end

        end)

        -- 1.3 DoAction 派发前处理：包括排队论(ActionQueue)直接调用的 DoAction
        -- 排队论(2873533916)在 actionqueuer:SendAction 中直接调用 playercontroller:DoAction(act)，
        -- 不经过 OnControl/OnRightClick/PushAction，因此在 ActionUtil 的统一拦截器中处理。
        ActionUtil:RegisterDoActionInterceptor(inst, 0, function(self, buffaction)
            if ActionUtil:IsValidBufferedAction(buffaction) then
                -- 手持物 → 世界目标：在动作真正派发前先装备，再交回官方链路发动作。
                -- 与读书切智慧同模式：装备 RPC 先于动作 RPC；主机端 equip action 先入队。
                -- 优先用悬停注入时绑在动作上的勋章 prefab（点击瞬间 ctx 可能拿不到 active/target），
                -- 没有再回退到 ctx 规则匹配。栽种等勋章快速动作自带 modaction，已在 quickactions
                -- 侧装备并被 IsQuickAction 识别，HandleAction 会跳过，不会在此重复装备。
                local cfg_medals = buffaction._ec_cfg_medals
                if cfg_medals ~= nil then
                    AutoEquipMedal(cfg_medals)
                elseif not ActionUtil:IsQuickAction(buffaction) then
                    -- 快速动作已在执行器中装备，避免此处再次装备打断同一次点击。
                    local ctx = ActionUtil:ResolveHeldItemTarget(self, { action = buffaction })
                    local cfg = FindHeldItemTargetConfig(ctx)
                    if cfg ~= nil then
                        AutoEquipMedal(ResolveConfigMedals(cfg))
                    end
                end
                HandleAction(buffaction)
            end
        end)
    end

    -- 1.5 动作键触发勋章切换：DoActionButton 绕过 DoAction，由 ActionUtil 单独分发
    ActionUtil:RegisterActionButtonHandler(inst, 0, function(self, buffaction)
        HandleAction(buffaction)
    end)

    -- 1.65 钩子 SendRPCToServer：拦截建造/制作 RPC + 拆礼物 RPC
    -- 参考勋章辅助(3643215504)的 RPC 拦截方案，builder.MakeRecipeFromMenu 钩子不可靠
    -- 排队论(2873533916)的 LeftClick/RightClick RPC 勋章切换已迁至 actionutil（RegisterClickRPCHandler）
    ActionUtil:RegisterClickRPCHandler(function(action_id, target)
        HandleAction({ action = { id = action_id }, target = target })
    end)
    local _SendRPCToServer = GLOBAL.SendRPCToServer
    function GLOBAL.SendRPCToServer(rpc, ...)
        if rpc == GLOBAL.RPC.UseItemFromInvTile then
            local args = {...}
            local unwrap_action = GLOBAL.ACTIONS.UNWRAPGIFTFRUIT
            if unwrap_action and args[1] == unwrap_action.code then
                HandleAction({ action = unwrap_action, invobject = args[2] })
            end
        end
        if rpc == GLOBAL.RPC.MakeRecipeFromMenu or rpc == GLOBAL.RPC.MakeRecipeAtPoint then
            local args = {...}
            local recipe = GetRecipeByRpcId(args[1])
            -- 非真实配方(横板技能施法等模组伪造的MakeRecipe RPC)不切巧手勋章
            if not recipe then
                return _SendRPCToServer(rpc, ...)
            end
            _HandleCraftRecipe(recipe)
        end
        return _SendRPCToServer(rpc, ...)
    end

    -- 2. [薇格弗德]观察 GetAttackTarget 结果：标记动物并按目标类型切换勋章
    ActionUtil:RegisterAttackTargetHandler(inst, 0, function(self, ent)
        HandleAttackTarget(ent, EQUIPSLOTS.MEDAL)
    end)

    -- 3. 手持物品 → 鼠标悬停目标：悬停只注入动作提示（读书式），点击侧再戴勋章。
    ActionUtil:RegisterMouseActionModifier(inst, function(self, position, target, lmb, rmb)
        local pc = self.inst ~= nil and self.inst.components ~= nil
            and self.inst.components.playercontroller or nil
        local ctx = ActionUtil:ResolveHeldItemTarget(pc, {
            position = position, target = target, lmb = lmb, rmb = rmb,
        })
        local cfg = FindHeldItemTargetConfig(ctx)
        if cfg == nil then
            return lmb, rmb
        end

        local action_id = GetHeldItemActionId(cfg, ctx)
        if action_id == nil or ACTIONS[action_id] == nil then
            return lmb, rmb
        end
        -- 左键或右键只要已给出同一动作，就不再构造另一键，避免左右键都变成该动作。
        if ActionUtil:GetActionId(lmb) == action_id or ActionUtil:GetActionId(rmb) == action_id then
            return lmb, rmb
        end
        if ctx.target ~= nil
            and not ActionUtil:AcceptsUseItemAction(ctx.active, ctx.target, action_id) then
            return lmb, rmb
        end

        local act = BufferedAction(inst, ctx.target, ACTIONS[action_id], ctx.active, ctx.position)
        -- 把所需勋章 prefab 直接绑到动作上：DoAction 派发前据此装备。
        -- 栽种已迁至 quickactions，此处仅服务于其它手持目标动作（研磨/塞种子/嫁接等）。
        act._ec_cfg_medals = ResolveConfigMedals(cfg)
        if cfg.force_rmb or ACTIONS[action_id].rmb then
            rmb = act
        else
            lmb = act
        end
        return lmb, rmb
    end)
    -- 7. 温度/环境触发：各事件按独立 key 登记环境来源，同时生效，互不覆盖。
    --    环境来源按"是否仍撞钳温边界"存续，而非 IsOverheating/IsFreezing（会被勋章自身钳温清掉）。
    PlayerUtil:On("startfreezing", function(data, player)
        if ConfigUtil:IsDownFilledCoatEquipped() then return end  -- 羽绒服已提供同等回温
        SetEventSource("freezing", {"down_filled_coat_certificate"}, function()
            return PlayerUtil:GetTemperature() <= CLAMP_TEMP_MIN
        end)
        AutoEquipMedal({"down_filled_coat_certificate"})
    end)
    PlayerUtil:On("startoverheating", function(data, player)
        if ConfigUtil:IsBlueCrystalHatEquipped() then return end  -- 蓝晶帽已提供同等降温
        SetEventSource("overheating", {"blue_crystal_certificate"}, function()
            return PlayerUtil:GetTemperature() >= CLAMP_TEMP_MAX
        end)
        AutoEquipMedal({"blue_crystal_certificate"})
    end)
    -- 8. 风暴/瘴气触发：进入时装备复眼勋章，离开时回退原勋章
    PlayerUtil:On("startstorm", EnterHazard)
    PlayerUtil:On("startmiasma", EnterHazard)
    PlayerUtil:On("stopstorm", LeaveHazard)
    PlayerUtil:On("stopmiasma", LeaveHazard)
    -- 9. 烧伤触发：浴火在烧伤持续期间受上下文保护（独立来源，与过热/风暴并存）
    PlayerUtil:On("startfiredamage", function(data, player)
        if ConfigUtil:IsBlueCrystalHatEquipped() then return end  -- 蓝晶帽已免疫烧伤
        SetEventSource("firedamage", {"bathingfire_certificate"}, function() return PlayerUtil:IsTakingFireDamage() end)
        AutoEquipMedal({"bathingfire_certificate"})
    end)
end

AddComponentPostInit("playercontroller", Init)

-- =============================================
-- 调试入口：按需快照 AutoMedal:Dump() + 临时日志开关 /amlog
-- 与 SkillTreeUtil:Dump() 同范式，零常驻开销，仅客户端本地生效
-- =============================================
local function DumpMedalState()
    local function keys(set)
        if not set then return "-" end
        local list = {}
        for pf in pairs(set) do list[#list + 1] = pf end
        table.sort(list)
        return table.concat(list, ", ")
    end
    local function sources(t)
        local list = {}
        for k, src in pairs(t) do
            local alive = (not src.check or src.check()) and "ON" or "OFF"
            list[#list + 1] = k .. "[" .. alive .. "]:" .. table.concat(src.prefabs or {}, ",")
        end
        table.sort(list)
        return #list > 0 and table.concat(list, "; ") or "-"
    end
    local equipped = GetEquippedMedal()
    local action_set, event_set = GetContextSets()
    local now = GetTime()
    LogUtil:DumpHeader("AutoMedal 快照")
    LogUtil:DumpLine("已装备: " .. (equipped and (equipped.prefab
        .. (ItemUtil:HasTag(equipped, "multivariate_certificate") and " [融合箱]" or "")) or "-"))
    if equipped and ItemUtil:HasTag(equipped, "multivariate_certificate") then
        LogUtil:DumpLine("融合箱内: " .. keys(ReadFusionContents(equipped)))
    end
    LogUtil:DumpLine("动作来源: " .. sources(_action_sources))
    LogUtil:DumpLine("环境来源: " .. sources(_event_sources))
    LogUtil:DumpLine("有效动作集: " .. keys(action_set))
    LogUtil:DumpLine("有效环境集: " .. keys(event_set))
    LogUtil:DumpLine("状态: swap_chain=" .. tostring(_swap_chain_active)
        .. " attack_chain=" .. tostring(_attack_chain_running)
        .. " hazard=" .. tostring(_hazard_active)
        .. " attack_cd=" .. (_attack_swap_time and string.format("%.2fs", now - _attack_swap_time) or "-"))
    LogUtil:DumpLine("环境: 温度=" .. tostring(PlayerUtil:GetTemperature())
        .. " 海上=" .. tostring(PlayerUtil:IsOnOcean(false))
        .. " 日志=" .. (amlog:IsEnabled() and "ON" or "OFF"))
    LogUtil:DumpFooter()
end
automedal_api.Dump = DumpMedalState
GLOBAL.AutoMedal = automedal_api

-- 由 mod 环境注入 AddUserCommand（require 环境无此 mod API）安装通用 /eclog 命令
LogUtil:InstallCommands(AddUserCommand)