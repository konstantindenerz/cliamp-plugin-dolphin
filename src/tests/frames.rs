use super::{Harness, TICK, load, song, with_drop};
use crate::plugin::Status::{Paused, Playing, Stopped};
use crate::state::BANDS;
use crate::theme::THEMES;
use cliamp_plugin::{Value, json};
use std::collections::HashMap;
use std::fmt::Write;
use std::{env, fs, iter, thread};

const GOLDEN: &str = "tests/data/frames.txt";

// FNV-1a over the frames, each followed by a 0.
struct Sum(u64);

impl Sum {
    fn add(&mut self, frame: &str) {
        for byte in frame.bytes().chain(iter::once(0)) {
            self.0 = (self.0 ^ u64::from(byte)).wrapping_mul(0x100000001b3);
        }
    }
}

// A scene in a panel of a size, on its way to a hash.
struct Run {
    h: Harness,
    sum: Sum,
    rows: usize,
    cols: usize,
}

impl Run {
    fn tick(&mut self, bands: [f64; BANDS], dt: f64) {
        let out = self.h.tick(bands, self.rows, self.cols, dt);
        self.sum.add(&out);
    }

    fn play(&mut self, bands: &[[f64; BANDS]]) {
        for b in bands {
            self.tick(*b, TICK);
        }
    }
}

fn groove(run: &mut Run) {
    run.play(&song(&[(14.0, 1.0)]));
}

// A break and the drop after it.
fn drop(run: &mut Run) {
    run.play(&with_drop(6.0));
}

// A pause and a stop.
fn breaks(run: &mut Run) {
    let track = song(&[(5.0, 1.0), (4.0, 0.3), (9.0, 1.0)]);
    run.play(&track[..100]);
    run.h.status(Paused);
    for _ in 0..12 {
        run.tick(track[100], 0.2);
    }
    run.tick(track[100], 1.5);
    run.h.status(Playing);
    run.play(&track[100..180]);
    run.h.status(Stopped);
    for _ in 0..4 {
        run.tick([0.0; BANDS], 0.2);
    }
    run.h.status(Playing);
    run.play(&track[180..]);
}

fn short(run: &mut Run) {
    run.play(&song(&[(4.0, 1.0)]));
}

type Scene = fn(&mut Run);

// A scene to hash, with the config and the panel.
struct Take {
    name: String,
    config: Value,
    scene: Scene,
    rows: usize,
    cols: usize,
}

// Golden test: one hash per scene and panel size, and one per theme. Run
// with UPDATE=1 after a change that is supposed to alter the picture.
#[test]
fn frames() {
    let update = env::var_os("UPDATE").is_some();
    let golden = fs::read_to_string(GOLDEN).unwrap_or_default();
    let want: HashMap<&str, &str> = golden
        .lines()
        .filter_map(|line| line.split_once(": "))
        .collect();

    let mut takes = Vec::new();
    let scenes: [(&str, Scene); 3] = [("groove", groove), ("drop", drop), ("breaks", breaks)];
    for (name, scene) in scenes {
        for (rows, cols) in [(7, 80), (12, 60), (40, 140)] {
            takes.push(Take {
                name: name.to_string(),
                config: Value::Null,
                scene,
                rows,
                cols,
            });
        }
    }
    for theme in &THEMES {
        takes.push(Take {
            name: format!("theme {}", theme.name),
            config: json!({"theme": theme.name}),
            scene: short,
            rows: 20,
            cols: 90,
        });
    }

    let got: Vec<(String, String)> = thread::scope(|scope| {
        let runs: Vec<_> = takes
            .into_iter()
            .map(|take| {
                scope.spawn(move || {
                    let mut run = Run {
                        h: load(take.config),
                        sum: Sum(0xcbf29ce484222325),
                        rows: take.rows,
                        cols: take.cols,
                    };
                    (take.scene)(&mut run);
                    (
                        format!("{} {}x{}", take.name, take.cols, take.rows),
                        format!("{:016x}", run.sum.0),
                    )
                })
            })
            .collect();
        runs.into_iter().map(|run| run.join().unwrap()).collect()
    });

    let mut recorded = String::new();
    let mut wrong = String::new();
    for (key, hash) in got {
        writeln!(recorded, "{key}: {hash}").unwrap();
        let want = want.get(key.as_str()).copied().unwrap_or("none");
        if hash != want {
            writeln!(wrong, "{key}: hash {hash}, want {want}").unwrap();
        }
    }
    if update {
        fs::write(GOLDEN, recorded).unwrap();
    } else {
        assert!(wrong.is_empty(), "\n{wrong}");
    }
}
