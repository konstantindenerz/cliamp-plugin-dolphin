use crate::body::Trail;
use crate::state::{
    BANDS, Dolphin, GRID_STEP, HORIZON, LEN, SILENCE_STOP, State, TICK, V_VIS, View, ease, per_tick,
};
use std::f64::consts::{PI, TAU};

const CRUISE: f64 = 24.0; // units/s of the camera at 124 BPM
const TAIL_AT_BEAT: f64 = 1.3; // phase of the stroke on a beat: flukes level, fastest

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

    // The panel changed size. Each dolphin keeps its place in the pod, and
    // its distance from it in shares of the width. It also has to fit above
    // the floor of a flat panel.
    pub fn refit(&mut self, view: View) {
        let old = std::mem::replace(&mut self.view, view);
        for d in &mut self.pod {
            let away = (d.x - old.slot(d.i)) * view.width / old.width;
            let x = (view.slot(d.i) + away).clamp(LEN * 0.6, view.width - 6.0);
            let lowest = view.floor - 4.0 - 0.1 * d.len();
            d.trail.shift(x - d.x, f64::min(0.0, lowest - d.y));
            d.x = x;
            d.y = f64::min(d.y, lowest);
        }
    }

    fn depth_of(&self, d: &Dolphin, bottom: f64) -> f64 {
        let y = HORIZON + d.lane + self.brk * 14.0 * d.size + 2.0 * libm::sin(d.phase);
        f64::min(y, bottom)
    }

    // Its speed on the panel, towards its place.
    fn steer(&self, pod: &mut [Dolphin], i: usize, home: f64) {
        let slot = home.clamp(pod[i].len() * 0.6, self.view.width - 6.0);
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
        let target = self.depth_of(d, bottom);
        d.vy += ((target - d.y) * 6.0 - d.vy * 3.5) * TICK;
        d.y += d.vy * TICK;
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
        self.steer(pod, i, home);
        let d = &mut pod[i];
        let bottom = self.view.floor - 4.0 - 0.1 * d.len();
        self.swim(d, bottom, pace);
        d.x += d.vx * TICK;

        // Far off the right edge it comes back from the left.
        if d.x - d.len() > width + 10.0 {
            d.x = -4.0;
            d.vx = V_VIS;
            d.trail = Trail::straight(d.x + self.vis, d.y);
        }

        d.heading = libm::atan2(d.vy, self.vis_v + d.vx);
        d.trail.push(d.x + self.vis, d.y);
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

    // A tick of the scene. active is false in a pause: everything
    // coasts.
    pub fn world(&mut self, active: bool) {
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
            self.move_dolphin(&mut pod, i, active);
        }
        self.pod = pod;
    }
}
