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
local ConfigUtil = require "util/configutil"
local PlayerUtil = require "util/playerutil"
local LogUtil = require "util/logutil"
local cflog = LogUtil:Register("craftlog", "[EC-AutoCraft]", "自动制作与多级材料悬停")

local Widget = require "widgets/widget"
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
            CraftUtil:UnequipFor(owner, step.recipe)
            builder:MakeRecipeFromMenu(step.recipe)
        end
    end
    -- 最后一步才是目标配方：此时 automedal 按 builder_tag 切前置勋章
    if not WaitNotBusy(owner) then return end
    CraftUtil:UnequipFor(owner, recipe)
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
-- 四、可逐层悬停展开的材料 widget + 右键取物
--------------------------------------------------------------------------------
-- 官方 IngredientUI 仅在 meta.can_build 时展开一层子材料；这里放宽为按配方存在性
-- 逐层展开（含深度上限与环检测），且每层材料图标右键调用 CM.FindAndRetrieve 取物。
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

local function ClearAllPopups(reason)
    cflog:Log("CLEAR", "t=%.2f reason=%s chain_before=%s", GetTime(), tostring(reason), PopupChainStr())
    for i = #ec_popups, 1, -1 do
        KillPopupEntry(ec_popups[i], "clear")
    end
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

local function PopupSubtreeHasFocus(w)
    if w.focus then return true end
    for _, c in pairs(w.children or {}) do
        if PopupSubtreeHasFocus(c) then return true end
    end
    return false
end

-- 延迟清理判据：弹窗所属材料仍被悬停，或弹窗子树内有焦点，都保留
local ec_replay_grace = 0

local function AnyPopupRelevant()
    if GetTime() < ec_replay_grace then return true end
    for _, e in ipairs(ec_popups) do
        if e.owner ~= nil and e.owner.focus then return true end
        if e.popup ~= nil and PopupSubtreeHasFocus(e.popup) then return true end
    end
    return false
end

-- 失焦后一次性延迟确认：鼠标已移入子弹窗则保留，移出整个材料区则清空
local function SchedulePopupCleanup(owner)
    if ThePlayer == nil then return end
    cflog:Log("LOSE", "t=%.2f d=%s prefab=%s chain=%s", GetTime(),
        tostring(owner ~= nil and owner._ec_depth or "?"),
        tostring(owner ~= nil and owner._ec_prefab or "?"), PopupChainStr())
    ThePlayer:DoTaskInTime(0.05, function()
        local relevant = AnyPopupRelevant()
        cflog:Log("CHECK", "t=%.2f relevant=%s chain=%s", GetTime(),
            tostring(relevant), PopupChainStr())
        if not relevant then ClearAllPopups("no_focus_after_lose") end
    end)
end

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

        -- 右键取物：每次取"制作一次"所需的该材料数量；身上已有部分时先补缺口，
        -- 已够一份时继续取一份，便于连续右键准备制作多个。
        -- 不能用官方 num_found 算缺口：它含已打开容器，从已开箱子取物时 lack<=0 会退化成只取 1 个。
        -- 标记后由 autocontainer 的旧右键包装跳过，避免同一材料双发取物
        self._ec_ingredient_rmb = true
        local old_OnMouseButton = self.OnMouseButton
        self.OnMouseButton = function(w, button, down, x, y)
            if button == MOUSEBUTTON_RIGHT and down and w.focus then
                local CM = ConfigUtil:GetChestMemoryAPI()
                if CM ~= nil and CM.FindAndRetrieve ~= nil then
                    local per_craft = (num_need or 0) > 0 and num_need or 1
                    local builder = self.owner and self.owner.replica and self.owner.replica.builder
                    if builder ~= nil then
                        per_craft = math.max(1, RoundBiasedUp(per_craft * builder:IngredientMod()))
                    end
                    local carried = 0
                    local inv = self.owner and self.owner.replica and self.owner.replica.inventory
                    if inv ~= nil then
                        local _, n = inv:Has(prefab, 1, false)
                        carried = n or 0
                    end
                    local lack = per_craft - carried
                    local take = lack > 0 and lack or per_craft
                    cflog:Log("RMB", "prefab=%s per_craft=%d carried=%d lack=%d take=%d",
                        prefab, per_craft, carried, lack, take)
                    CM.FindAndRetrieve(prefab, take)
                    return true
                end
            end
            return old_OnMouseButton(w, button, down, x, y)
        end

        if not self:IsEnabled() then self:Enable() end
        self.AllowOnControlWhenSelected = true

        local builder = owner ~= nil and owner.replica and owner.replica.builder or nil
        if builder == nil then
            cflog:Log("NOSUB", "prefab=%s reason=no_builder", prefab); return
        end
        local sub = CraftUtil:IngredientRecipe(builder, prefab, builder:GetTechTrees())
            or CraftUtil:DisplayRecipe(prefab)
        if sub == nil or sub.ingredients == nil or #sub.ingredients == 0 then
            cflog:Log("NOSUB", "prefab=%s reason=no_recipe", prefab); return
        end

        -- 左键制作前置材料：官方 IngredientUI 只在 meta.can_build（当前科技站）时挂 onclick，
        -- 前置配方属于别的科技站时 build_state 为 hint/hide，左键无响应。
        -- 这里按 Better Crafting 口径补上 onclick，直接发 MakeRecipeFromMenu 绕过 DoRecipeClick 的 knows 预判；
        -- 若自身材料也缺，则走自动前置精炼链。
        local old_onclick = self.onclick
        self.onclick = function(...)
            if owner == ThePlayer and CanCraftIngredientRecipe(owner, sub) then
                local b = owner.replica.builder
                if b:HasIngredients(sub) then
                    owner:StartThread(function()
                        CraftUtil:UnequipFor(owner, sub)
                        if not owner:IsValid() then return end
                        if sub.builder_tag ~= nil and not owner:HasTag(sub.builder_tag)
                            and GetBuilderTagMedalPrefabs(sub.builder_tag) ~= nil then
                            EquipBuilderTagThen(owner, sub, nil)
                        else
                            cflog:Log("LMB", "prefab=%s recipe=%s make_direct", prefab, tostring(sub.name))
                            b:MakeRecipeFromMenu(sub)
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
        self.ongainfocus = function()
            OpenIngredientPopup(self, sub, self._ec_depth or 1, self._ec_visiting or {})
        end
        self.onlosefocus = function() SchedulePopupCleanup(self) end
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
        if #ec_popups > 0 and self.data ~= data then
            ClearAllPopups("detail_changed")
        end
        return OldPopulate(self, data, skin_name, ...)
    end

    CraftingMenuIngredients.SetRecipe = function(self, recipe, ...)
        if ec_building_nested_popup == 0 and #ec_popups > 0 then
            -- 右键取物引起的同配方刷新：记下整条悬停链，重建后原样恢复，方便连续取物
            local snapshot = nil
            if IsRootIngredients(self) and self.recipe == recipe then
                snapshot = {}
                for _, e in ipairs(ec_popups) do
                    snapshot[#snapshot + 1] = {
                        prefab = e.owner ~= nil and e.owner._ec_prefab or nil,
                        recipe = e.recipe,
                        depth = e.depth,
                        visiting = e.visiting,
                    }
                end
            end
            ClearAllPopups(snapshot ~= nil and "refresh_same_recipe" or "set_recipe")
            local r = OldSetRecipe(self, recipe, ...)
            if snapshot ~= nil then
                ec_building_nested_popup = ec_building_nested_popup + 1
                ec_replay_grace = GetTime() + 0.2
                local container = self
                for _, d in ipairs(snapshot) do
                    local w = FindIngredientWidget(container, d.prefab)
                    if w == nil then break end
                    OpenIngredientPopup(w, d.recipe, d.depth, d.visiting)
                    local e = ec_popups[#ec_popups]
                    if e == nil or e.ingredients == nil then break end
                    container = e.ingredients
                end
                ec_building_nested_popup = math.max(0, ec_building_nested_popup - 1)
                cflog:Log("REPLAY", "t=%.2f recipe=%s chain=%s", GetTime(),
                    tostring(recipe ~= nil and recipe.name or "nil"), PopupChainStr())
            end
            return r
        end
        local r = OldSetRecipe(self, recipe, ...)
        return r
    end
end

InstallBuildButtonHook()
InstallIngredientWidgetHook()
InstallIngredientUIHook()
InstallCraftingMenuUXHook()

return Autocraft