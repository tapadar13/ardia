use super::*;

pub(super) fn queue_step(tab: TabId, web: &Retained<WKWebView>, ticket: u64, step: Step) {
    let target = Weak::from_retained(web);
    begin_step(
        ticket,
        step,
        move || target.load().map(|web| OpeningPage { tab, web }),
        |run| crate::content_rules::when_ready(1.0, run),
        note_step,
    );
}

fn delegate_ticket(delegate: &PageDelegate) -> Option<(TabId, Retained<WKWebView>, u64)> {
    let tab = delegate.ivars().tab.borrow().clone();
    let armed = tab
        .zip(delegate.web())
        .map(|(tab, web)| (tab, web, delegate.ivars().first_load.arm()));
    if armed.is_none() {
        ardia_telemetry::counts::count("webkit_navigations_dropped_after_close");
    }
    armed
}

pub(super) fn queue_delegate_load(delegate: &PageDelegate, url: String) {
    if let Some((tab, web, ticket)) = delegate_ticket(delegate) {
        queue_navigation(tab, &web, ticket, url);
    }
}

pub(super) fn queue_delegate_step(delegate: &PageDelegate, step: Step) {
    if let Some((tab, web, ticket)) = delegate_ticket(delegate) {
        queue_step(tab, &web, ticket, step);
    }
}

impl StepTarget for OpeningPage {
    fn step(&self, step: Step) {
        let Some(delegate) = delegate_of(&self.tab) else {
            return;
        };
        let list = unsafe { self.web.backForwardList() };
        let back = unsafe { list.backItem() }.map(|item| item_url(&item));
        let forward = unsafe { list.forwardItem() }.map(|item| item_url(&item));
        let shown = Some(current_url(&self.web));
        let (sent, asked) = unsafe {
            match step {
                Step::Back => (self.web.goBack(), back),
                Step::Forward => (self.web.goForward(), forward),
                Step::Reload { from_origin } => match take_error_reload(&delegate) {
                    Some(url) => (start_loading(&self.web, &url), Some(url)),
                    None if from_origin => (self.web.reloadFromOrigin(), shown),
                    None => (self.web.reload(), shown),
                },
                Step::LeaveError if self.web.canGoBack() => (self.web.goBack(), back),
                Step::LeaveError => {
                    leave_error(&delegate);
                    (start_loading(&self.web, "about:blank"), None)
                }
                Step::ProceedThroughError => match take_proceed(&delegate) {
                    Some(url) => (start_loading(&self.web, &url), Some(url)),
                    None => (None, None),
                },
            }
        };
        note_asked(&delegate, asked.filter(|_| sent.is_some()));
        note_sent(&delegate, sent);
    }
}

fn item_url(item: &objc2_web_kit::WKBackForwardListItem) -> String {
    unsafe { item.URL() }
        .absoluteString()
        .map(|url| url.to_string())
        .unwrap_or_default()
}

pub(super) fn note_asked(delegate: &PageDelegate, url: Option<String>) {
    if let Some(url) = url.filter(|url| !url.is_empty()) {
        delegate.ivars().own_requests.borrow_mut().sent(url);
    }
}

pub(super) fn sent_by_browser(delegate: &PageDelegate, url: &str) -> bool {
    !delegate
        .ivars()
        .own_requests
        .borrow_mut()
        .started_by_page(|sent| same_request(sent, url))
}

pub(super) fn queue_page_decision(delegate: &PageDelegate, settle: PageHold) {
    if delegate.ivars().first_load.waiting() {
        ardia_telemetry::counts::count("webkit_queued_requests_dropped_for_page_navigation");
    }
    let ticket = delegate.ivars().first_load.hold_page(settle);
    let target = Weak::from_retained(&delegate.retain());
    begin_page_navigation(
        ticket,
        move || target.load().map(|delegate| DecidingPage { delegate }),
        |run| crate::content_rules::when_ready(1.0, run),
    );
    if delegate.ivars().first_load.holding_page() {
        ardia_telemetry::counts::count("webkit_page_navigations_held_for_rules");
    }
}

struct DecidingPage {
    delegate: Retained<PageDelegate>,
}

impl PageNavigationTarget for DecidingPage {
    fn owned(&self) -> bool {
        let tab = self.delegate.ivars().tab.borrow().clone();
        tab.and_then(|tab| {
            with_page(&tab, |page| {
                Retained::as_ptr(&page.delegate) == Retained::as_ptr(&self.delegate)
            })
        })
        .unwrap_or(false)
    }

    fn take_held(&self, ticket: u64) -> Option<PageHold> {
        self.delegate.ivars().first_load.take_page(ticket)
    }
}

pub(super) fn delegate_of(tab: &TabId) -> Option<Retained<PageDelegate>> {
    with_page(tab, |page| page.delegate.clone())
}

pub(super) fn note_sent(delegate: &PageDelegate, sent: Option<Retained<WKNavigation>>) {
    if let Some(navigation) = sent {
        if let Some(web) = delegate.web() {
            trace(&web, || format!("load sent as {:p}", &*navigation));
        }
        delegate
            .ivars()
            .early_stop
            .borrow_mut()
            .sent(navigation.clone());
        delegate
            .ivars()
            .own_navigations
            .borrow_mut()
            .sent(navigation);
    }
}

pub(super) fn note_restoring(delegate: &PageDelegate) {
    delegate.ivars().own_navigations.borrow_mut().restoring();
}

const PROGRESS_BEFORE_START: f64 = 0.1;

const REFUSED: &str = "X-Ardia-Stopped-Load";

type LoadTrace = Option<(std::time::Instant, Vec<String>)>;

thread_local! {
    static LOAD_TRACE: RefCell<LoadTrace> = const { RefCell::new(None) };
    static STOPS_BY_REFUSING: Cell<bool> = const { Cell::new(false) };
    static REFUSES_WHEN_ASKED: Cell<bool> = const { Cell::new(false) };
}

pub fn start_load_trace() {
    LOAD_TRACE.with(|trace| *trace.borrow_mut() = Some((std::time::Instant::now(), Vec::new())));
}

pub fn load_trace() -> Vec<String> {
    LOAD_TRACE.with(|trace| {
        trace
            .borrow()
            .as_ref()
            .map(|(_, lines)| lines.clone())
            .unwrap_or_default()
    })
}

pub fn stop_by_refusing(on: bool) {
    STOPS_BY_REFUSING.with(|refusing| refusing.set(on));
}

pub fn refuse_when_asked(on: bool) {
    REFUSES_WHEN_ASKED.with(|refusing| refusing.set(on));
}

pub(super) fn navigation_of(action: &WKNavigationAction) -> *const WKNavigation {
    unsafe {
        if action.respondsToSelector(sel!(mainFrameNavigation)) {
            msg_send![action, mainFrameNavigation]
        } else if action.respondsToSelector(sel!(_mainFrameNavigation)) {
            msg_send![action, _mainFrameNavigation]
        } else {
            std::ptr::null()
        }
    }
}

pub(super) fn held_stop_refuses(delegate: &PageDelegate, action: &WKNavigationAction) -> bool {
    let asked = navigation_of(action);
    REFUSES_WHEN_ASKED.with(Cell::get)
        && !asked.is_null()
        && delegate
            .ivars()
            .early_stop
            .borrow_mut()
            .refuse(|sent| std::ptr::eq(&**sent, asked))
}

pub(super) fn stops_by_refusing() -> bool {
    STOPS_BY_REFUSING.with(Cell::get)
}

pub fn web_state(web: &WKWebView) -> String {
    let (page, next): (i32, i32) = unsafe {
        (
            msg_send![web, _webProcessIdentifier],
            msg_send![web, _provisionalWebProcessIdentifier],
        )
    };
    let (loading, progress) = unsafe { (web.isLoading(), web.estimatedProgress()) };
    format!("loading={loading} progress={progress:.2} page_process={page} next_process={next}")
}

pub(super) fn trace(web: &WKWebView, line: impl FnOnce() -> String) {
    LOAD_TRACE.with(|trace| {
        if let Some((began, lines)) = trace.borrow_mut().as_mut() {
            let at = began.elapsed().as_secs_f64() * 1000.0;
            lines.push(format!("{at:.1} ms: {} [{}]", line(), web_state(web)));
        }
    });
}

pub(super) fn named(navigation: Option<&WKNavigation>) -> String {
    navigation.map_or_else(|| "no navigation".to_owned(), |navigation| format!("{navigation:p}"))
}

pub(super) fn start_pending(web: &WKWebView) -> bool {
    unsafe { web.isLoading() && web.estimatedProgress() <= PROGRESS_BEFORE_START }
}

pub fn refuse_unstarted_load(web: &WKWebView) {
    let shown = Some(committed_url(web)).filter(|url| !url.is_empty());
    let shown = NSString::from_str(shown.as_deref().unwrap_or("about:blank"));
    let Some(url) = NSURL::URLWithString(&shown) else {
        return;
    };
    let sent: Option<Retained<WKNavigation>> = unsafe {
        let request: Retained<AnyObject> =
            msg_send![objc2::class!(NSMutableURLRequest), requestWithURL: &*url];
        let _: () = msg_send![&*request, setValue: &*NSString::from_str("1"), forHTTPHeaderField: &*NSString::from_str(REFUSED)];
        msg_send![web, loadRequest: &*request]
    };
    trace(web, || format!("sent a load to refuse as {}", named(sent.as_deref())));
}

pub(super) fn to_be_refused(action: &WKNavigationAction) -> bool {
    let request = unsafe { action.request() };
    let marked: Option<Retained<NSString>> = unsafe {
        msg_send![&*request, valueForHTTPHeaderField: &*NSString::from_str(REFUSED)]
    };
    marked.is_some()
}

pub(super) fn hold_stop_until_start(delegate: &PageDelegate, web: &WKWebView) -> bool {
    let held = delegate
        .ivars()
        .early_stop
        .borrow_mut()
        .hold(start_pending(web));
    trace(web, || format!("Stop pressed, held={held}"));
    held
}

pub(super) fn pass_on_held_stop(
    delegate: &PageDelegate,
    web: &WKWebView,
    navigation: Option<&WKNavigation>,
    by_page: bool,
) {
    let stopped = delegate
        .ivars()
        .early_stop
        .borrow_mut()
        .started(by_page, |sent| {
            navigation.is_some_and(|started| std::ptr::eq(&**sent, started))
        });
    trace(web, || {
        format!(
            "started {}, by the page={by_page}, held Stop goes out={stopped}",
            named(navigation)
        )
    });
    if stopped {
        unsafe { web.stopLoading() };
        trace(web, || "held stopLoading sent".to_owned());
    }
}

pub(super) fn drop_waiting_for_page_navigation(
    delegate: &PageDelegate,
    navigation: Option<&WKNavigation>,
) -> bool {
    let Some(navigation) = navigation else {
        return false;
    };
    let by_page = delegate
        .ivars()
        .own_navigations
        .borrow_mut()
        .started_by_page(|sent| std::ptr::eq(&**sent, navigation));
    if by_page && delegate.ivars().first_load.waiting() {
        delegate.ivars().first_load.drop_own();
        ardia_telemetry::counts::count("webkit_queued_requests_dropped_for_page_navigation");
    }
    by_page
}

fn note_step(outcome: FirstLoadOutcome) {
    match outcome {
        FirstLoadOutcome::Closed => {
            ardia_telemetry::counts::count("webkit_history_steps_dropped_after_close");
        }
        FirstLoadOutcome::Superseded => {
            ardia_telemetry::counts::count("webkit_history_steps_superseded_while_waiting");
        }
        FirstLoadOutcome::Restored
        | FirstLoadOutcome::RestoreFellBack
        | FirstLoadOutcome::HistoryCleared
        | FirstLoadOutcome::Loaded => {}
    }
}
