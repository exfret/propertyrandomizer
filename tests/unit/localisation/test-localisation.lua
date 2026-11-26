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
local annotated = prototype.localised_description
assert(annotated[#annotated][2][1] == "fixture.addon")
for index = 1, 40 do
    locale.create_localised_description(prototype, 1.2, "fixture", {addons = " (plain addon)"})
end
validate(prototype.localised_description)

-- A note replaces the percentage and the property name.
local noted = {type = "fixture", name = "noted", localised_description = "Original description"}
locale.create_localised_description(noted, 1, "fixture", {note = text.get("fixture.note")})
validate(noted.localised_description)
local noted_parts = noted.localised_description
assert(noted_parts[#noted_parts - 1][1] == "fixture.note", "the note takes the property name's place")
assert(not string.find(noted_parts[#noted_parts - 2], "%%"), "a note has no percentage")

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
