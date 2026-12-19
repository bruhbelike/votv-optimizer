#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LogPath,
    [string]$ReportPath,
    [ValidateSet('RealLog', 'SyntheticFixture')][string]$EvidenceKind = 'RealLog'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$prefix = '[VotVOptimizer:JSON]'
$versionId = 'votv-optimizer-0.1.4'
$baseline = [ordered]@{
    'r.AmbientOcclusionLevels' = -1; 'r.BloomQuality' = 4; 'r.DepthOfFieldQuality' = 2
    'r.LensFlareQuality' = 2; 'r.MotionBlurQuality' = 4; 'r.SSR.Quality' = 3
    'r.Shadow.CSM.MaxCascades' = 10; 'r.Shadow.DistanceScale' = 1
    'r.Shadow.MaxResolution' = 2048; 'r.SubsurfaceScattering' = 1
}
$profiles = @{
    balanced_vr = @(2,4,0,0,0,2,4,0.85,2048,1)
    high_fps = @(0,2,0,0,0,0,2,0.7,1024,0)
}
$ctx = @{ sessions = [System.Collections.Generic.List[object]]::new()
    diagnostics = [System.Collections.Generic.List[object]]::new(); current = $null; line = 0; records = 0 }

function Is-Map($Value) { return $Value -is [System.Collections.IDictionary] }
function Field($Value, [string]$Name) {
    if ((Is-Map $Value) -and $Value.Contains($Name)) { return ,$Value[$Name] }
    return $null
}
function Is-Number($Value) {
    return ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int32] -or
        $Value -is [int64] -or $Value -is [decimal] -or $Value -is [double] -or $Value -is [single]) -and
        -not [double]::IsNaN([double]$Value) -and -not [double]::IsInfinity([double]$Value)
}
function Is-Count($Value) { return (Is-Number $Value) -and $Value -ge 0 -and $Value % 1 -eq 0 }
function Is-Flag($Value, [bool]$Expected) { return $Value -is [bool] -and $Value -eq $Expected }
function Text-Is($Value, [string]$Expected) { return $Value -is [string] -and $Value -ceq $Expected }
function Matches([string]$Name, $Actual, $Expected) {
    if (-not (Is-Number $Actual) -or -not (Is-Number $Expected)) { return $false }
    if ($Name -ceq 'r.Shadow.DistanceScale') {
        return [math]::Abs($Actual - $Expected) -le [math]::Max(0.0001, [math]::Abs($Expected) * 0.00001)
    }
    return $Actual % 1 -eq 0 -and $Expected % 1 -eq 0 -and $Actual -eq $Expected
}
function Note([string]$Code, [string]$Message, [string]$Severity = 'incomplete') {
    $sid = if ($null -ne $ctx.current) { $ctx.current.id } else { $null }
    $null = $ctx.diagnostics.Add([ordered]@{ line = $ctx.line; session = $sid; severity = $Severity; code = $Code; message = $Message })
    if ($Severity -eq 'incomplete' -and $null -ne $ctx.current) { $ctx.current.incomplete = $true }
}
function New-Session([string]$Reason, [bool]$Startup) {
    $session = [ordered]@{ id = $ctx.sessions.Count + 1; startLine = $ctx.line; endLine = $ctx.line
        boundary = $Reason; startupObserved = $Startup; incomplete = -not $Startup
        lastSequence = $null; lastTimestamp = $null; lastLogTimestamp = $null; currentWorld = $null; currentReady = $false; worldEpoch = 0
        worlds = [System.Collections.Generic.List[object]]::new(); records = [System.Collections.Generic.List[object]]::new()
        attempts = [System.Collections.Generic.List[object]]::new(); cycles = [System.Collections.Generic.List[object]]::new()
        snapshots = [System.Collections.Generic.List[object]]::new(); openOn = $null; restoreOutstanding = $false
        lastState = $null; startupOptimizerEnabled = $null; lastRestoreAttempts = 0; f10Count = 0; worldInterrupted = $false }
    $null = $ctx.sessions.Add($session); $ctx.current = $session
    if (-not $Startup) { Note 'missing_startup' 'Segment has no observed startup; it cannot inherit evidence from another segment.' }
}
function Check-JsonElement($Element) {
    if ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
        $keys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($p in $Element.EnumerateObject()) {
            if (-not $keys.Add($p.Name)) { throw "Duplicate JSON key: $($p.Name)" }
            Check-JsonElement $p.Value
        }
    } elseif ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
        foreach ($v in $Element.EnumerateArray()) { Check-JsonElement $v }
    } elseif ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Number) {
        $number = $Element.GetDouble()
        if ([double]::IsInfinity($number) -or [double]::IsNaN($number)) { throw 'Non-finite JSON number.' }
    }
}
function Expected-Profile([string]$Preset) {
    if ($profiles.Keys -cnotcontains $Preset) { return $null }
    $values = [ordered]@{}; $index = 0
    foreach ($name in $baseline.Keys) { $values[$name] = $profiles[$Preset][$index]; $index++ }
    return $values
}
function Check-Report($Report, $Expected, [bool]$Preflight = $false) {
    $errors = [System.Collections.Generic.List[string]]::new()
    if (-not (Is-Map $Report) -or -not (Is-Map $Expected)) {
        return [ordered]@{ valid = $false; errors = @('missing report or unsupported preset'); rows = @(); changed = 0; unchanged = 0 }
    }
    $status = if ($Preflight) { 'baseline_readback_matched' } else { 'readback_matched' }
    if (-not (Text-Is (Field $Report 'status') $status)) { $null = $errors.Add("status must be $status") }
    foreach ($pair in @(@('total',11),@('managed',10),@('skipped',1),@('verified',10),@('mismatches',0))) {
        $value = Field $Report $pair[0]
        if (-not (Is-Count $value) -or $value -ne $pair[1]) { $null = $errors.Add("invalid counter $($pair[0])") }
    }
    foreach ($name in @('attempted','dispatched')) {
        $expectedCount = if ($Preflight) { 0 } else { 10 }
        $value = Field $Report $name
        if (-not (Is-Count $value) -or $value -ne $expectedCount) { $null = $errors.Add("invalid counter $name") }
    }
    $skipped = Field $Report 'skippedCvars'
    if ($skipped -isnot [array] -or $skipped.Count -ne 1 -or -not (Text-Is $skipped[0] 'r.VolumetricFog')) {
        $null = $errors.Add('fog must be the sole excluded CVar')
    }
    if (-not (Is-Flag (Field $Report 'existenceVerified') $false) -or
        -not (Text-Is (Field $Report 'verificationScope') 'numeric_readback_equality_not_rendered_effect')) {
        $null = $errors.Add('missing numeric-only verification scope / explicit existenceVerified=false')
    }
    if ($Preflight -and (-not (Is-Count (Field $Report 'unavailable')) -or (Field $Report 'unavailable') -ne 0)) {
        $null = $errors.Add('baseline readback unavailable')
    }
    $entries = Field $Report 'entries'; $rows = [System.Collections.Generic.List[object]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $changed = 0; $unchanged = 0
    if ($entries -isnot [array] -or $entries.Count -ne 10) { $null = $errors.Add('exactly ten managed rows required') }
    foreach ($row in @($entries)) {
        $name = Field $row 'name'
        if ($name -isnot [string] -or $baseline.Keys -cnotcontains $name -or -not $seen.Add($name)) {
            $null = $errors.Add('unknown, duplicate or missing managed row name'); continue
        }
        $actual = Field $row 'actual'; $expectedValue = Field $row 'expected'; $before = Field $row 'before'
        if (-not (Matches $name $expectedValue $Expected[$name]) -or -not (Matches $name $actual $expectedValue)) {
            $null = $errors.Add("$name expected/actual mismatch or nonnumeric value")
        }
        if (-not (Is-Flag (Field $row 'existenceVerified') $false)) { $null = $errors.Add("$name missing existenceVerified=false") }
        if ($Preflight) {
            if (-not (Text-Is (Field $row 'status') 'baseline_readback_matched')) { $null = $errors.Add("$name baseline status mismatch") }
        } else {
            if (-not (Is-Number $before) -or ($name -cne 'r.Shadow.DistanceScale' -and $before % 1 -ne 0)) { $null = $errors.Add("$name missing/invalid before") }
            $equal = Matches $name $actual $before
            $rowStatus = if ($equal) { $unchanged++; 'readback_matched_unchanged' } else { $changed++; 'readback_matched_changed' }
            if (-not (Text-Is (Field $row 'status') $rowStatus)) { $null = $errors.Add("$name changed/unchanged status mismatch") }
        }
        $null = $rows.Add([ordered]@{ name = $name; before = $before; expected = $expectedValue; actual = $actual; status = Field $row 'status' })
    }
    foreach ($pair in @(@('changed',$changed),@('unchanged',$unchanged))) {
        $value = Field $Report $pair[0]
        if (-not (Is-Count $value) -or $value -ne $pair[1]) { $null = $errors.Add("invalid recomputed $($pair[0])") }
    }
    return [ordered]@{ valid = $errors.Count -eq 0; errors = @($errors.ToArray()); rows = @($rows.ToArray()); changed = $changed; unchanged = $unchanged }
}
function State-Flags($State) {
    $ok = $true
    foreach ($name in @('enabled','pendingRestore','managedDirty','baselinePreflightMatched','allowCVarWrites','baselineConfirmed')) {
        if ((Field $State $name) -isnot [bool]) { Note 'missing_boolean' "Optimizer state.$name must be an explicit Boolean."; $ok = $false }
    }
    foreach ($name in @('preset','lastStatus')) {
        if ((Field $State $name) -isnot [string]) { Note 'missing_state_text' "Optimizer state.$name must be a scalar string."; $ok = $false }
    }
    return $ok
}
function Check-Failure($Report, $Expected, [bool]$BaselineFailure) {
    $errors = [System.Collections.Generic.List[string]]::new()
    $status = Field $Report 'status'; $entries = Field $Report 'entries'
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $verified = 0; $changed = 0; $unchanged = 0; $mismatches = 0; $unavailable = 0; $failedRows = 0
    if (-not (Is-Map $Expected)) { $null = $errors.Add('unsupported target preset'); $Expected = $baseline }
    foreach ($pair in @(@('total',11),@('managed',10),@('skipped',1))) {
        $v = Field $Report $pair[0]
        if (-not (Is-Count $v) -or $v -ne $pair[1]) { $null = $errors.Add("invalid $($pair[0])") }
    }
    $skip = Field $Report 'skippedCvars'
    if ($skip -isnot [array] -or $skip.Count -ne 1 -or -not (Text-Is $skip[0] 'r.VolumetricFog')) { $null = $errors.Add('fog exclusion absent') }
    if ($entries -isnot [array] -or $entries.Count -ne 10) { $null = $errors.Add('ten preallocated managed rows required') }
    foreach ($row in @($entries)) {
        $name = Field $row 'name'
        if ($name -isnot [string] -or $baseline.Keys -cnotcontains $name -or -not $seen.Add($name)) { $null = $errors.Add('invalid/duplicate row name'); continue }
        if (-not (Matches $name (Field $row 'expected') $Expected[$name])) { $null = $errors.Add("$name target mismatch") }
        $rowStatus = Field $row 'status'; $actual = Field $row 'actual'; $before = Field $row 'before'
        if ($BaselineFailure) {
            if (Text-Is $rowStatus 'baseline_readback_matched') {
                $verified++
                if (-not (Matches $name $actual $Expected[$name])) { $null = $errors.Add("$name unproved baseline match") }
            } elseif (Text-Is $rowStatus 'baseline_mismatch') {
                $mismatches++
                if (-not (Is-Number $actual) -or (Matches $name $actual $Expected[$name])) { $null = $errors.Add("$name invalid mismatch") }
            } elseif (Text-Is $rowStatus 'baseline_read_failed') { $unavailable++ }
            else { $null = $errors.Add("$name unknown baseline row status") }
        } elseif ($rowStatus -is [string] -and $rowStatus -cin @('readback_matched_changed','readback_matched_unchanged')) {
            $verified++
            if ($failedRows -gt 0 -or -not (Matches $name $actual (Field $row 'expected')) -or -not (Is-Number $before)) { $null = $errors.Add("$name invalid verified prefix row") }
            $same = Matches $name $actual $before
            if ($same) { $unchanged++ } else { $changed++ }
            if ($same -ne (Text-Is $rowStatus 'readback_matched_unchanged')) { $null = $errors.Add("$name change status mismatch") }
        } elseif ($rowStatus -is [string] -and $rowStatus -cin @('dispatch_failed','postwrite_read_failed','readback_mismatch','prewrite_read_failed')) {
            $failedRows++
            if (-not (Text-Is $rowStatus $status) -or -not (Text-Is (Field $Report 'failedCVar') $name)) { $null = $errors.Add('failed row/header mismatch') }
            if ($rowStatus -ceq 'readback_mismatch') {
                $mismatches++
                if (-not (Is-Number $actual) -or (Matches $name $actual (Field $row 'expected'))) { $null = $errors.Add('invalid mismatch actual') }
            }
        } elseif ($null -ne $rowStatus) { $null = $errors.Add('unknown apply row status') }
    }
    $expectedAttempted = if ($BaselineFailure -or $status -ceq 'prewrite_read_failed') { 0 } else { $verified + 1 }
    $expectedDispatched = if ($BaselineFailure -or $status -ceq 'prewrite_read_failed') { 0 }
        elseif ($status -ceq 'dispatch_failed') { $verified } else { $verified + 1 }
    foreach ($pair in @(@('attempted',$expectedAttempted),@('dispatched',$expectedDispatched),@('verified',$verified),
        @('changed',$changed),@('unchanged',$unchanged),@('mismatches',$mismatches))) {
        $v = Field $Report $pair[0]
        if (-not (Is-Count $v) -or $v -ne $pair[1]) { $null = $errors.Add("inconsistent failure $($pair[0])") }
    }
    if ($BaselineFailure) {
        if (-not (Is-Count (Field $Report 'unavailable')) -or (Field $Report 'unavailable') -ne $unavailable -or
            $unavailable + $mismatches -eq 0) { $null = $errors.Add('inconsistent baseline failure') }
    } elseif ($failedRows -ne 1) { $null = $errors.Add('one failed apply row required') }
    if ($errors.Count -gt 0) { Note 'invalid_failure_report' ($errors -join '; ') }
    return $errors.Count -eq 0
}
function Check-State($State, [bool]$On) {
    if ($On) {
        return (Is-Flag (Field $State 'enabled') $true) -and (Is-Flag (Field $State 'pendingRestore') $false) -and
            (Is-Flag (Field $State 'managedDirty') $true) -and (Is-Flag (Field $State 'baselinePreflightMatched') $true) -and
            (Text-Is (Field $State 'lastStatus') ('readback_matched_' + (Field $State 'preset')))
    }
    return (Is-Flag (Field $State 'enabled') $false) -and (Is-Flag (Field $State 'pendingRestore') $false) -and
        (Is-Flag (Field $State 'managedDirty') $false) -and (Is-Flag (Field $State 'baselinePreflightMatched') $false) -and
        (Text-Is (Field $State 'lastStatus') 'baseline_readback_matched')
}
function Restore-Metadata($Report, $State) {
    $reason = Field $Report 'restoreReason'; $attempt = Field $Report 'attempt'
    $known = @('user_toggle_off','profile_apply_failed','profile_gate_failed','allowCVarWrites_is_false',
        'baseline_not_confirmed','invalid_cvar_config')
    return $reason -is [string] -and $known -ccontains $reason -and (Is-Count $attempt) -and $attempt -gt 0 -and
        (Is-Count (Field $State 'restoreAttempts')) -and (Field $State 'restoreAttempts') -eq $attempt -and
        ($null -eq (Field $Report 'retryPending') -or (Is-Flag (Field $Report 'retryPending') $false))
}
function Check-SnapshotReads($Reads) {
    $errors = [System.Collections.Generic.List[string]]::new()
    $rows = Field $Reads 'entries'; $matched = 0; $readable = 0; $unavailable = 0
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    if ($rows -isnot [array] -or $rows.Count -ne 11) { $null = $errors.Add('snapshot needs eleven diagnostic rows') }
    foreach ($row in @($rows)) {
        $name = Field $row 'name'
        if ($name -isnot [string] -or ($baseline.Keys -cnotcontains $name -and $name -cne 'r.VolumetricFog') -or -not $seen.Add($name)) {
            $null = $errors.Add('unknown/duplicate diagnostic row name'); continue
        }
        $status = Field $row 'status'
        if ($status -isnot [string]) { $null = $errors.Add("$name missing scalar readback status"); continue }
        if ($status -ceq 'read_unverified_existence') {
            $readable++; $value = Field $row 'value'
            if (-not (Is-Number $value) -or ($name -cne 'r.Shadow.DistanceScale' -and $value % 1 -ne 0)) { $null = $errors.Add("$name invalid diagnostic value") }
            if ($baseline.Keys -ccontains $name -and (Matches $name $value $baseline[$name])) { $matched++ }
        } else { $unavailable++ }
    }
    foreach ($pair in @(@('total',11),@('readable',$readable),@('unavailable',$unavailable))) {
        $v = Field $Reads $pair[0]
        if (-not (Is-Count $v) -or $v -ne $pair[1]) { $null = $errors.Add("invalid diagnostic $($pair[0])") }
    }
    if (-not (Is-Flag (Field $Reads 'diagnosticOnly') $true) -or
        -not (Is-Flag (Field $Reads 'baselineUpdated') $false) -or -not (Is-Flag (Field $Reads 'existenceVerified') $false)) {
        $null = $errors.Add('diagnostic-only/existence/baseline flags must be explicit')
    }
    if ($errors.Count -gt 0) { Note 'invalid_snapshot_readback' ($errors -join '; ') }
    return $matched
}
function Observe-State($State) {
    $s = $ctx.current
    $flagsOk = State-Flags $State
    $restoreAttempts = Field $State 'restoreAttempts'
    if (-not (Is-Count $restoreAttempts)) { Note 'invalid_restore_attempts' 'state.restoreAttempts must be a nonnegative integer.'; $flagsOk = $false }
    elseif ($restoreAttempts -lt $s.lastRestoreAttempts) { Note 'restore_attempts_regressed' 'Restore attempt counter decreased within a runtime instance.'; $flagsOk = $false }
    else { $s.lastRestoreAttempts = $restoreAttempts }
    if ((Is-Flag (Field $State 'pendingRestore') $true) -or (Is-Flag (Field $State 'managedDirty') $true)) { $s.restoreOutstanding = $true }
    if ($s.restoreOutstanding -and ((Is-Flag (Field $State 'allowCVarWrites') $false) -or
        (Is-Flag (Field $State 'baselineConfirmed') $false))) {
        Note 'gates_disabled_unresolved_restore' 'A write gate is explicitly false while restoration is unresolved.' 'failure'
    }
    $s.lastState = $State
    return $flagsOk
}
function Observe-Attempt($Record, $Report, $State, [bool]$Snapshot = $false) {
    $s = $ctx.current; $event = Field $Record 'event'; $toggle = $event -ceq 'optimizer_toggle'
    $priorState = $s.lastState; $priorOutstanding = $s.restoreOutstanding
    $flagsOk = Observe-State $State
    $payload = Field $Record 'payload'; $dispatch = Field $payload 'dispatchAccepted'
    if ($toggle -and $dispatch -isnot [bool]) { Note 'missing_dispatch_flag' 'optimizer_toggle.dispatchAccepted must be an explicit Boolean.' }
    $status = Field $Report 'status'; $enabled = Is-Flag (Field $State 'enabled') $true
    $intent = if ($Snapshot) { 'snapshot_report' }
        elseif ($toggle -and (Is-Flag (Field $priorState 'pendingRestore') $true)) { 'restore_retry' }
        elseif ($toggle -and ((Is-Flag (Field $priorState 'enabled') $true) -or $null -ne $s.openOn -or
            ($null -eq $priorState -and (Is-Flag $s.startupOptimizerEnabled $true)))) { 'off' }
        elseif ($toggle) { 'on' }
        elseif ($enabled) { 'reassert_or_auto_apply' }
        elseif ($priorOutstanding -or (Text-Is (Field $State 'lastStatus') 'baseline_readback_matched')) { 'restore_or_retry' }
        else { 'failed_auto_apply' }
    if ($toggle -and $intent -ceq 'off' -and $null -ne $s.openOn) { $s.openOn.offObserved = $true }
    $a = [ordered]@{ line = $ctx.line; event = $event; sequence = Field $Record 'sequence'; worldEpoch = $s.worldEpoch
        intent = $intent; dispatchAccepted = if ($toggle) { $dispatch } else { $null }; reportStatus = $status
        onReadbackVerified = $false; baselinePreflightVerified = $false; restoreReadbackVerified = $false
        rollbackReadbackVerified = $false; pendingRestore = Field $State 'pendingRestore'; rows = @(); errors = @()
        report = $Report; state = $State }
    $null = $s.attempts.Add($a)
    if (-not (Is-Map $Report) -or $status -isnot [string]) { Note 'missing_report' 'Optimizer event has no usable report.'; return }
    $failureShapeOk = $true
    if ($status -cin @('dispatch_failed','postwrite_read_failed','readback_mismatch','prewrite_read_failed','baseline_read_failed','baseline_mismatch')) {
        $baselineFailure = $status -cin @('baseline_read_failed','baseline_mismatch')
        $target = if ($null -ne (Field $Report 'rollback')) { Expected-Profile (Field $State 'preset') }
            elseif ($baselineFailure -or $intent -cin @('off','restore_retry','restore_or_retry') -or (Field $Report 'restoreReason') -is [string]) { $baseline }
            else { Expected-Profile (Field $State 'preset') }
        $failureShapeOk = Check-Failure $Report $target $baselineFailure
        if ($intent -ceq 'on' -and -not $baselineFailure -and
            (Is-Count (Field $Report 'attempted')) -and (Field $Report 'attempted') -gt 0) {
            $pre = Check-Report (Field $Report 'baselinePreflight') $baseline $true
            $a.baselinePreflightVerified = $pre.valid
            if (-not $pre.valid) { Note 'missing_verified_preflight' ($pre.errors -join '; ') }
        }
    }
    $gates = (Is-Flag (Field $State 'allowCVarWrites') $true) -and (Is-Flag (Field $State 'baselineConfirmed') $true)
    $ready = $s.currentReady -and $s.currentWorld -is [string] -and -not [string]::IsNullOrWhiteSpace($s.currentWorld)
    $rollback = Field $Report 'rollback'
    if ($null -ne $rollback) {
        $rb = Check-Report $rollback $baseline
        $parentFailed = ($status -cin @('dispatch_failed','postwrite_read_failed','readback_mismatch') -and
            (Is-Count (Field $Report 'attempted')) -and (Field $Report 'attempted') -gt 0) -or
            ($status -ceq 'prewrite_read_failed' -and $priorOutstanding -and (Is-Flag (Field $priorState 'managedDirty') $true))
        $a.rollbackReadbackVerified = $rb.valid -and (Is-Flag (Field $Report 'rollbackReadbackMatched') $true) -and
            (Check-State $State $false) -and $flagsOk -and $gates -and $ready -and $parentFailed -and
            (Restore-Metadata $rollback $State) -and (Text-Is (Field $rollback 'restoreReason') 'profile_apply_failed') -and
            (-not $toggle -or (Is-Flag $dispatch $false)) -and $failureShapeOk
        if ($a.rollbackReadbackVerified) {
            $a.restoreReadbackVerified = $true; $a.rows = $rb.rows; $s.restoreOutstanding = $false
            if ($null -ne $s.openOn) {
                if ($s.openOn.epoch -eq $s.worldEpoch -and -not $s.openOn.interrupted) {
                    $null = $s.cycles.Add([ordered]@{ onLine = $s.openOn.line; restoreLine = $ctx.line; restoreEvent = 'nested_rollback'
                        worldEpoch = $s.worldEpoch; f10OffObserved = $s.openOn.offObserved; numericOnly = $true })
                }
                $s.openOn = $null
            }
        }
        elseif ((Is-Flag (Field $Report 'rollbackReadbackMatched') $true) -or (Text-Is (Field $rollback 'status') 'readback_matched')) {
            Note 'invalid_rollback_claim' ('Unverified rollback success: ' + ($rb.errors -join '; '))
        }
    }
    if ($status -ceq 'readback_matched') {
        $on = $enabled
        $expected = if ($on) { Expected-Profile (Field $State 'preset') } else { $baseline }
        $check = Check-Report $Report $expected
        $a.rows = $check.rows; $a.errors = $check.errors
        if (-not $check.valid) { Note 'invalid_readback_claim' ($check.errors -join '; ') }
        if (-not $gates -or -not $flagsOk -or -not $ready -or -not (Check-State $State $on)) {
            Note 'inconsistent_readback_state' 'Successful readback needs ready world, explicit write gates and consistent optimizer state.'
        }
        if ($toggle -and -not (Is-Flag $dispatch $true)) { Note 'inconsistent_dispatch' 'Successful toggle report contradicts dispatchAccepted.' }
        if ($on) {
            $pre = Check-Report (Field $Report 'baselinePreflight') $baseline $true
            $a.baselinePreflightVerified = $pre.valid
            $a.onReadbackVerified = $check.valid -and $flagsOk -and $gates -and $ready -and (Check-State $State $true)
            if ($toggle) {
                if (-not $pre.valid) { Note 'missing_verified_preflight' ($pre.errors -join '; ') }
                foreach ($row in $check.rows) { if (-not (Matches $row.name $row.before $baseline[$row.name])) {
                    Note 'on_before_not_baseline' "$($row.name) before does not match the confirmed baseline."; $a.onReadbackVerified = $false
                } }
                if ($check.changed -le 0) { Note 'on_unchanged' 'On equality has no measured numeric change.' 'failure' }
                if ($a.onReadbackVerified -and $pre.valid -and $check.changed -gt 0 -and (Is-Flag $dispatch $true)) {
                    if ($null -ne $s.openOn) { Note 'overlapping_on' 'Another on is unresolved.' }
                    $s.openOn = [ordered]@{ line = $ctx.line; sequence = Field $Record 'sequence'; epoch = $s.worldEpoch; interrupted = $false; offObserved = $false }
                }
            }
        } else {
            $metadataOk = Restore-Metadata $Report $State
            if (-not $metadataOk) { Note 'missing_restore_metadata' 'Restore success needs production restoreReason, positive attempt and matching state.restoreAttempts.' }
            $restoreContext = $priorOutstanding -or $null -ne $s.openOn -or
                (Is-Flag (Field $priorState 'enabled') $true) -or (Is-Flag (Field $priorState 'pendingRestore') $true) -or
                ($null -eq $priorState -and (Is-Flag $s.startupOptimizerEnabled $true))
            if (-not $restoreContext) { Note 'unanchored_restore' 'Restore report has no preceding enabled/pending/dirty evidence in this runtime instance.' }
            $a.restoreReadbackVerified = $check.valid -and $flagsOk -and $gates -and $ready -and (Check-State $State $false) -and $metadataOk -and $restoreContext
            if ($toggle -and -not (Is-Flag $dispatch $true)) { $a.restoreReadbackVerified = $false }
            if ($a.restoreReadbackVerified) {
                $s.restoreOutstanding = $false
                if ($null -ne $s.openOn) {
                    if ($s.openOn.epoch -eq $s.worldEpoch -and -not $s.openOn.interrupted) {
                        $null = $s.cycles.Add([ordered]@{ onLine = $s.openOn.line; restoreLine = $ctx.line; restoreEvent = $event
                            worldEpoch = $s.worldEpoch; f10OffObserved = $s.openOn.offObserved; numericOnly = $true })
                    } else { Note 'cross_world_restore' 'Baseline readback after a world boundary does not close an on/off cycle in the original world.' 'observation' }
                    $s.openOn = $null
                }
            }
        }
    } elseif ($status -in @('baseline_read_failed','baseline_mismatch')) {
        if ($toggle -and (Is-Flag $dispatch $true)) { Note 'inconsistent_dispatch' 'Failed preflight contradicts dispatchAccepted=true.' }
        if (-not (Text-Is (Field $Report 'phase') 'baseline_preflight') -or
            -not (Is-Count (Field $Report 'attempted')) -or (Field $Report 'attempted') -ne 0 -or
            -not (Is-Count (Field $Report 'dispatched')) -or (Field $Report 'dispatched') -ne 0) {
            Note 'invalid_preflight_failure' 'Failed baseline preflight must prove zero attempted/dispatched commands.'
        }
        Note 'baseline_unavailable_or_mismatch' 'On rejected: baseline preflight did not match; no successful on evidence.' 'failure'
    } elseif ($status -in @('dispatch_failed','postwrite_read_failed','readback_mismatch','prewrite_read_failed')) {
        if ($toggle -and (Is-Flag $dispatch $true)) { Note 'inconsistent_dispatch' 'Failed toggle report contradicts dispatchAccepted=true.' }
        Note 'partial_or_failed_apply' "CVar operation failed: $status; rollback/retry must be assessed separately." 'failure'
        $attempted = Field $Report 'attempted'
        if ((-not (Is-Count $attempted) -or $attempted -gt 0) -and -not $a.rollbackReadbackVerified) { $s.restoreOutstanding = $true }
    } elseif ($status -in @('allowCVarWrites_is_false','baseline_not_confirmed','waiting_for_world','restore_waiting_for_world',
        'invalid_cvar_config','preset_off','rejected','no_managed_cvars')) {
        if ($toggle -and (Is-Flag $dispatch $true)) { Note 'inconsistent_dispatch' 'Blocked toggle contradicts dispatchAccepted=true.' }
        Note 'operation_blocked' "Operation blocked: $status." 'observation'
    } else { Note 'unknown_report_status' "Unsupported optimizer report status: $status." }
}

$inputFile = Get-Item -LiteralPath $LogPath -ErrorAction Stop
if ($inputFile.PSIsContainer) { throw 'LogPath must be a file.' }
$inputFull = $inputFile.FullName
$outputFull = $null
if ($PSBoundParameters.ContainsKey('ReportPath')) {
    if ([string]::IsNullOrWhiteSpace($ReportPath)) { throw 'ReportPath must be explicit and nonempty.' }
    $outputFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath)
    if ($outputFull -ieq $inputFull) { throw 'ReportPath cannot be the input log.' }
    if (Test-Path -LiteralPath $outputFull) { throw 'ReportPath already exists; choose a new report file (no overwrite).' }
    if (-not (Test-Path -LiteralPath (Split-Path -Parent $outputFull) -PathType Container)) { throw 'Report parent directory must already exist.' }
}
$initialHash = (Get-FileHash -LiteralPath $inputFull -Algorithm SHA256).Hash
$initialLength = $inputFile.Length; $initialMtime = $inputFile.LastWriteTimeUtc
foreach ($line in [System.IO.File]::ReadLines($inputFull)) {
    $ctx.line++
    $pos = $line.IndexOf($prefix, [System.StringComparison]::Ordinal)
    if ($pos -lt 0) {
        if ($line -match '\[VotVOptimizer\].*(JSON log record budget reached|record truncated)') { Note 'logging_interrupted' 'Logger announced budget exhaustion or truncated record.' }
        continue
    }
    $raw = $line.Substring($pos + $prefix.Length).Trim(); $doc = $null
    try {
        $doc = [System.Text.Json.JsonDocument]::Parse($raw)
        Check-JsonElement $doc.RootElement
        $r = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 100 -NoEnumerate
        if (-not (Is-Map $r)) { throw 'Top-level JSON must be an object.' }
    } catch { Note 'malformed_json' $_.Exception.Message; continue }
    finally { if ($null -ne $doc) { $doc.Dispose() } }
    $ctx.records++; $event = Field $r 'event'; $seq = Field $r 'sequence'; $time = Field $r 'monotonicSeconds'
    $badEnvelope = $false
    foreach ($name in @('event','runId','clockSource')) {
        if ((Field $r $name) -isnot [string]) { $badEnvelope = $true }
    }
    $world = Field $r 'worldIdentity'
    if ($null -ne $world -and $world -isnot [string]) { $badEnvelope = $true }
    if ($badEnvelope) {
        if ($null -eq $ctx.current) { New-Session 'invalid_envelope' $false }
        Note 'invalid_envelope' 'event/runId/clockSource must be scalar strings; worldIdentity must be string or absent/null.'
        continue
    }
    $external = $line.Substring(0, $pos).Trim(); $loggedAt = $null
    if ($external -match '^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(?:\.\d{1,7})?)\]') {
        $parsedTime = [datetime]::MinValue
        if ([datetime]::TryParseExact($Matches[1], [string[]]@('yyyy-MM-dd HH:mm:ss.FFFFFFF','yyyy-MM-dd HH:mm:ss'),
            [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsedTime)) { $loggedAt = $parsedTime }
    }
    $isStartup = $event -ceq 'startup'
    if ($isStartup) { New-Session 'startup' $true }
    elseif ($null -eq $ctx.current) { New-Session 'capture_without_startup' $false }
    elseif ((Is-Count $seq) -and $null -ne $ctx.current.lastSequence -and $seq -le $ctx.current.lastSequence) {
        New-Session 'sequence_reset_without_startup' $false
        Note 'sequence_reset' 'Sequence reset/duplicate without startup; evidence is isolated.'
    } elseif ((Is-Number $time) -and $null -ne $ctx.current.lastTimestamp -and $time -lt $ctx.current.lastTimestamp) {
        New-Session 'timestamp_regression_without_startup' $false
        Note 'timestamp_regression' 'Lua scheduler timestamp decreased; evidence is isolated.'
    } elseif ($null -ne $loggedAt -and $null -ne $ctx.current.lastLogTimestamp -and $loggedAt -lt $ctx.current.lastLogTimestamp) {
        New-Session 'log_timestamp_regression_without_startup' $false
        Note 'log_timestamp_regression' 'UE4SS timestamp decreased without startup; evidence is isolated.'
    }
    $s = $ctx.current; $s.endLine = $ctx.line
    $supported = $true
    if ((Field $r 'schemaVersion') -isnot [long] -and (Field $r 'schemaVersion') -isnot [int]) { Note 'wrong_schema' 'schemaVersion must be numeric integer 2.'; $supported = $false }
    elseif ((Field $r 'schemaVersion') -ne 2) { Note 'wrong_schema' 'Only schemaVersion 2 is supported.'; $supported = $false }
    if ((Field $r 'runId') -cne $versionId) { Note 'wrong_version' 'runId must equal votv-optimizer-0.1.4 (a version constant, not a session ID).'; $supported = $false }
    if (-not (Is-Count $seq) -or $seq -lt 1) { Note 'invalid_sequence' 'sequence must be a positive integer.'; $supported = $false }
    elseif ($null -ne $s.lastSequence -and $seq -ne $s.lastSequence + 1) { Note 'sequence_gap' "Expected sequence $($s.lastSequence + 1), observed $seq." }
    elseif ($isStartup -and $seq -ne 1) { Note 'startup_sequence' 'Startup must begin at sequence 1.' }
    if (-not (Is-Number $time) -or $time -lt 0) { Note 'invalid_timestamp' 'monotonicSeconds must be finite and nonnegative.'; $supported = $false }
    if ((Field $r 'clockSource') -cne 'lua_os_clock_platform_dependent') { Note 'unknown_clock' 'Unexpected or missing clockSource.'; $supported = $false }
    if (Is-Count $seq) { $s.lastSequence = $seq }
    if (Is-Number $time) { $s.lastTimestamp = $time }
    if ($null -ne $loggedAt) { $s.lastLogTimestamp = $loggedAt }
    $null = $s.records.Add([ordered]@{ line = $ctx.line; sequence = $seq; event = $event; monotonicSeconds = $time
        logPrefix = $external; logTimestamp = if ($null -ne $loggedAt) { $loggedAt.ToString('o') } else { $null } })
    if (-not $supported) { continue }
    if ($raw -match '__truncatedFields|\[(truncated|json_depth_limit|non_finite_number|unreadable|cycle)') { Note 'sanitized_or_truncated' 'JSON contains explicit sanitizer/truncation marker.' }
    $payload = Field $r 'payload'
    if (-not (Is-Map $payload)) { Note 'invalid_payload' 'payload must be an object.'; continue }
    $world = Field $r 'worldIdentity'
    if ($event -ceq 'world_changed') {
        if ((Field $payload 'status') -isnot [string] -or (Field $payload 'reason') -isnot [string] -or
            ($null -ne (Field $payload 'previousIdentity') -and (Field $payload 'previousIdentity') -isnot [string])) {
            Note 'invalid_world_transition' 'World transition requires scalar status/reason and string-or-absent previousIdentity.'
            continue
        }
        if ((Field $payload 'previousIdentity') -cne $s.currentWorld) { Note 'world_previous_mismatch' 'previousIdentity does not match the preceding observed world.' }
        if ($null -ne $s.openOn) { $s.openOn.interrupted = $true; $s.worldInterrupted = $true }
        if ($s.restoreOutstanding -and $null -eq $world) { Note 'world_lost_unresolved' 'World lost while restore/managed changes remain unresolved.' 'failure' }
        $s.worldEpoch++; $s.currentWorld = $world
        $s.currentReady = (Text-Is (Field $payload 'status') 'ready') -and $world -is [string] -and -not [string]::IsNullOrWhiteSpace($world)
        $null = $s.worlds.Add([ordered]@{ epoch = $s.worldEpoch; line = $ctx.line; identity = $world; status = Field $payload 'status'; reason = Field $payload 'reason' })
        if ((Field $payload 'status') -ceq 'ready' -and ($world -isnot [string] -or [string]::IsNullOrWhiteSpace($world))) { Note 'ready_without_world' 'Ready transition lacks world identity.' }
        if ((Field $payload 'status') -cne 'ready' -and $null -ne $world) { Note 'unready_world_identity' 'Unavailable world transition must not carry a ready identity.' }
    } elseif ($event -cne 'record_truncated' -and $world -cne $s.currentWorld) { Note 'world_without_transition' 'worldIdentity changed without observed world_changed.' }
    switch -CaseSensitive ($event) {
        'startup' {
            $s.startupOptimizerEnabled = Field $payload 'optimizerEnabled'
            if ((Field $payload 'optimizerEnabled') -isnot [bool]) { Note 'startup_missing_flag' 'Startup optimizerEnabled must be Boolean.' }
            if (-not (Text-Is (Field $payload 'frameTiming') 'disabled_native_crash_hotfix') -or
                -not (Is-Flag (Field $payload 'nativeTimingCalls') $false)) { Note 'unexpected_timing_mode' 'Expected 0.1.4 disabled native frame timing.' }
        }
        'optimizer_toggle' { $s.f10Count++; Observe-Attempt $r (Field $payload 'report') (Field $payload 'state') }
        'optimizer_update' { Observe-Attempt $r (Field $payload 'report') (Field $payload 'state') }
        { $_ -cin @('snapshot','profiler_sample') } {
            if ((Field $payload 'status') -isnot [string]) { Note 'invalid_snapshot_status' 'snapshot/profiler_sample.status must be a scalar string.' }
            $state = Field $payload 'optimizer'
            $profiler = Field $payload 'profiler'
            foreach ($counter in @('sampleCount','totalAcceptedSamples')) {
                $n = Field $profiler $counter
                if (-not (Is-Count $n) -or $n -ne 0) { Note 'unexpected_frame_samples' "$counter must remain zero in 0.1.4; cadence is not frame timing." }
            }
            if ($event -ceq 'snapshot') {
                $reads = Field $payload 'cvarReadback'; $matched = 0
                if (Text-Is (Field $payload 'status') 'ready') { $matched = Check-SnapshotReads $reads }
                $null = $s.snapshots.Add([ordered]@{ line = $ctx.line; status = Field $payload 'status'; baselineNumericMatches = $matched
                    requiredManaged = 10; diagnosticOnly = $true; cvarReadback = $reads })
            }
            # A post-travel snapshot may be the only restore report. Never infer F10-on from it.
            if ($s.restoreOutstanding -and (Check-State $state $false)) { Observe-Attempt $r (Field $state 'lastReport') $state $true }
            else { $null = Observe-State $state }
        }
        'record_truncated' { Note 'record_truncated' ('Production record_truncated: ' + (Field $payload 'originalEvent')) }
        { $_ -cin @('world_changed','capability_gap','telemetry_changed','snapshot_skipped') } { }
        default { Note 'unknown_event' "Unsupported event: $event." }
    }
}
if ($ctx.records -eq 0) { Note 'no_json_records' 'No production-prefixed JSON records found (empty or legacy capture).' }
$endFile = Get-Item -LiteralPath $inputFull
$endHash = (Get-FileHash -LiteralPath $inputFull -Algorithm SHA256).Hash
if ($initialHash -cne $endHash -or $initialLength -ne $endFile.Length -or $initialMtime -ne $endFile.LastWriteTimeUtc) { Note 'input_changed' 'Log changed during analysis; analyze a preserved capture.' }
$sessions = @($ctx.sessions.ToArray())
$cycles = 0; $f10 = 0; $unresolved = $false
foreach ($s in $sessions) {
    $f10 += $s.f10Count
    if ($s.restoreOutstanding) { $unresolved = $true }
    $s['captureEnd'] = if ($s.restoreOutstanding) { 'restore_unresolved_at_capture_end' } else { 'capture_ended_no_shutdown_proof' }
    foreach ($cycle in $s.cycles) {
        $cycle['evidenceComplete'] = -not $s.incomplete
        if (-not $s.incomplete -and $cycle.f10OffObserved) { $cycles++ }
    }
    $s.Remove('openOn'); $s.Remove('lastState')
}
$incomplete = @($ctx.diagnostics | Where-Object severity -eq 'incomplete').Count -gt 0
$outcome = if ($incomplete) { 'evidence_incomplete' } elseif ($f10 -eq 0) { 'f10_not_observed' }
    elseif ($unresolved) { 'restore_unresolved' } elseif ($cycles -gt 0) { 'numeric_cycle_evidenced' } else { 'f10_observed_no_complete_cycle' }
$report = [ordered]@{ analyzerVersion = '1.0.0'; evidenceKind = $EvidenceKind; outcome = $outcome
    f10Observation = if ($f10 -eq 0) { 'F10 not observed' } else { "$f10 optimizer_toggle event(s) observed" }
    restoreObservation = if (@($sessions | ForEach-Object attempts | Where-Object { $_.restoreReadbackVerified }).Count -gt 0) { 'ten-value baseline restoration readback evidenced' } else { 'restore not tested / not verified' }
    evidenceComplete = -not $incomplete; verifiedNumericCycles = $cycles; unresolvedRestore = $unresolved
    input = [ordered]@{ path = $inputFull; sha256 = $initialHash; bytes = $initialLength; lastWriteTimeUtc = $initialMtime.ToString('o'); lines = $ctx.line; jsonRecords = $ctx.records }
    semantics = [ordered]@{ targetSchema = 2; targetRunId = $versionId; runIdIsVersionConstant = $true; worldPointerIsGloballyUnique = $false
        frameTiming = 'unavailable'; pollCadenceIsFps = $false; numericEqualityProvesRenderedEffect = $false
        runtimeAcceptance = $false; hmdAcceptance = $false; performanceMeasured = $false
        endOfFileProvesCleanShutdown = $false; scope = 'captured numeric evidence only; no FPS calculation or stability inference' }
    sessions = $sessions; diagnostics = @($ctx.diagnostics.ToArray()) }
if ($null -ne $outputFull) {
    $serialized = ConvertTo-Json -InputObject $report -Depth 100
    $stream = [System.IO.FileStream]::new($outputFull, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write)
    try {
        $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($serialized + [Environment]::NewLine)
        $stream.Write($bytes, 0, $bytes.Length)
    } finally { $stream.Dispose() }
}
[pscustomobject]$report
