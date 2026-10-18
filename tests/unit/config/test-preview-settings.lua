-- Run from the mod root: lua tests/unit/config/test-preview-settings.lua
-- What the unified preview turns on, and which settings players see next to it (user, 2026-10-17), through settings.lua and the real src/config/init.lua
local prototypes = {}
data = {
    extend = function(_, entries)
        for _, entry in pairs(entries) do
            prototypes[entry.name] = entry
        end
    end,
}
mods = {}
dofile("settings.lua")

local function setting(name)
    local prototype = prototypes["propertyrandomizer-" .. name]
    assert(prototype ~= nil, "no setting " .. name)
    return prototype
end

-- Options players can turn on next to the preview, which it doesn't turn on itself
local options = {
    "unified-entity",
    "unified-entity-biters",
    "unified-spoiling",
    "planetary-lightning",
}
for _, name in pairs({ "unified-preview", table.unpack(options) }) do
    assert(setting(name).hidden ~= true and setting(name).forced_value == nil, name .. " must stay visible")
end
-- Hidden and forced off: what the preview includes, so they only come with it, and what it leaves out, which is off for now
local hidden_off = {
    "independent-deposits",
    "tech-tree-rebuild",
    "planetary-oceans",
    "planetary-fix-pass",
    "dupes",
    "planetary-resources",
    "planetary-biomes",
    "planetary-biome-placement",
    "planetary-freezing",
    "planetary-locks",
    "planetary-rewards",
    "planetary-connections",
    "planetary-enemies",
}
for _, name in pairs(hidden_off) do
    assert(setting(name).hidden == true and setting(name).forced_value == false, name .. " must be hidden and forced off")
end
-- Military rebalance is in the preview too, and stays on whenever biters are randomized without it
assert(setting("military-rebalance").hidden == true and setting("military-rebalance").forced_value == true)
-- Hidden at their defaults: the duplicate count with the duplicates, and military difficulty while it's tweaked
for _, name in pairs({ "dupe-count", "military-difficulty", "military-clear-time" }) do
    assert(setting(name).hidden == true, name .. " must be hidden")
end

-- A player's game: a hidden setting with forced_value takes it (https://wiki.factorio.com/Tutorial:Mod_settings), and every other one its default, unless the player turned it on.
-- The hidden propertyrandomizer-dev-unified gives dev_unified: true in the checkout, false in a release (prepare-release.sh forces it off).
local function load(dev_unified, turned_on)
    settings = {
        startup = {},
    }
    for name, prototype in pairs(prototypes) do
        local value = prototype.default_value
        if prototype.hidden == true and prototype.forced_value ~= nil then
            value = prototype.forced_value
        end
        settings.startup[name] = {
            value = value,
        }
    end
    settings.startup["propertyrandomizer-dev-unified"].value = dev_unified
    for _, name in pairs(turned_on) do
        assert(setting(name).hidden ~= true, "players can't turn on hidden " .. name)
        settings.startup["propertyrandomizer-" .. name].value = true
    end
    randomization_info = {
        options = {},
        warnings = {},
    }
    package.loaded["src/config/feature-flags"] = nil
    dofile("src/config/init.lua")
end

local included = {
    "tech_tree_rebuild",
    "planetary_oceans",
    "deposit_copies",
    "planetary_fix_pass",
    "military_rebalance",
}
local option_flags = {
    "entity_randomization",
    "entity_biters",
    "planetary_lightning",
}
local excluded = {
    "planetary_resources",
    "planetary_biomes",
    "planetary_biome_placement",
    "planetary_freezing",
    "planetary_locks",
    "planetary_rewards",
    "planetary_connections",
    "planetary_enemies",
}

local function check(flags, expected, what)
    for _, flag in pairs(flags) do
        assert(config[flag] == expected, what .. ": config." .. flag .. " should be " .. tostring(expected) .. ", got " .. tostring(config[flag]))
    end
end

for _, dev_unified in pairs({ true, false }) do
    local where = dev_unified and "checkout" or "release"
    load(dev_unified, { "unified-preview" })
    assert(config.dev_unified == true and config.dupes == nil)
    check(included, true, where .. " preview")
    check(option_flags, false, where .. " preview")
    check(excluded, false, where .. " preview")
    assert(config.unified["spoiling"] == false, where .. " preview: spoiling is an option")

    load(dev_unified, { "unified-preview", table.unpack(options) })
    check(included, true, where .. " preview with options")
    check(option_flags, true, where .. " preview with options")
    check(excluded, false, where .. " preview with options")
    assert(config.unified["spoiling"] == true)

    -- Without the preview, only military rebalance (forced on) is left of what it includes
    load(dev_unified, options)
    assert(config.dev_unified == dev_unified)
    check({ "tech_tree_rebuild", "planetary_oceans", "deposit_copies", "planetary_fix_pass" }, false, where .. " options without preview")
    check({ "military_rebalance", table.unpack(option_flags) }, true, where .. " options without preview")
end
print("ok - unified preview contents, its options and the hidden settings")
