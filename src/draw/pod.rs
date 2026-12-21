use super::{Canvas, DOT, LIT, Palette, Rank, Span};
use crate::body::{NODES, Point, Spine};
use crate::state::{Dolphin, LARGE, POD, SIZES, State};
use crate::theme::{Colors, channels, key, mix};

// Thickness of the body above and below the spine, in lengths, from the tip
// of the beak (0) to the tail stock.
const PROFILE: [(f64, f64, f64); 23] = [
    (0.0, 0.0, 0.0),
    (0.015, 0.006, 0.005),
    (0.03, 0.01, 0.008),
    (0.05, 0.012, 0.01),
    (0.07, 0.014, 0.012),
    (0.085, 0.026, 0.016),
    (0.1, 0.04, 0.02),
    (0.125, 0.052, 0.026),
    (0.15, 0.06, 0.03),
    (0.19, 0.064, 0.039),
    (0.22, 0.066, 0.045),
    (0.28, 0.069, 0.052),
    (0.35, 0.07, 0.058),
    (0.42, 0.066, 0.055),
    (0.5, 0.06, 0.05),
    (0.58, 0.052, 0.044),
    (0.65, 0.04, 0.034),
    (0.72, 0.031, 0.027),
    (0.8, 0.022, 0.02),
    (0.85, 0.017, 0.015),
    (0.9, 0.012, 0.01),
    (0.94, 0.009, 0.009),
    (0.96, 0.008, 0.008),
];

// The dorsal fin takes the place of the back between these two.
const FIN: (f64, f64) = (0.42, 0.58);

// How far the back and the belly are from the spine at share v of the body.
fn thickness(v: f64) -> (f64, f64) {
    for pair in PROFILE.windows(2) {
        let ((v0, back0, belly0), (v1, back1, belly1)) = (pair[0], pair[1]);
        if v <= v1 {
            let t = (v - v0) / (v1 - v0);
            return (back0 + (back1 - back0) * t, belly0 + (belly1 - belly0) * t);
        }
    }
    (0.008, 0.008)
}

// A dolphin on the panel in units. The outline runs along the back with the
// dorsal fin, round the flukes and back along the belly.
pub struct Shape {
    spine: Spine,
    outline: Vec<Point>,
    back: usize, // points of the outline that are the back
}

impl Shape {
    pub fn new(spine: Spine) -> Shape {
        let mut outline = Vec::with_capacity(2 * PROFILE.len() + 6);
        for (v, back, _) in PROFILE {
            if v <= FIN.0 || v >= FIN.1 {
                outline.push(spine.point(v, back, 0.0));
            }
            if v == FIN.0 {
                // Swept back, with a hollow trailing edge.
                for (v, high) in [(0.63, 0.11), (0.6, 0.045), (0.58, 0.0)] {
                    outline.push(spine.point(v, thickness(v).0 + high, 0.0));
                }
            }
        }
        let back = outline.len();
        // The flukes a bit from the side: the upper lobe larger, with a
        // notch.
        for (off, behind) in [(0.08, 0.06), (0.0, 0.015), (-0.05, 0.06)] {
            outline.push(spine.point(1.0, off, behind));
        }
        for (v, _, belly) in PROFILE.into_iter().rev() {
            outline.push(spine.point(v, -belly, 0.0));
        }
        Shape {
            spine,
            outline,
            back,
        }
    }
}

impl Canvas {
    // Marks the dots under the outline and one around it, so the scene and
    // the dolphins further back stay out.
    pub(super) fn claim(&mut self, shape: &Shape, rank: Rank) {
        let outline: Vec<Point> = shape.outline.iter().map(|p| self.place(*p, rank)).collect();
        let top = outline.iter().fold(f64::MAX, |top, p| top.min(p[1]));
        let foot = outline.iter().fold(f64::MIN, |foot, p| foot.max(p[1]));
        let from = f64::max(0.0, top.floor() - 1.0) as usize;
        let to = f64::min(self.h - 1.0, foot.floor() + 1.0);
        if to < 0.0 {
            return;
        }
        let mut cross = Vec::new();
        // Every other row is scanned and the next takes the same span: a dot
        // off at most, and the mask has a dot of room.
        for y in (from..=to as usize).step_by(2) {
            // The body lies between the first and second crossing of the
            // outline, the third and fourth, and so on, so the notch of the
            // flukes stays free.
            let cy = (y + 1) as f64;
            cross.clear();
            let mut a = outline[outline.len() - 1];
            for b in &outline {
                if (a[1] <= cy) != (b[1] <= cy) {
                    cross.push(a[0] + (b[0] - a[0]) * (cy - a[1]) / (b[1] - a[1]));
                }
                a = *b;
            }
            cross.sort_by(f64::total_cmp);
            for [from, to] in cross.as_chunks().0 {
                let x0 = f64::max(0.0, from.floor() - 1.0) as usize;
                let x1 = f64::min(self.w - 1.0, to.floor() + 1.0);
                if x1 < x0 as f64 {
                    continue; // off the panel
                }
                let x1 = x1 as usize;
                for row in self.spans.iter_mut().skip(y).take(2) {
                    row.push(Span { x0, x1, rank });
                }
            }
        }
    }

    // A glow behind each dolphin, in each cell as strong as the share of the
    // cell it covers, so its edge is soft. order lists the pod by rank.
    pub(super) fn draw_glow(&mut self, order: &[usize; POD], colors: &Colors) {
        let air = mix(colors.back, mix(colors.dolphin, colors.belly, 0.25), 0.7);
        let sea = mix(colors.back, mix(colors.dolphin, colors.sea, 0.4), 0.7);
        // Per cell of a row: the dots inside and the one in front.
        let mut covered = vec![(0, Rank::MAX); self.cols];
        for row in 0..self.rows {
            covered.fill((0, Rank::MAX));
            for span in self.spans[4 * row..4 * row + 4].iter().flatten() {
                for x in span.x0 + 1..span.x1 {
                    let (dots, rank) = &mut covered[x / 2];
                    *dots += 1;
                    *rank = span.rank.min(*rank);
                }
            }
            let y = (row * 4 + 2) as f64 / self.view.unit + self.view.top;
            for (col, (dots, rank)) in covered.iter().enumerate() {
                if *dots == 0 {
                    continue;
                }
                // Stronger for the one in front.
                let most = 0.25 + 0.2 * SIZES[order[rank - 1]];
                let glow = if y < self.surf[col * 2 + 1] { air } else { sea };
                let back = &mut self.backs[row * self.cols + col];
                let share = most * f64::min(1.0, f64::from(*dots) / 8.0);
                *back = key(mix(channels(*back).map(f64::from), glow, share));
            }
        }
    }

    // A line of the body. Above the water it is bright and warm, under it
    // cooler and a little wavy.
    fn edge(&mut self, s: &State, p: &Palette, [a, b]: [Point; 2], bright: i32, rank: Rank) {
        let x = (a[0] + b[0]) / 2.0;
        if (a[1] + b[1]) / 2.0 < self.surf_at(x) {
            self.line(a, b, &p.body, (bright + 2).max(0) as usize, 1, rank);
        } else {
            let wave = 0.5 * libm::sin(s.time * 4.0 + x * 0.4);
            let (a, b) = ([a[0], a[1] + wave], [b[0], b[1] + wave]);
            self.line(a, b, &p.under, (bright + 1).max(0) as usize, 1, rank);
        }
    }

    // Draws a dolphin after its body was claimed.
    pub(super) fn draw_dolphin(
        &mut self,
        s: &State,
        p: &Palette,
        d: &Dolphin,
        shape: &Shape,
        rank: Rank,
    ) {
        let spine = &shape.spine;
        // The afterimage of the back while it moves fast.
        let ghost = std::mem::replace(&mut self.ghosts[d.i], shape.outline[..shape.back].to_vec());
        if self.lod < 3 && !ghost.is_empty() {
            let moved = (ghost[0][0] - spine.at[0][0]).abs() + (ghost[0][1] - spine.at[0][1]).abs();
            if moved > 1.5 {
                for pair in ghost.windows(2) {
                    self.line(pair[0], pair[1], &p.under, 1, 1, rank);
                }
            }
        }

        // The one in front is brighter, the far ones paler.
        let mut lift = (1.5 * self.kick + 0.5) as i32;
        if d.size >= LARGE {
            lift += 1;
        } else if d.size < 0.8 {
            lift -= 1;
        }
        let points = &shape.outline;
        for i in 0..points.len() {
            let bright = if i + 1 < shape.back { 3 } else { 2 };
            let pair = [points[i], points[(i + 1) % points.len()]];
            self.edge(s, p, pair, bright + lift, rank);
        }

        // The flipper, swept back and down.
        let (_, belly) = thickness(0.24);
        let tip = spine.point(0.24, -belly - 0.09, 0.107);
        let root = [
            spine.point(0.24, -belly, 0.0),
            spine.point(0.3, -thickness(0.3).1, 0.0),
        ];
        self.edge(s, p, [root[0], tip], 2 + lift, rank);
        self.edge(s, p, [tip, root[1]], 2 + lift, rank);

        // Light on the back: the sun above the water, a glint on a hi-hat.
        let hat = s.clock - s.hat_at < 0.12;
        let back = |i: usize| {
            let v = 0.1 + i as f64 * 0.045;
            spine.point(v, thickness(v).0 * 0.6, 0.0)
        };
        for i in 0..12 {
            let (a, b) = (back(i), back(i + 1));
            if (a[1] + b[1]) / 2.0 >= self.surf_at((a[0] + b[0]) / 2.0) {
                self.line(a, b, &p.under, 2, 1, rank);
            } else if hat {
                self.line(a, b, &p.hot, LIT, 1, rank);
            } else {
                self.line(a, b, &p.rim, 5, 1, rank);
            }
        }
        if self.lod < 4 {
            self.stipple(p, d, spine, rank);
        }
        self.draw_cut(p, spine);
        self.draw_eye(d, spine);
    }

    // Dots that move with the body: dense on the belly, sparse on the back,
    // and as many for any size.
    fn stipple(&mut self, p: &Palette, d: &Dolphin, spine: &Spine, rank: Rank) {
        let dots = d.len() * self.view.unit;
        let step = 1.5 * f64::max(1.0, (dots / 140.0).sqrt()) / dots;
        let (mut v, mut i) = (0.08, 1.0);
        while v <= 0.9 {
            let (back, belly) = thickness(v);
            let (mut off, mut k) = (step * 0.5 - belly, 1.0);
            while off <= back {
                let mut density = if off < 0.0 { 0.18 } else { 0.06 };
                if self.lod >= 2 {
                    density *= 0.5;
                }
                if self.noise(i * 7.0 + k * 131.0 + (d.i + 1) as f64 * 977.0) < density {
                    let at = spine.point(v, off, 0.0);
                    let level = if at[1] < self.surf_at(at[0]) { 3 } else { 2 };
                    let [x, y] = self.place(at, rank);
                    self.put(x, y, &p.belly, level, rank);
                }
                off += step;
                k += 1.0;
            }
            v += step;
            i += 1.0;
        }
    }

    // Foam where the body cuts through the water line.
    fn draw_cut(&mut self, p: &Palette, spine: &Spine) {
        for k in 1..NODES {
            let (a, b) = (spine.at[k - 1], spine.at[k]);
            if (a[1] < self.surf_at(a[0])) == (b[1] < self.surf_at(b[0])) {
                continue;
            }
            let x = (a[0] + b[0]) / 2.0;
            let y = self.surf_at(x);
            for j in -3..=3 {
                let away = f64::from(i32::abs(j));
                let at = [x + f64::from(j) * 0.8, y - away * 0.25 - 0.5];
                let level = super::level_of(6.0 - away * 0.7);
                self.line(at, at, &p.foam, level, 1, super::FRONT);
            }
        }
    }

    // An eye, as a dot left out, once the head has room for it.
    fn draw_eye(&mut self, d: &Dolphin, spine: &Spine) {
        if d.len() * self.view.unit <= 60.0 {
            return;
        }
        let [x, y] = self.place(spine.point(0.1, 0.012, 0.0), super::FRONT);
        if (0.0..self.w).contains(&x) && (0.0..self.h).contains(&y) {
            let (x, y) = (x as usize, y as usize);
            self.dots[y / 4 * self.cols + x / 2] &= !DOT[y % 4 * 2 + x % 2];
        }
    }
}
