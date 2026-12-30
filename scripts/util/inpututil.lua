-- 输入工具统一层 — 收敛全部 TheInput 查询与输入事件注册。
-- 业务模块只注册回调、只调 InputUtil 查询，不直接摸 TheInput。
-- 可 require 加载（与 worldutil / camerautil 一致；文件内不使用 mod 专属 API）。
--
-- 注册接口（统一分发；支持 priority 升序，同优先级按注册顺序）：
--   RegisterInputHandler(inst, source, key, priority, fn)
--     source 对应 TheInput 的四种官方输入事件：
--       control     → AddGeneralControlHandler   契约 fn(pc, control, down)
--       mousebutton → AddMouseButtonHandler      契约 fn(button, down, x, y)
--       move        → AddMoveHandler             契约 fn(...)
--       key         → AddKeyHandler              契约 fn(key, down)
--     inst=nil 为全局通道（按函数身份去重）；否则挂在实例上（弱键，inst 回收即释放）。
--   RegisterControlHandler(inst, priority, fn)   control 通配注册的兼容入口
--   UnregisterInputHandler(inst, source, key, fn) 按 key 槽 + 函数身份移除已注册处理器
--   RegisterMoveKeyHandler(inst, priority, fn)   WASD 移动键按下沿 fn(pc)
--   RegisterUpdateHandler(priority, fn)          官方 TheInput:OnUpdate 之后每帧调用 fn()（InstalUpdateHook 幂等）
--   RegisterWidgetFocusHandler(widget, priority, fn)  控件焦点边沿 fn(widget, focusing)（通道 L）
--   UnregisterWidgetFocusHandler(widget, fn)      移除控件焦点处理器
-- 官方 EventProcessor 忽略返回值（events.lua:42-49），故 fn 返回 "stop" 只停 EC 内部后续处理器，
-- 不能否决前端/其它模组；否决动作请走 ActionUtil 的动作屏蔽（通道 H）。
-- 不包装 pc.OnControl：排队论实例级包装会遮蔽；control 源注册在 TheInput 事件总线上，
-- 注册时机早于 playercontroller 在 Activate() 里注册的监听器，必定先跑且不被遮蔽。
--
-- 悬停（通道 J）：官方 input.lua:559-569 对悬停实体推 mouseover、对旧实体推 mouseout（先 over 后 out）。
-- 这里统一提供监听分发与改写 hoverinst 时的事件推送，业务只关心 hovering 布尔。
-- 契约 fn(inst, hovering)
--
-- 界面焦点（通道 L）：官方 frontend.lua:918-932 每帧 DoHoverFocusUpdate 用
-- TheInput:GetAllEntitiesUnderMouse()[1].widget:SetFocus() 驱动 UI 焦点；widget.lua:615-688
-- 在 focus 边沿调用 OnGainFocus / OnLoseFocus（Button 的 ongainfocus/onlosefocus 字段、
-- SetOnGainFocus 注册的 ongainfocusfn 都由这条链路触发）。包裹实例方法即可拿到纯边沿事件，
-- 无需轮询或延迟任务，也不受 CanMouseThrough 改写 hoverinst 的影响。
-- 契约 fn(widget, focusing)
--
-- 查询收敛点（官方 input.lua 查询；返回值/兜底与官方一致，TheInput 不可用时给空值）：
--   坐标：GetMouseWorldPosition(:251) / GetScreenPosition(:246) / GetWorldXZWithHeight(:256)
--   悬停：GetAllEntitiesUnderMouse(:263) / GetWorldEntityUnderMouse(:267) / GetHUDEntityUnderMouse(:284)
--   界面焦点：GetFocusedWidget(frontend.lua:290) / GetHoverWidget(frontend.lua:924-927)
--   按键：IsKeyDown(:297) / IsMouseDown(:293) / IsControlPressed(:479) / GetAnalogControlValue(:484) / IsCTRLDown(:780)
--   手柄/控制器：IsMouseEnabled / ControllerAttached(:90) / ControllerConnected(:98) / GetControllerID(:86)
--               / IsControllerLoggedIn(:46) / GetInputDevices(:104) / GetActiveControlScheme(:489)
--               / SupportsControllerFreeAiming(:495) / SupportsControllerFreeCamera(:500)
--               / IsControlMapped(:573) / ControlsHaveSameMapping(:578) / GetControlIsMouseWheel(:712)
--               / GetStringIsButtonImage(:721) / PlatformUsesVirtualKeyboard(:729)
-- WithWorldPosition(pos, fn, ...) 临时把 TheInput:GetWorldPosition 固定到 pos 后执行 fn。
-- 收录手柄查询只是把官方 API 收敛到本层；EC 业务仍不做手柄适配（修输入只按纯鼠标处理）。

local InputUtil = {}

-- =============================================
-- [1] 输入查询
-- =============================================

--- 当前客户端是否有 TheInput 实例（EC 辅助：替代业务里散落的 TheInput ~= nil 判空）
function InputUtil:IsAvailable()
    return TheInput ~= nil
end

--- 官方 Input.hoverinst 当前值（鼠标下实体，含 HUD 与场景实体，可能为 nil）
function InputUtil:GetHoverInst()
    return TheInput ~= nil and TheInput.hoverinst or nil
end

--- 改写官方 Input.hoverinst 的唯一入口（配合 PushHoverChange 使用）
function InputUtil:SetHoverInst(inst)
    if TheInput ~= nil then
        TheInput.hoverinst = inst
    end
end

function InputUtil:GetMouseWorldPosition()
    return TheInput ~= nil and TheInput:GetWorldPosition() or nil
end

function InputUtil:GetHUDEntityUnderMouse()
    return TheInput ~= nil and TheInput:GetHUDEntityUnderMouse() or nil
end

function InputUtil:GetWorldEntityUnderMouse()
    return TheInput ~= nil and TheInput:GetWorldEntityUnderMouse() or nil
end

function InputUtil:IsKeyDown(key)
    return TheInput ~= nil and TheInput:IsKeyDown(key) == true
end

--- 官方 IsMouseDown(input.lua:293)：TheSim:GetMouseButtonState(button)
function InputUtil:IsMouseDown(button)
    return TheInput ~= nil and TheInput:IsMouseDown(button) == true
end

--- 官方 IsControlPressed(input.lua:479)：走 TheInput 以复用其 ResolveVirtualControls；control 为 nil 时返 false
function InputUtil:IsControlPressed(control)
    return TheInput ~= nil and TheInput:IsControlPressed(control) == true
end

--- 官方 GetAnalogControlValue(input.lua:484)：未按下/无 TheInput 时返 0
function InputUtil:GetAnalogControlValue(control)
    return TheInput ~= nil and TheInput:GetAnalogControlValue(control) or 0
end

--- 官方 IsCTRLDown(input.lua:780)：OSX 走 Super，其余走 KEY_CTRL（由 TheInput 内部处理）
function InputUtil:IsCTRLDown()
    return TheInput ~= nil and TheInput:IsCTRLDown() == true
end

--- 官方 GetScreenPosition(input.lua:246)：屏幕坐标 Vector3(x, y, 0)
function InputUtil:GetScreenPosition()
    return TheInput ~= nil and TheInput:GetScreenPosition() or nil
end

--- 官方 GetWorldXZWithHeight(input.lua:256)：按给定高度投影出世界 x, z（两个返回值）
function InputUtil:GetWorldXZWithHeight(height)
    if TheInput == nil then return nil, nil end
    return TheInput:GetWorldXZWithHeight(height)
end

--- 官方 GetAllEntitiesUnderMouse(input.lua:263)：mouse_enabled 为假时返空表
function InputUtil:GetAllEntitiesUnderMouse()
    if TheInput == nil then return {} end
    return TheInput:GetAllEntitiesUnderMouse()
end

--- 官方 FrontEnd:GetFocusWidget(frontend.lua:290)：当前顶层 screen 的最深焦点控件
function InputUtil:GetFocusedWidget()
    if TheFrontEnd == nil or TheFrontEnd.GetFocusWidget == nil then return nil end
    return TheFrontEnd:GetFocusWidget()
end

--- 与官方 DoHoverFocusUpdate(frontend.lua:924-927) 同源：光标下最上层 HUD entity 的 widget
--- （用 entitiesundermouse[1] 而非 hoverinst，避免 CanMouseThrough 改写造成口径不一致）
function InputUtil:GetHoverWidget()
    local inst = InputUtil:GetAllEntitiesUnderMouse()[1]
    return inst ~= nil and inst.widget or nil
end

--- 控件自身或其子树内是否有焦点（递归 children，哈希集遍历）
function InputUtil:WidgetSubtreeHasFocus(widget)
    if widget == nil then return false end
    if widget.focus then return true end
    for _, c in pairs(widget.children or {}) do
        if InputUtil:WidgetSubtreeHasFocus(c) then return true end
    end
    return false
end

-- 手柄 / 控制器相关查询（与官方 input.lua 同名同参；boolean 类统一 == true，数值类给 0 兜底）。

--- 鼠标输入是否启用（input.lua:22 mouse_enabled）；不止是手柄，控制台/专服为假
function InputUtil:IsMouseEnabled()
    return TheInput ~= nil and TheInput.mouse_enabled == true
end

--- 官方 ControllerAttached(input.lua:90)：当前是否有已连接且启用的控制器
function InputUtil:ControllerAttached()
    return TheInput ~= nil and TheInput:ControllerAttached() == true
end

--- 官方 ControllerConnected(input.lua:98)：是否有已连接的控制器（不含启用状态）
function InputUtil:ControllerConnected()
    return TheInput ~= nil and TheInput:ControllerConnected() == true
end

--- 官方 GetControllerID(input.lua:86)：优先缓存值，其次最后活跃设备，兜底 0
function InputUtil:GetControllerID()
    if TheInput == nil then return 0 end
    return TheInput:GetControllerID() or 0
end

--- 官方 IsControllerLoggedIn(input.lua:46)：非 XB1 恒为 true
function InputUtil:IsControllerLoggedIn(controller)
    return TheInput ~= nil and TheInput:IsControllerLoggedIn(controller) == true
end

--- 官方 GetInputDevices(input.lua:104)：返回 { { text, data }, ... } 列表
function InputUtil:GetInputDevices()
    if TheInput == nil then return {} end
    return TheInput:GetInputDevices()
end

--- 官方 GetActiveControlScheme(input.lua:489)：无控制器时官方固定返回 1
function InputUtil:GetActiveControlScheme(schemeId)
    if TheInput == nil then return 1 end
    return TheInput:GetActiveControlScheme(schemeId)
end

--- 官方 SupportsControllerFreeAiming(input.lua:495)
function InputUtil:SupportsControllerFreeAiming()
    return TheInput ~= nil and TheInput:SupportsControllerFreeAiming() == true
end

--- 官方 SupportsControllerFreeCamera(input.lua:500)
function InputUtil:SupportsControllerFreeCamera()
    return TheInput ~= nil and TheInput:SupportsControllerFreeCamera() == true
end

--- 官方 IsControlMapped(input.lua:573)
function InputUtil:IsControlMapped(deviceId, controlId)
    return TheInput ~= nil and TheInput:IsControlMapped(deviceId, controlId) == true
end

--- 官方 ControlsHaveSameMapping(input.lua:578)
function InputUtil:ControlsHaveSameMapping(deviceId, controlId_1, controlId_2)
    return TheInput ~= nil
        and TheInput:ControlsHaveSameMapping(deviceId, controlId_1, controlId_2) == true
end

--- 官方 GetControlIsMouseWheel(input.lua:712)：该控制映射是否为鼠标滚轮
function InputUtil:GetControlIsMouseWheel(controlId)
    return TheInput ~= nil and TheInput:GetControlIsMouseWheel(controlId) == true
end

--- 官方 GetStringIsButtonImage(input.lua:721)：本地化控件名是否为按键图标
function InputUtil:GetStringIsButtonImage(str)
    return TheInput ~= nil and TheInput:GetStringIsButtonImage(str) == true
end

--- 官方 PlatformUsesVirtualKeyboard(input.lua:729)：主机 / Steam Deck 返回 true
function InputUtil:PlatformUsesVirtualKeyboard()
    return TheInput ~= nil and TheInput:PlatformUsesVirtualKeyboard() == true
end

--- 临时把 TheInput:GetWorldPosition 固定为 pos 后执行 fn（官方点击期间直接读光标）；
--- TheInput 不可用时原样执行 fn。返回 fn 全部返回值，异常时先还原再上抛。
function InputUtil:WithWorldPosition(pos, fn, ...)
    local input = TheInput
    if input == nil or pos == nil then
        return fn(...)
    end
    local own = rawget(input, "GetWorldPosition")
    input.GetWorldPosition = function() return pos end
    local results = { pcall(fn, ...) }
    input.GetWorldPosition = own
    if not results[1] then
        error(results[2], 2)
    end
    return unpack(results, 2)
end

-- =============================================
-- [2] 注册中心 & 通用分发
-- 实例处理器挂在 registries（弱键，inst 回收即释放）；全局处理器各通道一个普通表。
-- 同一次分发里先跑实例、后跑全局。
-- =============================================

local registries = setmetatable({}, { __mode = "k" })

local function GetRegistry(inst)
    if inst == nil then return nil end
    local reg = registries[inst]
    if reg == nil then
        reg = { input = {}, hover = {} }
        registries[inst] = reg
    end
    return reg
end

local function RequireInstance(inst, method)
    assert(inst ~= nil, method .. " requires an instance")
end

-- 稳定排序：table.sort 非稳定，故显式带注册序号
local function SortHandlers(handlers)
    for i, h in ipairs(handlers) do h._order = i end
    table.sort(handlers, function(a, b)
        if a.priority ~= b.priority then return a.priority < b.priority end
        return a._order < b._order
    end)
end

local function InsertSorted(handlers, priority, fn)
    table.insert(handlers, { priority = priority or 0, fn = fn })
    SortHandlers(handlers)
end

-- 全局通道去重：按函数身份，世界重载 / 换角色重复注册不会翻倍
local function PushUnique(list, priority, fn)
    for _, h in ipairs(list) do
        if h.fn == fn then return end
    end
    InsertSorted(list, priority, fn)
end

-- =============================================
-- [3] 通道 I：TheInput 统一输入层
-- 官方输入事件（input.lua 的 oncontrol/onmousebutton/onmove/onkey）共用同一套注册与分发。
-- =============================================

local INPUT_SOURCES = {
    control     = "AddGeneralControlHandler",
    mousebutton = "AddMouseButtonHandler",
    move        = "AddMoveHandler",
    key         = "AddKeyHandler",
}

local inputListenersInstalled = {}
local globalInputHandlers = {}

local function RunInputList(list, ...)
    if list == nil then return false end
    for _, h in ipairs(list) do
        if h.fn(...) == "stop" then return true end
    end
    return false
end

local function RunInputHandlers(inst, source, key, ...)
    local inst_handlers = inst ~= nil and registries[inst] or nil
    inst_handlers = inst_handlers ~= nil and inst_handlers.input and inst_handlers.input[source] or nil
    local global_handlers = globalInputHandlers[source]
    if inst_handlers == nil and global_handlers == nil then return end
    if inst_handlers ~= nil then
        if RunInputList(inst_handlers["*"], ...) then return end
        if key ~= nil and key ~= "*" and RunInputList(inst_handlers[key], ...) then return end
    end
    if global_handlers ~= nil then
        if RunInputList(global_handlers["*"], ...) then return end
        if key ~= nil and key ~= "*" then RunInputList(global_handlers[key], ...) end
    end
end

local function HasInputHandlers(source, key)
    local reg = ThePlayer ~= nil and registries[ThePlayer] or nil
    local inst_handlers = reg ~= nil and reg.input ~= nil and reg.input[source] or nil
    local global_handlers = globalInputHandlers[source]
    local has = function(handlers)
        if handlers == nil then return false end
        if handlers["*"] ~= nil and #handlers["*"] > 0 then return true end
        return key ~= nil and handlers[key] ~= nil and #handlers[key] > 0
    end
    return has(inst_handlers) or has(global_handlers)
end

local function InstallInputListener(source)
    if inputListenersInstalled[source] then return true end
    local add_name = INPUT_SOURCES[source]
    if add_name == nil or TheInput == nil or TheInput[add_name] == nil then return false end
    inputListenersInstalled[source] = true
    TheInput[add_name](TheInput, function(key, ...)
        if not HasInputHandlers(source, key) then return end
        local inst = ThePlayer
        if source == "control" then
            if inst == nil or inst.components == nil then return end
            local pc = inst.components.playercontroller
            if pc == nil or IsPaused() or not pc:IsEnabled() then return end
            RunInputHandlers(inst, source, key, pc, key, ...)
        else
            RunInputHandlers(inst, source, key, key, ...)
        end
    end)
    return true
end

--- @param fn function(...)；control 源签名为 function(pc, control, down)
function InputUtil:RegisterInputHandler(inst, source, key, priority, fn)
    assert(INPUT_SOURCES[source] ~= nil, "RegisterInputHandler: unknown source " .. tostring(source))
    local handlers
    if inst == nil then
        globalInputHandlers[source] = globalInputHandlers[source] or {}
        handlers = globalInputHandlers[source]
    else
        handlers = GetRegistry(inst).input
        handlers[source] = handlers[source] or {}
    end
    local slot = key == nil and "*" or key
    handlers[slot] = handlers[slot] or {}
    if inst == nil then
        PushUnique(handlers[slot], priority, fn)
    else
        InsertSorted(handlers[slot], priority, fn)
    end
    -- 极少数情况下本文件加载时 TheInput 还没建好：退一帧再试（有次数上限）
    local retry_inst = inst or ThePlayer
    if not InstallInputListener(source) and retry_inst ~= nil and retry_inst.DoTaskInTime then
        local tries = retry_inst._ec_input_listener_retries or 0
        if tries < 30 then
            retry_inst._ec_input_listener_retries = tries + 1
            retry_inst:DoTaskInTime(0, function()
                if InstallInputListener(source) then retry_inst._ec_input_listener_retries = nil end
            end)
        end
    end
end

--- 移除已注册的输入处理器（参数与 RegisterInputHandler 一致；按 key 槽 + 函数身份匹配）
function InputUtil:UnregisterInputHandler(inst, source, key, fn)
    local handlers
    if inst == nil then
        handlers = globalInputHandlers[source]
    else
        local reg = registries[inst]
        handlers = reg ~= nil and reg.input[source] or nil
    end
    if handlers == nil then return end
    local list = handlers[key == nil and "*" or key]
    if list == nil then return end
    for i = #list, 1, -1 do
        if list[i].fn == fn then table.remove(list, i) end
    end
end

--- 兼容既有调用点（automedal）：control 通配符注册
function InputUtil:RegisterControlHandler(inst, priority, fn)
    InputUtil:RegisterInputHandler(inst, "control", nil, priority, fn)
end

-- WASD 移动键不走 oncontrol：官方 playercontroller 在 OnUpdate 里用 IsControlPressed 轮询。
-- 这里从它已有的每帧更新取按下沿，分发给 movekey 处理器，不新建常驻轮询任务。
-- 契约 fn(pc)，只在按下沿触发一次。
local moveKeyListenersInstalled = setmetatable({}, { __mode = "k" })

local function InstallMoveKeyListener(inst)
    if moveKeyListenersInstalled[inst] then return true end
    local pc = inst.components and inst.components.playercontroller
    if pc == nil or type(pc.OnUpdate) ~= "function" then return false end
    moveKeyListenersInstalled[inst] = true
    local old_onupdate = pc.OnUpdate
    local was_down = false
    pc.OnUpdate = function(self, dt, ...)
        local enabled = not IsPaused() and self:IsEnabled()
        local down = enabled and self:IsAnyOfControlsPressed(
            CONTROL_MOVE_UP, CONTROL_MOVE_DOWN, CONTROL_MOVE_LEFT, CONTROL_MOVE_RIGHT)
        if down and not was_down then
            RunInputHandlers(inst, "movekey", nil, self)
        end
        was_down = down
        return old_onupdate(self, dt, ...)
    end
    return true
end

--- 注册 WASD 移动键按下沿：fn(pc)
function InputUtil:RegisterMoveKeyHandler(inst, priority, fn)
    RequireInstance(inst, "RegisterMoveKeyHandler")
    local handlers = GetRegistry(inst).input
    handlers.movekey = handlers.movekey or {}
    handlers.movekey["*"] = handlers.movekey["*"] or {}
    InsertSorted(handlers.movekey["*"], priority, fn)
    InstallMoveKeyListener(inst)
end

InstallInputListener("control")

-- =============================================
-- [4] 通道 J：实体鼠标移入 / 移出
-- 官方 input.lua:559-569 对悬停实体推 mouseover、对旧实体推 mouseout（先 over 后 out）。
-- 契约 fn(inst, hovering)
-- =============================================

local function InstallHoverListeners(inst)
    if inst == nil or inst._ec_hover_installed then return end
    inst._ec_hover_installed = true
    local function dispatch(hovering)
        local reg = registries[inst]
        if reg == nil then return end
        for _, h in ipairs(reg.hover) do
            h.fn(inst, hovering)
        end
    end
    inst:ListenForEvent("mouseover", function() dispatch(true) end)
    inst:ListenForEvent("mouseout", function() dispatch(false) end)
end

--- @param fn function(inst, hovering)
function InputUtil:RegisterHoverHandler(inst, priority, fn)
    RequireInstance(inst, "RegisterHoverHandler")
    InsertSorted(GetRegistry(inst).hover, priority, fn)
    InstallHoverListeners(inst)
end

function InputUtil:UnregisterHoverHandler(inst, fn)
    local reg = inst ~= nil and registries[inst] or nil
    if reg == nil then return end
    for i = #reg.hover, 1, -1 do
        if reg.hover[i].fn == fn then table.remove(reg.hover, i) end
    end
end

--- 与官方同序：新实体先 mouseover，旧实体再 mouseout；不做优先级/去重裁决。
function InputUtil:PushHoverChange(oldinst, newinst)
    if newinst ~= nil and newinst.Transform ~= nil then
        newinst:PushEvent("mouseover")
    end
    if oldinst ~= nil and oldinst.Transform ~= nil then
        oldinst:PushEvent("mouseout")
    end
end

-- =============================================
-- [5] 通道 K：TheInput:OnUpdate 之后每帧回调
-- 官方 Input:OnUpdate 每帧刷新 entitiesundermouse / hoverinst，拿到明确事件之后再广播；
-- 回调契约 fn() 无参，按 priority 升序执行。InstallUpdateHook 幂等，可重复调用。
-- =============================================

local updateHandlers = {}
local updateHookInstalled = false

--- 安装 Input:OnUpdate 包裹（幂等）；传 input 可指定待安装实例，默认取 TheInput
function InputUtil:InstallUpdateHook(input)
    input = input or TheInput
    if updateHookInstalled or input == nil or type(input.OnUpdate) ~= "function" then
        return false
    end
    updateHookInstalled = true
    local old_onupdate = input.OnUpdate
    input.OnUpdate = function(self, ...)
        local results = { old_onupdate(self, ...) }
        for _, h in ipairs(updateHandlers) do
            h.fn()
        end
        return unpack(results)
    end
    return true
end

--- 注册每帧回调 fn()（官方 Input:OnUpdate 之后），按 priority 升序
function InputUtil:RegisterUpdateHandler(priority, fn)
    InsertSorted(updateHandlers, priority, fn)
    InputUtil:InstallUpdateHook()
end

-- =============================================
-- [6] 通道 L：界面控件焦点移入 / 移出
-- 官方 frontend.lua:866 → DoHoverFocusUpdate(:918-932) 每帧以鼠标下 HUD entity 的
-- widget:SetFocus() 驱动焦点；widget.lua:659-688 / 632-657 / 615-630 只在 focus 边沿
-- 调 OnGainFocus / OnLoseFocus。包裹实例方法即可拿到与官方同源的边沿事件（先 over 后 out），
-- 包括键盘导航与 SetFocus 主动切换，不依赖 DoHoverFocusUpdate 的轮询。
-- 注意：Button:OnGainFocus 内部先调 ongainfocus 字段，Widget:SetFocus 随后才调 ongainfocusfn，
-- 本通道的回调排在 OnGainFocus 之后、ongainfocusfn 之前；Button:OnEnable/OnDisable 会按
-- IsFocusedState 主动调 OnGainFocus/OnLoseFocus，属官方原行为。
-- 契约 fn(widget, focusing)
-- =============================================

-- 处理器列表直接挂在控件上（与控件同生命周期，避免弱键表值反向引用控件导致无法回收）
local function InstallWidgetFocusWrapper(widget)
    if widget._ec_focus_wrapped then return end
    widget._ec_focus_wrapped = true
    widget._ec_focus_handlers = widget._ec_focus_handlers or {}
    local old_gain = widget.OnGainFocus
    local old_lose = widget.OnLoseFocus
    widget.OnGainFocus = function(self, ...)
        if old_gain ~= nil then old_gain(self, ...) end
        for _, h in ipairs(self._ec_focus_handlers or {}) do
            h.fn(self, true)
        end
    end
    widget.OnLoseFocus = function(self, ...)
        if old_lose ~= nil then old_lose(self, ...) end
        for _, h in ipairs(self._ec_focus_handlers or {}) do
            h.fn(self, false)
        end
    end
end

--- @param fn function(widget, focusing)
function InputUtil:RegisterWidgetFocusHandler(widget, priority, fn)
    RequireInstance(widget, "RegisterWidgetFocusHandler")
    local list = widget._ec_focus_handlers
    if list == nil then
        list = {}
        widget._ec_focus_handlers = list
    end
    InsertSorted(list, priority, fn)
    InstallWidgetFocusWrapper(widget)
end

function InputUtil:UnregisterWidgetFocusHandler(widget, fn)
    local list = widget ~= nil and widget._ec_focus_handlers or nil
    if list == nil then return end
    for i = #list, 1, -1 do
        if list[i].fn == fn then table.remove(list, i) end
    end
end

--- 走官方 SetFocus 链路恢复控件焦点（重建材料图标后鼠标未移动时可用）；
--- 若控件带 focus_forward 则按官方规则转发
function InputUtil:SetWidgetFocus(widget)
    if widget ~= nil and type(widget.SetFocus) == "function" then
        widget:SetFocus()
    end
end

return InputUtil
