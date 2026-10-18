-- Small equivalence experiment; no production switches or builder changes.
function table.deepcopy(v)
    if type(v) ~= "table" then return v end
    local r = {}
    for k, x in pairs(v) do r[k] = table.deepcopy(x) end
    return r
end
function log(_) end
serpent = { block = tostring, line = tostring }
package.loaded["src/lib/random/rng"] = { int = function(_, max) return max end }
local logic = {
    contexts = {},
    type_info = {
        start = {}, room = { context = "room" }, item = {}, make = {},
        deliver = { research_input = true }, ["reachable-room"] = {},
        ["item-launch"] = { context = true, research_input = true },
        ["item-deliver"] = {}, trigger = { research_input = true },
        technology = { context = true, home_carrier = true },
        orand = { relay = true }, base = { relay = true }, head = { relay = true },
        ["false"] = {},
    },
}
package.loaded["src/logic/state"] = logic
package.loaded["src/prototypes/data-utils"] = { get_prot = function(_, name) return data.raw.planet[name] end }
data = { raw = { technology = {}, planet = {} } }
local gutils = require("src/lib/graph/graph-utils")
local top = require("src/lib/sort/context-sort")
local ctx = require("src/logic/contexts/contexts")
local costs = require("src/cost/graph-cost-core")
local prototype = require("dev/experiments/transport-prototype")
local superpose = require("src/lib/graph/superpose")
local key = gutils.key
local function node(g, t, n, op, extra)
    extra = extra or {}; extra.op = op
    local k = key(gutils.add_node(g, t, n, extra))
    if op == "AND" then g.sources[k] = true end
    return k
end
local function fixture(copies)
    local g = { nodes = {}, edges = {}, sources = {} }
    local start = node(g, "start", "", "AND")
    local deliver = node(g, "deliver", "", "OR", { cost = 2, slot_additional_cost = 3 })
    local reachable = node(g, "reachable-room", "", "OR")
    logic.contexts = {}
    for i = 1, copies * 2 do
        local room = "planet: test-" .. i
        logic.contexts[room] = true
        data.raw.planet["test-" .. i] = { type = "planet", name = "test-" .. i }
        local r = node(g, "room", room, "OR")
        if i < copies * 2 then gutils.add_edge(g, start, r) end
        gutils.add_edge(g, r, reachable)
        if i == 1 then gutils.add_edge(g, r, deliver, { abilities = ctx.LOSES_ISOLATABILITY }) end
    end
    for i = 1, copies do
        local name = "cargo-" .. i
        local item = node(g, "item", name, "OR", { cost = 0.2 })
        local make = node(g, "make", name, "AND", { cost = 8, slot_additional_cost = 4 })
        gutils.add_edge(g, key("room", "planet: test-1"), make)
        gutils.add_edge(g, make, item, { amount = 2 })
        local alternate = node(g, "make", "alternate-" .. i, "AND", { cost = 1, slot_additional_cost = 9 })
        gutils.add_edge(g, key("room", "planet: test-2"), alternate)
        gutils.add_edge(g, alternate, item, { amount = 1 })
        local launch = node(g, "item-launch", name, "AND", { coproduct = true })
        gutils.add_edge(g, item, launch, { amount = 1 })
        gutils.add_edge(g, deliver, launch, { amount = 1 })
        local arrival = node(g, "item-deliver", name, "AND")
        gutils.add_edge(g, launch, arrival, { amount = 1 })
        gutils.add_edge(g, reachable, arrival)
        gutils.add_edge(g, arrival, item, { amount = 1, abilities = ctx.LOSES_ISOLATABILITY })
        local product = node(g, "item", "product-" .. i, "OR", { cost = 0.3 })
        gutils.add_edge(g, launch, product, { amount = 3 })
        local trigger = node(g, "trigger", name, "OR")
        gutils.add_edge(g, launch, trigger)
        local tech = node(g, "technology", name, "AND")
        gutils.add_edge(g, trigger, tech)
        if i == 1 then
            data.raw.technology[name] = { effects = { { type = "unlock-space-location", space_location = "test-" .. copies * 2 } } }
            gutils.add_edge(g, tech, key("room", "planet: test-" .. copies * 2))
        end
    end
    return g
end
local function same(a, b, label)
    for c, _ in pairs(a or {}) do assert((b or {})[c], label .. " lost " .. ctx.name(c)) end
    for c, _ in pairs(b or {}) do assert((a or {})[c], label .. " added " .. ctx.name(c)) end
end
local function metadata(extra)
    return top.sort({ nodes = {}, edges = {}, sources = {} }, nil, nil, extra)
end
local function check(g, extra, reverse)
    local oracle = top.sort(table.deepcopy(g), nil, nil, table.deepcopy(extra))
    local meta = metadata(extra)
    local m = prototype.compile(g, true)
    local s = prototype.sort(m, meta, { reverse = reverse })
    for k, _ in pairs(m.nodes) do same(oracle.node_to_context_inds[k], s.node_to_context_inds[k], (extra.home_contexts and "home " or extra.complex_contexts and "complex " or "simple ") .. k) end
    for k, _ in pairs(m.programs) do
        assert(not m.nodes[k] and not s.node_to_context_inds[k], "removed node retained")
        local query = {}
        for _, c in pairs(s.contexts) do
            local p = prototype.query(m, s, k, c)
            if p then query[c] = true end
        end
        same(oracle.node_to_context_inds[k], query, "query " .. k)
    end
    -- Every proof is a DAG of real surviving node/context ranks, even self edges.
    for i, p in pairs(s.proofs) do
        for _, rank in pairs(p) do assert(rank < i and m.nodes[s.pebble_keys[rank]]) end
    end
    return m, s, oracle
end
local passed = 0
local function test(name, f)
    f(); passed = passed + 1; print("PASS " .. name)
end

test("two copies: simple, abilities, research homes, reverse arrival order and discovery", function()
    local g = fixture(2)
    local homes = { ids = { 1, 2 }, sets = {
        [1] = { rooms = { ["planet: test-1"] = true }, discovered = {} },
        [2] = { rooms = { ["planet: test-1"] = true, ["planet: test-2"] = true,
            ["planet: test-3"] = true, ["planet: test-4"] = true, }, discovered = { ["planet: test-4"] = true }, },
        }, of = { ["planet: test-1"] = 1, ["planet: test-2"] = 2, ["planet: test-3"] = 2, ["planet: test-4"] = 2 }, }
    for _, extra in pairs({ {}, { complex_contexts = true, home_contexts = true, home_sets = homes } }) do
        check(g, extra, false)
        check(g, extra, true)
    end
end)

test("complex ability contexts without discovery", function()
    local g = fixture(2)
    data.raw.technology = {}
    check(g, { complex_contexts = true })
end)

test("known blocker: fixed-point discovery differs from one-shot discovery", function()
    local g = fixture(2)
    local first, second = key("technology", "cargo-1"), key("technology", "cargo-2")
    for e, _ in pairs(table.deepcopy(g.nodes[second].pre)) do gutils.remove_edge(g, e) end
    local late = node(g, "make", "late-tech", "AND")
    gutils.add_edge(g, first, late)
    gutils.add_edge(g, late, second, { abilities = ctx.LOSES_ISOLATABILITY })
    local extra = { complex_contexts = true }
    local oracle = top.sort(g, nil, nil, extra)
    local got = prototype.sort(prototype.compile(g, true), metadata(extra))
    local isolated = ctx.complex("planet: test-4", ctx.ISOLATED)
    assert(not oracle.node_to_context_inds[second][isolated])
    assert(got.node_to_context_inds[second][isolated])
    print("KNOWN COUNTEREXAMPLE: later technology gains an isolated destination in the prototype only; integration rejected")
end)

test("ordinary and slot prices with launch products, amounts and alternative producers", function()
    local g = fixture(2)
    local meta = metadata({})
    for _, slot in pairs({ false, true }) do
        local expected = costs.compute(g, meta.contexts, function(n, c) return top.node_transmit(meta, n, c) end, nil, slot)
        local m = prototype.compile(g, true)
        local got = prototype.prices(m, meta, slot)
        for k, _ in pairs(m.nodes) do
            same(expected[k], got[k], "price " .. k)
            for c, v in pairs(expected[k]) do assert(math.abs(v - got[k][c]) < 1e-7, "price differs " .. k) end
        end
    end
end)

test("unsupported self cycles cannot bootstrap item, capability or destination", function()
    local g = fixture(2)
    for _, n in pairs(g.nodes) do
        if n.type == "make" then
            for e, _ in pairs(table.deepcopy(n.dep)) do gutils.remove_edge(g, e) end
        end
    end
    local _, s = check(g, {})
    assert(next(s.node_to_context_inds[key("item", "cargo-1")]) == nil)
    local delivery = g.nodes[key("deliver", "")]
    for e, _ in pairs(table.deepcopy(delivery.pre)) do gutils.remove_edge(g, e) end
    gutils.add_edge(g, key("item", "cargo-1"), key("deliver", ""))
    check(g, { complex_contexts = true })
end)

test("late gates and source additions resume; removals rebuild", function()
    local g = fixture(2)
    local cap = key("deliver", "")
    local gate = next(g.nodes[cap].pre)
    local original = table.deepcopy(g.edges[gate])
    gutils.remove_edge(g, gate)
    local m, s = check(g, {})
    local item = key("item", "cargo-1")
    assert(not s.node_to_context_inds[item][ctx.simple("planet: test-3")])
    gutils.add_edge(g, original.start, original.stop, { abilities = original.abilities })
    local resumed = prototype.sort(prototype.compile(g, true), metadata({}), { state = s })
    local _, fresh = check(g, {})
    for k, _ in pairs(m.nodes) do same(fresh.node_to_context_inds[k], resumed.node_to_context_inds[k], k) end
    assert(resumed.node_to_context_inds[item][ctx.simple("planet: test-4")])
    gutils.remove_edge(g, gutils.ekey(original))
    check(g, {})
end)

test("late item source awakens existing capability and destination gates", function()
    local g = fixture(2)
    local item = key("item", "cargo-1")
    local inputs = {}
    for e, _ in pairs(table.deepcopy(g.nodes[item].pre)) do
        local edge = g.edges[e]
        if g.nodes[edge.start].type == "make" then
            table.insert(inputs, table.deepcopy(edge))
            gutils.remove_edge(g, e)
        end
    end
    local _, before = check(g, {})
    assert(next(before.node_to_context_inds[item]) == nil)
    gutils.add_edge(g, inputs[1].start, item, { amount = inputs[1].amount })
    local model, fresh = check(g, {})
    local continued = prototype.sort(model, metadata({}), { state = before })
    for k, _ in pairs(model.nodes) do same(fresh.node_to_context_inds[k], continued.node_to_context_inds[k], k) end
end)

test("launch-only eligibility retains products and triggers without delivery", function()
    local g = fixture(2)
    local delivery = key("item-deliver", "cargo-1")
    local n = g.nodes[delivery]
    for e, _ in pairs(table.deepcopy(n.pre)) do gutils.remove_edge(g, e) end
    for e, _ in pairs(table.deepcopy(n.dep)) do gutils.remove_edge(g, e) end
    g.nodes[delivery], g[delivery], g.sources[delivery] = nil, nil, nil
    local model, s = check(g, {})
    local c = ctx.simple("planet: test-3")
    assert(prototype.query(model, s, key("item-launch", "cargo-1"), c))
    assert(prototype.query(model, s, delivery, c) == nil)
    assert(s.node_to_context_inds[key("item", "product-1")][c])
    assert(s.node_to_context_inds[key("trigger", "cargo-1")][c])
    assert(not s.node_to_context_inds[key("item", "cargo-1")][c])
end)

test("query witness includes item, source capability and reachable destination", function()
    local g = fixture(2)
    local m, s = check(g, {})
    local c = ctx.simple("planet: test-3")
    local p = prototype.query(m, s, key("item-deliver", "cargo-1"), c)
    local found = {}
    for _, rank in pairs(p) do found[s.pebble_keys[rank]] = true end
    assert(found[key("item", "cargo-1")] and found[key("deliver", "")] and found[key("reachable-room", "")])
    local i = s.node_to_context_inds[key("item", "cargo-1")][c]
    assert(prototype.query(m, s, key("item-deliver", "cargo-1"), c, i))
end)

test("expanded connectors and identity-like endpoint rewiring", function()
    local g = fixture(2)
    local first, second = key("item", "cargo-1"), key("item", "cargo-2")
    local launch = key("item-launch", "cargo-1")
    gutils.remove_edge(g, gutils.ekey({ start = first, stop = launch }))
    gutils.add_edge(g, second, launch, { amount = 1 })
    gutils.make_orands(g)
    check(g, { complex_contexts = true, home_contexts = true, home_sets = top.home_sets(g) })
end)

test("superposition and debt before compilation", function()
    local old = fixture(2)
    local new = table.deepcopy(old)
    local gate = next(new.nodes[key("deliver", "")].pre)
    gutils.remove_edge(new, gate)
    local union = superpose.union(new, old)
    assert(next(union.debt_edges))
    check(union.graph, {})
end)

test("production cached sort and fresh prototype agree after a gate addition", function()
    local g = fixture(2)
    local cap = key("deliver", "")
    local edge = table.deepcopy(g.edges[next(g.nodes[cap].pre)])
    gutils.remove_edge(g, gutils.ekey(edge))
    local before = top.sort(g)
    local added = gutils.add_edge(g, edge.start, edge.stop, { abilities = edge.abilities })
    local continued = top.sort(g, before, { g.nodes[added.start], g.nodes[added.stop] }, { do_new_edge_processing = true })
    local model, fresh = check(g, {})
    for k, _ in pairs(model.nodes) do same(continued.node_to_context_inds[k], fresh.node_to_context_inds[k], k) end
end)

-- This is a paired microbenchmark, not a whole-game or matching-graph result.
local function benchmark(label, g)
    local meta = metadata({ complex_contexts = true, home_contexts = true, home_sets = top.home_sets(g) })
    local models = { prototype.compile(g, false), prototype.compile(g, true) }
    local times, instructions = { {}, {} }, { {}, {} }
    for pair = 1, 5 do
        for offset = 1, 2 do
            local which = pair % 2 == 0 and 3 - offset or offset
            collectgarbage("collect")
            local ticks = 0
            debug.sethook(function() ticks = ticks + 1 end, "", 1000)
            local start = os.clock()
            local s = prototype.sort(models[which], meta)
            local elapsed = os.clock() - start
            debug.sethook()
            table.insert(times[which], elapsed)
            table.insert(instructions[which], ticks * 1000)
            if pair == 1 then
                local stats = prototype.stats(models[which], s)
                local fields = {}
                for k, v in pairs(stats) do table.insert(fields, k .. "=" .. v) end
                table.sort(fields)
                print(label .. " " .. (which == 1 and "EXPANDED " or "TRANSFORMED ") .. table.concat(fields, " "))
            end
        end
    end
    for which = 1, 2 do
        table.sort(times[which]); table.sort(instructions[which])
        print(string.format(label .. " PAIRED %s seconds min/median/max %.6f %.6f %.6f instructions %d %d %d",
            which == 1 and "expanded" or "transformed", times[which][1], times[which][3], times[which][5],
            instructions[which][1], instructions[which][3], instructions[which][5]))
    end
end

test("paired two-copy storage and work measurements", function()
    local g = fixture(2)
    benchmark("logic-fixture", g)
    local matching = table.deepcopy(g)
    gutils.make_orands(matching)
    benchmark("expanded-matching-fixture", matching)
    for i = 1, 16 do
        local product = node(g, "item", "branch-" .. i, "OR")
        gutils.add_edge(g, key("item-launch", "cargo-1"), product, { amount = i })
    end
    check(g, { complex_contexts = true, home_contexts = true, home_sets = top.home_sets(g) })
    benchmark("launch-fanout-fixture", g)
end)
print("Transport prototype: " .. passed .. " tests passed")
