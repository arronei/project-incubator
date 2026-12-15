# CLAUDE.md — Chromium checkout (Project Incubator)

Source of truth: github.com/arronei/project-incubator. Copied into the Chromium `src` checkout, where it is listed in `.git/info/exclude`.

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
Each proposal's patches live beside it in its proposal repo, for example
`D:\GitHub\HTML-Additions\highlight-attribute\patch\`: `YYYY-MM-DD.patch` (from `git format-patch main --stdout`)
and `README.md` filled in from `templates/patch-README.md` (its `{{...}}` placeholders: revision, flag, coverage, tests, changes).
### The chrome://flags switches
There are exactly two `chrome://flags` entries: **Enable HTML Additions** and **Enable CSS Additions**. Each one has a
generic description and links to https://arronei.github.io/HTML-Additions/ or https://arronei.github.io/CSS-Additions/.
A base patch per family adds them, so proposal patches never touch the flags code and stack without conflicts:
- Base patch (one per family, published at `daily-patch/base.patch` in each proposal repo, applied first):
  - `runtime_enabled_features.json5`: an umbrella feature `HTMLAdditions` or `CSSAdditions`, `status: "experimental"`.
    Its base::Feature `blink::features::kHTMLAdditions` is generated automatically.
  - `chrome/browser/about_flags.cc`: an entry with `FEATURE_VALUE_TYPE(blink::features::kHTMLAdditions)`, `kOsAll`.
  - `chrome/browser/flag_descriptions.{h,cc}`: the name, description and link.
  - `chrome/browser/flag-metadata.json`: owners and expiry.
  - `tools/metrics/histograms` `LoginCustomFlags` enum, which only `about_flags_unittest` checks.
- Each proposal patch only adds its own feature with `implied_by: ["HTMLAdditions"]` (or `CSSAdditions`).
  `--enable-blink-features=<Feature>` still turns on that one proposal, which content_shell needs because it has no flags page.