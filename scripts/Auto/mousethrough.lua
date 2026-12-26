local InventoryUtil = require "util/inventoryutil"
local PlayerUtil = require "util/playerutil"
local InputUtil = require "util/inpututil"
local ConfigUtil = require "util/configutil"
local EQUIPSLOTS = GLOBAL.EQUIPSLOTS
local TheNet = GLOBAL.TheNet

local trackedEquips = { orangestaff = true, yellowstaff = true }
local currentEquip
local funcToPriority = {}
local tagToPriority = { player = 0 }

local function isEquipped(prefab)
    return currentEquip == prefab
end

local function getFilterPriority(ent)
    if ent == nil then return 1 end
    for tag, fn in pairs(funcToPriority) do
        if ent:HasTag(tag) then
            return fn(ent)
        end
    end
    for tag, p in pairs(tagToPriority) do
        if ent:HasTag(tag) then
            return p
        end
    end
    return 1
end

local function shouldFilterOut(ent)
    return getFilterPriority(ent) < 0
end

local function refreshEquip()
    -- InventoryUtil 内部已做 ThePlayer / replica.inventory 空保护
    local item = InventoryUtil:GetEquippedItem(EQUIPSLOTS.HANDS)
    currentEquip = item and trackedEquips[item.prefab] and item.prefab or nil
end

local hasActiveFilters = false

local function buildPriorityTables()
    funcToPriority = {}
    tagToPriority = { player = 0 }
    hasActiveFilters = false

    if ConfigUtil.CONFIG.FORCE_INSPECT_PLAYERS then
        funcToPriority.player = function()
            return PlayerUtil:IsControlPressed(GLOBAL.CONTROL_FORCE_INSPECT) and 1 or -1
        end
        hasActiveFilters = true
    end

    if ConfigUtil.CONFIG.ORANGESTAFF_MOUSETHROUGH then
        funcToPriority.wall = function()
            return isEquipped("orangestaff") and -1 or 1
        end
        hasActiveFilters = true
    end

    if ConfigUtil.CONFIG.YELLOWSTAFF_MOUSETHROUGH then
        local f = function()
            return isEquipped("yellowstaff") and -1 or 1
        end
        funcToPriority.daylight = f
        funcToPriority.blocker = f
        hasActiveFilters = true
    end

    if ConfigUtil.CONFIG.FLYING_BIRDS_MOUSETHROUGH then
        tagToPriority.flight = -1
        hasActiveFilters = true
    end
end

local function attachPlayerListeners()
    if not GLOBAL.ThePlayer then
        return
    end
    local InventoryEventService = require "util/inventoryeventservice"
    refreshEquip()
    InventoryEventService:On(InventoryEventService.EVENT.EQUIPPED, refreshEquip, GLOBAL.ThePlayer)
    InventoryEventService:On(InventoryEventService.EVENT.UNEQUIPPED, refreshEquip, GLOBAL.ThePlayer)
end

local function findNextValidEntity(entities, startIdx)
    if not entities then return nil end

    for i = startIdx, #entities do
        local ent = entities[i]
        if ent and ent.entity:IsValid() and ent.entity:IsVisible() then
            -- Apply client_forward_target like the game does
            ent = ent.client_forward_target or ent

            if not shouldFilterOut(ent) then
                return ent, i
            end
        end
    end

    return nil
end

-- 悬停过滤：官方 Input:OnUpdate 每帧刷新 hoverinst / entitiesundermouse 后，由 InputUtil
-- 的 update 通道（通道 K）回调；命中可穿透实体时按原版顺序顺延到下一个候选并补推 hover 事件。
local function FilterHoverEntity()
    if not hasActiveFilters or InputUtil:IsMouseEnabled() then
        return
    end
    local hoverinst = InputUtil:GetHoverInst()
    if hoverinst == nil or not shouldFilterOut(hoverinst) then
        return
    end
    local entities = TheInput:GetAllEntitiesUnderMouse()
    local currentIdx = 1
    for i = 1, #entities do
        local ent = entities[i]
        ent = ent and ent.client_forward_target or ent
        if ent == hoverinst then
            currentIdx = i
            break
        end
    end

    local newinst = findNextValidEntity(entities, currentIdx + 1)
    if newinst ~= hoverinst then
        InputUtil:PushHoverChange(hoverinst, newinst)
        InputUtil:SetHoverInst(newinst)
    end
end

local function WorldPostInit(world)
    if GLOBAL.ThePlayer then
        attachPlayerListeners()
    end

    world:ListenForEvent("playeractivated", function(_, player)
        if player == GLOBAL.ThePlayer then
            attachPlayerListeners()
        end
    end)
end

buildPriorityTables()

if not TheNet:IsDedicated() then
    InputUtil:RegisterUpdateHandler(0, FilterHoverEntity)
end
AddPrefabPostInit("world", WorldPostInit)