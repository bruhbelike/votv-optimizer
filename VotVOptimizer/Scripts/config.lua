-- This is data-only configuration. CVar writes remain gated until both write flags are set.
return {
    preset = "balanced_vr",
    optimizerEnabled = false,
    allowCVarWrites = false,
    baselineConfirmed = false,
    -- Cadence telemetry only. Frame delta/FPS sampling is disabled in 0.1.4.
    profilerEnabled = true,
    telemetryEnabled = false,
    pollMilliseconds = 8,
    discoveryPollSeconds = 1,
    statsWindowSeconds = 10,
    maxFrameSamples = 1800, -- retained config name; bounds Lua poll intervals only
    telemetryIntervalSeconds = 5,
    reassertSeconds = 30,
    rollbackRetrySeconds = 2,
    maxLogRecords = 5000,
    maxLogRecordBytes = 32768,
    maxAuditObjects = 512,
    maxAuditActors = 256,
    includeActorTickAudit = false,
    -- Kismet returned 0 for fog; its existence is still ambiguous. Never write
    -- or restore it until independently confirmed and deliberately removed here.
    excludedWriteCvars = { ["r.VolumetricFog"] = true },
    hotkeys = {
        optimizerToggle = 'F10',
        snapshot = 'F4',
        telemetryToggle = 'F7',
    },

    -- Observed in the 2026-11-28 19:56:28 a090n / VotVOptimizer 0.1.2 snapshot.
    -- Recheck this save/quality/mod profile before enabling both write gates.
    baselineCvars = {
        ["r.VolumetricFog"] = 0, -- observed zero, excluded from all writes by default
        ["r.Shadow.DistanceScale"] = 1,
        ["r.Shadow.CSM.MaxCascades"] = 10,
        ["r.Shadow.MaxResolution"] = 2048,
        ["r.AmbientOcclusionLevels"] = -1,
        ["r.BloomQuality"] = 4,
        ["r.MotionBlurQuality"] = 4,
        ["r.DepthOfFieldQuality"] = 2,
        ["r.LensFlareQuality"] = 2,
        ["r.SSR.Quality"] = 3,
        ["r.SubsurfaceScattering"] = 1,
    },

    profiles = {
        balanced_vr = {
            ["r.VolumetricFog"] = 0, -- excluded; retain observed fog state
            ["r.Shadow.DistanceScale"] = 0.85,
            ["r.Shadow.CSM.MaxCascades"] = 4,
            ["r.Shadow.MaxResolution"] = 2048,
            ["r.AmbientOcclusionLevels"] = 2,
            ["r.BloomQuality"] = 4,
            ["r.MotionBlurQuality"] = 0,
            ["r.DepthOfFieldQuality"] = 0,
            ["r.LensFlareQuality"] = 0,
            ["r.SSR.Quality"] = 2,
            ["r.SubsurfaceScattering"] = 1,
        },
        high_fps = {
            ["r.VolumetricFog"] = 0,
            ["r.Shadow.DistanceScale"] = 0.7,
            ["r.Shadow.CSM.MaxCascades"] = 2,
            ["r.Shadow.MaxResolution"] = 1024,
            ["r.AmbientOcclusionLevels"] = 0,
            ["r.BloomQuality"] = 2,
            ["r.MotionBlurQuality"] = 0,
            ["r.DepthOfFieldQuality"] = 0,
            ["r.LensFlareQuality"] = 0,
            ["r.SSR.Quality"] = 0,
            ["r.SubsurfaceScattering"] = 0,
        },
    },
}
