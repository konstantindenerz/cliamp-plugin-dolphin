use super::{Canvas, LIT, Palette, SCENE, level_of};
use crate::state::{BANDS, GRID_FAR, GRID_LINES, GRID_STEP, HORIZON, State, View, hash};
use std::f64::consts::TAU;

// The floor is a neon grid in perspective. Depth z runs from 1 at the bottom
// of the panel to GRID_FAR at the top of the floor.
const GAP: f64 = 34.0; // units between the lines along the depth
const SPREAD: f64 = 1.6;

pub fn grid_top(view: &View) -> f64 {
    HORIZON + 0.42 * (view.floor - HORIZON)
}

impl Canvas {
    // The lines along the depth belong to the world, so their near ends pass
    // quickly; the lines across come closer and bend with the spectrum.
    fn draw_grid(&mut self, s: &State, p: &Palette) {
        let View { width, floor, .. } = self.view;
        let top = grid_top(&self.view);
        if floor - top < 6.0 {
            return;
        }
        let vanish = (GRID_FAR * top - floor) / (GRID_FAR - 1.0);
        let y_at = |z: f64| vanish + (floor - vanish) / z;
        let mid = width / 2.0;
        let pulse = usize::min(3, (2.5 * self.kick + 0.5) as usize);
        if self.lod < 4 {
            let gap = if self.lod >= 3 { 2.0 * GAP } else { GAP };
            let reach = (mid + 10.0) * GRID_FAR / SPREAD;
            let first = ((s.cam - reach) / gap).floor() as i64;
            let last = ((s.cam + reach) / gap).ceil() as i64;
            for k in first..=last {
                let a = (k as f64 * gap - s.cam) * SPREAD;
                // Where the line enters the panel, from the front.
                let near = f64::max(1.0, a.abs() / (mid + 10.0));
                if near >= GRID_FAR {
                    continue;
                }
                let at = |z: f64| [mid + a / z, y_at(z)];
                let half = f64::max(near, 2.4);
                if half > near {
                    self.line(at(near), at(half), &p.grid, 3 + pulse, 1, SCENE);
                }
                let far = [mid + a / GRID_FAR, top];
                self.line(at(half), far, &p.grid, 1 + pulse, 2, SCENE);
            }
        }
        for i in 0..GRID_LINES {
            let z = 1.0 + (i as f64 * GRID_STEP - s.grid).rem_euclid(GRID_FAR - 1.0);
            // Far back they would run into each other.
            if z > 3.4 {
                continue;
            }
            let level = (1.0 + 4.0 / z + 3.0 * self.kick / z + 0.5).clamp(1.0, 6.0) as usize;
            let every = if z > 1.4 || self.lod >= 2 { 2 } else { 1 };
            let y = y_at(z);
            let mut from = [0.0, y - s.level[0] * 3.0 / z];
            for (b, bar) in s.level.iter().enumerate() {
                let x = (b as f64 + 0.5) / BANDS as f64 * width;
                let to = [x, y - bar * 3.0 / z];
                self.line(from, to, &p.grid, level, every, SCENE);
                from = to;
            }
            self.line(from, [width, from[1]], &p.grid, level, every, SCENE);
        }
        // The far edge glows, and flashes on a snare.
        let flash = if s.clock - s.snare_at < 0.12 { 2 } else { 0 };
        let level = 3 + flash + pulse;
        self.line([0.0, top], [width, top], &p.grid_hot, level, 1, SCENE);
    }

    // The reflection of the sun is an equalizer: one broken line per band,
    // as long as the band is loud.
    fn draw_reflection(&mut self, s: &State, p: &Palette) {
        let sun = self.sun.x();
        let top = self.surf_at(sun);
        let level = 2 + (1.5 * self.kick + 2.0 * s.drop + 0.5) as usize;
        for (i, bar) in p.eq.iter().enumerate() {
            let n = (i + 1) as f64;
            let half = s.level[i] * self.sun.r() * (0.9 - n * 0.04);
            let y = top + 2.0 + n * 1.6;
            if half <= 1.0 || y >= self.view.floor - 1.0 {
                continue;
            }
            let mut x = sun - half + (s.time * 6.0 + n * 1.7) % 4.0;
            while x < sun + half {
                let end = f64::min(x + 2.5, sun + half);
                self.line([x, y], [end, y], bar, level, 1, SCENE);
                x += 4.0;
            }
        }
    }

    // Bubbles at different depths: the near ones pass faster.
    fn draw_bubbles(&mut self, s: &State, p: &Palette) {
        let View {
            unit, width, floor, ..
        } = self.view;
        let range = floor - HORIZON - 4.0;
        let mut count = (40.0 * width / 220.0).floor().clamp(20.0, 90.0) as usize;
        if self.lod >= 3 {
            count /= 2;
        }
        for i in 1..=count {
            let i = i as f64;
            let near = 0.6 + 0.6 * hash(i, 15.0);
            let sway = 2.0 * libm::sin(s.time * 1.7 + i);
            let from = hash(i, 11.0) * (width + 20.0) - s.cam * near + sway;
            let x = from.rem_euclid(width + 20.0) - 10.0;
            let risen = s.time * (5.0 + 10.0 * hash(i, 10.0)) + hash(i, 12.0) * range;
            let y = floor - risen.rem_euclid(range);
            if y <= self.surf_at(x) + 2.0 {
                continue;
            }
            let bright = if near >= 0.9 { 2.0 } else { 1.0 };
            if near > 1.05 {
                let d = 1.0 / unit;
                for (dx, dy) in [(-d, 0.0), (d, 0.0), (0.0, -d), (0.0, d)] {
                    self.dot(x + dx, y + dy, &p.foam_plain, bright);
                }
            } else {
                self.dot(x, y, &p.foam_plain, bright);
            }
        }
    }

    // Streaks close to the camera, longer the faster it goes.
    fn draw_streaks(&mut self, s: &State, p: &Palette) {
        let View { width, floor, .. } = self.view;
        let len = 2.0 + s.speed * 0.18;
        let level = 1 + usize::from(s.speed > 34.0) + (s.drop + 0.5) as usize;
        for i in 1..=(18.0 * width / 220.0).floor().clamp(10.0, 40.0) as usize {
            let i = i as f64;
            let from = hash(i, 90.0) * (width + 60.0) - s.cam * 1.35;
            let x = from.rem_euclid(width + 60.0) - 30.0;
            let y = HORIZON + 6.0 + hash(i, 91.0) * (floor - HORIZON - 12.0);
            self.line([x, y], [x + len, y], &p.streak, level, 1, SCENE);
        }
    }

    // The water line, with a fainter one under it.
    fn draw_line(&mut self, s: &State, p: &Palette) {
        let unit = self.view.unit;
        let level = LIT.min(5 + (2.0 * self.kick + s.drop + 0.5) as usize);
        let phase = (s.cam * unit).floor();
        for x in 0..self.surf.len() {
            let y = (self.surf[x] - self.view.top) * unit;
            let at = x as f64;
            self.put(at + self.shake, y, &p.foam, level, SCENE);
            if (at + phase) % 2.0 == 0.0 {
                self.put(at + self.shake, y + 2.0 * unit, &p.below, 2, SCENE);
            }
        }
    }

    // Glitter under the sun, lit up by a hi-hat.
    fn draw_glitter(&mut self, s: &State, p: &Palette) {
        let hat = if s.clock - s.hat_at < 0.15 {
            s.hat_strength
        } else {
            0.0
        };
        let hats = f64::from(s.hat_count);
        let turn = (s.time * 8.0).floor() * 0.71 + hats * 7.0;
        for g in 1..=if self.lod >= 3 { 45 } else { 90 } {
            let g = f64::from(g);
            let x = self.sun.x() + (hash(g, 20.0) - 0.5) * self.sun.r() * 3.4;
            if !(0.0..self.view.width).contains(&x) || hash(g + turn, 22.0) >= 0.22 + 0.5 * hat {
                continue;
            }
            let y = self.surf_at(x) - 1.0 - hash(g, 21.0) * 2.5;
            if hash(g, 23.0 + hats % 5.0) < hat * 0.8 {
                self.dot(x, y, &p.hot, LIT as f64);
            } else {
                self.dot(x, y, &p.sun, 3.0 + 2.0 * s.drop);
            }
        }
    }

    // A drop throws up dozens of ripples at once; the newest dozen will do.
    fn draw_ripples(&mut self, s: &State, p: &Palette) {
        let segments = if self.lod >= 2 { 12 } else { 20 };
        for r in &s.ripples[s.ripples.len().saturating_sub(12)..] {
            let age = s.time - r.at;
            let wide = 3.0 + 24.0 * age * (0.6 + 0.4 * r.power);
            let high = 1.0 + wide * 0.16;
            let bright = 1.0 + 3.0 * (1.0 - age / 1.5) * f64::min(1.3, r.power);
            let at = |k: usize| {
                let a = k as f64 / segments as f64 * TAU;
                [
                    r.x - s.cam + libm::cos(a) * wide,
                    HORIZON + libm::sin(a) * high,
                ]
            };
            for k in (0..segments).step_by(2) {
                self.line(at(k), at(k + 1), &p.foam, level_of(bright), 1, SCENE);
            }
        }
    }

    pub(super) fn draw_water(&mut self, s: &State, p: &Palette) {
        self.draw_grid(s, p);
        self.draw_reflection(s, p);
        if self.lod < 4 {
            self.draw_bubbles(s, p);
            self.draw_streaks(s, p);
        }
        self.draw_line(s, p);
        self.draw_glitter(s, p);
        self.draw_ripples(s, p);
    }
}
