use crate::draw::Canvas;
use crate::state::{BANDS, State, TICK, View};
use crate::theme::{self, Colors, THEMES};
use cliamp_plugin::Value;

pub const FRAME: f64 = 0.05; // s between two frames, when the clock is no help
const MAX_GAP: f64 = 0.25; // a longer wait is a pause, not a slow frame
const MAX_STEPS: usize = 4;
// A paused cliamp renders every 200 ms, later every 1.5 s. The picture
// slows to a stop in that time, at most this far per frame.
const PAUSE_GAP: f64 = 0.25;
const PAUSE_STEPS: usize = 10;
const DRAW_GAP: f64 = 0.04; // cliamp shows 20 frames a second

// What the plugin asks of cliamp. The tests bring their own.
pub trait Host {
    fn now(&mut self) -> f64; // s
    fn warn(&mut self, text: &str);
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Status {
    Playing,
    Paused,
    Stopped,
}

pub struct Plugin {
    pub status: Status,
    pub s: State,
    pub canvas: Canvas,
    colors: Colors,

    last_at: Option<f64>,
    last_frame: Option<u64>,
    backlog: f64,         // s of playback not yet run as ticks
    text: Option<String>, // the last frame drawn
    text_rows: usize,
    text_cols: usize,
    dirty: bool,
    drawn_at: f64,
}

impl Plugin {
    pub fn new(host: &mut impl Host, config: &Value) -> Plugin {
        let name = config["theme"].as_str().unwrap_or_default();
        let theme = theme::find_theme(name).unwrap_or_else(|unknown| {
            if !unknown.is_empty() {
                host.warn(&format!(
                    "unknown theme {unknown}, using {}",
                    THEMES[0].name
                ));
            }
            &THEMES[0]
        });
        Plugin {
            status: Status::Playing,
            s: State::new(View::START),
            canvas: Canvas::new(),
            colors: theme::apply_theme(theme),
            last_at: None,
            last_frame: None,
            backlog: 0.0,
            text: None,
            text_rows: 0,
            text_cols: 0,
            dirty: true,
            drawn_at: 0.0,
        }
    }

    pub fn init(&mut self) {
        self.s = State::new(self.s.view);
        self.text_rows = 0;
        self.text_cols = 0;
        self.last_at = None;
        self.last_frame = None;
        self.backlog = 0.0;
        self.dirty = true;
    }

    pub fn render(
        &mut self,
        host: &mut impl Host,
        bands: &[f64; BANDS],
        frame: u64,
        rows: usize,
        cols: usize,
    ) -> &str {
        if rows == 0 || cols == 0 {
            return "";
        }

        let now = host.now();
        if rows != self.text_rows || cols != self.text_cols {
            self.canvas.resize(rows, cols);
            self.s.refit(View::new(rows, cols));
            self.text = None;
            self.text_rows = rows;
            self.text_cols = cols;
        }
        let paused = self.status == Status::Paused;
        if self.status == Status::Stopped {
            self.s.playing = false;
            self.last_at = None;
        } else if paused || self.last_frame != Some(frame) {
            // cliamp also renders between its ticks, on a key press for
            // example. The bands are only new with a new frame number, which
            // a pause holds.
            // The clock of cliamp counts whole milliseconds, so two renders
            // can share one. That is no time, not a break.
            let mut dt = self.last_at.map_or(FRAME, |at| now - at);
            let mut most = MAX_STEPS;
            if paused {
                dt = if dt > 0.0 { dt.min(PAUSE_GAP) } else { FRAME };
                most = PAUSE_STEPS;
            } else if !(0.0..=MAX_GAP).contains(&dt) {
                dt = FRAME;
                self.s.playing = false;
            }
            self.last_at = Some(now);
            self.last_frame = Some(frame);
            self.backlog += dt;
            let steps = usize::min(most, ((self.backlog + 1e-6) / TICK) as usize);
            self.backlog -= steps as f64 * TICK;
            if self.backlog > TICK {
                self.backlog = 0.0;
            }
            let mut moved = false;
            if paused {
                for _ in 0..steps {
                    moved |= self.s.rest();
                }
            } else if steps > 0 {
                self.s.play(bands, steps);
                moved = true;
            }
            self.dirty |= moved;
        }

        if self.text.is_none() || self.dirty && now - self.drawn_at >= DRAW_GAP {
            self.text = Some(self.canvas.draw(&self.s, &self.colors));
            self.dirty = false;
            self.drawn_at = now;
        }
        self.text.as_deref().expect("drawn above")
    }
}
