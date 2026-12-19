# Synthetic offline trace fixtures

All logs in this directory are generated synthetic records. They are not copied
from a game session and are not evidence of runtime, HMD, visual or performance
acceptance. Run the analyzer with -EvidenceKind SyntheticFixture for them.

The records mirror the 0.1.4 schema in production runtime.lua, optimizer.lua and
cvars.lua, including ten managed rows, excluded fog, before/expected/actual,
numeric equality scopes, diagnostic readback .value fields, and restore metadata.
Adversarial cases deliberately corrupt one or more of these properties.

cases.json stores the expected outcomes, diagnostic codes and selected state
assertions. tests/Test-AnalyzeSession.ps1 reads these persisted fixtures; it does
not generate or overwrite logs by default. Use -RefreshFixtures only when
deliberately updating the synthetic corpus from the in-script generator.

The runner creates a uniquely named temporary report directory here for file-path
checks, then removes only its own explicit files and the empty directory.
