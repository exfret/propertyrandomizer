-- Startup settings and editor choices for the four independently scheduled graph passes.
local tuning = {}

tuning.targets = {
    items = {
        setting = "propertyrandomizer-item",
        fields = {
            "item_percent",
            "item_retries",
        },
    },
    recipe_ingredients = {
        setting = "propertyrandomizer-recipe",
        fields = { "science_only" },
    },
    recipe_unlocks = {
        setting = "propertyrandomizer-recipe-tech-unlock",
        fields = { "unlock_percent" },
    },
    technology_prerequisites = {
        setting = "propertyrandomizer-technology",
        fields = { "shuffle_passes" },
    },
}

local percentages = {
    "0",
    "25",
    "50",
    "75",
    "100",
}
tuning.parameters = {
    item_percent = {
        setting = "propertyrandomizer-item-percent",
        values = percentages,
    },
    item_retries = {
        setting = "propertyrandomizer-item-retries",
        values = {
            "1",
            "5",
            "10",
            "20",
        },
    },
    science_only = {
        setting = "propertyrandomizer-recipe-science-pack",
        values = {
            "on",
            "off",
        },
    },
    unlock_percent = {
        default = "100",
        values = percentages,
    },
    shuffle_passes = {
        default = "5",
        values = {
            "1",
            "2",
            "3",
            "4",
            "5",
        },
    },
}

tuning.supports = function(id, field)
    for _, supported in pairs(tuning.targets[id].fields) do
        if field == supported then return true end
    end
    return false
end

tuning.valid_value = function(field, value)
    if field == "science_only" then return value == "on" or value == "off" end
    local number = tonumber(value)
    if number == nil or number == math.huge then return false end
    if field == "item_percent" or field == "unlock_percent" then
        return number >= 0 and number <= 100
    end
    if field == "item_retries" or field == "shuffle_passes" then
        return number >= 1 and number % 1 == 0 and (field == "item_retries" or number <= 5)
    end
    return false
end

tuning.inherited = function(id, field, startup)
    if field == "enabled" then
        return startup[tuning.targets[id].setting].value, "startup"
    end
    local parameter = tuning.parameters[field]
    if parameter.setting == nil then return parameter.default, "builtin" end
    local value = startup[parameter.setting].value
    if field == "science_only" then return value and "on" or "off", "startup" end
    return tostring(value), "startup"
end

return tuning
