# VotV Optimizer

UE4SS Lua telemetry, guarded CVar diagnostics, and offline session analysis for *Voices of the Void*.

## What it does

The runtime side records bounded JSON diagnostics in UE4SS.log and provides three explicit controls:

- **F4**: collect a read-only scene snapshot and CVar readback.
- **F7**: toggle periodic poll-cadence summaries.
- **F10**: apply a configured renderer preset and verify numeric CVar readback before restoration.

The PowerShell analyzer at tools/Analyze-Session.ps1 parses [VotVOptimizer:JSON] records and checks schema version, event order, CVar evidence, F10 cycles, and restore state. CVar writes are disabled by default and require explicit configuration gates.

The current manifest targets VotV Alpha 0.9.0 with UE4SS 3.0.1. The profiler reports Lua scheduler poll cadence only; it does not claim frame time, FPS, CPU/GPU cost, visual improvement, or VR acceptance. Numeric CVar readback proves numeric equality, not a rendered performance effect.

## Requirements

- Voices of the Void with UE4SS for runtime use.
- PowerShell 7.2 or newer for log analysis.
- Lua 5.4 with lua.exe and luac.exe for the offline Lua suite.

## Analyze a log

Analyze a captured UE4SS log:

    $report = .\\tools\\Analyze-Session.ps1 -LogPath .\\captures\\UE4SS.log -EvidenceKind RealLog
    $report | Select-Object outcome, f10Observation, restoreObservation, verifiedNumericCycles, unresolvedRestore

Analyze one of the included synthetic fixtures:

    .\\tools\\Analyze-Session.ps1 -LogPath .\\tests\\fixtures\\analyze-session\\happy-balanced.log -EvidenceKind SyntheticFixture

Use -ReportPath to save a JSON report. The analyzer reads the input log and does not modify it.

## Repository layout

    VotVOptimizer/
    └── Scripts/                 UE4SS Lua runtime modules

    tools/
    └── Analyze-Session.ps1      PowerShell log and evidence analyzer

    tests/
    ├── *.lua                    Offline Lua behavior tests
    ├── Test-AnalyzeSession.ps1  Analyzer fixture runner
    └── fixtures/analyze-session/
        ├── *.log                Synthetic, non-personal test logs
        ├── cases.json           Expected analyzer outcomes
        └── README.md            Fixture contract

    manifest.json                Package metadata
    handoff/                     Public project status notes

## Offline checks

The repository contains Lua tests and synthetic analyzer fixtures. A Lua runtime can be placed on PATH for the Lua suite. The fixture runner is independent of live game files.

    .\\tests\\Test-AnalyzeSession.ps1

These checks validate parsing, schema handling, state transitions, and failure paths. They do not establish runtime stability, FPS improvement, HMD comfort, or game compatibility beyond the tested fixtures.

## Status

Experimental pet project. Live runtime and controlled 2D/VR performance validation remain separate work.
