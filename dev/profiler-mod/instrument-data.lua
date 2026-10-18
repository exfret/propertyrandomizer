-- Samples the Lua stack during the data stage, for dev/run-tests.py --profile (read by dev/profile-report.py)
-- Instrument Mode (--instrument-mod) loads this before every other mod's data stage, and debug.sethook needs --enable-unsafe-lua-debug-api (see Instrument Mode and Libraries in the Factorio auxiliary docs)
-- Every INTERVAL Lua instructions, a sample logs "PRPROF <stack id>"; the log's timestamps then give each sample the wall time since the sample before, so time in C functions and garbage collection counts too
-- instrument-after-data.lua stops sampling and logs what the ids stand for

local config = require("profile-config")
local pairs_probe = require("test-pairs")

local INTERVAL = config.interval
local MAX_DEPTH = 150
local memory = config.memory
local count = collectgarbage

-- Run the allocation probes only in the GC-changing diagnostic mode, before sampling.
if memory == true then
    pairs_probe.run()
end

-- Global, so instrument-after-data.lua can read it
prprofile = {
    -- Function id -> "source:linedefined" (or "=[C]:name" for a C function)
    functions = {},
    function_ids = {},
    -- Stack id -> function ids from the running function outwards, then ";" and the running line
    stacks = {},
    stack_ids = {},
    samples = 0,
    window_samples = 0,
    window_alloc_kb = 0,
    window_hook_kb = 0,
    next_window = config.window_every,
}

local functions = prprofile.functions
local function_ids = prprofile.function_ids
local stacks = prprofile.stacks
local stack_ids = prprofile.stack_ids
local getinfo = debug.getinfo
local concat = table.concat
local frames = {}

local function function_id(info)
    local key
    if info.what == "C" then
        key = "=[C]:" .. tostring(info.name)
    else
        key = info.source .. ":" .. info.linedefined
    end
    local id = function_ids[key]
    if id == nil then
        id = #functions + 1
        functions[id] = key
        function_ids[key] = id
        -- Emit definitions immediately so interrupted loads remain readable.
        log("PRPROFFN " .. id .. "=" .. key)
    end
    return id
end

local function sample()
    -- Read before getinfo, string construction, interning or logging allocate.
    local entry_kb = memory and count("count") or nil
    local allocated
    if prprofile.window_end ~= nil and prprofile.previous_exit_kb ~= nil then
        if count("isrunning") then
            -- A host or another mod restarted GC: this interval is not an allocation window.
            prprofile.window_end = nil
            log("PRPROFGC invalid-window collector-running")
        else
            allocated = entry_kb - prprofile.previous_exit_kb
        end
    end
    -- Level 1 is this hook, level 2 the function that was running
    local leaf = getinfo(2, "Slpn")
    if leaf == nil then
        return
    end
    frames[1] = function_id(leaf)
    local depth = 1
    for level = 3, MAX_DEPTH + 1 do
        local info = getinfo(level, "Sn")
        if info == nil then
            break
        end
        depth = depth + 1
        frames[depth] = function_id(info)
    end
    local key = concat(frames, ",", 1, depth) .. ";" .. leaf.currentline
    local id = stack_ids[key]
    if id == nil then
        id = #stacks + 1
        stacks[id] = key
        stack_ids[key] = id
        log("PRPROFST " .. id .. "=" .. key)
    end
    prprofile.samples = prprofile.samples + 1
    local pc = leaf.currentpc or -1
    log("PRPROF " .. id .. " pc=" .. pc .. (memory and (" kb=" .. entry_kb) or ""))
    if allocated ~= nil then
        -- This interval's endpoint stack is approximate allocation attribution.
        log("PRPROFALLOC kb=" .. allocated)
        prprofile.window_samples = prprofile.window_samples + 1
        prprofile.window_alloc_kb = prprofile.window_alloc_kb + allocated
    end
    if memory ~= true then
        return
    end
    if prprofile.window_end ~= nil then
        prprofile.window_hook_kb = prprofile.window_hook_kb + count("count") - entry_kb
        if prprofile.samples >= prprofile.window_end or entry_kb - prprofile.window_start_kb >= config.window_limit_kb
                or prprofile.samples % config.collect_every == 0 or (allocated ~= nil and allocated < 0) then
            count("restart")
            prprofile.window_end = nil
            log("PRPROFGC restart")
        end
    end
    if prprofile.samples % config.collect_every == 0 then
        count("collect")
        log("PRPROFGC live=" .. count("count"))
    end
    if prprofile.samples >= prprofile.next_window then
        count("stop")
        prprofile.window_start_kb = count("count")
        prprofile.window_end = prprofile.samples + config.window_samples
        prprofile.next_window = prprofile.samples + config.window_every
        log("PRPROFGC window")
    end
    -- The following workload interval starts after all hook allocations, including logs.
    prprofile.previous_exit_kb = count("count")
end

log("PRPROF start interval=" .. INTERVAL .. " memory=" .. tostring(memory))
debug.sethook(sample, "", INTERVAL)
