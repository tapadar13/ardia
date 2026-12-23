import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, writeFileSync } from "node:fs";
import http from "node:http";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { session } from "./scripts/lib/instance.mjs";
import { tryConnectUnix } from "./scripts/linux/smoke-gpui.mjs";
const [lab, out] = process.argv.slice(2);
const PORT = 8140, SITE = `http://video.test:${PORT}`;
let plain = 0, reports = [], mode = "keep", value = "";
const server = http.createServer(async (req, res) => {
  let body = "";
  for await (const part of req) body += part;
  const engine = /Chrome\//.test(req.headers["user-agent"] ?? "") ? "chromium" : "webkit";
  if (req.url === "/report") reports.push({ engine, ...JSON.parse(body) });
  if (req.url === "/plain") plain++;
  const headers = { "Content-Type": "text/html", "Cache-Control": "no-store" };
  if (req.url === "/" && !(req.headers.cookie ?? "").includes("tok=")) headers["Set-Cookie"] = "tok=v; Path=/; Max-Age=31536000";
  res.writeHead(200, headers);
  res.end(/^\/(\?[ab])?$/.test(req.url) ? `<!doctype html><title>move</title><script>const found = localStorage.getItem("login"); if (${JSON.stringify(mode)} === "set") localStorage.setItem("login", ${JSON.stringify(value)}); if (${JSON.stringify(mode)} === "out") localStorage.removeItem("login"); fetch("/report", { method: "POST", body: JSON.stringify({ tab: location.search, found, now: localStorage.getItem("login") }) });</script>move` : "ok");
});
await new Promise((done) => server.listen(PORT, done));
const until = async (what, test, limit) => { for (const end = Date.now() + limit; Date.now() < end; await sleep(100)) { const v = await test(); if (v) return v; } throw new Error(`timed out: ${what}`); };
const settings = { defaultProfileId: "default", onboardingCompleted: true, restoreSession: true, warnBeforeQuitting: false, warnBeforeClosingWindow: false, engineMode: "automatic", pageEngine: "chromium", engineSwitchCarriesSiteData: true, cliControl: true };
const seed = session({ windows: [{ frame: [20, 40, 600, 460] }, { frame: [300, 80, 600, 460] }, { frame: [420, 260, 600, 460] }], tabs: [{ id: "p", windowId: "w1", url: `http://plain.localhost:${PORT}/plain`, title: "p" }, { id: "a", windowId: "w2", url: `${SITE}/?a`, title: "a" }, { id: "b", windowId: "w3", url: `${SITE}/?b`, title: "b" }], settings });
const bundle = (name) => join(lab, name, "Ardia.app");
export async function person(name, tag, first = true) {
  const data = join(lab, `t-${name}-${tag}`), record = join(data, "site-data-carry.json");
  let app = null, starts = 0;
  const say = (line) => console.log(`${name} ${tag}: ${line}`);
  const open = async (fresh) => {
    reports = [];
    const log = join(out, `trial-${name}-${tag}-${++starts}.app.log`);
    if (fresh) { mkdirSync(data); writeFileSync(join(data, "session.json"), JSON.stringify(seed)); writeFileSync(join(data, "onboarding.json"), JSON.stringify({ version: 1, completedAt: 1, introMusicMuted: true })); }
    execFileSync("open", ["-n", "--stdout", log, "--stderr", log, "--env", `ARDIA_DATA_DIR=${data}`, "--env", "RUST_LOG=info,ardia_app=debug,ardia_webkit=debug", bundle(name), "--args", "--disable-features=MediaRouter"]);
    const mine = () => spawnSync("pgrep", ["-f", `^${bundle(name)}/Contents/MacOS/`], { encoding: "utf8" }).stdout.trim().split("\n").filter(Boolean).map(Number);
    app = { pid: await until("the app", () => mine()[0], 30000), get exited() { return !mine().includes(this.pid); } };
    const client = await until("the control connection", () => tryConnectUnix(join(data, "ArdiaControl.sock")).catch(() => null), 30000);
    let id = 0;
    app.must = (method, params = {}) => client.request(++id, method, params);
    await app.must("hello", { protocol: 4 });
    await until("both pages of the site", () => reports.some((r) => r.tab === "?a") && reports.some((r) => r.tab === "?b"), 60000);
    await sleep(4500);
  };
  const windowOf = async (tab) => (await app.must("tabs.list")).find((x) => (x.url ?? "").endsWith(`/?${tab}`));
  const move = async (tab, to, what = "keep") => {
    mode = what; reports = [];
    const listed = await windowOf(tab);
    await app.must("windows.focus", { window: listed.window ?? listed.windowId });
    await sleep(700);
    const title = `Open Page in ${to === "webkit" ? "WebKit" : "Chromium"}`;
    let said = "";
    await until(title, () => (said = spawnSync(join(lab, "ax"), ["menu", String(app.pid), title], { encoding: "utf8" }).stdout.trim()) === "pressed", 12000).catch(() => { throw new Error(`the menu said: ${said}`); });
    const seen = await until(`tab ${tab} in ${to}`, () => reports.find((r) => r.engine === to && r.tab === `?${tab}`), 30000);
    mode = "keep";
    await sleep(4500);
    return seen.found;
  };
  const visit = async (tab, rest = 3500) => {
    reports = [];
    const listed = await windowOf(tab);
    await app.must("navigate", { tab: listed.id, url: `${SITE}/?${tab}` }).catch((e) => say(`navigate: ${e.message}`));
    const seen = await until(`tab ${tab} again`, () => reports.find((r) => r.tab === `?${tab}`), 15000).catch(() => null);
    await sleep(rest);
    return seen ? `${seen.engine}:${JSON.stringify(seen.found)}` : "didn't load";
  };
  const quit = async () => { spawnSync(join(lab, "quit"), [String(app.pid)]); await until("the quit", () => app.exited, 30000); await sleep(800); };
  const kept = () => { try { return Object.values(JSON.parse(readFileSync(record, "utf8")).profiles)[0]; } catch { return null; } };
  const base = () => JSON.stringify(kept()?.storage?.[SITE] ?? null);
  const counts = () => { const found = {}; for (const f of readdirSync(data).filter((x) => /^telemetry.*json$/.test(x))) for (const m of readFileSync(join(data, f), "utf8").matchAll(/"(site_data[a-z_]*)":\s*([1-9][0-9.]*)/g)) found[m[1]] = m[2]; return JSON.stringify(found); };
  const lose = () => renameSync(join(data, "Chromium/Default/Local Storage"), join(lab, `lost-${name}-${tag}`));
  return { say, open, move, visit, quit, kept, base, counts, lose, set: (v) => { value = v; }, mode: (m) => { mode = m; }, reports: () => reports, kill: () => { try { process.kill(app.pid, "SIGKILL"); } catch {} }, shot: () => spawnSync("screencapture", ["-x", join(out, `trial-${name}-${tag}.png`)]) };
}
