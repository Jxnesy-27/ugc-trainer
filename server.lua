-- The half of the trainer that decides. Nobody gets a menu without permission,
-- and everything that moves a player or changes the world is checked again
-- here each time. What a player does to themselves and their own vehicle runs
-- in their game (client.lua).
--
-- Permissions: "command.trainer" is the whole menu. For a part of it, grant
-- "command.trainer.player", ".teleport", ".vehicles", ".weapons", ".money",
-- ".world" or ".dev", or
-- deny one of them to somebody who has the rest.

local SECTIONS = { "player", "teleport", "vehicles", "weapons", "money", "world", "dev" }
local MAX_PLACES = 20
local MAX_FAVOURITES = 60
local MAX_NAME = 32       -- characters in a place's name
local FARTHEST = 20000.0  -- metres from the middle of the map
local ANSWER_MS = 1500    -- longest a player's game may take to say where it is
local STEP_MS = 100

local online = {}   -- player id -> { pos, inWorld }
local staff = {}    -- player id -> the sections their menu has, as text
local back = {}     -- player id -> where they were before the last teleport
local world = { speed = 30, frozen = false } -- as this menu last set it

-- A null from the network isn't nil, and a number may be nan or endless.
local function number(v)
    return math.type(v) and v == v and math.abs(v) <= FARTHEST and v + 0.0 or nil
end

local function position(p)
    if type(p) == "table" then
        local x, y, z = number(p.x), number(p.y), number(p.z)
        return x and y and z and { x = x, y = y, z = z } or nil
    end
end

local function may(player, section)
    return Permissions.has(player, "command.trainer." .. section)
end

local function sectionsOf(player)
    local list = {}
    for _, section in ipairs(SECTIONS) do
        if may(player, section) then
            list[#list + 1] = section
        end
    end
    return list
end

-- Servers from before Players.name still get a menu.
local function nameOf(player)
    return Players.name and Players.name(player) or ("Player %d"):format(player)
end

local function tell(player, text, bad)
    Net.toClient(player, "trainer:told", text, bad == true)
end

local function known(player)
    online[player] = online[player] or {}
    return online[player]
end

-- What a player keeps between visits ----------------------------------------

local function load(player)
    local identity = Players.identity(player)
    local ok, record = pcall(function()
        local text = identity and Storage.get(identity)
        return text and Json.decode(text)
    end)
    if not ok then
        Log.warn("a player's saved places can't be read: " .. tostring(record))
    end
    record = ok and type(record) == "table" and record or {}
    local kept = { places = {}, favourites = {} }
    for _, p in ipairs(type(record.places) == "table" and record.places or {}) do
        local pos = position(p)
        if pos and type(p.name) == "string" then
            pos.name = p.name
            table.insert(kept.places, pos)
        end
    end
    for _, model in ipairs(type(record.favourites) == "table" and record.favourites or {}) do
        if type(model) == "string" then
            table.insert(kept.favourites, model)
        end
    end
    return kept
end

-- Whether it was saved.
local function save(player, kept)
    local ok, err = pcall(function()
        Storage.set(assert(Players.identity(player), "they have left"), Json.encode(kept))
    end)
    if not ok then
        Log.warn("a player's saved places can't be saved: " .. tostring(err))
    end
    return ok
end

-- Removes `value` from a list of names, or of things with one.
local function drop(list, value)
    for i, item in ipairs(list) do
        if item == value or type(item) == "table" and item.name == value then
            return table.remove(list, i)
        end
    end
end

-- The menu -------------------------------------------------------------------

local function playersFor(player)
    local list = {}
    for id, about in pairs(online) do
        if id ~= player then
            list[#list + 1] = { id = id, name = nameOf(id), pos = about.pos }
        end
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return list
end

local function open(player)
    local sections = sectionsOf(player)
    if #sections == 0 then
        staff[player] = nil
        return
    end
    staff[player] = table.concat(sections, " ")
    Net.toClient(player, "trainer:open", sections, world)
    Net.toClient(player, "trainer:kept", load(player))
    if may(player, "teleport") then
        Net.toClient(player, "trainer:players", playersFor(player))
    end
end

Commands.register {
    name = "trainer",
    help = "Open the trainer menu",
    restricted = true,
    run = function(ctx)
        if ctx.source == 0 then
            return Log.warn("/trainer can only be used by a player")
        end
        open(ctx.source)
    end,
}

-- The key. Players without permission hear nothing: it isn't for them.
Net.expose("trainer:ask", { args = {}, rate = "2/s" })
Events.on("trainer:ask", function(ctx)
    open(ctx.source)
end)

Net.expose("trainer:listPlayers", { args = {}, rate = "1/s" })
Events.on("trainer:listPlayers", function(ctx)
    if may(ctx.source, "teleport") then
        Net.toClient(ctx.source, "trainer:players", playersFor(ctx.source))
    end
end)

-- /character belongs to the spawn resource, and is open to everyone.
Net.expose("trainer:character", { args = {}, rate = "1/s" })
Events.on("trainer:character", function(ctx)
    if may(ctx.source, "player") then
        Commands.execute(ctx.source, "character")
    end
end)

-- Teleporting ----------------------------------------------------------------

local asked, questions = {}, 0

-- Where a player is now, from their own game, or where the server last had
-- them. Waits. Nil if they aren't in the world.
local function whereIs(player)
    if not online[player] or not online[player].inWorld then
        return nil
    end
    questions = questions + 1
    local question, id = { player = player }, questions
    asked[id] = question
    Net.toClient(player, "trainer:where", id)
    for _ = 1, ANSWER_MS // STEP_MS do
        Thread.sleep(STEP_MS)
        if question.pos or not online[player] then
            break
        end
    end
    asked[id] = nil
    return online[player] and (question.pos or online[player].pos)
end

Net.expose("trainer:here", { args = { "integer", "table" }, rate = "20/s" })
Events.on("trainer:here", function(ctx, id, pos)
    local question = asked[id]
    if question and question.player == ctx.source then
        question.pos = position(pos)
    end
end)

local function move(by, player, pos)
    Log.info(("player %d teleports player %d to %.1f, %.1f, %.1f"):format(by, player, pos.x, pos.y, pos.z))
    Players.teleport(player, { x = pos.x, y = pos.y, z = pos.z })
end

-- Beside somebody, not inside them.
local function beside(pos)
    return { x = pos.x + 1.0, y = pos.y, z = pos.z }
end

-- Each returns what went wrong, or nothing.
local trips = {}

function trips.waypoint(player)
    Exports.teleport.travel(player)
end

function trips.coords(player, to)
    local x, y = number(type(to) == "table" and to.x), number(type(to) == "table" and to.y)
    if not x or not y then
        return "Those coordinates aren't on the map."
    end
    local pos = position(to)
    if not pos then
        return Exports.teleport.travel(player, { x = x, y = y })
    end
    move(player, player, pos)
    tell(player, ("Teleported to %.1f, %.1f, %.1f."):format(pos.x, pos.y, pos.z))
end

function trips.player(player, other)
    local pos = other ~= player and whereIs(other)
    if not pos or not online[player] then
        return "They aren't in the world."
    end
    move(player, player, beside(pos))
    tell(player, ("Teleported to %s."):format(nameOf(other)))
end

function trips.bring(player, other)
    local pos = other ~= player and whereIs(player)
    if not pos or not online[other] or not online[other].inWorld then
        return "They aren't in the world."
    end
    move(player, other, beside(pos))
    tell(player, ("Brought %s to you."):format(nameOf(other)))
end

function trips.place(player, name)
    for _, place in ipairs(load(player).places) do
        if place.name == name then
            move(player, player, place)
            return tell(player, ("Teleported to %s."):format(name))
        end
    end
    return "That place isn't saved any more."
end

function trips.back(player, _, before)
    if not before then
        return "You haven't teleported yet."
    end
    move(player, player, before)
    tell(player, "Back where you were.")
end

-- `from` is where they say they are, to go back to: with the menu they could
-- go anywhere anyway.
Net.expose("trainer:teleport", { args = { "string", "any", "table" }, rate = "2/s" })
Events.on("trainer:teleport", function(ctx, kind, to, from)
    local player, trip = ctx.source, trips[kind]
    if not trip or not may(player, "teleport") then
        return
    end
    local before = back[player]
    local problem = trip(player, to, before)
    if problem then
        tell(player, problem, true)
    elseif kind ~= "bring" and online[player] then
        back[player] = position(from) or before
    end
end)

Net.expose("trainer:place", { args = { "string", "string", "table?" }, rate = "2/s" })
Events.on("trainer:place", function(ctx, what, name, at)
    local player = ctx.source
    if not may(player, "teleport") then
        return
    end
    name = name:gsub("%c", ""):match("^%s*(.-)%s*$")
    local length = utf8.len(name)
    if not length or length == 0 or length > MAX_NAME then
        return tell(player, ("Give the place a name of up to %d characters."):format(MAX_NAME), true)
    end
    local kept, pos = load(player), position(at)
    drop(kept.places, name)
    if what == "save" and pos then
        if #kept.places >= MAX_PLACES then
            return tell(player, ("You can save %d places. Remove one first."):format(MAX_PLACES), true)
        end
        pos.name = name
        table.insert(kept.places, 1, pos)
    elseif what ~= "remove" then
        return
    end
    if not save(player, kept) then
        return tell(player, "Couldn't save that.", true)
    end
    Net.toClient(player, "trainer:kept", kept)
    tell(player, (what == "save" and "Saved %s." or "Removed %s."):format(name))
end)

-- Vehicles -------------------------------------------------------------------

Net.expose("trainer:favourite", { args = { "string", "boolean" }, rate = "4/s" })
Events.on("trainer:favourite", function(ctx, model, on)
    local player = ctx.source
    if not may(player, "vehicles") or #model > 64 or not model:match("^[%w_]+$") then
        return
    end
    local kept = load(player)
    drop(kept.favourites, model)
    if on then
        table.insert(kept.favourites, model)
    end
    local problem
    if #kept.favourites > MAX_FAVOURITES then
        problem = ("You can have %d favourites. Remove one first."):format(MAX_FAVOURITES)
    elseif not save(player, kept) then
        problem = "Couldn't save that."
    end
    if problem then
        tell(player, problem, true)
        kept = load(player)
    end
    Net.toClient(player, "trainer:kept", kept)
end)

-- The world ------------------------------------------------------------------

local function labelOf(list, value)
    for _, c in ipairs(list) do
        if c[2] == value then
            return c[1]
        end
    end
end

-- Each returns what to tell whoever did it, or nothing for a bad value.
local changes = {}

function changes.time(minutes)
    if math.type(minutes) == "integer" and minutes >= 0 and minutes < 1440 then
        World.setTime(minutes // 60, minutes % 60)
        return ("Time set to %02d:%02d."):format(minutes // 60, minutes % 60)
    end
end

function changes.frozen(on)
    if type(on) == "boolean" then
        world.frozen = on
        World.setTimeRate(on and 0 or world.speed)
        return on and "The clock has stopped." or "The clock is running."
    end
end

function changes.speed(rate)
    local label = labelOf(CONFIG.clockSpeeds, rate)
    if label then
        world.speed = rate
        if not world.frozen then
            World.setTimeRate(rate)
        end
        return ("Clock speed set to %s."):format(label)
    end
end

function changes.weather(name)
    local label = labelOf(CONFIG.weathers, name)
    if label then
        world.weather = name
        World.setWeather(name)
        return ("Weather set to %s."):format(label:lower())
    end
end

Net.expose("trainer:world", { args = { "string", "any" }, rate = "4/s" })
Events.on("trainer:world", function(ctx, what, value)
    local change = may(ctx.source, "world") and changes[what]
    local text = change and change(value)
    if text then
        Log.info(("player %d: %s"):format(ctx.source, text))
        -- Everyone with the menu sees the same world.
        for player in pairs(staff) do
            Net.toClient(player, "trainer:world", world)
        end
        tell(ctx.source, text)
    end
end)

-- Who is here ----------------------------------------------------------------

Events.on("player:joining", function(_, player)
    known(player)
end)

-- Their client half started. It is also how a restarted trainer learns who is
-- on; that they are in the world comes with their next checkpoint.
Net.expose("trainer:ready", { args = {}, rate = "1/s" })
Events.on("trainer:ready", function(ctx)
    known(ctx.source)
end)

Events.on("player:spawned", function(_, player)
    known(player).inWorld = true
end)

Events.on("player:checkpoint", function(_, player, pos)
    local about = known(player)
    about.pos, about.inWorld = position(pos), true
    -- What they lost since the menu opened stops working in their game too.
    if staff[player] then
        local sections = sectionsOf(player)
        local now = table.concat(sections, " ")
        if now ~= staff[player] then
            staff[player] = now ~= "" and now or nil
            Net.toClient(player, "trainer:sections", sections)
        end
    end
end)

Events.on("player:dropped", function(_, player)
    online[player], staff[player], back[player] = nil, nil, nil
end)
