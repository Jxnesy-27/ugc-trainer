-- What owners may want to change. Both sides and the menu read it.
CONFIG = {
    -- Opens the menu, and closes it: the page reads it from here too.
    key = "F11",

    -- { what the menu calls it, the game's name for it }. Not all are checked
    -- in this game build: some are GTA V's names.
    weathers = {
        { "Clear", "CLEAR" },
        { "Clouds", "CLOUDS" },
        { "Overcast", "OVERCAST" },
        { "Rain", "RAIN" },
        { "Thunder", "THUNDER" },
        { "Fog", "FOGGY" },
    },

    -- { what the menu calls it, game seconds per real second }
    clockSpeeds = { { "½×", 15 }, { "1×", 30 }, { "4×", 120 } },

    -- Much faster, and the server takes a sprint for cheating (12 m/s).
    runSpeeds = { { "1×", 1.0 }, { "1.25×", 1.25 }, { "1.5×", 1.5 } },
    -- { what the menu calls it, how far away names are shown, in metres }
    nameRanges = { { "25 m", 25 }, { "50 m", 50 }, { "100 m", 100 } },
    enginePowers = { { "1×", 1.0 }, { "1.5×", 1.5 }, { "2×", 2.0 } },

    -- Rounds a weapon is given, and "Fill ammo" fills to (the game keeps no
    -- more than a weapon's own maximum).
    ammo = 9999,
    -- Pocket cash past this breaks the game's shops; the bank has no such cap.
    mostCash = 20000,

    -- The freecam: metres a second, how much faster with sprint held, and the
    -- controls (GTA6's INPUT_ names, without INPUT_) that rise and sink. GTA6
    -- sends the same controls for E and G (CONTEXT and DETONATE), so they
    -- can't be told apart: E (or G) and Space rise, Q (COVER) sinks.
    freecam = { speed = 12, fast = 5, up = { "CONTEXT", "JUMP" }, down = { "COVER" } },
}
