-- scripts/Auto/autocraft.lua
-- 自动前置精炼材料制作（借鉴 Lazy Crafting 3842159994 / craftfromstorage）
--
-- 数据链路（按职责分层，彼此只经公开接口衔接）：
--   util/showmeutil + util/insightutil —— 附近箱子内容（对应 finder.lua）
--   util/craftutil                     —— 配方递归规划（对应 planner.lua）
--   Auto/automedal                     —— 勋章协同：制作前置材料时切巧手，真正做 build_tag 配方时切前置勋章
--
-- 本模块由 modmain 通过 modimport 加载（顶层用 AddClassPostConstruct 等 mod API），
-- 以全局 Autocraft 暴露自身。

local CraftUtil = require "util/craftutil"
local ShowMeUtil = require "util/showmeutil"
local InsightUtil = require "util/insightutil"
local ConfigUtil = require "util/configutil"
local PlayerUtil = require "util/playerutil"
local Text = require "widgets/text"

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
local GROUND_CANT = {
    "FX", "NOCLICK", "DECOR", "INLIMBO", "catchable", "mineactive",
    "intense", "fire", "smolder", "heavy", "trap",
}

--------------------------------------------------------------------------------
-- 一、附近存储内容（finder 获取内容，已并入 showmeutil / insightutil）
--------------------------------------------------------------------------------

local function IsStorage(e)
    if e == ThePlayer then return false end
    local c = e.replica and e.replica.container
    return c ~= nil and c.type == "chest" and c:CanBeOpened()
        and not e:HasTag("player") and not EXCLUDED_PREFABS[e.prefab]
        and not (e.replica.inventoryitem and e.replica.inventoryitem:IsHeld())
end

-- 单箱内容：EC 箱子记忆（精确、开箱→关箱刷新）优先，其次 Insight 精确，
-- 最后 Show Me / Dumb Stats 存在性兜底。
-- 返回 (counts, exact)：exact=true 为精确数量，false 表示仅"有这种物品"。
function Autocraft.GetChestContents(chest)
    if chest == nil then return nil, false end
    local CM = ConfigUtil:GetChestMemoryAPI()
    if CM ~= nil and CM.GetMemoryCounts ~= nil then
        local counts, known = CM.GetMemoryCounts(chest)
        if known then return counts, true end
    end
    local counts, exact = InsightUtil.GetChestContents(chest)
    if counts ~= nil then return counts, exact end
    return ShowMeUtil.GetChestContents(chest)
end

-- 附近箱子与地上物品汇总：{ [prefab] = { chest = 数量, ground = 数量, more = 是否未知数量 } }
function Autocraft:Available(owner, radius)
    local out = {}
    local function entry(prefab)
        local e = out[prefab]
        if e == nil then e = { chest = 0, ground = 0, more = false }; out[prefab] = e end
        return e
    end
    if owner == nil or owner.Transform == nil then return out end

    local x, _, z = owner.Transform:GetWorldPosition()
    local r = radius or SEARCH_RADIUS
    for _, e in ipairs(TheSim:FindEntities(x, 0, z, r, { "_container" }, CONTAINER_CANT)) do
        if IsStorage(e) and not e.replica.container:IsOpenedBy(owner) then
            local counts, exact = self.GetChestContents(e)
            if counts ~= nil then
                for prefab, v in pairs(counts) do
                    local ent = entry(prefab)
                    if exact then
                        ent.chest = ent.chest + v
                    else
                        ent.more = true
                    end
                end
            end
        end
    end
    for _, e in ipairs(TheSim:FindEntities(x, 0, z, r, { "_inventoryitem" }, GROUND_CANT)) do
        local ii = e.replica and e.replica.inventoryitem
        if ii and not ii:IsHeld() and ii:CanBePickedUp(owner) and e.prefab then
            local s = e.replica.stackable
            entry(e.prefab).ground = entry(e.prefab).ground + (s and s:StackSize() or 1)
        end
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
function Autocraft:Plan(owner, recipe, avail, tech)
    local builder = owner and owner.replica and owner.replica.builder
    if builder == nil or recipe == nil then return nil end
    tech = tech or builder:GetTechTrees()
    avail = avail or self:Available(owner)
    return CraftUtil:Plan(owner, recipe, tech, {
        count = function(prefab)
            local a = avail[prefab]
            return CarriedCount(owner, prefab) + (a and (a.chest + a.ground) or 0)
        end,
    })
end

-- 当前配方是否值得自动前置精炼：需要中间制作，且递归后无硬性缺口
function Autocraft:ShouldAutoCraft(owner, recipe)
    if owner == nil or recipe == nil or recipe.ingredients == nil or #recipe.ingredients == 0 then
        return false
    end
    local builder = owner.replica.builder
    if builder == nil or builder:IsBusy() or owner:HasTag("busy") then return false end
    if builder:HasIngredients(recipe) then return false end
    if not CraftUtil:FetchableKind(owner, recipe) then return false end
    local plan = self:Plan(owner, recipe)
    if plan == nil or #plan.crafts == 0 then return false end
    return next(plan.short) == nil
end

--------------------------------------------------------------------------------
-- 三、制作按钮 hook：制作前置材料时切巧手，真正做 build_tag 配方时切勋章
--------------------------------------------------------------------------------
-- automedal 已移除配方页预切勋章的钩子，前置勋章只在真正制作该 build_tag 配方前切；
-- 前置精炼材料经本模块逐个制作时由 _HandleCraftRecipe 走"无 builder_tag → 切巧手"分支，
-- 两者不再互相顶替。

-- 返回能提供 builder_tag 的前置勋章 prefabs（在手但未佩戴生效时）；否则 nil。
-- 与 PlayerUtil:HasBuilderTagFromMedal 的区别：后者只判断"已佩戴勋章是否已生效"，
-- 这里判断"能否自动装备出该 tag"（含箱内插章/零散单勋章）。
local function GetBuilderTagMedalPrefabs(builder_tag)
    if builder_tag == nil or ThePlayer == nil or ThePlayer:HasTag(builder_tag) then
        return nil
    end
    local api = ConfigUtil:GetAutoMedalAPI()
    if api == nil then return nil end
    local prefabs = api.GetMedalsByPlayerTag(builder_tag)
    if prefabs == nil or #prefabs == 0 then return nil end
    return api.FindMedal(prefabs) ~= nil and prefabs or nil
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

    if owner:HasTag(bt) then
        do_make()
        return true
    end

    local api = ConfigUtil:GetAutoMedalAPI()
    if api == nil then return false end
    local prefabs = api.GetMedalsByPlayerTag(bt)
    if prefabs == nil or #prefabs == 0 then return false end
    api.AutoEquipMedal(prefabs)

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

local function RunCraftChain(owner, recipe, crafts)
    local builder = owner and owner.replica and owner.replica.builder
    if builder == nil then return end
    for i, step in ipairs(crafts) do
        if not (owner:IsValid() and not owner:HasTag("playerghost")) then return end
        if not WaitNotBusy(owner) then return end
        -- 前置精炼材料逐个制作：每步都过 automedal 的 _HandleCraftRecipe → 切巧手
        for _ = 1, (step.batches or 1) do
            if not WaitNotBusy(owner) then return end
            builder:MakeRecipeFromMenu(step.recipe)
        end
    end
    -- 最后一步才是目标配方：此时 automedal 按 builder_tag 切前置勋章
    if not WaitNotBusy(owner) then return end
    builder:MakeRecipeFromMenu(recipe)
end

local THREAD_ID = "ec_autocraft_worker"
local craft_running = false

function Autocraft:RunRecipe(owner, recipe)
    if owner ~= ThePlayer or craft_running then return false end
    local plan = self:Plan(owner, recipe)
    if plan == nil or next(plan.short) ~= nil then return false end
    if #plan.crafts == 0 then return false end
    craft_running = true
    owner:StartThread(function()
        Sleep(0)
        RunCraftChain(owner, recipe, plan.crafts)
        craft_running = false
    end).id = THREAD_ID
    return true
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
            if button ~= nil and button.onclick ~= nil and not root.cfs_autocraft_wrapped then
                root.cfs_autocraft_wrapped = true
                local onclick = button.onclick
                button:SetOnClick(function()
                    local recipe = self.data and self.data.recipe
                    if recipe ~= nil and self.owner == ThePlayer then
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
                        end
                    end
                    return onclick()
                end)
            end
            return r
        end
    end)
end

--------------------------------------------------------------------------------
-- 三·五、builder_tag 配方按钮激活（前置勋章在手时解锁制作按钮）
--------------------------------------------------------------------------------
-- 官方 CraftingMenuHUD:RebuildRecipes 里 is_build_tag_restricted = not builder:CanLearn(name)，
-- 前置勋章未佩戴生效时 CanLearn=false → meta.can_build=false、build_state="hide" →
-- UpdateBuildButton 隐藏/禁用制作按钮（即使材料齐全）。
--
-- 做法：在官方算出 meta 后，对"builder_tag 受限 + 持有前置勋章 + 非本人自带 tag"的配方
-- 修正 meta（按真实材料判定 can_build / has_ingredients|no_ingredients），使配方可见、
-- 按钮可按材料点亮。不伪造 HasTag / CanLearn / KnowsRecipe，避免实例级方法覆盖的脆弱性。
-- 真正点击制作时由本模块 InstallBuildButtonHook 先独立发装备 RPC、等 tag 生效再发制作 RPC；
-- 前置精炼材料仍由 automedal 的 _HandleCraftRecipe 切巧手。

local function InstallBuilderTagUnlockHook()
    AddClassPostConstruct("widgets/redux/craftingmenu_hud", function(hud)
        local OldRebuildRecipes = hud.RebuildRecipes
        hud.RebuildRecipes = function(self, ...)
            local r = OldRebuildRecipes(self, ...)
            if self.owner ~= ThePlayer then return r end
            local builder = self.owner.replica and self.owner.replica.builder
            if builder == nil or self.valid_recipes == nil then return r end
            for _, data in pairs(self.valid_recipes) do
                local meta = data.meta
                local recipe = data.recipe
                if meta ~= nil and recipe ~= nil and meta.build_state == "hide"
                    and recipe.builder_tag ~= nil
                    and PlayerUtil:HasInherentTag(recipe.builder_tag) ~= true
                    and GetBuilderTagMedalPrefabs(recipe.builder_tag) ~= nil then
                    local can_build = builder:HasIngredients(recipe)
                    meta.can_build = can_build
                    meta.build_state = can_build and "has_ingredients" or "no_ingredients"
                end
            end
            return r
        end
    end)
end

--------------------------------------------------------------------------------
-- 四、悬停精炼材料显示原材料 widget + 可制作标记
--------------------------------------------------------------------------------
-- 借鉴 Lazy Crafting 的 AnnotateIngredients：在配方详情的材料 widget 上叠加信息；
-- 精炼材料额外显示其原材料构成与"可制作"标记（数量来自附近存储与递归规划）。

local function MaterialCountText(avail, prefab)
    local a = avail[prefab]
    if a == nil then return nil end
    local extra = a.chest + a.ground
    if extra <= 0 and not a.more then return nil end
    if extra <= 0 then return "+?" end
    return "+" .. (extra > 999 and "999" or tostring(extra)) .. (a.more and "+" or "")
end

local PREVIEW_MAX_DEPTH = 4

-- 递归展开材料的精炼链（多层），返回缩进行列表；含环检测与深度上限。
-- 纯显示：优先当前可访问的配方，取不到时兜底 GetValidRecipe 以展示深层构成。
local function SubRecipeLines(owner, prefab, avail, tech, depth, visiting)
    local builder = owner and owner.replica and owner.replica.builder
    if builder == nil or depth > PREVIEW_MAX_DEPTH or visiting[prefab] then return nil end
    local rec = CraftUtil:IngredientRecipe(builder, prefab, tech) or GetValidRecipe(prefab)
    if rec == nil or rec.ingredients == nil or #rec.ingredients == 0 then return nil end
    visiting[prefab] = true
    local indent = string.rep("  ", depth - 1)
    local lines = {}
    for _, ing in ipairs(rec.ingredients) do
        local n = CraftUtil:NeedAmount(builder, ing)
        local a = avail[ing.type]
        local have = CarriedCount(owner, ing.type) + (a and (a.chest + a.ground) or 0)
        lines[#lines + 1] = string.format("%s%d %s (%d)", indent, n, ing.type, have)
        local deeper = SubRecipeLines(owner, ing.type, avail, tech, depth + 1, visiting)
        if deeper ~= nil then
            for _, dl in ipairs(deeper) do
                lines[#lines + 1] = dl
            end
        end
    end
    visiting[prefab] = nil
    return lines
end

local function AnnotateIngredients(self, recipe)
    local owner = self.owner
    if owner == nil or owner ~= ThePlayer or recipe == nil or recipe.ingredients == nil then return end
    local builder = owner.replica.builder
    if builder == nil then return end
    local avail = Autocraft:Available(owner)

    -- 官方布局顺序：tech ingredients、item ingredients、character ingredients
    local offset = 0
    for _, v in ipairs(recipe.tech_ingredients or {}) do
        if v.type:sub(-9) == "_material" then offset = offset + 1 end
    end

    for i, ing in ipairs(recipe.ingredients) do
        local w = self.ingredient_widgets[offset + i]
        if w ~= nil and w.image ~= nil then
            local label = MaterialCountText(avail, ing.type)
            if label ~= nil then
                local t = w.image:AddChild(Text(SMALLNUMBERFONT, 24))
                t:SetPosition(7, 30, 0)
                if w.quant ~= nil then
                    local sx = w.quant.inst.UITransform:GetScale()
                    t:SetScale(sx, sx)
                end
                t:SetColour(0.55, 0.85, 1, 1)
                t:SetString(label)
                t:SetClickable(false)
            end

            -- 精炼材料：悬停显示多层原材料构成，并把可由附近存储做出来的材料标金
            local sub = SubRecipeLines(owner, ing.type, avail, builder:GetTechTrees(), 1, {})
            if sub ~= nil then
                local plan = CraftUtil:Plan(owner, CraftUtil:IngredientRecipe(builder, ing.type, builder:GetTechTrees()),
                    builder:GetTechTrees(), {
                        count = function(prefab)
                            local a = avail[prefab]
                            return CarriedCount(owner, prefab) + (a and (a.chest + a.ground) or 0)
                        end,
                    })
                local can_make = plan ~= nil and next(plan.short) == nil
                if can_make and w.quant ~= nil then
                    w.quant:SetColour(1, 0.85, 0.4, 1)
                end
                local lines = { w.tooltip or "" }
                lines[#lines + 1] = "原材料：" .. (can_make and "（可制作）" or "")
                for _, sl in ipairs(sub) do
                    lines[#lines + 1] = sl
                end
                if label ~= nil then
                    lines[#lines + 1] = "附近存储：" .. label
                end
                w:SetTooltip(table.concat(lines, "\n"))
            elseif label ~= nil then
                local lines = { w.tooltip or "" }
                lines[#lines + 1] = "附近存储：" .. label
                w:SetTooltip(table.concat(lines, "\n"))
            end
        end
    end
end

local function InstallIngredientWidgetHook()
    local CraftingMenuIngredients = require "widgets/redux/craftingmenu_ingredients"
    local OldSetRecipe = CraftingMenuIngredients.SetRecipe
    CraftingMenuIngredients.SetRecipe = function(self, recipe, ...)
        local r = OldSetRecipe(self, recipe, ...)
        pcall(AnnotateIngredients, self, recipe)  -- 纯显示，异常不破坏官方菜单
        return r
    end
end

InstallBuildButtonHook()
InstallIngredientWidgetHook()
InstallBuilderTagUnlockHook()

return Autocraft