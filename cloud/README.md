# Cloud builds

The daily run can build on a Google Cloud Spot VM instead of the Windows PC. One VM, one disk:

- **c3d-highcpu-60** (60 vCPU) for daily runs, about $0.39 an hour.
- **c3d-highcpu-180** (180 vCPU) for big rebuilds (over about 20,000 build steps) and the Sunday memory-safety pass,
  about $1.18 an hour. If Spot has no 180 capacity, the run falls back to the 60.
- **500 GB Hyperdisk Balanced** at the free baseline (3,000 IOPS, 140 MB/s), about $40 a month. The checkout and both
  build folders stay on it, so every run is incremental.

The VM is stopped between runs, so only the disk is billed then. A typical month comes to about $72 (range $61–88).

## The switch

The `BUILDER` repository variable says where the daily run goes:

| Value | Where |
| --- | --- |
| `cloud` | The VM |
| `local` | The Windows PC, through a self-hosted runner labelled `local-pc` |
| `off` | Nowhere |

Flip it any time:

```
gh variable set BUILDER --body local --repo arronei/project-incubator
```

```
gh variable set BUILDER --body cloud --repo arronei/project-incubator
```

A manual run (Actions > Daily run > Run workflow) can pick a builder and a VM size for that run only.

## The monthly cap

`MONTHLY_CAP` (USD, default 90) caps cloud spend. Before each run, `cloud/spend.sh` estimates this month's spend from
the workflow's own job times at Spot rates, plus $45 for the disk and small charges. At or over the cap, the run goes
to `CAP_FALLBACK` (`local` by default, or `off`) until the month ends. The estimate needs no billing access; compare it
with the GCP billing page now and then.

```
gh variable set MONTHLY_CAP --body 90 --repo arronei/project-incubator
```

Two more limits sit on the GCP side: the VM stops itself 8 hours after any start (`--max-run-duration`), and a GCP
budget emails you at 50%, 90% and 100% of $100.

## How a run goes

1. **route** (GitHub-hosted): reads `BUILDER`, checks the cap, and picks the size: 180 on Sundays, else 60.
2. **wake** (hosted): starts the VM at that size (`cloud/vm.sh start`).
3. **plan** (on the VM): syncs Chromium and counts pending build steps with a dry run (`cloud/plan.sh`). Over 20,000
   on the 60, it shuts the VM down and asks for 180.
4. **resize** (hosted): restarts the VM at 180, or at 60 if Spot has no capacity.
5. **build** (on the VM): `daily/run.ps1`, the same pipeline as on the PC. Then the VM shuts down.
6. **stop** (hosted): makes sure the VM is stopped and sets it back to 60 for the next run.

Only a schedule or a manual run starts the workflow, never a pull request, so code from a fork can't reach a runner.

## Set up (once)

The steps marked **(you)** need your own accounts. Nothing here costs money until step 4.

1. **(you)** Create a Google Cloud account and a project, with billing turned on. In Billing > Budgets & alerts,
   add a $100/month budget with emails at 50%, 90% and 100%.
2. **(you)** Ask for quota in us-central1 (IAM & Admin > Quotas): **C3D CPUs** and **Preemptible CPUs**, at least 180
   each. New projects start lower; approval can take a day or more.
3. **(you)** In this repo, Settings > Actions > General: under "Fork pull request workflows", require approval for
   all outside collaborators.
4. **(you)** In Cloud Shell, create the VM and the GitHub identity. This is the step that creates paid resources.
   ```
   git clone https://github.com/arronei/project-incubator && project-incubator/cloud/create-vm.sh <project-id>
   ```
   It prints the repository variables to set; set them, with `BUILDER` = `local` for now.
5. SSH in and set the VM up (a few hours, mostly the Chromium download):
   ```
   gcloud compute ssh chromium-builder --zone=us-central1-a
   ```
   ```
   git clone https://github.com/arronei/project-incubator ~/GitHub/project-incubator && ~/GitHub/project-incubator/cloud/setup-vm.sh
   ```
6. **(you)** On the VM, sign in to the two things the daily run uses:
   - **GitHub push access** to project-incubator, HTML-Additions, CSS-Additions and JavaScript-Additions: a fine-grained token with
     Contents read and write on those three repos only.
     ```
     git config --global credential.helper store && git config --global user.name "Web Platform Incubator" && git config --global user.email "<your noreply address>"
     ```
     The first push asks for the token once.
   - **Claude Code**, for the daily patch-writing run:
     ```
     curl -fsSL https://claude.ai/install.sh | bash && claude
     ```
7. **(you)** Register the VM as a runner: repo Settings > Actions > Runners > New self-hosted runner > Linux. Run
   GitHub's download commands, then:
   ```
   ./config.sh --url https://github.com/arronei/project-incubator --token <TOKEN> --labels chromium-builder --unattended
   ```
   ```
   echo "source $HOME/.incubator.env" >> ~/.bashrc && sudo ./svc.sh install && sudo ./svc.sh start
   ```
8. **(you)** Register the PC as a runner the same way (Windows), with the label `local-pc`, and turn off any Windows
   scheduled task that starts `daily/run.ps1` today, so the run doesn't happen twice.
9. Trial week: run once by hand with builder `cloud`, then leave `BUILDER` = `cloud`. Compare build times and results
   with the PC on the dashboard. If disk stats show the disk is the bottleneck (`iostat -x 5` during a build), raise
   its performance; it's a live change:
   ```
   gcloud compute disks update chromium-builder --zone=us-central1-a --provisioned-iops=6000 --provisioned-throughput=250
   ```

## Small VM for one-off builds (while quota is low)

Until Google raises the CPU quota (CPUs in all regions is 12 today), the same VM runs as a **c3d-standard-8**: 8 vCPU
and 32 GB, the largest C3D size under 12 CPUs that has enough memory to link Chrome. It builds one patch at a time by
hand, with no daily run, so `BUILDER` stays `local`. Once the quota is approved, resize it to the 60 and set it up for
the daily run as above; the disk and checkout carry over.

| | Spot | On demand |
| --- | --- | --- |
| VM, per hour | about $0.09 | about $0.36 |
| First full build (about 8 h, plus 1 h to sync) | about $0.85 | about $3.30 |
| Later builds on the same disk (1 to 3 h) | $0.10 to $0.30 | $0.40 to $1.10 |
| 300 GB disk, billed even while stopped | about $24 a month | same |

Spot uses the standard CPU quota when no Preemptible quota has been granted. If Google refuses Spot anyway,
`create-vm.sh` creates it on demand. Hard stops: the VM stops 20 hours after any start (`MAX_RUN`), and
`build-one.sh` stops it 2 minutes after each build. Build times are scaled from the PC (2 h 41 min on 24 cores), so
expect the first build to take about three times as long as on the PC.

1. **(you)** In Cloud Shell, create the VM:
   ```
   git clone https://github.com/arronei/project-incubator && MACHINE_TYPE=c3d-standard-8 DISK_SIZE=300GB MAX_RUN=20h project-incubator/cloud/create-vm.sh project-incubator-517917
   ```
2. SSH in and set it up (about 2 hours, mostly the Chromium download), in tmux so a closed window doesn't stop it:
   ```
   gcloud compute ssh chromium-builder --zone=us-central1-a
   ```
   ```
   tmux new -s setup
   ```
   ```
   git clone https://github.com/arronei/project-incubator ~/GitHub/project-incubator && BUILD_DIRS=Default ~/GitHub/project-incubator/cloud/setup-vm.sh
   ```
3. Build at a Chromium commit, with patches or none, and run a proposal's tests. With no patches, the tests run as
   a baseline (what already passes on plain Chromium). The VM stops itself when it's done; the log is
   `~/build-one.log`.
   ```
   tmux new -s build
   ```
   ```
   TESTS=<proposal> ~/GitHub/project-incubator/cloud/build-one.sh <chromium-commit> [<patch-file-or-https-url>]
   ```
4. To start it again later, then SSH in as in step 2:
   ```
   gcloud compute instances start chromium-builder --zone=us-central1-a
   ```

## Build-time savings in the pipeline

- The disk keeps the checkout and both build folders, so builds are incremental.
- Only `chrome` and `blink_tests` build, and every patch is applied and built together once a day. When that build
  fails, each patch is built alone to find the one that breaks it, and the rest are rebuilt and checked without it.
- `out/Default` uses `symbol_level = 0`; the ASan build keeps `symbol_level = 1` for readable crash stacks. PGO and
  ThinLTO are off (pinned in `config/`).
- ASan builds only on Sundays and in the Claude run for a new or changed patch.
- A day with no upstream change under `third_party/blink` or in any file a patch touches, and the same patches as the
  last build, skips the build and checks and keeps the last results.
- Later, maybe: a shared remote compile cache.
