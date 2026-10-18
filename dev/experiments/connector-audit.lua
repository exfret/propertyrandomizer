-- Isolated reachability experiments, not production reductions.
-- Do not pass these graphs to claiming, promotion or reflection: connector metadata and witness ranks have not been adapted for those APIs.
local gutils = require("src/lib/graph/graph-utils")
local top = require("src/lib/sort/context-sort")

local audit = {}

local function only(set)
    local first = next(set)
    return first ~= nil and next(set, first) == nil and first or nil
end

local function plain(edge)
    for field, _ in pairs(edge) do
        if field ~= "start" and field ~= "stop" and field ~= "object_type" then
            return false
        end
    end
    return true
end

local function delete_edge(graph, edge_key)
    gutils.remove_edge(graph, edge_key)
    graph[edge_key] = nil
end

local function delete_node(graph, node_key)
    graph.nodes[node_key] = nil
    graph[node_key] = nil
    graph.sources[node_key] = nil
end

-- A base's edge into it must be plain; abilities stay on its outgoing pairing.
-- Fused crafting-option bases are real multi-provider ORs, not source copies.
local function base_source(graph, node)
    local input = only(node.pre)
    if node.name == "" or node.op ~= "AND" or input == nil or not plain(graph.edges[input]) then
        return nil
    end
    return graph.edges[input].start
end

local function head_branch(graph, node)
    local output = only(node.dep)
    if node.name == "" or node.op ~= "OR" or output == nil or not plain(graph.edges[output]) then
        return nil
    end
    local branch_key = graph.edges[output].stop
    local branch = graph.nodes[branch_key]
    if branch.type ~= "orand" or branch.op ~= "AND" or only(branch.pre) ~= output then
        return nil
    end
    -- A split position/identity is a separate experiment, not a one-input branch.
    if branch.slot == true or branch.trav == true then
        return nil
    end
    return branch_key
end

local function fixed_branch(graph, node)
    local input, output = only(node.pre), only(node.dep)
    if node.name == "" or node.op ~= "AND" or input == nil or output == nil or not plain(graph.edges[output]) then
        return nil
    end
    local edge = graph.edges[input]
    if graph.nodes[edge.start].type == "head" or node.slot == true or node.trav == true then
        return nil
    end
    -- Production branches are read by item-craft and derived-recycling promises.
    if edge.item_craft == true or node.craft_option_only == true then
        return nil
    end
    return edge, graph.edges[output]
end

-- Read the footprint without touching the graph; these candidate counts do not predict stored pebbles after a new sort.
audit.inspect = function(graph, sort_info)
    local stored = {}
    for _, node_key in pairs(sort_info.pebble_keys) do
        stored[node_key] = (stored[node_key] or 0) + 1
    end
    local groups = {}
    local function add(group_key, node_key)
        local group = groups[group_key] or { nodes = 0, stored = 0, represented = 0 }
        groups[group_key] = group
        group.nodes = group.nodes + 1
        group.stored = group.stored + (stored[node_key] or 0)
        for _, _ in pairs(sort_info.node_to_context_inds[node_key] or {}) do
            group.represented = group.represented + 1
        end
    end
    for node_key, node in pairs(graph.nodes) do
        if node.type == "base" then
            add(base_source(graph, node) ~= nil and "base-source-copy" or "base-other", node_key)
        elseif node.type == "head" then
            add(head_branch(graph, node) ~= nil and "head-on-orand" or "head-other", node_key)
        elseif node.type == "orand" then
            add(fixed_branch(graph, node) ~= nil and "orand-fixed" or "orand-other", node_key)
        end
    end
    return groups
end

-- Each experiment changes a copy, leaving all edge metadata on the new edge.
-- Descriptor records preserve identity without a graph node, but do not implement existing connector APIs.
audit.compact = function(original, mode)
    local graph = table.deepcopy(original)
    local removed, skipped = {}, 0
    local keys = {}
    for node_key, _ in pairs(graph.nodes) do table.insert(keys, node_key) end
    table.sort(keys)
    for _, node_key in pairs(keys) do
        local node = graph.nodes[node_key]
        local replacement
        if mode == "bases" and node.type == "base" then
            replacement = base_source(graph, node)
            if replacement ~= nil then
                for output, _ in pairs(node.dep) do
                    local edge = graph.edges[output]
                    if graph.edges[gutils.ekey({ start = replacement, stop = edge.stop })] ~= nil then
                        replacement = nil
                        skipped = skipped + 1
                        break
                    end
                end
            end
            if replacement ~= nil then
                removed[node_key] = { source_key = replacement, descriptor = table.deepcopy(node) }
                delete_edge(graph, next(node.pre))
                for output, _ in pairs(table.deepcopy(node.dep)) do
                    local edge = table.deepcopy(graph.edges[output])
                    delete_edge(graph, output)
                    edge.start = replacement
                    gutils.add_edge(graph, replacement, edge.stop, edge)
                end
            end
        elseif mode == "heads" and node.type == "head" then
            replacement = head_branch(graph, node)
            if replacement ~= nil then
                for input, _ in pairs(node.pre) do
                    local edge = graph.edges[input]
                    if graph.edges[gutils.ekey({ start = edge.start, stop = replacement })] ~= nil then
                        replacement = nil
                        skipped = skipped + 1
                        break
                    end
                end
            end
            if replacement ~= nil then
                removed[node_key] = { source_key = replacement, descriptor = table.deepcopy(node) }
                delete_edge(graph, next(node.dep))
                -- An empty AND would make the detached branch a source; OR retains the head's empty behavior.
                graph.nodes[replacement].op = "OR"
                gutils.update_pre_info(graph, graph.nodes[replacement], 0)
                for input, _ in pairs(table.deepcopy(node.pre)) do
                    local edge = table.deepcopy(graph.edges[input])
                    delete_edge(graph, input)
                    edge.stop = replacement
                    gutils.add_edge(graph, edge.start, replacement, edge)
                end
            end
        elseif mode == "fixed-orands" and node.type == "orand" then
            local input, output = fixed_branch(graph, node)
            if input ~= nil then
                replacement = input.start
                if graph.edges[gutils.ekey({ start = input.start, stop = output.stop })] ~= nil then
                    replacement = nil
                    skipped = skipped + 1
                else
                    removed[node_key] = { source_key = replacement, descriptor = table.deepcopy(node) }
                    local edge = table.deepcopy(input)
                    delete_edge(graph, gutils.ekey(input))
                    delete_edge(graph, gutils.ekey(output))
                    edge.stop = output.stop
                    gutils.add_edge(graph, edge.start, edge.stop, edge)
                end
            end
        end
        if replacement ~= nil then
            delete_node(graph, node_key)
        end
    end
    return graph, removed, skipped
end

-- Compare context membership, never numerical ranks (which necessarily change).
audit.compare = function(graph, baseline, candidate)
    local lost, gained, examples = 0, 0, {}
    for node_key, _ in pairs(graph.nodes) do
        local before = baseline.node_to_context_inds[node_key] or {}
        local after = candidate.node_to_context_inds[node_key] or {}
        for context, _ in pairs(before) do
            if after[context] == nil then
                lost = lost + 1
                if #examples < 8 then table.insert(examples, { key = node_key, context = context, change = "lost" }) end
            end
        end
        for context, _ in pairs(after) do
            if before[context] == nil then
                gained = gained + 1
                if #examples < 8 then table.insert(examples, { key = node_key, context = context, change = "gained" }) end
            end
        end
    end
    return { lost = lost, gained = gained, examples = examples }
end

local function footprint(graph, sort_info)
    local nodes, edges, represented = 0, 0, 0
    for node_key, _ in pairs(graph.nodes) do
        nodes = nodes + 1
        for _, _ in pairs(sort_info.node_to_context_inds[node_key] or {}) do represented = represented + 1 end
    end
    for _, _ in pairs(graph.edges) do edges = edges + 1 end
    return "nodes=" .. nodes .. " edges=" .. edges .. " stored=" .. #sort_info.pebble_keys .. " represented=" .. represented
end

-- Install only in a frozen probe snapshot and stop immediately after experiments, before reduced graphs enter the randomization pipeline.
audit.install = function()
    local original_sort = top.sort
    top.sort = function(graph, state, new_conn, extra)
        local initial = original_sort(graph, state, new_conn, extra)
        if state == nil and initial.complex == true and initial.home_sets ~= nil then
            local split = false
            for _, node in pairs(graph.nodes) do if node.trav == true then split = true break end end
            if split then
                for group, counts in pairs(audit.inspect(graph, initial)) do
                    log("CONNECTORAUDIT group " .. group .. " nodes=" .. counts.nodes .. " stored=" .. counts.stored .. " represented=" .. counts.represented)
                end
                local sort_options = {
                    choose_randomly = false,
                    complex_contexts = true,
                    home_contexts = true,
                    home_sets = initial.home_sets,
                }
                -- Log timestamps measure individual sorts without another clock API.
                log("CONNECTORAUDIT begin baseline")
                local baseline = original_sort(graph, nil, nil, sort_options)
                log("CONNECTORAUDIT end baseline")
                local baseline_check = audit.compare(graph, initial, baseline)
                log("CONNECTORAUDIT variant baseline " .. footprint(graph, baseline) .. " lost=" .. baseline_check.lost .. " gained=" .. baseline_check.gained)
                for _, mode in pairs({ "bases", "heads", "fixed-orands", "combined" }) do
                    local candidate, removed, skipped
                    if mode == "combined" then
                        candidate, removed, skipped = audit.compact(graph, "bases")
                        for _, phase in pairs({ "heads", "fixed-orands" }) do
                            local next_removed, next_skipped
                            candidate, next_removed, next_skipped = audit.compact(candidate, phase)
                            skipped = skipped + next_skipped
                            for node_key, record in pairs(next_removed) do removed[node_key] = record end
                        end
                    else
                        candidate, removed, skipped = audit.compact(graph, mode)
                    end
                    log("CONNECTORAUDIT begin " .. mode)
                    local result = original_sort(candidate, nil, nil, sort_options)
                    log("CONNECTORAUDIT end " .. mode)
                    local check = audit.compare(candidate, baseline, result)
                    local count = 0
                    for _, _ in pairs(removed) do count = count + 1 end
                    log("CONNECTORAUDIT variant " .. mode .. " " .. footprint(candidate, result) .. " lost=" .. check.lost .. " gained=" .. check.gained .. " removed=" .. count .. " collisions=" .. skipped)
                    for _, example in pairs(check.examples) do
                        log("CONNECTORAUDIT example " .. mode .. " " .. example.change .. " " .. example.key .. " " .. top.context_name(example.context))
                    end
                end
                error("CONNECTORAUDIT_STOP: reachability experiments complete; not a full-game validation")
            end
        end
        return initial
    end
end

return audit
