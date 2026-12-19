local source = debug.getinfo(1, 'S').source
local testsDirectory = source:match('^@(.+[\\/])') or './tests/'
local projectRoot = testsDirectory .. '../'
package.path = projectRoot .. 'VotVOptimizer/Scripts/?.lua;' .. package.path

for _, name in ipairs({
    'test_json.lua',
    'test_profiler.lua',
    'test_optimizer.lua',
    'test_cvars.lua',
    'test_adapter.lua',
    'test_scene_audit.lua',
    'test_runtime.lua',
    'test_main.lua',
    'test_crash_regression.lua',
}) do
    dofile(testsDirectory .. name)
end
print('All offline Lua tests passed.')
