-- The rocket capacity tooltip must describe items per rocket, not weight.
local factor = 1
package.loaded["src/lib/random/randnum"] = {
    rand = function(params)
        assert(params.dummy ~= nil, "item weights roll a factor, not a property")
        return params.dummy * factor
    end,
}
package.loaded["src/lib/random/rng"] = { key = function(params) return params.id end }
package.loaded["src/prototypes/categories"] = {
    normal_item_classes = { item = true },
    special_item_subgroups = {},
}
package.loaded["src/prototypes/data-utils"] = {}
package.loaded["src/lib/random/randprob"] = {}
package.loaded["src/lib/random/randbool"] = {}
package.loaded["src/randomizations/helpers/indirect"] = {}
package.loaded["src/prototypes/entities/trigger"] = {}
local descriptions = {}
package.loaded["src/localisation/locale"] = {
    create_localised_description = function(prototype, ratio, id, options)
        descriptions[prototype.name] = { ratio = ratio, id = id, options = options or {} }
    end,
}
defines = { prototypes = { item = { item = true } } }
data = { raw = {} }
randomizations = {}
require("src/randomizations/numerical/item")

local lift = 1000
local function run(weights, roll)
    factor = roll
    descriptions = {}
    local items = {}
    for name, weight in pairs(weights) do
        items[name] = { type = "item", name = name, subgroup = "fixture", weight = weight }
    end
    data.raw = {
        item = items,
        ["utility-constants"] = { default = { default_rocket_lift_weight = lift } },
    }
    randomizations.item_weights("item_weights")
    return items
end
local function near(actual, expected)
    assert(math.abs(actual - expected) < 1e-9, tostring(actual) .. " ~= " .. tostring(expected))
end

-- Lighter items: more fit, so the tooltip shows a capacity gain (green), not a weight loss.
local items = run({ light = 10, heavy = 300 }, 2)
near(items.light.weight, 5)
near(descriptions.light.ratio, 2)
-- 300 -> 150 per item is 3 -> 6 per rocket
near(descriptions.heavy.ratio, 2)
assert(not descriptions.light.options.flipped, "a capacity gain must color as an improvement")

-- Heavier items: fewer fit. Whole items only: 300 -> 600 per item is 3 -> 1 per rocket.
items = run({ light = 10, heavy = 300 }, 0.5)
near(descriptions.light.ratio, 0.5)
near(descriptions.heavy.ratio, 1 / 3)

-- The lift limit clamp keeps a one-per-rocket item at one, so its capacity is unchanged.
items = run({ full = lift }, 0.5)
near(items.full.weight, lift)
near(descriptions.full.ratio, 1)

-- Float noise must not drop a whole item: 1000 / (1000 / 3 * 1.0) is 3 per rocket.
items = run({ third = lift / 3 }, 1)
near(descriptions.third.ratio, 1)

-- Weightless items have no capacity limit before or after.
items = run({ weightless = 0 }, 2)
near(descriptions.weightless.ratio, 1)

-- Items too heavy to launch become one per rocket and get a note instead of a percentage.
items = run({ silo = 10 * lift }, 2)
near(items.silo.weight, lift)
assert(descriptions.silo.options.note[1] == "propertyrandomizer-tooltip.item_weights_now_launchable")

print("test-item-weights: ok")
