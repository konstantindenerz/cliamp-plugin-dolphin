package test

import (
	"slices"
	"strings"
	"testing"

	lua "github.com/yuin/gopher-lua"
)

// colorKeys are the colors of a theme, each of which the config can set.
var colorKeys = []string{"sky", "horizon", "sun", "sun2", "sea", "deep", "dolphin", "belly", "foam", "hot", "drop", "back", "grid"}

// themeList mirrors THEMES in the plugin, in the order the theme key cycles
// through. style is the sun, which only the theme sets; colors follow
// colorKeys.
var themeList = []struct {
	name, title, style string
	colors             [13]string
}{
	{"sunset", "Sunset", "stripes", [13]string{"1e0b45", "ff7a59", "ffd36b", "ff4f8b", "3b1f73", "060c24", "9fb6dd", "eef3ff", "c9f6ff", "ffffff", "62f7ff", "0a0612", "ff4fd8"}},
	{"night", "Night", "moon", [13]string{"040a1f", "1f3f78", "eef3ff", "b9c8ff", "0f2852", "020611", "8aa6d4", "dfe9ff", "bfe6ff", "ffffff", "b38cff", "02040a", "4f8bff"}},
	{"lagoon", "Lagoon", "plain", [13]string{"1468b8", "a6ecff", "fff6c2", "ffc95c", "1bb3c4", "032c40", "2f5a78", "e2f8ff", "ffffff", "ffffff", "ff5fa8", "001018", "ffffff"}},
	{"tokyonight", "Tokyo Night", "stripes", [13]string{"16161e", "bb9af7", "e0af68", "f7768e", "24283b", "0f0f17", "7dcfff", "c0caf5", "c0caf5", "ffffff", "9ece6a", "1a1b26", "bb9af7"}},
	{"catppuccin", "Catppuccin", "stripes", [13]string{"181825", "cba6f7", "f9e2af", "f38ba8", "313244", "11111b", "89dceb", "cdd6f4", "cdd6f4", "ffffff", "a6e3a1", "1e1e2e", "f5c2e7"}},
	{"gruvbox", "Gruvbox", "stripes", [13]string{"1d2021", "d65d0e", "fabd2f", "fb4934", "3c3836", "1d2021", "83a598", "ebdbb2", "ebdbb2", "fbf1c7", "b8bb26", "282828", "fe8019"}},
	{"kode", "Kode", "stripes", [13]string{"140c2c", "9375ee", "deee75", "ee75d2", "1d6b5a", "02120e", "8fd8c0", "f0fff9", "c8f5e6", "ffffff", "deee75", "000000", "9375ee"}},
}

// warmUp plays three seconds of music.
func warmUp(h *host) {
	h.t.Helper()
	for i := range 60 {
		h.tick(music(groove, float64(i)*tick, 1), 12, 60, tick)
	}
}

// nextFrame returns the frame of the tick after warmUp.
func nextFrame(h *host) string {
	h.t.Helper()
	return h.tick(music(groove, 3, 1), 12, 60, tick)
}

// frame returns the frame after three seconds of music with a config.
func frame(t *testing.T, config map[string]string) string {
	t.Helper()
	h := load(t, config)
	warmUp(h)
	return nextFrame(h)
}

// A theme looks exactly like its colors set one by one, and is found under
// every spelling of its name.
func TestThemes(t *testing.T) {
	t.Parallel()
	plain := frame(t, nil)
	for _, th := range themeList {
		t.Run(th.name, func(t *testing.T) {
			t.Parallel()
			colors := map[string]string{}
			for i, k := range colorKeys {
				colors[k] = "#" + th.colors[i]
			}
			got := frame(t, map[string]string{"theme": th.name})
			// The colors alone keep the sun of the default theme.
			if alone := frame(t, colors); (alone == got) != (th.style == themeList[0].style) {
				t.Errorf("theme %q with the sun %s: same as its colors: %v", th.name, th.style, alone == got)
			}
			colors["theme"] = th.name
			if frame(t, colors) != got {
				t.Errorf("theme %q does not match its colors", th.name)
			}
			if th.name != themeList[0].name && got == plain {
				t.Errorf("theme %q looks like the default", th.name)
			}
			if !strings.Contains(got, "\x1b[48;2;") {
				t.Error("no background colors")
			}
			checkFrame(t, got, 12, 60)
		})
	}

	tokyo := frame(t, map[string]string{"theme": "tokyonight"})
	for _, name := range []string{"Tokyo Night", "tokyo-night", "TOKYO_NIGHT", " tokyo night  # the blue one", "tokyonight-storm"} {
		if frame(t, map[string]string{"theme": name}) != tokyo {
			t.Errorf("theme %q should be tokyonight", name)
		}
	}
	if frame(t, map[string]string{"theme": "sunset"}) != plain {
		t.Error("the default theme should be sunset")
	}
	for _, name := range []string{"no such theme", "", "#58c6a2", "tokyo", "7\x1b[2J"} {
		if frame(t, map[string]string{"theme": name}) != plain {
			t.Errorf("theme %q should fall back to the default", name)
		}
	}

	// A color in the config overrides the one of the theme.
	if frame(t, map[string]string{"theme": "tokyonight", "sea": "#102030"}) == tokyo {
		t.Error("sea in the config does not override the theme")
	}
	// The # of a hex color may be left out.
	if frame(t, map[string]string{"sea": "102030"}) != frame(t, map[string]string{"sea": "#102030"}) {
		t.Error(`sea = "102030" is not the color #102030`)
	}

	// An unknown name is logged, an empty one is not.
	if h := load(t, map[string]string{"theme": "No Such Theme"}); len(h.warned) != 1 || !strings.Contains(h.warned[0], "nosuchtheme") {
		t.Errorf("warnings for an unknown theme: %q", h.warned)
	}
	if h := load(t, nil); len(h.warned) != 0 {
		t.Errorf("warnings without a config: %q", h.warned)
	}
}

func TestConfig(t *testing.T) {
	t.Parallel()
	plain := frame(t, nil)
	for _, tc := range []struct {
		name   string
		config map[string]string
		pod    int  // dolphins
		same   bool // looks like the defaults
	}{
		{"defaults", nil, 3, true},
		{"comment after the value", map[string]string{"sky": "#102030  # dark", "pulse": "2 # double"}, 3, false},
		{"junk", map[string]string{"sky": "abc", "sea": "#12", "deep": "-5", "hot": "", "back": "7", "delay_ms": "x",
			"pulse": "loud", "pod": "many", "theme_key": "%%"}, 3, true},
		{"too big", map[string]string{"delay_ms": "99999999999", "pulse": "50"}, 3, false},
		{"too small", map[string]string{"pulse": "0"}, 3, false},
		{"escape codes", map[string]string{"sky": "#ffffff\x1b[2J", "sea": "7\x1b]0;x\x07", "theme": "7\x1b]0;x\x07"}, 3, false},
		{"the old pod key is ignored", map[string]string{"pod": "1"}, 3, true},
		{"the old hud key is ignored", map[string]string{"hud": "on"}, 3, true},
		{"no pulse", map[string]string{"pulse": "0"}, 3, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			h := load(t, tc.config)
			warmUp(h)
			out := nextFrame(h)
			if n := len(h.pod()); n != tc.pod {
				t.Errorf("%d dolphins, want %d", n, tc.pod)
			}
			if (out == plain) != tc.same {
				t.Errorf("looks like the defaults: %v, want %v", out == plain, tc.same)
			}
			if strings.Contains(out, "\x1b]") || strings.Contains(out, "\x1b[2J") {
				t.Error("an escape code from the config made it into the frame")
			}
			checkFrame(t, out, 12, 60)
		})
	}

	// delay_ms holds the bands back, so a kick is heard that much later.
	firstKick := func(config map[string]string) float64 {
		h := load(t, config)
		for i := range 200 {
			h.tick(music(groove, float64(i)*tick, 1), 12, 60, tick)
			if h.hearing().kickAt > 0 {
				return h.clock
			}
		}
		t.Fatal("no kick")
		return 0
	}
	if now, late := firstKick(nil), firstKick(map[string]string{"delay_ms": "200"}); late-now < 0.15 || late-now > 0.25 {
		t.Errorf("first kick at %.2f s, with delay_ms = 200 at %.2f s", now, late)
	}
}

// The theme key cycles through the themes, and the pick survives a restart.
// Between the key and the config, whichever changed last wins.
func TestThemeKey(t *testing.T) {
	t.Parallel()
	// after returns the frame after three seconds of music and some presses.
	after := func(h *host, presses int) string {
		t.Helper()
		warmUp(h)
		for range presses {
			h.press("ctrl+t")
		}
		return nextFrame(h)
	}
	for presses := range len(themeList) + 2 {
		want := themeList[presses%len(themeList)]
		h := load(t, nil)
		if got := after(h, presses); got != after(load(t, map[string]string{"theme": want.name}), 0) {
			t.Errorf("%d presses should give the theme %s", presses, want.name)
		}
		if presses > 0 {
			if said := h.said[len(h.said)-1]; said != "Dolphin: "+want.title {
				t.Errorf("status message after %d presses: %q", presses, said)
			}
		}
	}
	if about := load(t, nil).about["ctrl+t"]; about != "Next theme" {
		t.Errorf("key description: %q", about)
	}

	// The new theme shows right away, also while stopped.
	h := load(t, nil)
	h.status = "stopped"
	before := h.tick([10]float64{}, 12, 60, tick)
	h.press("ctrl+t")
	if h.tick([10]float64{}, 12, 60, tick) == before {
		t.Error("a press does not show while stopped")
	}

	// Other visualizers bind the same key. While the dolphins aren't on
	// screen, a press leaves their theme alone.
	h = load(t, nil)
	h.tick(music(groove, 0, 1), 12, 60, tick)
	h.clock += 5
	h.press("ctrl+t")
	if len(h.said) > 0 {
		t.Errorf("a press switched the theme while the dolphins were not on screen: %q", h.said)
	}
	// Right after switching to another visualizer, too.
	h = load(t, nil)
	h.tick(music(groove, 0, 1), 12, 60, tick)
	h.leave()
	h.press("ctrl+t")
	if len(h.said) > 0 {
		t.Errorf("a press right after leaving the dolphins switched their theme: %q", h.said)
	}
	// Back on screen, the key works again.
	h.restart(12, 60)
	h.tick(music(groove, 0, 1), 12, 60, tick)
	h.press("ctrl+t")
	if len(h.said) != 1 {
		t.Errorf("after coming back, a press gave %q", h.said)
	}

	// The pick survives a restart.
	store := map[string]lua.LValue{}
	h = start(t, nil, store, nil)
	h.tick(music(groove, 0, 1), 12, 60, tick)
	h.press("ctrl+t")
	h.press("ctrl+t")
	if store["theme"] == nil || store["config"] == nil {
		t.Errorf("the store holds %v", store)
	}
	twoOn := after(load(t, map[string]string{"theme": themeList[2].name}), 0)
	if after(start(t, nil, store, nil), 0) != twoOn {
		t.Error("the picked theme is gone after a restart")
	}
	// A config change after that wins, and a press after that wins again.
	gruvbox := map[string]string{"theme": "gruvbox"}
	if after(start(t, gruvbox, store, nil), 0) != after(load(t, gruvbox), 0) {
		t.Error("the picked theme hides a later config change")
	}
	h = start(t, gruvbox, store, nil)
	h.tick(music(groove, 0, 1), 12, 60, tick)
	h.press("ctrl+t")
	kode := after(load(t, map[string]string{"theme": "kode"}), 0) // the one after gruvbox
	if after(start(t, gruvbox, store, nil), 0) != kode {
		t.Error("a pick made after a config change is gone after a restart")
	}
	// A pick that lost against the config stays gone, also when the config
	// goes back to the theme it had when the pick was made.
	store = map[string]lua.LValue{}
	h = start(t, gruvbox, store, nil)
	h.tick(music(groove, 0, 1), 12, 60, tick)
	h.press("ctrl+t")
	start(t, map[string]string{"theme": "catppuccin"}, store, nil)
	if after(start(t, gruvbox, store, nil), 0) != after(load(t, gruvbox), 0) {
		t.Error("an old pick came back when the config was set back")
	}
	// Junk in the store gives the default theme.
	for _, junk := range []lua.LValue{lua.LString("no such theme"), lua.LNumber(7), lua.LTrue} {
		odd := map[string]lua.LValue{"theme": junk, "config": lua.LString("")}
		if after(start(t, nil, odd, nil), 0) != after(load(t, nil), 0) {
			t.Errorf("%v in the store should give the default theme", junk)
		}
	}

	// theme_key sets another key, or none. A key reserved by cliamp stays unbound.
	for _, tc := range []struct {
		key, bound string
		taken      []string
	}{
		{"ctrl+n", "ctrl+n", nil},
		{" Ctrl+N  # next", "ctrl+n", nil},
		{"off", "", nil},
		{"", "", nil},
		{"ctrl+t", "", []string{"ctrl+t"}},
	} {
		h := start(t, map[string]string{"theme_key": tc.key}, map[string]lua.LValue{}, tc.taken)
		var bound []string
		for key := range h.keys {
			bound = append(bound, key)
		}
		if tc.bound == "" && len(bound) > 0 || tc.bound != "" && !slices.Equal(bound, []string{tc.bound}) {
			t.Errorf("theme_key %q binds %v, want %q", tc.key, bound, tc.bound)
		}
		checkFrame(t, h.tick(music(groove, 0, 1), 12, 60, tick), 12, 60)
	}
}

// `cliamp plugins call Dolphin theme [name]` sets a theme or lists them.
func TestThemeCommand(t *testing.T) {
	t.Parallel()
	h, want := load(t, nil), load(t, map[string]string{"theme": "tokyonight"})
	warmUp(h)
	warmUp(want)
	// The shell hands over the words of the name one by one.
	if out := h.call("theme", "Tokyo", "Night"); out != "Tokyo Night" {
		t.Errorf("the command returned %q", out)
	}
	if nextFrame(h) != nextFrame(want) {
		t.Error("the command did not set the theme")
	}
	if said := h.said; len(said) != 1 || said[0] != "Dolphin: Tokyo Night" {
		t.Errorf("status messages: %q", said)
	}
	list := h.call("theme")
	if !strings.Contains(list, "* Tokyo Night") || !strings.Contains(list, "  Sunset") {
		t.Errorf("the command listed\n%s", list)
	}
	if lines := strings.Split(list, "\n"); len(lines) != len(themeList) {
		t.Errorf("the command listed %d themes, want %d", len(lines), len(themeList))
	}
	if h.call("theme", "no such theme") != list {
		t.Error("an unknown name should list the themes")
	}
}
