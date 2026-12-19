local Profiler = require('profiler')
local Optimizer = require('optimizer')
local Cvars = require('cvars')
local M = {}

local function timingStatus()
    return { status = 'frame_delta_disabled', reason = 'native_crash_hotfix',
        engineFrameDelta = false, nativeTimingCalls = false,
        pollCadenceSource = 'lua_os_clock_platform_dependent', wallClockFallback = false }
end

function M.new(adapter, config, emit)
    local self = {
        adapter = adapter,
        config = config,
        emit = emit,
        profiler = Profiler.new(config),
        optimizer = Optimizer.new(adapter, config),
        world = nil,
        identity = nil,
        discovery = { status = 'starting', reason = 'not_sampled' },
        nextDiscoveryAt = 0,
        nextTelemetryAt = 0,
        lastSnapshotAt = -math.huge,
        requests = {},
        requestDrops = 0,
        deltaGapReported = false,
        timing = timingStatus(),
        telemetryEnabled = config.telemetryEnabled == true,
        halted = false,
        logSequence = 0,
    }

    local function record(event, payload, now)
        self.logSequence = self.logSequence + 1
        local item = {
            schemaVersion = 2,
            runId = 'votv-optimizer-0.1.4',
            sequence = self.logSequence,
            monotonicSeconds = now,
            clockSource = 'lua_os_clock_platform_dependent',
            worldIdentity = self.identity,
            event = event,
            payload = payload or {},
        }
        local ok = pcall(emit, item)
        if not ok then self.halted = true end
    end

    -- Copy diagnostics only; never serialize live UObject proxies.
    local function discoveryDetails(snapshot)
        return { status = snapshot.status, reason = snapshot.reason, pawnClass = snapshot.pawnClass,
            worldName = snapshot.worldName, controllerWorldCallStatus = snapshot.controllerWorldCallStatus,
            instanceWorldCallStatus = snapshot.instanceWorldCallStatus, pawnWorldCallStatus = snapshot.pawnWorldCallStatus }
    end

    local function changeWorld(snapshot, now)
        local nextWorld, nextIdentity = snapshot.world, snapshot.identityKey
        if self.identity == nextIdentity then
            self.world = nextWorld
            self.discovery = snapshot
            return
        end
        local oldIdentity = self.identity
        self.world, self.identity, self.discovery = nextWorld, nextIdentity, snapshot
        self.profiler:reset()
        self.deltaGapReported = false
        self.timing = timingStatus()
        self.optimizer:setWorld(nextWorld, nextIdentity, now)
        record('world_changed', { previousIdentity = oldIdentity, status = snapshot.status,
            reason = snapshot.reason, worldName = snapshot.worldName }, now)
    end

    local function discover(now, force)
        if not force and now < self.nextDiscoveryAt then return end
        self.nextDiscoveryAt = now + self.config.discoveryPollSeconds
        local ok, result = pcall(self.adapter.discover, self.adapter)
        if not ok or type(result) ~= 'table' then
            result = { status = 'adapter_error', reason = 'discover_failed' }
        end
        if result.status == 'ready' and result.world and result.identityKey then
            changeWorld(result, now)
        elseif self.identity ~= nil or self.world ~= nil then
            local unavailable = discoveryDetails(result)
            unavailable.status = unavailable.status or 'waiting_world'
            unavailable.reason = unavailable.reason or 'world_unavailable'
            changeWorld(unavailable, now)
        else
            self.discovery = result
        end
    end

    local function snapshot(now)
        if not self.world or self.discovery.status ~= 'ready' then
            record('snapshot', { status = self.discovery.status, reason = self.discovery.reason,
                discovery = discoveryDetails(self.discovery),
                profiler = self.profiler:snapshot(now), sceneAudit = { status = 'world_not_ready' },
                cvarReadback = { status = 'world_not_ready' },
                timing = self.timing,
                optimizer = self.optimizer:snapshot() }, now)
            return
        end
        local ok, scene = pcall(self.adapter.sceneSnapshot, self.adapter, self.world)
        if not ok or type(scene) ~= 'table' then scene = { status = 'scene_audit_failed' } end
        record('snapshot', {
            status = 'ready',
            worldName = self.discovery.worldName,
            profiler = self.profiler:snapshot(now),
            timing = self.timing,
            sceneAudit = scene,
            cvarReadback = Cvars.readback(self.adapter),
            optimizer = self.optimizer:snapshot(),
            capabilities = self.adapter:capabilities(),
        }, now)
    end

    local function process(action, now)
        if action == 'snapshot' then
            if now - self.lastSnapshotAt < 3 then
                record('snapshot_skipped', { reason = 'cooldown_3s' }, now)
                return
            end
            self.lastSnapshotAt = now
            snapshot(now)
        elseif action == 'optimizer_toggle' then
            local ok, report = self.optimizer:toggle(now)
            record('optimizer_toggle', { dispatchAccepted = ok, report = report,
                state = self.optimizer:snapshot() }, now)
        elseif action == 'telemetry_toggle' then
            self.telemetryEnabled = not self.telemetryEnabled
            self.nextTelemetryAt = now
            record('telemetry_changed', { enabled = self.telemetryEnabled }, now)
        end
    end

    function self:request(action)
        if self.halted then return false end
        if #self.requests >= 8 then self.requestDrops = self.requestDrops + 1; return false end
        self.requests[#self.requests + 1] = action
        return true
    end

    function self:start(now)
        record('startup', {
            gameTarget = 'Voices of the Void Alpha 0.9.0 / Build a090n',
            unrealTarget = 'UE 4.27.2 Shipping',
            ue4ssTarget = '3.0.1',
            preset = self.config.preset,
            optimizerEnabled = self.optimizer.enabled,
            profilerEnabled = self.config.profilerEnabled,
            telemetryEnabled = self.telemetryEnabled,
            hotkeys = self.config.hotkeys,
            capabilities = self.adapter:capabilities(),
            frameTiming = 'disabled_native_crash_hotfix',
            pollTiming = 'lua_os_clock_poll_cadence_only',
            clockIsWallTimeVerified = false, nativeTimingCalls = false, wallClockFallback = false,
        }, now)
    end

    function self:tick(now)
        if self.halted then return false end
        discover(now, false)
        if self.world and self.discovery.status == 'ready' and self.config.profilerEnabled then
            self.profiler:observePoll(now)
            if not self.deltaGapReported then
                self.deltaGapReported = true
                record('capability_gap', { capability = 'world_frame_delta', reason = 'disabled_native_crash_hotfix',
                    pollCadenceOnly = true, nativeTimingCalls = false }, now)
            end
        end

        local update, restoreReport = self.optimizer:tick(now)
        local optimizerReport = type(restoreReport) == 'table' and restoreReport
            or type(update) == 'table' and update or nil
        if optimizerReport then
            record('optimizer_update', { report = optimizerReport, state = self.optimizer:snapshot() }, now)
        end
        local action = table.remove(self.requests, 1)
        if action then process(action, now) end
        if self.telemetryEnabled and now >= self.nextTelemetryAt then
            self.nextTelemetryAt = now + self.config.telemetryIntervalSeconds
            record('profiler_sample', { status = self.discovery.status, reason = self.discovery.reason,
                discovery = discoveryDetails(self.discovery),
                timing = self.timing,
                profiler = self.profiler:snapshot(now), optimizer = self.optimizer:snapshot() }, now)
        end
        return not self.halted
    end

    return self
end

return M
