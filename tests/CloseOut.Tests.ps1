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

    function Set-Downstream {
        param([bool]$ItemOk = $true)
        $script:ItemOk = $ItemOk
        Mock -ModuleName CloseOut Invoke-CloseOutTasksAxi {
            [pscustomobject]@{ ok = $script:ItemOk; text = ''; error = if ($script:ItemOk) { '' } else { 'tasks-axi exited 1.' } }
        }
        Mock -ModuleName CloseOut Remove-WorkerCopy {
            [pscustomobject]@{ id = $WorkerId; outcome = 'removed'; removed = @("worker $WorkerId"); kept = @() }
        }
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
        $m = Invoke-PullRequestMerge -PullRequest $script:Url -Strategy 'merge' -HeadCommit ('a' * 40)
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
        @($script:GhCalls) | Should -Be @(
            "pr merge $script:Url --merge --match-head-commit $('a' * 40)",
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
    }

    It 'does not clean up a worker parked on a hold' {
        $f = New-State -WaitingOn 'w1-decision'
        Set-Gh -View (New-View)
        $r = Complete-MergeCloseOut -WorkerId $f.id -PullRequest $script:Url -StatePath $f.state -Root $f.root
        $r.outcome | Should -Be 'landed'
        $r.cleanupSkipped | Should -BeLike 'parked on hold w1-decision*'
        Should -Invoke -ModuleName CloseOut Remove-WorkerCopy -Times 0 -Exactly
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
