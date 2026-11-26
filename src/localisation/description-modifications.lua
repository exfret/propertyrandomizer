local text = require("src/localisation/localised-text")

local modifications = {}
local limit = 10
-- The identity translation marks one complete change, including its formatting, even after a prototype is copied.
local line_key = "propertyrandomizer-description.modification"
local more_key = "propertyrandomizer-description.more"

local function has_changes(value)
    if type(value) ~= "table" then return false end
    if value[1] == line_key or value[1] == more_key then return true end
    if value[1] == "" or value[1] == "?" then
        for index = 2, #value do
            if has_changes(value[index]) then return true end
        end
    end
    return false
end

-- A translated item description may fall back to an entity with its own changes.
-- Apply the limit independently to each alternative so a hidden fallback cannot use the visible branch's allowance.
local function with_alternatives(value, render)
    if type(value) == "table" and value[1] == "?" and has_changes(value) then
        local result = {"?"}
        local changed = false
        for index = 2, #value do
            result[index] = with_alternatives(value[index], render)
            if result[index] ~= value[index] then changed = true end
        end
        return changed and result or value
    end
    return render(value)
end

-- Only our tagged lines use the allowance. Keep original text and keyed translations intact.
local function collect(value, parts, budget)
    if type(value) == "table" then
        if value[1] == "" then
            for index = 2, #value do
                collect(value[index], parts, budget)
            end
            return
        elseif value[1] == more_key then
            budget.more = true
            return
        elseif value[1] == line_key then
            if budget.count == limit then
                budget.more = true
                return
            end
            budget.count = budget.count + 1
        end
    end
    table.insert(parts, value)
end

local function finish(parts, more)
    if more then table.insert(parts, {more_key}) end
    return text.concat(parts)
end

function modifications.add(base, lines, prepend, separator)
    return with_alternatives(base, function(prior)
        if type(prior) == "table" and prior[1] == "" then
            local last = prior[#prior]
            if type(last) == "table" and last[1] == more_key then return prior end
        end
        local parts = {}
        local budget = {count = 0}
        collect(prior, parts, budget)
        if budget.more then return prior end

        local accepted = math.min(#lines, limit - budget.count)
        local additions = {}
        for index = 1, accepted do
            local line = lines[index]
            if prepend == true and (index < accepted or separator == true) then
                line = {
                    "",
                    line,
                    "\n",
                }
            elseif prepend == false and (index > 1 or separator == true) then
                line = {
                    "",
                    "\n",
                    line,
                }
            end
            table.insert(additions, {
                line_key,
                line,
            })
        end
        if prepend == true then parts, additions = additions, parts end
        for _, part in pairs(additions) do
            table.insert(parts, part)
        end
        return finish(parts, accepted < #lines)
    end)
end

-- Placing items display both descriptions and have one allowance across them.
function modifications.inherit(placed, separator, item)
    return with_alternatives(placed, function(first)
        return with_alternatives(item, function(second)
            local parts = {}
            local budget = {count = 0}
            collect(first, parts, budget)
            if separator == true then table.insert(parts, "\n") end
            collect(second, parts, budget)
            return finish(parts, budget.more)
        end)
    end)
end

return modifications
