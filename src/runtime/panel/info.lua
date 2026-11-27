local biomes = require("src/runtime/panel/biomes")

local info = {}
local layout_version = 5
local selector_width = 220
info.on_click = biomes.on_click

local function has_biomes()
    return prototypes.mod_data["propertyrandomizer-biome-placement"] ~= nil
end

info.is_current = function(flow)
    return flow ~= nil and flow.tags.layout_version == layout_version
        and (flow["randomizer-info-page-choice"] ~= nil) == has_biomes()
end

info.has_softlock = function()
    local report = prototypes.mod_data["propertyrandomizer-reachability-data"]
    return report ~= nil and (report.data.reachable < report.data.total or report.data.check_ok == false)
end

local function add_reachability(home_flow)
    local report = prototypes.mod_data["propertyrandomizer-reachability-data"]
    if report == nil then
        return
    end
    local reachable = report.data.reachable
    local total = report.data.total
    local has_softlock = info.has_softlock()
    local reachability_text
    if reachable < total then
        reachability_text = {"propertyrandomizer-gui.science-unreachable", tostring(reachable), tostring(total)}
    elseif has_softlock then
        reachability_text = {"propertyrandomizer-gui.mechanic-check-failed"}
    else
        reachability_text = {"propertyrandomizer-gui.science-reachable", tostring(total)}
    end
    local home_flow_reachability = home_flow.add({type = "label", name = "randomizer-home-flow-reachability", caption = reachability_text})
    if has_softlock then
        home_flow_reachability.style.font = "default-large-bold"
    end
    -- Limits on planetary changes the game breaks (planetary.broken_limits), each a red line: not a softlock, but a game the tests fail
    for ind, caption in pairs(report.data.broken_limits or {}) do
        home_flow.add({type = "label", name = "randomizer-home-flow-broken-limit-" .. ind, caption = caption})
    end
end

local function overview(home_flow)
    home_flow.add({
        type = "label",
        name = "randomizer-home-flow-caption",
        caption = {"propertyrandomizer-gui.welcome"},
    })
    add_reachability(home_flow)
    -- What randomization warned about at startup (randomization_info.warnings, smuggled by data-final-fixes.lua), without the chat-style prefix each one starts with
    for data, _ in pairs(prototypes.item["propertyrandomizer-warnings"].get_entity_type_filters(defines.selection_mode.select)) do
        local _, warnings = serpent.load(data)
        for ind, warning in pairs(warnings or {}) do
            local message = warning
            if type(warning) == "string" then
                message = string.gsub(warning, "^%[img=item%.propertyrandomizer%-gear%] %[color=[^%]]*%]exfret's Randomizer:%[/color%] ", "")
            end
            home_flow.add({type = "label", name = "randomizer-home-flow-startup-warning-" .. ind, caption = {"propertyrandomizer-gui.warning", message}})
        end
        break
    end
    if settings.startup["propertyrandomizer-seed"].value == 0 then
        local home_default_seed_warning_caption = home_flow.add({type = "label", name = "randomizer-home-flow-warning", caption = {"propertyrandomizer-gui.default-seed"}})
        local home_default_seed_warning_caption_2 = home_flow.add({type = "label", name = "randomizer-home-flow-warning-2", caption = {"propertyrandomizer-gui.default-disabled"}})
        local home_default_seed_warning_caption_3 = home_flow.add({type = "label", name = "randomizer-home-flow-warning-3", caption = {"propertyrandomizer-gui.prototype-caching"}})
    end
    local home_flow_tip_sync = home_flow.add({type = "label", name = "randomizer-home-flow-tip-1", caption = {"propertyrandomizer-gui.sync-tip"}})
end

info.resize = function(flow, width)
    if flow == nil then
        return
    end
    flow.style.maximal_width = width
    local content = flow["randomizer-info-content"]
    local selector = flow["randomizer-info-page-choice"]
    local body_width = selector ~= nil and math.max(1, width - selector_width - 12) or width
    content.style.maximal_width = body_width
    local overview_flow = content["randomizer-info-overview"]["randomizer-home-flow"]
    for _, child in pairs(overview_flow.children) do
        if child.type == "label" then
            child.style.single_line = false
            child.style.maximal_width = math.max(1, body_width - 20)
        end
    end
    local biome_page = content["randomizer-info-biomes-page"]
    if biome_page ~= nil then
        biomes.resize(biome_page, body_width)
    end
end

local function select_page(selector)
    if selector.selected_index ~= 2 then
        selector.selected_index = 1
    end
    local flow = selector.parent
    local content = flow["randomizer-info-content"]
    local show_biomes = selector.selected_index == 2
    local biome_page = content["randomizer-info-biomes-page"]
    if show_biomes and biome_page == nil then
        biome_page = biomes.create(content)
    end
    content["randomizer-info-overview"].visible = not show_biomes
    if biome_page ~= nil then
        biome_page.visible = show_biomes
    end
    info.resize(flow, flow.style.maximal_width)
end

info.show_overview = function(pane)
    pane.selected_tab_index = 1
    local flow = pane["randomizer-info-flow"]
    local selector = flow["randomizer-info-page-choice"]
    if selector ~= nil and selector.selected_index ~= 1 then
        selector.selected_index = 1
        select_page(selector)
    end
    flow["randomizer-info-content"]["randomizer-info-overview"].scroll_to_top()
end

info.on_selection_changed = function(event)
    local selector = event.element
    if selector.name ~= "randomizer-info-page-choice" then
        return false
    end
    select_page(selector)
    return true
end

info.create = function(pane)
    local tab = pane.add({type = "tab", name = "randomizer-info-tab", caption = {"propertyrandomizer-gui.info"}})
    local flow = pane.add({
        type = "flow",
        name = "randomizer-info-flow",
        direction = "horizontal",
        tags = {layout_version = layout_version},
    })
    flow.style.horizontally_stretchable = true
    flow.style.vertically_stretchable = true
    pane.add_tab(tab, flow)
    if has_biomes() then
        local selector = flow.add({
            type = "list-box",
            name = "randomizer-info-page-choice",
            selected_index = 1,
            items = {
                {"propertyrandomizer-gui.overview"},
                {"propertyrandomizer-biomes.title"},
            },
        })
        selector.style.width = selector_width
        selector.style.vertically_stretchable = true
    end
    local content = flow.add({type = "flow", name = "randomizer-info-content", direction = "vertical"})
    content.style.horizontally_stretchable = true
    content.style.vertically_stretchable = true
    local scroll = content.add({
        type = "scroll-pane",
        name = "randomizer-info-overview",
        horizontal_scroll_policy = "never",
        vertical_scroll_policy = "auto",
    })
    scroll.style.horizontally_stretchable = true
    scroll.style.vertically_stretchable = true
    local overview_flow = scroll.add({type = "flow", name = "randomizer-home-flow", direction = "vertical"})
    overview_flow.style.horizontally_stretchable = true
    overview(overview_flow)
    -- Keep the welcome and warnings as the initial view.
    pane.selected_tab_index = #pane.tabs
end

return info
