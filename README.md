# Project Incubator

Daily Chromium patches that prototype the web platform proposals in
[HTML Additions](https://github.com/arronei/HTML-Additions) and [CSS Additions](https://github.com/arronei/CSS-Additions),
so each proposal can run natively in Chromium, behind a runtime flag, and be tested against its conformance tests.

This repository holds the settings and the daily logic. The patches live with their proposals, in a `patch/` folder in
each proposal's directory, such as `HTML-Additions/highlight-attribute/patch/`.

## Layout

| Path | What it is |
| --- | --- |
| `CLAUDE.md` | Map of the Chromium tree for this work. Copy it into the Chromium `src` checkout. |
| `config/.gclient` | The gclient config for the checkout. |
| `config/args.gn` | GN args for `out\Default`. |
| `templates/patch-README.md` | The README for each proposal's `patch/` folder, with placeholders the daily scripts fill in. |
| `index.html`, `status.json` | The [health dashboard](https://arronei.github.io/project-incubator/). The daily run writes `status.json`, and the page renders it. |
| `daily/run.ps1` | The daily run: finds new proposals and spec or test changes, rebases every patch onto the latest Chromium, applies them all together, builds once, runs each proposal's tests, publishes each patch to its `patch/` folder, and updates the dashboard. `-DetectOnly` skips the Chromium work. |
| `daily/claude-prompt.md` | The daily Claude run, started by `run.ps1` when a proposal needs a new or updated patch. It writes one patch and opens a pull request in the proposal repo for review. |

## Set up

1. Install [depot_tools](https://chromium.googlesource.com/chromium/src/+/main/docs/windows_build_instructions.md) and fetch Chromium: `fetch chromium`.
2. Copy `config/.gclient` beside `src`, and `CLAUDE.md` into `src` (add `CLAUDE.md` to `src/.git/info/exclude`).
3. Create the build directory and copy `config/args.gn` into it: `gn gen out\Default`, then replace `out\Default\args.gn`.
4. Build: `autoninja -C out\Default chrome`.
