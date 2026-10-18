#!/usr/bin/env python3
"""Instrument a frozen context-sort.lua for the rebuild frontier experiment.

The live source is never edited. Call install(snapshot_root) after making a
snapshot. Instrumentation adds selected proof predecessors during propagation;
it does not invoke top.path or scan completed paths per recipe/technology.
"""
from pathlib import Path
import argparse


def replace_once(source, old, new):
    count = source.count(old)
    if count != 1:
        raise ValueError(f"Expected one patch anchor, found {count}: {old[:90]!r}")
    return source.replace(old, new, 1)


PROOF_STATE = '''    -- Experimental proof capture, installed only in an isolated snapshot.
    local capture_proofs = extra.capture_proofs == true
    if capture_proofs and state.complex ~= nil then
        error("Experimental proof capture requires a fresh sort")
    end
    local proof_preinds = capture_proofs and {} or nil
    local proof_contexts = capture_proofs and {} or nil
    local proof_kinds = capture_proofs and {} or nil
    local proof_pending = capture_proofs and {} or nil
    local proof_discoverers = capture_proofs and {} or nil
    local proof_counts = capture_proofs and {routes = 0, predecessors = 0, discoveries = 0} or nil
'''

PROOF_HELPERS = '''    -- Pick an earlier home witness, including a smaller home set standing in
    -- for the requested one. No path is reconstructed.
    local function proof_own_home(node_key, home_id)
        local earliest
        for context, ind in pairs(node_to_context_inds[node_key]) do
            local own_home = context_info.home[context]
            local accepts = home_id == nil or own_home == home_id
            if not accepts and own_home ~= nil then
                for _, superset in pairs(context_info.home_supersets[own_home]) do
                    if superset == home_id then
                        accepts = true
                        break
                    end
                end
            end
            if accepts and (earliest == nil or ind < earliest) then
                earliest = ind
            end
        end
        return earliest
    end

    local function proof_record(node, node_key, context, ind)
        local waiting = proof_pending[node_key]
        local route = waiting ~= nil and waiting[context] or nil
        local preinds
        local kind
        local incoming = context
        if route ~= nil then
            incoming = route.context
            preinds = route.preinds
            kind = "edge"
            if preinds == nil then
                preinds = {}
                if node.op == "OR" then
                    local chosen = route.edge ~= nil and edge_ind(context_info, node_to_context_inds, graph.edges[route.edge], incoming) or nil
                    if chosen == nil then
                        for pre, _ in pairs(node.pre) do
                            chosen = edge_ind(context_info, node_to_context_inds, graph.edges[pre], incoming)
                            if chosen ~= nil then
                                break
                            end
                        end
                    end
                    if chosen == nil then
                        error("No earlier OR proof for " .. node_key)
                    end
                    preinds[1] = chosen
                else
                    for pre, _ in pairs(node.pre) do
                        local chosen = edge_ind(context_info, node_to_context_inds, graph.edges[pre], incoming)
                        if chosen == nil then
                            error("No earlier AND proof for " .. node_key)
                        end
                        preinds[#preinds + 1] = chosen
                    end
                end
                route.preinds = preinds
                proof_counts.routes = proof_counts.routes + 1
                proof_counts.predecessors = proof_counts.predecessors + #preinds
            end
        elseif node.op == "AND" and next(node.pre) == nil then
            preinds = EMPTY
            kind = "source"
        else
            -- Discovery grants also require the prior research/home witness.
            -- Include the existing nonisolatable room witness where available:
            -- add_isolatable_contexts itself requires this in the home case.
            local room = context_info.room[context]
            local home_id = home_sets ~= nil and home_sets.of[room] or nil
            local own = proof_own_home(node_key, home_id)
            local discoverer = proof_discoverers[room]
            if own == nil or discoverer == nil then
                error("Missing discovery proof for " .. node_key .. " in " .. ctx.name(context))
            end
            preinds = { own, discoverer }
            if home_sets ~= nil then
                local plain = context_info.of[room][without_ability(context_info.mask[context], ISOLATABILITY) + 1]
                local plain_ind = node_to_context_inds[node_key][plain]
                if plain_ind == nil then
                    error("Missing ordinary context for discovery proof " .. node_key)
                end
                preinds[#preinds + 1] = plain_ind
            end
            kind = "discovery"
            proof_counts.discoveries = proof_counts.discoveries + 1
            proof_counts.predecessors = proof_counts.predecessors + #preinds
        end
        for _, preind in pairs(preinds) do
            if preind >= ind then
                error("Noncausal experimental proof for " .. node_key)
            end
        end
        proof_preinds[ind] = preinds
        proof_contexts[ind] = incoming
        proof_kinds[ind] = kind
    end

'''


def instrument_source(source):
    source = replace_once(source,
        "    local pebble_contexts = state.pebble_contexts or {}\n",
        "    local pebble_contexts = state.pebble_contexts or {}\n" + PROOF_STATE)
    source = replace_once(source,
        "    local function add_to_open(node, context, node_key)\n        node_key = node_key or key(node)\n",
        "    local function add_to_open(node, context, node_key, proof_route)\n"
        "        node_key = node_key or key(node)\n"
        "        if capture_proofs and proof_route ~= nil then\n"
        "            local waiting_proofs = proof_pending[node_key]\n"
        "            if waiting_proofs == nil then\n"
        "                waiting_proofs = {}\n"
        "                proof_pending[node_key] = waiting_proofs\n"
        "            end\n"
        "            if waiting_proofs[context] == nil then\n"
        "                waiting_proofs[context] = proof_route\n"
        "            end\n"
        "        end\n")
    source = replace_once(source,
        "    -- Puts what the depnode sends when context arrives at it in open, skipping contexts it already has\n",
        PROOF_HELPERS + "    -- Puts what the depnode sends when context arrives at it in open, skipping contexts it already has\n")
    source = replace_once(source,
        "    local function add_arrived(depnode, context, depnode_key)\n",
        "    local function add_arrived(depnode, context, depnode_key, proof_edge)\n"
        "        local proof_route = capture_proofs and {context = context, edge = proof_edge} or nil\n")
    source = replace_once(source,
        "                add_to_open(depnode, context, depnode_key)\n",
        "                add_to_open(depnode, context, depnode_key, proof_route)\n")
    old = "                    add_to_open(depnode, outgoing, depnode_key)\n"
    if source.count(old) != 2:
        raise ValueError("Expected two outgoing queue sites")
    source = source.replace(old, "                    add_to_open(depnode, outgoing, depnode_key, proof_route)\n")
    source = replace_once(source,
        "            add_arrived(depnode, incoming, depnode_key)\n",
        "            add_arrived(depnode, incoming, depnode_key, edge_key)\n")
    source = replace_once(source,
        "                discovered_space_locations[loc] = true\n",
        "                discovered_space_locations[loc] = true\n"
        "                if capture_proofs then\n"
        "                    proof_discoverers[discovered.room] = proof_own_home(tech_key, nil)\n"
        "                end\n")
    source = replace_once(source,
        "                home_discovered[room] = true\n",
        "                home_discovered[room] = true\n"
        "                if capture_proofs then\n"
        "                    proof_discoverers[room] = proof_own_home(discoverer_key, nil)\n"
        "                end\n")
    source = replace_once(source,
        "                    pebble_contexts[ind] = context\n",
        "                    pebble_contexts[ind] = context\n"
        "                    if capture_proofs then\n"
        "                        proof_record(node, node_key, context, ind)\n"
        "                    end\n")
    source = replace_once(source,
        "                                inds[weaker] = stood_for_rank(ind, mask)\n",
        "                                local weaker_rank = stood_for_rank(ind, mask)\n"
        "                                inds[weaker] = weaker_rank\n"
        "                                if capture_proofs then\n"
        "                                    proof_preinds[weaker_rank] = proof_preinds[ind]\n"
        "                                    proof_contexts[weaker_rank] = proof_contexts[ind]\n"
        "                                    proof_kinds[weaker_rank] = proof_kinds[ind]\n"
        "                                end\n")
    source = replace_once(source,
        "        if single ~= nil then\n            single_batch[single] = nil\n        end\n",
        "        if single ~= nil then\n            single_batch[single] = nil\n        end\n"
        "        if capture_proofs then\n"
        "            proof_pending[node_key] = nil\n"
        "        end\n")
    source = replace_once(source,
        "        pending_discovery = pending_discovery,\n",
        "        pending_discovery = pending_discovery,\n"
        "        proof_preinds = proof_preinds,\n"
        "        proof_contexts = proof_contexts,\n"
        "        proof_kinds = proof_kinds,\n"
        "        proof_counts = proof_counts,\n")
    return source


def install(snapshot_root):
    path = Path(snapshot_root) / "src/lib/sort/context-sort.lua"
    path.write_text(instrument_source(path.read_text()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot", type=Path)
    args = parser.parse_args()
    install(args.snapshot)
