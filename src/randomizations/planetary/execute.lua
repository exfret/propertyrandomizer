-- Planetary randomization stages (settings propertyrandomizer-planetary-oceans, -resources, -lightning, -freezing, -locks, -rewards and -connections)
-- They run before the rest of randomization, so everything after them, including the mechanic context check, treats the changed world as the starting point.
-- Ocean swaps (oceans.lua) come with the scaffolding recipes each planet needs (scaffolds.lua); resource swaps (resources.lua) come with edits to the recipes and mining-triggered technologies belonging to that planet, then the extra resource patches each planet still needs.
-- Lightning (lightning.lua) moves to another planet with what builds lightning attractors; a planet that needed its lightning keeps it as well.
-- Freezing (freezing.lua) moves to another planet with the technologies for heating; a planet that needed to stay frozen does.
-- Planet locks (locks.lua) move which planets accept recipes and entities with surface conditions; a lock breaking something its old planet must keep accepts that planet again too.
-- Planet rewards (rewards.lua) move what a planet gives you to build elsewhere (its planet-locked buildings) with the technology that gives it: the locks go through the lock stage, whose repairs cover them, and the technology's research trigger, science pack and discovery prerequisite follow.
-- All are checked against the game before them with the logic graph (check.lua).
-- None ever stops the game from loading: anything that goes wrong (including errors, for mod compatibility) undoes that stage instead.
-- Ocean swaps that fail their check are first rolled again with a new assignment a few times (OCEAN_TRIES).

-- Whether the rest of randomization keeps the recipe goals that moved with planetary changes (protection.transported_recipe_contexts), like a moved lock's recipe staying automatable on its new planet
-- Without it, unified changed a moved lock's recipe freely (it isn't planet-locked when its lock has two planets), so attempts kept losing those goals and were retried; putting the lock back after the attempt didn't help, since the recipe was broken on its old planet too
-- It used to make attempts fail on a moved item's recycling recipe becoming unreachable (like electromagnetic-plant-recycling): promised only on its new planet, the recipe gave up its earliest context, so its item's early pebbles broke and the recycling recipe was left reachable nowhere at its ranks
-- On since 2026-10-01, once such a recipe kept its earliest context too (state.required_contexts in src/randomizations/unified/skeleton/promotion.lua): 12 of 12 unified-suite runs passed on their first attempt with no planetary losses
local PROTECT_TRANSPORTED = true

-- Whether discovery technologies follow the star map the connection graph draws, each planet taking the packs of the planets before it (discovery.lua, run in draw_map_first)
-- Every planet gets a home set of its own that way, which made the planetary stage 2.5-4 times slower on 2026-09-30; research home contexts (top.research_home_contexts in src/lib/sort/context-sort.lua) keep that cheap now, and the tiers tried in between misread the user (2026-10-09)
local DISCOVERY_FOLLOWS_MAP = true

local gutils = require("src/lib/graph/graph-utils")
local localised_text = require("src/localisation/localised-text")
local lutils = require("src/logic/logic-utils")
local top = require("src/lib/sort/context-sort")
local staged = require("src/lib/sort/staged-sort")
local item_craft = require("src/logic/builders/item-craft")
local unlock_contraction = require("src/logic/analysis/unlock-contraction")
local planetary_check = require("src/randomizations/planetary/check")
local protection = require("src/randomizations/unified/skeleton/protection")
local oceans = require("src/randomizations/planetary/oceans")
local resources = require("src/randomizations/planetary/resources")
local resource_repairs = require("src/randomizations/planetary/resource-repairs")
local scaffolds = require("src/randomizations/planetary/scaffolds")
local locks = require("src/randomizations/planetary/locks")
local lightning = require("src/randomizations/planetary/lightning")
local freezing = require("src/randomizations/planetary/freezing")
local connections = require("src/randomizations/planetary/connections")
local discovery = require("src/randomizations/planetary/discovery")
local rewards = require("src/randomizations/planetary/rewards")
local lock_repairs = require("src/randomizations/planetary/lock-repairs")
local enemies = require("src/randomizations/planetary/enemies")
-- The check's rule 1 skips recipes a reward retired (rewards.bundle_of_retired)
planetary_check.is_retired = function(recipe_name)
    return rewards.bundle_of_retired(recipe_name) ~= nil
end

local planetary = {}

local function sorted_keys(tbl)
    local keys = {}
    for key, _ in pairs(tbl) do
        table.insert(keys, key)
    end
    table.sort(keys)
    return keys
end

-- what is the stage's name, like "ocean swaps"
local function warn(what, message, localised)
    log("Planetary " .. what .. ": " .. message)
    table.insert(randomization_info.warnings, {"propertyrandomizer-warning.planetary", {"propertyrandomizer-stage." .. what}, localised})
end

-- Each stage returns nil if it worked, or else why it has to be undone
-- state holds what the stages share: the sort of the game before them (before), the scaffold variants that count as their originals, and the sort of the latest result (after, nil while the latest changes are unchecked)
-- Sorts are what planetary changes cost, so stages first run without checking their own result (state.careful false): each stage's first sort also checks every earlier stage, and one sort at the end checks the last
-- Only if that fails does everything run again carefully, each stage checking itself and being undone on its own

-- A planet's name for the randomizer panel, after its icon: its new name if it got one (src/randomizations/planetary/planet-names.lua), or else its prototype name
local function planet_label(planet_name)
    local planet = data.raw.planet[planet_name]
    local name = planet_name
    if planet ~= nil and type(planet.localised_name) == "string" then
        name = planet.localised_name
    end
    return "[img=space-location." .. planet_name .. "] " .. name
end

-- Planets for a warning, each after its icon: the log's text, and the randomizer panel's LocalisedString (localised_text.join keeps a long list within the parameter limit)
local function planet_list(planet_names)
    local labels = {}
    local localised_labels = {}
    for _, planet_name in pairs(planet_names) do
        table.insert(labels, planet_label(planet_name))
        local planet = data.raw.planet[planet_name]
        table.insert(localised_labels, {
            "",
            "[img=space-location." .. planet_name .. "] ",
            planet ~= nil and planet.localised_name or {
                "space-location-name." .. planet_name,
            },
        })
    end
    return table.concat(labels, ", "), localised_text.join(localised_labels, ", ")
end

local function run_oceans(logic, state, old_raw)
    planetary_check.moved_features["oceans"] = true
    local assignment, clone_to_slot = oceans.execute("random", "planetary-oceans")
    local variants_of, after, past_limit = scaffolds.execute(assignment, oceans, logic, state.before, state.careful)
    -- Planets that would need a conversion past scaffolds.MAX_CONVERSIONS get their own oceans back (user, 2026-10-01: one conversion is the worst that should happen), and the swap is made again from the game before it
    -- Each round gives at least one more planet its own ocean back, so this ends
    local put_back = {}
    while past_limit ~= nil and #past_limit > 0 do
        assignment = table.deepcopy(assignment)
        for _, planet_name in pairs(past_limit) do
            assignment[planet_name] = planet_name
            table.insert(put_back, planet_name)
        end
        scaffolds.forget()
        data.raw = table.deepcopy(old_raw)
        log("Planetary oceans (planet <-- family), with " .. table.concat(put_back, ", ") .. " given their own oceans back: " .. serpent.line(assignment))
        clone_to_slot = oceans.apply(assignment)
        variants_of, after, past_limit = scaffolds.execute(assignment, oceans, logic, state.before, state.careful)
    end
    if #put_back > 0 then
        local labels, localised_labels = planet_list(put_back)
        warn("ocean swaps", "left " .. labels .. " their own oceans, since each would have needed a recipe making its old ocean's fluid from its new one, and a game gets " .. scaffolds.MAX_CONVERSIONS .. " at most.", localised_text.get("propertyrandomizer-warning.ocean-conversion-limit", localised_labels, scaffolds.MAX_CONVERSIONS))
    end
    -- Tile collision staying exactly as it was is part of how the swap works, so a difference means something unexpected happened
    local tile_problems, tile_messages = planetary_check.tiles_unchanged(old_raw, clone_to_slot)
    if #tile_problems > 0 then
        return localised_text.reason("tile-collision", "tile collision changed (" .. table.concat(tile_problems, "; ") .. ")", localised_text.join(tile_messages, "; "))
    end
    state.variants_of = variants_of
    if not state.careful then
        state.after = nil
        return nil
    end
    state.after = after or planetary_check.sort(logic)
    if not planetary_check.required(state.before, state.after, state.variants_of) then
        return localised_text.reason("planet-lost", "a planet lost something it must keep (see PLANETCHECK in the log)")
    end
    return nil
end

-- Whether the starting planet's copies give their biters to random planets too (enemies.move_biters)
-- Capturing a spawner (a mechanic) is then only kept on the starting planet, which keeps its own (user, 2026-10-01; the capture-spawner node's planetary_feature "biters" in src/logic/builders/abstract.lua)
local MOVE_BITERS = true

-- Moves demolisher territories (enemies.lua), and with MOVE_BITERS the starting planet's enemies off its copies, each as its own stage with its own feature (planetary_check.moved_features)
-- Nothing models demolishers as hazards, so a careful run's check only confirms nothing else broke
local function run_enemy_stage(feature, move)
    return function(logic, state)
        planetary_check.moved_features[feature] = true
        move()
        if not state.careful then
            state.after = nil
            return nil
        end
        state.after = planetary_check.sort(logic)
        if not planetary_check.required(state.before, state.after, state.variants_of) then
            return localised_text.reason("planet-lost", "a planet lost something it must keep (see PLANETCHECK in the log)")
        end
        return nil
    end
end
local run_demolishers = run_enemy_stage("demolishers", function()
    enemies.move_demolishers("planetary-demolishers")
end)
local run_biters = run_enemy_stage("biters", function()
    enemies.move_biters("planetary-biters")
end)

local function log_edits(edits, trigger_edits, variants)
    variants = variants or {}
    log("Planetary resources: " .. #edits .. " recipes edited, " .. #variants .. " planet variants and " .. #trigger_edits .. " technology triggers edited to follow the swap")
    for _, edit in pairs(edits) do
        log("Planetary resource edit: " .. resources.describe_edit(edit))
    end
    for _, plan in pairs(variants) do
        log("Planetary resource variant: " .. resources.describe_variant(plan))
    end
    for _, edit in pairs(trigger_edits) do
        log("Planetary resource trigger edit: " .. resources.describe_trigger_edit(edit))
    end
end

-- Swaps resources, and has the recipes and mining-triggered technologies belonging to one planet follow its swap (recipes a planet shares with its copies through planet variants)
-- The variants count as their originals for the checks (state.variants_of)
-- Returns the slots, assignment and lost resources (resources.execute), then the recipe edits, the trigger edits and the variant plans, then the slot each resource came from
local function swap_resources(state)
    planetary_check.moved_features["resources"] = true
    local slots, assignment, lost, origins = resources.execute("planetary-resources")

    -- Recipes belonging to one planet follow that planet's swap, including the ocean stage's planet variants
    local planet_recipes = {}
    for _, candidate in pairs(scaffolds.kept) do
        planet_recipes[candidate.planet] = planet_recipes[candidate.planet] or {}
        planet_recipes[candidate.planet][candidate.recipe_name] = true
    end
    local substitutions, alternates = resources.substitutions(slots, assignment, lost)
    local edits, variants = resources.edits(substitutions, state.before, planet_recipes, alternates)
    for _, edit in pairs(edits) do
        resources.add_edit(edit)
    end
    state.variants_of = state.variants_of or {}
    for _, plan in pairs(variants) do
        resources.add_variant(plan)
        state.variants_of[plan.recipe_name] = state.variants_of[plan.recipe_name] or {}
        table.insert(state.variants_of[plan.recipe_name], plan.variant.name)
    end
    if #variants > 0 then
        locks.realize()
    end
    -- So do technologies belonging to one planet that are researched by mining a resource it lost
    local trigger_edits = resources.trigger_edits(resources.replacements(slots, assignment, lost), state.before)
    for _, edit in pairs(trigger_edits) do
        resources.add_trigger_edit(edit)
    end
    return slots, assignment, lost, edits, trigger_edits, variants, origins
end

-- The variants replace their originals on their planets (user, 2026-09-30), once the extra patches, edits and variants are final: each original stops accepting its variants' planets (resources.exclude_originals), except where a planet still needs it
-- A planet can need its original where its variant's new ingredient is harder to get from its own resources than the original's was, like uranium ore, which is mined with sulfuric acid (base/prototypes/entity/resources.lua).
-- So the goals that fail without the originals get them back through gates in a staged sort, one per original and planet, like the lock stage's "widen", and only the gates on their witnesses open.
-- Goals that fail even with every original back aren't the exclusions' doing, so they don't count (user, 2026-10-13: this used to give every original back on every planet over any such failure, like a planet whose own recipe edits failed, which left the variants pointless)
-- Returns { excluded = the originals still excluded (resources.exclude_originals' entries, planet_rooms narrowed to those still excluded), num_back = how many came back on a planet, initial = each original and planet it tried, as { recipe_name, room_key }, after = the sort of the game it ends with when its last change came before it, else nil }
local function exclude_originals(logic, state, variants)
    local excluded = resources.exclude_originals(variants)
    local initial = {}
    for _, entry in pairs(excluded) do
        for _, room_key in pairs(sorted_keys(entry.planet_rooms)) do
            table.insert(initial, {
                recipe_name = entry.recipe_name,
                room_key = room_key,
            })
        end
    end
    if #excluded == 0 then
        return {
            excluded = {},
            num_back = 0,
            initial = initial,
        }
    end
    locks.realize()
    local after = planetary_check.sort(logic)
    local failures = planetary_check.required_failures(state.before, after, state.variants_of)
    if #failures == 0 then
        return {
            excluded = excluded,
            num_back = 0,
            initial = initial,
            after = after,
        }
    end
    local add = {}
    local include_of_gate = {}
    for _, entry in pairs(excluded) do
        local stop = gutils.key("recipe-surface-condition", entry.recipe_name)
        for _, room_key in pairs(sorted_keys(entry.planet_rooms)) do
            local start = gutils.key("room", room_key)
            table.insert(add, {
                start = start,
                stop = stop,
                stage = "include",
            })
            include_of_gate[start .. " --> " .. stop] = {
                entry = entry,
                room_key = room_key,
            }
        end
    end
    local staged_sort = staged.sort({
        graph = after.graph,
        stages = {
            "include",
        },
        add = add,
        extra = {
            complex_contexts = true,
            home_contexts = true,
            home_sets = planetary_check.home_sets,
        },
    })
    planetary_check.num_sorts = planetary_check.num_sorts + 1
    local with_all = {
        graph = staged_sort.graph,
        sort_info = staged_sort.sort_info,
    }
    local caused = planetary_check.caused_failures(failures, planetary_check.required_failures(state.before, with_all, state.variants_of))
    if #caused == 0 then
        return {
            excluded = excluded,
            num_back = 0,
            initial = initial,
            after = after,
        }
    end
    local num_back = 0
    for _, gate in pairs(staged_sort.gates_on_witness(planetary_check.goal_inds(caused, with_all))) do
        local include = gate.kind == "add" and include_of_gate[gate.start .. " --> " .. gate.stop] or nil
        if include ~= nil and include.entry.planet_rooms[include.room_key] ~= nil then
            include.entry.planet_rooms[include.room_key] = nil
            local lock = locks.fixed["recipe/" .. include.entry.recipe_name]
            if lock ~= nil then
                lock.rooms[include.room_key] = true
            end
            num_back = num_back + 1
        end
    end
    local still = {}
    for _, entry in pairs(excluded) do
        if next(entry.planet_rooms) == nil then
            resources.include_originals({
                entry,
            })
        else
            table.insert(still, entry)
        end
    end
    locks.realize()
    return {
        excluded = still,
        num_back = num_back,
        initial = initial,
    }
end

-- Makes excluded originals makeable again on the given rooms (room key --> true, or nil for every room)
-- Returns the entries still excluded somewhere; locks.realize must run after
local function include_on_rooms(excluded, rooms)
    local still = {}
    for _, entry in pairs(excluded) do
        for _, room_key in pairs(sorted_keys(entry.planet_rooms)) do
            if rooms == nil or rooms[room_key] ~= nil then
                entry.planet_rooms[room_key] = nil
                local lock = locks.fixed["recipe/" .. entry.recipe_name]
                if lock ~= nil then
                    lock.rooms[room_key] = true
                end
            end
        end
        if next(entry.planet_rooms) == nil then
            resources.include_originals({
                entry,
            })
        else
            table.insert(still, entry)
        end
    end
    return still
end

-- The variants replace their originals (exclude_originals), once the extra patches, edits and variants are final
-- With careful, the planets where that still breaks something get all their originals back, a round of failing planets at a time (a per-planet fallback, user 2026-10-13), and when what fails isn't on a planet with an original left out, every original comes back (the last resort); state.after is then the sort of the game it ends with (current: a sort of the game before the exclusions, or nil)
-- Every original still makeable on a planet beside its variant there is warned about in the randomizer panel (user, 2026-10-13: fallbacks are always warnings)
-- Returns the originals still excluded, how many came back on a planet where a goal needed them, and why the stage fails if something still fails with every original back (else nil)
local function replace_originals(logic, state, variants, current)
    local result = exclude_originals(logic, state, variants)
    local excluded = result.excluded
    local reason
    if state.careful then
        state.after = result.after or (#result.initial == 0 and current) or planetary_check.sort(logic)
        local failures = planetary_check.required_failures(state.before, state.after, state.variants_of)
        while #failures > 0 and #excluded > 0 do
            local failing = resources.failing_planets(failures, {})
            local rooms = {}
            for planet_name, _ in pairs(failing) do
                rooms[gutils.key("planet", planet_name)] = true
            end
            local is_on_failing = false
            for _, entry in pairs(excluded) do
                for room_key, _ in pairs(entry.planet_rooms) do
                    if rooms[room_key] ~= nil then
                        is_on_failing = true
                    end
                end
            end
            if is_on_failing then
                log("Planetary resources: the originals stay makeable beside their variants on the planets still failing: " .. table.concat(sorted_keys(failing), ", "))
            else
                rooms = nil
                log("Planetary resources: what still fails isn't on a planet with an original left out, so every original stays makeable beside its variants")
            end
            excluded = include_on_rooms(excluded, rooms)
            locks.realize()
            state.after = planetary_check.sort(logic)
            failures = planetary_check.required_failures(state.before, state.after, state.variants_of)
        end
        if #failures > 0 then
            reason = localised_text.reason("planet-lost", "a planet lost something it must keep even with every original back (see PLANETCHECK in the log)")
        end
    else
        state.after = nil
    end
    local still = {}
    for _, entry in pairs(excluded) do
        for room_key, _ in pairs(entry.planet_rooms) do
            still[entry.recipe_name .. " @ " .. room_key] = true
        end
    end
    local kept_on = {}
    local num_kept = 0
    for _, tried in pairs(result.initial) do
        if still[tried.recipe_name .. " @ " .. tried.room_key] == nil then
            num_kept = num_kept + 1
            kept_on[gutils.deconstruct(tried.room_key).name] = true
        end
    end
    if num_kept > 0 then
        local labels, localised_labels = planet_list(sorted_keys(kept_on))
        warn("resource swaps", "kept " .. num_kept .. " original recipes makeable on " .. labels .. " beside those planets' own versions, since the planets still needed them.", localised_text.get("propertyrandomizer-warning.resource-originals-kept", num_kept, localised_labels))
    end
    -- Originals left on no planet are retired, their versions making them on every planet they worked on
    local retired = resources.retire_originals(excluded)
    if #retired > 0 then
        log("Planetary resources: " .. #retired .. " originals retired, since every planet they worked on has its own version now: " .. table.concat(retired, ", "))
    end
    return excluded, result.num_back, reason
end

-- Takes planet variants back out of the game, and out of state.variants_of
local function remove_variants(state, plans)
    for _, plan in pairs(plans) do
        resources.remove_variant(plan)
        local names = state.variants_of[plan.recipe_name] or {}
        for i = #names, 1, -1 do
            if names[i] == plan.variant.name then
                table.remove(names, i)
            end
        end
    end
    if #plans > 0 then
        locks.realize()
    end
end

-- After a resource swap failed even with every extra patch (failures, from check.required_failures), the planets those failures are on (resources.failing_planets) get their original recipes and technology triggers back, without planet variants, while the other planets keep theirs
-- That repeats while failures are on planets with changes left; failures on none of them take every planet's changes (the last resort)
-- Either is a fallback, so the randomizer panel warns about the planets (user, 2026-10-13)
-- The trigger edits are made again from replacements (resources.replacements' table), since one edit can serve several planets
-- Leaves state.after the sort of the game it ends with, and returns the edits, trigger edits and variants still in it, and the planets it undid (planet name --> true)
local function undo_failing_planets(logic, state, failures, replacements, edits, trigger_edits, variants)
    local undone = {}
    local is_first = true
    local is_every_planet = false
    while #failures > 0 do
        local changed = resources.changed_planets(edits, trigger_edits, variants)
        local planets = {}
        for planet_name, _ in pairs(resources.failing_planets(failures, edits)) do
            if changed[planet_name] ~= nil then
                planets[planet_name] = true
            end
        end
        if next(planets) ~= nil then
            log("Planetary resources: " .. (is_first and "every extra patch still wasn't enough" or "still failing") .. ", so these planets get their original recipes and technology triggers back, without planet variants: " .. table.concat(sorted_keys(planets), ", "))
        elseif next(changed) ~= nil then
            planets = changed
            is_every_planet = true
            log("Planetary resources: what still fails isn't on a planet with changes left, so every planet gets its original recipes and technology triggers back, without planet variants")
        else
            break
        end
        is_first = false
        for planet_name, _ in pairs(planets) do
            undone[planet_name] = true
        end
        local undone_edits
        undone_edits, edits = resources.split_by_planet(edits, undone)
        for _, edit in pairs(undone_edits) do
            resources.remove_edit(edit)
        end
        local undone_variants
        undone_variants, variants = resources.split_by_planet(variants, undone)
        remove_variants(state, undone_variants)
        for _, edit in pairs(trigger_edits) do
            resources.remove_trigger_edit(edit)
        end
        trigger_edits = resources.trigger_edits(resources.replacements_without(replacements, undone), state.before)
        for _, edit in pairs(trigger_edits) do
            resources.add_trigger_edit(edit)
        end
        state.after = planetary_check.sort(logic)
        failures = planetary_check.required_failures(state.before, state.after, state.variants_of)
    end
    if is_every_planet then
        warn("resource swaps", "gave every planet its original recipes and research triggers back instead of its own versions, since what still failed wasn't on a planet with changes left.", localised_text.get("propertyrandomizer-warning.resource-all-undone"))
    elseif next(undone) ~= nil then
        local labels, localised_labels = planet_list(sorted_keys(undone))
        warn("resource swaps", "gave " .. labels .. " their original recipes and research triggers back instead of their own versions, since those still couldn't be made there with every extra patch.", localised_text.get("propertyrandomizer-warning.resource-planets-undone", localised_labels))
    end
    return edits, trigger_edits, variants, undone
end

-- The resources the swap gave each of the given planets (planet name --> true) that the planet didn't have before, as planet name --> sorted resource names
local function new_resources(slots, assignment, planets)
    local own = {}
    for _, slot in pairs(slots) do
        own[slot.planet_name] = own[slot.planet_name] or {}
        own[slot.planet_name][slot.resource_name] = true
    end
    local new = {}
    for i, slot in pairs(slots) do
        local resource_name = assignment[i]
        if planets[slot.planet_name] ~= nil and own[slot.planet_name][resource_name] == nil then
            new[slot.planet_name] = new[slot.planet_name] or {}
            new[slot.planet_name][resource_name] = true
        end
    end
    local lists = {}
    for planet_name, resource_names in pairs(new) do
        lists[planet_name] = sorted_keys(resource_names)
    end
    return lists
end

-- Room keys' names in braces, for the log
local function room_names(rooms)
    local names = {}
    for _, room_key in pairs(sorted_keys(rooms)) do
        table.insert(names, gutils.deconstruct(room_key).name)
    end
    return "{" .. table.concat(names, ", ") .. "}"
end

-- Takes the drills whose moves go back (back: move id --> why) back to where they were, with what made them local where they went; the randomizer panel warns about them, since it's a fallback
-- Returns the moves kept
local function take_back_drills(moves, back, state)
    local kept = {}
    local ids = {}
    for _, move in pairs(moves) do
        if back[move.id] ~= nil then
            lock_repairs.undo_drill_local(move, state)
            lock_repairs.undo_retrigger(move)
            planetary_check.transport[gutils.key("recipe", move.recipe_name)] = nil
            table.insert(ids, move.id)
            log("Planetary resources: " .. move.recipe_name .. " stays on " .. room_names(move.old) .. " instead of following its " .. move.category .. " ore to " .. room_names(move.rooms) .. ", since " .. back[move.id])
        else
            table.insert(kept, move)
        end
    end
    if #ids > 0 then
        locks.revert(ids)
        warn("resource swaps", "kept " .. #ids .. " drills on their old planets instead of moving them with their ore, since they couldn't be made where it went or their old planet still needed them.", localised_text.get("propertyrandomizer-warning.drills-stayed", #ids))
    end
    return kept
end

-- Drills follow their ores (user, 2026-10-13: "if there's an ore on a planet and a drill you unlock just to mine that ore, package them and move them together"): the drills only planet-locked recipes make for a mining category (lock_repairs.ore_drills, like the big mining drill for tungsten ore) go where the swap put the ores from their planets, and leave the planets those ores left (lock_repairs.drill_moves, with origins from resources.execute)
-- On its new planet a drill's own recipe is made from that planet's own resources, crafted in a machine it has, with research doable there (lock_repairs.make_drills_local), since the big mining drill is crafted in a foundry from tungsten carbide
-- What a planet makes is judged with every extra patch the swap could need (repairs) and the drills already moved: where they went nothing makes them yet and where they left nothing has them, so no stand-in leans on a drill; the patches their stand-ins need are chosen with the rest afterwards
-- Their goals go with them (check.transport); a drill that can't be made where it went goes back (take_back_drills)
-- Returns the moves kept
local function move_drills(logic, state, slots, assignment, origins, repairs)
    local moves = {}
    for _, move in pairs(lock_repairs.drill_moves(lock_repairs.ore_drills(), slots, assignment, origins)) do
        move.id = locks.move_to("recipe", move.recipe_name, move.rooms, move.map)
        if move.id ~= nil then
            table.insert(moves, move)
        end
    end
    if #moves == 0 then
        return {}
    end
    locks.realize()
    for _, repair in pairs(repairs) do
        resources.add_repair(repair)
    end
    local sort = planetary_check.sort(logic)
    -- Research a drill's old planet did by crafting it gets a trigger that planet meets itself (user, 2026-10-13: re-trigger it), and the planets are judged again with it: a far planet's route can need that research (Tungsten steel, before metallurgic science)
    local back = {}
    for _, move in pairs(lock_repairs.retrigger_drill_research(sort, state.before, moves)) do
        back[move.id] = "its old planet's research can't do without it: " .. move.why
    end
    local num_retriggered = 0
    for _, move in pairs(moves) do
        num_retriggered = num_retriggered + #move.retriggered
    end
    if num_retriggered > 0 then
        sort = planetary_check.sort(logic)
    end
    for _, move in pairs(lock_repairs.make_drills_local(sort, moves, state)) do
        back[move.id] = back[move.id] or ("it can't be made on " .. move.why)
    end
    for _, repair in pairs(repairs) do
        resources.remove_repair(repair)
    end
    moves = take_back_drills(moves, back, state)
    for _, move in pairs(moves) do
        if next(move.map) ~= nil then
            planetary_check.transport[gutils.key("recipe", move.recipe_name)] = {
                map = table.deepcopy(move.map),
                keep_isolatability = true,
            }
        end
        local notes = {}
        for _, repair in pairs(move.repairs) do
            table.insert(notes, (repair.variant_name or (repair.recipe_name .. " in place")) .. " on " .. gutils.deconstruct(repair.room_key).name .. (#repair.notes > 0 and (": " .. table.concat(repair.notes, ", ")) or ""))
        end
        for _, change in pairs(move.retriggered) do
            table.insert(notes, change.tech_name .. " researched by " .. rewards.helpers.trigger_text(change.new_trigger) .. " on " .. gutils.deconstruct(change.room_key).name .. " instead of " .. rewards.helpers.trigger_text(change.old_trigger))
        end
        log("Planetary resources: " .. move.recipe_name .. " follows its " .. move.category .. " ore: " .. room_names(move.old) .. " --> " .. room_names(move.rooms) .. (#notes > 0 and (" (" .. table.concat(notes, "; ") .. ")") or ""))
    end
    locks.realize()
    return moves
end

local function run_resources(logic, state)
    local slots, assignment, lost, edits, trigger_edits, variants, origins = swap_resources(state)

    -- Every extra patch that could help (each resource a planet lost), then only those the witnesses (earliest-provider paths) of what broke can't do without
    -- A patch is a planet's map placing the resource, which the logic has as an edge from the planet's autoplace node to the resource's entity (src/logic/builders/concrete.lua); those edges go behind a gate in a staged sort (src/lib/sort/staged-sort.lua) of the game without patches, so a witness goes through a patch only where the recipe edits, planet variants and new resources can't do it
    -- (A plain sort of the game with every patch kept whatever patch its witnesses happened to use, even where a variant did the same)
    local repairs = {}
    for _, planet_name in pairs(sorted_keys(lost)) do
        for _, resource_name in pairs(sorted_keys(lost[planet_name])) do
            local repair = resources.repair(planet_name, resource_name)
            if repair ~= nil then
                table.insert(repairs, repair)
            end
        end
    end
    -- Drills unlocked just to mine an ore go where the ore went (move_drills)
    local drill_moves = move_drills(logic, state, slots, assignment, origins, repairs)

    -- What the swap still breaks without any extra patches
    local without = planetary_check.sort(logic)
    local failures = planetary_check.required_failures(state.before, without, state.variants_of)
    if #failures == 0 then
        local excluded, num_back, reason = replace_originals(logic, state, variants, without)
        log_edits(edits, trigger_edits, variants)
        log("Planetary resources: " .. #excluded .. " originals replaced by their variants, " .. num_back .. " kept beside them where a planet still needs them; no extra patches needed")
        return reason
    end
    for _, failure in pairs(failures) do
        log("Planetary resources: without extra patches, failing " .. failure.text)
    end

    local kept = resource_repairs.select(logic, state, repairs, without)
    -- Versions of drills that planets got for ores they couldn't mine themselves (lock_repairs.drill_versions)
    local drills = {}
    if state.careful then
        state.after = planetary_check.sort(logic)
        if not planetary_check.required(state.before, state.after, state.variants_of, true) then
            -- The witnesses missed something, so try every extra patch
            for _, repair in pairs(repairs) do
                resources.add_repair(repair)
            end
            kept = repairs
            state.after = planetary_check.sort(logic)
            failures = planetary_check.required_failures(state.before, state.after, state.variants_of)
            if #failures > 0 then
                for _, failure in pairs(failures) do
                    log("Planetary resources: with every extra patch, failing " .. failure.text)
                end
                -- A moved drill that still fails its own goals where it went, or whose old planet fails without it, goes back first
                local back = {}
                for _, failure in pairs(failures) do
                    local room = failure.context ~= nil and top.context_room(failure.context) or nil
                    for _, move in pairs(drill_moves) do
                        if failure.keys[1] == gutils.key("recipe", move.recipe_name) then
                            back[move.id] = back[move.id] or ("it still fails there with every extra patch: " .. failure.text)
                        elseif room ~= nil and move.old[room] ~= nil and move.rooms[room] == nil then
                            back[move.id] = back[move.id] or ("its old planet fails without it, with every extra patch: " .. failure.text)
                        end
                    end
                end
                if next(back) ~= nil then
                    drill_moves = take_back_drills(drill_moves, back, state)
                    state.after = planetary_check.sort(logic)
                    failures = planetary_check.required_failures(state.before, state.after, state.variants_of)
                end
            end
            if #failures > 0 then
                -- A failing planet that can't mine an ore the swap gave it with what it builds itself gets its own version of a drill that mines it, made in a machine it has (user, 2026-10-13)
                drills = lock_repairs.drill_versions(state.after, new_resources(slots, assignment, resources.failing_planets(failures, edits)), state)
                if #drills > 0 then
                    state.after = planetary_check.sort(logic)
                    failures = planetary_check.required_failures(state.before, state.after, state.variants_of)
                end
            end
            if #failures > 0 then
                -- The edits themselves may be what's in the way, so the planets still failing get their original recipes and technology triggers back (user, 2026-10-08: taking every planet's edits back over one planet's failures left the user's seed 16 extra patches)
                local undone
                edits, trigger_edits, variants, undone = undo_failing_planets(logic, state, failures, resources.replacements(slots, assignment, lost), edits, trigger_edits, variants)
                if not planetary_check.required(state.before, state.after, state.variants_of) then
                    return localised_text.reason("planet-lost-patches", "a planet lost something it must keep even with extra patches (see PLANETCHECK in the log)")
                end
                -- Nothing needs the drill versions of planets whose changes were undone
                local unused
                unused, drills = resources.split_by_planet(drills, undone)
                if #unused > 0 then
                    lock_repairs.remove_local_versions(unused, state)
                    locks.realize()
                end
            end
        end
        -- The fallback changed recipes or triggers and temporarily restored every candidate.
        -- Choose witnesses again in that final world instead of retaining the whole diagnostic set.
        if kept == repairs then
            for _, repair in pairs(repairs) do
                resources.remove_repair(repair)
            end
            local final_without = planetary_check.sort(logic)
            kept = resource_repairs.select(logic, state, repairs, final_without)
            log("Planetary resources: reselected " .. #kept .. " of " .. #repairs .. " extra patches after fallback")
            state.after = planetary_check.sort(logic)
            if not planetary_check.required(state.before, state.after, state.variants_of) then
                return localised_text.reason("planet-lost-patches", "a planet lost something it must keep after selecting its extra patches (see PLANETCHECK in the log)")
            end
        end
    end

    local excluded, num_back, reason = replace_originals(logic, state, variants, state.careful and state.after or nil)
    log_edits(edits, trigger_edits, variants)
    if #variants > 0 then
        local num_planets = 0
        for _, entry in pairs(excluded) do
            for _, _ in pairs(entry.planet_rooms) do
                num_planets = num_planets + 1
            end
        end
        log("Planetary resources: " .. #excluded .. " originals replaced by their variants on " .. num_planets .. " planets, " .. num_back .. " kept beside them where a planet still needs them")
    end
    for _, move in pairs(drill_moves) do
        log("Planetary resources: " .. move.recipe_name .. " moved with its ore: " .. room_names(move.old) .. " --> " .. room_names(move.rooms))
    end
    for _, drill in pairs(drills) do
        log("Planetary resources: drill version " .. drill.variant_name .. " on " .. drill.planet_name .. " for " .. drill.ore_name)
    end
    log("Planetary resources: " .. #kept .. " of " .. #repairs .. " possible extra patches needed")
    for _, repair in pairs(kept) do
        log("Planetary resources: extra " .. repair.resource_name .. " patches on " .. repair.planet_name)
    end
    return reason
end

-- Why a stage built on the current logic can't run, or nil: the old graph randomizations (config.graph: technology, recipe, recipe tech unlocks, item) reason with the old logic (lib/old-logic), which knows nothing of lightning safety, the heating bootstrap or moved planet locks, so they can't keep what these stages need
local function old_graph_problem()
    if next(config.graph or {}) ~= nil then
        return localised_text.reason("old-graph", "the old technology, recipe or item randomizations are on, and they can't keep what these changes need")
    end
    return nil
end

local function log_locks()
    log("Planet locks: " .. #sorted_keys(locks.moved) .. " moved")
    for _, id in pairs(sorted_keys(locks.moved)) do
        log("Planet lock: " .. locks.describe(id))
    end
    lock_repairs.log_counts()
end

-- Moves planet locks (locks.lua), whose recipes' goals follow them (check.transport), then fixes what they break, with a staged sort (src/lib/sort/staged-sort.lua) whose gates hold the possible repairs: every lock accepting its old planets again ("widen"), and every moved reward's technology asking for its old trigger again ("tie"; the technology-trigger node of src/logic/builders/concrete.lua makes that an added edge)
--   1. With every gate open, nothing a planet must keep is lost to the moves, so a moved recipe still failing its own goals can't be reached at all, or isn't automatable on its new planet even with imports: it keeps its old lock (a revert).
--   2. The sort prefers what the moves left and goes through a gate only where nothing else works, so the gates on the witnesses (earliest-provider paths) of what broke are the repairs really needed: a lock whose old planet needs it (for its science, planet-locked recipes that didn't move, or mechanics) accepts that planet again, and a reward's technology whose old planet needs it keeps its old ties (the reward is then shared); the other locks and technologies stay moved.
-- Planet variants the ocean stage made (scaffolds.lua) are for one planet on purpose, so they keep their locks
local function planet_variants(state)
    local variants = {}
    for _, variant_names in pairs(state.variants_of or {}) do
        for _, variant_name in pairs(variant_names) do
            variants[variant_name] = true
        end
    end
    return variants
end

-- Forgets the goal transport of a bundle rewards.revert_bundle put back (its locks' recipes and its variants' originals), so later checks use their original goals
local function forget_reward_transport(undo)
    for _, lock in pairs(undo.reverted) do
        if lock.kind == "recipe" then
            local recipe_key = gutils.key("recipe", lock.name)
            planetary_check.transport[recipe_key] = nil
        end
    end
    for recipe_name, _ in pairs(undo.bundle.variants) do
        local recipe_key = gutils.key("recipe", recipe_name)
        planetary_check.transport[recipe_key] = nil
    end
end

-- Rewards move first (their locks then count as moved on purpose, which the random lock moves skip), then the random lock moves
-- The optional logic sorts the game as the earlier stages left it, in which re-homing finds what each planet's science needs
local function move_locks(state, logic)
    planetary_check.moved_features["locks"] = true
    if config.planetary_rewards then
        state.variants_of = state.variants_of or {}
        -- Nothing later pays for what a machine's old planet loses, so the move re-homes its science into the machine arriving there (see science_needs and rehome_plan in rewards.lua)
        -- What a planet's science needs is found in the game as the earlier stages (resource and ocean swaps) left it, since those can change how a planet makes it
        local rehome = config.planetary_rewards_rehome and logic ~= nil
        rewards.execute("planetary-rewards", state.before, state.variants_of, {
            rehome = rehome,
            current = rehome and planetary_check.sort(logic) or nil,
        })
        rewards.log_moves()
    end
    if config.planetary_locks then
        locks.execute("planetary-locks", planet_variants(state))
    end
    -- A moved recipe must be makeable on its new planet from that planet's own resources (user, 2026-10-08), which lock_repairs.make_local gives it where it isn't
    for node_key, entry in pairs(locks.transport(true)) do
        planetary_check.transport[node_key] = entry
    end
    for node_key, entry in pairs(rewards.transport()) do
        planetary_check.transport[node_key] = entry
    end
end

local function run_locks(logic, state)
    move_locks(state, logic)

    local without = planetary_check.sort(logic)
    local failures = planetary_check.required_failures(state.before, without, state.variants_of)
    if #failures == 0 then
        if lock_repairs.follow_machines(state) > 0 then
            without = planetary_check.sort(logic)
        end
        log_locks()
        state.after = without
        return nil
    end
    log("Planet locks: " .. #failures .. " failures before repairs")
    local failure_texts = {}
    for _, failure in pairs(failures) do
        table.insert(failure_texts, failure.text)
    end
    table.sort(failure_texts)
    for i = 1, math.min(40, #failure_texts) do
        log("Planet locks: failing before repairs: " .. failure_texts[i])
    end
    -- Why the first few unreachable recipes can't be reached, moved recipes first: the unreachable prerequisites under them (debugging aid, like first pass's)
    local unreachable = {}
    for _, failure in pairs(failures) do
        if failure.context == nil then
            table.insert(unreachable, failure)
        end
    end
    table.sort(unreachable, function(a, b)
        local a_moved = locks.lock_of_recipe(a.keys[1]) ~= nil
        local b_moved = locks.lock_of_recipe(b.keys[1]) ~= nil
        if a_moved ~= b_moved then
            return a_moved
        end
        return a.text < b.text
    end)
    local num_explained = 0
    for _, failure in pairs(unreachable) do
        if num_explained < 6 then
            num_explained = num_explained + 1
            local reached = without.sort_info.node_to_context_inds
            local seen = {}
            local function explain(node_key, depth)
                if depth > 14 or seen[node_key] ~= nil then
                    return
                end
                seen[node_key] = true
                local node = without.graph.nodes[node_key]
                if node == nil or next(reached[node_key] or {}) ~= nil then
                    return
                end
                log("Planet locks: " .. string.rep("  ", depth) .. node_key .. " (" .. tostring(node.op) .. ") unreachable")
                for pre, _ in pairs(node.pre) do
                    local prekey = without.graph.edges[pre].start
                    if next(reached[prekey] or {}) == nil then
                        explain(prekey, depth + 1)
                        if node.op == "AND" then
                            break
                        end
                    end
                end
            end
            explain(failure.keys[1], 0)
        end
    end

    -- The gates: every lock accepting its old planets again, and every substituted research trigger asking for what it did as well
    local new_rooms = {}
    local add = {}
    for id, lock in pairs(locks.moved) do
        new_rooms[id] = lock.rooms
        for room_key, _ in pairs(lock.old) do
            if lock.rooms[room_key] == nil then
                table.insert(add, {
                    start = gutils.key("room", room_key),
                    stop = lock.node_key,
                    stage = "widen",
                })
            end
        end
    end
    local tie_of_edge = {}
    -- Recipes a tie unlocks again, which need their recipe-tech-unlock node for the tie to be one more way in (src/logic/analysis/unlock-contraction.lua)
    local tied_recipes = {}
    for _, edge in pairs(rewards.tie_edges()) do
        table.insert(add, {
            start = edge.start,
            stop = edge.stop,
            stage = "tie",
        })
        tie_of_edge[gutils.ekey(edge)] = edge
        if edge.recipe ~= nil then
            table.insert(tied_recipes, edge.recipe)
        end
    end
    local function sort_with_gates()
        local graph = without.graph
        for _, recipe_name in pairs(tied_recipes) do
            if graph.nodes[gutils.key("recipe-tech-unlock", recipe_name)] == nil then
                if graph == without.graph then
                    graph = table.deepcopy(without.graph)
                end
                unlock_contraction.expand(graph, recipe_name)
            end
        end
        for _, edge in pairs(add) do
            local source = gutils.deconstruct(edge.start)
            if source.type == "item-craft" and graph.nodes[edge.start] == nil then
                if graph == without.graph then
                    graph = table.deepcopy(without.graph)
                end
                item_craft.expand(graph, source.name)
            end
        end
        local sorted = staged.sort({
            graph = graph,
            stages = {
                "widen",
                "tie",
            },
            add = add,
            extra = {
                complex_contexts = true,
                home_contexts = true,
                home_sets = planetary_check.home_sets,
            },
        })
        planetary_check.num_sorts = planetary_check.num_sorts + 1
        return sorted, {
            graph = sorted.graph,
            sort_info = sorted.sort_info,
        }
    end
    local staged_sort, with_all = sort_with_gates()

    -- Moved recipes failing what they must keep on their new planets get versions those planets make themselves first (lock-repairs.lua), judged with every gate open, where each old planet still has what the moves took from it (like Fulgora its recycler); only what still fails then is repaired below
    if lock_repairs.make_local(with_all, failures, state) > 0 then
        without = planetary_check.sort(logic)
        failures = planetary_check.required_failures(state.before, without, state.variants_of)
        staged_sort, with_all = sort_with_gates()
    end

    -- 1. Moved recipes whose own goals still fail keep their old locks
    local to_revert = {}
    -- Rooms where something still fails with every gate open (a reward's original recipe that left for a variant has no gate, see below)
    local unfixed_rooms = {}
    for _, failure in pairs(planetary_check.required_failures(state.before, with_all, state.variants_of)) do
        local lock, id = locks.lock_of_recipe(failure.keys[1])
        if lock ~= nil then
            to_revert[id] = to_revert[id] or {}
            table.insert(to_revert[id], failure.text)
        else
            log("Planet locks: still failing with every lock widened: " .. failure.text)
            if failure.context ~= nil then
                unfixed_rooms[top.context_room(failure.context)] = true
            end
        end
    end
    for _, id in pairs(sorted_keys(to_revert)) do
        lock_repairs.undo(id, state)
    end
    local reverted = locks.revert(sorted_keys(to_revert))
    local reverted_recipes = {}
    for _, id in pairs(sorted_keys(reverted)) do
        table.sort(to_revert[id])
        log("Planet locks: " .. id .. " keeps its old lock, since its own goals fail on its new planets: " .. table.concat(to_revert[id], ", ", 1, math.min(4, #to_revert[id])))
        local recipe_key = gutils.key("recipe", reverted[id].name)
        planetary_check.transport[recipe_key] = nil
        reverted_recipes[recipe_key] = true
    end
    -- Moves taken back are fallbacks, so the randomizer panel warns about them (user, 2026-10-13)
    local num_reverted = #sorted_keys(reverted)
    if num_reverted > 0 then
        warn("planet locks", "kept " .. num_reverted .. " moved recipes and buildings on their old planets, since they still couldn't be made on their new ones.", localised_text.get("propertyrandomizer-warning.lock-moves-reverted", num_reverted))
    end
    for _, undo in pairs(rewards.sync()) do
        forget_reward_transport(undo)
    end

    -- 2. Keep only the repairs the witnesses of what broke go through (reverted recipes' own goals aside)
    local rest = {}
    for _, failure in pairs(failures) do
        if reverted_recipes[failure.keys[1]] == nil then
            table.insert(rest, failure)
        end
    end
    local used = {}
    -- Reward bundles the witnesses need back on their old planets (a member's lock accepting its old planet again, or its technology asking for its old ties): each goes back entirely (user, 2026-09-30: a revert rather than a share), with why, for the log
    local needed_bundles = {}
    -- One witness walk for all of them; the log doesn't say which goals needed each repair, since a walk per goal for that took minutes with thousands of failures (user, 2026-09-30: cut it)
    if #rest > 0 then
        for _, gate in pairs(staged_sort.gates_on_witness(planetary_check.goal_inds(rest, with_all))) do
            if gate.kind == "add" and gate.stage == "widen" then
                local lock, id = locks.lock_of_node(gate.stop)
                if lock ~= nil then
                    local _, bundle_id = rewards.bundle_of_lock(id)
                    if bundle_id ~= nil then
                        needed_bundles[bundle_id] = ""
                    else
                        used[id] = used[id] or {}
                        used[id][gutils.deconstruct(gate.start).name] = true
                    end
                end
            elseif gate.kind == "add" and gate.stage == "tie" then
                local edge = tie_of_edge[gutils.ekey(gate)]
                if edge ~= nil and rewards.moved[edge.bundle_id] ~= nil then
                    needed_bundles[edge.bundle_id] = ""
                end
            end
        end
    end
    -- A reward whose recipes got variants has no gate for its old planet (its retired original has no edge of this graph to come back through): where that planet still fails something with every gate open, it goes back too
    for _, bundle_id in pairs(sorted_keys(rewards.moved)) do
        local bundle = rewards.moved[bundle_id]
        if needed_bundles[bundle_id] == nil and next(bundle.variants) ~= nil then
            for _, room_key in pairs(sorted_keys(bundle.planets)) do
                if unfixed_rooms[room_key] ~= nil then
                    needed_bundles[bundle_id] = " (something on " .. room_key .. " still fails with every lock widened)"
                end
            end
        end
    end
    for _, bundle_id in pairs(sorted_keys(needed_bundles)) do
        local bundle = rewards.moved[bundle_id]
        if bundle ~= nil then
            forget_reward_transport(rewards.revert_bundle(bundle_id))
            log("Planet reward: " .. bundle.source_tech .. " stays, since its old planet needs it" .. needed_bundles[bundle_id])
        end
    end
    for _, undo in pairs(rewards.sync()) do
        forget_reward_transport(undo)
    end
    local num_widened = 0
    for id, lock in pairs(locks.moved) do
        local rooms = {}
        for room_key, _ in pairs(new_rooms[id]) do
            rooms[room_key] = true
        end
        for room_key, _ in pairs(used[id] or {}) do
            rooms[room_key] = true
            log("Planet locks: " .. id .. " accepts " .. room_key .. " again")
        end
        if next(used[id] or {}) ~= nil then
            num_widened = num_widened + 1
        end
        lock.rooms = rooms
    end
    if num_widened > 0 then
        warn("planet locks", "let " .. num_widened .. " moved recipes and buildings work on their old planets again too, since those planets still needed them.", localised_text.get("propertyrandomizer-warning.lock-moves-widened", num_widened))
    end
    locks.realize()
    -- Now that the locks are final, moved machines take their ocean recipes along to their new planets
    lock_repairs.follow_machines(state)

    if not state.careful then
        log_locks()
        rewards.log_state()
        state.after = nil
        return nil
    end
    state.after = planetary_check.sort(logic)
    if not planetary_check.required(state.before, state.after, state.variants_of, true) then
        -- The witnesses missed something, so every reward goes back and every other lock accepts its old planets again
        for _, bundle_id in pairs(sorted_keys(rewards.moved)) do
            local bundle = rewards.moved[bundle_id]
            forget_reward_transport(rewards.revert_bundle(bundle_id))
            log("Planet reward: " .. bundle.source_tech .. " stays, since the witnesses missed something")
        end
        for _, lock in pairs(locks.moved) do
            for room_key, _ in pairs(lock.old) do
                lock.rooms[room_key] = true
            end
        end
        locks.realize()
        if next(locks.moved) ~= nil then
            warn("planet locks", "let every moved recipe and building work on its old planets again, since the check after the moves still failed.", localised_text.get("propertyrandomizer-warning.lock-moves-all-widened"))
        end
        state.after = planetary_check.sort(logic)
        if not planetary_check.required(state.before, state.after, state.variants_of) then
            return localised_text.reason("planet-lost-locks", "a planet lost something it must keep even with every lock accepting its old planets again (see PLANETCHECK in the log)")
        end
    end
    log_locks()
    rewards.log_state()
    return nil
end

-- Moves lightning (lightning.lua), its goals following it (and the attractor recipes' locks, which lightning.execute moved), without any repair
-- Returns the planets that gave their lightning away, old planet --> new planet (empty if none did)
local function move_lightning(state)
    local map = lightning.execute("planetary-lightning")
    if next(map) == nil then
        log("Planetary lightning: no planet gave its lightning away")
        return map
    end
    planetary_check.moved_features["lightning"] = true
    for node_key, entry in pairs(lightning.transport(state.before.graph, map)) do
        planetary_check.transport[node_key] = entry
    end
    for node_key, entry in pairs(locks.transport()) do
        planetary_check.transport[node_key] = entry
    end
    log("Planetary lightning: " .. lightning.describe())
    return map
end

-- Moves lightning with what builds lightning attractors (lightning.lua); lightning power's goals follow it (check.transport)
-- If a planet then loses something it must keep (like electricity from its own resources, which lightning was), each planet that gave lightning away keeps it as well (an addition)
local function run_lightning(logic, state)
    local map = move_lightning(state)
    if next(map) == nil then
        return nil
    end

    local after = planetary_check.sort(logic)
    local failures = planetary_check.required_failures(state.before, after, state.variants_of)
    if #failures == 0 then
        state.after = after
        return nil
    end
    local fails_where_it_was = false
    for _, failure in pairs(failures) do
        log("Planetary lightning: without keeping lightning where it was, failing " .. failure.text)
        if failure.context ~= nil and map[top.context_room(failure.context)] ~= nil then
            fails_where_it_was = true
        end
    end
    -- If only the new planets fail, they may just need attractors made where lightning was, so try that first; a planet that lost something itself needs its lightning back
    if not fails_where_it_was then
        lightning.widen_locks()
        log("Planetary lightning: what builds attractors is accepted where lightning was, as well")
        after = planetary_check.sort(logic)
        if planetary_check.required(state.before, after, state.variants_of) then
            state.after = after
            return nil
        end
    end
    lightning.keep_old()
    log("Planetary lightning: planets that gave their lightning away keep it as well")
    state.after = planetary_check.sort(logic)
    if not planetary_check.required(state.before, state.after, state.variants_of) then
        return localised_text.reason("planet-lost-lightning", "a planet lost something it must keep even with lightning staying where it was as well (see PLANETCHECK in the log)")
    end
    return nil
end

-- Draws a new graph of space connections (connections.lua); undone if a planet then lacks something it must keep, which the templates from the same orbits should keep from happening
local function run_connections(logic, state)
    log("Planetary connections: " .. connections.execute("planetary-connections"))
    if not state.careful then
        state.after = nil
        return nil
    end
    state.after = planetary_check.sort(logic)
    if not planetary_check.required(state.before, state.after, state.variants_of, false, "PLANETCHECK connections") then
        return localised_text.reason("planet-lost-connections", "a planet lost something it must keep with the new connections (see PLANETCHECK in the log)")
    end
    return nil
end

-- The recipe and technology nodes reachable in the current game, by a plain sort (no contexts)
local function reachable_nodes(logic)
    logic.build({
        home_sets = planetary_check.home_sets,
    })
    local sort_info = top.sort(logic.graph)
    local reachable = {}
    for node_key, contexts in pairs(sort_info.node_to_context_inds or {}) do
        local node = logic.graph.nodes[node_key]
        if next(contexts) ~= nil and node ~= nil and (node.type == "recipe" or node.type == "technology") then
            reachable[node_key] = true
        end
    end
    return reachable
end

-- Discovery technologies follow the star map the connection graph drew (discovery.lua), as part of drawing the map first (see draw_map_first)
-- The new order changes which planets come before which, so it isn't checked against what planets had before it (their home sets were the old order's); it's undone if it leaves anything out of reach, like a discovery that waits on itself through a planet before it whose packs need it
local function run_discovery(logic, state)
    local before = reachable_nodes(logic)
    -- reachable_nodes built the logic from the game before the change, which says what packs and technologies need
    log("Planetary discovery: " .. discovery.execute(logic.graph))
    local after = reachable_nodes(logic)
    local lost = {}
    for node_key, _ in pairs(before) do
        if after[node_key] == nil then
            table.insert(lost, node_key)
        end
    end
    table.sort(lost)
    if #lost > 0 then
        return localised_text.reason("discovery-cycle", "a discovery waited on itself, leaving " .. #lost .. " recipes and technologies out of reach (" .. table.concat(lost, ", ", 1, math.min(#lost, 10)) .. ")", #lost, table.concat(lost, ", ", 1, math.min(#lost, 10)))
    end
    state.after = nil
    return nil
end

-- Moves freezing (freezing.lua) without any repair; returns the planets that gave their freezing away (empty if none did)
local function move_freezing()
    local map = freezing.execute("planetary-freezing")
    if next(map) == nil then
        log("Planetary freezing: no planet gave its freezing away")
        return map
    end
    planetary_check.moved_features["freezing"] = true
    log("Planetary freezing: " .. freezing.describe())
    -- A heat source delivered to a planet that now freezes counts as local there if the planet can then make more (src/logic/builders/bootstrap.lua)
    lutils.bootstrap_heat_rooms = freezing.new_frozen_rooms()
    return map
end

-- Moves freezing with the technologies for heating (freezing.lua)
-- A planet that stops freezing only gains warmth, so whatever fails is on a planet that now freezes, and keeping the old planet frozen as well wouldn't help: the stage is undone instead
local function run_freezing(logic, state)
    if next(move_freezing()) == nil then
        return nil
    end
    state.after = planetary_check.sort(logic)
    if not planetary_check.required(state.before, state.after, state.variants_of, false, "PLANETCHECK freezing") then
        return localised_text.reason("planet-lost-freezing", "a planet that freezes now lost something it must keep (see PLANETCHECK freezing in the log)")
    end
    return nil
end

-- How many different assignments a careful run tries for ocean swaps before undoing them: a failed ocean swap is rare, so rolling again usually works
-- Each try costs a few sorts, so this stays small to keep startup time down
local OCEAN_TRIES = 3

-- Runs a stage, undoing it (data.raw and the shared state back to how they were) if it fails or errors
-- With can_retry, a failed check (but not an error, which would likely repeat) is only logged, and the caller runs the stage again
-- Returns whether the stage worked, and whether it's worth running again
local function run_stage(what, stage, logic, state, can_retry, fix)
    local old_raw = table.deepcopy(data.raw)
    local old_state = {
        after = state.after,
        variants_of = state.variants_of,
    }
    local old_moved_features = table.deepcopy(planetary_check.moved_features)
    local old_transport = table.deepcopy(planetary_check.transport)
    -- A copy, since stages move locks in place (locks.move, locks.move_to)
    local old_locks = table.deepcopy(locks.moved)
    -- Fixed locks (a stage's variants, versions and originals left out) belong to the data.raw they were made for: one left behind would come back with a recipe of the same name the next time (resources.exclude_originals skips an original with a lock already)
    local old_fixed = table.deepcopy(locks.fixed)
    local old_rewards = rewards.moved
    local old_lock_repairs = lock_repairs.save()
    local old_bootstrap_heat_rooms = lutils.bootstrap_heat_rooms
    local num_old_warnings = #randomization_info.warnings
    local is_ok, reason = pcall(stage, logic, state, old_raw)
    if is_ok and reason ~= nil and fix ~= nil and state.after ~= nil then
        -- Specialized repairs ran first. Only an unmet requirement calls the prerequisite chooser.
        local failures = planetary_check.required_failures(state.before, state.after, state.variants_of)
        if #failures > 0 then
            local fix_ok, remaining, after = pcall(fix, state)
            if fix_ok == true then
                state.after = after or state.after
                if remaining == 0 then
                    reason = nil
                    log("Planetary " .. what .. ": prerequisite choices restored the remaining requirements")
                end
            else
                log("Planetary " .. what .. ": prerequisite chooser stopped: " .. tostring(remaining))
            end
        end
    end
    if not is_ok then
        reason = localised_text.reason("error", "of an error: " .. tostring(reason), tostring(reason))
    end
    if reason ~= nil then
        data.raw = old_raw
        state.after = old_state.after
        state.variants_of = old_state.variants_of
        planetary_check.moved_features = old_moved_features
        planetary_check.transport = old_transport
        locks.moved = old_locks
        rewards.moved = old_rewards
        lock_repairs.restore(old_lock_repairs)
        locks.fixed = old_fixed
        lutils.bootstrap_heat_rooms = old_bootstrap_heat_rooms
        -- The stage's own fallbacks went with it, so their warnings go too
        for i = #randomization_info.warnings, num_old_warnings + 1, -1 do
            randomization_info.warnings[i] = nil
        end
        if can_retry and is_ok then
            log("Planetary " .. what .. ": rolling again, since " .. localised_text.diagnostic(reason))
            return false, true
        end
        warn(what, "were undone, since " .. localised_text.diagnostic(reason) .. ".", localised_text.get("propertyrandomizer-warning.planetary-undone", localised_text.message(reason)))
        return false, false
    end
    return true, false
end

-- Runs every stage that's on; with careful, each stage checks its own result (see state above)
-- Resource, lightning and freezing stages finish their specialized repairs before fix chooses prerequisites for any remaining failures.
local function run_stages(logic, state, careful, fix)
    state.careful = careful
    -- The map was drawn first (draw_map_first)
    if config.planetary_connections and state.map_first ~= true then
        local problem = old_graph_problem() or connections.problem()
        if connections.nothing_to_do() then
            log("Planetary connections: no space connections to draw again")
        elseif problem ~= nil then
            warn("connection graph", "was skipped, since " .. localised_text.diagnostic(problem) .. ".", localised_text.get("propertyrandomizer-warning.planetary-skipped", localised_text.message(problem)))
        else
            run_stage("connection graph", run_connections, logic, state)
        end
    end
    if config.planetary_oceans then
        local problem = oceans.problem()
        if problem ~= nil then
            warn("ocean swaps", "were skipped, since " .. localised_text.diagnostic(problem) .. ".", localised_text.get("propertyrandomizer-warning.planetary-skipped-many", localised_text.message(problem)))
        else
            local function old_way()
                -- Only a careful run checks the swap itself, so only it can tell that an assignment failed and roll a new one
                local num_tries = careful and OCEAN_TRIES or 1
                for try = 1, num_tries do
                    local is_done, should_retry = run_stage("ocean swaps", run_oceans, logic, state, try < num_tries)
                    if is_done then
                        break
                    end
                    scaffolds.forget()
                    if not should_retry then
                        break
                    end
                end
            end
            -- Ocean swaps keep their scaffolds even with the fix pass (user, 2026-10-01): a few targeted recipe variants in about 2 s, where the fix pass took 12-94 s for broader changes (like the foundry taking sulfur) and still left goals for the scaffolds
            old_way()
        end
    end
    if config.planetary_resources then
        run_stage("resource swaps", run_resources, logic, state, false, fix)
    end
    if config.planetary_lightning then
        local problem = old_graph_problem() or lightning.problem()
        if problem ~= nil then
            warn("lightning moves", "were skipped, since " .. localised_text.diagnostic(problem) .. ".", localised_text.get("propertyrandomizer-warning.planetary-skipped-many", localised_text.message(problem)))
        else
            run_stage("lightning moves", run_lightning, logic, state, false, fix)
        end
    end
    if config.planetary_freezing then
        local problem = old_graph_problem() or freezing.problem()
        if problem ~= nil then
            warn("freezing moves", "were skipped, since " .. localised_text.diagnostic(problem) .. ".", localised_text.get("propertyrandomizer-warning.planetary-skipped-many", localised_text.message(problem)))
        else
            run_stage("freezing moves", run_freezing, logic, state, false, fix)
        end
    end
    if config.planetary_enemies then
        run_stage("demolisher moves", run_demolishers, logic, state)
        if MOVE_BITERS then
            run_stage("biter moves", run_biters, logic, state)
        end
    end
    if config.planetary_locks or config.planetary_rewards then
        local what = config.planetary_locks and "planet locks" or "planet rewards"
        if old_graph_problem() ~= nil then
            warn(what, "were skipped, since " .. localised_text.diagnostic(old_graph_problem()) .. ".", localised_text.get("propertyrandomizer-warning.planetary-skipped-many", localised_text.message(old_graph_problem())))
        else
            run_stage(what, run_locks, logic, state)
        end
    end
end

-- Draws the star map first: the connection graph (checked like any stage, against the game before it) and, with DISCOVERY_FOLLOWS_MAP, the discovery order that follows it (run_discovery), and then the game they make is the one the other stages are checked against, sorted again with home sets of its own
-- The map can change which planets come before which (a far planet's route passes planets that need other planets' packs), which the old home sets don't know (see top.home_sets), so the other stages couldn't be checked against the old game with its home sets
-- state.before becomes the map's game, and state.map_first keeps run_stages from drawing the graph again
local function draw_map_first(logic, state)
    state.map_first = true
    if connections.nothing_to_do() then
        log("Planetary connections: no space connections to draw again")
        return
    end
    local problem = old_graph_problem() or connections.problem()
    if problem ~= nil then
        warn("connection graph", "was skipped, since " .. localised_text.diagnostic(problem) .. ".", localised_text.get("propertyrandomizer-warning.planetary-skipped", localised_text.message(problem)))
        return
    end
    state.careful = true
    local is_drawn = run_stage("connection graph", run_connections, logic, state)
    if not is_drawn then
        return
    end
    if DISCOVERY_FOLLOWS_MAP then
        local discovery_problem = discovery.problem()
        if discovery_problem ~= nil then
            warn("discovery technologies", "were skipped, since " .. localised_text.diagnostic(discovery_problem) .. ".", localised_text.get("propertyrandomizer-warning.planetary-skipped-many", localised_text.message(discovery_problem)))
        else
            run_stage("discovery technologies", run_discovery, logic, state)
        end
    end
    planetary_check.home_sets = nil
    state.before = planetary_check.sort(logic)
    state.after = nil
end

-- Home sets are part of what the goals mean (see check.home_sets): a planetary change can alter which rooms a planet's discovery needs
-- If it did, both games are sorted again with the home sets they agree on (top.intersect_home_sets, which grant less) and checked again, and later sorts use those
-- Returns whether the changes pass
local function recheck_home_sets(state)
    local shifted = top.home_sets(state.after.graph)
    if top.same_home_sets(shifted, planetary_check.home_sets) then
        return true
    end
    log("Planetary: the changes altered which rooms discoveries need, so checking them again with the home sets both games agree on")
    local both = top.intersect_home_sets(planetary_check.home_sets, shifted)
    planetary_check.home_sets = both
    local function resort(sort)
        local sort_info = top.sort(sort.graph, nil, nil, {
            complex_contexts = true,
            home_contexts = true,
            home_sets = both,
        })
        -- The same recipes are planet-locked, with their contexts in the new sort (home contexts aside, as protection.planet_locked_recipe_contexts does)
        local planet_locked = {}
        for node_key, _ in pairs(sort.planet_locked or {}) do
            planet_locked[node_key] = {}
            for context, _ in pairs(sort_info.node_to_context_inds[node_key] or {}) do
                if top.context_home(context) == nil then
                    planet_locked[node_key][context] = true
                end
            end
        end
        return {
            graph = sort.graph,
            sort_info = sort_info,
            planet_locked = planet_locked,
        }
    end
    state.before = resort(state.before)
    state.after = resort(state.after)
    return planetary_check.required(state.before, state.after, state.variants_of, false, "PLANETCHECK home sets")
end

-- What the end of planetary.execute does once the stages ran (and planetary.run_pending, with the fix pass): the home sets checked again if the changes moved them (undoing everything back to old_raw if they fail with them), the final planetary check, and the game before the changes kept for the checks after randomization
local function finish(state, old_raw, old_fixed)
    if state.after ~= nil and next(planetary_check.moved_features) ~= nil then
        local original_home_sets = planetary_check.home_sets
        local is_ok, passes = pcall(recheck_home_sets, state)
        if not (is_ok and passes) then
            data.raw = old_raw
            locks.fixed = table.deepcopy(old_fixed)
            state.variants_of = {}
            state.after = nil
            planetary_check.home_sets = original_home_sets
            planetary_check.moved_features = {}
            planetary_check.transport = {}
            locks.moved = {}
            rewards.moved = {}
            lock_repairs.forget()
            lutils.bootstrap_heat_rooms = {}
            scaffolds.kept = {}
            -- The stages' own fallbacks went with them, so their warnings go too
            for i = #randomization_info.warnings, (state.num_warnings_before or #randomization_info.warnings) + 1, -1 do
                randomization_info.warnings[i] = nil
            end
            warn("changes", "were undone, since " .. (is_ok and "they changed which planets discoveries need, and fail with the home sets both games agree on (see PLANETCHECK home sets in the log)" or "of an error: " .. tostring(passes)) .. ".", localised_text.get("propertyrandomizer-warning.planetary-undone", (is_ok and {"propertyrandomizer-reason.discovery-home-sets"} or localised_text.get("propertyrandomizer-reason.error", tostring(passes)))))
        end
    end
    if state.after ~= nil then
        planetary_check.run(state.before, state.after, false, state.variants_of)
    end
    log("Planetary: " .. planetary_check.num_sorts .. " sorts")
    scaffolds.log_conversions()
    resources.log_extra_patches()
    -- Moved features are the stages whose changes are still in the game
    if next(planetary_check.moved_features) ~= nil then
        planetary.before = {
            sort = state.before,
            variants_of = state.variants_of,
        }
        -- Goals the stages lost as spare versions of duplicated buildings stay given up, since the rest of randomization starts without them (planetary_check.given_up)
        if state.after ~= nil then
            local given_up = planetary_check.give_up_spare(state.before, state.after, state.variants_of)
            log("Planetary: " .. #given_up .. " goals of duplicated buildings another version covers were given up, so later checks don't ask for them")
            for i = 1, math.min(#given_up, 12) do
                log("Planetary: given up " .. given_up[i])
            end
        end
        -- The rest of randomization keeps the recipe goals that moved with the changes, like a moved lock's recipe staying automatable on its new planet (protection.transported_recipe_contexts; see PROTECT_TRANSPORTED)
        if PROTECT_TRANSPORTED then
            local goals = planetary_check.planet_locked_goals(state.before)
            local num_kept = 0
            for node_key, _ in pairs(planetary_check.transport) do
                if goals[node_key] ~= nil and gutils.deconstruct(node_key).type == "recipe" then
                    protection.transported_recipe_contexts[node_key] = goals[node_key]
                    num_kept = num_kept + 1
                end
            end
            log("Planetary: the rest of randomization keeps the goals of " .. num_kept .. " recipes that moved")
        end
    end
end

-- logic is the logic module (src/logic/init), rebuilt from data.raw for each check
planetary.execute = function(logic)
    local state = {
        variants_of = {},
    }
    -- The first sort sets the home sets every later one uses
    planetary_check.home_sets = nil
    planetary_check.num_sorts = 0
    -- With the fix pass, a planet may build rockets with machines delivered once, and recipe categories aren't goals of their own (the planetary check's rule 3)
    planetary_check.rocket_machines_importable = config.planetary_fix_pass == true
    planetary_check.skip_recipe_categories = config.planetary_fix_pass == true
    local is_ok = pcall(function()
        state.before = planetary_check.sort(logic)
    end)
    if not is_ok then
        warn("changes", "were skipped, since the logic couldn't be sorted.", localised_text.get("propertyrandomizer-warning.planetary-unsorted"))
        return
    end
    -- Each planet's ocean and every recipe as they were before any stage, so a moved machine's ocean recipes can follow it (lock_repairs.follow_machines)
    state.ocean_fluids_before = lock_repairs.ocean_fluids()
    state.ingredients_before = lock_repairs.ingredients_now()
    -- The star map comes first, and the rest is checked against the game it makes (see draw_map_first)
    if config.planetary_connections == true then
        local is_drawn, problem = pcall(draw_map_first, logic, state)
        if not is_drawn then
            warn("changes", "were skipped, since of an error: " .. tostring(localised_text.diagnostic(problem)) .. ".", localised_text.get("propertyrandomizer-warning.planetary-skipped-error", tostring(localised_text.message(problem))))
            return
        end
    end

    -- Planet rewards first log every bundle of the game before any change (rewards.lua), then the reward bundles move with the lock stage (move_locks)
    if config.planetary_rewards then
        local is_logged, problem = pcall(rewards.log, state.before)
        if not is_logged then
            log("Planet rewards: the dry run stopped on an error: " .. tostring(problem))
        end
    end
    if not (config.planetary_oceans == true or config.planetary_resources == true or config.planetary_lightning == true or config.planetary_freezing == true or config.planetary_locks == true or config.planetary_rewards == true or config.planetary_connections == true or config.planetary_enemies == true) then
        log("Planetary: " .. planetary_check.num_sorts .. " sorts (no stage that changes the game is on)")
        return
    end

    -- With the planetary fix pass, the stages wait until unified randomization is loaded, since the fix pass repairs with its handlers: data-final-fixes.lua runs them with planetary.run_pending
    if config.planetary_fix_pass then
        planetary.pending = {
            logic = logic,
            state = state,
        }
        log("Planetary: " .. planetary_check.num_sorts .. " sorts so far; the stages wait for the fix pass")
        return
    end

    local old_raw = table.deepcopy(data.raw)
    local old_fixed = table.deepcopy(locks.fixed)
    local warnings_before_stages = #randomization_info.warnings
    state.num_warnings_before = warnings_before_stages
    run_stages(logic, state, false)
    if state.after == nil then
        local is_sorted, passes = pcall(function()
            state.after = planetary_check.sort(logic)
            return planetary_check.required(state.before, state.after, state.variants_of, true)
        end)
        if not (is_sorted and passes) then
            log("Planetary: the changes together didn't pass, so running each stage again with its own check")
            -- The first run is discarded; only the retry's warnings describe the kept game.
            for i = #randomization_info.warnings, warnings_before_stages + 1, -1 do
                randomization_info.warnings[i] = nil
            end
            data.raw = old_raw
            locks.fixed = table.deepcopy(old_fixed)
            state.variants_of = {}
            state.after = nil
            planetary_check.moved_features = {}
            planetary_check.transport = {}
            locks.moved = {}
            rewards.moved = {}
            lock_repairs.forget()
            lutils.bootstrap_heat_rooms = {}
            scaffolds.kept = {}
            run_stages(logic, state, true)
        end
    end
    finish(state, old_raw, old_fixed)
end

-- The game before planetary changes (its sort, and the scaffold variants that count as its recipes), kept for check_final while any stage's changes are in the game
planetary.before = nil

-- The stages planetary.execute left waiting for the fix pass (config.planetary_fix_pass), as { logic, state }, or nil.
planetary.pending = nil

-- Runs the waiting stages once unified randomization is loaded: specialized repairs, then prerequisite choices for remaining failures, then the stage check.
-- The callback returns the number of unmet goals and the sort after choosing prerequisites.
planetary.run_pending = function(fix)
    local pending = planetary.pending
    planetary.pending = nil
    if pending == nil then
        return
    end
    local logic = pending.logic
    local state = pending.state
    local old_raw = table.deepcopy(data.raw)
    local old_fixed = table.deepcopy(locks.fixed)
    state.num_warnings_before = #randomization_info.warnings
    run_stages(logic, state, true, fix)
    -- Stages that skipped their own check need a final sort
    if state.after == nil and next(planetary_check.moved_features) ~= nil then
        state.after = planetary_check.sort(logic)
    end
    finish(state, old_raw, old_fixed)
end

-- The home sets planetary's goals were made with (check.home_sets) while any stage's changes are in the game, for the rest of randomization's sorts, or nil
-- They're the game's before the changes, narrowed by recheck_home_sets if the changes moved which rooms discoveries need
planetary.home_sets = function()
    if planetary.before == nil then
        return nil
    end
    return planetary_check.home_sets
end

-- Checks the finished game (graph, after all randomization) against the game before planetary changes, with the same rules as each stage's own check (PLANETCHECK final)
-- Those goals are what the changes promised to keep, so whatever is still lost fails the check (returns false) and is warned about in the randomizer panel after retrying attempts that lost some (planetary.check_attempt)
-- Later randomization doesn't protect everything the stages kept (like rocket building's isolatability on a planet), and the stages after unified's attempts aren't retried, so this can fail even when every attempt passed
planetary.check_final = function(graph, sort_info)
    if planetary.before == nil then
        return true
    end
    -- The final mechanic check already sorted this graph; reuse it when it has the planetary goals' contexts.
    if sort_info == nil or sort_info.complex ~= true or sort_info.home_sets ~= planetary_check.home_sets then
        sort_info = top.sort(graph, nil, nil, {
            complex_contexts = true,
            home_contexts = true,
            home_sets = planetary_check.home_sets,
        })
    end
    local after = {
        graph = graph,
        sort_info = sort_info,
    }
    local passes, failures = planetary_check.required(planetary.before.sort, after, planetary.before.variants_of, false, "PLANETCHECK final")
    if passes then
        return true
    end
    warn("changes", "couldn't keep " .. #failures .. " things planets could do before them (see PLANETCHECK final in the log).", localised_text.get("propertyrandomizer-warning.planetary-lost", #failures))
    return false
end

-- The limits the user set on planetary changes that the finished game breaks, as LocalisedStrings that the randomizer panel lists in red (dev/run-tests.py fails such a game as well)
-- They're more extra patches than one for every resources.PATCHES_PER_EXTRA_PATCH resource patches, and more conversions than scaffolds.MAX_CONVERSIONS
-- A broken limit isn't a softlock, so the game still loads as it is
planetary.broken_limits = function()
    local broken = {}
    local patches, max_patches = resources.extra_patches()
    if patches ~= nil and #patches > max_patches then
        log("Planetary limits: " .. #patches .. " extra patches on " .. resources.num_planets .. " planets, past the limit of " .. max_patches .. " for their " .. resources.num_patches .. " resource patches (listed in red on the randomizer panel)")
        table.insert(broken, localised_text.get("propertyrandomizer-gui.extra-patches-over-limit", #patches, resources.num_patches, max_patches))
    end
    local conversions = scaffolds.conversions()
    if #conversions > scaffolds.MAX_CONVERSIONS then
        log("Planetary limits: " .. #conversions .. " conversions, past the limit of " .. scaffolds.MAX_CONVERSIONS .. " (listed in red on the randomizer panel)")
        table.insert(broken, localised_text.get("propertyrandomizer-gui.conversions-over-limit", #conversions, scaffolds.MAX_CONVERSIONS))
    end
    return broken
end

-- Checks the game an attempt of the rest of randomization built against the game before planetary changes, with the same rules as each stage's own check (PLANETCHECK attempt)
-- The attempt's logic graph comes with sort_info, its sort with room/ability and home contexts, which is only redone if its home sets aren't the stages' own
-- The stages repaired their changes before the rest of randomization ran, so an attempt that loses what they kept is retried like one that fails UNIFIEDCHECK (see data-final-fixes.lua)
-- Returns how many goals the attempt lost (0 without planetary changes), the lost goals (see planetary_check.required_failures) and the sort they were found in
planetary.check_attempt = function(graph, sort_info)
    if planetary.before == nil then
        return 0, {}, sort_info
    end
    if sort_info.home_sets ~= planetary_check.home_sets then
        sort_info = top.sort(graph, nil, nil, {
            complex_contexts = true,
            home_contexts = true,
            home_sets = planetary_check.home_sets,
        })
    end
    local _, failures = planetary_check.required(planetary.before.sort, {
        graph = graph,
        sort_info = sort_info,
    }, planetary.before.variants_of, false, "PLANETCHECK attempt")
    return #failures, failures, sort_info
end

return planetary
