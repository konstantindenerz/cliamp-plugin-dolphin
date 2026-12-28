use crate::body::{NODES, Spine, Trail};
use crate::state::{
    ACROBAT, BANDS, Cue, Dolphin, GRID_STEP, HORIZON, LARGE, LEN, Leap, Mode, POD, Part, Ripple,
    SILENCE_STOP, State, TICK, V_VIS, View, ease, hash, per_tick,
};
use std::f64::consts::{PI, TAU};

const MAX_PARTS: usize = 500;
const CRUISE: f64 = 24.0; // units/s of the camera at 124 BPM
const SHALLOW: f64 = 9.0; // depth it comes up to before a leap
const QUICKEST: f64 = 0.75; // s in the air; in less a small body snaps around
const TAIL_AT_BEAT: f64 = 1.3; // phase of the stroke on a beat: flukes level, fastest

impl Leap {
    // Height and top speed at the surface, for a dolphin of size 1. The
    // speed keeps it smooth at 20 frames a second.
    fn reach(self) -> (f64, f64) {
        match self {
            Leap::Hop => (7.0, 40.0),
            Leap::Jump => (20.0, 55.0),
            Leap::Soar => (32.0, 65.0),
        }
    }
}

impl Dolphin {
    // Lines up a leap that breaks the surface at breach_at.
    fn leap(&mut self, leap: Leap, breach_at: f64, flip: bool) -> bool {
        if !matches!(self.mode, Mode::Swim | Mode::Prep) {
            return false;
        }
        self.mode = Mode::Prep;
        self.leap = leap;
        self.breach_at = breach_at;
        self.flip = flip;
        true
    }

    // Height and top speed of its leap. It stays on the panel, also with the
    // loop of a somersault.
    fn measure(&self, leap: Leap, flip: bool, view: &View) -> (f64, f64) {
        let (height, speed) = leap.reach();
        let mut room = 0.8 * (HORIZON - view.top);
        if flip {
            room = f64::max(0.4 * room, room - 0.64 * self.len());
        }
        (f64::min(height * self.size, room), speed * self.size)
    }

    // How long it takes to the surface at that speed. That is long enough to
    // turn upwards gently: late is better than a jerk.
    fn run_up(&self, v0: f64) -> f64 {
        f64::max(0.35, 3.0 * f64::max(1.0, self.y - HORIZON) / v0)
    }
}

impl State {
    fn period(&self) -> f64 {
        if self.beat > 0.0 {
            self.beat.clamp(0.3, 1.5)
        } else {
            0.8
        }
    }

    // Height of the water at world x. The spectrum sets how rough it is
    // across the panel, the pattern belongs to the world.
    pub fn surface_y(&self, x: f64) -> f64 {
        let u = ((x - self.cam) / self.view.width).clamp(0.0, 1.0) * (BANDS - 1) as f64;
        let i = usize::min(BANDS - 2, u as usize);
        let f = u - i as f64;
        let level = self.level[i] * (1.0 - f) + self.level[i + 1] * f;
        let y = 0.9 * libm::sin(x * 0.08 + self.flow * 1.2)
            + 0.6 * libm::sin(x * 0.19 - self.flow * 2.1)
            + level * 2.6 * libm::sin(x * 0.42 + self.flow * 4.0) * (1.0 + 1.2 * self.kick)
            + self.drop * 2.2 * libm::sin(x * 0.05 - self.time * 6.0);
        HORIZON + y * (1.0 - 0.6 * self.brk) - 2.0 * self.kick
    }

    fn add(&mut self, bubble: bool, [x, y]: [f64; 2], [vx, vy]: [f64; 2], life: f64) {
        if self.parts.len() < MAX_PARTS {
            self.parts.push(Part {
                bubble,
                x,
                y,
                vx,
                vy,
                life,
                max: life,
            });
        }
    }

    // A crown of spray in a fan, so it reads as one sheet of water.
    fn splash(&mut self, x: f64, y: f64, power: f64, vx: f64) {
        let n = (8.0 + 18.0 * power).floor();
        for k in 1..=n as usize {
            let k = k as f64;
            let jitter = (hash(self.time * 31.0 + k, 20.0) - 0.5) * 0.2;
            let a = PI * (0.12 + 0.76 * (k - 0.5) / n) + jitter;
            let speed = (30.0 + 26.0 * hash(self.time * 13.0 + k, 22.0)) * power;
            let life = 0.5 + 0.5 * hash(self.time * 7.0 + k, 23.0);
            let (c, s) = (libm::cos(a), libm::sin(a));
            self.add(
                false,
                [x + c * 2.0, y],
                [-c * speed + vx * 0.3, -s * speed],
                life,
            );
        }
        self.ripples.push(Ripple {
            x,
            at: self.time,
            power,
        });
    }

    // Fast music raises the top speed of a leap, or it would take more beats
    // the faster the music gets. pace is too slow for the first leaps.
    fn rush(&self) -> f64 {
        if self.beat <= 0.0 {
            return 1.0;
        }
        let tempo = 60.0 / self.beat_len() / 124.0;
        (1.0 + 4.0 * (tempo - 0.9)).clamp(1.0, 2.1)
    }

    // Air time, speed at the surface and gravity of a leap. The air time is
    // a whole number of beats, so it lands on a beat, and the speed stays
    // below most.
    fn plan(&self, (height, most): (f64, f64)) -> (f64, f64, f64) {
        let beat = self.period();
        let beats = |t: f64| f64::max(1.0, (t / beat - 0.05).ceil());
        let usual = 4.0 * height / most;
        let quick = f64::max(usual / self.rush(), QUICKEST);
        let t = beat * f64::min(beats(usual), beats(quick));
        (t, 4.0 * height / t, 8.0 * height / (t * t))
    }

    // The next one whose turn it is leaps.
    fn leap_next(&mut self, leap: Leap, breach_at: f64) {
        for k in 0..POD {
            let i = (self.next + k) % POD;
            let d = &mut self.pod[i];
            if d.mode == Mode::Swim {
                d.leap(leap, breach_at, false);
                self.next = (i + 1) % POD;
                return;
            }
        }
    }

    // A stroke beats the flukes harder for a moment. Two beats before every
    // fourth one the next dolphin gets ready, so it breaks the surface on it.
    // While the music builds up out of a break they hop on every beat.
    fn stroke(&mut self, strength: f64) {
        self.strokes += 1;
        for d in &mut self.pod {
            d.amp = f64::max(d.amp, 0.22 + 0.28 * strength);
        }
        let breach_at = self.time + 2.0 * self.period();
        if self.brk > 0.3 && self.energy_fast > self.energy_mid * 1.15 {
            self.leap_next(Leap::Hop, breach_at);
        } else if self.strokes % 4 == 2 {
            self.leap_next(Leap::Jump, breach_at);
        }
    }

    // On a drop all of them leap, an eighth of a beat apart, and one turns a
    // somersault; the big one is too long for a loop. One in the air already
    // goes again once it is back in the water.
    fn leap_all(&mut self) {
        let beat = self.period();
        for i in 0..POD {
            let flip = i == ACROBAT;
            let d = &self.pod[i];
            let (_, v0, _) = self.plan(d.measure(Leap::Soar, flip, &self.view));
            let wait = beat * f64::max(1.0, (d.run_up(v0) / beat).ceil());
            let at = self.time + wait + i as f64 * beat / 8.0;
            let d = &mut self.pod[i];
            if !d.leap(Leap::Soar, at, flip) {
                d.encore = Some(flip);
            }
        }
        let step = f64::max(12.0, self.view.width / 24.0);
        let mut x = 6.0;
        while x <= self.view.width {
            let at = self.cam + x + hash(x, 25.0) * 8.0;
            self.splash(at, self.surface_y(at), 0.6, self.cam_v);
            x += step;
        }
    }

    // The panel changed size. Each dolphin keeps its place in the pod, and
    // its distance from it in shares of the width. It also has to fit above
    // the floor of a flat panel.
    pub fn refit(&mut self, view: View) {
        let old = std::mem::replace(&mut self.view, view);
        for d in &mut self.pod {
            let away = (d.x - old.slot(d.i)) * view.width / old.width;
            let x = view.keep(view.slot(d.i) + away, LEN);
            let lowest = view.floor - 4.0 - 0.1 * d.len();
            d.trail.shift(x - d.x, f64::min(0.0, lowest - d.y));
            d.x = x;
            d.y = f64::min(d.y, lowest);
            d.bias = 0.0;
        }
        self.parts.clear();
        self.ripples.clear();
    }

    fn depth_of(&self, d: &Dolphin, bottom: f64) -> f64 {
        let y = HORIZON + d.lane + self.brk * 14.0 * d.size + 2.0 * libm::sin(d.phase);
        f64::min(y, bottom)
    }

    fn landed(&self, d: &mut Dolphin, home: f64) {
        d.mode = Mode::Swim;
        d.bias = (d.x - home).clamp(-40.0, 40.0);
        if let Some(flip) = d.encore.take() {
            d.leap(Leap::Soar, self.time + 2.0 * self.period(), flip);
        }
    }

    // Its speed on the panel, towards its place.
    fn steer(&self, pod: &mut [Dolphin], i: usize, home: f64) {
        let slot = self.view.keep(home + pod[i].bias, pod[i].len());
        let d = &pod[i];
        // Two side by side at about the same depth give way to each other, or
        // their outlines tangle.
        let mut apart = 0.0;
        for e in pod.iter() {
            let (dx, sizes) = (d.x - e.x, LEN * (d.size + e.size));
            let reach = sizes * 0.55;
            if e.i != i && dx.abs() < reach && (d.y - e.y).abs() < 0.12 * sizes {
                let side = if dx >= 0.0 { 1.0 } else { -1.0 };
                apart += (reach - dx.abs()) * side * 1.5;
            }
        }
        let fast = if d.x < 0.0 { 1.2 } else { 0.8 };
        let want = (0.8 * (slot - d.x) + apart).clamp(-0.25 * V_VIS, fast * V_VIS);
        pod[i].vx += (want - pod[i].vx) * per_tick(2.0);
    }

    fn swim(&self, d: &mut Dolphin, bottom: f64, pace: f64) {
        d.phase += TICK * PI / self.period() * pace;
        let mut target = self.depth_of(d, bottom);
        if d.mode == Mode::Prep {
            let y = HORIZON + SHALLOW * d.size + 2.0 * libm::sin(d.phase);
            target = f64::min(y, bottom);
        }
        d.vy += ((target - d.y) * 6.0 - d.vy * 3.5) * TICK;
        d.y += d.vy * TICK;
        if d.mode == Mode::Prep {
            let (air, v0, g) = self.plan(d.measure(d.leap, d.flip, &self.view));
            let need = d.run_up(v0);
            if self.time >= d.breach_at - need {
                d.mode = Mode::Rise;
                d.rise_at = self.time;
                d.rise_t = f64::max(need, d.breach_at - self.time);
                d.y0 = d.y;
                d.vy0 = d.vy;
                d.v0 = v0;
                d.air_t = air;
                d.g = g;
            }
        }
    }

    // A Hermite curve to the surface, arriving at the speed of the leap, so
    // position and speed stay continuous.
    fn rise(&self, d: &mut Dolphin) {
        let t = d.rise_t;
        let u = f64::min(1.0, (self.time - d.rise_at) / t);
        let (u2, u3) = (u * u, u * u * u);
        d.y = (2.0 * u3 - 3.0 * u2 + 1.0) * d.y0
            + (u3 - 2.0 * u2 + u) * t * d.vy0
            + (3.0 * u2 - 2.0 * u3) * HORIZON
            - (u3 - u2) * t * d.v0;
        d.vy = ((6.0 * u2 - 6.0 * u) * d.y0
            + (3.0 * u2 - 4.0 * u + 1.0) * t * d.vy0
            + (6.0 * u - 6.0 * u2) * HORIZON
            - (3.0 * u2 - 2.0 * u) * t * d.v0)
            / t;
        if u >= 1.0 {
            d.mode = Mode::Air;
            d.air_at = self.time;
            d.vy = -d.v0;
            d.vx = (d.vx + 0.15 * V_VIS).clamp(-0.3 * V_VIS, 0.6 * V_VIS);
        }
    }

    fn fly(&self, d: &mut Dolphin, home: f64, bottom: f64) {
        d.vy += d.g * TICK;
        d.y += d.vy * TICK;
        if d.x > self.view.width - 8.0 {
            d.vx = f64::min(d.vx, 0.0);
        }
        if d.vy <= 0.0 || d.y <= self.surface_y(d.x + self.cam) + 2.0 {
            return;
        }
        d.flip = false;
        if d.size < LARGE {
            self.landed(d, home);
            return;
        }
        // A long body keeps its speed into the water and levels out at its
        // depth in one curve. Otherwise its tail stands in the air while the
        // rest crawls after the head.
        let hv = self.vis_v + d.ahead_v + d.vx;
        d.mode = Mode::Dive;
        d.dive_at = self.time;
        d.dive_v = (hv * hv + d.vy * d.vy).sqrt();
        d.dive_a = libm::atan2(d.vy, hv);
        d.dive_v0 = d.dive_v;
        let need = f64::max(1.0, self.depth_of(d, bottom) - d.y);
        let radius = need / f64::max(0.05, 1.0 - libm::cos(d.dive_a));
        d.dive_r = radius.clamp(0.45 * d.len(), 0.8 * d.len());
    }

    fn dive(&self, d: &mut Dolphin, home: f64, bottom: f64) {
        d.dive_v *= libm::exp(-TICK / 1.5);
        // Straight on while the curve would level out above its depth.
        if self.depth_of(d, bottom) - d.y <= d.dive_r * (1.0 - libm::cos(d.dive_a)) {
            d.dive_a = f64::max(0.0, d.dive_a - d.dive_v / d.dive_r * TICK);
        }
        d.vy = d.dive_v * libm::sin(d.dive_a);
        d.y = f64::min(d.y + d.vy * TICK, bottom);
        let [x, y] = self.flukes(d);
        let under = y > self.surface_y(x) + 1.0;
        let late = self.time - d.dive_at > 3.0 * d.len() / d.dive_v0;
        if under && d.dive_a < 0.05 || late {
            self.landed(d, home);
        }
    }

    // Where its flukes are in the world.
    fn flukes(&self, d: &Dolphin) -> [f64; 2] {
        let [x, y] = Spine::new(d, self.vis).at[NODES - 1];
        [x + self.cam, y]
    }

    // A leap rises and falls fast against the water passing by, so its path
    // would be a hairpin the body can't follow. In the air it goes faster
    // through the water instead, which only widens the arc.
    fn run_ahead(&self, d: &mut Dolphin) {
        let passing = self.vis_v + d.vx;
        if d.mode == Mode::Dive {
            d.ahead_v = f64::max(0.0, d.dive_v * libm::cos(d.dive_a) - passing);
        } else {
            let mut want = 0.0;
            if matches!(d.mode, Mode::Rise | Mode::Air) {
                want = ((0.9 * d.len() * d.g).sqrt() - passing).clamp(0.0, 3.0 * V_VIS);
            }
            if d.mode == Mode::Rise {
                let u = f64::min(1.0, (self.time - d.rise_at) / d.rise_t);
                want *= u * u;
            }
            d.ahead_v += (want - d.ahead_v) * ease(0.3);
        }
        d.ahead += d.ahead_v * TICK;
    }

    // Where the head is in the water. In a somersault it loops around a
    // point above the path in the middle of the leap, and the body follows.
    fn head(&self, d: &Dolphin) -> [f64; 2] {
        let (x, y) = (d.x + self.vis + d.ahead, d.y);
        if !d.flip || d.mode != Mode::Air {
            return [x, y];
        }
        let u = (((self.time - d.air_at) / d.air_t - 0.2) / 0.6).clamp(0.0, 1.0);
        let phi = TAU * u * u * (3.0 - 2.0 * u);
        let r = 0.32 * d.len();
        let (ux, uy) = (libm::sin(d.heading), -libm::cos(d.heading));
        let (c, s) = (libm::cos(phi), libm::sin(phi));
        [
            x + ux * r - r * (ux * c + uy * s),
            y + uy * r - r * (uy * c - ux * s),
        ]
    }

    // Splashes, bubbles under water and drops from the flukes in the air.
    fn spray(&mut self, d: &mut Dolphin) {
        let x = d.x + self.cam;
        let surf = self.surface_y(x);
        let above = d.y < surf;
        if above != d.above {
            // Coming down throws more water than going up.
            let power = if above { 0.6 } else { 1.0 };
            self.splash(
                x,
                surf,
                power * if self.drop > 0.3 { 1.4 } else { 1.0 },
                d.vx,
            );
            d.above = above;
        }
        let [x, y] = self.flukes(d);
        d.wake += TICK
            * if d.mode == Mode::Air {
                12.0
            } else {
                5.0 + 8.0 * self.kick + d.vy.abs() * 0.12
            };
        while d.wake >= 1.0 {
            d.wake -= 1.0;
            let r = hash(self.time * 41.0 + (d.i + 1) as f64, 27.0);
            if y > self.surface_y(x) + 1.0 {
                let from = [x, y + (r - 0.5) * 3.0];
                self.add(true, from, [(r - 0.5) * 4.0, -6.0 - r * 8.0], 0.8 + r * 1.2);
            } else if d.mode == Mode::Air {
                self.add(false, [x, y], [(r - 0.5) * 8.0, r * 10.0], 0.4 + r * 0.5);
            }
        }
    }

    // active is false in a pause.
    fn move_dolphin(&mut self, pod: &mut [Dolphin], i: usize, active: bool) {
        let n = (i + 1) as f64;
        let pace = if active { 1.0 } else { 0.3 };
        let d = &mut pod[i];
        d.tail += TICK * TAU / self.period() * pace;
        // On a sure beat the flukes sweep down on it, one after the other.
        if active && self.locked() {
            let at = (self.clock - self.beat_at) / self.beat;
            let want = TAU * (at - at.floor()) + TAIL_AT_BEAT + i as f64 * 0.35;
            d.tail += ((want - d.tail + PI).rem_euclid(TAU) - PI) * ease(0.5);
        }
        d.amp += (0.22 + 0.14 * self.kick - d.amp) * ease(0.12);

        // Its place on the panel: ahead on a drop, back in a break.
        let width = self.view.width;
        let home = self.view.slot(i)
            + 12.0 * f64::min(1.0, width / 220.0) * libm::sin(self.time * 0.37 + n * 2.1)
            + self.drop * f64::min(width * 0.14, 40.0)
            - self.brk * f64::min(width * 0.06, 16.0);
        if d.mode != Mode::Air {
            self.steer(pod, i, home);
        }
        let d = &mut pod[i];
        d.bias *= libm::exp(-TICK / 4.0);

        let bottom = self.view.floor - 4.0 - 0.1 * d.len();
        match d.mode {
            Mode::Swim | Mode::Prep => self.swim(d, bottom, pace),
            Mode::Rise => self.rise(d),
            Mode::Air => self.fly(d, home, bottom),
            Mode::Dive => self.dive(d, home, bottom),
        }
        d.x += d.vx * TICK;

        // Far off the right edge it comes back from the left.
        if d.mode == Mode::Swim && d.x - d.len() > width + 10.0 {
            d.x = -4.0;
            d.vx = V_VIS;
            d.bias = 0.0;
            d.trail = Trail::straight(d.x + self.vis + d.ahead, d.y);
        }

        self.run_ahead(d);
        d.heading = libm::atan2(d.vy, self.vis_v + d.ahead_v + d.vx);
        let looping = d.flip && d.mode == Mode::Air;
        d.curl += (f64::from(looping) - d.curl) * ease(0.12);
        let [x, y] = self.head(d);
        d.trail.push(x, y);
        self.spray(d);
    }

    // Moves a particle by a tick. Returns whether it is still there.
    fn drift(&self, q: &mut Part) -> bool {
        q.vy += if q.bubble { -4.0 } else { 100.0 } * TICK;
        q.x += q.vx * TICK;
        q.y += q.vy * TICK;
        q.life -= TICK;
        // The waves stay within 10 units of the water line.
        let near = (q.y - HORIZON).abs() < 10.0;
        let surf = if near { self.surface_y(q.x) } else { HORIZON };
        let under = q.y > surf + 1.0;
        q.life > 0.0
            && if q.bubble {
                under
            } else {
                !(q.vy > 0.0 && under)
            }
    }

    // How much of the motion comes as a push per beat: all on a sure beat,
    // some on kicks alone, none in silence.
    fn sureness(&self, active: bool) -> f64 {
        if !active || self.quiet >= SILENCE_STOP {
            0.0
        } else if self.locked() {
            1.0
        } else if self.clock - self.pulse_at < 1.5 {
            0.6
        } else {
            0.0
        }
    }

    // Moves the camera and the floor.
    fn travel(&mut self, active: bool) {
        let (pace, per) = (self.pace, self.pulse_p);
        self.lock += (self.sureness(active) - self.lock) * per_tick(2.0);
        let share = (1.0 - 0.7 * self.brk) * self.lock * self.drive;

        let mut target = CRUISE * 0.2;
        if active && self.quiet < SILENCE_STOP {
            target =
                CRUISE * libm::pow(pace, 1.7) * (1.0 - 0.65 * self.brk) * (1.0 + 1.6 * self.drop);
        }
        self.cam_v += (target - self.cam_v) * per_tick(3.0);
        // The floor comes one line closer on every beat.
        let mut floor_v = 0.3 * pace * pace;
        if self.locked() {
            floor_v = GRID_STEP / self.beat_len() * if self.calm { 0.5 } else { 1.0 };
        }
        floor_v *= 1.0 - 0.6 * self.brk;
        let cam_push = 0.3 * share;
        let grid_push = 0.75 * share;
        if self.pending {
            self.pending = false;
            self.cam_owed += cam_push * self.cam_v * per;
            self.grid_owed += grid_push * floor_v * per;
        }
        let cam_paid = self.cam_owed * ease((0.25 * per).clamp(0.06, 0.12));
        let grid_paid = self.grid_owed * ease((0.18 * per).clamp(0.045, 0.09));
        self.cam_owed -= cam_paid;
        self.grid_owed -= grid_paid;
        let moved = (1.0 - cam_push) * self.cam_v * TICK + cam_paid;
        self.cam += moved;
        self.speed = moved / TICK;
        self.grid += TICK * ((1.0 - grid_push) * floor_v + 1.4 * self.drop) + grid_paid;
        self.vis_v = V_VIS * pace;
        self.vis += self.vis_v * TICK;
    }

    // A tick of the scene. active is false in a pause: nobody leaps,
    // everything coasts.
    pub fn world(&mut self, active: bool) {
        for cue in std::mem::take(&mut self.cues) {
            match cue {
                Cue::Stroke(strength) => self.stroke(strength),
                Cue::Drop => self.leap_all(),
            }
        }
        // Everything that passes by goes with how fast the music feels,
        // without a beat a little slow.
        let mut feel = 0.8;
        if self.locked() {
            feel = (60.0 / self.beat_len() / 124.0).clamp(0.6, 1.8);
        }
        self.pace += (feel - self.pace) * ease(1.5);
        // A break: the music has been quieter than usual for a while.
        if self.low > 0.6 || self.swell < -0.4 {
            self.brk += (1.0 - self.brk) * per_tick(1.2);
        } else {
            self.brk -= self.brk * per_tick(6.0);
        }
        let age = self.clock - self.drop_at;
        self.punch = if age >= 0.0 {
            libm::exp(-age / 0.5)
        } else {
            0.0
        };
        self.flow += TICK * (self.pace + 0.6 * self.drop - 0.4 * self.brk);
        // The clock stands in a pause, so rest fades pulse_amp instead.
        let since = f64::max(0.0, self.clock - self.pulse_at);
        let env = self.pulse_amp * libm::exp(-since / (0.3 * self.pulse_p).clamp(0.07, 0.13));
        self.drive = ((self.pace - 0.6) / 0.6).clamp(0.15, 1.0);
        let kick = f64::max(self.thump, env) * (0.55 + 0.45 * self.drive);
        self.kick = f64::min(1.5, kick);
        self.travel(active);

        let mut pod = std::mem::take(&mut self.pod);
        for i in 0..pod.len() {
            if !active && pod[i].mode == Mode::Prep {
                pod[i].mode = Mode::Swim;
            }
            self.move_dolphin(&mut pod, i, active);
        }
        self.pod = pod;
        let mut parts = std::mem::take(&mut self.parts);
        parts.retain_mut(|q| self.drift(q));
        self.parts = parts;
        let time = self.time;
        self.ripples.retain(|r| time - r.at < 1.5);
    }
}
