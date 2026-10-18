-- Tests for reachability experiments; these do not validate production rewiring.
function table.deepcopy(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for key, child in pairs(value) do copy[key] = table.deepcopy(child) end
    return copy
end
function log(_) end
serpent = { block = tostring }
data = { raw = { technology = {} } }
prototypes = {}
local logic = {
    contexts = { A = true, B = true },
    type_info = {
        start = {}, room = { context = "room" }, item = {}, recipe = {},
        base = { relay = true }, head = { relay = true }, orand = { relay = true },
        technology = { context = true, home_carrier = true },
        research = { research_input = true },
    },
}
package.loaded["src/logic/state"] = logic
package.loaded["src/logic/init"] = logic
package.loaded["src/lib/random/rng"] = { int = function(_, max) return max end }
package.loaded["src/prototypes/data-utils"] = { get_prot = function() return nil end }
local gutils = require("src/lib/graph/graph-utils")
local audit = require("dev/experiments/connector-audit")
local top = require("src/lib/sort/context-sort")
local fx = require("tests/unit/logic/contexts/contexts-for-tests")
local cost = require("src/cost/graph-cost-core")
local passed = 0
local function test(name, run)
    run()
    passed = passed + 1
    print("ok - " .. name)
end
local function node(graph, node_type, name, op, extra)
    extra = extra or {}
    extra.op = op
    return gutils.key(gutils.add_node(graph, node_type, name, extra))
end
local function fixture()
    local graph = { nodes = {}, edges = {}, sources = {} }
    local start = node(graph, "start", "", "AND")
    graph.sources[start] = true
    local room = node(graph, "room", "A", "OR")
    gutils.add_edge(graph, start, room)
    local source = node(graph, "item", "x", "OR")
    gutils.add_edge(graph, room, source)
    local parent = node(graph, "item", "y", "OR")
    local edge = gutils.add_edge(graph, source, parent, { amount = 3, abilities = fx.edge({ [2] = false }), inds = { [2] = true } })
    gutils.make_orands(graph)
    local branch = graph.node_to_orands[parent]
    local branch_key = next(branch)
    local pair = gutils.subdivide_base_head(graph, gutils.ekey(gutils.unique_pre(graph, graph.nodes[branch_key])))
    return graph, source, parent, branch_key, gutils.key(pair.base), gutils.key(pair.head)
end
local function sort(graph, home_sets)
    return top.sort(graph, nil, nil, { complex_contexts = true, home_contexts = home_sets ~= nil, home_sets = home_sets, choose_randomly = false })
end
local function same(original, compact)
    local check = audit.compare(compact, sort(original), sort(compact))
    assert(check.lost == 0 and check.gained == 0)
end

test("ordinary bases are source references with independent metadata", function()
    local graph, source, _, _, base, head = fixture()
    local before = table.deepcopy(graph)
    local compact, records = audit.compact(graph, "bases")
    assert(compact.nodes[base] == nil and records[base].source_key == source)
    assert(records[base].descriptor.old_head == head and records[base].descriptor.inds[2])
    assert(records[base].descriptor.pre[gutils.ekey({ start = source, stop = base })])
    local edge = compact.edges[gutils.ekey({ start = source, stop = head })]
    assert(edge.abilities == graph.nodes[base].abilities)
    assert(graph.nodes[base].old_head == before.nodes[base].old_head)
    same(graph, compact)
end)
test("several pool records keep distinct identities while sharing a source", function()
    local graph, source, _, _, first_base = fixture()
    local recipe = node(graph, "recipe", "other", "AND")
    local edge = gutils.add_edge(graph, source, recipe, { amount = 9, inds = { [1] = true } })
    local pair = gutils.subdivide_base_head(graph, gutils.ekey(edge))
    local second_base = gutils.key(pair.base)
    local compact, records = audit.compact(graph, "bases")
    assert(records[first_base].source_key == source and records[second_base].source_key == source)
    assert(records[first_base].descriptor.amount == 3 and records[second_base].descriptor.amount == 9)
    assert(records[first_base].descriptor.inds[2] and records[second_base].descriptor.inds[1])
    assert(records[first_base].descriptor.old_head ~= records[second_base].descriptor.old_head)
    same(graph, compact)
end)
test("head merges into a connected one-input orand", function()
    local graph, _, _, branch, _, head = fixture()
    local compact, records = audit.compact(graph, "heads")
    assert(compact.nodes[head] == nil and records[head].source_key == branch)
    assert(compact.nodes[branch].op == "OR")
    same(graph, compact)
end)
test("detached merged branch remains false rather than becoming a source", function()
    local graph, _, parent, branch, _, head = fixture()
    gutils.remove_edge(graph, next(graph.nodes[head].pre))
    local compact = audit.compact(graph, "heads")
    assert(compact.nodes[branch].op == "OR" and compact.sources[branch] == nil)
    assert(next(sort(compact).node_to_context_inds[parent]) == nil)
    same(graph, compact)
end)
test("multi-provider bases and first-pass positions remain explicit", function()
    local graph, _, _, branch, base, head = fixture()
    graph.nodes[base].op = "OR"
    graph.nodes[base].source_owner = { type = "item-craft", name = "x" }
    graph.nodes[branch].slot = true
    assert(audit.compact(graph, "bases").nodes[base] ~= nil)
    assert(audit.compact(graph, "heads").nodes[head] ~= nil)
end)
test("fixed orand removal retains the original edge transform and amount", function()
    local graph = { nodes = {}, edges = {}, sources = {} }
    local start = node(graph, "start", "", "AND")
    graph.sources[start] = true
    local source = node(graph, "item", "x", "OR")
    local parent = node(graph, "item", "y", "OR")
    gutils.add_edge(graph, start, source)
    gutils.add_edge(graph, source, parent, { amount = 5, abilities = fx.edge({ [1] = false }) })
    gutils.make_orands(graph)
    local compact, records = audit.compact(graph, "fixed-orands")
    local edge = compact.edges[gutils.ekey({ start = source, stop = parent })]
    assert(edge.amount == 5 and edge.abilities ~= nil and next(records) ~= nil)
    same(graph, compact)
    local branch = graph.nodes[next(graph.node_to_orands[parent])]
    graph.edges[next(branch.pre)].item_craft = true
    local _, blocked_records = audit.compact(graph, "fixed-orands")
    assert(blocked_records[gutils.key(branch)] == nil)
end)
test("source collisions retain distinct connectors", function()
    local graph, source, _, _, base, head = fixture()
    gutils.add_edge(graph, source, head)
    local compact, _, skipped = audit.compact(graph, "bases")
    assert(compact.nodes[base] ~= nil and skipped == 1)
end)
test("reusing owner contexts needs the relay's research-home filter", function()
    local graph = { nodes = {}, edges = {}, sources = {} }
    local start = node(graph, "start", "", "AND")
    graph.sources[start] = true
    local room = node(graph, "room", "A", "OR")
    local research = node(graph, "research", "r", "AND")
    local tech = node(graph, "technology", "t", "AND")
    local base = node(graph, "base", "copy", "AND")
    local sink = node(graph, "item", "sink", "OR")
    gutils.add_edge(graph, start, room)
    gutils.add_edge(graph, room, research)
    gutils.add_edge(graph, research, tech)
    gutils.add_edge(graph, tech, base)
    gutils.add_edge(graph, base, sink)
    local homes = { ids = { 1, 2 }, sets = {
        [1] = { rooms = { A = true }, discovered = {} },
        [2] = { rooms = { A = true, B = true }, discovered = {} },
    }, of = {}, }
    local result = sort(graph, homes)
    local differs = false
    for context, _ in pairs(result.node_to_context_inds[tech]) do
        if result.node_to_context_inds[base][context] == nil then differs = true end
    end
    assert(differs, "a base is not always the owner's entire context table")
    local compact = audit.compact(graph, "bases")
    local check = audit.compare(compact, result, sort(compact, homes))
    assert(check.lost == 0 and check.gained == 0)
end)
test("prices must be checked on the physical model, not the subdivided sort graph", function()
    local graph = { nodes = {}, edges = {}, sources = {} }
    local source = node(graph, "recipe", "make", "AND", { cost = 7 })
    graph.sources[source] = true
    local parent = node(graph, "item", "made", "OR")
    gutils.add_edge(graph, source, parent, { amount = 2 })
    local keep = function(_, context) return { context } end
    local physical = cost.compute(graph, { "here" }, keep)
    gutils.make_orands(graph)
    local expanded = cost.compute(graph, { "here" }, keep)
    local compact = audit.compact(graph, "fixed-orands")
    local restored = cost.compute(compact, { "here" }, keep)
    assert(physical[parent].here == 3.5 and expanded[parent].here == 0)
    assert(restored[parent].here == physical[parent].here)
end)
test("removing a transform branch can change research-home generation", function()
    local graph = { nodes = {}, edges = {}, sources = {} }
    local start = node(graph, "start", "", "AND")
    graph.sources[start] = true
    local room_a = node(graph, "room", "A", "OR")
    local room_b = node(graph, "room", "B", "OR")
    local source = node(graph, "item", "outer", "OR")
    local research = node(graph, "research", "r", "OR")
    local tech = node(graph, "technology", "t", "AND")
    gutils.add_edge(graph, start, room_a)
    gutils.add_edge(graph, start, room_b)
    gutils.add_edge(graph, room_b, source)
    gutils.add_edge(graph, source, research, { abilities = fx.edge({ [1] = false }) })
    gutils.add_edge(graph, research, tech)
    gutils.make_orands(graph)
    local homes = { ids = { 1, 2 }, sets = {
        [1] = { rooms = { A = true }, discovered = {} },
        [2] = { rooms = { A = true, B = true }, discovered = {} },
    }, of = {}, }
    local compact = audit.compact(graph, "fixed-orands")
    local check = audit.compare(compact, sort(graph, homes), sort(compact, homes))
    assert(check.gained > 0 and check.lost == 0, "home generation is applied before the direct edge's ability loss")
end)
print(passed .. " connector experiment tests passed")
