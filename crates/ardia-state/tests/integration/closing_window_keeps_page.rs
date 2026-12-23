use crate::common::{World, check_invariants, reloaded};
use ardia_state::actions::{Action, NewTab, PageUpdate};
use ardia_state::ids::{TabId, WindowId};
use ardia_state::windows::WindowKind;

const PAGE: &str = "https://found.example/page";
const EARLIER: &str = "https://earlier.example/";

struct Shown {
    w: World,
    window: WindowId,
    page: TabId,
    copies: Vec<TabId>,
}

fn load(w: &mut World, tab: &TabId, url: &str) {
    w.act(Action::UpdatePage {
        tab: tab.clone(),
        update: PageUpdate {
            url: Some(url.into()),
            title: Some("Found".into()),
            loading: Some(false),
            ..PageUpdate::default()
        },
    });
}

fn pinned_tab_in(windows: usize, first: Option<&str>) -> Shown {
    let mut w = World::new();
    let window = w.open();
    w.open_tab(&window, "https://rest.example/");
    let tab = NewTab {
        url: first.map(str::to_owned),
        background: true,
        ..NewTab::default()
    };
    let new = Action::NewTab {
        window: window.clone(),
        tab,
    };
    let page = w.act(new).tab.unwrap();
    let group = w.act(Action::CreateGroup {
        tabs: vec![page.clone()],
        name: "G".into(),
    });
    w.act(Action::MoveGroup {
        group: group.group.unwrap(),
        before: None,
        pinned: true,
        parent: None,
    });
    let copies = (1..windows)
        .map(|_| {
            let other = w.open();
            let tabs = &w.state.windows[&other].tab_ids;
            let copy = |t: &&TabId| w.state.tabs[*t].pin_key() == page.as_str();
            tabs.iter().find(copy).cloned().expect("a copy")
        })
        .collect();
    Shown {
        w,
        window,
        page,
        copies,
    }
}

#[test]
fn blank_copies_take_over_the_page_of_a_closing_window() {
    for windows in [2, 3] {
        for page_is in ["loaded", "asleep", "restarted"] {
            let case = format!("{windows} windows, page {page_is}");
            let Shown {
                mut w,
                window,
                page,
                copies,
            } = pinned_tab_in(windows, None);
            load(&mut w, &page, PAGE);
            match page_is {
                "asleep" => {
                    w.act(Action::SleepTabs {
                        tabs: vec![page.clone()],
                    });
                }
                "restarted" => w.state = reloaded(&w.state, w.now + 1),
                _ => {}
            }
            let history = w.state.tabs[&page].history_key();
            for copy in &copies {
                assert_eq!(w.state.tabs[copy].url, "", "{case}");
            }
            let out = w.act(Action::CloseWindow { window });
            check_invariants(&w.state);
            for copy in &copies {
                let tab = &w.state.tabs[copy];
                assert_eq!(tab.url, PAGE, "{case}");
                assert_eq!(tab.title, "Found", "{case}");
                assert!(!tab.page.has_page(), "{case}: loads only when clicked");
                assert_eq!(tab.page.pending_restore(), Some(history.as_str()), "{case}");
                assert!(out.changes.tabs.contains(copy), "{case}");
            }
            let again = reloaded(&w.state, w.now + 1);
            let kept = again.tabs.values().filter(|t| t.url == PAGE).count();
            assert_eq!(kept, windows - 1, "{case}");
        }
    }
}

#[test]
fn a_blank_copy_on_screen_stays_blank_and_the_page_can_be_reopened() {
    for windows in [2, 3] {
        for restart in [false, true] {
            let case = format!("{windows} windows, restart {restart}");
            let Shown {
                mut w,
                window,
                page,
                copies,
            } = pinned_tab_in(windows, None);
            for copy in &copies {
                w.act(Action::ActivateTab { tab: copy.clone() });
            }
            load(&mut w, &page, PAGE);
            let before: Vec<_> = copies.iter().map(|c| w.state.tabs[c].clone()).collect();
            assert!(before.iter().all(|t| t.url.is_empty()), "{case}");
            let others: Vec<WindowId> = before.iter().map(|t| t.window_id.clone()).collect();
            w.act(Action::CloseWindow { window });
            check_invariants(&w.state);
            for was in &before {
                let now = &w.state.tabs[&was.id];
                assert_eq!((&now.url, &now.title), (&was.url, &was.title), "{case}");
                assert_eq!(now.page, was.page, "{case}");
                assert_eq!(w.active(&was.window_id), was.id, "{case}");
            }
            let closed: Vec<&str> = w
                .state
                .closed
                .tabs
                .iter()
                .map(|c| c.tab.url.as_str())
                .collect();
            assert_eq!(closed, [PAGE], "{case}: recorded once");

            if restart {
                w.state = reloaded(&w.state, w.now + 1);
            }
            let id = w.state.closed.tabs[0].id.clone();
            let back = w
                .act(Action::RestoreClosed { id, window: None })
                .tab
                .unwrap();
            check_invariants(&w.state);
            let back = &w.state.tabs[&back];
            assert_eq!(back.url, PAGE, "{case}");
            assert_eq!(back.page.pending_restore(), Some(page.as_str()), "{case}");
            assert!(others.contains(&back.window_id), "{case}");
            assert!(!copies.contains(&back.id), "{case}: a tab of its own");
            assert!(w.state.group_of(back.id.as_str()).is_none(), "{case}");
            assert_eq!(w.active(&back.window_id), back.id, "{case}");
            let open = w.state.tabs.values().filter(|t| t.url == PAGE).count();
            assert_eq!(open, 1, "{case}");
        }
    }
}

#[test]
fn reopening_closed_tabs_reaches_the_page_after_a_closed_window() {
    let Shown {
        mut w,
        window,
        page,
        copies,
    } = pinned_tab_in(2, None);
    w.act(Action::ActivateTab {
        tab: copies[0].clone(),
    });
    load(&mut w, &page, PAGE);
    w.act(Action::CloseWindow { window });
    for _ in 0..2 {
        w.act(Action::ReopenClosed { window: None });
    }
    assert!(w.state.tabs.values().any(|t| t.url == PAGE));
}

#[test]
fn a_hidden_copy_takes_the_page_and_the_one_on_screen_stays_blank() {
    let Shown {
        mut w,
        window,
        page,
        copies,
    } = pinned_tab_in(3, None);
    w.act(Action::ActivateTab {
        tab: copies[0].clone(),
    });
    load(&mut w, &page, PAGE);
    w.act(Action::CloseWindow { window });
    assert_eq!(w.state.tabs[&copies[0]].url, "");
    assert_eq!(w.state.tabs[&copies[1]].url, PAGE);
    assert!(w.state.closed.tabs.is_empty());
}

#[test]
fn new_tab_in_a_pinned_group_outlives_its_window_as_in_the_app() {
    const BASE: &str = "https://base.example/";
    const OWN: &str = "https://own.example/";
    for restart in [false, true] {
        let mut w = World::new();
        let a = w.open();
        let base = w.open_tab(&a, BASE);
        w.open_tab(&a, "https://other.example/");
        let made = Action::CreateGroup {
            tabs: vec![base],
            name: "G".into(),
        };
        let group = w.act(made).group.unwrap();
        w.act(Action::MoveGroup {
            group: group.clone(),
            before: None,
            pinned: true,
            parent: None,
        });
        let b = w.open();
        let new = Action::NewTab {
            window: a.clone(),
            tab: NewTab::default(),
        };
        let own = w.act(new).tab.unwrap();
        w.act(Action::AddToGroup {
            group,
            tabs: vec![own.clone()],
        });
        load(&mut w, &own, OWN);
        let in_b = |w: &World| {
            let mut tabs = w.state.tabs.values();
            let copy = tabs.find(|t| t.window_id == b && t.pin_key() == own.as_str());
            copy.expect("window B shows the tab").clone()
        };
        assert_eq!(in_b(&w).url, "");
        w.act(Action::CloseWindow { window: a });
        if restart {
            w.state = reloaded(&w.state, w.now + 1);
        }
        check_invariants(&w.state);
        assert_eq!(in_b(&w).url, OWN);
        assert!(w.urls(&b).contains(&BASE.to_owned()));
        let tab = in_b(&w).id.clone();
        w.act(Action::ActivateTab { tab });
        let clicked = in_b(&w);
        assert_eq!(clicked.url, OWN);
        assert!(!clicked.page.is_asleep(), "a click wakes it");
        assert_eq!(clicked.page.pending_restore(), Some(own.as_str()));
    }
}

#[test]
fn a_copy_with_its_own_address_keeps_it_when_a_window_closes() {
    let Shown {
        mut w,
        window,
        page,
        copies,
    } = pinned_tab_in(2, Some(EARLIER));
    load(&mut w, &page, PAGE);
    assert_eq!(w.state.tabs[&copies[0]].url, EARLIER);
    w.act(Action::CloseWindow { window });
    assert_eq!(w.state.tabs[&copies[0]].url, EARLIER);
}

#[test]
fn a_page_goes_to_the_blank_copy_and_never_over_another_page() {
    let Shown {
        mut w,
        window,
        page,
        copies,
    } = pinned_tab_in(3, None);
    load(&mut w, &copies[1], EARLIER);
    load(&mut w, &page, PAGE);
    w.act(Action::CloseWindow { window });
    check_invariants(&w.state);
    assert_eq!(w.state.tabs[&copies[0]].url, PAGE);
    assert_eq!(w.state.tabs[&copies[1]].url, EARLIER);
}

#[test]
fn a_page_outlives_all_windows_whichever_closes_first() {
    for page_first in [true, false] {
        for restart in [true, false] {
            let case = format!("page's window first {page_first}, restart {restart}");
            let Shown {
                mut w,
                window,
                page,
                copies,
            } = pinned_tab_in(2, None);
            load(&mut w, &page, PAGE);
            let other = w.state.tabs[&copies[0]].window_id.clone();
            let order = if page_first {
                [window, other]
            } else {
                [other, window]
            };
            for window in order {
                w.act(Action::CloseWindow { window });
            }
            assert!(w.state.windows.is_empty(), "{case}");
            if restart {
                w.state = reloaded(&w.state, w.now + 1);
            }
            let new = w.open();
            check_invariants(&w.state);
            assert!(w.urls(&new).contains(&PAGE.to_owned()), "{case}");
        }
    }
}

#[test]
fn the_only_window_closing_or_a_quit_keeps_the_page() {
    for quit in [false, true] {
        let Shown {
            mut w,
            window,
            page,
            ..
        } = pinned_tab_in(1, None);
        load(&mut w, &page, PAGE);
        if !quit {
            w.act(Action::CloseWindow { window });
        }
        w.state = reloaded(&w.state, w.now + 1);
        let shown = if quit {
            w.state.window_order[0].clone()
        } else {
            w.open()
        };
        assert!(w.urls(&shown).contains(&PAGE.to_owned()), "quit {quit}");
    }
}

#[test]
fn private_and_normal_windows_never_share_a_page() {
    const PRIVATE: &str = "https://private.example/";
    for private_first in [true, false] {
        let Shown {
            mut w,
            window,
            page,
            copies,
        } = pinned_tab_in(2, None);
        let private = Action::OpenWindow {
            kind: WindowKind::Incognito,
            profile: None,
            url: None,
            frame: None,
        };
        let private = w.act(private).window.unwrap();
        let secret = w.open_tab(&private, PRIVATE);
        load(&mut w, &page, PAGE);
        if private_first {
            w.act(Action::CloseWindow { window: private });
            assert!(!w.state.tabs.contains_key(&secret));
            assert_eq!(w.state.tabs[&copies[0]].url, "");
            w.act(Action::CloseWindow { window });
        } else {
            w.act(Action::CloseWindow { window });
            let shown = w.urls(&private);
            assert!(shown.contains(&PRIVATE.to_owned()));
            assert!(!shown.contains(&PAGE.to_owned()));
            w.act(Action::CloseWindow { window: private });
        }
        assert_eq!(w.state.tabs[&copies[0]].url, PAGE);
        let saved = w.state.to_session_value().to_string();
        assert!(!saved.contains(PRIVATE), "private first {private_first}");
    }
}

#[test]
fn the_steps_that_lost_a_page_with_its_window_keep_it() {
    let mut w = World::new();
    let one = w.open();
    let blank = |window: &WindowId| Action::NewTab {
        window: window.clone(),
        tab: NewTab::default(),
    };
    let tab = w.act(blank(&one)).tab.unwrap();
    let group = Action::CreateGroup {
        tabs: vec![tab.clone()],
        name: "G".into(),
    };
    let group = w.act(group).group.unwrap();
    w.act(Action::MoveGroup {
        group,
        before: None,
        pinned: true,
        parent: None,
    });
    w.act(blank(&one));
    let two = w.open();
    load(&mut w, &tab, "https://commit1.com/");
    w.act(Action::CloseWindow { window: one });
    check_invariants(&w.state);
    assert!(w.urls(&two).contains(&"https://commit1.com/".to_owned()));
    assert!(w.state.windows.contains_key(&two));
}
