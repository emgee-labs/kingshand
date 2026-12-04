#Requires -Version 7.0
<#
.SYNOPSIS
  The implementing helper's side of the cold review: record the commit to be reviewed, then wait
  for the review's result - or its recorded skip - before anything leaves the machine.
.DESCRIPTION
  A second helper reviews a change cold, from what was asked and the diff alone, while the helper
  that made it runs its own checks. The review has to land before the review gate, a push or a pull
  request, and a sentence asking the helper to wait is not what holds it: this script is. `muster`'s
  brief template owns when a helper runs it and what it does with the answer
  [rule:muster/cold-review]; bin\ColdReview.psm1 owns the Hand's side.

  TWO CALLS, in this order:

    -Request   records HEAD of the working copy it runs in, in <Directory>\review-request.md, and
               returns at once with `requested`. HEAD must be a commit with nothing tracked left
               uncommitted, because the reviewer is handed that commit and nothing else.
    (no flag)  waits for <Directory>\review-result.md to carry a result for the requested commit,
               checking every -IntervalSeconds, and ends with the first one it reads, or at
               -TimeoutSeconds.

  THE FILES are a closed format of whole lines, and nothing else in them is read:

    review-request.md   `# Cold review requested`, then `head: <40 hex>`
    review-result.md    `# Cold review result`, then `head: <40 hex>` and
                        `verdict: clear`, `verdict: findings` or `verdict: skipped`

  A result for any other commit - an earlier request's - is not this request's result, and the wait
  carries on past it. A result file that opens with the heading and has no verdict line, or one
  that cannot be read, is tolerated for two checks in a row, because the Hand's write holds the
  file for a moment; on the third it is `unreadable`, never a verdict.

  OUTPUT: one line to the host, and one object:

    .outcome   'requested', 'clear', 'findings', 'skipped', 'timed-out', 'unreadable',
               'not-armed' or 'wait-failed'
    .head      the commit requested, '' where none could be read
    .result    the result file, whose body is the reviewer's findings or the skip's reason
    .line      the same one line
    .waitedSeconds, .checks

  The exit code is 0 for requested and clear, 1 for findings, 2 for skipped, 3 for timed-out, 4 for
  unreadable, 5 for not-armed and 6 for wait-failed.

  `not-armed` is a call that never started: no -Directory, a request with nothing committed or with
  tracked changes uncommitted, a request file that is not this script's, or a wait with no request
  behind it. Nothing was waited on, so nothing is claimed.

  Self-contained on purpose: dispatch hands every worker a copy beside its brief, and that copy has
  to run from inside any repository, so it imports nothing. Never throws.
.EXAMPLE
  & .\Wait-ColdReview.ps1 -Request -Directory C:\kingshand\data\T-1001
.EXAMPLE
  & .\Wait-ColdReview.ps1 -Directory C:\kingshand\data\T-1001
#>
[CmdletBinding()]
param(
    # The helper's brief directory, where both files live. Dispatch writes it into the command
    # line it hands the helper; with none the call is not-armed rather than guessed.
    [string]$Directory = '',
    [switch]$Request,
    # Every caller takes these unless a test drives them down. An hour covers a reviewer reading a
    # large change without building or testing it, and the helper's own checks run meanwhile.
    [ValidateRange(1, 600)][int]$IntervalSeconds = 30,
    [ValidateRange(1, 14400)][int]$TimeoutSeconds = 3600
)

Set-StrictMode -Version Latest

$requestHeading = '# Cold review requested'
$resultHeading  = '# Cold review result'
$tolerance      = 3

$started = [System.Diagnostics.Stopwatch]::StartNew()
$checks  = 0
$script:head = ''

function Exit-Cold {
    param([Parameter(Mandatory)][string]$Outcome, [Parameter(Mandatory)][string]$Say)
    $line = (("$Outcome - $Say") -replace '\s+', ' ').Trim()
    Write-Host $line
    [pscustomobject]@{
        outcome       = $Outcome
        head          = $script:head
        result        = if ($Directory) { Join-Path $Directory 'review-result.md' } else { '' }
        line          = $line
        waitedSeconds = [int][Math]::Round($started.Elapsed.TotalSeconds)
        checks        = $checks
    }
    $code = switch ($Outcome) {
        'requested'  { 0 }
        'clear'      { 0 }
        'findings'   { 1 }
        'skipped'    { 2 }
        'timed-out'  { 3 }
        'unreadable' { 4 }
        'not-armed'  { 5 }
        default      { 6 }
    }
    exit $code
}

function Invoke-Git {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $out  = & git @Arguments 2>$null
    $code = $LASTEXITCODE
    $global:LASTEXITCODE = 0
    [pscustomobject]@{ ok = ($code -eq 0); lines = @($out | ForEach-Object { "$_" }) }
}

try {
    if ([string]::IsNullOrWhiteSpace($Directory)) {
        Exit-Cold 'not-armed' ('no -Directory was given. Run the line the dispatch file beside your ' +
                               'brief writes, which names it.')
    }
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        Exit-Cold 'not-armed' "$Directory is not a directory, so there is nowhere to record or read the review."
    }
    $requestPath = Join-Path $Directory 'review-request.md'
    $resultPath  = Join-Path $Directory 'review-result.md'

    if ($Request) {
        $h = Invoke-Git @('rev-parse', '--verify', '--quiet', 'HEAD^{commit}')
        if (-not $h.ok -or $h.lines.Count -eq 0 -or $h.lines[0].Trim() -notmatch '^[0-9a-f]{40}$') {
            Exit-Cold 'not-armed' ('this directory has no commit at HEAD to review. Run it from ' +
                                   'inside your working copy once your change is committed.')
        }
        $sha = $h.lines[0].Trim()
        $dirty = Invoke-Git @('status', '--porcelain', '--untracked-files=no')
        if (-not $dirty.ok) {
            Exit-Cold 'not-armed' 'git could not say whether anything is left uncommitted, so nothing was requested.'
        }
        if (@($dirty.lines | Where-Object { $_.Trim() }).Count -gt 0) {
            Exit-Cold 'not-armed' ('tracked changes are still uncommitted, and the reviewer is handed ' +
                                   'the commit alone. Commit them, then request again.')
        }
        if (Test-Path -LiteralPath $requestPath -PathType Container) {
            Exit-Cold 'not-armed' "$requestPath is a directory. Nothing was requested."
        }
        if (Test-Path -LiteralPath $requestPath -PathType Leaf) {
            $first = @(Get-Content -LiteralPath $requestPath -TotalCount 1 -ErrorAction Stop)
            if ($first.Count -eq 0 -or $first[0] -cne $requestHeading) {
                Exit-Cold 'not-armed' ("$requestPath is already there and was not written by this " +
                                       'script. Nothing was requested.')
            }
        }
        $script:head = $sha
        Set-Content -LiteralPath $requestPath -Encoding utf8 -Value @($requestHeading, '', "head: $sha")
        Exit-Cold 'requested' ("a cold review of $sha. Carry on with your own checks; run this " +
                               'script without -Request before the gate, a push or a pull request.')
    }

    # The wait. The request names the commit a result has to be for.
    if (-not (Test-Path -LiteralPath $requestPath -PathType Leaf)) {
        Exit-Cold 'not-armed' ("no review was requested - $requestPath is not there. Run this " +
                               'script with -Request once your change is committed.')
    }
    $req = @(Get-Content -LiteralPath $requestPath -ErrorAction Stop)
    if ($req.Count -eq 0 -or $req[0] -cne $requestHeading) {
        Exit-Cold 'not-armed' "$requestPath was not written by this script, so it names no request."
    }
    foreach ($l in $req) { if ($l -cmatch '^head: ([0-9a-f]{40})$') { $script:head = $Matches[1]; break } }
    if (-not $script:head) {
        Exit-Cold 'not-armed' "$requestPath names no head commit. Request again."
    }

    $deadline = [TimeSpan]::FromSeconds($TimeoutSeconds)
    $bad      = 0
    $lastBad  = ''
    $stale    = $false
    while ($true) {
        $checks++
        if (Test-Path -LiteralPath $resultPath) {
            $lines = $null
            try {
                if (Test-Path -LiteralPath $resultPath -PathType Container) { throw 'it is a directory' }
                $lines = @(Get-Content -LiteralPath $resultPath -ErrorAction Stop)
            } catch {
                $lastBad = (($_.Exception.Message) -replace '\s+', ' ').Trim()
            }
            if ($null -ne $lines) {
                $rHead = ''; $verdict = ''
                if ($lines.Count -gt 0 -and $lines[0] -ceq $resultHeading) {
                    foreach ($l in $lines) {
                        if (-not $rHead -and $l -cmatch '^head: ([0-9a-f]{40})$') { $rHead = $Matches[1] }
                        if (-not $verdict -and $l -cmatch '^verdict: (clear|findings|skipped)\s*$') {
                            $verdict = $Matches[1]
                        }
                    }
                    if ($rHead -and $rHead -cne $script:head) {
                        # An earlier request's result: not this one, and not a fault.
                        $stale = $true; $bad = 0
                    } elseif ($rHead -and $verdict) {
                        $say = switch ($verdict) {
                            'clear'    { 'the cold review found nothing to raise. Carry on.' }
                            'findings' { "the cold review raised findings. Read $resultPath, fix each one marked blocking or say in your report why not, then carry on." }
                            default    { "the cold review was skipped; $resultPath says why. Carry on, and copy that reason into your report." }
                        }
                        Exit-Cold $verdict $say
                    } else {
                        $lastBad = 'it carries no head or no verdict line'
                        $lines = $null
                    }
                } else {
                    $lastBad = "it does not open with '$resultHeading'"
                    $lines = $null
                }
            }
            if ($null -eq $lines) {
                $bad++
                if ($bad -ge $tolerance) {
                    Exit-Cold 'unreadable' ("$resultPath could not be read as a result on $bad checks " +
                                            "in a row: $lastBad. This is not a verdict - do not run the " +
                                            'gate, push or open a pull request; say so in your report.')
                }
            }
        } else {
            $bad = 0
        }

        $left = $deadline - $started.Elapsed
        if ($left -le [TimeSpan]::Zero) {
            $what = if ($stale) { 'only a result for an earlier commit was there' } else { 'no result was written' }
            Exit-Cold 'timed-out' ("after $([int]$started.Elapsed.TotalSeconds) s and $checks check(s), " +
                                   "the limit of $TimeoutSeconds s: $what for $($script:head). Do not " +
                                   'run the gate, push or open a pull request; say so in your report.')
        }
        $ms = [Math]::Min([double]$IntervalSeconds * 1000, $left.TotalMilliseconds)
        Start-Sleep -Milliseconds ([int][Math]::Max(1, [Math]::Ceiling($ms)))
    }
} catch {
    Exit-Cold 'wait-failed' ("the wait itself failed after $checks check(s) and says nothing about " +
                             "the review: $((($_.Exception.Message) -replace '\s+', ' ').Trim())")
}
