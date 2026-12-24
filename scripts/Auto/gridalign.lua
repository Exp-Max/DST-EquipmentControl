-------------------------------------------------------------------------------
-- 几何对齐模块
--
-- 设计取向（极简 / 尽量交给官方）：
--   * 官方 Placer:SetBuilder 一次性调 CanStartAxisAlignedPlacementForItem 决定
--     axisalignedplacementallowedbyitem；之后每帧的可见性与切片刷新全部由官方
--     Placer:OnUpdate 自己驱动（placer.lua:432-439）。所以本模块 **不 hook OnUpdate**，
--     只把「哪些东西算可对齐」交给官方，官方就会自己显示、自己刷新。
--   * 每帧唯一的钩子是 GetAxisAlignedPlacementTransform——而且它本来就是官方每帧
--     调用的，我们只改返回值里的取整方式：除基础 1x1（cell≈一个地皮）外，其余网格
--     （含 16x16 等更小网格）一律改用顶点取整（对齐到分割线 / 网格线交点，即本模块
--     核心目的），仅 1x1 退回官方原生「格子中心」避免偏四角；
--     另保留 z 原点修正与船上原点（顶点对齐对除 1x1 外的所有网格生效，墙/整数米仍走官方 snap_to_meters）。
--   * 隐藏建造虚影 / 隐藏光标数量耐久：官方每帧都会 inst:Show()（placer.lua:541,560），
--     所以改成一次性中和 inst.Show，而不是每帧重设。
--   * 无额外美术资源、无每物品间距、无变色。
--
-- 两个网格的边界（当前动作配合官方 placer 状态，二者互斥，任何时刻只显示一个）；
-- 另有一层独立的白色地皮方框（6c），只跟随建造光标所在瓦片，不与网格计数冲突：
--   * 官方建造网格 —— BUILD / DEPLOY（放置）：官方 placer 自带，本模块只做增强
--     （放开船、顶点取整、插 16x16 档位、隐藏虚影），绝不另起一套；
--     地皮 / 墙体这类不适用网格的交给官方自己的吸附规则（见 NonGridModes）。
--   * 我们的对齐网格 —— DROP（落点）：只有当前动作是 DROP 且没有官方 placer 时显示；
--     建造/部署物品继续使用官方网格，DROP 的实际落点仍走同一套吸附计算。
--
-- 借鉴建筑对齐 Pro（3507292297）的三处设计：
--   1. 官方档位表「有序插入」+ 条目打标记，可精确插撤
--   2. placer hook 用 substitute / overlay 双模式包装，原生函数永远保留
--   3. 落点用「单一 snappos 源头」：先算好，再统一 SetActionPoint，
--      保证显示用与最终落点是同一个值
--   4. 建造光标下的白色地皮方框（Tile Outline）：用官方 tile_outline 预制实现
--   另：船上以平台中心为吸附原点（官方 placer 只处理旋转，不处理吸附原点）
-------------------------------------------------------------------------------

local ConfigUtil = require("util/configutil")
local CONFIG = ConfigUtil.CONFIG

local GAU = require("util/gridalignutil")
local ItemUtil = require("util/itemutil")
local PlayerUtil = require("util/playerutil")
ConfigUtil:SetModuleAPI("gridalign", { GridAlignUtil = GAU })  -- 供其它模块复用

-- 锄地网格档位（互斥）：0=关 / 1=2x2 / 2=3x3 / 3=4x4 / 4=六边形。
-- 总开关一关立即返回 0，不留任何吸附/标记残留。
local function FarmMode()
    if not CONFIG.GRIDALIGN_ENABLED then return GAU.FARM_OFF end
    return CONFIG.GRIDALIGN_FARM or GAU.FARM_OFF
end

-- 总开关优先：关掉时所有细分开关一律视为关（含隐藏虚影这类附加项），
-- 保证「总开关一关，本模块所有改动立刻失效」，不留残留状态。
-- 所有取配置的地方都走这里，避免漏掉某一处导致关不掉。
local function OptOn(key)
    return CONFIG.GRIDALIGN_ENABLED == true and CONFIG[key] == true
end

-- 有效透明度：总开关 + 半透明开关都开时取 alpha 配置值，否则完全不透明
local function EffectiveAlpha()
    if not CONFIG.GRIDALIGN_ENABLED then return 1.0 end
    if not CONFIG.GRIDALIGN_TRANSPARENCY then return 1.0 end
    return CONFIG.GRIDALIGN_ALPHA or 0.6
end

-- 所有网格实体共用同一套透明度处理：保留官方/农田网格当前的 RGB，
-- 只覆盖可见实体的 alpha；隐藏的官方辅助格仍保持 alpha=0。
local function ApplyGridEntityAlpha(ent, force)
    if ent == nil or not ent:IsValid() or ent.AnimState == nil then return end
    local r, g, b, a = ent.AnimState:GetMultColour()
    if force or a > 0 then
        ent.AnimState:SetMultColour(r, g, b, EffectiveAlpha())
    end
end

-- 顶点模式（对齐到自身网格线交点 / 分割线）对「除基础 1x1 外的所有网格」启用：
--   · 更大的网格（单格跨越多块地皮，如 2x2/3x3 等大结构）
--   · 更小的网格（如 16x16 这类细分网格）
-- 只有基础 1x1 网格（cell≈一个地皮）退回瓦片中心，避免整张网格偏到四角、与真实地皮错位。
-- 这正是本模块的核心目的：让官方建造网格能生成在分割线上。
local function VertexEnabled(intervals)
    if not OptOn("GRIDALIGN_VERTEX") then return false end
    if intervals == nil or intervals == 0 then return false end
    local ts = GAU:GetTileScale()
    local cell = 1 / intervals
    -- 仅基础 1x1（cell≈一个地皮）退回瓦片中心；其余网格（含 16x16 小网格）都顶点对齐。
    return math.abs(cell - ts) > 1e-6
end



-- 本文件走 modimport，运行在 mod 环境，GLOBAL 可用；但一律安全取值，
-- 避免常量尚未就绪 / 版本差异导致的 nil 索引崩溃（取不到就退化成「不做扩展」）
local G         = GLOBAL
local Vector3   = G.Vector3
local ACTIONS   = G.ACTIONS or {}
local DEPLOYMODE = G.DEPLOYMODE or {}

-- 与官方建筑对齐一致：按住临时自由放置键时，农田网格只让路，不改动作坐标。
local function FarmFreePlacement()
    return G.TheInput ~= nil
        and G.TheInput:IsControlPressed(G.CONTROL_AXISALIGNEDPLACEMENT_TOGGLEMOD)
end

-- 用官方部署权限识别能力，兼容获得 plantkin 等能力的角色，不绑定角色 prefab。
local Placer           = require("components/placer")
local PlayerController = require("components/playercontroller")

-------------------------------------------------------------------------------
-- 包装器（仿 Pro 的 sap_sX / sap_oX 双模式）
--   substitute：有自定义实现则交给它，由它决定是否/如何调原生
--               （原生函数作为第 2 个参数传入）；没有则直接走原生
--   overlay：先无条件跑原生，再追加自定义（用于「补充」而非「替换」）
-- 自定义实现挂在类表上（Placer.ga_sXxx），实例通过类元表可见，无需逐实例设置
-------------------------------------------------------------------------------
local function WrapSubstitute(component, name)
    local original = component[name]
    if original == nil then return nil end
    local slot = "ga_s" .. name
    component[name] = function(self, ...)
        if self[slot] then
            return self[slot](self, original, ...)
        end
        return original(self, ...)
    end
    return original
end

local function WrapOverlay(component, name)
    local original = component[name]
    if original == nil then return nil end
    local slot = "ga_o" .. name
    component[name] = function(self, ...)
        local ret = original(self, ...)
        if self[slot] then
            self[slot](self, ...)
        end
        return ret
    end
    return original
end

-------------------------------------------------------------------------------
-- 「不适用网格」的放置类（按官方 placer 自带的 snap 标志 / 物品的 deploy 模式识别）
--   * 地皮：一次一格，官方按瓦片中心落子，格线没有意义
--   * 墙体：落在整数米上，放不到网格线上，网格顶点对墙没有意义
--   * 船用护舷：贴船边，同理
--   这类交给官方自己的吸附规则：统一网格既不显示，也不吸附。
-------------------------------------------------------------------------------
local NonGridModes = {
    { flag = "snap_to_tile",      mode = DEPLOYMODE.TURF },
    { flag = "snap_to_half_tile", mode = nil },
    { flag = "snap_to_meters",    mode = DEPLOYMODE.WALL },
    { flag = "snaptogrid",        mode = nil },
    { flag = "snap_to_boat_edge", mode = nil },
}

-------------------------------------------------------------------------------
-- 1. 让官方把船也当「可对齐物」——官方随后自己完成显示与刷新
--    （官方 SetBuilder 里只调一次，故这里不是每帧开销）
-------------------------------------------------------------------------------
WrapSubstitute(Placer, "CanStartAxisAlignedPlacementForItem")
Placer.ga_sCanStartAxisAlignedPlacementForItem = function(self, original, item)
    local ret = original(self, item)
    if ret or not CONFIG.GRIDALIGN_ENABLED then return ret end
    -- 船：官方 placer.lua:182 用 HasAnyTag("tile_deploy","groundtile","boatbuilder")
    -- 显式排除轴对齐，导致船下水没有网格。而船只 placer（boat_item_placer 等）的
    -- MakePlacer 参数 snap/metersnap 均为 false，即没有任何 snap 标志，
    -- 会正常落入轴对齐分支（placer.lua:431），所以这里放开即可显示并对齐。
    if item ~= nil and item:HasTag("boatbuilder") and OptOn("GRIDALIGN_BOAT") then
        return true
    end
    return ret
end

-------------------------------------------------------------------------------
-- 2. 唯一的每帧钩子：吸附取整（本来就是官方每帧调用，我们只改返回值）
--    本模块核心目的：让官方建造网格能对齐到「分割线 / 网格线交点」（顶点模式），
--    而非永远钉在瓦片中心。为此在官方「格子中心」取整基础上，除基础 1x1 外
--    （含 16x16 等更小网格）改用顶点取整 floor((x-ox)*i + 0.5)；仅 1x1 退回官方中心。
--    本钩子保留两处真正的修复：
--      · 修正官方 z 误用 worldoffsetx 的 bug（z 改用 worldoffsetz）
--      · 船上以平台中心为原点（官方只处理旋转，不处理吸附原点）
-------------------------------------------------------------------------------
WrapSubstitute(Placer, "GetAxisAlignedPlacementTransform")
Placer.ga_sGetAxisAlignedPlacementTransform = function(self, original, x, y, z, ignorescale, ...)
    if self.ga_farm_seed then
        local sx, sz = GAU:FarmSpot(x, z, FarmMode())
        return sx, y, sz
    end
    local h = self.axisalignedhelpers
    if h == nil then
        return original(self, x, y, z, ignorescale, ...)
    end
    local i = h.intervals
    if i == nil or i == 0 then
        return original(self, x, y, z, ignorescale, ...)
    end

    -- 修正官方 z 误用 worldoffsetx；船上以平台中心为原点（官方只处理旋转）
    local ox, oz = nil, nil
    local px, pz = GAU:GetPlatformOrigin(x, z, self.builder)
    if px ~= nil then
        ox, oz = px, pz
    else
        ox, oz = h.worldoffsetx, h.worldoffsetz
    end

    -- 顶点对齐（生成在分割线 / 网格线交点）对所有「非基础 1x1」网格启用（含 16x16 小网格）；
    -- 仅基础 1x1 退回官方原生「格子中心」取整，避免整张网格偏到四角。
    -- 注意 ignorescale 语义（同官方 placer.lua:269-271）：为真时不除以 intervals。
    local inv = 1 / i
    local vertex = VertexEnabled(i)
    if ignorescale then
        local fx = vertex and math.floor((x - ox) * i + 0.5) or (math.floor((x - ox) * i) + 0.5)
        local fz = vertex and math.floor((z - oz) * i + 0.5) or (math.floor((z - oz) * i) + 0.5)
        return fx + ox, y, fz + oz
    end
    local gx = vertex and (math.floor((x - ox) * i + 0.5) * inv + ox)
                            or ((math.floor((x - ox) * i) + 0.5) * inv + ox)
    local gz = vertex and (math.floor((z - oz) * i + 0.5) * inv + oz)
                            or ((math.floor((z - oz) * i) + 0.5) * inv + oz)
    return gx, y, gz
end

-------------------------------------------------------------------------------
-- 3. 16x16 小网格：有序插进官方档位表，即可参与官方自带的网格切换
--    CycleAxisAlignmentValues 按「最接近当前 intervals 的档位 +1」循环，无需改切换逻辑
--    intervals = 4 => 每格 1/4 世界单位 => 一个瓦片 16x16 格
--    仿 Pro 的 AddInterval：按 data 降序（由细到粗）有序插入，并给条目打 ga_mod 标记
-------------------------------------------------------------------------------
local GRID16_INTERVALS = GAU:CellsPerTileToIntervals(16)
local GRID16_TEXT = "16x16 (0.25)"
local _grid16_injected = false

-- 档位表在调用时读取而非加载期捕获：官方可能在之后重建该表
local function GetAlignmentValues()
    local values = G.AXISALIGNMENT_VALUES
    if type(values) ~= "table" then return nil end
    return values
end

-- 有序插入：官方表为降序（2, 1, 0.5, 0.25 = 由细到粗），
-- 找到第一个比它小的项插到其前面；都不小则追加到末尾
local function InsertSorted(values, data, text)
    for _, v in ipairs(values) do
        if v.data == data then return false end   -- 已存在（可能是别模组/官方同值）
    end
    local pos = #values + 1
    for idx, v in ipairs(values) do
        if v.data < data then pos = idx break end
    end
    table.insert(values, pos, { text = text, data = data, ga_mod = true })
    return true
end

local function InjectGrid16()
    if _grid16_injected then return end
    local values = GetAlignmentValues()
    if values == nil then return end
    InsertSorted(values, GRID16_INTERVALS, GRID16_TEXT)
    _grid16_injected = true
end

local function RemoveGrid16()
    local values = GetAlignmentValues()
    if values == nil or not _grid16_injected then return end
    -- 只移除带 ga_mod 标记的自己的条目，避免误删同值的官方/其它模组档位
    for i = #values, 1, -1 do
        if values[i].ga_mod then
            table.remove(values, i)
        end
    end
    _grid16_injected = false
end

-- 可重试的注入：AXISALIGNMENT_VALUES 由 componentutil.lua 定义，
-- 若在 modmain 加载期尚未就绪，加载期那次会静默失败，故在首个 placer 创建时补做
local function TryInjectGrid16()
    if not OptOn("GRIDALIGN_GRID16") then return end
    InjectGrid16()
end
TryInjectGrid16()   -- 加载期先试一次（失败则由 placer 创建时补做）

-------------------------------------------------------------------------------
-- 4. 一次性设置（每个 placer 实例只跑一次，不是每帧）
-------------------------------------------------------------------------------
local function GetCursorWidget()
    -- 走 G.ThePlayer：mod 环境下 ThePlayer 可能尚未就绪，统一从 GLOBAL 取
    local player = G.ThePlayer
    local hud = player and player.HUD
    local controls = hud and hud.controls
    local mf = controls and controls.mousefollow
    if mf and mf.children then
        for _, child in pairs(mf.children) do return child end
    end
    return nil
end

AddComponentPostInit("placer", function(self)
    local inst = self.inst

    -- 首个 placer 创建时核心脚本必定已加载，此处补做 16x16 档位注入
    -- （加载期那次可能因 AXISALIGNMENT_VALUES 尚未就绪而失败）
    TryInjectGrid16()

    -- 隐藏建造虚影：官方每帧 inst:Show()，这里一次性把 Show 中和掉。
    -- 闭包每次读取配置（不是加载期快照），所以总开关/本开关一关，下一帧就恢复显示
    local _Show = inst.Show
    inst.Show = function(...)
        if not OptOn("GRIDALIGN_HIDEPLACER") then
            return _Show(...)
        end
    end
    if OptOn("GRIDALIGN_HIDEPLACER") then
        inst:Hide()
    end

    -- 隐藏鼠标跟随物上的耐久 / 数量；placer 移除时还原，避免影响后续物品
    local cursor = GetCursorWidget()
    local hidden = {}
    if cursor then
        if OptOn("GRIDALIGN_HIDEPERCENT") and cursor.percent then
            cursor.percent:Hide()
            hidden.percent = cursor.percent
        end
        if OptOn("GRIDALIGN_HIDEQUANTITY") and cursor.quantity then
            cursor.quantity:Hide()
            hidden.quantity = cursor.quantity
        end
    end
    if hidden.percent or hidden.quantity then
        inst:ListenForEvent("onremove", function()
            -- percent/quantity 是 Widget 而不是实体：IsValid() 是 EntityScript 的方法，
            -- Widget 上没有（直接调会报 attempt to call method 'IsValid'）。
            -- 且这些 widget 可能已被 Kill，故用 pcall 兜底还原显示。
            if hidden.percent then pcall(hidden.percent.Show, hidden.percent) end
            if hidden.quantity then pcall(hidden.quantity.Show, hidden.quantity) end
        end)
    end
end)
-- 网格透明度：官方 Placer:OnUpdate → UpdateAxisAlignedHelpers 对 axisalignedhelpers.cache
-- 中的 axisalignedplacement_outline 实体设色（红/绿 + alpha=intensity）。
-- 后处理：保留官方校验色 RGB，只将可见瓦片的 alpha 覆写为配置值。
WrapOverlay(Placer, "OnUpdate")
Placer.ga_oOnUpdate = function(self, dt)
    local helpers = self.axisalignedhelpers
    if helpers == nil then return end
    local cache = helpers.cache
    if cache == nil then return end
    -- 种子模式由下面的 farm_marks 池统一绘制，隐藏官方 placer 自带的
    -- 辅助实体，避免同一位置出现两套网格。
    if self.ga_farm_seed then
        helpers.visible = false
        for _, v in ipairs(cache) do
            local ent = v.ent
            if ent ~= nil and ent:IsValid() then ent:Hide() end
        end
        return
    end
    if EffectiveAlpha() >= 1.0 then return end
    for _, v in ipairs(cache) do
        local ent = v.ent
        if ent ~= nil and ent:IsValid() then
            -- 仅动当前显示的格子（官方 a=1=可见，a=0=该格不亮），保留原始红/绿色。
            ApplyGridEntityAlpha(ent)
        end
    end
end

-------------------------------------------------------------------------------
-- 5. 建造 / 部署 / 丢弃 对齐
--    本模块只提供「吸附哪些动作 / 吸到哪」的决策；
--    左右键与 action 相关的包装分发一律交给 actionutil 的
--    ActionUtil:RegisterActionPointSnap 通道（与 autotool / quickdeploy / automedal
--    等模块复用同一套机制，避免各自造钩子）。
--    通道内部用单一 snappos 源头，并已处理「DoAction 不读 act.pos」这一陷阱。
-------------------------------------------------------------------------------

-- 官方当前的建造 / 部署 placer（playercontroller 里就这两个字段；我们的载体不在其中）
local function GetBuildPlacer(pc)
    local function pick(inst)
        if inst == nil or not inst:IsValid() then return nil end
        return inst.components and inst.components.placer or nil
    end
    return pick(pc.placer) or pick(pc.deployplacer)
end

-- 地皮 / 墙体这类「不适用网格」的放置（见 NonGridModes）：不参与网格吸附。
-- 只针对 BUILD / DEPLOY——那一档本来就不归我们的网格（是官方建造网格的领域），
-- 这里要挡的是吸附：否则会把墙往网格线上吸、把地皮吸离瓦片中心。
-- 单纯丢弃（DROP）是个普通落点，照常走网格，不受这条影响。
local function IsNonGridPlacement(pc, buffaction)
    local act = buffaction ~= nil and buffaction.action or nil
    if act ~= ACTIONS.BUILD and act ~= ACTIONS.DEPLOY then return false end
    local q = GetBuildPlacer(pc)
    local item = buffaction ~= nil and buffaction.invobject or nil
    local inventoryitem = item ~= nil and item.replica and item.replica.inventoryitem or nil
    local deploymode = inventoryitem ~= nil and inventoryitem:GetDeployMode() or DEPLOYMODE.NONE
    for _, line in ipairs(NonGridModes) do
        if (q ~= nil and q[line.flag] == true)
            or (line.mode ~= nil and line.mode == deploymode)
        then
            return true
        end
    end
    return false
end

-- 角色可直接种植的种子复用官方 deployplacer。只在官方确认该玩家能部署种子时
-- 强制开启该 placer 的轴对齐，并把落点变换接到同一套 FarmSpot 网格。
WrapSubstitute(Placer, "SetBuilder")
Placer.ga_sSetBuilder = function(self, original, builder, recipe, invobject, ...)
    local ret = original(self, builder, recipe, invobject, ...)
    local farmseed = builder ~= nil and builder == G.ThePlayer
        and ItemUtil:IsFarmSeed(invobject)
        and PlayerUtil:CanPlantSeeds(builder)
        and ItemUtil:IsDeployable(invobject, builder)
        and self.axisalignedplacementallowedbyitem == true
        and FarmMode() ~= GAU.FARM_OFF
    if farmseed then
        self.ga_farm_seed = true
        self.axisalignedplacement = true
    else
        self.ga_farm_seed = nil
    end
    return ret
end

-- 采用同一套 substitute 包装，自绘农田标记取代种子 placer 的建造网格标记。
WrapSubstitute(Placer, "UpdateAxisAlignedHelpers")
Placer.ga_sUpdateAxisAlignedHelpers = function(self, original, dt)
    if self.ga_farm_seed then return end
    return original(self, dt)
end

local SNAP_ACTIONS = {}
local function BuildSnapActionSet()
    SNAP_ACTIONS = {}
    if OptOn("GRIDALIGN_DROP")   and ACTIONS.DROP   then SNAP_ACTIONS[ACTIONS.DROP]   = true end
    if OptOn("GRIDALIGN_DEPLOY") and ACTIONS.DEPLOY then SNAP_ACTIONS[ACTIONS.DEPLOY] = true end
    if OptOn("GRIDALIGN_BUILD")  and ACTIONS.BUILD  then SNAP_ACTIONS[ACTIONS.BUILD]  = true end
end
BuildSnapActionSet()

-- 丢弃落点 = 丢弃网格画出的同一个格点。视觉与执行共用此函数，
-- 保证「网格画在哪，物品就落到哪」（与种植网格 FarmSpot 的共用方式一致）。
-- 船上以平台中心为原点，否则用世界原点；顶点对齐随 GRIDALIGN_VERTEX / 档位。
local function DropGridPoint(x, z, entity)
    local intervals = GAU:GetIntervals()
    if intervals == nil or intervals == 0 then return x, z end
    local px, pz = GAU:GetPlatformOrigin(x, z, entity)
    local ox, oz = GAU:GetWorldOffset()
    if px ~= nil then ox, oz = px, pz end
    return GAU:SnapAxis(x, z, intervals, ox, oz, VertexEnabled(intervals))
end

-- 本模块只提供「吸附决策」，包装与分发一律走 actionutil 的通道
-- （与 autotool / quickdeploy / automedal 等模块的复用方式一致）
local ActionUtil = require "util/actionutil"

ActionUtil:RegisterActionPointSnap(nil, 0, function(pc, buffaction, pt)
    if not CONFIG.GRIDALIGN_ENABLED or pt == nil then return nil end
    -- 锄地网格：TILL 走独立档位，吸附到耕地瓦片内最近的锄地点。
    -- 批量锄地不做；这里只改落点，动作仍由官方 Cmd + RPC 执行。
    local farmmode = FarmMode()
    if farmmode ~= GAU.FARM_OFF and buffaction ~= nil and buffaction.action == ACTIONS.TILL then
        if FarmFreePlacement() then return nil end
        if Vector3 == nil then return nil end
        local fx, fz = GAU:FarmSpot(pt.x, pt.z, farmmode)
        return Vector3(fx, 0, fz)
    end
    -- 可直接部署的种子使用与预览 placer 相同的农田格点。
    local item = buffaction ~= nil and buffaction.invobject or nil
    if farmmode ~= GAU.FARM_OFF and buffaction ~= nil
        and buffaction.action == ACTIONS.DEPLOY
        and ItemUtil:IsFarmSeed(item)
        and PlayerUtil:CanPlantSeeds(pc ~= nil and pc.inst or nil)
        and ItemUtil:IsDeployable(item, pc ~= nil and pc.inst or nil)
    then
        if FarmFreePlacement() then return nil end
        if Vector3 == nil then return nil end
        local fx, fz = GAU:FarmSpot(pt.x, pt.z, farmmode)
        return Vector3(fx, 0, fz)
    end
    -- 地皮 / 墙体这类有自己的吸附规则，网格不适用（理由见 NonGridModes）
    if IsNonGridPlacement(pc, buffaction) then return nil end

    -- 丢弃：显式走丢弃网格的同一个格点函数（视觉与落点严格同源）。
    -- 鼠标点击路径 buffaction.action == DROP；快捷丢弃路径 buffaction == nil，
    -- 两者都要求 GRIDALIGN_DROP 开启。
    if OptOn("GRIDALIGN_DROP") then
        local is_drop = buffaction == nil or buffaction.action == ACTIONS.DROP
        if is_drop then
            if Vector3 == nil then return nil end
            local x, z = DropGridPoint(pt.x, pt.z, pc and pc.inst)
            return Vector3(x, 0, z)
        end
    end

    if buffaction ~= nil then
        -- 鼠标点击路径：其余动作只吸附配置的动作
        if not SNAP_ACTIONS[buffaction.action] then return nil end
    else
        return nil
    end
    -- 在船上用船中心当原点，否则用世界原点
    -- 顶点对齐（>1x1 生成在分割线上）由 VertexEnabled 决定；1x1 退回瓦片中心
    -- （与真实地皮分界线一致），墙/整数米仍走官方 snap_to_meters 原生处理。
    local x, z = GAU:SnapWorldPlatform(pt.x, pt.z, VertexEnabled(GAU:GetIntervals()), pc and pc.inst)
    if Vector3 == nil then return nil end
    return Vector3(x, 0, z)
end)

-------------------------------------------------------------------------------
-- 6. 网格视觉：官方轴对齐实体、丢弃网格、锄地/种植标记统一使用
--    axisalignedplacement_outline；透明度统一走 EffectiveAlpha。
--    早期的「跟随鼠标的统一网格」(grid_carrier) 已移除——它和真实地皮分界线
--    同时出现、且要接管官方建造网格，体验拧巴。现在：
--      · 丢弃/放置的吸附仍由第 5 节的 RegisterActionPointSnap 通道负责；
--      · 丢弃网格（6b）与锄地/种植标记按当前动作互斥显示，避免重复绘制。
-------------------------------------------------------------------------------


-------------------------------------------------------------------------------
-- 6b. 独立的丢弃网格（与耕地网格 farm_marks 分开的一套）
--     复用建造的格点数量（GAU:GetIntervals，格距 1/intervals）与顶点对齐
--     （SnapAxis 的 vertex 模式），中心与第 5 节 DROP 吸附共用
--     SnapWorldPlatform(vertex=VertexEnabled) —— 看到的格子与丢下去的落点同一套。
--     网格由 axisalignedplacement_outline 的对应尺寸动画绘制，池化复用；颜色与原版建造网格一致。
--     建造/部署时让位官方网格（同一物品既可建造又可丢弃时不重叠）；
--     锄地网格优先，二者也不重叠。
-------------------------------------------------------------------------------
local DROP_GRID_RADIUS = 2  -- 中心外各 2 格，共 5x5
local drop_marks = {}
local DROP_GRID_SCALES = {
    { scale = 0.5, anim = "halfunit" },
    { scale = 1.0, anim = "unit" },
    { scale = 2.0, anim = "doubleunit" },
    { scale = 4.0, anim = "tileunit" },
}

-- 与官方 Placer:GetNearestAnimationAndFactorForScale 一致：每张贴片宽度
-- 随单格尺寸 1/intervals 缩放，避免细网格相互覆盖、粗网格之间留白。
local function SetDropMarkScale(mark, intervals)
    local cellscale = 1 / intervals
    local nearest = DROP_GRID_SCALES[1]
    local distance = math.abs(cellscale - nearest.scale)
    for i = 2, #DROP_GRID_SCALES do
        local candidate = DROP_GRID_SCALES[i]
        local nextdistance = math.abs(cellscale - candidate.scale)
        if nextdistance < distance then
            nearest, distance = candidate, nextdistance
        else
            break
        end
    end
    local animscale = cellscale / nearest.scale
    if mark.ga_drop_anim ~= nearest.anim or mark.ga_drop_animscale ~= animscale then
        mark.ga_drop_anim, mark.ga_drop_animscale = nearest.anim, animscale
        mark.AnimState:PlayAnimation(nearest.anim)
        mark.AnimState:SetScale(animscale, animscale)
    end
end

local function GetDropMark(i)
    local mark = drop_marks[i]
    if mark == nil or not mark:IsValid() then
        mark = G.SpawnPrefab("axisalignedplacement_outline")
        drop_marks[i] = mark
    end
    return mark
end

local function HideDropGrid()
    for _, mark in ipairs(drop_marks) do
        if mark:IsValid() then mark:Hide() end
    end
end

local function DestroyDropGrid()
    for _, mark in ipairs(drop_marks) do
        if mark:IsValid() then mark:Remove() end
    end
    drop_marks = {}
end

-- 以吸附后的中心格为原点铺一片格点；格距与官方建造网格一致，落在网格线交点。
local function UpdateDropGrid(self, cx, cz)
    local intervals = GAU:GetIntervals()
    if intervals == nil or intervals == 0 then return end
    -- 与落点吸附共用同一格点：画出来的中心格就是物品会落下的格。
    local sx, sz = DropGridPoint(cx, cz, self.inst)
    local step = 1 / intervals
    local alpha = EffectiveAlpha()
    local k = 1
    for i = -DROP_GRID_RADIUS, DROP_GRID_RADIUS do
        for j = -DROP_GRID_RADIUS, DROP_GRID_RADIUS do
            local mark = GetDropMark(k)
            mark.Transform:SetPosition(sx + i * step, 0, sz + j * step)
            SetDropMarkScale(mark, intervals)
            mark.AnimState:SetMultColour(0, 1, 0, alpha)
            mark.AnimState:SetAddColour(0.25, 0.75, 0, 0)
            mark:Show()
            k = k + 1
        end
    end
    for m = k, #drop_marks do
        if drop_marks[m]:IsValid() then drop_marks[m]:Hide() end
    end
end

-- 只在官方轴对齐网格实际显示时让它独占画面；placer 存在但网格未开启时，
-- 仍可显示 DROP 网格。丢弃吸附始终走上面的 DropGridPoint。
local function IsOfficialGridVisible(self)
    local function has_visible_grid(inst)
        local placer = inst ~= nil and inst:IsValid()
            and inst.components ~= nil and inst.components.placer or nil
        local helpers = placer ~= nil and placer.axisalignedhelpers or nil
        return helpers ~= nil and helpers.visible == true
    end
    return has_visible_grid(self.placer) or has_visible_grid(self.deployplacer)
end

-------------------------------------------------------------------------------
-- 6c. 地皮白色方框（借自建筑对齐 Pro 的 Tile Outline）
--     无独立配置项，随几何对齐总开关默认启用。
--     用官方 tile_outline 预制（无 placer 组件，不受隐藏虚影开关影响），
--     跟随当前建造/部署 placer 所在瓦片的中心，只画一块，池化复用。
-------------------------------------------------------------------------------
local tile_outline = nil

local function DestroyTileOutline()
    if tile_outline ~= nil and tile_outline:IsValid() then
        tile_outline:Remove()
    end
    tile_outline = nil
end

local function HideTileOutline()
    if tile_outline ~= nil and tile_outline:IsValid() then
        tile_outline:Hide()
    end
end

local function UpdateTileOutline(self)
    if not CONFIG.GRIDALIGN_ENABLED or self.terraformer ~= nil then
        HideTileOutline()
        return
    end
    local target = self.placer or self.deployplacer
    if target == nil or not target:IsValid() then
        HideTileOutline()
        return
    end
    local placer = target.components and target.components.placer or nil
    if placer ~= nil and placer.snap_to_tile then
        HideTileOutline()   -- 地皮/整格放置本身已有官方方框，避免重复
        return
    end
    local x, y, z = target.Transform:GetWorldPosition()
    local tx, ty, tz = G.TheWorld.Map:GetTileCenterPoint(x, y, z)
    if tx == nil then
        HideTileOutline()
        return
    end
    if tile_outline == nil or not tile_outline:IsValid() then
        tile_outline = G.SpawnPrefab("tile_outline")
        if tile_outline == nil then return end
        tile_outline.AnimState:SetLayer(G.LAYER_WORLD)
        tile_outline.AnimState:SetMultColour(1, 1, 1, 1)
    end
    tile_outline.Transform:SetPosition(tx, ty, tz)
    tile_outline:Show()
end

-------------------------------------------------------------------------------
-- 6d. 锄地网格（手持锄 + 光标在耕地地皮时显示）
--     地面标记用官方 axisalignedplacement_outline（gridplacer.lua 注册），池化复用；
--     绿=可锄 / 红=被挡 / 亮=本次点击会锄的那一点（与吸附落点同源，见第 5 节）。
--     只显示光标所在的一块瓦片，并让地与白色方框（6c）互斥；
--     手持锄落在耕地时显示锄地网格、隐藏白色方框，否则反之。
--     不写死锄头 prefab：用官方右键动作 TILL 判定（同 Grid & Garden 的 IsTill）。
-------------------------------------------------------------------------------
local FARM_GOOD = { mult = { 0, 1, 0, 1 }, add = { 0.25, 0.75, 0, 0 }, anim = "unit" }
local FARM_BAD  = { mult = { 1, 0, 0, 1 }, add = { 0.75, 0.25, 0, 0 }, anim = "unit_x" }
local farm_marks = {}          -- 锄地与种植共用的贴片实体池
local farm_spots = {}          -- 当前瓦片的格点
local farm_shown_tile = nil
local farm_shown_mode = nil
local farm_shown_seed = nil
local farm_check_index = 1
local FARM_CHECKS_PER_FRAME = 12

local function GetFarmMark(i)
    local mark = farm_marks[i]
    if mark == nil or not mark:IsValid() then
        mark = G.SpawnPrefab("axisalignedplacement_outline")
        farm_marks[i] = mark
    end
    return mark
end

local function PaintFarmMark(mark, look, target)
    local alpha = EffectiveAlpha()
    if mark.ga_farm_look == look
        and mark.ga_farm_target == target
        and mark.ga_farm_alpha == alpha
    then
        return
    end
    mark.ga_farm_look, mark.ga_farm_target = look, target
    mark.ga_farm_alpha = alpha
    mark.AnimState:PlayAnimation(look.anim)
    mark.AnimState:SetMultColour(look.mult[1], look.mult[2], look.mult[3], alpha)
    if target then
        mark.AnimState:SetAddColour(0.8, 0.8, 0.8, 0)
        mark.AnimState:SetScale(1.3, 1.3)
    else
        mark.AnimState:SetAddColour(G.unpack(look.add))
        mark.AnimState:SetScale(1, 1)
    end
end

local function HideFarmMarks()
    for _, mark in ipairs(farm_marks) do
        if mark:IsValid() then mark:Hide() end
    end
    farm_shown_tile = nil
    farm_shown_seed = nil
end

local function DestroyFarmMarks()
    for _, mark in ipairs(farm_marks) do
        if mark:IsValid() then mark:Remove() end
    end
    farm_marks = {}
    farm_spots = {}
    farm_shown_tile = nil
    farm_shown_seed = nil
end

-- automedal 注入手持种子右键栽种动作时置位的种植网格标记。
-- 校验 active GUID，确保种子仍在手上；松手/换物后立即失效，避免网格残留。
local function GetPlantGridPoint()
    local mark = ConfigUtil:GetPlantGridPoint()
    if mark == nil then return nil end
    local player = G.ThePlayer
    if player == nil or player.replica == nil or player.replica.inventory == nil then return nil end
    local active = player.replica.inventory:GetActiveItem()
    if mark.guid ~= nil then
        if active == nil or active.GUID ~= mark.guid then return nil end
    elseif active == nil then
        return nil
    end
    return mark
end

-- 返回当前锄地/种植网格落点、是否为种子模式；不满足条件返回 nil
local function FarmFocus(self, mode)
    if mode == GAU.FARM_OFF then return nil end
    if FarmFreePlacement() then return nil end
    local deployplacer = self.deployplacer
    local placer = deployplacer ~= nil and deployplacer.components
        and deployplacer.components.placer or nil
    if placer ~= nil and placer.ga_farm_seed and placer:IsAxisAlignedPlacement() then
        return deployplacer:GetPosition(), true
    end
    -- 手持作物种子的右键栽种动作由 automedal 注入（无官方 deployplacer）。
    -- 注入满足（手持种子 + 库存植物勋章 + 悬停陆地）时它置位本标记，此时按种子模式显示种植网格。
    local plantpt = GetPlantGridPoint()
    if plantpt ~= nil then
        local pt = Vector3(plantpt.x, 0, plantpt.z)
        return pt, true
    end
    local act = self:GetRightMouseAction()
    if act == nil or act.action ~= ACTIONS.TILL then return nil end
    local pt = act.GetActionPoint and act:GetActionPoint() or nil
    if pt == nil then return nil end
    if not G.TheWorld.Map:IsFarmableSoilAtPoint(pt.x, pt.y, pt.z) then return nil end
    return pt, false
end

local function UpdateFarm(self, mode, pt, seed)
    local tx, ty = G.TheWorld.Map:GetTileCoordsAtPoint(pt.x, pt.y, pt.z)
    local tilekey = tx .. "," .. ty
    if tilekey ~= farm_shown_tile or mode ~= farm_shown_mode or seed ~= farm_shown_seed then
        farm_spots = {}
        -- 锄地和种植都只显示鼠标所在的这一块地皮；种子模式只是把
        -- CanTillSoilAtPoint 的第四个参数设为 true，允许普通地面播种。
        for _, spot in ipairs(GAU:FarmSpots(tx, ty, mode) or {}) do
            spot.ok = G.TheWorld.Map:CanTillSoilAtPoint(spot.x, 0, spot.z, seed)
            farm_spots[#farm_spots + 1] = spot
        end
        farm_shown_tile, farm_shown_mode = tilekey, mode
        farm_shown_seed = seed
        farm_check_index = 1
    else
        -- 当前地块的标记分帧校验，当前目标点在下方每帧即时校验。
        for _ = 1, math.min(FARM_CHECKS_PER_FRAME, #farm_spots) do
            local spot = farm_spots[farm_check_index]
            spot.ok = G.TheWorld.Map:CanTillSoilAtPoint(spot.x, 0, spot.z, seed)
            farm_check_index = farm_check_index % #farm_spots + 1
        end
    end

    local fx, fz = GAU:FarmSpot(pt.x, pt.z, mode)
    for i, spot in ipairs(farm_spots) do
        local target = math.abs(spot.x - fx) < 0.01 and math.abs(spot.z - fz) < 0.01
        if target then
            spot.ok = G.TheWorld.Map:CanTillSoilAtPoint(fx, 0, fz, seed)
        end
        local mark = GetFarmMark(i)
        mark.Transform:SetPosition(spot.x, 0, spot.z)
        PaintFarmMark(mark, spot.ok and FARM_GOOD or FARM_BAD, target)
        mark:Show()
    end
    for i = #farm_spots + 1, #farm_marks do
        if farm_marks[i]:IsValid() then farm_marks[i]:Hide() end
    end
end

-- overlay 模式：先跑官方 OnUpdate，再处理网格视觉
WrapOverlay(PlayerController, "OnUpdate")
PlayerController.ga_oOnUpdate = function(self)
    if G.ThePlayer == nil then
        DestroyDropGrid()   -- 玩家离场，销毁避免实体残留
        DestroyFarmMarks()
        DestroyTileOutline()
        return
    end

    -- 锄地网格优先：手持锄 + 光标在耕地地皮时显示，并隐藏丢弃网格（二者互斥）。
    -- 手持种子右键栽种由 automedal 注入（无 deployplacer），注入满足时置位栽种标记；
    -- 此时即使 GRIDALIGN_FARM 档位为关，也用默认点阵显示种植网格作为落点参考。
    local farmmode = FarmMode()
    local plantpt = GetPlantGridPoint()
    if plantpt ~= nil and farmmode == GAU.FARM_OFF then
        farmmode = GAU.FARM_3X3
    end
    local farmpt, farmseed = FarmFocus(self, farmmode)
    if farmpt ~= nil then
        UpdateFarm(self, farmmode, farmpt, farmseed)
        HideDropGrid()
        HideTileOutline()
        return
    end
    HideFarmMarks()

    -- 丢弃网格：仅当前左键动作是 DROP 且官方轴对齐网格未显示时显示，
    -- 避免可建造/部署物品同时绘制两套网格。
    local show = false
    if CONFIG.GRIDALIGN_ENABLED and OptOn("GRIDALIGN_DROP") then
        local act = self.LMBaction and self.LMBaction.action
        show = act == ACTIONS.DROP and not IsOfficialGridVisible(self)
    end
    if show then
        -- 落点与第 5 节 DROP 吸附同源：世界/平台原点 + 顶点对齐
        local p = G.TheInput:GetWorldPosition()
        UpdateDropGrid(self, p.x, p.z)
    else
        HideDropGrid()
    end

    -- 白色地皮方框：只在有建造/部署 placer 且没有锄地网格时显示
    UpdateTileOutline(self)
end

-------------------------------------------------------------------------------
-- 7. 供 confighud 实时开关刷新（重建动作集 / 插撤官方档位）
-------------------------------------------------------------------------------
local function RefreshGridAlign()
    BuildSnapActionSet()
    -- 锄地档位可能在手持种子时切换；重跑当前 deployplacer 的 SetBuilder，
    -- 及时开启或恢复种子专用的轴对齐与标记逻辑。
    local player = G.ThePlayer
    local pc = player ~= nil and player.components and player.components.playercontroller or nil
    local deployplacer = pc ~= nil and pc.deployplacer or nil
    local placer = deployplacer ~= nil and deployplacer.components
        and deployplacer.components.placer or nil
    if placer ~= nil and placer.invobject ~= nil and placer.invobject:HasTag("deployedfarmplant") then
        placer:SetBuilder(player, placer.recipe, placer.invobject)
    end
    -- 档位表是全局的：总开关关掉也必须撤掉自己那条，否则官方档位循环里还留着
    if OptOn("GRIDALIGN_GRID16") then
        InjectGrid16()
    else
        RemoveGrid16()
    end
    -- 锄地档位改变（或总开关关掉）时清掉旧标记缓存：下一帧按新档位重建，
    -- 避免切到「关」后残留旧贴片（总开关一关 FarmMode 返回 OFF，OnUpdate 自然隐藏）。
    HideFarmMarks()
    farm_shown_mode = nil
end

ConfigUtil:SetModuleAPI("gridalign", {
    GridAlignUtil = GAU,
    RefreshGridAlign = RefreshGridAlign,
})
