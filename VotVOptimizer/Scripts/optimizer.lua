local Cvars = require('cvars')
local M = {}

function M.new(adapter, config)
    local self = {
        adapter = adapter,
        config = config,
        enabled = config.optimizerEnabled == true,
        world = nil,
        identity = nil,
        lastApplyAt = nil,
        lastStatus = 'not_applied',
        pendingRestore = false,
        restoreAttempts = 0,
        nextRestoreAt = nil,
        restoreReason = nil,
        baselinePreflightMatched = false,
        managedDirty = false,
        lastReport = nil,
    }
    local validated = Cvars.validateConfig(config)
    self.configValid = validated == true
    if not self.configValid then self.enabled, self.lastStatus = false, 'invalid_cvar_config' end
    if config.preset == 'off' then self.enabled, self.lastStatus = false, 'preset_off' end
    if not config.allowCVarWrites or not config.baselineConfirmed then
        self.enabled, self.lastStatus = false, 'writes_disabled_by_config'
    end

    local function gate()
        if not self.configValid then return false, 'invalid_cvar_config' end
        if not self.config.allowCVarWrites then return false, 'allowCVarWrites_is_false' end
        if not self.config.baselineConfirmed then return false, 'baseline_not_confirmed' end
        if not self.world then return false, 'waiting_for_world' end
        return true
    end

    local function apply(values, name, now)
        local baselineReport
        if not self.baselinePreflightMatched then
            local baselineOk
            baselineOk, baselineReport = Cvars.verifyBaseline(self.adapter, self.config.baselineCvars, self.config.excludedWriteCvars)
            if not baselineOk then
                baselineReport.phase = 'baseline_preflight'
                self.lastReport = baselineReport
                self.lastStatus = 'failed_' .. baselineReport.status
                return false, baselineReport
            end
            self.baselinePreflightMatched = true
        end
        local ok, report = Cvars.apply(self.adapter, self.world, values, self.config.excludedWriteCvars)
        if baselineReport then report.baselinePreflight = baselineReport end
        self.lastReport = report
        if (report.attempted or 0) > 0 then self.managedDirty = true end
        if ok then
            self.lastStatus = 'readback_matched_' .. name
            self.lastApplyAt = now
        else
            self.lastStatus = 'failed_' .. (report.status or 'unknown')
        end
        return ok, report
    end

    local function queueRestore(now, reason)
        self.enabled = false
        self.pendingRestore = true
        self.restoreReason = reason or self.restoreReason or 'requested'
        self.nextRestoreAt = now or 0
        self.lastStatus = self.world and 'restore_pending' or 'restore_waiting_for_world'
    end

    local function restoreBaseline(now, force)
        if not self.pendingRestore then return nil end
        if not self.world then
            self.lastStatus = 'restore_waiting_for_world'
            return false, { status = 'restore_waiting_for_world', retryPending = true }
        end
        if not force and self.nextRestoreAt and now < self.nextRestoreAt then return nil end
        local allowed, reason = gate()
        if not allowed then
            self.restoreAttempts = self.restoreAttempts + 1
            self.nextRestoreAt = now + self.config.rollbackRetrySeconds
            self.lastStatus = 'rollback_retry_pending_' .. reason
            return false, { status = reason, retryPending = true, attempt = self.restoreAttempts }
        end

        self.restoreAttempts = self.restoreAttempts + 1
        local ok, report = Cvars.apply(self.adapter, self.world, self.config.baselineCvars, self.config.excludedWriteCvars)
        self.lastReport = report
        if ok then
            self.pendingRestore = false
            self.nextRestoreAt = nil
            self.lastStatus = 'baseline_readback_matched'
            self.baselinePreflightMatched = false
            self.managedDirty = false
            report.restoreReason = self.restoreReason
            report.attempt = self.restoreAttempts
            self.restoreReason = nil
            return true, report
        end

        self.nextRestoreAt = now + self.config.rollbackRetrySeconds
        self.lastStatus = 'rollback_retry_pending_' .. (report.status or 'unknown')
        report.retryPending = true
        report.restoreReason = self.restoreReason
        report.attempt = self.restoreAttempts
        return false, report
    end

    local function failProfile(now, report)
        self.enabled = false
        if not self.managedDirty and (report.attempted or 0) == 0 then
            self.baselinePreflightMatched = false
            return
        end
        queueRestore(now, 'profile_apply_failed')
        local restored, restoreReport = restoreBaseline(now, true)
        report.rollback = restoreReport
        report.rollbackReadbackMatched = restored == true
        self.lastReport = report
    end

    function self:setWorld(world, identity, now)
        if self.identity == identity then
            self.world = world
            if self.pendingRestore then restoreBaseline(now, false) end
            return false
        end

        local shouldReapply = self.enabled
        self.world, self.identity = world, identity
        self.lastApplyAt = nil
        if not world or not identity then
            if self.pendingRestore then self.lastStatus = 'restore_waiting_for_world'
            elseif shouldReapply then self.lastStatus = 'waiting_for_world' end
            return true
        end

        if self.pendingRestore then
            restoreBaseline(now, true)
            return true
        end
        if shouldReapply then
            local allowed, reason = gate()
            if not allowed then
                if reason == 'waiting_for_world' then
                    self.lastStatus = reason
                    return true
                end
                queueRestore(now, 'profile_gate_failed')
                restoreBaseline(now, true)
                return true
            end
            local ok, report = apply(self.config.profiles[self.config.preset], self.config.preset, now)
            if not ok then failProfile(now, report) end
        end
        return true
    end

    function self:toggle(now)
        if self.pendingRestore then
            local restored, report = restoreBaseline(now, true)
            if not restored then return false, report end
            return true, report
        end

        if self.enabled then
            self.enabled = false
            queueRestore(now, 'user_toggle_off')
            local restored, report = restoreBaseline(now, true)
            return restored == true, report
        end

        local allowed, reason = gate()
        if not allowed then self.lastStatus = reason; return false, { status = reason } end
        if self.config.preset == 'off' then
            self.lastStatus = 'preset_off'
            return false, { status = self.lastStatus }
        end

        self.enabled = true
        local applied, report = apply(self.config.profiles[self.config.preset], self.config.preset, now)
        if not applied then failProfile(now, report) end
        return applied, report
    end

    function self:tick(now)
        if self.pendingRestore then return restoreBaseline(now, false) end
        if not self.enabled then return nil end
        if not self.world then self.lastStatus = 'waiting_for_world'; return nil end
        local allowed, reason = gate()
        if not allowed then
            queueRestore(now, reason)
            return restoreBaseline(now, true)
        end
        local interval = self.config.reassertSeconds
        if not self.lastApplyAt or now - self.lastApplyAt >= interval then
            local applied, report = apply(self.config.profiles[self.config.preset], self.config.preset, now)
            if not applied then failProfile(now, report) end
            return report
        end
        return nil
    end

    function self:snapshot()
        return {
            enabled = self.enabled,
            preset = self.config.preset,
            lastStatus = self.lastStatus,
            pendingRestore = self.pendingRestore,
            restoreAttempts = self.restoreAttempts,
            restoreReason = self.restoreReason,
            baselinePreflightMatched = self.baselinePreflightMatched,
            managedDirty = self.managedDirty,
            lastReport = self.lastReport,
            allowCVarWrites = self.config.allowCVarWrites,
            baselineConfirmed = self.config.baselineConfirmed,
            reassertSeconds = self.config.reassertSeconds,
            rollbackRetrySeconds = self.config.rollbackRetrySeconds,
        }
    end

    return self
end

return M
