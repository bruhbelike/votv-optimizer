local Audit = require('scene_audit')
local world = { id = 'current' }
local function obj(worldId, props)
    local value = props or {}
    value.valid = true
    value.worldId = worldId
    return value
end

local point = obj('current', { CastShadows = true, bVisible = true, bIsActive = true })
local pointNoShadow = obj('current', { CastShadows = false, bVisible = false, bIsActive = false })
local pointOtherWorld = obj('other', { CastShadows = true })
local fogComponent = obj('current', { bEnableVolumetricFog = true })
local fog = obj('current', { Component = fogComponent })
local inactiveParticle = obj('current', { bIsActive = false })
local activeParticle = obj('current', { bIsActive = true })
local actorA = obj('current', { IsActorTickEnabled = true, PrimaryActorTick = { TickInterval = 0 } })
local actorB = obj('current', { IsActorTickEnabled = true, PrimaryActorTick = { TickInterval = 0.1 } })
local actorC = obj('current', { IsActorTickEnabled = false, PrimaryActorTick = { TickInterval = 0.1 } })

local classes = {
    PointLightComponent = { point, pointNoShadow, pointOtherWorld, { valid = false } },
    ExponentialHeightFog = { fog },
    ExponentialHeightFogComponent = { fogComponent },
    ParticleSystemComponent = { activeParticle, inactiveParticle },
    Actor = { actorA, actorB, actorC },
}
local queries = {}
local adapter = {}
function adapter:findAllOf(className) queries[className] = true; return classes[className] or {}, 'ok' end
function adapter:isValid(value) return type(value) == 'table' and value.valid == true end
function adapter:sameWorld(value, expected) return value.worldId == expected.id, 'mock' end
function adapter:read(value, key) return value[key] end
function adapter:readStruct(value, key) return value[key] end
function adapter:call(value, key) return value[key] end

local result = Audit.run(adapter, world, { maxAuditObjects = 8, maxAuditActors = 2, includeActorTickAudit = true })
assert(result.scope == 'manual_snapshot', 'scope does not depend on the configured snapshot key')
assert(result.lights.point.inWorld == 2)
assert(result.lights.point.castShadows.enabled == 1)
assert(result.lights.point.castShadows.observed == 2)
assert(result.lights.point.active.enabled == 1)
assert(result.exponentialHeightFog.volumetricFog.enabled == 1)
assert(result.exponentialHeightFogComponent.volumetricFog.enabled == 1)
assert(result.particles[1].active.enabled == 1)
assert(result.tickActors.candidates == 3 and result.tickActors.inspected == 2 and result.tickActors.truncated)
assert(result.tickActors.tickEnabled == 2 and result.tickActors.unthrottledOrUnder33ms == 1)
assert(result.gpuCostAttribution == 'unavailable_from_ue4ss_lua_probe')
queries = {}
local withoutActorQuery = Audit.run(adapter, world, { maxAuditObjects = 8, maxAuditActors = 2 })
assert(withoutActorQuery.tickActors.queryStatus == 'deferred_global_actor_scan_disabled')
assert(withoutActorQuery.tickActors.tickEnabled == nil, 'disabled scan does not report an unmeasured zero')
assert(not queries.Actor, 'the global Actor array is not requested by default')
print('PASS test_scene_audit')
