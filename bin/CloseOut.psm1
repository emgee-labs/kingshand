#Requires -Version 7.0
Set-StrictMode -Version Latest

# Close-out after a forge merge: the merge call, the read-back that confirms it, and the three
# things that may follow only a confirmed merge - the `landed` stage, the closed backlog item and
# the cleanup.
#
# A MERGE IS CONFIRMED BY READING THE PULL REQUEST BACK FROM THE FORGE, AND BY NOTHING ELSE. Not by
# the merge command's exit code, not by what it printed, and not by anyone's word that it merged.
# Once, a merge on the forge failed and close-out carried on anyway: the worker was cleaned up and
# its work marked done as if it had merged. So Complete-MergeCloseOut reads the pull request back
# with `gh pr view --json state,mergedAt,mergeCommit` before it touches anything, and only a pull
# request the forge reports MERGED, with a merge time, lets it continue. Every other answer stops
# close-out with its own outcome and leaves the stage, the item and the worker's copy exactly where
# they were:
#
#   merge-failed      the merge command itself failed - it exited non-zero or could not run
#   still-open        the merge command ran, but the forge still reports the pull request open
#   closed-unmerged   the forge reports the pull request closed without a merge
#   unreadable        the read-back could not be taken, or came back in a shape that says nothing;
#                     never read as merged, and never read as not merged either
#
# `muster` Step 8a runs this for its own merge and for one the King reports he made; night's watch
# runs it after Invoke-WatchMerge. Both pass the merge call's result where there was one, so a call
# that failed is named as the failure rather than as whatever the forge happens to say.
#
# The tools it asks, rather than parsing anything itself: `gh pr view --json` for the pull request,
# `tasks-axi` to close the item and to read a hold, GateRun.psm1's decoder for what `tasks-axi`
# answers, Crew.psm1 for the stage, and Teardown.psm1 for the cleanup, whose own header owns every
# refusal it makes. The one text read here is `data\done-archive.md`, `tasks-axi`'s own file, which
# no `tasks-axi` command reads back: it is matched for one known key against the fixed entry shape
# `muster` Step 8b's open-hold read uses, anchored to the whole key, and never parsed.

# Nested imports WITHOUT -Force - `statute`'s style rules own why.
Import-Module (Join-Path $PSScriptRoot 'Paths.psm1')
Import-Module (Join-Path $PSScriptRoot 'Crew.psm1')
Import-Module (Join-Path $PSScriptRoot 'GateRun.psm1')
Import-Module (Join-Path $PSScriptRoot 'Teardown.psm1')

# The one boundary to `gh`.
function Invoke-CloseOutGh {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $exe = Get-Command 'gh' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $exe) { return [pscustomobject]@{ ok = $false; text = ''; error = 'gh is not installed.' } }
    $out  = & $exe.Source @Arguments 2>&1 | Out-String
    $code = $LASTEXITCODE
    $global:LASTEXITCODE = 0
    [pscustomobject]@{ ok = ($code -eq 0); text = $out; error = if ($code -ne 0) { "gh exited $code." } else { '' } }
}

# The one boundary to `tasks-axi`, run from the installation the backlog belongs to.
function Invoke-CloseOutTasksAxi {
    param([Parameter(Mandatory)][string[]]$Arguments, [Parameter(Mandatory)][string]$Root)
    $exe = Get-Command 'tasks-axi' -CommandType Application -ErrorAction SilentlyContinue |
           Select-Object -First 1
    if (-not $exe) { return [pscustomobject]@{ ok = $false; text = ''; error = 'tasks-axi is not installed.' } }
    Push-Location -LiteralPath $Root
    try {
        $out  = & $exe.Source @Arguments 2>&1 | Out-String
        $code = $LASTEXITCODE
        $global:LASTEXITCODE = 0
    } finally { Pop-Location }
    [pscustomobject]@{ ok = ($code -eq 0); text = $out; error = if ($code -ne 0) { "tasks-axi exited $code." } else { '' } }
}

# Merges one pull request with the repository's own strategy, and reports only whether the call
# succeeded. It never says the pull request merged - Complete-MergeCloseOut reads that back.
# Night's watch keeps its own head-bound call in Invoke-WatchMerge rather than this one, because
# NightsWatch.psm1 cannot import this module: Teardown.psm1, which this imports, imports it.
#
# .pullRequest  the URL merged
# .callOk       whether the merge command exited cleanly
# .output       what it printed
# .error        why it failed, or ''
function Invoke-PullRequestMerge {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PullRequest,
        # The repository's own strategy, from Step 8a. No default: inventing one overrides the
        # repository's choice, and gh with no strategy flag goes interactive.
        [Parameter(Mandatory)][ValidateSet('merge', 'squash', 'rebase')][string]$Strategy
    )
    if ($PullRequest -notmatch '^https://') { throw "Merge needs the pull request's full https:// URL, not '$PullRequest'." }
    $r = Invoke-CloseOutGh -Arguments @('pr', 'merge', $PullRequest, "--$Strategy")
    [pscustomobject]@{ pullRequest = $PullRequest; callOk = [bool]$r.ok; output = "$($r.text)".Trim(); error = "$($r.error)" }
}

# Reads one pull request back from the forge and says whether it merged.
#
# .outcome      merged | still-open | closed-unmerged | unreadable
# .state        what the forge reported, or '' where nothing was read
# .mergedAt     when it merged, or ''
# .mergeCommit  the merge commit, or ''
# .detail       one line saying what was read
function Get-PullRequestMergeState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PullRequest)

    $answer = {
        param([string]$Outcome, [string]$State, [string]$MergedAt, [string]$Commit, [string]$Detail)
        [pscustomobject]@{ outcome = $Outcome; state = $State; mergedAt = $MergedAt; mergeCommit = $Commit; detail = $Detail }
    }

    $view = Invoke-CloseOutGh -Arguments @('pr', 'view', $PullRequest, '--json', 'state,mergedAt,mergeCommit')
    if (-not $view.ok) {
        return & $answer 'unreadable' '' '' '' "The pull request could not be read back from the forge ($($view.error))."
    }
    $pr = $null
    try { $pr = $view.text | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $pr = $null }
    if ($pr -isnot [System.Collections.IDictionary] -or -not $pr.Contains('state')) {
        return & $answer 'unreadable' '' '' '' 'The forge answered, but not with a pull request state.'
    }

    $state = "$($pr['state'])"
    $merged = ''
    if ($pr.Contains('mergedAt') -and $null -ne $pr['mergedAt']) {
        $merged = if ($pr['mergedAt'] -is [datetime]) { $pr['mergedAt'].ToUniversalTime().ToString('o') } else { "$($pr['mergedAt'])" }
    }
    $commit = ''
    if ($pr.Contains('mergeCommit') -and $pr['mergeCommit'] -is [System.Collections.IDictionary] -and
        $pr['mergeCommit'].Contains('oid')) { $commit = "$($pr['mergeCommit']['oid'])" }

    switch ($state) {
        'MERGED' {
            if (-not $merged) {
                return & $answer 'unreadable' $state '' $commit 'The forge reports the pull request merged but gives no merge time.'
            }
            return & $answer 'merged' $state $merged $commit "The forge reports the pull request merged at $merged."
        }
        'OPEN'   { return & $answer 'still-open' $state '' '' 'The forge still reports the pull request open.' }
        'CLOSED' { return & $answer 'closed-unmerged' $state '' '' 'The forge reports the pull request closed without a merge.' }
    }
    & $answer 'unreadable' $state '' '' "The forge reported a state this does not know: '$state'."
}

# Whether the hold a worker's `waiting_on` pointer names is still open - the same two reads `muster`
# Step 8b's open-hold rule makes, so close-out and teardown cannot disagree about one hold.
#
# First `tasks-axi show <key> --full`: a task it reports `done` is closed, any other state is open.
# Where `show` says NOT_FOUND - a closed hold is pruned out of the backlog into the archive - the
# archive is read for the key's own closed entry, anchored to the whole key. Only a closed hold is
# ever archived, so a key found there is closed.
#
# .status  open | closed | missing | unreadable
# .detail  one line saying what was read
#
# missing and unreadable are never closed: a key found nowhere is a record that has gone missing,
# and a read that failed says nothing about the hold at all.
function Get-CloseOutHoldState {
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][string]$Root)

    $answer = { param([string]$Status, [string]$Detail) [pscustomobject]@{ status = $Status; detail = $Detail } }

    $show = Invoke-CloseOutTasksAxi -Arguments @('show', $Key, '--full') -Root $Root
    $decoded = ConvertFrom-ToonText -Text "$($show.text)"
    $doc = $null
    if ($decoded.ok) {
        try { $doc = $decoded.value | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $doc = $null }
    }

    if ($show.ok) {
        $task = if ($doc -is [System.Collections.IDictionary] -and $doc.Contains('task')) { $doc['task'] } else { $null }
        $id    = Get-ToonText -Table $task -Key 'id'
        $state = Get-ToonText -Table $task -Key 'state'
        if ($id -cne $Key -or -not $state) {
            $why = if (-not $decoded.ok) { $decoded.error } else { 'the answer named no task with that id and a state' }
            return & $answer 'unreadable' "the backlog's answer for it could not be read ($why)"
        }
        if ($state -eq 'done') { return & $answer 'closed' 'the backlog reports it done' }
        return & $answer 'open' "the backlog reports it $state"
    }

    $code = Get-ToonText -Table $doc -Key 'code'
    if ($code -ne 'NOT_FOUND') {
        $why = "$($show.error) $("$($show.text)".Trim())".Trim()
        return & $answer 'unreadable' "the backlog could not be read ($why)"
    }

    $archive = Join-Path $Root 'data\done-archive.md'
    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
        return & $answer 'missing' 'the backlog does not hold it and there is no archive to look in'
    }
    $pattern = "^\s*-\s*\[x\]\s*$([regex]::Escape($Key))\s+-"
    try {
        $hit = Select-String -LiteralPath $archive -Pattern $pattern -ErrorAction Stop |
               Select-Object -First 1
    } catch {
        return & $answer 'unreadable' "the archive could not be read ($($_.Exception.Message))"
    }
    if ($hit) { return & $answer 'closed' 'the archive holds its closed entry' }
    & $answer 'missing' 'neither the backlog nor the archive holds it'
}

# Closes out one worker's work after a forge merge - and only after the forge confirms it.
#
# The read-back comes first and decides everything. Only `merged` lets it set the stage to `landed`,
# close the backlog item with the pull request, and clean the worker up through Remove-WorkerCopy.
# Every other outcome returns at once with nothing changed.
#
# The cleanup is skipped, and said so in .cleanupSkipped, where the worker was already cleaned up -
# a push-capable worker is cleaned up at `ready`, before the King merges by hand - or where its
# `waiting_on` pointer names a hold that Get-CloseOutHoldState does not find closed. The pointer is
# never cleared, so a hold answered long ago still names itself; only an open one blocks, as
# `muster` Step 8b says. Each skip opens with its own words:
#
#   already cleaned up   torn_down_at is set
#   parked on hold <key>, still open
#   hold <key> not found       in neither the backlog nor the archive
#   hold <key> unreadable      the backlog or the archive could not be read
#
# .outcome         landed | merge-failed | still-open | closed-unmerged | unreadable
# .detail          one line saying why
# .check           the read-back from Get-PullRequestMergeState, or $null where none was taken
# .itemClosed      whether tasks-axi closed the backlog item
# .itemError       why it did not, or ''
# .cleanup         Remove-WorkerCopy's own answer, or $null where it did not run
# .cleanupSkipped  why the cleanup did not run, or ''
# .reviewer        what happened to the worker's cold reviewer - Remove-ColdReviewer's answer, which
#                  Teardown.psm1's header owns - or $null where close-out stopped before the cleanup
#
# The reviewer goes with its worker. Where the cleanup ran, Remove-WorkerCopy cleaned the reviewer
# up after it; where the worker was already cleaned up, the reviewer is cleaned up here; where the
# cleanup was skipped on a hold, the reviewer is left with its worker and says so.
#
# Throws only for a worker crew.json does not know, or a merge result for another pull request.
function Complete-MergeCloseOut {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorkerId,
        [Parameter(Mandatory)][string]$PullRequest,
        # The merge call's result - Invoke-PullRequestMerge's or Invoke-WatchMerge's. Omitted only
        # where the King reports he merged it himself, and then the read-back alone decides.
        $Merge = $null,
        # The crew record. Every real caller takes the installation's own; tests point it elsewhere.
        [string]$StatePath = (Join-Path (Get-KingshandHome) 'state\crew.json'),
        # Where tasks-axi runs, the installation whose backlog holds the item.
        [string]$Root = (Get-KingshandHome)
    )

    $state = Import-CrewState -Path $StatePath
    $rec = Get-CrewWorker -State $state -WorkerId $WorkerId
    if (-not $rec) { throw "Worker '$WorkerId' is not in $StatePath, so there is nothing recorded to close out." }

    $stop = {
        param([string]$Outcome, [string]$Detail, $Check)
        [pscustomobject]@{
            outcome = $Outcome; detail = $Detail; check = $Check
            itemClosed = $false; itemError = ''; cleanup = $null; cleanupSkipped = 'close-out stopped before the cleanup'
            reviewer = $null
        }
    }

    if ($null -ne $Merge) {
        $mergedUrl = if ($Merge.PSObject.Properties['pullRequest']) { "$($Merge.pullRequest)" } else { '' }
        if ($mergedUrl -ne $PullRequest) {
            throw "The merge result is for '$mergedUrl', not for '$PullRequest'."
        }
        $callOk = $Merge.PSObject.Properties['callOk'] -and $Merge.callOk -eq $true
        if (-not $callOk) {
            $why = if ($Merge.PSObject.Properties['error'] -and "$($Merge.error)") { "$($Merge.error)" } else { 'no reason given' }
            $out = if ($Merge.PSObject.Properties['output'] -and "$($Merge.output)") { " It printed: $("$($Merge.output)".Trim())" } else { '' }
            return & $stop 'merge-failed' "The merge command failed ($why).$out" $null
        }
    }

    $check = Get-PullRequestMergeState -PullRequest $PullRequest
    if ($check.outcome -ne 'merged') { return & $stop $check.outcome $check.detail $check }

    Set-CrewStage -State $state -WorkerId $WorkerId -Stage 'landed'
    Save-CrewState -State $state -Path $StatePath

    $item = Invoke-CloseOutTasksAxi -Arguments @('done', $WorkerId, '--pr', $PullRequest) -Root $Root
    $itemError = if ($item.ok) { '' } else { "$($item.error) $("$($item.text)".Trim())".Trim() }

    $cleanup = $null
    $skipped = ''
    $reviewer = $null
    $tornDown = $rec.Contains('torn_down_at') -and "$($rec['torn_down_at'])"
    $key = if ($rec.Contains('waiting_on') -and "$($rec['waiting_on'])") { "$($rec['waiting_on'])" } else { '' }
    $hold = if (-not $tornDown -and $key) { Get-CloseOutHoldState -Key $key -Root $Root } else { $null }
    if ($tornDown) {
        $skipped = "already cleaned up at $($rec['torn_down_at'])"
        $reviewer = Remove-ColdReviewer -WorkerId $WorkerId -StatePath $StatePath
    } elseif ($hold -and $hold.status -eq 'open') {
        $skipped = "parked on hold $key, still open ($($hold.detail)) - the worker is waiting on its answer"
    } elseif ($hold -and $hold.status -eq 'missing') {
        $skipped = "hold $key not found ($($hold.detail)) - a missing record, never permission to clean up"
    } elseif ($hold -and $hold.status -ne 'closed') {
        $skipped = "hold $key unreadable ($($hold.detail)) - never read as closed"
    } else {
        $cleanup = Remove-WorkerCopy -WorkerId $WorkerId -StatePath $StatePath
        $reviewer = if ($cleanup -and $cleanup.PSObject.Properties['reviewer']) { $cleanup.reviewer }
                    else { $null }
    }
    if ($skipped -and -not $tornDown) {
        $reviewer = Remove-ColdReviewer -WorkerId $WorkerId -StatePath $StatePath `
                        -LeaveBecause "its helper $WorkerId was not cleaned up"
    }

    [pscustomobject]@{
        outcome = 'landed'; detail = $check.detail; check = $check
        itemClosed = [bool]$item.ok; itemError = $itemError; cleanup = $cleanup; cleanupSkipped = $skipped
        reviewer = $reviewer
    }
}

Export-ModuleMember -Function Invoke-PullRequestMerge, Get-PullRequestMergeState, Complete-MergeCloseOut
