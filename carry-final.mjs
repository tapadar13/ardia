import { person } from "./carry-person.mjs";
const show = (x) => JSON.stringify(x);
for (const one of process.env.FINAL_PLAN.split(",")) {
  const [name, leg, count] = one.split(":"), tally = { rounds: 0, shared: 0, errors: 0, ...(leg === "loss" ? { webkitKept: 0, chromiumGotItBack: 0, laterSignOutTried: 0, laterSignOutReachedWebKit: 0 } : leg === "crash" ? { webkitKept: 0 } : { signOutReachedWebKit: 0 }), ...(name === "n9" ? {} : { markedUnsavedAfterQuit: 0 }) };
  for (let n = 1; n <= Number(count); n++) {
    const value = `v-${name}-${leg}-${n}`, p = await person(name, `${leg}${n}`);
    try {
      p.set(value); p.mode("set");
      await p.open(true);
      p.mode("keep");
      await p.move("a", "webkit");
      const inWebKit = await p.visit("a"), shared = p.base().includes("login") && inWebKit === `webkit:${show(value)}`;
      if (shared) tally.shared++;
      let line = `in WebKit ${inWebKit}, base ${p.base()}`;
      if (leg === "loss") {
        await p.quit();
        const field = p.kept()?.chromium_store;
        if (field?.unsaved) tally.markedUnsavedAfterQuit++;
        p.lose();
        await p.open(false);
        const first = p.reports().find((r) => r.tab === "?a"), again = await p.visit("a");
        line += `, field ${show(field) ?? "none"}; Chromium lost its storage: at the start ${first.engine}:${show(first.found)}, a few seconds later ${again}`;
        const toWebKit = await p.move("b", "webkit"), toChromium = await p.move("b", "chromium"), last = await p.visit("a");
        if (last === `webkit:${show(value)}` && again === last) tally.webkitKept++;
        if (toChromium === value) tally.chromiumGotItBack++;
        line += `; b moved to WebKit ${show(toWebKit)}, to Chromium ${show(toChromium)}, a then ${last}`;
        if (toChromium === value) {
          tally.laterSignOutTried++;
          p.mode("out"); await p.visit("b"); p.mode("keep");
          await p.move("b", "webkit");
          const gone = await p.visit("a");
          if (gone === "webkit:null") tally.laterSignOutReachedWebKit++;
          line += `; then signed out in Chromium: a has ${gone}`;
        }
      } else if (leg === "quitout" || leg === "crash") {
        if (leg === "quitout") { p.mode("out"); const last = await p.visit("b", 0); p.mode("keep"); line += `; signed out in Chromium (it had ${last}) and quit at once`; await p.quit(); }
        else { p.kill(); await new Promise((r) => setTimeout(r, 1500)); line += "; Ardia killed"; }
        const field = p.kept()?.chromium_store;
        if (leg === "quitout" && field?.unsaved) tally.markedUnsavedAfterQuit++;
        await p.open(false);
        const first = p.reports().find((r) => r.tab === "?a"), again = await p.visit("a");
        line += `, field ${show(field) ?? "none"}; next start: a first ${first.engine}:${show(first.found)}, a few seconds later ${again}`;
        if (leg === "quitout" && again === "webkit:null") tally.signOutReachedWebKit++;
        if (leg === "crash" && again === `webkit:${show(value)}`) tally.webkitKept++;
      } else {
        p.mode("out"); await p.visit("b"); p.mode("keep");
        await p.move("b", "webkit");
        const gone = await p.visit("a");
        if (gone === "webkit:null") tally.signOutReachedWebKit++;
        line += `; signed out in Chromium: a has ${gone}`;
      }
      p.say(line);
      await p.quit();
      tally.rounds++;
    } catch (error) { tally.errors++; p.say(`ERROR ${error.message}; ${show(p.reports().slice(-4))}`); p.shot(); p.kill(); await new Promise((r) => setTimeout(r, 1500)); }
  }
  console.log(`RESULT ${name} ${leg}: ${show(tally)}`);
}
process.exit(0);
