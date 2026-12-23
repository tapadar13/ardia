#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
static _Atomic int delayMs = 0, armed = 0, inflight = 0, ours = 0, zoomed = 0, theirs = 0, frames = 0, notices = 0;
static NSRect (*Orig)(id, SEL);
static FILE *out;
static char exePath[1024];
static double Now(void) { return CFAbsoluteTimeGetCurrent(); }
static void Ask(void) {
  if (!atomic_load(&armed) || !pthread_main_np()) return;
  void *pc[12]; int n = backtrace(pc, 12); Dl_info info; int kind = 0;
  for (int i = 2; i < n; i++) {
    if (!dladdr(pc[i], &info) || !info.dli_fname || strstr(info.dli_fname, "probe.dylib")) continue;
    if (strstr(info.dli_fname, "/Contents/MacOS/")) { kind = 1; break; }
    if (info.dli_sname && strstr(info.dli_sname, "isZoomed")) { kind = 2; break; }
    if (!strstr(info.dli_fname, "AppKit")) break;
    break;
  }
  if (kind == 0) for (int i = 2; i < n; i++) if (dladdr(pc[i], &info) && info.dli_sname && strstr(info.dli_sname, "isZoomed")) { kind = 2; break; }
  atomic_fetch_add(kind == 1 ? &ours : kind == 2 ? &zoomed : &theirs, 1);
  int ms = atomic_load(&delayMs);
  if (ms) { atomic_fetch_add(&inflight, 1); usleep(ms * 1000); atomic_fetch_sub(&inflight, 1); }
}
static void OnMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static NSWindow *Browser(void) {
  NSWindow *best = nil;
  for (NSWindow *w in NSApp.windows) if (w.isVisible && ![NSStringFromClass(w.class) containsString:@"Popover"] && w.frame.size.width > 500 && (!best || w.frame.size.width > best.frame.size.width)) best = w;
  return best;
}
static int Native(void) {
  __block int shown = 0;
  OnMain(^{ for (NSWindow *w in NSApp.windows) if (w.isVisible && [NSStringFromClass(w.class) containsString:@"Popover"]) shown = 1; });
  return shown;
}
static NSRect Free(void) { __block NSRect r; OnMain(^{ r = Orig(NSScreen.screens.firstObject, @selector(visibleFrame)); }); return r; }
static BOOL Item(NSMenu *menu, NSString *title) {
  for (NSInteger i = 0; i < menu.numberOfItems; i++) {
    NSMenuItem *item = [menu itemAtIndex:i];
    if ([item.title isEqual:title] && !item.submenu) { [menu performActionForItemAtIndex:i]; return YES; }
    if (item.submenu && Item(item.submenu, title)) return YES;
  }
  return NO;
}
static void Shot(const char *name) {
  char cmd[1400]; snprintf(cmd, sizeof cmd, "screencapture -x '%s/%s.png'", getenv("PROBE_OUT"), name); system(cmd);
}
static void Count(const char *label, int ms, double seconds) {
  atomic_store(&ours, 0); atomic_store(&zoomed, 0); atomic_store(&theirs, 0); atomic_store(&frames, 0);
  atomic_store(&delayMs, ms); atomic_store(&armed, 1);
  double t0 = Now(), worst = 0, blocked = 0;
  while (Now() - t0 < seconds) {
    dispatch_semaphore_t s = dispatch_semaphore_create(0); double a = Now();
    dispatch_async(dispatch_get_main_queue(), ^{ dispatch_semaphore_signal(s); });
    dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
    double w = Now() - a; if (w > worst) worst = w; if (w > 0.1) blocked += w;
    usleep(10000);
  }
  atomic_store(&armed, 0); atomic_store(&delayMs, 0);
  double took = Now() - t0;
  fprintf(out, "COUNT %-22s late_ms=%d asks_direct=%d asks_isZoomed=%d asks_other=%d frames=%d took_s=%.1f longest_main_wait_s=%.3f blocked_s=%.1f native=%d\n", label, ms, atomic_load(&ours), atomic_load(&zoomed), atomic_load(&theirs), atomic_load(&frames), took, worst, blocked, Native());
  fflush(out);
}
static void MoveTo(CGFloat x) { OnMain(^{ NSWindow *w = Browser(); [w setFrameOrigin:NSMakePoint(x, w.frame.origin.y)]; }); }
static NSRect noticeFree; static double noticeAt;
static void Dock(const char *write, const char *label) {
  NSRect before = Free(); double t0 = Now(), changed = -1, flipped = -1, first = -1; int was = Native();
  atomic_store(&ours, 0); atomic_store(&notices, 0); atomic_store(&armed, 1); noticeAt = 0;
  char cmd[300]; snprintf(cmd, sizeof cmd, "defaults write com.apple.dock %s; killall Dock", write);
  int status = system(cmd);
  while (Now() - t0 < 5) {
    if (changed < 0 && !NSEqualRects(Free(), before)) changed = Now() - t0;
    if (first < 0 && atomic_load(&notices)) first = noticeAt - t0;
    if (flipped < 0 && Native() != was) flipped = Now() - t0;
    usleep(20000);
  }
  atomic_store(&armed, 0);
  NSRect r = Free();
  fprintf(out, "DOCK %-12s status=%d free %s -> %s changed_s=%.2f notices=%d first_s=%.2f last_s=%.2f last_notice_had_final=%d popover_switched_s=%.2f native %d -> %d asks_direct=%d\n", label, status, NSStringFromRect(before).UTF8String, NSStringFromRect(r).UTF8String, changed, atomic_load(&notices), first, noticeAt ? noticeAt - t0 : -1, noticeAt ? NSEqualRects(noticeFree, r) : -1, flipped, was, Native(), atomic_load(&ours)); fflush(out);
}
static void *Run(void *u) { @autoreleasepool {
  for (int i = 0; i < 200; i++) { __block int ok = 0; OnMain(^{ ok = Browser() != nil; }); if (ok) break; usleep(100000); }
  sleep(5);
  OnMain(^{ [NSApp activateIgnoringOtherApps:YES]; [Browser() makeKeyAndOrderFront:nil]; });
  sleep(1);
  Count("popover closed", 0, 4);
  for (int i = 0; i < 80 && !Native(); i++) usleep(100000);
  __block BOOL found = NO; if (!Native()) OnMain(^{ found = Item(NSApp.mainMenu, @"Downloads"); });
  sleep(1);
  __block NSRect f; __block int active; OnMain(^{ f = Browser().frame; active = NSApp.isActive; });
  fprintf(out, "OPEN item=%d native=%d active=%d window x=%.0f y=%.0f w=%.0f h=%.0f\n", found, Native(), active, f.origin.x, f.origin.y, f.size.width, f.size.height); fflush(out);
  Shot("open");
  if (!Native()) { fprintf(out, "END no popover\n"); fflush(out); return NULL; }
  Count("popover open", 0, 8);
  Count("popover open, late", 1000, 10);
  CGFloat limit = NAN; int back = 0;
  atomic_store(&ours, 0); atomic_store(&frames, 0); atomic_store(&armed, 1);
  for (CGFloat x = f.origin.x; x > -260; x -= 10) { MoveTo(x); usleep(250000); if (!Native()) { limit = x; break; } }
  int swept = atomic_load(&ours), drawn = atomic_load(&frames);
  Shot("past-limit");
  if (!isnan(limit)) { MoveTo(limit + 40); usleep(700000); back = Native(); }
  atomic_store(&armed, 0);
  fprintf(out, "SWEEP switched_at_x=%.0f back_inside=%d asks_direct=%d frames=%d\n", limit, back, swept, drawn); fflush(out);
  if (!isnan(limit)) { Dock("orientation left", "left"); Shot("dock-left"); Dock("orientation bottom", "bottom"); Shot("dock-bottom"); Dock("autohide -bool true", "autohide"); Dock("autohide -bool false", "shown"); }
  fprintf(out, "END\n"); fflush(out);
} return NULL; }
__attribute__((constructor)) static void Init(void) {
  const char *log = getenv("PROBE_LOG");
  if (!log || [NSProcessInfo.processInfo.arguments.firstObject containsString:@"Helper"]) return;
  unsetenv("DYLD_INSERT_LIBRARIES");
  out = fopen(log, "a");
  Method m = class_getInstanceMethod([NSScreen class], @selector(visibleFrame));
  Orig = (NSRect(*)(id, SEL))method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^NSRect(id s) { Ask(); return Orig(s, @selector(visibleFrame)); }));
  Method d = class_getInstanceMethod([CAMetalLayer class], @selector(nextDrawable));
  id (*next)(id, SEL) = (id(*)(id, SEL))method_getImplementation(d);
  method_setImplementation(d, imp_implementationWithBlock(^id(id s) { if (atomic_load(&armed)) atomic_fetch_add(&frames, 1); return next(s, @selector(nextDrawable)); }));
  fprintf(out, "START pid=%d\n", getpid()); fflush(out);
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
    noticeFree = Orig(NSScreen.screens.firstObject, @selector(visibleFrame)); noticeAt = Now(); atomic_fetch_add(&notices, 1);
  }];
  pthread_t t; pthread_create(&t, NULL, Run, NULL);
}
