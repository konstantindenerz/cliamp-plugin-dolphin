use super::{GROOVE, Harness, TICK, check_frame, frame, load, music, start};
use crate::plugin::Status::Stopped;
use crate::state::BANDS;
use crate::theme::THEMES;
use cliamp_plugin::{Value, json};
use std::collections::HashMap;

// Every theme looks different and is found under every spelling of its name.
#[test]
fn themes() {
    let plain = frame(Value::Null);
    let mut seen = Vec::new();
    for theme in &THEMES {
        let name = theme.name;
        let got = frame(json!({"theme": name}));
        assert!(!seen.contains(&got), "theme {name} looks like another");
        assert!(got.contains("\x1b[48;2;"), "{name}: no background colors");
        check_frame(&got, 12, 60);
        seen.push(got);
    }

    let tokyo = frame(json!({"theme": "tokyonight"}));
    for name in [
        "Tokyo Night",
        "tokyo-night",
        "TOKYO_NIGHT",
        " tokyo night  # the blue one",
        "tokyonight-storm",
    ] {
        let got = frame(json!({"theme": name}));
        assert!(got == tokyo, "theme {name:?} should be tokyonight");
    }
    assert!(
        frame(json!({"theme": "sunset"})) == plain,
        "the default theme should be sunset"
    );
    for name in [
        "no such theme",
        "",
        "#58c6a2",
        "tokyo",
        "7\x1b[2J",
        "7\x1b]0;x\x07",
    ] {
        let got = frame(json!({"theme": name}));
        assert!(
            got == plain,
            "theme {name:?} should fall back to the default"
        );
    }

    // An unknown name is logged, an empty one is not.
    let warned = load(json!({"theme": "No Such Theme"})).host.warned;
    assert!(
        warned.len() == 1 && warned[0].contains("nosuchtheme"),
        "warnings for an unknown theme: {warned:?}"
    );
    let warned = load(Value::Null).host.warned;
    assert!(warned.is_empty(), "warnings without a config: {warned:?}");
}

// after returns the frame after three seconds of music and some presses.
fn after(h: &mut Harness, presses: usize) -> String {
    h.warm_up();
    for _ in 0..presses {
        h.press("ctrl+t");
    }
    h.next_frame()
}

// of returns the frame of a theme after three seconds of music.
fn of(theme: &str) -> String {
    after(&mut load(json!({"theme": theme})), 0)
}

// The theme key cycles through the themes, and the pick survives a restart.
// Between the key and the config, whichever changed last wins.
#[test]
fn theme_key() {
    let first = |h: &mut Harness| h.tick(music(GROOVE, 0.0, 1.0), 12, 60, TICK);
    for presses in 0..THEMES.len() + 2 {
        let want = &THEMES[presses % THEMES.len()];
        let mut h = load(Value::Null);
        assert!(
            after(&mut h, presses) == of(want.name),
            "{presses} presses should give the theme {}",
            want.name
        );
        if presses > 0 {
            let said = h.host.said.last().unwrap();
            assert_eq!(
                *said,
                format!("Dolphin: {}", want.title),
                "{presses} presses"
            );
        }
    }
    assert_eq!(load(Value::Null).host.keys["ctrl+t"], "Next theme");

    // The new theme shows right away, also while stopped.
    let mut h = load(Value::Null);
    h.status(Stopped);
    let before = h.tick([0.0; BANDS], 12, 60, TICK);
    h.press("ctrl+t");
    assert!(
        h.tick([0.0; BANDS], 12, 60, TICK) != before,
        "a press does not show while stopped"
    );

    // Other visualizers bind the same key. While the dolphins aren't on screen,
    // a press leaves their theme alone.
    let mut h = load(Value::Null);
    first(&mut h);
    h.host.clock += 5.0;
    h.press("ctrl+t");
    let said = &h.host.said;
    assert!(
        said.is_empty(),
        "a press off screen switched the theme: {said:?}"
    );
    // Right after switching to another visualizer, too.
    let mut h = load(Value::Null);
    first(&mut h);
    h.leave();
    h.press("ctrl+t");
    let said = &h.host.said;
    assert!(
        said.is_empty(),
        "a press right after leaving switched the theme: {said:?}"
    );
    // Back on screen, the key works again.
    h.restart();
    first(&mut h);
    h.press("ctrl+t");
    let said = &h.host.said;
    assert!(said.len() == 1, "after coming back, a press gave {said:?}");

    // The pick survives a restart.
    let again =
        |config: &Value, store: &HashMap<String, Value>| start(config.clone(), store.clone(), &[]);
    let none = Value::Null;
    let mut h = again(&none, &HashMap::new());
    first(&mut h);
    h.press("ctrl+t");
    h.press("ctrl+t");
    let store = h.host.store;
    assert!(
        store.contains_key("theme") && store.contains_key("config"),
        "the store holds {store:?}"
    );
    assert!(
        after(&mut again(&none, &store), 0) == of(THEMES[2].name),
        "the picked theme is gone after a restart"
    );
    // A config change after that wins, and a press after that wins again.
    let gruvbox = json!({"theme": "gruvbox"});
    let mut h = again(&gruvbox, &store);
    assert!(
        after(&mut h, 0) == of("gruvbox"),
        "the picked theme hides a later config change"
    );
    let mut h = again(&gruvbox, &h.host.store);
    first(&mut h);
    h.press("ctrl+t");
    assert!(
        after(&mut again(&gruvbox, &h.host.store), 0) == of("kode"), // the one after gruvbox
        "a pick made after a config change is gone after a restart"
    );
    // A pick that lost against the config stays gone, also when the config
    // goes back to the theme it had when the pick was made.
    let mut h = again(&gruvbox, &HashMap::new());
    first(&mut h);
    h.press("ctrl+t");
    let h = again(&json!({"theme": "catppuccin"}), &h.host.store);
    assert!(
        after(&mut again(&gruvbox, &h.host.store), 0) == of("gruvbox"),
        "an old pick came back when the config was set back"
    );
    // Junk in the store gives the default theme.
    for junk in [json!("no such theme"), json!(7), json!(true)] {
        let odd = HashMap::from([
            ("theme".to_string(), junk.clone()),
            ("config".to_string(), json!("")),
        ]);
        assert!(
            after(&mut again(&none, &odd), 0) == of("sunset"),
            "{junk} in the store should give the default theme"
        );
    }

    // Without the key the picture still runs.
    let mut h = start(Value::Null, HashMap::new(), &["ctrl+t"]);
    assert!(h.host.keys.is_empty(), "bound {:?}", h.host.keys);
    assert_eq!(h.host.warned.len(), 1, "warnings: {:?}", h.host.warned);
    check_frame(&first(&mut h), 12, 60);
}

// `cliamp plugins call dolphin theme [name]` sets a theme or lists them.
#[test]
fn theme_command() {
    let mut h = load(Value::Null);
    h.warm_up();
    // The shell hands over the words of the name one by one.
    assert_eq!(h.call("theme", &["Tokyo", "Night"]), "Tokyo Night");
    assert!(
        h.next_frame() == of("tokyonight"),
        "the command did not set the theme"
    );
    assert_eq!(h.host.said, ["Dolphin: Tokyo Night"]);
    let list = h.call("theme", &[]);
    assert!(
        list.contains("* Tokyo Night") && list.contains("  Sunset"),
        "the command listed\n{list}"
    );
    assert_eq!(list.lines().count(), THEMES.len(), "themes in the list");
    // An unknown name is named, above the list.
    let unknown = h.call("theme", &["no", "such", "theme"]);
    assert_eq!(unknown, format!("unknown theme: no such theme\n{list}"));
}
