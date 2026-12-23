import AppKit
import ApplicationServices
let args = CommandLine.arguments
let what = args[1], pid = pid_t(args[2])!
guard AXIsProcessTrusted() else { print("NOT TRUSTED"); exit(3) }
let app = AXUIElementCreateApplication(pid)
func read(_ e: AXUIElement, _ name: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
func text(_ e: AXUIElement) -> [String] { [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute].compactMap { read(e, $0) as? String }.filter { !$0.isEmpty } }
func windows() -> [AXUIElement] { read(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
func settings() -> AXUIElement? { windows().first { (read($0, kAXTitleAttribute) as? String ?? "").contains("Settings") } }
var seen = 0
func walk(_ e: AXUIElement, _ depth: Int, _ visit: (AXUIElement, Int) -> Bool) -> Bool {
  seen += 1
  if seen > 6000 || depth > 60 { return false }
  if visit(e, depth) { return true }
  for child in read(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] where walk(child, depth + 1, visit) { return true }
  return false
}
switch what {
case "menu":
  guard let bar = read(app, kAXMenuBarAttribute) else { print("no menu bar"); exit(1) }
  var item: AXUIElement?
  _ = walk(bar as! AXUIElement, 0) { e, _ in if (read(e, kAXTitleAttribute) as? String) == args[3], (read(e, kAXRoleAttribute) as? String) == "AXMenuItem" { item = e; return true }; return false }
  guard let item else { print("no menu item \(args[3])"); exit(1) }
  guard read(item, kAXEnabledAttribute) as? Bool ?? false else { print("\(args[3]) is off"); exit(1) }
  print(AXUIElementPerformAction(item, kAXPressAction as CFString) == .success ? "pressed" : "refused")
case "windows": print(windows().map { read($0, kAXTitleAttribute) as? String ?? "?" }.joined(separator: " | "))
case "close":
  guard let w = settings() else { print("no Settings window"); exit(1) }
  guard let button = read(w, kAXCloseButtonAttribute) else { print("no close button"); exit(1) }
  print(AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success ? "closed" : "refused")
case "list":
  guard let w = settings() else { print("no Settings window"); exit(1) }
  _ = walk(w, 0) { e, d in let t = text(e); if !t.isEmpty { print("\(d) \(read(e, kAXRoleAttribute) as? String ?? "?") \(t.map { String($0.prefix(60)) })") }; return false }
case "read":
  let end = Date().addingTimeInterval(Double(args[3])!)
  var rounds = 0
  while Date() < end { seen = 0; if let w = settings() { _ = walk(w, 0) { e, _ in _ = text(e); return false }; rounds += 1 }; usleep(150_000) }
  print("read \(rounds) times")
case "has", "press":
  guard let w = settings() else { print("no Settings window"); exit(1) }
  let wanted = args[3]
  var hits: [AXUIElement] = []
  _ = walk(w, 0) { e, _ in if text(e).contains(where: { $0 == wanted || $0.hasPrefix(wanted + ",") }) { hits.append(e) }; return false }
  if hits.isEmpty { print("no \(wanted)"); exit(1) }
  if what == "has" { print("there"); exit(0) }
  for e in hits {
    var names: CFArray?
    AXUIElementCopyActionNames(e, &names)
    if (names as? [String] ?? []).contains(kAXPressAction), AXUIElementPerformAction(e, kAXPressAction as CFString) == .success { print("pressed \(read(e, kAXRoleAttribute) as? String ?? "?")"); exit(0) }
  }
  print("nothing to press among \(hits.count)"); exit(1)
default: exit(64)
}
