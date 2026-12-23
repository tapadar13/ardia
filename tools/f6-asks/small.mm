#import <AppKit/AppKit.h>
#include <execinfo.h>
#include <mach/mach.h>
static NSWindow* w;
static int inside = 0, shown = 0;
static mach_msg_return_t Message(mach_msg_header_t* m, mach_msg_option_t o, mach_msg_size_t s, mach_msg_size_t r, mach_port_name_t n, mach_msg_timeout_t t, mach_port_name_t y) {
  if (inside == 1 && shown < 3) { inside = 2; shown++; void* f[14]; int c = backtrace(f, 14); char** names = backtrace_symbols(f, c); for (int i = 1; i < c; i++) printf("      %.110s\n", names[i]); free(names); inside = 1; }
  return mach_msg(m, o, s, r, n, t, y);
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *now, *was; } swaps[] = {{(const void*)Message, (const void*)mach_msg}};
struct Counts { int sent, mach; };
static Counts Take() { task_events_info_data_t e; mach_msg_type_number_t n = TASK_EVENTS_INFO_COUNT; task_info(mach_task_self(), TASK_EVENTS_INFO, (task_info_t)&e, &n); return {e.messages_sent, e.syscalls_mach}; }
template <class F> static void Count(const char* what, int times, F act) {
  Counts zero = Take(), one = Take(); double t = CACurrentMediaTime(); shown = 0; Counts a = Take(); for (int i = 0; i < times; i++) act(); Counts b = Take(); t = CACurrentMediaTime() - t;
  printf("%-46s x%-3d messages %3d, mach calls %3d, %.3f ms each\n", what, times, b.sent - a.sent - (one.sent - zero.sent), b.mach - a.mach - (one.mach - zero.mach), t * 1000 / times);
}
static void All(const char* when) {
  printf("-- %s\n", when);
  inside = 1; Count("first visibleFrame", 1, [] { (void)NSScreen.screens.firstObject.visibleFrame; }); inside = 0;
  Count("visibleFrame", 20, [] { (void)NSScreen.screens.firstObject.visibleFrame; });
  Count("isZoomed", 20, [] { (void)w.isZoomed; });
  Count("window.frame", 20, [] { (void)w.frame; });
  Count("minimumRefreshInterval", 20, [] { (void)NSScreen.screens.firstObject.minimumRefreshInterval; });
  Count("a call known to ask (CGGetOnlineDisplayList)", 20, [] { uint32_t n; CGDirectDisplayID d[8]; CGGetOnlineDisplayList(8, d, &n); });
}
int main(int argc, char** argv) { setvbuf(stdout, nullptr, _IOLBF, 0); @autoreleasepool {
  [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited]; [NSApp finishLaunching];
  w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 900, 700) styleMask:15 backing:NSBackingStoreBuffered defer:YES]; w.releasedWhenClosed = NO; (void)w.isZoomed;
  All("nothing changed");
  if (argc > 1) {
    __block int notices = 0; [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:nil usingBlock:^(NSNotification*) { notices++; }];
    system("defaults write com.apple.dock orientation left; killall Dock");
    NSRect was = NSScreen.screens.firstObject.visibleFrame; NSDate* end = [NSDate dateWithTimeIntervalSinceNow:12];
    while (end.timeIntervalSinceNow > 0 && !notices) { NSEvent* e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.1] inMode:NSDefaultRunLoopMode dequeue:YES]; if (e) [NSApp sendEvent:e]; }
    printf("Dock moved: %d notices, free area %s -> %s\n", notices, NSStringFromRect(was).UTF8String, NSStringFromRect(NSScreen.screens.firstObject.visibleFrame).UTF8String);
    All("right after the Dock moved");
  }
} }
