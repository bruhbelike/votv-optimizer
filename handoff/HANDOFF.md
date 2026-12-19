# Public Release Handoff

## Current status

- Public subset prepared on 2026-12-19.
- Kept: UE4SS Lua runtime modules, the PowerShell session analyzer, offline Lua tests, and synthetic analyzer fixtures.
- Removed from the public subset: historical reports, live acceptance captures, packaging output, caches, binaries, and private path references.
- Added a concise English README and a repository-level .gitignore.
- Silenced incidental PowerShell collection return values in the analyzer so direct invocation returns one report object.

## Verification completed

- The copied tree contains source text and synthetic test logs only.
- The analyzer entry point is tools/Analyze-Session.ps1.
- Direct smoke analysis of tests/fixtures/analyze-session/happy-balanced.log returned outcome=numeric_cycle_evidenced, verifiedNumericCycles=1, evidenceComplete=True, and unresolvedRestore=False.
- Working-tree diff checks pass for the public snapshot.
- Synthetic fixtures are explicitly labeled as non-runtime evidence.
- GitHub remote: https://github.com/bruhbelike/votv-optimizer.
- Local `main` matches `origin/main` at the public release baseline.

## Next steps

1. Keep the public snapshot limited to source code, Lua tests, and synthetic fixtures.
2. Update the public release only after reviewing the diff and running the offline checks.
3. Treat live runtime and performance validation as separate evidence.
