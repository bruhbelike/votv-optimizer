local Cvars = require('cvars')
local config = require('config')
local beforeBaseline = {}
for name, value in pairs(config.baselineCvars) do beforeBaseline[name] = value end
local reads, writes = {}, 0
local adapter = {}
function adapter:executeConsoleCommand() writes = writes + 1; error('readback must never write') end
function adapter:readConsoleVariable(name, integer)
    assert(Cvars.rules[name], 'only whitelisted CVars are read')
    reads[#reads + 1] = name
    assert(integer == Cvars.rules[name].integer)
    if name == 'r.Shadow.DistanceScale' then return 0.85, 'ok' end
    return 0, 'ok'
end
local result = Cvars.readback(adapter)
assert(result.status == 'read_unverified_existence' and result.total == 11 and result.readable == 11)
assert(result.diagnosticOnly and not result.existenceVerified and not result.baselineUpdated)
for index, row in ipairs(result.entries) do
    if index > 1 then assert(reads[index - 1] < reads[index], 'readback uses a stable sorted whitelist') end
    assert(not row.existenceVerified, 'a successful Kismet getter cannot prove existence')
    if row.name == 'r.Shadow.DistanceScale' then
        assert(row.getter == 'GetConsoleVariableFloatValue' and row.value == 0.85 and not row.zeroIsAmbiguous)
    else
        assert(row.getter == 'GetConsoleVariableIntValue' and row.value == 0 and row.zeroIsAmbiguous)
    end
end
assert(writes == 0 and not config.allowCVarWrites and not config.baselineConfirmed)
for name, value in pairs(beforeBaseline) do assert(config.baselineCvars[name] == value, 'baseline remains declared data') end

function adapter:readConsoleVariable(name)
    if name == 'r.Shadow.DistanceScale' then return -1 end
    if name == 'r.BloomQuality' then return nil, 'mock_getter_unavailable' end
    if name == 'r.SSR.Quality' then error('mock read error') end
    if name == 'r.MotionBlurQuality' then return 0 / 0 end
    if name == 'r.LensFlareQuality' then return 1.5 end
    return 0
end
local partial = Cvars.readback(adapter)
assert(partial.status == 'partial' and partial.unavailable == 4 and partial.readable == 7)
for _, row in ipairs(partial.entries) do
    if row.name == 'r.Shadow.DistanceScale' then
        assert(row.value == -1, 'diagnostics preserve finite live values outside allowed write ranges')
    elseif row.name == 'r.BloomQuality' then
        assert(row.status == 'mock_getter_unavailable' and row.value == nil)
    elseif row.name == 'r.SSR.Quality' or row.name == 'r.MotionBlurQuality' or row.name == 'r.LensFlareQuality' then
        assert(row.value == nil, 'failed and invalid reads are never replaced with measured zero')
    end
end
local missing = Cvars.readback({})
assert(missing.status == 'unavailable' and missing.readable == 0 and missing.unavailable == 11)
assert(writes == 0, 'read failures never fall back to console commands')

local function clone(value)
    if type(value) ~= 'table' then return value end
    local copy = {}
    for key, item in pairs(value) do copy[key] = clone(item) end
    return copy
end
local baseline = clone(config.baselineCvars)
baseline['r.AmbientOcclusionLevels'] = -1
assert(Cvars.validateValues(baseline), 'AO -1 engine quality sentinel is a valid baseline and restore value')
local invalidSentinel = clone(baseline)
invalidSentinel['r.AmbientOcclusionLevels'] = -2
assert(not Cvars.validateValues(invalidSentinel), 'AO sentinel support does not allow arbitrary negative values')
assert(Cvars.validateExclusions(nil) and Cvars.validateExclusions({ ['r.VolumetricFog'] = false }))
assert(not Cvars.validateExclusions({ ['r.Unknown'] = true }))
assert(not Cvars.validateExclusions({ ['r.VolumetricFog'] = 1 }))
assert(not Cvars.validateExclusions('r.VolumetricFog'))
local invalidConfig = clone(config)
invalidConfig.excludedWriteCvars = { ['r.Unknown'] = true }
assert(not Cvars.validateConfig(invalidConfig), 'invalid exclusion maps fail config validation')

local excluded = { ['r.VolumetricFog'] = true }
local live = { state = clone(baseline), commands = {}, reads = 0 }
function live:readConsoleVariable(name, integer)
    self.reads = self.reads + 1
    assert(name ~= 'r.VolumetricFog', 'managed apply and preflight do not read excluded fog')
    assert(integer == Cvars.rules[name].integer)
    local value = self.state[name]
    if name == 'r.Shadow.DistanceScale' and value == 0.833333333 then value = value + 0.00000002 end
    return value, 'ok'
end
function live:executeConsoleCommand(_, command)
    self.commands[#self.commands + 1] = command
    local name, rawValue = command:match('^(%S+) (%S+)$')
    assert(name ~= 'r.VolumetricFog', 'excluded fog is not dispatched')
    self.state[name] = tonumber(rawValue)
    return true
end
local baselineOk, baselineReport = Cvars.verifyBaseline(live, baseline, excluded)
assert(baselineOk and baselineReport.status == 'baseline_readback_matched' and baselineReport.verified == 10)
assert(baselineReport.skipped == 1 and baselineReport.skippedCvars[1] == 'r.VolumetricFog'
    and #live.commands == 0 and live.reads == 10 and not baselineReport.existenceVerified)
local target = clone(config.profiles.balanced_vr)
target['r.Shadow.DistanceScale'] = 0.833333333
local applied, appliedReport = Cvars.apply(live, {}, target, excluded)
assert(applied and appliedReport.status == 'readback_matched' and appliedReport.dispatched == 10
    and appliedReport.verified == 10 and appliedReport.changed > 0)
assert(live.reads == 30 and appliedReport.changed + appliedReport.unchanged == 10)
for _, row in ipairs(appliedReport.entries) do
    assert(not row.existenceVerified)
    if row.name == 'r.Shadow.DistanceScale' then
        assert(row.actual ~= row.expected and math.abs(row.actual - row.expected) < 0.0001,
            'fractional readback allows normal float rounding without accepting arbitrary mismatch')
    end
end
local reapplied, reapplyReport = Cvars.apply(live, {}, target, excluded)
assert(reapplied and reapplyReport.changed == 0 and reapplyReport.unchanged == 10)
for _, row in ipairs(reapplyReport.entries) do
    if row.expected == 0 then assert(row.zeroIsAmbiguous, 'already-zero readback is marked ambiguous') end
end
local restored, restoreReport = Cvars.apply(live, {}, baseline, excluded)
assert(restored and restoreReport.verified == 10 and live.state['r.AmbientOcclusionLevels'] == -1)

local commandsBeforeMismatch = #live.commands
live.state['r.BloomQuality'] = 0
local preflightOk, preflightReport = Cvars.verifyBaseline(live, baseline, excluded)
assert(not preflightOk and preflightReport.status == 'baseline_mismatch' and preflightReport.mismatches == 1
    and #live.commands == commandsBeforeMismatch, 'baseline preflight compares all managed values without writing')
live.state['r.BloomQuality'] = nil
local missingOk, missingReport = Cvars.apply(live, {}, target, excluded)
assert(not missingOk and missingReport.status == 'prewrite_read_failed' and missingReport.attempted == 0
    and #live.commands == commandsBeforeMismatch, 'missing initial reads fail before dispatch')
local noManaged = {}
for name in pairs(Cvars.rules) do noManaged[name] = true end
local noManagedOk, noManagedReport = Cvars.apply(live, {}, target, noManaged)
assert(not noManagedOk and noManagedReport.status == 'no_managed_cvars', 'excluding everything never claims verification')
print('PASS test_cvars')
