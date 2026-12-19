local M = {}

local function length(items)
    if type(items) ~= 'table' and type(items) ~= 'userdata' then return nil end
    local ok, value = pcall(function() return #items end)
    if ok and type(value) == 'number' then return value end
    return nil
end

local function enumerate(adapter, world, className, limit, inspect)
    local items, queryStatus = adapter:findAllOf(className)
    if items == nil or (type(items) ~= 'table' and type(items) ~= 'userdata') then
        return { className = className, queryStatus = queryStatus or 'unsupported', inspected = 0,
            candidates = nil, inWorld = nil, truncated = false, validationUnavailable = 0 }, {}
    end
    local total = length(items)
    if total == nil then
        return { className = className, queryStatus = 'array_length_unavailable', inspected = 0,
            candidates = nil, inWorld = nil, truncated = false, validationUnavailable = 0 }, {}
    end
    local count = math.min(total, limit)
    local observed, rows, validationUnavailable = 0, {}, 0
    for index = 1, count do
        local itemOk, object = pcall(function() return items[index] end)
        if itemOk and adapter:isValid(object) then
            local matches, status = adapter:sameWorld(object, world)
            if matches == true then
                observed = observed + 1
                if inspect then rows[#rows + 1] = inspect(object) end
            elseif matches == nil then
                validationUnavailable = validationUnavailable + 1
            end
        end
    end
    return {
        className = className,
        queryStatus = queryStatus or 'ok',
        candidates = total,
        inspected = count,
        inWorld = observed,
        truncated = total > count,
        validationUnavailable = validationUnavailable,
        scope = 'same_world_valid_objects_only',
    }, rows
end

local function tallyBool(rows, key)
    local total, yes, unavailable = #rows, 0, 0
    for _, row in ipairs(rows) do
        if row[key] == true then yes = yes + 1 elseif row[key] == nil then unavailable = unavailable + 1 end
    end
    return { observed = total, enabled = yes, valueUnavailable = unavailable }
end

function M.run(adapter, world, config)
    local objectLimit = config.maxAuditObjects
    local actorLimit = config.maxAuditActors
    local result = {
        scope = 'manual_snapshot',
        objectLimitPerClass = objectLimit,
        actorLimit = actorLimit,
        actorTickAuditEnabled = config.includeActorTickAudit == true,
        gpuCostAttribution = 'unavailable_from_ue4ss_lua_probe',
        entries = {},
    }
    local function collect(className, inspect, limit)
        local summary, rows = enumerate(adapter, world, className, limit or objectLimit, inspect)
        result.entries[#result.entries + 1] = summary
        return summary, rows
    end

    local function light(className)
        local summary, rows = collect(className, function(component)
            local active = adapter:read(component, 'bIsActive')
            if active == nil then active = adapter:call(component, 'IsActive') end
            return {
                castShadows = adapter:read(component, 'CastShadows'),
                visible = adapter:read(component, 'bVisible'),
                active = active,
            }
        end)
        summary.castShadows = tallyBool(rows, 'castShadows')
        summary.visible = tallyBool(rows, 'visible')
        summary.active = tallyBool(rows, 'active')
        return summary
    end

    result.lights = {
        point = light('PointLightComponent'),
        spot = light('SpotLightComponent'),
        directional = light('DirectionalLightComponent'),
    }

    local captures = {}
    for _, className in ipairs({ 'SphereReflectionCapture', 'BoxReflectionCapture', 'PlanarReflection' }) do
        local summary = collect(className, function(object)
            return { enabled = adapter:read(object, 'bEnabled') }
        end)
        captures[#captures + 1] = summary
    end
    result.reflectionCaptures = captures

    local fogActors, fogRows = collect('ExponentialHeightFog', function(actor)
        local component = adapter:read(actor, 'Component')
        return { volumetricFog = component and adapter:read(component, 'bEnableVolumetricFog') or nil }
    end)
    fogActors.volumetricFog = tallyBool(fogRows, 'volumetricFog')
    result.exponentialHeightFog = fogActors
    local fogComponents, fogComponentRows = collect('ExponentialHeightFogComponent', function(component)
        return { volumetricFog = adapter:read(component, 'bEnableVolumetricFog') }
    end)
    fogComponents.volumetricFog = tallyBool(fogComponentRows, 'volumetricFog')
    result.exponentialHeightFogComponent = fogComponents

    local particleClasses = { 'ParticleSystemComponent', 'NiagaraComponent' }
    result.particles = {}
    for _, className in ipairs(particleClasses) do
        local summary, rows = collect(className, function(component)
            local active = adapter:read(component, 'bIsActive')
            if active == nil then active = adapter:call(component, 'IsActive') end
            return { active = active }
        end)
        summary.active = tallyBool(rows, 'active')
        result.particles[#result.particles + 1] = summary
    end

    local postProcess, postProcessRows = collect('PostProcessVolume', function(volume)
        return { enabled = adapter:read(volume, 'bEnabled'), unbound = adapter:read(volume, 'bUnbound') }
    end)
    postProcess.enabled = tallyBool(postProcessRows, 'enabled')
    postProcess.unbound = tallyBool(postProcessRows, 'unbound')
    postProcess.effectSettings = 'not_enumerated'
    result.postProcessVolumes = postProcess

    local sceneCaptures, sceneCaptureRows = collect('SceneCaptureComponent2D', function(component)
        return {
            captureEveryFrame = adapter:read(component, 'bCaptureEveryFrame'),
            captureOnMovement = adapter:read(component, 'bCaptureOnMovement'),
        }
    end)
    sceneCaptures.captureEveryFrame = tallyBool(sceneCaptureRows, 'captureEveryFrame')
    sceneCaptures.captureOnMovement = tallyBool(sceneCaptureRows, 'captureOnMovement')
    result.sceneCaptures = sceneCaptures

    local actors, actorRows
    if config.includeActorTickAudit == true then
        actors, actorRows = collect('Actor', function(actor)
            local enabled = adapter:call(actor, 'IsActorTickEnabled')
            local tick = adapter:read(actor, 'PrimaryActorTick')
            local interval = tick and adapter:readStruct(tick, 'TickInterval') or nil
            return { tickEnabled = enabled, tickIntervalSeconds = interval }
        end, actorLimit)
    else
        actors = { className = 'Actor', queryStatus = 'deferred_global_actor_scan_disabled',
            inspected = 0, candidates = nil, inWorld = nil, truncated = false,
            validationUnavailable = 0 }
        actorRows = {}
    end
    if config.includeActorTickAudit == true then
        local enabledTicks, unthrottled, unknown = 0, 0, 0
        local minimumInterval
        for _, row in ipairs(actorRows) do
            if row.tickEnabled == true then
                enabledTicks = enabledTicks + 1
                if type(row.tickIntervalSeconds) == 'number' then
                    minimumInterval = minimumInterval and math.min(minimumInterval, row.tickIntervalSeconds)
                        or row.tickIntervalSeconds
                    if row.tickIntervalSeconds <= 0 or row.tickIntervalSeconds < 0.033 then unthrottled = unthrottled + 1 end
                else
                    unknown = unknown + 1
                end
            end
        end
        actors.tickEnabled = enabledTicks
        actors.unthrottledOrUnder33ms = unthrottled
        actors.tickIntervalUnavailable = unknown
        actors.minimumTickIntervalSeconds = minimumInterval
    end
    actors.cpuCostAttribution = config.includeActorTickAudit == true
        and 'tick_enabled_inventory_only_no_per_actor_timing'
        or 'not_scanned_global_actor_query_disabled'
    result.tickActors = actors

    result.optimizationPolicy = 'inventory_only_no_actor_tick_physics_or_capture_mutations'
    return result
end

return M
