// Package test runs dolphin.lua in gopher-lua, the Lua VM of cliamp,
// against fakes of the plugin and cliamp tables.
package test

import (
	"cmp"
	"context"
	"image"
	"image/color"
	"math"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// source is the plugin under test. DOLPHIN_SRC points a run at another
// copy of it, to compare two versions.
var source = cmp.Or(os.Getenv("DOLPHIN_SRC"), "../dolphin.lua")

const (
	tick   = 0.05 // seconds per cliamp tick
	groove = 124.0
)

// peek is appended to the plugin source so the tests can read its locals.
// Names the plugin doesn't have read as nil, so each falls back to a value
// that keeps the suite running.
const peek = `
function __pod() return #s.dolphins end
function __dolphin(i)
	local d = s.dolphins[i]
	local mode = ({ swim = 1, prep = 2, rise = 3, air = 4, dive = 5 })[d.mode] or 0
	return d.x or 0 / 0, d.y or 0 / 0, d.vx or 0, d.vy or 0, d.h or 0, mode, d.flip and 1 or 0, d.size or 1
end
function __scene()
	local top = view_top or 0
	return scene_w or 0, sea_floor or 0, top, view_h or (sea_floor or 0) - top, unit or 0, HORIZON or 0
end
function __music() return s.beat or 0, s.confidence or 0, s.kick_at or 0, s.snare_at or 0, s.hat_count or 0 end
function __drop() return s.drop_at or 0, s.drop or 0 end
function __camera() return s.cam or 0, s.cam_v or 0, s.clock or 0, s.time or 0 end
function __lod() return lod or 0 end
function __pace() return s.pace or 1, s.fast and 1 or 0 end
function __beat() return s.grid or 0, s.speed or 0, s.pulse_at or 0, s.env or 0 end
`

// plugin is read once, so all tests of a run see the same version of the
// file, also while it is being edited.
var plugin = sync.OnceValues(func() ([]byte, error) { return os.ReadFile(source) })

// host is a fake cliamp: a sandboxed VM with the plugin loaded.
type host struct {
	t      testing.TB
	L      *lua.LState
	meta   *lua.LTable // argument of plugin.register
	plugin *lua.LTable // and what it returned
	clock  float64     // os.clock, in seconds
	cost   float64     // added to the clock by each call of os.clock, to make a render slow
	status string      // cliamp.player.state
	frame  int

	keys     map[string]*lua.LFunction // p:bind callbacks by key
	about    map[string]string         // and their descriptions
	commands map[string]*lua.LFunction // p:command handlers by name
	store    map[string]lua.LValue     // cliamp.store; survives a restart
	said     []string                  // cliamp.message calls
	warned   []string                  // cliamp.log.warn calls
}

// load starts the plugin with an empty store. config is its section of
// config.toml.
func load(t testing.TB, config map[string]string) *host {
	t.Helper()
	return start(t, config, map[string]lua.LValue{}, nil)
}

// start loads the plugin the way cliamp does on startup. store is what
// earlier runs left behind, taken are the keys cliamp reserves for itself.
func start(t testing.TB, config map[string]string, store map[string]lua.LValue, taken []string) *host {
	t.Helper()
	src, err := plugin()
	if err != nil {
		t.Fatal(err)
	}
	h := &host{
		t: t, L: lua.NewState(), status: "playing", store: store,
		keys: map[string]*lua.LFunction{}, about: map[string]string{}, commands: map[string]*lua.LFunction{},
	}
	t.Cleanup(h.L.Close)
	L := h.L

	// The same sandbox as luaplugin/sandbox.go in cliamp.
	for _, name := range []string{"dofile", "loadfile", "load", "loadstring", "require", "module", "package", "debug", "io"} {
		L.SetGlobal(name, lua.LNil)
	}
	L.SetGlobal("print", L.NewFunction(func(*lua.LState) int { return 0 }))
	system := L.GetGlobal("os").(*lua.LTable)
	for _, name := range []string{"execute", "remove", "rename", "exit", "setlocale", "tmpname"} {
		system.RawSetString(name, lua.LNil)
	}
	system.RawSetString("clock", L.NewFunction(func(L *lua.LState) int {
		h.clock += h.cost
		L.Push(lua.LNumber(h.clock))
		return 1
	}))

	player := L.NewTable()
	player.RawSetString("state", L.NewFunction(func(L *lua.LState) int {
		L.Push(lua.LString(h.status))
		return 1
	}))
	kept := L.NewTable()
	kept.RawSetString("get", L.NewFunction(func(L *lua.LState) int {
		if v, ok := h.store[L.CheckString(1)]; ok {
			L.Push(v)
		} else {
			L.Push(lua.LNil)
		}
		return 1
	}))
	kept.RawSetString("set", L.NewFunction(func(L *lua.LState) int {
		h.store[L.CheckString(1)] = L.Get(2)
		return 0
	}))
	kept.RawSetString("clear", L.NewFunction(func(*lua.LState) int {
		clear(h.store)
		return 0
	}))
	logs := L.NewTable()
	logs.RawSetString("warn", L.NewFunction(func(L *lua.LState) int {
		h.warned = append(h.warned, L.CheckString(1))
		return 0
	}))
	cliamp := L.NewTable()
	cliamp.RawSetString("player", player)
	cliamp.RawSetString("store", kept)
	cliamp.RawSetString("log", logs)
	cliamp.RawSetString("message", L.NewFunction(func(L *lua.LState) int {
		h.said = append(h.said, L.CheckString(1))
		return 0
	}))
	L.SetGlobal("cliamp", cliamp)

	register := L.NewTable()
	register.RawSetString("register", L.NewFunction(func(L *lua.LState) int {
		h.meta = L.CheckTable(1)
		h.plugin = L.NewTable()
		h.plugin.RawSetString("config", L.NewFunction(func(L *lua.LState) int {
			if value, ok := config[L.CheckString(2)]; ok {
				L.Push(lua.LString(value))
			} else {
				L.Push(lua.LNil)
			}
			return 1
		}))
		// p:bind(key, description, fn). Like cliamp it lowercases the key and
		// refuses reserved ones.
		h.plugin.RawSetString("bind", L.NewFunction(func(L *lua.LState) int {
			key := strings.ToLower(strings.TrimSpace(L.CheckString(2)))
			if slices.Contains(taken, key) {
				L.Push(lua.LFalse)
				L.Push(lua.LString("key reserved by cliamp: " + key))
				return 2
			}
			h.keys[key], h.about[key] = L.CheckFunction(4), L.CheckString(3)
			L.Push(lua.LTrue)
			return 1
		}))
		h.plugin.RawSetString("command", L.NewFunction(func(L *lua.LState) int {
			h.commands[L.CheckString(2)] = L.CheckFunction(3)
			return 0
		}))
		L.Push(h.plugin)
		return 1
	}))
	L.SetGlobal("plugin", register)

	if err := L.DoString(string(src) + peek); err != nil {
		t.Fatalf("load: %v", err)
	}
	if h.plugin == nil {
		t.Fatal("plugin.register was not called")
	}
	return h
}

// draw calls render under a deadline, like cliamp does.
func (h *host) draw(bands [10]float64, rows, cols int) string {
	h.t.Helper()
	L := h.L
	levels := L.NewTable()
	for i, b := range bands {
		levels.RawSetInt(i+1, lua.LNumber(b))
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	L.SetContext(ctx)
	defer L.RemoveContext()
	call := lua.P{Fn: h.plugin.RawGetString("render"), NRet: 1, Protect: true}
	if err := L.CallByParam(call, h.plugin, levels, lua.LNumber(h.frame), lua.LNumber(rows), lua.LNumber(cols)); err != nil {
		h.t.Fatalf("render: %v", err)
	}
	out, ok := L.Get(-1).(lua.LString)
	L.Pop(1)
	if !ok {
		h.t.Fatal("render did not return a string")
	}
	return string(out)
}

// tick advances the clock by dt and renders. Like in cliamp, the frame number
// goes up unless playback is paused.
func (h *host) tick(bands [10]float64, rows, cols int, dt float64) string {
	h.t.Helper()
	h.clock += dt
	if h.status != "paused" {
		h.frame++
	}
	return h.draw(bands, rows, cols)
}

// press triggers a key the plugin bound.
func (h *host) press(key string) {
	h.t.Helper()
	fn, ok := h.keys[key]
	if !ok {
		h.t.Fatalf("key %q is not bound; bound: %v", key, h.about)
	}
	if err := h.L.CallByParam(lua.P{Fn: fn, Protect: true}, lua.LString(key)); err != nil {
		h.t.Fatalf("key %q: %v", key, err)
	}
}

// call runs a command of the plugin, like `cliamp plugins call`.
func (h *host) call(name string, args ...string) string {
	h.t.Helper()
	fn, ok := h.commands[name]
	if !ok {
		h.t.Fatalf("no command %q", name)
	}
	list := h.L.NewTable()
	for _, arg := range args {
		list.Append(lua.LString(arg))
	}
	if err := h.L.CallByParam(lua.P{Fn: fn, NRet: 1, Protect: true}, list); err != nil {
		h.t.Fatalf("command %q: %v", name, err)
	}
	out := h.L.Get(-1)
	h.L.Pop(1)
	if out == lua.LNil {
		return ""
	}
	return out.String()
}

// restart calls init, as cliamp does when the visualizer is selected again.
func (h *host) restart(rows, cols int) {
	h.t.Helper()
	call := lua.P{Fn: h.plugin.RawGetString("init"), Protect: true}
	if err := h.L.CallByParam(call, h.plugin, lua.LNumber(rows), lua.LNumber(cols)); err != nil {
		h.t.Fatalf("init: %v", err)
	}
}

// leave calls destroy, as cliamp does when it switches to another visualizer.
func (h *host) leave() {
	h.t.Helper()
	call := lua.P{Fn: h.plugin.RawGetString("destroy"), Protect: true}
	if err := h.L.CallByParam(call, h.plugin); err != nil {
		h.t.Fatalf("destroy: %v", err)
	}
}

// numbers calls a Lua global that returns n numbers.
func (h *host) numbers(name string, n int, args ...lua.LValue) []float64 {
	h.t.Helper()
	L := h.L
	if err := L.CallByParam(lua.P{Fn: L.GetGlobal(name), NRet: n, Protect: true}, args...); err != nil {
		h.t.Fatal(err)
	}
	values := make([]float64, n)
	for i := range values {
		v, ok := L.Get(i - n).(lua.LNumber)
		if !ok {
			h.t.Fatalf("%s returned %s at %d, want a number", name, L.Get(i-n).Type(), i+1)
		}
		values[i] = float64(v)
	}
	L.Pop(n)
	return values
}

// dolphin is what the tests read of one of the pod.
type dolphin struct {
	x, y   float64 // head, in units from the left edge and the top of the scene
	vx, vy float64
	h      float64 // heading, 0 = facing right
	mode   string
	flip   bool
	size   float64 // 1 is the usual length; the one in front is larger
}

var modes = []string{"?", "swim", "prep", "rise", "air", "dive"}

func (h *host) pod() []dolphin {
	h.t.Helper()
	n := int(h.numbers("__pod", 1)[0])
	pod := make([]dolphin, n)
	for i := range pod {
		v := h.numbers("__dolphin", 8, lua.LNumber(i+1))
		pod[i] = dolphin{v[0], v[1], v[2], v[3], v[4], modes[int(v[5])], v[6] != 0, v[7]}
	}
	return pod
}

// scene is the layout of the panel, in units.
type scene struct {
	w, floor float64 // the panel shows x 0..w and y top..floor
	top, h   float64
	unit     float64 // dots per unit
	horizon  float64
}

func (h *host) scene() scene {
	h.t.Helper()
	v := h.numbers("__scene", 6)
	return scene{v[0], v[1], v[2], v[3], v[4], v[5]}
}

// hearing is what the plugin made of the music so far.
type hearing struct{ beat, confidence, kickAt, snareAt, hats float64 }

func (h *host) hearing() hearing {
	h.t.Helper()
	v := h.numbers("__music", 5)
	return hearing{v[0], v[1], v[2], v[3], v[4]}
}

// dropAt is the time of the last drop on the clock of the plugin, and how
// far into it the pod is, 0..1.
func (h *host) dropAt() (at, drop float64) {
	h.t.Helper()
	v := h.numbers("__drop", 2)
	return v[0], v[1]
}

// music fakes the bands of a track at time sec: a kick on every beat, a snare
// on every other one, hats on the off-eighths. gain scales all of it.
func music(bpm, sec, gain float64) [10]float64 {
	beat := 60 / bpm
	since := func(period, offset float64) float64 { return math.Mod(sec-offset+100*period, period) }
	kick := math.Exp(-since(beat, 0) / 0.08)
	snare := math.Exp(-since(2*beat, beat) / 0.06)
	hat := math.Exp(-since(beat/2, beat/4) / 0.03)
	swing := 0.85 + 0.15*math.Sin(sec*0.3)
	tilt := 0.5 + 0.5*math.Sin(sec*0.11)
	var bands [10]float64
	for i := range bands {
		switch {
		case i < 3:
			bands[i] = 0.3 + 0.55*kick
		case i < 6:
			bands[i] = 0.25 + 0.5*snare
		default:
			bands[i] = 0.15 + 0.2*tilt + 0.45*hat
		}
		bands[i] = min(1, bands[i]*swing*gain)
	}
	return bands
}

// part of a track: secs of music at gain. Gain 0 is silence.
type part struct{ secs, gain float64 }

// song turns parts into the bands of each cliamp tick, at the groove tempo.
func song(parts ...part) [][10]float64 {
	var out [][10]float64
	sec := 0.0
	for _, p := range parts {
		for end := sec + p.secs; sec < end-1e-9; sec += tick {
			out = append(out, music(groove, sec, p.gain))
		}
	}
	return out
}

// The track most tests play: a groove, a quiet break, then the drop at 28 s.
const dropSec = 28.0

func withDrop(after float64) [][10]float64 {
	return song(part{20, 1}, part{8, 0.3}, part{after, 1})
}

var colors = regexp.MustCompile(`\x1b\[[0-9;]*m`)

// checkFrame fails unless out is rows lines of cols Braille cells with nothing
// but color codes in between.
func checkFrame(t testing.TB, out string, rows, cols int) {
	t.Helper()
	lines := strings.Split(colors.ReplaceAllString(out, ""), "\n")
	if len(lines) != rows {
		t.Fatalf("%d lines, want %d", len(lines), rows)
	}
	for _, line := range lines {
		cells := []rune(line)
		if len(cells) != cols {
			t.Fatalf("line has %d cells, want %d", len(cells), cols)
		}
		for _, cell := range cells {
			if cell < 0x2800 || cell > 0x28FF {
				t.Fatalf("%q in the frame, want only Braille", cell)
			}
		}
	}
}

// cell is one character of a frame as a terminal shows it.
type cell struct {
	dots   uint8
	fg, bg color.RGBA
}

// palette is the 16 terminal colors used for the pictures: Tokyo Night.
var palette = [16]color.RGBA{
	{0x15, 0x16, 0x1e, 255}, {0xf7, 0x76, 0x8e, 255}, {0x9e, 0xce, 0x6a, 255}, {0xe0, 0xaf, 0x68, 255},
	{0x7a, 0xa2, 0xf7, 255}, {0xbb, 0x9a, 0xf7, 255}, {0x7d, 0xcf, 0xff, 255}, {0xa9, 0xb1, 0xd6, 255},
	{0x41, 0x48, 0x68, 255}, {0xff, 0x89, 0x9d, 255}, {0xb9, 0xf2, 0x7c, 255}, {0xff, 0x9e, 0x64, 255},
	{0x8d, 0xb0, 0xff, 255}, {0xc7, 0xa9, 0xff, 255}, {0xa4, 0xda, 0xff, 255}, {0xc0, 0xca, 0xf5, 255},
}

// parse reads a frame the way a terminal would. Faint is drawn halfway to the
// background.
func parse(out string, rows, cols int, ground color.RGBA) [][]cell {
	grid := make([][]cell, rows)
	for i := range grid {
		grid[i] = make([]cell, cols)
	}
	text := color.RGBA{0xc0, 0xca, 0xf5, 255}
	fg, bg, faint := text, ground, false
	x, y := 0, 0
	for len(out) > 0 {
		if strings.HasPrefix(out, "\x1b[") {
			end := strings.IndexByte(out, 'm')
			var args []int
			for _, field := range strings.Split(out[2:end], ";") {
				n, _ := strconv.Atoi(field)
				args = append(args, n)
			}
			out = out[end+1:]
			for i := 0; i < len(args); i++ {
				switch n := args[i]; {
				case n == 0:
					fg, bg, faint = text, ground, false
				case n == 1, n == 22:
					faint = false
				case n == 2:
					faint = true
				case n == 49:
					bg = ground
				case n >= 30 && n <= 37:
					fg = palette[n-30]
				case n >= 90 && n <= 97:
					fg = palette[n-82]
				case (n == 38 || n == 48) && args[i+1] == 2:
					c := color.RGBA{uint8(args[i+2]), uint8(args[i+3]), uint8(args[i+4]), 255}
					if n == 38 {
						fg = c
					} else {
						bg = c
					}
					i += 4
				case n == 38 || n == 48:
					i += 2 // 256-color index: not in the palette, ignored
				}
			}
			continue
		}
		if out[0] == '\n' {
			x, y, out = 0, y+1, out[1:]
			continue
		}
		r := []rune(out[:3])[0]
		out = out[3:]
		ink := fg
		if faint {
			half := func(a, b uint8) uint8 { return uint8((int(a) + int(b)) / 2) }
			ink = color.RGBA{half(fg.R, bg.R), half(fg.G, bg.G), half(fg.B, bg.B), 255}
		}
		if y < rows && x < cols {
			grid[y][x] = cell{uint8(r - 0x2800), ink, bg}
		}
		x++
	}
	return grid
}

// picture renders a frame with 4 pixels per Braille dot.
func picture(out string, rows, cols int, ground color.RGBA) image.Image {
	const px = 4
	img := image.NewRGBA(image.Rect(0, 0, cols*2*px, rows*4*px))
	for y, line := range parse(out, rows, cols, ground) {
		for x, c := range line {
			for i := range 8 * px * px {
				img.Set(x*2*px+i%(2*px), y*4*px+i/(2*px), c.bg)
			}
			// Braille bit of each dot, row by row.
			for k, bit := range []uint8{1, 8, 2, 16, 4, 32, 64, 128} {
				if c.dots&bit != 0 {
					for i := range (px - 1) * (px - 1) {
						img.Set((x*2+k%2)*px+i%(px-1), (y*4+k/2)*px+i/(px-1), c.fg)
					}
				}
			}
		}
	}
	return img
}

func rgb(t testing.TB, hex string) color.RGBA {
	t.Helper()
	n, err := strconv.ParseUint(strings.TrimPrefix(hex, "#"), 16, 32)
	if err != nil {
		t.Fatal(err)
	}
	return color.RGBA{uint8(n >> 16), uint8(n >> 8), uint8(n), 255}
}

func finite(v ...float64) bool {
	for _, x := range v {
		if math.IsNaN(x) || math.IsInf(x, 0) {
			return false
		}
	}
	return true
}

func TestRegisters(t *testing.T) {
	t.Parallel()
	h := load(t, nil)
	for key, want := range map[string]string{"name": "Dolphin", "type": "visualizer"} {
		if got := h.meta.RawGetString(key).String(); got != want {
			t.Errorf("%s = %q, want %q", key, got, want)
		}
	}
	// keymap is for the theme key. Nothing else should be requested.
	var permissions []string
	if list, ok := h.meta.RawGetString("permissions").(*lua.LTable); ok {
		list.ForEach(func(_, v lua.LValue) { permissions = append(permissions, v.String()) })
	}
	if !slices.Equal(permissions, []string{"keymap"}) {
		t.Errorf("permissions = %v, want only keymap", permissions)
	}
	for _, name := range []string{"render", "init", "destroy"} {
		if _, ok := h.plugin.RawGetString(name).(*lua.LFunction); !ok {
			t.Errorf("plugin has no %s function", name)
		}
	}
}
