use crate::body::{Point, Spine};
use crate::state::{BANDS, HORIZON, LEN, POD, SIZES, State, View, hash};
use crate::theme::{Colors, Key, RESET, Rgb, channels, key, mix};
use std::fmt::Write;

mod pod;
mod sky;
mod water;

pub const MAX_LOD: usize = 4;

// Braille bit of each dot in a cell, row by row.
pub const DOT: [u8; 8] = [1, 8, 2, 16, 4, 32, 64, 128];

// Shades from faint to full, as the share of the way from the background to
// the color. Level LIT is lightened towards white.
const SHADES: [f64; 7] = [0.3, 0.42, 0.56, 0.72, 0.86, 1.0, 1.0];
const LIT: usize = 7;
const TINT: f64 = 0.55; // how far the background of a cell goes towards the scene color

// The keys of a color by level. Level 0 is not drawn.
type Ramp = [Key; LIT + 1];

// What a dot lies behind: the dolphins of a lower rank hide it. The one in
// front has rank 1.
type Rank = usize;
const FRONT: Rank = 0; // nothing hides it
const SCENE: Rank = POD + 1; // every dolphin does

const NOISE: usize = 4096;

// The color ramps of a frame. A drop shifts most of them.
struct Palette {
    foam: Ramp,
    foam_plain: Ramp,
    below: Ramp, // the fainter line under the surface
    sun: Ramp,
    hot: Ramp,
    cloud: Ramp,
    edge: Ramp, // of the islands
    shore: Ramp,
    grid: Ramp,
    grid_hot: Ramp,
    streak: Ramp,
    flare: Ramp,
    body: Ramp,
    under: Ramp, // a body under water
    belly: Ramp,
    rim: Ramp, // light on the back
    eq: [Ramp; BANDS],
}

// The dots x0..=x1 of a row belong to the dolphin of that rank, with a dot
// of room on each side.
struct Span {
    x0: usize,
    x1: usize,
    rank: Rank,
}

pub struct Canvas {
    pub lod: usize, // level of detail: 1 draws everything, higher numbers less

    // Per cell: its dots, the color and level of the brightest, and its
    // background.
    dots: Vec<u8>,
    inks: Vec<Key>,
    levels: Vec<usize>,
    backs: Vec<Key>,

    cols: usize,
    rows: usize,
    w: f64, // panel size in dots
    h: f64,
    view: View,
    noise: Vec<f64>, // for the stipple, cheaper than hashing every dot

    spans: Vec<Vec<Span>>, // per row of dots
    surf: Vec<f64>,        // the water line in units, per column of dots
    island: Vec<f64>,      // the top of an island there, infinite without one
    islands: Vec<sky::Island>,
    sun: sky::Disc,
    ghosts: [Vec<Point>; POD], // the backs as drawn last, for the afterimage

    kick: f64,
    shake: f64, // dots the scene jumps sideways on a drop
    frame: u32,
    bytes: usize, // of the last frame
}

// The key of color c at a level.
fn ink(colors: &Colors, c: Rgb, level: usize) -> Key {
    if level == 0 {
        return 0;
    }
    let c = mix(colors.back, c, SHADES[level - 1]);
    key(if level == LIT {
        mix(c, [255.0; 3], 0.5)
    } else {
        c
    })
}

fn ramp(colors: &Colors, c: Rgb) -> Ramp {
    std::array::from_fn(|level| ink(colors, c, level))
}

// The background key for a scene color.
fn tint(colors: &Colors, c: Rgb) -> Key {
    key(mix(colors.back, c, TINT))
}

fn level_of(brightness: f64) -> usize {
    ((brightness + 0.5) as usize).min(LIT)
}

impl Palette {
    fn new(s: &State, c: &Colors) -> Palette {
        let drop = s.drop;
        let ramp = |color: Rgb| ramp(c, color);
        let foam = mix(c.foam, c.drop, 0.6 * drop);
        let body = mix(c.dolphin, c.drop, 0.55 * drop);
        Palette {
            foam: ramp(foam),
            foam_plain: ramp(c.foam),
            below: ramp(mix(foam, c.sea, 0.4)),
            sun: ramp(c.sun),
            hot: ramp(c.hot),
            cloud: ramp(mix(c.horizon, c.sun, 0.4)),
            edge: ramp(mix(c.horizon, c.back, 0.5)),
            shore: ramp(mix(mix(c.horizon, c.sun, 0.55), c.drop, 0.5 * drop)),
            grid: ramp(mix(c.grid, c.drop, 0.6 * drop)),
            grid_hot: ramp(mix(mix(c.grid, c.hot, 0.35), c.drop, 0.6 * drop)),
            streak: ramp(mix(c.foam, c.sea, 0.45)),
            flare: ramp(mix(c.sun, c.drop, 0.5)),
            body: ramp(body),
            under: ramp(mix(body, c.sea, 0.3)),
            belly: ramp(mix(c.belly, c.drop, 0.55 * drop)),
            rim: ramp(mix(body, c.sun, 0.45)),
            eq: std::array::from_fn(|i| {
                let bar = mix(c.sun, c.sun2, i as f64 / (BANDS - 1) as f64);
                ramp(mix(bar, c.drop, drop))
            }),
        }
    }
}

impl Canvas {
    pub fn new() -> Canvas {
        Canvas {
            lod: 1,
            dots: Vec::new(),
            inks: Vec::new(),
            levels: Vec::new(),
            backs: Vec::new(),
            cols: 0,
            rows: 0,
            w: 0.0,
            h: 0.0,
            view: View::START,
            noise: (1..=NOISE).map(|i| hash(i as f64, 61.0)).collect(),
            spans: Vec::new(),
            surf: Vec::new(),
            island: Vec::new(),
            islands: Vec::new(),
            sun: sky::Disc::default(),
            ghosts: Default::default(),
            kick: 0.0,
            shake: 0.0,
            frame: 0,
            bytes: 0,
        }
    }

    pub fn resize(&mut self, rows: usize, cols: usize) {
        let cells = rows * cols;
        self.cols = cols;
        self.rows = rows;
        self.w = (2 * cols) as f64;
        self.h = (4 * rows) as f64;
        self.view = View::new(rows, cols);
        self.dots = vec![0; cells];
        self.inks = vec![0; cells];
        self.levels = vec![0; cells];
        self.backs = vec![0; cells];
        self.spans = (0..4 * rows).map(|_| Vec::new()).collect();
        self.surf = vec![HORIZON; 2 * cols];
        self.island = vec![f64::INFINITY; 2 * cols];
        self.ghosts = Default::default();
        self.bytes = 4 * cells;
    }

    fn noise(&self, i: f64) -> f64 {
        self.noise[i.rem_euclid(NOISE as f64) as usize]
    }

    // Sets the dot at x, y in dots, unless a dolphin in front of it has it.
    // A cell takes the color of its brightest dot.
    fn put(&mut self, x: f64, y: f64, ramp: &Ramp, level: usize, rank: Rank) {
        if !(0.0..self.w).contains(&x) || !(0.0..self.h).contains(&y) {
            return;
        }
        let (x, y) = (x as usize, y as usize);
        let taken = |span: &Span| span.rank < rank && (span.x0..=span.x1).contains(&x);
        if self.spans[y].iter().any(taken) {
            return;
        }
        let c = y / 4 * self.cols + x / 2;
        self.dots[c] |= DOT[y % 4 * 2 + x % 2];
        if level >= self.levels[c] {
            self.inks[c] = ramp[level];
            self.levels[c] = level;
        }
    }

    // Where a point in units is on the panel. The scene shakes on a drop,
    // the dolphins don't.
    fn place(&self, [x, y]: Point, rank: Rank) -> Point {
        let shake = if rank == SCENE { self.shake } else { 0.0 };
        let View { unit, top, .. } = self.view;
        [x * unit + shake, (y - top) * unit]
    }

    // A dot of the scene in units.
    fn dot(&mut self, x: f64, y: f64, ramp: &Ramp, brightness: f64) {
        let level = level_of(brightness);
        if level > 0 {
            let [x, y] = self.place([x, y], SCENE);
            self.put(x, y, ramp, level, SCENE);
        }
    }

    // A line in units. every > 1 leaves gaps.
    fn line(&mut self, a: Point, b: Point, ramp: &Ramp, level: usize, every: usize, rank: Rank) {
        if level == 0 {
            return;
        }
        let level = level.min(LIT);
        let ([x0, y0], [x1, y1]) = (self.place(a, rank), self.place(b, rank));
        let n = f64::max((x1 - x0).abs(), (y1 - y0).abs()).floor() + 1.0;
        if n > 4.0 * (self.w + self.h) {
            return;
        }
        let (dx, dy) = ((x1 - x0) / n, (y1 - y0) / n);
        for i in (0..=n as usize).step_by(every) {
            let i = i as f64;
            self.put(x0 + dx * i, y0 + dy * i, ramp, level, rank);
        }
    }

    // The water line at x units.
    fn surf_at(&self, x: f64) -> f64 {
        self.surf[usize::min((x * self.view.unit) as usize, self.surf.len() - 1)]
    }

    // The columns of dots between two x in units.
    fn columns(&self, from: f64, to: f64) -> std::ops::RangeInclusive<usize> {
        let unit = self.view.unit;
        let last = f64::min(self.w - 1.0, (to * unit).floor());
        if last < 0.0 {
            #[allow(clippy::reversed_empty_ranges)]
            return 1..=0;
        }
        (from * unit) as usize..=last as usize
    }

    // The waves of this frame. They flatten a little next to a dolphin at
    // the surface, so its outline doesn't drown in the line.
    fn shape_water(&mut self, s: &State) {
        let near: Vec<f64> = s
            .pod
            .iter()
            .filter(|d| (d.y - HORIZON).abs() < 25.0)
            .map(|d| d.x - d.len() * 0.4)
            .collect();
        for (x, surf) in self.surf.iter_mut().enumerate() {
            let x = x as f64 / self.view.unit;
            let mut calm = 0.0;
            for at in &near {
                let u = (x - at) / (LEN * 0.6);
                if u.abs() < 2.0 {
                    calm = f64::max(calm, libm::exp(-u * u));
                }
            }
            *surf = HORIZON + (s.surface_y(x + s.cam) - HORIZON) * (1.0 - 0.6 * calm);
        }
    }

    // The background of the cells: the sky, the sun and the islands, the sea
    // and the glow of the floor.
    fn draw_ground(&mut self, s: &State, colors: &Colors) {
        let View {
            unit, top, floor, ..
        } = self.view;
        let grid_top = water::grid_top(&self.view);
        let half = 2.0 / unit; // half the height of a cell
        for row in 0..self.rows {
            let y = (row * 4 + 2) as f64 / unit + top;
            let u = (y / HORIZON).clamp(0.0, 1.0);
            let v = ((y - HORIZON) / (floor - HORIZON)).clamp(0.0, 1.0);
            let sky = mix(colors.sky, colors.horizon, libm::pow(u, 1.6));
            let sky = mix(sky, colors.drop, 0.3 * s.drop * u * u);
            let sea = mix(colors.sea, colors.deep, libm::pow(v, 0.6));
            let mut sea = mix(sea, colors.drop, 0.18 * s.drop * (1.0 - v));
            if y > grid_top {
                // The floor glows in the color of the grid towards the front.
                let near = (y - grid_top) / (floor - grid_top);
                sea = mix(
                    sea,
                    colors.grid,
                    (0.2 + 0.22 * self.kick) * libm::pow(near, 1.5),
                );
            }
            let shade = mix(sky, colors.back, 0.45); // an island
            let [sky_k, sea_k, shade_k] = [sky, sea, shade].map(|c| tint(colors, c));
            let (above, below) = (y - half, y + half);
            let sun = self.sun.cells(above, below, s, colors);
            for col in 0..self.cols {
                let x = col * 2 + 1;
                let (surf, island) = (self.surf[x], self.island[x]);
                let behind = match sun {
                    Some((c, from, to)) if (from..=to).contains(&(x as f64 / unit)) => Some(c),
                    _ => None,
                };
                // A line that runs through the cell: as much of the color
                // below it as lies below.
                let share = |line: f64, steps: f64| {
                    ((below - line) / (below - above) * steps + 0.5).floor() / steps
                };
                self.backs[row * self.cols + col] = if above >= surf {
                    sea_k
                } else if below > surf {
                    let up = if island <= above { shade } else { sky };
                    tint(colors, mix(up, sea, share(surf, 8.0)))
                } else if above >= island {
                    shade_k
                } else if below > island {
                    tint(
                        colors,
                        mix(behind.unwrap_or(sky), shade, share(island, 6.0)),
                    )
                } else {
                    behind.map_or(sky_k, |c| tint(colors, c))
                };
            }
        }
    }

    fn draw_parts(&mut self, s: &State, p: &Palette) {
        let snap = f64::min(1.5, s.snap);
        let most = if self.lod >= 2 { 300 } else { 500 };
        for q in s.parts.iter().take(most) {
            let (x, left) = (q.x - s.cam, q.life / q.max);
            if q.bubble {
                self.dot(x, q.y, &p.foam_plain, 1.0 + (left + 0.5).floor());
                continue;
            }
            let level = level_of(2.0 + 4.0 * left + 2.0 * snap);
            let [x, y] = self.place([x, q.y], SCENE);
            self.put(x, y, &p.foam, level, FRONT);
        }
    }

    // Turns the cells into lines of colored Braille and clears them.
    fn encode(&mut self) -> String {
        let mut out = String::with_capacity(self.bytes + self.bytes / 8);
        let mut c = 0;
        for row in 0..self.rows {
            let (mut back, mut ink) = (Key::MAX, Key::MAX);
            for _ in 0..self.cols {
                if self.backs[c] != back {
                    back = self.backs[c];
                    let [r, g, b] = channels(back);
                    let _ = write!(out, "\x1b[48;2;{r};{g};{b}m");
                }
                let dots = std::mem::take(&mut self.dots[c]);
                if dots != 0 && self.inks[c] != ink {
                    ink = self.inks[c];
                    let [r, g, b] = channels(ink);
                    let _ = write!(out, "\x1b[38;2;{r};{g};{b}m");
                }
                self.levels[c] = 0;
                // The dots of a cell are the low byte of its character.
                out.push(char::from_u32(0x2800 + u32::from(dots)).expect("a Braille character"));
                c += 1;
            }
            out.push_str(RESET);
            if row + 1 < self.rows {
                out.push('\n');
            }
        }
        self.bytes = out.len();
        out
    }

    pub fn draw(&mut self, s: &State, colors: &Colors) -> String {
        self.frame = self.frame.wrapping_add(1);
        self.kick = s.kick;
        // A drop shakes it two dots sideways, every other frame the other
        // way.
        self.shake = 0.0;
        if s.punch > 0.15 {
            self.shake = if self.frame.is_multiple_of(2) {
                2.0
            } else {
                -2.0
            };
        }
        let p = Palette::new(s, colors);
        self.sun = sky::Disc::new(s, &self.view);
        self.shape_water(s);
        self.place_islands(s);

        // The dolphins claim their dots first, the large one in front first,
        // so the scene and the ones behind stay out of them.
        let mut order: [usize; POD] = std::array::from_fn(|i| i);
        order.sort_by(|a, b| SIZES[*b].total_cmp(&SIZES[*a]));
        let shapes = order.map(|i| pod::Shape::new(Spine::new(&s.pod[i], s.vis)));
        for row in &mut self.spans {
            row.clear();
        }
        for (n, shape) in shapes.iter().enumerate() {
            self.claim(shape, n + 1);
        }
        self.draw_ground(s, colors);
        self.draw_glow(&order, colors);
        self.draw_sky(s, &p, colors);
        self.draw_water(s, &p);
        for (n, shape) in shapes.iter().enumerate() {
            self.draw_dolphin(s, &p, &s.pod[order[n]], shape, n + 1);
        }
        self.draw_parts(s, &p);
        self.encode()
    }
}
