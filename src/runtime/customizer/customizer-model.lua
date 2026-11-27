-- Serializable per-player drafts; no GUI objects or data-stage globals.
local customization = require("src/config/customization")
local spec = require("src/config/spec")
local tuning = require("src/lib/random/tuning")
local graph_tuning = require("src/config/graph-tuning")
local legacy_graph = require("src/config/legacy-graph-tuning")
local prototype_exclusions = require("src/config/prototype-exclusions")
local constants = require("src/config/constants")

local model = {}

model.new = function(text)
    return {
        configuration = customization.parse(text),
        scope = "randomizations",
        group = "",
        query = "",
        import_text = "",
        import_open = false,
    }
end

local function target_entries(draft, target)
    local graph = string.match(target, "^graph/(.+)$")
    if graph ~= nil then
        draft.configuration.graph = draft.configuration.graph or {}
        return draft.configuration.graph, graph
    end
    local setting = string.match(target, "^setting/(.+)$")
    if setting ~= nil then
        return draft.configuration.settings, setting
    end
    return draft.configuration.randomizations, target
end

model.fields = function(draft, target)
    local entries, name = target_entries(draft, target)
    return entries[name] or {}
end

model.set = function(draft, target, field, value)
    if graph_tuning.valid_target(target) then
        assert(field ~= "enabled" and graph_tuning.supports(string.sub(target, 7), field))
        assert(value == nil or graph_tuning.valid_value(field, value))
    elseif field == "enabled" then
        assert(value == nil or type(value) == "boolean")
    elseif legacy_graph.targets[target] ~= nil then
        assert(legacy_graph.supports(target, field))
        assert(value == nil or legacy_graph.valid_value(field, value))
    else
        assert(value == nil or tuning.valid_value(field, value))
    end
    local entries, name = target_entries(draft, target)
    entries[name] = entries[name] or {}
    entries[name][field] = value
    if next(entries[name]) == nil then
        entries[name] = nil
    end
end

model.reset = function(draft, target)
    if target == nil then
        draft.configuration.settings = {}
        draft.configuration.randomizations = {}
        draft.configuration.graph = {}
        draft.configuration.exclusions = {}
        draft.configuration.prototype_exclusions = {}
    else
        local entries, name = target_entries(draft, target)
        entries[name] = nil
    end
end

model.import = function(draft, text)
    local parsed = customization.parse(text)
    if #parsed.warnings > 0 then
        return false, parsed.warnings, parsed.localised_warnings
    end
    draft.configuration = parsed
    return true
end

model.export = function(draft)
    return customization.serialize(draft.configuration)
end

model.targets = function(draft, translated_name)
    local targets = {}
    local query = string.lower(draft.query)
    local function matches(id)
        if query == "" or string.find(string.lower(id), query, 1, true)
        or string.find(string.gsub(string.lower(id), "_", " "), query, 1, true) then
            return true
        end
        local translated = translated_name ~= nil and translated_name(id) or ""
        return string.find(string.lower(translated), query, 1, true) ~= nil
    end
    if draft.scope == "exclusions" then
        return {"all"}
    elseif draft.scope == "graph" then
        if matches("graph/all") then table.insert(targets, "graph/all") end
        for id, _ in pairs(legacy_graph.targets) do
            if matches(id) then
                table.insert(targets, id)
            end
        end
    elseif draft.scope == "settings" then
        if matches("numerical/all") then table.insert(targets, "numerical/all") end
        for name, _ in pairs(customization.groups) do
            if matches("setting/" .. name) then
                table.insert(targets, "setting/" .. name)
            end
        end
    else
        for id, info in pairs(spec) do
            local setting = customization.setting_name(info)
            if (info.category == "numerical" or info.category == "misc") and (draft.group == "" or setting == draft.group or (draft.group == "ungrouped" and setting == nil)) and matches(id) then
                table.insert(targets, id)
            end
        end
    end
    table.sort(targets)
    return targets
end

-- The inherited value comes from the group or the currently loaded startup settings.
-- Built-in range and variance can differ between properties within one randomization.
model.inherited = function(draft, target, field, startup)
    if legacy_graph.targets[target] ~= nil then
        return legacy_graph.inherited(target, field, startup)
    elseif graph_tuning.valid_target(target) then
        if target ~= "graph/all" and ((draft.configuration.graph or {}).all or {})[field] ~= nil then
            return draft.configuration.graph.all[field], "graph"
        end
        return graph_tuning.default(field), "builtin"
    end
    local setting = string.match(target, "^setting/(.+)$")
    if setting == nil then
        local info = spec[target]
        setting = customization.setting_name(info)
        local group = draft.configuration.settings[setting] or {}
        if group[field] ~= nil then
            return group[field], "group"
        end
        if field == "enabled" then
            if setting == nil then
                return false, "startup"
            elseif type(info.setting) == "table" then
                return constants.setting_values[startup[setting].value] >= constants.setting_values[info.setting.val], "startup"
            end
            return startup[setting].value, "startup"
        end
    end
    if field == "bias" or field == "chaos" then
        return startup["propertyrandomizer-" .. field].value, "startup"
    end
    return nil, field == "enabled" and "startup" or "builtin"
end

model.exclude = function(draft, target, selector, enabled)
    assert(prototype_exclusions.valid_scope(target) and graph_tuning.valid_selector(selector))
    local graph = string.match(target, "^graph/(.+)$")
    local key = graph ~= nil and "exclusions" or "prototype_exclusions"
    local id = graph or target
    draft.configuration[key] = draft.configuration[key] or {}
    draft.configuration[key][id] = draft.configuration[key][id] or {}
    draft.configuration[key][id][selector] = enabled == true and true or nil
end

model.exclusions = function(draft, scope)
    local graph = string.match(scope or "", "^graph/(.+)$")
    return graph ~= nil and ((draft.configuration.exclusions or {})[graph] or {})
        or ((draft.configuration.prototype_exclusions or {})[scope] or {})
end

model.exclusion_scope = function(draft)
    local target = draft.target
    if draft.scope == "exclusions" then return "all" end
    if target == nil then return nil end
    if spec[target] ~= nil then return "randomization/" .. target end
    return target
end

model.inherited_exclusions = function(draft, scope)
    if scope == "all" then return 0 end
    local inherited = {}
    local function add(broader)
        for selector, _ in pairs(model.exclusions(draft, broader)) do inherited[selector] = true end
    end
    add("all")
    local id = string.match(scope, "^randomization/(.+)$")
    local info = spec[id]
    if string.match(scope, "^setting/") or info ~= nil and info.category == "numerical" then
        add("numerical/all")
        if info ~= nil then
            local setting = customization.setting_name(info)
            if setting ~= nil then add("setting/" .. setting) end
        end
    elseif info ~= nil and info.category == "graph" then
        add("graph/all")
    end
    local count = 0
    for _, _ in pairs(inherited) do count = count + 1 end
    return count
end

model.reset_exclusions = function(draft, scope)
    assert(prototype_exclusions.valid_scope(scope))
    local graph = string.match(scope, "^graph/(.+)$")
    if graph ~= nil then
        (draft.configuration.exclusions or {})[graph] = nil
    else
        (draft.configuration.prototype_exclusions or {})[scope] = nil
    end
end

return model
