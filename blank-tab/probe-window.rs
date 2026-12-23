#[path = "common/mod.rs"]
mod common;

use ardia_state::actions::{Action, GroupPatch, NewTab};
use ardia_state::ids::{GroupId, TabId, WindowId};
use ardia_state::state::BrowserState;
use common::{World, reloaded};

const PAGE: &str = "https://found.example/page";
const EARLIER: &str = "https://earlier.example/";
const NORMAL: &str = "https://normal.example/";

fn open_with(state: &BrowserState, url: &str) -> usize {
    state.tabs.values().filter(|t| t.url == url).count()
}

fn copy_in(w: &World, tab: &TabId, window: &WindowId) -> TabId {
    let key = w.state.tabs[tab].pin_key().to_owned();
    w.state
        .tabs
        .values()
        .find(|t| t.window_id == *window && t.pin_key() == key)
        .map(|t| t.id.clone())
        .expect("a copy")
}

fn places(value: &serde_json::Value, at: &str, label: &str) {
    match value {
        serde_json::Value::String(text) if text.contains(PAGE) => {
            println!("PLACE {label}: {at} = {text}");
        }
        serde_json::Value::Array(items) => {
            for (i, item) in items.iter().enumerate() {
                places(item, &format!("{at}[{i}]"), label);
            }
        }
        serde_json::Value::Object(fields) => {
            for (key, item) in fields {
                if key.contains(PAGE) {
                    println!("PLACE {label}: key {at}.{key}");
                }
                places(item, &format!("{at}.{key}"), label);
            }
        }
        _ => {}
    }
}

fn reopen(w: &mut World) {
    let groups: Vec<_> = w
        .state
        .closed
        .deleted_groups
        .iter()
        .map(|g| g.id.clone())
        .collect();
    for id in groups {
        let _ = w.try_act(Action::RestoreClosed { id, window: None });
    }
    for _ in 0..8 {
        let _ = w.try_act(Action::ReopenClosed { window: None });
    }
}

fn pinned_group(w: &mut World, tabs: Vec<TabId>) -> GroupId {
    let group = w
        .act(Action::CreateGroup {
            tabs,
            name: "G".into(),
        })
        .group
        .unwrap();
    w.act(Action::UpdateGroup {
        group: group.clone(),
        patch: GroupPatch {
            pinned: Some(true),
            ..GroupPatch::default()
        },
    });
    group
}

fn at_state(w: &mut World, tab: &TabId, page: &str) {
    match page {
        "asleep" => {
            w.act(Action::SleepTabs {
                tabs: vec![tab.clone()],
            });
        }
        "restarted" => w.state = reloaded(&w.state, w.now + 1),
        _ => {}
    }
}

fn two_windows(share: bool, normal: bool, first: Option<&str>) -> (World, WindowId, WindowId, TabId) {
    let mut w = World::new();
    let one = w.open();
    w.set_setting("shareTabsAcrossWindows", share);
    w.open_tab(&one, "https://rest.example/");
    let seed = w.open_tab(&one, if normal { NORMAL } else { "https://seed.example/" });
    let group = pinned_group(&mut w, vec![seed.clone()]);
    let two = w.open();
    let key = w.state.groups[&group].pin_key().to_owned();
    let in_two = w
        .state
        .groups
        .values()
        .find(|g| g.window_id == two && g.pin_key() == key)
        .map(|g| g.id.clone())
        .expect("the group in window 2");
    let tab = w
        .act(Action::NewTab {
            window: two.clone(),
            tab: NewTab {
                url: first.map(str::to_owned),
                ..NewTab::default()
            },
        })
        .tab
        .unwrap();
    w.act(Action::AddToGroup {
        group: in_two,
        tabs: vec![tab.clone()],
    });
    if !normal {
        let seed_in_two = copy_in(&w, &seed, &two);
        w.act(Action::ForgetTabs {
            tabs: vec![seed_in_two, seed],
        });
    }
    (w, one, two, tab)
}

#[test]
fn closing_the_window_that_has_the_page() {
    for share in [false, true] {
        for normal in [false, true] {
            for page in ["loaded", "asleep", "restarted"] {
                for (label, first, then) in [
                    ("blank in window 1", None, Some(PAGE)),
                    ("control: same address in both", Some(PAGE), None),
                    ("control: earlier address in window 1", Some(EARLIER), Some(PAGE)),
                ] {
                    let (mut w, one, two, tab) = two_windows(share, normal, first);
                    if let Some(url) = then {
                        w.act(Action::Navigate {
                            tab: tab.clone(),
                            input: url.into(),
                        });
                    }
                    let left = copy_in(&w, &tab, &one);
                    let before = w.state.tabs[&left].url.clone();
                    at_state(&mut w, &tab, page);
                    let refused = w
                        .try_act(Action::CloseWindow { window: two })
                        .err()
                        .map(|e| e.to_string());
                    let after = w
                        .state
                        .tabs
                        .get(&left)
                        .map_or("GONE".to_owned(), |t| format!("{:?}", t.url));
                    let open = open_with(&w.state, PAGE);
                    let again = reloaded(&w.state, w.now + 1);
                    if page == "loaded" && !share && !normal {
                        places(&again.to_session_value(), "", label);
                    }
                    let saved = again.to_session_value().to_string().contains(PAGE);
                    reopen(&mut w);
                    let back = open_with(&w.state, PAGE);
                    let verdict = if open > 0 {
                        "open"
                    } else if back > 0 {
                        "comes back"
                    } else if saved {
                        "SAVED BUT NOT BACK"
                    } else {
                        "LOST"
                    };
                    println!(
                        "WINDOW share={} normal={} {page}, {label}: {verdict} | window 1 {before:?} -> {after}, reopened {back}, refused {refused:?}",
                        u8::from(share),
                        u8::from(normal),
                    );
                }
            }
        }
    }
}

fn show(w: &World, what: &str) {
    println!("REOPEN   {what}");
    for window in w.state.windows.values() {
        let tabs: Vec<String> = window
            .tab_ids
            .iter()
            .map(|id| {
                let t = &w.state.tabs[id];
                let group = w.state.group_of(id.as_str());
                let place = match group {
                    Some(g) if g.pinned => "in pinned group",
                    Some(_) => "in group",
                    None => "alone",
                };
                format!("{:?} {place}, page {}", t.url, t.page.has_page())
            })
            .collect();
        println!("REOPEN     {}: {}", window.id, tabs.join(" | "));
    }
}

#[test]
fn reopening_a_group_whose_page_stayed_open() {
    for (label, first) in [("blank in window 1", None), ("ordinary", Some(PAGE))] {
        for action in ["DeleteGroup", "CloseGroup"] {
            let mut w = World::new();
            let one = w.open();
            w.open_tab(&one, "https://rest.example/");
            let tab = w
                .act(Action::NewTab {
                    window: one.clone(),
                    tab: NewTab {
                        url: first.map(str::to_owned),
                        ..NewTab::default()
                    },
                })
                .tab
                .unwrap();
            let group = pinned_group(&mut w, vec![tab.clone()]);
            let two = w.open();
            let copy = copy_in(&w, &tab, &two);
            if first.is_some() {
                w.act(Action::ActivateTab { tab: copy.clone() });
            } else {
                w.act(Action::Navigate {
                    tab: copy.clone(),
                    input: PAGE.into(),
                });
            }
            println!("REOPEN ===== {label}, {action}, page loaded in window 2");
            show(&w, "before");
            w.act(match action {
                "DeleteGroup" => Action::DeleteGroup { group },
                _ => Action::CloseGroup { group },
            });
            show(&w, "after");
            let entry = w
                .state
                .closed
                .deleted_groups
                .iter()
                .chain(&w.state.closed.groups)
                .map(|g| g.id.clone())
                .next();
            match entry {
                Some(id) => {
                    w.act(Action::RestoreClosed { id, window: None });
                    show(&w, "after reopening the group");
                }
                None => println!("REOPEN   nothing was recorded"),
            }
        }
    }
}
