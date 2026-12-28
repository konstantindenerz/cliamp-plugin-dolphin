# cliamp-plugin-dolphin

A music visualizer for [cliamp](https://github.com/bjarneo/cliamp): dolphins that leap to the beat, like on the screens of old car stereos, drawn with Braille dots.

https://github.com/user-attachments/assets/2e8a002d-7529-4f58-b3ec-1977b25a10d8

## Features

- Three dolphins take turns leaping, one every four beats
- The camera moves with every beat
- A snare lights up the spray
- The water line follows the spectrum
- In a break they dive
- On a drop they all leap, one with a somersault
- 7 themes

## Requirements

- cliamp 3 or newer
- A font with Braille characters
- A terminal with true color

The last Lua version for older cliamps is commit `1b5aa73`.

## Install

```sh
cliamp plugins install konstantindenerz/cliamp-plugin-dolphin
```

This downloads the prebuilt `dolphin.wasm`, no Rust needed. Remove it with `cliamp plugins remove dolphin`.

## Usage

| Key      | Action                       |
| -------- | ---------------------------- |
| `v`      | Next visualizer              |
| `Ctrl+V` | Pick a visualizer            |
| `V`      | Full screen                  |
| `Ctrl+T` | Next theme, while it's shown |

Press `v` until you get to `Dolphin`. It looks best in full screen. To start with it, set `visualizer = "Dolphin"` in `~/.config/cliamp/config.toml`.

`Ctrl+T` needs the `keymap` permission, which cliamp asks you about on install. It's the only one the plugin uses.

## Themes

| `sunset` | `night` | `lagoon` |
| --- | --- | --- |
| ![sunset](assets/themes/sunset.png) | ![night](assets/themes/night.png) | ![lagoon](assets/themes/lagoon.png) |
| **`tokyo-night`** | **`catppuccin`** | **`gruvbox`** |
| ![tokyo-night](assets/themes/tokyonight.png) | ![catppuccin](assets/themes/catppuccin.png) | ![gruvbox](assets/themes/gruvbox.png) |
| **`kode`** | | |
| ![kode](assets/themes/kode.png) | | |

`sunset` is the default. Switch with `Ctrl+T`, run `cliamp setup dolphin`, or edit `~/.config/cliamp/config.toml`:

```toml
[plugins.dolphin]
theme = "night"
```

## Building

You need Rust and the cliamp 3 CLI.

```sh
cargo test
make check     # tests, build dolphin.wasm, run it in the cliamp test host
make install
```

Errors go to `~/.config/cliamp/plugins.log`.

## License

MIT
