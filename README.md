# cliamp-plugin-dolphin

A music visualizer plugin for [cliamp](https://github.com/bjarneo/cliamp): a pod of dolphins at the water line, like the dolphin screens of old car stereos. It is drawn with Braille dots, sky and sea are a background tint behind them.

The panel shows the sea from the side, half sky and half water, with a striped sunset sun on the horizon and a neon grid for the floor of the sea. The camera travels right all the time, and the clouds, the islands on the horizon with their palms, the waves, the bubbles, the streaks in the water and the lines of the grid pass by at their own speed. The pod has depth: one large dolphin in front, swimming deep, and smaller ones further back close under the surface. They swim along with the camera:

- their flukes beat in step with the beat. Faster music makes everything that passes by faster: the camera, the waves, the grid and the dolphins through the water
- on every fourth beat the next dolphin leaps, timed so it breaks the surface on the beat and lands on one
- the scene moves on the beat: every beat brings the floor one line closer and gives the camera a small shove that eases out before the next. The water line heaves, the sun and the grid light up, and the stripes of the sun move on a step. The picture itself stays still. Slow music like lo-fi drives all of it gently, fast music hard
- a snare lights up the spray and the far edge of the grid
- a hi-hat makes the glitter under the sun and the light on the backs of the dolphins flash
- the water line follows the spectrum, bass on the left and highs on the right, and the reflection of the sun is the equalizer of a car stereo: one broken line per band, as long as the band is loud
- in a break the camera and the grid slow down and the pod dives and glides. When the music builds up again they hop on every beat
- the lines of the grid across the floor bend with the spectrum
- a drop makes all of them leap, one an eighth of a beat after the other, and the middle-sized one turns a somersault. The sun flares, the whole surface throws up spray and the scene turns to the drop color for a few seconds

The body of a dolphin is a chain of joints that follows the path of its head, so it arches through a leap by itself. In the air a dolphin goes faster through the water, so even a high leap is a wide arc and not a hairpin the body would fold over. The big one in front keeps its speed into the water, goes straight down to its depth and levels out there in one curve. Above the water a dolphin is bright and warm, under it cooler and a little wavy. Each one has a soft glow behind it, and the scene stays out of the dolphins, so they are clean against the waves and the grid.

## Install

```sh
cliamp plugins install konstantindenerz/cliamp-plugin-dolphin
```

Start cliamp and press `v` until you get to `Dolphin`, or pick it with `Ctrl+V`. `V` toggles full screen. To start with it, set `visualizer = "Dolphin"` in `config.toml`.

To uninstall:

```sh
cliamp plugins remove dolphin
```

## Themes

`Ctrl+T` switches to the next theme. The status bar shows its name and the choice is remembered. The key also shows up in the `Ctrl+K` list. It only works while the dolphins are on screen, so other visualizers can use the same key.

| Theme         |                                                  |
| ------------- | ------------------------------------------------ |
| `sunset`      | violet sky, orange horizon, striped sun          |
| `night`       | dark blue, a moon and stars                      |
| `lagoon`      | bright blue sky, turquoise water, a plain sun    |
| `tokyonight`  | Tokyo Night                                      |
| `catppuccin`  | Catppuccin Mocha                                 |
| `gruvbox`     | Gruvbox dark                                     |
| `kode`        | black, violet and green                          |

`sunset` is the default. You can also set the theme in `~/.config/cliamp/config.toml`:

```toml
[plugins.dolphin]
theme = "night"
```

Spelling is flexible: `Tokyo Night`, `tokyo_night` and `tokyonight` all work, as do `catppuccin-mocha` and `gruvbox-dark`. An unknown name gives you the default theme and a warning in `~/.config/cliamp/plugins.log`. Between the key and the config, whichever you changed last wins.

From a shell, `cliamp plugins call Dolphin theme night` switches the theme in the running player. Without a name it lists the themes.

The key needs the `keymap` permission, which `cliamp plugins install` and `cliamp plugins trust` show you. It is the only permission the plugin asks for.

## Configuration

Nothing is required. These are the optional keys with their defaults:

```toml
[plugins.dolphin]
theme = "sunset"
# Key that switches the theme, "off" for none.
theme_key = "ctrl+t"
# Delay the reaction by this much if the dolphins are ahead of the sound.
delay_ms = 0
# How strongly the beat shows: 0 is off, 2 is double.
pulse = 1
# The display of a car stereo at the bottom: spectrum, tempo, drop light.
hud = "off"
```

To build your own theme, override any of these colors. The values here are the ones of `sunset`:

```toml
[plugins.dolphin]
sky = "#1e0b45"     # top of the sky
horizon = "#ff7a59" # sky at the horizon
sun = "#ffd36b"     # top of the sun
sun2 = "#ff4f8b"    # bottom of the sun
sea = "#3b1f73"     # water at the surface
deep = "#060c24"    # water at the bottom
dolphin = "#9fb6dd" # the dolphins
belly = "#eef3ff"   # their bellies
foam = "#c9f6ff"    # the water line, spray and bubbles
hot = "#ffffff"     # flashes
drop = "#62f7ff"    # the drop color
grid = "#ff4fd8"    # the neon grid on the floor of the sea
back = "#0a0612"    # terminal background
```

Set `back` to your terminal background. Sky and sea are background colors somewhere between it and their own color, and faint dots fade into it. The colors need a terminal with 24-bit color. The `#` of a color may be left out.

## Notes

- The beat detection is the one of [Jellyfish](https://github.com/konstantindenerz/cliamp-plugin-jellyfish) and [Hack the Gibson](https://github.com/konstantindenerz/cliamp-plugin-hack-the-gibson). The tempo is folded into 85 to 170 BPM, or 55 to 110 BPM for calm music, so drum and bass at 174 BPM shows as 87. Where half the beat repeats about as well as the beat, the scene still moves on every beat. Under a loud, steady bass like the 808s of trap and phonk, the kicks help to find where the beat is, and the tempo holds through a break.
- Drum detection works best with a cliamp that hands plugins the audio as it plays ([bjarneo/cliamp#738](https://github.com/bjarneo/cliamp/pull/738)). With an older one the reactions come early; `delay_ms = 175` lines them up.
- Your terminal font needs the Braille block (U+2800 to U+28FF).
- cliamp draws a plugin 20 times a second and gives it 50 ms per frame. A full-screen frame takes about 23 ms at 300x90 on an Apple M-series CPU, 9 ms at 110x34. If frames get slower than 35 ms, the plugin draws less detail to keep up and brings it back once there is room again. The sun always stays.
- A flat panel zooms in on the water line, a tall one shows the whole sky. It looks best in full screen. When the panel changes size, every dolphin keeps its place.
- When playback is paused everything slows down to a stop within a second, and the picture stands still until you play on.

## Development

```sh
cp dolphin.lua ~/.config/cliamp/plugins/
cliamp plugins trust dolphin
```

cliamp loads plugins on startup and wants the trust step again after every edit. Errors end up in `~/.config/cliamp/plugins.log`.

The tests run the plugin in gopher-lua, the Lua VM cliamp uses, against a fake of the cliamp API:

```sh
cd test && go test ./...
```

`go test -short` skips the time budget of a full-screen frame. `test/testdata/bands` contains what cliamp's spectrum analysis makes of synthetic drum tracks; the tests check that the plugin finds the tempo in them.

To look at the picture without cliamp:

```sh
go test -run TestShots -shots=/tmp/shots   # frames at several sizes as PNGs
go test -bench FullScreen                  # time of a full-screen frame
```

## License

MIT
