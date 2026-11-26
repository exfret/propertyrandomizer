local descriptions = require("src/randomizations/planetary/biome-descriptions")
local locale = require("src/localisation/locale")
defines = {prototypes = {entity = {container = true}, item = {item = true}}}
local entity = {
    type = "container",
    name = "fixture",
    localised_description = "Existing entity text",
    tile_buildability_rules = {
        {required_tiles = {layers = {propertyrandomizer_biome_sandy = true}}},
        {required_tiles = {layers = {propertyrandomizer_biome_sandy = true}}},
        {colliding_tiles = {layers = {water_tile = true}}},
    },
}
local raw = {
    container = {
        fixture = entity,
        ["old-fixture"] = {type = "container", name = "old-fixture", tile_buildability_rules = entity.tile_buildability_rules},
        ordinary = {type = "container", name = "ordinary", localised_description = "Unchanged"},
    },
    item = {
        described = {type = "item", name = "described", place_result = "fixture", localised_description = "Existing item text"},
        inherited = {type = "item", name = "inherited", place_result = "fixture"},
        capped = {
            type = "item",
            name = "capped",
            place_result = "fixture",
            localised_description = "Full item text",
        },
        ordinary = {type = "item", name = "ordinary", place_result = "ordinary"},
    },
}
for index = 1, 10 do
    locale.add_description_modification(raw.item.capped, "Change " .. index, {newline = true})
end
descriptions.apply(raw, defines.prototypes)
local function count(value, key)
    if type(value) ~= "table" then return value == key and 1 or 0 end
    local result = 0
    for _, child in pairs(value) do result = result + count(child, key) end
    return result
end
for _, prototype in pairs({entity, raw.item.described, raw.item.inherited}) do
    assert(count(prototype.localised_description, "propertyrandomizer-biomes.description") == 1)
    assert(count(prototype.localised_description, "propertyrandomizer-biome-profile.sandy") == 1)
    assert(count(prototype.localised_description, "propertyrandomizer-biome-summary.sandy") == 0, "tooltips stay concise")
end
assert(count(entity.localised_description, "Existing entity text") == 1)
assert(count(raw.item.described.localised_description, "Existing item text") == 1)
assert(count(raw.item.inherited.localised_description, "Existing entity text") == 1)
assert(count(raw.item.capped.localised_description, "Change 10") == 1)
assert(count(raw.item.capped.localised_description, "propertyrandomizer-biomes.description") == 0)
assert(count(raw.item.capped.localised_description, "propertyrandomizer-description.more") == 1)
assert(raw.container["old-fixture"].localised_description == nil)
assert(raw.container.ordinary.localised_description == "Unchanged")
assert(raw.item.ordinary.localised_description == nil)
print("PASS biome descriptions preserve text and annotate entities and placing items once")
