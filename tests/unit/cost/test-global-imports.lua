-- Run from the mod root: lua tests/unit/cost/test-global-imports.lua
defines = {prototypes = {item = {item = 0}}}
local flow_cost = require("src/cost/flow-cost")
local global_imports = require("src/cost/global-imports")
local context_costs = require("src/cost/context-costs")

local function entry(name, amount)
    return {
        type = "item",
        name = name,
        amount = amount,
    }
end

local function material(name, weight)
    return {
        type = "item",
        name = name,
        weight = weight,
    }
end

local function fluid_entry(name, amount)
    return {
        type = "fluid",
        name = name,
        amount = amount,
    }
end

local function recipe(name, cost, product, amount)
    return {
        name = name,
        ingredients = {entry("ore", cost)},
        results = {entry(product, amount)},
    }
end

local function silo(crafts, capacity)
    return {
        launch_to_space_platforms = true,
        fixed_recipe = "launch",
        rocket_parts_required = crafts,
        lift_weight = capacity,
    }
end

local function fixture(pending)
    data = {
        raw = {
            item = {
                ore = material("ore", 100),
                payload = material("payload", 100),
                heavy = material("heavy", 1500),
                token = material("token", 1),
            },
            fluid = {liquid = fluid_entry("liquid")},
            recipe = {
                cheap = recipe("cheap", 1, "payload", 1),
                expensive = recipe("expensive", 20, "payload", 1),
                launch = recipe("launch", 3, "token", 1000),
            },
            ["rocket-silo"] = {carrier = silo(10, 1000)},
        },
    }
    local overrides = context_costs.data_overrides()
    if pending == true then
        overrides.cheap = {"blacklisted"}
    end
    local info = {
        contexts = {
            "A",
            "B",
        },
        raw_costs = {
            ["item-ore"] = 1,
            ["item-heavy"] = 1,
            ["fluid-liquid"] = 1,
        },
        local_raw = {
            A = {["item-ore"] = 1},
            B = {["item-ore"] = 1},
        },
        recipe_available = {
            A = {
                expensive = true,
                launch = true,
            },
            B = {
                cheap = true,
                launch = true,
            },
        },
        importable = {
            A = {
                ["item-payload"] = true,
                ["item-heavy"] = true,
            },
            B = {["item-payload"] = true},
        },
    }
    local params = {
        ing_overrides = overrides,
        item_recipe_maps = flow_cost.construct_item_recipe_maps(overrides),
        track_resources = {"item-ore"},
        global_imports = true,
        batch_imports = true,
    }
    return info, params, overrides
end

local function near(a, b)
    assert(a ~= nil and math.abs(a - b) < 1e-8, tostring(a) .. " vs " .. b)
end

local info, params = fixture()
local source = global_imports.new(info, params)
local quote, bill = source:quote("item-payload")
near(quote, 1.045 + 3.045)
near(bill["item-ore"], 4)
assert(source:quote("item-heavy") == nil)
assert(source:quote("fluid-liquid") == nil)
print("ok - freight uses rocket crafts and weight, not its recipe's output amount, and carries the rocket resource bill")

info, params = fixture()
params.import_items = {["item-payload"] = {weight = 200}}
source = global_imports.new(info, params)
near(source:quote("item-payload"), 1.045 + 2 * 3.045)
params.import_items["item-payload"] = false
source = global_imports.new(info, params)
assert(source:quote("item-payload") == nil)
print("ok - first-pass identity weight and form decide freight")

info, params = fixture()
data.raw["rocket-silo"].efficient = silo(20, 10000)
source = global_imports.new(info, params)
near(source:quote("item-payload"), 1.045 + 0.2 * 3.045)
data.raw["rocket-silo"].efficient.launch_to_space_platforms = false
data.raw["rocket-silo"].carrier.launch_to_space_platforms = false
source = global_imports.new(info, params)
assert(source:quote("item-payload") == nil)
print("ok - the best cargo launch cost per payload wins, and non-cargo silos supply no freight quote")

info, params = fixture()
local original_solver = flow_cost.determine_recipe_item_cost
local passes = 0
flow_cost.determine_recipe_item_cost = function(...)
    passes = passes + 1
    return original_solver(...)
end
local set = context_costs.new_set(info, params)
flow_cost.determine_recipe_item_cost = original_solver
assert(passes == 3, "one global pass and one per room, got " .. passes)
near(set:view("A", "full").material_to_cost["item-payload"], 4.09)
near(set:view("B", "full").material_to_cost["item-payload"], 1.045)
near(set:resource_view("A", "item-ore", "full").material_to_cost["item-payload"], 4)
assert(set.tiers.A["local"] == nil)
print("ok - one global source supplies each regional solve, local production can beat freight, and cost/resource views agree")

local overrides
info, params, overrides = fixture(true)
set = context_costs.new_set(info, params)
near(set:view("A", "full").material_to_cost["item-payload"], 20.045)
overrides.cheap = data.raw.recipe.cheap.ingredients
flow_cost.update_item_recipe_maps(params.item_recipe_maps, {data.raw.recipe.cheap}, overrides, true)
set:update("cheap")
-- The source advances immediately; regional import quotes retain the existing batch contract.
near(set.global_source:quote("item-payload"), 4.09)
near(set:view("A", "full").material_to_cost["item-payload"], 20.045)
set:invalidate_imports()
near(set:view("A", "full").material_to_cost["item-payload"], 4.09)
assert(set.stale_rooms.B == true)
print("ok - staged global quotes admit new routes in processing order, without borrowing another room's stale full tier")

-- A more expensive source must retract the old cheap import, including its resource bill.
set.global_source.costs.material_to_cost["item-payload"] = 50
set.global_source.costs.material_to_resources["item-payload"] = {["item-ore"] = 50}
set.global_source.quotes = {}
set:invalidate_imports()
near(set:view("A", "full").material_to_cost["item-payload"], 20.045)
near(set:resource_view("A", "item-ore", "full").material_to_cost["item-payload"], 20)
print("ok - raised import quotes rebuild the affected region and restore its local route")

info, params = fixture()
info.importable.A["item-payload"] = nil
set = context_costs.new_set(info, params)
near(set:view("A", "full").material_to_cost["item-payload"], 20.045)
print("ok - a cheap global quote does not grant delivery eligibility")

info, params = fixture()
data.raw.item.barrel = material("barrel", 20)
data.raw.item["liquid-barrel"] = material("liquid-barrel", 200)
info.raw_costs["item-barrel"] = 2
data.raw.recipe.fill = {
    name = "fill",
    ingredients = {
        fluid_entry("liquid", 10),
        entry("barrel", 1),
    },
    results = {entry("liquid-barrel", 1)},
}
data.raw.recipe.empty = {
    name = "empty",
    ingredients = {entry("liquid-barrel", 1)},
    results = {
        fluid_entry("liquid", 10),
        entry("barrel", 1),
    },
}
params.ing_overrides = context_costs.data_overrides()
params.item_recipe_maps = flow_cost.construct_item_recipe_maps(params.ing_overrides)
params.track_resources = {
    "item-ore",
    "fluid-liquid",
}
info.importable.A["item-liquid-barrel"] = true
info.importable.A["fluid-liquid"] = true
info.recipe_available.A.empty = true
source = global_imports.new(info, params)
quote, bill = source:quote("fluid-liquid", "A")
near(quote, 1 + 2 * 3.045 / 10 + 2 * 0.045 / 10)
near(bill["item-ore"], 0.6)
near(bill["fluid-liquid"], 1)
assert(source:quote("fluid-liquid", "B") == nil)
set = context_costs.new_set(info, params)
near(set:view("A", "full").material_to_cost["fluid-liquid"], quote)
assert(set:view("B", "full").material_to_cost["fluid-liquid"] == nil)
print("ok - fluid freight uses real container weight, fluid quantity and handling, gated by delivery and unpacking")

data.raw.fluid.position = fluid_entry("position")
info.raw_costs["fluid-position"] = 1
params.item_recipe_maps = flow_cost.construct_item_recipe_maps(params.ing_overrides)
params.import_materials = {["fluid-position"] = fluid_entry("liquid")}
params.import_items = {["fluid-position"] = false}
set = context_costs.new_set(info, params)
near(set:view("A", "full").material_to_cost["fluid-position"], quote)
assert(set:view("B", "full").material_to_cost["fluid-position"] == nil)
print("ok - a first-pass fluid position gains its identity's container route without granting it to other rooms")

info, params = fixture()
info.raw_costs["item-ore"] = 10
info.local_raw.A["item-ore"] = 10
source = global_imports.new(info, params)
near(source:quote("item-payload"), 4.09)
assert(info.raw_costs["item-ore"] == 10)
print("ok - the staged global source uses the cheapest raw source across rooms without changing regional seeds")

info, params = fixture()
data.raw.item.payload.weight = nil
params.item_weights = {payload = 200}
source = global_imports.new(info, params)
near(source:quote("item-payload"), 1.045 + 2 * 3.045)
print("ok - computed item weights are used when a prototype has no explicit weight")
