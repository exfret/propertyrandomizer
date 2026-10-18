-- In-engine allocation probes. No replacement of pairs/next or assumed table sizes.
-- Iteration order/currentpc: Factorio auxiliary/libraries.html; GC: Lua 5.2 manual 6.1.
local probe = {}

probe.run = function()
    local count = collectgarbage
    local was_running = count("isrunning")
    local keys = {}
    for i = 1, 4096 do
        keys[i] = "profiler-probe-" .. i
    end
    count("collect")
    count("stop")
    local entries = {}
    local function measure(label, action)
        local before = count("count")
        local result = action()
        local delta = count("count") - before
        log("PRPROFPROBE " .. label .. " kb=" .. delta .. " result=" .. tostring(result))
    end
    measure("insert-string-keys", function()
        for i = 1, #keys do
            entries[keys[i]] = i
        end
        return #keys
    end)
    measure("pairs-first", function()
        local sum = 0
        for _, value in pairs(entries) do
            sum = sum + value
        end
        return sum
    end)
    measure("pairs-repeat", function()
        local sum = 0
        for _ = 1, 100 do
            for _, value in pairs(entries) do
                sum = sum + value
            end
        end
        return sum
    end)
    measure("next-repeat", function()
        local sum = 0
        for _ = 1, 100 do
            local key, value = next(entries)
            while key ~= nil do
                sum = sum + value
                key, value = next(entries, key)
            end
        end
        return sum
    end)
    measure("delete-string-keys", function()
        for i = 1, #keys do
            entries[keys[i]] = nil
        end
        return next(entries) == nil
    end)
    measure("reinsert-string-keys", function()
        for i = #keys, 1, -1 do
            entries[keys[i]] = i
        end
        return #keys
    end)
    measure("pairs-after-reinsert", function()
        local sum = 0
        for _, value in pairs(entries) do
            sum = sum + value
        end
        return sum
    end)
    if was_running then
        count("restart")
    end
    -- Clear fixtures before the workload's live-memory measurements.
    entries = nil
    keys = nil
    count("collect")
end

return probe
