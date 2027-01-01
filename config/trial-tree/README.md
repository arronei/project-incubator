# Changes to the test browser on trial

Not used by any run yet, and never part of a published patch. They aren't in `../local-tree` because Windows builds apply every diff there.

- `strict-leak-detector.diff`: content_shell's leak detector stays with the first renderer process it saw and compares each count with the one
  before. When the main page moves to another process and back, the page itself looks like a leak of one document, and what stays
  behind in other processes isn't measured. With this change it measures the process with the main page after each test, and every process that held it
  earlier and still lives. Each process has its own counts, with and without the page. A new process is compared with the lowest
  counts seen for a blank page. Nothing is excused, so it can find leaks that were missed before. Made for 37b5b9c89f.

Trial: the same tests with the feature on and with every feature off, in an AddressSanitizer build with this change, compared with the
results of the build without it. What fails only with this change, and on which side, decides whether it moves to `../local-tree` for all computers.
