# Local tree changes (Windows test machine only)

Applied to the Chromium checkout after the patches are stacked, left uncommitted, never part of a published patch.

- `no-cursor-warp.diff`: content_shell web tests call `MoveCursorTo(0, 0)` for each test, which on Windows is
  `::SetCursorPos` and takes the real mouse away from whoever is using the PC. With `--run-web-tests` the call is
  skipped; aura still records the position, which is all the tests read.
