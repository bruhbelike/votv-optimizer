local M = {}

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

local function percentile(sorted, fraction)
    if #sorted == 0 then return nil end
    return sorted[math.max(1, math.ceil(#sorted * fraction))]
end

-- Only observes timestamps supplied by the Lua scheduler. No UObject,
-- reflected UFunction, tick hook, native offset, or engine delta is accessed.
-- os.clock() has platform-dependent semantics; this is not a frame timer
-- or a verified wall clock. Keep poll statistics separate from frame fields.
function M.new(config)
    local self = { values = {}, times = {}, nextIndex = 1, count = 0,
        totalPollIntervals = 0, invalidPollTimestamps = 0, lastPollAt = nil, latestPollIntervalMs = nil }

    function self:reset()
        self.values, self.times = {}, {}
        self.nextIndex, self.count = 1, 0
        self.totalPollIntervals, self.invalidPollTimestamps = 0, 0
        self.lastPollAt, self.latestPollIntervalMs = nil, nil
    end

    function self:observePoll(timestamp)
        if not finite(timestamp) or (self.lastPollAt and timestamp < self.lastPollAt) then
            self.invalidPollTimestamps = self.invalidPollTimestamps + 1
            self.latestPollIntervalMs = nil
            return false
        end
        local previous = self.lastPollAt
        self.lastPollAt = timestamp
        self.latestPollIntervalMs = nil
        -- Coarse/clamped clocks can repeat. Do not fabricate a positive interval.
        if previous == nil or timestamp == previous then return false end
        local milliseconds = (timestamp - previous) * 1000
        if not finite(milliseconds) then
            self.invalidPollTimestamps = self.invalidPollTimestamps + 1
            return false
        end
        self.values[self.nextIndex], self.times[self.nextIndex] = milliseconds, timestamp
        self.nextIndex = self.nextIndex % config.maxFrameSamples + 1
        self.count = math.min(self.count + 1, config.maxFrameSamples)
        self.totalPollIntervals = self.totalPollIntervals + 1
        self.latestPollIntervalMs = milliseconds
        return true
    end

    function self:snapshot(now)
        local samples, total = {}, 0
        for index = 1, self.count do
            local timestamp = self.times[index]
            if finite(now) and timestamp and timestamp >= now - config.statsWindowSeconds and timestamp <= now then
                local value = self.values[index]
                samples[#samples + 1] = value
                total = total + value
            end
        end
        table.sort(samples)
        local latestIsCurrent = finite(now) and self.lastPollAt and now >= self.lastPollAt
            and now - self.lastPollAt <= config.statsWindowSeconds
        return {
            samplingMode = 'game_thread_poll_cadence_only',
            distributionKind = 'poll_intervals_not_frame_times',
            timeBasis = 'lua_os_clock_platform_dependent',
            clockIsWallTimeVerified = false,
            engineFrameDelta = 'disabled_native_crash_hotfix',
            frameTiming = 'unavailable',
            wallClockFallback = false,
            -- Retained compatibility counters explicitly contain no frame samples.
            sampleCount = 0,
            totalAcceptedSamples = 0,
            pollIntervalCount = #samples,
            totalPollIntervals = self.totalPollIntervals,
            invalidPollTimestamps = self.invalidPollTimestamps,
            latestPollIntervalMs = latestIsCurrent and self.latestPollIntervalMs or nil,
            p50PollIntervalMs = percentile(samples, 0.50),
            p95PollIntervalMs = percentile(samples, 0.95),
            p99PollIntervalMs = percentile(samples, 0.99),
            averagePollIntervalMs = #samples > 0 and total / #samples or nil,
            windowSeconds = config.statsWindowSeconds,
            gpuTiming = 'unavailable',
            presentationTiming = 'not_measured',
        }
    end

    return self
end

return M
