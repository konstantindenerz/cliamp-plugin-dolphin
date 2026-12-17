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

pub struct State {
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
    // Twice as fast as read: half the beat repeats about as well as the
    // beat. pace is how fast it feels, 1 at 124 BPM.
    pub fast: bool,
    pub half_fit: f64,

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
    pub heard: f64, // s of sound since the last silence
    pub quiet: f64, // s of silence

    // thump and snap jump on a kick and a snare and decay right away.
    pub thump: f64,
    pub snap: f64,
    pub predicted_at: f64,
    pub beat_phase: f64,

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
}

impl State {
    pub fn new() -> State {
        State {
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
            fast: false,
            half_fit: 0.0,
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
            heard: 0.0,
            quiet: SILENCE_STOP,
            thump: 0.0,
            snap: 0.0,
            predicted_at: NEVER,
            beat_phase: 0.0,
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
