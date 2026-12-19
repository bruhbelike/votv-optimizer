local Profiler = require('profiler')
local config = { maxFrameSamples = 4, statsWindowSeconds = 10 }
local profiler = Profiler.new(config)
local function close(actual, expected) assert(math.abs(actual - expected) < 0.000001) end

assert(not profiler:observePoll(0), 'first callback establishes an origin, not a frame sample')
for _, time in ipairs({ 0.010, 0.030, 0.051, 0.091 }) do assert(profiler:observePoll(time)) end
local stats = profiler:snapshot(0.091)
assert(stats.sampleCount == 0 and stats.totalAcceptedSamples == 0)
assert(stats.pollIntervalCount == 4 and stats.totalPollIntervals == 4)
close(stats.p50PollIntervalMs, 20)
close(stats.p95PollIntervalMs, 40)
close(stats.p99PollIntervalMs, 40)
close(stats.averagePollIntervalMs, 22.75)
assert(stats.samplingMode == 'game_thread_poll_cadence_only')
assert(stats.distributionKind == 'poll_intervals_not_frame_times')
assert(stats.timeBasis == 'lua_os_clock_platform_dependent' and not stats.clockIsWallTimeVerified)
assert(stats.frameTiming == 'unavailable' and stats.engineFrameDelta == 'disabled_native_crash_hotfix')
assert(stats.latestWorldDeltaMs == nil and stats.latestSampledWorldDeltaFps == nil
    and stats.p50SampleMs == nil and stats.medianSampledWorldDeltaFps == nil,
    'poll intervals must never populate frame-time or FPS fields')
assert(stats.gpuTiming == 'unavailable' and stats.presentationTiming == 'not_measured')

assert(not profiler:observePoll(0.091), 'clock resolution can repeat without a fake interval')
assert(profiler:snapshot(0.091).latestPollIntervalMs == nil)
for _, invalid in ipairs({ -1, 0 / 0, math.huge, '1' }) do
    assert(not profiler:observePoll(invalid))
end
assert(profiler:snapshot(0.091).invalidPollTimestamps == 4)
assert(profiler:observePoll(0.101), 'invalid timestamps do not corrupt the previous valid origin')
close(profiler:snapshot(0.101).latestPollIntervalMs, 10)
assert(profiler:snapshot(0.101).pollIntervalCount == 4, 'ring capacity is bounded')
assert(profiler:snapshot(20).pollIntervalCount == 0 and profiler:snapshot(20).latestPollIntervalMs == nil,
    'expired values do not remain current')
assert(profiler:observePoll(40), 'a long scheduling gap is cadence, not a rejected engine frame')
assert(profiler:snapshot(40).pollIntervalCount == 1 and profiler:snapshot(40).sampleCount == 0)
assert(profiler:snapshot(40).latestPollIntervalMs > 30000)
profiler:reset()
assert(profiler:snapshot(40).pollIntervalCount == 0 and profiler:snapshot(40).totalPollIntervals == 0)
assert(not profiler:observePoll(41), 'world reset cannot create a cross-world cadence interval')
assert(profiler:observePoll(42))
assert(profiler:snapshot(42).pollIntervalCount == 1 and profiler:snapshot(42).sampleCount == 0)
print('PASS test_profiler')
