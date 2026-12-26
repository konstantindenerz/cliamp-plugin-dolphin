use crate::state::{Dolphin, TICK, V_VIS};
use std::f64::consts::{PI, TAU};

const TRAIL: usize = 160; // ticks of the path of the head that are kept
pub const NODES: usize = 17; // joints of the spine
const BEND: f64 = 0.7; // rad a body of size 1 bends from end to end at most
// The share of its length a body looks back along the path for its shape. The
// further, the longer a large one stays bent after a leap.
const REACH: f64 = 0.8;

pub type Point = [f64; 2];

// The path of the head through the water, as a ring with the newest point
// at head.
pub struct Trail {
    at: [Point; TRAIL],
    head: usize,
}

impl Trail {
    // A straight path that ends at x, y.
    pub fn straight(x: f64, y: f64) -> Trail {
        Trail {
            at: std::array::from_fn(|k| [x - (TRAIL - 1 - k) as f64 * V_VIS * TICK, y]),
            head: TRAIL - 1,
        }
    }

    pub fn push(&mut self, x: f64, y: f64) {
        self.head = (self.head + 1) % TRAIL;
        self.at[self.head] = [x, y];
    }

    pub fn shift(&mut self, dx: f64, dy: f64) {
        for [x, y] in &mut self.at {
            *x += dx;
            *y += dy;
        }
    }

    // Walks back from the head and puts a point every step units into out,
    // the head first. Returns how many there are.
    fn walk(&self, step: f64, out: &mut [Point]) -> usize {
        let mut p = self.at[self.head];
        out[0] = p;
        let (mut n, mut need, mut walked) = (1, step, 0.0);
        for k in 1..TRAIL {
            if n == out.len() {
                break;
            }
            let q = self.at[(self.head + TRAIL - k) % TRAIL];
            let (dx, dy) = (q[0] - p[0], q[1] - p[1]);
            let dl = (dx * dx + dy * dy).sqrt();
            while n < out.len() && walked + dl >= need {
                let f = if dl > 0.0 { (need - walked) / dl } else { 0.0 };
                out[n] = [p[0] + dx * f, p[1] + dy * f];
                n += 1;
                need += step;
            }
            walked += dl;
            p = q;
        }
        n
    }
}

// How a bend spreads over the spine, -0.5 at the head to 0.5 at the flukes:
// a dolphin is stiff up to the fin and bends most behind it.
fn spread(k: usize) -> f64 {
    let v = (k - 1) as f64 / (NODES - 2) as f64;
    0.6 * v + 0.4 * v * v - 0.5
}

// Turns the angles along the path into one even arc: a body doesn't take on
// every kink of its path. The arc is the one closest to the path, and flat
// enough for a body of that size.
fn arc(path: &[f64; NODES], size: f64) -> [f64; NODES] {
    let n = (NODES - 1) as f64;
    let middle = path[1..].iter().sum::<f64>() / n;
    let center = (1..NODES).map(spread).sum::<f64>() / n;
    let (mut turn, mut norm) = (0.0, 0.0);
    for (k, a) in path.iter().enumerate().skip(1) {
        let at = spread(k) - center;
        turn += at * (a - middle);
        norm += at * at;
    }
    let most = BEND / size.sqrt();
    let bend = most * libm::tanh(turn / norm / most);
    std::array::from_fn(|k| middle + bend * (spread(k.max(1)) - center))
}

// The spine of a dolphin on the panel, from the beak to the flukes. ang[k]
// points from joint k towards the head.
pub struct Spine {
    pub at: [Point; NODES],
    pub ang: [f64; NODES],
    len: f64,
}

impl Spine {
    // vis is how far the water has passed the pod.
    pub fn new(d: &Dolphin, vis: f64) -> Spine {
        let seg = d.len() / (NODES - 1) as f64;
        let mut at = [[0.0; 2]; NODES];
        let reach = REACH + (1.0 - REACH) * d.curl;
        let n = d.trail.walk(seg * reach, &mut at);
        // The path ran out: go on straight.
        for k in n..NODES {
            let from = if k > 1 {
                at[k - 2]
            } else {
                [at[0][0] + seg, at[0][1]]
            };
            let (dx, dy) = (at[k - 1][0] - from[0], at[k - 1][1] - from[1]);
            let dl = (dx * dx + dy * dy).sqrt();
            let (dx, dy) = if dl < 1e-9 {
                (-1.0, 0.0)
            } else {
                (dx / dl, dy / dl)
            };
            at[k] = [at[k - 1][0] + dx * seg, at[k - 1][1] + dy * seg];
        }
        let mut ang = [0.0; NODES];
        for k in 1..NODES {
            let a = libm::atan2(at[k - 1][1] - at[k][1], at[k - 1][0] - at[k][0]);
            ang[k] = if k > 1 {
                ang[k - 1] + (a - ang[k - 1] + PI).rem_euclid(TAU) - PI
            } else {
                a
            };
        }
        // Only a somersault curls up along its path.
        let arc = arc(&ang, d.size);
        for (a, even) in ang.iter_mut().zip(arc) {
            *a = even + (*a - even) * d.curl;
        }
        // The stroke of the flukes turns the joints a little, so the body
        // keeps its length.
        at[0][0] -= vis + d.ahead;
        for k in 1..NODES {
            let v = k as f64 / (NODES - 1) as f64;
            let e = ((v - 0.45) / 0.55).clamp(0.0, 1.0);
            let e = e * e * (3.0 - 2.0 * e);
            let a = ang[k] + d.amp * e * e.sqrt() * libm::sin(d.tail - 1.3 * v);
            ang[k] = a;
            at[k] = [
                at[k - 1][0] - libm::cos(a) * seg,
                at[k - 1][1] - libm::sin(a) * seg,
            ];
        }
        ang[0] = ang[1];
        Spine {
            at,
            ang,
            len: d.len(),
        }
    }

    // A point at share v along the body, off lengths from the spine towards
    // the back and behind lengths towards the tail.
    pub fn point(&self, v: f64, off: f64, behind: f64) -> Point {
        let f = v * (NODES - 1) as f64;
        let k = usize::min(NODES - 2, f as usize);
        let t = f - k as f64;
        let (p, q) = (self.at[k], self.at[k + 1]);
        let a = self.ang[k + 1];
        let (c, s) = (libm::cos(a), libm::sin(a));
        let (off, behind) = (off * self.len, behind * self.len);
        [
            p[0] + (q[0] - p[0]) * t + s * off - c * behind,
            p[1] + (q[1] - p[1]) * t - c * off - s * behind,
        ]
    }
}
