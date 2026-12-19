local M = {}

M.rules = {
    ["r.VolumetricFog"] = { min = 0, max = 1, integer = true, note = 'Volumetric fog visibility; VR-unverified visual change.' },
    ["r.Shadow.DistanceScale"] = { min = 0, max = 2, integer = false, note = 'Shadow draw distance; VR-unverified visual change.' },
    ["r.Shadow.CSM.MaxCascades"] = { min = 0, max = 10, integer = true, note = 'Directional shadow cascades; VR-unverified visual change.' },
    ["r.Shadow.MaxResolution"] = { min = 256, max = 8192, integer = true, note = 'Shadow map resolution; VR-unverified visual change.' },
    ["r.AmbientOcclusionLevels"] = { min = -1, max = 4, integer = true, note = 'Screen-space ambient occlusion; -1 preserves the engine quality sentinel; stereo and performance effects need HMD A/B.' },
    ["r.BloomQuality"] = { min = 0, max = 5, integer = true, note = 'Bloom quality; stereo-safe setting path, image quality needs HMD A/B.' },
    ["r.MotionBlurQuality"] = { min = 0, max = 4, integer = true, note = 'Motion blur quality; disabled in both optimization profiles.' },
    ["r.DepthOfFieldQuality"] = { min = 0, max = 2, integer = true, note = 'Depth of field quality; disabled in both optimization profiles.' },
    ["r.LensFlareQuality"] = { min = 0, max = 3, integer = true, note = 'Lens flare quality; disabled in both optimization profiles.' },
    ["r.SSR.Quality"] = { min = 0, max = 4, integer = true, note = 'Screen-space reflections; stereo and performance effects need HMD A/B.' },
    ["r.SubsurfaceScattering"] = { min = 0, max = 1, integer = true, note = 'Subsurface scattering toggle; VR-unverified visual change.' },
}

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

function M.validateValues(values)
    if type(values) ~= 'table' then return false, 'expected_table' end
    for name, rule in pairs(M.rules) do
        local value = values[name]
        if not finite(value) or value < rule.min or value > rule.max
            or (rule.integer and value % 1 ~= 0) then
            return false, 'invalid_value:' .. name
        end
    end
    for name in pairs(values) do
        if not M.rules[name] then return false, 'not_whitelisted:' .. tostring(name) end
    end
    return true
end

function M.validateExclusions(excluded)
    if excluded == nil then return true end
    if type(excluded) ~= 'table' then return false, 'exclusions_expected_table' end
    for name, value in pairs(excluded) do
        if not M.rules[name] then return false, 'excluded_not_whitelisted:' .. tostring(name) end
        if type(value) ~= 'boolean' then return false, 'excluded_value_not_boolean:' .. name end
    end
    return true
end

function M.validateConfig(config)
    local exclusionsOk, exclusionsReason = M.validateExclusions(config.excludedWriteCvars)
    if not exclusionsOk then return false, exclusionsReason end
    local ok, reason = M.validateValues(config.baselineCvars)
    if not ok then return false, 'baseline_' .. reason end
    if type(config.profiles) ~= 'table' then return false, 'profiles_missing' end
    for _, name in ipairs({ 'balanced_vr', 'high_fps' }) do
        ok, reason = M.validateValues(config.profiles[name])
        if not ok then return false, name .. '_' .. reason end
    end
    return true
end

local function formatValue(value)
    local result = string.format('%.9g', value)
    if result == '-0' then return '0' end
    return result
end

-- Diagnostic reads never update the declared baseline or enable writes. Kismet
-- getters also return zero for an unknown CVar, so a returned number does not
-- independently verify existence (especially for valid zero-valued settings).
function M.readback(adapter)
    local names = {}
    for name in pairs(M.rules) do names[#names + 1] = name end
    table.sort(names)
    local report = {
        status = 'unavailable', diagnosticOnly = true, baselineUpdated = false,
        existenceVerified = false, total = #names, readable = 0, unavailable = 0, entries = {},
    }
    for _, name in ipairs(names) do
        local integer = M.rules[name].integer
        local row = { name = name,
            getter = integer and 'GetConsoleVariableIntValue' or 'GetConsoleVariableFloatValue',
            existenceVerified = false }
        local ok, value, status = pcall(adapter.readConsoleVariable, adapter, name, integer)
        if ok and finite(value) and (not integer or value % 1 == 0) then
            row.value, row.status = value, 'read_unverified_existence'
            row.zeroIsAmbiguous = value == 0
            report.readable = report.readable + 1
        else
            row.status = ok and type(status) == 'string' and status or 'cvar_read_failed'
            if ok and value ~= nil then row.status = 'invalid_cvar_value' end
            report.unavailable = report.unavailable + 1
        end
        report.entries[#report.entries + 1] = row
    end
    if report.readable == report.total then report.status = 'read_unverified_existence'
    elseif report.readable > 0 then report.status = 'partial' end
    return report
end

local function matches(name, actual, expected)
    if M.rules[name].integer then return actual == expected end
    return math.abs(actual - expected) <= math.max(0.0001, math.abs(expected) * 0.00001)
end

local function readValue(adapter, name)
    local ok, value, status = pcall(adapter.readConsoleVariable, adapter, name, M.rules[name].integer)
    if not ok then return nil, 'cvar_read_failed' end
    if value == nil then
        return nil, type(status) == 'string' and status ~= 'ok' and status or 'cvar_read_unavailable'
    end
    if not finite(value) or (M.rules[name].integer and value % 1 ~= 0) then
        return nil, 'invalid_cvar_value'
    end
    return value, 'ok'
end

local function prepare(values, excluded)
    local ok, reason = M.validateValues(values)
    if ok then ok, reason = M.validateExclusions(excluded) end
    if not ok then return nil, { status = 'rejected', reason = reason, attempted = 0, dispatched = 0, verified = 0 } end
    local names = {}
    for name in pairs(M.rules) do names[#names + 1] = name end
    table.sort(names)
    local managed = {}
    local report = { status = 'not_applied', total = #names, managed = 0, skipped = 0, skippedCvars = {},
        attempted = 0, dispatched = 0, verified = 0, mismatches = 0, changed = 0, unchanged = 0,
        existenceVerified = false, verificationScope = 'numeric_readback_equality_not_rendered_effect', entries = {} }
    for _, name in ipairs(names) do
        if excluded and excluded[name] then
            report.skipped = report.skipped + 1
            report.skippedCvars[#report.skippedCvars + 1] = name
        else
            managed[#managed + 1] = name
            report.entries[#report.entries + 1] = { name = name, expected = values[name], existenceVerified = false }
        end
    end
    report.managed = #managed
    if #managed == 0 then report.status = 'no_managed_cvars'; return nil, report end
    return managed, report
end

-- This preflight is read-only and must finish before a first profile command.
-- Zero equality remains ambiguous: Kismet getters cannot prove CVar existence.
function M.verifyBaseline(adapter, values, excluded)
    local names, report = prepare(values, excluded)
    if not names then return false, report end
    local unavailable = 0
    for index, name in ipairs(names) do
        local row = report.entries[index]
        local actual, status = readValue(adapter, name)
        row.actual, row.zeroIsAmbiguous = actual, actual == 0
        if actual == nil then
            row.status, row.reason = 'baseline_read_failed', status
            unavailable = unavailable + 1
            report.failedCVar = report.failedCVar or name
        elseif not matches(name, actual, row.expected) then
            row.status = 'baseline_mismatch'
            report.mismatches = report.mismatches + 1
            report.failedCVar = report.failedCVar or name
        else
            row.status = 'baseline_readback_matched'
            report.verified = report.verified + 1
        end
    end
    report.unavailable = unavailable
    if unavailable > 0 then report.status = 'baseline_read_failed'
    elseif report.mismatches > 0 then report.status = 'baseline_mismatch'
    else report.status = 'baseline_readback_matched' end
    return unavailable == 0 and report.mismatches == 0, report
end

function M.apply(adapter, world, values, excluded)
    local names, report = prepare(values, excluded)
    if not names then return false, report end
    -- Read all initial values before dispatch, both to fail closed and to report
    -- a measured transition separately from an already-equal value.
    for index, name in ipairs(names) do
        local before, status = readValue(adapter, name)
        local row = report.entries[index]
        row.before = before
        if before == nil then
            row.status, row.reason = 'prewrite_read_failed', status
            report.status, report.failedCVar = 'prewrite_read_failed', name
            return false, report
        end
    end
    for index, name in ipairs(names) do
        local row = report.entries[index]
        local command = name .. ' ' .. formatValue(row.expected)
        report.attempted = report.attempted + 1
        local callOk, sent, status = pcall(adapter.executeConsoleCommand, adapter, world, command)
        if not callOk or sent ~= true then
            row.status, row.reason = 'dispatch_failed', callOk and status or 'console_command_call_failed'
            report.status, report.failedCVar = 'dispatch_failed', name
            return false, report
        end
        report.dispatched = report.dispatched + 1
        local actual, readStatus = readValue(adapter, name)
        row.actual = actual
        if actual == nil then
            row.status, row.reason = 'postwrite_read_failed', readStatus
            report.status, report.failedCVar = 'postwrite_read_failed', name
            return false, report
        end
        row.zeroIsAmbiguous = row.before == 0 and row.expected == 0 and actual == 0
        if not matches(name, actual, row.expected) then
            row.status = 'readback_mismatch'
            report.status, report.failedCVar, report.mismatches = 'readback_mismatch', name, 1
            return false, report
        end
        report.verified = report.verified + 1
        if matches(name, actual, row.before) then
            row.status = 'readback_matched_unchanged'
            report.unchanged = report.unchanged + 1
        else
            row.status = 'readback_matched_changed'
            report.changed = report.changed + 1
        end
    end
    report.status = 'readback_matched'
    return true, report
end

return M
