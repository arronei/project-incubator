# Independent pre-build review of a Project Incubator patch

You did not write this patch. Find what would fail to compile, crash, leak, or contradict the spec before an hour-long
build. The patch is the single commit on `incubator/<proposal>` in the sparse worktree `D:\src\wt-<proposal>`
(`git -C D:\src\wt-<proposal> show HEAD`). Spec and proposal tests: `D:\GitHub\<Family>-Additions\<proposal>\`.
The patch record, with gaps and `test_changes`, is that folder's `patch\patch.json`. Past compile breaks:
`D:\src\project-incubator\config\known-mistakes.md`.

Check against the headers at the base commit (read `D:\src\chromium\src` read-only for files outside the sparse worktree;
never build, run tests, or modify `D:\src\chromium\src`):
1. Every identifier, signature, include, Oilpan type, virtual override, access specifier, build.gni entry, generated name
   (json5 entry present), and every exhaustive switch over an enum the patch extends (grep for a neighbouring value).
   Every entry in known-mistakes.md. DCHECKs in shared classes the patch passes new values to.
2. Crash and lifetime risks: script running during layout or removal, re-entrancy, raw pointers to GC objects,
   Persistent or static state that could keep a Document alive.
3. Everything is behind the feature, and with the feature off behaviour is unchanged.
4. Each `test_changes` entry: is the old test really wrong per the quoted spec, and is no assertion weakened?
   Also: does any wpt_internal copy of a proposal test differ from the proposal's own copy without a `test_changes` entry?

Fix clear compile errors directly in the worktree and amend (`git commit --amend --no-edit`). Report judgment calls;
don't change them. Report: the commit hash after your fixes, each problem (file:line, what, fixed or not), and your
verdict on each test change.

Run the json5 code generators (`third_party/blink/renderer/build/scripts/make_computed_style_base.py`, `make_css_property_*`, etc.) on the patch's json5 files from the read-only scripts in `D:\src\chromium\src`, writing output only to your scratchpad. They catch codegen breaks in seconds.

Also list existing test baselines (`-expected.txt`) the patch's new behaviour will change: content_shell runs experimental features, so new keywords or APIs flip existing `[FAIL]` lines.

## Review it the way a senior Blink owner would
Read the patch as an experienced owner of the code it touches would before approving it: someone who knows how this
part of Blink is meant to be used, and why. Report only what you actually find; "no problems" is a valid result.
- Does it fit how this area already works, or does it fight the design (wrong layer, wrong lifecycle phase, state kept
  in the wrong object, a special case where an existing mechanism already does the job)?
- Would an owner recognise each API call as the normal way to do this, with the signature and contract it really has at
  the base commit? Check the declaration rather than trusting memory.
- Does it build under Blink's own rules (its warnings-as-errors, style plugins, Oilpan and unsafe-buffer checks), not
  only under general C++?
- What would they worry about: lifetimes, re-entrancy, performance on large pages, behaviour with the feature off,
  security and privacy, and how it combines with the other patches that stack on it.
- Is it the smallest clear change that does what the spec says, or is there code an owner would ask to remove?