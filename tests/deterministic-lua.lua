-- dev/run-unit-tests.py requires this before each plain-Lua unit test, so a test passes or fails the same way on every run
-- A test that requires it too gets the same order when run alone with lua
-- Factorio's Lua iterates pairs() and next() in insertion order and has a deterministic math.random (doc-html/auxiliary/libraries.html)
-- Stock Lua seeds its string hashes and math.random differently on each run, so both change from run to run
-- Stock Lua can't recall insertion order, so keys come sorted instead: numbers, strings, false, true, then any other keys (tables, functions) in stock order, which still varies
-- dev/run-unit-tests.py --stock-lua leaves this out, to look for code that depends on the order

local raw_next = next
local raw_pairs = pairs
local rawget = rawget
local type = type
local pcall = pcall
local sort = table.sort
local get_metatable = debug.getmetatable

-- 1 for numbers, 2 strings, 3 false, 4 true, and 5 any other key, which has no order that stays the same between runs
local function rank(key)
    local kind = type(key)
    if kind == "number" then
        return 1
    elseif kind == "string" then
        return 2
    elseif key == false then
        return 3
    elseif key == true then
        return 4
    end
    return 5
end

-- Whether key a comes before key b, both of rank 1 to 4
local function before(a, b)
    local rank_a = rank(a)
    local rank_b = rank(b)
    if rank_a ~= rank_b then
        return rank_a < rank_b
    end
    return rank_a <= 2 and a < b
end

-- A table's keys in order, and how many there are
local function sorted_keys(t)
    local keys = {}
    local count = 0
    local key = raw_next(t)
    while key ~= nil do
        count = count + 1
        keys[count] = key
        key = raw_next(t, key)
    end
    -- Most tables have only string keys or only number keys, which sort without a Lua comparison; any other keys make < fail
    if pcall(sort, keys) then
        return keys, count
    end
    local sortable = {}
    local others = {}
    for i = 1, count do
        if rank(keys[i]) < 5 then
            sortable[#sortable + 1] = keys[i]
        else
            others[#others + 1] = keys[i]
        end
    end
    sort(sortable, before)
    for i = 1, #others do
        sortable[#sortable + 1] = others[i]
    end
    return sortable, count
end

pairs = function(t)
    local metatable = get_metatable(t)
    if metatable ~= nil and rawget(metatable, "__pairs") ~= nil then
        return raw_pairs(t)
    end
    local first = raw_next(t)
    -- With one key or none, stock order is the only order
    if first == nil or raw_next(t, first) == nil then
        return raw_next, t, nil
    end
    local keys, count = sorted_keys(t)
    local index = 0
    return function()
        while index < count do
            index = index + 1
            local key = keys[index]
            local value = rawget(t, key)
            -- Keys cleared during the loop are skipped, as with stock next
            if value ~= nil then
                return key, value
            end
        end
        return nil
    end, t, nil
end

-- The same order as pairs, so next(t) gives the key pairs(t) starts with
next = function(t, key)
    local first = raw_next(t)
    if first == nil then
        return nil
    end
    local second = raw_next(t, first)
    if second == nil then
        if key == nil then
            return first, rawget(t, first)
        end
        return raw_next(t, key)
    end
    if key == nil then
        local best = first
        local best_rank = rank(first)
        local candidate = second
        while candidate ~= nil do
            local candidate_rank = rank(candidate)
            if candidate_rank < best_rank or (candidate_rank == best_rank and candidate_rank < 5 and before(candidate, best)) then
                best = candidate
                best_rank = candidate_rank
            end
            candidate = raw_next(t, candidate)
        end
        return best, rawget(t, best)
    end
    -- Keys of rank 5 come last, in stock order
    if rank(key) == 5 then
        local candidate = raw_next(t, key)
        while candidate ~= nil and rank(candidate) < 5 do
            candidate = raw_next(t, candidate)
        end
        if candidate == nil then
            return nil
        end
        return candidate, rawget(t, candidate)
    end
    -- Otherwise the first key after this one, or the first key of rank 5 if none is
    local best
    local first_other
    local candidate = first
    while candidate ~= nil do
        if rank(candidate) == 5 then
            if first_other == nil then
                first_other = candidate
            end
        elseif before(key, candidate) and (best == nil or before(candidate, best)) then
            best = candidate
        end
        candidate = raw_next(t, candidate)
    end
    if best == nil then
        best = first_other
    end
    if best == nil then
        return nil
    end
    return best, rawget(t, best)
end

math.randomseed(1)
