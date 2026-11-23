package test

import (
	"fmt"
	"image/color"
	"math"
	"slices"
	"testing"
	"time"
)

func TestFitsPanel(t *testing.T) {
	t.Parallel()
	for _, size := range []struct{ rows, cols int }{
		{1, 1}, {4, 20}, {8, 200}, {10, 80}, {20, 120}, {34, 110}, {50, 200}, {90, 300},
	} {
		t.Run(fmt.Sprintf("%dx%d", size.rows, size.cols), func(t *testing.T) {
			t.Parallel()
			h := load(t, nil)
			for i := range 100 {
				checkFrame(t, h.tick(music(groove, float64(i)*tick, 1), size.rows, size.cols, tick), size.rows, size.cols)
			}
		})
	}
}

// Bands that are not numbers cliamp should ever send don't break the picture
// or the pod.
func TestOddBands(t *testing.T) {
	t.Parallel()
	nan, inf := math.NaN(), math.Inf(1)
	odd := [][10]float64{
		{nan, 1, 0.5, nan},
		{inf, -inf, 0.2, inf, -inf},
		{1e300, 1e300, 1e300, 1e300, 1e300, 1e300, 1e300, 1e300, 1e300, 1e300},
		{-3, -1e300, -0.5, 7, 0.2},
		{nan, nan, nan, nan, nan, nan, nan, nan, nan, nan},
	}
	h := load(t, nil)
	for i := range 600 {
		bands := music(groove, float64(i)*tick, 1)
		// Single odd frames in the music, and a long run of them.
		if i%10 == 5 || i >= 300 && i < 340 {
			bands = odd[i/10%len(odd)]
		}
		checkFrame(t, h.tick(bands, 20, 80, tick), 20, 80)
		for k, d := range h.pod() {
			if !finite(d.x, d.y) {
				t.Fatalf("tick %d: dolphin %d at %v, %v", i, k+1, d.x, d.y)
			}
		}
	}
}

func TestPauseAndStop(t *testing.T) {
	t.Parallel()
	h := load(t, nil)
	play := func(secs float64) {
		for i := 0; float64(i)*tick < secs; i++ {
			h.tick(music(groove, h.clock, 1), 12, 60, tick)
		}
	}
	// moved is how far the heads of the pod went since the last call.
	last := h.pod()
	moved := func() float64 {
		now, sum := h.pod(), 0.0
		for k := range now {
			sum += math.Hypot(now[k].x-last[k].x, now[k].y-last[k].y)
		}
		last = now
		return sum
	}
	play(6)

	// In a pause nobody leaps. The pod slows down to a stop within about a
	// second, getting slower from frame to frame, then the picture stands
	// still. cliamp holds the frame number and renders every 50 ms while
	// the bands fall, then every 200 ms, later every 1.5 s.
	h.status = "paused"
	dropBefore, _ := h.dropAt()
	moved()
	var moves []float64
	for range 24 {
		h.tick([10]float64{}, 12, 60, tick)
		moves = append(moves, moved())
	}
	if moves[0] == 0 || moves[len(moves)-1] != 0 || moves[14] >= moves[2] {
		t.Errorf("moves in the first 1.2 s of a pause: %.3f", moves)
	}
	for _, every := range []float64{0.2, 1.5} {
		still := h.tick([10]float64{}, 12, 60, every)
		for range 5 {
			if h.tick([10]float64{}, 12, 60, every) != still {
				t.Fatalf("the picture moves in a pause with frames every %.1f s", every)
			}
		}
	}
	if now, _ := h.dropAt(); now != dropBefore {
		t.Error("a drop in the pause")
	}

	// Playing again, it moves again.
	h.status = "playing"
	paused := h.tick(music(groove, h.clock, 1), 12, 60, tick)
	if h.tick(music(groove, h.clock, 1), 12, 60, tick) == paused {
		t.Error("the picture stands still after the pause")
	}

	// A stop holds the picture.
	play(3)
	h.status = "stopped"
	still := h.tick([10]float64{}, 12, 60, tick)
	for range 20 {
		if h.tick([10]float64{}, 12, 60, tick) != still {
			t.Fatal("the frame changes while stopped")
		}
	}
	for k, d := range h.pod() {
		if !finite(d.x, d.y) {
			t.Fatalf("dolphin %d at %v, %v after the stop", k+1, d.x, d.y)
		}
	}
}

// When the panel changes size, the pod is on it again within 0.2 s and
// stays there.
func TestResizeKeepsPod(t *testing.T) {
	t.Parallel()
	h := load(t, nil)
	// Each size from its second of the track on; the last one is hit by
	// the drop.
	sizes := []struct {
		from       float64
		rows, cols int
	}{{0, 8, 200}, {8, 50, 200}, {16, 90, 300}, {24, 10, 80}, {dropSec + 0.5, 34, 110}}
	bands := withDrop(12)
	k := 0
	for i, b := range bands {
		sec := float64(i) * tick
		if k+1 < len(sizes) && sec >= sizes[k+1].from {
			k++
		}
		size := sizes[k]
		h.tick(b, size.rows, size.cols, tick)
		if sec < size.from+0.2-1e-9 {
			continue
		}
		w := h.scene().w
		for n, d := range h.pod() {
			if !(d.x >= 0 && d.x <= w) {
				t.Fatalf("%.2f s after the switch to %dx%d: dolphin %d at x %.1f, the panel is 0..%.1f",
					sec-size.from, size.rows, size.cols, n+1, d.x, w)
			}
		}
	}
}

// The pod swims forward: only a leap may turn a dolphin around, never
// swimming.
func TestNeverBackwards(t *testing.T) {
	t.Parallel()
	h := load(t, nil)
	bad := 0
	for i, b := range song(part{20, 1}, part{8, 0.3}, part{3, 0}, part{12, 1}) {
		h.tick(b, 34, 110, tick)
		for n, d := range h.pod() {
			if d.mode == "swim" && math.Cos(d.h) <= 0 {
				if bad++; bad <= 5 {
					t.Errorf("%.2f s: dolphin %d swims with heading %.2f rad", float64(i)*tick, n+1, d.h)
				}
			}
		}
	}
	if bad > 5 {
		t.Errorf("%d frames of a dolphin swimming backwards in all", bad)
	}
}

// From frame to frame a head moves a little and turns a little, also on a
// drop. A somersault turns fast on purpose and is left out.
func TestSmooth(t *testing.T) {
	t.Parallel()
	const rows, cols = 34, 110
	h := load(t, nil)
	var last []dolphin
	most, turn := 0.0, 0.0
	bad := 0
	for i, b := range song(part{20, 1}, part{8, 0.3}, part{3, 0}, part{12, 1}) {
		before := h.scene()
		h.tick(b, rows, cols, tick)
		now := h.pod()
		// The first frame at a size may move the pod onto the panel.
		if h.scene() != before {
			last = now
			continue
		}
		for n, d := range now {
			if n >= len(last) || d.flip || last[n].flip {
				continue
			}
			step := math.Hypot(d.x-last[n].x, d.y-last[n].y)
			bend := math.Abs(math.Atan2(math.Sin(d.h-last[n].h), math.Cos(d.h-last[n].h)))
			most, turn = max(most, step), max(turn, bend)
			// A larger dolphin is nearer, so it may cover more units.
			if step > 4*max(1, d.size) || bend > 0.35 {
				if bad++; bad <= 5 {
					t.Errorf("%.2f s: dolphin %d (%s) moved %.2f units and turned %.2f rad in a frame",
						float64(i)*tick, n+1, d.mode, step, bend)
				}
			}
		}
		last = now
	}
	t.Logf("most a head moved in a frame: %.2f units, turned: %.2f rad", most, turn)
	if bad > 5 {
		t.Errorf("%d jumps in all", bad)
	}
}

// On a drop the whole pod leaps within 4 s, and one of them turns a
// somersault: not the big one in front, which is too long for a loop. No
// head leaves the panel at the top.
func TestDropLeapsAll(t *testing.T) {
	t.Parallel()
	h := load(t, nil)
	bands := withDrop(10)
	type watch struct {
		sec  float64
		air  []bool
		flip bool
	}
	var drops []*watch
	last, _ := h.dropAt()
	biggest := 0.0
	for _, d := range h.pod() {
		biggest = math.Max(biggest, d.size)
	}
	high := math.Inf(1) // highest head on the panel, from its top
	for i, b := range bands {
		sec := float64(i) * tick
		h.tick(b, 34, 110, tick)
		pod := h.pod()
		top := h.scene().top
		for n, d := range pod {
			high = math.Min(high, d.y-top)
			if d.flip && d.size >= biggest {
				t.Fatalf("%.2f s: the big dolphin %d turns a somersault", sec, n+1)
			}
		}
		if at, _ := h.dropAt(); at != last {
			last = at
			if sec+4 <= float64(len(bands))*tick {
				drops = append(drops, &watch{sec: sec, air: make([]bool, len(pod))})
			}
		}
		for _, w := range drops {
			if sec > w.sec+4 {
				continue
			}
			for n, d := range pod {
				w.air[n] = w.air[n] || d.mode == "air"
				w.flip = w.flip || d.flip
			}
		}
	}
	found := false
	for _, w := range drops {
		t.Logf("drop at %.2f s: in the air %v, somersault %v", w.sec, w.air, w.flip)
		found = found || w.sec >= dropSec && w.sec <= dropSec+2
		for n, up := range w.air {
			if !up {
				t.Errorf("drop at %.2f s: dolphin %d did not leap within 4 s", w.sec, n+1)
			}
		}
		if !w.flip {
			t.Errorf("drop at %.2f s: no somersault", w.sec)
		}
	}
	if !found {
		t.Errorf("no drop within 2 s of the one at %.0f s", dropSec)
	}
	if high < 0 {
		t.Errorf("a head went %.1f units over the top of the panel", -high)
	}
}

// How fast the scene moves goes with how fast the music is, also where the
// beat is read at half speed: drum and bass at 174 BPM comes out as 87.
func TestPace(t *testing.T) {
	t.Parallel()
	camera := func(bands func(i int) [10]float64) (speed float64, fast bool) {
		h := load(t, nil)
		n := 0
		for i := range int(40 / tick) {
			h.tick(bands(i), 34, 110, tick)
			if i >= int(15/tick) {
				speed += h.numbers("__camera", 4)[1]
				n++
			}
		}
		return speed / float64(n), h.numbers("__pace", 2)[1] == 1
	}
	recorded := func(name string) (float64, bool) {
		r := readBands(t, name)
		return camera(func(i int) [10]float64 { return r.bands[i%len(r.bands)] })
	}
	house, _ := recorded("house")
	dnb, fast := recorded("dnb")
	lofi, _ := recorded("lofi")
	rock, _ := recorded("rock")
	t.Logf("camera: house %.1f, dnb %.1f (twice as fast as read: %v), rock %.1f, lofi %.1f", house, dnb, fast, rock, lofi)
	if !fast || dnb < 1.3*house {
		t.Errorf("drum and bass moves at %.1f, house at %.1f", dnb, house)
	}
	if lofi >= rock || rock >= house {
		t.Errorf("lo-fi %.1f, rock %.1f, house %.1f: slower music should move slower", lofi, rock, house)
	}
	slow, _ := camera(func(i int) [10]float64 { return music(groove, float64(i)*tick, 1) })
	quick, _ := camera(func(i int) [10]float64 { return music(174, float64(i)*tick, 1) })
	t.Logf("camera: %.0f BPM %.1f, 174 BPM %.1f", groove, slow, quick)
	if quick < 1.3*slow {
		t.Errorf("174 BPM moves at %.1f, %.0f BPM at %.1f", quick, groove, slow)
	}
}

// The pod stays above the display at the bottom of the panel.
func TestAboveHud(t *testing.T) {
	t.Parallel()
	for _, size := range []struct{ rows, cols int }{{10, 80}, {34, 110}} {
		t.Run(fmt.Sprintf("%dx%d", size.rows, size.cols), func(t *testing.T) {
			t.Parallel()
			h := load(t, nil)
			bands := song(part{20, 1}, part{8, 0.3}, part{12, 1}, part{3, 0}, part{20, 1}, part{8, 0.3}, part{12, 1})
			deepest, bad := math.Inf(-1), 0
			for i := 0; i < 3*len(bands); i++ {
				h.tick(bands[i%len(bands)], size.rows, size.cols, tick)
				floor := h.scene().floor
				for n, d := range h.pod() {
					deepest = max(deepest, d.y-floor)
					if d.y > floor+2 {
						if bad++; bad <= 5 {
							t.Errorf("%.2f s: dolphin %d at y %.1f, the display starts at %.1f",
								float64(i)*tick, n+1, d.y, floor)
						}
					}
				}
			}
			t.Logf("deepest head %.1f units from the display", deepest)
			if bad > 5 {
				t.Errorf("%d times in the display in all", bad)
			}
		})
	}
}

// cliamp gives render 50 ms. A full-screen frame should stay well below that,
// also on a big screen.
func BenchmarkFullScreen(b *testing.B) {
	for _, size := range []struct{ cols, rows int }{{110, 34}, {300, 90}} {
		b.Run(fmt.Sprintf("%dx%d", size.cols, size.rows), func(b *testing.B) {
			h := load(b, nil)
			for i := range 200 {
				h.tick(music(groove, float64(i)*tick, 1), size.rows, size.cols, tick)
			}
			b.ResetTimer()
			for i := range b.N {
				h.tick(music(groove, float64(200+i)*tick, 1), size.rows, size.cols, tick)
			}
		})
	}
}

// The mean frame at 300x90, over a drop with all its spray, stays inside
// 30 ms of the 50 ms cliamp gives render, at the full level of detail. On a
// slower machine the plugin drops details by itself. Not parallel, so the
// other tests don't eat its time.
func TestBudget(t *testing.T) {
	if testing.Short() {
		t.Skip("timing, skipped with -short")
	}
	const rows, cols, frames = 90, 300, 200
	h := load(t, nil)
	bands := withDrop(12)
	// The groove at a small size is cheap; the big screen starts 1.5 s
	// before the drop.
	from := int((dropSec - 1.5) / tick)
	for i := range from - 20 {
		h.tick(bands[i], 12, 60, tick)
	}
	for i := from - 20; i < from; i++ {
		h.tick(bands[i], rows, cols, tick)
	}
	var spent time.Duration
	for i := from; i < from+frames; i++ {
		began := time.Now()
		h.tick(bands[i], rows, cols, tick)
		spent += time.Since(began)
	}
	mean := spent / frames
	t.Logf("%v per frame at %dx%d", mean, cols, rows)
	if mean > 30*time.Millisecond {
		t.Errorf("%v per frame at %dx%d, want at most 30ms", mean, cols, rows)
	}
}

// A break slows the pod down but doesn't darken the picture: the sky and
// the sea keep their light.
func TestNoDarkening(t *testing.T) {
	t.Parallel()
	const rows, cols = 34, 110
	h := load(t, nil)
	bright := func(out string) float64 {
		sum := 0.0
		for _, line := range parse(out, rows, cols, color.RGBA{0, 0, 0, 255}) {
			for _, c := range line {
				sum += float64(c.bg.R) + float64(c.bg.G) + float64(c.bg.B)
			}
		}
		return sum / (rows * cols)
	}
	var groovy, broken float64
	frames := song(part{20, 1}, part{10, 0.3})
	for i, b := range frames {
		out := h.tick(b, rows, cols, tick)
		switch i {
		case int(19 / tick):
			groovy = bright(out)
		case len(frames) - 1:
			broken = bright(out)
		}
	}
	if broken < 0.95*groovy {
		t.Errorf("the break is darker: %.1f against %.1f in the groove", broken, groovy)
	}
}

// The largest dolphin is in front: it swims deeper than the small ones,
// which swim close under the surface far away.
func TestDepth(t *testing.T) {
	t.Parallel()
	h := load(t, nil)
	var deep, shallow float64
	frames := song(part{12, 1})
	for _, b := range frames {
		h.tick(b, 34, 110, tick)
		pod := h.pod()
		big, small := pod[0], pod[0]
		for _, d := range pod {
			if d.size > big.size {
				big = d
			}
			if d.size < small.size {
				small = d
			}
		}
		if big.mode == "swim" && small.mode == "swim" {
			deep += big.y
			shallow += small.y
		}
	}
	if !(deep > shallow) {
		t.Errorf("the large dolphin swims at %.0f, the small one at %.0f: the large one should be deeper", deep, shallow)
	}
}

// The scene moves on the beat: the floor comes one line closer on each one,
// most of it right away, and the camera gets a small shove on each one. In silence
// the beats stop.
func TestBeatLock(t *testing.T) {
	t.Parallel()
	const step = 6.0 / 9 // depth between two lines across the floor
	h := load(t, nil)
	beat := func() (grid, speed, at float64) {
		v := h.numbers("__beat", 4)
		return v[0], v[1], v[2]
	}
	sec := 0.0
	for ; sec < 15; sec += tick {
		h.tick(music(160, sec, 1), 34, 110, tick)
	}
	var grids, speeds, ats []float64
	for ; sec < 25; sec += tick {
		h.tick(music(160, sec, 1), 34, 110, tick)
		g, v, at := beat()
		grids, speeds, ats = append(grids, g), append(speeds, v), append(ats, at)
	}
	var steps, quick []float64
	last := -1
	for i := 1; i+2 < len(ats); i++ {
		if ats[i] == ats[i-1] {
			continue
		}
		if last >= 0 {
			steps = append(steps, grids[i-1]-grids[last-1])
		}
		quick = append(quick, (grids[i+1]-grids[i-1])/step)
		last = i
	}
	if len(steps) < 20 {
		t.Fatalf("%d beats in 10 s at 160 BPM", len(steps)+1)
	}
	slices.Sort(steps)
	slices.Sort(quick)
	lo, hi := slices.Min(speeds), slices.Max(speeds)
	t.Logf("%d beats; floor per beat %.3f..%.3f (median %.3f, want %.3f); within 2 frames %.0f%%; camera %.1f..%.1f",
		len(steps)+1, steps[0], steps[len(steps)-1], steps[len(steps)/2], step, 100*quick[len(quick)/2], lo, hi)
	if m := steps[len(steps)/2]; math.Abs(m-step) > 0.1*step {
		t.Errorf("the floor moves %.3f per beat, want %.3f", m, step)
	}
	if quick[len(quick)/2] < 0.5 {
		t.Errorf("only %.0f%% of a step within 2 frames of the beat", 100*quick[len(quick)/2])
	}
	if hi < 2*lo {
		t.Errorf("camera between %.1f and %.1f: no shove on the beat", lo, hi)
	}

	_, _, at := beat()
	for quiet := 0.0; quiet < 3; quiet += tick {
		h.tick([10]float64{}, 34, 110, tick)
		_, _, now := beat()
		if now != at && quiet >= 1 {
			t.Errorf("a beat %.2f s into silence", quiet)
			break
		}
		at = now
	}
}

// Drum and bass is read at half its tempo, but the scene moves on every beat
// of it.
func TestBeatsOfFastMusic(t *testing.T) {
	t.Parallel()
	r := readBands(t, "dnb")
	h := load(t, nil)
	n, last := 0, 0.0
	for i := range int(40 / tick) {
		h.tick(r.bands[i%len(r.bands)], 34, 110, tick)
		at := h.numbers("__beat", 4)[2]
		if i >= int(20/tick) && at != last {
			n++
		}
		last = at
	}
	rate := float64(n) / 20 * 60
	t.Logf("%d beats in 20 s: %.0f BPM, the track has %g", n, rate, r.bpm)
	if math.Abs(rate-r.bpm) > 0.1*r.bpm {
		t.Errorf("beats at %.0f BPM, want %g", rate, r.bpm)
	}
}
