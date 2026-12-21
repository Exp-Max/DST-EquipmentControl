--
-- 范围显示模块
-- 鼠标悬停/放置建筑时显示各建筑的范围圈
-- 移植自 Workshop 3441224634 (Cookpot Range Indicator) + 3170953574 (范围显示)
-- 检查场景/物品的范围圈：官方有 TUNING 的用 TUNING；没有的只复用 EC 原有
-- placer/deployhelper 已在用的数值，不新增 SAP 魔数。本文件内联全部数据，不另建数据层。
--   * 悬停即显示、移开即销毁：场景实体走官方 mouseover/mouseout，背包物品走 ItemTile 焦点
--   * 不引入 axisaligner 组件，不复用它的 sap_placerring 预制
--

local ActionUtil = require "util/actionutil"

if GetModConfigData("RANGEINDICATOR_ENABLED") == false then
    return
end

local COOKPOT_FOOTPRINT = 1
local ICEBOX_FOOTPRINT = 0.75

local ICEBOX_PLACEMENT_RADIUS = 3 + COOKPOT_FOOTPRINT + COOKPOT_FOOTPRINT + 0
local COOKPOT_PLACEMENT_RADIUS = 3 + ICEBOX_FOOTPRINT + ICEBOX_FOOTPRINT + 0

local PLACER_SCALE = 1.5

-- EC 原有 placer/deployhelper 已在用的半径与颜色；检查点击与放置显示共用同一份。
local LIGHTNING_ROD_RADIUS = 40
local MUSHROOM_LIGHT_RADIUS = 5.5
local DRAGONFLY_FURNACE_RADIUS = 10
local WINCH_DETECT_RANGE = 5
local WINCH_CLAW_RANGE = 2.5
local WINCH_SCAN_PERIOD = 0.5
local WINCH_IN_RANGE_COLOUR = { 0.25, 0.75, 0.25, 0 }
local WINCH_OUT_RANGE_COLOUR = { 0.75, 0.25, 0.25, 0 }
local ATTACK_COLOUR = { 1, 0.4, 0.1 }
local ATTACK_PERIOD = 0.3

local COLOURS = {
    DEFAULT     = { 0, 0.2, 0.5, 0 },
    CANOPY      = { 0.26, 0.31, 0.13, 0 },
    PKBELT      = { 0.18, 0.11, 0.32, 0 },
    RED         = { 0.5, 0, 0, 0 },
    WOBOT       = { 0.6, 0.4, 0.21, 0 },
    RAIN        = { 0.18, 0.24, 0.25, 0 },
    ORANGE      = { 0.72, 0.34, 0.12, 0 },
    TAN         = { 0.37, 0.33, 0.13, 0 },
    TEAL        = { 0.23, 0.38, 0.26, 0 },
    SILK        = { 0.68, 0.68, 0.67, 0 },
    COOKPOT     = { 1, 1, 0 },
    ICEBOX      = { 0, 1, 1 },
    LIGHTNING   = { 1, 1, 0 },
    MUSHROOM1   = { 192/255, 192/255, 192/255 },
    MUSHROOM2   = { 169/255, 169/255, 169/255 },
    FURNACE     = { 139/255, 0, 0 },
    EYETURRET   = { 1, 165/255, 0 },
    WINCH       = { 0, 51/255, 128/255 },
}

-- 半径来源：优先官方 TUNING / TILE_SCALE；没有官方常量时复用 EC 原有 placer/deployhelper 数值。
local INDICATORS = {
    -- 猪王
    pigking = { TUNING.PIG_MINIGAME_ARENA_RADIUS, colour = COLOURS.PKBELT },
    bishop = { TUNING.BISHOP_TARGET_DIST },
    bishop_nightmare = { TUNING.BISHOP_TARGET_DIST },
    knight = { TUNING.KNIGHT_TARGET_DIST },
    knight_nightmare = { TUNING.KNIGHT_TARGET_DIST },
    knight_yoth = { TUNING.YOTH_KNIGHT_TARGET_DIST },
    rook = { TUNING.ROOK_TARGET_DIST },
    rook_nightmare = { TUNING.ROOK_TARGET_DIST },
    -- 瓦器人
    storage_robot = { TUNING.STORAGE_ROBOT_WORK_RADIUS, colour = COLOURS.WOBOT },
    -- 薇机人
    winona_storage_robot = { TUNING.WINONA_STORAGE_ROBOT_WORK_RADIUS, colour = COLOURS.WOBOT },
    vault_pillar_guard = { TUNING.VAULT_PILLAR_GUARD_COMBAT_RANGE },
    vault_pillar_guard_dormant = { TUNING.VAULT_PILLAR_GUARD_COMBAT_RANGE },
    vault_pillar_guard_constr = { TUNING.VAULT_PILLAR_GUARD_COMBAT_RANGE },
    vault_pillar_guard_constr_plans = { TUNING.VAULT_PILLAR_GUARD_COMBAT_RANGE },
    eyeturret = { TUNING.EYETURRET_RANGE, colour = COLOURS.EYETURRET },
    eyeturret_item = { TUNING.EYETURRET_RANGE, colour = COLOURS.EYETURRET },
    trap_starfish = { TUNING.STARFISH_TRAP_RADIUS, colour = COLOURS.RED },
    dug_trap_starfish = { TUNING.STARFISH_TRAP_RADIUS, colour = COLOURS.RED },
    deerclopseyeball_sentryward = {
        TUNING.DEERCLOPSEYEBALL_SENTRYWARD_RADIUS,
        TUNING.DEERCLOPSEYEBALL_SENTRYWARD_ROCK_ICE_MAX_DENSITY_RAD,
    },
    phonograph = { TUNING.PHONOGRAPH_TEND_RANGE },
    -- B.U.D.D.Y.
    w_radio = { TUNING.PHONOGRAPH_TEND_RANGE },
    -- 暗影伞
    voidcloth_umbrella = { TUNING.VOIDCLOTH_UMBRELLA_DOME_RADIUS },
    oceantreenut = { TUNING.SHADE_CANOPY_RANGE, colour = COLOURS.CANOPY },
    oceantree = { TUNING.SHADE_CANOPY_RANGE, colour = COLOURS.CANOPY },
    oceantree_pillar = { TUNING.SHADE_CANOPY_RANGE, colour = COLOURS.CANOPY },
    watertree_pillar = { TUNING.SHADE_CANOPY_RANGE, colour = COLOURS.CANOPY },
    -- 实用求雨仪式
    book_rain = { TILE_SCALE, colour = COLOURS.RAIN },
    -- 意念控火术
    book_fire = { TUNING.BOOK_FIRE_RADIUS, colour = COLOURS.ORANGE },
    -- 万物百科
    book_research_station = { TUNING.BOOK_RESEARCH_STATION_RADIUS, colour = COLOURS.TAN },
    -- 控温学
    book_temperature = { TUNING.BOOK_TEMPERATURE_RADIUS, colour = COLOURS.TEAL },
    -- 克服蛛形纲恐惧症
    book_web = { TUNING.BOOK_WEB_GROUND_RADIUS, colour = COLOURS.SILK },

    -- EC 原有 placer/deployhelper 的硬编码半径：点击检查复用同一份，不再只在放置时可见
    lightning_rod = { LIGHTNING_ROD_RADIUS, colour = COLOURS.LIGHTNING },
    mushroom_light = { MUSHROOM_LIGHT_RADIUS, colour = COLOURS.MUSHROOM1 },
    mushroom_light2 = { MUSHROOM_LIGHT_RADIUS, colour = COLOURS.MUSHROOM2 },
    dragonflyfurnace = { DRAGONFLY_FURNACE_RADIUS, colour = COLOURS.FURNACE },
    winch = { WINCH_CLAW_RANGE, colour = COLOURS.WINCH },
    icebox = { COOKPOT_PLACEMENT_RADIUS - ICEBOX_FOOTPRINT, colour = COLOURS.ICEBOX },
    saltbox = { COOKPOT_PLACEMENT_RADIUS - ICEBOX_FOOTPRINT, colour = COLOURS.ICEBOX },
    cookpot = { ICEBOX_PLACEMENT_RADIUS - COOKPOT_FOOTPRINT, colour = COLOURS.COOKPOT },
    portablecookpot = { ICEBOX_PLACEMENT_RADIUS - COOKPOT_FOOTPRINT, colour = COLOURS.COOKPOT },
    portablecookpot_item = { ICEBOX_PLACEMENT_RADIUS - COOKPOT_FOOTPRINT, colour = COLOURS.COOKPOT },
}

-- ====== 范围圈创建工具（复刻 范围显示 mod 3170953574） ======
local function CreateHelperRadiusCircle(inst, radius, r, g, b, light)
    local C = CreateEntity()

    C.entity:SetCanSleep(false)
    C.persists = false

    C.entity:AddTransform()
    C.entity:AddAnimState()

    C:AddTag("CLASSIFIED")
    C:AddTag("NOCLICK")
    C:AddTag("placer")

    local scale = math.sqrt(radius * 300 / (1896 - 22))

    C.AnimState:SetAddColour(r, g, b, 0)
    C.Transform:SetScale(scale, scale, scale)

    if light then
        C.AnimState:SetLightOverride(1)
    end

    C.AnimState:SetBank("firefighter_placement")
    C.AnimState:SetBuild("firefighter_placement")
    C.AnimState:PlayAnimation("idle")
    C.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
    C.AnimState:SetLayer(LAYER_BACKGROUND)
    C.AnimState:SetSortOrder(3)

    C.entity:SetParent(inst.entity)

    return C
end

-- footprint 小圈：官方 winona_battery_placement 的 idle_small，与发电机/投石机同款。
-- 基准半径 WINONA_ENGINEERING_FOOTPRINT，按 target 缩放；big=false 时不加光覆盖。
local function CreateFootprintCircle(inst, target_radius, r, g, b, big)
    local C = CreateEntity()

    C.entity:SetCanSleep(false)
    C.persists = false

    C.entity:AddTransform()
    C.entity:AddAnimState()

    C:AddTag("CLASSIFIED")
    C:AddTag("NOCLICK")
    C:AddTag("placer")

    local scale = PLACER_SCALE * target_radius / TUNING.WINONA_ENGINEERING_FOOTPRINT
    C.AnimState:SetAddColour(r, g, b, 0)
    C.AnimState:SetScale(scale, scale)

    if big then
        C.AnimState:SetLightOverride(1)
    end

    C.AnimState:SetBank("winona_battery_placement")
    C.AnimState:SetBuild("winona_battery_placement")
    C.AnimState:PlayAnimation("idle_small")
    C.AnimState:SetOrientation(ANIM_ORIENTATION.OnGround)
    C.AnimState:SetLayer(LAYER_BACKGROUND)
    C.AnimState:SetSortOrder(1)

    C.entity:SetParent(inst.entity)

    return C
end

local inspect_rings = {}
local inspect_key = nil
local inspect_source = nil   -- 圈的来源：场景实体/nil 或背包 ItemTile，用于区分同一 inst 的悬停场景

local function ClearInspectRings()
    for _, ring in ipairs(inspect_rings) do
        if ring:IsValid() then ring:Remove() end
    end
    inspect_rings = {}
    inspect_key = nil
    inspect_source = nil
end

local function AddInspectRing(parent, radius, colour)
    if parent == nil or not parent:IsValid() or type(radius) ~= "number" then return end
    local c = colour or COLOURS.DEFAULT
    local ring = CreateHelperRadiusCircle(parent, radius, c[1], c[2], c[3], true)
    table.insert(inspect_rings, ring)
end

local function ShowInspectRings(target, parent, key, source)
    if target == nil or not target:IsValid() then return end
    if key == inspect_key and source == inspect_source then return end  -- 同一来源同一目标，不重复建圈
    ClearInspectRings()
    inspect_key = key
    inspect_source = source

    local prefab = target.prefab
    if target:HasTag("chess_moonevent") then
        local name = prefab and prefab:match("chesspiece_(%a+)")
        if name and INDICATORS[name] then prefab = name end
    end
    if target:HasTags("lunarplant_target", "herdmember") then
        prefab = "lunarthrall_plant"
    end

    local data = prefab and INDICATORS[prefab] or nil
    if data == nil then return end
    local colour = data.colour or COLOURS.DEFAULT
    for _, radius in ipairs(data) do
        AddInspectRing(parent, radius, colour)
    end
    local secondary = data.secondary
    if secondary ~= nil and secondary.fn ~= nil then
        local found = secondary.fn(target)
        if type(found) == "table" then
            for _, ent in pairs(found) do
                for _, radius in ipairs(secondary) do
                    AddInspectRing(ent, radius, secondary.colour or colour)
                end
            end
        end
    end
end

-- ====== 触发：悬停场景实体（经 actionutil 通道 J，非轮询） ======
-- 官方顺序是先给新目标 mouseover、再给旧目标 mouseout；mouseout 必须核对身份，
-- 否则切换目标时会把新建的圈一起清掉。mousethrough 改写 hoverinst 时也经 actionutil 同序推送。
AddPrefabPostInitAny(function(inst)
    if TheNet:IsDedicated() then return end
    ActionUtil:RegisterHoverHandler(inst, 0, function(_, hovering)
        if hovering then
            ShowInspectRings(inst, inst, inst, inst)   -- 场景来源 = 实体本身
        elseif inspect_key == inst then
            -- 只核对 key 即可防止误清新目标的圈，也不依赖 source（部署后 source 可能仍是背包 tile）。
            ClearInspectRings()
        end
    end)
end)

-- ====== 触发：悬停背包物品（照 quickdeploy 的 ItemTile 焦点范式） ======
AddClassPostConstruct("widgets/itemtile", function(self)
    if TheNet:IsDedicated() then return end
    local old_OnGainFocus = self.OnGainFocus
    local old_OnLoseFocus = self.OnLoseFocus

    self.OnGainFocus = function(self)
        if old_OnGainFocus then old_OnGainFocus(self) end
        if self.item ~= nil and self.item:IsValid() then
            ShowInspectRings(self.item, ThePlayer, self.item, self)  -- 背包来源 = tile；圈挂玩家脚下
        end
    end

    self.OnLoseFocus = function(self)
        if old_OnLoseFocus then old_OnLoseFocus(self) end
        -- 部署后 self.item 可能已换成别的实例，用来源判断才能可靠清掉本 tile 建的圈
        if inspect_source == self then ClearInspectRings() end
    end
end)

-- ====== 通用 OnEnableHelper（placer 自身范围圈） ======
-- create_fns 可传单个函数或函数列表：烹饪锅类同时要大圈 + footprint 小圈。
local function MakeOnEnableHelper(create_fns)
    if type(create_fns) ~= "table" then
        create_fns = { create_fns }
    end
    return function(inst, enabled)
        if enabled then
            if inst.helper == nil then
                local rings = {}
                for _, create_fn in ipairs(create_fns) do
                    table.insert(rings, create_fn(inst))
                end
                inst.helper = rings
            end
        elseif inst.helper ~= nil then
            for _, ring in ipairs(inst.helper) do
                if ring:IsValid() then ring:Remove() end
            end
            inst.helper = nil
        end
    end
end

-- ====== 为 placer 添加 deployhelper 组件 ======
local function AddDeployHelperToPlacer(prefab_name, create_fn)
    AddPrefabPostInit(prefab_name, function(inst)
        if GLOBAL.TheNet:IsDedicated() then
            return
        end
        if not inst.components.deployhelper then
            inst:AddComponent("deployhelper")
        end
        -- 便携锅物品的 placer 没有 recipe；用 key 让冰箱/盐盒仍能识别它。
        if prefab_name == "portablecookpot_item_placer" then
            inst.deployhelper_key = "portablecookpot_item"
        end
        inst.components.deployhelper.onenablehelper = MakeOnEnableHelper(create_fn)
    end)
end

-- ====== 冰柜/烹饪锅/盐箱/便携锅 placer：联动大圈 + footprint 小圈 ======
AddDeployHelperToPlacer("icebox_placer", {
    function(inst) return CreateHelperRadiusCircle(inst, ICEBOX_PLACEMENT_RADIUS, 0, 1, 1, false) end,
    function(inst) return CreateFootprintCircle(inst, ICEBOX_FOOTPRINT, 0, 1, 1, false) end,
})

AddDeployHelperToPlacer("saltbox_placer", {
    function(inst) return CreateHelperRadiusCircle(inst, ICEBOX_PLACEMENT_RADIUS, 0, 1, 1, false) end,
    function(inst) return CreateFootprintCircle(inst, ICEBOX_FOOTPRINT, 0, 1, 1, false) end,
})

AddDeployHelperToPlacer("cookpot_placer", {
    function(inst) return CreateHelperRadiusCircle(inst, COOKPOT_PLACEMENT_RADIUS, 1, 1, 0, false) end,
    function(inst) return CreateFootprintCircle(inst, COOKPOT_FOOTPRINT, 1, 1, 0, false) end,
})

AddDeployHelperToPlacer("portablecookpot_item_placer", {
    function(inst) return CreateHelperRadiusCircle(inst, COOKPOT_PLACEMENT_RADIUS, 1, 1, 0, false) end,
    function(inst) return CreateFootprintCircle(inst, COOKPOT_FOOTPRINT, 1, 1, 0, false) end,
})

-- ====== 避雷针 placer 范围圈（防雷半径 = 40，无官方 TUNING 常量） ======
AddDeployHelperToPlacer("lightning_rod_placer", function(inst)
    return CreateHelperRadiusCircle(inst, LIGHTNING_ROD_RADIUS, 1, 1, 0, false)
end)

-- ====== 蘑菇灯 placer 范围圈（半径 5.5，无官方 TUNING 常量） ======
AddDeployHelperToPlacer("mushroom_light_placer", function(inst)
    return CreateHelperRadiusCircle(inst, MUSHROOM_LIGHT_RADIUS, 192/255, 192/255, 192/255, true)
end)

AddDeployHelperToPlacer("mushroom_light2_placer", function(inst)
    return CreateHelperRadiusCircle(inst, MUSHROOM_LIGHT_RADIUS, 169/255, 169/255, 169/255, true)
end)

-- ====== 龙蝇火炉 placer 范围圈（半径 10，无官方 TUNING 常量） ======
AddDeployHelperToPlacer("dragonflyfurnace_placer", function(inst)
    return CreateHelperRadiusCircle(inst, DRAGONFLY_FURNACE_RADIUS, 139/255, 0, 0, false)
end)

-- ====== 眼球塔 placer 范围圈（官方 TUNING） ======
AddDeployHelperToPlacer("eyeturret_item_placer", function(inst)
    return CreateHelperRadiusCircle(inst, TUNING.EYETURRET_RANGE, 1, 165/255, 0, false)
end)

-- ====== 夹夹绞盘 placer 范围圈 + 沉底物品水面高亮（无官方 TUNING 常量） ======
AddDeployHelperToPlacer("winch_placer", function(inst)
    local ring = CreateHelperRadiusCircle(inst, WINCH_CLAW_RANGE, 0, 51/255, 128/255, false)

    -- 沉底物品扫描系统
    inst._winch_rings = {}

    local function ClearRings()
        for _, r in pairs(inst._winch_rings) do
            if r:IsValid() then
                r:Remove()
            end
        end
        inst._winch_rings = {}
    end

    local function ScanSunkenItems()
        if not inst:IsValid() then
            ClearRings()
            return
        end

        local player = GLOBAL.ThePlayer
        if not player or not player:IsValid() then
            ClearRings()
            return
        end

        if player:GetCurrentPlatform() == nil then
            ClearRings()
            return
        end

        local wx, _, wz = inst.Transform:GetWorldPosition()
        -- 半径直接用实际检测距离（原来固定 30，随后又按 WINCH_DETECT_RANGE 过滤一遍）
        local sunken_items = GLOBAL.TheSim:FindEntities(wx, 0, wz, WINCH_DETECT_RANGE, { "underwater_salvageable" })

        local current = {}
        for _, v in ipairs(sunken_items) do
            local vx, _, vz = v.Transform:GetWorldPosition()
            if GLOBAL.distsq(wx, wz, vx, vz) <= WINCH_DETECT_RANGE * WINCH_DETECT_RANGE then
                current[v] = GLOBAL.distsq(wx, wz, vx, vz) <= WINCH_CLAW_RANGE * WINCH_CLAW_RANGE
            end
        end

        for entity, r in pairs(inst._winch_rings) do
            if not current[entity] then
                if r:IsValid() then
                    r:Remove()
                end
                inst._winch_rings[entity] = nil
            end
        end

        for entity, in_range in pairs(current) do
            local r = inst._winch_rings[entity]
            if r == nil or not r:IsValid() then
                r = CreateHelperRadiusCircle(entity, WINCH_CLAW_RANGE, 0, 0, 0, false)
                local ex, ey, ez = entity.Transform:GetWorldPosition()
                r.entity:SetParent(entity.entity)
                r.Transform:SetPosition(0, -ey, 0)
                inst._winch_rings[entity] = r
            end

            local c = in_range and WINCH_IN_RANGE_COLOUR or WINCH_OUT_RANGE_COLOUR
            r.AnimState:SetAddColour(c[1], c[2], c[3], c[4])
        end
    end

    inst._scan_task = inst:DoPeriodicTask(WINCH_SCAN_PERIOD, ScanSunkenItems)

    local old_OnRemoveEntity = inst.OnRemoveEntity
    inst.OnRemoveEntity = function(...)
        if inst._scan_task then
            inst._scan_task:Cancel()
            inst._scan_task = nil
        end
        ClearRings()
        if old_OnRemoveEntity then
            old_OnRemoveEntity(...)
        end
    end

    return ring
end)

-- 注：灭火器(firesuppressor)、投石机(winona_catapult)、脚手架(support_pillar)
--     游戏本体 placer 已自带范围圈，无需额外添加

-- ====== 建筑 deployhelper（冰柜/烹饪锅/盐箱 互相显示范围） ======
-- 复刻 Cookpot Range Indicator (3441224634) 的 deployhelper 方式
-- 让圈随 placer 进入联动范围点亮：与官方发电机/投石机的建造虚影同一套 updatelooper 行为
local function AddPlacerHelperUpdater(inst, ring, range)
    local function OnUpdatePlacerHelper()
        if not ring.placerinst:IsValid() then
            ring.components.updatelooper:RemoveOnUpdateFn(OnUpdatePlacerHelper)
            ring.AnimState:SetAddColour(0, 0, 0, 0)
        else
            local x, y, z = inst.Transform:GetWorldPosition()
            local px, py, pz = ring.placerinst.Transform:GetWorldPosition()
            if GLOBAL.distsq(x, z, px, pz) <= range * range
                and GLOBAL.TheWorld.Map:GetPlatformAtPoint(x, z)
                    == GLOBAL.TheWorld.Map:GetPlatformAtPoint(px, pz) then
                ring.AnimState:SetAddColour(ring.placerinst.AnimState:GetAddColour())
            else
                ring.AnimState:SetAddColour(0, 0, 0, 0)
            end
        end
    end

    ring:AddComponent("updatelooper")
    ring.components.updatelooper:AddOnUpdateFn(OnUpdatePlacerHelper)
    ring.placerinst = nil

    return OnUpdatePlacerHelper
end

-- 在场建筑的双同心圆：footprint 小圈 + 联动范围大圈，两者同步点亮。
-- outer_radius 用与 placer 大圈相同的半径；range 仍是原来的距离判定值。
local function MakeBuildingOnEnableHelper(range, helper_footprint, outer_radius, r, g, b)
    return function(inst, enabled, recipename, placerinst)
        if enabled then
            if inst.helper == nil and not inst:HasTag("burnt") then
                local rings = {}
                local function addRing(create_fn)
                    local ring = create_fn()
                    local updatefn = AddPlacerHelperUpdater(inst, ring, range)
                    ring.placerinst = placerinst
                    updatefn(ring)
                    table.insert(rings, ring)
                end
                addRing(function()
                    return CreateFootprintCircle(inst, helper_footprint, r, g, b, true)
                end)
                addRing(function()
                    return CreateHelperRadiusCircle(inst, outer_radius, r, g, b, false)
                end)
                inst.helper = rings
            end
        elseif inst.helper ~= nil then
            for _, ring in ipairs(inst.helper) do
                if ring:IsValid() then ring:Remove() end
            end
            inst.helper = nil
        end
    end
end

local function AddBuildingDeployHelper(definitions)
    for _, definition in ipairs(definitions) do
        for _, prefab_name in ipairs(definition.prefabs) do
            AddPrefabPostInit(prefab_name, function(inst)
                if not GLOBAL.TheNet:IsDedicated() then
                    inst:AddComponent("deployhelper")
                    for _, recipe in ipairs(definition.recipes) do
                        inst.components.deployhelper:AddRecipeFilter(recipe)
                    end
                    if definition.keyfilters ~= nil then
                        for _, key in ipairs(definition.keyfilters) do
                            inst.components.deployhelper:AddKeyFilter(key)
                        end
                    end
                    inst.components.deployhelper.onenablehelper =
                        MakeBuildingOnEnableHelper(
                            definition.range,
                            definition.helper_footprint,
                            definition.outer_radius,
                            definition.colour[1],
                            definition.colour[2],
                            definition.colour[3]
                        )
                end
            end)
        end
    end
end

-- 冰箱/盐盒：造锅时显示双圈；锅/便携锅：造冰箱盐盒时显示双圈（双向联动）
AddBuildingDeployHelper({
    {
        prefabs = { "icebox", "saltbox" },
        recipes = { "cookpot" },
        keyfilters = { "portablecookpot_item" },
        range = COOKPOT_PLACEMENT_RADIUS - ICEBOX_FOOTPRINT,
        helper_footprint = ICEBOX_FOOTPRINT,
        outer_radius = COOKPOT_PLACEMENT_RADIUS,
        colour = { 0, 1, 1 },
    },
    {
        prefabs = { "cookpot", "portablecookpot" },
        recipes = { "icebox", "saltbox" },
        range = ICEBOX_PLACEMENT_RADIUS - COOKPOT_FOOTPRINT,
        helper_footprint = COOKPOT_FOOTPRINT,
        outer_radius = ICEBOX_PLACEMENT_RADIUS,
        colour = { 1, 1, 0 },
    },
})

-- ====== 疙瘩树（高出平均值的树干/大树干）树冠范围 deployhelper ======
local function CreateCanopyDeployHelperRing(inst, canopy_range, r, g, b)
    local ring = CreateHelperRadiusCircle(inst, canopy_range, r, g, b, false)
    ring.AnimState:SetLayer(LAYER_WORLD_BACKGROUND)
    ring.AnimState:SetSortOrder(3)

    local function OnUpdatePlacerHelper()
        if not ring.placerinst:IsValid() then
            ring.components.updatelooper:RemoveOnUpdateFn(OnUpdatePlacerHelper)
            ring.AnimState:SetAddColour(0, 0, 0, 0)
        else
            local x, y, z = inst.Transform:GetWorldPosition()
            local px, py, pz = ring.placerinst.Transform:GetWorldPosition()
            if GLOBAL.distsq(x, z, px, pz) <= canopy_range * canopy_range
                and GLOBAL.TheWorld.Map:GetPlatformAtPoint(x, z)
                    == GLOBAL.TheWorld.Map:GetPlatformAtPoint(px, pz) then
                ring.AnimState:SetAddColour(ring.placerinst.AnimState:GetAddColour())
            else
                ring.AnimState:SetAddColour(0, 0, 0, 0)
            end
        end
    end

    ring:AddComponent("updatelooper")
    ring.components.updatelooper:AddOnUpdateFn(OnUpdatePlacerHelper)
    ring.placerinst = nil

    return ring, OnUpdatePlacerHelper
end

local function MakeCanopyOnEnableHelper(canopy_range, r, g, b)
    return function(inst, enabled, recipename, placerinst)
        if enabled then
            if inst.helper == nil and not inst:HasTag("burnt") then
                local ring, updatefn = CreateCanopyDeployHelperRing(inst, canopy_range, r, g, b)
                ring.placerinst = placerinst
                updatefn(ring)
                inst.helper = ring
            end
        elseif inst.helper ~= nil then
            inst.helper:Remove()
            inst.helper = nil
        end
    end
end

local function AddCanopyDeployHelper(prefab_name, canopy_range, r, g, b)
    AddPrefabPostInit(prefab_name, function(inst)
        if not GLOBAL.TheNet:IsDedicated() then
            inst:AddComponent("deployhelper")
            inst.components.deployhelper.onenablehelper = MakeCanopyOnEnableHelper(canopy_range, r, g, b)
        end
    end)
end

AddCanopyDeployHelper("oceantree_pillar", TUNING.SHADE_CANOPY_RANGE_SMALL, 0, 1, 0)
AddCanopyDeployHelper("watertree_pillar", TUNING.SHADE_CANOPY_RANGE, 50/255, 205/255, 50/255)

-- ====== 攻击范围指示器 ======
-- 在玩家脚下绘制武器攻击范围圈，跟随武器切换动态更新
if GetModConfigData("RANGEINDICATOR_ATTACK_RANGE") ~= false then
    AddPlayerPostInit(function(player)
        if GLOBAL.TheNet:IsDedicated() then return end

        player:DoTaskInTime(0, function()
            if player ~= GLOBAL.ThePlayer then return end

            local attack_ring = nil
            local last_range = 0

            local function UpdateAttackRing()
                if not GLOBAL.ThePlayer:IsValid()
                    or GLOBAL.ThePlayer:HasTag("playerghost") then
                    if attack_ring then
                        attack_ring:Remove()
                        attack_ring = nil
                        last_range = 0
                    end
                    return
                end

                local combat = PlayerUtil:GetCombat()
                local weapon = combat and combat:GetWeapon()
                local range = combat and combat:GetAttackRangeWithWeapon() or 0

                -- 仅手持武器时显示（空手攻击范围 ~2 无显示意义）
                if weapon and range > 0 then
                    if range ~= last_range then
                        if attack_ring then
                            attack_ring:Remove()
                        end
                        attack_ring = CreateHelperRadiusCircle(player, range,
                            ATTACK_COLOUR[1], ATTACK_COLOUR[2], ATTACK_COLOUR[3], false)
                        attack_ring.AnimState:SetSortOrder(2)
                        last_range = range
                    end
                else
                    if attack_ring then
                        attack_ring:Remove()
                        attack_ring = nil
                        last_range = 0
                    end
                end
            end

            local task = player:DoPeriodicTask(ATTACK_PERIOD, UpdateAttackRing)

            local old_OnRemoveEntity = player.OnRemoveEntity
            player.OnRemoveEntity = function(...)
                if task then
                    task:Cancel()
                    task = nil
                end
                if attack_ring then
                    attack_ring:Remove()
                    attack_ring = nil
                end
                if old_OnRemoveEntity then
                    old_OnRemoveEntity(...)
                end
            end

            UpdateAttackRing()
        end)
    end)
end
