//! Dolphin: a pod of dolphins at the water line, drawn with Braille dots.
mod body;
mod draw;
mod music;
mod state;
mod swim;
mod tempo;
mod theme;

use cliamp_plugin::{Frame, Reply, Value, plugin};

fn handle(_: &str, _: &Value) -> Reply {
    Ok(Value::Null)
}

// An empty panel for now.
fn draw(frame: &Frame) -> Vec<u8> {
    let line = "\u{2800}".repeat(frame.cols);
    vec![line; frame.rows].join("\n").into_bytes()
}

plugin!(handle, draw);
