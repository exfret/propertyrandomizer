-- Standalone elimination experiment. Not loaded by the mod.
-- Programs have topology and transformations, but no per-context state.
-- Deliberately recomputes programs: measure that work before choosing a cache.
local top = require("src/lib/sort/context-sort")
local logic = require("src/logic/state")
local ctx = require("src/logic/contexts/contexts")

local prototype = {}

local function count(t)
    local n = 0
    for _, _ in pairs(t) do n = n + 1 end
    return n
end

prototype.compile = function(graph, eliminate)
    local model = {
        nodes = {},
        rules = {},
        programs = {},
        inputs = 0,
        incidences = 0,
    }
    local carries = {}
    for k, n in pairs(graph.nodes) do
        if (logic.type_info[n.type] or {}).home_carrier == true then carries[k] = true end
    end
    local changed = true
    while changed do
        changed = false
        for k, n in pairs(graph.nodes) do
            local info = logic.type_info[n.type] or {}
            if carries[k] == nil and (info.research_input == true or info.relay == true) then
                for e, _ in pairs(n.dep) do
                    if carries[graph.edges[e].stop] == true then carries[k] = true; changed = true; break end
                end
            end
        end
    end
    local function removed(n)
        return eliminate and (n.type == "item-launch" or n.type == "item-deliver")
    end
    local function rule(k, n)
        return {
            key = k,
            type = n.type,
            name = n.name,
            op = n.op,
            cost = n.cost,
            slot_additional_cost = n.slot_additional_cost,
            carries = carries[k],
            inputs = {},
        }
    end
    for k, n in pairs(graph.nodes) do
        if removed(n) then
            model.programs[k] = rule(k, n)
        else
            model.nodes[k] = table.deepcopy(n)
            -- The experiment's dependencies live in rules, not stale graph adjacency.
            model.nodes[k].pre, model.nodes[k].dep = nil, nil
            model.rules[k] = rule(k, n)
        end
    end
    for _, edge in pairs(graph.edges) do
        local target = model.rules[edge.stop] or model.programs[edge.stop]
        table.insert(target.inputs, table.deepcopy(edge))
        model.inputs = model.inputs + 1
    end
    -- Count surviving dependency incidences, including repeated gates. No index is stored.
    local function leaves(rule, seen)
        assert(not seen[rule.key], "cycle entirely inside eliminated programs")
        seen[rule.key] = true
        local n = 0
        for _, edge in pairs(rule.inputs) do
            local p = model.programs[edge.start]
            n = n + (p and leaves(p, seen) or 1)
        end
        seen[rule.key] = nil
        return n
    end
    for _, r in pairs(model.rules) do model.incidences = model.incidences + leaves(r, {}) end
    return model
end

-- Boolean proofs and prices use the same topology, but the existing price engine operates in simple contexts and does not apply edge ability transformations.
local function evaluator(model, state, price_mode, slot)
    local function own(r)
        return (r.cost or 0) + (slot and r.slot_additional_cost or 0)
    end
    local evaluate, read
    read = function(k, c, ceiling)
        state.work = state.work + 1
        local program = model.programs[k]
        if program ~= nil then return evaluate(program, c, ceiling) end
        local rank = state.node_to_context_inds[k][c]
        if rank ~= nil and rank < ceiling then
            if price_mode == true then return state.prices[k][c] end
            return { rank }
        end
    end
    local function edge_value(edge, context, ceiling)
        local sources = price_mode and { context } or top.edge_source_contexts(state, edge, context)
        local best
        for _, c in pairs(sources) do
            local value = read(edge.start, c, ceiling)
            if value ~= nil and (best == nil or (price_mode == true and value < best)) then best = value end
        end
        return best
    end
    evaluate = function(r, outgoing, ceiling)
        state.work = state.work + 1
        local ci = state.context_info
        local home = ci.home[outgoing]
        if price_mode ~= true and home ~= nil and ci.research_homes == true and ci.home_full[home] == nil and r.carries ~= true then return nil end
        local best
        for _, incoming in pairs(state.contexts) do
            local sends = false
            for _, c in pairs(top.node_transmit(state, r, incoming)) do
                if c == outgoing then sends = true; break end
            end
            if sends then
                local value = r.op == "AND" and (price_mode and own(r) or {}) or nil
                for _, edge in pairs(r.inputs) do
                    local v = edge_value(edge, incoming, ceiling)
                    if r.op == "AND" then
                        if v == nil then value = nil; break end
                        if price_mode == true then
                            value = value + (edge.amount or 0) * v
                        else
                            for _, rank in pairs(v) do table.insert(value, rank) end
                        end
                    elseif v ~= nil then
                        if price_mode == true then
                            local pre = model.rules[edge.start] or model.programs[edge.start]
                            local a = edge.amount or 0
                            v = own(r) + (pre.op == "AND" and (a > 0 and v / a or 0)
                                or (a * v + (slot and edge.slot_additional_cost or 0)))
                        end
                        if value == nil or (price_mode == true and v < value) then value = v end
                    end
                end
                if value ~= nil and (best == nil or (price_mode == true and value < best)) then best = value end
            end
        end
        return best
    end
    return evaluate
end

prototype.sort = function(model, metadata, options)
    options = options or {}
    local state = options.state or {
        contexts = metadata.contexts,
        context_info = metadata.context_info,
        complex = metadata.complex,
        home_sets = metadata.home_sets,
        research_homes = metadata.research_homes,
        node_to_context_inds = {},
        pebble_keys = {},
        pebble_contexts = {},
        proofs = {},
        work = 0,
    }
    for k, _ in pairs(model.nodes) do state.node_to_context_inds[k] = state.node_to_context_inds[k] or {} end
    local keys = {}
    for k, _ in pairs(model.nodes) do table.insert(keys, k) end
    table.sort(keys, options.reverse and function(a, b) return a > b end or nil)
    local evaluate = evaluator(model, state, false, false)
    local discoverers = top.room_discoverers(model)
    local changed = true
    while changed do
        changed = false
        for _, k in pairs(keys) do
            for _, c in pairs(state.contexts) do
                if state.node_to_context_inds[k][c] == nil then
                    local ceiling = #state.pebble_keys + 1
                    local proof = evaluate(model.rules[k], c, ceiling)
                    if proof == nil then
                        local d = top.discovery_candidates(state, discoverers, model.nodes[k], c)
                        if d ~= nil and #d.own > 0 and #d.discoverers > 0 then
                            local plain = ctx.with_mask(c, ctx.without_ability(ctx.mask(c), ctx.ISOLATABILITY))
                            local plain_rank = state.node_to_context_inds[k][plain]
                            if state.home_sets == nil or plain_rank ~= nil then
                                proof = {
                                    d.own[1],
                                    d.discoverers[1],
                                }
                                if state.home_sets ~= nil then table.insert(proof, plain_rank) end
                            end
                        end
                    end
                    if proof ~= nil then
                        state.node_to_context_inds[k][c] = ceiling
                        state.pebble_keys[ceiling], state.pebble_contexts[ceiling] = k, c
                        state.proofs[ceiling] = proof
                        for _, rank in pairs(proof) do assert(rank < ceiling, "self-supporting witness") end
                        changed = true
                    end
                end
            end
        end
    end
    return state
end

-- Virtual queries return complete surviving prerequisite ranks, never a fabricated rank for the removed node.
-- A consumer must accept a proof bundle.
prototype.query = function(model, state, key, context, ceiling)
    local r = model.programs[key] or model.rules[key]
    if r == nil then return nil end
    return evaluator(model, state, false, false)(r, context, ceiling or (#state.pebble_keys + 1))
end

prototype.prices = function(model, metadata, slot)
    assert(not metadata.complex, "price oracle uses simple contexts")
    local state = prototype.sort(model, metadata)
    state.prices = {}
    for k, _ in pairs(model.nodes) do state.prices[k] = {} end
    local evaluate = evaluator(model, state, true, slot)
    local changed = true
    local rounds = 0
    while changed do
        changed = false
        rounds = rounds + 1
        assert(rounds < 100, "prototype price iteration did not converge")
        for k, r in pairs(model.rules) do
            for _, c in pairs(state.contexts) do
                local v = evaluate(r, c, math.huge)
                local old = state.prices[k][c]
                if v ~= nil and (old == nil or v < old - 1e-9) then state.prices[k][c] = v; changed = true end
            end
        end
    end
    return state.prices
end

prototype.stats = function(model, state)
    -- Count all retained model/state table entries, including shared context metadata once.
    -- This is topology/state accounting, not Lua allocator bytes or peak transient allocation.
    local seen = {}
    local tables, entries = 0, 0
    local function visit(value)
        if type(value) ~= "table" or seen[value] then return end
        seen[value] = true
        tables = tables + 1
        for k, v in pairs(value) do
            entries = entries + 1
            visit(k)
            visit(v)
        end
    end
    visit(model)
    visit(state)
    local proofs = 0
    for _, p in pairs(state.proofs) do proofs = proofs + #p end
    return {
        nodes = count(model.nodes),
        programs = count(model.programs),
        input_records = model.inputs,
        dependency_incidences = model.incidences,
        stored_pebbles = #state.pebble_keys,
        represented_contexts = top.num_contexts(state),
        proof_references = proofs,
        evaluations = state.work,
        retained_tables = tables,
        retained_entries = entries,
    }
end

return prototype
