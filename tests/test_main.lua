local source = debug.getinfo(1, 'S').source
local sourcePath = source:sub(2)
local separator = 0
for index = 1, #sourcePath do
    local character = sourcePath:sub(index, index)
    if character == '/' or character == string.char(92) then separator = index end
end
local testsDirectory = separator > 0 and sourcePath:sub(1, separator) or './tests/'
local projectRoot = testsDirectory .. '../'
local mainPath = projectRoot .. 'VotVOptimizer/Scripts/main.lua'

local globalNames = {
    'ExecuteInGameThread', 'LoopAsync', 'RegisterKeyBind', 'Key', 'FindFirstOf',
    'FindAllOf', 'IsValid', 'StaticFindObject', '__VOTV_OPTIMIZER_V1', 'print',
}
local previous = {}
for _, name in ipairs(globalNames) do previous[name] = rawget(_G, name) end

local inGameThread = false
local gameThreadDispatches, engineQueries = 0, 0
local pendingGameThreadCallback
local loopCallback, loopInterval
local bindings = {}

_G.Key = { F4 = 'F4', F5 = 'F5', F6 = 'F6', F7 = 'F7', F8 = 'F8', F9 = 'F9', F10 = 'F10', F11 = 'F11', F12 = 'F12', Insert = 'Insert', Home = 'Home' }
_G.RegisterKeyBind = function(key, callback) bindings[key] = callback end
_G.LoopAsync = function(interval, callback) loopInterval, loopCallback = interval, callback end
_G.ExecuteInGameThread = function(callback)
    assert(not inGameThread, 'poll callback should enqueue game-thread work')
    gameThreadDispatches = gameThreadDispatches + 1
    pendingGameThreadCallback = callback
end
_G.FindFirstOf = function(className)
    assert(inGameThread, 'UE4SS object lookup must run inside ExecuteInGameThread')
    engineQueries = engineQueries + 1
    assert(className == 'Engine')
    return nil
end
_G.FindAllOf = function()
    assert(inGameThread, 'UE4SS global scans must run inside ExecuteInGameThread')
    return {}
end
_G.IsValid = function()
    assert(inGameThread, 'UObject validity checks must run inside ExecuteInGameThread')
    return false
end
_G.StaticFindObject = function()
    assert(inGameThread, 'object resolution must run inside ExecuteInGameThread')
    return nil
end
_G.print = function() end

dofile(mainPath)
assert(loopCallback and loopInterval == 8, 'main registers the configured async scheduler')
assert(bindings.F10 and bindings.F4 and bindings.F7, 'configured non-conflicting hotkeys register')
assert(not bindings.F5 and not bindings.F6 and not bindings.F8 and not bindings.F9
    and not bindings.F11 and not bindings.F12 and not bindings.Insert and not bindings.Home, 'reserved game and mod keys are not bound')
bindings.F10()
bindings.F4()
bindings.F7()
assert(#_G.__VOTV_OPTIMIZER_V1.runtime.requests == 3, 'key callbacks only enqueue bounded actions')
assert(gameThreadDispatches == 0 and engineQueries == 0, 'key callbacks do not touch UE4SS APIs')

while #_G.__VOTV_OPTIMIZER_V1.runtime.requests > 0 do
    loopCallback()
    assert(pendingGameThreadCallback, 'poll dispatches runtime work to the game thread')
    local callback = pendingGameThreadCallback
    pendingGameThreadCallback = nil
    inGameThread = true
    callback()
    inGameThread = false
end
assert(gameThreadDispatches == 3 and engineQueries > 0)

_G.__VOTV_OPTIMIZER_V1.active = false
_G.__VOTV_OPTIMIZER_V1 = nil
local validConfig = package.loaded.config
local invalidConfig = {}
for name, value in pairs(validConfig) do invalidConfig[name] = value end
invalidConfig.hotkeys = { optimizerToggle = 'F5', snapshot = 'F4', telemetryToggle = 'F7' }
package.loaded.config = invalidConfig
local registeredBeforeInvalidConfig = 0
for _ in pairs(bindings) do registeredBeforeInvalidConfig = registeredBeforeInvalidConfig + 1 end
dofile(mainPath)
local registeredAfterInvalidConfig = 0
for _ in pairs(bindings) do registeredAfterInvalidConfig = registeredAfterInvalidConfig + 1 end
assert(_G.__VOTV_OPTIMIZER_V1 == nil and registeredAfterInvalidConfig == registeredBeforeInvalidConfig,
    'native save-key configuration fails closed before registering any hotkey')
invalidConfig.hotkeys = { optimizerToggle = 'F10', snapshot = 'F11', telemetryToggle = 'F7' }
dofile(mainPath)
assert(_G.__VOTV_OPTIMIZER_V1 == nil, 'fullscreen F11 is reserved after remapping snapshots')
package.loaded.config = validConfig
for _, name in ipairs(globalNames) do rawset(_G, name, previous[name]) end
print('PASS test_main')
