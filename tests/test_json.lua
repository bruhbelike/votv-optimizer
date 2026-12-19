local Json = require('json')

local encoded = Json.encode({ quote = '"', slash = '\\', newline = 'line\nnext', control = string.char(1), empty = {} })
assert(encoded:find('"quote":"\\""', 1, true), 'quote escaping')
assert(encoded:find('"slash":"\\\\"', 1, true), 'backslash escaping')
assert(encoded:find('"newline":"line\\nnext"', 1, true), 'newline escaping')
assert(encoded:find('"control":"\\u0001"', 1, true), 'control escaping')
assert(encoded:find('"empty":{}', 1, true), 'empty table encodes as object')
assert(Json.encode({ 1, true, 'x' }) == '[1,true,"x"]', 'array encoding')

local cycle = {}
cycle.self = cycle
assert(not pcall(Json.encode, cycle), 'cycle rejection')
assert(not pcall(Json.encode, { n = 0 / 0 }), 'NaN rejection')
assert(not pcall(Json.encode, { n = math.huge }), 'infinity rejection')

local safe = Json.sanitize({
    nan = 0 / 0,
    positiveInfinity = math.huge,
    negativeInfinity = -math.huge,
    long = string.rep('x', 40),
    values = { 1, 2, 3, 4, 5 },
}, { maxStringBytes = 20, maxArrayItems = 3 })
assert(safe.nan == '[non_finite_number]' and safe.positiveInfinity == '[non_finite_number]'
    and safe.negativeInfinity == '[non_finite_number]', 'non-finite values become explicit JSON-safe markers')
assert(#safe.long == 20 and safe.long:find('truncated', 1, true), 'long strings are bounded')
assert(#safe.values == 4 and safe.values[1] == 1 and safe.values[3] == 3
    and safe.values[4]:find('truncated 2', 1, true), 'oversized arrays keep a clear truncation marker')

local booleans = Json.sanitize({
    enabled = false,
    nested = { enabled = false, deeper = { supported = false } },
    values = { false, true, false },
})
assert(booleans.enabled == false and booleans.nested.enabled == false
    and booleans.nested.deeper.supported == false, 'nested object false values remain booleans')
assert(Json.encode(booleans.values) == '[false,true,false]', 'array false values retain their positions and type')

local snapshot, snapshotStatus = Json.encodeRecord({
    event = 'snapshot',
    payload = { optimizer = { enabled = false, allowCVarWrites = false, baselineConfirmed = false },
        capabilities = { gpuTiming = false }, values = { false, true, false } },
}, 4096)
assert(snapshotStatus == 'ok' and snapshot:find('"enabled":false', 1, true)
    and snapshot:find('"allowCVarWrites":false', 1, true)
    and snapshot:find('"baselineConfirmed":false', 1, true)
    and snapshot:find('"gpuTiming":false', 1, true)
    and snapshot:find('"values":[false,true,false]', 1, true)
    and not snapshot:find('[unreadable]', 1, true), 'encoded snapshots preserve false flags without unreadable markers')

local unreadableObject = setmetatable({}, {
    __pairs = function() return next, { enabled = true, broken = true }, nil end,
    __index = function(_, key)
        if key == 'enabled' then return false end
        error('fixture unreadable object property')
    end,
})
local objectSafe = Json.sanitize(unreadableObject)
assert(objectSafe.enabled == false and objectSafe.broken == '[unreadable]',
    'object property read failures are distinguished from readable false values')
local unreadableArray = setmetatable({}, {
    __pairs = function() return next, { true, true }, nil end,
    __index = function(_, key)
        if key == 1 then return false end
        error('fixture unreadable array item')
    end,
})
local arraySafe = Json.sanitize(unreadableArray)
assert(#arraySafe == 2 and arraySafe[1] == false and arraySafe[2] == '[unreadable]',
    'array item read failures are distinguished from readable false values')

local handle = assert(io.tmpfile())
local userdataSafe = Json.sanitize({ value = handle })
handle:close()
assert(type(userdataSafe.value) == 'string' and userdataSafe.value:find('[userdata]', 1, true),
    'userdata is protected and represented as bounded text')

local largeRecord = {
    schemaVersion = 2,
    runId = 'test',
    sequence = 9,
    monotonicSeconds = 1.5,
    event = 'snapshot',
    payload = { status = 'ready', profiler = { sampleCount = 0, samplingMode = 'game_thread_poll_cadence_only',
        frameTiming = 'unavailable', pollIntervalCount = 12 }, detail = string.rep('y', 2000) },
}
local bounded, status, originalBytes = Json.encodeRecord(largeRecord, 512)
assert(status == 'size_limit' and originalBytes > 512, 'oversized records select an explicit compact fallback')
assert(#bounded <= 512 and bounded:find('record_truncated', 1, true)
    and bounded:find('snapshot', 1, true) and bounded:find('pollIntervalCount', 1, true)
    and bounded:find('game_thread_poll_cadence_only', 1, true) and bounded:find('"schemaVersion":2', 1, true),
    'size fallback preserves event identity and profiler summary')
local sanitizerFailure = setmetatable({}, { __index = function() error('fixture options failure') end })
local failureRecord, failureStatus = Json.encodeRecord({ event = 'snapshot' }, 512, sanitizerFailure)
assert(failureStatus == 'sanitization_error' and failureRecord:find('record_truncated', 1, true),
    'sanitization failures also produce an explicit compact record')

local safeRecord, safeStatus = Json.encodeRecord({ event = 'telemetry', payload = { n = 0 / 0 } }, 512)
assert(safeStatus == 'ok' and safeRecord:find('non_finite_number', 1, true),
    'non-finite telemetry values do not reject a record')
print('PASS test_json')
