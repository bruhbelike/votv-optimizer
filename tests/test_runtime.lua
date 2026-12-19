local Runtime = require('runtime')
local sourceConfig = require('config')

local function clone(value)
    if type(value) ~= 'table' then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = clone(item) end
    return result
end

local config = clone(sourceConfig)
local worldNumber = 0
local function nextWorld()
    worldNumber = worldNumber + 1
    return { wrapper = worldNumber }
end

local adapter = { discoveries = 0, cvarReads = 0, commands = 0 }
function adapter:discover()
    self.discoveries = self.discoveries + 1
    return { status = 'ready', reason = 'mock', world = nextWorld(), identityKey = 'same-world-address', worldName = 'World Test' }
end
local nativeTimingCalls = 0
local function forbiddenNativeTiming() nativeTimingCalls = nativeTimingCalls + 1; error('native timing forbidden') end
function adapter:sampledWorldDelta() return forbiddenNativeTiming() end
function adapter:sceneSnapshot() return { scope = 'mock' } end
function adapter:capabilities() return { gpuTiming = false } end
function adapter:executeConsoleCommand() self.commands = self.commands + 1; return true, 'mock' end
function adapter:readConsoleVariable() self.cvarReads = self.cvarReads + 1; return 0, 'mock' end

local events = {}
local runtime = Runtime.new(adapter, config, function(record) events[#events + 1] = record end)
runtime:start(0)
runtime:tick(0)
assert(runtime.profiler:snapshot(0).sampleCount == 0 and runtime.profiler:snapshot(0).pollIntervalCount == 0)
runtime:tick(1)
assert(runtime.profiler:snapshot(1).sampleCount == 0 and runtime.profiler:snapshot(1).pollIntervalCount == 1,
    'same UObject identity retains cadence across wrapper refresh without engine samples')
assert(adapter.discoveries == 2)
assert(adapter.cvarReads == 0, 'periodic discovery does not read CVars')
assert(events[1].runId == 'votv-optimizer-0.1.4' and events[1].schemaVersion == 2)
assert(events[1].payload.nativeTimingCalls == false and events[1].payload.frameTiming == 'disabled_native_crash_hotfix')

runtime:request('telemetry_toggle')
runtime:tick(2)
assert(runtime.telemetryEnabled)
local foundSnapshot
runtime:request('snapshot')
runtime:tick(3)
for _, event in ipairs(events) do if event.event == 'snapshot' then foundSnapshot = event end end
assert(foundSnapshot, 'F4 request produces a plain snapshot record')
assert(foundSnapshot.payload.cvarReadback.readable == 11 and adapter.cvarReads == 11)
assert(adapter.commands == 0, 'manual readback works with writes disabled')
runtime:request('snapshot')
runtime:tick(4)
assert(events[#events].event == 'snapshot_skipped' and adapter.cvarReads == 11, 'cooldown also limits readback')
adapter.discover = function() return { status = 'unsupported', reason = 'mock_controller_error',
    controllerWorldCallStatus = 'method_unavailable' } end
runtime:request('snapshot')
runtime:tick(6)
assert(events[#events].payload.cvarReadback.status == 'world_not_ready' and adapter.cvarReads == 11,
    'world loss prevents readback from being attributed to a ready session')
assert(events[#events].payload.discovery.controllerWorldCallStatus == 'method_unavailable',
    'world-loss snapshots retain precise lookup diagnostics')
runtime:tick(7)
assert(events[#events].event == 'profiler_sample' and events[#events].payload.reason == 'mock_controller_error',
    'periodic discovery failures preserve their reason')

local offConfig = clone(config)
offConfig.preset = 'off'
offConfig.optimizerEnabled = true
local commandCount = 0
local offAdapter = { executeConsoleCommand = function() commandCount = commandCount + 1; return true end }
local optimizer = require('optimizer').new(offAdapter, offConfig)
optimizer:setWorld({}, 'world', 0)
assert(not optimizer:snapshot().enabled and commandCount == 0, 'off profile never writes')

local timingEvents, timingIdentity = {}, 'timing-world'
local timingAdapter = { sampledWorldDelta = forbiddenNativeTiming,
    StaticFindObject = forbiddenNativeTiming, GetWorldDeltaSeconds = forbiddenNativeTiming }
function timingAdapter:discover() return { status = 'ready', world = {}, identityKey = timingIdentity } end
local timingRuntime = Runtime.new(timingAdapter, config, function(event) timingEvents[#timingEvents + 1] = event end)
timingRuntime:tick(0)
local firstGapCount = #timingEvents
timingRuntime:tick(1)
assert(#timingEvents == firstGapCount, 'disabled frame timing capability is reported once per world')
assert(timingEvents[#timingEvents].payload.reason == 'disabled_native_crash_hotfix')
assert(timingRuntime.timing.status == 'frame_delta_disabled' and not timingRuntime.timing.nativeTimingCalls)
assert(timingRuntime.profiler:snapshot(1).sampleCount == 0
    and timingRuntime.profiler:snapshot(1).latestWorldDeltaMs == nil)
assert(timingRuntime.profiler:snapshot(1).latestPollIntervalMs == 1000,
    'a one-second polling gap is labeled as poll cadence only')
timingRuntime:tick(1)
assert(timingRuntime.profiler:snapshot(1).latestPollIntervalMs == nil, 'repeated clock values create no fake timing')
timingIdentity = 'next-world'
timingRuntime:tick(2)
assert(timingRuntime.profiler:snapshot(2).pollIntervalCount == 0, 'world change resets cadence origin')
assert(nativeTimingCalls == 0, 'ready/travel polling never calls the removed native timing path')

local writeConfig = clone(config)
writeConfig.allowCVarWrites, writeConfig.baselineConfirmed = true, true
local flowAdapter, flowEvents = { state = clone(writeConfig.baselineCvars), commands = {} }, {}
function flowAdapter:discover() return { status = 'ready', world = {}, identityKey = 'write-flow' } end
flowAdapter.sampledWorldDelta = forbiddenNativeTiming
function flowAdapter:readConsoleVariable(name) return self.state[name] end
function flowAdapter:executeConsoleCommand(_, command)
    local name, value = command:match('^(%S+)%s+(.+)$')
    assert(name ~= 'r.VolumetricFog', 'ambiguous fog is excluded from the entire F10 flow')
    self.commands[#self.commands + 1] = command
    self.state[name] = assert(tonumber(value))
    return true
end
local flow = Runtime.new(flowAdapter, writeConfig, function(event) flowEvents[#flowEvents + 1] = event end)
flow:request('optimizer_toggle')
flow:tick(0)
local enabledEvent = flowEvents[#flowEvents]
assert(enabledEvent.event == 'optimizer_toggle' and enabledEvent.payload.report.status == 'readback_matched')
assert(enabledEvent.payload.report.changed > 0 and #flowAdapter.commands == 10, 'runtime reports actual mock before/after transitions')
flow:tick(30)
local reassertEvent = flowEvents[#flowEvents]
assert(reassertEvent.event == 'optimizer_update' and reassertEvent.payload.report.status == 'readback_matched'
    and reassertEvent.payload.report.changed == 0, 'automatic reassert readback is observable in the log')
flow:request('optimizer_toggle')
flow:tick(31)
assert(flowEvents[#flowEvents].payload.state.lastStatus == 'baseline_readback_matched')
assert(flowAdapter.state['r.AmbientOcclusionLevels'] == -1 and flowAdapter.state['r.Shadow.CSM.MaxCascades'] == 10
    and flowAdapter.state['r.BloomQuality'] == 4 and flowAdapter.state['r.VolumetricFog'] == 0,
    'runtime F10-off restores the observed baseline and leaves excluded fog untouched')
flow:request('optimizer_toggle')
flow:tick(32)
assert(flow.optimizer:snapshot().enabled)
local executeCommand, failRestoreOnce = flowAdapter.executeConsoleCommand, true
function flowAdapter:executeConsoleCommand(world, command)
    if failRestoreOnce and command == 'r.AmbientOcclusionLevels -1' then
        failRestoreOnce = false
        return false, 'mock_restore_dispatch_failed'
    end
    return executeCommand(self, world, command)
end
flow:request('optimizer_toggle')
flow:tick(33)
assert(flow.optimizer:snapshot().pendingRestore, 'failed F10-off retains baseline restore work')
flow:tick(35)
local restoreEvent = flowEvents[#flowEvents]
assert(restoreEvent.event == 'optimizer_update' and type(restoreEvent.payload.report) == 'table'
    and restoreEvent.payload.report.status == 'readback_matched',
    'automatic restore retry logs its report rather than the boolean return value')
assert(not restoreEvent.payload.state.pendingRestore
    and restoreEvent.payload.state.lastStatus == 'baseline_readback_matched'
    and flowAdapter.state['r.AmbientOcclusionLevels'] == -1, 'successful automatic retry clears restore work')
local disabledConfig = clone(writeConfig)
disabledConfig.profilerEnabled = false
local disabledEvents, beforeDisabled = {}, #flowAdapter.commands
local disabledFlow = Runtime.new(flowAdapter, disabledConfig, function(event) disabledEvents[#disabledEvents + 1] = event end)
disabledFlow:request('optimizer_toggle')
disabledFlow:tick(40)
assert(disabledEvents[#disabledEvents].payload.report.status == 'readback_matched'
    and disabledEvents[#disabledEvents].payload.report.verified == 10
    and disabledEvents[#disabledEvents].payload.report.skipped == 1)
disabledFlow:request('optimizer_toggle')
disabledFlow:tick(41)
assert(disabledEvents[#disabledEvents].payload.state.lastStatus == 'baseline_readback_matched'
    and not disabledEvents[#disabledEvents].payload.state.pendingRestore)
assert(#flowAdapter.commands == beforeDisabled + 20 and flowAdapter.state['r.AmbientOcclusionLevels'] == -1,
    'F10 on/off remains functional with profiler telemetry completely disabled')
assert(disabledFlow.profiler:snapshot(41).pollIntervalCount == 0 and nativeTimingCalls == 0)
print('PASS test_runtime')
