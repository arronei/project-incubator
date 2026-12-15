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
| `config/args-asan.gn` | GN args for `out\Asan`, the AddressSanitizer build the memory-safety check uses. |
| `templates/patch-README.md` | The README for each proposal's `patch/` folder, with placeholders the daily scripts fill in. |
| `index.html`, `status.json` | The [health dashboard](https://arronei.github.io/project-incubator/). The daily run writes `status.json`, and the page renders it. |
| `daily/run.ps1` | The daily run: finds new proposals and spec or test changes, rebases every patch onto the latest Chromium, applies them all together, builds once, runs each proposal's tests, publishes each patch that passes every check to its `patch/` folder, and updates the dashboard. `-DetectOnly` skips the Chromium work. |
| `daily/gates.ps1` | The checks a patch must pass before it's published: it works, it has no memory errors under AddressSanitizer, it breaks no existing tests, it's no more than 3% slower, and it passed a security review. |
| `daily/claude-prompt.md` | The daily Claude run, started by `run.ps1` when a proposal needs a new or updated patch. It writes one patch and publishes it only when it passes every check, with no review step. Notes on an attempt that didn't pass go in `work/`. |

## Set up

1. Install [depot_tools](https://chromium.googlesource.com/chromium/src/+/main/docs/windows_build_instructions.md) and fetch Chromium: `fetch chromium`.
2. Copy `config/.gclient` beside `src`, and `CLAUDE.md` into `src` (add `CLAUDE.md` to `src/.git/info/exclude`).
3. Create the build directory and copy `config/args.gn` into it: `gn gen out\Default`, then replace `out\Default\args.gn`.
4. Build: `autoninja -C out\Default chrome`.
