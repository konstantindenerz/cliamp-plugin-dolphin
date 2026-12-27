// These write pictures and recordings to look at, instead of checking
// anything. Each needs its environment variable.
use super::{PX, Rgb, TICK, load, picture, save, song, with_drop};
use crate::theme::{COLORS, THEMES};
use cliamp_plugin::{Value, json};
use std::env;
use std::fs;
use std::path::PathBuf;

// The terminal background a theme is made for.
fn back(theme: usize) -> Rgb {
    let (_, colors) = COLORS[COLORS.len() - 1];
    let c = colors[theme];
    [(c >> 16) as u8, (c >> 8) as u8, c as u8]
}

// With SHOTS=dir this writes PNGs of a few frames, to check the picture
// without cliamp: the groove, the break, a drop and a few sizes.
#[test]
#[ignore]
fn shots() {
    let Some(dir) = env::var_os("SHOTS").map(PathBuf::from) else {
        return;
    };
    fs::create_dir_all(&dir).unwrap();
    // The size of the panel and the seconds into the track.
    let runs: [(usize, usize, &[f64]); 6] = [
        (
            40,
            140,
            &[
                4.0, 8.0, 12.0, 12.5, 13.0, 18.0, 25.0, 28.6, 29.2, 29.6, 30.0, 30.4, 31.0, 32.0,
            ],
        ),
        (5, 60, &[19.0, 29.5]),
        (7, 80, &[4.0, 19.0, 26.0, 29.5]),
        (8, 200, &[19.0]),
        (20, 120, &[19.0, 29.5]),
        (90, 300, &[19.0, 29.5]),
    ];
    for (rows, cols, at) in runs {
        let mut h = load(Value::Null);
        let mut next = 0;
        for (i, bands) in with_drop(10.0).into_iter().enumerate() {
            let out = h.tick(bands, rows, cols, TICK);
            if next < at.len() && i as f64 * TICK >= at[next] - 1e-9 {
                let name = format!("{rows}x{cols}-{:04.1}.png", at[next]);
                let pixels = picture(&out, rows, cols, back(0));
                save(&dir.join(name), &pixels, cols * 2 * PX);
                next += 1;
            }
        }
    }
}

// With THEMES=dir this writes the theme screenshots of the README.
#[test]
#[ignore]
fn gallery() {
    let Some(dir) = env::var_os("THEMES").map(PathBuf::from) else {
        return;
    };
    fs::create_dir_all(&dir).unwrap();
    let (rows, cols) = (34, 100);
    for (i, theme) in THEMES.iter().enumerate() {
        let mut h = load(json!({"theme": theme.name}));
        let mut out = String::new();
        for bands in song(&[(20.1, 1.0)]) {
            out = h.tick(bands, rows, cols, TICK);
        }
        let pixels = picture(&out, rows, cols, back(i));
        save(
            &dir.join(format!("{}.png", theme.name)),
            &pixels,
            cols * 2 * PX,
        );
    }
}
