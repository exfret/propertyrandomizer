-- Numerical startup setting groups shared by tuning and prototype exclusions.
local spec = require("src/config/spec")

local groups = {members = {}}

groups.setting_name = function(info)
    if type(info.setting) == "table" then
        return info.setting.name
    elseif type(info.setting) == "string" and info.setting ~= "none" then
        return info.setting
    end
end

for id, info in pairs(spec) do
    local name = groups.setting_name(info)
    if info.category == "numerical" and name ~= nil then
        groups.members[name] = groups.members[name] or {}
        table.insert(groups.members[name], id)
    end
end
for _, members in pairs(groups.members) do
    table.sort(members)
end

return groups
