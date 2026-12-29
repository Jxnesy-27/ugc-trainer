-- The half of the trainer that does things to this player and their vehicle.
-- The server (server.lua) opens the menu and says which sections it has. What
-- the menu shows is always `state`, sent to the page after each change.

local HOLD_MS = 250        -- how often what is on is put back on
local LIVE_MS = 500        -- how often an open menu is brought up to date
local FULL_HEALTH = 1000.0 -- of an engine or a body
local DRIVER = -1
local LEAVE_AT_ONCE = 16   -- TASK_LEAVE_ANY_VEHICLE: out without the animation
local MOST_NAMES = 40      -- names shown at once, the nearest first

local shown = false
local opened = false       -- the page exists
local sections = {}        -- name -> true
local last                 -- the last vehicle spawned here
local tuned                -- the vehicle the vehicle switches are on
local flying, land         -- the freecam while it is on, and its end (below)

local state = {
    on = { seat = true, replace = true }, -- switches, by name
    wanted = "normal",     -- "normal", "locked" or "off"
    level = 0,             -- stars: those locked, or those the game has now
    run = 1.0,
    power = 1.0,
    range = 50,            -- how far away names are shown, in metres
}

local function send(kind, data)
    if opened then
        data.type = kind
        UI.send(data)
    end
end

local function say(text, bad)
    send("said", { text = text, bad = bad == true })
end

-- Whether `fn` ran. A native this game build doesn't take is logged, once for
-- each `what`, rather than ending the rest.
local warned = {}
local function try(what, fn)
    local ok, err = pcall(fn)
    if not ok and not warned[what] then
        warned[what] = true
        Log.warn(("%s: %s"):format(what, tostring(err)))
    end
    return ok
end

local function me()
    return PLAYER.PlayerPedId()
end

local function whereAmI()
    local at = ENTITY.GetEntityCoords(me(), true)
    return { x = at.x, y = at.y, z = at.z }
end

-- The vehicle the player drives, or nil.
local function driven()
    local ped = me()
    if PED.IsPedInAnyVehicle(ped, false, false, false) then
        local car = PED.GetVehiclePedIsUsing(ped, false)
        if VEHICLE.GetPedInVehicleSeat(car, DRIVER) == ped then
            return car
        end
    end
end

-- What vehicles are called (NAMES is the vehicles resource's) ----------------

local vehicles, byKey, byName = {}, {}, {}
for i, row in ipairs(NAMES) do
    local about = { model = row[1], label = row[2] or row[1], brand = row[3], kind = row[4] }
    vehicles[i] = about
    byKey[Hash.modelKey(row[1])] = about
    byName[row[1]:lower()] = about
end

-- The model name of any entity, or its key where the name isn't known. Ped
-- names take a moment to work out, so only once they are needed.
local pedNames
local function modelName(entity)
    if not pedNames then
        pedNames = {}
        for name in PEDS:gmatch("%S+") do
            pedNames[Hash.modelKey(name)] = name
        end
    end
    local key = ENTITY.GetEntityModel(entity)
    return byKey[key] and byKey[key].model or pedNames[key] or ("0x%016X"):format(key), key
end

-- Wanted level ---------------------------------------------------------------

local function stars()
    return PLAYER.GetPlayerWantedLevel(me())
end

local LAW_FACTION = Hash.joaat("law")
local absolve = _UNNAMED.N_0x86C2F731EA528E4D       -- _ABSOLVE_PED_CRIMES
local forgetCrimes = _UNNAMED.N_0xD2E370F78B14A944  -- _CLEAR_PED_CRIMES_FOR_FACTION

-- The stars and the crimes behind them, as the game's own scripts do it: with
-- the crimes still on record the stars can come straight back.
local function clearStars()
    local ped = me()
    PLAYER.ClearPlayerWantedLevel(ped)
    try("the law forgetting crimes", function() forgetCrimes(ped, LAW_FACTION, 0) end)
    try("absolving crimes", function() absolve(ped, 0, ped) end)
end

local function setStars(level)
    local now = stars()
    if level == 0 or now > level then
        clearStars()
        now = 0
    end
    if now < level then
        PLAYER.ViRaisePlayerWantedLevel(me(), level)
    end
end

-- Never wanted: no stars are allowed at all. `most` is how many were, to put
-- back afterwards.
local most

local function forbidStars()
    local allowed = PLAYER.GetMaxWantedLevel()
    if allowed > 0 then
        most = allowed
        PLAYER.SetMaxWantedLevel(0)
    end
    if stars() > 0 then
        clearStars()
    end
end

local function allowStars()
    clearStars() -- what was done meanwhile stays forgiven
    PLAYER.SetDisablePlayerWantedLevel(me(), false)
    PLAYER.SetMaxWantedLevel(most or 5)
    most = nil
end

local function holdStars()
    if state.wanted == "locked" then
        if stars() ~= state.level then
            setStars(state.level)
        end
    elseif state.wanted == "off" then
        forbidStars()
    end
end

local function setWanted(mode)
    if state.wanted == "off" and mode ~= "off" then
        allowStars()
    end
    -- What the game has now is what gets locked.
    state.level = mode == "off" and 0 or stars()
    state.wanted = mode
    holdStars()
end

-- Switches -------------------------------------------------------------------

local function mend(car)
    VEHICLE.SetVehicleFixed(car)
    VEHICLE.SetVehicleEngineHealth(car, FULL_HEALTH)
end

local function clean(car)
    VEHICLE.SetVehicleDirtLevel(car, 0.0)
end

-- 0 to 100.
local function condition(car)
    local least = math.min(VEHICLE.GetVehicleEngineHealth(car), VEHICLE.GetVehicleBodyHealth(car))
    return math.max(0, math.min(100, math.floor(least * 100 / FULL_HEALTH + 0.5)))
end

-- What each switch does, to the player or the vehicle they drive: called with
-- true again and again while it is on, since the game and a change of
-- character undo them, and once with false. The others are only read: `test`
-- fails where one can't work, and `prefer` ones outlive the permission.
local SWITCHES = {
    god = { label = "God mode", section = "player", apply = function(on)
        ENTITY.SetEntityInvincible(me(), on)
    end },
    ignore = { label = "Police ignore you", section = "player", apply = function(on)
        PLAYER.SetPoliceIgnorePlayer(me(), on)
    end },
    ammo = { label = "Endless ammo", section = "player", apply = function(on)
        WEAPON.SetPedInfiniteAmmoClip(me(), on)
    end },
    stamina = { label = "Endless stamina", section = "player", apply = function(on)
        if on then
            PED.ResetPedStamina(me())
        end
    end },
    tough = { label = "Indestructible vehicle", section = "vehicles", tune = function(car, on)
        ENTITY.SetEntityInvincible(car, on)
    end },
    autofix = { label = "Vehicle kept fixed", section = "vehicles", tune = function(car, on)
        if on then
            clean(car)
            if condition(car) < 100 then
                mend(car)
            end
        end
    end },
    seat = { label = "Driver's seat", section = "vehicles", prefer = true },
    replace = { label = "Removing your last vehicle", section = "vehicles", prefer = true },
    pedNames = { label = "Names above people", section = "dev", test = function() Peds.nearby() end },
    carNames = { label = "Names on vehicles", section = "dev", test = function() Vehicles.nearby() end },
    details = { label = "Details under names", section = "dev" },
}

-- Puts a vehicle back as it was, if it is still there.
local function untune()
    local car = tuned
    tuned = nil
    if car then
        pcall(function()
            if ENTITY.DoesEntityExist(car) then
                ENTITY.SetEntityInvincible(car, false)
                VEHICLE.SetVehicleCheatPowerIncrease(car, 1.0)
            end
        end)
    end
end

local function flip(switch, name, on)
    local car = switch.tune and driven()
    local ok = true
    if on and switch.test and not try(switch.label, switch.test) then
        return say("Your game client can't list what is nearby. It needs an update.", true)
    end
    if switch.apply then
        ok = try(switch.label, function() switch.apply(on) end)
    elseif car then
        tuned = car
        ok = try(switch.label, function() switch.tune(car, on) end)
    end
    if not ok then
        return say(("%s doesn't work in this game build."):format(switch.label), true)
    end
    state.on[name] = on
    say(("%s: %s"):format(switch.label, on and "on" or "off"))
end

-- Holding it all -------------------------------------------------------------

local function tuning()
    return state.on.tough or state.on.autofix or state.power ~= 1.0
end

local function busy()
    return state.wanted ~= "normal" or state.run ~= 1.0 or tuning() or tuned
        or state.on.god or state.on.ignore or state.on.ammo or state.on.stamina
end

local function hold()
    if not ENTITY.IsEntityDead(me()) then
        for name, switch in pairs(SWITCHES) do
            if state.on[name] and switch.apply then
                try(switch.label, function() switch.apply(true) end)
            end
        end
        try("the wanted level", holdStars)
    end
    local car = tuning() and driven() or nil
    if tuned ~= car then
        untune()
        tuned = car
    end
    for name, switch in pairs(SWITCHES) do
        if car and state.on[name] and switch.tune then
            try(switch.label, function() switch.tune(car, true) end)
        end
    end
end

-- These last one frame in the game, so they are asked for every tick.
-- Returns whether there is anything to ask for.
local function push()
    if state.run ~= 1.0 then
        try("run speed", function() PED.SetPedMoveRateOverride(me(), state.run) end)
    end
    if state.power ~= 1.0 and tuned then
        try("engine power", function() VEHICLE.SetVehicleCheatPowerIncrease(tuned, state.power) end)
    end
    if state.wanted == "off" then
        try("never wanted", function() PLAYER.SetDisablePlayerWantedLevel(me(), true) end)
    end
    return state.run ~= 1.0 or state.power ~= 1.0 or state.wanted == "off"
end

-- Ends what a section has going.
local function undo(section)
    for name, switch in pairs(SWITCHES) do
        if switch.section == section and state.on[name] and not switch.prefer then
            state.on[name] = false
            if switch.apply then
                pcall(switch.apply, false)
            end
        end
    end
    if section == "player" then
        if state.wanted == "off" then
            pcall(allowStars)
        end
        state.wanted, state.run = "normal", 1.0
    elseif section == "vehicles" then
        state.power = 1.0
        untune()
    end
end

-- Names above what is nearby --------------------------------------------------

local named = {}   -- what has a name on the screen now: { entity, kind }
local naming = false

local function more(entity, key, at, far)
    return {
        ("0x%016X"):format(key),
        ("%.1f, %.1f, %.1f · heading %.2f"):format(at.x, at.y, at.z, ENTITY.GetEntityHeading(entity)),
        ("Health %d · %d m away"):format(ENTITY.GetEntityHealth(entity), math.floor(far + 0.5)),
    }
end

-- Finds what to name, and sends the page what to write.
local function look()
    local at, ped, found = whereAmI(), me(), {}
    for _, what in ipairs({
        { on = state.on.pedNames, list = Peds.nearby, kind = "ped" },
        { on = state.on.carNames, list = Vehicles.nearby, kind = "vehicle" },
    }) do
        for _, entity in ipairs(what.on and what.list() or {}) do
            -- It may go at any moment.
            pcall(function()
                if entity ~= ped and ENTITY.DoesEntityExist(entity) then
                    local pos = ENTITY.GetEntityCoords(entity, true)
                    local far = math.sqrt((pos.x - at.x) ^ 2 + (pos.y - at.y) ^ 2 + (pos.z - at.z) ^ 2)
                    if far <= state.range then
                        found[#found + 1] = { entity = entity, kind = what.kind, pos = pos, far = far }
                    end
                end
            end)
        end
    end
    table.sort(found, function(a, b) return a.far < b.far end)
    local texts = {}
    named = {}
    for _, f in ipairs(found) do
        if #named == MOST_NAMES then
            break
        end
        pcall(function()
            local name, key = modelName(f.entity)
            local text = { id = f.entity, kind = f.kind, name = name }
            if state.on.details then
                text.more = more(f.entity, key, f.pos, f.far)
            end
            named[#named + 1] = f
            texts[#texts + 1] = text
        end)
    end
    send("names", { names = texts })
end

-- Sends where on the screen each name is, as parts of its width and height.
-- A ped's is over its head, a vehicle's on it, so that its driver's is clear.
local function follow()
    local spots = {}
    for _, n in ipairs(named) do
        pcall(function()
            local pos = ENTITY.GetEntityCoords(n.entity, true)
            local up = n.kind == "ped" and 1.0 or 0.4
            local seen, x, y = GRAPHICS.GetScreenCoordFromWorldCoord({ x = pos.x, y = pos.y, z = pos.z + up })
            if seen then
                spots[#spots + 1] = { n.entity, x, y }
            end
        end)
    end
    send("spots", { spots = spots })
end

-- Weapons --------------------------------------------------------------------

local weaponNames = {}
for _, w in ipairs(WEAPONS) do
    weaponNames[w[1]] = w[2]
end

-- The weapon in the player's hands: its hash, or nil for none or fists.
local function heldWeapon()
    local ped = me()
    local has, weapon = WEAPON.GetCurrentPedWeapon(ped, 0, false)
    weapon = weapon and weapon & 0xFFFFFFFF
    if not has or not weapon or weapon == 0 or weapon == WEAPON.GetDefaultUnarmedWeaponHash(ped) & 0xFFFFFFFF then
        return nil
    end
    return weapon
end

-- What the menu says the player holds.
local function holding()
    local ok, weapon = pcall(heldWeapon)
    if not ok or not weapon then
        return nil
    end
    return weaponNames[weapon] or ("0x%08X"):format(weapon)
end

-- Fills the rounds of `weapon` on the player, if it takes any.
local function fill(weapon)
    local ped = me()
    local kind = WEAPON.GetPedAmmoTypeFromWeapon(ped, weapon)
    if kind and kind ~= 0 then
        WEAPON.SetPedAmmoByType(ped, kind, CONFIG.ammo, 0)
    end
end

-- Money ----------------------------------------------------------------------

-- What went wrong, without the call's name in front.
local function why(err)
    local text = tostring(err):gsub("%s*stack traceback:.*", "")
    return (text:gsub("^.-: ", ""):gsub("^LocalPlayer%.%a+: ", ""))
end

-- The menu -------------------------------------------------------------------

-- What changes by itself while the menu is open.
local function live()
    try("the menu's state", function()
        if state.wanted == "normal" then
            state.level = stars()
        end
        state.clock = CLOCK.GetClockHours() * 60 + CLOCK.GetClockMinutes()
        if sections.weapons then
            state.holding = holding()
        end
        if sections.money then
            local ok, money = pcall(LocalPlayer.money)
            state.money = ok and money or { error = why(money) }
        end
        local car = driven()
        local about = car and byKey[ENTITY.GetEntityModel(car)]
        state.car = car and {
            model = about and about.model,
            label = about and about.label or "Unknown vehicle",
            brand = about and about.brand,
            kind = about and about.kind,
            condition = condition(car),
        }
        if sections.dev then
            local ped = me()
            local at = whereAmI()
            at.heading = ENTITY.GetEntityHeading(ped)
            at.model = modelName(ped)
            at.vehicle = car and modelName(car)
            state.here = at
        end
    end)
end

local function refresh()
    send("state", { state = state, shown = shown })
end

local function close()
    if shown then
        shown = false
        UI.focus(false)
        refresh()
    end
end

local function setSections(list)
    local now = {}
    for _, name in ipairs(list) do
        now[name] = true
    end
    for name in pairs(sections) do
        if not now[name] then
            undo(name)
        end
    end
    if not now.teleport then
        land(false)
    end
    sections = now
    send("sections", { sections = now })
end

Events.on("trainer:open", function(_, list, world)
    if not opened then
        opened = true
        UI.open("ui/trainer.html")
        local most = 5
        try("the most stars there are", function()
            most = math.max(most, math.min(10, PLAYER.GetMaxWantedLevel()))
        end)
        send("setup", {
            config = CONFIG, vehicles = vehicles, weapons = WEAPONS, presets = VEHICLE_PRESETS,
            extras = VEHICLE_EXTRAS, stars = most,
        })
    end
    setSections(list)
    send("world", { world = world })
    live()
    shown = true
    refresh()
    UI.focus(true)
end)

Events.on("trainer:sections", function(_, list)
    setSections(list)
    if #list == 0 then
        close()
    end
    refresh()
end)

Events.on("trainer:told", function(_, text, bad)
    say(text, bad)
end)

Events.on("teleport:done", function(_, arrived, text)
    say(text, not arrived)
end)

Events.on("trainer:kept", function(_, kept)
    send("kept", { kept = kept })
end)

Events.on("trainer:world", function(_, world)
    send("world", { world = world })
end)

-- Distances are from where everyone was a moment ago.
Events.on("trainer:players", function(_, list)
    local at = whereAmI()
    for _, p in ipairs(list) do
        if type(p.pos) == "table" then
            p.far = math.floor(math.sqrt((p.pos.x - at.x) ^ 2 + (p.pos.y - at.y) ^ 2))
        end
        p.pos = nil
    end
    send("players", { players = list })
end)

Events.on("trainer:where", function(_, id)
    Net.toServer("trainer:here", id, whereAmI())
end)

-- Freecam --------------------------------------------------------------------
-- A camera of the menu's own flies where the player steers it. GTA6 gives
-- scripts nothing for the mouse (the look controls read 0 on every pad), but
-- its gameplay camera still turns with it: ours turns by as much as that one
-- did each frame, and ignores its jumps (it swings and pulls in around walls,
-- as it follows the player). The player flies along, invisible, frozen, unhurt
-- and without collision, so the world loads around them and the gameplay
-- camera has someone to follow. The trainer key ends it with a teleport to the
-- ground under them, through the server so "Go back" returns them to where
-- they took off.

local CAMERA = Hash.joaat("DEFAULT_SCRIPTED_CAMERA")
local ROTATION_ORDER = 2
local PLAYER_PAD = 0
local controls = {}
local function control(name)
    local h = controls[name]
    if not h then
        h = Hash.joaat("INPUT_" .. name)
        controls[name] = h
    end
    return h
end

local function axis(name)
    return PAD.GetControlUnboundNormal(PLAYER_PAD, control(name)) or 0.0
end

-- 1 if any of `names` (a list from config.lua) is held.
local function held(names)
    for _, name in ipairs(names) do
        if PAD.IsControlPressed(PLAYER_PAD, control(name)) then
            return 1
        end
    end
    return 0
end

local MOST_TURN = 0.35 -- radians in a frame; more is the gameplay camera jumping
local HALF_PI = math.pi / 2 - 0.01

-- `a - b` as the shortest turn, -pi..pi.
local function turned(a, b)
    return (a - b + math.pi) % (2 * math.pi) - math.pi
end

local function fly(dt)
    local cfg, f, ped = CONFIG.freecam, flying, me()
    PAD.DisableControlAction(PLAYER_PAD, control("ATTACK"), true)
    PAD.DisableControlAction(PLAYER_PAD, control("AIM"), true)

    -- GTA6's angles are radians: yaw -pi..pi, the same as entity headings.
    local game = CAM.GetGameplayCamRot(ROTATION_ORDER)
    local dyaw, dpitch = turned(game.z, f.game.z), game.x - f.game.x
    f.game = game
    if math.abs(dyaw) < MOST_TURN and math.abs(dpitch) < MOST_TURN then
        f.yaw = turned(f.yaw + dyaw, 0)
        f.pitch = math.max(-HALF_PI, math.min(HALF_PI, f.pitch + dpitch))
    end
    local yaw, pitch = f.yaw, f.pitch

    local fx, fy, fz = -math.sin(yaw) * math.cos(pitch), math.cos(yaw) * math.cos(pitch), math.sin(pitch)
    local rx, ry = math.cos(yaw), math.sin(yaw)
    local ahead, side = -axis("MOVE_UD"), axis("MOVE_LR")
    -- Rising wins when both are held.
    local up = held(cfg.up) == 1 and 1 or -held(cfg.down)
    local step = cfg.speed * (held({ "SPRINT" }) == 1 and cfg.fast or 1) * dt
    local pos = f.pos
    pos.x = pos.x + (fx * ahead + rx * side) * step
    pos.y = pos.y + (fy * ahead + ry * side) * step
    pos.z = pos.z + (fz * ahead + up) * step
    CAM.SetCamCoord(f.cam, pos, false)
    CAM.SetCamRot(f.cam, { x = pitch, y = 0.0, z = yaw }, ROTATION_ORDER, false)
    -- The player a little below the camera, so they stay out of view.
    ENTITY.SetEntityCoordsNoOffset(ped, { x = pos.x, y = pos.y, z = pos.z - 2.0 }, false, false, false, -1.0)
    ENTITY.SetEntityHeading(ped, yaw)
end

-- The player as they were before, whatever goes wrong.
local function settle(ped)
    ENTITY.FreezeEntityPosition(ped, false)
    ENTITY.SetEntityCollision(ped, true, true, false)
    ENTITY.SetEntityVisible(ped, true)
    ENTITY.SetEntityInvincible(ped, state.on.god == true)
end

-- Ends the freecam; `go`: and lands the player on the ground under them.
-- `flying` is { cam, pos, yaw, pitch, game, from } while it is on.
function land(go)
    local f = flying
    if not f then
        return
    end
    flying = nil
    pcall(function()
        CAM.RenderScriptCams(false, false, 0, true, false, 0)
        CAM.SetCamActive(f.cam, false)
        CAM.DestroyCam(f.cam, false)
    end)
    pcall(settle, me())
    if go then
        local to = { x = f.pos.x, y = f.pos.y, z = f.pos.z }
        local ok, found, ground = pcall(MISC.GetGroundZAndNormalFor3dCoord, to)
        -- A ped's position is about a metre above its feet.
        if ok and found and ground < to.z then
            to.z = ground + 1.0
        end
        Net.toServer("trainer:teleport", "coords", to, f.from)
    end
end

local function takeOff()
    local ped = me()
    local from = whereAmI()
    local game = CAM.GetGameplayCamRot(ROTATION_ORDER)
    local start = CAM.GetGameplayCamCoord()
    local cam = CAM.CreateCamera(CAMERA, true)
    flying = {
        cam = cam,
        pos = { x = start.x, y = start.y, z = start.z },
        yaw = game.z,
        pitch = game.x,
        game = game,
        from = from,
    }
    CAM.SetCamCoord(cam, flying.pos, false)
    CAM.SetCamRot(cam, { x = game.x, y = 0.0, z = game.z }, ROTATION_ORDER, false)
    CAM.SetCamActive(cam, true)
    CAM.RenderScriptCams(true, false, 0, true, false, 0)
    ENTITY.FreezeEntityPosition(ped, true)
    ENTITY.SetEntityCollision(ped, false, false, false)
    ENTITY.SetEntityVisible(ped, false)
    ENTITY.SetEntityInvincible(ped, true)
    Thread.spawn(function()
        local last = Timer.now()
        while flying do
            local now = Timer.now()
            local dt = math.min((now - last) / 1000, 0.1)
            last = now
            if not try("the freecam", function() fly(dt) end) then
                land(false)
            end
            Thread.sleep(0)
        end
    end)
end

Commands.register {
    name = "trainer",
    help = "Open or close the trainer menu",
    key = CONFIG.key,
    run = function()
        if flying then
            land(true)
        elseif shown then
            close()
        else
            Net.toServer("trainer:ask")
        end
    end,
}

-- What the page asks for -----------------------------------------------------

local asks = {}

-- Needs `section`, and answers for natives that fail.
local function ask(name, section, fn)
    asks[name] = function(data)
        if not sections[section] then
            return
        end
        local ok, err = pcall(fn, data)
        if not ok then
            Log.warn(("%s: %s"):format(name, tostring(err)))
            say("That didn't work in the game.", true)
        end
        live()
        refresh()
    end
end

-- The same for what needs a vehicle.
local function askCar(name, fn)
    ask(name, "vehicles", function(data)
        local car = driven()
        if not car then
            return say("You aren't driving anything.", true)
        end
        fn(car, data)
    end)
end

-- The { label, value } of a choice from config.lua.
local function offered(list, value)
    for _, c in ipairs(list) do
        if c[2] == value then
            return c
        end
    end
end

function asks.close()
    close()
end

function asks.switch(data)
    local switch = SWITCHES[data.name]
    if switch and sections[switch.section] and type(data.on) == "boolean" then
        flip(switch, data.name, data.on)
        refresh()
    end
end

local WANTED = {
    normal = "Wanted level back to normal.",
    locked = "Wanted level locked.",
    off = "You can no longer be wanted.",
}

ask("wanted", "player", function(data)
    if WANTED[data.mode] then
        setWanted(data.mode)
        say(WANTED[data.mode])
    end
end)

ask("stars", "player", function(data)
    local level = data.level
    if math.type(level) ~= "integer" or level < 0 or level > 10 then
        return
    end
    if state.wanted == "off" and level > 0 then
        setWanted("normal")
    end
    state.level = level
    setStars(level)
    say(level == 0 and "Wanted level cleared." or ("Wanted level set to %d."):format(level))
end)

ask("heal", "player", function()
    local ped = me()
    if ENTITY.IsEntityDead(ped) then
        return say("You are dead.", true)
    end
    ENTITY.SetEntityHealth(ped, ENTITY.GetEntityMaxHealth(ped, false), 0, false, false)
    say("Healed.")
end)

ask("run", "player", function(data)
    local speed = offered(CONFIG.runSpeeds, data.value)
    if speed then
        state.run = speed[2]
        say(("Run speed set to %s."):format(speed[1]))
    end
end)

-- The character selection has its own page, and wants the keyboard.
ask("character", "player", function()
    close()
    Net.toServer("trainer:character")
end)

ask("here", "teleport", function()
    send("here", whereAmI())
    say("Filled in your position.")
end)

ask("teleport", "teleport", function(data)
    if type(data.kind) == "string" then
        Net.toServer("trainer:teleport", data.kind, data.to or false, whereAmI())
    end
end)

ask("place", "teleport", function(data)
    if type(data.name) ~= "string" then
        return
    elseif data.what == "save" then
        Net.toServer("trainer:place", "save", data.name, whereAmI())
    elseif data.what == "remove" then
        Net.toServer("trainer:place", "remove", data.name)
    end
end)

ask("freecam", "teleport", function()
    if flying then
        return
    elseif ENTITY.IsEntityDead(me()) then
        return say("You are dead.", true)
    elseif driven() or PED.IsPedInAnyVehicle(me(), false, false, false) then
        return say("Get out of the vehicle first.", true)
    end
    close()
    local ok, err = pcall(takeOff)
    if not ok then
        Log.warn(("freecam: %s"):format(tostring(err)))
        land(false)
        say("The freecam didn't start in this game.", true)
    end
end)

ask("players", "teleport", function()
    Net.toServer("trainer:listPlayers")
end)

ask("favourite", "vehicles", function(data)
    if type(data.model) == "string" and type(data.on) == "boolean" then
        Net.toServer("trainer:favourite", data.model, data.on)
    end
end)

ask("power", "vehicles", function(data)
    local power = offered(CONFIG.enginePowers, data.value)
    if power then
        state.power = power[2]
        if state.power == 1.0 and tuned then
            VEHICLE.SetVehicleCheatPowerIncrease(tuned, 1.0)
        end
        say(("Engine power set to %s."):format(power[1]))
    end
end)

ask("weapon", "weapons", function(data)
    local weapon = math.tointeger(data.weapon)
    local name = weapon and weaponNames[weapon]
    if not name then
        return
    end
    if ENTITY.IsEntityDead(me()) then
        return say("You are dead.", true)
    end
    say(("Giving you the %s."):format(name))
    local ok, err = pcall(Peds.giveWeapon, me(), weapon)
    if not ok then
        Log.warn(("giving %s: %s"):format(name, tostring(err)))
        return say(("Couldn't give you the %s: %s."):format(name, why(err)), true)
    end
    pcall(fill, weapon)
    WEAPON.SetCurrentPedWeapon(me(), weapon, true, 0, false, false, 0)
    say(("You have the %s."):format(name))
end)

ask("fill", "weapons", function()
    local weapon = heldWeapon()
    if not weapon then
        return say("You aren't holding a weapon.", true)
    end
    fill(weapon)
    say("Ammo filled.")
end)

ask("fists", "weapons", function()
    local ped = me()
    WEAPON.SetCurrentPedWeapon(ped, WEAPON.GetDefaultUnarmedWeaponHash(ped), true, 0, false, false, 0)
    say("Fists up.")
end)

ask("drop", "weapons", function()
    if not heldWeapon() then
        return say("You aren't holding a weapon.", true)
    end
    WEAPON.MakePedDropWeapon(me(), true, 0, false, false)
    say("Dropped.")
end)

ask("cash", "money", function(data)
    local amount = math.tointeger(data.amount)
    if not amount or amount < 1 or amount > 2000000000 or (data.what ~= "add" and data.what ~= "set") then
        return say("Enter an amount of at least $1.", true)
    end
    local now = LocalPlayer.money().cash
    local target = data.what == "add" and now + amount or amount
    if target > CONFIG.mostCash then
        return say(("Pocket cash can't go over $%d: the game's shops stop working."):format(CONFIG.mostCash), true)
    end
    local ok, err = pcall(LocalPlayer.setCash, target)
    if not ok then
        return say(("Couldn't change your cash: %s."):format(why(err)), true)
    end
    say(("Cash set to $%d. It shows in a moment."):format(target))
end)

ask("bank", "money", function(data)
    local amount = math.tointeger(data.amount)
    if not amount or amount < 1 or amount > 2000000000 then
        return say("Enter an amount of at least $1.", true)
    end
    local ok, err = pcall(LocalPlayer.addBank, amount)
    if not ok then
        return say(("Couldn't pay into your bank: %s."):format(why(err)), true)
    end
    say(("Paid $%d into your bank. It shows in a moment."):format(amount))
end)

ask("range", "dev", function(data)
    local range = offered(CONFIG.nameRanges, data.value)
    if range then
        state.range = range[2]
        say(("Names are shown up to %s away."):format(range[1]))
    end
end)

ask("world", "world", function(data)
    if type(data.what) == "string" and data.value ~= nil then
        Net.toServer("trainer:world", data.what, data.value)
    end
end)

askCar("fix", function(car)
    mend(car)
    say("Fixed.")
end)

askCar("clean", function(car)
    clean(car)
    say("Cleaned.")
end)

askCar("flip", function(car)
    local turned = ENTITY.GetEntityRotation(car, 2)
    ENTITY.SetEntityRotation(car, { x = 0.0, y = 0.0, z = turned.z }, 2, true)
    VEHICLE.SetVehicleOnGroundProperly(car, false, 0, false)
    say("Back on its wheels.")
end)

-- A preset's hash, as the native's (signed 32-bit) int: from a name, which is
-- hashed as typed, or a number, as 0x1234ABCD or in decimal. Nil if neither.
local function presetHash(typed)
    if type(typed) ~= "string" then
        return
    end
    typed = typed:match("^%s*(.-)%s*$")
    local hash
    if typed:match("^0[xX]%x+$") then
        hash = #typed <= 10 and tonumber(typed:sub(3), 16)
    elseif typed:match("^%-?%d+$") then
        hash = #typed <= 11 and math.tointeger(tonumber(typed))
    elseif typed:match("^[%w_]+$") and #typed <= 128 then
        hash = Hash.joaat(typed)
    end
    if not hash or hash < -0x80000000 or hash > 0xFFFFFFFF then
        return
    end
    return hash >= 0x80000000 and hash - 0x100000000 or hash
end

-- The native says nothing back: a preset the game doesn't have, or that isn't
-- for this vehicle, does nothing.
askCar("preset", function(car, data)
    local hash = presetHash(data.preset)
    if not hash then
        return say("Enter a preset name, or a hash such as 0x1234ABCD.", true)
    end
    _UNNAMED.ApplyVehiclePresetByHash(car, hash)
    say(("Applied %s. If nothing changed, the game doesn't have it for this vehicle."):format(data.preset))
end)

-- One of VEHICLE_EXTRAS for the model driven, by its place in the list. Other
-- players see the part through the core's part sync.
askCar("extra", function(car, data)
    local about = byKey[ENTITY.GetEntityModel(car)]
    local list = about and VEHICLE_EXTRAS[about.model]
    local extra = list and list[math.tointeger(data.index) or 0]
    if not extra then
        return say("That isn't offered for this vehicle.", true)
    end
    local ok, fitted = pcall(Vehicles.addPart, car, extra[2])
    if not ok then
        Log.warn(("extra %s: %s"):format(extra[1], tostring(fitted)))
        return say("Parts can't be changed in this game.", true)
    end
    say(fitted and ("Fitted the %s."):format(extra[1]) or "The game wouldn't fit that part.", not fitted)
end)

-- Deletes a car; true once it is gone. The game can keep a car for a few
-- frames after the player left it, and then gives the handle back.
local function remove(car)
    if tuned == car then
        tuned = nil
    end
    if last == car then
        last = nil
    end
    for _ = 1, 20 do
        ENTITY.SetEntityAsMissionEntity(car, true, true)
        if ENTITY.DeleteEntity(car) == 0 or not ENTITY.DoesEntityExist(car) then
            return true
        end
        Thread.sleep(50)
    end
    return false
end

-- The game won't delete a car with the player in it: out first, at once.
askCar("delete", function(car)
    local ped = me()
    TASK.TaskLeaveAnyVehicle(ped, 0, LEAVE_AT_ONCE)
    for _ = 1, 20 do
        if not PED.IsPedInAnyVehicle(ped, false, false, false) then
            break
        end
        Thread.sleep(50)
    end
    if not remove(car) then
        return say("The game wouldn't delete this vehicle.", true)
    end
    say("Vehicle deleted.")
end)

-- Removes the vehicle spawned before, unless somebody else is driving it.
-- The player may still be in it: the game moves them into the new one a
-- moment later, and without "seat" they are taken out at once.
local function removeLast()
    local old = last
    if not old then
        return
    end
    local ok, err = pcall(function()
        if not ENTITY.DoesEntityExist(old) then
            return
        end
        local ped = me()
        local driver = VEHICLE.GetPedInVehicleSeat(old, DRIVER)
        if driver ~= 0 and driver ~= ped then
            return
        end
        for _ = 1, 20 do
            if VEHICLE.GetPedInVehicleSeat(old, DRIVER) ~= ped then
                break
            end
            if not state.on.seat then
                TASK.TaskLeaveAnyVehicle(ped, 0, LEAVE_AT_ONCE)
            end
            Thread.sleep(50)
        end
        if not remove(old) then
            Log.warn("the game wouldn't delete the last vehicle")
        end
    end)
    if not ok then
        Log.warn(("removing the last vehicle: %s"):format(tostring(err)))
    end
end

local spawning = false

ask("spawn", "vehicles", function(data)
    local text = type(data.model) == "string" and data.model:match("^%s*(.-)%s*$") or ""
    if text == "" or #text > 64 or spawning then
        return
    end
    local ped = me()
    if ENTITY.IsEntityDead(ped) then
        return say("You are dead.", true)
    end
    local about = byName[text:lower()]
    local name = about and about.label or text
    local key = text:match("^0[xX]%x+$") and #text <= 18 and math.tointeger(tonumber(text)) or Hash.modelKey(text)
    spawning = true
    say(("Spawning %s."):format(name))
    local ok, car = pcall(function()
        local at, heading = whereAmI(), ENTITY.GetEntityHeading(ped)
        local ahead = driven() and 8.0 or 4.0
        at.x = at.x - ahead * math.sin(heading)
        at.y = at.y + ahead * math.cos(heading)
        return Vehicles.spawn(key, at, heading)
    end)
    spawning = false
    if not ok then
        Log.warn(("spawning %s: %s"):format(text, tostring(car)))
        return say(("Couldn't spawn %s."):format(name), true)
    end
    if state.on.seat then
        PED.SetPedIntoVehicle(me(), car, DRIVER)
    end
    if state.on.replace then
        removeLast()
    end
    last = car
    say(("Spawned %s."):format(name))
end)

Events.on("ui:message", function(_, data)
    local act = shown and type(data) == "table" and asks[data.ask]
    if act then
        act(data)
    end
end)

-- Running --------------------------------------------------------------------

Thread.spawn(function()
    local due = 0
    while true do
        if busy() and Timer.now() >= due then
            due = Timer.now() + HOLD_MS
            hold()
        end
        Thread.sleep(push() and 0 or HOLD_MS)
    end
end)

Thread.spawn(function()
    while true do
        Thread.sleep(LIVE_MS)
        if shown then
            live()
            refresh()
        end
    end
end)

-- Names move every tick, and what has one is looked up again now and then.
Thread.spawn(function()
    local due = 0
    while true do
        local on = state.on.pedNames or state.on.carNames
        if on then
            if Timer.now() >= due then
                due = Timer.now() + LIVE_MS
                try("names above what is nearby", look)
            end
            try("where names are", follow)
        elseif naming then
            named = {}
            send("names", { names = named })
        end
        naming = on
        Thread.sleep(on and 0 or HOLD_MS)
    end
end)

Events.on("resource:stopping", function()
    land(false)
    undo("player")
    undo("vehicles")
end)

Net.toServer("trainer:ready")
