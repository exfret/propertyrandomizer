local logged = {}
log = function(message)
    logged[#logged + 1] = message
end

package.loaded["src/randomizations/unified/item-fluid"] = {
    material_of_node = function(graph, node)
        local owner = node.old_slot ~= nil and graph.nodes[node.old_slot] or node
        return owner.material
    end,
    material_key = function(material)
        return material.type .. ": " .. material.name
    end,
}

local probe = require("dev/experiments/test-item-cost-window-probe")
local early = {
    type = "item",
    name = "early",
}
local late = {
    type = "item",
    name = "late",
}
local graph = {
    nodes = {
        early = {
            slot = true,
            material = early,
        },
        late = {
            slot = true,
            material = late,
        },
        early_trav = {
            trav = true,
            old_slot = "early",
        },
        late_trav = {
            trav = true,
            old_slot = "late",
        },
    },
}
probe.order(graph, {
    pebble_keys = {
        "early",
        "early",
        "late",
    },
}, {
    pebble_keys = {
        "late_trav",
        "late_trav",
        "early_trav",
    },
})
probe.mapping(early, late, 20)
probe.mapping(early, late, 20)
assert(#logged == 1, "one material at several contexts must only be counted once")
assert(logged[1] == "COSTWINDOW_MAP\titem: early\titem: late\t2\t1\t2\t1\t2\t20")

probe.results({
    recipe = {
        ordinary = {
            results = {
                {
                    type = "item",
                    name = "late",
                    amount = 5000,
                },
            },
        },
        generated = {
            generated = true,
            results = {
                {
                    type = "item",
                    name = "early",
                    amount = 60000,
                },
            },
        },
    },
}, function(recipe)
    return recipe.generated == true
end)
assert(#logged == 2, "generated recycling must not inflate the measured result counts")
assert(logged[2] == "COSTWINDOW_RESULT\tordinary\titem\tlate\t5000")
probe.final_order(graph, {
    pebble_keys = {
        "late",
        "late",
        "early",
    },
})
local ranks_seen = {}
for index = 3, #logged do
    ranks_seen[logged[index]] = true
end
assert(#logged == 4)
assert(ranks_seen["COSTWINDOW_FINALRANK\titem: late\t1\t2"])
assert(ranks_seen["COSTWINDOW_FINALRANK\titem: early\t2\t2"])
probe.price(early, late, nil, nil, late, 100, 20, 20, 5)
probe.price(early, late, nil, nil, late, 100, 20, 20, 5)
assert(#logged == 5)
assert(logged[5] == "COSTWINDOW_PRICE\titem: early\titem: late\t\t\titem: late\t100\t20\t20\t5")
probe.scaled_result("ordinary", {
    type = "item",
    name = "early",
    amount = 2,
}, 700)
assert(logged[6] == "COSTWINDOW_SCALE\tordinary\titem: early\t2\t700\t1400")
print("ok - material ranks are deduplicated and generated recycling is excluded")
