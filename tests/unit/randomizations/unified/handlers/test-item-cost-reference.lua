-- Exercise the real item handler's queued quantity changes with a small reflection world.
function table.deepcopy(value)
    if type(value) ~= "table" then
        return value
    end
    local copy = {}
    for key, entry in pairs(value) do
        copy[key] = table.deepcopy(entry)
    end
    return copy
end

log = function(message) end
mods = {}
defines = {
    prototypes = {
        entity = {},
    },
}
package.loaded["src/lib/random/rng"] = {}
package.loaded["src/localisation/locale"] = {}
package.loaded["src/prototypes/recipes/recipe-renames"] = {}
package.loaded["src/logic/builders/recycling-sources"] = {}
package.loaded["src/prototypes/looks"] = {}
package.loaded["src/lib/sort/context-sort"] = {}
package.loaded["src/prototypes/data-utils"] = {
    recalculate_spoil_burnt_results = function() end,
    get_all_prots = function(class)
        return class == "item" and data.raw.item or {}
    end,
    recipe_main_product = function(recipe)
        return nil
    end,
    replacement_gets_fuel = function(name)
        return false
    end,
}
package.loaded["src/randomizations/unified/item-fluid"] = {
    material_of_node = function(graph, node)
        local source = node.old_slot ~= nil and graph.nodes[node.old_slot] or node
        return {
            type = source.type,
            name = source.name,
        }
    end,
    material_key = function(material)
        return material.type .. ": " .. material.name
    end,
    prot = function(material)
        return data.raw[material.type][material.name]
    end,
    reflected_positions = function(identity_at)
        local result = {}
        for position, identity in pairs(identity_at) do
            result[identity] = position
        end
        return result
    end,
    fluid_containers = function(recipes)
        return {}
    end,
    container_recipes = function(containers)
        return {}
    end,
    FORM_ONLY_FIELDS = {
        fluid = {},
        item = {},
    },
}
package.loaded["src/cost/material-costs/sa"] = {
    costs = {
        ["item: costly"] = 400.08333333333,
        ["fluid: costly"] = 0.5,
        ["item: incoming"] = 17.685,
        ["item: early"] = 0.495375,
    },
}
package.loaded["src/cost/material-costs/py-full"] = {}

local gutils = require("src/lib/graph/graph-utils")
local handler = require("src/randomizations/unified/handlers/item")

local function reflected_multiplier(group, ranked, item_fluids, form)
    config = {
        item_fluids = item_fluids,
    }
    form = form or "item"
    local result = {
        type = form,
        name = "costly",
        amount = 1,
    }
    data = {
        raw = {
            item = {
                costly = {
                    name = "costly",
                },
                incoming = {
                    name = "incoming",
                },
                early = {
                    name = "early",
                },
            },
            fluid = {
                costly = {
                    name = "costly",
                },
            },
            recipe = {
                producer = {
                    name = "producer",
                    ingredients = {},
                    results = {
                        result,
                    },
                },
            },
            technology = {},
            resource = {},
            ["mining-drill"] = {},
        },
    }
    old_data_raw = table.deepcopy(data.raw)
    local slot = gutils.key(form, "costly")
    local incoming = gutils.key("item", "incoming")
    local trav = gutils.key("item", "incoming-trav")
    local early = gutils.key("item", "early")
    local graph = {
        nodes = {
            [slot] = {
                type = form,
                name = "costly",
            },
            [incoming] = {
                type = "item",
                name = "incoming",
            },
            [trav] = {
                type = "item",
                name = "incoming-trav",
                old_slot = incoming,
            },
            [early] = {
                type = "item",
                name = "early",
            },
            [gutils.key("recipe", "producer")] = {
                type = "recipe",
                name = "producer",
            },
        },
    }
    local group_of = {}
    local slots = {}
    local ranks = {}
    if group ~= nil then
        group_of[trav] = group
        slots[group] = {
            early,
        }
        ranks[group] = ranked and {
            [trav] = 1,
        } or {}
    end
    handler.initialize()
    handler.custom_prereq_search({
        slot_to_trav = {
            [slot] = trav,
        },
        trav_to_slot = {
            [trav] = slot,
        },
        split_graph = graph,
        mechanics_sets_to_ordered = slots,
        mechanics_sets_to_nodes = ranks,
        trav_to_mechanics_key = group_of,
    })
    changes = {}
    handler.reflect(graph, {}, {})
    for _, change in pairs(changes) do
        if change.tbl == result and change.prop == "amount" then
            return change.multiplier
        end
    end
    error("No result quantity change queued")
end

local function near(actual, expected)
    assert(math.abs(actual - expected) <= 1e-9 * math.max(1, math.abs(expected)), tostring(actual) .. " ~= " .. tostring(expected))
end

local own_price_ratio = 400.08333333333 / 17.685
near(reflected_multiplier("", true, true), own_price_ratio)
near(reflected_multiplier(nil, false, true), own_price_ratio)
near(reflected_multiplier("", true, false), own_price_ratio)
near(reflected_multiplier("protected", true, true), 400.08333333333 / 0.495375)
near(reflected_multiplier("protected", true, false), 400.08333333333 / 0.495375)
near(reflected_multiplier("protected", false, true), 1)
near(reflected_multiplier("", true, true, "fluid"), 0.5 / 17.685)
print("ok - empty mechanics keep identity prices; protected ranks and form conversion retain their pricing rules")
