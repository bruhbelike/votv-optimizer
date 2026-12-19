# Known Issues

- The local verification environment has no `lua` or `luac` executable, so the offline Lua suite was not run here; PowerShell fixture checks passed.
- Runtime acceptance is still separate from this public source snapshot.
- The profiler reports Lua poll cadence; it does not provide engine frame time, FPS, GPU timing, or CPU attribution.
- Numeric CVar readback does not prove a visual or performance effect.
- The included .log files are synthetic fixtures and must not be described as live game evidence.
- gh is not available in the current terminal environment, so GitHub repository creation requires installation of GitHub CLI or the web UI.
- No license file has been added because the project owner has not selected a license.
