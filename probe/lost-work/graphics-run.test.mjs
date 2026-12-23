import assert from "node:assert/strict";
import { test } from "node:test";

import { describeStall, describeStep, groupFacts, hasSettled, kernelDevice, parse, parseAreas, parseReads, parseStacks, passes, percentiles, placesBetween, readsBetween, stalls, swayMessage, xwaylandWindows } from "./graphics-run.mjs";

test("waits that overlap are one freeze, with what came before it", () => {
  const events = [
    { at: 100, event: "click", took: 20 }, { at: 3_000, event: "log", line: "t1 slept: unused" }, { at: 4_000, event: "asked", took: 30 },
    { at: 6_000, event: "waiting", state: "D", wchan: "folio_wait" }, { at: 6_250, event: "waiting", state: "D", wchan: "folio_wait" }, { at: 7_000, event: "graphics", pid: 9 },
    { at: 25_000, event: "click", took: 20_000 }, { at: 25_100, event: "asked", took: 19_900 }, { at: 60_000, event: "click", took: 1_200 },
  ];
  const [first, second, ...more] = stalls(events);
  assert.equal(more.length, 0);
  assert.deepEqual([first.from, first.to, first.ms, first.by], [5_000, 25_100, 20_100, ["asked", "click"]]);
  assert.deepEqual(first.before.map(({ event }) => event), ["log"]);
  assert.deepEqual(first.during.map(({ event }) => event), ["graphics"]);
  assert.equal(second.ms, 1_200);
  const text = describeStall(first, 0);
  assert.match(text, /LONG WAIT {2}20\.1 s, 0\.1 min in, seen by asked and click\n.*D\/folio_wait x2\n.*-2\.0 s log: t1 slept: unused\n.*2\.0 s graphics 9/);
  assert.deepEqual(stalls(events.filter(({ took }) => !(took > 999))), []);
});

test("the small parts", () => {
  assert.equal(percentiles([5, 1, 9]), "half within 5 ms, 99% within 9 ms, longest 9 ms, 3 in all");
  assert.equal(percentiles([]), "none");
  const message = swayMessage(4, "ab");
  assert.equal(message.toString("latin1", 0, 6), "i3-ipc");
  assert.deepEqual([message.readUInt32LE(6), message.readUInt32LE(10), message.toString("latin1", 14)], [2, 4, "ab"]);
  assert.deepEqual(xwaylandWindows({ nodes: [{ nodes: [{ shell: "xwayland", pid: 5, rect: { width: 9 }, window_properties: { class: "Ardia" } }, { shell: "xdg_shell", pid: 6 }], floating_nodes: [] }] }), [{ pid: 5, class: "Ardia", rect: { width: 9 } }]);
  assert.equal(parse(["--app", "/a", "--out", "/b", "--minutes", "1"]).minutes, 1);
  assert.throws(() => parse(["--out", "/b"]));
});

test("update passes are counted from the app's own log, inside the watched time only", () => {
  const at = (second) => Date.parse("2026-12-22T11:00:00.000Z") + second * 1000;
  const line = (second, text = "the engine didn't take the video upscaling setting: no") => `[${new Date(at(second)).toISOString()} \x1b[34mDEBUG\x1b[0m ardia_app::media] ${text}\n`;
  const log = [line(1), line(61), line(62), line(70, "something else"), line(130), line(400)].join("");
  assert.deepEqual(passes(log, at(60), at(180)), { count: 3, perSecond: 0.025, quietest: 1, busiest: 2 });
  assert.equal(passes("", at(0), at(60)).count, 0);
});

test("a long wait says what the main thread was reading", () => {
  const names = new Map([["8388609:1", "NotoSans-Bold.ttf"], ["8388609:2", "libardia_app.so"], ["8388609:3", "resources.pak"], ["8388609:4", "libc.so.6"]]);
  const reads = parseReads(["READY", "F 2000000000 5000000 8388609 1", "F 2100000000 7000000 8388609 2", "S 2200000000 900000000 0 0", "R 2300000000 1000000 8388609 3", "M 2400000000 2000000 0 0", "F 9000000000 5000000 8388609 4"].join("\n"), names);
  assert.deepEqual(reads.map(({ kind }) => kind), ["fonts", "Ardia's own code and resources", "its swapped memory", "Ardia's own code and resources", "making room for new memory", "system libraries"]);
  assert.equal(readsBetween(reads, 1_900, 2_500), "its swapped memory 0.9 s in 1 waits; Ardia's own code and resources 0.0 s in 2 waits, 2 files; fonts 0.0 s in 1 waits, 1 files; making room for new memory 0.0 s in 1 waits");
  assert.match(describeStall({ from: 1_900, to: 2_500, ms: 600, by: ["click"], before: [], during: [], main: [] }, 0, reads), /reading: its swapped memory 0\.9 s/);
  assert.equal(readsBetween([], 0, 1), "no waits over 0.2 ms seen");
  assert.equal(parse(["--app", "/a", "--out", "/b", "--squeeze", "yes"]).squeeze, true);
});

test("a stack counts for a long wait only when it was taken inside it", () => {
  const areas = parseAreas("5000-9000 r-xp 00001000 08:01 77 /tmp/a b/ardia\n9000-a000 rw-p 00000000 00:00 0 \n");
  assert.deepEqual(areas, [{ from: 0x5000, to: 0x9000, offset: 0x1000, name: "ardia" }]);
  const said = "READY\nW 3000000000 900000000 other\n\t5010 0x5010 ([unknown])\n\tffff futex_wait+0x12 (/usr/lib/libc.so.6)\n\nW 3100000000 60000000 blocked\n\nC 9000000000 0 running\n\t6000 0x6000 ([unknown])\n\n";
  const stacks = parseStacks(said);
  assert.deepEqual(stacks.map(({ at, took, state, frames }) => [at, took, state, frames.length]), [[3_000, 900, "other", 2], [3_100, 60, "blocked", 0], [9_000, 0, "running", 1]]);
  const inside = placesBetween(stacks, areas, 2_200, 3_200);
  assert.match(inside, /^2 stacks from inside the wait, 1 empty, 1 different\n\s+1 of 2 other: ardia\+0x1010 < 0xffff futex_wait$/);
  assert.equal(placesBetween(stacks, areas, 4_000, 8_000), "unknown: no stack was taken inside this wait");
  assert.equal(placesBetween(stacks, areas, 3_050, 3_200), "unknown: 1 stacks from the wait, all empty");
});

test("the numbers of a memory step", () => {
  const files = {
    "memory.current": "1048576000\n", "memory.swap.current": "104857600\n", "memory.stat": "anon 524288000\nfile 209715200\nworkingset_refault_anon 40\nworkingset_refault_file 60\n",
    "memory.events": "low 0\nhigh 0\nmax 12\noom 1\noom_kill 0\n", "memory.pressure": "some avg10=0.00 avg60=0.00 avg300=0.00 total=6000000\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=3000000\n",
  };
  const facts = groupFacts((name) => files[name]);
  assert.deepEqual(facts, { current: 1000, swap: 100, anon: 500, file: 200, back: 100, hits: 12, slowed: 0, kills: 0, some: 6_000, full: 3_000 });
  const before = { ...facts, back: 0, hits: 2, some: 0, full: 0 };
  assert.equal(describeStep({ share: 0.75, limit: 900, used: 1200, from: 0, to: 60_000, before, after: facts, samples: [{ ...facts, swap: 150 }] }), "limit 900 MiB, 75% of the 1200 MiB used at first, 1.0 min: used at most 1000 MiB, at the end 500 MiB own data and 200 MiB files; swap at most 150 MiB, 100 MiB at the end; read back 100 pages; memory.events: limit hit 10 times, slowed on purpose 0, killed 0; some process waited for memory 10% of the time, all of them 5%");
});

test("Ardia has settled after a whole minute with almost nothing read back", () => {
  const samples = (backs) => backs.map((back, at) => ({ at: at * 10_000, back }));
  assert.equal(hasSettled(samples([0, 9_000, 9_010, 9_010, 9_020, 9_020, 9_020, 9_030]), 70_000), true);
  assert.equal(hasSettled(samples([0, 9_000, 9_010, 9_010, 9_020, 9_020, 9_020, 9_900]), 70_000), false);
  assert.equal(hasSettled(samples([5, 5, 5]), 20_000), false);
  assert.equal(kernelDevice(0x801), 8 * 2 ** 20 + 1);
});
