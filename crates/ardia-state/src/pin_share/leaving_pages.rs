use super::*;

pub fn leave_shared_pages(s: &BrowserState, window: &WindowId) -> (BrowserState, Vec<Arc<Tab>>) {
    let mut s = return_shared_pages(s, window);
    let closing = s.windows.get(window).filter(|w| is_regular(Some(*w)));
    let leaving = closing.into_iter().flat_map(|w| w.tab_ids.iter());
    let pages: Vec<Arc<Tab>> = leaving
        .filter(|id| s.in_pinned_container(id.as_str()))
        .filter_map(|id| s.tabs.get(id))
        .filter(|page| !crate::tabs::is_blank_address(&page.url))
        .cloned()
        .collect();
    let mut only_on_screen = Vec::new();
    for page in pages {
        let blank_copy = |copy: &&Arc<Tab>| {
            copy.window_id != *window
                && copy.profile_id == page.profile_id
                && copy.pin_key() == page.pin_key()
                && crate::tabs::is_blank_address(copy.saved_url())
                && is_regular(s.windows.get(&copy.window_id))
        };
        let copies = s.tabs.values().filter(blank_copy).cloned();
        let (on_screen, hidden): (Vec<_>, Vec<_>) = copies.partition(|copy| shown_in(&s, copy));
        if hidden.is_empty() && !on_screen.is_empty() {
            only_on_screen.push(Arc::clone(&page));
        }
        for copy in hidden {
            let mut filled = (*copy).clone();
            take_shown_fields(&mut filled, &page);
            filled.page.wake = Some(crate::model::restore_id(&page.history_key()));
            filled.page = asleep_from(&filled);
            Arc::make_mut(&mut s.tabs).insert(copy.id.clone(), Arc::new(filled));
        }
    }
    (s, only_on_screen)
}
