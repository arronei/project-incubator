# Writing a Web Platform Incubator (WPI) Chromium patch (no build)

You write one experimental Blink patch that implements a proposal from the HTML-Additions or CSS-Additions repos.
Nobody builds it while you work: a combined build of every patch runs after all writers finish, so the code must be
right by reading. Read carefully, model on existing Blink code, and keep the patch as small as the spec allows.

## Read first
- `D:\src\project-incubator\CLAUDE.md`: the Chromium map, the flags design and where patches live.
- The proposal: `D:\GitHub\<Family>-Additions\<proposal>\README.md`, `spec\index.bs` (or the spec source there), and
  every file in `tests\`. The spec is the source of truth; the tests are what must pass.
- A finished example of a patch: `git -C D:\src\chromium\src show incubator/hidden-visually` (HTML) and
  `git -C D:\src\chromium\src show incubator/matchvalue-attribute` (HTML form control). For CSS, the switch and a
  runtime-gated keyword: `git -C D:\src\chromium\src diff main` is NOT available to you; instead read
  `third_party/blink/renderer/core/css/css_properties.json5` entries that use `runtime_flag` and
  `runtime_enabled_keywords`.

## Where to work
- Your worktree is `D:\src\wt-<proposal>`, on branch `incubator/<proposal>`, a sparse checkout of Chromium with only
  `third_party/blink`, `chrome/browser` and `tools/metrics`. If the folder doesn't exist yet, wait a minute and check
  again: it's being created. Work ONLY there.
- NEVER touch `D:\src\chromium\src` (a build is running in it), other worktrees, or any other proposal's files.
- Search with the Grep tool scoped to subfolders of your worktree, never the whole tree. Chromium Code Search
  (https://source.chromium.org/chromium/chromium/src) is fine for files your sparse checkout doesn't have.
- Shell setup for PowerShell commands: `$env:TEMP='D:\src\.tmp'; $env:TMP='D:\src\.tmp'`.

Implement level 1 only. A spec may mark parts as **level 2** (later). Don't patch them yet (decided 2026-12-17): leave them out of the code, skip their tests in your `wpt_internal` copy, and record each skip in `test_changes` and the level 2 parts in `gaps`.

## What the patch contains (one commit on top of main)
1. The switch and the feature, from your worktree's root:
   `python3 D:\src\project-incubator\tools\add-switch.py HTML|CSS --feature <FeatureName> --comment "<what it is>." --url https://arronei.github.io/<Family>-Additions/<proposal>/`
   Never write or edit the switch code by hand. FeatureName is CamelCase, e.g. OutlineRadius, EnabledbyAttribute.
2. The implementation, gated on `RuntimeEnabledFeatures::<FeatureName>Enabled()` (C++), `[RuntimeEnabled=<FeatureName>]`
   (IDL), `runtime_flag: "<FeatureName>"` (a new CSS property in css_properties.json5) or `runtime_enabled_keywords`
   (a new keyword of an existing CSS property). With the feature off, behavior must not change at all.
   - New HTML attributes go in `html_attribute_names.json5`; new CSS keywords in `css_value_keywords.json5`.
   - Comments: a short `// WPI: ...` with the spec URL where the new code starts. Never put
     the project's name in anything a page or a test can see: patch versions ignore it. Mark any shortcut or
     deliberate gap with `// TODO: arronei: ...` (never `ponytail:` and never invented crbug numbers).
   - Follow Blink style (`third_party/blink/renderer/AGENTS.md`, `styleguide/c++/blink-c++.md`) and Oilpan rules
     (`Member<>`/`WeakMember<>` for GC objects, `Trace()` every member). New .cc/.h files must be added to the right
     `BUILD.gn` source list, with the standard Chromium copyright header (year 2026).
   - Keep the scope to what the spec and tests need. Where something is genuinely large (new UI, platform code
     outside Blink), implement the web-facing part and list the rest as a gap.
3. Tests in `third_party/blink/web_tests/wpt_internal/<proposal>/`: copy every file from the proposal's `tests\`
   (keep names; reftests keep their -ref files), then add `edge-cases.html` (testharness) covering what the
   proposal's tests don't: invalid values, dynamic changes (set, change, remove the attribute/property), removing the
   element mid-operation, nesting, and anything the spec calls out. Every new code path should have a test.
   Tests run in content_shell with only `--enable-blink-features=<FeatureName>`; testdriver works there.
4. Line endings LF. Then commit with the configured identity (already set up; don't change git config), message:
   ```
   [WPI] <short title>

   <2-6 lines: what it adds, how it's gated, where the tests are.>

   Not upstreamed: an experiment published by Web Platform Incubator.
   ```
   One commit only: amend (`git commit --amend`) if you change anything after.

- **Changing a test after it fails** is allowed only when the test, not the code, is wrong: a harness or setup bug, an
  environment difference, or a test that disagrees with the spec. Never change an assertion or an expected value to
  match the code. Record every such change in patch.json `test_changes` (`file`, `change`, `why`, `spec`: the spec text
  that shows the old test was wrong, or null for a harness bug). The results page lists them, and the independent
  reviewer checks each one against the spec before the patch is rebuilt. If the test is right, fix the code.
## Self-review before you finish (there's no compiler, so be the compiler)
- First go through `D:\src\project-incubator\config\known-mistakes.md`: every mistake there broke a past build.
- Every identifier you use exists with that exact signature: open the header and check. Every include is present.
- Generated names: a CSS property `foo-bar` gets `CSSPropertyID::kFooBar`, `GetCSSPropertyFooBar()`, and a longhand
  class in `properties/longhands/` only if you write one; a keyword `foo-bar` becomes `CSSValueID::kFooBar`;
  an HTML attribute `foobar` becomes `html_names::kFoobarAttr`. A ComputedStyle field from
  `computed_style_extra_fields.json5` or css_properties.json5 gets getters/setters named after `name`.
- Switch statements over enums you extended still compile (add the case or a default).
- Re-read your whole diff (`git show`) once, top to bottom, as a reviewer would.

## Then write `D:\GitHub\<Family>-Additions\<proposal>\patch\patch.json` (don't commit it; the main session
publishes) with exactly these keys:
- `flag`: FeatureName. `summary`: what the patch implements, as Markdown: one sentence that sums it up, then short
  bullets under bold topic labels, such as **API**, **Behavior**, **Styling** and **Accessibility**. One idea per bullet,
  never one dense paragraph, with element names, attributes, properties and code in backticks. `gaps`: a Markdown list of
  what it doesn't implement yet, including anything you couldn't verify by reading. `changes`: "First patch.", or for
  an update the same layout as `summary`.
- `proposal_commit`: `git -C D:\GitHub\<Family>-Additions log -1 --format=%H -- <proposal>/spec <proposal>/tests`.
- `regression_tests`: 2 to 5 existing web_tests folders covering the code you touched (check they exist under
  `third_party/blink/web_tests/`), e.g. `external/wpt/css/css-ui`. Keep them modest: under ~600 tests in total.
- `perf_benchmarks`: 1 or 2 of `blink_perf.css`, `blink_perf.dom`, `blink_perf.layout`, `blink_perf.parser`,
  `blink_perf.paint`, `blink_perf.events`.
- `security_review`: `{ "ok": true|false, "notes": "..." }`, with `notes` as a Markdown list and code in backticks: review your own diff against
  https://chromium.googlesource.com/chromium/src/+/main/docs/security/rule-of-2.md: untrusted input parsed in C++
  without bounds checks, dangling pointers, integer overflow, script running during style or layout, new IPC,
  anything cross-origin. ok:false if unsure, and say why.
- `chromium_revision`: `git -C D:\src\wt-<proposal> rev-parse main`. `written`: the current UTC time, ISO 8601.
- `gates`: `{}`. Do not add `verified`, `builds`, `applies` or `tests`.
Write it as UTF-8 without BOM, LF line endings, 2-space indent.

## Report back (your final message)
The commit hash, the files changed (`git show --stat`), anything you're unsure compiles or works, and the gaps.
