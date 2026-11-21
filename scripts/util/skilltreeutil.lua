local skilltreedefs = require("prefabs/skilltree_defs")

local SkillTreeUtil = Class(function(self)
    self.initialized = false
    self.character_prefab = nil
    self.skilltree_updater = nil

    self._on_activate_callbacks = {}
    self._on_deactivate_callbacks = {}
    self._on_initialized_callbacks = {}
    self._on_xp_changed_callbacks = {}

    -- 重点技能：出生注入 / 客户端镜像 / 迁移点回的共享状态
    self._focus_skills = {}
    self._focus_installed = false
    self._focus_spawn_injected = false
    self._focus_spawn_window = false
    self._focus_mirrored_player = nil
    self._focus_mirrored_world = nil
end)

-- =============================================
-- 内部初始化
-- =============================================

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:Reset()
    self.initialized = false
    self.character_prefab = nil
    self.skilltree_updater = nil
    self._on_initialized_callbacks = {}
    self._on_activate_callbacks = {}
    self._on_deactivate_callbacks = {}
    self._on_xp_changed_callbacks = {}
end

-- 来源：官方：ThePlayer on*skill_client 事件 + components.skilltreeupdater
function SkillTreeUtil:TryInit()
    -- 换人检测：角色变了或组件引用失效 → 重置
    if self.initialized then
        if not ThePlayer
            or ThePlayer.prefab ~= self.character_prefab
            or not ThePlayer.components
            or ThePlayer.components.skilltreeupdater ~= self.skilltree_updater
        then
            self:Reset()
        else
            return true
        end
    end
    if not ThePlayer or not ThePlayer.prefab then
        print("[SkillTreeUtil] 初始化失败: ThePlayer 未就绪")
        return false
    end
    if not ThePlayer.components or not ThePlayer.components.skilltreeupdater then
        print("[SkillTreeUtil] 初始化失败: skilltreeupdater 未就绪")
        return false
    end

    self.character_prefab = ThePlayer.prefab
    self.skilltree_updater = ThePlayer.components.skilltreeupdater
    self.initialized = true

    print("[SkillTreeUtil] 已初始化角色: " .. self.character_prefab)

    ThePlayer:ListenForEvent("onactivateskill_client", function(_, data)
        if data and data.skill then
            self:_FireCallbacks(self._on_activate_callbacks, data.skill)
        end
    end, ThePlayer)

    ThePlayer:ListenForEvent("ondeactivateskill_client", function(_, data)
        if data and data.skill then
            self:_FireCallbacks(self._on_deactivate_callbacks, data.skill)
        end
    end, ThePlayer)

    ThePlayer:ListenForEvent("onaddskillxp_client", function(_, data)
        if data then
            self:_FireCallbacks(self._on_xp_changed_callbacks, data.amount, data.total)
        end
    end, ThePlayer)

    self:_FireCallbacks(self._on_initialized_callbacks)

    return true
end

-- =============================================
-- 回调系统（内部）
-- =============================================

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:_FireCallbacks(list, ...)
    if not list then return end
    for _, cb in ipairs(list) do
        local ok, err = pcall(cb, ...)
        if not ok then
            print("SkillTreeUtil: 回调异常 " .. tostring(err))
        end
    end
end

-- =============================================
-- 回调注册
-- =============================================

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:OnSkillActivated(fn)
    table.insert(self._on_activate_callbacks, fn)
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:OnSkillDeactivated(fn)
    table.insert(self._on_deactivate_callbacks, fn)
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:OnInitialized(fn)
    table.insert(self._on_initialized_callbacks, fn)
    if self.initialized then
        fn()
    end
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:OnXPChanged(fn)
    table.insert(self._on_xp_changed_callbacks, fn)
end

-- =============================================
-- 基础查询
-- =============================================

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetUpdater()
    self:TryInit()
    return self.skilltree_updater
end

-- 来源：官方：prefabs/skilltree_defs.lua 技能定义表
function SkillTreeUtil:HasSkillTree()
    if not ThePlayer then return false end
    return skilltreedefs.SKILLTREE_DEFS[ThePlayer.prefab] ~= nil
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetCharacterPrefab()
    return ThePlayer and ThePlayer.prefab or nil
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:IsReady()
    return self.initialized
end

-- =============================================
-- 技能状态查询
-- =============================================

-- 来源：官方：ThePlayer.components.skilltreeupdater:IsActivated
function SkillTreeUtil:IsSkillActivated(skill_name)
    if not self:TryInit() then return false end
    return self.skilltree_updater:IsActivated(skill_name)
end

-- 来源：官方：ThePlayer.components.skilltreeupdater:GetActivatedSkills
function SkillTreeUtil:GetActivatedSkills()
    if not self:TryInit() then return {} end
    return self.skilltree_updater:GetActivatedSkills() or {}
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetActivatedSkillNames()
    local skills = self:GetActivatedSkills()
    local names = {}
    for name in pairs(skills) do
        table.insert(names, name)
    end
    table.sort(names)
    return names
end

-- 来源：官方：scripts/prefabs/wortox.lua:251 RecalculateInclination（注释 "Server and Client ran."）
-- 沃拓克斯倾向：官方客户端在 onactivateskill_client / ondeactivateskill_client 里按
-- skilltree_wortox.lua:95 的 CalculateInclination 算好，写入 inst.wortox_inclination。
-- 这里只做工具层封装，不二次推算；nil = 未倾斜的默认倾向，是官方合法返回值。
-- 不调 TryInit：技能树组件就绪前字段也可能为 nil，那应按默认倾向处理而非当初始化失败。
function SkillTreeUtil:GetInclination(player)
    local p = player or ThePlayer
    return p and p.wortox_inclination
end

-- =============================================
-- 标签查询
-- =============================================

-- 来源：官方：ThePlayer.components.skilltreeupdater:HasSkillTag
function SkillTreeUtil:HasTag(tag)
    if not self:TryInit() then return false end
    return self.skilltree_updater:HasSkillTag(tag)
end

-- 来源：官方：ThePlayer.components.skilltreeupdater:CountSkillTag
function SkillTreeUtil:CountTag(tag)
    if not self:TryInit() then return false end
    return self.skilltree_updater:CountSkillTag(tag)
end

-- =============================================
-- 远程玩家技能查询
-- =============================================

-- 来源：官方：TheNet:GetClientTable() + 官方技能标签
function SkillTreeUtil:_GetSkillNamesForPlayer(player)
    if player == ThePlayer then
        return self:GetActivatedSkills()
    end

    local clients = TheNet:GetClientTable()
    if not clients then return nil end

    for _, client in ipairs(clients) do
        if client.userid == player.userid and client.skillselection and TheSkillTree then
            local ok, result = pcall(TheSkillTree.GetNamesFromSkillSelection, TheSkillTree, client.skillselection, client.prefab)
            if ok and result then
                local names = {}
                for k, v in pairs(result) do
                    names[type(k) == "number" and v or k] = true
                end
                return names
            end
            break
        end
    end
    return nil
end

-- 来源：官方：TheNet:GetClientTable()（经 _GetSkillNamesForPlayer）+ 官方技能标签
function SkillTreeUtil:IsSkillActivatedOnPlayer(player, skill_name)
    local names = self:_GetSkillNamesForPlayer(player)
    if names then
        return names[skill_name] == true
    end
    return false
end

-- 来源：官方：TheNet:GetClientTable()（经 _GetSkillNamesForPlayer）+ 官方技能标签
function SkillTreeUtil:GetActivatedSkillsOnPlayer(player)
    return self:_GetSkillNamesForPlayer(player) or {}
end

-- 来源：官方：TheNet:GetClientTable()（经 _GetSkillNamesForPlayer）+ 官方技能标签
function SkillTreeUtil:GetActivatedSkillNamesOnPlayer(player)
    local names = self:_GetSkillNamesForPlayer(player)
    if not names then return {} end
    local list = {}
    for name in pairs(names) do
        table.insert(list, name)
    end
    table.sort(list)
    return list
end

-- 来源：官方：TheNet:GetClientTable()（经 _GetSkillNamesForPlayer）+ 官方技能标签
function SkillTreeUtil:HasTagOnPlayer(player, tag)
    local names = self:_GetSkillNamesForPlayer(player)
    if not names then return false end
    local defs = skilltreedefs.SKILLTREE_DEFS[player.prefab]
    if not defs then return false end
    for name in pairs(names) do
        local info = defs[name]
        if info and info.tags then
            for _, t in ipairs(info.tags) do
                if t == tag then return true end
            end
        end
    end
    return false
end

-- 来源：官方：TheNet:GetClientTable()（经 _GetSkillNamesForPlayer）+ 官方技能标签
function SkillTreeUtil:CountTagOnPlayer(player, tag)
    local names = self:_GetSkillNamesForPlayer(player)
    if not names then return 0 end
    local defs = skilltreedefs.SKILLTREE_DEFS[player.prefab]
    if not defs then return 0 end
    local count = 0
    for name in pairs(names) do
        local info = defs[name]
        if info and info.tags then
            for _, t in ipairs(info.tags) do
                if t == tag then
                    count = count + 1
                    break
                end
            end
        end
    end
    return count
end

-- =============================================
-- 经验值查询
-- =============================================

-- 来源：官方：ThePlayer.components.skilltreeupdater:GetSkillXP
function SkillTreeUtil:GetSkillXP()
    if not self:TryInit() then return 0 end
    return self.skilltree_updater:GetSkillXP()
end

-- 来源：官方：ThePlayer.components.skilltreeupdater:GetAvailableSkillPoints
function SkillTreeUtil:GetAvailablePoints()
    if not self:TryInit() then return 0 end
    return self.skilltree_updater:GetAvailableSkillPoints()
end

-- 来源：官方：TheSkillTree:GetMaximumExperiencePoints（skilltreedata.lua:50）
function SkillTreeUtil:GetMaxXP()
    return TheSkillTree and TheSkillTree:GetMaximumExperiencePoints() or 0
end

-- 来源：官方：ThePlayer.components.skilltreeupdater:GetPointsForSkillXP
function SkillTreeUtil:GetPointsForXP(xp)
    if not self:TryInit() then return 0 end
    return self.skilltree_updater:GetPointsForSkillXP(xp or self:GetSkillXP())
end

-- =============================================
-- 技能定义查询
-- =============================================

-- 来源：官方：prefabs/skilltree_defs.lua 技能定义表
function SkillTreeUtil:GetSkillDefs()
    if not ThePlayer then return nil end
    return skilltreedefs.SKILLTREE_DEFS[ThePlayer.prefab]
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetAllSkillNames()
    local defs = self:GetSkillDefs()
    if not defs then return {} end
    local names = {}
    for name in pairs(defs) do
        table.insert(names, name)
    end
    table.sort(names)
    return names
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetAllSkillsInfo()
    return self:GetSkillDefs() or {}
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetSkillInfo(skill_name)
    local defs = self:GetSkillDefs()
    return defs and defs[skill_name] or nil
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetSkillTags(skill_name)
    local info = self:GetSkillInfo(skill_name)
    return info and info.tags or {}
end

-- 来源：官方：prefabs/skilltree_defs.lua 技能定义表
function SkillTreeUtil:GetMetaInfo()
    if not ThePlayer then return nil end
    return skilltreedefs.SKILLTREE_METAINFO[ThePlayer.prefab]
end

-- =============================================
-- 分组查询
-- =============================================

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetActivatedSkillsByGroup(group_tag)
    local result = {}
    local defs = self:GetSkillDefs()
    if not defs then return result end

    local activated = self:GetActivatedSkills()
    for skill_name in pairs(activated) do
        local info = defs[skill_name]
        if info and info.group == group_tag then
            result[skill_name] = info
        end
    end
    return result
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetActivatedSkillsGrouped()
    local result = {}
    local defs = self:GetSkillDefs()
    if not defs then return result end

    local activated = self:GetActivatedSkills()
    for skill_name in pairs(activated) do
        local info = defs[skill_name]
        if info then
            local group = info.group or "__ungrouped"
            if not result[group] then
                result[group] = {}
            end
            table.insert(result[group], skill_name)
        end
    end
    return result
end

-- 来源：官方：prefabs/skilltree_defs.lua 技能定义表
function SkillTreeUtil:GetSkillTreeOrders()
    if not ThePlayer then return nil end
    return skilltreedefs.SKILLTREE_ORDERS[ThePlayer.prefab]
end

-- =============================================
-- 个性化适配匹配
-- =============================================

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:MatchSkills(match_map, match_by_tag)
    local result = {}
    if match_by_tag then
        for tag, handler in pairs(match_map) do
            if self:HasTag(tag) then
                result[tag] = handler
            end
        end
    else
        for skill_name, handler in pairs(match_map) do
            if self:IsSkillActivated(skill_name) then
                result[skill_name] = handler
            end
        end
    end
    return result
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:ApplySkillMatches(match_map, match_by_tag)
    local matches = self:MatchSkills(match_map, match_by_tag)
    for key, handler in pairs(matches) do
        local ok, err = pcall(handler)
        if not ok then
            print("SkillTreeUtil: ApplySkillMatches 异常 [" .. tostring(key) .. "] " .. tostring(err))
        end
    end
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:BindSkillAdapt(match_map, match_by_tag)
    local function get_handlers(skill_name)
        if match_by_tag then
            local handlers = {}
            for _, tag in ipairs(self:GetSkillTags(skill_name)) do
                if match_map[tag] then
                    for k, v in pairs(match_map[tag]) do
                        handlers[k] = v
                    end
                end
            end
            return next(handlers) and handlers or nil
        end
        return match_map[skill_name]
    end

    self:OnInitialized(function()
        for key, handlers in pairs(match_map) do
            local active = match_by_tag and self:HasTag(key) or self:IsSkillActivated(key)
            if active and handlers.on then
                handlers.on()
            end
        end
    end)

    self:OnSkillActivated(function(skill_name)
        local handlers = get_handlers(skill_name)
        if handlers and handlers.on then handlers.on(skill_name) end
    end)

    self:OnSkillDeactivated(function(skill_name)
        local handlers = get_handlers(skill_name)
        if handlers and handlers.off then handlers.off(skill_name) end
    end)
end

-- =============================================
-- 快照输出
-- =============================================

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:GetSnapshot()
    local all_names = self:GetAllSkillNames()
    local activated_names = self:GetActivatedSkillNames()
    local groups = self:GetActivatedSkillsGrouped()

    return {
        character = self:GetCharacterPrefab(),
        has_skilltree = self:HasSkillTree(),
        ready = self:IsReady(),
        skill_xp = self:GetSkillXP(),
        max_xp = self:GetMaxXP(),
        available_points = self:GetAvailablePoints(),
        total_points = self:GetPointsForXP(self:GetSkillXP()),
        all_skills = all_names,
        all_skills_count = #all_names,
        activated_skills = activated_names,
        activated_count = #activated_names,
        groups = groups,
    }
end

-- 来源：模组自实现：基于官方技能树数据的本地聚合/回调
function SkillTreeUtil:Dump()
    local snap = self:GetSnapshot()
    print("========================================")
    print("SkillTreeUtil 快照")
    print("  角色: " .. tostring(snap.character))
    print("  有技能树: " .. tostring(snap.has_skilltree))
    print("  就绪: " .. tostring(snap.ready))
    print("  经验: " .. snap.skill_xp .. " / " .. snap.max_xp)
    print("  技能点: " .. snap.total_points .. " 总计, " .. snap.available_points .. " 可用")
    print("  技能: " .. snap.activated_count .. " / " .. snap.all_skills_count .. " 已激活")
    print("  已激活 (" .. snap.activated_count .. "):")
    for _, name in ipairs(snap.activated_skills) do
        local info = self:GetSkillInfo(name)
        local tags = info and table.concat(info.tags or {}, ", ") or ""
        print("    - " .. name .. (tags ~= "" and (" [" .. tags .. "]") or ""))
    end
    print("  分组:")
    for group, skills in pairs(snap.groups) do
        print("    [" .. group .. "] " .. table.concat(skills, ", "))
    end
    print("========================================")
end

-- ============================================================
-- 重点技能：出生注入 / 客户端镜像 / 迁移点回
--
-- SpawnNewPlayerOnServerFromSim 把 selection 交给
-- SkillTreeUpdater:SetPlayerSkillSelection：SetSkipValidation(true)
-- 静默激活，随后 SerializeUserSession 把结果写成 skilltreeblob。
-- 下地 / 重连的 SendFromSkillTreeBlob 按 15 点上限严格校验，
-- 超预算 blob 一个技能都不应用，客户端于是返还 15 点。
--
-- 重点技能只用于选人出生那一次（造无人机 / Woby 快递按钮）；
-- 迁移握手完成后用官方 ActivateSkill 把客户端已有的合法技能
-- 点回服务端，服务端按 ≤15 落地，技能点不返还。
-- 客户端镜像只在本次选人出生有效，下地 / 上地不再重建，
-- 避免放出服务端不认的假配方。
--
-- 服务端 VM 独立，客户端改动碰不到服务端 blob；选人出生握手做三件事：
--   1) _RestoreNormalSkills：把返还的 15 点用官方 ActivateSkill 点回玩家
--      选人界面选的合法技能（source 取 OPAH 备份，必须先做，写表后 current 会遮蔽 backup）；
--   2) _ApplyFocusSkillsClient：把重点技能写进客户端表让 IsActivated 认账（造机 / 快递 UI），
--      不占点数；
--   3) 点数读数剔除重点技能，合法技能照常扣点。
-- 读档 / 手动点技能的 ValidateCharacterData：超预算时临时剥掉重点技能过校验，
-- 随后立即写回，避免整表被官方判定为坏数据清空。
-- 角色与技能清单由调用方 RegisterFocusSkills 注册。
-- ============================================================

-- 来源：模组自实现：基于官方技能树数据的出生请求注入
function SkillTreeUtil:RegisterFocusSkills(prefab, skills)
    self._focus_skills[prefab] = skills
end

-- 来源：模组自实现：选人出生后把重点技能写进客户端 activatedskills
-- 服务端静默激活不发 RPC，客户端表默认是空的，技能点被全额返还；
-- 直接写表（不调 ActivateSkill，避免发 RPC 给服务端重复激活）。
function SkillTreeUtil:_ApplyFocusSkillsClient(inst)
    local focus = self._focus_skills[inst.prefab]
    local tree = TheSkillTree
    if focus == nil or tree == nil then return end
    local skills = tree.activatedskills[inst.prefab]
    if skills == nil then
        skills = {}
        tree.activatedskills[inst.prefab] = skills
    end
    for skill in pairs(focus) do
        skills[skill] = true
    end
end

-- 来源：官方：SkillTreeUpdater:ActivateSkill（握手后点回合法技能）
function SkillTreeUtil:_RestoreNormalSkills(inst)
    local tree = TheSkillTree
    local prefab = inst.prefab
    local focus = self._focus_skills[prefab]
    if tree == nil or focus == nil then return end
    local current = tree.activatedskills[prefab]
    local backup = tree.activatedskills_backup and tree.activatedskills_backup[prefab]
    local source = (current ~= nil and next(current) ~= nil) and current or backup
    if source == nil then return end
    local updater = inst.components and inst.components.skilltreeupdater
    if updater == nil then return end

    local pending = {}
    for skill in pairs(source) do
        if not focus[skill] and not updater:IsActivated(skill) then
            table.insert(pending, skill)
        end
    end
    -- 技能有 must_have_one_of / must_have_all_of 前置，乱序激活会失败，多轮补齐
    for _ = 1, 8 do
        if next(pending) == nil then break end
        local left = {}
        for _, skill in ipairs(pending) do
            updater:ActivateSkill(skill)
            if not updater:IsActivated(skill) then
                table.insert(left, skill)
            end
        end
        pending = left
    end
end

-- 来源：官方：NetworkProxy:SendSpawnRequestToServer / skilltreedata.lua / components/skilltreeupdater.lua
-- mod API 由 modimport 的调用方注入：require 环境没有 AddPlayerPostInit 等 mod 全局。
function SkillTreeUtil:InstallFocusSkills(add_player_postinit, add_prefab_postinit)
    if self._focus_installed then return end
    local util = self

    -- rpc_id 由官方 skilltree_defs 按角色分配，不写死位号
    local masks = {}
    for prefab, skills in pairs(self._focus_skills) do
        local defs = skilltreedefs.SKILLTREE_DEFS[prefab]
        local mask, valid = 0, true
        for skill in pairs(skills) do
            local def = defs ~= nil and defs[skill] or nil
            if def == nil or def.rpc_id == nil then
                valid = false
                break
            end
            mask = bit.bor(mask, 2 ^ def.rpc_id)
        end
        if valid then masks[prefab] = mask end
    end
    if next(masks) == nil then return end
    self._focus_installed = true

    -- 保留原始 selection，只补齐缺的技能位；玩家在选人界面点的技能一个不丢
    -- require 环境带 strict，用 rawget 读引擎全局：版本/时机缺失时静默跳过，不报「未声明」
    local proxy = rawget(_G, "NetworkProxy")
    if proxy ~= nil and proxy.SendSpawnRequestToServer ~= nil then
        local old_spawn = proxy.SendSpawnRequestToServer
        proxy.SendSpawnRequestToServer = function(proxy_self, character, skin_base,
                clothing_body, clothing_hand, clothing_legs, clothing_feet,
                starting_skins, selection, ...)
            local mask = masks[character]
            if mask ~= nil then
                local augmented = {}
                if type(selection) == "table" then
                    for i, bits in ipairs(selection) do
                        augmented[i] = bits
                    end
                end
                augmented[1] = bit.bor(augmented[1] or 0, mask)
                selection = augmented
                util._focus_spawn_injected = true
                util._focus_spawn_window = true
            end
            return old_spawn(proxy_self, character, skin_base, clothing_body,
                clothing_hand, clothing_legs, clothing_feet, starting_skins, selection, ...)
        end
    end

    local SkillTreeData = require("skilltreedata")

    -- 点数读数：重点技能是额外激活的，不占那 15 点。
    -- _ApplyFocusSkillsClient 把它们写进 activatedskills 只为让 IsActivated 认账，
    -- 这里按写入数量把点数加回去，保持全额可用（15 点）。
    -- 只改读数，不碰数据层，也不影响官方 ValidateCharacterData 的校验。
    local old_get_points = SkillTreeData.GetAvailableSkillPoints
    function SkillTreeData:GetAvailableSkillPoints(characterprefab)
        local points = old_get_points(self, characterprefab)
        local focus = util._focus_skills[characterprefab]
        local skills = focus ~= nil and self.activatedskills[characterprefab] or nil
        if skills ~= nil then
            for skill in pairs(focus) do
                if skills[skill] then
                    points = points + 1
                end
            end
        end
        return points
    end

    -- 握手 / 读档时把超预算的重点技能从待校验表里剔除（仅客户端 VM）；
    -- 官方校验返还技能点后，立刻把刚剔除的重点技能点回客户端数据。
    -- 服务端静默激活仍在，客户端点数保持被占用、技能显示已激活。
    local old_validate = SkillTreeData.ValidateCharacterData
    function SkillTreeData:ValidateCharacterData(characterprefab, activatedskills, skillxp, ...)
        local focus = util._focus_skills[characterprefab]
        local refocus = nil
        if focus ~= nil and type(activatedskills) == "table"
            and table.count(activatedskills) > self:GetPointsForSkillXP(skillxp or 0) then
            refocus = {}
            for skill in pairs(focus) do
                if activatedskills[skill] then
                    table.insert(refocus, skill)
                    activatedskills[skill] = nil
                end
            end
        end
        local valid = old_validate(self, characterprefab, activatedskills, skillxp, ...)
        if refocus ~= nil then
            for _, skill in ipairs(refocus) do
                activatedskills[skill] = true
            end
        end
        return valid
    end

    -- 客户端把重点技能视为已激活（只读镜像，不写技能树数据）
    local SkillTreeUpdater = require("components/skilltreeupdater")
    local old_is_activated = SkillTreeUpdater.IsActivated
    function SkillTreeUpdater:IsActivated(skill, ...)
        local focus = self.inst ~= nil and util._focus_skills[self.inst.prefab] or nil
        if focus ~= nil and focus[skill] and util._focus_mirrored_player ~= nil
            and self.inst == util._focus_mirrored_player
            and ThePlayer == util._focus_mirrored_player
            and TheWorld == util._focus_mirrored_world
            and not util._focus_mirrored_world.ismastersim then
            return true
        end
        return old_is_activated(self, skill, ...)
    end

    if add_player_postinit ~= nil then
        add_player_postinit(function(inst)
            inst:ListenForEvent("skilltreeinitialized_client", function()
                if inst ~= ThePlayer or util._focus_skills[inst.prefab] == nil then return end
                -- 选人出生这次握手：先用返还点数点回玩家选的合法技能，
                -- 再把重点技能写进客户端表点亮造机 UI（必须在点回之后，
                -- 否则 current 只剩重点技能，_RestoreNormalSkills 会误选它当 source）。
                if util._focus_spawn_window then
                    util._focus_spawn_window = false
                    util:_RestoreNormalSkills(inst)
                    util:_ApplyFocusSkillsClient(inst)
                    return
                end
                util:_RestoreNormalSkills(inst)
            end)
        end)
    end

    if add_prefab_postinit ~= nil then
        add_prefab_postinit("world", function(world)
            world:ListenForEvent("playeractivated", function(_, player)
                if player ~= ThePlayer then return end
                -- 只有本次选人出生的第一次激活放行镜像；下地 / 上地不再重建
                if util._focus_spawn_injected and util._focus_skills[player.prefab] ~= nil then
                    util._focus_mirrored_player, util._focus_mirrored_world = player, world
                else
                    util._focus_mirrored_player, util._focus_mirrored_world = nil, nil
                end
                util._focus_spawn_injected = false
            end)
            world:ListenForEvent("playerdeactivated", function(_, player)
                if player == util._focus_mirrored_player then
                    util._focus_mirrored_player, util._focus_mirrored_world = nil, nil
                end
                util._focus_spawn_injected = false
            end)
        end)
    end
end


return SkillTreeUtil
