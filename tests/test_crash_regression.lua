local testPath = debug.getinfo(1, 'S').source:sub(2)
local testsDirectory = testPath:gsub(string.char(92), '/'):match('^(.+/)') or './tests/'
local scriptsDirectory = testsDirectory .. '../VotVOptimizer/Scripts/'

-- A Lua pcall can hide a thrown fixture error. Count forbidden accesses as
-- well, so the test fails even if a reintroduced native timing call is caught.
for _, name in ipairs({ 'adapter', 'main', 'runtime', 'profiler', 'config', 'cvars', 'optimizer', 'scene_audit', 'json' }) do
    local file = assert(io.open(scriptsDirectory .. name .. '.lua', 'rb'))
    local source = file:read('*a')
    file:close()
    for _, forbidden in ipairs({ 'Default__GameplayStatics', 'GetWorldDeltaSeconds',
        'DeltaTimeSeconds', 'sampledWorldDelta', 'RegisterHook', 'RegisterEngineTick', 'ProcessEvent' }) do
        assert(not source:find(forbidden, 1, true), name .. ' reintroduced native timing or a new hook: ' .. forbidden)
    end
end

local function clone(value)
    if type(value) ~= 'table' then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = clone(item) end
    return result
end

local originalConfig = package.loaded.config
local config = clone(originalConfig)
assert(not config.allowCVarWrites and not config.baselineConfirmed and not config.optimizerEnabled)
assert(config.excludedWriteCvars['r.VolumetricFog'] == true)
config.allowCVarWrites, config.baselineConfirmed = true, true
package.loaded.config = config

local names = { 'ExecuteInGameThread', 'LoopAsync', 'RegisterKeyBind', 'Key', 'FindFirstOf',
    'FindAllOf', 'StaticFindObject', 'RegisterHook', '__VOTV_OPTIMIZER_V1', 'print' }
local previous = {}
for _, name in ipairs(names) do previous[name] = rawget(_G, name) end
local clock, previousClock = 0, os.clock
os.clock = function() return clock end
local inGameThread, loop, pending = false, nil, nil
local bindings, nativeTimingAttempts, libraryLookups, commands = {}, 0, 0, 0
local state = clone(config.baselineCvars)
local ready, worldIdentity = false, 'world-a'

local function object(fields, methods)
    methods = methods or {}
    methods.IsValid = function() assert(inGameThread); return true end
    return setmetatable(fields or {}, { __index = function(_, name)
        if name == 'DeltaTimeSeconds' or name == 'GetWorldDeltaSeconds' then
            nativeTimingAttempts = nativeTimingAttempts + 1
            error('engine timing property or UFunction must never be accessed')
        end
        return methods[name]
    end })
end
local world = object({}, { GetAddress = function() return worldIdentity end,
    GetFullName = function() return 'World /Game/maps/untitled_1.Untitled_1' end })
local pawnClass = object({}, { GetFullName = function() return 'BlueprintGeneratedClass /Game/main/mainPlayer.mainPlayer_C' end })
local pawn = object({}, { GetAddress = function() return 'pawn' end, GetWorld = function() return world end,
    GetClass = function() return pawnClass end })
local controller = object({ Pawn = pawn }, { GetAddress = function() return 'controller' end,
    GetWorld = function() return world end, IsLocalPlayerController = function() return true end })
local player = object({ PlayerController = controller }, { GetAddress = function() return 'player' end })
controller.Player, pawn.Controller = player, controller
local instance = object({ LocalPlayers = { player } })
local engine = object({ GameViewport = object({ GameInstance = instance }) })
local function getCvar(_, name) assert(inGameThread); return state[name] end
local console = object({}, { GetConsoleVariableIntValue = getCvar, GetConsoleVariableFloatValue = getCvar,
    ExecuteConsoleCommand = function(_, context, command)
        assert(inGameThread and context == world)
        local name, value = command:match('^(%S+)%s+(.+)$')
        assert(name ~= 'r.VolumetricFog')
        state[name], commands = assert(tonumber(value)), commands + 1
    end })

_G.Key = { F4 = 4, F7 = 7, F10 = 10 }
_G.RegisterKeyBind = function(key, callback) bindings[key] = callback end
_G.LoopAsync = function(_, callback) loop = callback end
_G.ExecuteInGameThread = function(callback) assert(not pending); pending = callback end
_G.FindFirstOf = function(name) assert(inGameThread and name == 'Engine'); return ready and engine or nil end
_G.FindAllOf = function() assert(inGameThread); return {} end
_G.StaticFindObject = function(path)
    assert(inGameThread)
    if path ~= '/Script/Engine.Default__KismetSystemLibrary' then
        nativeTimingAttempts = nativeTimingAttempts + 1
        error('unexpected CDO lookup')
    end
    libraryLookups = libraryLookups + 1
    return console
end
_G.RegisterHook = function() nativeTimingAttempts = nativeTimingAttempts + 1; error('no new native hooks') end
_G.__VOTV_OPTIMIZER_V1 = nil
_G.print = function() end

dofile(scriptsDirectory .. 'main.lua')
local token = assert(_G.__VOTV_OPTIMIZER_V1)
local function poll(time)
    clock = time
    loop()
    local callback = assert(pending)
    pending = nil
    inGameThread = true
    callback()
    inGameThread = false
    assert(token.active, 'runtime must survive menu, ready, keys and travel')
end
poll(0)
ready = true
poll(1)
poll(1.016)
poll(1.032)
assert(token.runtime.discovery.status == 'ready' and nativeTimingAttempts == 0)
assert(libraryLookups == 0 and commands == 0, 'ready polling alone does not resolve any CDO or issue commands')
assert(token.runtime.profiler:snapshot(1.032).sampleCount == 0
    and token.runtime.profiler:snapshot(1.032).pollIntervalCount == 2)
bindings[10]()
poll(1.048)
assert(token.runtime.optimizer:snapshot().enabled and commands == 10)
bindings[4]()
poll(1.064)
bindings[7]()
poll(1.080)
bindings[10]()
poll(1.096)
assert(commands == 20 and token.runtime.optimizer:snapshot().lastStatus == 'baseline_readback_matched')
assert(state['r.AmbientOcclusionLevels'] == -1 and state['r.Shadow.CSM.MaxCascades'] == 10
    and state['r.BloomQuality'] == 4 and state['r.VolumetricFog'] == 0)
worldIdentity = 'world-b'
poll(3)
assert(token.runtime.profiler:snapshot(3).pollIntervalCount == 0, 'travel resets cadence')
assert(nativeTimingAttempts == 0, 'main ready/F4/F7/F10/travel never accesses native frame timing')
token.active = false
os.clock, package.loaded.config = previousClock, originalConfig
for _, name in ipairs(names) do rawset(_G, name, previous[name]) end
print('PASS test_crash_regression')
