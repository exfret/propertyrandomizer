-- Regression for hook-allocation exclusion and restoring a stopped window.
-- Synthetic accounting only; engine allocation sizes are measured by test-pairs.lua in Factorio.
local records = {}
local hook
local heap = 0
local gc_running = true

package.loaded["profile-config"] = {
    interval = 100000,
    memory = true,
    window_every = 10,
    window_samples = 2,
    window_limit_kb = 100000,
    collect_every = 1000,
}
package.loaded["test-pairs"] = {
    run = function() end,
}

log = function(message)
    records[#records + 1] = message
    heap = heap + 2
end
collectgarbage = function(option)
    if option == "count" then
        return heap
    elseif option == "stop" then
        gc_running = false
    elseif option == "restart" then
        gc_running = true
    elseif option == "collect" then
        heap = 0
    elseif option == "isrunning" then
        return gc_running
    end
end
debug.sethook = function(callback)
    hook = callback
end
debug.getinfo = function(level)
    if level ~= 2 then
        return nil
    end
    heap = heap + 4
    return {
        what = "Lua",
        source = "@fixture.lua",
        linedefined = 1,
        currentline = 2,
        currentpc = 7,
    }
end

dofile("dev/profiler-mod/instrument-data.lua")
for _ = 1, 10 do
    hook()
end
assert(not gc_running, "window should stop collection")
heap = heap + 123
hook()
heap = heap + 234
hook()
assert(gc_running, "sample bound should restart collection")
local allocations = {}
for _, message in pairs(records) do
    local kb = string.match(message, "^PRPROFALLOC kb=(.+)$")
    if kb ~= nil then
        allocations[#allocations + 1] = tonumber(kb)
    end
end
assert(#allocations == 2)
assert(allocations[1] == 123 and allocations[2] == 234, "workload figures must exclude getinfo and log allocations")

for _ = 1, 8 do
    hook()
end
assert(not gc_running)
dofile("dev/profiler-mod/instrument-after-data.lua")
assert(gc_running, "ending inside a window must restore collection")
assert(hook == nil, "sampling should stop")

dofile("dev/profiler-mod/instrument-data.lua")
for _ = 1, 10 do
    hook()
end
gc_running = true
heap = heap + 999
local first_record = #records + 1
hook()
local invalid_window = false
for i = first_record, #records do
    assert(string.match(records[i], "^PRPROFALLOC") == nil, "restarted GC invalidates the allocation interval")
    if records[i] == "PRPROFGC invalid-window collector-running" then
        invalid_window = true
    end
end
assert(invalid_window, "unexpected GC restart should be reported")
dofile("dev/profiler-mod/instrument-after-data.lua")
print("Profiler allocation exclusion, window cleanup and unexpected GC restart passed")
