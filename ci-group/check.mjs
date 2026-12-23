import { spawn, spawnSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, mkdtempSync, openSync, readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
const [launcher, version, outDir, only] = process.argv.slice(2);
const { GpuiControl, gpuiSeedSession } = await import(resolve("scripts/benchmarks/desktop/gpui-driver.mjs"));
const { devtools } = await import(resolve("scripts/lib/instance.mjs"));
const out = resolve(outDir); mkdirSync(out, { recursive: true });
const display = process.env.DISPLAY; const began = Date.now();
const note = (text) => console.log(`  ${((Date.now() - began) / 1000).toFixed(1).padStart(6)} s  ${text}`);
const until = async (what, test, ms = 20_000) => { const end = Date.now() + ms; let last; while (Date.now() < end) { try { const found = await test(); if (found) return found; } catch (error) { if (error.final) throw error; last = error.message; } await sleep(150); } throw new Error(`timed out: ${what}${last ? ` (${last})` : ""}`); };
const run = (command, args) => { const done = spawnSync(command, args, { encoding: "utf8", timeout: 40_000, maxBuffer: 1 << 26 }); if (done.status !== 0) throw new Error(`${command}: ${(done.stderr || done.error?.message || "").slice(0, 300)}`); return done.stdout; };
const loads = new Map();
const server = createServer((req, res) => {
  const name = req.url.slice(1); if (!/^[a-z]+$/.test(name)) { res.statusCode = 404; return res.end(); }
  const nth = (loads.get(name) ?? 0) + 1; loads.set(name, nth);
  res.setHeader("Content-Type", "text/html"); res.setHeader("Cache-Control", "no-store");
  res.end(`<!doctype html><title>${name.toUpperCase()}PAGE</title><body style="font:40px sans-serif"><p>${name} page, load number <b id=n>${nth}</b><p><input id=t size=20 style="font:40px sans-serif" autocomplete=off><script>window.born=Math.random().toString(36).slice(2,9);window.got=[];addEventListener('keydown',(e)=>got.push(e.key),true)</script>`);
});
await new Promise((ready) => server.listen(0, "127.0.0.1", ready));
const at = (name) => `http://127.0.0.1:${server.address().port}/${name}`;
let shots = 0;
const shoot = (name) => { const file = join(out, `${version}-${String(++shots).padStart(3, "0")}-${name}.png`); run("import", ["-display", display, "-window", "root", file]); return file; };
const words = (file) => {
  const big = join(tmpdir(), `big-${process.pid}.png`); run("convert", [file, "-colorspace", "Gray", "-resize", "300%", big]);
  return run("tesseract", [big, "stdout", "--psm", "11", "tsv"]).split("\n").slice(1).map((line) => line.split("\t")).filter((c) => c.length > 11 && c[11].trim() && Number(c[10]) > 20)
    .map((c) => ({ text: c[11].trim(), x: c[6] / 3, y: c[7] / 3, w: c[8] / 3, h: c[9] / 3 }));
};
const isNew = (word, before) => !before.some((old) => old.text === word.text && Math.abs(old.x - word.x) < 6 && Math.abs(old.y - word.y) < 6);
const phrase = (list, wanted) => list.filter((first) => first.text === wanted[0]).map((first) => { let end = first; for (const next of wanted.slice(1)) { end = list.find((w) => w.text === next && Math.abs(w.y - first.y) < 9 && w.x > end.x && w.x - (end.x + end.w) < 14); if (!end) return null; } return { x: first.x, y: first.y, w: end.x + end.w - first.x, h: first.h }; }).filter(Boolean);
const click = (box, button = 1) => run("python3", ["scripts/linux/x11_click.py", "--display", display, "--at", `${Math.round(box.x + box.w / 2)},${Math.round(box.y + box.h / 2)}`, "--button", String(button)]);
const key = (name) => run("python3", ["scripts/linux/x11_click.py", "--display", display, "--keys", name]);
const escape = () => run("python3", ["scripts/linux/x11_click.py", "--display", display, "--keys", "Escape"]);

async function start(name, from = null) {
  const data = mkdtempSync(join(process.env.RUNNER_TEMP ?? tmpdir(), "gr-")); const home = join(data, "home");
  if (from) cpSync(from, data, { recursive: true, force: true, verbatimSymlinks: true, filter: (path) => !/Singleton|\.sock$|ardia-profile-owner/.test(path) }); else mkdirSync(home, { mode: 0o700 });
  const session = gpuiSeedSession(at("first")); session.windows[0].frame = [0, 0, 1000, 820];
  if (!from) writeFileSync(join(data, "session.json"), JSON.stringify(session)); if (!from) writeFileSync(join(data, "onboarding.json"), JSON.stringify({ version: 1, completedAt: 1 }));
  const probe = createServer(); await new Promise((ready) => probe.listen(0, "127.0.0.1", ready)); const { port } = probe.address(); await new Promise((done) => probe.close(done));
  const env = { ...process.env, ARDIA_DATA_DIR: data, HOME: home, XDG_CONFIG_HOME: join(home, ".config"), XDG_DATA_HOME: join(home, ".local/share"), XDG_CACHE_HOME: join(home, ".cache"), XDG_STATE_HOME: join(home, ".local/state") };
  delete env.ARDIA_BACKGROUND; delete env.WAYLAND_DISPLAY;
  const log = join(out, `${version}-${name}.log`);
  const child = spawn(launcher, ["--no-onboarding", "--ozone-platform=x11", "--password-store=basic", "--no-sandbox", `--remote-debugging-port=${port}`], { env, detached: true, stdio: ["ignore", "ignore", openSync(log, "a")] });
  let exited = null; child.on("exit", (code, signal) => (exited = `code ${code}, signal ${signal}`)); child.on("error", (error) => (exited = error.message));
  const kill = () => { try { process.kill(-child.pid, "SIGKILL"); } catch {} };
  try {
    const control = await GpuiControl.open(data, { alive: () => !exited, timeoutMs: 60_000 });
    return { control, port, data, stop: async () => { await control.call("quit", undefined, 5000); control.close(); for (let i = 0; i < 40 && !exited; i += 1) await sleep(200); kill(); } };
  } catch (error) { try { shoot(`${name}-nostart`); } catch {} console.log(existsSync(log) ? readFileSync(log, "utf8").split("\n").slice(-25).join("\n") : "no log"); kill(); throw error; }
}

async function pageAt(app, url, action) {
  const list = await (await fetch(`http://127.0.0.1:${app.port}/json/list`, { signal: AbortSignal.timeout(5000) })).json();
  const targets = list.filter((one) => one.type === "page" && one.url === url); if (!targets.length) return null;
  const page = await devtools(targets[0], { connectTimeout: 8000 });
  try { return await action((expression) => page.send("Runtime.evaluate", { expression, returnByValue: true, userGesture: true }, { timeout: 8000 }).then((r) => r.result?.value), page, targets.length); } finally { page.close(); }
}
const look = (app) => pageAt(app, at("field"), async (evaluate, _page, copies) => ({ ...(await evaluate("({number:document.getElementById('n').textContent,born:window.born,text:document.getElementById('t').value,history:history.length,ready:document.readyState,pageHasFocus:document.hasFocus(),inField:document.activeElement?.id==='t',keys:window.got.join('')})")), copies }));


const xdo = (...args) => run("xdotool", args).trim();
const clients = () => (run("xprop", ["-root", "_NET_CLIENT_LIST"]).match(/0x[0-9a-f]+/g) ?? []);
const lookAt = (app, name) => pageAt(app, at(name), async (evaluate, _page, copies) => ({ ...(await evaluate("({number:document.getElementById('n').textContent,born:window.born,text:document.getElementById('t').value,history:history.length})")), copies }));
const historyOf = (data) => run("python3", ["-I", "-c", "import glob,os,shutil,sqlite3,sys,tempfile\nout=[]\nfor p in glob.glob(sys.argv[1]+'/**/History',recursive=True):\n  if os.path.isfile(p):\n    t=tempfile.mktemp(); shutil.copy(p,t)\n    try: out+=[u for (u,) in sqlite3.connect(t).execute('select url from urls')]\n    except Exception as e: out.append(repr(e))\nprint(' '.join(sorted(set(out))))", data]).trim();
const place = (id) => { const text = run("xwininfo", ["-id", id]); return { x: Number(/Absolute upper-left X:\s+(-?\d+)/.exec(text)[1]), y: Number(/Absolute upper-left Y:\s+(-?\d+)/.exec(text)[1]) }; };
const clickRow = async (app, name, row) => { const id = clients().at(-1); xdo("windowactivate", "--sync", id); await sleep(500); const corner = place(id); click({ x: corner.x + 91, y: corner.y + 105 + 36 * row, w: 2, h: 2 }); await sleep(3500); shoot(`${name}-clicked`); };
const setup = async (name, kind) => {
  const already = clients(); const app = await start(name);
  try { return await arrange(app, already, name, kind); } catch (error) { try { shoot(`${name}-setup-failed`); } catch {} await app.stop().catch(() => {}); await sleep(800); throw error; }
};
const arrange = async (app, already, name, kind) => { app.call = (method, params) => app.control.must(method, params, 25_000); app.list = () => app.call("tabs.list", {});
  const seed = await until("the first page", async () => (await app.list()).find((tab) => tab.url === at("first") && !tab.loading && tab.title === "FIRSTPAGE"));
  await app.call("tabs.navigate", { tab: seed.id, url: at("base") }); await until("the base page", async () => (await app.list()).some((tab) => tab.title === "BASEPAGE" && !tab.loading));
  await app.call("new_tab", { url: at("other") }); await until("the other page", async () => (await app.list()).some((tab) => tab.title === "OTHERPAGE")); await app.call("activate_tab", { tab: seed.id });
  await app.call("apply", { ops: [{ op: "group.create", tabs: [seed.id], name: "WORKGROUP", pinned: true }] }); await sleep(1200);
  app.first = await until("the first window", () => clients().find((id) => !already.includes(id))); app.a = seed.window; xdo("windowmove", app.first, "0", "0"); await sleep(400); xdo("windowactivate", "--sync", app.first); await sleep(600); xdo("key", "ctrl+n");
  app.b = await until("window B", async () => (await app.call("windows", {})).map((w) => w.id).find((id) => id !== app.a)); await sleep(1800);
  app.second = await until("the second window on screen", () => clients().find((id) => id !== app.first && !already.includes(id))); xdo("windowmove", app.second, "560", "120"); await sleep(500); xdo("windowactivate", "--sync", app.first); await sleep(900);
  app.rows = async () => (await app.list()).map((t) => `${t.window === app.a ? "A" : t.window === app.b ? "B" : t.window}:${t.title || "(blank)"} ${t.url ? t.url.replace(at(""), "/") : "no address"}${t.group ? " in group" : ""} ${t.page}${t.active ? " *" : ""}`).join(" | ");
  app.note = async (when) => note(`${name} ${when}: ${await app.rows()}`);
  await app.note("two windows");
  app.page = kind === "both" ? "base" : "own";
  if (kind !== "both") {
    shoot(`${name}-group`); const corner = place(app.first); const spot = { x: corner.x + 85, y: corner.y + 71, w: 2, h: 2 }; click(spot, 3); await sleep(900); shoot(`${name}-menu`);
    const had = new Set((await app.list()).map((t) => t.id)); const fresh = async () => (await app.list()).find((t) => !had.has(t.id) && t.window === app.a && t.group);
    click({ x: spot.x + 92, y: spot.y + 27, w: 2, h: 2 }); let made = await until("the menu item", fresh, 5_000).catch(() => null);
    if (!made) { shoot(`${name}-menu-missed`); note(`${name} FALLBACK: the menu click made no tab, now Ctrl+Alt+T`); escape(); await sleep(400); escape(); xdo("windowactivate", "--sync", app.first); await sleep(400); xdo("key", "ctrl+alt+t"); made = await until("the shortcut", fresh, 5_000).catch(() => null); }
    if (!made) { note(`${name} FALLBACK: the shortcut made no tab, now the command over the socket`); const answer = await app.control.call("run", { command: "newTabInGroup", window: app.a }, 10_000); if (answer.error) note(`refused: ${answer.error.message}`); made = await until("no new tab in the group in A", fresh, 8_000); }
    await sleep(1200); await app.note("after New Tab in Group"); shoot(`${name}-newtab`);
    xdo("type", "--delay", "25", at("own")); await sleep(500); xdo("key", "Return");
    const there = async () => (await app.list()).find((t) => t.window === app.a && t.url === at("own") && t.title === "OWNPAGE" && !t.loading && t.group);
    if (!(await until("typing the address", there, 9_000).catch(() => null))) { shoot(`${name}-address-not-typed`); await app.note("the typed address didn't arrive"); note(`${name} FALLBACK: the address goes over the socket`); await app.call("tabs.navigate", { tab: made.id, url: at("own") }); await until("the own page never loaded in the group in A", there, 15_000); }
  }
  await pageAt(app, at(app.page), async (evaluate, page) => { await evaluate("document.getElementById('t').focus()"); await page.send("Input.insertText", { text: "typed by hand" }, { timeout: 8000 }); });
  await sleep(1500); app.before = await lookAt(app, app.page); if (app.before?.text !== "typed by hand") throw new Error("the page wasn't proven loaded before");
  if (kind === "asleep") {
    const mine = (await app.list()).find((t) => t.window === app.a && t.url === at("own")); const other = (await app.list()).find((t) => t.window === app.a && t.title === "OTHERPAGE"); await app.call("activate_tab", { tab: other.id }); await sleep(1000);
    const slept = await app.call("apply", { ops: [{ op: "tab.sleep", tabs: [mine.id] }] }); await sleep(1500); note(`${name} sleep answered ${JSON.stringify(slept).slice(0, 200)}`);
    const now = (await app.list()).find((t) => t.id === mine.id); if (!now || now.page === "loaded" || now.page === "adopted") throw new Error(`the tab in A isn't asleep: ${JSON.stringify(now?.page)}`);
  }
  if (kind === "different") {
    xdo("windowactivate", "--sync", app.second); await sleep(600); const corner = place(app.second); click({ x: corner.x + 91, y: corner.y + 141, w: 2, h: 2 }); await sleep(2500); await app.note("after the click on B's copy"); shoot(`${name}-B-clicked`);
    const inB = async () => (await app.list()).find((t) => t.window === app.b && t.url === at("yours") && t.title === "YOURSPAGE" && !t.loading && t.group);
    xdo("key", "ctrl+l"); await sleep(500); xdo("type", "--delay", "25", at("yours")); await sleep(500); xdo("key", "Return");
    if (!(await until("typing in B", inB, 9_000).catch(() => null))) { note(`${name} FALLBACK: B's address goes over the socket`); const copy = (await app.list()).find((t) => t.window === app.b && t.active); if (!copy?.group) throw new Error("B's copy of the tab isn't on screen"); await app.call("tabs.navigate", { tab: copy.id, url: at("yours") }); await until("B's own page never loaded", inB, 12_000); }
    await pageAt(app, at("yours"), async (evaluate, page) => { await evaluate("document.getElementById('t').focus()"); await page.send("Input.insertText", { text: "typed in B" }, { timeout: 8000 }); });
    await sleep(1200); app.yours = await lookAt(app, "yours"); shoot(`${name}-B-own-page`); await app.note("B went to its own page");
    const stillInA = (await app.list()).find((t) => t.window === app.a && t.group && t.url === at("own")); if (!stillInA) throw new Error(`NOT REACHED: A no longer shows its own address once B has another page: ${await app.rows()}`);
    if (app.yours?.text !== "typed in B") throw new Error("B's page wasn't proven loaded"); app.inA = stillInA.page;
  }
  if (kind === "onscreen") {
    xdo("windowactivate", "--sync", app.second); await sleep(600); const corner = place(app.second); click({ x: corner.x + 91, y: corner.y + 141, w: 2, h: 2 }); await sleep(2500); shoot(`${name}-B-shows-blank`);
    const shown = (await app.list()).find((t) => t.window === app.b && t.active); if (!shown?.group || shown.url) throw new Error(`window B doesn't show the group's blank tab: ${shown?.title} ${shown?.url}`);
  }
  await app.note("before closing A"); note(`${name} page before: ${JSON.stringify(app.before)}`); shoot(`${name}-before-close`);
  xdo("windowactivate", "--sync", app.second); await sleep(700); shoot(`${name}-window-B`);
  xdo("windowactivate", "--sync", app.first); await sleep(500); xdo("key", "alt+F4");
  const one = async () => (await app.call("windows", {})).length === 1;
  if (!(await until("Alt+F4", one, 7_000).catch(() => null))) { shoot(`${name}-still-open`); note(`${name} FALLBACK: closing window A through the window manager`); xdo("windowquit", app.first); await until("window A didn't close", one, 12_000); } await sleep(1500);
  await app.note("after closing A"); shoot(`${name}-A-closed`); note(`${name} closed list: ${JSON.stringify(await app.call("closed.list", {})).replaceAll(at(""), "/").slice(0, 700)}`);
  return app;
};
const found = async (app, name) => {
  const rows = (await app.list()).filter((t) => t.url === at(app.page)); if (!rows.length) return "NOT OPEN";
  const best = rows.find((t) => t.active) ?? rows[0]; await app.call("activate_tab", { tab: best.id }); await sleep(3500); const page = await lookAt(app, app.page).catch((error) => ({ error: error.message })); shoot(name);
  const now = (await app.list()).find((t) => t.id === best.id); return `open${now?.group ? " in the group" : ", not in a group"}, load number ${page?.number}${app.before && page?.born === app.before.born ? " (same page, not reloaded)" : " (loaded again)"}, text ${JSON.stringify(page?.text)}, Back ${now?.canGoBack ? "on" : "off"}`;
};
const clickIt = async (app, name) => {
  await clickRow(app, name, app.page === "own" ? 1 : 0); const now = (await app.list()).find((t) => t.active && t.group); await app.note("after the click on the tab");
  if (now?.url === at(app.page)) return found(app, name);
  if (now) return `opens ${now.url ? now.url.replace(at(""), "/") : "a BLANK tab, no address"} (${now.title || "no title"})`;
  return `the click opened no tab of the group; ${(await app.list()).some((t) => t.url === at(app.page)) ? "but the address is there" : "and no tab has the address"}`;
};
const reopenWindow = async (app, name) => { const answer = await app.control.call("run", { command: "reopenClosedWindow" }, 15_000); await sleep(3500); await app.note("after Reopen Closed Window"); return `${answer.error ? `(refused: ${answer.error.message}) ` : ""}${await found(app, name)}`; };
const reopenTab = async (app, name) => { const last = clients().at(-1); xdo("windowactivate", "--sync", last); await sleep(500); const steps = []; for (let i = 0; i < 3; i += 1) { xdo("key", "ctrl+shift+t"); await sleep(2500); steps.push((await app.list()).filter((t) => t.url === at(app.page)).length); if (steps.at(-1)) break; } await app.note(`after ${steps.length} times Reopen Closed Tab`); return `${steps.length} time(s): ${await found(app, name)}`; };
const say = (kind, place, answer) => console.log(`ROW ${version} | ${kind} | ${place} | ${answer}`);
const attempt = async (kind, place, body) => { try { say(kind, place, await body()); } catch (error) { try { shoot(`${kind}-${place.replace(/[^a-z]+/gi, "-")}-failed`); } catch {} say(kind, place, `FAILED ${error.message}`); } };
const different = async () => {
  await attempt("different", "B's own page after closing A", async () => {
    const app = await setup("different-close", "different");
    try {
      const tab = (await app.list()).find((t) => t.window === app.b && t.url === at("yours")); const page = await lookAt(app, "yours").catch(() => null); shoot("different-after-close"); const listed = JSON.stringify(await app.call("closed.list", {})).split(JSON.stringify(at("own"))).length - 1;
      return `A had X (${app.inA}), B had Y; now B ${tab ? `shows Y${tab.active ? " on screen" : ""}, ${page?.born === app.yours.born && page?.number === app.yours.number ? "not loaded again" : "LOADED AGAIN"}, text ${JSON.stringify(page?.text)}` : "LOST Y"}; X is in the recently closed tabs ${listed} time(s)`;
    } finally { await app.stop(); }
  });
};
for (const kind of (only ?? "loaded,asleep,both").split(",")) {
  if (kind === "different") { await different(); continue; }
  let kept = null; let before = null;
  await attempt(kind, "history and window B untouched", async () => { const app = await setup(`${kind}-quit`, kind); const open = (await app.list()).filter((t) => t.url === at(app.page)).length; const listed = JSON.stringify(await app.call("closed.list", {})).split(JSON.stringify(at(app.page))).length - 1; before = app.before; await app.stop(); const copy = mkdtempSync(join(tmpdir(), "kept-")); cpSync(app.data, copy, { recursive: true, verbatimSymlinks: true }); kept = { copy, page: app.page }; const past = historyOf(copy).split(" "); return `${open ? "window B shows the address" : "window B has no tab with the address"}; history has ${past.includes(at(app.page)) ? "the address" : "NOTHING"}; the page is in the recently closed tabs ${listed} time(s)`; });
  for (const [place, act] of [["click the tab in B", clickIt], ["Reopen Closed Window", reopenWindow], ["Reopen Closed Tab", reopenTab]]) await attempt(kind, place, async () => { const app = await setup(`${kind}-${place.replace(/[^a-z]+/gi, "")}`, kind); try { return await act(app, `${kind}-${place.replace(/[^a-z]+/gi, "")}-end`); } finally { await app.stop(); } });
  if (kept) for (const [place, act] of [["click the tab", clickIt], ["Reopen Closed Window", reopenWindow], ["Reopen Closed Tab", reopenTab]]) await attempt(kind, `after a restart: ${place}`, async () => { const name = `${kind}-restart-${place.replace(/[^a-z]+/gi, "")}`; const app = await start(name, kept.copy); app.call = (method, params) => app.control.must(method, params, 25_000); app.list = () => app.call("tabs.list", {}); app.page = kept.page; app.before = before; app.rows = async () => (await app.list()).map((t) => `${t.window}:${t.title || "(blank)"} ${t.url ? t.url.replace(at(""), "/") : "no address"}${t.group ? " in group" : ""} ${t.page}`).join(" | "); app.note = async (when) => note(`${name} ${when}: ${await app.rows()}`); try { await until("no window after the restart", async () => (await app.call("windows", {})).length > 0); await sleep(2500); await app.note("restarted"); return await act(app, `${name}-end`); } finally { await app.stop(); } });
}
server.close(); process.exit(0);
