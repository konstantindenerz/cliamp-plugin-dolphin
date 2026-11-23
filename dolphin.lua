-- Dolphin: a pod of dolphins at the waterline, drawn with Braille dots.
-- The camera travels along with them. Their flukes beat on the beat, one of
-- them leaps on every downbeat, and on a drop all of them leap at once.

local p = plugin.register({
	name = "Dolphin",
	type = "visualizer",
	version = "0.1.0",
	description = "Dolphins leaping to the beat",
	permissions = { "keymap" }, -- for the theme key
})

local abs, floor, max, min = math.abs, math.floor, math.max, math.min
local sin, cos, exp, sqrt = math.sin, math.cos, math.exp, math.sqrt
local atan2 = math.atan2 or math.atan
local pi, huge = math.pi, math.huge
local TAU = 2 * pi

local BANDS = 10

-- Simulation step in seconds. Independent of how often cliamp calls render.
local TICK = 0.025

local SILENCE_STOP = 0.5 -- s of silence before the pod stops leaping
local FLUX_LEN = 240 -- ticks of onset history the tempo is read from (6 s)

local function clamp(v, lo, hi)
	return v < lo and lo or v > hi and hi or v
end

-- cliamp only strips a trailing "# comment" from quoted values, so config
-- values are parsed by their leading part and the rest is ignored.
local function conf_num(key, default, lo, hi)
	local n = tonumber((p:config(key) or ""):match("^%s*([%d.]+)") or "")
	return max(lo, min(hi, n or default))
end

-- Themes and colors ------------------------------------------------------

local RESET = "\27[0m"

-- A color is packed into one number, each channel rounded to a step of 4,
-- so close shades share their escape sequence. FG and BG cache those.
-- Keyed by k + 0.5: gopher-lua grows the array part of a table up to a
-- whole number key, and keys go up to 262143.
local FG, BG = {}, {}

local function key(r, g, b)
	-- 255 / 4 rounds up to 64, which would spill into the next channel.
	r, g, b =
		min(63, floor(clamp(r, 0, 255) / 4 + 0.5)),
		min(63, floor(clamp(g, 0, 255) / 4 + 0.5)),
		min(63, floor(clamp(b, 0, 255) / 4 + 0.5))
	return (r * 64 + g) * 64 + b
end

local function channels(k)
	local b = k % 64
	local g = (k - b) / 64 % 64
	local r = floor(k / 4096)
	return min(255, floor(r * 4.05)), min(255, floor(g * 4.05)), min(255, floor(b * 4.05))
end

local function fg(k)
	local code = FG[k + 0.5]
	if not code then
		code = string.format("\27[38;2;%d;%d;%dm", channels(k))
		FG[k + 0.5] = code
	end
	return code
end

local function bg(k)
	local code = BG[k + 0.5]
	if not code then
		code = string.format("\27[48;2;%d;%d;%dm", channels(k))
		BG[k + 0.5] = code
	end
	return code
end

-- Mixes two colors given as {r, g, b}.
local function mix(a, b, t)
	return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }
end

-- The colors of the theme in use, as {r, g, b}, and its sun.
local C = {}
local sun_style = "stripes"

local THEMES, THEME_ORDER, find_theme, apply_theme

do
	local KEYS = {
		"sky",
		"horizon",
		"sun",
		"sun2",
		"sea",
		"deep",
		"dolphin",
		"belly",
		"foam",
		"hot",
		"drop",
		"back",
		"grid",
	}

	-- back is the terminal background the theme is made for, grid the neon
	-- floor of the sea. style is the
	-- sun: a disc with bands that open towards the bottom, a moon with
	-- stars, or a plain disc.
	THEMES = {
		sunset = {
			title = "Sunset",
			style = "stripes",
			sky = "1e0b45",
			horizon = "ff7a59",
			sun = "ffd36b",
			sun2 = "ff4f8b",
			sea = "3b1f73",
			deep = "060c24",
			dolphin = "9fb6dd",
			belly = "eef3ff",
			foam = "c9f6ff",
			hot = "ffffff",
			drop = "62f7ff",
			back = "0a0612",
			grid = "ff4fd8",
		},
		night = {
			title = "Night",
			style = "moon",
			sky = "040a1f",
			horizon = "1f3f78",
			sun = "eef3ff",
			sun2 = "b9c8ff",
			sea = "0f2852",
			deep = "020611",
			dolphin = "8aa6d4",
			belly = "dfe9ff",
			foam = "bfe6ff",
			hot = "ffffff",
			drop = "b38cff",
			back = "02040a",
			grid = "4f8bff",
		},
		lagoon = {
			title = "Lagoon",
			style = "plain",
			sky = "1468b8",
			horizon = "a6ecff",
			sun = "fff6c2",
			sun2 = "ffc95c",
			sea = "1bb3c4",
			deep = "032c40",
			dolphin = "2f5a78",
			belly = "e2f8ff",
			foam = "ffffff",
			hot = "ffffff",
			drop = "ff5fa8",
			back = "001018",
			grid = "ffffff",
		},
		tokyonight = {
			title = "Tokyo Night",
			style = "stripes",
			sky = "16161e",
			horizon = "bb9af7",
			sun = "e0af68",
			sun2 = "f7768e",
			sea = "24283b",
			deep = "0f0f17",
			dolphin = "7dcfff",
			belly = "c0caf5",
			foam = "c0caf5",
			hot = "ffffff",
			drop = "9ece6a",
			back = "1a1b26",
			grid = "bb9af7",
		},
		catppuccin = {
			title = "Catppuccin",
			style = "stripes",
			sky = "181825",
			horizon = "cba6f7",
			sun = "f9e2af",
			sun2 = "f38ba8",
			sea = "313244",
			deep = "11111b",
			dolphin = "89dceb",
			belly = "cdd6f4",
			foam = "cdd6f4",
			hot = "ffffff",
			drop = "a6e3a1",
			back = "1e1e2e",
			grid = "f5c2e7",
		},
		gruvbox = {
			title = "Gruvbox",
			style = "stripes",
			sky = "1d2021",
			horizon = "d65d0e",
			sun = "fabd2f",
			sun2 = "fb4934",
			sea = "3c3836",
			deep = "1d2021",
			dolphin = "83a598",
			belly = "ebdbb2",
			foam = "ebdbb2",
			hot = "fbf1c7",
			drop = "b8bb26",
			back = "282828",
			grid = "fe8019",
		},
		kode = {
			title = "Kode",
			style = "stripes",
			sky = "140c2c",
			horizon = "9375ee",
			sun = "deee75",
			sun2 = "ee75d2",
			sea = "1d6b5a",
			deep = "02120e",
			dolphin = "8fd8c0",
			belly = "f0fff9",
			foam = "c8f5e6",
			hot = "ffffff",
			drop = "deee75",
			back = "000000",
			grid = "9375ee",
		},
	}
	-- The order the theme key cycles through.
	THEME_ORDER = { "sunset", "night", "lagoon", "tokyonight", "catppuccin", "gruvbox", "kode" }

	-- "Tokyo Night", "tokyo-night" and "tokyonight" all match, and so does a
	-- name with a suffix like "catppuccin-mocha". Without a match it returns
	-- nil and the normalized name.
	function find_theme(name)
		name = (name or ""):lower():match("^[%w%s_%-]*"):gsub("[^%w]", "")
		if THEMES[name] then
			return name
		end
		for _, known in ipairs(THEME_ORDER) do
			if #known < #name and name:sub(1, #known) == known then
				return known
			end
		end
		return nil, name
	end

	local function rgb(hex)
		return { tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16) }
	end

	-- Every color can be overridden in the config as "#rrggbb", the # may be
	-- left out. The space ends a value that has nothing after it.
	function apply_theme(name)
		local def = THEMES[name]
		for _, k in ipairs(KEYS) do
			local hex = ((p:config(k) or "") .. " "):match("^%s*#?(%x%x%x%x%x%x)%X")
			C[k] = rgb(hex or def[k])
		end
		sun_style = def.style
	end
end

-- The theme key saves its pick in the store, together with the theme the
-- config named at that time. On the next start the pick wins as long as the
-- config still names the same theme, so whichever changed last counts.
local theme, theme_changed = "sunset", false

-- Time of the last render. Other visualizers bind the same key, so it only
-- counts while the dolphins are on screen. destroy runs when cliamp switches
-- to another visualizer and clears it.
local shown_at = -huge

do
	local cfg_theme = p:config("theme") or ""
	local saved = cliamp.store.get("theme")
	if type(saved) == "string" and THEMES[saved] and cliamp.store.get("config") == cfg_theme then
		theme = saved
	else
		if saved ~= nil then
			-- The config changed since. Drop the pick, or it comes back when
			-- the config is set back to the old theme.
			cliamp.store.clear()
		end
		local found, unknown = find_theme(cfg_theme)
		if found then
			theme = found
		elseif unknown ~= "" then
			cliamp.log.warn("unknown theme " .. unknown .. ", using " .. theme)
		end
	end
	apply_theme(theme)

	local function set_theme(name)
		theme, theme_changed = name, true
		apply_theme(name)
		cliamp.store.set("theme", name)
		cliamp.store.set("config", cfg_theme)
		cliamp.message("Dolphin: " .. THEMES[name].title)
	end

	-- theme_key = "off" leaves the key unbound.
	local bound = (p:config("theme_key") or "ctrl+t"):lower():match("^%s*([%w+_%-]*)")
	if bound ~= "" and bound ~= "off" then
		local ok, err = p:bind(bound, "Next theme", function()
			-- A paused or stopped player renders every 1.5 s.
			if os.clock() - shown_at > 3 then
				return
			end
			for i, name in ipairs(THEME_ORDER) do
				if name == theme then
					return set_theme(THEME_ORDER[i % #THEME_ORDER + 1])
				end
			end
		end)
		if not ok then
			cliamp.log.warn("can't bind " .. bound .. ": " .. tostring(err))
		end
	end

	-- cliamp plugins call "Dolphin" theme [name]. The shell splits
	-- "Tokyo Night" into two arguments.
	p:command("theme", function(args)
		local name = find_theme(table.concat(args, " "))
		if name then
			set_theme(name)
			return THEMES[name].title
		end
		local lines = {}
		for i, known in ipairs(THEME_ORDER) do
			lines[i] = (known == theme and "* " or "  ") .. THEMES[known].title
		end
		return table.concat(lines, "\n")
	end)
end

-- delay_ms holds the bands back, for a cliamp that hands plugins the audio
-- before it is heard. In ticks, one second at most.
local DELAY = floor(conf_num("delay_ms", 0, 0, 1000) / (TICK * 1000) + 0.5)

-- pulse scales how much of the beat shows: 0 is off, 2 is double.
local PULSE = conf_num("pulse", 1, 0, 2)

local POD = 3
-- The display of a car stereo at the bottom is off unless asked for: the
-- floor of the sea makes better use of the room.
local HUD = (p:config("hud") or ""):lower():match("^%s*on") ~= nil

-- State -----------------------------------------------------------------

local s

local function filled(n, v)
	local t = {}
	for i = 1, n do
		t[i] = v
	end
	return t
end

-- Stable pseudo-random number in [0, 1) for item i. slot selects the stream.
local function hash(i, slot)
	local x = sin(i * 12.9898 + slot * 78.233) * 43758.5453
	return x - floor(x)
end

-- The scene is laid out in units: SCENE_H of them from the top of the sky
-- to the floor of a tall panel, HORIZON of them down to the water line.
-- resize sets how many dots a unit is and which part of the scene the
-- panel shows: x from 0 to scene_w, y from view_top to sea_floor. A flat
-- panel zooms in on the water line.
local SCENE_H, HORIZON = 136, 54
local unit, scene_w, view_top, view_h, sea_floor = 1, 220, 0, SCENE_H, SCENE_H

-- A dolphin is LEN units long, its spine NODES joints. The body follows the
-- path its head took, so it bends through a leap by itself.
local LEN, NODES = 54, 17
-- The floor: depth from the camera to the far edge, and the lines across it.
-- It moves one line closer on every beat.
local GRID_FAR, GRID_LINES = 7, 9
local GRID_STEP = (GRID_FAR - 1) / GRID_LINES
local TRAIL = 160 -- ticks of the path of the head that are kept
-- The pod swims through the water at V_VIS units/s, whatever the camera
-- does. It sets which way the dolphins point: a dolphin that falls back on
-- the panel still swims forward.
local V_VIS = 28

-- The pod from near to far. The one in front is large and swims deep, the
-- ones behind are small and swim close under the surface, so the picture
-- has depth. ORDER says which of them swims where, from left to right: the
-- large one a bit left of the middle, the others around it.
local SIZES = { 1.8, 1.1, 0.68 }
local ORDER = { 2, 1, 3 }

local function size_of(i)
	return SIZES[ORDER[i]]
end

-- Where the head of dolphin i of n swims on the panel. They overlap a bit,
-- since they swim at different depths, and the pod stays together on a
-- wide panel instead of spreading out.
local function slot_x(i, n, width)
	width = width or scene_w
	local gaps, at = 0, 0
	for k = 1, n - 1 do
		local g = 0.42 * LEN * (size_of(k) + size_of(k + 1))
		gaps = gaps + g
		if k < i then
			at = at + g
		end
	end
	local scale = gaps > 0 and min(1, width * 0.62 / gaps) or 1
	return width * 0.47 + (at - gaps / 2) * scale + LEN * size_of(i) / 2
end

-- Lays the path out straight behind the head, as if it had been swimming
-- level for a while.
local function straighten(d)
	local step = V_VIS * TICK
	local x, y = d.x + s.vis + d.ahead, d.y
	for k = 0, TRAIL - 1 do
		local i = (d.head - k - 1) % TRAIL + 1
		d.trail_x[i], d.trail_y[i] = x - k * step, y
	end
end

local function new_dolphin(i)
	local d = {
		i = i,
		x = slot_x(i, POD), -- head on the panel, in units
		y = HORIZON + 8 + (size_of(i) - 0.5) * 28 + hash(i, 4) * 3,
		vx = 0, -- on the panel; the water passes by at V_VIS on top of that
		ahead = 0, -- how much further it got through the water than V_VIS
		ahead_v = 0, -- and how fast, to stretch a leap into a wide arc
		vy = 0,
		h = 0, -- heading as drawn, 0 is facing right
		mode = "swim", -- "prep" before a leap, then "rise", "air" and for a big one "dive"
		phase = hash(i, 2) * TAU, -- of the slow up and down while it swims
		tail = hash(i, 3) * TAU, -- of the stroke of the flukes
		amp = 0.22, -- of the stroke, in rad at the tail
		bias = 0, -- its place moves to where it landed and then back
		above = false,
		size = size_of(i),
		wake = 0,
		head = TRAIL, -- newest entry of the trail
		trail_x = filled(TRAIL, 0), -- the path of the head, in the water
		trail_y = filled(TRAIL, 0),
		ghost_x = {}, -- the back as it was drawn last, for the afterimage
		ghost_y = {},
		ghost_n = 0,
	}
	d.lane = d.y - HORIZON
	straighten(d)
	return d
end

local function reset()
	s = {
		clock = 0, -- s of playback; stands still while paused
		time = 0, -- s of everything, also pauses
		loud = 0, -- overall level, smoothed, 0..1
		playing = false,
		-- In a pause the water holds its breath. hush is how fast time
		-- still runs, from 1 down to 0; slow is the time it has to run.
		hush = 1,
		slow = 0,
		mute = 0, -- s left in which hits are ignored
		has_prev = false,

		-- Tempo. flux is a ring of the onset strength per tick, the newest
		-- at flux_head. beat is the period in s (0 = none yet), beat_at the
		-- time of a beat. rival is a period that may take over, rival_count
		-- how many checks in a row it has won.
		flux = filled(FLUX_LEN, 0),
		flux_head = FLUX_LEN,
		since_tempo = 0, -- ticks
		beat = 0,
		beat_at = 0,
		confidence = 0, -- 0..1
		rival = 0,
		rival_count = 0,
		beats = 0, -- beats so far, for the weak strokes

		-- Slow averages of the top three bands and of all of them. Music
		-- with hardly any highs, like lo-fi, counts as calm.
		avg_top = 0,
		avg_all = 0,
		calm = false,

		-- Drops: a short energy average against a long one.
		energy_fast = 0,
		energy_slow = 0,
		drop_at = -huge,
		drop = 0, -- envelope, 0..1
		-- A mid average against a very long one: how loud this part of the
		-- track is, -1 to 1. low is how long it has been clearly quieter.
		energy_mid = 0,
		energy_long = 0,
		swell = 0,
		low = 0,
		loud_part = false, -- the mid average is up, until it falls back
		burst = 0, -- strokes left of the drop
		heard = 0, -- s of sound since the last silence
		quiet = SILENCE_STOP, -- s of silence

		-- thump is the pulse of the beat and snap that of the snare: both
		-- jump on a hit and decay right away. predicted_at is the last beat
		-- that came from the tempo instead of a kick.
		thump = 0,
		snap = 0,
		predicted_at = -huge,
		beat_phase = 0,
		phase = 0, -- part of the beat since the last one, 0..1

		-- Beats the scene moves on. Each one owes the camera and the floor
		-- a step, paid off quickly, so they move in a push per beat. env is
		-- the punch of the last one, lock how sure the beats are.
		pulse_at = -huge,
		pulse_amp = 0,
		pulse_p = 0.5, -- s to the next one
		pending = false,
		env = 0,
		kick = 0, -- the beat as the picture shows it, 0..1.5
		drive = 0.5, -- how hard the music drives the scene, 0.15 for lo-fi to 1
		lock = 0,
		cam_owed = 0,
		grid_owed = 0,
		speed = 20, -- how fast the camera moves right now
		slow_count = 0,
		tempo_level = 0,
		kflux = filled(FLUX_LEN, 0),

		kick_at = -huge,
		snare_at = -huge,
		hat_count = 0,
		hat_at = -huge,
		hat_strength = 0,
		-- The beat is read in one octave, so 174 BPM comes out as 87. fast
		-- is set when half the beat repeats about as well as the beat: the
		-- music is twice as fast as read. pace is how fast it feels, 1 at
		-- 124 BPM, and moves the whole scene.
		fast = false,
		half_fit = 0,
		pace = 1,

		-- Range of each band. Starts inverted, so the first frame sets it.
		band_min = filled(BANDS, 1),
		band_max = filled(BANDS, 0),
		level = filled(BANDS, 0), -- each band within its range, smoothed
		peak = filled(BANDS, 0), -- and its peak, for the display
		prev = filled(BANDS, 0),
		typical = { 0, 0, 0 }, -- usual hit strength per drum
		delay_ring = {}, -- the bands of the last DELAY ticks
		delay_at = 0,
		delayed = filled(BANDS, 0),
		last_bands = filled(BANDS, 0), -- the bands of the previous frame
		clean = filled(BANDS, 0),
		mid_bands = filled(BANDS, 0),

		-- Kick, snare, hi-hat. A hit is a rise over bands from..to that
		-- tops mean + k * deviation of the recent rises, and floor. gap is
		-- the least distance between two hits in ticks: 240 kicks a minute.
		onsets = {
			{ from = 1, to = 3, k = 2.0, floor = 0.05, gap = 10 },
			{ from = 4, to = 6, k = 2.0, floor = 0.04, gap = 8 },
			{ from = 7, to = 10, k = 1.8, floor = 0.025, gap = 6 },
		},

		-- The camera travels right all the time. cam is the world x of the
		-- left edge of the panel, in units. vis is how far the water has
		-- passed the pod.
		cam = 0,
		cam_v = 20,
		vis = 0,
		vis_v = V_VIS,
		grid = 0, -- how far the floor has moved towards the camera, in depth
		flow = 0, -- time of the waves, which runs faster on a drop
		brk = 0, -- 0..1, how deep into a break the music is
		punch = 0, -- the jolt of a drop
		stroke_at = -huge,
		strokes = 0,
		next = 1, -- the dolphin whose turn it is to leap

		dolphins = {},
		parts = {}, -- spray, drops and bubbles, in the world
		ripples = {},
	}
	for _, o in ipairs(s.onsets) do
		o.mean, o.dev, o.since, o.over = 0.03, 0.02, o.gap, 0
	end
	for i = 1, DELAY do
		s.delay_ring[i] = filled(BANDS, 0)
	end
	for i = 1, POD do
		s.dolphins[i] = new_dolphin(i)
	end
end

reset()

-- Swimming -------------------------------------------------------------

-- stroke beats the flukes and lines up the leaps, leap_all sends the whole
-- pod up, world moves everything by a tick, refit keeps the pod on the
-- panel when its size changes.
local stroke, leap_all, world, surface_y, refit

do
	local MAX_PARTS = 500
	local CRUISE = 24 -- units/s the camera travels at 124 BPM
	local SHALLOW = 9 -- depth a dolphin comes up to before it leaps
	local TAIL_AT_BEAT = 1.3 -- phase of the stroke on a beat: the flukes pass level, fastest
	-- Height of each kind of leap, and the speed it stays under at the
	-- surface, so it is smooth at 20 frames a second. Both grow with the
	-- size of the dolphin: one far away leaps less high.
	local KINDS = { hop = { 7, 40 }, leap = { 20, 55 }, soar = { 32, 65 } }

	local function period()
		return clamp(s.beat > 0 and s.beat or 0.8, 0.3, 1.5)
	end

	-- Height of the water at world x, in units. The spectrum sets how rough
	-- it is across the panel; the pattern itself belongs to the world, so it
	-- slides by as the camera travels.
	function surface_y(x)
		local u = clamp((x - s.cam) / scene_w, 0, 1) * (BANDS - 1)
		local i = min(BANDS - 1, floor(u))
		local f = u - i
		local level = s.level[i + 1] * (1 - f) + s.level[min(BANDS, i + 2)] * f
		local kick = s.kick
		local y = 0.9 * sin(x * 0.08 + s.flow * 1.2) + 0.6 * sin(x * 0.19 - s.flow * 2.1)
		y = y + level * 2.6 * sin(x * 0.42 + s.flow * 4) * (1 + 1.2 * kick)
		y = y + s.drop * 2.2 * sin(x * 0.05 - s.time * 6)
		return HORIZON + y * (1 - 0.6 * s.brk) - 2 * kick
	end

	local function add(kind, x, y, vx, vy, life)
		if #s.parts < MAX_PARTS then
			s.parts[#s.parts + 1] = { kind = kind, x = x, y = y, vx = vx, vy = vy, life = life, max = life }
		end
	end

	-- A crown of spray: drops thrown out in a fan, so it reads as one sheet
	-- of water and not as noise.
	local function crown(x, y, n, power, vx)
		for k = 1, n do
			local a = pi * (0.12 + 0.76 * (k - 0.5) / n) + (hash(s.time * 31 + k, 20) - 0.5) * 0.2
			local speed = (30 + 26 * hash(s.time * 13 + k, 22)) * power
			add(
				"spray",
				x + cos(a) * 2,
				y,
				-cos(a) * speed + vx * 0.3,
				-sin(a) * speed,
				0.5 + 0.5 * hash(s.time * 7 + k, 23)
			)
		end
	end

	local function splash(x, y, power, vx)
		crown(x, y, floor(8 + 18 * power), power, vx)
		s.ripples[#s.ripples + 1] = { x = x, at = s.time, power = power }
	end

	-- Air time, speed at the surface and gravity of a leap of a height. The
	-- air time is a whole number of beats, so it lands on a beat, and long
	-- enough that the leap stays slower than most.
	local function plan(height, most)
		local beat = period()
		local t = beat * max(1, math.ceil(4 * height / most / beat - 0.05))
		return t, 4 * height / t, 8 * height / (t * t)
	end

	-- Height and top speed of a leap of a kind for dolphin d. It never
	-- leaves the panel at the top, not even with the loop of a somersault.
	local function measure(d, kind, flip)
		local k = KINDS[kind]
		local room = 0.8 * (HORIZON - view_top)
		if flip then
			room = max(0.4 * room, room - 0.64 * LEN * d.size)
		end
		return min(k[1] * d.size, room), k[2] * d.size
	end

	-- Lines up a leap that breaks the surface at breach_at. The dolphin
	-- first comes up to shallow water, then rises along a smooth curve.
	local function leap(d, kind, breach_at, flip)
		if d.mode ~= "swim" and d.mode ~= "prep" then
			return false
		end
		d.mode, d.kind, d.breach_at, d.flip = "prep", kind, breach_at, flip
		return true
	end

	-- The next dolphin in turn that is free leaps.
	local function leap_next(kind, breach_at)
		local n = #s.dolphins
		for k = 0, n - 1 do
			local d = s.dolphins[(s.next + k - 1) % n + 1]
			if d.mode == "swim" and leap(d, kind, breach_at, false) then
				s.next = d.i % n + 1
				return
			end
		end
	end

	-- Every stroke beats the flukes harder for a moment. Two beats before
	-- every fourth stroke the next dolphin gets ready, so it leaps on it.
	-- While the music builds up out of a break they hop on every beat, two
	-- beats after it.
	function stroke(strength)
		s.strokes = s.strokes + 1
		for _, d in ipairs(s.dolphins) do
			d.amp = max(d.amp, 0.22 + 0.28 * strength)
		end
		local beat = period()
		if s.brk > 0.3 and s.energy_fast > s.energy_mid * 1.15 then
			leap_next("hop", s.time + 2 * beat)
		elseif s.strokes % 4 == 2 then
			leap_next("leap", s.time + 2 * beat)
		end
	end

	-- On a drop all of them leap, an eighth of a beat apart, and the
	-- middle-sized one turns a somersault: the big one in front is too
	-- long for a loop. A dolphin that is in the air already goes again as
	-- soon as it is back in the water. The whole surface throws up spray.
	function leap_all()
		local beat = period()
		local front, flipper = 0, nil
		for _, d in ipairs(s.dolphins) do
			front = max(front, d.size)
		end
		for _, d in ipairs(s.dolphins) do
			if d.size < front and (not flipper or d.size > flipper.size) then
				flipper = d
			end
		end
		for i, d in ipairs(s.dolphins) do
			local flip = d == flipper
			local _, v0 = plan(measure(d, "soar", flip))
			local need = max(0.35, 3 * max(1, d.y - HORIZON) / v0)
			local at = s.time + beat * max(1, math.ceil(need / beat)) + (i - 1) * beat / 8
			if not leap(d, "soar", at, flip) then
				d.encore = flip and "flip" or "soar"
			end
		end
		local step = max(12, scene_w / 24)
		for x = 6, scene_w, step do
			local wx = s.cam + x + hash(x, 25) * 8
			splash(wx, surface_y(wx), 0.6, s.cam_v)
		end
	end

	-- Moves dolphin d by dx on the panel, with its path and afterimage.
	local function shift(d, dx)
		d.x = d.x + dx
		for k = 1, TRAIL do
			d.trail_x[k] = d.trail_x[k] + dx
		end
		for k = 1, d.ghost_n do
			d.ghost_x[k] = d.ghost_x[k] + dx
		end
	end

	-- After a resize each dolphin keeps its place in the pod, and how far
	-- it is from it in shares of the width. Spray and ripples belong to the
	-- old picture.
	function refit(old_w)
		local n = #s.dolphins
		for _, d in ipairs(s.dolphins) do
			local away = (d.x - slot_x(d.i, n, old_w)) * scene_w / old_w
			local x = clamp(slot_x(d.i, n) + away, LEN * 0.6, scene_w - 6)
			shift(d, x - d.x)
			d.bias = 0
			-- A flat panel shows less water, and the dolphin has to fit.
			local lowest = sea_floor - 4 - 0.1 * LEN * d.size
			if d.y > lowest then
				local dy = lowest - d.y
				d.y = lowest
				for k = 1, TRAIL do
					d.trail_y[k] = d.trail_y[k] + dy
				end
				for k = 1, d.ghost_n do
					d.ghost_y[k] = d.ghost_y[k] + dy
				end
			end
		end
		s.parts, s.ripples = {}, {}
	end

	-- Where the path of the head was dist units back, in the water.
	local function trail_at(d, dist)
		local tx, ty, i = d.trail_x, d.trail_y, d.head
		local px, py, walked = tx[i], ty[i], 0
		for _ = 1, TRAIL - 1 do
			local j = (i - 2) % TRAIL + 1
			local dx, dy = tx[j] - px, ty[j] - py
			local dl = sqrt(dx * dx + dy * dy)
			if walked + dl >= dist then
				local f = dl > 0 and (dist - walked) / dl or 0
				return px + dx * f, py + dy * f
			end
			walked, px, py, i = walked + dl, tx[j], ty[j], j
		end
		return px, py
	end

	-- Where it swims when it is not about to leap.
	local function depth_of(d, bottom)
		return min(HORIZON + d.lane + s.brk * 14 * d.size + 2 * sin(d.phase), bottom)
	end

	-- Back in the water for good. Its place moves to where it is now.
	local function landed(d, home)
		d.mode = "swim"
		d.bias = clamp(d.x - home, -40, 40)
		if d.encore then
			leap(d, "soar", s.time + 2 * period(), d.encore == "flip")
			d.encore = nil
		end
	end

	local function move_dolphin(d, active)
		local beat = period()
		local L = LEN * d.size
		local pace = active and 1 or 0.3
		d.tail = d.tail + TICK * TAU / beat * pace
		-- On a sure beat the flukes are pulled into step with it, so they
		-- sweep down on the beat, one a little after the other.
		if active and s.beat > 0 and s.confidence >= 0.5 then
			local at = (s.clock - s.beat_at) / s.beat
			local want = TAU * (at - floor(at)) + TAIL_AT_BEAT + (d.i - 1) * 0.35
			d.tail = d.tail + ((want - d.tail + pi) % TAU - pi) * (1 - exp(-TICK / 0.5))
		end
		local kick = s.kick
		d.amp = d.amp + (0.22 + 0.14 * kick - d.amp) * (1 - exp(-TICK / 0.12))

		-- Each one keeps a place on the panel and drifts around it. On a
		-- drop they shoot ahead, in a break they fall back.
		local wide = min(1, scene_w / 220)
		local home = slot_x(d.i, #s.dolphins)
			+ 12 * wide * sin(s.time * 0.37 + d.i * 2.1)
			+ s.drop * min(scene_w * 0.14, 40)
			- s.brk * min(scene_w * 0.06, 16)
		local slot = clamp(home + d.bias, L * 0.6, scene_w - 6)
		d.bias = d.bias * exp(-TICK / 4)
		if d.mode ~= "air" then
			-- Two dolphins side by side give way to each other, or their
			-- outlines turn into a tangle.
			local apart = 0
			for _, e in ipairs(s.dolphins) do
				-- Only those at about the same depth: the others pass in
				-- front or behind.
				local dx, reach = d.x - e.x, LEN * (d.size + e.size) * 0.55
				if e ~= d and abs(dx) < reach and abs(d.y - e.y) < 0.12 * LEN * (d.size + e.size) then
					apart = apart + (reach - abs(dx)) * (dx >= 0 and 1 or -1) * 1.5
				end
			end
			local fast = d.x < 0 and 1.2 or 0.8
			local want = clamp(0.8 * (slot - d.x) + apart, -0.25 * V_VIS, fast * V_VIS)
			d.vx = d.vx + (want - d.vx) * (1 - exp(-2 * TICK))
		end

		local bottom = sea_floor - 4 - 0.1 * L
		if d.mode == "swim" or d.mode == "prep" then
			d.phase = d.phase + TICK * pi / beat * pace
			local target = d.mode == "prep" and min(HORIZON + SHALLOW * d.size + 2 * sin(d.phase), bottom)
				or depth_of(d, bottom)
			d.vy = d.vy + ((target - d.y) * 6 - d.vy * 3.5) * TICK
			d.y = d.y + d.vy * TICK
			if d.mode == "prep" then
				local air, v0, g = plan(measure(d, d.kind, d.flip))
				-- Rising takes long enough that it turns upwards gently.
				local need = max(0.35, 3 * max(1, d.y - HORIZON) / v0)
				if s.time >= d.breach_at - need then
					-- Late is better than a jerk: a rise never takes less
					-- than it needs.
					d.mode, d.rise_at, d.rise_t = "rise", s.time, max(need, d.breach_at - s.time)
					d.y0, d.vy0, d.v0, d.air_t, d.g = d.y, d.vy, v0, air, g
				end
			end
		elseif d.mode == "rise" then
			-- A Hermite curve from where it is to the surface, arriving at
			-- the speed of the leap. Position and speed stay continuous.
			local u = min(1, (s.time - d.rise_at) / d.rise_t)
			local u2, u3, t = u * u, u * u * u, d.rise_t
			local y1, v1 = HORIZON, -d.v0
			d.y = (2 * u3 - 3 * u2 + 1) * d.y0
				+ (u3 - 2 * u2 + u) * t * d.vy0
				+ (3 * u2 - 2 * u3) * y1
				+ (u3 - u2) * t * v1
			d.vy = (
				(6 * u2 - 6 * u) * d.y0
				+ (3 * u2 - 4 * u + 1) * t * d.vy0
				+ (6 * u - 6 * u2) * y1
				+ (3 * u2 - 2 * u) * t * v1
			) / t
			if u >= 1 then
				d.mode, d.air_at, d.vy = "air", s.time, v1
				d.vx = clamp(d.vx + 0.15 * V_VIS, -0.3 * V_VIS, 0.6 * V_VIS)
			end
		elseif d.mode == "air" then
			d.vy = d.vy + d.g * TICK
			d.y = d.y + d.vy * TICK
			-- A leap doesn't carry it off the panel.
			if d.x > scene_w - 8 then
				d.vx = min(d.vx, 0)
			end
			if d.vy > 0 and d.y > surface_y(d.x + s.cam) + 2 then
				d.flip = false
				if d.size >= 1.4 then
					-- A long body keeps its speed into the water and only
					-- then levels out, or its tail stands in the air while
					-- the rest of it crawls after the head.
					-- It goes straight down to its own depth and levels out
					-- there in one curve, so it doesn't dip a second time.
					local hv = s.vis_v + d.ahead_v + d.vx
					d.mode, d.dive_at = "dive", s.time
					d.dive_v, d.dive_a = sqrt(hv * hv + d.vy * d.vy), atan2(d.vy, hv)
					d.dive_v0 = d.dive_v
					local need = max(1, depth_of(d, bottom) - d.y)
					d.dive_r = clamp(need / max(0.05, 1 - cos(d.dive_a)), 0.45 * L, 0.8 * L)
				else
					landed(d, home)
				end
			end
		elseif d.mode == "dive" then
			d.dive_v = d.dive_v * exp(-TICK / 1.5)
			-- Straight on while the curve would level out above its depth.
			if depth_of(d, bottom) - d.y <= d.dive_r * (1 - cos(d.dive_a)) then
				d.dive_a = max(0, d.dive_a - d.dive_v / d.dive_r * TICK)
			end
			d.vy = d.dive_v * sin(d.dive_a)
			d.y = min(d.y + d.vy * TICK, bottom)
			local tx, ty = trail_at(d, L)
			local under = ty > surface_y(tx - s.vis - d.ahead + s.cam) + 1
			if (under and d.dive_a < 0.05) or s.time - d.dive_at > 3 * L / d.dive_v0 then
				landed(d, home)
			end
		end
		d.x = d.x + d.vx * TICK

		-- Far off the right edge it comes back from the left, behind the
		-- camera.
		if d.mode == "swim" and d.x - L > scene_w + 10 then
			d.x, d.vx, d.bias = -4, V_VIS, 0
			straighten(d)
		end

		-- A leap rises and falls fast against how fast the water passes,
		-- so the path would be a hairpin that the body can't follow. In
		-- the air a dolphin goes faster through the water, so the top of
		-- its path is a curve at least about as wide as it is long. Seen
		-- from the side that only makes the arc wider; it keeps its place
		-- on the panel.
		local wide_v = 0
		if d.mode == "dive" then
			wide_v = max(0, d.dive_v * cos(d.dive_a) - s.vis_v - d.vx)
		elseif d.mode == "rise" or d.mode == "air" then
			wide_v = clamp(sqrt(0.9 * L * d.g) - s.vis_v - d.vx, 0, 3 * V_VIS)
			-- Gently on the way up, or the heading jumps as it sets off.
			if d.mode == "rise" then
				local u = min(1, (s.time - d.rise_at) / d.rise_t)
				wide_v = wide_v * u * u
			end
		end
		if d.mode == "dive" then
			d.ahead_v = wide_v
		else
			d.ahead_v = d.ahead_v + (wide_v - d.ahead_v) * (1 - exp(-TICK / 0.3))
		end
		d.ahead = d.ahead + d.ahead_v * TICK

		-- The heading as drawn: the water passes at vis_v.
		d.h = atan2(d.vy, s.vis_v + d.ahead_v + d.vx)
		local hx, hy = d.x + s.vis + d.ahead, d.y
		if d.flip and d.mode == "air" then
			-- A somersault: the head runs a loop around a point above the
			-- path in the middle of the leap, and the body follows it.
			local u = clamp(((s.time - d.air_at) / d.air_t - 0.2) / 0.6, 0, 1)
			local phi = TAU * u * u * (3 - 2 * u)
			local r = 0.32 * L
			local ux, uy = sin(d.h), -cos(d.h)
			hx = hx + ux * r - r * (ux * cos(phi) + uy * sin(phi))
			hy = hy + uy * r - r * (uy * cos(phi) - ux * sin(phi))
		end
		d.head = d.head % TRAIL + 1
		d.trail_x[d.head], d.trail_y[d.head] = hx, hy

		local wx = d.x + s.cam
		local surf = surface_y(wx)
		local above = d.y < surf
		if above ~= d.above then
			-- Coming down throws more water than going up.
			splash(wx, surf, (above and 0.6 or 1) * (s.drop > 0.3 and 1.4 or 1), d.vx)
			d.above = above
		end
		-- Wake: bubbles under water, drops from the flukes in the air.
		local tx, ty = trail_at(d, L)
		tx = tx - s.vis - d.ahead + s.cam
		d.wake = d.wake + TICK * (d.mode == "air" and 12 or 5 + 8 * kick + abs(d.vy) * 0.12)
		while d.wake >= 1 do
			d.wake = d.wake - 1
			local r = hash(s.time * 41 + d.i, 27)
			if ty > surface_y(tx) + 1 then
				add("bubble", tx, ty + (r - 0.5) * 3, (r - 0.5) * 4, -6 - r * 8, 0.8 + r * 1.2)
			elseif d.mode == "air" then
				add("spray", tx, ty, (r - 0.5) * 8, r * 10, 0.4 + r * 0.5)
			end
		end
	end

	-- active is false during a pause: nobody leaps, everything coasts.
	function world(active)
		-- Everything that passes by goes with how fast the music feels:
		-- the camera, the waves, the floor and the dolphins through the
		-- water. Without a beat it is a little slow.
		local feel = 0.8
		if s.beat > 0 and s.confidence >= 0.5 then
			feel = clamp(60 / (s.fast and s.beat / 2 or s.beat) / 124, 0.6, 1.8)
		end
		s.pace = s.pace + (feel - s.pace) * (1 - exp(-TICK / 1.5))
		local pace = s.pace
		-- A break: the music has been quieter than usual for a while.
		local want = (s.low > 0.6 or s.swell < -0.4) and 1 or 0
		s.brk = s.brk + (want - s.brk) * (1 - exp(-(want > s.brk and 1.2 or 6) * TICK))
		local age = s.clock - s.drop_at
		s.punch = age >= 0 and exp(-age / 0.5) or 0
		s.flow = s.flow + TICK * (pace + 0.6 * s.drop - 0.4 * s.brk)
		-- The punch of the last beat. The clock stands in a pause, so rest
		-- lets it fade there.
		local per = s.pulse_p
		s.env = s.pulse_amp * exp(-max(0, s.clock - s.pulse_at) / clamp(0.3 * per, 0.07, 0.13))
		-- Slow music drives the scene gently, fast music hard.
		s.drive = clamp((pace - 0.6) / 0.6, 0.15, 1)
		s.kick = min(1.5, max(s.thump, s.env) * PULSE * (0.55 + 0.45 * s.drive))
		-- How much of the motion comes in a push per beat: all of it on a
		-- sure beat, some on kicks alone, little in a break, none in
		-- silence. Slow music pushes softer.
		local sure = 0
		if active and s.quiet < SILENCE_STOP then
			if s.beat > 0 and s.confidence >= 0.5 then
				sure = 1
			elseif s.clock - s.pulse_at < 1.5 then
				sure = 0.6
			end
		end
		s.lock = s.lock + (sure - s.lock) * (1 - exp(-2 * TICK))
		local share = min(1, PULSE) * (1 - 0.7 * s.brk) * s.lock * s.drive

		-- The camera travels faster to faster music, slows down in a break
		-- and gets a push on a drop. In silence it drifts. Part of the way
		-- comes as a shove on every beat that eases out before the next.
		local target = CRUISE * pace ^ 1.7 * (1 - 0.65 * s.brk) * (1 + 1.6 * s.drop)
		if s.quiet >= SILENCE_STOP or not active then
			target = CRUISE * 0.2
		end
		s.cam_v = s.cam_v + (target - s.cam_v) * (1 - exp(-3 * TICK))
		-- The floor comes one line closer on every beat, faster on a drop
		-- and slowly in a break. Without a beat it glides.
		local floor_v = 0.3 * pace * pace
		if s.beat > 0 and s.confidence >= 0.5 then
			floor_v = GRID_STEP / (s.fast and s.beat / 2 or s.beat) * (s.calm and 0.5 or 1)
		end
		floor_v = floor_v * (1 - 0.6 * s.brk)
		local cam_push, grid_push = min(0.3, 0.3 * PULSE * share), min(0.95, 0.75 * PULSE * share)
		if s.pending then
			s.pending = false
			s.cam_owed = s.cam_owed + cam_push * s.cam_v * per
			s.grid_owed = s.grid_owed + grid_push * floor_v * per
		end
		local cam_paid = s.cam_owed * (1 - exp(-TICK / clamp(0.25 * per, 0.06, 0.12)))
		local grid_paid = s.grid_owed * (1 - exp(-TICK / clamp(0.18 * per, 0.045, 0.09)))
		s.cam_owed, s.grid_owed = s.cam_owed - cam_paid, s.grid_owed - grid_paid
		local moved = (1 - cam_push) * s.cam_v * TICK + cam_paid
		s.cam, s.speed = s.cam + moved, moved / TICK
		s.grid = s.grid + TICK * ((1 - grid_push) * floor_v + 1.4 * s.drop) + grid_paid
		s.vis_v = V_VIS * pace
		s.vis = s.vis + s.vis_v * TICK
		for i = 1, BANDS do
			s.peak[i] = max(s.level[i], s.peak[i] - 0.6 * TICK)
		end

		for _, d in ipairs(s.dolphins) do
			if not active and d.mode == "prep" then
				d.mode = "swim"
			end
			move_dolphin(d, active)
		end

		local parts, kept = s.parts, 0
		for k = 1, #parts do
			local q = parts[k]
			if q.kind == "bubble" then
				q.vy = q.vy - 4 * TICK
			else
				q.vy = q.vy + 100 * TICK
			end
			q.x, q.y, q.life = q.x + q.vx * TICK, q.y + q.vy * TICK, q.life - TICK
			-- The waves never reach further than 10 units from the water
			-- line, so only near it the surface needs working out.
			local surf = abs(q.y - HORIZON) < 10 and surface_y(q.x) or HORIZON
			local alive = q.life > 0
			if q.kind == "bubble" then
				alive = alive and q.y > surf + 1
			else
				alive = alive and not (q.vy > 0 and q.y > surf + 1)
			end
			if alive then
				kept = kept + 1
				parts[kept] = q
			end
		end
		for k = #parts, kept + 1, -1 do
			parts[k] = nil
		end
		local ripples, left = s.ripples, 0
		for k = 1, #ripples do
			if s.time - ripples[k].at < 1.5 then
				left = left + 1
				ripples[left] = ripples[k]
			end
		end
		for k = #ripples, left + 1, -1 do
			ripples[k] = nil
		end
	end
end

-- Music ------------------------------------------------------------------

-- play runs the ticks of one frame of playback, rest one tick of a pause.
local play, rest

do
	-- The tempo is read every TEMPO_EVERY ticks, as a beat of LAG_MIN to
	-- LAG_MAX ticks (60 to 185 BPM). Hi-hats count half in the flux, or the
	-- eighths pass for the beat.
	local TEMPO_EVERY = 20
	local LAG_MIN, LAG_MAX = 13, 40
	local FLUX_WEIGHT = { 1, 1, 0.5 }
	local PRIOR_WIDTH = 1.0 -- octaves
	-- The bands can't tell a beat from half or double of it, so the period
	-- is folded into one octave: FOLD to 2 * FOLD seconds (85 to 170 BPM),
	-- or 55 to 110 BPM for calm music. Music turns calm when the top bands
	-- hold less than MUFFLED of the level, and lively again above BRIGHT.
	local FOLD, FOLD_CALM = 0.5 / 2 ^ 0.5, 0.55
	local MUFFLED, BRIGHT = 0.045, 0.06
	local FOLD_SLACK = 1.08 -- the beat may be this far outside the octave before it's refolded
	local SALIENT = 1.5 -- best score against the mean score, to count as a beat
	local SAME = 0.06 -- periods this close are the same tempo
	local MARGIN = 1.3 -- another tempo has to score this much better
	local RIVAL_WINS = 3 -- this many checks in a row to take over
	local SWAY, SWAY_WINS = 1.05, 6 -- a tempo that fits a bit better takes over if it lasts longer
	local HOLD = 0.35 -- best score against its average below which the tempo holds
	local CONF_STEP = 0.25
	-- Autocorrelation at half the beat against the beat, averaged, from
	-- which the music counts as twice as fast as read.
	local FAST_FIT, FAST_FIT_CALM, FIT_STEP = 0.16, 0.6, 0.15
	local PHASES = 16

	-- The flukes beat on every beat. Above ACCENT BPM every other stroke is
	-- a weak one, or the pod would look like it flails.
	local ACCENT, WEAK = 120, 0.55
	local KICK_GAP = 0.9 -- s between strokes on kicks, while there is no tempo
	local LEAST_GAP = 0.33 -- s between strokes on the beat, when the beat was just re-read
	local IDLE_GAP = 1.7 -- s between strokes when there is music but no beat
	local IDLE_STRENGTH = 0.55
	local BURST, BURST_GAP = 2, 0.42 -- extra strokes of a drop

	-- A drop: the short energy average jumps above the long one.
	local DROP_RATIO = 1.5
	local DROP_FLOOR = 0.12
	local DROP_GAP = 8.0 -- s between drops
	local DROP_WARMUP = 4.0 -- s of music before a drop counts
	local SILENCE = 0.02
	local MUTE = 0.3 -- s without hits after a break, while the bands rise again
	local DROP_RISE = 0.15
	local DROP_FADE = 2.0
	local DROP_LIFE = 5
	-- A lift: the music comes back to LIFT_BACK of its long average after
	-- LIFT_BREAK s below LIFT_LOW of it, or a part of it is LIFT_LOUD times
	-- as loud. A chorus after a verse, a drop after a break.
	local LIFT_BREAK, LIFT_LOW, LIFT_BACK, LIFT_LOUD = 1.5, 0.6, 0.8, 1.25
	local K_MID, K_LONG = 1 - exp(-0.5 * TICK), 1 - exp(-0.05 * TICK)

	-- A predicted beat fires LEAD seconds early, because the bands lag the
	-- sound.
	local LEAD = 0.05
	local BEAT_THUMP = 1.0 -- its thump at full confidence
	local SURE = 0.75 -- confidence from which a predicted beat thumps in full
	local OFF_GRID = 0.35 -- a kick off the beat thumps this much, once the beat is sure

	local HIT_TYPICAL = 0.6 -- strength of a hit as strong as the recent ones
	local HAT_WAIT = 2 -- no hi-hat within this many ticks of a snare

	local BAND_RELAX = 0.08 -- how fast the range of a band closes in, per second
	local BAND_SPAN = 0.12 -- its least width

	-- Smoothing factor per tick for a rate of r per second.
	local function per_tick(r)
		return 1 - exp(-r * TICK)
	end

	local K_LOUD = per_tick(1.5)
	local K_LEVEL_UP, K_LEVEL_DOWN = per_tick(12), per_tick(6)
	local K_FAST, K_SLOW = per_tick(4.0), per_tick(0.15)
	local K_THUMP, K_SNAP = per_tick(8), per_tick(11)

	-- Tracks each band against its own recent range. Returns the overall
	-- loudness, 0..1.
	local function track_levels(bands)
		local lo, hi, level = s.band_min, s.band_max, s.level
		local loud = 0
		for i = 1, BANDS do
			local b = bands[i]
			hi[i] = max(b, hi[i] - BAND_RELAX * TICK)
			lo[i] = min(b, lo[i] + BAND_RELAX * TICK)
			local v = (b - lo[i]) / max(hi[i] - lo[i], BAND_SPAN)
			local old = level[i]
			level[i] = old + (v - old) * (v > old and K_LEVEL_UP or K_LEVEL_DOWN)
			loud = loud + v / BANDS
		end
		return loud
	end

	-- A beat also repeats at its multiples, so half and double tempo fit
	-- the music just as well. PRIOR prefers the period closest to 0.5 s.
	-- It is indexed in quarter ticks from LAG_MIN, like scores below.
	local PRIOR = {}
	for i = 0, (LAG_MAX - LAG_MIN) * 4 do
		local octaves = math.log((LAG_MIN + i / 4) * TICK / 0.5) / math.log(2)
		PRIOR[i] = exp(-0.5 * (octaves / PRIOR_WIDTH) ^ 2)
	end

	-- Scratch tables of estimate_tempo: the flux oldest first, the same
	-- smoothed and less its mean, its autocorrelation by lag in ticks, the
	-- score per period, and the flux summed per part of a beat.
	local raw, wave, acf, scores, phases, kphases = {}, {}, {}, {}, {}, {}
	local KICK_SAY = 1.0
	local ACF_MAX = 4 * LAG_MAX + 3 -- refining the period looks 3 ticks past 4 beats

	-- Autocorrelation at a fractional lag.
	local function acf_at(lag)
		local whole = floor(lag)
		return acf[whole] + (acf[whole + 1] - acf[whole]) * (lag - whole)
	end

	-- The highest autocorrelation within a tick of lag.
	local function top_near(lag)
		local best = acf_at(lag)
		for d = -1, 1 do
			local l = lag + d
			if l >= LAG_MIN and l + 1 <= ACF_MAX then
				best = max(best, acf_at(l))
			end
		end
		return best
	end

	-- Where the top of a peak lies between its three samples, as an offset
	-- of -0.5..0.5 from the middle one.
	local function peak_offset(before, top, after)
		local bend = before - 2 * top + after
		if not (bend < 0) then
			return 0
		end
		return max(-0.5, min(0.5, 0.5 * (before - after) / bend))
	end

	-- Music repeats every two beats more than every single one, and its
	-- eighths repeat too, so a period may be double the beat or half of it.
	-- fold_period moves it into the octave for the current mood.
	local function fold_period(period)
		local least = s.calm and FOLD_CALM or FOLD
		if not (period > 0 and period < huge) then
			return least
		end
		while period >= 2 * least do
			period = period / 2
		end
		while period < least do
			period = period * 2
		end
		return period
	end

	-- Decides between calm and lively from the share of the top bands, and
	-- refolds the beat when that changes.
	local function update_calm(top, all)
		if all < SILENCE then
			return
		end
		if s.avg_all == 0 then
			s.avg_top, s.avg_all = top, all
		end
		s.avg_top = s.avg_top + (top - s.avg_top) * K_SLOW
		s.avg_all = s.avg_all + (all - s.avg_all) * K_SLOW
		local share = s.avg_top / s.avg_all
		local calm = s.calm
		if share < MUFFLED then
			calm = true
		elseif share > BRIGHT then
			calm = false
		end
		if calm ~= s.calm then
			s.calm = calm
			if s.beat > 0 then
				s.beat = fold_period(s.beat)
			end
		end
	end

	-- How well the current beat still fits: the best score near its period,
	-- near half of it and near double.
	local function current_score()
		local best = 0
		for octave = -1, 1 do
			local ticks = s.beat * 2 ^ octave / TICK
			local from = math.ceil((ticks * (1 - SAME) - LAG_MIN) * 4)
			local to = floor((ticks * (1 + SAME) - LAG_MIN) * 4)
			for i = max(0, from), min((LAG_MAX - LAG_MIN) * 4, to) do
				best = max(best, scores[i])
			end
		end
		return best
	end

	-- Reads the beat from the rises of all bands instead of the kicks alone:
	-- a breakbeat has its kicks off the beat and the snare on it. The beat is
	-- the lag at which the flux repeats, at its multiples too.
	local function estimate_tempo()
		-- cliamp analyzes the audio every other tick, so a rise shows up a
		-- tick early or late. Without smoothing, beats that fall between two
		-- ticks don't correlate.
		local flux, head = s.flux, s.flux_head
		local mean = 0
		for i = 1, FLUX_LEN do
			raw[i] = flux[(head + i - 1) % FLUX_LEN + 1]
			mean = mean + raw[i] / FLUX_LEN
		end
		raw[-1], raw[0], raw[FLUX_LEN + 1], raw[FLUX_LEN + 2] = 0, 0, 0, 0
		local power = 0
		for i = 1, FLUX_LEN do
			local v = (raw[i - 2] + 2 * raw[i - 1] + 3 * raw[i] + 2 * raw[i + 1] + raw[i + 2]) / 9
			v = max(0, v - mean)
			wave[i] = v
			power = power + v * v
		end
		local best, lag, total = 0, 0, 0
		if power > 1e-6 then
			for l = LAG_MIN, ACF_MAX do
				local sum = 0
				for t = l + 1, FLUX_LEN do
					sum = sum + wave[t] * wave[t - l]
				end
				acf[l] = sum / (FLUX_LEN - l)
			end
			for i = 0, (LAG_MAX - LAG_MIN) * 4 do
				local l = LAG_MIN + i / 4
				local score = (acf_at(l) + acf_at(2 * l) + acf_at(3 * l) + acf_at(4 * l)) * PRIOR[i]
				scores[i] = score
				total = total + score
				if score > best then
					best, lag = score, l
				end
			end
		end
		if best <= 0 or best * ((LAG_MAX - LAG_MIN) * 4 + 1) < SALIENT * total then
			-- No beat in there.
			s.confidence = max(0, s.confidence - CONF_STEP / 2)
			return
		end
		-- A break: the beat is far weaker than it has been. What repeats in
		-- it is no reason to change the tempo; the drums come back in it.
		if s.beat > 0 and best < HOLD * s.tempo_level then
			-- Forget the loud part slowly, or a quiet track never re-reads.
			s.tempo_level = s.tempo_level * 0.97
			return
		end
		s.tempo_level = s.tempo_level + (best - s.tempo_level) * (best > s.tempo_level and 0.5 or 0.1)

		-- Refine the period at four beats, where it's four times as precise.
		local at = floor(4 * lag + 0.5)
		local peak = acf[at]
		for l = at - 2, at + 2 do
			if acf[l] > peak then
				peak, at = acf[l], l
			end
		end
		local period = fold_period((at + peak_offset(acf[at - 1], peak, acf[at + 1])) / 4 * TICK)
		-- A period right at the edge of the octave lands on the other side
		-- at the next check, and the strokes would double. So stay with the
		-- current beat, unless that one has left the octave for good.
		local least = s.calm and FOLD_CALM or FOLD
		if s.beat > 0 and (s.beat < least / FOLD_SLACK or s.beat >= 2 * least * FOLD_SLACK) then
			s.beat = fold_period(s.beat)
		end
		if abs(2 * period - s.beat) < SAME * s.beat then
			period = 2 * period
		elseif abs(period / 2 - s.beat) < SAME * s.beat then
			period = period / 2
		end

		if s.beat == 0 or abs(period - s.beat) < SAME * s.beat then
			s.beat = s.beat == 0 and period or s.beat + (period - s.beat) * 0.4
			s.confidence = min(1, s.confidence + CONF_STEP)
			s.rival_count = 0
		elseif best > MARGIN * current_score() then
			-- Another tempo fits much better. It takes over if it lasts.
			s.confidence = max(0, s.confidence - CONF_STEP / 2)
			if abs(period - s.rival) < SAME * s.rival then
				s.rival_count = s.rival_count + 1
			else
				s.rival, s.rival_count = period, 1
			end
			if s.rival_count >= RIVAL_WINS then
				s.beat, s.rival_count = period, 0
			end
		else
			-- The current beat fits about as well. Dense music has many
			-- periods that do; don't hop between them. One that keeps
			-- fitting better for a few seconds wins all the same: the 808s
			-- of trap and phonk repeat every one and a half beats.
			s.confidence = min(1, s.confidence + CONF_STEP)
			s.rival_count = 0
			if best > SWAY * current_score() then
				if abs(period - s.rival) < SAME * s.rival then
					s.slow_count = s.slow_count + 1
				else
					s.rival, s.slow_count = period, 1
				end
				if s.slow_count >= SWAY_WINS then
					s.beat, s.slow_count = period, 0
				end
			else
				s.slow_count = 0
			end
		end

		-- Phase: the part of the beat that collects the most flux is the beat.
		local ticks = s.beat / TICK
		for i = 1, PHASES do
			phases[i], kphases[i] = 0, 0
		end
		local kf = s.kflux
		for t = 1, FLUX_LEN do
			local part = floor((FLUX_LEN - t) % ticks / ticks * PHASES) % PHASES + 1
			phases[part] = phases[part] + wave[t]
			local k = kf[(head + t - 1) % FLUX_LEN + 1]
			kphases[part] = kphases[part] + k * k
		end
		-- The kicks have their say on where the beat is: under a loud bass
		-- they hardly add to the flux, and the hats and claps between the
		-- beats would win. Both are scaled to their top.
		local ftop, ktop = 0, 0
		for i = 1, PHASES do
			ftop, ktop = max(ftop, phases[i]), max(ktop, kphases[i])
		end
		if ftop > 0 and ktop > 0 then
			for i = 1, PHASES do
				phases[i] = phases[i] / ftop + KICK_SAY * kphases[i] / ktop
			end
		end
		local most, part = 0, 1
		for i = 1, PHASES do
			if phases[i] > most then
				most, part = phases[i], i
			end
		end
		local shift = peak_offset(phases[(part - 2) % PHASES + 1], most, phases[part % PHASES + 1])
		local ago = (part - 0.5 + shift) / PHASES * ticks
		s.beat_at = s.clock - ago * TICK

		-- Twice as fast as read? Only where half the beat is still a beat
		-- (LAG_MIN, 185 BPM). How well half the beat repeats is averaged
		-- over a few seconds, and the switch has some room either way, so
		-- it doesn't flip back and forth. A breakbeat at 174 only just
		-- shows it; calm music like lo-fi has swung hats that do too, so it
		-- needs much more.
		local half = s.beat / 2 / TICK
		local fit = 0
		if half >= LAG_MIN then
			fit = top_near(half) / max(1e-9, top_near(2 * half))
		end
		s.half_fit = s.half_fit + (min(fit, 2) - s.half_fit) * FIT_STEP
		local need = s.calm and FAST_FIT_CALM or FAST_FIT
		if s.half_fit > need * 1.15 then
			s.fast = true
		elseif s.half_fit < need * 0.85 then
			s.fast = false
		end
	end

	local function thump(strength)
		s.thump = max(s.thump, strength)
	end

	-- A beat the scene moves on, period s before the next.
	local function pulse(amp, period)
		if s.quiet >= SILENCE_STOP then
			return
		end
		s.pulse_at, s.pulse_amp, s.pulse_p, s.pending = s.clock, amp, period, true
	end

	-- A stroke of the flukes. The pod leaps on every fourth one.
	local function push_off(strength)
		s.stroke_at = s.time
		stroke(strength)
	end

	-- Thumps on the beats of the tempo, so the water also pulses where no
	-- kick was found, and strokes on them.
	local function predict_beat()
		if s.beat <= 0 or s.confidence < 0.5 then
			return
		end
		local period = s.fast and s.beat / 2 or s.beat
		local beats = (s.clock + LEAD - s.beat_at) / period
		local phase = beats - floor(beats)
		s.phase = phase
		-- The phase wraps on a beat. It can also wrap when the tempo was
		-- just re-read, so require most of a beat since the last one.
		if phase < s.beat_phase and s.clock - s.predicted_at > 0.6 * period then
			s.predicted_at = s.clock
			-- Twice as fast as read: the beats in between thump a little
			-- less, and the flukes only beat on the ones read.
			local on_read = not s.fast or floor(beats + 0.5) % 2 == 0
			thump(BEAT_THUMP * min(1, s.confidence / SURE) * (on_read and 1 or 0.85))
			pulse(on_read and 1 or 0.85, period)
			if on_read then
				s.beats = s.beats + 1
				if s.quiet < SILENCE_STOP and s.time - s.stroke_at >= LEAST_GAP then
					local weak = 60 / s.beat > ACCENT and s.beats % 2 == 0
					local strength = 0.7 + 0.3 * s.loud
					push_off(strength * (weak and WEAK or 1))
				end
			end
		end
		s.beat_phase = phase
	end

	-- Strokes without a beat: on kicks while the tempo is unsure, slow ones
	-- to music without drums, and the burst of a drop.
	local function free_strokes()
		local since = s.time - s.stroke_at
		if s.burst > 0 and since >= BURST_GAP then
			s.burst = s.burst - 1
			push_off(1)
		elseif s.confidence < 0.5 and s.quiet < SILENCE_STOP and since >= IDLE_GAP then
			push_off(IDLE_STRENGTH)
		end
	end

	-- Finds kick, snare and hi-hat as rises, not levels, so a loud bass line
	-- doesn't hide the kicks.
	local function detect_hits(bands)
		local prev = s.prev
		local flux = 0
		if s.has_prev then
			local onsets = s.onsets
			for part, o in ipairs(onsets) do
				local rise = 0
				for i = o.from, o.to do
					rise = rise + max(0, bands[i] - prev[i])
				end
				flux = flux + rise * FLUX_WEIGHT[part]
				local threshold = max(o.mean + o.k * o.dev, o.floor)
				o.over = rise / threshold
				o.mean = o.mean * 0.92 + rise * 0.08
				o.dev = o.dev * 0.92 + abs(rise - o.mean) * 0.08
			end
			local kick, snare, hat = onsets[1], onsets[2], onsets[3]
			for part, o in ipairs(onsets) do
				local hit = o.over > 1 and o.since + 1 >= o.gap
				if o == hat then
					-- A snare is noise from the mids up, so highs that rise
					-- right after one are not a hi-hat.
					hit = hit and snare.since > HAT_WAIT
				end
				o.since = hit and 0 or o.since + 1
				if hit and s.mute <= 0 then
					-- Rate the hit against the recent ones, or every kick
					-- looks hard.
					local usual = s.typical[part]
					local strength = HIT_TYPICAL
					if usual > 0 then
						strength = min(1, HIT_TYPICAL * o.over / usual)
						s.typical[part] = usual + (o.over - usual) * 0.2
					else
						s.typical[part] = o.over
					end
					if o == kick then
						-- The surface heaves and the flukes beat. While the
						-- tempo is unsure the scene moves on the kicks.
						local gap = s.clock - s.kick_at
						if s.confidence < 0.5 and s.clock - s.pulse_at > 0.25 then
							pulse(0.6 + 0.4 * strength, gap < 1 and clamp(gap, 0.3, 0.9) or 0.5)
						end
						s.kick_at = s.clock
						if s.beat > 0 and s.confidence >= SURE then
							local period = s.fast and s.beat / 2 or s.beat
							local x = (s.clock - s.beat_at) / period
							if abs(x - floor(x + 0.5)) > 0.2 then
								strength = strength * OFF_GRID
							end
						end
						thump(strength)
						if s.confidence < 0.5 and s.time - s.stroke_at >= KICK_GAP then
							push_off(0.6 + 0.4 * strength)
						end
					elseif o == snare then
						-- The spray lights up.
						s.snare_at = s.clock
						s.snap = max(s.snap, strength)
						-- Sometimes the highs of a snare rise a tick before
						-- its mids. Take that hi-hat back.
						if s.clock - s.hat_at < (HAT_WAIT + 0.5) * TICK then
							s.hat_count, s.hat_at = s.hat_count - 1, -huge
						end
					else
						s.hat_count, s.hat_at, s.hat_strength = s.hat_count + 1, s.clock, strength
					end
				end
			end
		end
		s.has_prev = true
		for i = 1, BANDS do
			prev[i] = bands[i]
		end
		s.flux_head = s.flux_head % FLUX_LEN + 1
		s.flux[s.flux_head] = flux
		s.kflux[s.flux_head] = s.has_prev and min(3, s.onsets[1].over) or 0
	end

	-- Finds drops in the raw energy. On a drop the whole pod leaps.
	local function detect_drop(energy)
		if energy < SILENCE then
			s.heard = 0
			s.quiet = s.quiet + TICK
		else
			s.quiet = 0
			if s.heard == 0 then
				-- A track that starts out of silence is no drop.
				s.energy_fast, s.energy_slow = energy, energy
				s.energy_mid, s.energy_long, s.low, s.loud_part = energy, energy, 0, false
			end
			s.heard = s.heard + TICK
		end
		s.energy_fast = s.energy_fast + (energy - s.energy_fast) * K_FAST
		-- During warm-up the long average follows as fast as the short one.
		s.energy_slow = s.energy_slow + (energy - s.energy_slow) * (s.heard < DROP_WARMUP and K_FAST or K_SLOW)
		local warm = s.heard < DROP_WARMUP
		s.energy_mid = s.energy_mid + (energy - s.energy_mid) * (warm and K_FAST or K_MID)
		s.energy_long = s.energy_long + (energy - s.energy_long) * (warm and K_FAST or K_LONG)
		local long = max(s.energy_long, SILENCE)
		s.swell = max(-1, min(1, (s.energy_mid / long - 1) * 2.5))
		-- Only the start of a loud part counts.
		local lift = not s.loud_part and s.energy_mid > LIFT_LOUD * long
		if lift then
			s.loud_part = true
		elseif s.energy_mid < long then
			s.loud_part = false
		end
		if s.energy_fast < LIFT_LOW * long then
			s.low = s.low + TICK
		elseif s.energy_fast > LIFT_BACK * long then
			lift = lift or s.low >= LIFT_BREAK
			s.low = 0
		end
		local jump = s.energy_fast > DROP_RATIO * s.energy_slow or lift
		jump = jump and s.energy_fast > DROP_FLOOR
		if jump and not warm and s.clock - s.drop_at > DROP_GAP then
			s.drop_at = s.clock
			s.burst = BURST
			leap_all()
			push_off(1)
		end
		local age = s.clock - s.drop_at
		if age < 0 or age > DROP_LIFE then
			s.drop = 0
		elseif age < DROP_RISE then
			s.drop = age / DROP_RISE
		else
			s.drop = exp(-(age - DROP_RISE) / DROP_FADE)
		end
	end

	-- Swaps the bands for those of DELAY ticks ago.
	local function delay(bands)
		if DELAY == 0 then
			return bands
		end
		s.delay_at = s.delay_at % DELAY + 1
		local slot, late = s.delay_ring[s.delay_at], s.delayed
		for i = 1, BANDS do
			late[i], slot[i] = slot[i], bands[i]
		end
		return late
	end

	-- cliamp smooths the bands and hands over their state at the end of a
	-- frame, with a faster attack than release. These are its two rates.
	local EASE_UP, EASE_DOWN = 34, 10

	-- The bands at share `after` of the way through a frame of span seconds.
	local function between(bands, after, span)
		local up = (1 - exp(-EASE_UP * after * span)) / (1 - exp(-EASE_UP * span))
		local down = (1 - exp(-EASE_DOWN * after * span)) / (1 - exp(-EASE_DOWN * span))
		local from, mid = s.last_bands, s.mid_bands
		for i = 1, BANDS do
			local change = bands[i] - from[i]
			mid[i] = from[i] + change * (change > 0 and up or down)
		end
		return mid
	end

	-- One tick of playback.
	local function step(bands)
		s.hush, s.slow = 1, 0
		bands = delay(bands)
		s.loud = s.loud + (track_levels(bands) - s.loud) * K_LOUD
		s.clock, s.time = s.clock + TICK, s.time + TICK
		if not s.playing then
			-- The bands rise out of the break. That is no drum hit.
			s.has_prev, s.mute, s.playing = false, MUTE, true
		end
		s.mute = max(0, s.mute - TICK)
		s.thump, s.snap = s.thump - s.thump * K_THUMP, s.snap - s.snap * K_SNAP
		detect_hits(bands)
		predict_beat()
		s.since_tempo = s.since_tempo + 1
		if s.since_tempo >= TEMPO_EVERY then
			s.since_tempo = 0
			estimate_tempo()
		end
		local sum = 0
		for i = 1, BANDS do
			sum = sum + bands[i]
		end
		detect_drop(sum / BANDS)
		update_calm((bands[BANDS - 2] + bands[BANDS - 1] + bands[BANDS]) / 3, sum / BANDS)
		free_strokes()
		world(true)
	end

	-- The last tick of a frame gets the bands as cliamp gave them, the ticks
	-- before it get the bands on the way there.
	function play(bands, steps)
		-- A NaN or an infinity would spread through the levels into every
		-- color. NaN fails both comparisons.
		-- A band that is missing or absurdly large is no use either.
		local clean = s.clean
		for i = 1, BANDS do
			local b = tonumber(bands[i]) or 0
			clean[i] = b > -huge and b < huge and clamp(b, 0, 4) or 0
		end
		bands = clean
		local last = s.last_bands
		if not s.playing then
			-- Nothing to ease from after a break, and nothing from before it
			-- to play late.
			for i = 1, BANDS do
				last[i] = bands[i]
				for _, slot in ipairs(s.delay_ring) do
					slot[i] = bands[i]
				end
			end
		end
		for i = 1, steps - 1 do
			step(between(bands, i / steps, steps * TICK))
		end
		step(bands)
		for i = 1, BANDS do
			last[i] = bands[i]
		end
	end

	-- In a pause everything slows down to a stop within HUSH seconds, and
	-- then the picture stands still. cliamp redraws a paused plugin only
	-- every 1.5 s, so anything that kept moving would jump.
	local HUSH = 1

	-- One tick of a pause. Returns whether anything moved.
	function rest()
		s.playing = false
		if s.hush <= 0 then
			return false
		end
		s.hush = max(0, s.hush - TICK / HUSH)
		s.slow = s.slow + TICK * s.hush * s.hush
		if s.slow < TICK then
			return true
		end
		s.slow = s.slow - TICK
		s.time = s.time + TICK
		s.thump, s.snap = s.thump - s.thump * K_THUMP, s.snap - s.snap * K_SNAP
		s.pulse_amp = s.pulse_amp - s.pulse_amp * K_THUMP
		world(false)
		return true
	end
end

-- Drawing ----------------------------------------------------------------

local draw, resize, clear, draw_glow
local lod = 1 -- level of detail: 1 draws everything, higher numbers less

do
	-- Shades from faint to full, as the share of the way from the background
	-- to the color. Level 7 is lightened towards white.
	local SHADES = { 0.3, 0.42, 0.56, 0.72, 0.86, 1, 1 }
	local LIT = 7
	-- The background of a cell is the scene behind it, this far from the
	-- terminal background towards its color.
	local TINT = 0.55
	local HUD_DOTS = 12
	local SCENE = 0 -- kind of a dot that stays out of the dolphins

	-- Thickness of the body above and below the spine, in lengths, from the
	-- tip of the beak (0) to the tail stock. The outline is sampled at these
	-- places, so the beak and the melon keep their shape.
	local PROFILE = {
		{ 0, 0, 0 },
		{ 0.015, 0.006, 0.005 },
		{ 0.03, 0.01, 0.008 },
		{ 0.05, 0.012, 0.01 },
		{ 0.07, 0.014, 0.012 },
		{ 0.085, 0.026, 0.016 },
		{ 0.1, 0.04, 0.02 },
		{ 0.125, 0.052, 0.026 },
		{ 0.15, 0.06, 0.03 },
		{ 0.19, 0.064, 0.039 },
		{ 0.22, 0.066, 0.045 },
		{ 0.28, 0.069, 0.052 },
		{ 0.35, 0.07, 0.058 },
		{ 0.42, 0.066, 0.055 },
		{ 0.5, 0.06, 0.05 },
		{ 0.58, 0.052, 0.044 },
		{ 0.65, 0.04, 0.034 },
		{ 0.72, 0.031, 0.027 },
		{ 0.8, 0.022, 0.02 },
		{ 0.85, 0.017, 0.015 },
		{ 0.9, 0.012, 0.01 },
		{ 0.94, 0.009, 0.009 },
		{ 0.96, 0.008, 0.008 },
	}
	local memo = { {}, {} } -- thick by v, per side; the same v come back every frame
	local function thick(v, side)
		local m = memo[side - 1][v]
		if m then
			return m
		end
		m = 0.008
		for i = 2, #PROFILE do
			local a, b = PROFILE[i - 1], PROFILE[i]
			if v <= b[1] then
				m = a[side] + (b[side] - a[side]) * (v - a[1]) / (b[1] - a[1])
				break
			end
		end
		memo[side - 1][v] = m
		return m
	end

	-- Braille bit of each dot in a cell, row by row.
	local DOT = { 1, 8, 2, 16, 4, 32, 64, 128 }
	local GLYPH = {}
	local HAS = {} -- HAS[mask * 8 + k]: does a cell with these dots have dot k?
	for mask = 0, 255 do
		GLYPH[mask] = string.char(0xE2, 0xA0 + floor(mask / 64), 0x80 + mask % 64)
		for k, bit in ipairs(DOT) do
			HAS[mask * 8 + k] = mask % (2 * bit) >= bit
		end
	end

	-- Noise for the stipple, cheaper than hashing every dot.
	local NOISE = {}
	for i = 1, 4096 do
		NOISE[i] = hash(i, 61)
	end

	-- A 3x5 font for the few letters the display needs.
	local FONT = {
		B = { "110", "101", "110", "101", "110" },
		P = { "110", "101", "110", "100", "100" },
		M = { "101", "111", "111", "101", "101" },
		D = { "110", "101", "101", "101", "110" },
		R = { "110", "101", "110", "101", "101" },
		O = { "010", "101", "101", "101", "010" },
	}
	-- Lit segments of a seven-segment digit.
	local DIGITS = {
		["0"] = "abcdef",
		["1"] = "bc",
		["2"] = "abged",
		["3"] = "abgcd",
		["4"] = "fgbc",
		["5"] = "afgcd",
		["6"] = "afgedc",
		["7"] = "abc",
		["8"] = "abcdefg",
		["9"] = "abcdfg",
		[" "] = "",
	}

	-- Per cell: its dots, the color and level of the brightest of them,
	-- and its background.
	local dots, inks, levels, backs = {}, {}, {}, {}
	-- The dolphins in each row of dots, with a dot of room on each side:
	-- spans[y] holds x0, x1 and a mark of base + rank, the one in front
	-- being rank 1. span_n[y] counts its entries. A row belongs to this
	-- frame when span_at[y] is base, so nothing needs clearing.
	local spans, span_n, span_at = {}, {}, {}
	local span_top, span_foot = 0, -1
	local base = 0
	local cell_x, dot_x, cell_y, dot_y = {}, {}, {}, {}
	local out = {}
	local BLANK = {} -- BLANK[n] is n empty cells

	-- Per frame.
	local w, h, cols, rows -- panel size in dots and in cells
	local hud_dots = 0
	local clip = 0 -- dots below this row belong to the display
	local surf, island = {}, {} -- in units, per dot column
	local off = 0 -- units from the top of the scene to the top of the panel, negative
	local shake = 0 -- dots the scene jumps sideways on a drop
	local kick = 0
	local sun_x, sun_y, sun_r = 0, 0, 0
	local P = {} -- the color ramps of this frame

	-- A row of cells that is one color with a few cells on top keeps the
	-- color in fill_of, and the cells on top between touched_lo and
	-- touched_hi. The next frame only has to undo those when the color
	-- stays: most of the sky and the sea.
	local fill_of, touched_lo, touched_hi = {}, {}, {}

	function clear()
		for i = 1, rows * cols do
			dots[i], inks[i], levels[i], backs[i] = 0, 0, -1, 0
		end
		fill_of = {}
	end

	function resize(lines, columns)
		local old_w = scene_w
		cols, rows, w, h = columns, lines, columns * 2, lines * 4
		for k = #BLANK + 1, cols do
			BLANK[k] = string.rep(GLYPH[0], k)
		end
		clear()
		spans, span_n, span_at = {}, {}, {}
		for x = 0, w - 1 do
			cell_x[x], dot_x[x] = floor(x / 2), x % 2
		end
		for y = 0, h - 1 do
			cell_y[y], dot_y[y] = floor(y / 4) * cols + 1, y % 4 * 2 + 1
		end
		hud_dots = HUD and lines >= 10 and columns >= 40 and HUD_DOTS or 0
		-- A tall panel shows the whole scene. A flat one zooms in on the
		-- water line, but the dolphins stay at least 26 dots long and the
		-- pod still fits across.
		local high = h - hud_dots
		local tall = clamp((lines - 8) / 24, 0, 1)
		unit = high / (64 + (SCENE_H - 64) * tall)
		unit = max(unit, 26 / LEN)
		local total = 0
		for i = 1, POD do
			total = total + size_of(i)
		end
		unit = max(0.05, min(unit, w / (total * LEN)))
		view_h = high / unit
		view_top = HORIZON - (0.35 + (HORIZON / SCENE_H - 0.35) * tall) * view_h
		scene_w = w / unit
		sea_floor = view_top + view_h
		refit(old_w)
	end

	-- The key of color c at a level.
	local function ink(c, level)
		local b = C.back
		local share = SHADES[level]
		local r, g, bl = b[1] + (c[1] - b[1]) * share, b[2] + (c[2] - b[2]) * share, b[3] + (c[3] - b[3]) * share
		if level == LIT then
			r, g, bl = r + (255 - r) * 0.5, g + (255 - g) * 0.5, bl + (255 - bl) * 0.5
		end
		return key(r, g, bl)
	end

	-- The keys of color c at all levels.
	local function ramp(c)
		local t = {}
		for level = 1, LIT do
			t[level] = ink(c, level)
		end
		return t
	end

	-- The background key for a scene color.
	local function tint(c)
		local b = C.back
		return key(b[1] + (c[1] - b[1]) * TINT, b[2] + (c[2] - b[2]) * TINT, b[3] + (c[3] - b[3]) * TINT)
	end

	-- Sets the dot at x, y (in dots). A cell keeps the color of its
	-- brightest dot. kind is SCENE for a dot that stays out of the dolphins,
	-- the rank of a dolphin for one of its own dots, or nil.
	-- Whether a dolphin in front of kind has the dot at xi, yi. Any dolphin
	-- does for the scene.
	local function taken(xi, yi, kind)
		local sp = spans[yi]
		for j = 1, span_n[yi], 3 do
			if xi >= sp[j] and xi <= sp[j + 1] and (kind == SCENE or sp[j + 2] - base < kind) then
				return true
			end
		end
		return false
	end

	local function put(x, y, k, level, kind)
		if x >= 0 and x < w and y >= 0 and y < clip then
			local xi, yi = floor(x), floor(y)
			if kind and span_at[yi] == base and taken(xi, yi, kind) then
				return
			end
			local c, bit = cell_y[yi] + cell_x[xi], dot_y[yi] + dot_x[xi]
			local dm = dots[c]
			if not HAS[dm * 8 + bit] then
				dots[c] = dm + DOT[bit]
			end
			if level >= levels[c] then
				inks[c], levels[c] = k, level
			end
		end
	end

	local function rank_of(level)
		level = floor(level + 0.5)
		return level < 1 and 0 or min(LIT, level)
	end

	-- A dot of the scene at x, y in units, in ramp r at a level.
	local function sdot(x, y, r, level)
		level = rank_of(level)
		if level > 0 then
			put(x * unit + shake, (y - off) * unit, r[level], level, SCENE)
		end
	end

	-- A line in units. every > 1 leaves gaps. kind as for put.
	local function line(x0, y0, x1, y1, r, level, every, kind)
		level = rank_of(level)
		if level == 0 then
			return
		end
		local k = r[level]
		local sh = kind == SCENE and shake or 0
		x0, y0, x1, y1 = x0 * unit + sh, (y0 - off) * unit, x1 * unit + sh, (y1 - off) * unit
		local n = floor(max(abs(x1 - x0), abs(y1 - y0))) + 1
		if not (n <= 4 * (w + h)) then
			return
		end
		local dx, dy = (x1 - x0) / n, (y1 - y0) / n
		for i = 0, n, every or 1 do
			put(x0 + dx * i, y0 + dy * i, k, level, kind)
		end
	end

	local function surf_at(x)
		return surf[clamp(floor(x * unit), 0, w - 1)]
	end

	-- Sun -------------------------------------------------------------------

	-- The color of the sun in the row at y units, or nil in a gap between
	-- its bands. The classic sunset has bands that open towards the bottom
	-- and slide down slowly.
	local function sun_row(y)
		if sun_style == "stripes" then
			local v = (y - (sun_y - sun_r * 0.35)) / (sun_r * 1.2)
			if v > 0 and (y - sun_y + s.grid * (3 / GRID_STEP)) % 6 < 1 + v * 3.5 then
				return nil
			end
		end
		local c = mix(C.sun, C.sun2, clamp((y - (sun_y - sun_r)) / (2 * sun_r), 0, 1))
		return mix(c, C.hot, 0.35 * s.drop)
	end

	-- Islands far out on the horizon. They move with a tenth of the camera.
	local function islands(fn)
		local n = clamp(floor(scene_w / 120), 3, 8)
		local span = scene_w + 260
		for k = 1, n do
			local wide, high = 34 + 40 * hash(k, 70), 4 + 6 * hash(k, 71)
			local x = ((k - 1) * span / n + hash(k, 72) * 60 - s.cam * 0.1) % span - 130
			fn(x, wide, high, k)
		end
	end

	-- How high island k stands at x, from 0 to 1: a hill, a lower shoulder
	-- on one side of it and a flat beach around both.
	local function island_lift(x, cx, wide, k)
		local u = (x - cx) / (wide / 2)
		if u <= -1 or u >= 1 then
			return 0
		end
		local side = hash(k, 74) < 0.5 and -1 or 1
		local y = 0.15 * (1 - u * u) ^ 0.5
		local a = (u + side * 0.2) / 0.75
		if a > -1 and a < 1 then
			y = max(y, (1 - a * a) ^ 0.7)
		end
		local b = (u - side * 0.5) / 0.45
		if b > -1 and b < 1 then
			y = max(y, 0.5 * (1 - b * b) ^ 0.8)
		end
		return y
	end

	-- Dolphins ----------------------------------------------------------

	-- The joints of a dolphin on the panel, with the stroke of the flukes
	-- on them as small turns of the joints, so the body keeps its length.
	-- ang[k] is the direction from joint k towards the head.
	local jx, jy, ang = {}, {}, {}
	local BEND, MID = 0.7, floor(NODES / 2) + 1
	local sx, sy = {}, {}

	local function joints(d)
		local L = LEN * d.size
		local seg = L / (NODES - 1)
		local tx, ty, i = d.trail_x, d.trail_y, d.head
		local px, py = tx[i], ty[i]
		jx[1], jy[1] = px, py
		local k, need, walked = 2, seg, 0
		for _ = 1, TRAIL - 1 do
			if k > NODES then
				break
			end
			local j = (i - 2) % TRAIL + 1
			local qx, qy = tx[j], ty[j]
			local dx, dy = qx - px, qy - py
			local dl = sqrt(dx * dx + dy * dy)
			while k <= NODES and walked + dl >= need do
				local f = dl > 0 and (need - walked) / dl or 0
				jx[k], jy[k] = px + dx * f, py + dy * f
				k, need = k + 1, need + seg
			end
			walked, px, py, i = walked + dl, qx, qy, j
		end
		-- The path ran out: go on straight.
		while k <= NODES do
			local ax, ay = jx[k - 1] - (jx[k - 2] or jx[k - 1] + seg), jy[k - 1] - (jy[k - 2] or jy[k - 1])
			local al = sqrt(ax * ax + ay * ay)
			if al < 1e-9 then
				ax, ay, al = -seg, 0, seg
			end
			jx[k], jy[k] = jx[k - 1] + ax / al * seg, jy[k - 1] + ay / al * seg
			k = k + 1
		end
		for k2 = 2, NODES do
			sx[k2], sy[k2] = jx[k2 - 1] - jx[k2], jy[k2 - 1] - jy[k2]
		end
		local shift_x = s.vis + d.ahead
		jx[1] = jx[1] - shift_x
		-- The path can turn tighter than a body bends: at the top of a high
		-- leap, where it barely moves forward, the head would fold over. So
		-- the turn of each part against the middle of the body is scaled
		-- down until the body arches at most BEND either way. It turns about
		-- its middle, the way a leaping dolphin tips over. A somersault keeps
		-- the full curl.
		local prev
		for k2 = 2, NODES do
			local a = atan2(sy[k2], sx[k2])
			if prev then
				a = prev + (a - prev + pi) % TAU - pi
			end
			ang[k2], prev = a, a
		end
		if not d.flip then
			local mid, most = ang[MID], 0
			for k2 = 2, NODES do
				most = max(most, abs(ang[k2] - mid))
			end
			if most > BEND then
				local f = BEND / most
				for k2 = 2, NODES do
					ang[k2] = mid + (ang[k2] - mid) * f
				end
			end
		end
		for k2 = 2, NODES do
			local v = (k2 - 1) / (NODES - 1)
			local e = clamp((v - 0.45) / 0.55, 0, 1)
			e = e * e * (3 - 2 * e)
			local a = ang[k2] + d.amp * e * sqrt(e) * sin(d.tail - 1.3 * v)
			ang[k2] = a
			jx[k2], jy[k2] = jx[k2 - 1] - cos(a) * seg, jy[k2 - 1] - sin(a) * seg
		end
		ang[1] = ang[2]
	end

	-- A point at share v along the body and off lengths away from the
	-- spine, towards the back, and back lengths towards the tail.
	local function body_at(v, L, o, back)
		local f = v * (NODES - 1) + 1
		local k = min(NODES - 1, floor(f))
		local t = f - k
		local x, y = jx[k] + (jx[k + 1] - jx[k]) * t, jy[k] + (jy[k + 1] - jy[k]) * t
		local a = ang[k + 1]
		local fx, fy = cos(a), sin(a)
		back = back or 0
		return x + sin(a) * o * L - fx * back * L, y - cos(a) * o * L - fy * back * L, a
	end

	local ox, oy = {}, {} -- the outline, in units
	local px, py = {}, {} -- and in dots

	local glow_air, glow_sea, glow_share = {}, {}, {}
	local cross = {} -- where the outline crosses a row of dots

	-- Marks the dots under the outline and one around it, row by row, so
	-- the scene and the dolphins further back stay out.
	local function claim(n, rank, d)
		local top, foot = huge, -huge
		for i = 1, n do
			top, foot = min(top, py[i]), max(foot, py[i])
		end
		if not (top == top and foot == foot) then
			return
		end
		local mark = base + rank
		-- The glow behind it: lighter than the water, stronger for the one
		-- in front.
		local tint_air, tint_sea = mix(C.dolphin, C.belly, 0.25), mix(C.dolphin, C.sea, 0.4)
		local b = C.back
		glow_air[rank] = mix(b, tint_air, 0.7)
		glow_sea[rank] = mix(b, tint_sea, 0.7)
		glow_share[rank] = 0.25 + 0.2 * d.size
		-- Every other row of dots is scanned; the row under it takes the
		-- same span. That is a dot off at most, and the mask has a dot of
		-- room anyway.
		for y = max(0, floor(top) - 1), min(clip - 1, floor(foot) + 1), 2 do
			-- Where the outline crosses this row, sorted. The body lies
			-- between the first and the second crossing, the third and the
			-- fourth, and so on, so the notch of the flukes and the space
			-- under the fin stay free.
			local cy = y + 1
			local m = 0
			local fx, fy = px[n], py[n]
			for i = 1, n do
				local tx, ty = px[i], py[i]
				if (fy <= cy) ~= (ty <= cy) then
					local x = fx + (tx - fx) * (cy - fy) / (ty - fy)
					local j = m
					while j > 0 and cross[j] > x do
						cross[j + 1] = cross[j]
						j = j - 1
					end
					cross[j + 1] = x
					m = m + 1
				end
				fx, fy = tx, ty
			end
			for j = 1, m - 1, 2 do
				local x0, x1 = max(0, floor(cross[j]) - 1), min(w - 1, floor(cross[j + 1]) + 1)
				for yy = y, min(clip - 1, y + 1) do
					if span_at[yy] ~= base then
						span_at[yy], span_n[yy] = base, 0
						spans[yy] = spans[yy] or {}
						span_top, span_foot = min(span_top, yy), max(span_foot, yy)
					end
					local sp, k = spans[yy], span_n[yy]
					sp[k + 1], sp[k + 2], sp[k + 3] = x0, x1, mark
					span_n[yy] = k + 3
				end
			end
		end
	end

	-- Builds the outline of d: along the back with the dorsal fin, round
	-- the flukes and back along the belly.
	local UPPER = {}
	for _, row in ipairs(PROFILE) do
		if row[1] <= 0.42 or row[1] >= 0.58 then
			UPPER[#UPPER + 1] = row[1]
		end
	end

	local function outline(d)
		local L = LEN * d.size
		local n = 0
		for _, v in ipairs(UPPER) do
			n = n + 1
			ox[n], oy[n] = body_at(v, L, thick(v, 2))
			if v == 0.42 then
				-- The dorsal fin, swept back, with a hollow trailing edge.
				n = n + 1
				ox[n], oy[n] = body_at(0.63, L, thick(0.63, 2) + 0.11)
				n = n + 1
				ox[n], oy[n] = body_at(0.6, L, thick(0.6, 2) + 0.045)
				n = n + 1
				ox[n], oy[n] = body_at(0.58, L, thick(0.58, 2))
			end
		end
		local upper = n
		-- The flukes seen a bit from the side: the upper lobe larger than
		-- the lower, with a notch.
		n = n + 1
		ox[n], oy[n] = body_at(1, L, 0.08, 0.06)
		n = n + 1
		ox[n], oy[n] = body_at(1, L, 0, 0.015)
		n = n + 1
		ox[n], oy[n] = body_at(1, L, -0.05, 0.06)
		for i = #PROFILE, 1, -1 do
			local v = PROFILE[i][1]
			n = n + 1
			ox[n], oy[n] = body_at(v, L, -thick(v, 3))
		end
		for i = 1, n do
			px[i], py[i] = ox[i] * unit, (oy[i] - off) * unit
		end
		return n, upper
	end

	-- Draws d. Its body was claimed already; rank keeps the dolphins in
	-- front on top.
	local function draw_dolphin(d, rank)
		local L = LEN * d.size
		joints(d)
		local n, upper = outline(d)
		-- The one in front is brighter, those far away are paler.
		local lift = floor(1.5 * kick + 0.5) + (d.size >= 1.4 and 1 or d.size < 0.8 and -1 or 0)
		local hat = s.clock - s.hat_at < 0.12
		local wobble = s.time * 4

		-- Above the water a dolphin is bright and warm; under it, cooler,
		-- dimmer and a little wavy, as if seen through the water.
		local function edge(x0, y0, x1, y1, bright)
			local mx = (x0 + x1) / 2
			if (y0 + y1) / 2 < surf_at(mx) then
				line(x0, y0, x1, y1, P.body, bright + 2 + lift, 1, rank)
			else
				local wy = 0.5 * sin(wobble + mx * 0.4)
				line(x0, y0 + wy, x1, y1 + wy, P.under, bright + 1 + lift, 1, rank)
			end
		end

		-- The afterimage of the back while it moves fast on the panel.
		if lod < 3 and d.ghost_n > 0 then
			local moved = abs(d.ghost_x[1] - jx[1]) + abs(d.ghost_y[1] - jy[1])
			if moved > 1.5 then
				for i = 2, d.ghost_n do
					line(d.ghost_x[i - 1], d.ghost_y[i - 1], d.ghost_x[i], d.ghost_y[i], P.under, 1, 1, rank)
				end
			end
		end

		for i = 2, upper do
			edge(ox[i - 1], oy[i - 1], ox[i], oy[i], 3)
		end
		for i = upper + 1, n do
			edge(ox[i - 1], oy[i - 1], ox[i], oy[i], 2)
		end
		edge(ox[n], oy[n], ox[1], oy[1], 2)

		-- The flipper, swept back and down.
		local bx, by = body_at(0.24, L, -thick(0.24, 3))
		local ex, ey = body_at(0.24, L, -thick(0.24, 3) - 0.09, 0.107)
		local cx, cy = body_at(0.3, L, -thick(0.3, 3))
		edge(bx, by, ex, ey, 2)
		edge(ex, ey, cx, cy, 2)

		-- Light on the back: the sun above the water, a glint on a hi-hat.
		for i = 1, 12 do
			local v0, v1 = 0.1 + (i - 1) * 0.045, 0.1 + i * 0.045
			local x0, y0 = body_at(v0, L, thick(v0, 2) * 0.6)
			local x1, y1 = body_at(v1, L, thick(v1, 2) * 0.6)
			if (y0 + y1) / 2 < surf_at((x0 + x1) / 2) then
				line(x0, y0, x1, y1, hat and P.hot or P.rim, hat and LIT or 5, 1, rank)
			else
				line(x0, y0, x1, y1, P.under, 2, 1, rank)
			end
		end

		-- Stipple that belongs to the body, so it moves with it: dense on
		-- the light belly, sparse on the dark back.
		if lod < 4 then
			-- The same number of dots for any size, so a large dolphin
			-- costs no more.
			local step = 1.5 * max(1, sqrt(L * unit / 140))
			local step_v = step / (L * unit)
			local step_t = step / unit
			local iv = 0
			for v = 0.08, 0.9, step_v do
				iv = iv + 1
				local above, below = thick(v, 2) * L, thick(v, 3) * L
				local it = 0
				for t = -below + step_t * 0.5, above, step_t do
					it = it + 1
					local density = t < 0 and 0.18 or 0.06
					if lod >= 2 then
						density = density * 0.5
					end
					if NOISE[(iv * 7 + it * 131 + d.i * 977) % 4096 + 1] < density then
						local x, y = body_at(v, L, t / L)
						if y < surf_at(x) then
							line(x, y, x, y, P.belly, 3, 1, rank)
						else
							line(x, y, x, y, P.belly, 2, 1, rank)
						end
					end
				end
			end
		end

		-- Foam where the body cuts through the water line.
		for k = 2, NODES do
			local a, b = jy[k - 1] < surf_at(jx[k - 1]), jy[k] < surf_at(jx[k])
			if a ~= b then
				local x = (jx[k - 1] + jx[k]) / 2
				local y = surf_at(x)
				for j = -3, 3 do
					local fx = x + j * 0.8
					line(fx, y - abs(j) * 0.25 - 0.5, fx, y - abs(j) * 0.25 - 0.5, P.foam, 6 - abs(j) * 0.7)
				end
			end
		end

		-- An eye, as a dot left out, once the head is large enough to have
		-- room for it.
		if L * unit > 60 then
			local ex2, ey2 = body_at(0.1, L, 0.012)
			local x, y = floor(ex2 * unit), floor((ey2 - off) * unit)
			if x >= 0 and x < w and y >= 0 and y < clip then
				local c, bit = cell_y[y] + cell_x[x], dot_y[y] + dot_x[x]
				if HAS[dots[c] * 8 + bit] then
					dots[c] = dots[c] - DOT[bit]
				end
			end
		end

		-- Keep the back for the afterimage of the next frame.
		for i = 1, upper do
			d.ghost_x[i], d.ghost_y[i] = ox[i], oy[i]
		end
		d.ghost_n = upper
	end

	-- Scene -------------------------------------------------------------

	-- Fills row of cells with key k, starting after cell first.
	local function fill_row(row, first, k)
		if fill_of[row] == k then
			for col = touched_lo[row], touched_hi[row] do
				backs[first + col + 1] = k
			end
		else
			for col = 1, cols do
				backs[first + col] = k
			end
			fill_of[row] = k
		end
		touched_lo[row], touched_hi[row] = cols, -1
	end

	local function touch(row, lo, hi)
		touched_lo[row], touched_hi[row] = min(touched_lo[row] or cols, lo), max(touched_hi[row] or -1, hi)
	end

	local function draw_ground()
		local back = C.back
		local br, bgr, bb = back[1], back[2], back[3]
		local hud_key = key(br + (C.deep[1] - br) * 0.3, bgr + (C.deep[2] - bgr) * 0.3, bb + (C.deep[3] - bb) * 0.3)
		local low_surf, high_surf, low_island = huge, -huge, huge
		for x = 1, w - 1, 2 do
			low_surf, high_surf = min(low_surf, surf[x]), max(high_surf, surf[x])
			low_island = min(low_island, island[x])
		end
		local grid_top = HORIZON + 0.42 * (sea_floor - HORIZON)
		local half = 2 / unit -- half the height of a cell, in units
		local c = 0
		for row = 0, rows - 1 do
			local y = (row * 4 + 2) / unit + off
			if row * 4 >= clip then
				fill_row(row, c, hud_key)
				c = c + cols
			else
				local u = clamp(y / HORIZON, 0, 1)
				local v = clamp((y - HORIZON) / (sea_floor - HORIZON), 0, 1)
				local sky = mix(mix(C.sky, C.horizon, u ^ 1.6), C.drop, 0.3 * s.drop * u * u)
				local sea = mix(mix(C.sea, C.deep, v ^ 0.6), C.drop, 0.18 * s.drop * (1 - v))
				if y > grid_top then
					-- The floor glows in the color of the grid towards the
					-- front.
					sea = mix(sea, C.grid, (0.2 + 0.22 * kick) * ((y - grid_top) / (sea_floor - grid_top)) ^ 1.5)
				end
				local sky_k, sea_k = tint(sky), tint(sea)
				local top, bottom = y - half, y + half
				-- The sun tints only cells that lie wholly inside it and not
				-- in a gap between its bands. Its edge is drawn by its dots.
				local sun_k, sun_c, sun_l, sun_r2 = nil, nil, 1, 0
				local dt, db = top - sun_y, bottom - sun_y
				if dt * dt < sun_r * sun_r and db * db < sun_r * sun_r then
					local sc = sun_row(y)
					if sc and sun_row(top) and sun_row(bottom) then
						local reach = sqrt(sun_r * sun_r - max(dt * dt, db * db))
						sun_k, sun_c = tint(sc), sc
						sun_l, sun_r2 = (sun_x - reach) * unit / 2, (sun_x + reach) * unit / 2 - 1
					end
				end
				if top > high_surf then
					fill_row(row, c, sea_k)
					c = c + cols
				elseif bottom < low_surf and bottom < low_island then
					local first = c
					fill_row(row, first, sky_k)
					c = c + cols
					if sun_k then
						touch(row, max(0, math.ceil(sun_l)), min(cols - 1, floor(sun_r2)))
						for col = max(0, math.ceil(sun_l)), min(cols - 1, floor(sun_r2)) do
							backs[first + col + 1] = sun_k
						end
					end
				else
					local shade = mix(sky, back, 0.45)
					local shadow_k = tint(shade)
					local steps, rims = {}, {}
					fill_of[row] = nil
					for col = 0, cols - 1 do
						c = c + 1
						local x = col * 2 + 1
						local sf = surf[x]
						local k
						local it = island[x]
						if top >= sf then
							k = sea_k
						elseif bottom <= sf then
							if top >= it then
								k = shadow_k
							elseif bottom > it then
								-- The top of an island runs through the cell: as
								-- much shade as lies below it.
								local q = floor((bottom - it) / (bottom - top) * 6 + 0.5)
								local up = sky
								if sun_k and col >= sun_l and col <= sun_r2 then
									up, q = sun_c, q + 7
								end
								k = rims[q]
								if not k then
									k = tint(mix(up, shade, q % 7 / 6))
									rims[q] = k
								end
							elseif sun_k and col >= sun_l and col <= sun_r2 then
								k = sun_k
							else
								k = sky_k
							end
						else
							-- The water line runs through the cell: as much
							-- sea as lies below it, and above it sky or the
							-- foot of an island.
							local q = floor((bottom - sf) / (bottom - top) * 8 + 0.5)
							local up = sky
							if it <= top then
								up, q = shade, q + 9
							end
							k = steps[q]
							if not k then
								local f = q % 9 / 8
								local r = up[1] + (sea[1] - up[1]) * f
								local g = up[2] + (sea[2] - up[2]) * f
								local bl = up[3] + (sea[3] - up[3]) * f
								k = key(br + (r - br) * TINT, bgr + (g - bgr) * TINT, bb + (bl - bb) * TINT)
								steps[q] = k
							end
						end
						backs[c] = k
					end
				end
			end
		end
	end

	-- A dolphin has a glow behind it, in each cell as strong as the share
	-- of the cell it covers. So its edge is soft and it stands out from the
	-- water without a block around it. Most cells share their background,
	-- so the mixed colors are kept per frame.
	local runs, edges, glow_keys = {}, {}, {}
	local glow_frame = -1

	function draw_glow()
		if glow_frame ~= base then
			glow_keys, glow_frame = {}, base
		end
		-- No dolphin on the panel: the bounds are still infinite, and a loop
		-- over them would never end.
		if span_top > span_foot then
			return
		end
		for r = max(0, floor(span_top / 4)), min(rows - 1, floor(span_foot / 4)) do
			-- Dots inside per cell: a run of whole cells per row of dots,
			-- added up as differences, and the cells at the ends one by one.
			local lo, hi = cols, -1
			for y = r * 4, min(clip - 1, r * 4 + 3) do
				if span_at[y] == base then
					local sp = spans[y]
					for j = 1, span_n[y], 3 do
						local a, b = sp[j] + 1, sp[j + 1] - 1
						local first, last = floor(a / 2), floor(b / 2)
						local whole_l, whole_r = math.ceil(a / 2), floor((b + 1) / 2) - 1
						if whole_l <= whole_r then
							runs[whole_l] = (runs[whole_l] or 0) + 2
							runs[whole_r + 1] = (runs[whole_r + 1] or 0) - 2
						end
						if first < whole_l then
							edges[first] = (edges[first] or 0) + min(b, 2 * first + 1) - max(a, 2 * first) + 1
						end
						if last > whole_r and last ~= first then
							edges[last] = (edges[last] or 0) + min(b, 2 * last + 1) - max(a, 2 * last) + 1
						end
						lo, hi = min(lo, first), max(hi, last)
					end
				end
			end
			-- Whose glow: the one in front in the middle of the cells.
			local mid = min(clip - 1, r * 4 + 1)
			local sp, sn = span_at[mid] == base and spans[mid], span_at[mid] == base and span_n[mid] or 0
			local y = (r * 4 + 2) / unit + off
			if hi >= lo then
				touch(r, lo, hi)
			end
			local run = 0
			for col = lo, hi + 1 do
				run = run + (runs[col] or 0)
				runs[col] = nil
				local n = run + (edges[col] or 0)
				edges[col] = nil
				if n > 0 and col <= hi then
					local rank = 9
					for j = 1, sn, 3 do
						if 2 * col + 1 >= sp[j] and 2 * col <= sp[j + 1] then
							rank = min(rank, sp[j + 2] - base)
						end
					end
					if rank == 9 then
						rank = #glow_share
					end
					local c = r * cols + col + 1
					local air = y < surf[col * 2 + 1]
					-- Not a whole number: gopher-lua would grow the array part
					-- of the table up to a whole number key.
					local id = ((backs[c] * 9 + min(8, n)) * 2 + (air and 1 or 0)) * 8 + rank + 0.5
					local k = glow_keys[id]
					if not k then
						local g = air and glow_air[rank] or glow_sea[rank]
						local t = glow_share[rank] * min(1, n / 8)
						local cr, cg, cb = channels(backs[c])
						k = key(cr + (g[1] - cr) * t, cg + (g[2] - cg) * t, cb + (g[3] - cb) * t)
						glow_keys[id] = k
					end
					backs[c] = k
				end
			end
		end
	end

	local row_l, row_r, row_y, row_k, row_d = {}, {}, {}, {}, {} -- the sun in the four rows of a cell
	local busy_l, busy_r = 0, 0 -- where dolphins are in those rows, in dots
	local done, done_mark = {}, 0 -- cells of the sun set whole, by row of cells

	local function draw_sun()
		-- The disc is drawn with dots on top of its own glow. Cells that
		-- lie wholly in it get all eight dots at once; dots one by one
		-- only along its edge, its gaps and the water. This is the
		-- busiest part of the frame, but the picture is built around it,
		-- so it stays at every level of detail.
		local level = min(LIT, 5 + floor(kick + 1.5 * s.drop + 0.5))
		local crater = sun_style == "moon"
		local r0 = max(0, floor((sun_y - sun_r - off) * unit / 4))
		local r1 = min(floor((clip - 1) / 4), floor((sun_y + sun_r - off) * unit / 4))
		for r = r0, r1 do
			-- The rows of this row of cells that have sun in them, as
			-- the dots they set, and how far all of them reach.
			local inner_l, inner_r, whole, bits, first, lowest = -huge, huge, not crater, 0, nil, 0
			busy_l, busy_r = huge, -huge
			for j = 0, 3 do
				local y = r * 4 + j
				local yu = (y + 0.5) / unit + off
				local dy = yu - sun_y
				local c = dy * dy < sun_r * sun_r and sun_row(yu)
				if c then
					local half = sqrt(sun_r * sun_r - dy * dy)
					row_l[j], row_r[j], row_y[j] = (sun_x - half) * unit, (sun_x + half) * unit, yu
					row_k[j], row_d[j] = ink(c, level), crater and ink(mix(c, C.sky, 0.35), level)
					inner_l, inner_r = max(inner_l, row_l[j]), min(inner_r, row_r[j])
					bits, first, lowest = bits + DOT[j * 2 + 1] + DOT[j * 2 + 2], first or j, yu
					-- Where dolphins are in this row, the dots go one by
					-- one.
					if span_at[y] == base then
						local sp = spans[y]
						for m = 1, span_n[y], 3 do
							busy_l, busy_r = min(busy_l, sp[m]), max(busy_r, sp[m + 1])
						end
					end
				else
					row_k[j] = nil
				end
			end
			-- Whole cells are marked done in this row of cells.
			done_mark = done_mark + 1
			if whole and first then
				for col = max(0, math.ceil(inner_l / 2)), min(cols - 1, floor((inner_r + 1) / 2) - 1) do
					local x = col * 2
					local c = r * cols + col + 1
					if
						(x + 1 < busy_l or x > busy_r)
						and lowest < surf[x]
						and lowest < surf[x + 1]
						and lowest < island[x]
						and lowest < island[x + 1]
						and dots[c] == 0
					then
						dots[c] = bits
						if level >= levels[c] then
							inks[c], levels[c] = row_k[first], level
						end
						done[col] = done_mark
					end
				end
			end
			for j = 0, 3 do
				local k = row_k[j]
				if k then
					local y = r * 4 + j
					local yu, dark = row_y[j], row_d[j]
					local cy, by = cell_y[y], dot_y[y]
					local busy = span_at[y] == base
					for x = max(0, floor(row_l[j])), min(w - 1, floor(row_r[j])) do
						if done[cell_x[x]] ~= done_mark then
							if yu < surf[x] and yu < island[x] and not (busy and taken(x, y, SCENE)) then
								local kk = k
								if
									crater
									and NOISE[(floor(x / unit / 3) * 7 + floor(yu / 3) * 131) % 4096 + 1] < 0.18
								then
									kk = dark
								end
								local cell, bit = cy + cell_x[x], by + dot_x[x]
								local dm = dots[cell]
								if not HAS[dm * 8 + bit] then
									dots[cell] = dm + DOT[bit]
								end
								if level >= levels[cell] then
									inks[cell], levels[cell] = kk, level
								end
							end
						end
					end
				end
			end
		end
	end

	local function draw_sky()
		local sky = HORIZON - view_top
		draw_sun()
		-- Streaks of cloud, far away, so they barely move.
		local clouds = lod >= 3 and 2 or clamp(floor(7 * scene_w / 220), 4, 18)
		for k = 1, clouds do
			local len, y = 18 + 34 * hash(k, 80), view_top + 3 + hash(k, 81) * sky * 0.55
			local x = (hash(k, 82) * (scene_w + 80) - s.cam * 0.05 - s.time * 1.5) % (scene_w + 80) - 40
			line(x, y, x + len, y, P.cloud, 1 + floor(hash(k, 83) + 0.6 * s.drop + 0.5), 2, SCENE)
			line(x + len * 0.3, y + 2, x + len * 0.8, y + 2, P.cloud, 1, 2, SCENE)
		end
		if sun_style == "moon" then
			local stars = clamp(floor(70 * scene_w / 220), 30, 160)
			if lod >= 2 then
				stars = floor(stars / 2)
			end
			local flash = s.clock - s.hat_at < 0.15
			for i = 1, stars do
				local x = (hash(i, 50) * scene_w - s.cam * 0.02) % scene_w
				local y = view_top + hash(i, 51) * sky * 0.85
				if hash(i + floor(s.time * 3) + s.hat_count * 3, 52) < 0.7 then
					sdot(x, y, P.foam_plain, flash and hash(i, 53) < 0.4 and 6 or 2 + hash(i, 54) * 2)
				end
			end
		end
		-- The outline of the islands, lit on the side of the sun, and palms
		-- on most of them.
		local sway = sin(s.time * 1.1) * 0.5 + kick * 0.6
		islands(function(cx, wide, high, k)
			local lit_from = sun_x < cx and -1 or 1
			for x = max(0, floor((cx - wide / 2) * unit)), min(w - 1, floor((cx + wide / 2) * unit)), 2 do
				local y = island[x]
				if y < surf[x] then
					local xu = x / unit
					if (xu - cx) * lit_from > 0 and y < HORIZON - 1 then
						sdot(xu, y, P.shore, 3)
					else
						sdot(xu, y, P.edge, 2)
					end
				end
			end
			if k % 3 == 0 or lod >= 4 then
				return
			end
			for n = 1, wide > 58 and 2 or 1 do
				local bx = cx + (hash(k * 2 + n, 73) - 0.5) * wide * 0.45
				local by = HORIZON - high * island_lift(bx, cx, wide, k) + 0.5
				local tall = (n == 1 and 11 or 8) + 4 * hash(k * 2 + n, 75)
				local lean = (hash(k * 2 + n, 76) - 0.5) * 0.9 * tall
				local bend = lean + sway * (1 + 0.4 * n)
				-- The trunk bends more towards the top.
				local ex, ey = bx, by
				for i = 1, 5 do
					local t = i / 5
					local x, y = bx + bend * t * t, by - tall * t
					line(ex, ey, x, y, P.edge, 2, 1, SCENE)
					ex, ey = x, y
				end
				-- The fronds arc out and hang down at the ends.
				for f = 0, 5 do
					local a = -pi * (0.08 + 0.84 * f / 5) + sway * 0.06
					local reach = tall * (0.5 + 0.12 * (1 - abs(f - 2.5) / 2.5))
					local vx, vy = cos(a) * reach / 4, sin(a) * reach / 4 - 0.6
					local x, y = ex, ey
					for _ = 1, 4 do
						vy = vy + reach * 0.1
						line(x, y, x + vx, y + vy, P.edge, 2, 1, SCENE)
						x, y = x + vx, y + vy
					end
				end
			end
		end)
		-- A drop flares the sun.
		if s.drop > 0.05 then
			local rays = lod >= 2 and 7 or 14
			for k = 0, rays - 1 do
				local a = k / rays * TAU + s.time * 0.35
				for r = sun_r * 1.12, sun_r * (1.25 + 0.9 * s.drop), 2 / unit do
					local x, y = sun_x + cos(a) * r, sun_y + sin(a) * r
					if y < surf_at(x) - 1 then
						sdot(x, y, P.flare, 2 + 4 * s.drop)
					end
				end
			end
		end
	end

	-- The floor of the sea is a neon grid in perspective, like on the cover
	-- of a synthwave record. Depth z runs from 1 at the bottom of the panel
	-- to FAR at the top of the floor. The lines along the depth belong to
	-- the world, so their near ends pass quickly and their far ends slowly as
	-- the camera travels. The lines across come towards the camera and bend
	-- with the spectrum.
	local FAR, GAP, SPREAD = GRID_FAR, 34, 1.6

	local function draw_grid()
		local top, bottom = HORIZON + 0.42 * (sea_floor - HORIZON), sea_floor
		if bottom - top < 6 then
			return
		end
		local vanish = (FAR * top - bottom) / (FAR - 1)
		local cx = scene_w / 2
		local pulse = min(3, floor(2.5 * kick + 0.5))
		local function y_at(z)
			return vanish + (bottom - vanish) / z
		end
		if lod < 4 then
			local gap = lod >= 3 and 2 * GAP or GAP
			local first = floor((s.cam - (cx + 10) * FAR / SPREAD) / gap)
			local last = math.ceil((s.cam + (scene_w - cx + 10) * FAR / SPREAD) / gap)
			for k = first, last do
				local a = (k * gap - s.cam) * SPREAD
				-- Where the line enters the panel, from the front.
				local z0 = 1
				if a > 0 then
					z0 = max(1, a / (scene_w + 10 - cx))
				elseif a < 0 then
					z0 = max(1, a / (-10 - cx))
				end
				if z0 < FAR then
					local zm = max(z0, 2.4)
					if zm > z0 then
						line(cx + a / z0, y_at(z0), cx + a / zm, y_at(zm), P.grid, 3 + pulse, 1, SCENE)
					end
					line(cx + a / zm, y_at(zm), cx + a / FAR, top, P.grid, 1 + pulse, 2, SCENE)
				end
			end
		end
		-- Far back the lines across would run into each other, so they end
		-- before the middle of the depth.
		for i = 0, GRID_LINES - 1 do
			local z = 1 + (i * GRID_STEP - s.grid) % (FAR - 1)
			if z <= 3.4 then
				local y = y_at(z)
				local level = clamp(floor(1 + 4 / z + 3 * kick / z + 0.5), 1, 6)
				local every = (z > 1.4 or lod >= 2) and 2 or 1
				local x0, y0 = 0, y - s.level[1] * 3 / z
				for b = 1, BANDS do
					local x1 = (b - 0.5) / BANDS * scene_w
					local y1 = y - s.level[b] * 3 / z
					line(x0, y0, x1, y1, P.grid, level, every, SCENE)
					x0, y0 = x1, y1
				end
				line(x0, y0, scene_w, y0, P.grid, level, every, SCENE)
			end
		end
		-- The far edge glows, and flashes on a snare.
		local flash = s.clock - s.snare_at < 0.12 and 2 or 0
		line(0, top, scene_w, top, P.grid_hot, 3 + flash + pulse, 1, SCENE)
	end

	local function draw_water()
		local bottom = sea_floor
		local hat = s.clock - s.hat_at < 0.15 and s.hat_strength or 0
		local wide = scene_w / 220
		draw_grid()
		-- The reflection of the sun is the equalizer of a car stereo: one
		-- broken line per band, as long as the band is loud.
		local top = surf_at(sun_x)
		for i = 1, BANDS do
			local half = s.level[i] * sun_r * (0.9 - i * 0.04)
			local y = top + 2 + i * 1.6
			if half > 1 and y < bottom - 1 then
				local level = 2 + floor(1.5 * kick + 2 * s.drop + 0.5)
				local gap = (s.time * 6 + i * 1.7) % 4
				local x = sun_x - half + gap
				while x < sun_x + half do
					line(x, y, min(x + 2.5, sun_x + half), y, P.eq[i], level, 1, SCENE)
					x = x + 4
				end
			end
		end
		if lod < 4 then
			-- Bubbles at different depths: the near ones pass faster.
			local range = bottom - HORIZON - 4
			local count = clamp(floor(40 * wide), 20, 90)
			if lod >= 3 then
				count = floor(count / 2)
			end
			for i = 1, count do
				local depth = 0.6 + 0.6 * hash(i, 15)
				local x = (hash(i, 11) * (scene_w + 20) - s.cam * depth + 2 * sin(s.time * 1.7 + i)) % (scene_w + 20)
					- 10
				local y = bottom - (s.time * (5 + 10 * hash(i, 10)) + hash(i, 12) * range) % range
				if y > surf_at(x) + 2 then
					local level = 1 + floor(depth - 0.4 + 0.5)
					if depth > 1.05 then
						local d = 1 / unit
						sdot(x - d, y, P.foam_plain, level)
						sdot(x + d, y, P.foam_plain, level)
						sdot(x, y - d, P.foam_plain, level)
						sdot(x, y + d, P.foam_plain, level)
					else
						sdot(x, y, P.foam_plain, level)
					end
				end
			end
			-- Streaks in the water close to the camera. They get longer
			-- with its speed.
			local len = 2 + s.speed * 0.18
			for i = 1, clamp(floor(18 * wide), 10, 40) do
				local x = (hash(i, 90) * (scene_w + 60) - s.cam * 1.35) % (scene_w + 60) - 30
				local y = HORIZON + 6 + hash(i, 91) * (bottom - HORIZON - 12)
				line(x, y, x + len, y, P.streak, 1 + (s.speed > 34 and 1 or 0) + floor(s.drop + 0.5), 1, SCENE)
			end
		end
		-- The water line, with a fainter one under it.
		local level = min(LIT, 5 + floor(2 * kick + s.drop + 0.5))
		local top_k, below_k = P.foam[level], P.below[2]
		local phase = floor(s.cam * unit)
		for x = 0, w - 1 do
			local y = (surf[x] - off) * unit
			put(x + shake, y, top_k, level, SCENE)
			if (x + phase) % 2 == 0 then
				put(x + shake, y + 2 * unit, below_k, 2, SCENE)
			end
		end
		-- Glitter under the sun. A hi-hat lights it up.
		for g = 1, lod >= 3 and 45 or 90 do
			local x = sun_x + (hash(g, 20) - 0.5) * sun_r * 3.4
			if
				x >= 0
				and x < scene_w
				and hash(g + floor(s.time * 8) * 0.71 + s.hat_count * 7, 22) < 0.22 + 0.5 * hat
			then
				local y = surf_at(x) - 1 - hash(g, 21) * 2.5
				if hash(g, 23 + s.hat_count % 5) < hat * 0.8 then
					sdot(x, y, P.hot, LIT)
				else
					sdot(x, y, P.sun, 3 + 2 * s.drop)
				end
			end
		end
		-- A drop throws up dozens at once; the newest dozen are plenty.
		local segments = lod >= 2 and 12 or 20
		local ripples = s.ripples
		for i = max(1, #ripples - 11), #ripples do
			local r = ripples[i]
			local age = s.time - r.at
			local left, cx = 1 - age / 1.5, r.x - s.cam
			local rad = 3 + 24 * age * (0.6 + 0.4 * r.power)
			local ry = 1 + rad * 0.16
			local lv = 1 + 3 * left * min(1.3, r.power)
			for k = 0, segments - 1, 2 do
				local a0, a1 = k / segments * TAU, (k + 1) / segments * TAU
				line(
					cx + cos(a0) * rad,
					HORIZON + sin(a0) * ry,
					cx + cos(a1) * rad,
					HORIZON + sin(a1) * ry,
					P.foam,
					lv,
					1,
					SCENE
				)
			end
		end
	end

	local function draw_parts()
		local snap = min(1.5, s.snap * PULSE)
		local most = lod >= 2 and 300 or 500
		for i, q in ipairs(s.parts) do
			if i > most then
				break
			end
			if q.kind == "bubble" then
				sdot(q.x - s.cam, q.y, P.foam_plain, 1 + floor(q.life / q.max + 0.5))
			else
				local level = rank_of(2 + 4 * q.life / q.max + 2 * snap)
				if level > 0 then
					put((q.x - s.cam) * unit + shake, (q.y - off) * unit, P.foam[level], level)
				end
			end
		end
	end

	-- Display -----------------------------------------------------------

	local function hdot(x, y, r, level)
		put(x, y, r[level], level)
	end

	local function hline(x0, y0, x1, y1, r, level, every)
		local n = max(abs(x1 - x0), abs(y1 - y0), 1)
		for i = 0, n, every or 1 do
			put(x0 + (x1 - x0) * i / n, y0 + (y1 - y0) * i / n, r[level], level)
		end
	end

	local function text(str, x, y, r, level)
		for i = 1, #str do
			local glyph = FONT[str:sub(i, i)]
			for row = 1, 5 do
				for k = 1, 3 do
					if glyph[row]:sub(k, k) == "1" then
						hdot(x + k - 1, y + row - 1, r, level)
					end
				end
			end
			x = x + 4
		end
	end

	-- Unlit segments stay faintly visible, like on a real LCD.
	local SEGMENTS = {
		{ "a", 0, 0, 5, 0 },
		{ "b", 5, 0, 5, 4 },
		{ "c", 5, 4, 5, 8 },
		{ "d", 0, 8, 5, 8 },
		{ "e", 0, 4, 0, 8 },
		{ "f", 0, 0, 0, 4 },
		{ "g", 0, 4, 5, 4 },
	}
	local function digit(ch, x, y, lit, ghost)
		local on = DIGITS[ch]
		for _, sg in ipairs(SEGMENTS) do
			if on:find(sg[1], 1, true) then
				hline(x + sg[2], y + sg[3], x + sg[4], y + sg[5], lit, 6)
			else
				hline(x + sg[2], y + sg[3], x + sg[4], y + sg[5], ghost, 1, 2)
			end
		end
	end

	-- The display of a car stereo: the spectrum with peaks, the speed of
	-- the camera, the tempo and a light for the drop.
	local function draw_hud()
		if hud_dots == 0 then
			return
		end
		local top, bottom = h - hud_dots, h - 2
		for x = 0, w - 1, 2 do
			hdot(x, top, P.foam_plain, 1)
		end
		for i = 1, BANDS do
			local x0 = 4 + (i - 1) * 5
			local height = floor(s.level[i] * 8 + 0.5)
			for j = 0, 7 do
				for k = 0, 2 do
					hdot(x0 + k, bottom - j, P.bar[j + 1], j < height and 5 or 1)
				end
			end
			local peak = bottom - min(8, floor(s.peak[i] * 8 + 0.5))
			for k = 0, 2 do
				hdot(x0 + k, peak, P.sun, LIT)
			end
		end
		local from = w - 4 - 14 - 27
		if w >= 180 then
			local lit = floor(s.speed / 80 * 16 + 0.5)
			for k = 0, 15 do
				for j = 0, 1 do
					hdot(60 + k * 3 + j, bottom - 1, k < lit and P.speed[k + 1] or P.foam_plain, k < lit and 5 or 1)
				end
			end
		end
		if w < 100 then
			return
		end
		local bpm = "   "
		if s.beat > 0 and s.confidence >= 0.5 then
			bpm = string.format("%3d", min(999, floor(60 / s.beat + 0.5)))
		end
		local x = from
		for i = 1, 3 do
			digit(bpm:sub(i, i), x, top + 2, P.lit, P.sun)
			x = x + 9
		end
		text("BPM", x, top + 5, P.foam_plain, 3)
		hdot(from - 4, top + 2, P.lit, s.clock - s.kick_at < 0.1 and LIT or 1)
		if w >= 125 then
			local period = s.beat > 0 and s.beat or 0.5
			local blink = s.drop > 0.15 and (s.clock - s.drop_at) / period % 1 < 0.6
			text("DROP", from - 24, top + 5, P.drop, blink and 6 or 1)
		end
	end

	-- Turns the cells into lines of colored Braille. The cells are cleared
	-- on the way for the next frame. The frame is joined in chunks because
	-- gopher-lua runs out of registry on one concat of a full screen.
	local chunks = {}
	local CHUNK = 1000

	local function encode()
		local n, c, joined = 0, 0, 0
		for row = 1, rows do
			local cur_back, cur_ink, blank = -1, -1, 0
			for _ = 1, cols do
				c = c + 1
				local m, b = dots[c], backs[c]
				if b ~= cur_back then
					if blank > 0 then
						n = n + 1
						out[n] = BLANK[blank]
						blank = 0
					end
					n = n + 1
					out[n] = bg(b)
					cur_back = b
				end
				if m == 0 then
					blank = blank + 1
				else
					if blank > 0 then
						n = n + 1
						out[n] = BLANK[blank]
						blank = 0
					end
					local i = inks[c]
					if i ~= cur_ink then
						n = n + 1
						out[n] = fg(i)
						cur_ink = i
					end
					n = n + 1
					out[n] = GLYPH[m]
					dots[c], levels[c] = 0, -1
				end
				if n >= CHUNK then
					joined = joined + 1
					chunks[joined] = table.concat(out, "", 1, n)
					n = 0
				end
			end
			if blank > 0 then
				n = n + 1
				out[n] = BLANK[blank]
			end
			n = n + 1
			out[n] = row < rows and RESET .. "\n" or RESET
		end
		joined = joined + 1
		chunks[joined] = table.concat(out, "", 1, n)
		return table.concat(chunks, "", 1, joined)
	end

	-- The colors of this frame, as ramps of keys.
	local function palette()
		local drop = s.drop
		local foam = mix(C.foam, C.drop, 0.6 * drop)
		local body = mix(C.dolphin, C.drop, 0.55 * drop)
		P.foam, P.below, P.foam_plain = ramp(foam), ramp(mix(foam, C.sea, 0.4)), ramp(C.foam)
		P.sun, P.hot, P.drop = ramp(C.sun), ramp(C.hot), ramp(C.drop)
		P.cloud = ramp(mix(C.horizon, C.sun, 0.4))
		P.edge = ramp(mix(C.horizon, C.back, 0.5))
		P.shore = ramp(mix(mix(C.horizon, C.sun, 0.55), C.drop, 0.5 * drop))
		P.grid = ramp(mix(C.grid, C.drop, 0.6 * drop))
		P.grid_hot = ramp(mix(mix(C.grid, C.hot, 0.35), C.drop, 0.6 * drop))
		P.streak = ramp(mix(C.foam, C.sea, 0.45))
		P.flare = ramp(mix(C.sun, C.drop, 0.5))
		P.body = ramp(body)
		P.under = ramp(mix(body, C.sea, 0.3))
		P.belly = ramp(mix(C.belly, C.drop, 0.55 * drop))
		P.rim = ramp(mix(body, C.sun, 0.45))
		P.lit = ramp(mix(C.sun, C.drop, drop))
		P.eq, P.bar, P.speed = P.eq or {}, P.bar or {}, P.speed or {}
		for i = 1, BANDS do
			P.eq[i] = ramp(mix(mix(C.sun, C.sun2, (i - 1) / (BANDS - 1)), C.drop, drop))
		end
		for j = 1, 8 do
			P.bar[j] = ramp(mix(C.foam, C.sun, (j - 1) / 7))
		end
		for k = 1, 16 do
			P.speed[k] = ramp(mix(C.foam, C.drop, (k - 1) / 15))
		end
	end

	-- encode leaves the cells empty for the next frame. A draw that was
	-- cut off didn't get there, so then they are cleared here.
	function draw(fresh)
		if fresh then
			clear()
		end
		base = base + 8
		clip = h - hud_dots
		kick = s.kick
		off = view_top
		-- A drop shakes it two dots sideways, every other frame the other way.
		shake = 0
		if s.punch > 0.15 and PULSE > 0 then
			shake = base % 16 == 0 and 2 or -2
		end
		local sky = HORIZON - view_top
		sun_r = min(26, 0.75 * sky) * (1 + 0.07 * kick + 0.12 * s.drop)
		sun_x = scene_w * 0.68
		sun_y = HORIZON - sun_r * 0.5
		palette()

		-- Waves flatten a little next to a dolphin at the surface, so its
		-- outline doesn't drown in the line.
		local near = {}
		for _, d in ipairs(s.dolphins) do
			if abs(d.y - HORIZON) < 25 then
				near[#near + 1] = d.x - LEN * d.size * 0.4
			end
		end
		-- The shortest wave is about 15 units long, so every other column is
		-- plenty once a unit is more than a dot and a half.
		local every = (lod >= 2 or unit > 1.5) and 2 or 1
		for x = 0, w - 1, every do
			local xu = x / unit
			local calm = 0
			for _, cx in ipairs(near) do
				local u = (xu - cx) / (LEN * 0.6)
				if u > -2 and u < 2 then
					calm = max(calm, exp(-u * u))
				end
			end
			surf[x] = HORIZON + (surface_y(xu + s.cam) - HORIZON) * (1 - 0.6 * calm)
			island[x] = huge
		end
		if every == 2 then
			for x = 1, w - 1, 2 do
				surf[x] = x + 1 < w and (surf[x - 1] + surf[x + 1]) / 2 or surf[x - 1]
				island[x] = huge
			end
		end
		islands(function(cx, wide, high, k)
			for x = max(0, floor((cx - wide / 2) * unit)), min(w - 1, floor((cx + wide / 2) * unit)) do
				local y = island_lift(x / unit, cx, wide, k)
				if y > 0 then
					island[x] = min(island[x], HORIZON - high * y)
				end
			end
		end)

		-- The dolphins claim their dots first, the one in front first, so
		-- the scene and the ones behind stay out of them. The one in front
		-- is the largest.
		local order = {}
		for i, d in ipairs(s.dolphins) do
			order[i] = d
		end
		table.sort(order, function(a, b)
			return a.size > b.size
		end)
		span_top, span_foot = huge, -huge
		for rank, d in ipairs(order) do
			joints(d)
			local n = outline(d)
			claim(n, rank, d)
		end
		draw_ground()
		draw_glow()
		draw_sky()
		draw_water()
		for rank, d in ipairs(order) do
			draw_dolphin(d, rank)
		end
		draw_parts()
		clip = h
		draw_hud()
		return encode()
	end
end

-- Plugin -----------------------------------------------------------------

local FRAME = 0.05 -- assumed time between two frames when the clock is no help
local MAX_GAP = 0.25 -- a longer wait than this is a break, not a slow frame
local MAX_STEPS = 4
-- In a pause cliamp renders every 200 ms, later every 1.5 s. The pod slows
-- down to a stop in that time, at most this far per frame.
local PAUSE_GAP, PAUSE_STEPS = 0.25, 10
local DRAW_GAP = 0.04 -- s between two draws

-- cliamp gives render 50 ms and keeps the old frame if it takes longer. Two
-- draws in a row slower than SLOW drop a level of detail; it leaves room
-- for a busy moment and for cliamp itself. A level comes back only after a
-- second of draws far below it, or the picture would flicker between two
-- levels.
local SLOW = 0.035
local FAST, FAST_DRAWS = 0.4 * SLOW, 20
local MAX_LOD = 4

local last_at, last_frame, backlog = nil, nil, 0
local text, text_rows, text_cols -- the last frame drawn, and its size
local dirty, drawing, drawn_at, slow_draws, fast_draws = true, false, 0, 0, 0

-- init keeps the level of detail: the terminal is still as fast or slow.
function p:init()
	reset()
	text_rows, text_cols = nil, nil
	last_at, last_frame, backlog, dirty = nil, nil, 0, true
	slow_draws, fast_draws = 0, 0
end

function p:destroy()
	shown_at = -huge
end

function p:render(bands, frame, rows, cols)
	rows, cols = floor(tonumber(rows) or 0), floor(tonumber(cols) or 0)
	if not (rows >= 1 and cols >= 1) then
		return ""
	end

	local now = os.clock() -- wall time in cliamp's Lua VM
	shown_at = now
	local state = cliamp.player.state()
	-- The simulation needs to know how much the panel shows.
	if rows ~= text_rows or cols ~= text_cols then
		resize(rows, cols)
		text, text_rows, text_cols = nil, rows, cols
	end
	if state == "stopped" then
		s.playing, last_at = false, nil
	elseif state == "paused" or frame ~= last_frame then
		-- cliamp also renders between its ticks, on a key press for
		-- example. The bands are only new when the frame number is. A pause
		-- holds the frame number.
		local dt = last_at and now - last_at or FRAME
		local most = MAX_STEPS
		if state == "paused" then
			dt, most = dt > 0 and min(dt, PAUSE_GAP) or FRAME, PAUSE_STEPS
		elseif dt <= 0 or dt > MAX_GAP then
			dt = FRAME
			s.playing = false
		end
		last_at, last_frame = now, frame
		backlog = backlog + dt
		local steps = min(most, floor((backlog + 1e-6) / TICK))
		backlog = backlog - steps * TICK
		if backlog > TICK then
			backlog = 0
		end
		local moved = false
		if state == "paused" then
			for _ = 1, steps do
				moved = rest() or moved
			end
		elseif steps > 0 then
			play(bands, steps)
			moved = true
		end
		dirty = dirty or moved
	end

	if theme_changed then
		text, theme_changed = nil, false
	end
	-- cliamp shows 20 frames a second, so drawing more often is wasted.
	if not text or dirty and now - drawn_at >= DRAW_GAP then
		local cut = drawing
		if cut then
			lod = min(MAX_LOD, lod + 1) -- cliamp cut the last draw off
		end
		drawing = true
		text = draw(cut)
		drawing = false
		local took = os.clock() - now
		slow_draws = took > SLOW and slow_draws + 1 or 0
		fast_draws = took < FAST and fast_draws + 1 or 0
		if slow_draws > 1 and lod < MAX_LOD then
			lod, slow_draws, fast_draws = lod + 1, 0, 0
		elseif fast_draws > FAST_DRAWS and lod > 1 then
			lod, fast_draws = lod - 1, 0
		end
		dirty, drawn_at = false, now
	end
	return text
end
