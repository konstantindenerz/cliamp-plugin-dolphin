use crate::state::{BANDS, FLUX_LEN, NEVER, State, TICK, per_tick};

// The tempo is read every TEMPO_EVERY ticks. Hi-hats count half in the flux,
// or the eighths pass for the beat.
const TEMPO_EVERY: u32 = 20;
const FLUX_WEIGHT: [f64; 3] = [1.0, 1.0, 0.5];
// The drums, in the order of the onsets.
const KICK: usize = 0;
const SNARE: usize = 1;

const MUTE: f64 = 0.3; // s without hits after a pause, while the bands rise again
const LEAD: f64 = 0.05; // s a predicted beat comes early, as the bands lag the sound
const SURE: f64 = 0.75; // confidence from which a predicted beat thumps in full
const OFF_GRID: f64 = 0.35; // a kick off the beat thumps this much, once the beat is sure
const HIT_TYPICAL: f64 = 0.6; // strength of a hit as strong as the recent ones
const HAT_WAIT: u32 = 2; // ticks after a snare without hi-hats

const BAND_RELAX: f64 = 0.08; // how fast the range of a band closes in, per second
const BAND_SPAN: f64 = 0.12; // its least width

// The rates per second. They go through per_tick where they are used.
const K_LOUD: f64 = 1.5;
const K_LEVEL_UP: f64 = 12.0;
const K_LEVEL_DOWN: f64 = 6.0;
const K_THUMP: f64 = 8.0;
const K_SNAP: f64 = 11.0;

// cliamp smooths the bands with a faster attack than release and hands them
// over at the end of a frame. These are its two rates.
const EASE_UP: f64 = 34.0;
const EASE_DOWN: f64 = 10.0;

// In a pause everything slows to a stop within HUSH s, then the picture
// stands still: cliamp redraws a paused plugin only every 1.5 s, so anything
// still moving would jump.
const HUSH: f64 = 1.0;

// How far x is from the nearest whole number, -0.5..0.5.
fn off_grid(x: f64) -> f64 {
    x - (x + 0.5).floor()
}

impl State {
    // Tracks each band within its recent range. Returns the overall level.
    fn track_levels(&mut self, bands: &[f64; BANDS]) -> f64 {
        let (lo, hi, level) = (&mut self.band_min, &mut self.band_max, &mut self.level);
        let mut loud = 0.0;
        for i in 0..BANDS {
            let b = bands[i];
            hi[i] = f64::max(b, hi[i] - BAND_RELAX * TICK);
            lo[i] = f64::min(b, lo[i] + BAND_RELAX * TICK);
            let v = (b - lo[i]) / f64::max(hi[i] - lo[i], BAND_SPAN);
            let old = level[i];
            level[i] = old + (v - old) * per_tick(if v > old { K_LEVEL_UP } else { K_LEVEL_DOWN });
            loud += v / BANDS as f64;
        }
        loud
    }

    fn thump(&mut self, strength: f64) {
        self.thump = f64::max(self.thump, strength);
    }

    // Thumps on the beats of the tempo, also where no kick was found.
    fn predict_beat(&mut self) {
        if !self.locked() {
            return;
        }
        let period = self.beat;
        let beats = (self.clock + LEAD - self.beat_at) / period;
        let phase = beats - beats.floor();
        // The phase also wraps when the tempo was just re-read, so it takes
        // most of a beat since the last one.
        if phase < self.beat_phase && self.clock - self.predicted_at > 0.6 * period {
            self.predicted_at = self.clock;
            self.thump(f64::min(1.0, self.confidence / SURE));
        }
        self.beat_phase = phase;
    }

    // A drum was hit, `over` times as hard as it takes.
    fn on_hit(&mut self, part: usize, over: f64) {
        // Rated against the recent hits, or every kick looks hard.
        let usual = self.typical[part];
        let mut strength = HIT_TYPICAL;
        if usual > 0.0 {
            strength = f64::min(1.0, HIT_TYPICAL * over / usual);
            self.typical[part] = usual + (over - usual) * 0.2;
        } else {
            self.typical[part] = over;
        }
        match part {
            KICK => {
                self.kick_at = self.clock;
                if self.beat > 0.0 && self.confidence >= SURE {
                    let beats = (self.clock - self.beat_at) / self.beat;
                    if off_grid(beats).abs() > 0.2 {
                        strength *= OFF_GRID;
                    }
                }
                self.thump(strength);
            }
            SNARE => {
                self.snare_at = self.clock;
                self.snap = f64::max(self.snap, strength);
                // The highs of a snare may rise a tick before its mids. Take
                // that hi-hat back.
                if self.clock - self.hat_at < (f64::from(HAT_WAIT) + 0.5) * TICK {
                    self.hat_count -= 1;
                    self.hat_at = NEVER;
                }
            }
            _ => {
                self.hat_count += 1;
                self.hat_at = self.clock;
                self.hat_strength = strength;
            }
        }
    }

    // Kick, snare and hi-hat are rises, not levels, so a loud bass line
    // doesn't hide the kicks.
    fn detect_hits(&mut self, bands: &[f64; BANDS]) {
        let mut flux = 0.0;
        if self.has_prev {
            for part in 0..self.onsets.len() {
                // A snare is noise from the mids up: highs right after it
                // are no hi-hat.
                let free = part <= SNARE || self.onsets[SNARE].since > HAT_WAIT;
                let o = &mut self.onsets[part];
                let mut rise = 0.0;
                for i in o.from..=o.to {
                    rise += f64::max(0.0, bands[i] - self.prev[i]);
                }
                flux += rise * FLUX_WEIGHT[part];
                o.over = rise / f64::max(o.mean + o.k * o.dev, o.floor);
                o.mean = o.mean * 0.92 + rise * 0.08;
                o.dev = o.dev * 0.92 + (rise - o.mean).abs() * 0.08;
                let hit = o.over > 1.0 && o.since + 1 >= o.gap && free;
                o.since = if hit { 0 } else { o.since + 1 };
                let over = o.over;
                if hit && self.mute <= 0.0 {
                    self.on_hit(part, over);
                }
            }
        }
        self.has_prev = true;
        self.prev = *bands;
        self.flux_head = (self.flux_head + 1) % FLUX_LEN;
        self.flux[self.flux_head] = flux;
        self.kflux[self.flux_head] = f64::min(3.0, self.onsets[KICK].over);
    }

    // The bands at share `after` of the way through a frame of span s.
    fn between(&self, bands: &[f64; BANDS], after: f64, span: f64) -> [f64; BANDS] {
        let eased =
            |rate: f64| (1.0 - libm::exp(-rate * after * span)) / (1.0 - libm::exp(-rate * span));
        let (up, down) = (eased(EASE_UP), eased(EASE_DOWN));
        let from = &self.last_bands;
        let mut mid = [0.0; BANDS];
        for i in 0..BANDS {
            let change = bands[i] - from[i];
            mid[i] = from[i] + change * if change > 0.0 { up } else { down };
        }
        mid
    }

    // One tick of playback.
    fn step(&mut self, bands: &[f64; BANDS]) {
        self.hush = 1.0;
        self.slow = 0.0;
        self.loud += (self.track_levels(bands) - self.loud) * per_tick(K_LOUD);
        self.clock += TICK;
        self.time += TICK;
        if !self.playing {
            // The bands rise out of the pause. That is no drum hit.
            self.has_prev = false;
            self.mute = MUTE;
            self.playing = true;
        }
        self.mute = f64::max(0.0, self.mute - TICK);
        self.thump -= self.thump * per_tick(K_THUMP);
        self.snap -= self.snap * per_tick(K_SNAP);
        self.detect_hits(bands);
        self.predict_beat();
        self.since_tempo += 1;
        if self.since_tempo >= TEMPO_EVERY {
            self.since_tempo = 0;
            self.estimate_tempo();
        }
    }

    // Runs the ticks of one frame of playback. The last one gets the bands as
    // cliamp gave them, the ticks before it the bands on the way there.
    pub fn play(&mut self, bands: &[f64; BANDS], steps: usize) {
        // A NaN or an infinity would spread through the levels into every
        // color.
        let bands = &bands.map(|b| {
            if b.is_finite() {
                b.clamp(0.0, 4.0)
            } else {
                0.0
            }
        });
        if !self.playing {
            // Nothing to ease from after a pause.
            self.last_bands = *bands;
        }
        for i in 1..steps {
            let mid = self.between(bands, i as f64 / steps as f64, steps as f64 * TICK);
            self.step(&mid);
        }
        self.step(bands);
        self.last_bands = *bands;
    }

    // One tick of a pause. Returns whether anything moved.
    pub fn rest(&mut self) -> bool {
        self.playing = false;
        if self.hush <= 0.0 {
            return false;
        }
        self.hush = f64::max(0.0, self.hush - TICK / HUSH);
        self.slow += TICK * self.hush * self.hush;
        if self.slow < TICK {
            return true;
        }
        self.slow -= TICK;
        self.time += TICK;
        self.thump -= self.thump * per_tick(K_THUMP);
        self.snap -= self.snap * per_tick(K_SNAP);
        true
    }
}
