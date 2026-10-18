-- Read-only headless footprint probe. Install only in an isolated test snapshot.
local top = require("src/lib/sort/context-sort")

local probe = {}
probe.install = function()
    local original = top.sort
    local seen = {}
    top.sort = function(graph, state, new_conn, extra)
        local result = original(graph, state, new_conn, extra)
        if result.complex == true and result.home_sets ~= nil and state == nil then
            local kind = graph.node_to_orands ~= nil and "expanded-matching" or "logic"
            if not seen[kind] then
                local families = {}
                local nodes, edges, represented = 0, 0, 0
                for k, node in pairs(graph.nodes) do
                    nodes = nodes + 1
                    local f = families[node.type] or {
                        nodes = 0,
                        stored = 0,
                        represented = 0,
                    }
                    families[node.type] = f
                    f.nodes = f.nodes + 1
                    for _, _ in pairs(result.node_to_context_inds[k] or {}) do
                        f.represented = f.represented + 1
                        represented = represented + 1
                    end
                end
                for _, _ in pairs(graph.edges) do edges = edges + 1 end
                for _, k in pairs(result.pebble_keys) do
                    local f = families[graph.nodes[k].type]
                    f.stored = f.stored + 1
                end
                if families["item-deliver"] ~= nil then
                    seen[kind] = true
                    log("TRANSPORTPROBE " .. kind .. " nodes=" .. nodes .. " edges=" .. edges
                        .. " stored=" .. #result.pebble_keys .. " represented=" .. represented)
                    for family, f in pairs(families) do
                        if family == "item-launch" or family == "item-deliver" then
                            log("TRANSPORTPROBE " .. kind .. " " .. family .. " nodes=" .. f.nodes
                                .. " stored=" .. f.stored .. " represented=" .. f.represented)
                        end
                    end
                end
            end
        end
        return result
    end
end
return probe
