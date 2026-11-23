-- Dolphin: a pod of dolphins at the water line, drawn with Braille dots.

local p = plugin.register({
	name = "Dolphin",
	type = "visualizer",
	version = "0.1.0",
	description = "Dolphins leaping to the beat",
	permissions = { "keymap" }, -- for the theme key
})

local abs, floor, ceil, max, min = math.abs, math.floor, math.ceil, math.max, math.min
local sin, cos, exp, sqrt = math.sin, math.cos, math.exp, math.sqrt
local atan2 = math.atan2 or math.atan
local pi, huge = math.pi, math.huge
local TAU = 2 * pi

local BANDS = 10
local TICK = 0.025 -- s per step of the simulation, whatever cliamp's frame rate
local SILENCE_STOP = 0.5 -- s of silence before the pod stops leaping
local FLUX_LEN = 240 -- ticks of onset history the tempo is read from (6 s)

local function clamp(v, lo, hi)
	return v < lo and lo or v > hi and hi or v
end

-- Smoothing factor of one tick, for a rate per second or a time constant.
local function per_tick(rate)
	return 1 - exp(-rate * TICK)
end

local function ease(tau)
	return 1 - exp(-TICK / tau)
end

-- tostring in case cliamp hands over a TOML number. It strips a trailing
-- "# comment" only from quoted values, so values are read by their start.
local function cfg(k, default)
	return tostring(p:config(k) or default or "")
end

local function conf_num(k, default, lo, hi)
	local n = tonumber(cfg(k):match("^%s*([%d.]+)") or "")
	return max(lo, min(hi, n or default))
end

-- Colors -----------------------------------------------------------------

local RESET = "\27[0m"

-- A color is packed into 6 bits per channel, so close shades share one
-- escape sequence.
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

-- Cached escape sequences by key. Keyed by k + 0.5: gopher-lua grows the
-- array part of a table up to an integer key, and keys go up to 262143.
local function escapes(format)
	local cache = {}
	return function(k)
		local code = cache[k + 0.5]
		if not code then
			code = string.format(format, channels(k))
			cache[k + 0.5] = code
		end
		return code
	end
end

local fg, bg = escapes("\27[38;2;%d;%d;%dm"), escapes("\27[48;2;%d;%d;%dm")

-- Colors as {r, g, b}.
local function mix(a, b, t)
	return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }
end

local function mix_key(a, b, t)
	return key(a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t)
end

-- Themes -----------------------------------------------------------------

-- The order the theme key cycles through, and of the columns below.
local THEME_ORDER = { "sunset", "night", "lagoon", "tokyonight", "catppuccin", "gruvbox", "kode" }
local THEMES = {}
local C = {} -- the colors of the theme in use
local sun_style = "stripes"
local find_theme, apply_theme

do
	local TITLES = { "Sunset", "Night", "Lagoon", "Tokyo Night", "Catppuccin", "Gruvbox", "Kode" }
	-- stripes: bands that open towards the bottom; moon: a moon and stars.
	local STYLES = { "stripes", "moon", "plain", "stripes", "stripes", "stripes", "stripes" }
	-- back is the terminal background the theme is made for.
	local COLORS = {
		--        sunset night  lagoon tokyo  catppu gruvbx kode
		sky =     "1e0b45 040a1f 1468b8 16161e 181825 1d2021 140c2c",
		horizon = "ff7a59 1f3f78 a6ecff bb9af7 cba6f7 d65d0e 9375ee",
		sun =     "ffd36b eef3ff fff6c2 e0af68 f9e2af fabd2f deee75",
		sun2 =    "ff4f8b b9c8ff ffc95c f7768e f38ba8 fb4934 ee75d2",
		sea =     "3b1f73 0f2852 1bb3c4 24283b 313244 3c3836 1d6b5a",
		deep =    "060c24 020611 032c40 0f0f17 11111b 1d2021 02120e",
		dolphin = "9fb6dd 8aa6d4 2f5a78 7dcfff 89dceb 83a598 8fd8c0",
		belly =   "eef3ff dfe9ff e2f8ff c0caf5 cdd6f4 ebdbb2 f0fff9",
		foam =    "c9f6ff bfe6ff ffffff c0caf5 cdd6f4 ebdbb2 c8f5e6",
		hot =     "ffffff ffffff ffffff ffffff ffffff fbf1c7 ffffff",
		drop =    "62f7ff b38cff ff5fa8 9ece6a a6e3a1 b8bb26 deee75",
		back =    "0a0612 02040a 001018 1a1b26 1e1e2e 282828 000000",
		grid =    "ff4fd8 4f8bff ffffff bb9af7 f5c2e7 fe8019 9375ee",
	}
	for i, name in ipairs(THEME_ORDER) do
		local t = { title = TITLES[i], style = STYLES[i] }
		for k, row in pairs(COLORS) do
			t[k] = row:sub(7 * i - 6, 7 * i - 1)
		end
		THEMES[name] = t
	end

	-- "Tokyo Night", "tokyo-night" and "tokyonight" all match, and so does a
	-- suffix like "catppuccin-mocha". Without a match it returns nil and the
	-- normalized name.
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

	-- The config can override any color as "#rrggbb", the # optional. The
	-- appended space ends a value with nothing after it.
	function apply_theme(name)
		local def = THEMES[name]
		for k in pairs(COLORS) do
			local hex = (cfg(k) .. " "):match("^%s*#?(%x%x%x%x%x%x)%X")
			C[k] = rgb(hex or def[k])
		end
		sun_style = def.style
	end
end

-- The theme key stores its pick together with the theme the config named
-- then. The pick only wins on the next start while the config still names
-- that theme, so whichever changed last counts.
local theme, theme_changed = "sunset", false

-- Time of the last render. Other visualizers may bind the same key, so it
-- only counts while the dolphins are on screen. destroy resets it.
local shown_at = -huge

do
	local cfg_theme = cfg("theme")
	local saved = cliamp.store.get("theme")
	if type(saved) == "string" and THEMES[saved] and cliamp.store.get("config") == cfg_theme then
		theme = saved
	else
		if saved ~= nil then
			-- Or the pick comes back once the config names the old theme again.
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

	local bound = cfg("theme_key", "ctrl+t"):lower():match("^%s*([%w+_%-]*)")
	if bound ~= "" and bound ~= "off" then
		local ok, err = p:bind(bound, "Next theme", function()
			-- A paused player renders every 1.5 s.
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

	-- cliamp plugins call Dolphin theme [name]. The shell splits "Tokyo
	-- Night" into two arguments.
	p:command("theme", function(args)
		local name = find_theme(table.concat(args or {}, " "))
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

-- For a cliamp that hands plugins the audio before it is heard.
local DELAY = floor(conf_num("delay_ms", 0, 0, 1000) / (TICK * 1000) + 0.5) -- in ticks
local PULSE = conf_num("pulse", 1, 0, 2) -- how much of the beat shows: 0 off, 2 double
local POD = 3

-- State ------------------------------------------------------------------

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

-- The scene is laid out in units: SCENE_H from the top of the sky to the
-- floor of a tall panel, the water line at HORIZON. resize sets the dots
-- per unit and the part of the scene the panel shows: x from 0 to
-- scene_w, y from view_top to sea_floor. A flat panel zooms in on the
-- water line.
local SCENE_H, HORIZON = 136, 54
local unit, scene_w, view_top, view_h, sea_floor = 1, 220, 0, SCENE_H, SCENE_H

local LEN, NODES = 54, 17 -- length of a dolphin in units, joints of its spine
local GRID_FAR, GRID_LINES = 7, 9 -- depth of the floor, lines across it
local GRID_STEP = (GRID_FAR - 1) / GRID_LINES
local TRAIL = 160 -- ticks of the path of the head that are kept
-- The pod swims through the water at V_VIS units/s, whatever the camera
-- does. That sets which way they point: one that falls back on the panel
-- still swims forward.
local V_VIS = 28

-- From near to far: the large one in front swims deep, the small ones close
-- under the surface. ORDER places them from left to right.
local SIZES = { 1.8, 1.1, 0.68 }
local ORDER = { 2, 1, 3 }

local function size_of(i)
	return SIZES[ORDER[i]]
end

local function locked()
	return s.beat > 0 and s.confidence >= 0.5
end

-- The beat is read in one octave; fast music moves on half of it.
local function beat_len()
	return s.fast and s.beat / 2 or s.beat
end

-- Where the head of dolphin i of n swims on the panel. They overlap a bit,
-- and the pod stays together on a wide panel.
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

-- Lays the path out straight behind the head.
local function straighten(d)
	local step = V_VIS * TICK
	local x, y = d.x + s.vis + d.ahead, d.y
	for k = 0, TRAIL - 1 do
		local i = (d.head - k - 1) % TRAIL + 1
		d.trail_x[i], d.trail_y[i] = x - k * step, y
	end
end

-- Walks the path of d back from the head and puts a point every step
-- units into xs, ys, from index 2 up to n. Returns the next free index
-- and the end of the path.
local function walk(d, step, n, xs, ys)
	local tx, ty, i = d.trail_x, d.trail_y, d.head
	local px, py = tx[i], ty[i]
	xs[1], ys[1] = px, py
	local k, need, walked = 2, step, 0
	for _ = 1, TRAIL - 1 do
		if k > n then
			break
		end
		local j = (i - 2) % TRAIL + 1
		local qx, qy = tx[j], ty[j]
		local dx, dy = qx - px, qy - py
		local dl = sqrt(dx * dx + dy * dy)
		while k <= n and walked + dl >= need do
			local f = dl > 0 and (need - walked) / dl or 0
			xs[k], ys[k] = px + dx * f, py + dy * f
			k, need = k + 1, need + step
		end
		walked, px, py, i = walked + dl, qx, qy, j
	end
	return k, px, py
end

local function new_dolphin(i)
	local d = {
		i = i,
		x = slot_x(i, POD), -- head on the panel, in units
		y = HORIZON + 8 + (size_of(i) - 0.5) * 28 + hash(i, 4) * 3,
		vx = 0, -- on the panel; the water passes at vis_v on top of that
		ahead = 0, -- how much further it got through the water than vis
		ahead_v = 0,
		vy = 0,
		h = 0, -- heading as drawn, 0 is facing right
		mode = "swim", -- then "prep", "rise", "air" and for a big one "dive"
		phase = hash(i, 2) * TAU, -- of the slow up and down
		tail = hash(i, 3) * TAU, -- of the stroke of the flukes
		amp = 0.22, -- of the stroke, in rad at the tail
		bias = 0, -- its place moves to where it landed, then back
		above = false,
		size = size_of(i),
		wake = 0,
		head = TRAIL, -- newest entry of the trail
		trail_x = filled(TRAIL, 0), -- the path of the head, in the water
		trail_y = filled(TRAIL, 0),
		ghost_x = {}, -- the back as drawn last, for the afterimage
		ghost_y = {},
		ghost_n = 0,
	}
	d.lane = d.y - HORIZON
	straighten(d)
	return d
end

local function reset()
	s = {
		clock = 0, -- s of playback
		time = 0, -- s of animation; runs on for a moment in a pause
		loud = 0, -- overall level, smoothed, 0..1
		playing = false,
		hush = 1, -- how fast time still runs in a pause, 1 down to 0
		slow = 0, -- time it still has to run
		mute = 0, -- s left in which hits are ignored
		has_prev = false,

		-- Tempo: flux is a ring of onset strength per tick, newest at
		-- flux_head. beat is the period in s, 0 for none yet, beat_at the
		-- time of one. rival is a period that may take over.
		flux = filled(FLUX_LEN, 0),
		flux_head = FLUX_LEN,
		kflux = filled(FLUX_LEN, 0),
		since_tempo = 0, -- ticks
		beat = 0,
		beat_at = 0,
		confidence = 0, -- 0..1
		rival = 0,
		rival_count = 0,
		slow_count = 0,
		tempo_level = 0,
		beats = 0,
		-- Twice as fast as read: half the beat repeats about as well as the
		-- beat. pace is how fast it feels, 1 at 124 BPM.
		fast = false,
		half_fit = 0,
		pace = 1,

		-- Music with hardly any highs, like lo-fi, counts as calm.
		avg_top = 0,
		avg_all = 0,
		calm = false,

		-- Drops: a short energy average against a long one. swell is how loud
		-- this part of the track is, -1..1, low how long it has been quiet.
		energy_fast = 0,
		energy_slow = 0,
		energy_mid = 0,
		energy_long = 0,
		drop_at = -huge,
		drop = 0, -- envelope, 0..1
		swell = 0,
		low = 0,
		loud_part = false,
		burst = 0, -- strokes left of the drop
		heard = 0, -- s of sound since the last silence
		quiet = SILENCE_STOP, -- s of silence

		-- thump and snap jump on a kick and a snare and decay right away.
		thump = 0,
		snap = 0,
		predicted_at = -huge,
		beat_phase = 0,

		-- Every beat owes the camera and the floor a step, paid off quickly,
		-- so they move in a push per beat.
		pulse_at = -huge,
		pulse_amp = 0,
		pulse_p = 0.5, -- s to the next one
		pending = false,
		env = 0, -- punch of the last one
		kick = 0, -- the beat as the picture shows it, 0..1.5
		drive = 0.5, -- how hard the music drives the scene, 0.15 for lo-fi to 1
		lock = 0, -- how sure the beats are
		cam_owed = 0,
		grid_owed = 0,
		speed = 20, -- of the camera right now

		kick_at = -huge,
		snare_at = -huge,
		hat_count = 0,
		hat_at = -huge,
		hat_strength = 0,

		-- Range of each band, inverted so the first frame sets it.
		band_min = filled(BANDS, 1),
		band_max = filled(BANDS, 0),
		level = filled(BANDS, 0), -- each band within its range, smoothed
		prev = filled(BANDS, 0),
		typical = { 0, 0, 0 }, -- usual hit strength per drum
		delay_ring = {}, -- the bands of the last DELAY ticks
		delay_at = 0,
		delayed = filled(BANDS, 0),
		last_bands = filled(BANDS, 0),

		-- Kick, snare, hi-hat: a rise over bands from..to above mean + k *
		-- deviation of the recent rises and above floor, gap ticks apart.
		onsets = {
			{ from = 1, to = 3, k = 2.0, floor = 0.05, gap = 10 },
			{ from = 4, to = 6, k = 2.0, floor = 0.04, gap = 8 },
			{ from = 7, to = 10, k = 1.8, floor = 0.025, gap = 6 },
		},

		-- cam is the world x of the left edge of the panel, vis how far the
		-- water has passed the pod, grid how far the floor has come closer.
		cam = 0,
		cam_v = 20,
		vis = 0,
		vis_v = V_VIS,
		grid = 0,
		flow = 0, -- time of the waves
		brk = 0, -- 0..1, how deep into a break
		punch = 0, -- the jolt of a drop
		stroke_at = -huge,
		strokes = 0,
		cues = {}, -- for world: stroke strengths, and "drop"
		next = 1, -- whose turn it is to leap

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

-- Swimming ---------------------------------------------------------------

local world, surface_y, refit

do
	local MAX_PARTS = 500
	local CRUISE = 24 -- units/s of the camera at 124 BPM
	local SHALLOW = 9 -- depth it comes up to before a leap
	local TAIL_AT_BEAT = 1.3 -- phase of the stroke on a beat: flukes level, fastest
	-- Height and top speed at the surface of each kind of leap, for a
	-- dolphin of size 1. The speed keeps it smooth at 20 frames a second.
	local KINDS = { hop = { 7, 40 }, leap = { 20, 55 }, soar = { 32, 65 } }

	local function period()
		return clamp(s.beat > 0 and s.beat or 0.8, 0.3, 1.5)
	end

	-- Height of the water at world x. The spectrum sets how rough it is
	-- across the panel, the pattern belongs to the world.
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

	-- A crown of spray in a fan, so it reads as one sheet of water.
	local function splash(x, y, power, vx)
		local n = floor(8 + 18 * power)
		for k = 1, n do
			local a = pi * (0.12 + 0.76 * (k - 0.5) / n) + (hash(s.time * 31 + k, 20) - 0.5) * 0.2
			local speed = (30 + 26 * hash(s.time * 13 + k, 22)) * power
			local life = 0.5 + 0.5 * hash(s.time * 7 + k, 23)
			add("spray", x + cos(a) * 2, y, -cos(a) * speed + vx * 0.3, -sin(a) * speed, life)
		end
		s.ripples[#s.ripples + 1] = { x = x, at = s.time, power = power }
	end

	-- Air time, speed at the surface and gravity of a leap. The air time is
	-- a whole number of beats, so it lands on a beat, and the speed stays
	-- below most.
	local function plan(height, most)
		local beat = period()
		local t = beat * max(1, ceil(4 * height / most / beat - 0.05))
		return t, 4 * height / t, 8 * height / (t * t)
	end

	-- Height and top speed of a leap for d. It stays on the panel, also with
	-- the loop of a somersault.
	local function measure(d, kind, flip)
		local k = KINDS[kind]
		local room = 0.8 * (HORIZON - view_top)
		if flip then
			room = max(0.4 * room, room - 0.64 * LEN * d.size)
		end
		return min(k[1] * d.size, room), k[2] * d.size
	end

	-- Lines up a leap that breaks the surface at breach_at.
	local function leap(d, kind, breach_at, flip)
		if d.mode ~= "swim" and d.mode ~= "prep" then
			return false
		end
		d.mode, d.kind, d.breach_at, d.flip = "prep", kind, breach_at, flip
		return true
	end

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

	-- A stroke beats the flukes harder for a moment. Two beats before every
	-- fourth one the next dolphin gets ready, so it breaks the surface on it.
	-- While the music builds up out of a break they hop on every beat.
	local function stroke(strength)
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

	-- On a drop all of them leap, an eighth of a beat apart, and the middle
	-- one turns a somersault; the big one is too long for a loop. One in the
	-- air already goes again once it is back in the water.
	local function leap_all()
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
			local at = s.time + beat * max(1, ceil(need / beat)) + (i - 1) * beat / 8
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

	-- Moves d sideways by dx, and its path and afterimage by dx, dy.
	local function shift(d, dx, dy)
		d.x = d.x + dx
		for k = 1, TRAIL do
			d.trail_x[k], d.trail_y[k] = d.trail_x[k] + dx, d.trail_y[k] + dy
		end
		for k = 1, d.ghost_n do
			d.ghost_x[k], d.ghost_y[k] = d.ghost_x[k] + dx, d.ghost_y[k] + dy
		end
	end

	-- After a resize each dolphin keeps its place in the pod, and its
	-- distance from it in shares of the width. It also has to fit above the
	-- floor of a flat panel.
	function refit(old_w)
		local n = #s.dolphins
		for _, d in ipairs(s.dolphins) do
			local away = (d.x - slot_x(d.i, n, old_w)) * scene_w / old_w
			local x = clamp(slot_x(d.i, n) + away, LEN * 0.6, scene_w - 6)
			local lowest = sea_floor - 4 - 0.1 * LEN * d.size
			shift(d, x - d.x, min(0, lowest - d.y))
			d.y, d.bias = min(d.y, lowest), 0
		end
		s.parts, s.ripples = {}, {}
	end

	local wx, wy = {}, {}

	-- Where the path of the head was dist units back, in the water.
	local function trail_at(d, dist)
		local k, x, y = walk(d, dist, 2, wx, wy)
		if k > 2 then
			return wx[2], wy[2]
		end
		return x, y
	end

	local function depth_of(d, bottom)
		return min(HORIZON + d.lane + s.brk * 14 * d.size + 2 * sin(d.phase), bottom)
	end

	local function landed(d, home)
		d.mode = "swim"
		d.bias = clamp(d.x - home, -40, 40)
		if d.encore then
			leap(d, "soar", s.time + 2 * period(), d.encore == "flip")
			d.encore = nil
		end
	end

	local K_AMP, K_AHEAD, K_TAIL = ease(0.12), ease(0.3), ease(0.5)

	local function move_dolphin(d, active)
		local beat = period()
		local L = LEN * d.size
		local pace = active and 1 or 0.3
		d.tail = d.tail + TICK * TAU / beat * pace
		-- On a sure beat the flukes sweep down on it, one after the other.
		if active and locked() then
			local at = (s.clock - s.beat_at) / s.beat
			local want = TAU * (at - floor(at)) + TAIL_AT_BEAT + (d.i - 1) * 0.35
			d.tail = d.tail + ((want - d.tail + pi) % TAU - pi) * K_TAIL
		end
		local kick = s.kick
		d.amp = d.amp + (0.22 + 0.14 * kick - d.amp) * K_AMP

		-- Its place on the panel: ahead on a drop, back in a break.
		local wide = min(1, scene_w / 220)
		local home = slot_x(d.i, #s.dolphins)
			+ 12 * wide * sin(s.time * 0.37 + d.i * 2.1)
			+ s.drop * min(scene_w * 0.14, 40)
			- s.brk * min(scene_w * 0.06, 16)
		local slot = clamp(home + d.bias, L * 0.6, scene_w - 6)
		d.bias = d.bias * exp(-TICK / 4)
		if d.mode ~= "air" then
			-- Two side by side at about the same depth give way to each other,
			-- or their outlines tangle.
			local apart = 0
			for _, e in ipairs(s.dolphins) do
				local dx, reach = d.x - e.x, LEN * (d.size + e.size) * 0.55
				if e ~= d and abs(dx) < reach and abs(d.y - e.y) < 0.12 * LEN * (d.size + e.size) then
					apart = apart + (reach - abs(dx)) * (dx >= 0 and 1 or -1) * 1.5
				end
			end
			local fast = d.x < 0 and 1.2 or 0.8
			local want = clamp(0.8 * (slot - d.x) + apart, -0.25 * V_VIS, fast * V_VIS)
			d.vx = d.vx + (want - d.vx) * per_tick(2)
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
				-- Rising takes long enough to turn upwards gently. Late is
				-- better than a jerk.
				local need = max(0.35, 3 * max(1, d.y - HORIZON) / v0)
				if s.time >= d.breach_at - need then
					d.mode, d.rise_at, d.rise_t = "rise", s.time, max(need, d.breach_at - s.time)
					d.y0, d.vy0, d.v0, d.air_t, d.g = d.y, d.vy, v0, air, g
				end
			end
		elseif d.mode == "rise" then
			-- A Hermite curve to the surface, arriving at the speed of the
			-- leap, so position and speed stay continuous.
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
			if d.x > scene_w - 8 then
				d.vx = min(d.vx, 0)
			end
			if d.vy > 0 and d.y > surface_y(d.x + s.cam) + 2 then
				d.flip = false
				if d.size >= 1.4 then
					-- A long body keeps its speed into the water and levels out
					-- at its depth in one curve. Otherwise its tail stands in
					-- the air while the rest crawls after the head.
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

		-- Far off the right edge it comes back from the left.
		if d.mode == "swim" and d.x - L > scene_w + 10 then
			d.x, d.vx, d.bias = -4, V_VIS, 0
			straighten(d)
		end

		-- A leap rises and falls fast against the water passing by, so its
		-- path would be a hairpin the body can't follow. In the air it goes
		-- faster through the water instead, which only widens the arc.
		local wide_v = 0
		if d.mode == "dive" then
			wide_v = max(0, d.dive_v * cos(d.dive_a) - s.vis_v - d.vx)
		elseif d.mode == "rise" or d.mode == "air" then
			wide_v = clamp(sqrt(0.9 * L * d.g) - s.vis_v - d.vx, 0, 3 * V_VIS)
			if d.mode == "rise" then
				local u = min(1, (s.time - d.rise_at) / d.rise_t)
				wide_v = wide_v * u * u
			end
		end
		if d.mode == "dive" then
			d.ahead_v = wide_v
		else
			d.ahead_v = d.ahead_v + (wide_v - d.ahead_v) * K_AHEAD
		end
		d.ahead = d.ahead + d.ahead_v * TICK

		d.h = atan2(d.vy, s.vis_v + d.ahead_v + d.vx)
		local hx, hy = d.x + s.vis + d.ahead, d.y
		if d.flip and d.mode == "air" then
			-- A somersault: the head loops around a point above the path in
			-- the middle of the leap, and the body follows.
			local u = clamp(((s.time - d.air_at) / d.air_t - 0.2) / 0.6, 0, 1)
			local phi = TAU * u * u * (3 - 2 * u)
			local r = 0.32 * L
			local ux, uy = sin(d.h), -cos(d.h)
			hx = hx + ux * r - r * (ux * cos(phi) + uy * sin(phi))
			hy = hy + uy * r - r * (uy * cos(phi) - ux * sin(phi))
		end
		d.head = d.head % TRAIL + 1
		d.trail_x[d.head], d.trail_y[d.head] = hx, hy

		local x = d.x + s.cam
		local surf = surface_y(x)
		local above = d.y < surf
		if above ~= d.above then
			-- Coming down throws more water than going up.
			splash(x, surf, (above and 0.6 or 1) * (s.drop > 0.3 and 1.4 or 1), d.vx)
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

	-- Keeps the items of list that pass, in order.
	local function keep(list, pass)
		local n = 0
		for k = 1, #list do
			if pass(list[k]) then
				n = n + 1
				list[n] = list[k]
			end
		end
		for k = #list, n + 1, -1 do
			list[k] = nil
		end
	end

	-- Moves a particle by a tick. Returns whether it is still there.
	local function fly(q)
		if q.kind == "bubble" then
			q.vy = q.vy - 4 * TICK
		else
			q.vy = q.vy + 100 * TICK
		end
		q.x, q.y, q.life = q.x + q.vx * TICK, q.y + q.vy * TICK, q.life - TICK
		-- The waves stay within 10 units of the water line.
		local surf = abs(q.y - HORIZON) < 10 and surface_y(q.x) or HORIZON
		if q.kind == "bubble" then
			return q.life > 0 and q.y > surf + 1
		end
		return q.life > 0 and not (q.vy > 0 and q.y > surf + 1)
	end

	local function fresh(r)
		return s.time - r.at < 1.5
	end

	local K_PACE = ease(1.5)

	-- active is false in a pause: nobody leaps, everything coasts.
	function world(active)
		-- Strokes and drops the music asked for, in order.
		local cues = s.cues
		for i = 1, #cues do
			if cues[i] == "drop" then
				leap_all()
			else
				stroke(cues[i])
			end
			cues[i] = nil
		end
		-- Everything that passes by goes with how fast the music feels,
		-- without a beat a little slow.
		local feel = 0.8
		if locked() then
			feel = clamp(60 / beat_len() / 124, 0.6, 1.8)
		end
		s.pace = s.pace + (feel - s.pace) * K_PACE
		local pace = s.pace
		-- A break: the music has been quieter than usual for a while.
		local want = (s.low > 0.6 or s.swell < -0.4) and 1 or 0
		s.brk = s.brk + (want - s.brk) * per_tick(want > s.brk and 1.2 or 6)
		local age = s.clock - s.drop_at
		s.punch = age >= 0 and exp(-age / 0.5) or 0
		s.flow = s.flow + TICK * (pace + 0.6 * s.drop - 0.4 * s.brk)
		-- The clock stands in a pause, so rest fades pulse_amp instead.
		local per = s.pulse_p
		s.env = s.pulse_amp * exp(-max(0, s.clock - s.pulse_at) / clamp(0.3 * per, 0.07, 0.13))
		s.drive = clamp((pace - 0.6) / 0.6, 0.15, 1)
		s.kick = min(1.5, max(s.thump, s.env) * PULSE * (0.55 + 0.45 * s.drive))
		-- How much of the motion comes as a push per beat: all on a sure
		-- beat, some on kicks alone, none in silence.
		local sure = 0
		if active and s.quiet < SILENCE_STOP then
			if locked() then
				sure = 1
			elseif s.clock - s.pulse_at < 1.5 then
				sure = 0.6
			end
		end
		s.lock = s.lock + (sure - s.lock) * per_tick(2)
		local share = min(1, PULSE) * (1 - 0.7 * s.brk) * s.lock * s.drive

		local target = CRUISE * pace ^ 1.7 * (1 - 0.65 * s.brk) * (1 + 1.6 * s.drop)
		if s.quiet >= SILENCE_STOP or not active then
			target = CRUISE * 0.2
		end
		s.cam_v = s.cam_v + (target - s.cam_v) * per_tick(3)
		-- The floor comes one line closer on every beat.
		local floor_v = 0.3 * pace * pace
		if locked() then
			floor_v = GRID_STEP / beat_len() * (s.calm and 0.5 or 1)
		end
		floor_v = floor_v * (1 - 0.6 * s.brk)
		local cam_push, grid_push = min(0.3, 0.3 * PULSE * share), min(0.95, 0.75 * PULSE * share)
		if s.pending then
			s.pending = false
			s.cam_owed = s.cam_owed + cam_push * s.cam_v * per
			s.grid_owed = s.grid_owed + grid_push * floor_v * per
		end
		local cam_paid = s.cam_owed * ease(clamp(0.25 * per, 0.06, 0.12))
		local grid_paid = s.grid_owed * ease(clamp(0.18 * per, 0.045, 0.09))
		s.cam_owed, s.grid_owed = s.cam_owed - cam_paid, s.grid_owed - grid_paid
		local moved = (1 - cam_push) * s.cam_v * TICK + cam_paid
		s.cam, s.speed = s.cam + moved, moved / TICK
		s.grid = s.grid + TICK * ((1 - grid_push) * floor_v + 1.4 * s.drop) + grid_paid
		s.vis_v = V_VIS * pace
		s.vis = s.vis + s.vis_v * TICK

		for _, d in ipairs(s.dolphins) do
			if not active and d.mode == "prep" then
				d.mode = "swim"
			end
			move_dolphin(d, active)
		end
		keep(s.parts, fly)
		keep(s.ripples, fresh)
	end
end

-- Music ------------------------------------------------------------------

-- play runs the ticks of one frame of playback, rest one tick of a pause.
local play, rest

do
	-- The tempo is read every TEMPO_EVERY ticks, as a period of LAG_MIN to
	-- LAG_MAX ticks (60 to 185 BPM). Hi-hats count half, or the eighths
	-- pass for the beat.
	local TEMPO_EVERY = 20
	local LAG_MIN, LAG_MAX = 13, 40
	local FLUX_WEIGHT = { 1, 1, 0.5 }
	local PRIOR_WIDTH = 1.0 -- octaves
	-- The bands can't tell a beat from half or double of it, so the period
	-- is folded into FOLD to 2 * FOLD s (85 to 170 BPM), 55 to 110 BPM for
	-- calm music. Music is calm when the top bands hold less than MUFFLED of
	-- the level, lively again above BRIGHT.
	local FOLD, FOLD_CALM = 0.5 / 2 ^ 0.5, 0.55
	local MUFFLED, BRIGHT = 0.045, 0.06
	local FOLD_SLACK = 1.08 -- how far outside the octave the beat may get before it is refolded
	local SALIENT = 1.5 -- best score against the mean, to count as a beat
	local SAME = 0.06 -- periods this close are the same tempo
	local MARGIN, RIVAL_WINS = 1.3, 3 -- a tempo this much better takes over after this many checks
	local SWAY, SWAY_WINS = 1.05, 6 -- and one a bit better if it lasts longer
	local HOLD = 0.35 -- below this share of its usual score the tempo holds
	local CONF_STEP = 0.25
	-- Autocorrelation at half the beat against the beat from which the
	-- music counts as twice as fast as read.
	local FAST_FIT, FAST_FIT_CALM, FIT_STEP = 0.16, 0.6, 0.15
	local PHASES = 16

	-- Above ACCENT BPM every other stroke is weak, or the pod flails.
	local ACCENT, WEAK = 120, 0.55
	local KICK_GAP = 0.9 -- s between strokes on kicks, while there is no tempo
	local LEAST_GAP = 0.33 -- s between strokes on the beat, when it was just re-read
	local IDLE_GAP, IDLE_STRENGTH = 1.7, 0.55 -- strokes to music without a beat
	local BURST, BURST_GAP = 2, 0.42 -- extra strokes of a drop

	local DROP_RATIO, DROP_FLOOR = 1.5, 0.12
	local DROP_GAP = 8.0 -- s between drops
	local DROP_WARMUP = 4.0 -- s of music before a drop counts
	local DROP_RISE, DROP_FADE, DROP_LIFE = 0.15, 2.0, 5
	local SILENCE = 0.02
	local MUTE = 0.3 -- s without hits after a pause, while the bands rise again
	-- A lift is a drop too: the music comes back to LIFT_BACK of its long
	-- average after LIFT_BREAK s below LIFT_LOW of it, or a part is
	-- LIFT_LOUD times as loud. A chorus after a verse, a drop after a break.
	local LIFT_BREAK, LIFT_LOW, LIFT_BACK, LIFT_LOUD = 1.5, 0.6, 0.8, 1.25

	local LEAD = 0.05 -- s a predicted beat comes early, as the bands lag the sound
	local SURE = 0.75 -- confidence from which a predicted beat thumps in full
	local OFF_GRID = 0.35 -- a kick off the beat thumps this much, once the beat is sure
	local HIT_TYPICAL = 0.6 -- strength of a hit as strong as the recent ones
	local HAT_WAIT = 2 -- ticks after a snare without hi-hats

	local BAND_RELAX = 0.08 -- how fast the range of a band closes in, per second
	local BAND_SPAN = 0.12 -- its least width

	local K_LOUD = per_tick(1.5)
	local K_LEVEL_UP, K_LEVEL_DOWN = per_tick(12), per_tick(6)
	local K_FAST, K_SLOW = per_tick(4.0), per_tick(0.15)
	local K_MID, K_LONG = per_tick(0.5), per_tick(0.05)
	local K_THUMP, K_SNAP = per_tick(8), per_tick(11)

	-- Tracks each band within its recent range. Returns the overall level.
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

	-- A beat also repeats at its multiples, so PRIOR prefers periods close
	-- to 0.5 s. Indexed in quarter ticks from LAG_MIN, like scores.
	local PRIOR = {}
	for i = 0, (LAG_MAX - LAG_MIN) * 4 do
		local octaves = math.log((LAG_MIN + i / 4) * TICK / 0.5) / math.log(2)
		PRIOR[i] = exp(-0.5 * (octaves / PRIOR_WIDTH) ^ 2)
	end

	-- Scratch tables of estimate_tempo.
	local raw, wave, acf, scores, phases, kphases = {}, {}, {}, {}, {}, {}
	local ACF_MAX = 4 * LAG_MAX + 3 -- refining at four beats looks 3 ticks further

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

	-- Offset of the top of a peak from its middle sample, -0.5..0.5.
	local function peak_offset(before, top, after)
		local bend = before - 2 * top + after
		if not (bend < 0) then
			return 0
		end
		return max(-0.5, min(0.5, 0.5 * (before - after) / bend))
	end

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

	-- Calm or lively, from the share of the top bands. A change refolds the
	-- beat.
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

	-- How well the current beat still fits: the best score near it, near
	-- half of it and near double.
	local function current_score()
		local best = 0
		for octave = -1, 1 do
			local ticks = s.beat * 2 ^ octave / TICK
			local from = ceil((ticks * (1 - SAME) - LAG_MIN) * 4)
			local to = floor((ticks * (1 + SAME) - LAG_MIN) * 4)
			for i = max(0, from), min((LAG_MAX - LAG_MIN) * 4, to) do
				best = max(best, scores[i])
			end
		end
		return best
	end

	-- period wins against the current beat once it has won `wins` checks in
	-- a row, counted in s[count].
	local function challenge(period, count, wins)
		if abs(period - s.rival) < SAME * s.rival then
			s[count] = s[count] + 1
		else
			s.rival, s[count] = period, 1
		end
		if s[count] >= wins then
			s.beat, s[count] = period, 0
		end
	end

	-- Reads the beat from the rises of all bands, not the kicks alone: a
	-- breakbeat has its kicks off the beat. The beat is the lag at which the
	-- flux repeats, at its multiples too.
	local function estimate_tempo()
		-- cliamp analyzes the audio every other tick, so a rise shows up a
		-- tick early or late. Without smoothing those don't correlate.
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
			s.confidence = max(0, s.confidence - CONF_STEP / 2)
			return
		end
		-- In a break the beat is far weaker than before. What repeats there is
		-- no reason to change the tempo; forget the loud part slowly, or a
		-- quiet track never re-reads.
		if s.beat > 0 and best < HOLD * s.tempo_level then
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
		-- A period at the edge of the octave lands on the other side at the
		-- next check, which would double the strokes. So the current beat
		-- stays unless it left the octave for good.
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
			s.confidence = max(0, s.confidence - CONF_STEP / 2)
			challenge(period, "rival_count", RIVAL_WINS)
		else
			-- Dense music has many periods that fit about as well; don't hop
			-- between them. The 808s of trap repeat every one and a half
			-- beats, so one that keeps fitting better wins all the same.
			s.confidence = min(1, s.confidence + CONF_STEP)
			s.rival_count = 0
			if best > SWAY * current_score() then
				challenge(period, "slow_count", SWAY_WINS)
			else
				s.slow_count = 0
			end
		end

		-- Phase: the part of the beat that collects the most flux. The kicks
		-- have a say: under a loud bass they hardly add to the flux, and the
		-- hats and claps between the beats would win.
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
		local ftop, ktop = 0, 0
		for i = 1, PHASES do
			ftop, ktop = max(ftop, phases[i]), max(ktop, kphases[i])
		end
		if ftop > 0 and ktop > 0 then
			for i = 1, PHASES do
				phases[i] = phases[i] / ftop + kphases[i] / ktop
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

		-- Twice as fast as read, where half the beat is still a beat? Averaged
		-- over a few seconds with some room either way, so it doesn't flip. A
		-- breakbeat at 174 only just shows it; lo-fi has swung hats that do
		-- too, so calm music needs much more.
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

	local function push_off(strength)
		s.stroke_at = s.time
		s.cues[#s.cues + 1] = strength
	end

	-- Thumps and strokes on the beats of the tempo, also where no kick was
	-- found.
	local function predict_beat()
		if not locked() then
			return
		end
		local period = beat_len()
		local beats = (s.clock + LEAD - s.beat_at) / period
		local phase = beats - floor(beats)
		-- The phase also wraps when the tempo was just re-read, so it takes
		-- most of a beat since the last one.
		if phase < s.beat_phase and s.clock - s.predicted_at > 0.6 * period then
			s.predicted_at = s.clock
			-- In fast music the beats in between thump a little less, and the
			-- flukes only beat on the ones read.
			local on_read = not s.fast or floor(beats + 0.5) % 2 == 0
			thump(min(1, s.confidence / SURE) * (on_read and 1 or 0.85))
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

	-- Strokes without a beat: the burst of a drop, and slow ones to music
	-- without drums.
	local function free_strokes()
		local since = s.time - s.stroke_at
		if s.burst > 0 and since >= BURST_GAP then
			s.burst = s.burst - 1
			push_off(1)
		elseif s.confidence < 0.5 and s.quiet < SILENCE_STOP and since >= IDLE_GAP then
			push_off(IDLE_STRENGTH)
		end
	end

	local function on_hit(part, o)
		-- Rated against the recent hits, or every kick looks hard.
		local usual = s.typical[part]
		local strength = HIT_TYPICAL
		if usual > 0 then
			strength = min(1, HIT_TYPICAL * o.over / usual)
			s.typical[part] = usual + (o.over - usual) * 0.2
		else
			s.typical[part] = o.over
		end
		if part == 1 then
			-- While the tempo is unsure the scene moves on the kicks.
			local gap = s.clock - s.kick_at
			if s.confidence < 0.5 and s.clock - s.pulse_at > 0.25 then
				pulse(0.6 + 0.4 * strength, gap < 1 and clamp(gap, 0.3, 0.9) or 0.5)
			end
			s.kick_at = s.clock
			if s.beat > 0 and s.confidence >= SURE then
				local x = (s.clock - s.beat_at) / beat_len()
				if abs(x - floor(x + 0.5)) > 0.2 then
					strength = strength * OFF_GRID
				end
			end
			thump(strength)
			if s.confidence < 0.5 and s.time - s.stroke_at >= KICK_GAP then
				push_off(0.6 + 0.4 * strength)
			end
		elseif part == 2 then
			s.snare_at = s.clock
			s.snap = max(s.snap, strength)
			-- The highs of a snare may rise a tick before its mids. Take that
			-- hi-hat back.
			if s.clock - s.hat_at < (HAT_WAIT + 0.5) * TICK then
				s.hat_count, s.hat_at = s.hat_count - 1, -huge
			end
		else
			s.hat_count, s.hat_at, s.hat_strength = s.hat_count + 1, s.clock, strength
		end
	end

	-- Kick, snare and hi-hat are rises, not levels, so a loud bass line
	-- doesn't hide the kicks.
	local function detect_hits(bands)
		local prev, onsets = s.prev, s.onsets
		local flux = 0
		if s.has_prev then
			local snare = onsets[2]
			for part, o in ipairs(onsets) do
				local rise = 0
				for i = o.from, o.to do
					rise = rise + max(0, bands[i] - prev[i])
				end
				flux = flux + rise * FLUX_WEIGHT[part]
				o.over = rise / max(o.mean + o.k * o.dev, o.floor)
				o.mean = o.mean * 0.92 + rise * 0.08
				o.dev = o.dev * 0.92 + abs(rise - o.mean) * 0.08
				-- A snare is noise from the mids up: highs right after it are
				-- no hi-hat.
				local hit = o.over > 1 and o.since + 1 >= o.gap and (part < 3 or snare.since > HAT_WAIT)
				o.since = hit and 0 or o.since + 1
				if hit and s.mute <= 0 then
					on_hit(part, o)
				end
			end
		end
		s.has_prev = true
		for i = 1, BANDS do
			prev[i] = bands[i]
		end
		s.flux_head = s.flux_head % FLUX_LEN + 1
		s.flux[s.flux_head] = flux
		s.kflux[s.flux_head] = min(3, onsets[1].over)
	end

	-- Drops in the raw energy. On a drop the whole pod leaps.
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
		-- During warm-up the long averages follow as fast as the short one.
		local warm = s.heard < DROP_WARMUP
		s.energy_fast = s.energy_fast + (energy - s.energy_fast) * K_FAST
		s.energy_slow = s.energy_slow + (energy - s.energy_slow) * (warm and K_FAST or K_SLOW)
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
		local jump = (s.energy_fast > DROP_RATIO * s.energy_slow or lift) and s.energy_fast > DROP_FLOOR
		if jump and not warm and s.clock - s.drop_at > DROP_GAP then
			s.drop_at = s.clock
			s.burst = BURST
			s.cues[#s.cues + 1] = "drop"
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

	-- cliamp smooths the bands with a faster attack than release and hands
	-- them over at the end of a frame. These are its two rates.
	local EASE_UP, EASE_DOWN = 34, 10
	local clean, mid = {}, {}

	-- The bands at share `after` of the way through a frame of span s.
	local function between(bands, after, span)
		local up = (1 - exp(-EASE_UP * after * span)) / (1 - exp(-EASE_UP * span))
		local down = (1 - exp(-EASE_DOWN * after * span)) / (1 - exp(-EASE_DOWN * span))
		local from = s.last_bands
		for i = 1, BANDS do
			local change = bands[i] - from[i]
			mid[i] = from[i] + change * (change > 0 and up or down)
		end
		return mid
	end

	local function step(bands)
		s.hush, s.slow = 1, 0
		bands = delay(bands)
		s.loud = s.loud + (track_levels(bands) - s.loud) * K_LOUD
		s.clock, s.time = s.clock + TICK, s.time + TICK
		if not s.playing then
			-- The bands rise out of the pause. That is no drum hit.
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
	-- before it the bands on the way there.
	function play(bands, steps)
		-- A NaN or infinity would spread through the levels into every color,
		-- and NaN fails both comparisons.
		for i = 1, BANDS do
			local b = tonumber(bands[i]) or 0
			clean[i] = b > -huge and b < huge and clamp(b, 0, 4) or 0
		end
		bands = clean
		local last = s.last_bands
		if not s.playing then
			-- Nothing to ease from after a pause, nothing from before it to
			-- play late.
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

	-- In a pause everything slows to a stop within HUSH s, then the picture
	-- stands still: cliamp redraws a paused plugin only every 1.5 s, so
	-- anything still moving would jump.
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

local draw, resize
local lod = 1 -- level of detail: 1 draws everything, higher numbers less

do
	-- Shades from faint to full, as the share of the way from the background
	-- to the color. Level LIT is lightened towards white.
	local SHADES = { 0.3, 0.42, 0.56, 0.72, 0.86, 1, 1 }
	local LIT = 7
	local TINT = 0.55 -- how far the background of a cell goes towards the scene color
	local SCENE = 0 -- kind of a dot that stays out of the dolphins

	-- Thickness of the body above and below the spine, in lengths, from the
	-- tip of the beak (0) to the tail stock.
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
	-- thick by v per side. resize clears it: the stipple samples new v.
	local memo = { {}, {} }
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

	-- Per cell: its dots, the color and level of the brightest, and its
	-- background.
	local dots, inks, levels, backs = {}, {}, {}, {}
	-- The dolphins in each row of dots, with a dot of room on each side:
	-- spans[y] holds x0, x1 and base + rank, the one in front being rank 1.
	-- A row belongs to this frame when span_at[y] is base, so nothing needs
	-- clearing.
	local spans, span_n, span_at = {}, {}, {}
	local span_top, span_foot = 0, -1
	local base = 0
	local cell_x, dot_x, cell_y, dot_y = {}, {}, {}, {}
	local out = {}
	local BLANK = {} -- BLANK[n] is n empty cells

	-- Per frame.
	local w, h, cols, rows -- panel size in dots and in cells
	local surf, island = {}, {} -- in units, per column of dots
	local off = 0 -- units from the top of the scene to the top of the panel
	local shake = 0 -- dots the scene jumps sideways on a drop
	local kick = 0
	local sun_x, sun_y, sun_r = 0, 0, 0
	local P = {} -- the color ramps of this frame

	-- A row of cells in one color keeps it in fill_of, and the cells drawn
	-- over between touched_lo and touched_hi. While the color stays, the
	-- next frame only has to undo those: most of the sky and the sea.
	local fill_of, touched_lo, touched_hi = {}, {}, {}

	local function clear()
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
		memo = { {}, {} }
		for x = 0, w - 1 do
			cell_x[x], dot_x[x] = floor(x / 2), x % 2
		end
		for y = 0, h - 1 do
			cell_y[y], dot_y[y] = floor(y / 4) * cols + 1, y % 4 * 2 + 1
		end
		-- A tall panel shows the whole scene, a flat one zooms in on the water
		-- line. The dolphins stay at least 26 dots long, and the pod fits.
		local tall = clamp((lines - 8) / 24, 0, 1)
		unit = h / (64 + (SCENE_H - 64) * tall)
		unit = max(unit, 26 / LEN)
		local total = 0
		for i = 1, POD do
			total = total + size_of(i)
		end
		unit = max(0.05, min(unit, w / (total * LEN)))
		view_h = h / unit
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

	local function ramp(c)
		local t = {}
		for level = 1, LIT do
			t[level] = ink(c, level)
		end
		return t
	end

	-- The background key for a scene color.
	local function tint(c)
		return mix_key(C.back, c, TINT)
	end

	-- Whether a dolphin in front of kind has the dot at xi, yi. For the
	-- scene, any dolphin does.
	local function taken(xi, yi, kind)
		local sp = spans[yi]
		for j = 1, span_n[yi], 3 do
			if xi >= sp[j] and xi <= sp[j + 1] and (kind == SCENE or sp[j + 2] - base < kind) then
				return true
			end
		end
		return false
	end

	-- Sets the dot at x, y in dots; a cell takes the color of its brightest
	-- dot. kind is SCENE for a dot that stays out of the dolphins, the rank
	-- of a dolphin for one of its own, or nil.
	local function put(x, y, k, level, kind)
		if x >= 0 and x < w and y >= 0 and y < h then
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

	-- A dot of the scene at x, y in units, in ramp r.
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
		if not (n <= 4 * (w + h)) then -- also NaN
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

	-- Sun and islands ------------------------------------------------------

	-- The color of the sun in the row at y units, or nil in a gap between
	-- its bands, which slide down with the floor.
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

	-- Islands on the horizon. They move with a tenth of the camera.
	local function islands(fn)
		local n = clamp(floor(scene_w / 120), 3, 8)
		local span = scene_w + 260
		for k = 1, n do
			local wide, high = 34 + 40 * hash(k, 70), 4 + 6 * hash(k, 71)
			local x = ((k - 1) * span / n + hash(k, 72) * 60 - s.cam * 0.1) % span - 130
			fn(x, wide, high, k)
		end
	end

	-- How high island k stands at x, 0..1: a hill, a lower shoulder on one
	-- side and a flat beach around both.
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

	-- Dolphins -------------------------------------------------------------

	-- The joints of a dolphin on the panel. The stroke of the flukes turns
	-- the joints a little, so the body keeps its length. ang[k] points from
	-- joint k towards the head.
	local jx, jy, ang = {}, {}, {}
	local BEND, MID = 0.7, floor(NODES / 2) + 1
	local sx, sy = {}, {}

	local function joints(d)
		local seg = LEN * d.size / (NODES - 1)
		local k = walk(d, seg, NODES, jx, jy)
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
		jx[1] = jx[1] - (s.vis + d.ahead)
		-- At the top of a high leap the path turns tighter than a body bends,
		-- and the head would fold over. So the turn of each part against the
		-- middle is scaled down to at most BEND either way, and it tips over
		-- about its middle like a leaping dolphin. A somersault keeps the curl.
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

	-- A point at share v along the body, off lengths from the spine towards
	-- the back and back lengths towards the tail.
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

	-- Marks the dots under the outline and one around it, so the scene and
	-- the dolphins further back stay out.
	local function claim(n, rank, d)
		local top, foot = huge, -huge
		for i = 1, n do
			top, foot = min(top, py[i]), max(foot, py[i])
		end
		if not (top == top and foot == foot) then
			return
		end
		local mark = base + rank
		-- The glow behind it, stronger for the one in front.
		local tint_air, tint_sea = mix(C.dolphin, C.belly, 0.25), mix(C.dolphin, C.sea, 0.4)
		glow_air[rank] = mix(C.back, tint_air, 0.7)
		glow_sea[rank] = mix(C.back, tint_sea, 0.7)
		glow_share[rank] = 0.25 + 0.2 * d.size
		-- Every other row is scanned and the next takes the same span: a dot
		-- off at most, and the mask has a dot of room.
		for y = max(0, floor(top) - 1), min(h - 1, floor(foot) + 1), 2 do
			-- The body lies between the first and second crossing of the
			-- outline, the third and fourth, and so on, so the notch of the
			-- flukes stays free.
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
				for yy = y, min(h - 1, y + 1) do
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

	-- The outline runs along the back with the dorsal fin, round the flukes
	-- and back along the belly.
	local UPPER = {}
	for _, row in ipairs(PROFILE) do
		if row[1] <= 0.42 or row[1] >= 0.58 then
			UPPER[#UPPER + 1] = row[1]
		end
	end

	local function outline(d)
		local L = LEN * d.size
		local n = 0
		local function at(v, o, back)
			n = n + 1
			ox[n], oy[n] = body_at(v, L, o, back)
		end
		for _, v in ipairs(UPPER) do
			at(v, thick(v, 2))
			if v == 0.42 then
				-- The dorsal fin, swept back, with a hollow trailing edge.
				at(0.63, thick(0.63, 2) + 0.11)
				at(0.6, thick(0.6, 2) + 0.045)
				at(0.58, thick(0.58, 2))
			end
		end
		local upper = n
		-- The flukes a bit from the side: the upper lobe larger, with a notch.
		at(1, 0.08, 0.06)
		at(1, 0, 0.015)
		at(1, -0.05, 0.06)
		for i = #PROFILE, 1, -1 do
			local v = PROFILE[i][1]
			at(v, -thick(v, 3))
		end
		for i = 1, n do
			px[i], py[i] = ox[i] * unit, (oy[i] - off) * unit
		end
		return n, upper
	end

	-- Draws d after its body was claimed. rank keeps the ones in front on top.
	local function draw_dolphin(d, rank)
		local L = LEN * d.size
		joints(d)
		local n, upper = outline(d)
		-- The one in front is brighter, the far ones paler.
		local lift = floor(1.5 * kick + 0.5) + (d.size >= 1.4 and 1 or d.size < 0.8 and -1 or 0)
		local hat = s.clock - s.hat_at < 0.12
		local wobble = s.time * 4

		-- Above the water bright and warm, under it cooler and a little wavy.
		local function edge(x0, y0, x1, y1, bright)
			local mx = (x0 + x1) / 2
			if (y0 + y1) / 2 < surf_at(mx) then
				line(x0, y0, x1, y1, P.body, bright + 2 + lift, 1, rank)
			else
				local wy = 0.5 * sin(wobble + mx * 0.4)
				line(x0, y0 + wy, x1, y1 + wy, P.under, bright + 1 + lift, 1, rank)
			end
		end

		-- The afterimage of the back while it moves fast.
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

		-- Stipple that moves with the body: dense on the belly, sparse on the
		-- back, and as many dots for any size.
		if lod < 4 then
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
						line(x, y, x, y, P.belly, y < surf_at(x) and 3 or 2, 1, rank)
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

		-- An eye, as a dot left out, once the head has room for it.
		if L * unit > 60 then
			local ex2, ey2 = body_at(0.1, L, 0.012)
			local x, y = floor(ex2 * unit), floor((ey2 - off) * unit)
			if x >= 0 and x < w and y >= 0 and y < h then
				local c, bit = cell_y[y] + cell_x[x], dot_y[y] + dot_x[x]
				if HAS[dots[c] * 8 + bit] then
					dots[c] = dots[c] - DOT[bit]
				end
			end
		end

		for i = 1, upper do
			d.ghost_x[i], d.ghost_y[i] = ox[i], oy[i]
		end
		d.ghost_n = upper
	end

	-- Background ----------------------------------------------------------

	-- Fills a row of cells with key k, starting after cell first.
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
			local u = clamp(y / HORIZON, 0, 1)
			local v = clamp((y - HORIZON) / (sea_floor - HORIZON), 0, 1)
			local sky = mix(mix(C.sky, C.horizon, u ^ 1.6), C.drop, 0.3 * s.drop * u * u)
			local sea = mix(mix(C.sea, C.deep, v ^ 0.6), C.drop, 0.18 * s.drop * (1 - v))
			if y > grid_top then
				-- The floor glows in the color of the grid towards the front.
				sea = mix(sea, C.grid, (0.2 + 0.22 * kick) * ((y - grid_top) / (sea_floor - grid_top)) ^ 1.5)
			end
			local sky_k, sea_k = tint(sky), tint(sea)
			local top, bottom = y - half, y + half
			-- The sun tints only cells wholly inside it and not in a gap
			-- between its bands. Its dots draw the edge.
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
					local from, to = max(0, ceil(sun_l)), min(cols - 1, floor(sun_r2))
					touch(row, from, to)
					for col = from, to do
						backs[first + col + 1] = sun_k
					end
				end
			else
				local shade = mix(sky, C.back, 0.45)
				local shadow_k = tint(shade)
				local steps, rims = {}, {}
				fill_of[row] = nil
				for col = 0, cols - 1 do
					c = c + 1
					local x = col * 2 + 1
					local sf, it = surf[x], island[x]
					local k
					if top >= sf then
						k = sea_k
					elseif bottom <= sf then
						if top >= it then
							k = shadow_k
						elseif bottom > it then
							-- The top of an island runs through the cell: as much
							-- shade as lies below it.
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
						-- The water line runs through the cell: as much sea as
						-- lies below it, above it sky or the foot of an island.
						local q = floor((bottom - sf) / (bottom - top) * 8 + 0.5)
						local up = sky
						if it <= top then
							up, q = shade, q + 9
						end
						k = steps[q]
						if not k then
							k = tint(mix(up, sea, q % 9 / 8))
							steps[q] = k
						end
					end
					backs[c] = k
				end
			end
		end
	end

	-- A glow behind each dolphin, in each cell as strong as the share of the
	-- cell it covers, so its edge is soft. Most cells share a background,
	-- so the mixed colors are kept per frame.
	local runs, edges, glow_keys = {}, {}, {}
	local glow_frame = -1

	local function draw_glow()
		if glow_frame ~= base then
			glow_keys, glow_frame = {}, base
		end
		-- No dolphin on the panel: the bounds are still infinite.
		if span_top > span_foot then
			return
		end
		for r = max(0, floor(span_top / 4)), min(rows - 1, floor(span_foot / 4)) do
			-- Dots inside per cell: a run of whole cells per row of dots,
			-- added up as differences, and the cells at the ends one by one.
			local lo, hi = cols, -1
			for y = r * 4, min(h - 1, r * 4 + 3) do
				if span_at[y] == base then
					local sp = spans[y]
					for j = 1, span_n[y], 3 do
						local a, b = sp[j] + 1, sp[j + 1] - 1
						local first, last = floor(a / 2), floor(b / 2)
						local whole_l, whole_r = ceil(a / 2), floor((b + 1) / 2) - 1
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
			-- The glow is that of the one in front in the middle of the cells.
			local mid = min(h - 1, r * 4 + 1)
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
					-- + 0.5: no integer key, see escapes.
					local id = ((backs[c] * 9 + min(8, n)) * 2 + (air and 1 or 0)) * 8 + rank + 0.5
					local k = glow_keys[id]
					if not k then
						local g = air and glow_air[rank] or glow_sea[rank]
						k = mix_key({ channels(backs[c]) }, g, glow_share[rank] * min(1, n / 8))
						glow_keys[id] = k
					end
					backs[c] = k
				end
			end
		end
	end

	-- Sky ----------------------------------------------------------------

	local row_l, row_r, row_y, row_k, row_d = {}, {}, {}, {}, {} -- the sun in the four rows of a cell
	local busy_l, busy_r = 0, 0 -- where dolphins are in those rows, in dots
	local done, done_mark = {}, 0 -- cells of the sun set whole, by row of cells

	-- The busiest part of a frame, but the picture is built around it, so
	-- it stays at every level of detail. Cells wholly in the disc get all
	-- eight dots at once, dots one by one go only along its edge, its gaps,
	-- the water and the dolphins.
	local function draw_sun()
		local level = min(LIT, 5 + floor(kick + 1.5 * s.drop + 0.5))
		local crater = sun_style == "moon"
		local r0 = max(0, floor((sun_y - sun_r - off) * unit / 4))
		local r1 = min(floor((h - 1) / 4), floor((sun_y + sun_r - off) * unit / 4))
		for r = r0, r1 do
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
			done_mark = done_mark + 1
			if whole and first then
				for col = max(0, ceil(inner_l / 2)), min(cols - 1, floor((inner_r + 1) / 2) - 1) do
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
								if crater and NOISE[(floor(x / unit / 3) * 7 + floor(yu / 3) * 131) % 4096 + 1] < 0.18 then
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

	local function palm(cx, wide, high, k, n, sway)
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
			if k % 3 ~= 0 and lod < 4 then
				for n = 1, wide > 58 and 2 or 1 do
					palm(cx, wide, high, k, n, sway)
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

	-- Water ----------------------------------------------------------------

	-- The floor is a neon grid in perspective. Depth z runs from 1 at the
	-- bottom of the panel to FAR at the top of the floor. The lines along
	-- the depth belong to the world, so their near ends pass quickly; the
	-- lines across come closer and bend with the spectrum.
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
			local last = ceil((s.cam + (scene_w - cx + 10) * FAR / SPREAD) / gap)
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
		-- Far back the lines across would run into each other.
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
		-- The reflection of the sun is an equalizer: one broken line per band,
		-- as long as the band is loud.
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
			-- Streaks close to the camera, longer the faster it goes.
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
		-- Glitter under the sun, lit up by a hi-hat.
		for g = 1, lod >= 3 and 45 or 90 do
			local x = sun_x + (hash(g, 20) - 0.5) * sun_r * 3.4
			if x >= 0 and x < scene_w and hash(g + floor(s.time * 8) * 0.71 + s.hat_count * 7, 22) < 0.22 + 0.5 * hat then
				local y = surf_at(x) - 1 - hash(g, 21) * 2.5
				if hash(g, 23 + s.hat_count % 5) < hat * 0.8 then
					sdot(x, y, P.hot, LIT)
				else
					sdot(x, y, P.sun, 3 + 2 * s.drop)
				end
			end
		end
		-- A drop throws up dozens of ripples at once; the newest dozen will do.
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
				local x0, y0 = cx + cos(a0) * rad, HORIZON + sin(a0) * ry
				line(x0, y0, cx + cos(a1) * rad, HORIZON + sin(a1) * ry, P.foam, lv, 1, SCENE)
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

	-- Output ---------------------------------------------------------------

	-- Turns the cells into lines of colored Braille and clears them for the
	-- next frame. The frame is joined in chunks: gopher-lua runs out of
	-- registry on one concat of a full screen.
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
		P.sun, P.hot = ramp(C.sun), ramp(C.hot)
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
		P.eq = P.eq or {}
		for i = 1, BANDS do
			P.eq[i] = ramp(mix(mix(C.sun, C.sun2, (i - 1) / (BANDS - 1)), C.drop, drop))
		end
	end

	-- encode clears the cells for the next frame. A draw that was cut off
	-- didn't get there, so then fresh clears them here.
	function draw(fresh)
		if fresh then
			clear()
		end
		base = base + 8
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

		-- The waves flatten a little next to a dolphin at the surface, so its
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

		-- The dolphins claim their dots first, the large one in front first,
		-- so the scene and the ones behind stay out of them.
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
			claim(outline(d), rank, d)
		end
		draw_ground()
		draw_glow()
		draw_sky()
		draw_water()
		for rank, d in ipairs(order) do
			draw_dolphin(d, rank)
		end
		draw_parts()
		return encode()
	end
end

-- Plugin -----------------------------------------------------------------

local FRAME = 0.05 -- s between two frames, when the clock is no help
local MAX_GAP = 0.25 -- a longer wait is a pause, not a slow frame
local MAX_STEPS = 4
-- A paused cliamp renders every 200 ms, later every 1.5 s.
local PAUSE_GAP, PAUSE_STEPS = 0.25, 10
local DRAW_GAP = 0.04 -- cliamp shows 20 frames a second

-- cliamp gives render 50 ms and keeps the old frame if it takes longer.
-- Two draws in a row slower than SLOW drop a level of detail, leaving room
-- for a busy moment and for cliamp. A level comes back only after a second
-- of draws far below that, or the picture would flicker between two.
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

	local now = os.clock() -- wall time in gopher-lua
	shown_at = now
	local state = cliamp.player.state()
	if rows ~= text_rows or cols ~= text_cols then
		resize(rows, cols)
		text, text_rows, text_cols = nil, rows, cols
	end
	if state == "stopped" then
		s.playing, last_at = false, nil
	elseif state == "paused" or frame ~= last_frame then
		-- cliamp also renders between its ticks, on a key press for example.
		-- The bands are only new with a new frame number, which a pause holds.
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
	if not text or dirty and now - drawn_at >= DRAW_GAP then
		-- Still drawing: cliamp cut the last draw off.
		local cut = drawing
		if cut then
			lod = min(MAX_LOD, lod + 1)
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
