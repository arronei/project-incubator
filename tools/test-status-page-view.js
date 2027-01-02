// Looks at the private status page in a real browser, at the size of a phone and of a desktop screen, with cards of every kind:
//   node tools/test-status-page-view.js [folder for pictures]
// Needs Playwright with its Chromium. Nothing but this computer is used.
const { chromium } = require("playwright");
const fs = require("fs"), http = require("http"), path = require("path");
const dir = process.env.STATUS_PAGE_DIR || path.join(__dirname, "..", "dashboard"), pictures = process.argv[2];
const now = Date.parse("2027-01-02T04:00:00Z") / 1000;   // January 1, 8:00 PM Pacific
const h = 3600, base = { version: "2027-01-02.1", received: now - 5, sent: now - 5, active: now - 10, cpu: 41, disk_free: 169e9, alive: true, hand: {}, next: [], recent: [], failures: [] };
const step = (label, state, more) => ({ name: label, label, state, ...more });
const working = {
  ...base, name: "Working", about: "A computer", state: "working", headline: "hidden-visually: speed check", since: now - h, eta: now + 20 * h, eta_note: "All the steps",
  part: { eta: now + 2 * h, eta_from: null, eta_note: "This step only. As planned for this step" }, progress: { done: 1, total: 3, unit: "steps" }, rest: {},
  steps: [step("toasts: speed check", "done", { start: now - 3 * h, end: now - h }), step("hidden-visually: speed check", "now", { start: now - h, end: null, about: [3 * h, 3 * h] }),
    step("iframe-poster: speed check", "todo", { about: [4 * h, 4 * h] })],
  also: ["A test by hand"], after: [{ label: "Trial of two more kinds (only here: needs a quiet computer)", about: [10 * h, 10 * h] }, { label: "Nightly run at 6:00 PM" }],
  recent: [{ at: now - h, text: "toasts: speed check: ran to its end" }],
};
const cards = [
  working,
  { ...working, name: "Full build", steps: [step("Build Default", "done", { start: now - 2 * h, end: now - h }), step("Batch 1: 10 patches", "now", { start: now - h }), step("Batch 2: 10 patches", "todo")], headline: "Testing 20 patches, batch 1 of 2",
    progress: { done: 12, total: 20, unit: "patches tested" }, part: null, also: null },
  { ...base, name: "Idle", state: "idle", headline: "Nothing running", note: "Last job: Speed checks. It ran to its end.", ended: now - h, alive: false, next: ["Nightly run at 6:00 PM"] },
  { ...working, name: "Doubtful", doubt: ["“Up next” doesn't have what the plan says: Trial", "It counts 2 of 3 steps, and its list has 1 of 3"] },
  { ...base, name: "Idle, doubtful", state: "idle", headline: "Nothing running", alive: false, doubt: ["It says that nothing runs, and build or test programs are at work"] },
  { ...working, name: "Quiet", active: now - 2 * h },
  { ...working, name: "Copying", active: now - 600, alive: false, steps: [{ name: "c", label: "Copy the files", state: "now", start: now - 600, about: [5400, 5400] }] },
  { ...working, name: "Copying too long", active: now - 600, alive: false, steps: [{ name: "c", label: "Copy the files", state: "now", start: now - 600, about: [300, 300] }] },
  { ...working, name: "Silent", received: now - 400, sent: now - 400 },
  { ...working, name: "Off", off: now - 60, received: now - 90 },
  { ...base, name: "Failed", state: "failed", headline: "The nightly run stopped with an error", note: "A script stopped.", ended: now - h },
  { ...working, name: "Long words", headline: "x".repeat(140), steps: [step("<img src=x onerror=document.title='broken'>", "now", { start: now - 60 }), step("averyveryverylongnamewithoutanyspaces".repeat(4), "todo")], progress: { done: 0, total: 2, unit: "steps" } },
  { ...working, name: "Strange", steps: 5 },
  { ...working, name: "Late", part: { eta: now - 2 * h }, eta: now + h },
  { ...base, name: "Paused, off", state: "idle", headline: "The nightly run is paused for the day", note: "10 of 66 patches tested. It goes on with the others at its next start.", ended: now - h, off: now - 60, received: now - 90 },
  { ...base, name: "Yesterday", state: "idle", headline: "Nothing running", note: "Last job.", ended: now - 21 * h },
  { ...working, name: "Lengths", steps: [step("toasts: speed check", "now", { start: now - 60, end: null, about: [1200, 3500] })] },
  { ...working, name: "Two minutes", received: now - 120 },
  { ...base, state: "idle", headline: "Nothing running", ended: now - h, off: now - 60, received: now - 90, name: "Off, work done", note: "Last job: Speed checks. It ran to its end.", after: [{ label: "Trial of two kinds" }, { label: "Turns off" }] },
  { ...base, state: "idle", headline: "Nothing running", ended: now - h, off: now - 60, received: now - 90, name: "Off, to look at", note: "20 patches tested. 2 patches need a look." },
  { ...base, state: "idle", headline: "Nothing running", ended: now - h, off: now - 60, received: now - 90, name: "Off, nothing done", note: "GitHub or Chromium’s server couldn’t be reached." },
  { ...working, name: "Off, one failed", off: now - 60, received: now - 90, steps: [step("First", "failed", { start: now - 3 * h, end: now - 2 * h }), step("Second", "done", { start: now - 2 * h, end: now - h })] },
  { ...working, name: "Off, not begun", off: now - 60, received: now - 90, steps: [step("First", "todo"), step("Second", "todo")] },
  { ...base, name: "By hand", state: "idle", headline: "Nothing running", ended: now - h, alive: false, hand: { at: now - 60, now: "Builds are done. Running the comparison by hand", next: [] } },
  { ...base, name: "Done by hand", state: "idle", headline: "Nothing running", ended: now - h, alive: false, hand: { at: now - 60, now: "Everything is done, turning off", next: [] } },
  { ...working, name: "Left out", left_out: true, rest: { until: now + 2 * h }, later: [{ label: "Too long", about: [4 * h, 4 * h] }], after: [] },
  { ...working, name: "Another day", later: [{ label: "Too long", about: [4 * h, 4 * h] }], after: [] },
  { ...working, name: "Long path", warnings: ["external/wpt/" + "averylongfoldername/".repeat(8) + "test.html"] },
  { name: "New", about: "" },
  { ...base, name: "Older", version: "2026-12-20.1", state: "working", headline: "Building", since: now - 60 },
];
let lost = false, clock = now, bad = 0, count = 0;
const check = (what, got, want = true) => { count++; if (JSON.stringify(got) !== JSON.stringify(want)) { bad++; console.log(`FAILED ${what}\n   got  ${JSON.stringify(got)}\n   want ${JSON.stringify(want)}`); } };
const server = http.createServer((q, a) => {
  if (lost) return q.socket.destroy();
  if (q.url.startsWith("/status.json")) return a.end(JSON.stringify({ now: clock, computers: cards }));
  if (q.url === "/") { a.setHeader("Content-Type", "text/html; charset=utf-8"); return a.end(fs.readFileSync(path.join(dir, "page.html"))); }
  a.statusCode = 404; a.end();
});

(async () => {
  await new Promise(r => server.listen(0, "127.0.0.1", r));
  const browser = await chromium.launch(), url = `http://127.0.0.1:${server.address().port}/`;
  try {
    for (const [size, options] of [["phone", { viewport: { width: 360, height: 780 }, hasTouch: true, isMobile: true }], ["desktop", { viewport: { width: 1280, height: 900 } }]]) {
      const page = await browser.newPage({ ...options, timezoneId: "Asia/Tokyo" }), errors = [];   // the times stay Pacific
      page.on("pageerror", e => errors.push(e.message));
      await page.clock.install({ time: new Date(now * 1000) });
      await page.goto(url);
      await page.waitForSelector("section");
      const box = name => page.locator(`section[data-name="${name}"]`), text = async name => (await box(name).innerText()).replace(/\s+/g, " ");
      const state = async name => (await box(name).locator(".state").innerText()).replace(/[^A-Za-z ]/g, "").trim();
      const has = async (name, ...words) => { const t = (await text(name)).toLowerCase(); for (const w of words) check(`${size}, ${name}: “${w}”`, t.includes(w.toLowerCase())); };
      const wide = () => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
      check(`${size}: every computer has a card`, await page.locator("section").count(), cards.length);
      for (const [name, want] of [["Working", "Working"], ["Full build", "Working"], ["Idle", "Idle"], ["Doubtful", "Unclear"], ["Idle, doubtful", "Unclear"], ["Quiet", "Gone quiet"], ["Copying", "Working"], ["Copying too long", "Gone quiet"], ["Silent", "Not reporting"], ["Off", "Off"], ["Failed", "Failed"], ["New", "Not set up yet"], ["Two minutes", "Not reporting"], ["By hand", "Working"], ["Done by hand", "Idle"]])
        check(`${size}, ${name}: its state`, await state(name), want);
      await has("Working", "hidden-visually: speed check", "Started 7:00 PM, 1 h ago", "1 of 3 steps", "33%", "Step ends: ~10:00 PM", "All steps end: ~Jan 2, 4:00 PM".replace("~Jan 2, ", "Jan 2, ~"), "Beside it: A test by hand",
        "toasts: speed check", "iframe-poster: speed check", "~4 h", "Up next", "Trial of two more kinds, ~10 h", "Nightly run at 6:00 PM", "Latest results", "41% busy", "169 GB free");
      check(`${size}: the bar is as long as the count says`, await box("Working").locator(".bar").first().evaluate(b => Math.round(100 * b.firstElementChild.getBoundingClientRect().width / b.getBoundingClientRect().width)), 33);
      check(`${size}: the steps' marks`, (await box("Working").locator("ul.steps li").allInnerTexts()).map(t => t[0]), ["✓", "●", "○"]);
      await has("Full build", "Testing 20 patches", "12 of 20 patches tested", "60%", "Batch 2: 10 patches", "Nightly run at 6:00 PM");
      await has("Idle", "Nothing running", "It ran to its end", "Ended 7:00 PM", "Nightly run at 6:00 PM");
      await has("Doubtful", "can’t be trusted right now", "doesn't have what the plan says: Trial", "It counts 2 of 3 steps", "hidden-visually: speed check");
      await has("Idle, doubtful", "can’t be trusted right now", "programs are at work");
      await has("Quiet", "Nothing has changed for 2 h");
      await has("Silent", "Last heard from at 7:53 PM", "may be off, asleep or offline");
      check(`${size}: an old card doesn't show its steps as if they were new`, await box("Silent").locator("ul.steps").count(), 0);
      await has("Off", "Turned off at 7:59 PM", "It was still working: hidden-visually: speed check", "Not begun: iframe-poster: speed check");
      await has("Strange", "can’t be shown");
      await has("Late", "Step ends: ~6:00 PM, running late");
      await has("Paused, off", "10 of 66 patches tested");
      await has("Off, work done", "Its work was done.", "Still planned: Trial of two kinds.");
      await has("Off, to look at", "2 patches need a look.");
      await has("Off, nothing done", "couldn’t be reached");
      await has("Off, one failed", "This didn’t run to its end: First.");
      await has("Off, not begun", "turned off before its first step", "Not begun: First; Second.");
      await has("By hand", "Running the comparison by hand");
      await has("Left out", "Left out, no time for them before 10:00 PM: 1", "Too long");
      check(`${size}: what was left out isn't promised`, /another day/i.test(await text("Left out")), false);
      await has("Another day", "Steps for another day: 1", "The step for another day");
      await has("Lengths", "20 min to 1 h");
      await has("Yesterday", "Dec 31,");
      await has("Older", "Building", "older version");
      await has("Long words", "<img src=x");
      check(`${size}: a text is never markup`, [await page.title() === "broken", await page.locator("section img").count()], [false, 0]);
      check(`${size}: nothing is wider than the screen`, await wide(), 0);
      check(`${size}: every text fits in its card`, await page.evaluate(() => [...document.querySelectorAll("section *")].filter(e => e.getBoundingClientRect().right > e.closest("section").getBoundingClientRect().right + 1).map(e => e.className || e.tagName)), []);
      check(`${size}: the words undefined, NaN and null aren't there`, /undefined|NaN|\bnull\b|Invalid Date/.test(await page.locator("body").innerText()), false);
      await box("Working").locator("details", { hasText: "Latest results" }).locator("summary").click();
      check(`${size}: the results open`, await box("Working").getByText("toasts: speed check: ran to its end").isVisible());
      if (pictures) await page.screenshot({ path: path.join(pictures, `${size}.png`), fullPage: true });
      clock = now + 30; await page.clock.runFor(6000);
      await page.waitForFunction(() => /8:00:30/.test(document.getElementById("clock").innerText.replace(/\s/g, "")));
      check(`${size}: an open list stays open`, await box("Working").getByText("toasts: speed check: ran to its end").isVisible());
      check(`${size}: no old data, no banner`, await page.locator("#lost").isVisible(), false);
      clock = now + 120; await page.clock.runFor(6000);   // the computers have stopped sending, and the page's host goes on
      await page.waitForFunction(() => document.querySelector('section[data-name="Working"] .state').innerText.includes("Not reporting"));
      check(`${size}: a card without news says so`, await state("Working"), "Not reporting");
      lost = true;
      for (let i = 0; i < 6; i++) { await page.clock.runFor(5000); await page.waitForTimeout(50); }
      check(`${size}: without the host, the page says that it's old`, [await page.locator("#lost").isVisible(), await page.locator("#computers").evaluate(e => e.classList.contains("old")), (await page.locator("#clock").innerText()).trim()], [true, true, "Not live"]);
      await page.clock.fastForward(26 * 3600 * 1000); await page.waitForTimeout(100);
      check(`${size}: and since which day`, (await page.locator("#lost").innerText()).includes("at Jan 1, 8:00 PM"));
      lost = false; clock = now; await page.clock.runFor(6000);
      await page.waitForFunction(() => document.getElementById("lost").hidden);
      check(`${size}: and it's live again when the host is back`, await state("Working"), "Working");
      check(`${size}: no errors`, errors, []);
      await page.close();
    }
  } finally { await browser.close(); server.close(); }
  console.log(`${count - bad} of ${count} checks passed`);
  process.exit(bad ? 1 : 0);
})().catch(e => { console.error("FAILED", e.message); process.exit(1); });
