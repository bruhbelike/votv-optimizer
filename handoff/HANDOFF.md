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
- git diff --cached --check passes for the prepared index.
- Synthetic fixtures are explicitly labeled as non-runtime evidence.
- No GitHub repository or remote has been created from this workspace yet.

## Next steps

1. Set the local Git author identity for the public repository.
2. Create the first commit on main.
3. Authenticate GitHub CLI, choose the owner/repository name, create the public repository, and push main.
