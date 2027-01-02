# The nightly run on a rented machine

One Google Cloud Spot machine with one disk can do the nightly run. It's off between runs. It has no key that can change this repo or
the proposal repos: its results go to the private results repo, and GitHub's jobs check and publish them from there.

## A night

1. **Look.** Every 30 minutes from 6 PM Pacific, `keeper.yml` runs `keeper.py`. The private results repo calls it, so its log is
   private. If tonight's run isn't done and the month is below its limit, it writes `runs/<label>.json` there and starts the machine.
2. **Run.** The machine's timer (`night.sh`) finds that file and runs `daily/nightly.ps1`, the same scripts as everywhere else.
   Meanwhile `cores.py` notes each minute how busy the cores are and in which step, and sends the night's sums to `cores/` in the results repo.
3. **Off.** Each group of patches is sent as soon as its checks are done, and the repeats at their end, which is before Google's time limit. The
   machine turns itself off only when nothing waits to be sent. One that someone started by hand is never turned off by a run that ended.

When Google takes the machine away, the next look starts it again and the run goes on. When none is free, it tries until midnight, after an
hour also with the smaller size, and then the night is skipped. After three skipped nights in a row there's an issue in the results repo.

## The limit

| Stop | When it works |
| --- | --- |
| `keeper.py` counts every minute that the machine was on this month, for any reason, with the disk | The normal case, within 30 minutes |
| Google's time limit turns the machine off 4 hours after each start | A run that hangs |
| Google's own budget stops the machine (`budget-stop.yaml`) | Our count is wrong, or GitHub is down |

At 80% and at the limit, an issue in the results repo asks how to go on. Only the owner's answer counts: `limit <number>` for this month,
`local`, `remote` or `wait`. Until then the machine stays off. It never runs at the regular price: `keeper.py` starts only a Spot machine.

## Set up (once)

1. Create a Google Cloud project with billing turned on, and ask for the CPU quota (C3D in us-central1 and CPUs in all regions, 96).
2. In Cloud Shell. This is the step that creates paid resources:
   ```
   git clone https://github.com/arronei/web-platform-incubator wpi && wpi/cloud/create-vm.sh <project-id>
   ```
3. On the machine, in tmux. It takes a few hours, mostly the Chromium download:
   ```
   git clone https://github.com/arronei/web-platform-incubator ~/GitHub/wpi && ~/GitHub/wpi/cloud/setup-vm.sh
   ```
4. In Cloud Shell, `cloud/setup-keeper.sh`: its first lines say what it does and how to call it. The nightly run is still off afterwards.

`"mode"` in the results repo's variable `CLOUD_SETTINGS` turns it on: `off`, `trial` (results that nothing publishes from) or `on`.

## By hand

`cloud/build-one.sh` builds at one Chromium commit, with patches or none, and runs a proposal's tests:

```
TESTS=<proposal> ~/GitHub/wpi/cloud/build-one.sh <chromium-commit> [<patch-file-or-https-url>]
```

Results of work by hand are only on the machine's disk until someone copies or sends them. Do that after each step, and turn the machine off
only when everything has arrived. `build-one.sh` turns it off 2 minutes after its end, unless `KEEP_RUNNING=1` is set.

To keep the machine on after a nightly run, make an empty file `~/keep-on`, and delete it later. The 4 hours still count.

## Tests

`tools/test-keeper.py` and `tools/test-night.sh` need no network and start nothing.
