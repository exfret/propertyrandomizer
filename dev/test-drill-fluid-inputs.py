#!/usr/bin/env python3
"""Check in Factorio that every mining drill's input fluid connection takes a pipe and feeds it, through dev/run-tests.py.

Fluid inputs that randomization adds to drills (src/randomizations/prefixes.lua, fluid_ports.drill_box) once faced into
the drill, so burner drills couldn't mine uranium although the logic counted on them (seed 65410, a player's report).
In a game made with that player's settings, a temporary probe places each drill whose resources need a fluid, in all four
directions, on such a resource. It fails if an input connection's pipe would go inside the drill, then puts a chest on the
tile the drill puts items on and a pipe at an input connection off that tile, keeps the pipe full of the fluid, and checks
that the pipe connects and the drill mines into the chest. Names, resources, fluids, fuels and terrain are derived.
Run: python3 dev/test-drill-fluid-inputs.py (extra arguments go to dev/run-tests.py, like --ref HEAD)
"""
import importlib.util
from pathlib import Path
import sys

REPO = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("run_tests", REPO / "dev/run-tests.py")
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)

# The reporter's settings; with logistics at more, item outputs are randomized too (src/randomizations/misc/offsets.lua)
CONFIG = ("\nconfig drill-fluid-inputs settings seeds=65410 chaos=more logistic=more production=more military=more misc=more"
          " technology=true recipe=true recipe-tech-unlock=true item=true\n")

PROBE = r'''
-- Ticks between setting up and checking: enough for a slow burner drill to mine a few items (the runner runs CONTROL_TICKS)
local CHECK_AFTER = 3000
local function sorted_entity_names(kind)
    local names = {}
    for name, prototype in pairs(prototypes.entity) do
        if prototype.type == kind then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

local function one_tile(kind)
    for _, name in pairs(sorted_entity_names(kind)) do
        local box = prototypes.entity[name].collision_box
        if box.right_bottom.x - box.left_top.x <= 1 and box.right_bottom.y - box.left_top.y <= 1 then
            return name, prototypes.entity[name]
        end
    end
    error("No one-tile " .. kind)
end

local function ground_for(protos)
    local names = {}
    for name in pairs(prototypes.tile) do
        names[#names + 1] = name
    end
    table.sort(names)
    for _, name in pairs(names) do
        local overlaps = false
        for layer in pairs(prototypes.tile[name].collision_mask.layers) do
            for _, prototype in pairs(protos) do
                if prototype.collision_mask.layers[layer] then
                    overlaps = true
                end
            end
        end
        if not overlaps then
            return name
        end
    end
    error("No compatible ground tile")
end

local function fluid_resource_for(drill)
    for _, name in pairs(sorted_entity_names("resource")) do
        local resource = prototypes.entity[name]
        if drill.resource_categories[resource.resource_category] then
            local mining = resource.mineable_properties
            if mining.required_fluid ~= nil then
                for _, product in pairs(mining.products or {}) do
                    if product.type == "item" then
                        return name, mining.required_fluid
                    end
                end
            end
        end
    end
end

local function input_box(drill)
    for i = 1, drill.fluids_count do
        local proto = drill.get_fluid_box_prototype(i)
        if proto ~= nil and proto.object_name == nil then
            proto = proto[1]
        end
        -- Vanilla drills leave production_type at its default; only an output box is out
        if proto ~= nil and proto.production_type ~= "output" then
            return i
        end
    end
end

local function tile_center(pos)
    return {x = math.floor(pos.x) + 0.5, y = math.floor(pos.y) + 0.5}
end

local function same_tile(a, b)
    return math.floor(a.x) == math.floor(b.x) and math.floor(a.y) == math.floor(b.y)
end

local function inside(box, pos)
    return pos.x > box.left_top.x and pos.x < box.right_bottom.x and pos.y > box.left_top.y and pos.y < box.right_bottom.y
end

local function xy(pos)
    return pos.x or pos[1], pos.y or pos[2]
end

local function fmt(pos)
    local x, y = xy(pos)
    return "{" .. x .. ", " .. y .. "}"
end

local function prepare_probes()
    local chest_name, chest_proto = one_tile("container")
    local pipe_name, pipe_proto = one_tile("pipe")
    local surface = game.create_surface("drill-fluid-test", {
        width = 1024,
        height = 256,
        autoplace_settings = { entity = { treat_missing_as_default = false, settings = {} } },
    })
    storage.fluid_probes = {}
    storage.fluid_problems = 0
    local index = 0
    for _, name in pairs(sorted_entity_names("mining-drill")) do
        local prototype = prototypes.entity[name]
        local vector_x, vector_y = xy(prototype.vector_to_place_result)
        local vector = {x = vector_x, y = vector_y}
        local resource, fluid = fluid_resource_for(prototype)
        if resource == nil then
            log("DRILLFLUIDTEST skipped " .. name .. ": no resource it mines needs a fluid")
        elseif vector.x == 0 and vector.y == 0 then
            log("DRILLFLUIDTEST skipped " .. name .. ": puts out no items")
        else
            log("DRILLFLUIDTEST " .. name .. " mines " .. resource .. " with " .. fluid .. ", items at " .. fmt(vector))
            local tile = ground_for({prototype, chest_proto, pipe_proto})
            for _, direction in pairs({defines.direction.north, defines.direction.east, defines.direction.south, defines.direction.west}) do
                local width, height = prototype.tile_width, prototype.tile_height
                if direction == defines.direction.east or direction == defines.direction.west then
                    width, height = height, width
                end
                local position = { x = -400 + index * 40 + width % 2 / 2, y = height % 2 / 2 }
                index = index + 1
                local tiles = {}
                for x = math.floor(position.x) - 15, math.floor(position.x) + 15 do
                    for y = -15, 15 do
                        tiles[#tiles + 1] = {name = tile, position = {x, y}}
                    end
                end
                surface.set_tiles(tiles)
                assert(surface.create_entity{name = resource, position = {math.floor(position.x) + 0.5, math.floor(position.y) + 0.5}, amount = 100000} ~= nil)
                local drill = surface.create_entity{name = name, position = position, direction = direction, force = game.forces.player}
                assert(drill ~= nil, "Couldn't create drill " .. name)
                local label = name .. " facing " .. direction
                local box_index = input_box(drill)
                local usable
                if box_index == nil then
                    log("DRILLFLUIDTEST problem: " .. label .. " has no input fluid box")
                    storage.fluid_problems = storage.fluid_problems + 1
                else
                    for k, connection in pairs(drill.get_fluid_box_pipe_connections(box_index) or {}) do
                        local target = connection.target_position
                        local text = label .. " connection " .. k .. " at " .. fmt({x = connection.position.x - position.x, y = connection.position.y - position.y})
                            .. " wants a pipe at " .. fmt({x = target.x - position.x, y = target.y - position.y}) .. " (relative to the drill)"
                        if inside(drill.bounding_box, target) then
                            log("DRILLFLUIDTEST problem: " .. text .. ", inside the drill")
                            storage.fluid_problems = storage.fluid_problems + 1
                        elseif same_tile(target, drill.drop_position) then
                            log("DRILLFLUIDTEST " .. text .. ", on the item tile")
                        else
                            log("DRILLFLUIDTEST " .. text)
                            usable = usable or connection
                        end
                    end
                end
                if usable ~= nil then
                    local chest_pos = tile_center(drill.drop_position)
                    local chest
                    if surface.can_place_entity{name = chest_name, position = chest_pos, force = game.forces.player} then
                        chest = surface.create_entity{name = chest_name, position = chest_pos, force = game.forces.player}
                    end
                    local pipe_pos = tile_center(usable.target_position)
                    local pipe
                    if surface.can_place_entity{name = pipe_name, position = pipe_pos, force = game.forces.player} then
                        pipe = surface.create_entity{name = pipe_name, position = pipe_pos, force = game.forces.player}
                    end
                    if chest == nil or pipe == nil then
                        log("DRILLFLUIDTEST problem: " .. label .. " couldn't place " .. (chest == nil and "the chest" or "the pipe"))
                        storage.fluid_problems = storage.fluid_problems + 1
                    else
                        if drill.burner ~= nil then
                            local fueled = false
                            for item_name, item in pairs(prototypes.item) do
                                for _, category in pairs(item.fuel_categories or {}) do
                                    if not fueled and drill.burner.fuel_categories[category] and item.fuel_value > 0 then
                                        drill.burner.inventory.insert{name = item_name, count = 10}
                                        fueled = true
                                    end
                                end
                            end
                        end
                        storage.fluid_probes[#storage.fluid_probes + 1] = {drill = drill, chest = chest, pipe = pipe, fluid = fluid, box_index = box_index, label = label}
                    end
                elseif box_index ~= nil then
                    log("DRILLFLUIDTEST problem: " .. label .. " has no input connection a pipe can reach")
                    storage.fluid_problems = storage.fluid_problems + 1
                end
            end
        end
    end
    log("DRILLFLUIDTEST placed " .. #storage.fluid_probes .. " drills with a pipe and a chest, " .. storage.fluid_problems .. " problems")
end

-- Set up on the first tick, which leaves the helper's own on_init alone
script.on_event(defines.events.on_tick, function(event)
    if storage.fluid_probes == nil then
        prepare_probes()
        storage.fluid_setup_tick = event.tick
    end
    for _, probe in pairs(storage.fluid_probes) do
        probe.drill.energy = 1000000000
        probe.pipe.set_fluid(1, {name = probe.fluid, amount = 100})
    end
    if event.tick >= storage.fluid_setup_tick + CHECK_AFTER and not storage.fluid_checked then
        storage.fluid_checked = true
        local failures = storage.fluid_problems
        for _, probe in pairs(storage.fluid_probes) do
            local connected = false
            for _, connection in pairs(probe.drill.get_fluid_box_pipe_connections(probe.box_index) or {}) do
                if connection.target == probe.pipe then
                    connected = true
                end
            end
            local mined = probe.chest.get_output_inventory().get_item_count()
            log("DRILLFLUIDTEST " .. probe.label .. ": pipe connected " .. tostring(connected) .. ", " .. mined .. " items mined into the chest, fluids in drill " .. serpent.line(probe.drill.get_fluid_contents()))
            if not connected or mined == 0 then
                failures = failures + 1
            end
        end
        if failures == 0 and #storage.fluid_probes > 0 then
            log("DRILLFLUIDTEST passed: all " .. #storage.fluid_probes .. " drills took fluid through the pipe and mined into the chest")
        else
            log("DRILLFLUIDTEST FAILED: " .. failures .. " problems")
        end
    end
end)
'''


def main(argv):
    original_snapshot = runner.snapshot
    original_run_one = runner.run_one

    # The config and probe go into the tested snapshot only, so ordinary suites neither run nor change them
    def snapshot_with_probe(dest, ref, staged, source_dir):
        original_snapshot(dest, ref, staged, source_dir)
        control = Path(dest) / "dev/test-helper-mod/control.lua"
        if not control.is_file():
            raise SystemExit("the tested version has no dev/test-helper-mod")
        with control.open("a") as f:
            f.write(PROBE)
        with (Path(dest) / "tests/configs.txt").open("a") as f:
            f.write(CONFIG)

    def checked_run_one(run, ctx):
        result = original_run_one(run, ctx)
        control = Path(result["dir"]) / "control.log"
        text = control.read_text(errors="replace") if control.is_file() else ""
        for line in text.splitlines():
            if "DRILLFLUIDTEST" in line:
                print("  " + line[line.index("DRILLFLUIDTEST"):], flush=True)
        if "DRILLFLUIDTEST passed" not in text:
            problem = "drill fluid input check did not pass"
            result["problems"].append(problem)
            result["hard_problems"].append(problem)
            result["ok"] = False
        return result

    runner.snapshot = snapshot_with_probe
    runner.run_one = checked_run_one
    runner.CONTROL_TICKS = 3600
    return runner.main(["settings", "--only", "drill-fluid-inputs", "--modset", "base", "--modset", "sa", "--jobs", "2"] + argv)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
