package test

import (
	"bufio"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
)

// recording is a track from testdata/bands: the bands cliamp produced for
// each tick, and the times of its drum hits in seconds.
type recording struct {
	bpm                 float64
	kicks, snares, hats []float64
	bands               [][10]float64
}

func readBands(t testing.TB, name string) recording {
	t.Helper()
	return readBandFile(t, filepath.Join("testdata", "bands", name+".txt"))
}

func readBandFile(t testing.TB, path string) recording {
	t.Helper()
	file, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	var r recording
	lines := bufio.NewScanner(file)
	lines.Buffer(nil, 1<<20)
	for lines.Scan() {
		line := lines.Text()
		key, rest, _ := strings.Cut(line, " ")
		var times []float64
		if key == "bpm" || key == "kicks" || key == "snares" || key == "hats" {
			for _, field := range strings.Fields(rest) {
				v, err := strconv.ParseFloat(field, 64)
				if err != nil {
					t.Fatal(err)
				}
				times = append(times, v)
			}
		}
		switch {
		case strings.HasPrefix(line, "#"):
		case key == "bpm":
			r.bpm = times[0]
		case key == "kicks":
			r.kicks = times
		case key == "snares":
			r.snares = times
		case key == "hats":
			r.hats = times
		default:
			var bands [10]float64
			for i := range bands {
				v, err := strconv.ParseUint(line[3*i:3*i+3], 16, 16)
				if err != nil {
					t.Fatal(err)
				}
				bands[i] = float64(v) / 4095
			}
			r.bands = append(r.bands, bands)
		}
	}
	return r
}

// fold mirrors fold_period in the plugin: the beat it should settle on for a
// true beat period in seconds. The bands can't tell a beat from half or double
// of it, so the plugin takes the one between 0.35 and 0.71 s (85-170 BPM), or
// between 0.55 and 1.1 s (55-110 BPM) for calm music.
func fold(period float64, calm bool) float64 {
	least := math.Sqrt2 / 4
	if calm {
		least = 0.55
	}
	for period >= 2*least {
		period /= 2
	}
	for period < least {
		period *= 2
	}
	return period
}

// The pod hears the tempo of a recorded track, looped to a minute.
func TestHearsTheTempo(t *testing.T) {
	t.Parallel()
	for _, name := range []string{"house", "techno"} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			r := readBands(t, name)
			h := load(t, nil)
			var beats []float64
			for i := range int(60 / tick) {
				h.tick(r.bands[i%len(r.bands)], 12, 60, tick)
				if i >= int(15/tick) {
					beats = append(beats, h.hearing().beat)
				}
			}
			end := h.hearing()
			slices.Sort(beats)
			want := fold(60/r.bpm, false)
			t.Logf("beat %.3f s at the end, median %.3f s, confidence %.2f; want %.3f s (%g BPM)",
				end.beat, beats[len(beats)/2], end.confidence, want, r.bpm)
			if math.Abs(end.beat-want) > 0.06*want {
				t.Errorf("beat %.3f s, want %.3f s", end.beat, want)
			}
		})
	}
}
