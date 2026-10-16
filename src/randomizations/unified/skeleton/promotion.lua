-- Promotion keeps mechanic contexts and recipe reachability during randomization
-- See docs/glossary.md for terminology (promised pebble, backing, rank, promotion, fallback bundle)
--
-- A pebble is identified by its index (rank) in the sort, and it's *established* if it has a backing of established pebbles with strictly lower rank in the current random graph
-- In that graph, resolved recipes use their new ingredients and unresolved recipes use their vanilla ingredients (their fallback bundle)
-- Promised pebbles are established by construction, so the search stops at them
-- Promising an unresolved recipe pebble (r, c) promises its vanilla ingredient pebbles in c too (they're in its backing), which keeps r's vanilla ingredients a valid fallback when r is finally resolved
-- Since ranks strictly decrease along backings, induction on rank shows every promised pebble is reachable at the end
--
-- Derived recycling: recycling X returns the current ingredients of the recipe it inverts (src/logic/builders/recycling-sources.lua, also used by fixes.lua)
-- So an edge "X-recycling --> item-craft Y" only exists while Y is still an ingredient of that recipe
-- Promising something that uses such an edge before that recipe is resolved pins Y to it, and recipe randomization keeps pinned ingredients (vanilla ingredients contain every pin, so the fallback still works)
-- Mechanics that don't need derived recycling are promised first, so pins only come from ones that really do
--
-- Debt mode (params.debt, see notes/old/context-shift-report): the graph is superposed with an older world's (src/lib/graph/superpose.lua), like the game before a planetary change
-- The older world's own edges are debt edges: they keep its goals reachable, so promotion can start before anything pays for them, but the game doesn't have them
-- A pebble is *solvent* if it has a backing without debt edges, and solvent promises are a second tier (is_solvent_promised) kept the same way: each has a solvent backing of solvent promises with strictly lower rank
-- No choice may make a solvent pebble in a required context insolvent (the no-new-insolvency rule), so the goals promised without a solvent backing (owed) never grow, and whatever the choices pay for stays paid

local gutils = require("src/lib/graph/graph-utils")
local top = require("src/lib/sort/context-sort")
local logic = require("src/logic/init")
local protection = require("src/randomizations/unified/skeleton/protection")
local item_craft = require("src/logic/builders/item-craft")
local recycling_sources = require("src/logic/builders/recycling-sources")
local superpose = require("src/lib/graph/superpose")

local key = gutils.key

local promotion = {}

local function is_ingredient_owner_type(node_type)
    return node_type == "item" or node_type == "fluid-temperature-range"
end

-- params: graph (the random graph, or first pass's split graph when first pass ran), head_to_base (generic handlers' choices), pool_sort_info (optional, for reporting), complex (use complex room/ability contexts, with home contexts for the discovery rule)
-- params.connection_abilities (optional) is function(base, head) giving the abilities of the edge that connects a base to a head (see gutils.connect_base_head); by default a base keeps its original edge's abilities
-- Which mechanic contexts are promised follows protection.lua
-- params.planet_locked (optional) gives the contexts recipes locked to one planet keep, as node key --> context --> true (protection.planet_locked_recipe_contexts of the game before randomization, since promotion's own sort comes after first pass), and they're promised like mechanics
-- With first pass, the split graph must be used: it's the model reflection builds (e.g. item identities swapped), so reasoning over the unsplit graph would be about a different game
-- params.debt (optional) turns on debt mode: { graph = a superposition of logic graphs, debt_edges and old_nodes (both from superpose.union), is_goal = function(node_key, context) saying whether a mechanic pebble only the older world has must still be kept, goals = those goals as node key --> context --> true (optional, only for reporting) }
promotion.new = function(params)
    local head_to_base = params.head_to_base or {}

    local graph = table.deepcopy(params.graph)

    -- Abilities of the edge connecting base_key to head_key, like a spawn slot's loot not being automatable
    local function connection_abilities(base_key, head_key)
        local base = graph.nodes[base_key]
        if base.type ~= "base" then
            return nil
        end
        if params.connection_abilities ~= nil then
            return params.connection_abilities(base, graph.nodes[head_key])
        end
        return base.abilities
    end

    -- Heads a rewire left without a base (see try_rewires), which are unreachable rather than falling back to their vanilla base
    -- Heads whose edge says starts_detached begin this way: their vanilla base is only there so the edge could be claimed, like a unit's placing slot no item fills in vanilla
    local detached = {}

    -- Ranks come from a random sort of the current hybrid graph: generic handlers' choices applied, recipe ingredients still vanilla
    -- The pool sort is of the vanilla graph, which generic handlers have already rewired, so its ranks don't fit
    -- Heads chosen by a generic handler get that base, other cut heads get their vanilla base (unless they start detached), and connected heads that no handler reassigned (like first pass's own slot/trav heads) stay as they are
    for node_key, node in pairs(graph.nodes) do
        if node.type == "head" and node.name ~= "" then
            local new_base = head_to_base[node_key]
            if new_base ~= nil then
                for pre, _ in pairs(table.deepcopy(node.pre)) do
                    gutils.remove_edge(graph, pre)
                end
                gutils.connect_base_head(graph, new_base, node_key, connection_abilities(new_base, node_key))
            elseif node.starts_detached ~= nil then
                for pre, _ in pairs(table.deepcopy(node.pre)) do
                    gutils.remove_edge(graph, pre)
                end
                detached[node_key] = true
            elseif next(node.pre) == nil then
                gutils.connect_base_head(graph, node.old_base, node_key, connection_abilities(node.old_base, node_key))
            end
        end
    end
    local complex = params.complex == true
    -- With complex contexts, home contexts give the order-independent discovery rule (see context-sort.lua), using the vanilla home sets
    local sort_info = top.sort(graph, nil, nil, {
        choose_randomly = true,
        complex_contexts = complex,
        home_contexts = complex,
    })

    -- Debt mode: add the older world's own nodes and edges (see the top of this file), then continue the same sort through them
    -- So ranks are solvency-first: everything the game has ranks before anything that needs a debt edge, and what's solvent now has a solvent backing of earlier pebbles
    local debt = params.debt
    -- Edge key --> true for the debt edges in this graph
    local is_debt_edge = {}
    if debt ~= nil then
        local added, skipped = superpose.add_debt(graph, debt)
        for _, edge in pairs(added) do
            is_debt_edge[gutils.ekey(edge)] = true
        end
        sort_info = superpose.continue_through_debt(graph, sort_info, added)
        -- An old node without prerequisites isn't reached by continuing from edges
        local num_unreached_sources = 0
        for node_key, _ in pairs(debt.old_nodes) do
            if next(graph.nodes[node_key].pre) == nil then
                num_unreached_sources = num_unreached_sources + 1
            end
        end
        log("Promotion: debt mode, " .. #added .. " debt edges added, " .. #skipped .. " skipped, " .. num_unreached_sources .. " old nodes without prerequisites left unreached")
        for _, text in pairs(skipped) do
            log("Promotion: debt edge skipped: " .. text)
        end
    end
    local pebble_keys = sort_info.pebble_keys
    local pebble_contexts = sort_info.pebble_contexts
    local nci = sort_info.node_to_context_inds

    -- With no identity pass, this initial sort already represents the native fallback world.
    -- Keep the same planet-locked contexts the first pass normally captures, without another sort.
    local planet_locked = params.planet_locked
    if params.protect_planet_locked == true then
        planet_locked = protection.planet_locked_recipe_contexts(graph, sort_info)
    end

    local state = {
        -- ind --> true
        is_promised = {},
        num_promised = 0,
        -- Debt mode: the solvent tier of promises, ind --> true (a subset of is_promised)
        is_solvent_promised = {},
        num_solvent_promised = 0,
        -- Debt mode: how many owed goals the choices have paid for
        num_paid = 0,
        -- recipe node key --> list of ingredient owner node keys
        resolved = {},
    }
    -- Debt mode: goals (mechanic pebbles, recipes and other dependents kept in a context) promised without a solvent backing, ind --> true
    local owed = {}

    -- recipe node key --> { fixed = list of non-ingredient prereqs ({ key, edge }), vanilla_owners = list of ingredient owner keys, loop_owners = owner key --> the abilities its edge adds, for an item the recipe makes more of than it takes (src/prototypes/recipes/recipe-loops.lua) }
    -- Ingredient heads are the subdivided item/fluid --> recipe edges; they are cut in the random graph
    local recipe_info = {}
    local function get_recipe_info(recipe_key)
        if recipe_info[recipe_key] == nil then
            local info = {
                fixed = {},
                vanilla_owners = {},
                vanilla_owner_by_material = {},
                loop_owners = {},
            }
            for pre, _ in pairs(graph.nodes[recipe_key].pre) do
                local prenode = gutils.prenode(graph, pre)
                local owner
                if prenode.type == "head" and prenode.old_base ~= nil then
                    local base = graph.nodes[prenode.old_base]
                    local base_pre = gutils.prenodes(graph, base)[1]
                    if base_pre ~= nil and is_ingredient_owner_type(base_pre.type) then
                        owner = base_pre
                    end
                end
                if owner ~= nil then
                    table.insert(info.vanilla_owners, key(owner))
                    -- A positive loop's edge adds automatability, which its owner carries in for the recipe (owner_pre)
                    if prenode.self_loop ~= nil then
                        info.loop_owners[key(owner)] = prenode.abilities
                    end
                    local material_key
                    if owner.type == "fluid-temperature-range" then
                        material_key = key("fluid", gutils.deconstruct(owner.name).type)
                    else
                        material_key = key(owner)
                    end
                    info.vanilla_owner_by_material[material_key] = key(owner)
                else
                    table.insert(info.fixed, {
                        key = key(prenode),
                        edge_key = pre,
                    })
                end
            end
            recipe_info[recipe_key] = info
        end
        return recipe_info[recipe_key]
    end

    -- Derived recycling edges, as orand key --> { source = key of the inverted recipe R, material = key of the returned item Y, recycling = key of the recycling recipe }
    local derived_orand = {}
    -- recipe key --> set of keys of the recycling recipes that invert it
    local recycling_of = {}
    local num_derived_edges = 0
    for node_key, node in pairs(graph.nodes) do
        if node.type == "orand" then
            local child_key = graph.orand_to_child[node_key]
            local parent_key = graph.orand_to_parent[node_key]
            local child = child_key ~= nil and graph.nodes[child_key] or nil
            local parent = parent_key ~= nil and graph.nodes[parent_key] or nil
            if child ~= nil and parent ~= nil and child.type == "recipe" and (parent.type == "item-craft" or gutils.unique_pre(graph, node).item_craft == true) then
                local source_name = recycling_sources.get(old_data_raw)[child.name]
                local source_key = source_name ~= nil and key("recipe", source_name) or nil
                if source_key ~= nil and graph.nodes[source_key] ~= nil then
                    derived_orand[node_key] = {
                        source = source_key,
                        material = key("item", parent.name),
                        recycling = child_key,
                    }
                    recycling_of[source_key] = recycling_of[source_key] or {}
                    recycling_of[source_key][child_key] = true
                    num_derived_edges = num_derived_edges + 1
                end
            end
        end
    end
    log("Promotion: " .. num_derived_edges .. " derived recycling edges")

    -- recipe key --> material key --> true: ingredients a recipe must keep because a promise relies on its recycling returning them
    local pins = {}
    local num_pins = 0
    -- Production aggregator key (item-craft, folded item or crafting option base) --> list of recycling recipes that return it only because of a resolved recipe's new ingredients.
    local new_providers = {}
    -- Turned off while promising mechanics that don't need derived recycling
    local allow_derived = true

    local function recipe_has_material(recipe_key, material_key)
        local owners = state.resolved[recipe_key]
        if owners == nil then
            return true
        end
        for _, owner_key in pairs(owners) do
            if owner_key == material_key then
                return true
            end
        end
        for _, pre in pairs(get_recipe_info(recipe_key).fixed) do
            if pre.key == material_key then
                return true
            end
        end
        return false
    end

    -- Whether node_key isn't a derived recycling edge that has been lost (or is currently disallowed)
    local function derived_valid(node_key)
        local d = derived_orand[node_key]
        if d == nil then
            return true
        end
        if not allow_derived then
            return false
        end
        return recipe_has_material(d.source, d.material)
    end

    -- New ingredients of a recipe are now returned by the recycling recipes that invert it
    local function note_new_ingredients(recipe_key, owner_keys)
        for recycling_key, _ in pairs(recycling_of[recipe_key] or {}) do
            for _, owner_key in pairs(owner_keys) do
                local owner = gutils.deconstruct(owner_key)
                if owner.type == "item" then
                    for _, item_craft_key in pairs(item_craft.targets(graph, owner.name)) do
                        local target = graph.nodes[item_craft_key]
                        local exists = false
                        for pre, _ in pairs(target.pre) do
                            if graph.orand_to_child[graph.edges[pre].start] == recycling_key then
                                exists = true
                            end
                        end
                        if not exists then
                            new_providers[item_craft_key] = new_providers[item_craft_key] or {}
                            table.insert(new_providers[item_craft_key], recycling_key)
                        end
                    end
                end
            end
        end
    end

    -- Establishability cache; only valid until the next resolve/commit
    local memo = {}
    local support = {}
    -- The same for solvency (debt mode)
    local memo_solvent = {}
    local support_solvent = {}
    local backing_bounds = {}
    local cache_rewires = false
    local connection_ranks = {}
    local proof_parents = {}
    local proving
    local function clear_cache()
        memo = {}
        support = {}
        memo_solvent = {}
        support_solvent = {}
        backing_bounds = {}
        proof_parents = {}
    end

    -- During a series of rewires, record every proof query, including failed
    -- alternatives and queries satisfied by a promise. Either can affect a
    -- cached parent's result after the queried node changes.
    local function watch_proof(ind)
        if proving ~= nil and proving ~= ind then
            local parents = proof_parents[ind]
            if parents == nil then
                parents = {}
                proof_parents[ind] = parents
            end
            parents[proving] = true
        end
    end

    local function clear_rewired(changes)
        if not cache_rewires then
            clear_cache()
            return
        end
        local pending, seen = {}, {}
        local function invalidate_node(node_key)
            for _, ind in pairs(nci[node_key] or {}) do
                backing_bounds[ind] = nil
                if not seen[ind] then
                    seen[ind] = true
                    table.insert(pending, ind)
                end
            end
        end
        for _, change in pairs(changes) do
            invalidate_node(change.node_key)
            -- Changing a head's outgoing edge can also change its backing bound.
            for _, pre_key in pairs(change.remove or {}) do
                if graph.nodes[pre_key].type == "head" then invalidate_node(pre_key) end
            end
            if change.add ~= nil and graph.nodes[change.add].type == "head" then invalidate_node(change.add) end
        end
        local next_ind = 1
        while next_ind <= #pending do
            local ind = pending[next_ind]
            next_ind = next_ind + 1
            memo[ind], support[ind] = nil, nil
            memo_solvent[ind], support_solvent[ind] = nil, nil
            for parent, _ in pairs(proof_parents[ind] or {}) do
                if not seen[parent] then
                    seen[parent] = true
                    table.insert(pending, parent)
                end
            end
            proof_parents[ind] = nil
        end
    end

    -- Ranks of the pebbles of prereq pre that get context to its dependent, earliest first
    -- pre is { key, edge_key }; with complex contexts the edge can add or remove abilities (see top.edge_source_contexts)
    -- Substituted prereqs have no edge_key: ingredient owners carry abilities only as their recipe's own positive loop (owner_pre), and chosen bases carry their connection's as pre.abilities
    local function pre_inds(pre, context)
        local context_inds = nci[pre.key]
        if context_inds == nil then
            return {}
        end
        local edge = pre
        if pre.edge_key ~= nil then
            edge = graph.edges[pre.edge_key]
        end
        if not complex or edge == nil or (edge.abilities == nil and top.edge_keeps_context(sort_info, edge, context)) then
            return { context_inds[context] }
        end
        local inds = {}
        for _, source in pairs(top.edge_source_contexts(sort_info, edge, context)) do
            if context_inds[source] ~= nil then
                table.insert(inds, context_inds[source])
            end
        end
        table.sort(inds)
        return inds
    end

    -- Earliest such pebble, or nil
    local function pre_ind(pre, context)
        local context_inds = nci[pre.key]
        if context_inds == nil then
            return nil
        end
        local edge = pre
        if pre.edge_key ~= nil then
            edge = graph.edges[pre.edge_key]
        end
        if not complex or edge == nil or (edge.abilities == nil and top.edge_keeps_context(sort_info, edge, context)) then
            return context_inds[context]
        end
        local earliest
        for _, source in pairs(top.edge_source_contexts(sort_info, edge, context)) do
            local ind = context_inds[source]
            if ind ~= nil and (earliest == nil or ind < earliest) then
                earliest = ind
            end
        end
        return earliest
    end

    -- Rank of a node's own pebble in context (for heads, which have no edge abilities)
    local function node_ind(node_key, context)
        local context_inds = nci[node_key]
        return context_inds ~= nil and context_inds[context] or nil
    end

    -- The prereq an ingredient owner stands for in a recipe: the owner itself, adding automatability when the recipe makes more of it than it takes (a positive loop, src/prototypes/recipes/recipe-loops.lua), since the recipe then keeps itself going once started
    -- Owners never carry other abilities, and a recipe only loops through an ingredient it had in vanilla, since new ingredients are never its own results (handlers/recipe-ingredients.lua)
    local function owner_pre(recipe_key, owner_key)
        return {
            key = owner_key,
            abilities = get_recipe_info(recipe_key).loop_owners[owner_key],
        }
    end

    -- The rank a pebble's backing must stay below: its own, except for a head's
    -- A head only ever backs its dependent, so its pebble can use anything established before the dependent's pebble in the same context
    -- Its own rank only reflects its vanilla base: a head whose vanilla base is free (like a resource that needs no mining fluid) sorts near the start however late its dependent comes, so no later base could ever pass
    -- Ranks still strictly decrease along backings if the head's pebble counts as ranked just before its dependent's; a dependent that changes contexts keeps the head's own rank
    local function backing_bound(ind)
        if backing_bounds[ind] ~= nil then return backing_bounds[ind] end
        local pebble_key, pebble_context = pebble_keys[ind], pebble_contexts[ind]
        local node = graph.nodes[pebble_key]
        if node.type ~= "head" then
            return ind
        end
        local bound = ind
        local dep = gutils.unique_depnode(graph, node)
        if dep ~= nil and logic.type_info[dep.type].context == nil then
            bound = math.max(ind, node_ind(key(dep), pebble_context) or ind)
        end
        backing_bounds[ind] = bound
        return bound
    end

    -- A base as a prereq of a head, carrying the abilities of the edge connecting them
    local function base_pre(base_key, head_key)
        return {
            key = base_key,
            abilities = connection_abilities(base_key, head_key),
        }
    end

    -- Prereqs ({ key, edge_key }) of a node in the current random graph
    -- Recipe ingredient heads are replaced by ingredient owners (new if resolved, vanilla otherwise)
    -- Other cut heads get the base chosen by their generic handler, or their vanilla base if none was chosen
    local function get_pres(node)
        local pres = {}
        if node.type == "recipe" then
            local info = get_recipe_info(key(node))
            for _, pre in pairs(info.fixed) do
                table.insert(pres, pre)
            end
            for _, owner_key in pairs(state.resolved[key(node)] or info.vanilla_owners) do
                table.insert(pres, owner_pre(key(node), owner_key))
            end
        elseif node.type == "head" and next(node.pre) == nil then
            if detached[key(node)] == nil then
                table.insert(pres, base_pre(head_to_base[key(node)] or node.old_base, key(node)))
            end
        else
            for pre, _ in pairs(node.pre) do
                table.insert(pres, {
                    key = graph.edges[pre].start,
                    edge_key = pre,
                })
            end
            for _, recycling_key in pairs(new_providers[key(node)] or {}) do
                table.insert(pres, { key = recycling_key })
            end
        end
        return pres
    end

    -- Nodes that discover each room (for the isolatability discovery rule in context-sort.lua), found when first needed
    local room_discoverers

    local establish
    local establish_solvent

    -- Tries to find a backing for pebble ind among the given prereq keys in the given context, with est (establish or establish_solvent) for the pebbles it uses
    -- Returns the list of support inds, or nil if there's none (op is "AND" or "OR")
    local function back_with(ind, pres, op, context, est)
        if op == "AND" then
            local inds = {}
            for _, pre in pairs(pres) do
                local found
                for _, i in pairs(pre_inds(pre, context)) do
                    if i < ind and est(i) then
                        found = i
                        break
                    end
                end
                if found == nil then
                    return nil
                end
                table.insert(inds, found)
            end
            return inds
        else
            -- Earliest provider first, falling back to later providers
            local candidates = {}
            for _, pre in pairs(pres) do
                for _, i in pairs(pre_inds(pre, context)) do
                    if i < ind then
                        table.insert(candidates, i)
                    end
                end
            end
            table.sort(candidates)
            for _, i in pairs(candidates) do
                if est(i) then
                    return { i }
                end
            end
            return nil
        end
    end

    -- Transmission depends on the node's kind and the fixed sort contexts, not
    -- on its changing prerequisites. Keep this part across proof-cache resets;
    -- whether any incoming context has an earlier backing is still recomputed.
    local transmitting_contexts = {}
    local function incoming_contexts(ind, node, outgoing_context)
        if not complex and sort_info.home_sets == nil then return sort_info.contexts end
        if transmitting_contexts[ind] == nil then
            local incoming = {}
            for _, context in pairs(sort_info.contexts) do
                for _, outgoing in pairs(top.node_transmit(sort_info, node, context)) do
                    if outgoing == outgoing_context then
                        table.insert(incoming, context)
                        break
                    end
                end
            end
            transmitting_contexts[ind] = incoming
        end
        return transmitting_contexts[ind]
    end

    -- A backing for pebble ind in the current graph, or nil; with solvent (debt mode), one without debt edges
    local function compute_support(ind, solvent)
        local pebble_key, pebble_context = pebble_keys[ind], pebble_contexts[ind]
        local node = graph.nodes[pebble_key]
        if not derived_valid(pebble_key) then
            return nil
        end
        local est = establish
        local pres = get_pres(node)
        if solvent then
            -- Only the older world has its own nodes, so they're never solvent
            if debt.old_nodes[pebble_key] ~= nil then
                return nil
            end
            est = establish_solvent
            -- Debt edges only go into OR nodes the game has, so leaving them out is what the game has
            local kept = {}
            for _, pre in pairs(pres) do
                if pre.edge_key == nil or is_debt_edge[pre.edge_key] == nil then
                    table.insert(kept, pre)
                end
            end
            pres = kept
        end

        if #pres == 0 then
            -- Sources: AND with no prereqs is vacuously satisfied, OR with none never is
            if node.op == "AND" then
                return {}
            end
            return nil
        end

        if logic.type_info[node.type].context == nil then
            return back_with(backing_bound(ind), pres, node.op, pebble_context, est)
        end

        -- Forgetters and emitters can send out this pebble's context from other incoming contexts (see top.node_transmit)
        -- Try those incoming contexts in order of how early their prereqs are (mirrors top.path)
        local contexts = {}
        for _, context in pairs(incoming_contexts(ind, node, pebble_context)) do
            local score
            for _, pre in pairs(pres) do
                local i = pre_ind(pre, context)
                if node.op == "AND" then
                    if i == nil then
                        score = nil
                        break
                    end
                    score = math.max(score or 0, i)
                elseif i ~= nil and (score == nil or i < score) then
                    score = i
                end
            end
            if score ~= nil and score < ind then
                table.insert(contexts, {
                    context = context,
                    score = score,
                })
            end
        end
        table.sort(contexts, function(a, b) return a.score < b.score end)
        for _, entry in pairs(contexts) do
            local inds = back_with(ind, pres, node.op, entry.context, est)
            if inds ~= nil then
                return inds
            end
        end

        -- Isolatable tech contexts can also come from the discovery rule (see top.discovery_candidates): the backing is then an earlier pebble of the tech itself (in a home context of the room's home set) and an earlier pebble of a discoverer of the room
        room_discoverers = room_discoverers or top.room_discoverers(graph)
        local candidates = top.discovery_candidates(sort_info, room_discoverers, node, pebble_context)
        if candidates ~= nil then
            local own_ind
            for _, i in pairs(candidates.own) do
                if i < ind and est(i) then
                    own_ind = i
                    break
                end
            end
            if own_ind ~= nil then
                for _, i in pairs(candidates.discoverers) do
                    if i < ind and est(i) then
                        return { own_ind, i }
                    end
                end
            end
        end
        return nil
    end

    establish = function(ind)
        if cache_rewires and proving ~= nil then watch_proof(ind) end
        if state.is_promised[ind] then
            return true
        end
        if memo[ind] ~= nil then
            return memo[ind]
        end
        -- Ranks strictly decrease along backings, so there are no cycles; this is just a guard
        memo[ind] = false
        local previous = proving
        if cache_rewires then proving = ind end
        local inds = compute_support(ind)
        proving = previous
        if inds ~= nil then
            memo[ind] = true
            support[ind] = inds
        end
        return memo[ind]
    end

    -- Whether pebble ind has a solvent backing (debt mode), stopping at solvent promises the way establish stops at promises
    -- Without debt, every backing is solvent
    establish_solvent = function(ind)
        if cache_rewires and proving ~= nil then watch_proof(ind) end
        if debt == nil then
            return establish(ind)
        end
        if state.is_solvent_promised[ind] then
            return true
        end
        if memo_solvent[ind] ~= nil then
            return memo_solvent[ind]
        end
        memo_solvent[ind] = false
        local previous = proving
        if cache_rewires then proving = ind end
        local inds = compute_support(ind, true)
        proving = previous
        if inds ~= nil then
            memo_solvent[ind] = true
            support_solvent[ind] = inds
        end
        return memo_solvent[ind]
    end

    -- Contexts in the same room asking for strictly fewer abilities (e.g. "room | 00" and "room | 01" for "room | 11")
    -- A home context also asks for more than the context it rides on (being able to do something with only the home set's rooms means being able to do it at all)
    local function weaker_contexts(context)
        local base = top.context_without_home(context)
        local weaker = {}
        if base ~= context then
            table.insert(weaker, base)
        end
        local base_mask = top.context_mask(base)
        if base_mask == nil then
            return weaker
        end
        local room = top.context_room(base)
        for _, mask in pairs(top.ability_masks) do
            if mask ~= base_mask and top.mask_covers(base_mask, mask) then
                table.insert(weaker, top.context_key(room, mask))
            end
        end
        return weaker
    end

    -- Promise ind and its whole (cached) backing
    -- Promises are downward closed: something promised with some abilities is also promised with fewer (being able to do something isolatably means being able to do it at all), since things that need it may not need those abilities
    local function commit(ind)
        local stack = { ind }
        while #stack > 0 do
            local curr = table.remove(stack)
            if not state.is_promised[curr] then
                if support[curr] == nil then
                    error("Committing pebble without a backing")
                end
                state.is_promised[curr] = true
                state.num_promised = state.num_promised + 1
                local d = derived_orand[pebble_keys[curr]]
                if d ~= nil and state.resolved[d.source] == nil then
                    pins[d.source] = pins[d.source] or {}
                    if pins[d.source][d.material] == nil then
                        pins[d.source][d.material] = true
                        num_pins = num_pins + 1
                    end
                end
                for _, i in pairs(support[curr]) do
                    table.insert(stack, i)
                end
                local pebble_key, pebble_context = pebble_keys[curr], pebble_contexts[curr]
                for _, context in pairs(weaker_contexts(pebble_context)) do
                    local i = nci[pebble_key][context]
                    if i ~= nil and not state.is_promised[i] then
                        if establish(i) then
                            table.insert(stack, i)
                        else
                            log("Promotion: " .. pebble_key .. " @ " .. top.context_name(pebble_context) .. " is promised but can't be established @ " .. top.context_name(context))
                        end
                    end
                end
            end
        end
    end

    -- Promise ind and its whole (cached) solvent backing in the solvent tier (debt mode), downward closed like commit
    -- A solvent backing is also a backing, so whatever this promises solvently is promised too
    local function commit_solvent(ind)
        local stack = { ind }
        local newly = {}
        while #stack > 0 do
            local curr = table.remove(stack)
            if not state.is_solvent_promised[curr] then
                if support_solvent[curr] == nil then
                    error("Committing pebble without a solvent backing")
                end
                state.is_solvent_promised[curr] = true
                state.num_solvent_promised = state.num_solvent_promised + 1
                table.insert(newly, curr)
                for _, i in pairs(support_solvent[curr]) do
                    table.insert(stack, i)
                end
                local pebble_key, pebble_context = pebble_keys[curr], pebble_contexts[curr]
                for _, context in pairs(weaker_contexts(pebble_context)) do
                    local i = nci[pebble_key][context]
                    if i ~= nil and not state.is_solvent_promised[i] then
                        if establish_solvent(i) then
                            table.insert(stack, i)
                        else
                            log("Promotion: " .. pebble_key .. " @ " .. top.context_name(pebble_context) .. " is solvent but can't be established solvently @ " .. top.context_name(context))
                        end
                    end
                end
            end
        end
        -- Every pebble of a new solvent backing is solvently promised now, so promised already or about to be with its own solvent backing
        for _, curr in pairs(newly) do
            if not state.is_promised[curr] then
                support[curr] = support_solvent[curr]
            end
        end
        for _, curr in pairs(newly) do
            commit(curr)
        end
    end

    -- Promise a pebble that can be established: in debt mode solvently if it can be, and otherwise it's owed if it's a goal
    -- It's a goal unless is_goal is false, like a recipe pebble promised before only as part of an owed mechanic's backing, which isn't owed on its own
    local function promise_goal(ind, is_goal)
        if debt ~= nil and establish_solvent(ind) then
            commit_solvent(ind)
            if owed[ind] ~= nil then
                owed[ind] = nil
                state.num_paid = state.num_paid + 1
            end
            return
        end
        commit(ind)
        if debt ~= nil and is_goal ~= false and not state.is_solvent_promised[ind] then
            owed[ind] = true
        end
    end

    -- Owed goals that the choices so far pay for become solvent promises, so later choices keep them paid (debt mode)
    local function collect_payments()
        if debt == nil then
            return
        end
        local inds = {}
        for ind, _ in pairs(owed) do
            table.insert(inds, ind)
        end
        table.sort(inds)
        for _, ind in pairs(inds) do
            if establish_solvent(ind) then
                commit_solvent(ind)
                owed[ind] = nil
                state.num_paid = state.num_paid + 1
            end
        end
    end

    ----------------------------------------------------------------------------------------------------
    -- Public interface
    ----------------------------------------------------------------------------------------------------

    -- Whether the node has a pebble in the room of pool_context (the pool sort and this sort may use different kinds of contexts)
    local function has_room(node_key, pool_context)
        local room = top.context_room(pool_context)
        for context, _ in pairs(nci[node_key] or {}) do
            if top.context_room(context) == room then
                return true
            end
        end
        return false
    end

    -- Promise every mechanic pebble that can currently be established; returns list of pebble inds that couldn't be
    state.promise_mechanics = function()
        -- Report mechanic contexts the generic handlers already lost (reachable in the pool sort but not the hybrid graph)
        if params.pool_sort_info ~= nil then
            local num_lost = 0
            for node_key, context_inds in pairs(params.pool_sort_info.node_to_context_inds) do
                local node = graph.nodes[node_key]
                if node ~= nil and node.mechanic and node.type ~= "orand" then
                    for context, _ in pairs(context_inds) do
                        -- Only rooms the node keeps something in (protection.keeps_room)
                        if protection.keeps_room(node, context) and not has_room(node_key, context) then
                            num_lost = num_lost + 1
                            log("Promotion: mechanic context lost before recipe randomization: " .. node_key .. " @ " .. top.context_name(context))
                        end
                    end
                end
            end
            state.num_lost_before = num_lost
            -- Same for recipes, which must all stay reachable
            local num_recipes_lost = 0
            for node_key, context_inds in pairs(params.pool_sort_info.node_to_context_inds) do
                local node = graph.nodes[node_key]
                if node ~= nil and node.type == "recipe" and next(context_inds) ~= nil and next(nci[node_key] or {}) == nil then
                    num_recipes_lost = num_recipes_lost + 1
                    log("Promotion: recipe lost before recipe randomization: " .. node_key)
                end
            end
            state.num_recipes_lost_before = num_recipes_lost
        end
        -- Protected mechanic pebbles, and every pebble of a recipe locked to one planet (params.planet_locked, see protection.lua)
        -- In debt mode, also recipe pebbles that are goals (like a recipe the older world had locked to a planet), since the planet-locked ones only come from the game itself
        local planet_locked = planet_locked or {}
        local function is_promised_mechanic(ind)
            local pebble_key, pebble_context = pebble_keys[ind], pebble_contexts[ind]
            if (planet_locked[pebble_key] or {})[pebble_context] ~= nil then
                return true
            end
            local node = graph.nodes[pebble_key]
            if node ~= nil and node.type == "recipe" and debt ~= nil and debt.is_goal(pebble_key, pebble_context) then
                return true
            end
            return node ~= nil and node.mechanic and node.type ~= "orand" and protection.is_hard_mechanic_pebble(node, pebble_context)
        end
        -- Promises the mechanic pebble if it can, returning whether it's kept
        -- In debt mode, a pebble without a solvent backing is only kept if it's a goal: others only the older world has (like a moved feature where it used to be) are left to it
        local num_left = 0
        local function try_promise(ind)
            if debt ~= nil and not establish_solvent(ind) and not debt.is_goal(pebble_keys[ind], pebble_contexts[ind]) then
                num_left = num_left + 1
                return true
            end
            if not establish(ind) then
                return false
            end
            promise_goal(ind)
            return true
        end
        -- First promise everything that doesn't need derived recycling, so pins only come from pebbles that do
        allow_derived = false
        clear_cache()
        -- Every rank, so the contexts pebbles stand for count too (top.each_rank)
        for ind in top.each_rank(sort_info) do
            if is_promised_mechanic(ind) then
                try_promise(ind)
            end
        end
        allow_derived = true
        clear_cache()
        log("Promotion: " .. num_pins .. " pins after promising mechanics without derived recycling")
        local failed = {}
        num_left = 0
        for ind in top.each_rank(sort_info) do
            if is_promised_mechanic(ind) and not try_promise(ind) then
                table.insert(failed, ind)
            end
        end
        if #failed > 0 then
            state.explain(failed[1])
        end
        if debt ~= nil then
            log("Promotion: debt mode, " .. num_left .. " mechanic pebbles only the older world has aren't goals, so they're left to it")
            -- Goals this graph doesn't reach even with the debt were lost before promotion (like by first pass), so nothing here can keep or owe them
            local unreached = {}
            for node_key, contexts in pairs(debt.goals or {}) do
                if graph.nodes[node_key] ~= nil then
                    for context, _ in pairs(contexts) do
                        if (nci[node_key] or {})[context] == nil then
                            table.insert(unreached, node_key .. " @ " .. top.context_name(context))
                        end
                    end
                end
            end
            table.sort(unreached)
            log("Promotion: debt mode, " .. #unreached .. " goals aren't reached even with the debt")
            for _, text in pairs(unreached) do
                log("Promotion: debt mode, goal not reached even with the debt: " .. text)
            end
        end
        clear_cache()
        return failed
    end

    -- Debugging: follow a failed pebble down to where its backing search actually fails, logging each step
    state.explain = function(ind, max_depth)
        max_depth = max_depth or 40
        local curr = ind
        for depth = 1, max_depth do
            local pebble_key, pebble_context = pebble_keys[curr], pebble_contexts[curr]
            local node = graph.nodes[pebble_key]
            local strs = {}
            local next_ind
            for _, pre in pairs(get_pres(node)) do
                local pre_key = pre.key
                local i = pre_ind(pre, pebble_context)
                local status
                if i == nil then
                    status = "no-pebble"
                elseif i >= curr then
                    status = "later(" .. i .. ")"
                elseif establish(i) then
                    status = "ok(" .. i .. ")"
                else
                    status = "FAIL(" .. i .. ")"
                    if next_ind == nil then
                        next_ind = i
                    end
                end
                table.insert(strs, pre_key .. "=" .. status)
            end
            log("EXPLAIN " .. depth .. ": [" .. curr .. "] " .. pebble_key .. " @ " .. top.context_name(pebble_context) .. " op=" .. tostring(node.op) .. " ctxtype=" .. tostring(logic.type_info[node.type].context) .. " pres={" .. table.concat(strs, "; ") .. "}")
            if next_ind == nil then
                return
            end
            curr = next_ind
        end
    end

    -- Logs, per context, which of the recipe's prereqs can't be established before it
    local function log_recipe_prereqs(recipe_key)
        for context, recipe_ind in pairs(nci[recipe_key] or {}) do
            local strs = {}
            for _, pre in pairs(get_pres(graph.nodes[recipe_key])) do
                local pre_key = pre.key
                local i = pre_ind(pre, context)
                local status
                if i == nil then
                    status = "none"
                elseif i >= recipe_ind then
                    status = "later"
                elseif establish(i) then
                    status = "ok"
                else
                    status = "FAIL"
                end
                table.insert(strs, pre_key .. "=" .. status)
            end
            log("Promotion: " .. recipe_key .. " @ " .. top.context_name(context) .. " (rank " .. recipe_ind .. "): " .. table.concat(strs, "; "))
        end
    end

    -- Whether context asks for no abilities (always true for plain room contexts), and isn't a home context, which asks for the home set's rooms only
    -- Anything reachable with abilities is also reachable without them, so these are the most useful contexts to keep something reachable in
    local function is_weakest_context(context)
        if top.context_home(context) ~= nil then
            return false
        end
        local mask = top.context_mask(context)
        return mask == nil or mask == top.NO_ABILITIES
    end

    -- Earliest context in which the recipe can currently be established with its current ingredients, or nil
    -- Contexts that ask for no abilities come first, so anchoring a recipe keeps it (and its products) usable by as much as possible
    -- In debt mode, contexts the recipe is solvent in come before all others, so anchoring it doesn't add to the debt; with solvent_only, they're the only ones
    -- With before_ind, only contexts ranked before it count
    local function earliest_establishable_context(recipe_key, solvent_only, before_ind)
        local entries = {}
        for context, ind in pairs(nci[recipe_key] or {}) do
            if before_ind == nil or ind < before_ind then
                table.insert(entries, {
                    context = context,
                    ind = ind,
                    weakest = is_weakest_context(context),
                })
            end
        end
        table.sort(entries, function(a, b)
            if a.weakest ~= b.weakest then
                return a.weakest
            end
            return a.ind < b.ind
        end)
        if debt ~= nil or solvent_only then
            for _, entry in pairs(entries) do
                if establish_solvent(entry.ind) then
                    return entry.context
                end
            end
            if solvent_only then
                return nil
            end
        end
        for _, entry in pairs(entries) do
            if establish(entry.ind) then
                return entry.context
            end
        end
        return nil
    end

    -- Whether the recipe was reachable when promotion started (i.e. not already lost by earlier randomization steps)
    state.initially_reachable = function(recipe_key)
        return next(nci[recipe_key] or {}) ~= nil
    end

    -- Promise every recipe that is reachable in exactly one room (in its earliest context there asking for no abilities), returning how many were promised
    -- Anchoring recipes lazily keeps flexibility in which context they end up in, but with only one option there's nothing to choose
    -- Waiting would only let earlier choices (e.g. another handler changing something only that context has) cut the recipe off before its turn
    state.promise_single_context_recipes = function()
        local num_promised_recipes = 0
        for node_key, node in pairs(graph.nodes) do
            if node.type == "recipe" then
                local only_ind
                local rooms = {}
                local num_rooms = 0
                for context, ind in pairs(nci[node_key] or {}) do
                    local room = top.context_room(context)
                    if rooms[room] == nil then
                        rooms[room] = true
                        num_rooms = num_rooms + 1
                    end
                    if is_weakest_context(context) and (only_ind == nil or ind < only_ind) then
                        only_ind = ind
                    end
                end
                if num_rooms == 1 and only_ind ~= nil and not state.is_promised[only_ind] and establish(only_ind) then
                    promise_goal(only_ind)
                    num_promised_recipes = num_promised_recipes + 1
                end
            end
        end
        clear_cache()
        return num_promised_recipes
    end

    -- Contexts in which all of the recipe's new ingredients must be established
    -- These are its promised contexts; a recipe with none gets one anchor context chosen now, the earliest it can currently be established in with its vanilla ingredients, so they remain a valid fallback there
    -- Ingredients are always checked against these explicit contexts, since ingredients checked separately against "some context" could share none, and every recipe must stay reachable
    -- Returns an empty list only if the recipe can't be reached anywhere anymore
    -- Contexts a node is promised in; unlike required_contexts, there's no anchor context when there are none
    state.promised_contexts = function(node_key)
        local contexts = {}
        for context, ind in pairs(nci[node_key] or {}) do
            if state.is_promised[ind] then
                table.insert(contexts, context)
            end
        end
        table.sort(contexts)
        return contexts
    end

    -- In debt mode, a recipe whose promises are all owed also keeps a context it's solvent in, if it has one, so the game itself keeps it reachable
    -- A recipe promised only in contexts after its earliest one (like a moved lock's recipe, promised on its new planet) keeps that earliest context too, as a recipe without promises does
    -- Its products' earliest pebbles rest on that context, and so does whatever else needs them without a promise of its own yet, like the recipe recycling its item: giving it up left such recipes reachable nowhere at their ranks
    state.required_contexts = function(recipe_key)
        local contexts = {}
        local is_required = {}
        local function require_context(context)
            if is_required[context] == nil then
                is_required[context] = true
                table.insert(contexts, context)
            end
        end
        local is_solvent = false
        local first_promised_ind
        for context, ind in pairs(nci[recipe_key] or {}) do
            if state.is_promised[ind] then
                require_context(context)
                if state.is_solvent_promised[ind] then
                    is_solvent = true
                end
                if first_promised_ind == nil or ind < first_promised_ind then
                    first_promised_ind = ind
                end
            end
        end
        if #contexts == 0 then
            local anchor = earliest_establishable_context(recipe_key)
            if anchor ~= nil then
                require_context(anchor)
            else
                log_recipe_prereqs(recipe_key)
            end
            return contexts
        end
        local anchor = earliest_establishable_context(recipe_key, false, first_promised_ind)
        if anchor ~= nil then
            require_context(anchor)
        end
        if debt ~= nil and not is_solvent then
            local solvent_anchor = earliest_establishable_context(recipe_key, true)
            if solvent_anchor ~= nil and not state.is_promised[nci[recipe_key][solvent_anchor]] then
                require_context(solvent_anchor)
            end
        end
        return contexts
    end

    -- For the recipe's required contexts that don't ask for automatability, the contexts adding it (top.automatable_counterpart) where the recipe has a pebble, leaving out those required already
    -- A new ingredient owner that passes candidate_ok in these too is automatable there before the recipe is, so it doesn't hold up the recipe's automation; nothing gets promised in them
    state.automatable_counterparts = function(recipe_key, required_contexts)
        local is_listed = {}
        for _, context in pairs(required_contexts) do
            is_listed[context] = true
        end
        local counterparts = {}
        for _, context in pairs(required_contexts) do
            local counterpart = top.automatable_counterpart(context)
            if counterpart ~= nil and not is_listed[counterpart] and (nci[recipe_key] or {})[counterpart] ~= nil then
                is_listed[counterpart] = true
                table.insert(counterparts, counterpart)
            end
        end
        return counterparts
    end

    -- Whether ingredient owner is automatable in each required context's room (keeping the context's isolatability) before the recipe's pebble in that context, and could be promoted there
    -- So an ingredient that's only ever added to recipes (one keeping its spots elsewhere, like an ore or spoilage) is automatable by the time the recipe first appears, whether or not the recipe is automatable then (user, 2026-10-07: spoilage early on comes only from hand-caught fish, two hours each)
    -- Simple and home contexts say nothing about automatability, so they're left out
    state.automatable_before_recipe = function(recipe_key, owner_key, required_contexts)
        for _, context in pairs(required_contexts) do
            if top.context_mask(context) ~= nil and top.context_home(context) == nil then
                local automatable = top.automatable_counterpart(context) or context
                local i = pre_ind(owner_pre(recipe_key, owner_key), automatable)
                if i == nil or i >= nci[recipe_key][context] or not establish(i) then
                    return false
                end
            end
        end
        return true
    end

    -- Whether ingredient owner could be promoted in each required context before the recipe
    -- In debt mode, where the recipe is solvent now, the owner must be too (the no-new-insolvency rule)
    state.candidate_ok = function(recipe_key, owner_key, required_contexts)
        assert(#required_contexts > 0, "candidate_ok needs required contexts (from required_contexts) for " .. recipe_key)
        for _, context in pairs(required_contexts) do
            local recipe_ind = nci[recipe_key][context]
            local i = pre_ind(owner_pre(recipe_key, owner_key), context)
            if i == nil or i >= recipe_ind or not establish(i) then
                return false
            end
            if debt ~= nil and establish_solvent(recipe_ind) and not establish_solvent(i) then
                return false
            end
        end
        return true
    end

    -- Whether prereq pre has a solvent pebble before rank ind that gets context to its dependent (debt mode)
    local function has_solvent_pre(pre, context, ind)
        for _, i in pairs(pre_inds(pre, context)) do
            if i < ind and establish_solvent(i) then
                return true
            end
        end
        return false
    end

    -- Chunk boundaries (debt mode): the contexts among required_contexts where the recipe owes something (it has no solvent backing), so solvent ingredients pay their part of it
    -- An owed chain (a planet's science pack, the plates it takes, the molten metal they take, each in a category its planet lost) is paid link by link: deps go in sort order, so a recipe's ingredients are chosen after their own recipes, and once its other prereqs are paid too the recipe is solvent
    -- (Asking for the other prereqs to be solvent already would leave every link but the last unpaid, so nothing would ever pay)
    -- Without debt there are none
    state.recipe_boundary_contexts = function(recipe_key, required_contexts)
        local boundary = {}
        if debt == nil then
            return boundary
        end
        for _, context in pairs(required_contexts) do
            local ind = nci[recipe_key][context]
            if not establish_solvent(ind) then
                table.insert(boundary, context)
            end
        end
        return boundary
    end

    -- Whether an ingredient owner is solvent before the recipe in each of the contexts (like those from recipe_boundary_contexts)
    state.pays = function(recipe_key, owner_key, contexts)
        for _, context in pairs(contexts) do
            local i = pre_ind(owner_pre(recipe_key, owner_key), context)
            if i == nil or i >= nci[recipe_key][context] or not establish_solvent(i) then
                return false
            end
        end
        return true
    end

    state.vanilla_owners = function(recipe_key)
        return get_recipe_info(recipe_key).vanilla_owners
    end

    -- Owner key of the vanilla ingredient edge for this material, or nil if the ingredient isn't a randomized edge
    state.vanilla_owner = function(recipe_key, material)
        return get_recipe_info(recipe_key).vanilla_owner_by_material[key(material.type, material.name)]
    end

    -- Promises ind after a choice, in debt mode solvently if it can be (which it must be if it was solvent before the choice)
    -- Only a pebble the choice promises for the first time (an anchor) is a new goal, owed if it isn't solvent
    -- The error names the choice by what
    local function promise_after_choice(ind, was_solvent, was_promised, what)
        if debt ~= nil and was_solvent and not establish_solvent(ind) then
            error(pebble_keys[ind] .. " @ " .. top.context_name(pebble_contexts[ind]) .. " isn't solvent after " .. what .. ", but was before")
        end
        promise_goal(ind, not was_promised)
    end

    -- Record the recipe's new ingredient owners, then promise them and the recipe itself in each required context
    -- Candidates must have passed candidate_ok (or be the vanilla fallback) since the last resolve
    state.resolve = function(recipe_key, owner_keys, required_contexts)
        assert(#required_contexts > 0, "resolve needs required contexts (from required_contexts) for " .. recipe_key)
        log("Promotion: resolving " .. recipe_key .. " in " .. table.concat(top.context_names(required_contexts), ", "))
        -- Contexts the recipe is solvent in now, which it must stay solvent in (debt mode), and contexts it was promised in before (the others are anchors)
        local was_solvent = {}
        local was_promised = {}
        for _, context in pairs(required_contexts) do
            was_solvent[context] = debt ~= nil and establish_solvent(nci[recipe_key][context])
            was_promised[context] = state.is_promised[nci[recipe_key][context]] ~= nil
        end
        for _, context in pairs(required_contexts) do
            for _, owner_key in pairs(owner_keys) do
                local i = pre_ind(owner_pre(recipe_key, owner_key), context)
                if i == nil or i >= nci[recipe_key][context] or not establish(i) then
                    error("Resolving recipe " .. recipe_key .. " with unestablished ingredient " .. owner_key .. " in " .. top.context_name(context))
                end
                commit(i)
                if was_solvent[context] then
                    if not establish_solvent(i) then
                        error("Resolving recipe " .. recipe_key .. " with ingredient " .. owner_key .. ", which isn't solvent in " .. top.context_name(context) .. " where the recipe is")
                    end
                    commit_solvent(i)
                end
            end
        end
        state.resolved[recipe_key] = owner_keys
        note_new_ingredients(recipe_key, owner_keys)
        clear_cache()

        -- Already promised for mechanic contexts; this is what anchors the rest
        for _, context in pairs(required_contexts) do
            local ind = nci[recipe_key][context]
            if not establish(ind) then
                log_recipe_prereqs(recipe_key)
                error("Recipe " .. recipe_key .. " can't be established in required context " .. top.context_name(context) .. " after resolving")
            end
            promise_after_choice(ind, was_solvent[context], was_promised[context], "resolving it")
        end
        clear_cache()
        collect_payments()
    end

    -- Ingredients the recipe must keep because promised recycling relies on them, as material key --> true
    state.pins_for = function(recipe_key)
        return pins[recipe_key] or {}
    end

    -- Record new ingredients of a recipe randomized without required contexts, which still changes what its recycling returns
    state.record_ingredients = function(recipe_key, owner_keys)
        if state.resolved[recipe_key] == nil then
            state.resolved[recipe_key] = owner_keys
            note_new_ingredients(recipe_key, owner_keys)
            clear_cache()
        end
    end

    -- Logs every pin
    state.log_pins = function()
        local lines = {}
        local num_recipes = 0
        for recipe_key, materials in pairs(pins) do
            local list = {}
            for material_key, _ in pairs(materials) do
                table.insert(list, material_key)
            end
            table.sort(list)
            table.insert(lines, recipe_key .. " keeps " .. table.concat(list, ", "))
            num_recipes = num_recipes + 1
        end
        table.sort(lines)
        log("Promotion: " .. num_pins .. " pinned ingredients on " .. num_recipes .. " recipes (" .. num_derived_edges .. " derived recycling edges)")
        for _, line in pairs(lines) do
            log("Promotion: pin " .. line)
        end
    end

    -- Earliest established pebble of base_key that can back the head's pebble in context (before its dependent's, see backing_bound) and gets context to the head through their connection (so its abilities count), or nil
    -- With solvent (debt mode), the earliest solvent one
    local function base_backing(base_key, head_key, context, solvent)
        local head_ind = node_ind(head_key, context)
        if head_ind == nil then
            return nil
        end
        local bound = backing_bound(head_ind)
        local est = solvent and establish_solvent or establish
        local inds
        if cache_rewires then
            local by_base = connection_ranks[head_ind]
            if by_base == nil then
                by_base = {}
                connection_ranks[head_ind] = by_base
            end
            inds = by_base[base_key]
            if inds == nil then
                inds = pre_inds(base_pre(base_key, head_key), context)
                by_base[base_key] = inds
            end
        else
            inds = pre_inds(base_pre(base_key, head_key), context)
        end
        for _, i in pairs(inds) do
            if i < bound and est(i) then
                return i
            end
        end
        return nil
    end

    -- Whether the head is solvent in context now (debt mode), so its new base must be too
    local function head_is_solvent(head_key, context)
        if debt == nil then return false end
        local head_ind = node_ind(head_key, context)
        return head_ind ~= nil and establish_solvent(head_ind)
    end

    -- Chunk boundaries for a generic handler head (debt mode): the contexts among required_contexts where the head's dependent owes something (it has no solvent backing) and this head isn't solvent there yet, so a solvent base pays this head's part of it
    -- Like recipe_boundary_contexts, an owed chain is paid link by link (a recipe's category after the recipes of its ingredients), so the dependent's other prereqs needn't be solvent yet
    -- Dependents that forget or emit contexts aren't handled, and without debt there are none
    state.head_boundary_contexts = function(head_key, required_contexts)
        local boundary = {}
        if debt == nil then
            return boundary
        end
        local dep = gutils.unique_depnode(graph, graph.nodes[head_key])
        if logic.type_info[dep.type].context ~= nil then
            return boundary
        end
        local dep_key = key(dep)
        for _, context in pairs(required_contexts) do
            local ind = (nci[dep_key] or {})[context]
            if ind ~= nil and not establish_solvent(ind) then
                local is_boundary = true
                for _, pre in pairs(get_pres(dep)) do
                    if pre.key == head_key and has_solvent_pre(pre, context, ind) then
                        is_boundary = false
                    end
                end
                if is_boundary then
                    table.insert(boundary, context)
                end
            end
        end
        return boundary
    end

    -- Whether a base is solvent before the head in each of the contexts (like those from head_boundary_contexts)
    state.head_pays = function(head_key, base_key, contexts)
        for _, context in pairs(contexts) do
            if base_backing(base_key, head_key, context, true) == nil then
                return false
            end
        end
        return true
    end

    -- Checks a candidate base for a generic handler head (e.g. energy source --> entity-operate)
    -- The base must be establishable before the head's dependent in each required context of that dependent (from required_contexts(dep), see backing_bound), and in debt mode solvent where the head is (the no-new-insolvency rule)
    state.head_candidate_ok = function(head_key, base_key, required_contexts)
        assert(#required_contexts > 0, "head_candidate_ok needs required contexts (from required_contexts) for " .. head_key)
        for _, context in pairs(required_contexts) do
            if base_backing(base_key, head_key, context) == nil then
                return false
            end
            if debt ~= nil and head_is_solvent(head_key, context) and base_backing(base_key, head_key, context, true) == nil then
                return false
            end
        end
        return true
    end

    -- Point head at its chosen base, then promise the base, the head and the head's dependent in each required context
    -- The base must have passed head_candidate_ok (or be the head's vanilla base) since the last resolve
    -- With no required contexts (dependent not reachable anyway), this only repoints the head
    state.resolve_head = function(head_key, base_key, required_contexts)
        local head = graph.nodes[head_key]
        local dep_key = key(gutils.unique_depnode(graph, head))
        -- Contexts the head is solvent in now, which it must stay solvent in (debt mode), and contexts the dependent was promised in before (the others are anchors)
        local was_solvent = {}
        local was_promised = {}
        for _, context in pairs(required_contexts) do
            was_solvent[context] = head_is_solvent(head_key, context)
            was_promised[context] = state.is_promised[nci[dep_key][context]] ~= nil
        end
        for _, context in pairs(required_contexts) do
            local i = base_backing(base_key, head_key, context)
            if i == nil then
                error("Resolving head " .. head_key .. " with unestablished base " .. base_key .. " in " .. top.context_name(context))
            end
            commit(i)
            if was_solvent[context] then
                local solvent_i = base_backing(base_key, head_key, context, true)
                if solvent_i == nil then
                    error("Resolving head " .. head_key .. " with base " .. base_key .. ", which isn't solvent in " .. top.context_name(context) .. " where the head is")
                end
                commit_solvent(solvent_i)
            end
        end
        for pre, _ in pairs(table.deepcopy(head.pre)) do
            gutils.remove_edge(graph, pre)
        end
        gutils.connect_base_head(graph, base_key, head_key, connection_abilities(base_key, head_key))
        detached[head_key] = nil
        clear_cache()

        for _, context in pairs(required_contexts) do
            for _, node_key in pairs({ head_key, dep_key }) do
                local ind = nci[node_key][context]
                if not establish(ind) then
                    error("Can't establish " .. node_key .. " in " .. top.context_name(context) .. " after resolving head " .. head_key)
                end
                -- The head is only ever part of its dependent's backing
                if node_key == head_key then
                    promise_after_choice(ind, was_solvent[context], true, "resolving head " .. head_key)
                else
                    promise_after_choice(ind, false, was_promised[context], "resolving head " .. head_key)
                end
            end
        end
        clear_cache()
        collect_payments()
    end

    -- Keys of the nodes currently feeding node_key in promotion's graph
    state.pre_keys_of = function(node_key)
        local pre_keys = {}
        for pre, _ in pairs(graph.nodes[node_key].pre) do
            table.insert(pre_keys, graph.edges[pre].start)
        end
        return pre_keys
    end

    -- Opt in while a handler makes a series of atomic rewires. Start with a
    -- fresh cache so every retained proof has its dependencies recorded. Other
    -- operations still clear the whole proof cache, as does leaving the series.
    -- Node metadata and connection abilities must stay fixed within the series:
    -- their candidate ranks are retained, while reachability is checked anew.
    state.cache_rewires = function(enabled)
        clear_cache()
        connection_ranks = {}
        cache_rewires = enabled
    end

    -- Try rewiring edges and check that every promised pebble of each rewired node can still be established
    -- changes is a list of { node_key, remove = list of prereq keys whose edges to node_key are removed, add = prereq key or nil, detach = whether a head is left without a base }
    -- A detached head is unreachable, like an entity no longer found in the wild; only a head that's detached can have no base
    -- With should_commit, a successful rewire is kept and the new backings are promised; otherwise (or on failure) everything is reverted
    -- This is for choices that aren't recipe ingredients or generic handler heads, like first pass's slot/trav assignments
    -- validate(graph), when supplied, checks the complete trial before anything is committed; refusal uses the same rollback as a failed promise.
    -- On a failed promise, the second return names its node/context (and solvent obligation).
    state.try_rewires = function(changes, should_commit, validate)
        local removed_edges = {}
        local added_edges = {}
        -- Detached state of each rewired head before this rewire, to restore on revert
        local was_detached = {}
        for _, change in pairs(changes) do
            if was_detached[change.node_key] == nil then
                was_detached[change.node_key] = detached[change.node_key] or false
            end
            if change.detach then
                detached[change.node_key] = true
            elseif change.add ~= nil then
                detached[change.node_key] = nil
            end
            for _, pre_key in pairs(change.remove or {}) do
                local edge_key = gutils.ekey({
                    start = pre_key,
                    stop = change.node_key,
                })
                if graph.edges[edge_key] ~= nil then
                    -- Removal updates graph indexes, not the edge object. In a
                    -- metadata-stable series without an external validator,
                    -- retain that object for rollback instead of copying it.
                    local removed = graph.edges[edge_key]
                    if not cache_rewires or validate ~= nil then removed = table.deepcopy(removed) end
                    table.insert(removed_edges, removed)
                    gutils.remove_edge(graph, edge_key)
                end
            end
            if change.add ~= nil and graph.edges[gutils.ekey({
                start = change.add,
                stop = change.node_key,
            })] == nil then
                -- A base connecting to a head carries the connection's abilities
                table.insert(added_edges, gutils.ekey(gutils.connect_base_head(graph, change.add, change.node_key, connection_abilities(change.add, change.node_key))))
            end
        end
        -- Only pebbles of rewired nodes can have lost their backing (removed edges end at them), so they must find new backings: un-promise them while checking
        -- In debt mode, the same for solvent promises, which must stay solvent (the no-new-insolvency rule)
        local unpromised = {}
        local unsolvent = {}
        for _, change in pairs(changes) do
            for _, ind in pairs(nci[change.node_key] or {}) do
                if state.is_promised[ind] then
                    state.is_promised[ind] = nil
                    state.num_promised = state.num_promised - 1
                    table.insert(unpromised, ind)
                end
                if state.is_solvent_promised[ind] then
                    state.is_solvent_promised[ind] = nil
                    state.num_solvent_promised = state.num_solvent_promised - 1
                    table.insert(unsolvent, ind)
                end
            end
        end
        clear_rewired(changes)

        local ok, failure = true, nil
        for _, ind in pairs(unpromised) do
            if not establish(ind) then
                ok = false
                failure = {node_key = pebble_keys[ind], context = pebble_contexts[ind]}
                break
            end
        end
        for _, ind in pairs(ok and unsolvent or {}) do
            if not establish_solvent(ind) then
                ok = false
                failure = {node_key = pebble_keys[ind], context = pebble_contexts[ind], solvent = true}
                break
            end
        end

        if ok and validate ~= nil then
            ok = validate(graph)
        end
        if ok and should_commit then
            for _, ind in pairs(unpromised) do
                commit(ind)
            end
            for _, ind in pairs(unsolvent) do
                commit_solvent(ind)
            end
        else
            for _, ind in pairs(unpromised) do
                if not state.is_promised[ind] then
                    state.is_promised[ind] = true
                    state.num_promised = state.num_promised + 1
                end
            end
            for _, ind in pairs(unsolvent) do
                if not state.is_solvent_promised[ind] then
                    state.is_solvent_promised[ind] = true
                    state.num_solvent_promised = state.num_solvent_promised + 1
                end
            end
        end
        if not (ok and should_commit) then
            for node_key, value in pairs(was_detached) do
                if value then
                    detached[node_key] = true
                else
                    detached[node_key] = nil
                end
            end
            for _, edge_key in pairs(added_edges) do
                gutils.remove_edge(graph, edge_key)
            end
            for _, edge in pairs(removed_edges) do
                gutils.add_edge(graph, edge.start, edge.stop, edge)
            end
        end
        -- Committing only promises proofs already established in this trial;
        -- its graph and proof results stay valid. A rollback changes the graph
        -- again and must invalidate the trial's results.
        if not (ok and should_commit and cache_rewires) then clear_rewired(changes) end
        if ok and should_commit then
            collect_payments()
        end
        return ok, failure
    end

    -- Whether every recipe among the dependents of these pebbles (of one recipe, no longer establishable at their ranks) keeps some context it can be established in, following dependents whose pebbles can't be established either: a rewire must never leave a recipe reachable nowhere, which would fail the attempt when the recipe is anchored (required_contexts)
    -- Promised pebbles need no following: a promised pebble's backing is promised too, so one that used the recipe's pebble is caught by try_rewires on the recipe. Bounded, since a common product's dependents are most of the graph (a recipe making one is promised anyway)
    -- Returns whether they do (and how many pebbles it took), and otherwise why not
    -- On a space platform the whole downstream of a hand-crafted recipe can flip, since the sort often ranked an item's pebble there through hand crafting before its delivery from a planet, so the bound is generous; every recipe reached keeps its planet contexts
    local DEPENDENT_PEBBLES_CHECKED = 4000
    local function dependents_keep_a_context(lost_inds)
        local visited = {}
        local queue = {}
        for _, ind in pairs(lost_inds) do
            visited[ind] = true
            table.insert(queue, ind)
        end
        local num_checked = 0
        while #queue > 0 do
            local ind = table.remove(queue)
            local node_key = pebble_keys[ind]
            local node = graph.nodes[node_key]
            if node.type == "recipe" and earliest_establishable_context(node_key) == nil then
                return false, node_key .. " could no longer be established anywhere"
            end
            for dep, _ in pairs(node.dep) do
                local dep_key = graph.edges[dep].stop
                for _, dep_ind in pairs(nci[dep_key] or {}) do
                    if visited[dep_ind] == nil then
                        visited[dep_ind] = true
                        num_checked = num_checked + 1
                        if num_checked > DEPENDENT_PEBBLES_CHECKED then
                            return false, "more than " .. DEPENDENT_PEBBLES_CHECKED .. " dependent pebbles to check"
                        end
                        if not establish(dep_ind) then
                            table.insert(queue, dep_ind)
                        end
                    end
                end
            end
        end
        return true, num_checked
    end

    -- Requires a recipe-category node of a recipe on top of its category edge, like the node serving the fluids its planned shape takes (src/randomizations/unified/recipe-shape.lua): a direct edge into the recipe, so the requirement sits at the recipe's own rank, after its ingredients
    -- Not by pointing its category edge elsewhere: that edge ends at the base of its recipe-category head (or the recipe, without that handler), and the sort ranked the base right after hand crafting's free category, before any fluid crafter, so almost no fluid category could back it. The category head or edge stays as it is, and the model asks for both, which is only more careful than the game (the recipe-category handler keeps the category it picks serving the planned fluids)
    -- Kept only if every promised pebble of the recipe can still be established (as try_rewires checks), and wherever the recipe can no longer be established at its rank (mostly a space platform, where it was hand crafted before any assembler arrives, and the node's pebble ranks after its), no recipe among its dependents is left establishable nowhere (dependents_keep_a_context; a product delivered from a planet backs them regardless). Otherwise the edge goes away again
    -- Returns whether the recipe now requires the node (also when it did already)
    state.require_recipe_category = function(recipe_key, rcat_key)
        if graph.nodes[rcat_key] == nil or graph.nodes[recipe_key] == nil then
            return false
        end
        local edge_key = gutils.ekey({
            start = rcat_key,
            stop = recipe_key,
        })
        if graph.edges[edge_key] ~= nil then
            return true
        end
        -- The contexts the recipe can be established in now
        clear_cache()
        local established_before = {}
        for context, ind in pairs(nci[recipe_key] or {}) do
            if establish(ind) then
                established_before[context] = debt ~= nil and establish_solvent(ind)
            end
        end
        -- The recipe's fixed prereqs are cached, and this adds one
        gutils.add_edge(graph, rcat_key, recipe_key)
        recipe_info[recipe_key] = nil
        clear_cache()
        local changes = { { node_key = recipe_key } }
        local ok = state.try_rewires(changes, false)
        local reason
        if not ok then
            reason = "a promised pebble of it would lose its backing"
        else
            -- Pebbles of the recipe no longer established at their ranks, whose dependents may have used them
            local lost = {}
            for context, was_solvent in pairs(established_before) do
                local ind = nci[recipe_key][context]
                if not establish(ind) or (was_solvent and not establish_solvent(ind)) then
                    table.insert(lost, ind)
                end
            end
            if #lost > 0 then
                local num_checked
                ok, reason = dependents_keep_a_context(lost)
                if ok then
                    num_checked = reason
                    reason = nil
                    log("Promotion: " .. recipe_key .. " requires " .. rcat_key .. " with " .. #lost .. " of its pebbles established later; " .. num_checked .. " dependent pebbles checked")
                else
                    reason = "at " .. #lost .. " of its pebbles, " .. reason
                end
            end
        end
        if ok then
            ok = state.try_rewires(changes, true)
            if not ok then
                reason = "committing it failed"
            end
        end
        if not ok then
            gutils.remove_edge(graph, edge_key)
            recipe_info[recipe_key] = nil
            clear_cache()
            log("Promotion: " .. recipe_key .. " can't require " .. rcat_key .. ": " .. reason)
        end
        return ok
    end

    -- Every promised pebble with its rank, in rank order (for checking the model against the final game)
    -- In debt mode, only the solvent ones, since the game doesn't have debt edges (see state.log_debt for the rest)
    state.promised_pebbles = function()
        local pebbles = {}
        for ind, _ in pairs(debt ~= nil and state.is_solvent_promised or state.is_promised) do
            table.insert(pebbles, {
                node_key = pebble_keys[ind],
                context = pebble_contexts[ind],
                rank = ind,
            })
        end
        table.sort(pebbles, function(a, b) return a.rank < b.rank end)
        return pebbles
    end

    -- Rank of a node's pebble in context, or nil if it has none
    state.rank = function(node_key, context)
        return (nci[node_key] or {})[context]
    end

    -- Whether a node's pebble in context has a solvent backing now (always, without debt mode, if it can be established), or nil if there's no such pebble
    state.is_solvent = function(node_key, context)
        local ind = state.rank(node_key, context)
        if ind == nil then
            return nil
        end
        return establish_solvent(ind)
    end

    -- Goals owed so far (debt mode), as { node_key, context, rank } in rank order
    state.owed_pebbles = function()
        local pebbles = {}
        for ind, _ in pairs(owed) do
            table.insert(pebbles, {
                node_key = pebble_keys[ind],
                context = pebble_contexts[ind],
                rank = ind,
            })
        end
        table.sort(pebbles, function(a, b) return a.rank < b.rank end)
        return pebbles
    end

    -- Logs what's still owed (debt mode): goals promised without a solvent backing, which the game won't have unless something settles them
    -- The log lines name the moment by when, like "start" or "end"
    state.log_debt = function(when)
        if debt == nil then
            return
        end
        local lines = {}
        local num_by_kind = {}
        for _, pebble in pairs(state.owed_pebbles()) do
            local node = graph.nodes[pebble.node_key]
            local kind = node.mechanic and "mechanic" or node.type
            num_by_kind[kind] = (num_by_kind[kind] or 0) + 1
            table.insert(lines, pebble.node_key .. " @ " .. top.context_name(pebble.context))
        end
        table.sort(lines)
        local kinds = {}
        for kind, num in pairs(num_by_kind) do
            table.insert(kinds, kind .. " " .. num)
        end
        table.sort(kinds)
        -- Recipes are anchored lazily, so count every recipe only the debt reaches, owed yet or not
        local num_debt_only_recipes = 0
        for node_key, node in pairs(graph.nodes) do
            if node.type == "recipe" and state.initially_reachable(node_key) then
                local is_solvent = false
                for _, ind in pairs(nci[node_key]) do
                    if establish_solvent(ind) then
                        is_solvent = true
                        break
                    end
                end
                if not is_solvent then
                    num_debt_only_recipes = num_debt_only_recipes + 1
                end
            end
        end
        log("Promotion debt (" .. when .. "): " .. #lines .. " goals owed {" .. table.concat(kinds, ", ") .. "}, " .. state.num_paid .. " paid so far; " .. num_debt_only_recipes .. " recipes only the debt reaches; " .. state.num_solvent_promised .. " of " .. state.num_promised .. " promised pebbles solvent")
        for _, line in pairs(lines) do
            log("Promotion debt (" .. when .. ") owed: " .. line)
        end
    end

    -- Anchor every initially reachable recipe that has no promised pebble yet (e.g. recipes the handler never randomizes)
    -- In debt mode, a recipe whose promises are all owed is anchored again where it's solvent, if it's solvent anywhere, and otherwise it's owed
    -- Returns keys of recipes that can't be reached anywhere anymore
    state.anchor_remaining_recipes = function()
        local unreachable = {}
        for node_key, node in pairs(graph.nodes) do
            if node.type == "recipe" and state.initially_reachable(node_key) then
                local has_promise = false
                local has_solvent_promise = false
                for _, ind in pairs(nci[node_key]) do
                    if state.is_promised[ind] then
                        has_promise = true
                    end
                    if state.is_solvent_promised[ind] then
                        has_solvent_promise = true
                    end
                end
                if not has_promise or (debt ~= nil and not has_solvent_promise) then
                    local context = earliest_establishable_context(node_key)
                    if context ~= nil then
                        promise_goal(nci[node_key][context])
                    elseif not has_promise then
                        log_recipe_prereqs(node_key)
                        table.insert(unreachable, node_key)
                    end
                end
            end
        end
        clear_cache()
        collect_payments()
        table.sort(unreachable)
        return unreachable
    end

    return state
end

return promotion
