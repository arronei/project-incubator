# Corrected Chromium tests

`tools/stack-tree.py make` adds every diff here to the builds on all systems, after the patches. They change only Chromium's own web tests and what
only its test browser has (`content/test`), and the same corrected test runs with the features on, off and in plain Chromium. They're never part of a published patch.

- A diff has to change the test itself, not only its comparison page, or name the tests it corrects in lines that start with `Corrects:`, before the first file: results confirmed for the earlier text of a test don't count for the corrected one
  (`Get-TestFix` in `daily/flaky.ps1`), and that goes by these names.
- A diff that no longer applies to a newer Chromium is left out, and the run says so. Then look whether Chromium corrected the test itself.

`marker-font-order.diff`: `marker-text-combine-upright-dynamic.html` passed or failed by the time its font arrived. In Chromium without any patch, the
combined marker gets another width when the font is there first. Now the test has the font arrive after the change, a second test before it, each with a
comparison page of the same order, and both must pass. Approved on January 1, 2027.

`mock-clipboard-reset.diff`: the test browser's stand-in clipboard kept custom formats after a new write and between tests, unlike a real one, so later tests in
the same browser counted too many formats. A prebuilt test browser from Google doesn't have this correction, so these tests are never compared with it (`Test-BrowserFixed`): they
count until they pass.

`pointerlock-rawupdate.diff`: `pointerevent_pointerrawupdate_in_pointerlock.https.html` sent its clicks and moves without waiting for the page, so on a slow
build the pointer moved before the browser knew about the listener, also without any patch. Now each move waits for the listeners. It checks the same as before.

`middle-click-windows.diff`: the three `synthesized-middle-click-*` tests opened themselves in a new window, which ran the test again and opened the next one.
One that was still there at the end counted as a leak, in Chromium without any patch too: 63 of 1,200 runs on Linux, and none of 1,200 with this correction. Now the click opens an
empty page. What they check is the same, and a window that really leaks is still found.

`tall-iframe-picture.diff`: `cross-origin-tall-iframe-rendering.sub.html` took its picture before the iframes in other processes were drawn, also in Chromium without any patch (85 of
120 runs on Linux, none of 120 with this correction). Now it waits 30 frames instead of 3. The comparison picture is the same, and an iframe that's never drawn still fails.
