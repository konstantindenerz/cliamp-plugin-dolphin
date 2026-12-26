use super::{
    DROP_SEC, GROOVE, Harness, TICK, check_frame, load, music, parse, recording, song, with_drop,
};
use crate::body::{NODES, Spine};
use crate::plugin::Status::{Paused, Playing, Stopped};
use crate::state::{BANDS, GRID_STEP, LARGE, LEN, Mode};
use cliamp_plugin::Value;

#[test]
fn fits_the_panel() {
    let sizes = [
        (1, 1),
        (4, 20),
        (8, 200),
        (10, 80),
        (20, 120),
        (34, 110),
        (50, 200),
        (90, 300),
        (200, 3),
        (2, 900),
    ];
    for (rows, cols) in sizes {
        let mut h = load(Value::Null);
        for bands in song(&[(3.0, 1.0)]) {
            check_frame(&h.tick(bands, rows, cols, TICK), rows, cols);
        }
    }
}

// Bands that are not numbers cliamp should ever send don't break the picture
// or the pod.
#[test]
fn odd_bands() {
    const NAN: f64 = f64::NAN;
    const INF: f64 = f64::INFINITY;
    let odd = [
        [NAN, 1.0, 0.5, NAN, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        [INF, -INF, 0.2, INF, -INF, 0.0, 0.0, 0.0, 0.0, 0.0],
        [1e300; BANDS],
        [-3.0, -1e300, -0.5, 7.0, 0.2, 0.0, 0.0, 0.0, 0.0, 0.0],
        [NAN; BANDS],
    ];
    let mut h = load(Value::Null);
    for (i, mut bands) in song(&[(30.0, 1.0)]).into_iter().enumerate() {
        // Single odd frames in the music, and a long run of them.
        if i % 10 == 5 || (300..340).contains(&i) {
            bands = odd[i / 10 % odd.len()];
        }
        check_frame(&h.tick(bands, 20, 80, TICK), 20, 80);
        for d in h.pod() {
            assert!(d.x.is_finite() && d.y.is_finite(), "tick {i}: {d:?}");
        }
    }
}

// In a pause nobody leaps. The pod slows down to a stop within about a
// second, then the picture stands still. A stop holds it right away.
#[test]
fn pause_and_stop() {
    let track = song(&[(12.0, 1.0)]);
    let mut h = load(Value::Null);
    let play = |h: &mut Harness, from: usize, to: usize| {
        for bands in &track[from..to] {
            h.tick(*bands, 12, 60, TICK);
        }
    };
    play(&mut h, 0, 120);
    h.status(Paused);
    let mut moves = Vec::new();
    for _ in 0..24 {
        let before = h.pod();
        h.tick([0.0; BANDS], 12, 60, TICK);
        let pairs = h.pod().into_iter().zip(before);
        moves.push(
            pairs
                .map(|(a, b)| (a.x - b.x).hypot(a.y - b.y))
                .sum::<f64>(),
        );
    }
    assert!(
        moves[0] > 0.0 && moves[14] < moves[2] && moves[23] == 0.0,
        "moves in the first 1.2 s of a pause: {moves:.3?}"
    );
    // cliamp renders every 200 ms in a pause, later every 1.5 s.
    for every in [0.2, 1.5] {
        let still = h.tick([0.0; BANDS], 12, 60, every);
        for _ in 0..5 {
            assert!(
                h.tick([0.0; BANDS], 12, 60, every) == still,
                "the picture moves in a pause with frames every {every} s"
            );
        }
    }
    h.status(Playing);
    let paused = h.tick(track[120], 12, 60, TICK);
    assert!(
        h.tick(track[121], 12, 60, TICK) != paused,
        "the picture stands still after the pause"
    );

    play(&mut h, 122, 180);
    h.status(Stopped);
    let still = h.tick([0.0; BANDS], 12, 60, TICK);
    for _ in 0..20 {
        assert!(
            h.tick([0.0; BANDS], 12, 60, TICK) == still,
            "the picture moves while stopped"
        );
    }
}

// When the panel changes size, the pod is on it again right away and stays
// there, also when a drop comes just then.
#[test]
fn resize_keeps_the_pod() {
    let sizes = [
        (0.0, 8, 200),
        (8.0, 50, 200),
        (16.0, 90, 300),
        (24.0, 10, 80),
        (DROP_SEC + 0.5, 34, 110),
    ];
    let mut h = load(Value::Null);
    for (i, bands) in with_drop(12.0).into_iter().enumerate() {
        let sec = i as f64 * TICK;
        let (_, rows, cols) = *sizes.iter().rfind(|size| sec >= size.0).unwrap();
        h.tick(bands, rows, cols, TICK);
        let width = h.plugin.s.view.width;
        for d in h.pod() {
            assert!(
                (0.0..=width).contains(&d.x),
                "{sec:.2} s, {cols}x{rows}: {d:?} on a panel of {width:.1}"
            );
        }
    }
}

// Runs a track with a break, a silence and two starts, and hands over the
// pod after each frame.
fn swim(rows: usize, cols: usize, mut look: impl FnMut(f64, &Harness)) {
    let mut h = load(Value::Null);
    let track = song(&[(20.0, 1.0), (8.0, 0.3), (3.0, 0.0), (12.0, 1.0)]);
    for (i, bands) in track.into_iter().enumerate() {
        h.tick(bands, rows, cols, TICK);
        look(i as f64 * TICK, &h);
    }
}

// The pod swims forward: only a leap may turn a dolphin around.
#[test]
fn never_backwards() {
    swim(34, 110, |sec, h| {
        for d in h.pod() {
            assert!(
                d.mode != Mode::Swim || libm::cos(d.heading) > 0.0,
                "{sec:.2} s: {d:?}"
            );
        }
    });
}

// From frame to frame a head moves a little and turns a little. A somersault
// turns fast on purpose.
#[test]
fn moves_smoothly() {
    let mut last = Vec::new();
    swim(34, 110, |sec, h| {
        let pod = h.pod();
        for (d, was) in pod.iter().zip(&last) {
            let was: &super::Swimmer = was;
            if d.flip || was.flip {
                continue;
            }
            let step = (d.x - was.x).hypot(d.y - was.y);
            let turn = (d.heading - was.heading).abs();
            // A larger dolphin is nearer, so it may cover more units.
            assert!(
                step <= 4.0 * f64::max(1.0, d.size) && turn <= 0.35,
                "{sec:.2} s: {step:.2} units and {turn:.2} rad in a frame, {d:?}"
            );
        }
        last = pod;
    });
}

// A body bends in one even arc, less the larger it is, and doesn't snap from
// one shape to the next. The large one is nearly straight soon after a leap.
#[test]
fn bends_like_a_body() {
    for name in ["house", "rock", "dnb", "lofi", "nodrums"] {
        let r = recording(name);
        let mut h = load(Value::Null);
        let mut last: Vec<Option<[f64; NODES]>> = vec![None; h.pod().len()];
        let mut landed = 0.0;
        for i in 0..1200 {
            let sec = i as f64 * TICK;
            h.tick(r.bands[i % r.bands.len()], 40, 140, TICK);
            let s = &mut h.plugin.s;
            for d in &mut s.pod {
                let amp = std::mem::replace(&mut d.amp, 0.0); // without the stroke
                let ang = Spine::new(d, s.vis).ang;
                d.amp = amp;
                let was = last[d.i].take();
                if d.curl > 0.01 {
                    continue;
                }
                let bend = (ang[NODES - 1] - ang[1]).abs();
                let kink = ang.windows(2).map(|a| (a[1] - a[0]).abs());
                let kink = kink.fold(0.0, f64::max);
                let whole = 0.75 / d.size.sqrt();
                let at = format!("{name}, {sec:.2} s, dolphin {} {:?}", d.i, d.mode);
                assert!(bend <= whole, "{at}: bends {bend:.2} rad");
                assert!(kink <= 0.13 * whole, "{at}: a joint bends {kink:.2} rad");
                let shape = ang.map(|a| a - ang[NODES / 2]);
                if let Some(was) = was {
                    let moved = shape.iter().zip(was).map(|(a, b)| (a - b).abs());
                    let moved = moved.fold(0.0, f64::max);
                    assert!(moved <= 0.3, "{at}: snaps by {moved:.2} rad in a frame");
                }
                last[d.i] = Some(shape);
                if d.size >= LARGE {
                    if d.mode != Mode::Swim {
                        landed = sec;
                    }
                    assert!(
                        sec - landed < 2.5 || bend < 0.4,
                        "{at}: still bent {bend:.2} rad {:.2} s after a leap",
                        sec - landed
                    );
                }
            }
        }
    }
}

// On a drop the whole pod leaps within 4 s, and one of them turns a
// somersault: not the big one, which is too long for a loop. No head leaves
// the panel at the top.
#[test]
fn a_drop_leaps_all() {
    let mut h = load(Value::Null);
    let mut air = [false; 3];
    let (mut flip, mut at) = (false, None);
    for (i, bands) in with_drop(10.0).into_iter().enumerate() {
        let sec = i as f64 * TICK;
        h.tick(bands, 34, 110, TICK);
        if sec > DROP_SEC && at.is_none() && h.plugin.s.drop > 0.0 {
            at = Some(sec);
        }
        for (n, d) in h.pod().into_iter().enumerate() {
            assert!(d.y >= h.plugin.s.view.top, "{sec:.2} s: {d:?}");
            assert!(!d.flip || d.size < LARGE, "{sec:.2} s: {d:?}");
            if at.is_some_and(|at| sec <= at + 4.0) {
                air[n] |= d.mode == Mode::Air;
                flip |= d.flip && d.mode == Mode::Air;
            }
        }
    }
    let at = at.expect("a drop");
    assert!(at <= DROP_SEC + 2.0, "the drop comes at {at:.2} s");
    assert!(air == [true; 3], "in the air after the drop: {air:?}");
    assert!(flip, "no somersault");
}

// How fast the camera goes on average from 15 to 40 s, and whether the music
// is twice as fast as read.
fn camera(bands: impl Fn(usize) -> [f64; BANDS]) -> (f64, bool) {
    let mut h = load(Value::Null);
    let (from, to) = ((15.0 / TICK) as usize, (40.0 / TICK) as usize);
    let mut sum = 0.0;
    for i in 0..to {
        h.tick(bands(i), 4, 20, TICK);
        if i >= from {
            sum += h.plugin.s.cam_v;
        }
    }
    (sum / (to - from) as f64, h.plugin.s.fast)
}

// The scene moves with how fast the music is, also where the beat is read at
// half speed: drum and bass at 174 BPM comes out as 87.
#[test]
fn pace() {
    let track = |name: &str| {
        let r = recording(name);
        camera(|i| r.bands[i % r.bands.len()])
    };
    let ((house, _), (dnb, fast)) = (track("house"), track("dnb"));
    let ((lofi, _), (rock, _)) = (track("lofi"), track("rock"));
    assert!(
        fast && dnb >= 1.3 * house,
        "drum and bass moves at {dnb:.1}, house at {house:.1}, fast: {fast}"
    );
    assert!(
        lofi < rock && rock < house,
        "lo-fi {lofi:.1}, rock {rock:.1}, house {house:.1}"
    );
    let at = |bpm: f64| camera(|i| music(bpm, i as f64 * TICK, 1.0)).0;
    let (slow, quick) = (at(GROOVE), at(174.0));
    assert!(
        quick >= 1.3 * slow,
        "174 BPM moves at {quick:.1}, {GROOVE} BPM at {slow:.1}"
    );
}

#[test]
fn stays_above_the_floor() {
    for (rows, cols) in [(10, 80), (34, 110)] {
        swim(rows, cols, |sec, h| {
            let floor = h.plugin.s.view.floor;
            for d in h.pod() {
                assert!(
                    d.y <= floor + 2.0,
                    "{cols}x{rows}, {sec:.2} s: {d:?}, the floor is at {floor:.1}"
                );
            }
        });
    }
}

// A break slows the pod down but doesn't darken the sky and the sea.
#[test]
fn a_break_keeps_the_light() {
    let mut h = load(Value::Null);
    let mut light = Vec::new();
    for bands in song(&[(20.0, 1.0), (10.0, 0.3)]) {
        let out = h.tick(bands, 34, 110, TICK);
        let cells = parse(&out, 34, 110, [0; 3]).into_iter().flatten();
        light.push(cells.map(|c| c.bg.map(u64::from).iter().sum::<u64>()).sum());
    }
    let (groove, quiet): (u64, u64) = (light[380], light[599]);
    assert!(
        quiet as f64 >= 0.95 * groove as f64,
        "{quiet} in the break, {groove} in the groove"
    );
}

// The large dolphin is in front, so it swims deeper than the small one.
#[test]
fn depth() {
    let mut h = load(Value::Null);
    for bands in song(&[(12.0, 1.0)]) {
        h.tick(bands, 34, 110, TICK);
        let pod = h.pod();
        if pod.iter().all(|d| d.mode == Mode::Swim) {
            assert!(pod[1].y > pod[2].y + 0.1 * LEN, "{pod:?}");
        }
    }
}

// The floor comes one line closer on each beat, most of it right away, and
// the camera gets a shove. In silence the beats stop.
#[test]
fn moves_with_the_beat() {
    let mut h = load(Value::Null);
    let (mut grids, mut speeds, mut beats) = (Vec::new(), Vec::new(), Vec::new());
    for i in 0..(25.0 / TICK) as usize {
        h.tick(music(160.0, i as f64 * TICK, 1.0), 34, 110, TICK);
        let s = &h.plugin.s;
        if i >= (15.0 / TICK) as usize {
            if beats.last().is_none_or(|(at, _)| *at != s.pulse_at) {
                beats.push((s.pulse_at, grids.len()));
            }
            grids.push(s.grid);
            speeds.push(s.speed);
        }
    }
    // The first one is where the count began.
    let beats: Vec<usize> = beats[1..].iter().map(|(_, i)| *i).collect();
    assert!(beats.len() >= 20, "{} beats in 10 s", beats.len());
    let middle = |mut all: Vec<f64>| {
        all.sort_by(f64::total_cmp);
        all[all.len() / 2]
    };
    let step = middle(
        beats
            .windows(2)
            .map(|b| grids[b[1] - 1] - grids[b[0] - 1])
            .collect(),
    );
    assert!(
        (step - GRID_STEP).abs() <= 0.1 * GRID_STEP,
        "the floor moves {step:.3} per beat, want {GRID_STEP:.3}"
    );
    let soon = beats.iter().filter(|i| **i + 1 < grids.len());
    let soon = middle(soon.map(|i| grids[i + 1] - grids[i - 1]).collect());
    assert!(
        soon >= 0.5 * GRID_STEP,
        "{soon:.3} of it within two frames of the beat"
    );
    let slowest = speeds.iter().copied().fold(f64::MAX, f64::min);
    let fastest = speeds.iter().copied().fold(0.0, f64::max);
    assert!(
        fastest >= 2.0 * slowest,
        "camera between {slowest:.1} and {fastest:.1}"
    );

    for _ in 0..20 {
        h.tick([0.0; BANDS], 34, 110, TICK);
    }
    let at = h.plugin.s.pulse_at;
    for _ in 0..40 {
        h.tick([0.0; BANDS], 34, 110, TICK);
    }
    assert_eq!(h.plugin.s.pulse_at, at, "a beat in silence");
}

// Drum and bass is read at half its tempo, but the scene moves on every beat.
#[test]
fn moves_on_every_beat_of_fast_music() {
    let r = recording("dnb");
    let mut h = load(Value::Null);
    let (mut count, mut last) = (0, 0.0);
    for i in 0..(40.0 / TICK) as usize {
        h.tick(r.bands[i % r.bands.len()], 4, 20, TICK);
        let at = h.plugin.s.pulse_at;
        if i >= (20.0 / TICK) as usize && at != last {
            count += 1;
        }
        last = at;
    }
    let bpm = f64::from(count) * 3.0;
    assert!(
        (bpm - r.bpm).abs() <= 0.1 * r.bpm,
        "beats at {bpm} BPM, want {}",
        r.bpm
    );
}
