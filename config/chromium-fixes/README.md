# Fixes for Chromium's own bugs

`tools/stack-tree.py make` adds every diff here to the builds on all systems, after the patches, until Chromium has the fix itself. They're never part of a
published patch. Unlike `config/test-tree`, they change Chromium's own code, so adding or changing one recompiles the files that use it.
Decided on January 2, 2027, with a note on the health page.

- Each diff has an entry of the same name in `fixes.json`:
  - `note`: the bug, as the health page's note says it. The note shows once published results come from a build with the fix, and goes away with the diff.
  - `crash`: the Chromium file where the bug crashes, as a pattern.
  - `leak`: for a memory leak, a pattern for the tests that can show it, looked for in the test's name, its text, and the scripts and pages that it names.
- With the fix in our build, a failure like that is new. So Chromium without the fix (Google's builds and its public test history) never excuses it, and neither does
  a confirmed entry from before the fix. Without `crash` or `leak`, an entry counts for every crash and leak; so does a diff without an entry.
- The commit of a stack names the fixes in it, and so do the results from that build (`chromium_fixes`).
- A diff that no longer applies is left out, and the run says so. Then look whether Chromium has the fix, and remove the diff and its entry.
- If something doesn't compile and no patch explains it, `run-full3.ps1` tries once more without any fix and says so on the health page.

`camera-request-crash.diff`: a camera or microphone request in an iframe that's already removed kept watching the iframe's page, which was gone, and builds with debug
checks crashed at the next memory cleanup.

`clipboard-write-leak.diff`: each text that a page wrote with `navigator.clipboard.write()` kept its whole document in memory, and so did an iframe that was removed while
an image or other file was being read for the clipboard.
