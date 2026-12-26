-- 自动化模块统一调试日志工具
-- 各 Auto 模块通过 LogUtil:Register 注册独立通道，游戏内 /eclog 临时开关；
-- 仅本地 print 到 client_log.txt，不改配置、不落盘，重进默认关闭。

local LogUtil = {}

local _loggers = {}   -- name -> logger
local _order = {}     -- 注册顺序，保证列表输出稳定

local Logger = {}

function Logger:Log(tag, fmt, ...)
    if not self.enabled then return end
    print(self.prefix .. "[" .. tostring(tag) .. "] " .. string.format(fmt, ...))
end

function Logger:IsEnabled()
    return self.enabled
end

function Logger:SetEnabled(enabled)
    self.enabled = enabled and true or false
end

--- 注册日志通道（重名返回已有通道）
-- @param name string 通道名（如 "amlog"），唯一；对应 /eclog <name>
-- @param prefix string 日志前缀（如 "[EC-AutoMedal]"）
-- @param desc string 通道说明（可选）
-- @return table logger 通道对象，用 logger:Log(tag, fmt, ...) 打日志
function LogUtil:Register(name, prefix, desc)
    if _loggers[name] ~= nil then
        return _loggers[name]
    end
    local logger = setmetatable({
        name = name,
        prefix = prefix or ("[EC-" .. tostring(name) .. "]"),
        desc = desc or "",
        enabled = false,
    }, { __index = Logger })
    _loggers[name] = logger
    _order[#_order + 1] = name
    return logger
end

function LogUtil:Get(name)
    return _loggers[name]
end

function LogUtil:DumpHeader(title)
    print("========================================")
    print(tostring(title))
end

function LogUtil:DumpLine(line)
    print("  " .. tostring(line))
end

function LogUtil:DumpFooter()
    print("========================================")
end

--- 解析并执行 /eclog 命令，返回回显文本
-- 支持："" 列状态；<name> [on|off|1|0|status]；all on|off
function LogUtil:HandleSlash(raw)
    local args = {}
    for token in tostring(raw or ""):gmatch("%S+") do
        args[#args + 1] = token:lower()
    end
    if #args == 0 then
        local lines = {}
        for _, name in ipairs(_order) do
            local logger = _loggers[name]
            lines[#lines + 1] = name .. "=" .. (logger.enabled and "ON" or "OFF")
        end
        if #lines == 0 then return "[EC-Log] 暂无已注册日志通道" end
        return "[EC-Log] 通道: " .. table.concat(lines, ", ") .. "（/eclog <通道> [on|off|status]）"
    end

    local name = args[1]
    local op = args[2]
    local targets = {}
    if name == "all" then
        for _, n in ipairs(_order) do targets[#targets + 1] = _loggers[n] end
    else
        local logger = _loggers[name]
        if not logger then
            return "[EC-Log] 未注册通道 " .. name .. "（/eclog 查看可用通道）"
        end
        targets[1] = logger
    end

    if op == nil or op == "" then
        for _, logger in ipairs(targets) do
            logger.enabled = not logger.enabled
        end
    elseif op == "on" or op == "1" then
        for _, logger in ipairs(targets) do logger.enabled = true end
    elseif op == "off" or op == "0" then
        for _, logger in ipairs(targets) do logger.enabled = false end
    elseif op ~= "status" then
        return "[EC-Log] 用法: /eclog [all|<通道>] [on|off|status]"
    end

    local lines = {}
    for _, logger in ipairs(targets) do
        lines[#lines + 1] = logger.name .. "=" .. (logger.enabled and "ON" or "OFF")
    end
    return "[EC-Log] " .. table.concat(lines, ", ")
end

--- 回显命令结果：优先头顶气泡，聊天历史兜底，最后 print
function LogUtil:Reply(msg)
    if msg == nil then return end
    local p = ThePlayer
    if p ~= nil and p.components ~= nil and p.components.talker ~= nil then
        p.components.talker:Say(msg)
    elseif ChatHistory ~= nil and ChatHistory.SendCommandResponse ~= nil then
        ChatHistory:SendCommandResponse(msg)
    else
        print(tostring(msg))
    end
end

local _commands_installed = false

--- 注册通用 /eclog 命令（由 mod 环境的自动模块注入 AddUserCommand，避免 require 环境缺 mod API）
-- 幂等，重复调用只注册一次；本工具不含任何模块专属命令名
function LogUtil:InstallCommands(addUserCommand)
    if _commands_installed or type(addUserCommand) ~= "function" then return end
    _commands_installed = true
    addUserCommand("eclog", {
        aliases = { "ecdebug" },
        prettyname = "自动化模块调试日志",
        desc = "临时开关各自动模块日志：/eclog 列状态、/eclog <通道> [on|off|status]、/eclog all on|off",
        slash = true,
        usermenu = false,
        servermenu = false,
        vote = false,
        params = { "args" },
        paramsoptional = { true },
        localfn = function(params)
            -- usercommands.lua 把第 2 个及之后的 token 收进 params.rest，拼回以支持多参数
            local raw = (params and params.args) or ""
            if params and params.rest then
                raw = raw .. " " .. params.rest
            end
            LogUtil:Reply(LogUtil:HandleSlash(raw))
        end,
    })
end

return LogUtil
