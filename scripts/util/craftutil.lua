local InventoryUtil = require "util/inventoryutil"

local CraftUtil = {}

-- 官方 Has / HasIngredients 不含装备栏；已佩戴物品可作材料但须先卸下
-- （借鉴 Better crafting 3338199971 / Lazy Crafting）
function CraftUtil.CountEquipped(prefab)
    local inv = ThePlayer ~= nil and ThePlayer.replica and ThePlayer.replica.inventory
    if inv == nil then return 0 end
    local count = 0
    for _, item in pairs(inv:GetEquips() or {}) do
        if item ~= nil and item.prefab == prefab and not item:HasTag("nocrafting") then
            local s = item.replica and item.replica.stackable
            count = count + ((s and s:StackSize()) or 1)
        end
    end
    return count
end

-- 找配方所缺原料中已佩戴的装备栏物品（Better Crafting 3338199971 unequip 口径）。
-- 手持物占满背包时不卸，避免卸下后无处存放而丢失。
function CraftUtil:FindEquippedIngredient(owner, recipe)
    local inv = owner.replica and owner.replica.inventory
    local builder = owner.replica and owner.replica.builder
    if inv == nil or builder == nil or recipe == nil or recipe.ingredients == nil then return end
    if inv:GetActiveItem() ~= nil and inv:IsFull() then return end
    for _, ing in ipairs(recipe.ingredients) do
        local need = self:NeedAmount(builder, ing)
        local _, have = inv:Has(ing.type, need, true)
        if (have or 0) < need then
            for _, item in pairs(inv:GetEquips() or {}) do
                if item ~= nil and item.prefab == ing.type and not item:HasTag("nocrafting") then
                    return item
                end
            end
        end
    end
end

-- 在制作线程中调用：若配方缺的原料正佩戴在装备栏，先卸下（全装备栏）
function CraftUtil:UnequipFor(owner, recipe, tech)
    local item = self:FindEquippedIngredient(owner, recipe)
    if item == nil then return end
    local inv = owner.replica.inventory
    inv:ControllerUseItemOnSelfFromInvTile(item)
    local tries = 0
    while tries < 20 do
        local still_equipped = false
        for _, eq in pairs(inv:GetEquips() or {}) do
            if eq == item then still_equipped = true; break end
        end
        if not still_equipped then break end
        Sleep(FRAMES)
        tries = tries + 1
    end
end

-- 配方递归规划（借鉴 Lazy Crafting / planner.lua）：
-- 从目标配方出发，沿"原料缺口 → 可制作该原料的子配方"递归展开，
-- 得出 deepest-first 的中间制作序列与最终仍缺的原料，供自动前置精炼使用。
local MAX_DEPTH = 5

local function IsBuilding(animState)
    return animState:IsCurrentAnimation("build_pre")
        or animState:IsCurrentAnimation("build_loop")
end

function CraftUtil:IsCrafting()
    local animState = ThePlayer and ThePlayer.AnimState

    if not animState then
        return false
    end

    return IsBuilding(animState)
end

local function GetBuilder()
    return ThePlayer
        and ThePlayer.replica.builder
end

function CraftUtil:CanCraft(recipename)
    local builder = GetBuilder()
    return builder
        and builder:HasIngredients(GetValidRecipe(recipename))
end

function CraftUtil:KnowsRecipe(recipename)
    local builder = GetBuilder()
    return builder
        and builder:KnowsRecipe(recipename)
end

function CraftUtil:Craft(recipe, skin)
    recipe = GetValidRecipe(recipe)

    if not recipe then
        return
    end

    local builder = GetBuilder()
    if builder and not builder:IsBusy() then
        builder:MakeRecipeFromMenu(recipe, skin)
    end
end

-- 配方所需原料数量（与官方 DoRecipeClick 一致，含 IngredientMod 修正）
function CraftUtil:NeedAmount(builder, ing)
    return math.max(1, RoundBiasedUp(ing.amount * builder:IngredientMod()))
end

-- 可用制作科技下，能产出 prefab 的配方（技能树锁基础配方时回退 forward_ingredients）
-- 注意 CanLearn 必须用 rec.name：替代配方的 name 可能与产物 prefab 不同，
-- 用 prefab 查会绕过 rec.builder_skill 判定而放出无法制作的角色技能树配方。
local function CanAccessRecipe(builder, rec, tech)
    return builder:KnowsRecipe(rec)
        or (CanPrototypeRecipe(rec.level, tech) and builder:CanLearn(rec.name))
end

-- 同产物替代配方索引（借鉴 Better crafting 3338199971 / recipesByProduct）：
-- 原料总数少的优先；自指配方排最后，避免循环
local alternatives_cache = nil
local alternatives_recipe_count = -1
local alternatives_last_check = -1
local ALTERNATIVES_CHECK_TTL = 5
local function GetAlternatives()
    local now = GetTime()
    if alternatives_cache ~= nil and now - alternatives_last_check < ALTERNATIVES_CHECK_TTL then
        return alternatives_cache
    end
    alternatives_last_check = now
    local count = 0
    for _ in pairs(AllRecipes) do count = count + 1 end
    if alternatives_cache ~= nil and alternatives_recipe_count == count then
        return alternatives_cache
    end
    alternatives_cache = {}
    for _, recipe in pairs(AllRecipes) do
        local product = recipe.product or recipe.name
        local list = alternatives_cache[product]
        if list == nil then list = {}; alternatives_cache[product] = list end
        local priority = 0
        for _, ing in ipairs(recipe.ingredients or {}) do
            if ing.type == product then priority = math.huge end
            priority = priority + ing.amount
        end
        list[#list + 1] = { recipe = recipe, priority = priority }
    end
    for _, list in pairs(alternatives_cache) do
        table.sort(list, function(a, b) return a.priority < b.priority end)
    end
    alternatives_recipe_count = count
    return alternatives_cache
end

-- 纯显示用（悬停展开 / tooltip）：忽略科技解锁限制，按配方名或产物名找配方；
-- 传入 allow 谓词时同时过滤角色/技能树专属配方（显示回退不能放出其他角色的配方）。
-- 只用于展示原材料构成，不参与实际制作规划。
function CraftUtil:DisplayRecipe(prefab, allow)
    local rec = GetValidRecipe(prefab)
    if rec ~= nil and (allow == nil or allow(rec))
        and rec.ingredients ~= nil and #rec.ingredients > 0 then
        return rec
    end
    local list = GetAlternatives()[prefab]
    if list ~= nil then
        for _, entry in ipairs(list) do
            local r = entry.recipe
            if (allow == nil or allow(r)) and r.ingredients ~= nil and #r.ingredients > 0 then
                return r
            end
        end
    end
    return nil
end

function CraftUtil:IngredientRecipe(builder, prefab, tech)
    local rec = GetValidRecipe(prefab)
    if rec ~= nil and CanAccessRecipe(builder, rec, tech) then return rec end
    if rec ~= nil and rec.forward_ingredients then
        for _, v in ipairs(rec.forward_ingredients) do
            local r = GetValidRecipe(v)
            if r ~= nil and CanAccessRecipe(builder, r, tech) then return r end
        end
    end
    local list = GetAlternatives()[prefab]
    if list ~= nil then
        for _, entry in ipairs(list) do
            if entry.recipe ~= rec and CanAccessRecipe(builder, entry.recipe, tech) then
                return entry.recipe
            end
        end
    end
    return nil
end

-- 可在制作菜单无人值守执行的子配方（排除建筑/角色/科技原料/限量配方）
local function UsableSubRecipe(builder, owner, prefab, tech)
    local rec = CraftUtil:IngredientRecipe(builder, prefab, tech)
    if rec == nil or rec.ingredients == nil or #rec.ingredients == 0 or rec.placer ~= nil
        or (rec.character_ingredients ~= nil and #rec.character_ingredients > 0)
        or (rec.tech_ingredients ~= nil and #rec.tech_ingredients > 0)
        or (rec.getlimitedrecipecount ~= nil and rec:getlimitedrecipecount(owner) <= 0)
    then
        return nil
    end
    return rec
end

-- opts: count(prefab) 可用库存回调, depth（默认 MAX_DEPTH）, fail_fast, recs（按 tech 缓存）, batches（默认 1）
-- 返回 { short, gaps, used, crafts = {{recipe, batches}, ...} }（deepest first）
function CraftUtil:Plan(owner, recipe, tech, opts)
    if recipe == nil then return nil end
    local builder = owner.replica.builder
    local count, max_depth, recs = opts.count, opts.depth or MAX_DEPTH, opts.recs or {}
    local pool, used = {}, {}
    local out = { short = {}, gaps = {}, used = used, crafts = {} }
    local failed = false
    local visiting = { [recipe.product or recipe.name] = true }

    local function stock(prefab)
        local v = pool[prefab]
        if v == nil then v = count(prefab); pool[prefab] = v end
        return v
    end
    local function take(prefab, n)
        local t = math.min(stock(prefab), n)
        pool[prefab] = pool[prefab] - t
        used[prefab] = (used[prefab] or 0) + t
        return n - t
    end
    local function sub_recipe(prefab)
        local rec = recs[prefab]
        if rec == nil then rec = UsableSubRecipe(builder, owner, prefab, tech) or false; recs[prefab] = rec end
        return rec or nil
    end

    local function expand(rec, batches, depth)
        local gaps = {}
        for _, ing in ipairs(rec.ingredients) do
            local n = take(ing.type, batches * CraftUtil:NeedAmount(builder, ing))
            if n > 0 then gaps[#gaps + 1] = { prefab = ing.type, n = n } end
        end
        for _, gap in ipairs(gaps) do
            if failed then return end
            out.gaps[gap.prefab] = (out.gaps[gap.prefab] or 0) + gap.n
            local sub = depth < max_depth and not visiting[gap.prefab] and sub_recipe(gap.prefab) or nil
            if sub ~= nil then
                local per = math.max(sub.numtogive or 1, 1)
                local b = math.ceil(gap.n / per)
                visiting[gap.prefab] = true
                expand(sub, b, depth + 1)
                visiting[gap.prefab] = nil
                out.crafts[#out.crafts + 1] = { recipe = sub, batches = b }
                if b * per > gap.n then pool[gap.prefab] = stock(gap.prefab) + b * per - gap.n end
            else
                out.short[gap.prefab] = (out.short[gap.prefab] or 0) + gap.n
                if opts.fail_fast then failed = true end
            end
        end
    end

    expand(recipe, opts.batches or 1, 0)
    return out
end

-- 抓取无法靠跑腿解决的限制（限量/角色/科技原料）
function CraftUtil:FetchableKind(owner, recipe)
    local builder = owner.replica.builder
    if recipe.getlimitedrecipecount and recipe:getlimitedrecipecount(owner) <= 0 then
        return false
    end
    for _, v in ipairs(recipe.character_ingredients or {}) do
        if not builder:HasCharacterIngredient(v) then return false end
    end
    for _, v in ipairs(recipe.tech_ingredients or {}) do
        if not builder:HasTechIngredient(v) then return false end
    end
    return true
end

return CraftUtil
