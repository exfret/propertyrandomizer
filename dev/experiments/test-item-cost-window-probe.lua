-- Observational probe loaded only into the cost-window experiment's snapshots.
local item_fluid = require("src/randomizations/unified/item-fluid")

local probe = {}
local original_ranks
local final_ranks
local original_count
local final_count
local recorded
local prices_recorded

local function ranks(graph, sort, travelers)
    local found = {}
    local count = 0
    for _, node_key in pairs(sort.pebble_keys) do
        local node = graph.nodes[node_key]
        if node ~= nil and ((travelers == true and node.trav == true) or (travelers == false and node.slot == true)) then
            local material = item_fluid.material_of_node(graph, node)
            if material ~= nil then
                local id = item_fluid.material_key(material)
                if found[id] == nil then
                    count = count + 1
                    found[id] = count
                end
            end
        end
    end
    return found, count
end

probe.order = function(graph, original, final)
    original_ranks, original_count = ranks(graph, original, false)
    final_ranks, final_count = ranks(graph, final, true)
    recorded = {}
    prices_recorded = {}
end

probe.price = function(position, identity, group, rank, reference, position_cost, identity_cost, target_cost, multiplier)
    local position_key = item_fluid.material_key(position)
    if prices_recorded[position_key] == nil then
        prices_recorded[position_key] = true
        log(table.concat({
            "COSTWINDOW_PRICE",
            position_key,
            item_fluid.material_key(identity),
            group or "",
            rank ~= nil and tostring(rank) or "",
            reference ~= nil and item_fluid.material_key(reference) or "",
            position_cost ~= nil and tostring(position_cost) or "",
            identity_cost ~= nil and tostring(identity_cost) or "",
            target_cost ~= nil and tostring(target_cost) or "",
            tostring(multiplier),
        }, "\t"))
    end
end

probe.scaled_result = function(recipe, result, multiplier)
    local amount = result.amount or math.max(result.amount_min or 0, result.amount_max or 0)
    if amount * multiplier > 1000 then
        log(table.concat({
            "COSTWINDOW_SCALE",
            recipe,
            item_fluid.material_key(result),
            tostring(amount),
            tostring(multiplier),
            tostring(amount * multiplier),
        }, "\t"))
    end
end

probe.mapping = function(position, identity, multiplier)
    local position_key = item_fluid.material_key(position)
    local identity_key = item_fluid.material_key(identity)
    if recorded[position_key] == nil then
        recorded[position_key] = true
        log(table.concat({
            "COSTWINDOW_MAP",
            position_key,
            identity_key,
            tostring(original_ranks[identity_key] or 0),
            tostring(original_ranks[position_key] or 0),
            tostring(original_count),
            tostring(final_ranks[identity_key] or 0),
            tostring(final_count),
            tostring(multiplier),
        }, "\t"))
    end
end

probe.final_order = function(graph, sort)
    local found = {}
    local count = 0
    for _, node_key in pairs(sort.pebble_keys) do
        local node = graph.nodes[node_key]
        local material = node ~= nil and item_fluid.material_of_node(graph, node) or nil
        if material ~= nil then
            local id = item_fluid.material_key(material)
            if original_ranks[id] ~= nil and found[id] == nil then
                count = count + 1
                found[id] = count
            end
        end
    end
    for id, rank in pairs(found) do
        log(table.concat({
            "COSTWINDOW_FINALRANK",
            id,
            tostring(rank),
            tostring(count),
        }, "\t"))
    end
end

probe.results = function(raw, looks_generated, marker)
    for name, recipe in pairs(raw.recipe) do
        if not looks_generated(recipe) then
            for _, result in pairs(recipe.results or {}) do
                local amount = result.amount or math.max(result.amount_min or 0, result.amount_max or 0)
                log(table.concat({
                    marker or "COSTWINDOW_RESULT",
                    name,
                    result.type,
                    result.name,
                    tostring(amount),
                }, "\t"))
            end
        end
    end
end

return probe
