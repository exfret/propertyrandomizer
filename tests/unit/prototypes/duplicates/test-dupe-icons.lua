-- Plain-Lua regression tests for icons in src/prototypes/duplicates/dupe.lua: recipe numbering and copies without item badges (not loaded by the mod)
-- Run from the mod root: lua tests/unit/prototypes/duplicates/test-dupe-icons.lua
-- The tech tree rebuild (src/randomizations/rebuild/init.lua) gives each rebuilt technology its recipe's icons, and every layer has to grow with the first one, number badges too

-- Stand-ins for the Factorio environment
mods = {}
function table.deepcopy(tbl)
    if type(tbl) ~= "table" then
        return tbl
    end
    local copy = {}
    for k, v in pairs(tbl) do
        copy[k] = table.deepcopy(v)
    end
    return copy
end

-- Stand-ins for the modules src/prototypes/duplicates/dupe.lua loads, which these helpers don't use
package.loaded["src/prototypes/categories"] = {}
package.loaded["src/lib/random/rng"] = {}
package.loaded["src/localisation/locale"] = {}
package.loaded["src/prototypes/data-utils"] = {}
package.loaded["resource-autoplace"] = {}
package.loaded["src/prototypes/duplicates/dupe-graphics-manifest"] = {
    files = {},
}

local dupe = require("src/prototypes/duplicates/dupe")

local num_passed = 0
local function test(name, fn)
    fn()
    num_passed = num_passed + 1
    print("ok - " .. name)
end

test("a recipe copy's number badge keeps its size and place on a rebuilt technology", function()
    local recipe = {
        icons = {
            {
                icon = "plate.png",
                icon_size = 64,
            },
            dupe.recipe_number_icon(2),
        },
    }
    local icons = dupe.technology_icons(dupe.get_recipe_icons(recipe))
    -- A layer without a scale takes the technology's default by itself
    assert(icons[1].scale == nil and icons[1].shift == nil and icons[1].icon == "plate.png")
    assert(icons[2].scale == 4 / 6 and icons[2].shift[1] == 28 and icons[2].shift[2] == -28)
    -- The recipe keeps its own icons
    assert(recipe.icons[2].scale == 1 / 6 and recipe.icons[2].shift[1] == 7)
end)

test("a shift with named coordinates is scaled too", function()
    local icons = dupe.technology_icons({
        {
            icon = "fluid.png",
            icon_size = 64,
            scale = 0.25,
            shift = {
                x = -8,
                y = 4,
            },
        },
    })
    assert(icons[1].scale == 1 and icons[1].shift[1] == -32 and icons[1].shift[2] == 16)
end)

test("a recipe with a single icon gets it unchanged", function()
    local icons = dupe.technology_icons(dupe.get_recipe_icons({
        icon = "gear.png",
    }))
    assert(#icons == 1 and icons[1].icon == "gear.png" and icons[1].icon_size == 64 and icons[1].scale == nil)
end)

-- Stand-ins for what dupe.item reads: prototypes in data.raw, the item classes, rng keys and localised names
local function fresh_data()
    data = {
        raw = {
            tool = {},
            fluid = {},
            recipe = {},
            technology = {},
        },
    }
    function data:extend(prototypes)
        for _, prototype in pairs(prototypes) do
            self.raw[prototype.type] = self.raw[prototype.type] or {}
            self.raw[prototype.type][prototype.name] = prototype
        end
    end
    defines = {
        prototypes = {
            item = {
                tool = 0,
            },
            equipment = {},
        },
    }
    package.loaded["src/lib/random/rng"].key = function(info)
        return info.prototype.type .. ":" .. info.prototype.name
    end
    package.loaded["src/localisation/locale"].find_localised_name = function(prototype)
        return prototype.name
    end
    package.loaded["src/localisation/locale"].find_localised_description = function(prototype)
        return prototype.localised_description
    end
    data:extend({
        {
            type = "tool",
            name = "flask",
            icon = "flask.png",
        },
        {
            type = "recipe",
            name = "flask",
            results = {
                {
                    type = "item",
                    name = "flask",
                    amount = 1,
                },
            },
        },
    })
end

-- Whether any of the icon layers is a number badge
local function has_badge(icons)
    for _, layer in pairs(icons or {}) do
        if string.find(layer.icon, "number_", 1, true) ~= nil then
            return true
        end
    end
    return false
end

test("an item copy has no number badge on its icon or its recipe's", function()
    fresh_data()
    local copy = dupe.item(data.raw.tool.flask, 2)
    assert(copy.icons == nil and copy.icon == "flask.png")
    local recipe_copy = data.raw.recipe["flask-exfret-2-copy"]
    assert(recipe_copy ~= nil and recipe_copy.results[1].name == copy.name)
    assert(#recipe_copy.icons == 1 and recipe_copy.icons[1].icon == "flask.png" and not has_badge(recipe_copy.icons))
    -- The originals stay as they were
    assert(data.raw.tool.flask.icons == nil and data.raw.recipe.flask.icons == nil)
end)

test("the graphics mod supplies recolors while the same items qualify for copies without it", function()
    local original = "__made-up__/icons/flask.png"
    local recolored = "__propertyrandomizer-graphics__/graphics/dupes/2/made-up/icons/flask.png"
    local files = package.loaded["src/prototypes/duplicates/dupe-graphics-manifest"].files
    files[original] = 2
    for _, enabled in pairs({
        false,
        true,
    }) do
        mods["propertyrandomizer-graphics"] = enabled and "1.0.0" or nil
        fresh_data()
        local flask = data.raw.tool.flask
        flask.icon = original
        assert(dupe.item_has_recolor(flask, 2) and not dupe.item_has_recolor(flask, 3))
        local copy = dupe.item(flask, 2)
        assert(copy.icon == (enabled and recolored or original))
        assert(data.raw.recipe["flask-exfret-2-copy"].icons[1].icon == copy.icon)
    end
    mods["propertyrandomizer-graphics"] = nil
    files[original] = nil
end)

test("layered item and dark background icons keep their layers without duplicate badges", function()
    fresh_data()
    local original = data.raw.tool.flask
    original.icon = nil
    original.icons = {
        {icon = "flask.png"},
        {
            icon = "overlay.png",
            shift = {
                -2,
                1,
            },
        },
    }
    original.dark_background_icons = {{icon = "dark-flask.png"}}
    local copy = dupe.item(original, 2)
    assert(#copy.icons == 2 and not has_badge(copy.icons))
    assert(copy.icons[2].icon == "overlay.png" and copy.icons[2].shift[1] == -2)
    assert(#copy.dark_background_icons == 1 and not has_badge(copy.dark_background_icons))
    local recipe_copy = data.raw.recipe["flask-exfret-2-copy"]
    assert(#recipe_copy.icons == 2 and not has_badge(recipe_copy.icons))
    assert(#original.icons == 2 and #original.dark_background_icons == 1)
end)

test("a standalone recipe duplicate keeps its right corner badge", function()
    fresh_data()
    local copy = dupe.recipe(data.raw.recipe.flask, 2)
    assert(#copy.icons == 2 and has_badge(copy.icons))
    assert(copy.icons[2].shift[1] == 7 and copy.icons[2].shift[2] == -7)
end)

test("a technology copy keeps its layered icons without a duplicate badge", function()
    fresh_data()
    local original = {
        type = "technology",
        name = "research",
        icons = {
            {icon = "research.png"},
            {icon = "overlay.png"},
        },
        prerequisites = {"earlier-research"},
    }
    local copy = dupe.technology(original, 2)
    assert(#copy.icons == 2 and not has_badge(copy.icons))
    assert(copy.prerequisites[1] == "earlier-research-exfret-2-copy")
    assert(#original.icons == 2 and original.prerequisites[1] == "earlier-research")
end)

test("an entity copy keeps its layered icons without a duplicate badge", function()
    fresh_data()
    local original = {
        type = "assembling-machine",
        name = "machine",
        icons = {
            {icon = "machine.png"},
            {icon = "overlay.png"},
        },
    }
    local copy = dupe.entity(original, 2)
    assert(#copy.icons == 2 and not has_badge(copy.icons))
    assert(copy.icons[1].icon == "machine.png" and copy.icons[2].icon == "overlay.png")
    assert(#original.icons == 2 and copy.icons ~= original.icons)
end)

test("a two digit badge keeps its size and position on a rebuilt technology", function()
    local icons = {dupe.recipe_number_icon(20)}
    local technology_icons = dupe.technology_icons(icons)
    assert(string.find(technology_icons[1].icon, "number_20.png", 1, true) ~= nil)
    assert(#technology_icons == 1 and technology_icons[1].shift[1] == 28)
    for _, icon in pairs(technology_icons) do
        assert(icon.scale == 4 / 6 and icon.shift[2] == -28)
    end
    assert(icons[1].shift[1] == 7)
end)

test("the dupe numbers made follow the setting, as far as the recolored graphics and the number badges go", function()
    local manifest = package.loaded["src/prototypes/duplicates/dupe-graphics-manifest"]
    manifest.max_dupe = 9
    config = {
        num_dupes = 2,
    }
    -- The default: copies 2 and 3
    assert(dupe.highest_number() == 3)
    config.num_dupes = 1
    assert(dupe.highest_number() == 2)
    config.num_dupes = 8
    assert(dupe.highest_number() == 9)
    -- Every number up to the highest has its badge
    local badge = dupe.number_badge(9, 1, {
        0,
        0,
    })
    assert(dupe.max_icon_number == 99 and string.find(badge.icon, "number_nine.png", 1, true) ~= nil)
    -- Graphics made for fewer dupes than the setting asks for cap it
    manifest.max_dupe = 3
    assert(dupe.highest_number() == 3)
    manifest.max_dupe = nil
    config = nil
end)

print(num_passed .. " tests passed")
