local root, scenario, output = assert(arg[0]):match('^(.*[\\/])') or './tests/', arg[1], arg[2]
root = root .. '../VotVOptimizer/Scripts/'
package.path = root .. '?.lua;' .. package.path
local config = require('config')
local function clone(source)
    local result = {}
    for key, value in pairs(source) do result[key] = type(value) == 'table' and clone(value) or value end
    return result
end
config = clone(config); config.allowCVarWrites, config.baselineConfirmed = true, true
package.loaded.config = config
local previous = {}; for _, key in ipairs({'Key','RegisterKeyBind','LoopAsync','ExecuteInGameThread','FindFirstOf','FindAllOf','StaticFindObject','print'}) do previous[key] = _G[key] end
local emitted, bindings, state, commands = {}, {}, clone(config.baselineCvars), 0
local longRestoreLines, longPrintCount
local now, ready, worldId, failures = 0, false, 'world-a', {}
local inThread, callback = false, nil
os.clock = function() return now end
local function obj(fields, methods)
    return setmetatable(fields or {}, {__index=function(_, key) if key == 'IsValid' then return function() return true end end; return methods and methods[key] end})
end
local world = obj({}, {GetAddress=function() return worldId end, GetFullName=function() return 'World /Game/untitled_1.Untitled_1' end})
local cls = obj({}, {GetFullName=function() return 'BlueprintGeneratedClass /Game/main/mainPlayer.mainPlayer_C' end})
local pawn = obj({Controller=nil}, {GetAddress=function() return 'pawn' end,GetWorld=function() return world end,GetClass=function() return cls end})
local controller = obj({Pawn=pawn,Player=nil}, {GetAddress=function() return 'controller' end,GetWorld=function() return world end,IsLocalPlayerController=function() return true end})
local player = obj({PlayerController=controller}, {GetAddress=function() return 'player' end}); controller.Player=pawn.Controller and nil or player; pawn.Controller=controller
local engine = obj({GameViewport=obj({GameInstance=obj({LocalPlayers={player}})})})
local function getter(_, name) return state[name] end
local console = obj({}, {GetConsoleVariableIntValue=getter,GetConsoleVariableFloatValue=getter,ExecuteConsoleCommand=function(_, w, command)
    commands=commands+1; local name,value=command:match('^(%S+)%s+(.+)$'); value=tonumber(value)
    local failureKey=name..' '..tostring(value)
    if (failures[failureKey] or 0)>0 then failures[failureKey]=failures[failureKey]-1; error('simulated mock command failure') end
    if scenario == 'noop' then return end
    state[name]=value
end})
_G.Key={F4='F4',F7='F7',F10='F10'}; _G.RegisterKeyBind=function(k,fn) bindings[k]=fn end
_G.LoopAsync=function(_,fn) _G.pollLoop=fn end; _G.ExecuteInGameThread=function(fn) callback=fn end
_G.FindFirstOf=function() return ready and engine or nil end; _G.FindAllOf=function() return {} end
_G.StaticFindObject=function() return console end; _G.print=function(line) emitted[#emitted+1]=line end
dofile(root..'main.lua')
local function poll(t)
    now=t; pollLoop(); assert(callback); local fn=callback; callback=nil; inThread=true; fn(); inThread=false
end
local function press(key,t) bindings[key](); poll(t) end
poll(0); ready=true; poll(1)
if scenario == 'diagnostic' then press('F4',1.1)
elseif scenario == 'cycle' or scenario == 'noop' or scenario == 'preflight' then
    if scenario=='noop' then scenario='noop' elseif scenario=='preflight' then state['r.BloomQuality']=99 end
    press('F10',1.1); if scenario=='cycle' then press('F10',1.2) end
elseif scenario == 'partial_retry' then
    failures['r.DepthOfFieldQuality 0']=1; failures['r.AmbientOcclusionLevels -1']=1; press('F10',1.1); press('F10',1.2)
elseif scenario == 'auto_retry' then
    press('F10',1.1); failures['r.AmbientOcclusionLevels 2']=1; failures['r.AmbientOcclusionLevels -1']=1; poll(31.2)
    bindings.F10(); poll(31.21)
elseif scenario == 'world_rollback' then
    press('F10',1.1); worldId='world-b'; failures['r.AmbientOcclusionLevels 2']=1
    poll(2.2) -- allow reapply failure, baseline rollback succeeds
    press('F4',2.3)
elseif scenario == 'long_missing_world' then
    press('F10',1.1); failures['r.AmbientOcclusionLevels -1']=1; press('F10',1.2)
    ready=false; poll(2); local sent=#emitted
    for i=1,5000 do poll(2+i*.008) end
    local restoreLines=0; for i=sent+1,#emitted do if emitted[i]:find('restore_waiting_for_world',1,true) then restoreLines=restoreLines+1 end end
    ready=true; longPrintCount=#emitted; press('F4',50); longPrintCount=#emitted-longPrintCount; longRestoreLines=restoreLines
end
local f=assert(io.open(output,'wb')); for _,line in ipairs(emitted) do f:write(line) end; f:close()
local token=_G.__VOTV_OPTIMIZER_V1; local allBaseline=true
for name,value in pairs(config.baselineCvars) do if name~='r.VolumetricFog' and state[name]~=value then allBaseline=false end end
local summary=string.format('{"commands":%d,"records":%d,"enabled":%s,"pending":%s,"status":"%s","fog":%s,"baseline":%s,"restoreWaitLines":%d,"f4PrintedRecords":%d}',commands,#emitted,tostring(token.runtime.optimizer:snapshot().enabled),tostring(token.runtime.optimizer:snapshot().pendingRestore),token.runtime.optimizer:snapshot().lastStatus,tostring(state['r.VolumetricFog']==0),tostring(allBaseline),longRestoreLines or 0,longPrintCount or -1)
local truth=assert(io.open(output..'.truth','wb')); truth:write(summary); truth:close()
token.active=false; for key,value in pairs(previous) do _G[key]=value end
