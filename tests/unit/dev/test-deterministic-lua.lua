-- Run from the mod root: lua tests/unit/dev/test-deterministic-lua.lua
-- tests/deterministic-lua.lua gives pairs(), next() and math.random the same order on every run, which dev/run-unit-tests.py relies on
require("tests/deterministic-lua")

-- Seeded once when it loads, so these are the first numbers of that seed
local first_numbers = {
    math.random(1000000),
    math.random(1000000),
    math.random(1000000),
}

local function keys_of(t)
    local keys = {}
    for key, _ in pairs(t) do
        keys[#keys + 1] = key
    end
    return keys
end

local function same(actual, expected, what)
    assert(#actual == #expected, what .. ": " .. #actual .. " keys, expected " .. #expected)
    for i = 1, #expected do
        assert(actual[i] == expected[i], what .. ": key " .. i .. " is " .. tostring(actual[i]) .. ", expected " .. tostring(expected[i]))
    end
end

-- String keys come sorted, whatever order they went in
local names = {}
local sorted_names = {}
for i = 1, 200 do
    local name = "key-" .. (i * 7919) % 200
    names[name] = i
    sorted_names[#sorted_names + 1] = name
end
table.sort(sorted_names)
same(keys_of(names), sorted_names, "string keys")

-- Numbers, then strings, then false and true
local mixed = {
    [true] = 1,
    b = 2,
    [3] = 3,
    [false] = 4,
    a = 5,
    [-1] = 6,
    [2.5] = 7,
    [1] = 8,
}
same(keys_of(mixed), {
    -1,
    1,
    2.5,
    3,
    "a",
    "b",
    false,
    true,
}, "mixed keys")

-- Keys with no lasting order, like tables, come last
local table_key = {}
local with_table = {
    z = 1,
    [table_key] = 2,
    [1] = 3,
}
same(keys_of(with_table), {
    1,
    "z",
    table_key,
}, "a table key")

-- next goes in the same order as pairs
for _, t in pairs({
    names,
    mixed,
    with_table,
}) do
    local order = keys_of(t)
    local key = next(t)
    for i = 1, #order do
        assert(key == order[i], "next gives key " .. i .. " as " .. tostring(key) .. ", pairs as " .. tostring(order[i]))
        key = next(t, key)
    end
    assert(key == nil, "next goes past the last key")
end
local one = {
    only = true,
}
assert(next(one) == "only" and next(one, "only") == nil, "a table with one key")
assert(next({}) == nil, "an empty table")

-- A key cleared during the loop is skipped
local clearing = {
    a = 1,
    b = 2,
    c = 3,
    d = 4,
}
local seen = {}
for key, _ in pairs(clearing) do
    seen[#seen + 1] = key
    if key == "a" then
        clearing.c = nil
    end
end
same(seen, {
    "a",
    "b",
    "d",
}, "clearing a key")

-- A table's own __pairs still decides its order
local custom = setmetatable({}, {
    __pairs = function(t)
        return function(_, key)
            if key == nil then
                return "custom", 1
            end
        end, t, nil
    end,
})
same(keys_of(custom), {
    "custom",
}, "__pairs")

math.randomseed(1)
same({
    math.random(1000000),
    math.random(1000000),
    math.random(1000000),
}, first_numbers, "math.random seed")

print("ok - pairs, next and math.random follow the same order on every run")
