local constants = require("src/config/constants")
local gutils = require("src/lib/graph/graph-utils")
local dutils = require("src/prototypes/data-utils")
local fluid_ports = require("src/prototypes/entities/fluid-ports")

local key = gutils.key

-- Handlers not in src/config/handler-ids.lua don't have options tables yet at this point, so create them here
-- (otherwise the blacklists below would be written into throwaway tables and silently lost)
local function unified_options(id)
    if randomization_info.options.unified[id] == nil then
        randomization_info.options.unified[id] = {
            blacklisted_pre = {},
            blacklisted_dep = {},
        }
    end
    return randomization_info.options.unified[id]
end

randomization_info.options.first_pass.blacklist = {}
-- Blacklist barrels
for _, recipe in pairs(data.raw.recipe) do
    if string.sub(recipe.name, -6, -1) == "barrel" then
        randomization_info.options.first_pass.blacklist[key("recipe", recipe.name)] = true
    end
end
for class, _ in pairs(defines.prototypes.item) do
    if data.raw[class] ~= nil then
        for _, item in pairs(data.raw[class]) do
            if string.sub(item.name, -6, -1) == "barrel" then
                randomization_info.options.first_pass.blacklist[key("item", item.name)] = true
            end
            -- Armors with grids all get their own electric network, potentially lagging the game; don't randomize them!
            if item.type == "armor" and item.equipment_grid ~= nil then
                randomization_info.options.first_pass.blacklist[key("item", item.name)] = true
            end
        end
    end
end
-- What rocket silos craft (rocket parts) goes straight into the rocket, so there's no item to move
for _, material in pairs(dutils.rocket_silo_results()) do
    if material.type == "item" then
        randomization_info.options.first_pass.blacklist[key("item", material.name)] = true
    end
end
-- Also do the rocket launch products (this is in particular for py, where the mechanics system would trip up otherwise)
for class, _ in pairs(defines.prototypes.item) do
    if data.raw[class] ~= nil then
        for _, item in pairs(data.raw[class]) do
            if item.rocket_launch_products ~= nil then
                for _, result in pairs(item.rocket_launch_products) do
                    randomization_info.options.first_pass.blacklist[key("item", result.name)] = true
                end
            end
        end
    end
end

randomization_info.options.first_pass.always_slot_pre = {
    [key("item-craft", "item")] = true,
    [key("entity-kill", "item")] = true,
    [key("item-burn", "item")] = true,
    [key("item", "item")] = true,
    [key("tile-mine", "item")] = true, -- Special handling
    [key("entity-mine", "item")] = true, -- Special handling
    [key("asteroid-chunk-mine", "item")] = true,
    -- A fluid position (a fluid-temperature node, see src/randomizations/unified/item-fluid.lua) keeps how it's made and that it flows in pipes
    [key("fluid-create-temperature", "fluid-temperature")] = true,
    [key("fluid-hold", "fluid-temperature")] = true,
}

randomization_info.options.first_pass.always_slot_dep = {
    [key("item", "recipe")] = true,
    -- Recipes take a fluid position through its temperature ranges
    [key("fluid-temperature", "fluid-temperature-range")] = true,
}

unified_options("entity-autoplace").blacklisted_dep = {
    [key("entity", "fulgoran-ruin-attractor")] = true,
}

-- Recipe ingredients: what each list means is in src/randomizations/unified/ingredient-blacklists.lua
-- Materials keeping their spots are still new ingredients elsewhere, as often as their uses say; only blacklisted_pre's never are (user, 2026-10-07)
local ingredient_lists = unified_options("recipe-ingredients")
ingredient_lists.blacklisted_pre = {}
ingredient_lists.kept_pre = {
    [key("item", "spoilage")] = true,
    [key("item", "yumako")] = true,
    [key("item", "jellynut")] = true,
}
-- Whatever mining a resource or asteroid chunk or pumping a tile gives stays where it is, so the recipes that process it keep it (smelting plates, plastic's coal, oil processing, crushing, ...)
for _, material in pairs(dutils.resource_materials()) do
    ingredient_lists.kept_pre[key(material.type, material.name)] = true
end
ingredient_lists.blacklisted_dep = {}
ingredient_lists.kept_dep = {
    [key("recipe", "basic-oil-processing")] = true,
    -- Preserve fuel sinks for fluids
    [key("recipe", "solid-fuel-from-heavy-oil")] = true,
    [key("recipe", "solid-fuel-from-light-oil")] = true,
    [key("recipe", "solid-fuel-from-petroleum-gas")] = true,
    -- Scrap recycling is captured by recycling recipe checks
    -- I would do jellynut/yumako, but it was throwing weird errors, so I just made them unrandomized as ingredients instead
    --[key("recipe", "jellynut-processing")] = true,
    --[key("recipe", "yumako-processing")] = true,
    [key("recipe", "ammoniacal-solution-separation")] = true,
    [key("recipe", "ice-melting")] = true,
    [key("recipe", "holmium-solution")] = true,
    [key("recipe", "holmium-plate")] = true,
    [key("recipe", "lithium-plate")] = true,
}
-- Recycling recipes keep their ingredients, which don't count as uses (they take nearly everything)
for _, recipe in pairs(data.raw.recipe) do
    local is_recycling = false
    for _, cat in pairs(recipe.categories or {"crafting"}) do
        if cat == "recycling" then
            is_recycling = true
        end
    end
    if is_recycling then
        ingredient_lists.blacklisted_dep[key("recipe", recipe.name)] = true
    end
end
-- Round trips (like fluoroketone cooling, which undoes what fusion does to it) break if one side's ingredients change
local round_trips = dutils.round_trips()
for recipe_name, _ in pairs(round_trips.recipes) do
    log("Round trip recipe: " .. recipe_name)
    if ingredient_lists.blacklisted_dep[key("recipe", recipe_name)] ~= true then
        ingredient_lists.kept_dep[key("recipe", recipe_name)] = true
    end
end
for material_key, material in pairs(round_trips.materials) do
    log("Round trip material: " .. material_key)
    ingredient_lists.kept_pre[key(material.type, material.name)] = true
end
-- Add barreling recipes, whose ingredients don't count as uses either (a barrel is always for its fluid)
-- Sensed by whether "barrel" is in the name
for _, recipe in pairs(data.raw.recipe) do
    if string.sub(recipe.name, -6, -1) == "barrel" then
        ingredient_lists.blacklisted_dep[key("recipe", recipe.name)] = true
        ingredient_lists.kept_dep[key("recipe", recipe.name)] = nil
    end
end
-- Inherently never a new ingredient: fluids no crafting machine can take in, like fusion plasma (the recipe-shape pool gave it to six recipes in a 2026-10-07 load, which no machine could then craft)
for _, fluid_name in pairs(fluid_ports.fluids_crafters_cannot_take()) do
    log("Ingredient no crafting machine can take: " .. fluid_name)
    ingredient_lists.blacklisted_pre[key("fluid", fluid_name)] = true
    ingredient_lists.kept_pre[key("fluid", fluid_name)] = nil
end
-- Also never a new ingredient: what rocket silos craft, which goes straight into the rocket (rocket parts; old-logic recipe randomization in 0.5.6 gave them to recipes like the atomic bomb)
for _, material in pairs(dutils.rocket_silo_results()) do
    log("Rocket silo result, never a new ingredient: " .. material.name)
    ingredient_lists.blacklisted_pre[key(material.type, material.name)] = true
    ingredient_lists.kept_pre[key(material.type, material.name)] = nil
end

unified_options("recipe-category").blacklisted_dep = {}

-- I don't know if this actually is needed right now (which is a good thing)
randomization_info.options.logic.contexts_in_order = {}
local contexts_in_order = randomization_info.options.logic.contexts_in_order
table.insert(contexts_in_order, {
    key({type = "planet", name = constants.starting_planet}),
})
table.insert(contexts_in_order, {
    key({type = "surface", name = "space-platform"}),
})
for _, planet in pairs({"nauvis", "fulgora", "gleba", "vulcanus"}) do
    if planet ~= constants.starting_planet then
        table.insert(contexts_in_order, {
            key({type = "planet", name = planet}),
        })
    end
end
table.insert(contexts_in_order, {
    key({type = "planet", name = "aquilo"}),
})

-- Raw material costs and the major resources come from the logic graph's cost model once it's built (src/cost/graph-cost.lua, called from data-final-fixes.lua)
-- A compat file can still set a material's cost here, which the derived costs then leave alone
randomization_info.options.cost.default_cost_table = {}
randomization_info.options.cost.major_raw_resources = {}