-- scripts/Auto/autocraft.lua
-- 自动前置精炼材料制作（借鉴 Lazy Crafting 3842159994 / craftfromstorage）
--
-- 数据链路（按职责分层，彼此只经公开接口衔接）：
--   util/showmeutil + util/insightutil —— 附近箱子内容（对应 finder.lua）
--   util/craftutil                     —— 配方递归规划（对应 planner.lua）
--   Auto/automedal                     —— 勋章操作原语与 craft 上下文（经 ConfigUtil 注册表调用）
--   本模块（Autocraft）                 —— 制作入口统一切前置勋章 / 巧手组
--
-- 本模块由 modmain 通过 modimport 加载（顶层用 AddClassPostConstruct 等 mod API），
-- 以全局 Autocraft 暴露自身。

local CraftUtil = require "util/craftutil"
local ConfigUtil = require "util/configutil"
local InputUtil = require "util/inpututil"
local ItemUtil = require "util/itemutil"
local PlayerUtil = require "util/playerutil"
local LogUtil = require "util/logutil"
local cflog = LogUtil:Register("craftlog", "[EC-AutoCraft]", "自动制作与多级材料悬停")

local Widget = require "widgets/widget"
local Image = require "widgets/image"
local ThreeSlice = require "widgets/threeslice"

Autocraft = {}

local SEARCH_RADIUS = 15

local CONTAINER_CANT = {
    "INLIMBO", "FX", "NOCLICK", "DECOR", "fire", "burnt", "outofreach",
    "mermonly", "mastercookware", "wx78_backupbody", "companion", "portablestorage",
}
local EXCLUDED_PREFABS = {
    chest_mimic = true, meatrack = true, meatrack_hermit = true,
    meatrack_hermit_multi = true, hermitcrab_lightpost = true,
    bookstation = true, fish_box = true,
    wx78_drone_delivery = true, wx78_drone_delivery_small = true,
}
--------------------------------------------------------------------------------
-- 一、附近存储内容（只读自动容器记忆；不自行扫描地面物品或第三方信息模组）
--------------------------------------------------------------------------------

local function IsStorage(e)
    if e == ThePlayer then return false end
    local c = e.replica and e.replica.container
    return c ~= nil and c.type == "chest" and c:CanBeOpened()
        and not e:HasTag("player") and not EXCLUDED_PREFABS[e.prefab]
        and not (e.replica.inventoryitem and e.replica.inventoryitem:IsHeld())
end

-- 附近箱子内容汇总：只读自动容器记忆（CM.GetMemoryCounts），
-- 不扫描地面物品、不读 Insight / Show Me；物品与容器变化由自动容器记忆负责。
-- 返回 { [prefab] = { chest = 数量, ground = 0, more = false } }
local available_cache_time = -1
local available_cache_data = nil
local AVAILABLE_TTL = 0.1

function Autocraft:Available(owner, radius)
    local cacheable = radius == nil and owner == ThePlayer
    if cacheable and available_cache_data ~= nil
        and GetTime() - available_cache_time < AVAILABLE_TTL then
        return available_cache_data
    end
    local out = {}
    if owner == nil or owner.Transform == nil then return out end
    local CM = ConfigUtil:GetChestMemoryAPI()
    if CM == nil or CM.GetMemoryCounts == nil then return out end

    local x, _, z = owner.Transform:GetWorldPosition()
    local r = radius or SEARCH_RADIUS
    for _, e in ipairs(TheSim:FindEntities(x, 0, z, r, { "_container" }, CONTAINER_CANT)) do
        if IsStorage(e) and not e.replica.container:IsOpenedBy(owner) then
            local counts = CM.GetMemoryCounts(e)
            if counts ~= nil then
                for prefab, v in pairs(counts) do
                    local ent = out[prefab]
                    if ent == nil then
                        ent = { chest = 0, ground = 0, more = false }
                        out[prefab] = ent
                    end
                    ent.chest = ent.chest + v
                end
            end
        end
    end
    if cacheable then
        available_cache_data = out
        available_cache_time = GetTime()
    end
    return out
end

--------------------------------------------------------------------------------
-- 二、配方递归规划（委托 util/craftutil）
--------------------------------------------------------------------------------

local function CarriedCount(owner, prefab)
    local inv = owner.replica and owner.replica.inventory
    if inv == nil then return 0 end
    local _, n = inv:Has(prefab, 1, true)
    return n or 0
end

-- 返回 CraftUtil:Plan 结果 { short, gaps, used, crafts = {{recipe, batches}, ...} }（deepest first）
function Autocraft:Plan(owner, recipe, avail, tech, opts)
    local builder = owner and owner.replica and owner.replica.builder
    if builder == nil or recipe == nil then return nil end
    tech = tech or builder:GetTechTrees()
    avail = avail or self:Available(owner)
    opts = opts or {}
    return CraftUtil:Plan(owner, recipe, tech, {
        count = function(prefab)
            local a = avail[prefab]
            return CarriedCount(owner, prefab) + CraftUtil.CountEquipped(prefab)
                + (a and (a.chest + a.ground) or 0)
        end,
        depth = opts.depth,
        fail_fast = opts.fail_fast,
        recs = opts.recs,
        batches = opts.batches,
    })
end

-- 当前配方是否值得走自动制作链：原料不齐但递归后无硬性缺口
-- （含"无需中间制作、直接原料全在附近箱子里"的情况，由 RunCraftChain 先取物再制作）
function Autocraft:ShouldAutoCraft(owner, recipe)
    if owner == nil or recipe == nil or recipe.ingredients == nil or #recipe.ingredients == 0 then
        return false
    end
    local builder = owner.replica.builder
    if builder == nil or builder:IsBusy() or owner:HasTag("busy") then return false end
    if builder:HasIngredients(recipe) then return false end
    if not CraftUtil:FetchableKind(owner, recipe) then return false end
    local plan = self:Plan(owner, recipe)
    if plan == nil or next(plan.short) ~= nil then return false end
    return true
end

-- 总配方（含中间配方递归展开）对某材料的需求总数，供右键取物按总需求一次取齐
function Autocraft:TotalIngredientNeed(recipe, prefab)
    if recipe == nil or prefab == nil or ThePlayer == nil then return 0 end
    local builder = ThePlayer.replica and ThePlayer.replica.builder
    if builder == nil then return 0 end
    local tech = builder:GetTechTrees()
    local total = 0
    local visiting = {}
    local function expand(rec, batches, depth)
        if rec == nil or rec.ingredients == nil or depth > 5 or visiting[rec.name] then return end
        visiting[rec.name] = true
        for _, ing in ipairs(rec.ingredients) do
            local need = batches * CraftUtil:NeedAmount(builder, ing)
            if ing.type == prefab then
                total = total + need
            else
                local sub = CraftUtil:IngredientRecipe(builder, ing.type, tech)
                if sub ~= nil then
                    expand(sub, math.ceil(need / math.max(sub.numtogive or 1, 1)), depth + 1)
                end
            end
        end
        visiting[rec.name] = nil
    end
    expand(recipe, 1, 0)
    return total
end

-- 连点去重：客户端 builder:IsBusy() 回传滞后、CraftUtil:IsCrafting() 立即反映本地动画，
-- 再加一个短窗防同一帧/连续点击重复发 MakeRecipeFromMenu RPC 导致额外制作
local last_craft_click = -1
local CRAFT_CLICK_DEDUPE = 0.35
local function CanFireCraftClick(owner)
    if owner ~= ThePlayer then return false end
    local now = GetTime()
    if now - last_craft_click < CRAFT_CLICK_DEDUPE then return false end
    if owner:HasTag("busy") or CraftUtil:IsCrafting() then return false end
    local builder = owner.replica and owner.replica.builder
    if builder == nil or builder:IsBusy() then return false end
    last_craft_click = now
    return true
end

--------------------------------------------------------------------------------
-- 三、制作按钮 hook：制作前置材料时切巧手，真正做 build_tag 配方时切勋章
--------------------------------------------------------------------------------
-- 制作联动沿用 automedal 的「联动→缺项回退」写法（同 DEVOUR / thorny 联动）：
--   前置勋章 + 巧手组联动成立的条件 = 配方有 builder_tag、非角色自带、且前置勋章在手/已生效；
--   融合箱两者共存，单勋章槽前置优先；缺前置则联动不成立，回退到只切巧手组。
local function EquipCraftMedals(recipe)
    if not TUNING.FUNCTIONAL_MEDAL_IS_OPEN then return end
    local api = ConfigUtil:GetAutoMedalAPI()
    if api == nil then return end
    local bt = recipe and recipe.builder_tag
    local prefabs = bt and api.GetMedalsByPlayerTag(bt) or nil
    local inherent_tag = bt and ThePlayer and PlayerUtil:HasInherentTag(bt) or false
    local equipped = api.GetEquippedMedal()

    if bt and prefabs and not inherent_tag
        and (PlayerUtil:HasBuilderTagFromMedal(bt, equipped) or api.FindMedal(prefabs) ~= nil) then
        -- 联动先登记动作上下文，融合箱补巧手时不把刚换入的前置勋章顶出去
        api.SetCraftContext(prefabs)
        if not PlayerUtil:HasBuilderTagFromMedal(bt, equipped) then
            api.AutoEquipMedal(prefabs)
            equipped = api.GetEquippedMedal()
        end
        if equipped and ItemUtil:HasTag(equipped, "multivariate_certificate") then
            api.EquipHandyCraftMedal()
        end
        return
    end
    -- 无前置需求 / 缺前置勋章：回退到只切巧手组
    api.EquipHandyCraftMedal()
end

-- 返回能提供 builder_tag 的前置勋章 prefabs（在手但未佩戴生效时）；否则 nil。
-- 与 PlayerUtil:HasBuilderTagFromMedal 的区别：后者只判断"已佩戴勋章是否已生效"，
-- 这里判断"能否自动装备出该 tag"（含箱内插章/零散单勋章）。
local medal_tag_cache = {}
local MEDAL_CACHE_TTL = 0.2
local function GetBuilderTagMedalPrefabs(builder_tag)
    if builder_tag == nil or ThePlayer == nil or ThePlayer:HasTag(builder_tag) then
        return nil
    end
    local now = GetTime()
    local c = medal_tag_cache[builder_tag]
    if c ~= nil and now - c.time < MEDAL_CACHE_TTL then
        return c.prefabs
    end
    local api = ConfigUtil:GetAutoMedalAPI()
    local prefabs = api ~= nil and api.GetMedalsByPlayerTag(builder_tag) or nil
    local result = nil
    if prefabs ~= nil and #prefabs > 0 and api.FindMedal(prefabs) ~= nil then
        result = prefabs
    end
    medal_tag_cache[builder_tag] = { time = now, prefabs = result }
    return result
end

-- 复用动作那套"先装备勋章、再发送动作"的时序（RegisterDoActionInterceptor 先
-- AutoEquipMedal 再交回官方发动作 RPC）：把切勋章从 MakeRecipeFromMenu 的
-- SendRPCToServer 钩里拆出来，点击时先独立发装备 RPC，等服务端回传 builder_tag
-- 生效（装备已落地）后，再单独发制作 RPC。这样两步是两次独立发送、有先后间隔，
-- 服务端处理制作 RPC 时 CanLearn 已为真；同时绕过 DoRecipeClick 的客户端
-- knows/CanPrototypeRecipe 预判（tag 未同步会误判 NO_TECH 吞掉点击）。
local function EquipBuilderTagThen(owner, recipe, skin)
    local builder = owner.replica and owner.replica.builder
    if builder == nil then return false end
    local bt = recipe.builder_tag
    local function do_make()
        if not owner:IsValid() then return end
        if recipe.placer == nil then
            builder:MakeRecipeFromMenu(recipe, skin)
        elseif owner.components.playercontroller ~= nil then
            builder:BufferBuild(recipe.name)
            if builder:IsBuildBuffered(recipe.name) then
                owner.components.playercontroller:StartBuildPlacementMode(recipe, skin)
            end
        end
    end

    EquipCraftMedals(recipe)
    if owner:HasTag(bt) then
        do_make()
        return true
    end

    -- 只等 tag 回传生效，不引入 busy / still_valid 闸门；有界一次性任务链，可回收
    local tries = 0
    local function wait_tag()
        tries = tries + 1
        if not owner:IsValid() then return end
        if owner:HasTag(bt) then
            do_make()
        elseif tries < 40 then
            owner:DoTaskInTime(0.05, wait_tag)
        end
    end
    owner:DoTaskInTime(0.05, wait_tag)
    return true
end

local function WaitNotBusy(owner, timeout)
    local builder = owner and owner.replica and owner.replica.builder
    if builder == nil then return false end
    local t = 0
    local limit = timeout or 4
    while t < limit do
        if owner:IsValid() and not owner:HasTag("busy") and not builder:IsBusy() then
            return true
        end
        Sleep(FRAMES)
        t = t + FRAMES
    end
    return owner:IsValid() and not builder:IsBusy()
end

-- 与 Better Crafting（3338199971 useSkins）一致：制作产物沿用玩家最近为该配方选用的皮肤
local function GetRecipeSkin(recipe)
    if recipe == nil or Profile == nil or Profile.GetLastUsedSkinForItem == nil then return nil end
    local key = recipe.name or recipe.product
    return Profile:GetLastUsedSkinForItem(key)
        or (recipe.product ~= nil and Profile:GetLastUsedSkinForItem(recipe.product) or nil)
end

-- 前置链最后一步前先切好 builder_tag 勋章并等 tag 回传，避免 AutoEquipMedal
-- 与制作 RPC 同帧发出导致服务端 CanLearn 尚为假（NO_TECH）
local function EnsureBuilderTagMedal(owner, recipe)
    EquipCraftMedals(recipe)
    local bt = recipe and recipe.builder_tag
    if bt == nil or owner:HasTag(bt) or PlayerUtil:HasInherentTag(bt) == true then return true end
    for _ = 1, 40 do
        if not owner:IsValid() then return false end
        if owner:HasTag(bt) then return true end
        Sleep(FRAMES)
    end
    return owner:IsValid() and owner:HasTag(bt)
end

-- 从附近容器记忆补齐配方直接原料缺口（服务端取物为权威，取不到就不发 doomed RPC）
local function RetrieveMissingIngredients(owner, recipe)
    local builder = owner.replica and owner.replica.builder
    local inv = owner.replica and owner.replica.inventory
    if builder == nil or inv == nil then return false end
    local CM = ConfigUtil:GetChestMemoryAPI()
    if CM ~= nil and CM.FindAndRetrieve ~= nil then
        for _, ing in ipairs(recipe.ingredients or {}) do
            local need = CraftUtil:NeedAmount(builder, ing)
            local _, have = inv:Has(ing.type, need, true)
            local missing = need - (have or 0)
            if missing > 0 then
                CM.FindAndRetrieve(ing.type, missing)
            end
        end
    end
    for _ = 1, 60 do
        if not owner:IsValid() then return false end
        if builder:HasIngredients(recipe) then return true end
        Sleep(FRAMES)
    end
    return owner:IsValid() and builder:HasIngredients(recipe)
end

local function RunCraftChain(owner, recipe, crafts)
    local builder = owner and owner.replica and owner.replica.builder
    if builder == nil then return end
    for i, step in ipairs(crafts) do
        if not (owner:IsValid() and not owner:HasTag("playerghost")) then return end
        if not WaitNotBusy(owner) then return end
        EquipCraftMedals(step.recipe)
        for _ = 1, (step.batches or 1) do
            if not WaitNotBusy(owner) then return end
            CraftUtil:UnequipFor(owner, step.recipe)
            builder:MakeRecipeFromMenu(step.recipe, GetRecipeSkin(step.recipe))
        end
    end
    -- 最后一步才是目标配方：先确保前置勋章已生效、直接原料已取齐，再发制作 RPC
    if not WaitNotBusy(owner) then return end
    if not EnsureBuilderTagMedal(owner, recipe) then return end
    if not RetrieveMissingIngredients(owner, recipe) then return end
    CraftUtil:UnequipFor(owner, recipe)
    builder:MakeRecipeFromMenu(recipe, GetRecipeSkin(recipe))
end

local THREAD_ID = "ec_autocraft_worker"
local craft_running = false

function Autocraft:RunRecipe(owner, recipe)
    if owner ~= ThePlayer or craft_running then return false end
    local plan = self:Plan(owner, recipe)
    if plan == nil or next(plan.short) ~= nil then return false end
    craft_running = true
    owner:StartThread(function()
        Sleep(0)
        RunCraftChain(owner, recipe, plan.crafts)
        craft_running = false
    end).id = THREAD_ID
    return true
end

-- 该配方在当前全局科技下是否会解锁原型（Better Crafting 3338199971 can_prototype 口径）
local function IsPrototypeRecipe(builder, recipe)
    if recipe == nil or recipe.nounlock then return false end
    return CanPrototypeRecipe(recipe.level, builder:GetTechTrees())
        and not builder:KnowsRecipe(recipe)
        and builder:CanLearn(recipe.name)
end

-- 与官方 UpdateBuildButton 一致地更新按钮文字与底板宽度
local function SetBuildButtonText(button, text)
    button:SetText(text)
    local w = button.text:GetRegionSize()
    button.image:ScaleToSize(Clamp(w + 50, 145, 300), 65)
end

-- 库存有对应 builder_tag 的勋章（未佩戴）时，官方/勋章模组会把按钮隐藏、
-- 只显示"佩戴虫木勋章解锁！"；手动佩戴后刷新配方会清掉提示并解锁，
-- 这里只补上"库存有章即默认解锁"，点击仍走下面的"先切勋章再制作"链路。
local function TryUnlockMedalBuildButton(self, root, button, recipe)
    if button == nil or recipe == nil or self.owner ~= ThePlayer or TheInput:ControllerAttached() then return end
    local bt = recipe.builder_tag
    if bt == nil or self.owner:HasTag(bt) then return end
    local meta = self.data and self.data.meta
    if meta ~= nil and meta.hide_due_to_missing_skin then return end

    local ingredients = self.ingredients
    local hint = ingredients ~= nil and ingredients.hint_tech_ingredient or nil
    if hint ~= nil and hint ~= string.upper(bt) then return end
    if button.shown then return end
    if PlayerUtil:HasInherentTag(bt) == true or GetBuilderTagMedalPrefabs(bt) == nil then return end

    if hint ~= nil then ingredients.hint_tech_ingredient = nil end
    if root.teaser ~= nil then root.teaser:Hide() end
    local buttonstr = (recipe.actionstr ~= nil and STRINGS.UI.CRAFTING.RECIPEACTION[recipe.actionstr])
        or STRINGS.UI.CRAFTING.BUILD
    SetBuildButtonText(button, buttonstr)
    button:Enable()
    button:Show()
end

-- 当前详情面板选中的总配方，供右键取物按总配方需求量一次取齐
local _root_recipe = nil
function Autocraft.GetRootRecipe()
    return _root_recipe
end

local function InstallBuildButtonHook()
    AddClassPostConstruct("widgets/redux/craftingmenu_details", function(details)
        local OldUpdateBuildButton = details.UpdateBuildButton
        details.UpdateBuildButton = function(self, ...)
            local r = OldUpdateBuildButton(self, ...)
            -- build_button_root 每次 PopulateRecipeDetailPanel 都会重建，故在
            -- UpdateBuildButton 里按 root 幂等包装当前 button.onclick。
            local root = self.build_button_root
            local button = root ~= nil and root.button or nil
            local recipe = self.data and self.data.recipe
            _root_recipe = recipe
            TryUnlockMedalBuildButton(self, root, button, recipe)
            if button ~= nil and button.onclick ~= nil and not root.cfs_autocraft_wrapped then
                root.cfs_autocraft_wrapped = true
                local onclick = button.onclick
                button:SetOnClick(function()
                    local recipe = self.data and self.data.recipe
                    if recipe ~= nil and self.owner == ThePlayer and CanFireCraftClick(self.owner) then
                        -- Better Crafting unequip：所缺原料正佩戴在装备栏时先卸下，落地后再点制作
                        local equip_item = CraftUtil:FindEquippedIngredient(self.owner, recipe)
                        if equip_item ~= nil then
                            self.owner.replica.inventory:ControllerUseItemOnSelfFromInvTile(equip_item)
                            return
                        end
                        -- 材料不齐且可前置精炼：先做前置材料（切巧手），最后一步才切勋章
                        if Autocraft:ShouldAutoCraft(self.owner, recipe) then
                            if Autocraft:RunRecipe(self.owner, recipe) then return end
                        else
                            -- 材料齐全但 builder_tag 未生效：先独立装备勋章，等 tag 生效再发制作 RPC
                            local builder_tag = recipe.builder_tag
                            if builder_tag ~= nil and PlayerUtil:HasInherentTag(builder_tag) ~= true then
                                local prefabs = GetBuilderTagMedalPrefabs(builder_tag)
                                if prefabs ~= nil then
                                    EquipBuilderTagThen(self.owner, recipe,
                                        self.skins_spinner and self.skins_spinner:GetItem())
                                    return
                                end
                            end
                            EquipCraftMedals(recipe)
                        end
                    end
                    return onclick()
                end)
            end

            -- 原材料解锁原型的标记 / 卸下装备栏原料提示（对齐官方 PROTOTYPE_INGREDIENT 与 Better Crafting）
            if button ~= nil and recipe ~= nil and self.owner == ThePlayer then
                local builder = self.owner.replica and self.owner.replica.builder
                if builder ~= nil and not builder:IsBusy() then
                    local equip_item = CraftUtil:FindEquippedIngredient(self.owner, recipe)
                    if equip_item ~= nil then
                        local name = STRINGS.NAMES[string.upper(equip_item.prefab)] or equip_item.prefab
                        SetBuildButtonText(button, STRINGS.ACTIONS.UNEQUIP.GENERIC .. " " .. name)
                        button:Enable()
                        button:Show()
                        if root.teaser ~= nil then root.teaser:Hide() end
                    elseif button.shown then
                        local plan = Autocraft:Plan(self.owner, recipe)
                        if plan ~= nil then
                            for _, step in ipairs(plan.crafts) do
                                if IsPrototypeRecipe(builder, step.recipe) then
                                    SetBuildButtonText(button, STRINGS.UI.CRAFTING.PROTOTYPE_INGREDIENT)
                                    break
                                end
                            end
                        end
                    end
                end
            end
            return r
        end
    end)
end

--------------------------------------------------------------------------------
-- 三·五、制作栏常驻 / 路过科技不换页 / 无条件全配方显示
--------------------------------------------------------------------------------
-- 借鉴 3156267875「显示所有配方」：
--   · 制作栏与背包不随关闭隐藏，路过科技站不重置当前制作页（默认开启）
--   · ApplyFilters 期间把本分组内、本角色可学的 hide 配方补回网格，
--     不塞入其他分组或其他角色专属配方

-- 客户端 Builder:CanLearn 已经检查 builder_tag / builder_skill（经 skilltreeupdater），
-- 因此按 CanLearn 判定即可保留本角色已激活技能树配方、拦掉其他角色与未解锁配方。
local function RecipeAllowedInMenu(builder, recipe)
    if recipe == nil then return false end
    if builder == nil then return true end
    if builder:CanLearn(recipe.name) then return true end
    return recipe.builder_tag ~= nil and GetBuilderTagMedalPrefabs(recipe.builder_tag) ~= nil
end

local function InstallCraftingMenuUXHook()
    local Controls = require "widgets/controls"
    local oldHide = Controls.HideCraftingAndInventory
    local null = function() end
    function Controls:HideCraftingAndInventory(...)
        local oldMenuHide = self.craftingmenu ~= nil and self.craftingmenu.Hide or nil
        local oldInvHide = self.inv ~= nil and self.inv.Hide or nil
        if oldMenuHide ~= nil then self.craftingmenu.Hide = null end
        if oldInvHide ~= nil then self.inv.Hide = null end
        oldHide(self, ...)
        if oldMenuHide ~= nil then self.craftingmenu.Hide = oldMenuHide end
        if oldInvHide ~= nil then self.inv.Hide = oldInvHide end
    end

    AddClassPostConstruct("widgets/redux/craftingmenu_widget", function(self)
        local oldRefresh = self.Refresh
        function self:Refresh(tech_tree_changed)
            self._ec_refreshing = true
            oldRefresh(self, tech_tree_changed)
            self._ec_refreshing = nil
        end

        local oldOnCraftingMenuOpen = self.OnCraftingMenuOpen
        function self:OnCraftingMenuOpen(...)
            if self._ec_refreshing then return end
            return oldOnCraftingMenuOpen(self, ...)
        end

        if self.crafting_station_filter ~= nil then
            self.crafting_station_filter.Hide = function(f) f:Show() end
        end

        -- 在官方 ApplyFilters 调用 IsCraftingOpen() 的瞬间补回 hide 配方，
        -- 使紧随其后的 UpdateRecipeGrid 一次刷新到位，避免二次重建网格
        local widget = self
        local oldApplyFilters = self.ApplyFilters
        local oldIsCraftingOpen = self.crafting_hud.IsCraftingOpen
        function self:ApplyFilters(...)
            self._ec_applying_filters = true
            oldApplyFilters(self, ...)
            self._ec_applying_filters = nil
        end
        function self.crafting_hud:IsCraftingOpen(...)
            if widget._ec_applying_filters and widget.owner == ThePlayer
                and widget.filtered_recipes ~= nil and self.valid_recipes ~= nil then
                local builder = widget.owner.replica and widget.owner.replica.builder
                local current_filter = widget.current_filter_name
                local filter_recipes = (current_filter ~= nil and CRAFTING_FILTERS[current_filter] ~= nil)
                    and FunctionOrValue(CRAFTING_FILTERS[current_filter].default_sort_values) or nil
                -- 官方 EVERYTHING / 角色栏会直接放出全部 hide 与技能树配方，这里先剔除不允许的
                for i = #widget.filtered_recipes, 1, -1 do
                    local data = widget.filtered_recipes[i]
                    if data ~= nil and not RecipeAllowedInMenu(builder, data.recipe) then
                        table.remove(widget.filtered_recipes, i)
                    end
                end
                local in_filtered = {}
                for _, data in ipairs(widget.filtered_recipes) do
                    if data ~= nil and data.recipe ~= nil then
                        in_filtered[data.recipe.name] = true
                    end
                end
                for i, name in metaipairs(widget.sort_class) do
                    if not in_filtered[name] then
                        local data = self.valid_recipes[name]
                        local recipe = data ~= nil and data.recipe or nil
                        if data ~= nil and data.meta ~= nil and recipe ~= nil
                            and data.meta.build_state == "hide"
                            and not data.meta.hide_due_to_missing_skin
                            and (filter_recipes == nil or filter_recipes[name] ~= nil)
                            and widget:IsRecipeValidForSearch(name)
                            and RecipeAllowedInMenu(builder, recipe) then
                            table.insert(widget.filtered_recipes, data)
                        end
                    end
                end
            end
            return oldIsCraftingOpen(self, ...)
        end
    end)
end

--------------------------------------------------------------------------------
-- 四、可逐层悬停展开的材料 widget
--------------------------------------------------------------------------------
-- 官方 IngredientUI 仅在 meta.can_build 时展开一层子材料；这里放宽为按配方存在性
-- 逐层展开（含深度上限与环检测）。材料图标右键取物统一由 autocontainer 处理。
-- 不在此处计算配方能否制作：按钮状态与科技站判定全部交服务器/官方。

local POPUP_MAX_DEPTH = 4
local POPUP_CRAFTING_ATLAS = "images/crafting_menu.xml"
local ec_popups = {} -- { owner, popup, depth }，按深度形成一条焦点链
local ec_building_nested_popup = 0 -- 构造嵌套材料弹窗期间禁止 SetRecipe 清理祖先链

local function PopupChainStr()
    local parts = {}
    for _, e in ipairs(ec_popups) do
        parts[#parts + 1] = string.format("d%d:%s(owner_focus=%s)",
            e.depth, tostring(e.owner ~= nil and e.owner._ec_prefab or "?"),
            tostring(e.owner ~= nil and e.owner.focus or false))
    end
    return #parts > 0 and table.concat(parts, ",") or "empty"
end

local function KillPopupEntry(entry, reason)
    cflog:Log("KILL", "t=%.2f reason=%s d=%d prefab=%s chain_before=%s",
        GetTime(), tostring(reason), entry.depth,
        tostring(entry.owner ~= nil and entry.owner._ec_prefab or "?"), PopupChainStr())
    if entry.popup ~= nil then
        entry.popup:Kill()
        entry.popup = nil
    end
    if entry.owner ~= nil then entry.owner._ec_sub_popup = nil end
    for i, e in ipairs(ec_popups) do
        if e == entry then table.remove(ec_popups, i); break end
    end
end

-- 只清掉 start 及更深层的弹窗，保留祖先链（用于单层材料刷新后局部重建）
local function KillPopupEntriesFrom(start, reason)
    for i = #ec_popups, start or 1, -1 do
        KillPopupEntry(ec_popups[i], reason)
    end
end

local function ClearAllPopups(reason)
    cflog:Log("CLEAR", "t=%.2f reason=%s chain_before=%s", GetTime(), tostring(reason), PopupChainStr())
    KillPopupEntriesFrom(1, "clear")
end

-- 焦点落到 depth 层某个材料时：清掉同层其他材料的弹窗与所有更深层弹窗，
-- 仅保留更浅层（祖先链）弹窗，避免切换材料或逐层回退时残留旧显示
local function PrunePopupsForFocus(depth, owner)
    for i = #ec_popups, 1, -1 do
        local e = ec_popups[i]
        if e.depth > depth or (e.depth == depth and e.owner ~= owner) then
            KillPopupEntry(e, "prune")
        end
    end
end

local function WidgetLabel(w)
    if w == nil then return "nil" end
    return string.format("%s(prefab=%s,focus=%s)", tostring(w.name),
        tostring(w._ec_prefab or "?"), tostring(w.focus or false))
end

-- IngredientUI 继承 ImageButton，实际命中/焦点控件常是它的子控件 self.image（Image），
-- 所以必须向上遍历父链同时匹配 e.owner 子树和 e.popup 子树，只比 e.owner 本身会秒清菜单。
local function WidgetInPopupChain(w)
    local cur = w
    while cur ~= nil do
        for _, e in ipairs(ec_popups) do
            if cur == e.owner or cur == e.popup then return true end
        end
        cur = cur.parent
    end
    return false
end

-- 菜单保留判据：以光标下真实 HUD 控件（与官方 DoHoverFocusUpdate 同源的
-- entitiesundermouse[1].widget）是否属于本链为准，而不是只看焦点归属。
-- 失焦边沿里残留的 focus 标记、或左键制作刷新同帧焦点尚未转移，都会让纯焦点判据
-- 恒为 true，导致鼠标从子菜单移开后整条多级菜单不消失。
local function AnyPopupRelevant()
    local hovered = InputUtil:GetHoverWidget()
    if hovered ~= nil and hovered.parent ~= nil then
        return WidgetInPopupChain(hovered)
    end
    -- 光标下没有有效 HUD 控件（移出菜单 / SetRecipe 刷新同帧 entitiesundermouse 未重算）：
    -- 仅当焦点仍停留在本链时保留，避免制作刷新瞬间误清整条链
    return WidgetInPopupChain(InputUtil:GetFocusedWidget())
end

local function CleanupPopupsIfIrrelevant(owner)
    if #ec_popups == 0 then return end
    cflog:Log("LOSE", "t=%.2f d=%s prefab=%s chain=%s", GetTime(),
        tostring(owner ~= nil and owner._ec_depth or "?"),
        tostring(owner ~= nil and owner._ec_prefab or "?"), PopupChainStr())
    local relevant = AnyPopupRelevant()
    cflog:Log("CHECK", "t=%.2f relevant=%s hover=%s focus=%s chain=%s", GetTime(),
        tostring(relevant), WidgetLabel(InputUtil:GetHoverWidget()),
        WidgetLabel(InputUtil:GetFocusedWidget()), PopupChainStr())
    if not relevant then ClearAllPopups("no_focus_after_lose") end
end

-- 通道 K：仅当弹窗链存活时核对光标是否仍在链内。官方在 focus_locked /
-- tracking_mouse=false（左键制作后）时不再刷新悬停焦点，单靠 OnLoseFocus 边沿会漏掉移出。
InputUtil:RegisterUpdateHandler(10, function()
    if #ec_popups == 0 then return end
    if AnyPopupRelevant() then return end
    cflog:Log("HOVEROUT", "t=%.2f hover=%s focus=%s chain=%s", GetTime(),
        WidgetLabel(InputUtil:GetHoverWidget()), WidgetLabel(InputUtil:GetFocusedWidget()),
        PopupChainStr())
    ClearAllPopups("hover_out_of_chain")
end)

local function IsRealPrefab(prefab)
    return type(prefab) == "string" and prefab ~= ""
        and not IsCharacterIngredient(prefab)
        and prefab:sub(-9) ~= "_material"
end

-- 弹窗挂在同父容器下并按材料自身局部坐标定位（借鉴 2973455580 / containersort.lua）
local function OpenIngredientPopup(self, recipe, depth, visiting)
    local prefab = self._ec_prefab or (recipe and recipe.name)
    cflog:Log("GAIN", "t=%.2f d=%d prefab=%s recipe=%s focus=%s chain=%s", GetTime(),
        depth, tostring(prefab), tostring(recipe ~= nil and recipe.name or "nil"),
        tostring(self.focus), PopupChainStr())
    -- 无论当前材料能否继续展开，只要焦点回到较浅层，更深层弹窗都要先收掉
    PrunePopupsForFocus(depth, self)
    if recipe == nil or recipe.ingredients == nil or #recipe.ingredients == 0 then
        cflog:Log("ABORT", "no_recipe prefab=%s", tostring(prefab)); return
    end
    if depth > POPUP_MAX_DEPTH then
        cflog:Log("ABORT", "max_depth d=%d prefab=%s", depth, tostring(prefab)); return
    end
    if visiting[prefab] then
        cflog:Log("ABORT", "cycle prefab=%s", tostring(prefab)); return
    end
    if self.owner ~= ThePlayer or self.parent == nil then
        cflog:Log("ABORT", "no_owner_or_parent prefab=%s", tostring(prefab)); return
    end

    local parent = self.parent
    if self._ec_sub_popup ~= nil then
        for i, e in ipairs(ec_popups) do
            if e.owner == self then KillPopupEntry(e, "reopen"); break end
        end
    end

    local CraftingMenuIngredients = require "widgets/redux/craftingmenu_ingredients"
    local popup = parent:AddChild(Widget("ec_sub_ingredients"))
    popup:MoveToFront()
    local bg = popup:AddChild(ThreeSlice(resolvefilepath(POPUP_CRAFTING_ATLAS), "popup_end.tex", "popup_short.tex"))
    ec_building_nested_popup = ec_building_nested_popup + 1
    local ok, ingredients = pcall(function()
        return popup:AddChild(CraftingMenuIngredients(self.owner, 4, recipe, 1.5))
    end)
    ec_building_nested_popup = math.max(0, ec_building_nested_popup - 1)
    if not ok or ingredients == nil then
        cflog:Log("ABORT", "build_failed d=%d prefab=%s err=%s", depth, tostring(prefab), tostring(ingredients))
        popup:Kill()
        return
    end
    if self.parent ~= parent then
        cflog:Log("ABORT", "parent_killed d=%d prefab=%s", depth, tostring(prefab))
        popup:Kill()
        return
    end
    bg:ManualFlow(math.min(5, ingredients.num_items), true)
    local pos = self:GetLocalPosition()
    -- 背景与材料图标均为 67px 高；略小于背景高度即可让边框轻微相叠、
    -- 图标互不遮挡，同时避免逐层累计间距过大顶出屏幕
    local _, bg_h = bg.startcap:GetSize()
    local dy = (bg_h or 67) - 3
    popup:SetPosition(pos.x, pos.y - dy)
    popup:SetScale(1.0)
    self._ec_sub_popup = popup
    ec_popups[#ec_popups + 1] = {
        owner = self, popup = popup, depth = depth,
        recipe = recipe, visiting = visiting, ingredients = ingredients,
    }

    local child_visiting = {}
    for k, v in pairs(visiting) do child_visiting[k] = v end
    child_visiting[prefab] = true
    local child_lines = {}
    for _, w in ipairs(ingredients.ingredient_widgets or {}) do
        w._ec_depth = depth + 1
        w._ec_visiting = child_visiting
        child_lines[#child_lines + 1] = string.format("%s(has_sub=%s)",
            tostring(w._ec_prefab), tostring(w.ongainfocus ~= nil))
    end
    cflog:Log("OPEN", "t=%.2f d=%d prefab=%s pos=(%.1f,%.1f) parent=%s children=[%s] chain=%s",
        GetTime(), depth, tostring(prefab), pos.x, pos.y, tostring(parent.name),
        table.concat(child_lines, ","), PopupChainStr())
end

Autocraft._OpenIngredientPopup = OpenIngredientPopup

-- 参照 Better Crafting（3338199971）的 considerRecipe：按全局科技树（builder:GetTechTrees，
-- 含附近所有科技站）而非当前配方详情的 meta.build_state 判定前置配方能否制作。
-- 这样需要别的科技站制作的前置材料也能左键直接发起制作，服务端再做最终权威校验。
local function CanCraftIngredientRecipe(owner, recipe)
    if recipe == nil or recipe.ingredients == nil or #recipe.ingredients == 0 or recipe.placer ~= nil then
        return false
    end
    local builder = owner and owner.replica and owner.replica.builder
    if builder == nil or owner:HasTag("busy") or builder:IsBusy() then return false end
    if not CraftUtil:FetchableKind(owner, recipe) then return false end
    -- 显式核对技能树激活状态（Better Crafting considerRecipe 口径），
    -- 避免客户端 skilltreeupdater 未就绪时放出无法制作的角色技能树配方
    local updater = owner.components and owner.components.skilltreeupdater
    if recipe.builder_skill ~= nil and not (updater and updater:IsActivated(recipe.builder_skill)) then
        return false
    end
    if recipe.no_builder_skill ~= nil and updater and updater:IsActivated(recipe.no_builder_skill) then
        return false
    end
    local can_learn = builder:CanLearn(recipe.name)
        or (recipe.builder_tag ~= nil and GetBuilderTagMedalPrefabs(recipe.builder_tag) ~= nil)
    return builder:KnowsRecipe(recipe)
        or (CanPrototypeRecipe(recipe.level, builder:GetTechTrees()) and can_learn)
end

local function InstallIngredientUIHook()
    AddClassPostConstruct("widgets/ingredientui", function(self, atlas, image, num_need, num_found,
        has_enough, name, owner, recipe_type, quant_text_scale, ingredient_recipe)
        local prefab = IsRealPrefab(self.recipe_type) and self.recipe_type or nil
        self._ec_prefab = prefab
        if prefab == nil then return end

        if not self:IsEnabled() then self:Enable() end
        self.AllowOnControlWhenSelected = true

        local builder = owner ~= nil and owner.replica and owner.replica.builder or nil
        if builder == nil then
            cflog:Log("NOSUB", "prefab=%s reason=no_builder", prefab); return
        end
        -- 未解锁配方仍要能展开二级菜单（纯显示），但显示回退必须过与制作网格同一道
        -- RecipeAllowedInMenu 闸门，避免其他角色借 DisplayRecipe 看到威尔逊炼金转化等技能树配方；
        -- 实际点击制作另由 CanCraftIngredientRecipe 严格把关
        local sub = CraftUtil:IngredientRecipe(builder, prefab, builder:GetTechTrees())
        if sub == nil or not RecipeAllowedInMenu(builder, sub) then
            sub = CraftUtil:DisplayRecipe(prefab, function(r) return RecipeAllowedInMenu(builder, r) end)
        end
        if sub == nil or sub.ingredients == nil or #sub.ingredients == 0 then
            cflog:Log("NOSUB", "prefab=%s reason=no_recipe", prefab); return
        end

        -- 原材料解锁原型的标记：官方只在 ingredient_recipe.meta.can_build 且
        -- build_state == "prototype" 时挂 ingredient_prototype.tex；EC 放宽了子配方
        -- 点击制作，这里按全局科技树补上原型徽标与提示。
        if CanCraftIngredientRecipe(owner, sub) then
            local is_proto = IsPrototypeRecipe(builder, sub)
            local atlas = resolvefilepath(POPUP_CRAFTING_ATLAS)
            local tex = is_proto and "ingredient_prototype.tex" or "ingredient_craft.tex"
            if self.fg == nil or self.fg.texture == "ingredient_lock.tex" then
                self.fg = self.image:AddChild(Image(atlas, tex))
                self.fg:ScaleToSize(self.ing:GetSize())
                local tip = is_proto and STRINGS.UI.CRAFTING.PROTOTYPE
                    or (sub.actionstr ~= nil and STRINGS.UI.CRAFTING.RECIPEACTION[sub.actionstr]
                        or STRINGS.UI.CRAFTING.BUILD)
                self:SetTooltip(tostring(self:GetTooltip()) .. "\n"
                    .. TheInput:GetLocalizedControl(TheInput:GetControllerID(), CONTROL_PRIMARY)
                    .. ": " .. tip)
            elseif is_proto and self.fg.texture ~= "ingredient_prototype.tex" then
                self.fg:SetTexture(atlas, "ingredient_prototype.tex")
            end
        end

        -- 左键制作前置材料：官方 IngredientUI 只在 meta.can_build（当前科技站）时挂 onclick，
        -- 前置配方属于别的科技站时 build_state 为 hint/hide，左键无响应。
        -- 这里按 Better Crafting 口径补上 onclick，直接发 MakeRecipeFromMenu 绕过 DoRecipeClick 的 knows 预判；
        -- 若自身材料也缺，则走自动前置精炼链。
        local old_onclick = self.onclick
        self.onclick = function(...)
            if owner == ThePlayer and CanFireCraftClick(owner) and CanCraftIngredientRecipe(owner, sub) then
                local b = owner.replica.builder
                if b:HasIngredients(sub) then
                    owner:StartThread(function()
                        CraftUtil:UnequipFor(owner, sub)
                        if not owner:IsValid() then return end
                        if sub.builder_tag ~= nil and not owner:HasTag(sub.builder_tag)
                            and GetBuilderTagMedalPrefabs(sub.builder_tag) ~= nil then
                            EquipBuilderTagThen(owner, sub, GetRecipeSkin(sub))
                        else
                            EquipCraftMedals(sub)
                            cflog:Log("LMB", "prefab=%s recipe=%s make_direct", prefab, tostring(sub.name))
                            b:MakeRecipeFromMenu(sub, GetRecipeSkin(sub))
                        end
                    end)
                    return
                elseif Autocraft:ShouldAutoCraft(owner, sub) then
                    if Autocraft:RunRecipe(owner, sub) then return end
                end
            end
            if old_onclick ~= nil then return old_onclick(...) end
        end

        -- 官方未设 ingredient_recipe 时会 Select() 禁用焦点；这里取消选中以启用悬停展开
        self:Unselect()
        self:Enable()
        -- 清空官方 IngredientUI 的 ongainfocus/onlosefocus，抑制其自带单层子材料弹窗；
        -- 焦点边沿统一走 InputUtil 通道 L，不覆盖实例 OnGainFocus/OnLoseFocus 方法
        self.ongainfocus = nil
        self.onlosefocus = nil
        InputUtil:RegisterWidgetFocusHandler(self, 0, function(w, focusing)
            if focusing then
                -- 重建材料弹窗期间由 SetRecipe replay 显式展开，避免焦点恢复重复开弹窗
                if ec_building_nested_popup == 0 then
                    OpenIngredientPopup(w, sub, w._ec_depth or 1, w._ec_visiting or {})
                end
            else
                CleanupPopupsIfIrrelevant(w)
            end
        end)
    end)
end

local function FindIngredientWidget(container, prefab)
    if container == nil or prefab == nil then return nil end
    for _, w in ipairs(container.ingredient_widgets or {}) do
        if w ~= nil and w._ec_prefab == prefab then return w end
    end
    return nil
end

local function IsRootIngredients(widget)
    local hud = widget ~= nil and widget.owner ~= nil and widget.owner.HUD or nil
    local menu = hud ~= nil and hud.controls ~= nil and hud.controls.craftingmenu or nil
    return menu ~= nil and menu.details_root ~= nil and menu.details_root.ingredients == widget
end

local function InstallIngredientWidgetHook()
    local CraftingMenuIngredients = require "widgets/redux/craftingmenu_ingredients"
    local OldSetRecipe = CraftingMenuIngredients.SetRecipe
    -- 切换配方/清空详情面板时官方会 KillAllChildren，先清掉弹窗链避免残留失效引用
    local CraftingMenuDetails = require "widgets/redux/craftingmenu_details"
    local OldPopulate = CraftingMenuDetails.PopulateRecipeDetailPanel
    CraftingMenuDetails.PopulateRecipeDetailPanel = function(self, data, skin_name, ...)
        local old_name = self.data and self.data.recipe and self.data.recipe.name
        local new_name = data and data.recipe and data.recipe.name
        -- 同配方刷新（制作材料后更新数量）不应清掉整条弹窗链
        if #ec_popups > 0 and old_name ~= new_name then
            ClearAllPopups("detail_changed")
        end
        return OldPopulate(self, data, skin_name, ...)
    end

    CraftingMenuIngredients.SetRecipe = function(self, recipe, ...)
        if ec_building_nested_popup == 0 and #ec_popups > 0 then
            -- 官方刷新某层材料容器时只 KillAllChildren 该层，受影响的是该层更深的弹窗；
            -- 定位 self 对应的链节点，祖先链保持不动，仅重建受影响的后半段。
            local is_root = IsRootIngredients(self)
            local start = is_root and 1 or (#ec_popups + 1)
            if not is_root then
                for i, e in ipairs(ec_popups) do
                    if e.ingredients == self then start = i + 1; break end
                end
            end
            if start <= #ec_popups then
                local same_recipe = self.recipe == recipe
                local snapshot = nil
                local focused_prefab = nil
                if same_recipe then
                    snapshot = {}
                    for i = start, #ec_popups do
                        local e = ec_popups[i]
                        if focused_prefab == nil and e.owner ~= nil and e.owner.focus then
                            focused_prefab = e.owner._ec_prefab
                        end
                        snapshot[#snapshot + 1] = {
                            prefab = e.owner ~= nil and e.owner._ec_prefab or nil,
                            recipe = e.recipe,
                            depth = e.depth,
                            visiting = e.visiting,
                        }
                    end
                end
                KillPopupEntriesFrom(start, snapshot ~= nil and "refresh_same_recipe" or "set_recipe")
                local r = OldSetRecipe(self, recipe, ...)
                if snapshot ~= nil then
                    ec_building_nested_popup = ec_building_nested_popup + 1
                    local container = self
                    local focus_target = nil
                    for _, d in ipairs(snapshot) do
                        local w = FindIngredientWidget(container, d.prefab)
                        if w == nil then break end
                        if w._ec_prefab == focused_prefab then focus_target = w end
                        OpenIngredientPopup(w, d.recipe, d.depth, d.visiting)
                        local e = ec_popups[#ec_popups]
                        if e == nil or e.ingredients == nil then break end
                        container = e.ingredients
                    end
                    -- 重建后新控件默认无焦点，按官方 SetFocus 恢复原焦点材料；
                    -- 找不到则只清掉重建段，不影响祖先链
                    if focus_target ~= nil then
                        InputUtil:SetWidgetFocus(focus_target)
                    else
                        KillPopupEntriesFrom(start, "replay_no_focus")
                    end
                    ec_building_nested_popup = math.max(0, ec_building_nested_popup - 1)
                    cflog:Log("REPLAY", "t=%.2f recipe=%s start=%d focus=%s chain=%s", GetTime(),
                        tostring(recipe ~= nil and recipe.name or "nil"), start,
                        tostring(focus_target ~= nil and focus_target._ec_prefab or "none"),
                        PopupChainStr())
                end
                return r
            end
        end
        return OldSetRecipe(self, recipe, ...)
    end
end

InstallBuildButtonHook()
InstallIngredientWidgetHook()
InstallIngredientUIHook()
InstallCraftingMenuUXHook()

return Autocraft