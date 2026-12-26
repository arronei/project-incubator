# Records in a patch's patch.json data which spec and tests the patch matches, when it's published with every one of its
# own tests passing. run.ps1 compares these commits with the repo to set the "Spec changed" and "Tests changed" marks.
#   tests_commit: the last tests commit in the version whose tests just passed.
#   proposal_commit: moved to the last spec commit that the patch's code was updated after. Only for a patch whose code
#     is new (-Candidate, on next-build). A spec change that came after the update, or a patch where only the test
#     copies changed, keeps its mark until someone compares them (see claude-prompt.md, proposal_commit).
# Changes -Meta in place. Without -Candidate only tests_commit moves.
param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Proposal, [Parameter(Mandatory)]$Meta,
      [Parameter(Mandatory)][string]$Tested,  # the repo's commit when the proposal's tests ran
      [string]$Candidate)                     # the next-build patch file, in a checkout of that branch
. "$PSScriptRoot/patch-code.ps1"
. "$PSScriptRoot/flaky.ps1"   # Read-Git
$from = $Meta.proposal_commit
if (-not $from) { return }
$notDesign = '--invert-grep', '--grep=^No-Design-Change: true$'

$tests = git -C $Repo log -1 --format=%H @notDesign $Tested -- "$Proposal/tests" ":(exclude)$Proposal/tests/README.md"
if ($tests) { $Meta.tests_commit = $tests }

if (-not $Candidate) { return }
# When did the patch's code last change on next-build? Later commits that only refresh test copies don't count.
$dir = Split-Path $Candidate; $file = Split-Path $Candidate -Leaf
$code = Get-PatchCode ([IO.File]::ReadAllText($Candidate)); $updated = $null
foreach ($line in git -C $dir log --format='%H %ct' -- $file) {
  $commit, $time = $line -split ' '
  if ((Get-PatchCode ((Read-Git '-C', $dir, 'show', "${commit}:./$file") -join "`n")) -ne $code) { break }
  $updated = $time
}
if (-not $updated) { return }
$spec = git -C $Repo log -1 --format=%H "--before=@$updated" @notDesign "$from..$Tested" -- "$Proposal/spec"
if ($spec) { $Meta.proposal_commit = $spec }
