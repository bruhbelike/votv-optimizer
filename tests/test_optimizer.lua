local Optimizer = require('optimizer')
local Cvars = require('cvars')
local sourceConfig = require('config')

local function clone(value)
    if type(value) ~= 'table' then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = clone(item) end
    return result
end

local function makeConfig()
    local result = clone(sourceConfig)
    result.baselineCvars['r.AmbientOcclusionLevels'] = -1
    result.excludedWriteCvars = { ['r.VolumetricFog'] = true }
    return result
end

local function enabledConfig()
    local result = makeConfig()
    result.allowCVarWrites, result.baselineConfirmed = true, true
    return result
end

local function makeAdapter(config)
    local adapter = { commands = {}, reads = {}, state = clone(config.baselineCvars), failAt = {}, noopAt = {}, wrongAt = {} }
    function adapter:executeConsoleCommand(_, command)
        self.commands[#self.commands + 1] = command
        local index = #self.commands
        if self.failAt[index] then return false, 'mock_failure' end
        local name, rawValue = command:match('^(%S+) (%S+)$')
        assert(Cvars.rules[name] and tonumber(rawValue), 'mock dispatch has a numeric whitelisted command')
        if not self.noopAt[index] then self.state[name] = self.wrongAt[index] or tonumber(rawValue) end
        return true, 'command_dispatched_not_value_verified'
    end
    function adapter:readConsoleVariable(name, integer)
        self.reads[#self.reads + 1] = name
        assert(integer == Cvars.rules[name].integer)
        if self.readOverride then
            local intercepted, value, status = self.readOverride(self, name)
            if intercepted then return value, status end
        end
        return self.state[name], 'value_read_not_existence_verified'
    end
    return adapter
end

local function assertNoFog(adapter)
    for _, command in ipairs(adapter.commands) do
        assert(not command:find('r.VolumetricFog ', 1, true), 'excluded fog is never written, including rollback')
    end
end

local blockedConfig = makeConfig()
local blockedAdapter = makeAdapter(blockedConfig)
local blocked = Optimizer.new(blockedAdapter, blockedConfig)
blocked:setWorld({}, 'world-a', 0)
local blockedOk, blockedReport = blocked:toggle(0)
assert(not blockedOk and blockedReport.status == 'allowCVarWrites_is_false')
assert(#blockedAdapter.commands == 0 and #blockedAdapter.reads == 0, 'default profile must not write or preflight CVars')

local config = enabledConfig()
local adapter = makeAdapter(config)
local optimizer = Optimizer.new(adapter, config)
optimizer:setWorld({}, 'world-a', 0)
local enabled, enabledReport = optimizer:toggle(0)
assert(enabled and enabledReport.dispatched == 10 and enabledReport.verified == 10)
assert(enabledReport.total == 11 and enabledReport.managed == 10 and enabledReport.skipped == 1
    and enabledReport.skippedCvars[1] == 'r.VolumetricFog')
assert(enabledReport.baselinePreflight.status == 'baseline_readback_matched' and #adapter.reads == 30)
assert(optimizer:snapshot().enabled and optimizer:snapshot().baselinePreflightMatched)
assert(optimizer:snapshot().lastStatus == 'readback_matched_balanced_vr')
assert(optimizer:snapshot().lastReport == enabledReport)
assert(adapter.commands[1] == 'r.AmbientOcclusionLevels 2', 'CVar commands retain stable sorted whitelist order')
assert(optimizer:tick(29) == nil)
local reassert = optimizer:tick(30)
assert(reassert and reassert.dispatched == 10 and reassert.verified == 10 and reassert.changed == 0 and reassert.unchanged == 10)
assert(reassert.baselinePreflight == nil and #adapter.reads == 50, 'reassert does not compare an active profile with baseline')
local disabled, disabledReport = optimizer:toggle(31)
assert(disabled and not optimizer:snapshot().enabled and disabledReport.verified == 10)
assert(adapter.state['r.AmbientOcclusionLevels'] == -1, 'AO quality sentinel is restored')
assert(optimizer:snapshot().lastStatus == 'baseline_readback_matched' and not optimizer:snapshot().baselinePreflightMatched)
assertNoFog(adapter)

local highConfig = enabledConfig()
highConfig.preset = 'high_fps'
local highAdapter = makeAdapter(highConfig)
local high = Optimizer.new(highAdapter, highConfig)
high:setWorld({}, 'world-b', 0)
assert(high:toggle(0))
assert(#highAdapter.commands == 10 and highAdapter.state['r.VolumetricFog'] == highConfig.baselineCvars['r.VolumetricFog'])
high:setWorld({}, 'world-b-after-travel', 1)
assert(high:snapshot().enabled and #highAdapter.commands == 20, 'active profile world reapply skips baseline comparison')
assertNoFog(highAdapter)

local failureConfig = enabledConfig()
local failureAdapter = makeAdapter(failureConfig)
failureAdapter.failAt = { [4] = true, [5] = true }
local failure = Optimizer.new(failureAdapter, failureConfig)
failure:setWorld({}, 'world-c', 0)
local failed, failureReport = failure:toggle(0)
assert(not failed and not failure:snapshot().enabled, 'partial apply fails closed')
assert(failureReport.status == 'dispatch_failed' and #failureAdapter.commands == 5)
assert(failureReport.rollback.retryPending and failure:snapshot().pendingRestore, 'failed rollback remains pending')
local beforeRetry = #failureAdapter.commands
assert(failure:tick(1) == nil and #failureAdapter.commands == beforeRetry, 'rollback retry waits for configured interval')
local retried = failure:tick(2)
assert(retried and not failure:snapshot().pendingRestore and failure:snapshot().lastReport.verified == 10,
    'baseline rollback retries until numeric readback matches')
assert(failure:snapshot().lastStatus == 'baseline_readback_matched')
assertNoFog(failureAdapter)

local pendingConfig = enabledConfig()
local pendingAdapter = makeAdapter(pendingConfig)
local pending = Optimizer.new(pendingAdapter, pendingConfig)
pending:setWorld({}, 'world-before-loss', 0)
assert(pending:toggle(0))
pending:setWorld(nil, nil, 1)
local toggledOff, pendingReport = pending:toggle(2)
assert(not toggledOff and pendingReport.status == 'restore_waiting_for_world')
assert(pending:snapshot().pendingRestore, 'restore survives F10 while the gameplay world is unavailable')
local countBeforeWorld = #pendingAdapter.commands
pending:setWorld({}, 'world-after-loss', 3)
assert(not pending:snapshot().pendingRestore and #pendingAdapter.commands == countBeforeWorld + 10,
    'baseline restore is retried and verified as soon as a world becomes ready')
assertNoFog(pendingAdapter)

local mismatchConfig = enabledConfig()
local mismatchAdapter = makeAdapter(mismatchConfig)
mismatchAdapter.state['r.BloomQuality'] = 0
local mismatch = Optimizer.new(mismatchAdapter, mismatchConfig)
mismatch:setWorld({}, 'mismatch-world', 0)
local mismatchOk, mismatchReport = mismatch:toggle(0)
assert(not mismatchOk and mismatchReport.status == 'baseline_mismatch' and mismatchReport.phase == 'baseline_preflight')
assert(mismatchReport.mismatches == 1 and mismatchReport.failedCVar == 'r.BloomQuality')
assert(#mismatchAdapter.commands == 0 and not mismatch:snapshot().pendingRestore and not mismatch:snapshot().enabled,
    'baseline mismatch fails before any profile or rollback command')

local unreadableConfig = enabledConfig()
local unreadableAdapter = makeAdapter(unreadableConfig)
unreadableAdapter.state['r.BloomQuality'] = nil
local unreadable = Optimizer.new(unreadableAdapter, unreadableConfig)
unreadable:setWorld({}, 'unreadable-world', 0)
local unreadableOk, unreadableReport = unreadable:toggle(0)
assert(not unreadableOk and unreadableReport.status == 'baseline_read_failed' and #unreadableAdapter.commands == 0,
    'missing baseline read is not coerced to zero or followed by commands')

local noopConfig = enabledConfig()
local noopAdapter = makeAdapter(noopConfig)
noopAdapter.noopAt[1] = true
local noop = Optimizer.new(noopAdapter, noopConfig)
noop:setWorld({}, 'noop-world', 0)
local noopOk, noopReport = noop:toggle(0)
assert(not noopOk and noopReport.status == 'readback_mismatch' and noopReport.dispatched == 1 and noopReport.verified == 0)
assert(noopReport.entries[1].actual == -1 and noopReport.entries[1].expected == 2)
assert(noopReport.rollbackReadbackMatched and noopReport.rollback.verified == 10 and not noop:snapshot().pendingRestore,
    'a successful native dispatch without the requested change is rejected and rollback checked')
assertNoFog(noopAdapter)

local readFailureConfig = enabledConfig()
local readFailureAdapter = makeAdapter(readFailureConfig)
local simulatedReadFailure = false
readFailureAdapter.readOverride = function(self, name)
    if not simulatedReadFailure and #self.commands == 1 and name == 'r.AmbientOcclusionLevels' then
        simulatedReadFailure = true
        return true, nil, 'mock_read_failure'
    end
    return false
end
local readFailure = Optimizer.new(readFailureAdapter, readFailureConfig)
readFailure:setWorld({}, 'read-failure-world', 0)
local readFailureOk, readFailureReport = readFailure:toggle(0)
assert(not readFailureOk and readFailureReport.status == 'postwrite_read_failed' and readFailureReport.entries[1].actual == nil)
assert(readFailureReport.rollbackReadbackMatched and readFailureReport.rollback.verified == 10,
    'postwrite getter failure triggers verified rollback')
assertNoFog(readFailureAdapter)

local rollbackConfig = enabledConfig()
local rollbackAdapter = makeAdapter(rollbackConfig)
rollbackAdapter.wrongAt[1], rollbackAdapter.noopAt[2] = 1, true
local rollback = Optimizer.new(rollbackAdapter, rollbackConfig)
rollback:setWorld({}, 'rollback-mismatch-world', 0)
local rollbackOk, rollbackReport = rollback:toggle(0)
assert(not rollbackOk and rollbackReport.status == 'readback_mismatch')
assert(rollbackReport.rollback.status == 'readback_mismatch' and not rollbackReport.rollbackReadbackMatched
    and rollback:snapshot().pendingRestore, 'rollback dispatch success without matching baseline stays pending')
rollback:tick(2)
assert(not rollback:snapshot().pendingRestore and rollbackAdapter.state['r.AmbientOcclusionLevels'] == -1,
    'mismatched rollback retries and restores the sentinel')
assertNoFog(rollbackAdapter)

local invalidValues = clone(sourceConfig.baselineCvars)
invalidValues['r.Evil'] = 1
local ok, reason = Cvars.validateValues(invalidValues)
assert(not ok and reason:find('not_whitelisted', 1, true))
local fractionalQuality = clone(sourceConfig.baselineCvars)
fractionalQuality['r.AmbientOcclusionLevels'] = 1.5
ok, reason = Cvars.validateValues(fractionalQuality)
assert(not ok and reason:find('invalid_value:r.AmbientOcclusionLevels', 1, true))
local fractionalToggle = clone(sourceConfig.baselineCvars)
fractionalToggle['r.SubsurfaceScattering'] = 0.5
ok, reason = Cvars.validateValues(fractionalToggle)
assert(not ok and reason:find('invalid_value:r.SubsurfaceScattering', 1, true))
local fractionalDistance = clone(sourceConfig.baselineCvars)
fractionalDistance['r.Shadow.DistanceScale'] = 0.85
assert(Cvars.validateValues(fractionalDistance), 'distance scale is the only fractional CVar')
print('PASS test_optimizer')
