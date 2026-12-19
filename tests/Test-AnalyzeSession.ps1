#requires -Version 7.2
[CmdletBinding()]
param([switch]$RefreshFixtures)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$fixtureRoot = Join-Path $PSScriptRoot 'fixtures/analyze-session'
$analyzer = Join-Path (Split-Path -Parent $PSScriptRoot) 'tools/Analyze-Session.ps1'
$baseline = [ordered]@{
    'r.AmbientOcclusionLevels'=-1; 'r.BloomQuality'=4; 'r.DepthOfFieldQuality'=2
    'r.LensFlareQuality'=2; 'r.MotionBlurQuality'=4; 'r.SSR.Quality'=3
    'r.Shadow.CSM.MaxCascades'=10; 'r.Shadow.DistanceScale'=1
    'r.Shadow.MaxResolution'=2048; 'r.SubsurfaceScattering'=1
}
$profiles = @{ balanced_vr=@(2,4,0,0,0,2,4,0.85,2048,1); high_fps=@(0,2,0,0,0,0,2,0.7,1024,0) }
function Clone($Value) { return ConvertFrom-Json -InputObject (ConvertTo-Json -InputObject $Value -Depth 100 -Compress) -AsHashtable -Depth 100 -NoEnumerate }
function Profile([string]$Preset) {
    $result=[ordered]@{}; $i=0
    foreach($name in $baseline.Keys) { $result[$name]=$profiles[$Preset][$i]; $i++ }
    return $result
}
function Same([string]$Name,$Left,$Right) {
    if($Name -ceq 'r.Shadow.DistanceScale') { return [Math]::Abs($Left-$Right) -le [Math]::Max(0.0001,[Math]::Abs($Right)*0.00001) }
    return $Left -eq $Right
}
function Report($Expected,$Before,[switch]$Preflight) {
    $r=[ordered]@{ status=if($Preflight){'baseline_readback_matched'}else{'readback_matched'}; total=11; managed=10; skipped=1; skippedCvars=@('r.VolumetricFog')
        attempted=if($Preflight){0}else{10}; dispatched=if($Preflight){0}else{10}; verified=10; mismatches=0; changed=0; unchanged=0
        existenceVerified=$false; verificationScope='numeric_readback_equality_not_rendered_effect'; entries=@() }
    if($Preflight) { $r.unavailable=0 }
    foreach($name in $baseline.Keys) {
        $row=[ordered]@{name=$name; expected=$Expected[$name]; actual=$Expected[$name]; existenceVerified=$false}
        if($Preflight) { $row.status='baseline_readback_matched'; $row.zeroIsAmbiguous=$Expected[$name] -eq 0 }
        else {
            $row.before=$Before[$name]; $row.zeroIsAmbiguous=($row.before -eq 0 -and $row.actual -eq 0)
            if(Same $name $row.actual $row.before) { $row.status='readback_matched_unchanged'; $r.unchanged++ }
            else { $row.status='readback_matched_changed'; $r.changed++ }
        }
        $r.entries+=,$row
    }
    return $r
}
function State([string]$Preset,[string]$Kind,$LastReport) {
    $on=$Kind -eq 'on'; $pending=$Kind -eq 'pending'
    return [ordered]@{enabled=$on; preset=$Preset; lastStatus=if($on){'readback_matched_'+$Preset}elseif($pending){'rollback_retry_pending_dispatch_failed'}else{'baseline_readback_matched'}
        pendingRestore=$pending; restoreAttempts=if($pending){1}elseif($on){0}else{1}; baselinePreflightMatched=($on -or $pending)
        managedDirty=($on -or $pending); lastReport=$LastReport; allowCVarWrites=$true; baselineConfirmed=$true; reassertSeconds=30; rollbackRetrySeconds=2}
}
function Record([int]$Seq,[double]$Time,[string]$Event,$Payload,$World='world:0x1234') {
    $r=[ordered]@{schemaVersion=2;runId='votv-optimizer-0.1.4';sequence=$Seq;monotonicSeconds=$Time;clockSource='lua_os_clock_platform_dependent';event=$Event;payload=$Payload}
    if($null -ne $World) { $r.worldIdentity=$World }; return $r
}
function Snapshot($State,$Values) {
    $entries=@(); foreach($name in $baseline.Keys) {
        $entries+=,[ordered]@{name=$name;getter=if($name -eq 'r.Shadow.DistanceScale'){'GetConsoleVariableFloatValue'}else{'GetConsoleVariableIntValue'}
            existenceVerified=$false;value=$Values[$name];status='read_unverified_existence';zeroIsAmbiguous=($Values[$name] -eq 0)}
    }
    $entries+=,[ordered]@{name='r.VolumetricFog';getter='GetConsoleVariableIntValue';existenceVerified=$false;value=0;status='read_unverified_existence';zeroIsAmbiguous=$true}
    return [ordered]@{status='ready';worldName='level_01';optimizer=$State;profiler=[ordered]@{sampleCount=0;totalAcceptedSamples=0;pollIntervalCount=7;samplingMode='lua_poll_cadence_only';frameTiming='unavailable';timeBasis='lua_os_clock_platform_dependent';clockIsWallTimeVerified=$false}
        timing=[ordered]@{status='frame_delta_disabled';reason='native_crash_hotfix';engineFrameDelta=$false;nativeTimingCalls=$false;pollCadenceSource='lua_os_clock_platform_dependent';wallClockFallback=$false}
        cvarReadback=[ordered]@{status='read_unverified_existence';diagnosticOnly=$true;baselineUpdated=$false;existenceVerified=$false;total=11;readable=11;unavailable=0;entries=$entries};sceneAudit=[ordered]@{status='ok'}}
}
function Trace([string]$Preset='balanced_vr') {
    $profile=Profile $Preset
    $onReport=Report $profile $baseline; $onReport.baselinePreflight=Report $baseline $null -Preflight
    $offReport=Report $baseline $profile; $offReport.restoreReason='user_toggle_off'; $offReport.attempt=1
    $initial=State $Preset 'off' $null; $initial.lastStatus='not_applied'; $initial.restoreAttempts=0
    return ,@(
        (Record 1 0 'startup' ([ordered]@{optimizerEnabled=$false;profilerEnabled=$true;telemetryEnabled=$false;preset=$Preset;hotkeys=@{optimizerToggle='F10';snapshot='F4';telemetryToggle='F7'};frameTiming='disabled_native_crash_hotfix';pollTiming='lua_os_clock_poll_cadence_only';clockIsWallTimeVerified=$false;nativeTimingCalls=$false;wallClockFallback=$false}) $null),
        (Record 2 1 'world_changed' ([ordered]@{status='ready';reason='local_possession_verified';worldName='level_01'})),
        (Record 3 1 'capability_gap' ([ordered]@{capability='world_frame_delta';reason='disabled_native_crash_hotfix';pollCadenceOnly=$true;nativeTimingCalls=$false})),
        (Record 4 2 'snapshot' (Snapshot $initial $baseline)),
        (Record 5 3 'optimizer_toggle' ([ordered]@{dispatchAccepted=$true;report=$onReport;state=(State $Preset 'on' $onReport)})),
        (Record 6 7 'snapshot' (Snapshot (State $Preset 'on' $onReport) $profile)),
        (Record 7 10 'optimizer_toggle' ([ordered]@{dispatchAccepted=$true;report=$offReport;state=(State $Preset 'off' $offReport)})),
        (Record 8 14 'snapshot' (Snapshot (State $Preset 'off' $offReport) $baseline))
    )
}
function Renumber($Records) { $i=0; foreach($r in $Records) { if($r -is [System.Collections.IDictionary]) { $i++; $r.sequence=$i } }; return ,$Records }
function Partial($Expected,$Before,[int]$FailIndex=3) {
    $r=Report $Expected $Before; $r.status='dispatch_failed'; $r.failedCVar=$r.entries[$FailIndex].name
    $r.attempted=$FailIndex+1; $r.dispatched=$FailIndex; $r.verified=$FailIndex; $r.changed=0; $r.unchanged=0
    for($i=0;$i -lt 10;$i++) {
        if($i -lt $FailIndex) { if($r.entries[$i].status -eq 'readback_matched_changed'){$r.changed++}else{$r.unchanged++} }
        else { $r.entries[$i].Remove('actual'); $r.entries[$i].Remove('zeroIsAmbiguous'); $r.entries[$i].Remove('status') }
    }
    $r.entries[$FailIndex].status='dispatch_failed'; $r.entries[$FailIndex].reason='mock_failure'; return $r
}
function Partial-Values($Expected,$Before,[int]$Succeeded=3) {
    $result=Clone $Before; $i=0; foreach($name in $baseline.Keys) { if($i -lt $Succeeded){$result[$name]=$Expected[$name]}; $i++ }; return $result
}
$cases=[System.Collections.Generic.List[object]]::new()
function Case([string]$Name,$Records,[string]$Outcome='evidence_incomplete',[int]$Cycles=0,[string[]]$Codes=@(),[hashtable]$Extra=@{}) {
    $cases.Add([ordered]@{name=$Name;records=$Records;outcome=$Outcome;cycles=$Cycles;codes=$Codes;extra=$Extra})
}

if($RefreshFixtures) {
    $null=New-Item -ItemType Directory -Path $fixtureRoot -Force
    Case 'happy-balanced' (Trace) 'numeric_cycle_evidenced' 1 @() @{baselineSnapshots=2;restore=$true;sessions=1}
    Case 'happy-high-fps' (Trace 'high_fps') 'numeric_cycle_evidenced' 1 @() @{restore=$true;sessions=1}
    $t=Trace; foreach($r in $t){$r.monotonicSeconds=0}; Case 'equal-timestamps' $t 'numeric_cycle_evidenced' 1
    $a=Trace; $b=Trace 'high_fps'; Case 'two-independent-complete-sessions' ($a+$b) 'numeric_cycle_evidenced' 2 @() @{sessions=2;restore=$true}
    $t=Trace; $t[4].payload.report.entries[7].actual=0.85005; Case 'float-tolerance' $t 'numeric_cycle_evidenced' 1
    Case 'diagnostic-smoke' @((Trace)[0..3]) 'f10_not_observed' 0 @() @{baselineSnapshots=1;restore=$false;sessions=1}
    $t=Trace; $t[4].event='optimizer_update'; $t[4].payload.Remove('dispatchAccepted'); Case 'auto-apply-not-f10' $t 'f10_observed_no_complete_cycle' 0
    $t=Trace; Case 'missing-startup' @($t[1..7]) 'evidence_incomplete' 0 @('missing_startup')
    $t=Trace; foreach($r in $t){$r.schemaVersion=1}; Case 'legacy-schema1' $t 'evidence_incomplete' 0 @('wrong_schema')
    $t=Trace; $t[0].schemaVersion=3; Case 'unknown-schema' $t 'evidence_incomplete' 0 @('wrong_schema')
    $t=Trace; $t[0].schemaVersion='2'; Case 'string-schema' $t 'evidence_incomplete' 0 @('wrong_schema')
    $t=Trace; foreach($r in $t){$r.runId='votv-optimizer-0.1.3'}; Case 'wrong-version' $t 'evidence_incomplete' 0 @('wrong_version')
    $t=Trace; foreach($r in $t){$r.runId='unique-session-uuid'}; Case 'runid-not-session-id' $t 'evidence_incomplete' 0 @('wrong_version')
    $t=Trace; $t[4].payload.dispatchAccepted=$false; Case 'false-dispatch' $t 'evidence_incomplete' 0 @('inconsistent_dispatch')
    $t=Trace; $t[4].payload.Remove('dispatchAccepted'); Case 'missing-dispatch' $t 'evidence_incomplete' 0 @('missing_dispatch_flag')
    foreach($flagValue in @('missing','null','string-false')) {
        $t=Trace; if($flagValue -eq 'missing'){$t[6].payload.state.Remove('pendingRestore')}elseif($flagValue -eq 'null'){$t[6].payload.state.pendingRestore=$null}else{$t[6].payload.state.pendingRestore='false'}
        Case ('pending-flag-'+$flagValue) $t 'evidence_incomplete' 0 @('missing_boolean')
    }
    $t=Trace; $t[4].payload.state.allowCVarWrites=$false; Case 'write-gate-false' $t 'evidence_incomplete' 0 @('gates_disabled_unresolved_restore','inconsistent_readback_state')
    $t=Trace; $t[6].payload.state.Remove('managedDirty'); Case 'missing-dirty-flag' $t 'evidence_incomplete' 0 @('missing_boolean')
    $t=Trace; $t[4].payload.report.baselinePreflight.entries[1].Remove('actual'); Case 'unavailable-preflight-claim' $t 'evidence_incomplete' 0 @('missing_verified_preflight')
    foreach($failure in @('baseline_read_failed','baseline_mismatch')) {
        $t=Trace; $r=Report $baseline $null -Preflight; $r.status=$failure; $r.phase='baseline_preflight'; $r.verified=9; $r.failedCVar='r.BloomQuality'
        if($failure -eq 'baseline_read_failed'){$r.unavailable=1;$r.entries[1].Remove('actual');$r.entries[1].status='baseline_read_failed';$r.entries[1].reason='mock_read_failure'}else{$r.mismatches=1;$r.entries[1].actual=0;$r.entries[1].status='baseline_mismatch'}
        $state=State 'balanced_vr' 'off' $r; $state.lastStatus='failed_'+$failure; $state.restoreAttempts=0
        $t[4].payload=[ordered]@{dispatchAccepted=$false;report=$r;state=$state}
        Case ('rejected-'+$failure) @($t[0..4]) 'f10_observed_no_complete_cycle' 0 @('baseline_unavailable_or_mismatch') @{restore=$false}
    }
    $t=Trace; $t[4].payload.report.entries[0].actual=1; Case 'mismatched-on' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $p=Profile 'balanced_vr'; $r=Report $p $p; $r.baselinePreflight=Report $baseline $null -Preflight; $t[4].payload.report=$r; $t[4].payload.state.lastReport=$r
    Case 'unchanged-on' $t 'evidence_incomplete' 0 @('on_before_not_baseline','on_unchanged')
    $t=Trace; $t[4].payload.report.entries[7].actual='0.85'; Case 'numeric-string' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.entries[7].actual='0,85'; Case 'culture-decimal-string' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.entries[0].actual=$true; Case 'boolean-numeric' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.verified=11; Case 'forged-counter' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.changed=1; Case 'forged-changed-count' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.entries[1]=Clone $t[4].payload.report.entries[0]; Case 'duplicate-cvar-row' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.entries=@($t[4].payload.report.entries[0..8]); Case 'missing-cvar-row' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.entries[0].name='r.VolumetricFog'; Case 'fog-managed-row' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.skippedCvars=@('r.BloomQuality'); Case 'fog-not-excluded' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.entries[0].Remove('before'); Case 'missing-before' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[4].payload.report.entries[0].status='readback_matched_unchanged'; Case 'wrong-row-status' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    $t=Trace; $t[6].payload.report.entries[0].expected=0; $t[6].payload.report.entries[0].actual=0; Case 'wrong-restored-baseline' $t 'evidence_incomplete' 0 @('invalid_readback_claim')
    foreach($attack in @('missing-reason','zero-attempt','counter-mismatch','pending-success')) {
        $t=Trace
        switch($attack) {
            'missing-reason' {$t[6].payload.report.Remove('restoreReason')}
            'zero-attempt' {$t[6].payload.report.attempt=0;$t[6].payload.state.restoreAttempts=0}
            'counter-mismatch' {$t[6].payload.state.restoreAttempts=2}
            'pending-success' {$t[6].payload.report.retryPending=$true}
        }
        Case ('restore-'+$attack) $t 'evidence_incomplete' 0 @('missing_restore_metadata')
    }
    $t=Trace; $t[4].payload.report.Remove('baselinePreflight'); Case 'missing-preflight' $t 'evidence_incomplete' 0 @('missing_verified_preflight')
    $t=Trace; $t[4].payload.state.preset=@('balanced_vr'); Case 'array-preset' $t 'evidence_incomplete' 0 @('missing_state_text')
    $t=Trace; $t[6].payload.state.lastStatus=@('baseline_readback_matched'); Case 'array-last-status' $t 'evidence_incomplete' 0 @('missing_state_text')
    foreach($field in @('event','runId','worldIdentity')) {
        $t=Trace; $t[4][$field]=@($t[4][$field])
        Case ('array-envelope-'+$field.ToLowerInvariant()) $t 'evidence_incomplete' 0 @('invalid_envelope') @{lastSequence=8}
    }
    $t=Trace; $t[1].payload.previousIdentity=@('world:0x1234')
    Case 'array-previous-identity' $t 'evidence_incomplete' 0 @('invalid_world_transition') @{lastSequence=8}
    $t=Trace; $t[3].payload.cvarReadback.entries[0].status=@('read_unverified_existence')
    Case 'array-snapshot-row-status' $t 'evidence_incomplete' 0 @('invalid_snapshot_readback') @{lastSequence=8}
    $t=Trace; $t[4].sequence=@(5)
    Case 'array-sequence-then-valid' $t 'evidence_incomplete' 0 @('invalid_sequence','sequence_gap') @{lastSequence=8;diagnosticLines=@{invalid_sequence=5;sequence_gap=6}}
    $t=Trace; $t[4].monotonicSeconds=@(3)
    Case 'array-timestamp-then-valid' $t 'evidence_incomplete' 0 @('invalid_timestamp') @{lastSequence=8;diagnosticLines=@{invalid_timestamp=5}}
    $t=Trace; $t[4].payload.state.restoreAttempts=@{bad=1}
    Case 'map-restore-attempts' $t 'evidence_incomplete' 0 @('invalid_restore_attempts') @{lastSequence=8}
    $t=Trace; $t[5].payload.profiler.sampleCount=1; Case 'forbidden-frame-samples' $t 'evidence_incomplete' 0 @('unexpected_frame_samples')
    $t=Trace; for($i=5;$i -lt $t.Count;$i++){$t[$i].sequence++}; Case 'sequence-gap' $t 'evidence_incomplete' 0 @('sequence_gap')
    $t=Trace; for($i=5;$i -lt $t.Count;$i++){$t[$i].sequence-=5}; Case 'sequence-reset' $t 'evidence_incomplete' 0 @('sequence_reset','missing_startup') @{sessions=2}
    $t=Trace; $t[5].monotonicSeconds=2; Case 'time-regression' $t 'evidence_incomplete' 0 @('timestamp_regression','missing_startup')
    $t=Trace; $t[5]='[2026-11-28 22:10:00.000] [Lua] [VotVOptimizer:JSON] '+(ConvertTo-Json -InputObject $t[5] -Depth 100 -Compress)
    Case 'ue4ss-log-timestamp-regression' $t 'evidence_incomplete' 0 @('log_timestamp_regression','missing_startup') @{sessions=2;lastSequence=8;diagnosticLines=@{log_timestamp_regression=6}}
    $t=Trace; $t[4].worldIdentity='world:0x9999'; Case 'world-without-transition' $t 'evidence_incomplete' 0 @('world_without_transition')
    $a=Trace; $b=Trace; $mixed=@($a[0..4]) + @($b[0..3]) + @($b[6..7]); $mixed[9].sequence=5; $mixed[10].sequence=6
    Case 'mixed-sessions-reused-runid-pointer' $mixed 'evidence_incomplete' 0 @('unanchored_restore') @{sessions=2;unresolved=$true}
    $t=Trace; $worldLost=Record 6 4 'world_changed' ([ordered]@{previousIdentity='world:0x1234';status='menu';reason='world_unavailable'}) $null
    $worldBack=Record 7 5 'world_changed' ([ordered]@{status='ready';reason='local_possession_verified';worldName='level_01'})
    $w=@($t[0..4]) + @($worldLost,$worldBack) + @($t[6..7]); $w=Renumber $w
    Case 'world-loss-reused-pointer' $w 'f10_observed_no_complete_cycle' 0 @('world_lost_unresolved','cross_world_restore') @{restore=$true}
    $t=Trace; $t[1].payload.previousIdentity='stale-world'; Case 'wrong-previous-world' $t 'evidence_incomplete' 0 @('world_previous_mismatch')
    $t=Trace; $t[5].event='unknown_future_event'; Case 'unknown-event' $t 'evidence_incomplete' 0 @('unknown_event')
    $t=Trace; $t[5]=Record 6 7 'record_truncated' ([ordered]@{originalEvent='snapshot';reason='size_limit';originalBytes=50000;maxBytes=32768}) $null
    Case 'record-truncated' $t 'evidence_incomplete' 0 @('record_truncated')
    $t=Trace; $t[5].payload.sceneAudit.__truncatedFields=1; Case 'sanitized-truncation' $t 'evidence_incomplete' 0 @('sanitized_or_truncated')
    $t=Trace; Case 'logger-budget-exhausted' (@($t) + @('[VotVOptimizer] JSON log record budget reached; telemetry logging stopped')) 'evidence_incomplete' 0 @('logging_interrupted')
    $t=Trace; $t[5]='[VotVOptimizer:JSON] {"schemaVersion":2,"event":'; Case 'malformed-middle' $t 'evidence_incomplete' 0 @('malformed_json','sequence_gap') @{diagnosticLines=@{malformed_json=6;sequence_gap=7}}
    $t=Trace; $t[5]='[VotVOptimizer:JSON] {"schemaVersion":2,"schemaVersion":1}'; Case 'duplicate-json-key' $t 'evidence_incomplete' 0 @('malformed_json')
    $t=Trace; $t[5]='[VotVOptimizer:JSON] {"n":NaN}'; Case 'nan-json' $t 'evidence_incomplete' 0 @('malformed_json')
    $t=Trace; $t[5]='[VotVOptimizer:JSON] {"n":1e999}'; Case 'infinite-json' $t 'evidence_incomplete' 0 @('malformed_json')
    $t=Trace; $t[5]='[VotVOptimizer:JSON] {"monotonicSeconds":0,85}'; Case 'comma-decimal-json' $t 'evidence_incomplete' 0 @('malformed_json')
    Case 'empty' @() 'evidence_incomplete' 0 @('no_json_records')
    Case 'legacy-unstructured' @('[VotVOptimizer] startup 0.1.2','[VotVOptimizer] ready','[VotVOptimizer] optimizer enabled') 'evidence_incomplete' 0 @('no_json_records')
    Case 'missing-prefix' @('{"schemaVersion":2,"runId":"votv-optimizer-0.1.4","event":"startup"}') 'evidence_incomplete' 0 @('no_json_records')
    $t=Trace; $t[5]='[VotVOptimizer:JSON] []'; Case 'top-level-array' $t 'evidence_incomplete' 0 @('malformed_json')
    # Genuine partial profile failure, failed rollback, pending retry and recovery.
    $t=Trace; $p=Profile 'balanced_vr'; $mid=Partial-Values $p $baseline
    $failed=Partial $p $baseline; $failed.baselinePreflight=Report $baseline $null -Preflight
    $rb=Partial $baseline $mid 0; $rb.retryPending=$true; $rb.restoreReason='profile_apply_failed'; $rb.attempt=1
    $failed.rollback=$rb; $failed.rollbackReadbackMatched=$false; $pending=State 'balanced_vr' 'pending' $failed
    $t[4].payload=[ordered]@{dispatchAccepted=$false;report=$failed;state=$pending}
    Case 'partial-rollback-pending' @($t[0..4]) 'restore_unresolved' 0 @('partial_or_failed_apply') @{unresolved=$true;restore=$false}
    $missingPreflight=Clone @($t[0..4]); $missingPreflight[4].payload.report.Remove('baselinePreflight')
    Case 'partial-missing-baseline-preflight' $missingPreflight 'evidence_incomplete' 0 @('missing_verified_preflight') @{unresolved=$true}
    $badAttempt=Clone @($t[0..4]); $badAttempt[4].payload.report.attempted=@{bad=1}
    Case 'map-partial-attempted' $badAttempt 'evidence_incomplete' 0 @('invalid_failure_report') @{unresolved=$true}
    $restored=Report $baseline $mid; $restored.restoreReason='profile_apply_failed'; $restored.attempt=2
    $restoredState=State 'balanced_vr' 'off' $restored; $restoredState.restoreAttempts=2
    $update=Record 6 5 'optimizer_update' ([ordered]@{report=$restored;state=$restoredState})
    Case 'partial-rollback-recovered' (@($t[0..4])+@($update)) 'f10_observed_no_complete_cycle' 0 @('partial_or_failed_apply') @{unresolved=$false;restore=$true}
    $gateState=Clone $pending; $gateState.allowCVarWrites=$false; $gateState.lastStatus='rollback_retry_pending_allowCVarWrites_is_false'; $gateState.restoreAttempts=2
    $blocked=Record 6 5 'optimizer_update' ([ordered]@{report=@{status='allowCVarWrites_is_false';retryPending=$true;attempt=2};state=$gateState})
    Case 'gates-disabled-during-pending' (@($t[0..4])+@($blocked)) 'restore_unresolved' 0 @('gates_disabled_unresolved_restore') @{unresolved=$true}
    # Failed on whose immediate rollback succeeds; restoration is separate from on success.
    $t=Trace; $failed=Partial $p $baseline 0; $failed.status='readback_mismatch'; $failed.dispatched=1; $failed.mismatches=1; $failed.entries[0].actual=-1; $failed.entries[0].status='readback_mismatch'; $failed.entries[0].Remove('reason')
    $failed.baselinePreflight=Report $baseline $null -Preflight; $failed.rollback=Report $baseline $baseline; $failed.rollback.restoreReason='profile_apply_failed'; $failed.rollback.attempt=1; $failed.rollbackReadbackMatched=$true
    $t[4].payload=[ordered]@{dispatchAccepted=$false;report=$failed;state=(State 'balanced_vr' 'off' $failed)}
    Case 'failed-on-rollback-verified' @($t[0..4]) 'f10_observed_no_complete_cycle' 0 @('partial_or_failed_apply') @{restore=$true;unresolved=$false}
    # A real successful on followed by a failed off can close only after the observed retry.
    $t=Trace; $p=Profile 'balanced_vr'; $mid=Partial-Values $baseline $p
    $failedOff=Partial $baseline $p; $failedOff.retryPending=$true; $failedOff.restoreReason='user_toggle_off'; $failedOff.attempt=1
    $t[6].payload=[ordered]@{dispatchAccepted=$false;report=$failedOff;state=(State 'balanced_vr' 'pending' $failedOff)}
    Case 'off-retry-unresolved' @($t[0..6]) 'restore_unresolved' 0 @('partial_or_failed_apply') @{restore=$false;unresolved=$true}
    $r=Report $baseline $mid; $r.restoreReason='user_toggle_off'; $r.attempt=2
    $restoredState=State 'balanced_vr' 'off' $r; $restoredState.restoreAttempts=2
    $update=Record 8 12 'optimizer_update' ([ordered]@{report=$r;state=$restoredState})
    Case 'off-retry-recovered' (@($t[0..6])+@($update)) 'numeric_cycle_evidenced' 1 @('partial_or_failed_apply') @{restore=$true;unresolved=$false}
    $retryToggle=Record 8 11 'optimizer_toggle' ([ordered]@{dispatchAccepted=$true;report=$r;state=$restoredState})
    Case 'off-explicit-f10-retry-recovered' (@($t[0..6])+@($retryToggle)) 'numeric_cycle_evidenced' 1 @('partial_or_failed_apply') @{restore=$true;unresolved=$false;lastIntent='restore_retry'}
    $unknownOff=Trace; $unknownOff[6].schemaVersion=99
    Case 'unknown-schema-off-keeps-pending' @($unknownOff[0..6]) 'evidence_incomplete' 0 @('wrong_schema') @{unresolved=$true;restore=$false}
    # Reassert failure with successful rollback must clear the first open-on chain.
    $t=Trace; $p=Profile 'balanced_vr'; $failed=Partial $p $p
    $failed.rollback=Report $baseline $p; $failed.rollback.restoreReason='profile_apply_failed'; $failed.rollback.attempt=1; $failed.rollbackReadbackMatched=$true
    $rollbackState=State 'balanced_vr' 'off' $failed
    $reassert=Record 6 33 'optimizer_update' ([ordered]@{report=$failed;state=$rollbackState})
    $again=Clone $t[4]; $again.sequence=7; $again.monotonicSeconds=40; $again.payload.state.restoreAttempts=1
    $againOff=Clone $t[6]; $againOff.sequence=8; $againOff.monotonicSeconds=50; $againOff.payload.report.attempt=2; $againOff.payload.state.restoreAttempts=2
    Case 'reassert-rollback-on-off' (@($t[0..4])+@($reassert,$again,$againOff)) 'numeric_cycle_evidenced' 1 @('partial_or_failed_apply') @{restore=$true;unresolved=$false;rawCycles=2;nonF10Cycles=1}
    # Reassert prewrite failure can still require rollback because prior managed state is dirty.
    $t=Trace; $failed=Report $p $p; $failed.status='prewrite_read_failed'; $failed.failedCVar='r.BloomQuality'
    $failed.attempted=0;$failed.dispatched=0;$failed.verified=0;$failed.changed=0;$failed.unchanged=0
    for($i=0;$i -lt 10;$i++) {
        $failed.entries[$i].Remove('actual');$failed.entries[$i].Remove('status');$failed.entries[$i].Remove('zeroIsAmbiguous')
        if($i -ge 1){$failed.entries[$i].Remove('before')}
    }
    $failed.entries[1].status='prewrite_read_failed';$failed.entries[1].reason='cvar_read_unavailable'
    $failed.rollback=Report $baseline $p;$failed.rollback.restoreReason='profile_apply_failed';$failed.rollback.attempt=1;$failed.rollbackReadbackMatched=$true
    $reassert=Record 6 33 'optimizer_update' ([ordered]@{report=$failed;state=(State 'balanced_vr' 'off' $failed)})
    Case 'reassert-prewrite-rollback' (@($t[0..4])+@($reassert)) 'f10_observed_no_complete_cycle' 0 @('partial_or_failed_apply') @{restore=$true;unresolved=$false;rawCycles=1;nonF10Cycles=1}
    # Gate disable while active triggers auto restore; a later restored update is not F10-off evidence.
    $t=Trace; $pending=State 'balanced_vr' 'pending' $null;$pending.allowCVarWrites=$false;$pending.lastStatus='rollback_retry_pending_allowCVarWrites_is_false'
    $pending.restoreReason='allowCVarWrites_is_false'
    $gateUpdate=Record 6 4 'optimizer_update' ([ordered]@{report=@{status='allowCVarWrites_is_false';retryPending=$true;attempt=1};state=$pending})
    $restored=Report $baseline $p;$restored.restoreReason='allowCVarWrites_is_false';$restored.attempt=2
    $restoredState=State 'balanced_vr' 'off' $restored;$restoredState.restoreAttempts=2
    $restoredUpdate=Record 7 6 'optimizer_update' ([ordered]@{report=$restored;state=$restoredState})
    Case 'auto-gate-restore-no-f10-off' (@($t[0..4])+@($gateUpdate,$restoredUpdate)) 'f10_observed_no_complete_cycle' 0 @('gates_disabled_unresolved_restore') @{restore=$true;unresolved=$false;rawCycles=1;nonF10Cycles=1}
    $t=Trace; $offOnly=@($t[0..3])+@($t[6]); $offOnly=Renumber $offOnly
    Case 'unanchored-off' $offOnly 'evidence_incomplete' 0 @('unanchored_restore') @{restore=$false}
    $manifest=@(); foreach($case in $cases) {
        $lines=[System.Collections.Generic.List[string]]::new(); $lineIndex=0
        foreach($record in $case.records) {
            $lineIndex++; if($record -is [string]){$lines.Add($record)}else{
                $lines.Add(('[2026-11-28 22:11:{0:00}.000] [Lua] [VotVOptimizer:JSON] ' -f ($lineIndex % 60))+(ConvertTo-Json -InputObject $record -Depth 100 -Compress))
            }
        }
        $content=if($lines.Count -eq 0){''}else{($lines -join [Environment]::NewLine)+[Environment]::NewLine}
        [System.IO.File]::WriteAllText((Join-Path $fixtureRoot ($case.name+'.log')),$content,[System.Text.UTF8Encoding]::new($false))
        $manifest+=,[ordered]@{name=$case.name;outcome=$case.outcome;cycles=$case.cycles;codes=$case.codes;extra=$case.extra}
    }
    [System.IO.File]::WriteAllText((Join-Path $fixtureRoot 'cases.json'),(ConvertTo-Json -InputObject $manifest -Depth 20)+[Environment]::NewLine,[System.Text.UTF8Encoding]::new($false))
}

$manifest=ConvertFrom-Json -InputObject (Get-Content -LiteralPath (Join-Path $fixtureRoot 'cases.json') -Raw) -AsHashtable
$failures=[System.Collections.Generic.List[string]]::new(); $checks=0
function Assert([bool]$Condition,[string]$Message) {
    $script:checks++; if(-not $Condition){$failures.Add($Message)}
}
$fixtureHashes=@{}; foreach($file in Get-ChildItem -LiteralPath $fixtureRoot -File){$fixtureHashes[$file.FullName]=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash}
foreach($case in $manifest) {
    $path=Join-Path $fixtureRoot ($case.name+'.log')
    try {
        $r=& $analyzer -LogPath $path -EvidenceKind SyntheticFixture
        Assert ($r.outcome -ceq $case.outcome) "$($case.name): outcome '$($r.outcome)' expected '$($case.outcome)'"
        Assert ($r.verifiedNumericCycles -eq $case.cycles) "$($case.name): cycles $($r.verifiedNumericCycles) expected $($case.cycles)"
        Assert ($r.evidenceKind -ceq 'SyntheticFixture') "$($case.name): synthetic label missing"
        Assert ($r.semantics.runtimeAcceptance -eq $false -and $r.semantics.hmdAcceptance -eq $false -and $r.semantics.performanceMeasured -eq $false -and $r.semantics.pollCadenceIsFps -eq $false) "$($case.name): acceptance/performance semantics"
        $codes=@($r.diagnostics | ForEach-Object code)
        foreach($code in $case.codes){Assert ($code -cin $codes) "$($case.name): missing diagnostic $code"}
        foreach($d in $r.diagnostics){Assert ($d.line -is [int] -and $d.line -ge 0 -and $d.line -le $r.input.lines) "$($case.name): diagnostic line missing or outside capture"}
        if($case.extra.Contains('diagnosticLines')){
            foreach($code in $case.extra.diagnosticLines.Keys){Assert (@($r.diagnostics | Where-Object { $_.code -ceq $code -and $_.line -eq $case.extra.diagnosticLines[$code] }).Count -gt 0) "$($case.name): physical line diagnostic for $code"}
        }
        if($case.extra.Contains('sessions')){Assert (@($r.sessions).Count -eq $case.extra.sessions) "$($case.name): session count"}
        if($case.extra.Contains('lastSequence')){Assert ($r.sessions[-1].lastSequence -eq $case.extra.lastSequence) "$($case.name): valid records after shape error were not processed"}
        if($case.extra.Contains('lastIntent')){Assert ($r.sessions[-1].attempts[-1].intent -ceq $case.extra.lastIntent) "$($case.name): retry intent not recognized"}
        if($case.extra.Contains('rawCycles')){Assert (@($r.sessions | ForEach-Object cycles).Count -eq $case.extra.rawCycles) "$($case.name): numeric restore chain count"}
        if($case.extra.Contains('nonF10Cycles')){Assert (@($r.sessions | ForEach-Object cycles | Where-Object { -not $_.f10OffObserved }).Count -eq $case.extra.nonF10Cycles) "$($case.name): non-F10 restore chain count"}
        if($case.extra.Contains('unresolved')){Assert ($r.unresolvedRestore -eq $case.extra.unresolved) "$($case.name): unresolvedRestore"}
        if($case.extra.Contains('restore')){
            $restored=@($r.sessions | ForEach-Object attempts | Where-Object restoreReadbackVerified).Count -gt 0
            Assert ($restored -eq $case.extra.restore) "$($case.name): restore readback verification"
        }
        if($case.extra.Contains('baselineSnapshots')){
            $snapshots=@($r.sessions | ForEach-Object snapshots | Where-Object baselineNumericMatches -eq 10)
            Assert ($snapshots.Count -eq $case.extra.baselineSnapshots) "$($case.name): expected $($case.extra.baselineSnapshots) diagnostic snapshots with ten production-shape baseline rows, got $($snapshots.Count)"
        }
        if($case.cycles -eq 0){Assert ($r.verifiedNumericCycles -eq 0) "$($case.name): forbidden false complete cycle"}
        if($case.outcome -eq 'evidence_incomplete'){Assert (-not $r.evidenceComplete) "$($case.name): incompleteness not propagated"}
        if($case.name -eq 'diagnostic-smoke'){
            Assert ($r.f10Observation -ceq 'F10 not observed') 'Diagnostic smoke must explicitly say F10 not observed'
            Assert ($r.restoreObservation -ceq 'restore not tested / not verified') 'Diagnostic smoke must explicitly leave restore untested'
        }
    }catch{$failures.Add("$($case.name): threw $($_.Exception.Message)")}
}

# Culture-independent JSON numbers, input immutability, and explicit report-path protections.
$culture=[System.Threading.Thread]::CurrentThread.CurrentCulture
$uiCulture=[System.Threading.Thread]::CurrentThread.CurrentUICulture
try{
    [System.Threading.Thread]::CurrentThread.CurrentCulture=[System.Globalization.CultureInfo]::GetCultureInfo('ru-RU')
    [System.Threading.Thread]::CurrentThread.CurrentUICulture=[System.Globalization.CultureInfo]::GetCultureInfo('ru-RU')
    $r=& $analyzer -LogPath (Join-Path $fixtureRoot 'happy-balanced.log') -EvidenceKind SyntheticFixture
    Assert ($r.outcome -ceq 'numeric_cycle_evidenced' -and $r.verifiedNumericCycles -eq 1) 'ru-RU invariant decimal parsing failed'
}catch{$failures.Add('ru-RU: '+$_.Exception.Message)}finally{
    [System.Threading.Thread]::CurrentThread.CurrentCulture=$culture; [System.Threading.Thread]::CurrentThread.CurrentUICulture=$uiCulture
}
$scratch=Join-Path $fixtureRoot ('.test-run-'+[guid]::NewGuid().ToString('N')); $null=New-Item -ItemType Directory -Path $scratch
$created=[System.Collections.Generic.List[string]]::new()
try {
    $inputPath=Join-Path $fixtureRoot 'happy-balanced.log'; $reportPath=Join-Path $scratch 'explicit-report.json'
    $beforeCount=@(Get-ChildItem -LiteralPath $scratch -File).Count
    $r=& $analyzer -LogPath $inputPath -EvidenceKind SyntheticFixture
    Assert (@(Get-ChildItem -LiteralPath $scratch -File).Count -eq $beforeCount) 'No ReportPath must write no file'
    $r=& $analyzer -LogPath $inputPath -ReportPath $reportPath -EvidenceKind SyntheticFixture; $created.Add($reportPath)
    Assert (Test-Path -LiteralPath $reportPath -PathType Leaf) 'Explicit report was not written'
    $saved=ConvertFrom-Json -InputObject (Get-Content -LiteralPath $reportPath -Raw) -AsHashtable
    Assert ($saved.outcome -ceq $r.outcome -and $saved.evidenceKind -ceq 'SyntheticFixture' -and $saved.verifiedNumericCycles -eq 1) 'Written report mismatch'
    $reportHash=(Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash
    $threw=$false; try{$null=& $analyzer -LogPath $inputPath -ReportPath $reportPath -EvidenceKind SyntheticFixture}catch{$threw=$_.Exception.Message -like '*already exists*'}
    Assert $threw 'Existing ReportPath must be rejected'
    Assert ((Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash -ceq $reportHash) 'Existing report was changed'
    $threw=$false; try{$null=& $analyzer -LogPath $inputPath -ReportPath $inputPath}catch{$threw=$_.Exception.Message -like '*input log*'}
    Assert $threw 'ReportPath equal to LogPath must be rejected'
    $threw=$false; try{$null=& $analyzer -LogPath $inputPath -ReportPath '   '}catch{$threw=$true}
    Assert $threw 'Whitespace ReportPath must be rejected'
    $threw=$false; try{$null=& $analyzer -LogPath $inputPath -ReportPath (Join-Path $scratch 'missing-parent/report.json')}catch{$threw=$_.Exception.Message -like '*parent directory*'}
    Assert $threw 'Missing report parent must be rejected without creation'
    Assert (-not (Test-Path -LiteralPath (Join-Path $scratch 'missing-parent'))) 'Analyzer created an unrequested report directory'
    $threw=$false; try{$null=& $analyzer -LogPath $scratch}catch{$threw=$_.Exception.Message -like '*file*'}
    Assert $threw 'Directory LogPath must be rejected'
    $threw=$false; try{$null=& $analyzer -LogPath (Join-Path $scratch 'missing.log')}catch{$threw=$true}
    Assert $threw 'Missing LogPath must be rejected'
}catch{$failures.Add('Report-path verification: '+$_.Exception.Message)}finally{
    foreach($path in $created){if(Test-Path -LiteralPath $path){Remove-Item -LiteralPath $path}}
    if((Test-Path -LiteralPath $scratch) -and @(Get-ChildItem -LiteralPath $scratch -Force).Count -eq 0){Remove-Item -LiteralPath $scratch}
}
foreach($path in $fixtureHashes.Keys){Assert ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ceq $fixtureHashes[$path]) "Input fixture changed: $path"}
Write-Output "Offline analyzer checks: $checks; synthetic fixtures: $($manifest.Count); failures: $($failures.Count)."
if($failures.Count -gt 0){$failures | ForEach-Object { Write-Output ('FAIL: '+$_) }; throw 'Offline analyzer tests failed; these are synthetic checks, not runtime/HMD acceptance.'}
Write-Output 'PASS: synthetic analyzer assertions and read-only/report-path checks only; runtime/HMD/performance acceptance remains open.'
