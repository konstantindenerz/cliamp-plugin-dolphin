use super::{Canvas, LIT, Palette, SCENE, ramp};
use crate::state::{GRID_STEP, HORIZON, State, View, hash};
use crate::theme::{Colors, Rgb, Sun, mix};
use std::f64::consts::{PI, TAU};

// The sun, or the moon.
#[derive(Default)]
pub struct Disc {
    x: f64,
    y: f64,
    r: f64,
}

impl Disc {
    pub fn new(s: &State, view: &View) -> Disc {
        let sky = HORIZON - view.top;
        let r = f64::min(26.0, 0.75 * sky) * (1.0 + 0.07 * s.kick + 0.12 * s.drop);
        Disc {
            x: view.width * 0.68,
            y: HORIZON - r * 0.5,
            r,
        }
    }

    pub fn x(&self) -> f64 {
        self.x
    }

    pub fn r(&self) -> f64 {
        self.r
    }

    // Half its width at y, none above and below it.
    fn half(&self, y: f64) -> Option<f64> {
        let dy = y - self.y;
        let left = self.r * self.r - dy * dy;
        (left > 0.0).then(|| left.sqrt())
    }

    // Its color at y, none in a gap between its bands, which slide down with
    // the floor.
    fn color(&self, y: f64, s: &State, colors: &Colors) -> Option<Rgb> {
        if colors.style == Sun::Stripes {
            let v = (y - (self.y - self.r * 0.35)) / (self.r * 1.2);
            let slide = y - self.y + s.grid * (3.0 / GRID_STEP);
            if v > 0.0 && slide.rem_euclid(6.0) < 1.0 + v * 3.5 {
                return None;
            }
        }
        let low = ((y - (self.y - self.r)) / (2.0 * self.r)).clamp(0.0, 1.0);
        Some(mix(
            mix(colors.sun, colors.sun2, low),
            colors.hot,
            0.35 * s.drop,
        ))
    }

    // What it tints of a row of cells: its color and from which x to which.
    // Only cells wholly inside it and not in a gap count. Its dots draw the
    // edge.
    pub fn cells(
        &self,
        above: f64,
        below: f64,
        s: &State,
        colors: &Colors,
    ) -> Option<(Rgb, f64, f64)> {
        let half = f64::min(self.half(above)?, self.half(below)?);
        self.color(above, s, colors)?;
        self.color(below, s, colors)?;
        let c = self.color((above + below) / 2.0, s, colors)?;
        Some((c, self.x - half, self.x + half))
    }
}

// A hill with a lower shoulder on one side and a flat beach around both.
pub struct Island {
    k: f64,
    x: f64,
    wide: f64,
    high: f64,
}

impl Island {
    // How high it stands at x, 0..1.
    fn lift(&self, x: f64) -> f64 {
        let u = (x - self.x) / (self.wide / 2.0);
        if u.abs() >= 1.0 {
            return 0.0;
        }
        let side = if hash(self.k, 74.0) < 0.5 { -1.0 } else { 1.0 };
        let mut y = 0.15 * (1.0 - u * u).sqrt();
        let hill = (u + side * 0.2) / 0.75;
        if hill.abs() < 1.0 {
            y = f64::max(y, libm::pow(1.0 - hill * hill, 0.7));
        }
        let shoulder = (u - side * 0.5) / 0.45;
        if shoulder.abs() < 1.0 {
            y = f64::max(y, 0.5 * libm::pow(1.0 - shoulder * shoulder, 0.8));
        }
        y
    }

    fn top(&self, x: f64) -> f64 {
        HORIZON - self.high * self.lift(x)
    }
}

impl Canvas {
    // The islands on the horizon. They move with a tenth of the camera.
    pub(super) fn place_islands(&mut self, s: &State) {
        let width = self.view.width;
        let n = (width / 120.0).floor().clamp(3.0, 8.0);
        let span = width + 260.0;
        self.islands = (1..=n as usize)
            .map(|k| {
                let k = k as f64;
                let from = (k - 1.0) * span / n + hash(k, 72.0) * 60.0;
                Island {
                    k,
                    x: (from - s.cam * 0.1).rem_euclid(span) - 130.0,
                    wide: 34.0 + 40.0 * hash(k, 70.0),
                    high: 4.0 + 6.0 * hash(k, 71.0),
                }
            })
            .collect();
        self.island.fill(f64::INFINITY);
        for one in &self.islands {
            for x in self.columns(one.x - one.wide / 2.0, one.x + one.wide / 2.0) {
                let at = x as f64 / self.view.unit;
                if one.lift(at) > 0.0 {
                    self.island[x] = f64::min(self.island[x], one.top(at));
                }
            }
        }
    }

    fn draw_sun(&mut self, s: &State, colors: &Colors) {
        let View { unit, top, .. } = self.view;
        let level = LIT.min(5 + (self.kick + 1.5 * s.drop + 0.5) as usize);
        let first = f64::max(0.0, ((self.sun.y - self.sun.r - top) * unit).floor());
        for y in first as usize..4 * self.rows {
            let at = (y as f64 + 0.5) / unit + top;
            let Some(half) = self.sun.half(at) else {
                continue;
            };
            let Some(c) = self.sun.color(at, s, colors) else {
                continue;
            };
            let light = ramp(colors, c);
            let dark = ramp(colors, mix(c, colors.sky, 0.35));
            for x in self.columns(self.sun.x - half, self.sun.x + half) {
                if at >= self.surf[x] || at >= self.island[x] {
                    continue;
                }
                let mut ink = &light;
                if colors.style == Sun::Moon {
                    let patch = (x as f64 / unit / 3.0).floor() * 7.0;
                    if self.noise(patch + (at / 3.0).floor() * 131.0) < 0.18 {
                        ink = &dark; // a crater
                    }
                }
                self.put(x as f64, y as f64, ink, level, SCENE);
            }
        }
    }

    // Streaks far away, so they barely move.
    fn draw_clouds(&mut self, s: &State, p: &Palette) {
        let View { width, top, .. } = self.view;
        let mut count = (7.0 * width / 220.0).floor().clamp(4.0, 18.0) as usize;
        if self.lod >= 3 {
            count = 2;
        }
        for k in 1..=count {
            let k = k as f64;
            let len = 18.0 + 34.0 * hash(k, 80.0);
            let y = top + 3.0 + hash(k, 81.0) * (HORIZON - top) * 0.55;
            let from = hash(k, 82.0) * (width + 80.0) - s.cam * 0.05 - s.time * 1.5;
            let x = from.rem_euclid(width + 80.0) - 40.0;
            let level = 1 + (hash(k, 83.0) + 0.6 * s.drop + 0.5) as usize;
            self.line([x, y], [x + len, y], &p.cloud, level, 2, SCENE);
            let (a, b) = ([x + len * 0.3, y + 2.0], [x + len * 0.8, y + 2.0]);
            self.line(a, b, &p.cloud, 1, 2, SCENE);
        }
    }

    // They twinkle, and flash on a hi-hat.
    fn draw_stars(&mut self, s: &State, p: &Palette) {
        let View { width, top, .. } = self.view;
        let mut count = (70.0 * width / 220.0).floor().clamp(30.0, 160.0) as usize;
        if self.lod >= 2 {
            count /= 2;
        }
        let flash = s.clock - s.hat_at < 0.15;
        let turn = (s.time * 3.0).floor() + f64::from(s.hat_count) * 3.0;
        for i in 1..=count {
            let i = i as f64;
            if hash(i + turn, 52.0) >= 0.7 {
                continue;
            }
            let x = (hash(i, 50.0) * width - s.cam * 0.02).rem_euclid(width);
            let y = top + hash(i, 51.0) * (HORIZON - top) * 0.85;
            let bright = if flash && hash(i, 53.0) < 0.4 {
                6.0
            } else {
                2.0 + hash(i, 54.0) * 2.0
            };
            self.dot(x, y, &p.foam_plain, bright);
        }
    }

    fn draw_palm(&mut self, p: &Palette, island: &Island, n: usize, sway: f64) {
        let (n, id) = (n as f64, island.k * 2.0 + n as f64);
        let x0 = island.x + (hash(id, 73.0) - 0.5) * island.wide * 0.45;
        let y0 = island.top(x0) + 0.5;
        let tall = if n == 1.0 { 11.0 } else { 8.0 } + 4.0 * hash(id, 75.0);
        let lean = (hash(id, 76.0) - 0.5) * 0.9 * tall + sway * (1.0 + 0.4 * n);
        // The trunk bends more towards the top.
        let mut at = [x0, y0];
        for i in 1..=5 {
            let t = f64::from(i) / 5.0;
            let next = [x0 + lean * t * t, y0 - tall * t];
            self.line(at, next, &p.edge, 2, 1, SCENE);
            at = next;
        }
        // The fronds arc out and hang down at the ends.
        for f in 0..6 {
            let f = f64::from(f);
            let a = -PI * (0.08 + 0.84 * f / 5.0) + sway * 0.06;
            let reach = tall * (0.5 + 0.12 * (1.0 - (f - 2.5).abs() / 2.5));
            let vx = libm::cos(a) * reach / 4.0;
            let mut vy = libm::sin(a) * reach / 4.0 - 0.6;
            let mut from = at;
            for _ in 0..4 {
                vy += reach * 0.1;
                let to = [from[0] + vx, from[1] + vy];
                self.line(from, to, &p.edge, 2, 1, SCENE);
                from = to;
            }
        }
    }

    // The outline of the islands, lit on the side of the sun, and palms on
    // most of them.
    fn draw_islands(&mut self, s: &State, p: &Palette) {
        let sway = libm::sin(s.time * 1.1) * 0.5 + self.kick * 0.6;
        let islands = std::mem::take(&mut self.islands);
        for one in &islands {
            let lit = if self.sun.x < one.x { -1.0 } else { 1.0 };
            let columns = self.columns(one.x - one.wide / 2.0, one.x + one.wide / 2.0);
            for x in columns.step_by(2) {
                let y = self.island[x];
                if y >= self.surf[x] {
                    continue;
                }
                let at = x as f64 / self.view.unit;
                if (at - one.x) * lit > 0.0 && y < HORIZON - 1.0 {
                    self.dot(at, y, &p.shore, 3.0);
                } else {
                    self.dot(at, y, &p.edge, 2.0);
                }
            }
            if one.k % 3.0 != 0.0 && self.lod < 4 {
                for n in 1..=if one.wide > 58.0 { 2 } else { 1 } {
                    self.draw_palm(p, one, n, sway);
                }
            }
        }
        self.islands = islands;
    }

    // A drop flares the sun.
    fn draw_flare(&mut self, s: &State, p: &Palette) {
        let rays = if self.lod >= 2 { 7 } else { 14 };
        for k in 0..rays {
            let a = f64::from(k) / f64::from(rays) * TAU + s.time * 0.35;
            let (c, d) = (libm::cos(a), libm::sin(a));
            let mut r = self.sun.r * 1.12;
            while r <= self.sun.r * (1.25 + 0.9 * s.drop) {
                let (x, y) = (self.sun.x + c * r, self.sun.y + d * r);
                if y < self.surf_at(x) - 1.0 {
                    self.dot(x, y, &p.flare, 2.0 + 4.0 * s.drop);
                }
                r += 2.0 / self.view.unit;
            }
        }
    }

    pub(super) fn draw_sky(&mut self, s: &State, p: &Palette, colors: &Colors) {
        self.draw_sun(s, colors);
        self.draw_clouds(s, p);
        if colors.style == Sun::Moon {
            self.draw_stars(s, p);
        }
        self.draw_islands(s, p);
        if s.drop > 0.05 {
            self.draw_flare(s, p);
        }
    }
}
