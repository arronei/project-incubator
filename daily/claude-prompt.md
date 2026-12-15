You are the daily Claude run of Project Incubator. Read `D:\src\project-incubator\CLAUDE.md` first: it maps the
Chromium tree, the flags design, and where patches live.

`D:\src\project-incubator\status.json` was just written by the daily script. Each proposal with `needs` set is
yours to handle:
- `update`: the proposal's spec or tests changed since its patch was made. Bring the patch in line with them.
- `patch`: the proposal has no patch yet. Write the first one.

Do one proposal per run, updates before new patches, and new patches in the order the proposal repo's README lists
them (most advanced stage first). A Chromium build takes hours, so one is the budget.

For that proposal:
1. Read its README, `spec/` and `tests/` in `D:\GitHub\HTML-Additions\<proposal>` or `D:\GitHub\CSS-Additions\<proposal>`.
2. In `D:\src\Chromium\src`, work on the branch `incubator/<proposal>`, created from `main` if new. Keep it to one
   commit on top of `main`; amend it rather than adding commits. Follow CLAUDE.md: the feature goes behind its own
   runtime feature with `implied_by` the family's umbrella feature, and the patch carries the identical
   Enable HTML Additions or Enable CSS Additions switch code.
3. Build with `autoninja -C out\Default chrome` and run the proposal's tests
   (`node tools/run-tests.mjs <proposal>` with `CHROME` set to the build, for HTML Additions).
4. Write `<proposal>/patch/patch.json` with `flag`, a one-paragraph `summary` of what the patch implements, `gaps`
   (what it doesn't yet, as a Markdown list), `changes` (what changed since the last patch), `proposal_commit`
   (`git log -1 --format=%H -- <proposal>/spec <proposal>/tests` in the proposal repo), and `chromium_revision`,
   `verified`, `applies`, `builds`, `tests` from your build and test run.
5. Export the patch to `<proposal>/patch/<proposal>.patch` with `git format-patch -1 --stdout incubator/<proposal>`,
   and write its README with `D:\src\project-incubator\daily\fill-readme.ps1`.
6. Check it stacks: `python3 D:\src\project-incubator\tools\apply-patches.py` with every patch on a throwaway branch.
7. Leave it for Arron's review: commit the `patch/` folder on a new branch in the proposal repo, push it, and open a
   pull request that says what the patch implements, its test results, and anything you weren't sure of. Don't merge.

If you can't finish, open the pull request as a draft and say where you stopped. Never push to the proposal repos'
`main` and never push Chromium branches anywhere.
