-- Rebuild route additions must preserve the prerequisite DAG, including when the
-- copied research originally came after the destination's discovery.
local fixture = require("tests/unit/randomizations/rebuild/rebuild-world-for-tests")
local ROOM_A = fixture.ROOM_A
local ROOM_B = fixture.ROOM_B
for _, contracted in pairs({ false, true }) do
    fixture.reductions.enabled = contracted
    for _, length in pairs({ 1, 3 }) do
        fixture.world(function(node, recipe_node)
            local a = node("room", ROOM_A, "OR", { node("start", "", "AND") })
            node("item", "test-pack", "OR", { a })
            local route = a
            for i = 1, length do
                route = recipe_node("test-route-" .. i, { route })
            end
            node("room", ROOM_B, "OR", {
                node("test-reach", "b", "AND", {
                    node("technology", "test-discover-b", "AND"),
                    route,
                }),
            })
        end, { ROOM_A, ROOM_B })
        for i = 1, length do
            local tech = fixture.recipe_with_tech("test-route-" .. i, "test-pack")
            if i == 1 then tech.prerequisites = { "test-discover-b" } end
        end
        fixture.discovery("test-discover-b", "test-b", "test-pack")
        local before = fixture.sort()
        fixture.rebuild()
        local label = (contracted and "contracted" or "full") .. " chain length " .. length
        assert(fixture.needs(fixture.rebuilt("test-route-1").name, "test-discover-b"), label .. ": keep its existing discovery gate")
        for i = 1, length do
            assert(not fixture.needs("test-discover-b", fixture.rebuilt("test-route-" .. i).name), label .. ": reject a route prerequisite already depending on the discovery")
        end
        fixture.assert_kept(before, fixture.sort(), label)
        fixture.assert_checks_pass(label)
        print("ok - route back edge rejected: " .. label)
    end
end
