local InventoryUtil = require "util/inventoryutil"

local CraftUtil = {}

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
local function CanAccessRecipe(builder, prefab, rec, tech)
    return builder:KnowsRecipe(rec) or (CanPrototypeRecipe(rec.level, tech) and builder:CanLearn(prefab))
end

function CraftUtil:IngredientRecipe(builder, prefab, tech)
    local rec = GetValidRecipe(prefab)
    if rec == nil then return nil end
    if CanAccessRecipe(builder, prefab, rec, tech) then return rec end
    if rec.forward_ingredients then
        for _, v in ipairs(rec.forward_ingredients) do
            local r = GetValidRecipe(v)
            if r ~= nil and CanAccessRecipe(builder, v, r, tech) then return r end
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
