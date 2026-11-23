package test

import (
	"flag"
	"fmt"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

// This writes pictures to look at, instead of checking anything.
var shots = flag.String("shots", "", "write PNGs of a few frames to this directory")

// shoot writes a frame as name.png into the -shots directory.
func shoot(t *testing.T, h *host, name, out string, rows, cols int) {
	t.Helper()
	file, err := os.Create(filepath.Join(*shots, name+".png"))
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if err := png.Encode(file, picture(out, rows, cols, rgb(t, themeList[0].colors[11]))); err != nil {
		t.Fatal(err)
	}
	pod := h.pod()
	at, drop := h.dropAt()
	t.Logf("%s: drop at %.2f (%.2f), %+v", name, at, drop, pod)
}

// With -shots=dir this writes PNGs of a few frames, to check the picture
// without cliamp: in the groove, in the break and right after the drop, at
// a few sizes, and the frames after the panel grows.
func TestShots(t *testing.T) {
	t.Parallel()
	if *shots == "" {
		t.Skip("no -shots directory")
	}
	if err := os.MkdirAll(*shots, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, size := range []struct{ rows, cols int }{{8, 200}, {20, 120}, {34, 110}, {90, 300}} {
		h := load(t, nil)
		last, _ := h.dropAt()
		dropped := -1.0 // s of the track when the drop came
		for i, b := range withDrop(4) {
			sec := float64(i) * tick
			out := h.tick(b, size.rows, size.cols, tick)
			name := ""
			switch {
			case i == int(12/tick):
				name = "groove"
			case i == int((20+4)/tick):
				name = "break"
			case dropped >= 0 && i == int((dropped+0.8)/tick+0.5):
				name = "drop"
			}
			if at, _ := h.dropAt(); at != last {
				last = at
				if sec >= dropSec && dropped < 0 {
					dropped = sec
				}
			}
			if name != "" {
				shoot(t, h, fmt.Sprintf("%dx%d-%s", size.rows, size.cols, name), out, size.rows, size.cols)
			}
		}
		if dropped < 0 {
			t.Errorf("%dx%d: no drop", size.rows, size.cols)
		}
	}

	// The panel grows from a strip to the full screen in the groove.
	h := load(t, nil)
	bands := withDrop(4)
	for i := range int(12 / tick) {
		h.tick(bands[i], 8, 200, tick)
	}
	for k := range 6 {
		out := h.tick(bands[int(12/tick)+k], 90, 300, tick)
		shoot(t, h, fmt.Sprintf("resize-8x200-90x300-%d", k), out, 90, 300)
	}
}
