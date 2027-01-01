# Corrected Chromium tests

`tools/stack-tree.py make` adds every diff here to the builds on all systems, after the patches. They change only Chromium's own web tests, so nothing
recompiles, and the same corrected test runs with the features on, off and in plain Chromium. They're never part of a published patch.

- A diff has to change the test itself, not only its comparison page: results confirmed for the earlier text of a test don't count for the corrected one
  (`Get-TestFix` in `daily/flaky.ps1`), and that goes by the files the diff names.
- A diff that no longer applies to a newer Chromium is left out, and the run says so. Then look whether Chromium corrected the test itself.

`marker-font-order.diff`: `marker-text-combine-upright-dynamic.html` passed or failed by the time its font arrived. In Chromium without any patch, the
combined marker gets another width when the font is there first. Now the test has the font arrive after the change, a second test before it, each with a
comparison page of the same order, and both must pass. Approved on January 1, 2027.
