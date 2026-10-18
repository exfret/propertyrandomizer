-- Regional import quotes from one staged global production model.
-- Freight is a fully loaded rocket's craft cost, amortized by item weight.
local constants = require("src/config/constants")
local flow_cost = require("src/cost/flow-cost")
local cutils = require("src/cost/cost-utils")
local item_fluid = require("src/randomizations/unified/item-fluid")

local global_imports = {}
local Source = {}
Source.__index = Source

-- RocketSiloPrototype::lift_weight defaults to this value independently of the GUI utility constant (installed 2.1 prototype docs).
local DEFAULT_LIFT_WEIGHT = 1000000

local function container_available(info, container, context)
    return context ~= nil and info.recipe_available[context][container.empty] ~= nil
            and info.importable[context]["item-" .. container.filled] ~= nil
end

global_imports.new = function(info, params)
    local source = setmetatable({
        params = params,
        seeds = {},
        extra = {
            ing_overrides = params.ing_overrides,
            use_data = params.use_data,
            item_recipe_maps = params.item_recipe_maps,
            recipe_prototypes = params.recipe_prototypes,
            track_resources = params.track_resources or {},
        },
        items = {},
        rockets = {},
        quotes = {},
        info = info,
        containers = {},
        updates = 0,
        import_keys = {},
    }, Source)
    for id, cost in pairs(info.raw_costs) do
        source.seeds[id] = cost
    end
    for _, raw in pairs(info.local_raw) do
        for id, cost in pairs(raw) do
            if source.seeds[id] == nil or cost < source.seeds[id] then
                source.seeds[id] = cost
            end
        end
    end
    source.seeds = flow_cost.present_raw_costs(source.seeds, params.item_recipe_maps)
    source.costs = flow_cost.determine_recipe_item_cost(source.seeds, constants.cost_params.time, constants.cost_params.complexity, source.extra)
    for _, item in pairs(flow_cost.material_list) do
        if item.type ~= "fluid" then
            source.items[flow_cost.get_prot_id(item)] = item
        end
    end
    -- First-pass positions are priced by the weight/form of the identity filling them.
    for id, item in pairs(params.import_items or {}) do
        source.items[id] = item
    end
    for _, container in pairs(info.fluid_containers or item_fluid.fluid_containers(data.raw.recipe)) do
        local id = "fluid-" .. container.held
        source.containers[id] = source.containers[id] or {}
        table.insert(source.containers[id], container)
    end
    for _, context in pairs(info.contexts) do
        local keys = {}
        local original = info.importable[context] or {}
        for id, _ in pairs(original) do
            table.insert(keys, id)
        end
        -- A fluid position may acquire an identity with containers that its old material lacked.
        for id, identity in pairs(params.import_materials or {}) do
            if original[id] == nil then
                local physical_id = flow_cost.get_prot_id(identity)
                local allowed = identity.type == "item" and original[physical_id] ~= nil
                for _, container in pairs(source.containers[physical_id] or {}) do
                    if container_available(info, container, context) then
                        allowed = true
                        break
                    end
                end
                if allowed then
                    table.insert(keys, id)
                end
            end
        end
        source.import_keys[context] = keys
    end
    for name, silo in pairs(data.raw["rocket-silo"] or {}) do
        if silo.launch_to_space_platforms == true and silo.fixed_recipe ~= nil then
            table.insert(source.rockets, {
                name = name,
                recipe = silo.fixed_recipe,
                crafts = silo.rocket_parts_required,
                capacity = silo.lift_weight or DEFAULT_LIFT_WEIGHT,
            })
        end
    end
    table.sort(source.rockets, function(a, b) return a.name < b.name end)
    return source
end

function Source:update(recipe_name)
    local costs = self.costs
    if costs.recipe_to_cost[recipe_name] == nil then
        local recipe = (self.params.recipe_prototypes or data.raw.recipe)[recipe_name]
        local ings = self.params.use_data and recipe.ingredients or self.params.ing_overrides[recipe_name]
        local ready = ings ~= nil and ings[1] ~= "blacklisted"
        for _, ing in pairs(ready and ings or {}) do
            if costs.material_to_cost[flow_cost.get_prot_id(ing)] == nil then
                ready = false
            end
        end
        if ready then
            flow_cost.update_recipe_item_costs(costs, {recipe_name}, constants.max_flow_iterations, self.seeds, constants.cost_params.time, constants.cost_params.complexity, self.extra)
            self.updates = self.updates + 1
        end
    end
    self.quotes = {}
end

function Source:freight(item)
    local weights = self.params.item_weights or self.info.item_weights or {}
    local weight = item ~= nil and (item.weight or weights[item.name]) or nil
    if weight == nil then
        return nil
    end
    local best
    local best_rocket
    local best_share
    for _, rocket in pairs(self.rockets) do
        local craft_price = self.costs.recipe_to_cost[rocket.recipe]
        if craft_price ~= nil and rocket.capacity > 0 and weight <= rocket.capacity then
            local share = weight / rocket.capacity * rocket.crafts
            local freight = share * craft_price
            if best == nil or freight < best then
                best = freight
                best_rocket = rocket
                best_share = share
            end
        end
    end
    if best == nil then
        return nil
    end
    local bill = {}
    for resource, amount in pairs(self.costs.recipe_to_resources[best_rocket.recipe] or {}) do
        bill[resource] = (bill[resource] or 0) + best_share * amount
    end
    return best, bill
end

local function add_bill(into, bill, scale)
    for resource, amount in pairs(bill or {}) do
        into[resource] = (into[resource] or 0) + scale * amount
    end
end

function Source:fluid_quote(id, physical_id, context)
    local best
    local best_bill
    local recipes = self.params.recipe_prototypes or data.raw.recipe
    for _, container in pairs(self.containers[physical_id] or {}) do
        local allowed = container_available(self.info, container, context)
        local fill = recipes[container.fill]
        local empty = recipes[container.empty]
        local fill_ings = self.params.use_data and fill.ingredients or self.params.ing_overrides[container.fill]
        local empty_ings = self.params.use_data and empty.ingredients or self.params.ing_overrides[container.empty]
        if allowed and fill_ings ~= nil and empty_ings ~= nil and fill_ings[1] ~= "blacklisted" and empty_ings[1] ~= "blacklisted" then
            local fluid = {
                type = "fluid",
                name = container.held,
            }
            local filled = {
                type = "item",
                name = container.filled,
            }
            local vessel = {
                type = "item",
                name = container.vessel,
            }
            local packed = cutils.find_amount_in_ing_or_prod(fill.results, filled)
            local emptied = cutils.find_amount_in_ing_or_prod(empty_ings, filled)
            local delivered = cutils.find_amount_in_ing_or_prod(empty.results, fluid)
            local item = item_fluid.prot(filled)
            local freight, freight_bill = self:freight(item)
            if packed > 0 and delivered > 0 and emptied > 0 and freight ~= nil then
                local scale = emptied / delivered
                local fluid_scale = cutils.find_amount_in_ing_or_prod(fill_ings, fluid) / packed * scale
                -- Recovered empty containers offset the vessels used; only net vessel use is charged.
                local vessel_scale = math.max(0, cutils.find_amount_in_ing_or_prod(fill_ings, vessel) / packed * scale
                        - cutils.find_amount_in_ing_or_prod(empty.results, vessel) / delivered)
                local vessel_id = "item-" .. container.vessel
                local vessel_price = self.costs.material_to_cost[vessel_id]
                if vessel_price ~= nil then
                    local handling = ((fill.energy_required or 0.5) * constants.cost_params.time + constants.cost_params.complexity) / packed * scale
                            + ((empty.energy_required or 0.5) * constants.cost_params.time + constants.cost_params.complexity) / delivered
                    local price = fluid_scale * self.costs.material_to_cost[id] + vessel_scale * (vessel_price or 0) + scale * freight + handling
                    if best == nil or price < best then
                        best = price
                        best_bill = {}
                        add_bill(best_bill, self.costs.material_to_resources[id], fluid_scale)
                        add_bill(best_bill, self.costs.material_to_resources[vessel_id], vessel_scale)
                        add_bill(best_bill, freight_bill, scale)
                    end
                end
            end
        end
    end
    return best, best_bill
end

function Source:quote(id, context)
    local identity = (self.params.import_materials or {})[id]
    local physical_id = identity ~= nil and flow_cost.get_prot_id(identity) or id
    local fluid = self.containers[physical_id] ~= nil
    local cache_key = fluid and id .. " " .. tostring(context) or id
    local cached = self.quotes[cache_key]
    if cached ~= nil then
        if cached == false then
            return nil
        end
        return cached.cost, cached.bill
    end
    local price = self.costs.material_to_cost[id]
    local cost
    local bill
    if price ~= nil then
        if fluid then
            cost, bill = self:fluid_quote(id, physical_id, context)
        elseif self.items[id] ~= nil and self.items[id] ~= false then
            local freight, freight_bill = self:freight(self.items[id])
            if freight ~= nil then
                cost = price + freight
                bill = {}
                add_bill(bill, self.costs.material_to_resources[id], 1)
                add_bill(bill, freight_bill, 1)
            end
        end
    end
    if cost == nil then
        self.quotes[cache_key] = false
    else
        self.quotes[cache_key] = {
            cost = cost,
            bill = bill,
        }
    end
    return cost, bill
end

return global_imports
