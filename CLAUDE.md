# CLAUDE.md — Chromium checkout (Web Platform Incubator (WPI))

Source of truth: github.com/arronei/web-platform-incubator. Copied into the Chromium `src` checkout, where it is listed in `.git/info/exclude`.

## Focus
Experimental Blink web platform patches that prototype proposals from
github.com/arronei/HTML-Additions (new HTML elements/attributes) and
github.com/arronei/CSS-Additions (new CSS properties, values, selectors, at-rules).
Nearly all work lives in `third_party/blink/`. Every new feature goes behind a runtime flag.

## Where to look (all under third_party/blink/)
| Area | Path |
|---|---|
| HTML elements, attributes | `renderer/core/html/` (`html_tag_names.json5`, `html_attribute_names.json5`, `*.idl`, `parser/`, `forms/`) |
| CSS properties, values | `renderer/core/css/` (`css_properties.json5`, `css_value_keywords.json5`, `parser/`, `properties/longhands/`, `resolver/`) |
| Computed style | `renderer/core/style/` (`computed_style_extra_fields.json5`) |
| DOM | `renderer/core/dom/` |
| Layout, paint | `renderer/core/layout/`, `renderer/core/paint/` |
| Accessibility | `renderer/core/accessibility/` |
| Runtime flags | `renderer/platform/runtime_enabled_features.json5` |
| Use counters | `public/mojom/use_counter/metrics/web_feature.mojom` (+ `tools/metrics/histograms/enums.xml` at repo root) |
| Codegen scripts | `renderer/build/scripts/` |
| Tests | `web_tests/external/wpt/` (WPT), `web_tests/wpt_internal/`, `web_tests/fast/`, `web_tests/TestExpectations`, `web_tests/VirtualTestSuites` |

## Searching (the tree is 60+ GB)
- Never search from the repo root. Scope `rg` to the dirs above, for example:
```
rg -n "kPopover" third_party/blink/renderer/core/html
rg -n "accent-color" third_party/blink/renderer/core/css --glob "*.json5"
```
- Skip `out/`, `third_party/` deps outside `blink/`, `v8/`, `chrome/` unless the task needs them.
- For cross-references, history, and "who calls this", prefer Code Search: https://source.chromium.org/chromium/chromium/src
- Model a new feature on a recent, similar one: find its flag in `runtime_enabled_features.json5`, then `git log -S"FlagName"` to see every file it touched.

## Build and test (Windows, build dir out\Default)
```
autoninja -C out\Default chrome
autoninja -C out\Default blink_tests
```
```
vpython3 third_party\blink\tools\run_web_tests.py -t Default external\wpt\html\semantics
vpython3 third_party\blink\tools\run_web_tests.py -t Default --reset-results path\to\test.html
```
Run with the flag on:
```
out\Default\chrome.exe --enable-blink-features=MyFeature
out\Default\chrome.exe --enable-experimental-web-platform-features
```

## Workflow
```
git new-branch my-feature
git rebase-update
gclient sync
git cl format
```
1. One local branch per experiment, off `main`.
2. Add the flag to `runtime_enabled_features.json5` (`status: "experimental"`).
3. Gate parsing/behaviour on `RuntimeEnabledFeatures::MyFeatureEnabled()`; for CSS use the `runtime_flag` field in `css_properties.json5`; for IDL use `[RuntimeEnabled=MyFeature]`.
4. Add WPT tests (or `wpt_internal/` for non-standard ideas) and a virtual suite if the flag must be on.
5. Keep changes small and self-contained; don't edit unrelated tracked files.

## Patches
Each proposal's patch is one commit on the Chromium branch `incubator/<proposal>`. `daily/run.ps1` keeps them current;
`daily/claude-prompt.md` is the daily Claude run that writes new and updated patches.

Each proposal's patches live beside it in its proposal repo, for example
`D:\GitHub\HTML-Additions\highlight-attribute\patch\`: `<proposal>.patch` (from `git format-patch -1 --output=<file> incubator/<proposal>`;
git history keeps earlier days; add `--full-index` in a shallow or partial clone, where git writes hashes too short for a full checkout), `patch.json` (flag, summary, gaps, changes, proposal_commit and tests_commit: the spec it matches and the tests it last passed, and the daily results),
and `README.md` filled in from `templates/patch-README.md` (its `{{...}}` placeholders: revision, flag, coverage, tests, changes).
Each proposal repo has one `diff/index.html` (identical in every proposal repo) that shows any patch side by side with a file list:
`https://arronei.github.io/<Family>-Additions/diff/?patch=<proposal>`. `&version=experimental` or `no-flag` opens another version of the patch (below). The patch README links to it (`{{DIFF_URL}}`).
`fill-readme.ps1` also runs `fill-patch-index.ps1`, which fills the Patch column (Info · Diff · Demo · Results · Download; Demo only when the proposal has a native-only demo at `<proposal>/demo/`) of the proposal's row
in the proposal repo's index tables (front `README.md` and umbrella pages such as `system-media-queries/README.md`) and ends its "What it adds" cell with the last verified date.
The dashboard has the same links.
Demos load their polyfill through `resources/demo-polyfill.js` (identical in both proposal repos), which shows a native/polyfill
badge and skips the polyfill with `?polyfill=off`; give a new demo its `data-native` check, the same one its polyfill makes.
### The chrome://flags switches
There are exactly two `chrome://flags` entries: **Enable HTML Additions** and **Enable CSS Additions**. Each one has a
generic description and links to https://arronei.github.io/HTML-Additions/ or https://arronei.github.io/CSS-Additions/.
Every proposal patch is self-contained (applies alone) and stackable with any other patch of the same day:
- Each patch carries the **same** switch code, generated byte-for-byte identical by `tools/add-switch.py HTML|CSS`
  (`--feature Name` also adds the proposal's feature):
  - `runtime_enabled_features.json5`: an umbrella feature `HTMLAdditions` or `CSSAdditions`, `status: "experimental"`.
    Its base::Feature `blink::features::kHTMLAdditions` is generated automatically.
  - `chrome/browser/about_flags.cc`: an entry with `FEATURE_VALUE_TYPE(blink::features::kHTMLAdditions)`, `kOsAll`.
  - `chrome/browser/flag_descriptions.{h,cc}`: the name, description and link.
  - `chrome/browser/flag-metadata.json`: owners and expiry.
  - `chrome/browser/flag-never-expire-list.json`: permission for that expiry of -1, which `about_flags_unittest` checks.
    Patches written before 2026-12-25 don't have it; `stack-tree.py rebase` adds it when they move to a new Chromium.
  - `tools/metrics/histograms` `LoginCustomFlags` enum, which only `about_flags_unittest` checks.
- Plus the proposal's own feature with `implied_by: ["HTMLAdditions"]` (or `CSSAdditions`), in a hunk that doesn't touch
  the switch's lines.
- Stack with `git am -3`: a 3-way merge treats an identical change on both sides as clean, so the second patch's copy of
  the switch merges into nothing. Plain `git am` would fail on it.
- Adjacent insertions (two proposals' entries in the same gap of a list) conflict in plain `git am -3`, and
  `merge=union` mangles them (it dedupes shared lines like `implied_by`). `tools/apply-patches.py` applies with diff3
  conflicts and resolves exactly the both-sides-only-inserted case by keeping ours then theirs. It stops on anything
  else. `tools/test-apply-patches.sh` checks it on a toy repo. The daily run publishes the script to each proposal
  repo's `tools/` and applies all same-day patches together with it, reporting anything it can't resolve.
- For a build, never go back to `main` and apply the patches again: the build tool goes by file times, so every file
  written again recompiles whatever includes it, changed or not. `tools/stack-tree.py` stacks the patches in a scratch
  worktree (`make`), says what the difference recompiles (`cost`), and moves the checkout straight to it (`switch`).
  A patch left out with `--absent` keeps its entries in the shared name lists (`NAME_LISTS` in the script), so the
  headers generated from them don't change. Published patches aren't affected. `tools/test-stack-tree.sh` checks it.
- `daily/quick-compile.ps1` compiles only the C++ files the patches change. `run-full3.ps1` runs it right after stacking,
  and leaves out a patch that doesn't compile (see "The nightly run"). After changing it, run
  `pwsh tools/test-quick-compile.ps1` on Linux. It needs no Chromium.
- `--enable-blink-features=<Feature>` still turns on one proposal, which content_shell needs because it has no flags page.
### The nightly run
`daily/nightly.ps1` starts the night's build by itself. On Windows, `tools/install-nightly.ps1` has Task Scheduler run it every 30
minutes. It starts one run a night at the time in `daily/nightly.local.json` (its options are at the top of the script), waits while another
build or test is going, goes on with a run that was cut off, and gives a failed one a second try. It needs the user to be signed in.
- Each look first starts the private status page's reporter again if it stopped (`daily/keep-reporter.ps1`), also during a run.
- The run pushes its status from the clone it's in. Uncommitted work there is left alone and never published. Commits that aren't
  pushed, or another branch than main, would be: the run doesn't start then, says why on the health page, and looks again 30 minutes later.
- `run-full3.ps1 -Nightly` does the work. Once a week it takes a new Chromium and runs every check. Other nights (`-Daily`) stay on that
  Chromium: every check for a patch that hasn't had all of them there, its own tests for the others, and nothing if nothing changed.
- A run may go on into the day. What fails then in a way that a busy computer can cause (a timeout, a test that also passed, one of the proposal's own page
  tests) counts as always, but its patch gets every check again the next night, and the health page says so (`Test-MaybeBusy`; `"busy_hours"`, 8 AM to 6 PM). A crash or
  a memory error isn't run again for that. The nightly scripts never run the performance check. Test browsers have no window and ignore the real mouse and keyboard.
- With `"pause_at": "07:00"` (off by default) a run that's still going then starts no other batch of tests. It goes on at the next start with the batches that are left, then
  comes that night's own run, then the repeats. No check is left out. One that isn't done by the second morning goes on to its end.
- With `"repeat_unsteady": true` in its settings, a run that finished is followed by `repeat-flaky.ps1` for every unsteady test, compared with
  Google's builds of plain Chromium (`tools/get-plain-shell.py`), until 8 AM after the run's night at most. What isn't settled by then waits for the next night,
  and a repeat run that hangs is stopped an hour later.
- On a new Chromium it first builds `content_shell` in `out\Asan` without any patch, only with the mouse fix, and keeps a copy (`out\PlainAsanOwn.built`) for the
  repeats of unsteady memory checks. The build with the patches then goes on in `out\Asan`. If it fails or takes over 6 hours, the health page says so and the run goes on with Google's build.
- It takes a patch from `next-build` by itself when that branch has a later version than main (`Select-Version` in `daily/run-state.ps1`),
  so push only reviewed patches there. `next-build.txt` and `skip-tests.txt` are only for runs started by hand.
- A patch that doesn't apply or compile is left out, or main's version is built when the broken one came from `next-build`. The others go on. That version
  isn't tried again on the same Chromium: push a fixed one.
- A patch whose `depends_on` (`patch.json`) names a patch that isn't in the build is built but not tested, and the health page says so. No check
  counts then, for or against it, and its published version and results stay. `gates.ps1`, `fast-pass.ps1`, `run.ps1` and `repeat-flaky.ps1` do the same;
  `build-test-send.ps1` stops before it builds. Put the needed feature in `driver_flags` too (`--enable-blink-features=...`): some checks turn every other feature off.
- Problems go in `build.problems` of `status.json`, and the health page shows them. It's public, so they're fixed sentences, never a path or a program's
  message.
- In `<root>/.tmp`: `run-state.json` (the run and its batches), `last-runs.json` (the last weekly run, the patches that didn't build), `nightly.json`
  (tonight's tries), `nightly.log` and `full-<time>.log`.
- Before building by hand, see that no nightly run is going: `pwsh daily/nightly.ps1 -Plan` says so. `"paused": true` in the settings stops new ones.
- After changing any of these, run `pwsh tools/test-nightly.ps1` and `pwsh tools/test-flaky.ps1` on Linux, one after the other. They need no Chromium.
- The private status page (`dashboard/`) reads these logs and files. After changing `dashboard/`, or a line that a script writes to its
  log, run its tests (the table in `dashboard/README.md`). They need no Chromium. New work runs through `dashboard/steps.py`, which writes the plan and
  the progress itself: no steps or plans by hand.
### Other downloads of a patch
Each proposal's download menu also has its patch behind Chromium's own Experimental Web Platform features flag
(`<proposal>-experimental.patch`) and with no flag, always on (`<proposal>-no-flag.patch`). `tools/patch-kinds.py` makes both from
`<proposal>.patch`, so never edit them by hand. `.github/workflows/patch-kinds.yml` runs it in each proposal repo when a patch changes
(from `templates/patch-kinds-caller.yml`) and removes a file it can't make again. `config/patch-kinds.json` has the kinds that
are published (`publish`) and the corrections a script can't work out (`fixes`), such as a comment that mentions the flag: the script's
notes say where one is needed. `patch.json` has each kind under `kinds.<id>`, with its own results, apart from the published patch's.
Only the published patch is tested. The other two are compiled, all in one stack: `kinds.<id>.built` (`at`, `chromium_revision`) records it,
and the script drops it when that kind's patch changes.
A Firefox patch (`<proposal>-firefox.patch`) is written, built and tested by hand. `kinds.firefox` in `patch.json` records it, with
`firefox_revision` and `pref`, and `fill-readme.ps1` writes its section of the patch page from that.
After changing the script, run `python3 tools/test-patch-kinds.py`. It needs no Chromium.
### Publishing is hands-off
The maintainer only edits or adds specs. Nothing waits for their review. Publish early (decided 2026-12-16): a patch is published once
it builds and passes `works`; the other checks fill in after, and a failure is flagged, not unpublished. The checks are in
`daily/gates.ps1`, which runs in `out\Default` and `out\Asan` (`config/args-asan.gn`):
works (proposal tests + the patch's own `wpt_internal/<proposal>` tests, feature on), memory (those plus
`regression_tests` under ASan, with leak detection), regressions (`regression_tests` web_tests folders), performance
(`perf_benchmarks` blink_perf suites, feature on vs off in the same build, alternating, medians of 3 rounds, suite geomean at most 10% slower: a coarse screen because it runs on a PC that's also in use; `daily/speed.ps1` has the arithmetic: a side measurement that's 0 ms in most samples counts by the time it adds to its story, and a suite over the limit by its plain ratios still fails), and review (the writer's
`security_review` in patch.json). A patch that fails `works` keeps the last published version; `save-results.ps1 -Attempt`
records why on its results page (`RESULTS.md` from `results.json`, every test, written by `fill-readme.ps1`). New patches
go in `config/order.txt` order. A check still Pending reruns in the next daily run.
The weekly run (Sundays, `run.ps1 -Weekly`) moves to the latest Chromium, builds `out\Default` and `out\Asan`, and runs
every check on every patch. Other days stay on that Chromium: a new or changed patch gets every check, and the others
run their own tests (`works`). Performance reruns only when a patch changes. A patch that stops building or conflicts
is held back and its last version that built stays in the build.
### Archived proposals
A proposal that's no longer worked on is archived with `tools/archive-proposal.py <proposal> --repo <proposal repo> --reason "Why."
[--replaced-by <proposal or URL>] [--push]`, which needs Bikeshed. Archive one only when the maintainer asks. It lists the proposal in the repo's
`_data/archived.json`, which the repo's archive page shows and `daily/archived.ps1` reads: no script builds or tests it, or writes to its
`patch/` folder. `status.json` has it under `archived`, as it was at its last commit, and the dashboard shows that in a closed section at the end.
Nobody updates an archived proposal's spec, tests or patch. To bring one back, revert the commit and keep its `No-Design-Change: true` line.
### Flaky tests
Chromium's test runner tries a failed test up to three more times. A pass on a retry doesn't clear a test here, because a patch
can be why it only passes sometimes. The rules are in `daily/flaky.ps1`, used by `gates.ps1`, `fast-pass.ps1` and `repeat-flaky.ps1`:
- **unsteady**: failed, then passed. It counts against the patch until it's shown to be just as flaky without the patch.
- A test that fails every time is a **known failure** only if it also fails four times out of four, in the same way, with every
  proposal off, or passes with only this proposal on.
- Failing with every proposal off doesn't excuse a test whose output there has a name that only a stacked patch declares (in an
  `.idl` or `.json5` file): that patch's code runs with its feature off. The failure counts on that patch's page if its `regression_tests` include the
  test, and is a known failure on the other pages, which name the patch. Otherwise it counts where it was found, and
  `fast-pass.ps1` adds the test to that patch's `regression_tests` for the next run. It needs `$INCUBATOR_STACK` (below).
- A crash, memory error or leak on any attempt is a failure, also when it happens with every proposal off, because the patches' code
  is still in that build. `repeat-flaky.ps1` finds the two exceptions: the same crash in plain Chromium, and a leak that Chromium has too, below. A proposal's own test (`wpt_internal/<proposal>`) is never excused.
- A leak is a **known failure**, and stays on the page, only if all of this holds (decided 2026-12-29): it leaks at least 3 times with every
  proposal off, the same things leak on both sides, the leak rate is less than 10 points higher with the feature on (95% confidence), and
  Chromium's own leak tests show it in the last 14 days. For that, `Get-LeakRecord` reads Chromium's public test history: the test must fail at least 3 times on
  `linux-blink-leak-rel`, and clearly more often than on `linux-blink-asan-rel`, which doesn't look for leaks. If the history can't be read, the leak counts.
- With `-PlainTarget`, plain Chromium of the same revision can show the leak instead of those tests (decided 2026-12-30), also for the ASan
  build, because the leak check counts what stays alive and doesn't depend on ASan. It gets as many runs as the other sides, 100, 300 or 1,000. The leak must be
  less than 10 points more common with the feature on, for every kind of thing that leaked and every amount: if plain
  Chromium always leaks one document, two documents still count.
  In those runs a test follows only itself, and in the checks other tests, which can leave more in memory. So if the checks found more, it also runs
  among its neighbours in the folder, one after another in one browser, here and in plain Chromium, 100 or 300 times. The larger amount is allowed only if the same limits hold there.
  Results items and the confirmed list keep the largest amount of each kind (`leaked`; in the list, only as much as the side without the patch showed too), and a later leak is excused only up to that. A crash or a memory error never qualifies.
- A failure that the checks saw and 300 runs didn't is taken among its neighbors too, with the features on, off and in plain Chromium, up to 1,000 times. Where it
  fails there, that comparison is its result, with the same limits, for or against the patch. Otherwise it keeps counting.
- A test whose expected file (`<test>-expected.txt`) a patch in the build edits, such as the `webexposed/` listings, is treated
  apart, because that file holds the names of every patch that edits it. Its "only this proposal on" rerun also turns on the
  features of every patch that edits the same file. It's a **known failure** only if it passes then; failing with every proposal
  off never excuses it, and neither does `repeat-flaky.ps1`, except for a crash in plain Chromium. A patch that adds names without
  editing the file fails, and the reason says which patch added them. The item, its attempts and the confirmed list record the
  switches as `features`. The scripts find these tests from the patch files that were stacked, listed in the file
  `$INCUBATOR_STACK` names (`Save-Stack`); without that list, no test gets this treatment.
- Tests Chromium lists as sometimes failing are compared too, when they don't pass: four more runs with the feature on and off.
  One that failed every time, and passed with the feature off, is **unsteady** until `repeat-flaky.ps1` compares it in full.
  A leak in a test that Chromium lists as failing, or whose preconditions failed, is a failure like any other leak.
  So is a crash or a memory error, unless Chromium lists the test as crashing.
- "Every proposal off" names every proposal feature in the build. `run_web_tests.py` turns on all experimental features, so turning
  off only the `HTMLAdditions` and `CSSAdditions` switches leaves the others on.
- `daily/repeat-flaky.ps1` repeats unsteady tests 100 times each way, or 300 if that doesn't settle it, or 1,000
  if that doesn't either and the test runs in plain Chromium too. **flaky in Chromium** (doesn't
  count) needs all of: at least 3 failures with every proposal off, the same failure on both sides, a failure rate less than
  10 points higher with the feature on (95% confidence), and at least 3 failures in plain Chromium with no patches
  (a way of failing that only the feature-on side and plain Chromium show is fine too, if it's rare enough that the feature-off side can have missed it by chance)
  (`-PlainTarget`; `tools/get-plain-shell.py` fetches Google's prebuilt one, no build needed;
  on Windows it runs on a hidden desktop of its own, because its tests would move the mouse). Anything worse is **less steady**, which counts.
  For the memory check, plain Chromium means an ASan build of it (`-PlainAsanTarget`), with the same limits (decided 2026-12-30): our own, which the weekly
  run makes with `out\Asan`'s settings (`--own`), or Google's when that's missing (`tools/get-plain-shell.py --asan`). A crash, a memory error or a test that failed on every try in `out\Asan` still always counts, also one that Chromium lists as sometimes failing. Google's
  build has no DCHECKs and ours does, so it's faster and shows no more failures than ours.
  With `-PlainTarget` it also takes Chromium tests that failed on every try in `out\Default`, which can be chance: they stay
  **failed** unless the same comparison shows all of the above.
- A crash in `out\Default` stops counting only after a comparison with our own build without patches (`--own`, which has the same debug checks). Needed: every crash
  is at the same line of Chromium's code (the line before our patches moved it) with the same message; it's no more common than in that build; and no failure is
  more common than with every feature off. A line that a patch wrote, a header or other shared code (`base/`, `wtf/`, V8), or a crash without a
  message never matches. A timeout beside the crash has to show up with the features off too. In `out\Asan` a crash always counts, unless Chromium lists it.
  Chromium's runner can't read its own crash messages at present, so `web-tests.ps1` corrects one line of it while our tests run (`Use-CrashMessages`).
- On Linux, a test browser sometimes can't reach the screen as it starts ("Missing X server"), before it loads a page. `repeat-flaky.ps1` runs such a turn
  again, at most 3 times, if that explains every crash in it and nothing leaked. It keeps every turn's log and results in `turns/` in its output folder.
- `repeat-flaky.ps1` takes each check's newest result on its own system: from the last failed run (`attempt`), from the page, or from `failed_on`, where a failure that
  another system's result hides keeps the tests that didn't pass. What another system found is settled only there. Once everything in a hidden failure is settled, it's a pass of that same run on that system.
- `repeat-flaky.ps1 -Recorded` judges **less steady** tests again from the runs in `data/attempts`, after a change to these rules. It runs no tests.
- Our builds have fixes for a few of Chromium's own bugs, until Chromium has them (`config/chromium-fixes/`, decided 2027-01-02; rules in its README). A failure that looks like one of
  those bugs is new there, so no build without the fix, no public test history and no confirmed entry from before the fix excuses it (`Get-FixedBugs`).
- Confirmed tests are in `config/flaky-confirmed.json`, for one patch version, build, platform and Chromium revision, for 14 days
  at most. The scripts write it: don't add to it by hand.
- Every attempt that isn't a first-try pass is recorded in `data/attempts/`, one small file per run. A finished full or nightly run
  deletes days older than 30 days (`Remove-OldAttempts`); git's history keeps them.

`daily/web-tests.ps1` starts Chromium's test runner for all three scripts. It logs a test browser that hangs on exit instead of
waiting for it, and missing, old or incomplete results count as not run, never as passed.
In ASan builds a test gets 48 s, as on Chromium's own ASan computers, instead of the runner's 12 s; slow tests get five times that, as everywhere.

With `INCUBATOR_WEBDRIVER=1`, `external/wpt` tests run as on Chromium's own bots: in `headless_shell` through WebDriver
(`run_wpt_tests.py`), which waits for each step, while `content_shell` can lose mouse moves on a busy page. Chromium's lists
(`TestLists/content_shell.filter` and `chrome.filter`) say which of them stay in `content_shell`, along with `wpt_internal`, `fast/` and the like.
- It's off until it has been tried on Windows. The build needs `headless_shell` and `chromedriver`, which `blink_tests` includes; without them everything stays in `content_shell`.
- Every test runs in exactly one browser: what `run_wpt_tests.py` didn't run, `run_web_tests.py` does. `daily/webdriver-results.py` joins the results.
- In ASan builds it gets `--timeout-multiplier=5`, 50 s for an ordinary test, as Chromium gives its own ASan runs.
- Runs in two browsers are never compared. An unsteady test there needs plain Chromium's `headless_shell` too, and counts without it.
- Never pass `--enable-sanitizer` to `run_wpt_tests.py`: it turns ordinary failures into passes.

After changing any of these scripts, run `pwsh tools/test-flaky.ps1`, and `pwsh tools/test-speed.ps1` after a change to daily/speed.ps1. They need no Chromium.
### Spec changed marks
A spec commit after a patch's `proposal_commit` gives it the "Spec changed" mark, unless the commit changes nothing in `spec/index.bs` but open
issues (`Issue:` paragraphs, and `<p>` or `<div>` with `class=issue`): `daily/spec-changes.ps1`. A commit that also changes anything else counts.
After changing it, run `pwsh tools/test-spec-changes.ps1`. It needs no Chromium.
### Results from other computers
A computer that tests without push access to the proposal repos sends its results with `tools/send-results.py` to
`arronei/incubator-results`, the only repo its key can write to. GitHub jobs do the rest: each proposal repo runs
`daily/publish-results.ps1` (from `templates/publish-results-caller.yml`), and this repo runs `daily/refresh-status.ps1` for
`status.json`. A result is published only for the newest version of a patch, and only over an older run: an older Chromium, or
the same one and an earlier time. A result that was wrong is corrected with `--corrects "why"` and the wrong result's own `--ran` time, never with a made-up later time; the page shows the reason. A `next-build` version goes to main with its results when its own tests pass. Failures are
published as they are. The jobs read it
with a read-only key, the secret `RESULTS_READ_KEY` in each proposal repo, so it can be private. What's in it still ends up on
public pages, so `send-results.py` refuses anything named in `tools/send-results.local.json`
(computer names, addresses, folders; git ignores the file), and sends nothing without it. The publishing side trusts nothing in
a result file: it checks the format and keeps only known fields, as plain text. `daily/build-test-send.ps1` does a whole run on
such a computer: it stacks and builds the patches it's given, tests each with `gates.ps1` and sends the results; after changing
it, `gates.ps1` or `web-tests.ps1`, run `pwsh tools/test-build-test-send.ps1` on Linux. With `INCUBATOR_PLAIN_TARGET` set, a run repeats its own unsteady tests before it sends the results. After changing any of the others, run `pwsh tools/test-publish-results.ps1`. It needs no Chromium.

When two computers published results for the same patch, `daily/sync-repo.ps1` puts them together check by check; the rules are in
`daily/merge-results.ps1`, which `publish-results.ps1` uses too. After changing either one, run `pwsh tools/test-sync-repo.ps1`,
`pwsh tools/test-merge.ps1` (made-up stories of runs, repeats and merges; also with another `-Seed`)
and `pwsh tools/test-publish-results.ps1` (toy repos, no Chromium). A failure counts until the check passes on the same
system, so each system runs its own again: the nightly run of a computer that sends its results does so by itself, and
`daily/build-test-send.ps1 -Proposals open` does it on one without a nightly run.

`daily/speed-checks.ps1` runs the speed checks at night on a Linux computer that sends its results, on the build that `build-test-send.ps1` made last. It only takes
patches whose suites are all in `-Suites`, since a patch's speed check is one result. It sends nothing when another program disturbed the check (`tools/watch-load.py`) or
when a story gave no number. With `-DryRun` it keeps the results, and `-SendKept` sends them later; what it kept or sent isn't measured again. Its tests are in `tools/test-build-test-send.ps1`.
