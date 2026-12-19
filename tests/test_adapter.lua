local Adapter = require('adapter')

local function object(fields, methods)
    local value = fields or {}
    value.valid = true
    local objectMethods = {}
    for name, method in pairs(methods or {}) do objectMethods[name] = method end
    if objectMethods.IsValid == nil then
        objectMethods.IsValid = function(self) return self.valid == true end
    end
    return setmetatable(value, { __index = objectMethods })
end

local function callable(method)
    return setmetatable({}, {
        __metatable = 'hidden callable fixture',
        __call = function(_, ...) return method(...) end,
    })
end

-- Exercise actual Lua userdata, including an inaccessible public metatable,
-- rather than relying only on a table standing in for UE4SS UFunction.
local function withCallableUserdata(method, check)
    local handle = assert(io.tmpfile())
    local original = debug.getmetatable(handle)
    local metadata = {}
    for key, value in pairs(original) do metadata[key] = value end
    metadata.__metatable = 'hidden userdata fixture'
    metadata.__call = function(_, ...) return method(...) end
    debug.setmetatable(handle, metadata)
    local ok, failure = pcall(check, handle)
    debug.setmetatable(handle, original)
    handle:close()
    assert(ok, failure)
end

local world = object({}, {
    GetAddress = function() return 'world-address' end,
    GetFullName = function() return 'World /Game/maps/untitled_1.Untitled_1' end,
})
local pawnClass = object({}, { GetFullName = function() return 'BlueprintGeneratedClass /Game/main/mainPlayer.mainPlayer_C' end })
local pawn = object({}, {
    GetAddress = function() return 'pawn-address' end,
    GetWorld = function() return world end,
    GetClass = function() return pawnClass end,
})
local controller = object({ Pawn = pawn }, {
    GetAddress = function() return 'controller-address' end,
    GetWorld = function() return world end,
    IsLocalPlayerController = function() return true end,
})
local localPlayer = object({ PlayerController = controller }, { GetAddress = function() return 'local-player-address' end })
controller.Player = localPlayer
pawn.Controller = controller
local gameInstance = object({ LocalPlayers = { localPlayer } }, { GetWorld = function() return world end })
local viewport = object({ GameInstance = gameInstance })
local engine = object({ GameViewport = viewport })
local consoleCalls = {}
local console = object({}, {
    ExecuteConsoleCommand = function(_, callWorld, command, player)
        consoleCalls[#consoleCalls + 1] = { callWorld, command, player }
    end,
    GetConsoleVariableIntValue = function(_, name)
        assert(name == 'r.VolumetricFog')
        return 0
    end,
    GetConsoleVariableFloatValue = function(_, name)
        assert(name == 'r.Shadow.DistanceScale')
        return 0.7
    end,
})
local env = {
    IsValid = function(value) return type(value) == 'table' and value.valid == true end,
    FindFirstOf = function(className) if className == 'Engine' then return engine end end,
    FindAllOf = function() return {} end,
    StaticFindObject = function(path)
        if path == '/Script/Engine.Default__KismetSystemLibrary' then return console end
    end,
}
local adapter = Adapter.new(env, { maxAuditObjects = 5, maxAuditActors = 2 })
local result = adapter:discover()
assert(result.status == 'ready' and result.reason == 'local_possession_verified')
assert(result.identityKey == 'world-address|controller-address|pawn-address')
local methodOnlyEnv = {}
for name, value in pairs(env) do if name ~= 'IsValid' then methodOnlyEnv[name] = value end end
local methodOnlyAdapter = Adapter.new(methodOnlyEnv, { maxAuditObjects = 5, maxAuditActors = 2 })
local methodOnlyResult = methodOnlyAdapter:discover()
assert(methodOnlyResult.status == 'ready', 'UObject:IsValid supports discovery without global IsValid')
local methodCapabilities = methodOnlyAdapter:capabilities()
assert(methodCapabilities.isValid and methodCapabilities.isValidMethod
    and methodCapabilities.isValidMethodObserved and not methodCapabilities.isValidFallback)
local invalidMethodObject = setmetatable({ valid = true }, { __index = { IsValid = function() return false end } })
assert(not adapter:isValid(invalidMethodObject), 'a false UObject:IsValid result is authoritative')
local raisingMethodObject = setmetatable({ valid = true }, { __index = { IsValid = function() error('fixture failure') end } })
assert(not adapter:isValid(raisingMethodObject), 'runtime adapter does not rely on the global validity helper')
assert(not adapter:isValid({ valid = true }), 'global IsValid is not a runtime validation path')
local offlineFallbackAdapter = Adapter.new(env, { maxAuditObjects = 5, maxAuditActors = 2 }, true)
assert(offlineFallbackAdapter:isValid(raisingMethodObject), 'offline fallback is protected when enabled by the test')
assert(offlineFallbackAdapter:isValid({ valid = true }), 'offline global IsValid validates fixture objects without a method')
assert(adapter.sampledWorldDelta == nil, 'engine timing API is removed in the native crash hotfix')
assert(adapter:capabilities().engineFrameDelta == false
    and adapter:capabilities().pollCadence == 'lua_os_clock_only')
assert(adapter:readStruct({ TickInterval = 0.05 }, 'TickInterval') == 0.05)

local sent, status = adapter:executeConsoleCommand(world, 'r.VolumetricFog 0')
assert(sent and status == 'command_dispatched_not_value_verified')
assert(#consoleCalls == 1 and consoleCalls[1][1] == world)
local intValue, intStatus = adapter:readConsoleVariable('r.VolumetricFog', true)
assert(intValue == 0 and intStatus == 'value_read_not_existence_verified',
    'zero readback is valid data without proving CVar existence')
local floatValue = adapter:readConsoleVariable('r.Shadow.DistanceScale', false)
assert(floatValue == 0.7 and #consoleCalls == 1, 'CVar getters never dispatch commands')

local probeObject = object({}, {
    Good = callable(function(owner, first, last)
        assert(owner.valid and first == 'argument' and last == nil)
        return true
    end),
    Explodes = callable(function() error('fixture call failure') end),
    NonCallable = false,
    NonCallableTable = {},
})
local called, calledStatus = adapter:call(probeObject, 'Good', 'argument', nil)
assert(called == true and calledStatus == 'ok', 'callable table with hidden metatable is invoked')
local unavailable, unavailableStatus = adapter:call(probeObject, 'Missing')
assert(unavailable == nil and unavailableStatus == 'method_unavailable')
local failed, failedStatus = adapter:call(probeObject, 'Explodes')
assert(failed == nil and failedStatus == 'method_call_failed')
local nonCallable, nonCallableStatus = adapter:call(probeObject, 'NonCallable')
assert(nonCallable == nil and nonCallableStatus == 'method_not_callable')
local _, tableFailure = adapter:call(probeObject, 'NonCallableTable')
assert(tableFailure == 'method_call_failed', 'noncallable tables fail in protected invocation')
local lookupFailureObject = setmetatable({}, { __index = function(_, name)
    if name == 'IsValid' then return function() return true end end
    error('fixture lookup failure')
end })
local _, lookupStatus = adapter:call(lookupFailureObject, 'Missing')
assert(lookupStatus == 'method_lookup_failed')
assert(adapter:isValid(object({}, { IsValid = callable(function() return true end) })),
    'IsValid supports callable members')
assert(not adapter:isValid(object({}, { IsValid = callable(function() return false end) })),
    'callable false IsValid remains authoritative')

withCallableUserdata(function(owner, name)
    assert(owner == console and name == 'r.VolumetricFog')
    return 0
end, function(method)
    assert(type(method) == 'userdata' and type(getmetatable(method)) == 'string')
    console.GetConsoleVariableIntValue = method
    local value, getterStatus = adapter:readConsoleVariable('r.VolumetricFog', true)
    assert(value == 0 and getterStatus == 'value_read_not_existence_verified')
end)
console.GetConsoleVariableIntValue = function() return 0 end
withCallableUserdata(function(owner, callWorld, command, player)
    assert(owner == console and callWorld == world and command == 'r.VolumetricFog 0' and player == nil)
end, function(method)
    console.ExecuteConsoleCommand = method
    assert(adapter:executeConsoleCommand(world, 'r.VolumetricFog 0'))
end)
console.ExecuteConsoleCommand = function() end
withCallableUserdata(function(owner) return owner.valid end, function(method)
    assert(adapter:isValid(object({}, { IsValid = method })), 'IsValid supports actual callable userdata')
end)
withCallableUserdata(function(owner) assert(owner == controller); return true end, function(method)
    controller.IsLocalPlayerController = method
    assert(adapter:discover().status == 'ready', 'discovery invokes actual callable UFunction-shaped userdata')
end)
controller.IsLocalPlayerController = callable(function() return true end)
assert(adapter:discover().status == 'ready', 'discovery supports callable table local check')
controller.IsLocalPlayerController = function() return false end
assert(adapter:discover().reason == 'controller_not_local', 'false locality cannot pass')
controller.IsLocalPlayerController = function() return 1 end
assert(adapter:discover().reason == 'controller_local_check_invalid_result', 'locality must be strict boolean true')
controller.IsLocalPlayerController = false
assert(adapter:discover().reason == 'controller_local_check_method_not_callable')
controller.IsLocalPlayerController = {}
assert(adapter:discover().reason == 'controller_local_check_method_call_failed')
controller.IsLocalPlayerController = function() error('fixture local check failure') end
assert(adapter:discover().reason == 'controller_local_check_method_call_failed')
controller.IsLocalPlayerController = function() return true end

controller.Player = false
assert(adapter:discover().reason == 'controller_player_unavailable')
controller.Player = object({}, { GetAddress = function() return 'other-local-player' end })
assert(adapter:discover().reason == 'controller_local_player_mismatch')
controller.Player = object({})
assert(adapter:discover().reason == 'local_player_identity_unavailable')
controller.Player = localPlayer
pawn.Controller = false
assert(adapter:discover().reason == 'pawn_controller_unavailable')
pawn.Controller = object({}, { GetAddress = function() return 'other-controller' end })
assert(adapter:discover().reason == 'pawn_controller_mismatch')
pawn.Controller = object({})
assert(adapter:discover().reason == 'controller_identity_unavailable')
pawn.Controller = controller

controller.GetWorld = false
gameInstance.GetWorld = false
local noWorld = adapter:discover()
assert(noWorld.reason == 'world_unavailable' and noWorld.controllerWorldCallStatus == 'method_not_callable'
    and noWorld.instanceWorldCallStatus == 'method_not_callable', 'world lookup failure retains precise call statuses')
controller.GetWorld = function() return world end
gameInstance.GetWorld = function() return world end
pawn.GetWorld = false
local noPawnWorld = adapter:discover()
assert(noPawnWorld.reason == 'pawn_world_unavailable' and noPawnWorld.pawnWorldCallStatus == 'method_not_callable')
pawn.GetWorld = function() return world end
local otherWorld = object({}, { GetAddress = function() return 'other-world' end })
pawn.GetWorld = function() return otherWorld end
assert(adapter:discover().reason == 'world_mismatch', 'reciprocal ownership does not satisfy world gates')
pawn.GetWorld = function() return world end

console.GetConsoleVariableIntValue = callable(function() return 0 end)
assert(adapter:readConsoleVariable('r.VolumetricFog', true) == 0, 'getters support callable tables')
console.GetConsoleVariableIntValue = function() return 0.5 end
local _, fractionalStatus = adapter:readConsoleVariable('r.VolumetricFog', true)
assert(fractionalStatus == 'cvar_value_not_integer')
console.GetConsoleVariableFloatValue = function() return 0 / 0 end
local _, nanStatus = adapter:readConsoleVariable('r.Shadow.DistanceScale', false)
assert(nanStatus == 'cvar_value_not_finite')
console.GetConsoleVariableFloatValue = function() return math.huge end
assert(select(2, adapter:readConsoleVariable('r.Shadow.DistanceScale', false)) == 'cvar_value_not_finite')
console.GetConsoleVariableFloatValue = function() return '0.7' end
assert(select(2, adapter:readConsoleVariable('r.Shadow.DistanceScale', false)) == 'cvar_value_not_finite')
console.GetConsoleVariableFloatValue = function() error('fixture getter failure') end
assert(select(2, adapter:readConsoleVariable('r.Shadow.DistanceScale', false)) == 'cvar_getter_method_call_failed')
console.GetConsoleVariableFloatValue = false
assert(select(2, adapter:readConsoleVariable('r.Shadow.DistanceScale', false)) == 'cvar_getter_method_not_callable')
assert(select(2, adapter:readConsoleVariable('r.Fog 0', true)) == 'invalid_cvar_request')
assert(select(2, adapter:readConsoleVariable('r.Fog', 'integer')) == 'invalid_cvar_request')
local missingLibraryAdapter = Adapter.new({ StaticFindObject = function() return nil end }, {})
assert(select(2, missingLibraryAdapter:readConsoleVariable('r.Fog', true)) == 'kismet_library_unavailable')
local missingLookupAdapter = Adapter.new({}, {})
assert(select(2, missingLookupAdapter:readConsoleVariable('r.Fog', true)) == 'static_find_unavailable')

world.GetFullName = function() return 'World /Game/maps/MainMenu.MainMenu' end
local menu = adapter:discover()
assert(menu.status == 'menu', 'menu worlds are excluded')
world.GetFullName = false
local unreadableWorld = adapter:discover()
assert(unreadableWorld.status == 'waiting_world' and unreadableWorld.reason == 'world_name_unavailable',
    'missing world identity does not pass the gameplay gate')
world.GetFullName = function() return 'World /Game/maps/untitled_1.Untitled_1' end
pawnClass.GetFullName = function() return 'BlueprintGeneratedClass /Game/other/NotmainPlayer_CExtra.NotmainPlayer_CExtra' end
local nearMatch = adapter:discover()
assert(nearMatch.status == 'unsupported' and nearMatch.reason == 'unexpected_pawn_class',
    'pawn class acceptance requires the exact class leaf')
print('PASS test_adapter')
