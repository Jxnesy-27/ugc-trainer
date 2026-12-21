// The trainer's page. Lua (client.lua) sends what is so: setup, sections, state,
// kept, players, world, here, names, spots and said. The page asks for changes and shows
// them once Lua says they happened.
const $ = id => document.getElementById(id)
const all = (selector, from = document) => [...from.querySelectorAll(selector)]
const ask = (name, data) => ugc.send({ ...data, ask: name })

// An empty Lua table arrives as {} or [].
const list = value => Array.isArray(value) ? value : []

const TITLES = {
    player: "Player", teleport: "Teleport", vehicles: "Vehicles", weapons: "Weapons", money: "Money",
    world: "World", dev: "Dev tools",
}
const WANTED_HELP = {
    normal: "Stars come and go as the game decides.",
    locked: "Stays at this level until you change it.",
    off: "You never get stars, whatever you do.",
}
// What the labels of a closed menu call the switches worth knowing about.
const ACTIVE = {
    god: "God mode", ignore: "Police ignore you", stamina: "Endless stamina", ammo: "Endless ammo",
    tough: "Indestructible vehicle", autofix: "Vehicle kept fixed",
}
// The vehicle types the menu offers, from those in the vehicles resource.
const KINDS = [
    ["All"], ["Favourites"],
    ["Super", "super"], ["Sports", "sports"], ["Muscle", "muscle"], ["Coupe", "coupe"], ["Sedan", "sedan"],
    ["SUV", "suv"], ["Pickup", "pickup"], ["Van", "van"], ["Bike", "motorcycle", "bicycle", "quad"],
    ["Boat", "boat"], ["Aircraft", "aircraft"], ["Other"],
]
const NAMED_KINDS = new Map(KINDS.flatMap(([label, ...types]) => types.map(type => [type, label])))
const kindOf = v => NAMED_KINDS.get(v.kind) ?? "Other"
const STAR = "M12 3l2.8 5.7 6.2.9-4.5 4.4 1 6.2L12 17.3 6.5 20.2l1-6.2L3 9.6l6.2-.9z"

let config = { key: "F11" }
let state = { on: {} }
let world = {}
let sections = {}
let vehicles = []
let weapons = []
let presets = {}           // model -> its preset names, from presets.lua
let presetsFor             // the model the presets shown are for
let extras = {}            // model -> [[label, part]], from presets.lua
let weaponKind = "All"
let players = []
let kept = { places: [], favourites: [] }
let tab = "player", listed = "players", garage = "spawn", kind = "All", format = "vec"
let wasShown = false

// Building -------------------------------------------------------------------

function el(tag, props = {}, ...children) {
    const { label, pressed, ...rest } = props
    const node = Object.assign(document.createElement(tag), rest)
    if (tag === "button" && !rest.type) node.type = "button"
    if (label) node.setAttribute("aria-label", label)
    if (pressed !== undefined) node.setAttribute("aria-pressed", pressed)
    node.append(...children)
    return node
}

function star(props) {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg")
    const path = document.createElementNS("http://www.w3.org/2000/svg", "path")
    svg.setAttribute("viewBox", "0 0 24 24")
    svg.setAttribute("aria-hidden", "true")
    path.setAttribute("d", STAR)
    svg.append(path)
    return el("button", { className: "star", ...props }, svg)
}

// A row of choices. Returns what marks the picked one.
function choices(box, options, className, pick) {
    box.replaceChildren(...options.map(([label, value]) => {
        const button = el("button", { className, textContent: label, onclick: () => pick(value) })
        button.dataset.value = value
        return button
    }))
}
const mark = (box, value) => all("[data-value]", box).forEach(b => b.setAttribute("aria-pressed", b.dataset.value === String(value)))

const none = (text, ...more) => el("div", { className: "none" }, el("p", { className: "soft", textContent: text }), ...more)

function say(text, bad = false) {
    $("status").textContent = text
    $("status").classList.toggle("bad", bad)
}

// Showing --------------------------------------------------------------------

function showTab() {
    if (!sections[tab]) tab = Object.keys(TITLES).find(name => sections[name]) ?? "player"
    $("title").textContent = TITLES[tab]
    for (const button of all("nav button")) {
        button.hidden = !sections[button.dataset.tab]
        button.setAttribute("aria-current", button.dataset.tab === tab ? "page" : "false")
    }
    for (const s of all("[data-section]")) s.hidden = s.dataset.section !== tab
    for (const s of all("[data-list]")) s.hidden = s.dataset.list !== listed
    for (const s of all("[data-garage]")) s.hidden = s.dataset.garage !== garage
    mark($("lists"), listed)
    mark($("garage"), garage)
}

const clockText = minutes => [minutes / 60, minutes % 60].map(n => String(Math.floor(n)).padStart(2, "0")).join(":")
let dragging = false

function showState() {
    all("#stars .star").forEach((button, i) => button.setAttribute("aria-pressed", i < state.level))
    mark($("wanted"), state.wanted)
    $("wanted-help").textContent = WANTED_HELP[state.wanted] ?? ""
    for (const button of all("[data-switch]")) button.setAttribute("aria-checked", state.on[button.dataset.switch] === true)
    mark($("run"), state.run)
    mark($("power"), state.power)

    const car = state.car
    $("no-car").hidden = !!car
    $("car").hidden = !car
    if (car) {
        $("car-name").textContent = car.label
        $("car-about").textContent = [car.brand, car.kind && kindOf(car)].filter(Boolean).join(" · ")
        $("condition").textContent = `${car.condition}%`
        $("condition-bar").style.width = `${car.condition}%`
    }
    if ((car?.model ?? null) !== presetsFor) showPresets(car?.model ?? null)
    mark($("range"), state.range)
    if (state.here) showHere()
    if (!dragging && state.clock !== undefined) {
        $("clock").textContent = clockText(state.clock)
        $("time").value = state.clock
        $("time").setAttribute("aria-valuetext", clockText(state.clock))
    }
}

// A line of code to copy. Its text can be selected, so it only changes when
// what it says does.
function line(box, label) {
    const code = el("code", { className: "grow" })
    const button = el("button", { className: "sec", textContent: "Copy", label: `Copy ${label}`, onclick: () => copy(code.textContent, button) })
    const row = el("div", { className: "row" }, el("b", { textContent: label }), code, button)
    $(box).append(row)
    return text => {
        row.hidden = !text
        if (text && code.textContent !== text) code.textContent = text
    }
}
const LINES = {
    vec2: line("position", "vec2"), vec3: line("position", "vec3"), vec4: line("position", "vec4"),
    model: line("models", "Ped"), vehicle: line("models", "Vehicle"),
}

function showHere() {
    const { x, y, z, heading, model, vehicle } = state.here
    const axes = [["x", x.toFixed(2)], ["y", y.toFixed(2)], ["z", z.toFixed(2)], ["heading", heading.toFixed(4)]]
    for (const n of [2, 3, 4]) {
        const parts = axes.slice(0, n)
        LINES[`vec${n}`](format === "vec"
            ? `vec${n}(${parts.map(p => p[1]).join(", ")})`
            : `{ ${parts.map(p => p.join(" = ")).join(", ")} }`)
    }
    LINES.model(model)
    LINES.vehicle(vehicle)
    mark($("format"), format)
    $("heading").textContent = `Heading is in radians: yours is ${Math.round(heading * 180 / Math.PI)}°`
}

function copy(text, button) {
    const box = el("textarea", { className: "copying", value: text, readOnly: true })
    document.body.append(box)
    box.select()
    const copied = document.execCommand("copy")
    box.remove()
    button.focus()
    say(copied ? `Copied ${text}` : "Couldn't copy that. Select the text and press Ctrl+C.", !copied)
}

const tags = new Map() // entity -> its name on the screen

function showNames(names) {
    const gone = new Set(tags.keys())
    for (const { id, kind, name, more } of names) {
        gone.delete(id)
        let tag = tags.get(id)
        if (!tag) {
            tag = el("div", { className: `tag ${kind}`, hidden: true })
            tags.set(id, tag)
            $("names").append(tag)
        }
        tag.replaceChildren(el("b", { textContent: name }), ...list(more).map(text => el("span", { textContent: text })))
    }
    for (const id of gone) {
        tags.get(id).remove()
        tags.delete(id)
    }
}

function moveNames(spots) {
    const seen = new Map(spots.map(([id, x, y]) => [id, [x * innerWidth, y * innerHeight]]))
    for (const [id, tag] of tags) {
        const at = seen.get(id)
        tag.hidden = !at
        if (at) tag.style.translate = `${at[0]}px ${at[1]}px`
    }
}

function showWorld() {
    $("frozen").setAttribute("aria-checked", world.frozen === true)
    mark($("clock-speed"), world.speed)
    mark($("weather"), world.weather)
}

// What is on, for the corner of the screen while the menu is closed.
function showActive() {
    const on = Object.keys(ACTIVE).filter(name => state.on[name]).map(name => ACTIVE[name])
    if (state.wanted === "locked") on.unshift(state.level === 1 ? "1 star locked" : `${state.level} stars locked`)
    if (state.wanted === "off") on.unshift("Never wanted")
    for (const [name, options] of [["run", config.runSpeeds], ["power", config.enginePowers]]) {
        const picked = list(options).find(([, value]) => value === state[name])
        if (picked && state[name] !== 1) on.push(`${name === "run" ? "Run speed" : "Engine power"} ${picked[0]}`)
    }
    $("active").replaceChildren(...on.map(text => el("li", { textContent: text })))
}

const distance = far => far === undefined ? "" : far < 1000 ? ` · ${far} m away` : ` · ${(far / 1000).toFixed(1)} km away`

function showPlayers() {
    const q = $("player-search").value.trim().toLowerCase()
    const found = players.filter(p => p.name.toLowerCase().includes(q) || String(p.id) === q)
    $("players").replaceChildren(...found.map(p => el("div", { className: "row" },
        el("span", { className: "av", ariaHidden: "true", textContent: [...p.name][0]?.toUpperCase() ?? "?" }),
        el("div", { className: "grow" },
            el("b", { className: "cut", textContent: p.name }),
            el("span", { className: "soft", textContent: `ID ${p.id}${distance(p.far)}` })),
        el("button", { className: "txt", textContent: "Bring", label: `Bring ${p.name} to me`, onclick: () => ask("teleport", { kind: "bring", to: p.id }) }),
        el("button", { className: "sec", textContent: "Go to", label: `Go to ${p.name}`, onclick: () => ask("teleport", { kind: "player", to: p.id }) }))))
    if (!found.length) $("players").append(none(players.length ? "No players match. Try another name or ID." : "Nobody else is on the server."))
}

function showPlaces() {
    $("places").replaceChildren(...kept.places.map(({ name }) => el("div", { className: "row" },
        el("b", { className: "cut grow", textContent: name }),
        el("button", { className: "txt", textContent: "Remove", label: `Remove ${name}`, onclick: () => ask("place", { what: "remove", name }) }),
        el("button", { className: "sec", textContent: "Go to", label: `Go to ${name}`, onclick: () => ask("teleport", { kind: "place", to: name }) }))))
    if (!kept.places.length) $("places").append(none("No saved places yet. Name where you are and save it."))
}

const spawn = model => ask("spawn", { model })

function showVehicles() {
    const typed = $("vehicle-search").value.trim()
    const q = typed.toLowerCase()
    const favourites = new Set(kept.favourites)
    const found = vehicles.filter(v => (kind === "All" || (kind === "Favourites" ? favourites.has(v.model) : kindOf(v) === kind))
        && `${v.model} ${v.label} ${v.brand ?? ""}`.toLowerCase().includes(q))
    mark($("kinds"), kind)
    const top = $("vehicles").scrollTop
    $("vehicles").replaceChildren(...found.map(v => {
        const on = favourites.has(v.model)
        return el("div", { className: "row" },
            star({ pressed: on, label: `${v.label}: favourite`, onclick: () => ask("favourite", { model: v.model, on: !on }) }),
            el("div", { className: "grow" },
                el("b", { className: "cut", textContent: v.label }),
                el("span", { className: "soft cut", textContent: [v.brand, kindOf(v)].filter(Boolean).join(" · ") })),
            el("button", { className: "sec", textContent: "Spawn", label: `Spawn ${v.label}`, onclick: () => spawn(v.model) }))
    }))
    $("vehicles").scrollTop = top
    if (found.length) return
    $("vehicles").append(q
        ? none(`No listed vehicle matches “${typed}”.`, el("button", { className: "sec", textContent: "Try it as a model name", onclick: () => spawn(typed) }))
        : none(kind === "Favourites" ? "No favourites yet. Star a vehicle to keep it here." : "No vehicles of this type."))
}

// "unique_swampsafari_flames_preset1" -> "Unique Swampsafari Flames".
const presetLabel = name => name.replace(/_preset1$/, "").replace(/_preset(\d+)$/, " $1")
    .split("_").map(w => w.charAt(0).toUpperCase() + w.slice(1)).join(" ")

// The known presets of the model driven, each applied by "<model>_<name>".
function showPresets(model) {
    presetsFor = model
    const known = model ? list(presets[model]) : []
    $("presets").replaceChildren(...known.map(name => {
        const id = `${model}_${name}`
        const label = presetLabel(name)
        return el("div", { className: "row" },
            el("div", { className: "grow" },
                el("b", { className: "cut", textContent: label }),
                el("span", { className: "soft cut", textContent: id })),
            el("button", { className: "sec", textContent: "Apply", label: `Apply the ${label} preset`, onclick: () => ask("preset", { preset: id }) }))
    }))
    if (!known.length) $("presets").append(none("No presets are known for this vehicle. Enter a name or hash below to try one."))
    const fits = model ? list(extras[model]) : []
    $("extras-box").hidden = !fits.length
    $("extras").replaceChildren(...fits.map(([label], i) => el("div", { className: "row" },
        el("b", { className: "cut grow", textContent: label }),
        el("button", { className: "sec", textContent: "Fit", label: `Fit the ${label}`, onclick: () => ask("extra", { index: i + 1 }) }))))
}

// [hash, name, category], from weapons.lua.
function showWeapons() {
    const q = $("weapon-search").value.trim().toLowerCase()
    const found = weapons.filter(([, name, kind]) => (weaponKind === "All" || kind === weaponKind)
        && `${name} ${kind}`.toLowerCase().includes(q))
    mark($("weapon-kinds"), weaponKind)
    const top = $("weapons").scrollTop
    $("weapons").replaceChildren(...found.map(([hash, name, kind]) => el("div", { className: "row" },
        el("div", { className: "grow" },
            el("b", { className: "cut", textContent: name }),
            el("span", { className: "soft cut", textContent: kind })),
        el("button", { className: "sec", textContent: "Give", label: `Give me the ${name}`, onclick: () => ask("weapon", { weapon: hash }) }))))
    $("weapons").scrollTop = top
    if (!found.length) $("weapons").append(none("No weapon matches. Try another name or type."))
}

const dollars = n => `$${Number(n).toLocaleString("en-US")}`

function showMoney() {
    const money = state.money ?? {}
    $("holding").textContent = state.holding ?? "Nothing"
    $("cash").textContent = money.error ? "Unknown" : money.cash === undefined ? "…" : dollars(money.cash)
    const noBank = !money.error && money.cash !== undefined && money.bank === undefined
    $("bank").textContent = money.error ? "Unknown" : noBank ? "No account" : money.bank === undefined ? "…" : dollars(money.bank)
    for (const field of $("bank-form").elements) field.disabled = noBank
    $("bank-help").textContent = noBank
        ? "Only the story character has a bank account. A ped the server made has none."
        : "The bank only goes up: the game takes money out of it when you spend."
    $("cash-help").textContent = money.error
        ? `Your game can't read money: ${money.error}.`
        : `At most ${dollars(config.mostCash ?? 20000)} in your pocket, or the game's shops stop working.`
}

// What was typed as a whole number of dollars, or null.
function amount(input) {
    const n = Number($(input).value.replace(/[$,\s]/g, ""))
    return Number.isInteger(n) && n >= 1 ? n : null
}

// From Lua -------------------------------------------------------------------

const told = {
    setup(data) {
        config = data.config
        vehicles = list(data.vehicles)
        presets = data.presets && !Array.isArray(data.presets) ? data.presets : {}
        extras = data.extras && !Array.isArray(data.extras) ? data.extras : {}
        presetsFor = undefined
        $("key").textContent = `${config.key} to close`
        $("stars").replaceChildren(
            ...Array.from({ length: data.stars }, (_, i) => star({ label: i ? `${i + 1} stars` : "1 star", onclick: () => ask("stars", { level: i + 1 }) })),
            el("button", { className: "txt", textContent: "Clear", onclick: () => ask("stars", { level: 0 }) }))
        choices($("run"), config.runSpeeds, "", value => ask("run", { value }))
        choices($("power"), config.enginePowers, "", value => ask("power", { value }))
        choices($("range"), config.nameRanges, "", value => ask("range", { value }))
        choices($("clock-speed"), config.clockSpeeds, "", value => ask("world", { what: "speed", value }))
        choices($("weather"), config.weathers, "sec", value => ask("world", { what: "weather", value }))
        choices($("kinds"), KINDS.map(([label]) => [label, label]), "", value => {
            kind = value
            $("vehicles").scrollTop = 0
            showVehicles()
        })
        showVehicles()
        weapons = list(data.weapons)
        const weaponKinds = ["All", ...new Set(weapons.map(w => w[2]))]
        choices($("weapon-kinds"), weaponKinds.map(k => [k, k]), "", value => {
            weaponKind = value
            $("weapons").scrollTop = 0
            showWeapons()
        })
        showWeapons()
    },
    sections(data) {
        sections = data.sections
        showTab()
    },
    state(data) {
        state = data.state
        showState()
        showMoney()
        $("menu").hidden = !data.shown
        $("active").hidden = data.shown
        if (!data.shown) showActive()
        if (data.shown && !wasShown) {
            closing = false
            say("Ready")
            $("close").blur()
        }
        wasShown = data.shown
    },
    kept(data) {
        kept = { places: list(data.kept.places), favourites: list(data.kept.favourites) }
        showPlaces()
        showVehicles()
    },
    players(data) {
        players = list(data.players)
        showPlayers()
    },
    world(data) {
        world = data.world
        showWorld()
    },
    here(data) {
        for (const axis of ["x", "y", "z"]) $(axis).value = data[axis].toFixed(1)
    },
    names(data) {
        showNames(list(data.names))
    },
    spots(data) {
        moveNames(list(data.spots))
    },
    said(data) {
        say(data.text, data.bad)
    },
}

// From the player ------------------------------------------------------------

for (const button of all("nav button")) button.onclick = () => {
    tab = button.dataset.tab
    if (tab === "teleport") ask("players")
    showTab()
}
for (const button of all("[data-ask]")) button.onclick = () => ask(button.dataset.ask)
for (const button of all("[data-go]")) button.onclick = () => {
    if (button.dataset.go === "waypoint") say("Looking for the ground there.")
    ask("teleport", { kind: button.dataset.go })
}
for (const button of all("[data-switch]")) button.onclick = () => {
    const name = button.dataset.switch
    ask("switch", { name, on: state.on[name] !== true })
}
for (const button of all("[data-value]", $("wanted"))) button.onclick = () => ask("wanted", { mode: button.dataset.value })
for (const button of all("[data-value]", $("lists"))) button.onclick = () => {
    listed = button.dataset.value
    if (listed === "players") ask("players")
    showTab()
}
for (const button of all("[data-value]", $("garage"))) button.onclick = () => {
    garage = button.dataset.value
    showTab()
}
for (const button of all("[data-value]", $("format"))) button.onclick = () => {
    format = button.dataset.value
    if (state.here) showHere()
}
$("to-spawn").onclick = () => {
    garage = "spawn"
    showTab()
}

// "1, -2.5, 30" into X fills all three.
$("x").oninput = () => {
    const parts = $("x").value.match(/-?\d+(\.\d+)?/g) ?? []
    if (parts.length >= 3) for (const [i, axis] of ["x", "y", "z"].entries()) $(axis).value = parts[i]
}
$("coords").onsubmit = event => {
    event.preventDefault()
    const typed = ["x", "y", "z"].map(axis => $(axis).value.trim())
    const [x, y, z] = typed.map(Number)
    if (!typed[0] || !typed[1] || ![x, y, z].every(Number.isFinite)) return say("Enter X and Y as numbers. Z can be empty.", true)
    if (!typed[2]) say("Looking for the ground there.")
    ask("teleport", { kind: "coords", to: typed[2] ? { x, y, z } : { x, y } })
}
$("save-place").onsubmit = event => {
    event.preventDefault()
    const name = $("place-name").value.trim()
    if (!name) return say("Name the place first.", true)
    ask("place", { what: "save", name })
    $("place-name").value = ""
}
$("player-search").oninput = showPlayers
$("vehicle-search").oninput = () => {
    $("vehicles").scrollTop = 0
    showVehicles()
}
$("vehicle-form").onsubmit = event => event.preventDefault()
$("preset-form").onsubmit = event => {
    event.preventDefault()
    const preset = $("preset-name").value.trim()
    if (!preset) return say("Enter a preset name, or a hash such as 0x1234ABCD.", true)
    ask("preset", { preset })
}
$("weapon-search").oninput = () => {
    $("weapons").scrollTop = 0
    showWeapons()
}
$("weapon-form").onsubmit = event => event.preventDefault()
$("cash-form").onsubmit = event => {
    event.preventDefault()
    const n = amount("cash-amount")
    if (!n) return say("Enter an amount of at least $1.", true)
    ask("cash", { what: event.submitter?.dataset.what ?? "add", amount: n })
    $("cash-amount").value = ""
}
$("bank-form").onsubmit = event => {
    event.preventDefault()
    const n = amount("bank-amount")
    if (!n) return say("Enter an amount of at least $1.", true)
    ask("bank", { amount: n })
    $("bank-amount").value = ""
}

$("time").oninput = () => {
    dragging = true
    $("clock").textContent = clockText($("time").value)
}
// Only where it is let go: every step would be a message to the server.
$("time").onchange = () => {
    ask("world", { what: "time", value: Number($("time").value) })
    // The game's clock takes a moment to follow.
    setTimeout(() => { dragging = false }, 700)
}
for (const button of all("[data-value]", $("times"))) button.onclick = () => ask("world", { what: "time", value: Number(button.dataset.value) })
$("frozen").onclick = () => ask("world", { what: "frozen", value: world.frozen !== true })

$("close").onclick = () => ask("close")

// Closes as the key comes up, so that the game, which watches the same key,
// never sees it go down and opens the menu again. `closing` leaves out the
// press that opened it.
let closing = false
const closes = event => event.key === "Escape" || event.key === config.key
addEventListener("keydown", event => {
    if (!closes(event)) return
    event.preventDefault()
    if (!event.repeat) closing = true
})
addEventListener("keyup", event => {
    if (!closes(event) || !closing) return
    closing = false
    ask("close")
})

// Last: what Lua sent while the page loaded arrives at once.
ugc.onMessage(data => told[data.type]?.(data))
