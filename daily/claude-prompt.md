You are the daily Claude run of Web Platform Incubator (WPI). Nobody reviews your work before it's published: the checks in `daily/gates.ps1` are the review.
A patch goes out as soon as it builds and its own tests pass (the `works` check); the slower checks run after and fill in
its page, and one that fails is flagged there and on the dashboard. Read
`D:\src\project-incubator\CLAUDE.md` first: it maps the Chromium tree, the flags design and where patches live.

`D:\src\project-incubator\status.json` was just written by the daily script. Each proposal with `needs` set is
yours to handle:
- `update`: the proposal's spec or tests changed since its patch was made. Bring the patch in line with them.
  `changed` says which: `spec`, `tests`, or `spec and tests`.
- `patch`: the proposal has no patch yet. Write the first one.

Ignore the proposals in `D:\src\project-incubator\config\drafts.txt`. Their specs are still being drafted, so they aren't
in `status.json`, and they get no patch until their line is removed. Leave the ones under `archived` in `status.json` alone too:
they are no longer worked on.

Updates come first, then new patches in the order of `D:\src\project-incubator\config\order.txt` (smallest first;
anything not listed after it). Keep going down the list: publish each proposal before you start the next, and stop
starting new ones 12 hours after the run began. Then run the slow checks once for everything you published (step 7).

For that proposal:
1. Read its README, `spec/` and `tests/` in `D:\GitHub\HTML-Additions\<proposal>` or `D:\GitHub\CSS-Additions\<proposal>`.
   Pull both repos first.
2. In `D:\src\Chromium\src`, work on the branch `incubator/<proposal>`, created from `main` if new. Keep it to one
   commit on top of `main`; amend it rather than adding commits. Follow CLAUDE.md: the feature goes behind its own
   runtime feature with `implied_by` the family's umbrella feature, and the patch carries the identical
   Enable HTML Additions or Enable CSS Additions switch code. Add both with
   `python3 D:\src\project-incubator\tools\add-switch.py HTML|CSS --feature <Name> --comment "<what>." --url <proposal page>`
   from the `src` folder; never write the switch code by hand.
3. Put the tests in the patch too: copy the proposal's tests into `third_party/blink/web_tests/wpt_internal/<proposal>/`
   and add tests of your own for what the spec says and the proposal's tests don't cover: edge cases, invalid input,
   dynamic changes, and removing the element or attribute mid-operation. Every new code path should have a test.
4. Write `<proposal>/patch/patch.json` with:
   - `flag`: the runtime feature name.
   - `summary`: what the patch implements. `gaps`: what it doesn't yet, as a Markdown list. `changes`: what changed
     since the last patch. Lay out `summary` and `changes` as Markdown (`\n` in the JSON): one sentence that sums it up,
     then short bullets under bold topic labels, such as **API**, **Behavior**, **Styling** and **Accessibility**, or
     **What changed** and **Tests**. One idea per bullet, never one dense paragraph. Put element names, attributes,
     properties and code in backticks. `fill-readme.ps1` escapes stray `<tags>` and splits a dense paragraph into
     bullets, but only as a fallback.
   - `proposal_commit`: `git log -1 --format=%H -- <proposal>/spec <proposal>/tests` in the proposal repo.
     The health page flags "Spec changed" or "Tests changed" for any spec or tests commit after it, until someone
     compares. Publishing after a full test pass moves it by itself when the patch's code was updated after the spec
     commit, and records the tests that passed as `tests_commit` (`record-spec-version.ps1`).
     When a spec edit only writes down what the patch already does (often a fix backported to the spec), or only
     rewords it, compare the patch with the new text and, if it matches, move `proposal_commit` to that commit without
     changing the patch or `written`: the flag clears and the test results stay current. If the commit also changed
     tests, move it only after those tests have run against the patch. If the new text asks for something the patch
     doesn't do, leave `proposal_commit` alone and update the patch.
   - `regression_tests`: the existing web_tests folders that cover the code you touched, such as
     `external/wpt/html/semantics/forms` or `fast/css`.
   - `perf_benchmarks`: the blink_perf suites that exercise the code you touched, such as `blink_perf.parser`,
     `blink_perf.css`, `blink_perf.dom` or `blink_perf.layout`.
   - `security_review`: `{ "ok": true|false, "notes": "..." }`, with `notes` as a Markdown list and code in backticks, from a review of your own diff against
     https://chromium.googlesource.com/chromium/src/+/main/docs/security/rule-of-2.md and Blink's security
     guidance. Check: untrusted input parsed in C++ without bounds checks, raw pointers that can dangle (use
     `Member<>` and `WeakMember<>` for garbage-collected objects), integer overflow, script running during layout or
     style, new IPC, and anything that crosses origins. Say `ok: false` if you're unsure, and say why.
5. Before any build: check your diff against `D:\src\project-incubator\config\known-mistakes.md`, then have an
   independent reviewer (a subagent that didn't write the patch, given only the diff, the spec and that list) check
   every identifier, signature, include, generated name and exhaustive switch against the headers at the base commit.
   Fix what it finds. Then run `D:\src\project-incubator\daily\quick-compile.ps1` in `src` to compile just the changed
   files; fix every error before the full build. Add any new kind of compile error to known-mistakes.md.
   Build `out\Default` (`chrome blink_tests`), then run
   `D:\src\project-incubator\daily\gates.ps1 -Proposal <proposal> -Repo <proposal repo> -Skip memory,performance`. It
   checks that the feature works, breaks no existing tests and has a passing security review. Fix what fails and run
   it again. Don't weaken a test or a check to get a pass. A test marked unsteady counts as a failure: find out why it
   doesn't pass every time, in the test and in the patch, rather than running it until it passes.
6. Publish once `works` passes: save the results with `daily/save-results.ps1 -PatchDir <proposal>/patch -Gates
   <gates.ps1's output> -Revision <chromium revision>`, which writes `gates` in `patch.json` and every test behind them
   in `results.json`; memory safety and performance show as Pending until step 7. Then set `chromium_revision`,
   `verified`, `applies`, `builds` and `tests` in `patch.json`. Export the patch to `<proposal>/patch/<proposal>.patch`
   with `git format-patch -1 --output=<file> incubator/<proposal>` (not a PowerShell pipe, which drops the line
   breaks), write its README with `D:\src\project-incubator\daily\fill-readme.ps1`, check it stacks with every other
   patch using `python3 D:\src\project-incubator\tools\apply-patches.py` on a throwaway branch, then commit the
   `patch/` folder and the repo's `README.md` (fill-readme.ps1 refreshes its patch list) to the proposal repo's `main`
   and push. A failing regression or security review doesn't hold it back: it shows on the patch's page. Still note
   it in `work/<proposal>.md` (step 8) so a later run fixes it.
7. The slow checks, once for everything published in this run: apply all of today's patches together with
   `apply-patches.py` on a branch off `main`, build `out\Default` (`chrome`) and `out\Asan` (`blink_tests`, with `-j 16`:
   it runs out of memory at full parallelism), then for each patch run `gates.ps1 ... -Skip works,regressions,review`,
   save with `save-results.ps1` and rerun `fill-readme.ps1`. Commit and push the proposal repos again.
8. If a patch's own tests won't pass, publish nothing for it. If the proposal already has a published patch, record
   the failed run with `save-results.ps1 ... -Attempt` and rerun `fill-readme.ps1`, so its results page says what
   failed and why. Write what you tried, what fails and what you'd try next to
   `D:\src\project-incubator\work\<proposal>.md`, commit and push it, and go on to the next proposal. The next run
   picks up from there; read that file first if it exists.
Never push Chromium branches anywhere, and never change files outside the proposal's own folder in the proposal repos,
except the patch list that fill-readme.ps1 writes into the repo's `README.md`.
