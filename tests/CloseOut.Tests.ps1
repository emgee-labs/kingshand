#Requires -Version 7.0
Set-StrictMode -Version Latest

# bin\CloseOut.psm1: close-out after a forge merge goes ahead only on a merge the forge confirms.
# Each failure is forced - the merge command failing, the pull request still open after it, the
# read-back failing - and each must end with no `landed`, no closed item and no cleanup. gh,
# tasks-axi and the cleanup are reached through the module's own boundaries, and those are what
# these cases mock, so nothing here reaches a forge, the live queue or a real worker copy.

BeforeAll {
    Import-Module "$PSScriptRoot\..\bin\Crew.psm1" -Force
    Import-Module "$PSScriptRoot\..\bin\CloseOut.psm1" -Force
    Import-Module "$PSScriptRoot\..\bin\NightsWatch.psm1" -Force

    $script:Url = 'https://github.com/acme/acme-api/pull/7'

    # A crew record holding one worker at `ready`, the stage Step 8a leaves it at before a merge.
    function New-State {
        param([string]$Id = 'w1', [string]$WaitingOn = '', [switch]$TornDown)
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $path = Join-Path $root 'state\crew.json'
        $s = New-CrewState
        Add-CrewWorker -State $s -WorkerId $Id -Ticket $Id -Kind 'adhoc' -Repo 'acme-api' `
            -Worktree (Join-Path $root "acme-api\.claude\worktrees\$Id") -Branch "worktree-$Id" `
            -Brief (Join-Path $root "data\$Id\brief.md") -Base 'origin/dev'
        Set-CrewStage -State $s -WorkerId $Id -Stage 'ready'
        if ($WaitingOn) { Set-CrewWaitingOn -State $s -WorkerId $Id -HoldKey $WaitingOn }
        if ($TornDown) { Set-CrewTornDown -State $s -WorkerId $Id }
        Save-CrewState -State $s -Path $path
        [pscustomobject]@{ root = $root; state = $path; id = $Id }
    }

    function Get-Stage { param($F) (Get-CrewWorker -State (Import-CrewState -Path $F.state) -WorkerId $F.id).stage }

    # gh: the merge call answers with $script:MergeReply, the read-back with $script:ViewReply.
    function Set-Gh {
        param($Merge = [pscustomobject]@{ ok = $true; text = 'Merged'; error = '' }, $View)
        $script:MergeReply = $Merge
        $script:ViewReply = $View
        $script:GhCalls = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName CloseOut Invoke-CloseOutGh {
            $script:GhCalls.Add($Arguments -join ' ')
            if ($Arguments[1] -eq 'merge') { return $script:MergeReply }
            $script:ViewReply
        }
    }
    function New-View {
        param([string]$State = 'MERGED', [string]$MergedAt = '2026-01-02T03:04:05Z', [string]$Oid = ('b' * 40))
        $body = @{ state = $State; mergedAt = if ($MergedAt) { $MergedAt } else { $null }; mergeCommit = if ($Oid) { @{ oid = $Oid } } else { $null } }
        [pscustomobject]@{ ok = $true; text = ($body | ConvertTo-Json -Depth 4); error = '' }
    }

    # tasks-axi: `done` answers by $script:ItemOk, `show` with $script:ShowReply - TOON text shaped
    # exactly as the tool prints it, so the module's real decoder reads it.
    function Set-Downstream {
        param([bool]$ItemOk = $true, $Show = $null)
        $script:ItemOk = $ItemOk
        $script:ShowReply = $Show
        Mock -ModuleName CloseOut Invoke-CloseOutTasksAxi {
            if ($Arguments[0] -eq 'show') { return $script:ShowReply }
            [pscustomobject]@{ ok = $script:ItemOk; text = ''; error = if ($script:ItemOk) { '' } else { 'tasks-axi exited 1.' } }
        }
        Mock -ModuleName CloseOut Remove-WorkerCopy {
            [pscustomobject]@{
                id = $WorkerId; outcome = 'removed'; removed = @("worker $WorkerId"); kept = @()
                reviewer = [pscustomobject]@{ id = "$WorkerId-review"; status = 'removed'; detail = 'from the fake'; cleanup = $null }
            }
        }
        Mock -ModuleName CloseOut Remove-ColdReviewer {
            $status = if ($LeaveBecause) { 'left' } else { 'removed' }
            [pscustomobject]@{ id = "$WorkerId-review"; status = $status; detail = $LeaveBecause; cleanup = $null }
        }
    }

    # `tasks-axi show <key> --full` finding the task in the given state.
    function New-ShowFound {
        param([string]$Key, [string]$State)
        $text = "task:`n  id: $Key`n  title: a decision`n  state: $State`n  held: " +
                $(if ($State -eq 'done') { 'no' } else { 'yes' }) + "`n  kind: task`n"
        [pscustomobject]@{ ok = $true; text = $text; error = '' }
    }
    # `tasks-axi show <key> --full` not finding it - the tool exits 1 and says NOT_FOUND.
    function New-ShowNotFound {
        param([string]$Key)
        $text = "error: `"Task \`"$Key\`" not found in this backlog`"`ncode: NOT_FOUND`n" +
                "help[1]: Run ``tasks-axi list`` to see existing tasks`n"
        [pscustomobject]@{ ok = $false; text = $text; error = 'tasks-axi exited 1.' }
    }
    # The archive tasks-axi prunes closed items into, under the installation root close-out runs at.
    function Set-Archive {
        param($F, [string[]]$Lines)
        $dir = Join-Path $F.root 'data'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $path = Join-Path $dir 'done-archive.md'
        Set-Content -LiteralPath $path -Value $Lines -Encoding utf8NoBOM
        $path
    }

    # Nothing downstream ran: the stage is where it was, no item was closed, nothing was cleaned up.
    function Assert-NothingDownstream {
        param($F, $R)
        Get-Stage $F | Should -Be 'ready'
        (Get-CrewWorker -State (Import-CrewState -Path $F.state) -WorkerId $F.id).landed | Should -Not -BeTrue
        Should -Invoke -ModuleName CloseOut Invoke-CloseOutTasksAxi -Times 0 -Exactly
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
        $R.itemClosed | Should -BeFalse
        $R.cleanup | Should -BeNullOrEmpty
        $R.reviewer | Should -BeNullOrEmpty
        Should -Invoke -ModuleName CloseOut Remove-ColdReviewer -Times 0 -Exactly
    }
}

Describe 'a merge that did not happen stops close-out' {
    BeforeEach { Set-Downstream }

    It 'stops on a merge command that failed, as merge-failed' {
        $f = New-State
        Set-Gh -Merge ([pscustomobject]@{ ok = $false; text = 'GraphQL: Pull request is not mergeable'; error = 'gh exited 1.' }) -View (New-View)
        $m = Invoke-PullRequestMerge -PullRequest $script:Url -Strategy 'merge'
        $m.callOk | Should -BeFalse
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -Merge $m -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'merge-failed'
        $r.detail | Should -BeLike '*not mergeable*'
        Assert-NothingDownstream $f $r
    }

    # The watch's own merge call goes through its own boundary, and its failure stops the same way.
    It 'stops on a failed night''s watch merge call, as merge-failed' {
        $f = New-State
        Set-Gh -View (New-View)
        $failed = [pscustomobject]@{ pullRequest = $script:Url; callOk = $false; head = ('a' * 40); output = ''; error = 'gh exited 1.' }
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -Merge $failed -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'merge-failed'
        Assert-NothingDownstream $f $r
    }

    It 'stops on a pull request still open after a merge call that exited cleanly, as still-open' {
        $f = New-State
        Set-Gh -View (New-View -State 'OPEN' -MergedAt '' -Oid '')
        $m = Invoke-PullRequestMerge -PullRequest $script:Url -Strategy 'squash'
        $m.callOk | Should -BeTrue
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -Merge $m -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'still-open'
        Assert-NothingDownstream $f $r
    }

    It 'stops on a pull request closed without a merge, as closed-unmerged' {
        $f = New-State
        Set-Gh -View (New-View -State 'CLOSED' -MergedAt '' -Oid '')
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'closed-unmerged'
        Assert-NothingDownstream $f $r
    }

    It 'stops on a read-back that could not be taken, as unreadable - never as merged' {
        $f = New-State
        Set-Gh -View ([pscustomobject]@{ ok = $false; text = 'HTTP 502'; error = 'gh exited 1.' })
        $m = Invoke-PullRequestMerge -PullRequest $script:Url -Strategy 'merge'
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -Merge $m -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'unreadable'
        $r.detail | Should -BeLike '*could not be read back*'
        Assert-NothingDownstream $f $r
    }

    It 'stops on a read-back that answered with no state, as unreadable' {
        $f = New-State
        Set-Gh -View ([pscustomobject]@{ ok = $true; text = 'not json at all'; error = '' })
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'unreadable'
        Assert-NothingDownstream $f $r
    }

    It 'stops on MERGED with no merge time, as unreadable' {
        $f = New-State
        Set-Gh -View (New-View -MergedAt '')
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'unreadable'
        Assert-NothingDownstream $f $r
    }

    It 'refuses a merge result for another pull request' {
        $f = New-State
        Set-Gh -View (New-View)
        $other = [pscustomobject]@{ pullRequest = 'https://github.com/acme/acme-api/pull/8'; callOk = $true; output = ''; error = '' }
        { Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -Merge $other -StatePath $f.state -Root $f.root } |
            Should -Throw '*not for*'
        Get-Stage $f | Should -Be 'ready'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }
}

Describe 'a confirmed merge closes out' {
    BeforeEach { Set-Downstream }

    It 'sets landed, closes the item with the pull request, and cleans up' {
        $f = New-State
        Set-Gh -View (New-View)
        $m = Invoke-PullRequestMerge -PullRequest $script:Url -Strategy 'merge'
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -Merge $m -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.check.mergeCommit | Should -Be ('b' * 40)
        Get-Stage $f | Should -Be 'landed'
        $r.itemClosed | Should -BeTrue
        Should -Invoke -ModuleName CloseOut Invoke-CloseOutTasksAxi -Times 1 -Exactly -ParameterFilter {
            ($Arguments -join ' ') -eq "done w1 --pr $script:Url" -and $Root -eq $f.root
        }
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 1 -Exactly -ParameterFilter { $WorkerId -eq 'w1' -and $StatePath -eq $f.state }
        $r.cleanup.outcome | Should -Be 'removed'
        $r.reviewer.status | Should -Be 'removed' -Because 'the cleanup''s own answer for the reviewer is passed through'
        Should -Invoke -ModuleName CloseOut Remove-ColdReviewer -Times 0 -Exactly
        @($script:GhCalls) | Should -Be @(
            "pr merge $script:Url --merge",
            "pr view $script:Url --json state,mergedAt,mergeCommit")
    }

    It 'confirms a merge the King made himself from the read-back alone' {
        $f = New-State
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        @($script:GhCalls) | Should -Be @("pr view $script:Url --json state,mergedAt,mergeCommit")
    }

    It 'does not clean up a worker already cleaned up at ready' {
        $f = New-State -TornDown
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.cleanupSkipped | Should -BeLike 'already cleaned up*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
        # The worker's reviewer is still cleaned up: it was not part of the cleanup at ready.
        Should -Invoke -ModuleName CloseOut Remove-ColdReviewer -Times 1 -Exactly -ParameterFilter {
            $WorkerId -eq 'w1' -and $StatePath -eq $f.state -and -not $LeaveBecause
        }
        $r.reviewer.status | Should -Be 'removed'
    }

    It 'names an item tasks-axi would not close, and still records the confirmed merge' {
        Set-Downstream -ItemOk $false
        $f = New-State
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.itemClosed | Should -BeFalse
        $r.itemError | Should -BeLike '*tasks-axi exited 1*'
    }

    It 'reads the installation''s own crew record and backlog when no path is passed' {
        $f = New-State
        Set-Gh -View (New-View)
        $saved = $env:KINGSHAND_HOME
        try {
            $env:KINGSHAND_HOME = $f.root
            (Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url).outcome | Should -Be 'landed'
        } finally { $env:KINGSHAND_HOME = $saved }
        Get-Stage $f | Should -Be 'landed'
        Should -Invoke -ModuleName CloseOut Invoke-CloseOutTasksAxi -Times 1 -Exactly -ParameterFilter { $Root -eq $f.root }
    }

    It 'throws for a worker the crew record does not know' {
        $f = New-State
        { Complete-MergeCloseOut -WorkerId 'nobody' -PullRequest $script:Url -StatePath $f.state -Root $f.root } |
            Should -Throw '*nothing recorded to close out*'
    }
}

# A worker's `waiting_on` pointer is never cleared, so it still names a hold answered long ago. Only a
# hold still open blocks the cleanup; one that cannot be found or read blocks it too, with its own
# reason, and is never read as closed.
Describe 'a confirmed merge cleans up a worker that once parked only once its hold is closed' {
    It 'does not clean up a worker whose hold is still open' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowFound -Key 'w1-decision' -State 'open')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.itemClosed | Should -BeTrue
        Get-Stage $f | Should -Be 'landed'
        $r.cleanupSkipped | Should -BeLike 'parked on hold w1-decision, still open*'
        $r.cleanup | Should -BeNullOrEmpty
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
        $r.reviewer.status | Should -Be 'left'
        Should -Invoke -ModuleName CloseOut Remove-ColdReviewer -Times 1 -Exactly -ParameterFilter {
            $LeaveBecause -eq 'its helper w1 was not cleaned up'
        }
        Should -Invoke -ModuleName CloseOut Invoke-CloseOutTasksAxi -Times 1 -Exactly -ParameterFilter {
            ($Arguments -join ' ') -eq 'show w1-decision --full' -and $Root -eq $f.root
        }
    }

    It 'cleans up a worker whose hold the backlog reports done' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowFound -Key 'w1-decision' -State 'done')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.cleanupSkipped | Should -Be ''
        $r.cleanup.outcome | Should -Be 'removed'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 1 -Exactly -ParameterFilter { $WorkerId -eq 'w1' }
    }

    It 'cleans up a worker whose hold was pruned into the archive on its own closed entry' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowNotFound -Key 'w1-decision')
        $null = Set-Archive $f @(
            '# Done archive', '',
            '- [x] w1-decision - Which way the copy reads (done 2026-01-01) (hold: King''s call) (hold-kind: captain)',
            '  answered: the short one')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.cleanupSkipped | Should -Be ''
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 1 -Exactly
    }

    It 'skips, naming the missing record, for a key in neither the backlog nor the archive' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowNotFound -Key 'w1-decision')
        $null = Set-Archive $f @('# Done archive', '', '- [x] w2-other - Something else (done 2026-01-01)')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.cleanupSkipped | Should -BeLike 'hold w1-decision not found*never permission to clean up'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'skips, naming the missing record, where there is no archive at all' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowNotFound -Key 'w1-decision')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.cleanupSkipped | Should -BeLike 'hold w1-decision not found*no archive*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'does not read a longer key that opens with this one as this one''s closed entry' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowNotFound -Key 'w1-decision')
        $null = Set-Archive $f @(
            '- [x] w1-decision-2 - A later decision (done 2026-01-01) (hold: x) (hold-kind: captain)',
            '- [x] w1-decisions - Another one (done 2026-01-01)')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.cleanupSkipped | Should -BeLike 'hold w1-decision not found*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'escapes the key, so a dot in it is not a wildcard' {
        $f = New-State -WaitingOn 'w1.v2'
        Set-Downstream -Show (New-ShowNotFound -Key 'w1.v2')
        $null = Set-Archive $f @('- [x] w1xv2 - Not this one (done 2026-01-01)')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.cleanupSkipped | Should -BeLike 'hold w1.v2 not found*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'skips, naming the failed read, where the queue cannot be read - never read as closed' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show ([pscustomobject]@{ ok = $false; text = ''; error = 'tasks-axi is not installed.' })
        # A closed entry in the archive must not rescue a read that failed: only NOT_FOUND looks there.
        $null = Set-Archive $f @('- [x] w1-decision - Answered (done 2026-01-01)')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.cleanupSkipped | Should -BeLike 'hold w1-decision unreadable*not installed*never read as closed'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'skips, naming the failed read, where the queue errors with something other than not found' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show ([pscustomobject]@{
            ok = $false; text = "error: backlog file is malformed`ncode: PARSE_ERROR`n"; error = 'tasks-axi exited 1.' })
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.cleanupSkipped | Should -BeLike 'hold w1-decision unreadable*PARSE_ERROR*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'skips, naming the failed read, where the queue answers with no state for the key' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show ([pscustomobject]@{ ok = $true; text = "task:`n  id: w1-decision`n  title: x`n"; error = '' })
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.cleanupSkipped | Should -BeLike 'hold w1-decision unreadable*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'skips, naming the failed read, where the queue answers about another task' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowFound -Key 'w1-decision-2' -State 'done')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.cleanupSkipped | Should -BeLike 'hold w1-decision unreadable*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'skips, naming the failed read, where the archive cannot be read' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowNotFound -Key 'w1-decision')
        $path = Set-Archive $f @('- [x] w1-decision - Answered (done 2026-01-01)')
        Set-Gh -View (New-View)
        $lock = [System.IO.File]::Open($path, 'Open', 'Read', 'None')
        try {
            $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        } finally { $lock.Dispose() }
        $r.cleanupSkipped | Should -BeLike 'hold w1-decision unreadable*archive could not be read*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
    }

    It 'does not read the hold of a worker already cleaned up' {
        $f = New-State -WaitingOn 'w1-decision' -TornDown
        Set-Downstream -Show (New-ShowFound -Key 'w1-decision' -State 'open')
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.cleanupSkipped | Should -BeLike 'already cleaned up*'
        Should -Invoke -ModuleName CloseOut Invoke-CloseOutTasksAxi -Times 0 -Exactly -ParameterFilter { $Arguments[0] -eq 'show' }
    }

    It 'does not read the hold where the merge was not confirmed' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Downstream -Show (New-ShowFound -Key 'w1-decision' -State 'done')
        Set-Gh -View (New-View -State 'OPEN' -MergedAt '' -Oid '')
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'still-open'
        Assert-NothingDownstream $f $r
    }
}

Describe 'the merge call' {
    It 'never runs without a strategy, and passes the one it is given' {
        Set-Gh -View (New-View)
        { Invoke-PullRequestMerge -PullRequest $script:Url -Strategy '' } | Should -Throw
        $null = Invoke-PullRequestMerge -PullRequest $script:Url -Strategy 'rebase'
        @($script:GhCalls) | Should -Be @("pr merge $script:Url --rebase")
    }

    It 'refuses anything but a full https:// URL' {
        Set-Gh -View (New-View)
        { Invoke-PullRequestMerge -PullRequest '7' -Strategy 'merge' } | Should -Throw '*https://*'
        @($script:GhCalls).Count | Should -Be 0
    }
}
