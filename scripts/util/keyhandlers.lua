-- 按键注册服务（基于 InputUtil 的 key 源，不直接访问 TheInput）
-- 用法: local KH = require("util/keyhandlers")
--       KH.AddKey(KEY_F1, function() ... end)
--       KH.RemoveKey(KEY_F1, fn)

local InputUtil = require("util/inpututil")

local KeyHandlers = {}

-- 每个按键的状态: { fn, subscribers = {fn, ...} }
local _states = {}

--- 注册按键回调
--- @param key  number  KEY_* 常量
--- @param fn   function 按键按下时回调
function KeyHandlers.AddKey(key, fn)
    if not key or type(fn) ~= "function" then return end

    local state = _states[key]
    if not state then
        state = {
            subscribers = {},
        }
        state.fn = function(_, down)
            if not down then return end
            for i = 1, #state.subscribers do
                state.subscribers[i]()
            end
        end
        _states[key] = state
        InputUtil:RegisterInputHandler(nil, "key", key, 0, state.fn)
    end
    table.insert(state.subscribers, fn)
end

--- 取消注册按键回调
--- @param key  number  KEY_* 常量
--- @param fn   function 之前注册的回调
function KeyHandlers.RemoveKey(key, fn)
    if not key or not fn then return end

    local state = _states[key]
    if not state then return end

    for i = #state.subscribers, 1, -1 do
        if state.subscribers[i] == fn then
            table.remove(state.subscribers, i)
            break
        end
    end

    if #state.subscribers == 0 then
        InputUtil:UnregisterInputHandler(nil, "key", key, state.fn)
        _states[key] = nil
    end
end

return KeyHandlers