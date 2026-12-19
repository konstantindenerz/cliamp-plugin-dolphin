pub const RESET: &str = "\x1b[0m";

// Red, green and blue from 0 to 255. A mix of two colors lies between them.
pub type Rgb = [f64; 3];

// A color packed into 6 bits per channel, so close shades share one escape
// sequence.
pub type Key = u32;

pub fn key(c: Rgb) -> Key {
    // 255 / 4 rounds up to 64, which would spill into the next channel.
    let [r, g, b] = c.map(|v| (v.clamp(0.0, 255.0) / 4.0 + 0.5).floor().min(63.0) as Key);
    (r * 64 + g) * 64 + b
}

pub fn channels(k: Key) -> [u32; 3] {
    [k >> 12, k >> 6 & 63, k & 63].map(|v| ((f64::from(v) * 4.05) as u32).min(255))
}

pub fn mix(a: Rgb, b: Rgb, t: f64) -> Rgb {
    [0, 1, 2].map(|i| a[i] + (b[i] - a[i]) * t)
}

// Whitespace as config values know it, the vertical tab included.
pub fn space(c: char) -> bool {
    matches!(c, ' ' | '\t'..='\r')
}

#[derive(Clone, Copy, PartialEq)]
pub enum Sun {
    Stripes, // bands that open towards the bottom
    Moon,    // with stars around it
    Plain,
}

pub struct Theme {
    pub name: &'static str,
    pub title: &'static str,
    pub sun: Sun,
}

// The themes, in the order the theme key cycles through.
pub static THEMES: [Theme; 7] = [
    Theme::new("sunset", "Sunset", Sun::Stripes),
    Theme::new("night", "Night", Sun::Moon),
    Theme::new("lagoon", "Lagoon", Sun::Plain),
    Theme::new("tokyonight", "Tokyo Night", Sun::Stripes),
    Theme::new("catppuccin", "Catppuccin", Sun::Stripes),
    Theme::new("gruvbox", "Gruvbox", Sun::Stripes),
    Theme::new("kode", "Kode", Sun::Stripes),
];

// What each color is in each theme. back is the terminal background the
// theme is made for.
#[rustfmt::skip]
pub const COLORS: [(&str, [u32; 7]); 13] = [
    //          sunset    night     lagoon    tokyo     catppuccin gruvbox  kode
    ("sky",     [0x1e0b45, 0x040a1f, 0x1468b8, 0x16161e, 0x181825, 0x1d2021, 0x140c2c]),
    ("horizon", [0xff7a59, 0x1f3f78, 0xa6ecff, 0xbb9af7, 0xcba6f7, 0xd65d0e, 0x9375ee]),
    ("sun",     [0xffd36b, 0xeef3ff, 0xfff6c2, 0xe0af68, 0xf9e2af, 0xfabd2f, 0xdeee75]),
    ("sun2",    [0xff4f8b, 0xb9c8ff, 0xffc95c, 0xf7768e, 0xf38ba8, 0xfb4934, 0xee75d2]),
    ("sea",     [0x3b1f73, 0x0f2852, 0x1bb3c4, 0x24283b, 0x313244, 0x3c3836, 0x1d6b5a]),
    ("deep",    [0x060c24, 0x020611, 0x032c40, 0x0f0f17, 0x11111b, 0x1d2021, 0x02120e]),
    ("dolphin", [0x9fb6dd, 0x8aa6d4, 0x2f5a78, 0x7dcfff, 0x89dceb, 0x83a598, 0x8fd8c0]),
    ("belly",   [0xeef3ff, 0xdfe9ff, 0xe2f8ff, 0xc0caf5, 0xcdd6f4, 0xebdbb2, 0xf0fff9]),
    ("foam",    [0xc9f6ff, 0xbfe6ff, 0xffffff, 0xc0caf5, 0xcdd6f4, 0xebdbb2, 0xc8f5e6]),
    ("hot",     [0xffffff, 0xffffff, 0xffffff, 0xffffff, 0xffffff, 0xfbf1c7, 0xffffff]),
    ("drop",    [0x62f7ff, 0xb38cff, 0xff5fa8, 0x9ece6a, 0xa6e3a1, 0xb8bb26, 0xdeee75]),
    ("grid",    [0xff4fd8, 0x4f8bff, 0xffffff, 0xbb9af7, 0xf5c2e7, 0xfe8019, 0x9375ee]),
    ("back",    [0x0a0612, 0x02040a, 0x001018, 0x1a1b26, 0x1e1e2e, 0x282828, 0x000000]),
];

impl Theme {
    const fn new(name: &'static str, title: &'static str, sun: Sun) -> Theme {
        Theme { name, title, sun }
    }

    // Its color of that key.
    fn color(&self, key: &str) -> Rgb {
        let column = THEMES.iter().position(|theme| theme.name == self.name);
        let row = COLORS.iter().find(|(known, _)| *known == key);
        rgb(row.expect("a color key").1[column.expect("one of the themes")])
    }
}

// The theme of that exact name.
pub fn known(name: &str) -> Option<&'static Theme> {
    THEMES.iter().find(|theme| theme.name == name)
}

// "Tokyo Night", "tokyo-night" and "tokyonight" all match, and so does a
// name with a suffix like "catppuccin-mocha". Without a match it returns the
// normalized name.
pub fn find_theme(name: &str) -> Result<&'static Theme, String> {
    let name = name.to_ascii_lowercase();
    // cliamp only strips a trailing "# comment" from quoted values, so the
    // rest behind the name is ignored.
    let name: String = name
        .chars()
        .take_while(|&c| c.is_ascii_alphanumeric() || space(c) || c == '_' || c == '-')
        .filter(char::is_ascii_alphanumeric)
        .collect();
    if let Some(theme) = known(&name) {
        return Ok(theme);
    }
    for theme in &THEMES {
        if theme.name.len() < name.len() && name.starts_with(theme.name) {
            return Ok(theme);
        }
    }
    Err(name)
}

// The colors the picture is drawn in.
pub struct Colors {
    pub style: Sun,
    pub sky: Rgb,
    pub horizon: Rgb,
    pub sun: Rgb,
    pub sun2: Rgb, // its lower half
    pub sea: Rgb,
    pub deep: Rgb,
    pub dolphin: Rgb,
    pub belly: Rgb,
    pub foam: Rgb,
    pub hot: Rgb,  // glints
    pub drop: Rgb, // what everything turns to on a drop
    pub grid: Rgb,
    pub back: Rgb,
}

fn rgb(hex: u32) -> Rgb {
    [hex >> 16, hex >> 8 & 255, hex & 255].map(f64::from)
}

pub fn apply_theme(theme: &Theme) -> Colors {
    let color = |key: &str| theme.color(key);
    Colors {
        style: theme.sun,
        sky: color("sky"),
        horizon: color("horizon"),
        sun: color("sun"),
        sun2: color("sun2"),
        sea: color("sea"),
        deep: color("deep"),
        dolphin: color("dolphin"),
        belly: color("belly"),
        foam: color("foam"),
        hot: color("hot"),
        drop: color("drop"),
        grid: color("grid"),
        back: color("back"),
    }
}
