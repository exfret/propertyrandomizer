-- The customizer builds a persistent draft and exports it to the startup override language.
local customization = require("src/config/customization")
local localised_text = require("src/localisation/localised-text")
local translations = require("src/runtime/explorer/explorer-localisation")
local tuning = require("src/lib/random/tuning")
local legacy_tuning = require("src/config/legacy-graph-tuning")
local spec = require("src/config/spec")
local model = require("src/runtime/customizer/customizer-model")

local customizer = {}
local prototype_selector_types = {}
local layout_version = 3
local scopes = {
    "settings",
    "randomizations",
    "graph",
    "exclusions",
}

-- The Explorer supplies its already-supported native picker types.
customizer.set_selector_types = function(types)
    prototype_selector_types = types
end

local function draft_for(player_index)
    storage.customizer_drafts = storage.customizer_drafts or {}
    if storage.customizer_drafts[player_index] == nil then
        storage.customizer_drafts[player_index] = model.new(settings.startup["propertyrandomizer-overrides"].value)
    end
    local draft = storage.customizer_drafts[player_index]
    if (draft.layout_version or 0) < 2 then
        -- Older parsers preserved graph controls and setting-group exclusions as raw instructions.
        if #(draft.configuration.unrecognized or {}) > 0 then
            draft.configuration = customization.parse(model.export(draft))
        end
        if draft.scope == "graph" then
            draft.target = nil
            draft.query = ""
        end
    end
    draft.layout_version = layout_version
    return draft
end

local function root_for(element)
    while element ~= nil and element.valid do
        if element.name == "randomizer-customizer-flow" then
            return element
        end
        element = element.parent
    end
end

local function content_for(root)
    return root["randomizer-customizer-scroll"]["randomizer-customizer-content"]
end

local function output_for(root)
    return root["randomizer-customizer-export-row"]["randomizer-customizer-output"]
end

local function text(key, ...)
    return {
        "propertyrandomizer-customizer." .. key,
        ...,
    }
end

local function target_caption(target)
    if target == "numerical/all" then return text("exclude-numerical") end
    if target == "graph/all" then return text("graph-all") end
    local graph = legacy_tuning.targets[target]
    if graph ~= nil then
        return {"mod-setting-name." .. graph.setting}
    end
    local setting = string.match(target, "^setting/(.+)$")
    if setting ~= nil then
        return {"mod-setting-name." .. setting}
    end
    return {"propertyrandomizer-randomization-name." .. target}
end

local function value_caption(field, value)
    if value == nil then
        return text("builtin")
    elseif field == "enabled" then
        return text(value == true and "on" or "off")
    elseif field == "item_percent" or field == "unlock_percent" then
        return text("percentage", value)
    elseif field == "item_retries" or field == "shuffle_passes" then
        return text("identifier", value)
    elseif value == "same" then
        return text(field == "range" and "match-variance" or "match-range")
    end
    return text("value-" .. value)
end

local function flow(parent, name, direction)
    return parent.add({
        type = "flow",
        name = name,
        direction = direction or "vertical",
    })
end

local function label(parent, caption, name)
    return parent.add({
        type = "label",
        name = name,
        caption = caption,
    })
end

local function button(parent, action, caption, tooltip)
    return parent.add({
        type = "button",
        name = "randomizer-customizer-" .. action,
        caption = text(caption or action),
        tooltip = tooltip ~= nil and text(tooltip) or nil,
        tags = {action = action},
    })
end

local function has_import_text(draft)
    return string.find(draft.import_text or "", "%S") ~= nil
end

local function render_output(root, draft)
    local content = content_for(root)
    output_for(root).text = model.export(draft)
    local groups, individuals, graphs = 0, 0, 0
    for _, fields in pairs(draft.configuration.settings) do
        if next(fields) ~= nil then
            groups = groups + 1
        end
    end
    for id, fields in pairs(draft.configuration.randomizations) do
        if next(fields) ~= nil then
            if legacy_tuning.targets[id] ~= nil then
                graphs = graphs + 1
            else
                individuals = individuals + 1
            end
        end
    end
    local exclusions = 0
    for _, selectors in pairs(draft.configuration.exclusions or {}) do
        for _, _ in pairs(selectors) do exclusions = exclusions + 1 end
    end
    for _, selectors in pairs(draft.configuration.prototype_exclusions or {}) do
        for _, _ in pairs(selectors) do exclusions = exclusions + 1 end
    end
    content["randomizer-customizer-summary"].caption = {
        "",
        text("summary", groups, individuals, #draft.configuration.postfixes),
        "\n",
        text("graph-summary", graphs, exclusions),
    }
    local status = content["randomizer-customizer-status"]
    -- Upgrade saved import statuses from before the detailed warnings were localized.
    if type(draft.message) == "table" and type(draft.message[2]) == "table"
    and draft.message[2][1] == "propertyrandomizer-customizer.invalid-import"
    and type(draft.message[4]) == "string" then
        draft.message[4] = localised_text.join(customization.parse(draft.import_text or "").localised_warnings, "\n")
    end
    status.caption = draft.message or ""
    status.visible = draft.message ~= nil
    local warnings = content["randomizer-customizer-preserved-warning"]
    warnings.visible = #draft.configuration.unrecognized > 0
    warnings.caption = text("preserved-warning", #draft.configuration.unrecognized)
end

local function can_exclude_class(target, class)
    -- The unlock shuffle checks each recipe and the technologies that unlock it.
    return target ~= "recipe_unlocks" or class == "recipe" or class == "technology"
end

local function refresh_exclusion_choices(editor, draft)
    if editor["randomizer-customizer-prototype-choice"] ~= nil then
        local list = editor["randomizer-customizer-exclusion-choices"]
        list.items = {}
        list.tags = {
            action = "exclusion-choice",
            values = {},
        }
        list.selected_index = 0
        editor["randomizer-customizer-exclusion-matches"].caption = text("exclusion-matches", 0)
        return
    end
    local player = game.players[editor.player_index]
    local metadata = prototypes ~= nil and prototypes.mod_data ~= nil and prototypes.mod_data["propertyrandomizer-customizer-catalog"] or nil
    local catalog = metadata ~= nil and metadata.data.entries or {}
    local kind = draft.exclusion_kind or "prototype"
    local class_choice = editor["randomizer-customizer-exclusion-class"]
    local selected_class = class_choice.tags.values[class_choice.selected_index]
    local query = string.lower(draft.exclusion_query or "")
    local choices = {}
    local seen = {}
    for _, entry in pairs(catalog) do
        local name = kind == "prototype" and entry.name or kind == "type" and entry.kind or entry[kind]
        if name ~= nil and can_exclude_class(draft.target, entry.class) and (kind ~= "prototype" or entry.class == selected_class) then
            local selector = kind == "prototype" and "prototype/" .. entry.kind .. "/" .. name or kind .. "/" .. name
            local caption = kind == "prototype" and (entry.caption or {
                "?",
                {entry.class .. "-name." .. name},
                text("identifier", name),
            }) or text("identifier", name)
            local translated = query ~= "" and translations.value(player, "customizer-exclusion:" .. selector, caption, name) or name
            if seen[selector] == nil and (string.find(string.lower(selector), query, 1, true) ~= nil or string.find(string.lower(translated), query, 1, true) ~= nil) then
                seen[selector] = true
                local display_caption = caption
                if kind == "prototype" then
                    display_caption = text("prototype-choice", caption, entry.kind)
                end
                table.insert(choices, {
                    selector = selector,
                    caption = display_caption,
                })
            end
        end
    end
    table.sort(choices, function(a, b) return a.selector < b.selector end)
    local values, captions = {}, {}
    for index, choice in pairs(choices) do
        if index <= 200 then
            table.insert(values, choice.selector)
            table.insert(captions, choice.caption)
        end
    end
    local list = editor["randomizer-customizer-exclusion-choices"]
    local old_selector = list.tags.values ~= nil and list.tags.values[list.selected_index] or nil
    list.items = captions
    list.tags = {
        action = "exclusion-choice",
        values = values,
    }
    list.selected_index = #values > 0 and 1 or 0
    for index, selector in pairs(values) do
        if selector == old_selector then list.selected_index = index end
    end
    editor["randomizer-customizer-exclusion-matches"].caption = text("exclusion-matches", #choices)
end

local function render_exclusions(editor, draft, width)
    local scope = model.exclusion_scope(draft)
    local heading = label(editor, text("exclusions"))
    heading.tooltip = text("exclusions-help")
    if legacy_tuning.targets[draft.target] ~= nil then
        local help = label(editor, text("help-exclude-" .. draft.target))
        help.style.single_line = false
        help.style.maximal_width = width
    end
    local kinds = {
        "prototype",
        "type",
        "group",
        "subgroup",
    }
    local items = {}
    local selected = 1
    for index, kind in pairs(kinds) do
        table.insert(items, text("exclude-" .. kind))
        if draft.exclusion_kind == kind then selected = index end
    end
    editor.add({
        type = "drop-down",
        name = "randomizer-customizer-exclusion-kind",
        items = items,
        selected_index = selected,
        tags = {
            action = "exclusion-kind",
            values = kinds,
        },
    })
    local metadata = prototypes ~= nil and prototypes.mod_data ~= nil and prototypes.mod_data["propertyrandomizer-customizer-catalog"] or nil
    local catalog = metadata ~= nil and metadata.data.entries or {}
    local classes, captions, seen = {}, {}, {}
    for _, class in pairs(prototype_selector_types) do
        if can_exclude_class(draft.target, class) then
            seen[class] = true
            table.insert(classes, class)
        end
    end
    local extra = {}
    for _, entry in pairs(catalog) do
        if seen[entry.class] == nil and can_exclude_class(draft.target, entry.class) then
            seen[entry.class] = true
            table.insert(extra, entry.class)
        end
    end
    table.sort(extra)
    for _, class in pairs(extra) do table.insert(classes, class) end
    local class_index = 1
    for index, class in pairs(classes) do
        table.insert(captions, {
            "?",
            {"propertyrandomizer-gui." .. class},
            text("identifier", class),
        })
        if draft.exclusion_class == class then class_index = index end
    end
    local selected_class = classes[class_index]
    local class_choice = editor.add({
        type = "drop-down",
        name = "randomizer-customizer-exclusion-class",
        items = captions,
        selected_index = #classes > 0 and class_index or 0,
        visible = (draft.exclusion_kind or "prototype") == "prototype",
        tags = {
            action = "exclusion-class",
            values = classes,
        },
    })
    class_choice.tooltip = text("exclusion-class")
    local native = false
    for _, class in pairs(prototype_selector_types) do
        if class == selected_class then native = true end
    end
    native = native and (draft.exclusion_kind or "prototype") == "prototype"
    if native then
        local choice = editor.add({
            type = "choose-elem-button",
            name = "randomizer-customizer-prototype-choice",
            elem_type = selected_class,
            tags = {action = "exclusion-prototype"},
        })
        if selected_class == draft.exclusion_class and draft.exclusion_value ~= nil then
            local lookup = prototypes[string.gsub(selected_class, "-", "_")]
            if lookup == nil or lookup[draft.exclusion_value] ~= nil then
                choice.elem_value = draft.exclusion_value
            else
                draft.exclusion_value = nil
            end
        end
    end
    local search = editor.add({
        type = "textfield",
        name = "randomizer-customizer-exclusion-search",
        text = draft.exclusion_query or "",
        tooltip = text("exclusion-search"),
        visible = not native,
        tags = {action = "exclusion-search"},
    })
    search.style.width = math.max(120, width - 24)
    local list = editor.add({
        type = "list-box",
        name = "randomizer-customizer-exclusion-choices",
        items = {},
        visible = not native,
        tags = {
            action = "exclusion-choice",
            values = {},
        },
    })
    list.style.width = math.max(120, width - 24)
    list.style.height = 120
    local note = label(editor, "", "randomizer-customizer-exclusion-matches")
    refresh_exclusion_choices(editor, draft)
    note.style.single_line = false
    note.style.maximal_width = width
    note.visible = not native
    button(editor, "exclude-selected")
    local selected_exclusions = {}
    for selector, _ in pairs(model.exclusions(draft, scope)) do
        table.insert(selected_exclusions, selector)
    end
    table.sort(selected_exclusions)
    for _, selector in pairs(selected_exclusions) do
        local row = flow(editor, nil, "horizontal")
        local caption = label(row, text("identifier", selector))
        caption.style.single_line = false
        caption.style.maximal_width = math.max(100, width - 100)
        row.add({
            type = "button",
            caption = text("remove-exclusion"),
            tags = {
                action = "remove-exclusion",
                selector = selector,
                scope = scope,
            },
        })
    end
    local inherited = model.inherited_exclusions(draft, scope)
    if inherited > 0 then label(editor, text("inherited-exclusions", inherited)) end
    if #selected_exclusions > 0 then button(editor, "clear-scope-exclusions") end
end

local function render_editor(root, draft)
    local editor = content_for(root)["randomizer-customizer-main"]["randomizer-customizer-editor"]
    editor.clear()
    local editor_width = root.tags.editor_width or 360
    if draft.target == nil then
        label(editor, text("no-results"))
        return
    end
    if draft.scope ~= "exclusions" then
        local title = label(editor, target_caption(draft.target))
        title.style.single_line = false
        title.style.maximal_width = editor_width
    end
    local setting = string.match(draft.target, "^setting/(.+)$")
    local caption
    local graph = legacy_tuning.targets[draft.target]
    if graph ~= nil then
        caption = {"mod-setting-description." .. graph.setting}
    elseif draft.scope == "exclusions" then
        caption = text("exclusions-description")
    elseif draft.target == "graph/all" then
        caption = text("graph-all-help")
    elseif setting ~= nil then
        caption = text("group-description", #customization.groups[setting])
    elseif spec[draft.target] ~= nil and spec[draft.target].category == "numerical" then
        caption = {
            "?",
            {"propertyrandomizer-tooltip." .. draft.target},
            text("individual-description"),
        }
    end
    if caption ~= nil then
        local description = label(editor, caption)
        description.style.single_line = false
        description.style.maximal_width = editor_width
    end
    if graph == nil and setting == nil and (spec[draft.target] == nil or spec[draft.target].category ~= "numerical") then
        render_exclusions(editor, draft, editor_width)
        return
    end
    local fields = model.fields(draft, draft.target)
    local controls = editor.add({
        type = "table",
        name = "randomizer-customizer-controls",
        column_count = 2,
    })
    local function add_choice(field, values)
        local graph_parameter = legacy_tuning.parameters[field]
        local field_setting = graph_parameter ~= nil and graph_parameter.setting or nil
        local field_name = field_setting ~= nil and {"mod-setting-name." .. field_setting} or text("field-" .. field)
        local help = field_setting ~= nil and {"mod-setting-description." .. field_setting} or text("help-" .. field)
        local field_label = label(controls, field_name)
        field_label.style.width = 130
        field_label.style.single_line = false
        field_label.tooltip = help
        local items = {text("inherit")}
        local selected = 1
        local choices = {}
        for _, value in pairs(values) do table.insert(choices, value) end
        if fields[field] ~= nil then
            local found = false
            for _, value in pairs(choices) do if value == fields[field] then found = true end end
            if not found then table.insert(choices, fields[field]) end
        end
        for index, value in pairs(choices) do
            table.insert(items, value_caption(field, value))
            if fields[field] == value then
                selected = index + 1
            end
        end
        local inherited, source = model.inherited(draft, draft.target, field, settings.startup)
        local inherited_caption = value_caption(field, inherited)
        if inherited == nil and field == "enabled" then
            inherited_caption = text("setting-level")
        end
        local choice = controls.add({
            type = "drop-down",
            name = "randomizer-customizer-field-" .. field,
            items = items,
            selected_index = selected,
            tags = {
                action = "field",
                target = draft.target,
                field = field,
                values = choices,
            },
            tooltip = {
                "",
                help,
                "\n\n",
                text("inherited-value", text("source-" .. source), inherited_caption),
            },
        })
        choice.style.width = math.max(120, editor_width - 160)
    end
    add_choice("enabled", {
        false,
        true,
    })
    if graph ~= nil then
        for _, field in pairs(graph.fields) do
            add_choice(field, legacy_tuning.parameters[field].values)
        end
    elseif setting ~= nil or spec[draft.target].tuning ~= false then
        for _, field in pairs(tuning.parameter_order) do
            add_choice(field, tuning.parameters[field].values)
        end
    else
        local note = label(editor, text("toggle-only"))
        note.style.single_line = false
        note.style.maximal_width = editor_width
    end
    button(editor, "reset-target", nil, "reset-target-tooltip")
    render_exclusions(editor, draft, editor_width)
end

local function render_targets(root, draft, keep_editor)
    local inheritance = content_for(root)["randomizer-customizer-inheritance"]
    if inheritance ~= nil then
        inheritance.visible = draft.scope == "settings" or draft.scope == "randomizations"
        inheritance.caption = text("inheritance")
    end
    local selectors = content_for(root)["randomizer-customizer-main"]["randomizer-customizer-selectors"]
    selectors["randomizer-customizer-group-filter"].visible = draft.scope == "randomizations"
    local selector = selectors["randomizer-customizer-targets"]
    selector.visible = draft.scope ~= "exclusions"
    selectors["randomizer-customizer-search-row"].visible = selector.visible
    if draft.scope == "exclusions" then
        draft.target = "all"
        selector.items = {}
        selector.tags = {
            action = "target",
            targets = {},
        }
        render_editor(root, draft)
        return
    end
    local player = game.players[root.player_index]
    local targets = model.targets(draft, function(id)
        return translations.value(player, "customizer:" .. id, target_caption(id), id)
    end)
    local items = {}
    local selected = 0
    for index, target in pairs(targets) do
        table.insert(items, target_caption(target))
        if draft.target == target then
            selected = index
        end
    end
    if selected == 0 and #targets > 0 then
        selected = 1
    end
    local previous_target = draft.target
    draft.target = targets[selected]
    selector.items = items
    selector.tags = {
        action = "target",
        targets = targets,
    }
    selector.selected_index = selected
    if keep_editor ~= true or draft.target ~= previous_target then
        render_editor(root, draft)
    end
end

local function size_contents(root, width, max_height)
    local content = content_for(root)
    root.style.maximal_width = math.floor(width)
    root["randomizer-customizer-scroll"].style.maximal_width = math.floor(width)
    -- Leave room for the scroll pane's padding and vertical scrollbar.
    width = math.max(240, math.floor(width - 24))
    local left_width = math.max(170, math.floor(width * 0.3))
    local editor_width = math.max(280, math.floor(width - left_width - 24))
    local tags = root.tags
    tags.editor_width = editor_width
    root.tags = tags
    local main = content["randomizer-customizer-main"]
    main["randomizer-customizer-selectors"].style.width = left_width
    for _, child in pairs(main["randomizer-customizer-selectors"].children) do
        child.style.width = left_width
    end
    local search_row = main["randomizer-customizer-selectors"]["randomizer-customizer-search-row"]
    search_row["randomizer-customizer-search"].style.maximal_width = left_width
    local editor = main["randomizer-customizer-editor"]
    editor.style.width = editor_width
    for _, child in pairs(editor.children) do
        if child.type == "label" then
            child.style.single_line = false
            child.style.maximal_width = editor_width
        elseif child.name == "randomizer-customizer-exclusion-search" or child.name == "randomizer-customizer-exclusion-choices" then
            child.style.width = math.max(120, editor_width - 24)
        end
    end
    local controls = editor["randomizer-customizer-controls"]
    if controls ~= nil then
        for _, child in pairs(controls.children) do
            if child.type == "drop-down" then
                child.style.width = math.max(120, editor_width - 160)
            end
        end
    end
    for _, child in pairs(content.children) do
        if child.type == "label" then
            child.style.single_line = false
            child.style.maximal_width = math.floor(width)
        end
    end
    root.style.maximal_height = max_height
    root["randomizer-customizer-export-row"].style.width = width
    output_for(root).style.maximal_width = width
    root["randomizer-customizer-copy-help"].style.maximal_width = width
    content["randomizer-customizer-import-panel"]["randomizer-customizer-import-text"].style.width = math.floor(width)
end

customizer.resize = function(root, width, height)
    if root.tags.layout_version ~= layout_version then
        customizer.create(root.parent, root.player_index)
    end
    size_contents(root, width, math.max(100, math.floor(height - 100)))
end

customizer.create = function(pane, player_index)
    local draft = draft_for(player_index)
    local root = pane["randomizer-customizer-flow"]
    if root ~= nil and root.tags.layout_version == layout_version then
        render_targets(root, draft)
        render_output(root, draft)
        return root
    end
    local saved_width, saved_height
    if root == nil then
        local tab = pane.add({
            type = "tab",
            name = "randomizer-customizer-tab",
            caption = text("tab"),
        })
        root = flow(pane, "randomizer-customizer-flow")
        root.style.horizontally_stretchable = true
        root.style.vertically_stretchable = true
        pane.add_tab(tab, root)
    else
        -- Earlier layouts capped the scroll pane at the space available for the whole tab.
        saved_width = root.style.maximal_width
        saved_height = root["randomizer-customizer-scroll"].style.maximal_height
        root.clear()
    end
    root.tags = {layout_version = layout_version}
    local scroll = root.add({
        type = "scroll-pane",
        name = "randomizer-customizer-scroll",
        horizontal_scroll_policy = "auto",
        vertical_scroll_policy = "auto",
    })
    scroll.style.horizontally_stretchable = true
    scroll.style.vertically_stretchable = true
    scroll.style.vertically_squashable = true
    local content = flow(scroll, "randomizer-customizer-content")
    label(content, text("intro"))
    label(content, text("inheritance"), "randomizer-customizer-inheritance")
    local main = flow(content, "randomizer-customizer-main", "horizontal")
    local selectors = flow(main, "randomizer-customizer-selectors")
    local scope_choice = selectors.add({
        type = "drop-down",
        name = "randomizer-customizer-scope",
        items = {
            text("groups"),
            text("individuals"),
            text("graphs"),
            text("prototype-exclusions"),
        },
        selected_index = 1,
        tags = {action = "scope"},
    })
    for index, scope in pairs(scopes) do
        if scope == draft.scope then scope_choice.selected_index = index end
    end
    local group_names = {}
    for name, _ in pairs(customization.groups) do
        table.insert(group_names, name)
    end
    table.sort(group_names)
    local filter_items = {text("all-groups")}
    local filter_values = {""}
    local filter_index = 1
    for _, name in pairs(group_names) do
        table.insert(filter_items, {"mod-setting-name." .. name})
        table.insert(filter_values, name)
        if draft.group == name then
            filter_index = #filter_values
        end
    end
    table.insert(filter_items, text("ungrouped"))
    table.insert(filter_values, "ungrouped")
    if draft.group == "ungrouped" then
        filter_index = #filter_values
    end
    selectors.add({
        type = "drop-down",
        name = "randomizer-customizer-group-filter",
        items = filter_items,
        selected_index = filter_index,
        tags = {
            action = "group-filter",
            values = filter_values,
        },
    })
    local search_row = flow(selectors, "randomizer-customizer-search-row", "horizontal")
    search_row.style.vertical_align = "center"
    local search_icon = search_row.add({
        type = "sprite",
        sprite = "utility/search",
    })
    search_icon.style.size = 20
    search_icon.style.stretch_image_to_widget_size = true
    local search = search_row.add({
        type = "textfield",
        name = "randomizer-customizer-search",
        text = draft.query,
        tooltip = text("search"),
        tags = {action = "search"},
    })
    search.style.horizontally_stretchable = true
    search.style.horizontally_squashable = true
    local targets = selectors.add({
        type = "list-box",
        name = "randomizer-customizer-targets",
    })
    targets.style.height = 220
    flow(main, "randomizer-customizer-editor")
    label(content, "", "randomizer-customizer-summary")
    local actions = flow(content, nil, "horizontal")
    button(actions, "toggle-import", "show-import")
    button(actions, "clear", nil, "clear-tooltip")
    local import_panel = flow(content, "randomizer-customizer-import-panel")
    import_panel.visible = draft.import_open
    local import_text = import_panel.add({
        type = "text-box",
        name = "randomizer-customizer-import-text",
        text = draft.import_text,
        tags = {action = "import-text"},
    })
    import_text.word_wrap = true
    import_text.style.height = 56
    local import_actions = flow(import_panel, "randomizer-customizer-import-actions", "horizontal")
    button(import_actions, "import").enabled = has_import_text(draft)
    button(import_actions, "load-startup")
    label(content, "", "randomizer-customizer-status")
    label(content, "", "randomizer-customizer-preserved-warning")

    label(root, text("output"))
    local export_row = flow(root, "randomizer-customizer-export-row", "horizontal")
    export_row.style.horizontally_stretchable = true
    local output = export_row.add({
        type = "text-box",
        name = "randomizer-customizer-output",
    })
    output.read_only = true
    output.word_wrap = true
    output.style.height = 54
    output.style.horizontally_stretchable = true
    output.style.horizontally_squashable = true
    button(export_row, "select-string")
    label(root, text("copy-help"), "randomizer-customizer-copy-help").style.single_line = false
    render_targets(root, draft)
    render_output(root, draft)
    if saved_width ~= nil and saved_height ~= nil and saved_width > 0 and saved_height > 0 then
        size_contents(root, saved_width, saved_height)
    end
    return root
end

-- A saved panel can dispatch an old button event before the player reopens it.
local function event_context(event)
    local root = root_for(event.element)
    if root == nil then return end
    if root.tags.layout_version ~= layout_version then
        customizer.create(root.parent, event.player_index)
        return root
    end
    return root, draft_for(event.player_index)
end

customizer.on_selection_changed = function(event)
    local root, draft = event_context(event)
    if draft == nil then return root ~= nil end
    local tags = event.element.tags
    local index = event.element.selected_index
    if tags.action == "scope" then
        draft.scope = scopes[index]
        draft.target = nil
        render_targets(root, draft)
    elseif tags.action == "group-filter" then
        draft.group = tags.values[index] or ""
        render_targets(root, draft)
    elseif tags.action == "target" then
        draft.target = tags.targets[index]
        render_editor(root, draft)
    elseif tags.action == "exclusion-kind" then
        draft.exclusion_kind = tags.values[index]
        render_editor(root, draft)
    elseif tags.action == "exclusion-class" then
        draft.exclusion_class = tags.values[index]
        draft.exclusion_value = nil
        render_editor(root, draft)
    elseif tags.action == "field" then
        local value
        if index > 1 then
            if tags.field == "enabled" then
                value = index == 3
            else
                value = (tags.values or tuning.parameters[tags.field].values)[index - 1]
            end
        end
        model.set(draft, tags.target, tags.field, value)
        draft.message = nil
        render_editor(root, draft)
        render_output(root, draft)
    end
    return true
end

customizer.on_text_changed = function(event)
    local root, draft = event_context(event)
    if draft == nil then return root ~= nil end
    if event.element.tags.action == "search" then
        draft.query = event.element.text
        render_targets(root, draft)
    elseif event.element.tags.action == "exclusion-search" then
        draft.exclusion_query = event.element.text
        refresh_exclusion_choices(event.element.parent, draft)
    elseif event.element.tags.action == "import-text" then
        draft.import_text = event.element.text
        local actions = event.element.parent["randomizer-customizer-import-actions"]
        actions["randomizer-customizer-import"].enabled = has_import_text(draft)
    end
    return true
end

customizer.on_click = function(event)
    local root, draft = event_context(event)
    if draft == nil then return root ~= nil end
    local content = content_for(root)
    local action = event.element.tags.action
    if action == "exclude-selected" then
        local editor = content["randomizer-customizer-main"]["randomizer-customizer-editor"]
        local choices = editor["randomizer-customizer-exclusion-choices"]
        local selector = choices.tags.values[choices.selected_index]
        local prototype_choice = editor["randomizer-customizer-prototype-choice"]
        if prototype_choice ~= nil then
            selector = prototype_choice.elem_value ~= nil and "prototype/" .. prototype_choice.elem_type .. "/" .. prototype_choice.elem_value or nil
            draft.exclusion_class = prototype_choice.elem_type
            draft.exclusion_value = prototype_choice.elem_value
        end
        if selector ~= nil then model.exclude(draft, model.exclusion_scope(draft), selector, true) end
        render_editor(root, draft)
        render_output(root, draft)
    elseif action == "remove-exclusion" then
        model.exclude(draft, event.element.tags.scope or model.exclusion_scope(draft), event.element.tags.selector, false)
        render_editor(root, draft)
        render_output(root, draft)
    elseif action == "clear-scope-exclusions" then
        model.reset_exclusions(draft, model.exclusion_scope(draft))
        render_editor(root, draft)
        render_output(root, draft)
    elseif action == "select-string" then
        local output = output_for(root)
        output.focus()
        output.select_all()
    elseif action == "toggle-import" then
        draft.import_open = not draft.import_open
        content["randomizer-customizer-import-panel"].visible = draft.import_open
    elseif action == "reset-target" or action == "clear" then
        if action == "reset-target" then
            model.reset(draft, draft.target)
        else
            model.reset(draft)
        end
        draft.message = nil
        render_editor(root, draft)
        render_output(root, draft)
    elseif action == "import" or action == "load-startup" then
        if action == "import" and not has_import_text(draft) then return true end
        local source_text = action == "load-startup" and settings.startup["propertyrandomizer-overrides"].value or draft.import_text
        local ok, _, warnings = model.import(draft, source_text)
        if ok == true then
            draft.message = text("imported")
            render_targets(root, draft)
        else
            draft.message = {
                "",
                text("invalid-import"),
                "\n",
                localised_text.join(warnings, "\n"),
            }
        end
        render_output(root, draft)
    end
    return true
end

-- Captions translate directly; refresh filtering when asynchronous search text arrives.
customizer.on_elem_changed = function(event)
    local root, draft = event_context(event)
    if draft == nil then return root ~= nil end
    if event.element.tags.action == "exclusion-prototype" then
        draft.exclusion_class = event.element.elem_type
        draft.exclusion_value = event.element.elem_value
    end
    return true
end

customizer.refresh_translations = function(player_index)
    local player = game.players[player_index]
    local panel = player ~= nil and player.gui.screen["randomizer-main-panel"] or nil
    local pane = panel ~= nil and panel["randomizer-main-tabbed-pane"] or nil
    local root = pane ~= nil and pane["randomizer-customizer-flow"] or nil
    if root ~= nil then
        local draft = draft_for(player_index)
        if root.tags.layout_version ~= layout_version then
            customizer.create(pane, player_index)
            return
        end
        if draft.scope ~= "exclusions" and draft.query ~= "" then
            render_targets(root, draft, true)
        end
        if (draft.exclusion_query or "") ~= "" then
            local editor = content_for(root)["randomizer-customizer-main"]["randomizer-customizer-editor"]
            if editor["randomizer-customizer-exclusion-choices"] ~= nil then
                refresh_exclusion_choices(editor, draft)
            end
        end
    end
end

return customizer
