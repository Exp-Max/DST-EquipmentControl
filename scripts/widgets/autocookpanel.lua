--============================================================================
-- 智能烹饪面板（框架层）
--
-- 布局参照官方烹饪指南（cookbookpage_crockpot.lua / cookbookwidget.lua）：
--   背景板     quagmire_recipe_menu_bg.tex  ScaleToSize(900, 550)
--   网格       TEMPLATES.ScrollingGrid      5 列 × 5 可见行
--   格子       128 底图缩到 73，行距 5，force_peek
--   网格根     (-180, -35)；网格 (-15, 0)
--   详情装饰   (grid_w/2 + 30, 0)，360×500，角装饰 100×100
--   滚动条     scrollbar_offset 20 / scrollbar_height_offset -60
--
-- 显示规则：默认显示全部食谱；不可做的食谱照样显示，只做变暗处理。
-- 通过「排序」和「种类」两个 Spinner 进行分类筛选。
-- 食谱目录、可做判定、当前锅候选、投料执行由 Auto/autocook.lua 通过
-- SetRecipeList / SetCraftableMap / SetPotCandidates / on_fill 注入。
--============================================================================

local Widget = require "widgets/widget"
local Image = require "widgets/image"
local ImageButton = require "widgets/imagebutton"
local Text = require "widgets/text"
local Spinner = require "widgets/spinner"
local TEMPLATES = require "widgets/redux/templates"

local COOKBOOK_ATLAS = "images/quagmire_recipebook.xml"

-- 官方烹饪书比例: 背景板 900×550, 网格 cell=73, 间距=5, 5×5
-- 内容采用官方 1:1 数值，通过 panel_root:SetScale(0.3) 统一缩放到 270×165
local PANEL_W, PANEL_H = 900, 550

local BASE_SIZE    = 128
local CELL_SIZE    = 73
local CELL_SPACING = 5
local COLS         = 5
local VISIBLE_ROWS = 5
local FOOD_SIZE    = CELL_SIZE + 20

local GRID_ROOT_X, GRID_ROOT_Y = -180, -35

local DETAILS_W, DETAILS_H = 350, 500
-- 详情区 X 运行时按官方 grid_w/2 + 30 计算，不写死常量

local FILTER_ALL = "ALL"
local FILTER_OTHER = "OTHER"
local FILTER_SIDEEFFECTS = "SIDEEFFECTS"
local FILTER_INCOMPLETE = "INCOMPLETE"

-- 对齐官方 cookbookpage_crockpot.lua:652 的筛选条件与顺序
local FOODTYPE_OPTIONS = {
    { text = STRINGS.UI.COOKBOOK.FILTER_ALL,          data = FILTER_ALL },
    { text = STRINGS.UI.COOKBOOK.FILTER_MEAT,         data = FOODTYPE.MEAT },
    { text = STRINGS.UI.COOKBOOK.FILTER_VEGGIE,       data = FOODTYPE.VEGGIE },
    { text = STRINGS.UI.COOKBOOK.FILTER_OTHER,        data = FILTER_OTHER },
    { text = STRINGS.UI.COOKBOOK.FILTER_SIDE_EFFECTS, data = FILTER_SIDEEFFECTS },
    { text = STRINGS.UI.COOKBOOK.FILTER_INCOMPLETE,   data = FILTER_INCOMPLETE },
}

local function GetRecipeIcon(recipe)
    -- 调味模式用身上实体已解析的 atlas/image（与调味粉一致）
    if recipe.atlas ~= nil and recipe.image ~= nil then
        return recipe.atlas, recipe.image
    end

    local recipe_def = recipe.recipe_def or {}
    -- cookbook_atlas / cookbook_tex 必须成对且图集确实含该图，否则 mod 配方
    -- 只有 cookbook_atlas 时会把基础料理名拼进去，导致 resolvefilepath assert
    local atlas, tex = recipe_def.cookbook_atlas, recipe_def.cookbook_tex
    if atlas == nil or tex == nil or not TheSim:AtlasContains(atlas, tex) then
        tex = recipe.prefab .. ".tex"
        atlas = GetInventoryItemAtlas(tex, true) or GetInventoryItemAtlas(tex)
        if atlas ~= nil and not TheSim:AtlasContains(atlas, tex) then
            atlas = nil
        end
    end
    if atlas == nil then
        return COOKBOOK_ATLAS, "cookbook_missing.tex"
    end
    return atlas, tex
end

local function GetOptionHint(options, data)
    for _, option in ipairs(options) do
        if option.data == data then
            return option.text
        end
    end
    return tostring(data)
end

local function AddDetailsLine(root, x, y, scale, tex)
    local line = root:AddChild(Image(COOKBOOK_ATLAS, tex or "quagmire_recipe_line.tex"))
    line:SetScale(scale, scale)
    line:SetPosition(x, y)
    return line
end

-- 详情区滚动网格只保留滚轮滚动，隐藏右侧滚动条。
-- 注意：TrueScrollList:OnControl 里用 scroll_bar:IsVisible() 判断能否滚轮，
-- scroll_bar 本身是隐形点击热区，所以只能隐藏可见的视觉元素，
-- 不能隐藏整个 scroll_bar_container，否则滚轮会被一起禁用。
local function HideScrollBar(grid)
    if grid.up_button then grid.up_button:Hide() end
    if grid.down_button then grid.down_button:Hide() end
    if grid.scroll_bar_line then grid.scroll_bar_line:Hide() end
    if grid.position_marker then grid.position_marker:Hide() end
end

local AutocookPanel = Class(Widget, function(self, owner)
    Widget._ctor(self, "AutocookPanel")

    self.owner = owner

    self.all_recipes     = {}
    self.filtered_recipes = {}
    self.craftable_map   = {}
    self.medal_food_set  = {}
    self.selected        = nil
    self._user_selected  = false    -- 手动点过食谱后不再自动改选
    self._last_craftable_key = nil  -- 档位变化去重，避免每帧重建详情
    self.preview_cookable = false   -- 当前预览能否真正一键投料

    self.foodtype_filter = FILTER_ALL
    self.sort_mode       = "default"
    self._suppress_change = false
    self.spice_mode      = false   -- 调味模式：网格显示已有料理，详情下部显示调味粉
    self.spices          = {}

    self.on_spice           = nil       -- function(panel, food_prefab, spice_prefab) end
    self.on_fill            = nil       -- function(panel, recipe) end
    self.on_cook_combo      = nil       -- function(panel, index) end，左键按当前配方直接烹饪
    self.on_switch_combo    = nil       -- function(panel, index) end
    self.on_update          = nil       -- function(dt) end，供数据层分帧推进
    self.on_retrieve        = nil       -- function(panel, prefab) end，预览食材图标右键取物
    self.pot_candidates     = nil       -- 通道 2：当前锅反向候选，用于标记食谱网格
    self.preview_combos     = nil       -- { {prefab,...}, ... } 所有可行组合
    self.ingredient_icons   = {}        -- prefab -> { atlas, image }，数据层从身上实体解析
    self.preview_index      = 1         -- 当前展示组合索引

    self:SetHAnchor(ANCHOR_MIDDLE)
    self:SetVAnchor(ANCHOR_MIDDLE)
    self:SetScaleMode(SCALEMODE_PROPORTIONAL)

    -- 镜头缩放防护标记：鼠标悬停在本面板上时，modmain 里的 ZoomIn/ZoomOut 拦截器
    -- 会把滚轮缩放变空操作，滚轮改由面板内网格/微调器接管（详见 modmain 的 IsOverCapturePanel）。
    self._ec_zoom_capture = true

    self.panel_root = self:AddChild(Widget("panel_root"))
    self.panel_root:SetScale(0.3, 0.3, 1)

    local backdrop = self.panel_root:AddChild(Image(COOKBOOK_ATLAS, "quagmire_recipe_menu_bg.tex"))
    backdrop:ScaleToSize(PANEL_W, PANEL_H)

    local click_blocker = self.panel_root:AddChild(Image("images/global.xml", "square.tex"))
    click_blocker:ScaleToSize(PANEL_W, PANEL_H)
    click_blocker:SetTint(0, 0, 0, 0)
    click_blocker.OnMouseButton = function()
        return true
    end

    -- children 是哈希集，遍历顺序不保证；SetFocusFromChild 还会清掉兄弟的 focus。
    -- 右键统一在 panel_root 这一层先拦截，命中带标记的食材图标就直接取物。
    self.panel_root.OnMouseButton = function(root, button, down, x, y)
        if button == MOUSEBUTTON_RIGHT and down and self.on_retrieve ~= nil then
            local prefab = self:_FindFocusedIngredient()
            if prefab ~= nil then
                self.on_retrieve(self, prefab)
                return true
            end
        end
        if button == MOUSEBUTTON_LEFT and down then
            local combo_index = self.on_cook_combo ~= nil and self:_FindFocusedCookCombo() or nil
            if combo_index ~= nil then
                self.on_cook_combo(self, combo_index)
                return true
            end
            if self.on_spice ~= nil then
                local spice_prefab = self:_FindFocusedSpice()
                if spice_prefab ~= nil and self.selected ~= nil then
                    self.on_spice(self, self.selected.prefab, spice_prefab)
                    return true
                end
            end
        end
        Widget.OnMouseButton(root, button, down, x, y)
        return true
    end

    self:CreateGrid()
    self:CreateDetails()
end)

-------------------------------------------------------------------------------
-- 食谱网格
-------------------------------------------------------------------------------
function AutocookPanel:CreateGrid()
    self.gridroot = self.panel_root:AddChild(Widget("autocook_grid_root"))
    self.gridroot:SetPosition(GRID_ROOT_X, GRID_ROOT_Y)

    self.recipe_grid = self.gridroot:AddChild(self:BuildRecipeGrid())
    self.recipe_grid:SetPosition(-15, 0)

    local _, grid_h = self.recipe_grid:GetScrollRegionSize()

    -- 上下两条装饰线，与官方一致
    local boarder_scale = 0.75
    local line = self.gridroot:AddChild(Image(COOKBOOK_ATLAS, "quagmire_recipe_line.tex"))
    line:SetScale(boarder_scale, boarder_scale)
    line:SetPosition(-3, grid_h / 2 + 1)
    line = self.gridroot:AddChild(Image(COOKBOOK_ATLAS, "quagmire_recipe_line.tex"))
    line:SetScale(boarder_scale, -boarder_scale)
    line:SetPosition(-3, -grid_h / 2)

    -- 排序 / 种类竖向双行，位置同官方 CreateRecipeBook:109
    self.spinner_root = self.gridroot:AddChild(self:BuildSpinners())
    self.spinner_root:SetPosition(0, grid_h / 2 + 5)
end

function AutocookPanel:BuildSpinners()
    local root = Widget("spinner_root")

    local width_label  = 150
    local width_spinner = 150
    local height = 25
    local spacing = 5

    local function MakeSpinner(labeltext, options, initial_data, onchanged, hint_for)
        local total_width = width_label + width_spinner + spacing
        local wdg = Widget("labelspinner")

        local label = wdg:AddChild(Text(HEADERFONT, 18, labeltext))
        label:SetPosition((-total_width / 2) + (width_label / 2), 0)
        label:SetRegionSize(width_label, height)
        label:SetHAlign(ANCHOR_RIGHT)
        label:SetColour(UICOLOURS.BROWN_DARK)

        local spinner = wdg:AddChild(Spinner(
            options, width_spinner, height,
            { font = HEADERFONT, size = 18 },
            nil, COOKBOOK_ATLAS, nil, true))
        spinner:SetTextColour(UICOLOURS.BROWN_DARK)
        spinner:SetPosition((total_width / 2) - (width_spinner / 2), 0)
        spinner:SetOnChangedFn(function(selected, old)
            spinner:SetHoverText(hint_for(spinner:GetSelectedData()))
            onchanged(selected, old)
        end)
        spinner:SetSelected(initial_data)
        spinner:SetHoverText(hint_for(spinner:GetSelectedData()))

        return wdg, spinner
    end

    local sort_options = {
        { text = "默认",   data = "default" },
        { text = "名称",   data = "alphabetical" },
        { text = "生命",   data = "health" },
        { text = "饱食",   data = "hunger" },
        { text = "理智",   data = "sanity" },
    }

    local sort_widget, sort_spinner = MakeSpinner(
        "排序", sort_options, self.sort_mode,
        function(selected)
            if self._suppress_change then return end
            self.sort_mode = selected
            self:ApplyFilters()
        end,
        function(data) return GetOptionHint(sort_options, data) end)

    local foodtype_widget, foodtype_spinner = MakeSpinner(
        "种类", FOODTYPE_OPTIONS, self.foodtype_filter,
        function(selected)
            if self._suppress_change then return end
            self.foodtype_filter = selected
            self:ApplyFilters()
        end,
        function(data) return GetOptionHint(FOODTYPE_OPTIONS, data) end)

    self.sort_spinner = sort_spinner
    self.foodtype_spinner = foodtype_spinner

    -- 官方 BuildSpinners:703 = (#items - i + 1) * (height + 3)
    sort_widget:SetPosition(50, 2 * (height + 3))
    foodtype_widget:SetPosition(50, height + 3)

    root:AddChild(sort_widget)
    root:AddChild(foodtype_widget)

    return root
end

function AutocookPanel:BuildRecipeGrid()
    local cell_scale = CELL_SIZE / BASE_SIZE
    local focus_scale = cell_scale + 0.05

    local function CellCtor(context, index)
        local w = Widget("autocook-cell-" .. index)

        w.cell_root = w:AddChild(ImageButton(
            COOKBOOK_ATLAS,
            "cookbook_known.tex",
            "cookbook_known_selected.tex"))
        w.cell_root:SetNormalScale(cell_scale, cell_scale)
        w.cell_root:SetFocusScale(focus_scale, focus_scale)
        w.focus_forward = w.cell_root

        w.recipe_root = w.cell_root.image:AddChild(Widget("recipe_root"))

        w.food_img = w.recipe_root:AddChild(Image("images/global.xml", "square.tex"))
        w.food_img:ScaleToSize(FOOD_SIZE, FOOD_SIZE)

        w.medal_icon = w.recipe_root:AddChild(Image(COOKBOOK_ATLAS, "coin1.tex"))
        w.medal_icon:ScaleToSize(35, 35)
        w.medal_icon:SetPosition(BASE_SIZE / 2 - 23, BASE_SIZE / 2 - 25)
        w.medal_icon:Hide()

        w.cell_root:SetOnClick(function()
            if w.data ~= nil then
                self:OnCellClicked(w.data)
            end
        end)

        return w
    end

    local function CellApply(context, widget, data, index)
        widget.data = data

        if data == nil then
            widget.food_img:SetTexture("images/global.xml", "square.tex")
            widget.medal_icon:Hide()
            widget:Disable()
            widget:Hide()
            return
        end

        widget:Show()
        widget:Enable()

        local atlas, tex = GetRecipeIcon(data)
        widget.food_img:SetTexture(atlas, tex)
        widget.food_img:ScaleToSize(FOOD_SIZE, FOOD_SIZE)

        local pot = data.autocook_pot == true
        -- 调味模式里的料理都是身上已有的成品，直接按"可用"正常显色，不打灰
        local craftable = data.craftable == true or self.spice_mode
        local nearby = not craftable and data.autocook_nearby == true
        local selected = self.selected == data
        local medal_done = self.medal_food_set[data.prefab] == true

        local r, g, b, a
        if pot then
            -- 当前锅已填食材，反向算出这一锅会做的料理：金色高亮
            if selected then
                r, g, b, a = 1, 0.88, 0.45, 1
            else
                r, g, b, a = 0.95, 0.74, 0.28, 1
            end
        elseif craftable then
            -- 角色物品栏 + 所有打开容器就够：正常色，可一键制作
            if selected then
                r, g, b, a = 1, 0.92, 0.65, 1
            else
                r, g, b, a = 1, 1, 1, 1
            end
        elseif nearby then
            -- 材料在附近容器：灰色，需先右键取物
            if selected then
                r, g, b, a = 0.84, 0.80, 0.66, 0.90
            else
                r, g, b, a = 0.68, 0.68, 0.68, 0.72
            end
        else
            -- 无材料：深灰色
            if selected then
                r, g, b, a = 0.75, 0.70, 0.55, 0.80
            else
                r, g, b, a = 0.45, 0.45, 0.45, 0.45
            end
        end

        widget.cell_root.image:SetTint(r, g, b, a)
        widget.food_img:SetTint(1, 1, 1,
            (pot or craftable) and 1 or (nearby and 0.65 or 0.40))

        if medal_done then
            widget.medal_icon:Show()
        else
            widget.medal_icon:Hide()
        end

    end

    local grid = TEMPLATES.ScrollingGrid(
        {},
        {
            context = {},
            widget_width  = CELL_SIZE + CELL_SPACING,
            widget_height = CELL_SIZE + CELL_SPACING,
            force_peek    = true,
            num_visible_rows = VISIBLE_ROWS,
            num_columns      = COLS,
            item_ctor_fn = CellCtor,
            apply_fn     = CellApply,
            scrollbar_offset = 20,
            scrollbar_height_offset = -60,
        })

    grid.up_button:SetTextures(COOKBOOK_ATLAS, "quagmire_recipe_scroll_arrow_hover.tex")
    grid.up_button:SetScale(0.5)

    grid.down_button:SetTextures(COOKBOOK_ATLAS, "quagmire_recipe_scroll_arrow_hover.tex")
    grid.down_button:SetScale(-0.5)

    grid.scroll_bar_line:SetTexture(COOKBOOK_ATLAS, "quagmire_recipe_scroll_bar.tex")
    grid.scroll_bar_line:SetScale(.8)

    grid.position_marker:SetTextures(COOKBOOK_ATLAS, "quagmire_recipe_scroll_handle.tex")
    grid.position_marker.image:SetTexture(COOKBOOK_ATLAS, "quagmire_recipe_scroll_handle.tex")
    grid.position_marker:SetScale(.6)

    return grid
end

-------------------------------------------------------------------------------
-- 右侧详情（装饰 + 内容）
-------------------------------------------------------------------------------
function AutocookPanel:CreateDetails()
    -- 官方 cookbookpage_crockpot.lua:78,90 用网格滚动区宽度定位详情区
    local grid_w = self.recipe_grid:GetScrollRegionSize()
    local details_x = grid_w / 2 + 30

    local decor_root = self.panel_root:AddChild(Widget("details_decor_root"))
    decor_root:SetPosition(details_x, 0)

    local block = decor_root:AddChild(Image(COOKBOOK_ATLAS, "quagmire_recipe_menu_block.tex"))
    block:ScaleToSize(360, DETAILS_H)

    local corner = decor_root:AddChild(Image(COOKBOOK_ATLAS, "quagmire_recipe_corner_decoration.tex"))
    corner:ScaleToSize(100, 100)
    corner:SetPosition(-120, -190)

    corner = decor_root:AddChild(Image(COOKBOOK_ATLAS, "quagmire_recipe_corner_decoration.tex"))
    corner:ScaleToSize(-100, 100)
    corner:SetPosition(120, -190)

    self.details_root = self.panel_root:AddChild(Widget("details_root"))
    self.details_root:SetPosition(details_x, 0)

    self:RefreshDetails()
end

-- ============================================================
-- 详情面板（复用官方 PopulateRecipeDetailPanel 布局流，追加预览条）
-- ============================================================

local INGREDIENT_ICON_REMAP = {
    onion  = "quagmire_onion",
    tomato = "quagmire_tomato",
    acorn  = "acorn_cooked",
    trunk  = "trunk_cooked",
}
local INGREDIENT_NAME_REMAP = {
    acorn = "acorn_cooked",
    trunk = "trunk_cooked",
}

-- 预览条：固定占 60px，空配方用 4 个空槽占位，避免下方元素漂移。
-- 反向配方结果显示在左侧食谱网格，不占用详情区。
function AutocookPanel:_BuildPreviewBar(root, y)
    local has = self.preview_combos ~= nil and #self.preview_combos > 0
    local show_arrows = has and #self.preview_combos > 1

    local header_text = "空配方"
    if has and not self.preview_cookable then
        -- 只供右键取物的组合，不能再提示「点击烹饪按钮确认」
        header_text = #self.preview_combos > 1
            and string.format("附近容器食材 %d/%d · 右键取物", self.preview_index, #self.preview_combos)
            or "附近容器食材 · 先右键取物"
    elseif has then
        header_text = #self.preview_combos > 1
            and string.format("预填食材 %d/%d", self.preview_index, #self.preview_combos)
            or "预填食材 - 点击烹饪按钮确认"
    end

    local header = root:AddChild(Text(HEADERFONT, 16, header_text, UICOLOURS.BROWN_DARK))
    header:SetPosition(0, y)
    y = y - 22

    local ingredient_size = 30
    local x_spacing = 2
    local items = has and self.preview_combos[self.preview_index] or nil

    if items == nil then
        local start_x = -(4 * ingredient_size + 3 * x_spacing) / 2 + ingredient_size / 2
        for i = 1, 4 do
            local slot = root:AddChild(Image(COOKBOOK_ATLAS, "cookbook_missing.tex"))
            slot:ScaleToSize(ingredient_size, ingredient_size)
            slot:SetPosition(start_x + (i - 1) * (ingredient_size + x_spacing), y)
        end
        return y - ingredient_size - 8
    end

    local total_w = #items * ingredient_size + (#items - 1) * x_spacing
    local start_x = -total_w / 2 + ingredient_size / 2

    if show_arrows then
        local btn_left = root:AddChild(ImageButton("images/frontend.xml", "turnarrow_icon.tex", "turnarrow_icon.tex", nil, nil, nil, {1, 1}, {0, 0}))
        btn_left:SetScale(0.55, 0.55)
        btn_left:SetPosition(start_x - 25, y)
        btn_left:SetOnClick(function()
            self.preview_index = self.preview_index - 1
            if self.preview_index < 1 then self.preview_index = #self.preview_combos end
            if self.on_switch_combo ~= nil then self.on_switch_combo(self, self.preview_index) end
            self:RefreshDetails()
        end)
    end

    for i = 1, #items do
        local prefab = items[i]
        local img_atlas, img_name = self:_IngredientAtlas(prefab)
        local img = root:AddChild(Image("images/global.xml", "square.tex"))
        img:ScaleToSize(ingredient_size, ingredient_size)
        img:SetPosition(start_x + (i - 1) * (ingredient_size + x_spacing), y)
        img:SetTexture(img_atlas, img_name)
        local display_name = INGREDIENT_NAME_REMAP[prefab] or prefab
        img:SetHoverText(STRINGS.NAMES[string.upper(display_name)] or display_name:gsub("_", " "))
        img._ec_autocook_ingredient = prefab
    end

    if show_arrows then
        local btn_right = root:AddChild(ImageButton("images/frontend.xml", "turnarrow_icon.tex", "turnarrow_icon.tex", nil, nil, nil, {1, 1}, {0, 0}))
        btn_right:SetScale(-0.55, 0.55)
        btn_right:SetPosition(start_x + (#items - 1) * (ingredient_size + x_spacing) + 25, y)
        btn_right:SetOnClick(function()
            self.preview_index = self.preview_index + 1
            if self.preview_index > #self.preview_combos then self.preview_index = 1 end
            if self.on_switch_combo ~= nil then self.on_switch_combo(self, self.preview_index) end
            self:RefreshDetails()
        end)
    end

    return y - ingredient_size - 8
end

-- 按当前鼠标位置命中带指定标记的图标，返回标记值。
-- 详情区每次点击都会 KillAllChildren 重建图标（见 RefreshDetails），DST 的 focus 只在
-- 鼠标移动时刷新——鼠标停在原地再点同一图标时新图标没有 focus，靠 focus 找会失效。
-- 因此优先用官方 GetEntitiesAtScreenPoint 的坐标命中；focus 仅作键盘/无鼠标命中兜底。
-- 与 confighud「原地刷新避免重建丢焦点」同类问题，这里用坐标命中彻底不受重建影响。
function AutocookPanel:_FindFocusedMark(mark)
    if self.details_root == nil then return nil end

    -- 1) 坐标命中：从鼠标下的实体列表里找带标记的 widget（官方 frontend 同款命中源）
    if TheInput ~= nil and TheSim ~= nil and TheInput.mouse_enabled ~= false then
        local ents = TheSim:GetEntitiesAtScreenPoint(TheSim:GetPosition())
        for _, ent in ipairs(ents or {}) do
            local w = ent.widget
            while w ~= nil do
                if w[mark] ~= nil then
                    return w[mark]
                end
                w = w.parent
            end
        end
    end

    -- 2) 兜底：递归找有 focus 且带标记的图标
    local function Find(w)
        if w.focus and w[mark] ~= nil then
            return w[mark]
        end
        for _, child in pairs(w.children or {}) do
            local found = Find(child)
            if found ~= nil then return found end
        end
        return nil
    end
    return Find(self.details_root)
end

-- 食材图标（预览配方的食材格）带 _ec_autocook_ingredient 标记，右键据此取物
function AutocookPanel:_FindFocusedIngredient()
    return self:_FindFocusedMark("_ec_autocook_ingredient")
end

-- 制作配方食材图标带 _ec_cook_combo_index，左键命中即按整组配方烹饪
function AutocookPanel:_FindFocusedCookCombo()
    return self:_FindFocusedMark("_ec_cook_combo_index")
end

-- 调味粉图标带 _ec_spice_prefab
function AutocookPanel:_FindFocusedSpice()
    return self:_FindFocusedMark("_ec_spice_prefab")
end

-- 检测是否有「已发现配方」数据
function AutocookPanel:_HasIngredientData(prefab)
    local known = TheCookbook ~= nil and TheCookbook.preparedfoods ~= nil
        and TheCookbook.preparedfoods[prefab] or nil
    return known ~= nil and known.recipes ~= nil and next(known.recipes) ~= nil
end

function AutocookPanel:RefreshDetails()
    local root = self.details_root
    root:KillAllChildren()

    local data = self.selected
    if data == nil then
        local hint = root:AddChild(Text(HEADERFONT, 20,
            self.spice_mode and "点击料理查看详情" or "点击食谱查看详情", UICOLOURS.BROWN_DARK))
        hint:SetPosition(0, 40)
        return
    end

    local top = DETAILS_H / 2
    local left = -DETAILS_W / 2
    local image_size = 110
    local name_font_size = 34
    local title_font_size = 18

    -- ===== 复用官方 PopulateRecipeDetailPanel 布局 =====
    local y = top - 11

    -- 食谱名 + 分割线
    y = y - name_font_size / 2
    local title = root:AddChild(Text(HEADERFONT, name_font_size, data.name, UICOLOURS.BROWN_DARK))
    title:SetPosition(0, y)
    y = y - name_font_size / 2 - 4
    AddDetailsLine(root, 0, y - 10, -.55, "quagmire_recipe_line_break.tex")
    y = y - 30

    -- 图标框架 + 食物贴图
    local icon_size = image_size - 20
    local frame = root:AddChild(Image("images/quagmire_recipebook.xml", "cookbook_known.tex"))
    frame:ScaleToSize(image_size, image_size)
    y = y - image_size / 2
    frame:SetPosition(left + image_size / 2 + 30, y)
    y = y - image_size / 2

    local atlas, tex = GetRecipeIcon(data)
    local food_img = root:AddChild(Image(atlas, tex))
    -- 身上实体的 inventory 图标不一定是正方形，强制 ScaleToSize 会拉伸；
    -- 按原始宽高等比缩放到框内，保持长宽比。
    local iw, ih = food_img:GetSize()
    if iw ~= nil and ih ~= nil and iw > 0 and ih > 0 then
        local s = math.min(icon_size / iw, icon_size / ih)
        food_img:SetScale(s, s, 1)
    else
        food_img:ScaleToSize(icon_size, icon_size)
    end
    food_img:SetPosition(frame:GetPosition())

    -- 三维状态徽章（同官方）
    local details_x = 60
    local details_y = y + 85
    local status_scale = 0.7

    local function AddStatBadge(stat, x)
        local val = data.recipe_def ~= nil and data.recipe_def[stat] or 0
        val = math.floor(10 * val) / 10
        local id = (val >= 0) and stat or (stat .. "_bad")
        local badge = root:AddChild(TEMPLATES.MakeUIStatusBadge(id))
        badge:SetPosition(x, details_y)
        badge.status_value:SetString(tostring(val))
        badge:SetScale(status_scale)
        badge:SetHoverText(tostring(val))
    end
    AddStatBadge("health", details_x - 60)
    AddStatBadge("hunger", details_x)
    AddStatBadge("sanity", details_x + 60)

    if self.spice_mode then
        -- 调味模式：预览条与已发现配方都不适用，换成调味粉网格（1+1 组合）
        self:_BuildSpiceGrid(root, y - 30)
        return
    end

    -- ===== 当前料理制作配方：两列，左键点击按配方直接烹饪 =====
    y = y - 15
    self:_BuildCookCombos(root, y - 15)
end

-- 食材图标只取数据层从身上实体解析好的 atlas/image，不做任何图集名猜测
function AutocookPanel:_IngredientAtlas(prefab)
    local icon = self.ingredient_icons ~= nil and self.ingredient_icons[prefab] or nil
    if icon ~= nil and icon.atlas ~= nil and icon.image ~= nil then
        return icon.atlas, icon.image
    end
    return COOKBOOK_ATLAS, "cookbook_missing.tex"
end

-- preview_combos = { {prefab,...}, ... }，每项是一个可投料组合。
-- 两列滚动网格：每个 cell 是一条配方，内部每个食材独立底框 + Image，
-- 点其中任意一个就按该整组配方烹饪。
function AutocookPanel:_BuildCookCombos(root, y)
    local combos = self.preview_combos
    if combos == nil or #combos == 0 then
        return
    end

    AddDetailsLine(root, 0, y, 0.49)

    local ingredient_size = 30
    local x_spacing = 2

    local function CellCtor(context, index)
        local w = Widget("cook-combo-cell-" .. index)
        w.backings, w.icons = {}, {}
        for j = 1, 4 do
            local backing = w:AddChild(Image(COOKBOOK_ATLAS, "ingredient_slot.tex"))
            backing:ScaleToSize(ingredient_size, ingredient_size)
            backing:SetClickable(false)
            table.insert(w.backings, backing)
            local img = w:AddChild(Image("images/global.xml", "square.tex"))
            img:ScaleToSize(ingredient_size, ingredient_size)
            table.insert(w.icons, img)
        end
        return w
    end

    local function CellApply(context, widget, data, index)
        widget.data = data
        if data == nil then
            widget:Hide()
            return
        end
        widget:Show()
        local n = #data
        local total_w = n * ingredient_size + (n - 1) * x_spacing
        local start_x = -total_w / 2 + ingredient_size / 2
        for j = 1, 4 do
            local prefab = data[j]
            local backing, img = widget.backings[j], widget.icons[j]
            if prefab ~= nil then
                local x = start_x + (j - 1) * (ingredient_size + x_spacing)
                backing:SetPosition(x, 0)
                backing:Show()
                local atlas, tex = self:_IngredientAtlas(prefab)
                img:SetTexture(atlas, tex)
                img:SetPosition(x, 0)
                local display_name = INGREDIENT_NAME_REMAP[prefab] or prefab
                img:SetHoverText(STRINGS.NAMES[string.upper(display_name)]
                    or display_name:gsub("_", " "))
                img._ec_cook_combo_index = index
                -- 同一个图标也要能被右键识别为取物目标（左键整组烹饪 / 右键取该食材）
                img._ec_autocook_ingredient = prefab
                img:Show()
            else
                backing:Hide()
                img:Hide()
            end
        end
    end

    local cell_w, cell_h = 158, 38
    local grid_top = y - 8
    local grid_bottom = -DETAILS_H / 2 + 20
    local rows = math.max(1, math.floor((grid_top - grid_bottom) / cell_h))
    local grid = root:AddChild(TEMPLATES.ScrollingGrid(
        combos,
        {
            context = {},
            widget_width  = cell_w,
            widget_height = cell_h,
            num_visible_rows = rows,
            num_columns      = 2,
            item_ctor_fn = CellCtor,
            apply_fn     = CellApply,
            end_offset   = 1,
            scrollbar_offset = 8,
            scrollbar_height_offset = -8,
        }))
    grid:SetPosition(0, grid_top - rows * cell_h / 2)
    HideScrollBar(grid)
end

-- 调味粉网格：6 列滚动网格，数据层注入 self.spices，
-- 每项含 prefab/name/atlas/image（atlas/image 来自身上实体的真实贴图）
local function SpiceItemAtlas(spice)
    local atlas, tex = spice.atlas, spice.image
    if atlas ~= nil and tex ~= nil then
        return atlas, tex
    end
    tex = spice.prefab .. ".tex"
    -- 兜底：身上的实体没给出贴图时才按 prefab 查图集
    atlas = GetInventoryItemAtlas(tex, true) or GetInventoryItemAtlas(tex)
    if atlas ~= nil and TheSim:AtlasContains(atlas, tex) then
        return atlas, tex
    end
    return COOKBOOK_ATLAS, "cookbook_missing.tex"
end

function AutocookPanel:_BuildSpiceGrid(root, y)
    AddDetailsLine(root, 0, y, 0.49)

    local function CellCtor(context, index)
        local w = Widget("spice-cell-" .. index)
        local icon_size = 50
        w.backing = w:AddChild(Image(COOKBOOK_ATLAS, "ingredient_slot.tex"))
        w.backing:ScaleToSize(icon_size, icon_size)
        w.backing:SetClickable(false)
        w.img = w:AddChild(Image("images/global.xml", "square.tex"))
        w.img:ScaleToSize(icon_size, icon_size)
        w.focus_forward = w.img
        return w
    end

    local function CellApply(context, widget, data, index)
        widget.data = data
        if data == nil then
            widget:Hide()
            return
        end
        widget:Show()
        local atlas, tex = SpiceItemAtlas(data)
        widget.img:SetTexture(atlas, tex)
        widget.img:SetHoverText(data.name)
        widget.img._ec_spice_prefab = data.prefab
    end

    -- ScrollingGrid 的裁剪区以自身位置为中心（scissor_y = -height/2），
    -- 所以要按"分割线下沿 → 详情区底"算出可用高度，再把中心放到该区间中点。
    local cell = 56
    local grid_top = y - 8
    local grid_bottom = -DETAILS_H / 2 + 20
    local rows = math.max(1, math.floor((grid_top - grid_bottom) / cell))
    local grid_height = rows * cell

    local grid = root:AddChild(TEMPLATES.ScrollingGrid(
        self.spices,
        {
            context = {},
            widget_width  = cell,
            widget_height = cell,
            num_visible_rows = rows,
            num_columns      = 6,
            item_ctor_fn = CellCtor,
            apply_fn     = CellApply,
            end_offset   = 1,   -- 滚到底时最后一行完整可见
            scrollbar_offset = 8,
            scrollbar_height_offset = -8,
        }))
    grid:SetPosition(0, grid_top - grid_height / 2)
    HideScrollBar(grid)
end

function AutocookPanel:SetSpiceList(spices)
    self.spices = spices or {}
    self:RefreshDetails()
end

-------------------------------------------------------------------------------
-- 数据注入
-------------------------------------------------------------------------------
function AutocookPanel:_SetupIngredientDetails(prefab, parent, y)
    local known = TheCookbook ~= nil and TheCookbook.preparedfoods ~= nil
        and TheCookbook.preparedfoods[prefab] or nil
    if known == nil or known.recipes == nil or next(known.recipes) == nil then
        return
    end

    local recipes = known.recipes  -- array of ingredient arrays

    local ingredient_size = 30
    local x_spacing = 2
    local row_h = ingredient_size + 5
    local icon_y = y - ingredient_size / 2

    if #recipes <= 3 then
        for b = 1, #recipes do
            local items = recipes[b]
            local x = -((#items + 1) * ingredient_size + (#items - 1) * x_spacing) / 2
            for i = 1, #items do
                local ing_name = INGREDIENT_ICON_REMAP[items[i]] or items[i]
                local img_name = ing_name .. ".tex"
                local img_atlas = GetInventoryItemAtlas(img_name, true)
                local img = parent:AddChild(Image(img_atlas or COOKBOOK_ATLAS, img_atlas ~= nil and img_name or "cookbook_missing.tex"))
                img:ScaleToSize(ingredient_size, ingredient_size)
                img:SetPosition(x + i * ingredient_size + (i - 1) * x_spacing, icon_y - (b - 1) * row_h)
                local display_name = INGREDIENT_NAME_REMAP[items[i]] or items[i]
                img:SetHoverText(STRINGS.NAMES[string.upper(display_name)] or display_name:gsub("_", " "))
                img._ec_autocook_ingredient = items[i]
            end
        end
    else
        local width = 4 * ingredient_size + 3 * x_spacing
        local col_gap = 8
        for b = 1, #recipes do
            local items = recipes[b]
            local col = b % 2
            local row = math.floor((b - 1) / 2)
            local x_offset = (col == 1) and (-width - ingredient_size + col_gap / 2) or (-col_gap / 2)
            for i = 1, #items do
                local ing_name = INGREDIENT_ICON_REMAP[items[i]] or items[i]
                local img_name = ing_name .. ".tex"
                local img_atlas = GetInventoryItemAtlas(img_name, true)
                local img = parent:AddChild(Image(img_atlas or COOKBOOK_ATLAS, img_atlas ~= nil and img_name or "cookbook_missing.tex"))
                img:ScaleToSize(ingredient_size, ingredient_size)
                img:SetPosition(x_offset + i * ingredient_size + (i - 1) * x_spacing, icon_y - row * row_h)
                local display_name = INGREDIENT_NAME_REMAP[items[i]] or items[i]
                img:SetHoverText(STRINGS.NAMES[string.upper(display_name)] or display_name:gsub("_", " "))
                img._ec_autocook_ingredient = items[i]
            end
        end
    end
end

-- 数据层的枚举分帧预算挂在 widget 更新循环里；开锅 StartUpdating、关锅 StopUpdating
function AutocookPanel:OnUpdate(dt)
    if self.on_update ~= nil then
        self.on_update(dt)
    end
end

function AutocookPanel:SetPreviewCombos(combos, cookable, ingredient_icons)
    self.preview_combos = combos
    self.preview_cookable = cookable == true
    self.ingredient_icons = ingredient_icons or {}
    self.preview_index = 1
    self:RefreshDetails()
end

function AutocookPanel:SetRecipeList(recipes)
    local previous = self.selected ~= nil and self.selected.prefab or nil

    self.all_recipes = recipes or {}
    -- 食谱目录是跨开锅复用的表，档位必须先清掉，否则新一轮会用上一锅的旧标记取组合
    for _, recipe in ipairs(self.all_recipes) do
        recipe.craftable = false
        recipe.autocook_nearby = false
    end
    self.selected = nil
    self._user_selected = false
    self._last_craftable_key = nil

    if previous ~= nil then
        for _, recipe in ipairs(self.all_recipes) do
            if recipe.prefab == previous then
                self.selected = recipe
                break
            end
        end
    end

    if self.selected == nil then
        self.selected = self.all_recipes[1]
    end

    -- 换新食谱目录（换锅 / 换调味站）后清掉上一轮的预览并立刻刷新详情，
    -- 否则详情区会残留上一道烹饪面板的料理。
    self.preview_combos = nil
    self.preview_cookable = false
    self:BuildFoodtypeOptions()
    self:RefreshDetails()
end

-- 未手动选过食谱时，自动落在「可一键烹饪」的食谱上；
-- 没有可做的才退到「附近有材料」，最后才轮到无材料。
function AutocookPanel:SelectBestCraftable()
    local best = nil
    for _, recipe in ipairs(self.filtered_recipes) do
        if recipe.craftable == true then
            best = recipe
            break
        end
    end
    if best == nil then
        for _, recipe in ipairs(self.filtered_recipes) do
            if recipe.autocook_nearby == true then
                best = recipe
                break
            end
        end
    end
    if best == nil then
        best = self.filtered_recipes[1]
    end

    if best == nil or best == self.selected then
        return
    end
    self.selected = best
    self.recipe_grid:RefreshView()
    self:RefreshDetails()
end

function AutocookPanel:SetCraftableMap(craftable_map)
    self.craftable_map = craftable_map or {}

    for _, recipe in ipairs(self.all_recipes) do
        recipe.craftable = self.craftable_map[recipe.prefab] == true
    end

    self:ApplyFilters()

    -- 档位没变就不重建预览：planner 分帧期间每 0.35s 会重算一次
    local parts = {}
    for _, recipe in ipairs(self.all_recipes) do
        if recipe.craftable then
            table.insert(parts, "c:" .. recipe.prefab)
        elseif recipe.autocook_nearby then
            table.insert(parts, "n:" .. recipe.prefab)
        end
    end
    local key = table.concat(parts, ",")
    if key == self._last_craftable_key then
        return
    end
    self._last_craftable_key = key

    if not self._user_selected then
        self:SelectBestCraftable()
    end
    -- 档位变了必须重取当前选中食谱的组合，否则 Cook 会用旧配方的投料条目
    if self.selected ~= nil and self.on_fill ~= nil then
        self.on_fill(self, self.selected)
    end
end

-- 通道 2：把「当前锅会做出什么」标到食谱网格，而不是详情区。
function AutocookPanel:SetPotCandidates(candidates)
    self.pot_candidates = candidates

    for _, recipe in ipairs(self.all_recipes) do
        recipe.autocook_pot = false
        recipe.autocook_pot_random = false
    end

    if candidates ~= nil and candidates.names ~= nil then
        local by_prefab = {}
        for _, recipe in ipairs(self.all_recipes) do
            by_prefab[recipe.prefab] = recipe
        end
        for _, name in ipairs(candidates.names) do
            local recipe = by_prefab[name]
            if recipe ~= nil then
                recipe.autocook_pot = true
                recipe.autocook_pot_random = not candidates.deterministic
            end
        end
    end

    -- 过滤列表变了，必须重跑 ApplyFilters（只 RefreshView 不会隐藏无关食谱）
    self:ApplyFilters()
end

function AutocookPanel:SetMedalFoodSet(food_set)
    self.medal_food_set = food_set or {}
    self.recipe_grid:RefreshView()
end

function AutocookPanel:BuildFoodtypeOptions()
    self._suppress_change = true
    self.foodtype_spinner:SetOptions(FOODTYPE_OPTIONS)
    self.foodtype_spinner:SetSelected(self.foodtype_filter)
    self.foodtype_spinner:SetHoverText(GetOptionHint(FOODTYPE_OPTIONS, self.foodtype_filter))
    self._suppress_change = false
end

-------------------------------------------------------------------------------
-- 筛选 / 排序
-------------------------------------------------------------------------------
function AutocookPanel:ApplyFilters()
    -- 筛选口径对齐官方 cookbookpage_crockpot.lua:611：其他=非肉非素，
    -- 副作用看 oneat_desc/temperature，不完整看 TheCookbook 的配方发现数据。
    local function KeepByFilter(recipe)
        local filter = self.foodtype_filter
        if filter == FILTER_ALL then
            return true
        end
        local foodtype = recipe.foodtype or FOODTYPE.GENERIC
        if filter == FOODTYPE.MEAT then
            return foodtype == FOODTYPE.MEAT
        elseif filter == FOODTYPE.VEGGIE then
            return foodtype == FOODTYPE.VEGGIE
        elseif filter == FILTER_OTHER then
            return foodtype ~= FOODTYPE.MEAT and foodtype ~= FOODTYPE.VEGGIE
        elseif filter == FILTER_SIDEEFFECTS then
            local def = recipe.recipe_def or {}
            return def.oneat_desc ~= nil or def.temperature ~= nil
        elseif filter == FILTER_INCOMPLETE then
            local known = TheCookbook ~= nil and TheCookbook.preparedfoods ~= nil
                and TheCookbook.preparedfoods[recipe.prefab] or nil
            return known == nil or known.recipes == nil or not known.has_eaten
        end
        return true
    end

    -- 锅内已填食材：网格只显示反向预测出来的料理，避免已确认结果旁边还堆着无关食谱。
    -- 没有任何预测料理能对应到食谱目录时，退化为正常显示全部食谱。
    local pot_only = false
    for _, recipe in ipairs(self.all_recipes) do
        if recipe.autocook_pot == true then
            pot_only = true
            break
        end
    end

    local filtered = {}
    for _, recipe in ipairs(self.all_recipes) do
        local keep = true

        if keep and pot_only then
            -- 锁定用户当前选中项：锅内填了食材后网格只显示反向预测料理，
            -- 但若把手动选中的料理也筛掉，下面会清掉 _user_selected 并自动改选，
            -- 导致「我想做的料理」被填进去的食材顶掉。这里始终保留选中项。
            keep = recipe.autocook_pot == true or recipe == self.selected
        end

        -- 只看预测料理时忽略食物类型筛选，否则可能把预测结果全筛掉
        if keep and not pot_only and not KeepByFilter(recipe) then
            keep = false
        end

        if keep then
            table.insert(filtered, recipe)
        end
    end

    self:SortRecipes(filtered)

    self.filtered_recipes = filtered
    self.recipe_grid:SetItemsData(filtered)
    self.recipe_grid:RefreshView()

    if self.selected ~= nil then
        local still_visible = false
        for _, recipe in ipairs(filtered) do
            if recipe == self.selected then
                still_visible = true
                break
            end
        end
        if not still_visible then
            -- 选中项被筛掉时重取组合，避免详情换了食谱而 Cook 仍投旧配方的料
            self.selected = nil
            self._user_selected = false
            self:SelectBestCraftable()
            if self.selected == nil then
                self:RefreshDetails()
            elseif self.on_fill ~= nil then
                self.on_fill(self, self.selected)
            end
        end
    end
end

function AutocookPanel:SortRecipes(list)
    local mode = self.sort_mode

    -- 三档优先：可做 → 附近有材料（灰色）→ 无材料（深灰）
    local function TierOf(recipe)
        if recipe.craftable == true then return 0 end
        if recipe.autocook_nearby == true then return 1 end
        return 2
    end

    local function craftable_first(a, b)
        local ta, tb = TierOf(a), TierOf(b)
        if ta ~= tb then
            return ta < tb
        end
        return nil
    end

    local function StatSort(stat)
        table.sort(list, function(a, b)
            local cf = craftable_first(a, b)
            if cf ~= nil then return cf end
            local va = a[stat] or 0
            local vb = b[stat] or 0
            if va == vb then
                return (a.name or "") < (b.name or "")
            end
            return va > vb
        end)
    end

    if mode == "alphabetical" then
        table.sort(list, function(a, b)
            local cf = craftable_first(a, b)
            if cf ~= nil then return cf end
            return (a.name or "") < (b.name or "")
        end)
    elseif mode == "health" then
        StatSort("health")
    elseif mode == "hunger" then
        StatSort("hunger")
    elseif mode == "sanity" then
        StatSort("sanity")
    else
        table.sort(list, function(a, b)
            local cf = craftable_first(a, b)
            if cf ~= nil then return cf end
            local pa = a.priority or 0
            local pb = b.priority or 0
            if pa == pb then
                return (a.name or "") < (b.name or "")
            end
            return pa > pb
        end)
    end
end

-------------------------------------------------------------------------------
-- 交互
-------------------------------------------------------------------------------
function AutocookPanel:OnCellClicked(data)
    if data == nil then
        return
    end

    self.selected = data
    self._user_selected = true
    self.recipe_grid:RefreshView()
    self:RefreshDetails()

    -- 单击即取预览：可做 / 附近有材料都要能看到所需食材（右键取物入口）；
    -- 调味模式只是选中料理，没有组合预览，不需要 on_fill。
    if not self.spice_mode and self.on_fill ~= nil then
        self.on_fill(self, data)
    end
end

return AutocookPanel