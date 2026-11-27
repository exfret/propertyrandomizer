local derandomizer = {}

derandomizer.add_usage = function(element)
    local used = 0
    for _, _ in pairs(storage.already_derandomized) do
        used = used + 1
    end
    element.add({
        type = "label",
        name = "randomizer-explorer-derandomizer-amount",
        caption = {
            "propertyrandomizer-gui.derandomizations-used",
            "white",
            tostring(used),
        },
    })
end

derandomizer.reset = function(element)
    element.add({
        type = "label",
        name = "randomizer-explorer-derandomizer-prot",
        caption = {"propertyrandomizer-gui.select-derandomizer"},
    })
    derandomizer.add_usage(element)
end

return derandomizer
