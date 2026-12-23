#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <atomic>
#include <dlfcn.h>
#include <execinfo.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <uuid/uuid.h>
#include <mach/mach.h>
#include <map>
#include <pthread.h>
#include <string>
#include <unistd.h>
#include <vector>
static std::atomic<int> armed{0}, late_ms{0}, waiting{0};
static std::atomic<double> last_ask{0};
static bool inside = false, busy = false;
static int in_visible = 0;
static FILE* out;
struct Group { int calls = 0; int asks = 0; std::vector<void*> stack; };
static std::map<std::vector<void*>, Group> visible, other;
static double Now() { return CFAbsoluteTimeGetCurrent(); }
static bool Mine(void* pc) { static const void* own = [] { Dl_info d; dladdr((void*)&Now, &d); return d.dli_fbase; }(); Dl_info d; return dladdr(pc, &d) && d.dli_fbase == own; }
static std::vector<void*> Stack() { void* pc[96]; int n = backtrace(pc, 96), i = 0; while (i < n && Mine(pc[i])) i++; return std::vector<void*>(pc + i, pc + n); }
static bool FromWindowServer(const std::vector<void*>& stack) {
  for (size_t i = 0; i < stack.size() && i < 10; i++) { Dl_info d; if (dladdr(stack[i], &d) && d.dli_fname && strstr(d.dli_fname, "SkyLight")) return true; }
  return false;
}
static mach_msg_return_t Message(mach_msg_header_t* m, mach_msg_option_t o, mach_msg_size_t s, mach_msg_size_t r, mach_port_name_t n, mach_msg_timeout_t t, mach_port_name_t y) {
  if (armed && !busy && (o & MACH_SEND_MSG) && (o & MACH_RCV_MSG) && pthread_main_np()) {
    busy = true;
    auto stack = Stack();
    if (FromWindowServer(stack)) {
      if (in_visible) in_visible++; else { auto& g = other[stack]; g.stack = stack; g.calls++; g.asks++; }
      if (late_ms) { waiting++; usleep(late_ms * 1000); waiting--; }
      last_ask = Now();
    }
    busy = false;
  }
  return mach_msg(m, o, s, r, n, t, y);
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *now, *was; } swaps[] = {{(const void*)Message, (const void*)mach_msg}};
static void Print(const char* round, const char* kind, const std::map<std::vector<void*>, Group>& groups) {
  for (auto& [key, g] : groups) {
    fprintf(out, "STACK\t%s\t%s\t%d\t%d", round, kind, g.calls, g.asks);
    for (void* pc : g.stack) { Dl_info d; if (!dladdr(pc, &d) || !d.dli_fname) { fprintf(out, "\t?|0|?"); continue; } const char* base = strrchr(d.dli_fname, '/'); fprintf(out, "\t%s|0x%lx|%s", base ? base + 1 : d.dli_fname, (long)((char*)pc - (char*)d.dli_fbase) - 4, d.dli_sname ?: "?"); }
    fprintf(out, "\n");
  }
}
static void NewWindow() {
  for (NSMenuItem* top in NSApp.mainMenu.itemArray) {
    NSMenu* menu = top.submenu; if ([menu.delegate respondsToSelector:@selector(menuNeedsUpdate:)]) [menu.delegate menuNeedsUpdate:menu];
    for (NSInteger i = 0; i < menu.numberOfItems; i++) if ([[menu itemAtIndex:i].title isEqual:@"New Window"]) { [menu performActionForItemAtIndex:i]; return; }
  }
  fprintf(out, "NO NEW WINDOW ITEM\n");
}
static int Windows() { int n = 0; for (NSWindow* w in NSApp.windows) if (w.frame.size.width > 400 && w.frame.size.height > 300) n++; return n; }
static void OnMain(void (^act)()) { dispatch_sync(dispatch_get_main_queue(), act); }
static void Round(const char* name, int ms, bool window, bool notice) { @autoreleasepool {
  __block int before = 0, after = 0; __block unsigned long all_before = 0, all_after = 0;
  OnMain(^{ visible.clear(); other.clear(); before = Windows(); all_before = NSApp.windows.count; late_ms = ms; armed = 1; });
  double start = Now(), worst = 0; last_ask = start;
  dispatch_async(dispatch_get_main_queue(), ^{ if (notice) [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidChangeScreenParametersNotification object:NSApp]; if (window) NewWindow(); });
  while (Now() < start + 100 && (waiting || Now() - last_ask < 3 || Now() < start + 5)) {
    dispatch_semaphore_t s = dispatch_semaphore_create(0); double a = Now();
    dispatch_async(dispatch_get_main_queue(), ^{ dispatch_semaphore_signal(s); }); dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
    worst = std::max(worst, Now() - a); usleep(20000);
  }
  double took = Now() - start;
  OnMain(^{ armed = 0; late_ms = 0; after = Windows(); all_after = NSApp.windows.count;
    int calls = 0, asks = 0, rest = 0; for (auto& [k, g] : visible) { calls += g.calls; asks += g.asks; } for (auto& [k, g] : other) rest += g.asks;
    fprintf(out, "ROUND\t%s\tlate_ms=%d\tvisibleFrame calls=%d\ttheir questions=%d\tother questions=%d\tlongest freeze=%.2f s\ttook=%.1f s\tbig windows %d -> %d, all %lu -> %lu\n", name, ms, calls, asks, rest, worst, took, before, after, all_before, all_after);
    Print(name, "visibleFrame", visible); Print(name, "other", other); fflush(out); });
} }
static void* Run(void*) {
  sleep(getenv("PROBE_WAIT") ? atoi(getenv("PROBE_WAIT")) : 15);
  Round("idle", 0, false, false); Round("window-1", 0, true, false); Round("window-2", 0, true, false); Round("window-3", 0, true, false); Round("notice", 0, false, true); Round("window-late", 100, true, false);
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const char* path = _dyld_get_image_name(i); if (!strstr(path, ".app/")) continue;
    auto* head = (const mach_header_64*)_dyld_get_image_header(i); auto* at = (const char*)(head + 1);
    for (uint32_t c = 0; c < head->ncmds; c++) { auto* lc = (const load_command*)at; if (lc->cmd == LC_UUID) { uuid_string_t u; uuid_unparse_lower(((const uuid_command*)lc)->uuid, u); fprintf(out, "IMAGE\t%s\t%s\n", strrchr(path, '/') + 1, u); } at += lc->cmdsize; }
  }
  fprintf(out, "END\n"); fflush(out); return nullptr;
}
__attribute__((constructor)) static void Init() {
  const char* log = getenv("PROBE_LOG"); const char* name = getprogname();
  if (!log || strstr(name, "Helper")) return;
  out = fopen(log, "a");
  Method m = class_getInstanceMethod(NSScreen.class, @selector(visibleFrame)); auto was = (NSRect(*)(id, SEL))method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^NSRect(id self) {
    if (!armed || !pthread_main_np() || in_visible) return was(self, @selector(visibleFrame));
    busy = true; auto stack = Stack(); busy = false;
    in_visible = 1; NSRect r = was(self, @selector(visibleFrame)); int asks = in_visible - 1; in_visible = 0;
    auto& g = visible[stack]; g.stack = stack; g.calls++; g.asks += asks; last_ask = Now(); return r;
  }));
  pthread_t t; pthread_create(&t, nullptr, Run, nullptr);
}
