# <picture><source media="(prefers-color-scheme: dark)" srcset="design/logo/logo-dark.svg"><img src="design/logo/logo.svg" alt="" width="64" height="64" align="absmiddle"></picture>&nbsp; Web Platform Incubator

Web Platform Incubator (WPI) makes daily Chromium patches that prototype the web platform proposals in
[HTML Additions](https://github.com/arronei/HTML-Additions), [CSS Additions](https://github.com/arronei/CSS-Additions) and [JavaScript Additions](https://github.com/arronei/JavaScript-Additions),
so each proposal can run natively in Chromium, behind a runtime flag, and be tested against its conformance tests.

This repository holds the settings and the daily logic. The patches live with their proposals, in a `patch/` folder in
each proposal's directory, such as `HTML-Additions/highlight-attribute/patch/`.

## Try today's build

Each daily run copies its build, with every patch that applied, to `D:\ChromiumTry`. Run it with a throwaway profile,
then open `chrome://flags` and turn on **Enable HTML Additions** or **Enable CSS Additions**:

```powershell
D:\ChromiumTry\chrome.exe --user-data-dir=$env:TEMP\chromium-try
```

Close it before the next daily run, which replaces the copy. If it's still open, the dashboard says so, and the copy
stays as it was.
## Quality gates

Nobody reviews a patch by hand before it's published. A patch is published as soon as it's written, so people can read
and try it right away, and its page says whether it has been built and tested yet. Then it runs five checks on the
Chromium revision it names; each result shows as Pending on its page until it finishes, which can take hours. A new or
changed patch gets all five. After that,
every day against the latest Chromium, it gets the works, regressions and security checks again; the memory-safety
check reruns weekly over every patch, and performance whenever the patch changes. Between reruns, a check's last
result stands. Each patch's page lists its results and links a results page with every test behind them, and the [dashboard](https://arronei.github.io/web-platform-incubator/)
shows them for every proposal.

| Check | What it checks | Passes when |
| --- | --- | --- |
| Works | The proposal's conformance tests, plus tests written from the spec for what those miss: edge cases, invalid input, changes while the page runs, and removing an element or attribute mid-operation. The extra tests ship inside the patch. | Every test passes the first time with the feature turned on. |
| Memory safety | The same tests, and the Chromium tests for the code the patch touches, in a build with [AddressSanitizer](https://chromium.googlesource.com/chromium/src/+/main/docs/asan.md) and leak detection. | No crash, memory error or leak. A leak doesn't count if it's as common with the feature off and Chromium's own leak tests show it too. |
| No regressions | Chromium's existing web tests for the parts of the engine the patch changes. | No test fails that doesn't also fail without the patch. |
| Performance | A coarse screen with Chromium's [blink_perf](https://chromium.googlesource.com/chromium/src/+/main/docs/speed/benchmark/harnesses/blink_perf.md) benchmarks for the code the patch touches. Runs with the feature on and off alternate in the same build, three rounds, and each result is the median. | Each suite is no more than 10% slower overall with the feature on. |
| Security review | A review of the change against Chromium's [Rule of 2](https://chromium.googlesource.com/chromium/src/+/main/docs/security/rule-of-2.md) and Blink's security guidance: bounds checks on parsed input, pointers that could dangle, integer overflow, script running during style or layout, and anything that crosses origins. | The reviewer finds no issue and isn't unsure. Doubt counts as a fail. |

**Flaky tests.** A test that fails and then passes when run again still counts against the patch, because the patch may be
why. It stops counting only when repeated runs, at least 100 each way, show that it fails about as often and in the same way
without the patch, in plain Chromium too. That's checked again after 14 days or on the next Chromium version, and the
results page shows the failure rates. A crash or memory
error counts unless plain Chromium crashes in the same place, and one of the proposal's own tests is never excused.

When a check fails, including its own tests, the patch stays published, and its page and the dashboard flag the
failure until a fix passes. Its results page lists every test behind the result.

What the checks don't cover yet:

- **Fuzzing.** Random-input testing isn't part of the checks yet. The memory-safety check and the edge-case tests
  catch some of what fuzzing would.
- **Other platforms.** The checks run on Windows and Linux (see [`cloud/`](cloud/README.md)), not on macOS, Android or ChromeOS.
- **Precise performance.** The checks run on a PC that's also used for other work, so the performance check only catches large slowdowns, over 10%. Smaller ones need a dedicated performance machine.
- **Who reviews the code.** The security review is done by the same AI that wrote the patch, not by a Chromium
  security reviewer.

These patches are experiments for trying out proposals. They aren't code that's ready to ship in a browser.
## Layout

| Path | What it is |
| --- | --- |
| `CLAUDE.md` | Map of the Chromium tree for this work. Copy it into the Chromium `src` checkout. |
| `config/.gclient` | The gclient config for the checkout. |
| `config/args.gn` | GN args for `out\Default`. |
| `config/args-asan.gn` | GN args for `out\Asan`, the AddressSanitizer build the memory-safety check uses. |
| `config/drafts.txt` | Specs that are still being drafted. The daily run ignores them until their line is removed. |
| `tools/archive-proposal.py` | Archives a proposal: moves it to its repo's archive page, marks its spec as archived, and records why and its last commit. |
| `templates/patch-README.md` | The README for each proposal's `patch/` folder, with placeholders the daily scripts fill in. |
| `index.html`, `status.json` | The [health dashboard](https://arronei.github.io/web-platform-incubator/). The daily run writes `status.json`, and the page renders it. |
| `design/` | The [design guide](design/README.md) and the logo files. |
| `dashboard/` | A private live page that shows what each build computer is doing now. See [`dashboard/README.md`](dashboard/README.md). |
| `daily/run.ps1` | The daily run: finds new proposals and spec or test changes, rebases every patch onto the latest Chromium, applies them all together, builds once, runs each proposal's tests, publishes each patch to its `patch/` folder with its results, and updates the dashboard. `-DetectOnly` skips the Chromium work. |
| `daily/gates.ps1` | The five checks: it works, it has no memory errors under AddressSanitizer, it breaks no existing tests, it's no more than 10% slower in a coarse performance screen, and it passed a security review. |
| `daily/nightly.ps1`, `daily/run-full3.ps1` | The nightly run. The first starts it by itself, and the second builds every patch together, tests them and publishes the results. `tools/install-nightly.ps1` sets it up on Windows, and `tools/test-nightly.ps1` tests it. |
| `daily/fast-pass.ps1` | The same checks, except performance, for many patches in one test run per build. |
| `daily/flaky.ps1`, `daily/repeat-flaky.ps1` | The rules for tests that don't give the same result every time, and the script that repeats them to find out whether the patch is why. `tools/test-flaky.ps1` tests both. |
| `config/flaky-confirmed.json` | Tests shown to be flaky with or without a patch. The scripts write it, and entries expire. |
| `data/attempts/` | Every test attempt that wasn't a first-try pass, one file per run, for the last 30 days. |
| `daily/claude-prompt.md` | The daily Claude run, started by `run.ps1` when a proposal needs a new or updated patch. It writes patches in [`config/order.txt`](config/order.txt) order, smallest first, and publishes each as soon as it's written, with no review step; the checks fill in after. Notes on an attempt that didn't pass go in `work/`. |
| `cloud/` | The nightly run on a rented machine: starting and stopping it within a monthly limit, and its setup. See [`cloud/README.md`](cloud/README.md). |
| `.github/workflows/keeper.yml` | Looks every 30 minutes in the evening whether the rented machine should start or stop. |

## Set up

1. Install [depot_tools](https://chromium.googlesource.com/chromium/src/+/main/docs/windows_build_instructions.md) and fetch Chromium: `fetch chromium`.
2. Copy `config/.gclient` beside `src`, and `CLAUDE.md` into `src` (add `CLAUDE.md` to `src/.git/info/exclude`).
3. Create the build directory and copy `config/args.gn` into it: `gn gen out\Default`, then replace `out\Default\args.gn`.
4. Build: `autoninja -C out\Default chrome`.

## License and credit

Everything in this repository is under the [BSD 3-Clause License](LICENSE). You can use, change and share it, as long
as you keep the copyright notice. The patches live with their proposals, under those repositories' licenses.

To credit the project, you can copy this line:

> Based on [Web Platform Incubator](https://github.com/arronei/web-platform-incubator) by Arron Eicholz
