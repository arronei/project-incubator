# Faster builds: the trial

What the trial measures, how to go back, and how the daily and weekly runs would work after it. Nothing here is used by
the live build until the trial passes.

## Why a rebuild is slow

On 2026-12-25, dropping one patch on the same Chromium took 28,155 build steps and 2 h 12 min. The script had gone back to
`main` and applied every patch again. Chromium's build tool goes by file times, so a file written again with the same
contents recompiles everything that includes it (checked with the siso version Chromium pins).

Measured with the 59 patches of that build, dropping `truncated-text-copy` (a count of Blink's 7,567 C++ files that include
a changed file, tests aside, from the `#include` lines; generated bindings aren't counted):

| How the patches are put back | Files written | C++ files that compile again |
| --- | --- | --- |
| Now: back to `main`, then all patches | 601 | about 5,060 |
| `stack-tree.py`: only the files that differ | 9 | about 4,350 |
| The same, with the patch's names kept in the shared lists | 8 | about 110 |

Both parts are needed. Writing only what differs makes a **fix** cheap: of 255 past patch updates, 195 (76%) reach fewer
than 500 C++ files, and the median is 2. Keeping names makes a **drop** cheap, but only for the 11 of 61 patches that don't
also change a header most of Blink includes, such as `element.h`, `css_selector.h` or `computed_style_constants.h`, or
`css_properties.json5`. For the others, the median drop still reaches about 3,700.

## Design

- **Published patches don't change.** Each still applies alone. Everything happens in the build tree.
- **Stacking.** `tools/stack-tree.py make` applies the patches with the unchanged `apply-patches.py` in a scratch worktree
  and makes one commit. `switch` moves the checkout from the last stack straight to it. For the 58-patch stack, the
  result was the same as today's method, file by file.
- **A registered name whose patch is dropped.** Only lists where an unused entry is harmless keep a dropped patch's
  entries: runtime features, attribute names, CSS keywords, event names, media feature names, shadow element names and
  HTML keywords. Tag names, CSS properties and computed style fields don't, because the generated code would call classes and
  functions that aren't there. Chromium's own generators gave identical headers for the kept lists with six patches dropped.
- **Dropping is the exception.** Between Chromium updates, a patch that stops compiling is replaced by its last version
  that built on this Chromium, so its headers and lists stay as they were.
- **A spec that adds or renames a name** changes that patch's entries, and the headers generated from that list compile
  again once: up to about 4,300 C++ files. Several such changes on one day cost it once.

## The trial

On the Windows PC, after the night's tests, with no build running. About an hour, plus step 5 if there's time. It uses the
branch `claude/project-thread-93jx87` in a second worktree, so `main`'s scripts stay as they are.

Set up, in the web-platform-incubator folder:

```
git fetch origin
git worktree add ..\incubator-trial origin/claude/project-thread-93jx87
```

Then in Chromium's `src`. `$files` is the exact list of patch files, in order, that the night's build gave to
`apply-patches.py`, `$base` its Chromium commit, and `$start` where the checkout is now:

```
$tool = '..\..\incubator-trial\tools\stack-tree.py'
$cursor = '..\..\incubator-trial\config\local-tree\no-cursor-warp.diff'
$start = git rev-parse HEAD
git diff > ..\trial-uncommitted.diff
```

Adjust the two paths to where the worktree is. `trial-uncommitted.diff` should hold only the no-cursor-warp change. If it
holds anything else, stop.

For each step, note the number of steps in the dry run, the steps and minutes of the real build, and how long `make` and
`switch` took. Copy `out\Default\siso_metrics.json` after each one.

```
autoninja -C out\Default -n chrome blink_tests
Measure-Command { autoninja -C out\Default chrome blink_tests | Out-Host }
```

1. **Same patches, new method.** Expected: `git diff` shows only `win_window.cc`, and almost nothing compiles.

   ```
   $next = python3 $tool make --base $base --local $cursor @files
   git diff --stat $start $next
   git checkout -- ui/platform_window/win/win_window.cc
   python3 $tool switch
   ```

2. **A fix in one patch.** Copy `format-attribute.patch` to a temporary folder, change a comment in its new
   `format_attribute.cc`, and use the copy in `@files`. Expected: 1 file compiles, plus linking.
3. **A drop.** `python3 $tool make --base $base --local $cursor --absent truncated-text-copy @files`, then `cost` and `switch`.
   Expected: about 110 C++ files. This is the one to compare with 28,155 steps.
4. **Back again.** The full list once more, then `switch`. Expected: about the same as step 3. Then run
   `daily/gates.ps1` for `truncated-text-copy` with only `works`, and compare with the night's result.
5. **If there's time:** step 2 in `out\Asan` (`blink_tests -j 16`), and `--absent link-delegation` if it's in the build, to
   time a drop that does change a shared header.

It passes if step 1 changes nothing but `win_window.cc`, steps 2 to 4 each build in under 30 minutes, and the test results in
step 4 match. Step 1 being slow would mean something else makes files look new: check which steps ran in
`siso_metrics.json` before going on.

To go back:

```
git checkout -q $start
git apply ..\trial-uncommitted.diff
git worktree remove --force .git/incubator/tree
```

`main`'s scripts work as before from there; the next build costs what it does today.

## The daily and weekly runs

| | Weekly, from Sunday | Other days |
| --- | --- | --- |
| Chromium | Moves to the latest | Stays |
| `out\Default` | Full build | What changed |
| `out\Asan` | Full build | What changed, only if a patch changed |
| Changed patches | Every check | Every check |
| Other patches | Every check | Their own tests |
| Speed check | Changed patches, or no result yet (as now) | The same |

The weekly run drops nothing that runs today. Expected times on this PC, to be replaced by the trial's:

- **Weekly:** about 12 hours, as now.
- **A day of ordinary fixes:** about 3 hours. Building 10 to 30 minutes for each of the two builds, everyone's own tests
  60 to 100 minutes, and about 15 minutes of other checks for each changed patch.
- **A day when a patch changes a shared header or list, or a new patch arrives:** about 6 to 7 hours, because both builds
  recompile about half of Blink. Every day with patch updates so far (December 16, 17 and 22 to 25) had at least one.
  `stack-tree.py cost` says so before the build starts.

What can slip until the weekly run: a Chromium change that breaks a patch, and one patch breaking Chromium's own tests in an
area another patch covers.

`run.ps1` on this branch does all of this. It was tried end to end with five real patches and stand-ins for the
compiler and the tests, not with a real build. The PC's own `run-full` script needs the same three changes: no
`git checkout main`, `stack-tree.py make` and `switch` in place of `apply-patches.py`, and the shorter test list on daily runs.
With a faster cloud machine, running `run.ps1 -Weekly` every day turns the split off.
