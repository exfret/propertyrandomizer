local pipe_conns = {}

-- Returns a table of all possible pipe connections: one per edge tile, since connection points of one entity can't share positions (types/FluidBox.html, pipe_connections)
-- A corner tile gets its north or south side; its east or west side is only used when the prototype already has a connection there
pipe_conns.get_possible_pipe_connections = function (prototype)
    if not prototype.collision_box then return {} end
    local connections = {}
    local top_left = prototype.collision_box.top_left or prototype.collision_box[1]
    local bottom_right = prototype.collision_box.bottom_right or prototype.collision_box[2]
    local width = math.ceil((bottom_right.x or bottom_right[1]) - (top_left.x or top_left[1])) - 1
    local height = math.ceil((bottom_right.y or bottom_right[2]) - (top_left.y or top_left[2])) - 1
    local shift = {
      x = -width / 2,
      y = -height / 2,
    }
    for x = 0, width do
      connections[#connections+1] = {position = {x + shift.x,  shift.y}, direction = defines.direction.north}
      connections[#connections+1] = {position = {x + shift.x, -shift.y}, direction = defines.direction.south}
    end
    for y = 1, height - 1 do
      connections[#connections+1] = {position = { shift.x, y + shift.y}, direction = defines.direction.west}
      connections[#connections+1] = {position = {-shift.x, y + shift.y}, direction = defines.direction.east}
    end
    return connections
end

-- Returns the possible pipe connections (see get_possible_pipe_connections) that don't clash with the prototype's own connections
-- Every existing pipe or heat connection takes its whole tile, whichever way it faces: FluidBox::pipe_connections says an entity's connection points can't share positions, and two on one corner tile facing north and west did connect (checked headless on 2.1.20) but only one of them got its arrow and fluid icon in alt mode
-- Connections given by positions (which move with the entity's direction) take the tile of their first position
pipe_conns.get_available_pipe_connections = function(prototype, ignore_energy_source)
    ignore_energy_source = ignore_energy_source or false

    -- Positions of taken tiles
    local taken_tiles = {}

    local function add_to_taken(pipe_conn)
        if pipe_conn.position ~= nil then
            table.insert(taken_tiles, pipe_conn.position)
        end
        if pipe_conn.positions ~= nil then
            table.insert(taken_tiles, pipe_conn.positions[1])
        end
    end
    local function add_tile_to_taken(connection)
        if connection.position ~= nil then
            table.insert(taken_tiles, connection.position)
        end
    end

    for _, property_name in pairs({"fluid_box", "output_fluid_box", "input_fluid_box", "fuel_fluid_box", "oxidizer_fluid_box"}) do
        if prototype[property_name] ~= nil then
            for _, pipe_conn in pairs(prototype[property_name].pipe_connections) do
                add_to_taken(pipe_conn)
            end
        end
    end
    if prototype.fluid_boxes ~= nil then
        for _, fluid_box in pairs(prototype.fluid_boxes) do
            for _, pipe_conn in pairs(fluid_box.pipe_connections) do
                add_to_taken(pipe_conn)
            end
        end
    end
    if prototype.heat_buffer ~= nil and prototype.heat_buffer.connections ~= nil then
        for _, connection in pairs(prototype.heat_buffer.connections) do
            add_tile_to_taken(connection)
        end
    end
    if not ignore_energy_source then
        if prototype.energy_source ~= nil then
            if prototype.energy_source.type == "fluid" then
                for _, fluid_box_type in pairs({"fluid_box", "output_fluid_box"}) do
                    if prototype.energy_source[fluid_box_type] ~= nil then
                        for _, pipe_conn in pairs(prototype.energy_source[fluid_box_type].pipe_connections) do
                            add_to_taken(pipe_conn)
                        end
                    end
                end
            elseif prototype.energy_source.type == "heat" then
                if prototype.energy_source.connections ~= nil then
                    for _, connection in pairs(prototype.energy_source.connections) do
                        add_tile_to_taken(connection)
                    end
                end
            end
        end
    end

    -- Positions can be {x, y} or {x = x, y = y} (MapPosition)
    local function same_tile(a, b)
        return math.abs((a.x or a[1]) - (b.x or b[1])) < 1 and math.abs((a.y or a[2]) - (b.y or b[2])) < 1
    end

    local connections = pipe_conns.get_possible_pipe_connections(prototype)

    local available_connections = {}
    for _, connection in pairs(connections) do
        local doesnt_collide = true
        for _, position in pairs(taken_tiles) do
            if same_tile(position, connection.position) then
                doesnt_collide = false
            end
        end
        if doesnt_collide then
            table.insert(available_connections, connection)
        end
    end
    return available_connections
end

return pipe_conns