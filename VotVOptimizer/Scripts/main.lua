if _G.__VOTV_OPTIMIZER_V1 then
    print('[VotVOptimizer] duplicate initialization ignored\n')
    return
end

local source = debug.getinfo(1, 'S').source
local directory = source:match('^@(.+[\\/])[^\\/]+$')
if not directory then print('[VotVOptimizer] script path unavailable; inactive\n'); return end
package.path = directory .. '?.lua;' .. package.path

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

local reservedHotkeys = { f5 = true, f6 = true, f8 = true, f9 = true, f11 = true, f12 = true, insert = true, home = true }
local function validHotkeys(hotkeys)
    if type(hotkeys) ~= 'table' then return false end
    local fields = { 'optimizerToggle', 'snapshot', 'telemetryToggle' }
    local seen = {}
    for _, field in ipairs(fields) do
        local name = hotkeys[field]
        local normalized = type(name) == 'string' and name:lower() or nil
        if type(name) ~= 'string' or name == '' or reservedHotkeys[normalized] or seen[normalized] then return false end
        seen[normalized] = true
    end
    return true
end

local configOk, config = pcall(require, 'config')
local validConfig = configOk and type(config) == 'table'
    and type(config.preset) == 'string' and (config.preset == 'balanced_vr' or config.preset == 'high_fps' or config.preset == 'off')
    and type(config.optimizerEnabled) == 'boolean'
    and type(config.allowCVarWrites) == 'boolean'
    and type(config.baselineConfirmed) == 'boolean'
    and type(config.excludedWriteCvars) == 'table'
    and type(config.profilerEnabled) == 'boolean'
    and type(config.telemetryEnabled) == 'boolean'
    and finite(config.pollMilliseconds) and config.pollMilliseconds >= 4 and config.pollMilliseconds <= 100
    and finite(config.discoveryPollSeconds) and config.discoveryPollSeconds >= 0.25 and config.discoveryPollSeconds <= 30
    and finite(config.statsWindowSeconds) and config.statsWindowSeconds >= 1 and config.statsWindowSeconds <= 60
    and finite(config.maxFrameSamples) and config.maxFrameSamples % 1 == 0 and config.maxFrameSamples >= 60 and config.maxFrameSamples <= 10000
    and finite(config.telemetryIntervalSeconds) and config.telemetryIntervalSeconds >= 1 and config.telemetryIntervalSeconds <= 60
    and finite(config.reassertSeconds) and config.reassertSeconds >= 5 and config.reassertSeconds <= 300
    and finite(config.rollbackRetrySeconds) and config.rollbackRetrySeconds >= 1 and config.rollbackRetrySeconds <= 30
    and finite(config.maxLogRecords) and config.maxLogRecords % 1 == 0 and config.maxLogRecords >= 10 and config.maxLogRecords <= 100000
    and finite(config.maxLogRecordBytes) and config.maxLogRecordBytes % 1 == 0
    and config.maxLogRecordBytes >= 1024 and config.maxLogRecordBytes <= 262144
    and finite(config.maxAuditObjects) and config.maxAuditObjects % 1 == 0 and config.maxAuditObjects >= 1 and config.maxAuditObjects <= 4096
    and finite(config.maxAuditActors) and config.maxAuditActors % 1 == 0 and config.maxAuditActors >= 1 and config.maxAuditActors <= 2048
    and type(config.includeActorTickAudit) == 'boolean'
    and validHotkeys(config.hotkeys)
if not validConfig then print('[VotVOptimizer] invalid config; inactive\n'); return end

if type(ExecuteInGameThread) ~= 'function' or type(LoopAsync) ~= 'function' then
    print('[VotVOptimizer] required UE4SS scheduler unavailable; inactive\n')
    return
end

local Adapter = require('adapter')
local Runtime = require('runtime')
local Json = require('json')
-- Platform-dependent Lua clock for scheduler deadlines and poll cadence only.
-- It does not measure engine frames, FPS, GPU time, or verified wall time.
local startedClock, lastClock = os.clock(), 0
local function now()
    local value = os.clock() - startedClock
    if not finite(value) then return lastClock end
    lastClock = math.max(lastClock, value)
    return lastClock
end

local env = setmetatable({}, { __index = _G })
local adapter = Adapter.new(env, config)
local records, loggingClosed = 0, false
local function emit(item)
    if loggingClosed then return end
    if records >= config.maxLogRecords then
        loggingClosed = true
        pcall(print, '[VotVOptimizer] JSON log record budget reached; telemetry logging stopped\n')
        return
    end
    local encoded, encodeStatus, originalBytes = Json.encodeRecord(item, config.maxLogRecordBytes)
    if encodeStatus ~= 'ok' then
        pcall(print, '[VotVOptimizer] record truncated (' .. encodeStatus .. ', bytes=' ..
            tostring(originalBytes or 'unknown') .. ', limit=' .. tostring(config.maxLogRecordBytes) .. ')\n')
    end
    local printed = pcall(print, '[VotVOptimizer:JSON] ' .. encoded .. '\n')
    if printed then records = records + 1 end
end

local runtime = Runtime.new(adapter, config, emit)
local token = { active = true, pending = false, runtime = runtime, callbacks = {} }
_G.__VOTV_OPTIMIZER_V1 = token
runtime:start(now())

local function alive()
    if _G.__VOTV_OPTIMIZER_V1 ~= token then token.active = false end
    return token.active and not runtime.halted
end

local function schedule()
    if not alive() then token.active = false; return true end
    if token.pending then return false end
    token.pending = true
    local ok = pcall(ExecuteInGameThread, function()
        token.pending = false
        if not alive() then return end
        local tickOk, active = pcall(runtime.tick, runtime, now())
        if not tickOk or active == false then token.active = false end
    end)
    if not ok then token.pending, token.active = false, false; return true end
    return false
end

local function bind(keyName, action)
    if type(RegisterKeyBind) ~= 'function' or type(Key) ~= 'table' or not Key[keyName] then return end
    local callback = function()
        if alive() then runtime:request(action) end
    end
    local ok = pcall(RegisterKeyBind, Key[keyName], callback)
    if ok then token.callbacks[#token.callbacks + 1] = callback end
end

bind(config.hotkeys.optimizerToggle, 'optimizer_toggle')
bind(config.hotkeys.snapshot, 'snapshot')
bind(config.hotkeys.telemetryToggle, 'telemetry_toggle')

local loopOk = pcall(LoopAsync, config.pollMilliseconds, schedule)
if not loopOk then
    token.active = false
    print('[VotVOptimizer] scheduler registration failed; inactive\n')
end
