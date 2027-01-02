# Live status dashboard

A private web page that shows what each build computer is doing right now: the current build or test run, how far along
it is, when it should finish, what failed, and what comes next. It is separate from the public
[health dashboard](https://arronei.github.io/web-platform-incubator/), which shows the state of each patch.

- A small reporter on each computer reads the logs that the builds and tests already write, and sends a summary every
  15 seconds. It only reads: it never starts, stops or changes a build.
- One computer, which should be on all the time, collects the summaries and serves the page.
- A computer that is off or has stopped reporting is shown that way, with its old status folded away.

Everything is plain Python and one HTML file, with nothing to build and no packages to install.

## Who can open it

The page has no password. Instead, the server only answers the computer it runs on and devices on the same
[Tailscale](https://tailscale.com/) network, by their address. Everything else gets a refusal, including other devices
on the same Wi-Fi.

- Every device on that Tailscale network can open the page and send a report. If you share the network with other
  people, limit who can reach the port with Tailscale's access rules.
- Don't put it behind a proxy, `tailscale serve` or `tailscale funnel`. Visitors would then seem to come from the
  computer itself, and the check would let them in.

## Install

You need Python 3.9 or later and Tailscale on every computer.

1. Copy the example settings and fill them in. Git ignores names that contain `.local.`, so your own computers' names
   and folders stay out of the repository.

   | Copy | To | On |
   | --- | --- | --- |
   | `examples/computers.json` | `computers.local.json` | The computer that hosts the page |
   | One of the `examples/report-*.json` files | `report.local.json` | Every computer |

2. Check that the reporter understands the logs. This prints one summary and sends nothing:

   ```
   python3 report.py report.local.json --once
   ```

3. On Linux, install it as a service. On the computer that hosts the page:

   ```
   ./install-linux.sh report.local.json computers.local.json
   ```

   On any other Linux computer:

   ```
   ./install-linux.sh report.local.json
   ```

4. On Windows, install the reporter in PowerShell 7. It starts at each sign-in:

   ```powershell
   pwsh -File install-windows.ps1 report.local.json
   ```

5. Open `http://<host>:8787` on a device in the Tailscale network, where `<host>` is the hosting computer's name there.

On Windows, add or change Tailscale between test runs, because a new network connection can make browser tests fail.

## Settings

The menu links to the public sites, and the button beside the time switches between light and dark. The first visit follows the
device's setting. Idle is yellow and warnings are orange, so they are easy to tell apart.

Times are in Pacific time. To change that, edit `timeZone` in `page.html`.

`computers.local.json` lists the computers in the order the page shows them. Each `name` must match the `name` in that
computer's `report.local.json`. Its optional `alerts` tells somebody else when a card can't be trusted: `alerts.py` says how.

`report.local.json` has these fields:

| Field | What it is |
| --- | --- |
| `name` | The computer's name on the page. |
| `server` | The page's address, such as `http://dashboard-host:8787`. |
| `work` | The folder that holds the logs. Every kind of log in the list below is then read from its usual place there (`standard` in `report.py`), so the same work shows the same way on every computer. |
| `source` | Logs at other places, and their `kind`. It replaces the usual place of that kind. See below. |
| `disk` | The drive or folder whose free space to show. `/` if left out. |
| `note` | Optional: a text file for work that has no log. |
| `every` | Seconds between reports. 15 if left out. |
| `steps` | Optional, for a script that does many things in a row: `log` and `plan` files. See below. |
| `cost` | Optional, for a rented Linux computer: shows a rough cost. See below. |

There are three kinds of `source`:

| Kind | Reads |
| --- | --- |
| `full-build` | The log of a full build: two builds, then the patches tested in batches. `log` can be a pattern, and the newest match is used. `next` lists the patches waiting for the next build, one per line. `watch` names files or folders that change while work goes on.`reruns` (a list of patterns) names logs of batches that were tested again, and `repeats` the two logs of the unsteady tests' repeat runs: `log` has the counts and `times` the start and end. `speed` lists the logs of speed checks, and `separate` those of patches built by themselves. The newest of these takes the build's place on the card once the build is over. It also reads what the nightly run writes beside the log: `run-state.json` (which patches get every check, and which only their own tests), `nightly.log` (the next start, the repeats after a run, and a run that didn't start) and `last-runs.json`. |
| `ninja-build` | A build log with ninja's `[done/total]` lines, and a folder of test results. `log` and `results` can be lists of files or patterns. The log that changed last is used. |
| `jobs` | Many logs, one per job. The one that changed last is the current job. A proposal test log gets a bar when it has a line `FILES <count>`. |

A computer that does more than one kind of work can have a list: `"source": [{ "kind": "jobs", ... }, { "kind": "full-build", ... }]`.
The page shows the one that is working, or else the one that ended last.

A bar has an estimated finish time once there is enough progress to go by: at least 5 minutes and 3 items. Some reporters
work it out themselves; `server.py` does it for the rest. A bar that counts the steps of a script only has one when there is something to go by for
every step that's left. The step that runs has a bar of its own above it when its log has counts. Without a time from its speed, a step gets one from how long
it took the last three times, or else from the last six steps like it: those whose names differ only in the number at the end, or
have the same first word (`regr-one` and `regr-two`). The steps still to come show that too. A name that the plan uses for different work gets no time, and
neither does a build, which can take seconds or hours. A card shows one expected time: the running step's, or else the one for all the steps.

A build's end is shown as a range when its speed so far and its speed over the last half hour disagree, because its number of
steps still shrinks while it runs. While a nightly run builds, only the end of the builds is estimated: how many patches get
every check is known after them.

The card shows a warning when a job runs but its test files all end without a result, none has given one after 5 minutes, or
nearly every web test fails. While a script with `steps` runs, only results from that run are listed. It also
says when a computer's reporter is older than another's: change `VERSION` in `report.py` with every change to it.

Each kind can also have `out`, the folder that holds Chromium's build folders (`chromium/src/out`). The reporter then
asks a running build for its live step count, as `siso ps` does, so the page shows its progress even when the build prints
nothing or writes to a log that isn't listed here. In that last case the page leaves out the steps and failures of the
older log.

"Working" needs proof, because a log can't say that its work was killed. The proof is a log that still grows, or a running program that belongs
to that kind of work and started before the log's last line (`PROGRAMS`, `SCRIPTS` and the lists below them in `report.py`; add new scripts there).
Without either for 5 minutes, or after a restart, the job is over. A script's step can run anything, so it only turns to "Gone quiet" then,
and is over after an hour. A stuck program or test browser that uses no processor time doesn't count as busy. After a line about a
step's end in the steps' `log`, what the job's own log says no longer counts.

Work that runs while no log shows any gets a name from its command line and from the script that started it (`CALLED` and `describe` in
`report.py`), such as "Web tests, Asan build: ...", with its start. It has no steps or times, so log every step, also a short check by hand.
Programs from before the last job's end get two minutes to end too, so nothing shows for them between two jobs.

A short check by hand can log its own step beside a longer one: afterwards the card goes back to the longer step, as long as a program
or script from before the check still runs. The times in `history.jsonl` are the server's own.

The server adds a line to `history.jsonl`, beside `latest.json`, whenever what a card says changes. Look there when a card was wrong for a moment.

A build's own speed says nothing in its first tenth. Until then, a full build shows a time from how long earlier ones took, and any other
build shows none.

The parsers in `report.py` expect the lines that this project's own build scripts print. For other logs, add a class
beside them and name it in `SOURCES`.

### Work that writes its own record

New work goes through `steps.py`. It takes a plan, refuses one that can't be right, does the steps in order and writes down what each one did, so the
card has nothing to guess. Nobody writes the plan or the log by hand.

```
python3 dashboard/steps.py --work <work folder> check plan.json
```

```
python3 dashboard/steps.py --work <work folder> run plan.json
```

```
python3 dashboard/steps.py --work <work folder> do "Look at the disk" 5 -- df -h
```

The first only looks the plan over. The last is for one command by hand: it always runs, and keeps its exit code, also when the record can't be written.
`python3 dashboard/steps.py --help` shows a plan and every command: adding a run that waits, changing or dropping it, and how a script notes its own steps.
The records are in the folder `steps` of the work folder, one file for each run, with each step's output beside it. After 30 days they go to `steps/old`.

### The card's own check

`check.py` compares the card with the raw logs, the plan, the records and the running programs every minute. It shares no code with `report.py`, so
one mistake can't be in both. A difference that lasts 150 seconds goes on the page: "This card can't be trusted right now", with what differs, and the state is
"Unclear". When a card is wrong and the check didn't say so, the check needs a new rule as much as `report.py` needs a correction.

### Tests

| Test | What it does |
| --- | --- |
| `python3 tools/test-status-page.py` | Cards from many kinds of logs |
| `python3 tools/test-status-page-days.py` | Plays real days again (`tools/status-page-days/`), cases that reviewers found, `steps.py`, damaged files and restarts. Linux only |
| `python3 tools/test-status-page-weeks.py` | Makes up weeks of work with the records of `steps.py`, and compares the card with what is true at a thousand moments. Linux only |
| `node tools/test-status-page-view.js` | The page in a browser, as wide as a phone and a desktop screen |
| `python3 tools/test-status-page-system.py` | Processes and files as Linux and Windows have them |
| `python3 tools/test-status-page-tests.py 1/6` | Puts faults into a copy, and shows that the tests find each one. This is the first sixth of them |

None needs Chromium. `.github/workflows/status-page.yml` runs them all for every change. Only when all pass on main does it write the files' hashes to
`tested.json`, and the installers refuse any other version. For a card that was wrong: first make a test that fails, then correct it, then add the fault to
`test-status-page-tests.py`.

### What it can't know

- With an older script's log and plan, a step that was killed counts as running until one and a half times its planned time. `steps.py` notices at once.
- Two jobs of the same kind that somebody starts by hand at the same time show as one.
- What started a program decides whose work it is. When that can't be told, because what started it has ended, the card goes by the times.
- Start a full build as a file, `pwsh daily/run-full3.ps1`. Typed in an open window, no program names the script, and the card's check raises a false alarm.

### Older scripts: a log and a plan

`steps` shows a bar and a list for a whole chain of work, such as builds, tests and speed checks. The script adds a line to
the `log` file when each step starts and ends:

```
STEP web-tests START 2026-01-01T17:00:00Z
STEP web-tests END rc=0 2026-01-01T17:20:00Z
```

The `plan` file names every step in order, with the text to show for it. A run begins at the first one.

```
web-tests = Chromium's web tests, 38 patches
speed = Speed check
```

A text that ends in a time, `speed = Speed check ~45 min`, says how long the step should take, for work that hasn't run before. `~1 h 30 min` works too. A step that waits for a
time of day says so before that, in Pacific time: `speed = Speed check from 10 PM ~45 min`.

The card shows when the running step ends, and in large type when all the steps do. Something that nobody can tell the length of makes that
"after" (pointing at a time shows where it comes from). A script that adds its steps one by one, or stops at a set time, says so in the plan: `# until 2026-03-10T17:30:00`
(this computer's time). `overall` in `server.py` adds it all up.
The speed checks' script names its whole queue in `night-speed.log` (`queue` in the settings). `Chain.queued` reads it, so the card lists every
check that waits: those that fit before the script stops among the steps, the others under "Steps for another day".

A line `# new run` in the plan says that the steps below it are other work. Until the first of them begins, they are under "Up next", and the end
time and the cost leave them out. Then they become the list of steps, and the ones above the line go, however little time is between them.

The list holds every step of the present piece of work, with other work below `# new run: Firefox memory check`. A run with a name is one line under "Up next",
with its start and its length: work that could move to another computer as a whole. If it can't, say why at the end of the name, and a pin shows the reason:
`# new run: Speed trial (only here: needs a quiet PC)`.

```
eq-build = external-queries: build ~20 min
eq-tests = external-queries: proposal tests ~2 min
# new run: Speed trial
trial = Speed trial, first round from 10 PM ~4 h
# after: Turns off
```

"Up next" is what comes after all the listed steps: the steps of the next runs, and any lines such as `# after: Turns off` in the plan. While a list
of steps is shown, the note's `next:` lines don't count.

A step whose text ends in a count, like the first one, gets a bar of its own: the script adds a line that starts with
`RESULT <patch>` or `WT <patch>` to the log as each one is done. `watch` can list more files that change while the script
works. Write the finish line when a step fails too (`rc=1`), and `rc=0 stopped` when it was stopped on purpose. The exit code only
says whether the step ran to its end, not whether its tests passed: the page takes test results from the tests' own logs. `runs`
lists the output files of `build-test-send.ps1`, which have each patch's checks. When none of them has changed for 20 minutes, the page says that the computer has gone quiet.

`cost` turns the time that the computer has been on into an estimate: for the month so far, since it was turned on, and for the machine alone from
the first step of the run to its expected end (beside "All steps end"). It
reads the computer's own list of starts (`journalctl --list-boots`), so it needs no billing access. Take the prices from
your provider's price list, and check the estimate against the real bill.

| Field | What it is |
| --- | --- |
| `created` | When the computer and its disk were made, such as `2026-01-01T17:00:00Z`. |
| `per_hour_on` | US dollars an hour, only while it is on: the machine and its public address. |
| `per_hour_by_cpus` | For a computer that changes size, instead of `per_hour_on`: the same price for each number of CPUs, such as `{ "8": 0.10, "90": 0.90 }`. The reporter notes the size at each start, and counts each start at its own price. Without a price for the present size, the page shows no cost. |
| `cpus_before` | How many CPUs it had before the reporter's first note of the size. |
| `per_hour_always` | US dollars an hour, on or off: the disk. |
| `priced` | The date you looked up the prices, shown on the page. |
| `bill` | A link to the provider's billing page. |
| `timezone` | Where the billing month starts at midnight. Google's `America/Los_Angeles` if left out. |

The note file has lines that start with `now:` or `next:`. It is ignored once it is 12 hours old, or when work that the
logs show has ended after it was written. A `now:` line that starts with "idle", "paused" or "waiting", or
says that everything is done or that the computer turns off, doesn't count as work. Better: leave `now:` out when nothing runs.

```
now: Checking a patch by hand
next: Rebuild with the fix
```

## Remove

On Linux (leave out `incubator-dashboard` on a computer that doesn't host the page):

```
sudo systemctl disable --now incubator-report incubator-dashboard
```

```
sudo rm -f /etc/systemd/system/incubator-report.service /etc/systemd/system/incubator-dashboard.service
```

```
rm -r ~/dashboard
```

On Windows, delete **Incubator status** from the Startup folder (`shell:startup`), end the `pythonw.exe` process in Task
Manager, and delete `%LOCALAPPDATA%\incubator-dashboard`.
