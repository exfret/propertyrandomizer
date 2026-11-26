-- Run from the mod root: lua tests/unit/localisation/test-localisation.lua
local text = require("src/localisation/localised-text")
local locale = require("src/localisation/locale")
local search = require("src/runtime/explorer/explorer-localisation")
local customization = require("src/config/customization")

local function validate(value, depth)
    depth = depth or 0
    assert(depth <= 20, "localisation nesting exceeded")
    if type(value) == "table" then
        assert(type(value[1]) == "string" and #value <= 21, "invalid locale header or parameter count")
        for index = 2, #value do
            validate(value[index], depth + 1)
        end
    else
        assert(type(value) == "string", "prototype locale must contain strings or tables")
        assert(#value <= 200, "prototype locale literal too long")
    end
end
local parts = {}
for index = 1, 1000 do
    parts[index] = text.get("fixture.part", index)
end
local joined = text.join(parts, ", ")
validate(joined)
local function flatten(value)
    if type(value) ~= "table" then return value end
    if value[1] == "fixture.part" then return value[2] end
    local result = ""
    for index = 2, #value do result = result .. flatten(value[index]) end
    return result
end
local function count_key(value, key)
    if type(value) ~= "table" then return 0 end
    local count = value[1] == key and 1 or 0
    for index = 2, #value do
        count = count + count_key(value[index], key)
    end
    return count
end
assert(flatten(joined) == table.concat((function()
    local numbers = {}
    for index = 1, 1000 do numbers[index] = tostring(index) end
    return numbers
end)(), ", "), "wide locale lists must retain their order")

-- Each item that places the same entity borrows its description with a trailing newline.
local placed = {
    localised_description = {
        "",
        "Shared text",
    },
}
local first_description = locale.find_localised_description(placed, {with_newline = true})
for index = 2, 82 do
    locale.find_localised_description(placed, {with_newline = true})
end
validate(first_description)
assert(flatten(first_description) == "Shared text\n")
assert(flatten(placed.localised_description) == "Shared text")

-- A full concatenation or literal still has room for a newline in a separate node.
local full = {""}
for index = 1, 20 do
    table.insert(full, tostring(index))
end
local full_descriptions = {
    full,
    string.rep("x", 200),
}
for _, original in pairs(full_descriptions) do
    local owner = {localised_description = original}
    local with_newline = locale.find_localised_description(owner, {with_newline = true})
    validate(with_newline)
    assert(flatten(with_newline) == flatten(original) .. "\n")
end

-- The startup crash involved a translated technology-modifier addon reaching this helper.
defines = {prototypes = {fixture = {fixture = true}}}
local prototype = {type = "fixture", name = "sample", localised_description = "Original description"}
locale.create_localised_description(prototype, 1.2, "fixture", {
    addons = text.get("fixture.addon", text.get("fixture.modifier")),
})
validate(prototype.localised_description)
assert(count_key(prototype.localised_description, "fixture.addon") == 1)
for index = 2, 10 do
    locale.create_localised_description(prototype, 1.2, "fixture-" .. index, {addons = " (plain addon)"})
end
local marker = "propertyrandomizer-description.more"
local change = "propertyrandomizer-description.modification"
assert(count_key(prototype.localised_description, change) == 10)
assert(count_key(prototype.localised_description, marker) == 0)
local capped = locale.create_localised_description(prototype, 1.2, "fixture-11")
assert(capped[#capped][1] == marker)
assert(count_key(capped, "propertyrandomizer-tooltip.fixture-10") == 1)
assert(count_key(capped, "propertyrandomizer-tooltip.fixture-11") == 0)
assert(count_key(capped, change) == 10 and count_key(capped, marker) == 1)
for index = 12, 135 do
    assert(locale.add_description_modification(prototype, tostring(index)) == capped)
end
validate(prototype.localised_description)

-- A note replaces the percentage and the property name.
local noted = {type = "fixture", name = "noted", localised_description = "Original description"}
locale.create_localised_description(noted, 1, "fixture", {note = text.get("fixture.note")})
validate(noted.localised_description)
assert(count_key(noted.localised_description, "fixture.note") == 1, "the note takes the property name's place")
assert(not string.find(flatten(noted.localised_description), "%%"), "a note has no percentage")

-- A placing item shares one allowance across both descriptions and keeps both original texts.
local source = {localised_description = "Entity"}
local item = {localised_description = "Item"}
for index = 1, 7 do
    locale.add_description_modification(source, "E" .. index, {newline = true})
    locale.add_description_modification(item, "I" .. index, {newline = true})
end
local combined = locale.inherit_description(item, source)
assert(flatten(combined) == "Entity\nE1\nE2\nE3\nE4\nE5\nE6\nE7\nItem\nI1\nI2\nI3")
assert(count_key(combined, change) == 10 and count_key(combined, marker) == 1)
assert(combined[#combined][1] == marker)
assert(count_key(source.localised_description, change) == 7 and count_key(source.localised_description, marker) == 0)
assert(locale.add_description_modification(item, "Later") == combined)
validate(combined)

-- A prepended batch can use only the remaining slots, even on a copy of a wide original description.
local wide = {localised_description = joined}
for index = 1, 8 do
    locale.add_description_modification(wide, "A" .. index, {newline = true})
end
local copy = {localised_description = wide.localised_description}
local prefixed = locale.add_description_modification(copy, {
    "first",
    "second",
    "third",
}, {
    batch = true,
    prepend = true,
})
assert(flatten(prefixed) == "first\nsecond\n" .. flatten(wide.localised_description))
assert(count_key(prefixed, change) == 10 and count_key(prefixed, marker) == 1)
assert(count_key(wide.localised_description, change) == 8 and count_key(wide.localised_description, marker) == 0)
assert(locale.add_description_modification(copy, "fourth", {prepend = true}) == prefixed)
validate(prefixed)

-- A translated item and its annotated fallback have independent space for a new line.
local fallback = {
    localised_description = {
        "?",
        {"fixture.item"},
        capped,
    },
}
local alternatives = locale.add_description_modification(fallback, "New line", {newline = true})
assert(alternatives[1] == "?" and alternatives[3] == capped)
assert(count_key(alternatives[2], change) == 1 and count_key(alternatives[2], marker) == 0)
assert(flatten(alternatives[2]) == "\nNew line")
validate(alternatives)

local invalid = customization.parse("ON:unknown_randomization;PARAM:belt_speed.range=invalid")
assert(#invalid.warnings == 2 and #invalid.localised_warnings == 2)
for _, warning in pairs(invalid.localised_warnings) do validate(warning) end
assert(type(invalid.warnings[1]) == "string", "customizer diagnostics must keep their existing API")

storage = {}
local requests = 0
local function player(index, language)
    return {
        index = index,
        locale = language,
        request_translation = function(caption)
            requests = requests + 1
            return requests
        end,
    }
end
game = {players = {player(1, "de"), player(2, "fr")}}
local key = "node:fixture"
assert(search.value(game.players[1], key, text.get("fixture.name"), "fixture-id") == "fixture-id")
search.value(game.players[1], key, text.get("fixture.name"), "fixture-id")
assert(requests == 1, "pending translations must not be requested repeatedly")
search.on_translated({player_index = 1, id = 1, translated = true, result = "Übersetzter Name"})
assert(search.value(game.players[1], key, {}, "fixture-id") == "Übersetzter Name")
assert(search.matches("Übersetz", "Übersetzter Name", "fixture-id"))
assert(search.matches("FIXTURE", "Übersetzter Name", "fixture-id"))
assert(not search.matches("missing", "Übersetzter Name", "fixture-id"))
assert(search.value(game.players[2], key, {}, "fixture-id") == "fixture-id", "translations must be per player")
search.on_translated({player_index = 2, id = 2, translated = false, result = ""})
assert(search.value(game.players[2], key, {}, "fixture-id") == "fixture-id", "failed translation must retain its fallback")
search.invalidate(1)
search.on_translated({player_index = 1, id = 1, translated = true, result = "stale"})
game.players[1].locale = "fr"
assert(search.value(game.players[1], key, {}, "fixture-id") == "fixture-id", "locale changes discard stale translations")
assert(storage.explorer_translation_dirty[1])
print("ok - LocalisedString limits, table addons, warning compatibility and per-player translated search")

-- A recipe whose main product is a fluid of its own name is named after the fluid: prefixes gives every single-result recipe a main product, and Space Age's holmium solution then showed as item-name.holmium-solution
defines = {
    prototypes = {
        item = {
            item = 0,
        },
        fluid = {
            fluid = 0,
        },
        recipe = {
            recipe = 0,
        },
    },
}
data = {
    raw = {
        item = {},
        fluid = {
            solution = {
                type = "fluid",
                name = "solution",
            },
        },
    },
}
local solution_name = locale.find_localised_name({
    type = "recipe",
    name = "solution",
    main_product = "solution",
    results = {
        {
            type = "fluid",
            name = "solution",
            amount = 100,
        },
    },
})
assert(solution_name[1] == "fluid-name.solution", "a fluid main product is named as a fluid")
print("ok - a recipe named after the fluid it makes")
