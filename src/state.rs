use crate::body::Trail;
use std::f64::consts::TAU;

pub const BANDS: usize = 10;

// Simulation step in seconds, whatever the frame rate of cliamp.
pub const TICK: f64 = 0.025;

pub const SILENCE_STOP: f64 = 0.5; // s of silence before the pod stops leaping
pub const FLUX_LEN: usize = 240; // ticks of onset history the tempo is read from (6 s)

pub const NEVER: f64 = f64::NEG_INFINITY;

// Smoothing factor of one tick, for a rate per second.
pub fn per_tick(rate: f64) -> f64 {
    1.0 - libm::exp(-rate * TICK)
}

// The same for a time constant in s.
pub fn ease(tau: f64) -> f64 {
    1.0 - libm::exp(-TICK / tau)
}

// Stable pseudo-random number in [0, 1) for item i. slot selects the stream.
pub fn hash(i: f64, slot: f64) -> f64 {
    let x = libm::sin(i * 12.9898 + slot * 78.233) * 43758.5453;
    x - x.floor()
}

// The scene is laid out in units: SCENE_H from the top of the sky to the
// floor of a tall panel, the water line at HORIZON.
pub const SCENE_H: f64 = 136.0;
pub const HORIZON: f64 = 54.0;

pub const LEN: f64 = 54.0; // length of a dolphin of size 1

// The floor of the sea is a grid: how deep it goes and the lines across it.
pub const GRID_FAR: f64 = 7.0;
pub const GRID_LINES: usize = 9;
pub const GRID_STEP: f64 = (GRID_FAR - 1.0) / GRID_LINES as f64;

// The pod swims through the water at V_VIS units/s, whatever the camera
// does. That sets which way they point: one that falls back on the panel
// still swims forward.
pub const V_VIS: f64 = 28.0;

// From left to right. The large one in front swims deep, the small ones
// close under the surface.
pub const POD: usize = 3;
pub const SIZES: [f64; POD] = [1.1, 1.8, 0.68];
pub const LARGE: f64 = 1.4; // from this size on a dolphin counts as large
pub const ACROBAT: usize = 0; // the one that turns somersaults

// The part of the scene the panel shows, in units: x from 0 to width, y
// from top to floor.
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct View {
    pub unit: f64, // dots per unit
    pub width: f64,
    pub top: f64,
    pub floor: f64,
}

impl View {
    pub const START: View = View {
        unit: 1.0,
        width: 220.0,
        top: 0.0,
        floor: SCENE_H,
    };

    // A tall panel shows the whole scene, a flat one zooms in on the water
    // line. The dolphins stay at least 26 dots long, and the pod fits.
    pub fn new(rows: usize, cols: usize) -> View {
        let (w, h) = ((2 * cols) as f64, (4 * rows) as f64);
        let tall = ((rows as f64 - 8.0) / 24.0).clamp(0.0, 1.0);
        let pod = SIZES.iter().sum::<f64>() * LEN;
        let unit = f64::max(h / (64.0 + (SCENE_H - 64.0) * tall), 26.0 / LEN);
        let unit = f64::max(0.05, f64::min(unit, w / pod));
        let height = h / unit;
        let top = HORIZON - (0.35 + (HORIZON / SCENE_H - 0.35) * tall) * height;
        View {
            unit,
            width: w / unit,
            top,
            floor: top + height,
        }
    }

    // Keeps the head of a dolphin of length len on the panel. A tiny one has
    // no room for both ends.
    pub fn keep(&self, x: f64, len: f64) -> f64 {
        x.min(self.width - 6.0).max(len * 0.6)
    }

    // Where the head of dolphin i swims. They overlap a bit, and the pod
    // stays together on a wide panel.
    pub fn slot(&self, i: usize) -> f64 {
        let gap = |k: usize| 0.42 * LEN * (SIZES[k] + SIZES[k + 1]);
        let before: f64 = (0..i).map(gap).sum();
        let all: f64 = (0..POD - 1).map(gap).sum();
        let scale = f64::min(1.0, self.width * 0.62 / all);
        self.width * 0.47 + (before - all / 2.0) * scale + LEN * SIZES[i] / 2.0
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Mode {
    Swim,
    Prep, // comes up for a leap
    Rise, // on its way to the surface
    Air,
    Dive, // a large one, until its tail is under water
}

#[derive(Clone, Copy, PartialEq)]
pub enum Leap {
    Hop,
    Jump,
    Soar,
}

pub struct Dolphin {
    pub i: usize,
    pub size: f64,
    pub x: f64, // the head on the panel, in units
    pub y: f64,
    pub vx: f64, // on the panel; the water passes at vis_v on top of that
    pub vy: f64,
    pub ahead: f64, // how much further it got through the water than vis
    pub ahead_v: f64,
    pub heading: f64, // 0 is facing right
    pub mode: Mode,
    pub lane: f64,  // its depth
    pub phase: f64, // of the slow up and down
    pub tail: f64,  // of the stroke of the flukes
    pub amp: f64,   // of the stroke, in rad at the tail
    pub bias: f64,  // its place moves to where it landed, then back
    pub above: bool,
    pub wake: f64,
    pub trail: Trail,

    // The leap it is in.
    pub leap: Leap,
    pub breach_at: f64, // when it should break the surface
    pub flip: bool,     // with a somersault
    pub curl: f64,      // how far its body follows the loop of that, 0..1
    pub rise_at: f64,
    pub rise_t: f64,
    pub y0: f64, // where it began to rise
    pub vy0: f64,
    pub v0: f64, // speed at the surface
    pub g: f64,
    pub air_at: f64,
    pub air_t: f64,
    pub dive_at: f64,
    pub dive_v: f64,
    pub dive_v0: f64,
    pub dive_a: f64,          // angle of the dive
    pub dive_r: f64,          // radius of the curve back to level
    pub encore: Option<bool>, // it leaps again after this, true for a flip
}

impl Dolphin {
    fn new(i: usize, view: &View) -> Dolphin {
        let size = SIZES[i];
        let n = (i + 1) as f64;
        let x = view.slot(i);
        let lane = 8.0 + (size - 0.5) * 28.0 + hash(n, 4.0) * 3.0;
        let y = HORIZON + lane;
        Dolphin {
            i,
            size,
            x,
            y,
            vx: 0.0,
            vy: 0.0,
            ahead: 0.0,
            ahead_v: 0.0,
            heading: 0.0,
            mode: Mode::Swim,
            lane,
            phase: hash(n, 2.0) * TAU,
            tail: hash(n, 3.0) * TAU,
            amp: 0.22,
            bias: 0.0,
            above: false,
            wake: 0.0,
            trail: Trail::straight(x, y),
            leap: Leap::Hop,
            breach_at: 0.0,
            flip: false,
            curl: 0.0,
            rise_at: 0.0,
            rise_t: 0.0,
            y0: 0.0,
            vy0: 0.0,
            v0: 0.0,
            g: 0.0,
            air_at: 0.0,
            air_t: 0.0,
            dive_at: 0.0,
            dive_v: 0.0,
            dive_v0: 0.0,
            dive_a: 0.0,
            dive_r: 0.0,
            encore: None,
        }
    }

    // Its length in units.
    pub fn len(&self) -> f64 {
        LEN * self.size
    }
}

// Spray, drops and bubbles, in the world.
pub struct Part {
    pub bubble: bool,
    pub x: f64,
    pub y: f64,
    pub vx: f64,
    pub vy: f64,
    pub life: f64, // s left
    pub max: f64,
}

pub struct Ripple {
    pub x: f64,
    pub at: f64,
    pub power: f64,
}

// Kick, snare, hi-hat. A hit is a rise over bands from..=to that tops
// mean + k * deviation of the recent rises, and floor. gap is the least
// distance between two hits in ticks.
pub struct Onset {
    pub from: usize,
    pub to: usize,
    pub k: f64,
    pub floor: f64,
    pub gap: u32,
    pub mean: f64,
    pub dev: f64,
    pub since: u32,
    pub over: f64,
}

impl Onset {
    fn new(from: usize, to: usize, k: f64, floor: f64, gap: u32) -> Onset {
        Onset {
            from,
            to,
            k,
            floor,
            gap,
            mean: 0.03,
            dev: 0.02,
            since: gap,
            over: 0.0,
        }
    }
}

// What the music asks of the pod in a tick.
#[derive(Clone, Copy, PartialEq)]
pub enum Cue {
    Stroke(f64), // beat the flukes, this hard
    Drop,
}

pub struct State {
    pub view: View,

    pub clock: f64, // s of playback
    pub time: f64,  // s of animation; runs on for a moment in a pause
    pub loud: f64,  // overall level, smoothed, 0..1
    pub playing: bool,
    pub hush: f64, // how fast time still runs in a pause, 1 down to 0
    pub slow: f64, // time it still has to run
    pub mute: f64, // s left in which hits are ignored
    pub has_prev: bool,

    // Tempo: flux is a ring of onset strength per tick, newest at
    // flux_head, kflux the same for the kicks alone. beat is the period in
    // s, 0 for none yet, beat_at the time of one. rival is a period that may
    // take over.
    pub flux: [f64; FLUX_LEN],
    pub flux_head: usize,
    pub kflux: [f64; FLUX_LEN],
    pub since_tempo: u32, // ticks
    pub beat: f64,
    pub beat_at: f64,
    pub confidence: f64, // 0..1
    pub rival: f64,
    pub rival_count: u32,
    pub slow_count: u32,
    pub tempo_level: f64,
    pub beats: u32,
    // Twice as fast as read: half the beat repeats about as well as the
    // beat. pace is how fast it feels, 1 at 124 BPM.
    pub fast: bool,
    pub half_fit: f64,
    pub pace: f64,

    // Music with hardly any highs, like lo-fi, counts as calm.
    pub avg_top: f64,
    pub avg_all: f64,
    pub calm: bool,

    // Drops: a short energy average against a long one. swell is how loud
    // this part of the track is, -1..1, low how long it has been quiet.
    pub energy_fast: f64,
    pub energy_slow: f64,
    pub energy_mid: f64,
    pub energy_long: f64,
    pub drop_at: f64,
    pub drop: f64, // envelope, 0..1
    pub swell: f64,
    pub low: f64,
    pub loud_part: bool,
    pub burst: u32, // strokes left of the drop
    pub heard: f64, // s of sound since the last silence
    pub quiet: f64, // s of silence

    // thump and snap jump on a kick and a snare and decay right away.
    pub thump: f64,
    pub snap: f64,
    pub predicted_at: f64,
    pub beat_phase: f64,

    // Every beat owes the camera and the floor a step, paid off quickly, so
    // they move in a push per beat.
    pub pulse_at: f64,
    pub pulse_amp: f64,
    pub pulse_p: f64, // s to the next one
    pub pending: bool,
    pub kick: f64,  // the beat as the picture shows it, 0..1.5
    pub drive: f64, // how hard the music drives the scene, 0.15 for lo-fi to 1
    pub lock: f64,  // how sure the beats are
    pub cam_owed: f64,
    pub grid_owed: f64,
    pub speed: f64, // of the camera right now

    pub kick_at: f64,
    pub snare_at: f64,
    pub hat_count: u32,
    pub hat_at: f64,
    pub hat_strength: f64,

    // Range of each band, inverted so the first frame sets it.
    pub band_min: [f64; BANDS],
    pub band_max: [f64; BANDS],
    pub level: [f64; BANDS], // each band within its range, smoothed
    pub prev: [f64; BANDS],
    pub typical: [f64; 3], // usual hit strength per drum
    pub last_bands: [f64; BANDS],
    pub onsets: [Onset; 3],

    // cam is the world x of the left edge of the panel, vis how far the
    // water has passed the pod, grid how far the floor has come closer.
    pub cam: f64,
    pub cam_v: f64,
    pub vis: f64,
    pub vis_v: f64,
    pub grid: f64,
    pub flow: f64,  // time of the waves
    pub brk: f64,   // 0..1, how deep into a break
    pub punch: f64, // the jolt of a drop
    pub stroke_at: f64,
    pub strokes: u32,
    pub cues: Vec<Cue>,
    pub next: usize, // whose turn it is to leap

    pub pod: Vec<Dolphin>,
    pub parts: Vec<Part>,
    pub ripples: Vec<Ripple>,
}

impl State {
    pub fn new(view: View) -> State {
        State {
            view,
            clock: 0.0,
            time: 0.0,
            loud: 0.0,
            playing: false,
            hush: 1.0,
            slow: 0.0,
            mute: 0.0,
            has_prev: false,
            flux: [0.0; FLUX_LEN],
            flux_head: FLUX_LEN - 1,
            kflux: [0.0; FLUX_LEN],
            since_tempo: 0,
            beat: 0.0,
            beat_at: 0.0,
            confidence: 0.0,
            rival: 0.0,
            rival_count: 0,
            slow_count: 0,
            tempo_level: 0.0,
            beats: 0,
            fast: false,
            half_fit: 0.0,
            pace: 1.0,
            avg_top: 0.0,
            avg_all: 0.0,
            calm: false,
            energy_fast: 0.0,
            energy_slow: 0.0,
            energy_mid: 0.0,
            energy_long: 0.0,
            drop_at: NEVER,
            drop: 0.0,
            swell: 0.0,
            low: 0.0,
            loud_part: false,
            burst: 0,
            heard: 0.0,
            quiet: SILENCE_STOP,
            thump: 0.0,
            snap: 0.0,
            predicted_at: NEVER,
            beat_phase: 0.0,
            pulse_at: NEVER,
            pulse_amp: 0.0,
            pulse_p: 0.5,
            pending: false,
            kick: 0.0,
            drive: 0.5,
            lock: 0.0,
            cam_owed: 0.0,
            grid_owed: 0.0,
            speed: 20.0,
            kick_at: NEVER,
            snare_at: NEVER,
            hat_count: 0,
            hat_at: NEVER,
            hat_strength: 0.0,
            band_min: [1.0; BANDS],
            band_max: [0.0; BANDS],
            level: [0.0; BANDS],
            prev: [0.0; BANDS],
            typical: [0.0; 3],
            last_bands: [0.0; BANDS],
            onsets: [
                Onset::new(0, 2, 2.0, 0.05, 10),
                Onset::new(3, 5, 2.0, 0.04, 8),
                Onset::new(6, 9, 1.8, 0.025, 6),
            ],
            cam: 0.0,
            cam_v: 20.0,
            vis: 0.0,
            vis_v: V_VIS,
            grid: 0.0,
            flow: 0.0,
            brk: 0.0,
            punch: 0.0,
            stroke_at: NEVER,
            strokes: 0,
            cues: Vec::new(),
            next: 0,
            pod: (0..POD).map(|i| Dolphin::new(i, &view)).collect(),
            parts: Vec::new(),
            ripples: Vec::new(),
        }
    }

    pub fn locked(&self) -> bool {
        self.beat > 0.0 && self.confidence >= 0.5
    }

    // The beat is read in one octave; fast music moves on half of it.
    pub fn beat_len(&self) -> f64 {
        if self.fast {
            self.beat / 2.0
        } else {
            self.beat
        }
    }
}
