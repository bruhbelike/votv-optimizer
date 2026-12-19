local SceneAudit = require('scene_audit')
local M = {}

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

local unpackArgs = table.unpack or unpack

-- UE4SS reflected UFunctions are callable userdata, not Lua functions. Invoke
-- inside pcall without assuming their metatable is visible to Lua.
local function invoke(object, name, ...)
    local memberOk, method = pcall(function() return object[name] end)
    if not memberOk then return nil, 'method_lookup_failed' end
    if method == nil then return nil, 'method_unavailable' end
    local kind = type(method)
    if kind ~= 'function' and kind ~= 'userdata' and kind ~= 'table' then
        return nil, 'method_not_callable'
    end
    local args = { n = select('#', ...), ... }
    local ok, result = pcall(function() return method(object, unpackArgs(args, 1, args.n)) end)
    if not ok then return nil, 'method_call_failed' end
    return result, 'ok'
end

function M.new(env, config, allowOfflineIsValidFallback)
    local self = { env = env, config = config, engine = nil, consoleLibrary = nil,
        isValidMethodObserved = false, isValidMethodFailures = 0,
        allowOfflineIsValidFallback = allowOfflineIsValidFallback == true }

    function self:isValid(object)
        if object == nil then return false end
        local valid, status = invoke(object, 'IsValid')
        if status == 'ok' then
            self.isValidMethodObserved = true
            return valid == true
        elseif status ~= 'method_unavailable' then
            self.isValidMethodFailures = self.isValidMethodFailures + 1
        end
        -- UE4SS 3.0.1 exposes UObject:IsValid(); global IsValid is only kept for offline fixtures.
        if self.allowOfflineIsValidFallback and type(env.IsValid) == 'function' then
            local ok, valid = pcall(env.IsValid, object)
            return ok and valid == true
        end
        return false
    end

    function self:read(object, name)
        if not self:isValid(object) then return nil end
        local ok, value = pcall(function() return object[name] end)
        if ok and type(value) ~= 'function' then
            return value
        end
        return nil
    end

    function self:readStruct(struct, name)
        if struct == nil then return nil end
        local ok, value = pcall(function() return struct[name] end)
        if ok and type(value) ~= 'function' then return value end
        return nil
    end

    function self:call(object, name, ...)
        if not self:isValid(object) then return nil, 'invalid_object' end
        return invoke(object, name, ...)
    end

    local function findFirst(className)
        if type(env.FindFirstOf) ~= 'function' then return nil end
        local ok, object = pcall(env.FindFirstOf, className)
        if ok and self:isValid(object) then return object end
        return nil
    end

    local function address(object)
        local value = self:call(object, 'GetAddress')
        if value == nil then return nil end
        return tostring(value)
    end

    local function fullName(object)
        local value = self:call(object, 'GetFullName')
        if type(value) == 'string' then return value end
        return nil
    end

    local function identity(object)
        local value = address(object)
        if value then return value end
        return nil
    end

    local function readField(object, name)
        return self:read(object, name)
    end

    local function callMethod(object, name, ...)
        return self:call(object, name, ...)
    end

    function self:sameWorld(object, world)
        if not self:isValid(object) or not self:isValid(world) then return false, 'invalid_object' end
        local objectWorld, callStatus = self:call(object, 'GetWorld')
        if not self:isValid(objectWorld) then return nil, 'world_unavailable_' .. callStatus end
        local objectWorldId, expectedWorldId = identity(objectWorld), identity(world)
        if not objectWorldId or not expectedWorldId then return nil, 'world_identity_unavailable' end
        return objectWorldId == expectedWorldId, 'address_match'
    end

    function self:findAllOf(className)
        if type(env.FindAllOf) ~= 'function' then return nil, 'find_all_unavailable' end
        local ok, objects = pcall(env.FindAllOf, className)
        if not ok or objects == nil then return nil, 'find_all_failed' end
        local lengthOk = pcall(function() return #objects end)
        if not lengthOk then return nil, 'find_all_failed' end
        return objects, 'ok'
    end

    function self:discover()
        if type(env.FindFirstOf) ~= 'function' then
            return { status = 'unsupported', reason = 'required_ue4ss_lookup_unavailable' }
        end
        local engine = findFirst('Engine')
        if not engine then return { status = 'waiting_engine', reason = 'engine_unavailable' } end
        self.engine = engine
        local viewport = readField(engine, 'GameViewport')
        local instance = readField(viewport, 'GameInstance')
        local localPlayers = readField(instance, 'LocalPlayers')
        if localPlayers == nil then
            return { status = 'waiting_local_player', reason = 'local_players_unavailable' }
        end
        local ok, localPlayer = pcall(function() return localPlayers[1] end)
        if not ok or not self:isValid(localPlayer) then
            return { status = 'waiting_local_player', reason = 'first_local_player_unavailable' }
        end
        local controller = readField(localPlayer, 'PlayerController')
        if not self:isValid(controller) then
            return { status = 'waiting_local_player', reason = 'controller_unavailable' }
        end
        local isLocal, localStatus = callMethod(controller, 'IsLocalPlayerController')
        if localStatus ~= 'ok' then
            return { status = 'unsupported', reason = 'controller_local_check_' .. localStatus }
        end
        if isLocal ~= true then
            return { status = 'unsupported',
                reason = isLocal == false and 'controller_not_local' or 'controller_local_check_invalid_result' }
        end
        local controllerPlayer = readField(controller, 'Player')
        if not self:isValid(controllerPlayer) then
            return { status = 'waiting_local_player', reason = 'controller_player_unavailable' }
        end
        local localPlayerId, controllerPlayerId = identity(localPlayer), identity(controllerPlayer)
        if not localPlayerId or not controllerPlayerId then
            return { status = 'unsupported', reason = 'local_player_identity_unavailable' }
        end
        if localPlayerId ~= controllerPlayerId then
            return { status = 'waiting_local_player', reason = 'controller_local_player_mismatch' }
        end
        local pawn = readField(controller, 'Pawn')
        if not self:isValid(pawn) then return { status = 'waiting_local_player', reason = 'pawn_unavailable' } end
        local pawnController = readField(pawn, 'Controller')
        if not self:isValid(pawnController) then
            return { status = 'waiting_local_player', reason = 'pawn_controller_unavailable' }
        end
        local controllerId, pawnControllerId = identity(controller), identity(pawnController)
        if not controllerId or not pawnControllerId then
            return { status = 'unsupported', reason = 'controller_identity_unavailable' }
        end
        if controllerId ~= pawnControllerId then
            return { status = 'waiting_local_player', reason = 'pawn_controller_mismatch' }
        end

        local world, worldCallStatus = callMethod(controller, 'GetWorld')
        local controllerWorld, instanceWorldCallStatus = world, 'not_needed'
        if not self:isValid(controllerWorld) then
            controllerWorld, instanceWorldCallStatus = callMethod(instance, 'GetWorld')
        end
        if not self:isValid(controllerWorld) then
            return { status = 'waiting_world', reason = 'world_unavailable',
                controllerWorldCallStatus = worldCallStatus, instanceWorldCallStatus = instanceWorldCallStatus }
        end
        local pawnWorld, pawnWorldCallStatus = callMethod(pawn, 'GetWorld')
        if not self:isValid(pawnWorld) then
            return { status = 'waiting_world', reason = 'pawn_world_unavailable',
                pawnWorldCallStatus = pawnWorldCallStatus }
        end
        local worldId, controllerWorldId = identity(controllerWorld), identity(world)
        local pawnWorldId = identity(pawnWorld)
        if not worldId or not pawnWorldId or pawnWorldId ~= worldId
            or (controllerWorldId and controllerWorldId ~= worldId) then
            return { status = 'waiting_world', reason = 'world_mismatch' }
        end

        local worldName = fullName(controllerWorld)
        if not worldName then
            return { status = 'waiting_world', reason = 'world_name_unavailable' }
        end
        local worldPath = worldName:match('(/[^%s]+)') or worldName
        for segment in worldPath:gmatch('[^/%.]+') do
            local loweredSegment = segment:lower()
            for _, token in ipairs({ 'menu', 'preload', 'entry' }) do
                if loweredSegment:find(token, 1, true) then
                    return { status = 'menu', reason = 'excluded_world' }
                end
            end
        end
        local pawnClass = callMethod(pawn, 'GetClass')
        local className = fullName(pawnClass) or ''
        local classLeaf = className:match('%.([^%.%s]+)$') or className:match('([^/%s]+)$') or ''
        if classLeaf:lower() ~= 'mainplayer_c' then
            return { status = 'unsupported', reason = 'unexpected_pawn_class', pawnClass = className }
        end
        local pawnId = identity(pawn)
        if not controllerId or not pawnId then return { status = 'unsupported', reason = 'session_identity_unavailable' } end
        return {
            status = 'ready',
            reason = 'local_possession_verified',
            world = controllerWorld,
            worldName = worldName,
            identityKey = table.concat({ worldId, controllerId, pawnId }, '|'),
            controller = controller,
            pawn = pawn,
        }
    end

    function self:sceneSnapshot(world)
        return SceneAudit.run(self, world, config)
    end

    local function consoleLibrary()
        if type(env.StaticFindObject) ~= 'function' then return nil, 'static_find_unavailable' end
        if not self:isValid(self.consoleLibrary) then
            local ok, library = pcall(env.StaticFindObject, '/Script/Engine.Default__KismetSystemLibrary')
            if not ok then return nil, 'kismet_library_lookup_failed' end
            if not self:isValid(library) then return nil, 'kismet_library_unavailable' end
            self.consoleLibrary = library
        end
        return self.consoleLibrary, 'ok'
    end

    function self:executeConsoleCommand(world, command)
        if not self:isValid(world) or type(command) ~= 'string' then return false, 'invalid_world_or_command' end
        local library, libraryStatus = consoleLibrary()
        if not library then return false, libraryStatus end
        local _, callStatus = self:call(library, 'ExecuteConsoleCommand', world, command, nil)
        if callStatus ~= 'ok' then return false, 'console_command_' .. callStatus end
        return true, 'command_dispatched_not_value_verified'
    end

    function self:readConsoleVariable(name, integer)
        if type(name) ~= 'string' or not name:match('^[%w_%.]+$') or type(integer) ~= 'boolean' then
            return nil, 'invalid_cvar_request'
        end
        local library, libraryStatus = consoleLibrary()
        if not library then return nil, libraryStatus end
        local getter = integer and 'GetConsoleVariableIntValue' or 'GetConsoleVariableFloatValue'
        local value, callStatus = self:call(library, getter, name)
        if callStatus ~= 'ok' then return nil, 'cvar_getter_' .. callStatus end
        if not finite(value) then return nil, 'cvar_value_not_finite' end
        if integer and value ~= math.floor(value) then return nil, 'cvar_value_not_integer' end
        -- Kismet can return zero for a missing CVar; a value is not existence proof.
        return value, 'value_read_not_existence_verified'
    end

    function self:capabilities()
        return {
            -- The UObject method probe is the runtime path; report the adapter capability
            -- before discovery as well, while exposing whether a live method call succeeded.
            isValid = true,
            isValidMethod = true,
            isValidMethodObserved = self.isValidMethodObserved,
            isValidMethodFailures = self.isValidMethodFailures,
            isValidFallback = self.allowOfflineIsValidFallback and type(env.IsValid) == 'function' or false,
            findFirstOf = type(env.FindFirstOf) == 'function',
            findAllOf = type(env.FindAllOf) == 'function',
            staticFindObject = type(env.StaticFindObject) == 'function',
            gameThreadDispatcher = type(env.ExecuteInGameThread) == 'function',
            consoleWritesRuntimeVerified = false,
            engineFrameDelta = false,
            pollCadence = 'lua_os_clock_only',
            gpuTiming = false,
            actorCosts = false,
        }
    end

    return self
end

return M
